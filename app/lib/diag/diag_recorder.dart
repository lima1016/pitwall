// 진단 기록: 회사 PC처럼 여기서 재현되지 않는 터미널 문제를 숫자로만 잡는다.
// 메모리에만 세고 파일에 쓰지 않는다. 글자·출력 내용·경로·이름은 담지 않는다.
// 기록 중이 아니면 훅은 바로 돌아간다.

import 'dart:async';
import 'dart:io' show ProcessInfo;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../ui/frame_cost.dart';
import 'keyboard_layout.dart';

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
  final keyboards = <String>[];
  int displays = 0;
  int dprChanges = 0;
  String? term;
  int resizes = 0;
  int shrinks = 0;
  int shrinkChars = 0;
  int attach = 0;
  int detach = 0;
  int dropped = 0;
  int updates = 0;
  int composingMid = 0;
  int composingMulti = 0;
  int caretNotEnd = 0;
  int atEdge = 0;
  final echoMs = <int>[];
  int clears = 0;
  int clearsComposing = 0;
  int syncs = 0;
  int syncsComposing = 0;
  int terminalResets = 0;
  int stalls = 0;
  int? maxStallMs;
  int frames = 0;
  int slowFrames = 0;
  int maxFrameMs = 0;

  /// GPU 쪽 그리기(raster) 시간 합. 사양이 낮은 PC에서 작업 중 고리 같은 상시 그리기가 얼마나 무거운지 본다.
  int rasterUs = 0;
  int maxRasterUs = 0;

  /// UI 스레드(build·layout·paint) 시간 합. raster가 아니라 이쪽이 길면 GPU가 아니라 앱 일이 무겁다.
  int buildUs = 0;
  int maxBuildUs = 0;

  /// 펫·로딩 고리·"N초"가 같이 듣는 박자([Beat])가 뛴 수. 듣는 쪽이 다시 그리면 창 전체를 한 번 그린다.
  int beats = 0;

  /// 그리기가 무거운 PC로 보고 펫 장 수를 줄인 동안 그린 프레임 수([FrameCost]).
  int heavyFrames = 0;
  int? memStartMb;
  int? memMaxMb;
  int? memEndMb;

  String toText() {
    String two(int n) => n.toString().padLeft(2, '0');
    final t = '${two(elapsed.inMinutes)}:${two(elapsed.inSeconds % 60)}';
    final max = frames == 0 ? '-' : '${maxFrameMs}ms';
    final mem = memStartMb == null ? '-' : '$memStartMb→$memMaxMb→${memEndMb}MB';
    final kb = keyboards.isEmpty ? '-' : keyboards.join('/');
    final stall = maxStallMs == null ? '-' : '${maxStallMs}ms';
    return [
      'pitwall diag ${env.appVersion} · ${env.os} · dpr ${env.dpr} · ${env.locale} · $t',
      'keyboard $kb · displays $displays · dpr-changes $dprChanges · term ${term ?? '-'} · resizes $resizes',
      'ime commits $commits · chars $chars · double-send $doubleSend · diverged $diverged',
      'ime shrink $shrinks ($shrinkChars chars) · attach $attach · detach $detach · dropped $dropped',
      'ime updates $updates · composing-mid $composingMid · composing-multi $composingMulti · caret-not-end $caretNotEnd',
      'backspace pty $bsPty · ime $bsIme',
      'composing row-jump $rowJump · cursor-hidden $cursorHidden · at-edge $atEdge',
      'echo ${_echo()} (n ${echoMs.length})',
      'output clear $clears (composing $clearsComposing) · sync $syncs (composing $syncsComposing) · terminal-reset $terminalResets',
      'size-mismatch $sizeMismatch',
      'frames $frames · slow(>16ms) $slowFrames · max $max · stall max $stall (>100ms $stalls)',
      'memory $mem',
      'raster ${_raster()} · build ${_build()} · fps ${_fps()} · beats $beats · heavy ${_heavy()}',
    ].join('\n');
  }

  String _heavy() => frames == 0 ? '-' : '${heavyFrames * 100 ~/ frames}%';
  String _raster() => _avgMax(rasterUs, maxRasterUs);
  String _build() => _avgMax(buildUs, maxBuildUs);

  String _avgMax(int sumUs, int maxUs) {
    if (frames == 0) return '-';
    String ms(int us) => (us / 1000).toStringAsFixed(1);
    return 'avg ${ms(sumUs ~/ frames)}ms · max ${ms(maxUs)}ms';
  }

  /// 기록한 동안의 평균 초당 프레임. 가만히 둔 창이면 상시 그리기(고리·펫) 박자가 보인다.
  String _fps() => elapsed.inMilliseconds <= 0 ? '-' : (frames * 1000 / elapsed.inMilliseconds).toStringAsFixed(1);

  String _echo() {
    if (echoMs.isEmpty) return '-';
    final l = [...echoMs]..sort();
    int at(double q) => l[((l.length - 1) * q).round()];
    return 'p50 ${at(0.5)}ms · p95 ${at(0.95)}ms';
  }
}

