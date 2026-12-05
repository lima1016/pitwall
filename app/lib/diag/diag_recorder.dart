// 진단 기록: 회사 PC처럼 여기서 재현되지 않는 터미널 문제를 숫자로만 잡는다.
// 메모리에만 세고 파일에 쓰지 않는다. 글자·출력 내용은 담지 않는다.
// 기록 중이 아니면 훅은 바로 돌아간다.

import 'dart:async';
import 'dart:io' show ProcessInfo;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// 요약 첫 줄의 환경.
class DiagEnv {
  const DiagEnv({required this.appVersion, required this.os, required this.locale, required this.dpr});
  final String appVersion;
  final String os;
  final String locale;
  final double dpr;
}

/// [끝내기] 때 보여 줄 숫자 묶음.
class DiagSummary {
  DiagSummary._(this.env);
  final DiagEnv env;
  Duration elapsed = Duration.zero;
  int commits = 0;
  int chars = 0;
  int doubleSend = 0;
  int diverged = 0;
  int bsPty = 0;
  int bsIme = 0;
  int rowJump = 0;
  int cursorHidden = 0;
  int sizeMismatch = 0;
  int frames = 0;
  int slowFrames = 0;
  int maxFrameMs = 0;
  int? memStartMb;
  int? memMaxMb;
  int? memEndMb;

  String toText() {
    String two(int n) => n.toString().padLeft(2, '0');
    final t = '${two(elapsed.inMinutes)}:${two(elapsed.inSeconds % 60)}';
    final max = frames == 0 ? '-' : '${maxFrameMs}ms';
    final mem = memStartMb == null ? '-' : '$memStartMb→$memMaxMb→${memEndMb}MB';
    return [
      'pitwall diag ${env.appVersion} · ${env.os} · dpr ${env.dpr} · ${env.locale} · $t',
      'ime commits $commits · chars $chars · double-send $doubleSend · diverged $diverged',
      'backspace pty $bsPty · ime $bsIme',
      'composing row-jump $rowJump · cursor-hidden $cursorHidden',
      'size-mismatch $sizeMismatch',
      'frames $frames · slow(>16ms) $slowFrames · max $max',
      'memory $mem',
    ].join('\n');
  }
}

class DiagRecorder extends ChangeNotifier {
  DiagRecorder({
    DateTime Function()? clock,
    void Function(TimingsCallback)? addTimings,
    void Function(TimingsCallback)? removeTimings,
    int Function()? rss,
    this.memoryEvery = const Duration(seconds: 5),
  }) : _clock = clock ?? DateTime.now,
       _addTimings = addTimings ?? ((c) => SchedulerBinding.instance.addTimingsCallback(c)),
       _removeTimings = removeTimings ?? ((c) => SchedulerBinding.instance.removeTimingsCallback(c)),
       _rss = rss ?? (() => ProcessInfo.currentRss);

  final DateTime Function() _clock;
  final void Function(TimingsCallback) _addTimings;
  final void Function(TimingsCallback) _removeTimings;
  final int Function() _rss;
  final Duration memoryEvery;
  Timer? _memTimer;
  DateTime? _startedAt;
  DiagSummary? _s;
  String? _lastKey;
  DateTime? _lastKeyAt;
  int? _composingRow;

  static const _doubleSendWindow = Duration(milliseconds: 300);
  static const _slowFrame = Duration(milliseconds: 16);

  bool get active => _s != null;

  Duration get elapsed {
    final at = _startedAt;
    return at == null ? Duration.zero : _clock().difference(at);
  }

  void start(DiagEnv env) {
    if (active) return;
    _startedAt = _clock();
    _s = DiagSummary._(env);
    _lastKey = null;
    _lastKeyAt = null;
    _composingRow = null;
    _addTimings(_onTimings);
    memory(_rss());
    _memTimer = Timer.periodic(memoryEvery, (_) => memory(_rss()));
    notifyListeners();
  }

  void _onTimings(List<FrameTiming> timings) {
    // build와 raster는 겹쳐 돈다. 둘 중 하나라도 16ms를 넘어야 프레임을 놓친다.
    for (final t in timings) {
      frame(t.buildDuration > t.rasterDuration ? t.buildDuration : t.rasterDuration);
    }
  }

  DiagSummary? stop() {
    final s = _s;
    if (s == null) return null;
    _removeTimings(_onTimings);
    _memTimer?.cancel();
    _memTimer = null;
    memory(_rss());
    s.elapsed = elapsed;
    _s = null;
    _startedAt = null;
    notifyListeners();
    return s;
  }

  /// IME가 확정해 PTY로 보낸 글자.
  void imeCommit(String fresh) {
    final s = _s;
    if (s == null) return;
    s.commits++;
    s.chars += fresh.runes.length;
    final at = _lastKeyAt;
    if (at != null && fresh == _lastKey && _clock().difference(at) <= _doubleSendWindow) s.doubleSend++;
  }

  /// 키 이벤트 경로로 PTY에 간 글자 하나.
  void keyText(String char) {
    if (_s == null) return;
    _lastKey = char;
    _lastKeyAt = _clock();
  }

  /// 보낸 글자와 엔진 버퍼가 앞부분부터 어긋났다.
  void imeDiverged(int chars) {
    final s = _s;
    if (s == null) return;
    s.diverged++;
  }

  void backspace({required bool toPty}) {
    final s = _s;
    if (s == null) return;
    toPty ? s.bsPty++ : s.bsIme++;
  }

  /// 조합 글자를 그린 프레임. 조합 하나 안에서 행이 바뀌면 줄 튐.
  void composingFrame({required bool cursorVisible, required int cursorRow}) {
    final s = _s;
    if (s == null) return;
    final first = _composingRow;
    if (first == null) {
      _composingRow = cursorRow;
    } else if (first != cursorRow) {
      s.rowJump++;
    }
    if (!cursorVisible) s.cursorHidden++;
  }

  void composingEnd() => _composingRow = null;

  /// 화면 크기와 서버에 알린 크기가 한동안 어긋났다.
  void sizeMismatch() => _s?.sizeMismatch++;

  void frame(Duration total) {
    final s = _s;
    if (s == null) return;
    s.frames++;
    if (total > _slowFrame) s.slowFrames++;
    final ms = total.inMilliseconds;
    if (ms > s.maxFrameMs) s.maxFrameMs = ms;
  }

  void memory(int rssBytes) {
    final s = _s;
    if (s == null || rssBytes <= 0) return; // 0 이하는 잴 수 없음
    final mb = (rssBytes / (1024 * 1024)).round();
    s.memStartMb ??= mb;
    if (s.memMaxMb == null || mb > s.memMaxMb!) s.memMaxMb = mb;
    s.memEndMb = mb;
  }
}

/// 앱 전체에서 하나.
final diag = DiagRecorder();