class DiagRecorder extends ChangeNotifier {
  DiagRecorder({
    DateTime Function()? clock,
    void Function(TimingsCallback)? addTimings,
    void Function(TimingsCallback)? removeTimings,
    int Function()? rss,
    String Function()? keyboard,
    int Function()? displays,
    double Function()? viewDpr,
    this.memoryEvery = const Duration(seconds: 5),
  }) : _clock = clock ?? DateTime.now,
       _keyboard = keyboard ?? keyboardLayout,
       _displays = displays ?? (() => PlatformDispatcher.instance.displays.length),
       _viewDpr = viewDpr ?? (() => PlatformDispatcher.instance.views.firstOrNull?.devicePixelRatio ?? 0),
       _addTimings = addTimings ?? ((c) => SchedulerBinding.instance.addTimingsCallback(c)),
       _removeTimings = removeTimings ?? ((c) => SchedulerBinding.instance.removeTimingsCallback(c)),
       _rss = rss ?? (() => ProcessInfo.currentRss);

  final DateTime Function() _clock;
  final void Function(TimingsCallback) _addTimings;
  final void Function(TimingsCallback) _removeTimings;
  final int Function() _rss;
  final String Function() _keyboard;
  final int Function() _displays;
  final double Function() _viewDpr;
  final Duration memoryEvery;
  Timer? _memTimer;
  Timer? _stallTimer;
  DateTime? _lastTick;
  double? _dpr;
  DateTime? _sentAt;
  DateTime? _startedAt;
  DiagSummary? _s;
  String? _lastKey;
  DateTime? _lastKeyAt;
  int? _composingRow;

  static const _doubleSendWindow = Duration(milliseconds: 300);
  static const _slowFrame = Duration(milliseconds: 16);
  static const _stallEvery = Duration(milliseconds: 250);
  static const _stallOver = 100;
  static const _echoMax = Duration(seconds: 2);
  static const _echoKeep = 5000;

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
    _sentAt = null;
    _dpr = null;
    _s!.displays = _displays();
    _addTimings(_onTimings);
    _sample();
    _memTimer = Timer.periodic(memoryEvery, (_) => _sample());
    _lastTick = _clock();
    _stallTimer = Timer.periodic(_stallEvery, (_) => _tick());
    notifyListeners();
  }

  /// 몇 초마다: 메모리, 키보드 배열, 배율.
  void _sample() {
    final s = _s;
    if (s == null) return;
    memory(_rss());
    final kb = _keyboard();
    if (kb.isNotEmpty && !s.keyboards.contains(kb)) s.keyboards.add(kb);
    final dpr = _viewDpr();
    final last = _dpr;
    if (last != null && dpr != last) s.dprChanges++;
    _dpr = dpr;
  }

  /// 250ms 타이머가 얼마나 늦게 깼는지: 앱이 멈칫한 시간.
  void _tick() {
    final s = _s;
    final last = _lastTick;
    final now = _clock();
    _lastTick = now;
    if (s == null || last == null) return;
    final lag = now.difference(last).inMilliseconds - _stallEvery.inMilliseconds;
    if (lag > _stallOver) s.stalls++;
    if (lag > (s.maxStallMs ?? -1)) s.maxStallMs = lag < 0 ? 0 : lag;
  }

  void _onTimings(List<FrameTiming> timings) {
    // build와 raster는 겹쳐 돈다. 둘 중 하나라도 16ms를 넘어야 프레임을 놓친다.
    for (final t in timings) {
      frame(
        t.buildDuration > t.rasterDuration ? t.buildDuration : t.rasterDuration,
        raster: t.rasterDuration,
        build: t.buildDuration,
        heavy: FrameCost.heavy,
      );
    }
  }

  DiagSummary? stop() {
    final s = _s;
    if (s == null) return null;
    _removeTimings(_onTimings);
    _memTimer?.cancel();
    _memTimer = null;
    _stallTimer?.cancel();
    _stallTimer = null;
    _sample();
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
  /// [cursorCol]이 줄 끝 두 칸 안이면 넓은 글자가 다음 줄로 넘어갈 자리다.
  void composingFrame({required bool cursorVisible, required int cursorRow, int cursorCol = 0, int cols = 0}) {
    final s = _s;
    if (s == null) return;
    if (cols > 0 && cursorCol >= cols - 2) s.atEdge++;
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

  /// 엔진 입력 버퍼가 이미 보낸 글자를 [chars]자 지웠다(앞부분부터 같은 데까지).
  void imeShrink(int chars) {
    final s = _s;
    if (s == null) return;
    s.shrinks++;
    s.shrinkChars += chars;
  }

  void imeAttach() => _s?.attach++;
  void imeDetach() => _s?.detach++;

  /// 엔진이 입력 연결을 끊었다.
  void imeDropped() => _s?.dropped++;

  /// 엔진이 보낸 입력 버퍼 값 하나의 모양.
  void imeValue({required bool composingMid, required bool composingMulti, required bool caretNotEnd}) {
    final s = _s;
    if (s == null) return;
    s.updates++;
    if (composingMid) s.composingMid++;
    if (composingMulti) s.composingMulti++;
    if (caretNotEnd) s.caretNotEnd++;
  }

  /// PTY로 무언가 보냈다. 답이 오기 전 다음 보냄은 처음 시각을 지우지 않는다.
  void inputSent() {
    if (_s == null) return;
    _sentAt ??= _clock();
  }

  /// PTY 출력 조각. 보낸 뒤 첫 출력까지 시간(echo)과 화면 지우기·동기화 시작을 센다. 내용은 남기지 않는다.
  void output(Uint8List data, {required bool composing}) {
    final s = _s;
    if (s == null) return;
    final at = _sentAt;
    if (at != null) {
      _sentAt = null;
      final d = _clock().difference(at);
      if (d <= _echoMax && s.echoMs.length < _echoKeep) s.echoMs.add(d.inMilliseconds);
    }
    final clears = _count(data, _clear);
    final syncs = _count(data, _syncOn);
    s.clears += clears;
    s.syncs += syncs;
    if (composing) {
      s.clearsComposing += clears;
      s.syncsComposing += syncs;
    }
  }

  static const _clear = [0x1b, 0x5b, 0x32, 0x4a]; // ESC [ 2 J
  static const _syncOn = [0x1b, 0x5b, 0x3f, 0x32, 0x30, 0x32, 0x36, 0x68]; // ESC [ ? 2 0 2 6 h

  static int _count(Uint8List data, List<int> pat) {
    var n = 0;
    outer:
    for (var i = 0; i + pat.length <= data.length; i++) {
      for (var j = 0; j < pat.length; j++) {
        if (data[i + j] != pat[j]) continue outer;
      }
      n++;
    }
    return n;
  }

  /// 공용 박자가 한 번 뛰었다.
  void beat() => _s?.beats++;

  /// 터미널을 지우고 새로 받았다(다시 연결 등).
  void terminalReset() => _s?.terminalResets++;

  /// 화면이 정한 터미널 크기.
  void terminalSize(int cols, int rows) {
    final s = _s;
    if (s == null) return;
    s.resizes++;
    s.term = '${cols}x$rows';
  }

  void frame(Duration total, {Duration raster = Duration.zero, Duration build = Duration.zero, bool heavy = false}) {
    final s = _s;
    if (s == null) return;
    s.frames++;
    if (heavy) s.heavyFrames++;
    s.rasterUs += raster.inMicroseconds;
    if (raster.inMicroseconds > s.maxRasterUs) s.maxRasterUs = raster.inMicroseconds;
    s.buildUs += build.inMicroseconds;
    if (build.inMicroseconds > s.maxBuildUs) s.maxBuildUs = build.inMicroseconds;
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
