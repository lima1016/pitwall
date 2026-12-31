// owned 세션 터미널 입출력. web/src/api/pty.ts(PtyHub)를 그대로 옮긴다 (DESIGN.md 9장 M5.2).
//
// - 터미널은 owned `tag`로 구분하고, 서버에도 tag로 보낸다 (서버는 id와 tag 둘 다 받는다).
// - 화면이 붙어 있는 동안은 tag당 `pty.attach`를 한 번만 보낸다. 화면이 모두 떨어졌다 다시 열면 다시 attach해서
//   서버가 그려 둔 화면(지난 줄 전부)을 `reset`으로 받는다. 보관 출력은 최근 [PtyHub.maxBuffer]뿐이라 앞이 잘린다
//   (DESIGN.md 4.5).
// - 화면이 하나도 남지 않은 지 [detachAfter]가 지난 tag는 `pty.detach`를 보내고 보관 출력을 버린다.
//   안 보는 세션의 출력이 계속 오지 않게 한다. 다시 보면 새로 attach해서 서버가 그려 둔 화면으로 복원한다
//   (DESIGN.md M6.7 오래 켜 두기). 타이머 없이 출력이 오거나 화면이 붙을 때 한꺼번에 정리한다:
//   출력이 오지 않는 터미널은 비용도 없고, 위젯이 사라진 뒤 남는 타이머도 없다.
// - 창이 숨은(최소화 등) 채로 [PtyHub.hiddenDetachAfter]가 지나면 모든 터미널을 detach하고, 다시 보이면 보이는 칸만
//   다시 attach한다.
// - `pty.output`의 `session_id`는 첫 hook 뒤에 tag에서 Claude session_id로 바뀐다.
//   `session.upserted`로 id → tag를 배우고, 아직 모르는 id의 출력은 잠깐 잡아 둔다.
// - 큰 출력(다시 붙을 때 오는 그려 둔 화면 1 MiB 남짓, 화면을 하나 더 열 때 보관 출력)은 [sliceBytes]씩 잘라 이벤트 루프를
//   한 번씩 돌려 가며 화면에 넘긴다. 한 번에 넘기면 터미널 해석이 한 프레임을 길게 막는다. 화면마다 차례를 지켜,
//   잘린 조각을 넘기는 동안 온 출력은 그 뒤에 붙는다.
// 입력 내용은 로그에 남기지 않는다.

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data' show BytesBuilder;
import 'dart:ui' show AppLifecycleState;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;

import '../diag/diag_recorder.dart';
import 'line_state.dart';
import 'pty_control.dart';
import 'types.dart';

/// 터미널 하나를 그리는 쪽.
abstract interface class PtyView {
  void write(Uint8List data);

  /// 화면을 지운다. 서버가 그려 둔 화면을 다시 받을 때(`reset`) 부른다.
  void reset();

  /// 키 입력 포커스를 잡는다 (파일 탭 [@ 세션에 넣기] 뒤).
  void focus();

  /// 다시 그리는 중: 이어지는 출력은 [cols]×[rows] 터미널에 그렸던 것이다. 그 크기로 그린다.
  /// 서버에 크기를 보내지 않는다.
  void replaySize(int cols, int rows);

  /// 다시 그리기가 끝났다. 자기 화면 크기로 돌아간다.
  void replayDone();
}

/// 출력 조각에 붙인 크기 표시 (조각 안 위치 기준). 조각 목록의 타입은 그대로 두고 표시만 덧붙인다.
final Expando<List<SizeMark>> _marks = Expando('pty size marks');

/// 다시 그리기 끝 표시.
const Object _replayEnd = #replayEnd;

/// 조각들을 화면에 넘길 차례로 편다: 바이트, 크기([SizeMark]), 끝([_replayEnd]).
/// 크기 표시가 하나도 없으면 null (예전처럼 바이트만 넘긴다). 바이트 없이 이어진 크기는 마지막 것만 남긴다.
List<Object>? _replayItems(Iterable<Uint8List> chunks) {
  if (!chunks.any((c) => _marks[c] != null)) return null;
  final items = <Object>[];
  // 크기 표시 사이의 바이트는 모았다가 구간마다 한 번만 이어 붙인다(조각마다 복사하면 O(n²)).
  final run = BytesBuilder(copy: false);
  void flush() {
    if (run.isNotEmpty) items.add(run.takeBytes());
  }

  void size(SizeMark m) {
    flush();
    if (items.isNotEmpty && items.last is SizeMark) items.removeLast();
    items.add(m);
  }

  for (final c in chunks) {
    var pos = 0;
    for (final m in _marks[c] ?? const <SizeMark>[]) {
      final at = m.offset.clamp(pos, c.length);
      if (at > pos) run.add(Uint8List.sublistView(c, pos, at));
      size(m);
      pos = at;
    }
    if (pos < c.length) run.add(Uint8List.sublistView(c, pos));
  }
  flush();
  items.add(_replayEnd);
  return items;
}

/// 열린 소켓으로 메시지 하나를 보낸다. 보냈으면 true.
typedef PtySend = bool Function(Map<String, Object?> msg);

typedef _KeyEffect = ({int id, bool? effect, DateTime? esc});
typedef _LineState = ({bool dirty, DateTime? esc});

/// 실패 통지가 늦게 와도 그 키만 제외하고 뒤의 키를 다시 반영한다.
/// 입력 내용은 남기지 않고 최근 키의 효과와 Esc 시각만 보관한다.
class _InputLine {
  final _recent = ListQueue<_KeyEffect>();
  _LineState _base = (dirty: false, esc: null);
  _LineState _current = (dirty: false, esc: null);
  bool get dirty => _current.dirty;

  static _LineState _apply(_LineState state, _KeyEffect key) {
    final last = state.esc;
    final esc = key.esc;
    if (last != null && esc != null && esc.difference(last) < PtyHub.doubleEsc) {
      return (dirty: false, esc: null);
    }
    return (dirty: key.effect ?? state.dirty, esc: esc);
  }

  void add(int? id, bool? effect, DateTime? esc) {
    final key = (id: id ?? 0, effect: effect, esc: esc);
    _current = _apply(_current, key);
    // 리뷰 입력은 이미 서버가 확인했다.
    if (id == null) return commit();
    if (_recent.length == 64) _base = _apply(_base, _recent.removeFirst());
    _recent.add(key);
  }

  void reject(int? id) {
    // 옛 서버는 번호가 없어 한 건만 보냈을 때만 구분할 수 있다.
    if (id == null && _recent.length != 1) return;
    _recent.removeWhere((key) => id == null || key.id == id);
    _current = _recent.fold(_base, _apply);
  }

  void commit() {
    _recent.clear();
    _base = _current = (dirty: dirty, esc: null);
  }
}

/// 화면 하나로 가는 출력 줄. 큰 조각은 잘라서 이벤트 루프를 돌려 가며 넘기고, 그동안 온 출력은 뒤에 붙인다.
/// 평소 출력은 바로 넘기지 않고 모아 두었다가 허브의 박자([PtyHub.outputInterval])에 한꺼번에 넘긴다:
/// 출력 조각마다 화면을 그리면 작업 중 터미널 하나가 창 전체를 초당 수십 번 다시 그린다(2026-12-05 측정 앱 30%).
/// 막 타이핑한 터미널([urgent])의 출력과 다시 그리기(크기 표시가 붙은 보관 출력)는 지금처럼 바로 넘긴다.
class _Feed {
  _Feed(this.view, this.slice, this.defer, {required this.urgent, required this.onHold, required this.account});
  final void Function(int) account;
  int _bytes = 0;
  final PtyView view;
  final int slice;
  final void Function(void Function()) defer;

  /// 바로 넘겨야 하는지(방금 키 입력이 있었다). 아니면 모아 둔다.
  final bool Function() urgent;

  /// 모아 두기 시작했다. 허브가 다음 박자에 [release]를 부른다.
  final void Function(_Feed) onHold;
  bool _held = false;

  /// 바이트, 크기([SizeMark]), 다시 그리기 끝([_replayEnd]).
  final _queue = ListQueue<Object>();
  bool _scheduled = false;
  bool _closed = false;

  bool get _canHold => !_scheduled && (_held || _queue.isEmpty) && !urgent();

  void add(Uint8List bytes) {
    if (_closed) return;
    if (_marks[bytes] != null) {
      addAll([bytes]);
    } else if (_canHold) {
      _enqueueSlices(bytes);
      _hold();
    } else if (_queue.isEmpty && !_scheduled && bytes.length <= slice) {
      _deliver(bytes);
    } else {
      _enqueueSlices(bytes);
      _pump();
    }
  }

  void _hold() {
    if (_held || _queue.isEmpty) return;
    _held = true;
    onHold(this);
  }

  void _enqueueSlices(Uint8List bytes) {
    if (bytes.length <= slice) {
      if (bytes.isNotEmpty) _enqueue(bytes);
      return;
    }
    for (var i = 0; i < bytes.length; i += slice) {
      _enqueue(Uint8List.sublistView(bytes, i, i + slice < bytes.length ? i + slice : bytes.length));
    }
  }

  /// 여러 조각(화면을 다시 열 때의 보관 출력)을 한 묶음으로. 합이 [slice] 이하이고 줄이 비어 있으면 바로 넘긴다.
  /// 크기 표시가 붙은 조각이 있으면 다시 그리기다: 구간마다 그 크기로 그리고 끝을 알린다 (DESIGN.md 4.5).
  void addAll(Iterable<Uint8List> chunks) {
    if (_closed || chunks.isEmpty) return;
    final marked = _replayItems(chunks);
    final Iterable<Object> items = marked ?? chunks;
    // 평소 출력: 박자까지 모아 둔다. 이미 넘기는 중(_scheduled)이면 그 뒤에 붙여 같이 넘긴다.
    if (marked == null && _canHold) {
      chunks.forEach(_enqueueSlices);
      _hold();
      return;
    }
    final total = items.fold<int>(0, (n, c) => n + (c is Uint8List ? c.length : 0));
    if (_queue.isEmpty && !_scheduled && total <= slice) {
      items.forEach(_deliver);
      return;
    }
    for (final item in items) {
      if (item is! Uint8List) {
        _queue.add(item);
        continue;
      }
      _enqueueSlices(item);
    }
    _pump();
  }

  void _deliver(Object item) {
    switch (item) {
      case Uint8List b:
        // 기록 중일 때만 잰다(멈춤 원인). 꺼져 있으면 bool 하나 보고 바로 쓴다.
        if (diag.active) {
          final sw = Stopwatch()..start();
          view.write(b);
          diag.work(DiagWork.term, sw.elapsedMicroseconds, bytes: b.length);
        } else {
          view.write(b);
        }
      case SizeMark m:
        view.replaySize(m.cols, m.rows);
      default:
        view.replayDone();
    }
  }

  /// 작은 조각은 앞 조각에 붙여 한 차례에 [slice]까지 넘긴다(작은 조각 수천 개를 한 차례씩 넘기지 않게).
  void _enqueue(Uint8List piece) {
    final tail = _queue.isEmpty ? null : _queue.last;
    if (tail is BytesBuilder && tail.length + piece.length <= slice) {
      tail.add(piece);
    } else {
      _queue.add(BytesBuilder(copy: false)..add(piece));
    }
    _bytes += piece.length;
    account(piece.length);
  }

  /// 박자가 왔다: 모아 둔 출력을 넘긴다.
  void release() {
    _held = false;
    _pump();
  }

  void _pump() {
    _held = false;
    if (_scheduled || _closed || _queue.isEmpty) return;
    _scheduled = true;
    defer(() {
      _scheduled = false;
      if (_closed || _queue.isEmpty) return;
      // 크기·끝 표시는 바로 다음 바이트와 같은 차례에 넘긴다(표시만 한 차례를 쓰지 않게).
      while (_queue.isNotEmpty && _queue.first is! BytesBuilder) {
        _deliver(_queue.removeFirst());
      }
      if (_queue.isNotEmpty) {
        final chunk = (_queue.removeFirst() as BytesBuilder).takeBytes();
        _bytes -= chunk.length;
        account(-chunk.length);
        _deliver(chunk);
      }
      _pump();
    });
  }

  /// 아직 넘기지 않은 출력을 버린다 (화면을 지울 때, 뗄 때).
  void clear() {
    _queue.clear();
    account(-_bytes);
    _bytes = 0;
  }

  void close() {
    _closed = true;
    clear();
  }

  int get queuedChunks => _queue.length;
}

class _Entry {
  bool waitingForOutput = false;
  final views = <PtyView, _Feed>{};

  /// 이 연결에서 받은 출력. 화면을 다시 열 때 다시 그린다.
  final chunks = ListQueue<Uint8List>();
  int size = 0;
  bool attached = false;
  (int, int)? lastSize;

  /// 화면이 모두 떨어진 때. 화면이 있으면 null.
  DateTime? idleSince;
}

class PtyHub {
  PtyHub({
    this.onPressure,
    this.onInputLost,
    this.onFrame,
    this.outputInterval = Duration.zero,
    this.backgroundOutputInterval = const Duration(milliseconds: 250),
    this.typingWindow = const Duration(seconds: 1),
    bool Function()? windowActive,
    this.maxBuffer = 256 * 1024,
    this.maxPending = 256,
    this.maxPendingBytes = 4 * 1024 * 1024,
    this.detachAfter = const Duration(seconds: 5),
    this.hiddenDetachAfter = const Duration(seconds: 60),
    this.sliceBytes = 16 * 1024,
    DateTime Function()? clock,
    void Function(void Function())? defer,
  }) : _clock = clock ?? steadyClock(),
       _defer = defer ?? _nextTurn,
       _windowActive = windowActive ?? _lifecycleActive;

  static void _nextTurn(void Function() f) => Timer.run(f);

  /// 지난 시간을 재는 시계. PC 시각이 뒤로 맞춰져도 되돌아가지 않는다([DateTime.now]로 재면 그만큼 출력이 묶인다).
  @visibleForTesting
  static DateTime Function() steadyClock([DateTime Function() wall = DateTime.now]) {
    final start = wall();
    final watch = Stopwatch()..start();
    return () => start.add(watch.elapsed);
  }

  /// 앱에서 쓰는 출력 박자: 초당 12번(펫·"N초"와 같은 박자 수). 0이면 모으지 않고 바로 넘긴다(테스트 기본).
  static const paced = Duration(microseconds: 1000000 ~/ 12);

  /// 평소 출력을 모아 화면에 넘기는 간격. 0이면 모으지 않는다.
  final Duration outputInterval;

  /// 묶음을 시작할 때 한 번만 그리기 부하를 확인한다. 키 입력과 복원은 기다리지 않는다.
  Duration Function()? nextOutputInterval;
  bool? _foreground;
  bool get _active => _foreground ?? _windowActive();

  /// 창 상태를 구독한 앱은 뒤에 있는 동안 짧은 타이머로 활성 여부를 확인할 필요가 없다.
  void setForeground(bool active) {
    _foreground = active;
    if (!active || _flushTimer == null) return;
    _flushTimer!.cancel();
    _flushHeld();
  }

  final void Function(bool)? onPressure;
  final void Function(void Function())? onFrame;

  /// [inputLost]가 바뀌었다.
  final VoidCallback? onInputLost;

  /// 서버가 친 글을 버린 터미널(tag). 화면을 새로 받을 때(`reset`)나 다시 연결할 때까지 남는다.
  final _inputLost = <String, int>{};
  int _failureVersion = 0;

  /// 서버가 이 터미널에 친 글을 버렸다(`pty.input_failed`, DESIGN.md 6.2).
  bool inputLost(String tag) => _inputLost.containsKey(tag);

  /// 이전 경고와 리뷰를 보내는 도중에 생긴 새 누락을 구분한다.
  int inputFailureVersion(String tag) => _inputLost[tag] ?? 0;

  /// `pty.input_failed`. [sessionId]는 보낸 값(tag)이지만 id로 와도 찾는다.
  void handleInputFailed(String sessionId, {int? inputId}) {
    final tag = _entries.containsKey(sessionId) ? sessionId : _idToTag[sessionId] ?? sessionId;
    final hadWarning = inputLost(tag);
    final before = lineDirty(tag);
    _lines[tag]?.reject(inputId);
    _inputLost[tag] = ++_failureVersion;
    if (!hadWarning || before != lineDirty(tag)) onInputLost?.call();
  }

  void _forgetInputLost(String tag) {
    if (_inputLost.remove(tag) != null) onInputLost?.call();
  }
  int _queuedBytes = 0;
  bool _pressured = false;

  // 모든 칸의 전달 대기량을 합산한다. 크기 표시와 출력은 버리지 않는다.
  void _account(int delta) {
    _queuedBytes += delta;
    final high = _pressured ? _queuedBytes > 512 * 1024 : _queuedBytes >= 2 * 1024 * 1024;
    if (_pressured == high) return;
    _pressured = high;
    onPressure?.call(high);
  }

  /// 창이 뒤에 있거나 숨은 지 [hiddenDetachAfter] 전까지의 간격(그래도 해석은 해 둔다: 돌아오면 바로 최신 화면).
  final Duration backgroundOutputInterval;

  /// 창이 숨은(최소화 등) 채로 이만큼 지나면 모든 터미널을 detach하고 해석을 멈춘다. 다시 보이면 보이는 칸만
  /// 새로 attach해서 서버가 그려 둔 화면(`reset`)으로 복원한다(사용자 결정 2026-12-19). 포커스만 잃은 창은 그대로다.
  final Duration hiddenDetachAfter;
  Timer? _hiddenTimer;

  /// 숨어서 detach한 터미널. 다시 보일 때 화면이 남은 것만 [_entries]로 돌려 attach한다.
  /// [_entries]에서 빼 두므로 그 사이 늦게 온 출력은 출력 경로에 검사를 더하지 않고 버려진다.
  final _suspended = <String, _Entry>{};
  bool _isSuspended = false;

  /// 창이 숨었는지(최소화 등, `inactive`는 아니다). 숨은 채로 [hiddenDetachAfter]가 지나면 [_suspend].
  void setHidden(bool hidden) {
    if (hidden) {
      if (_isSuspended) return;
      _hiddenTimer ??= Timer(hiddenDetachAfter, _suspend);
      return;
    }
    _hiddenTimer?.cancel();
    _hiddenTimer = null;
    if (_isSuspended) _resume();
  }

  /// 허브를 버릴 때(컨트롤러가 바뀌거나 닫힐 때) 남은 타이머를 멈춘다.
  void dispose() {
    _hiddenTimer?.cancel();
    _hiddenTimer = null;
    _flushTimer?.cancel();
    _flushTimer = null;
  }

  void _suspend() {
    _hiddenTimer = null;
    _isSuspended = true;
    _pending.clear();
    _pendingReset.clear();
    _pendingCount = 0;
    _pendingBytes = 0;
    _flushTimer?.cancel();
    _flushTimer = null;
    _heldSince = null;
    for (final f in _heldFeeds) {
      f
        ..clear()
        ..release();
    }
    _heldFeeds.clear();
    // 화면 지우기는 진단에서 멈춤 후보(reset)로 세지 않는다.
    diag.hiddenDetach(_detachAll);
  }

  void _detachAll() {
    for (final tag in _entries.keys.toList()) {
      final entry = _entries.remove(tag)!;
      if (entry.attached && (_send?.call({'type': 'pty.detach', 'session_id': tag}) ?? false)) _detached.add(tag);
      entry
        ..attached = false
        ..waitingForOutput = false
        ..chunks.clear()
        ..size = 0;
      // 화면을 비운다(스크롤백 메모리도 놓는다). 숨은 탭은 이때 스스로 구독을 뗀다(다시 열면 새로 받는다).
      for (final feed in entry.views.values.toList()) {
        feed.clear();
        feed.view.reset();
      }
      if (entry.views.isNotEmpty) _suspended[tag] = entry;
    }
  }

  void _resume() {
    _isSuspended = false;
    _suspended.forEach((tag, entry) {
      if (entry.views.isNotEmpty) _entries.putIfAbsent(tag, () => entry);
    });
    _suspended.clear();
    for (final MapEntry(key: tag, value: entry) in _entries.entries) {
      if (entry.attached || entry.views.isEmpty) continue;
      _detached.remove(tag);
      _attach(tag, entry);
    }
  }

  /// 키를 누른 뒤 이 시간 동안 그 터미널 출력은 바로 넘긴다(입력한 글자가 늦게 보이지 않게).
  final Duration typingWindow;

  final bool Function() _windowActive;
  final _typedAt = <String, DateTime>{};
  final _heldFeeds = <_Feed>{};
  Timer? _flushTimer;
  DateTime? _heldSince;

  static bool _lifecycleActive() {
    try {
      final s = SchedulerBinding.instance.lifecycleState;
      return s == null || s == AppLifecycleState.resumed;
    } catch (_) {
      return true; // 바인딩이 없는 단위 테스트
    }
  }

  bool _typing(String tag, _Entry entry) {
    final at = _typedAt[tag];
    if (at == null) return false;
    final since = _clock().difference(at);
    if (since < typingWindow) return true;
    // 미응답 판정(2초) 전까지 늦은 첫 응답에 출력 묶음만큼 더 기다리지 않게 한다.
    return entry.waitingForOutput && since < const Duration(seconds: 2) && _active;
  }

  void _hold(_Feed feed) {
    _heldFeeds.add(feed);
    _heldSince ??= _clock();
    if (_flushTimer != null) return;
    final delay = _foreground == false ? backgroundOutputInterval : nextOutputInterval?.call() ?? outputInterval;
    final timer = _flushTimer = Timer(delay, _flushHeld);
    // 이미 움직이는 화면만 이용한다. 박자가 쉬어도 원래 타이머가 전달을 보장한다.
    if (onFrame == null || !_active || delay > outputInterval) return;
    onFrame!(() {
      if (_flushTimer != timer || !_active || _heldSince == null) return;
      if (_clock().difference(_heldSince!) < outputInterval ~/ 2) return;
      timer.cancel();
      _flushHeld();
    });
  }

  /// 모든 터미널의 모아 둔 출력을 한 박자에 넘긴다(분할 칸이 여럿이어도 프레임 하나로 모이게).
  /// 창이 뒤에 있으면 [backgroundOutputInterval]이 찰 때까지 미룬다. 박자마다 창 상태를 다시 보므로
  /// 창이 앞으로 오면 다음 박자에 바로 넘긴다(긴 타이머 하나를 걸면 돌아와도 그만큼 늦었다).
  void _flushHeld() {
    _flushTimer = null;
    final since = _heldSince;
    if (!_active && since != null && _clock().difference(since) < backgroundOutputInterval) {
      final remaining = backgroundOutputInterval - _clock().difference(since);
      _flushTimer = Timer(_foreground == false ? remaining : outputInterval, _flushHeld);
      return;
    }
    _heldSince = null;
    final feeds = [..._heldFeeds];
    _heldFeeds.clear();
    for (final f in feeds) {
      f.release();
    }
  }

  /// 화면에 한 번에 넘기는 최대 바이트 수. 이보다 큰 출력은 잘라 이벤트 루프를 돌려 가며 넘긴다.
  final int sliceBytes;
  final void Function(void Function()) _defer;

  /// 터미널마다 보관하는 출력 바이트 수. 연결이 없을 때 다시 열거나 화면을 하나 더 열 때만 다시 그린다.
  final int maxBuffer;

  /// 아직 어느 터미널인지 모르는 id로 온 출력을 몇 개까지 잡아 둘지.
  final int maxPending;

  /// 잡아 둔 출력의 바이트 합 상한. 조각 하나가 그려 둔 화면(1 MiB 남짓)만큼 클 수 있어 개수만으로는 막지 못한다.
  final int maxPendingBytes;

  /// 화면이 모두 떨어진 터미널을 detach하기까지 기다리는 시간. 분할·탭 전환으로
  /// 위젯이 떨어졌다 바로 다시 붙는 경우에는 detach하지 않는다.
  final Duration detachAfter;
  final DateTime Function() _clock;

  /// 마지막으로 정리한 때. 출력마다 훑지 않게 [detachAfter]의 1/5 간격으로만 훑는다.
  DateTime? _lastSweep;

  final _entries = <String, _Entry>{};
  final _idToTag = <String, String>{};
  final _pending = <String, List<Uint8List>>{};

  /// 잡아 둔 출력이 `reset`으로 시작하는 id. 흘려보낼 때 그 터미널을 먼저 지운다.
  final _pendingReset = <String>{};

  /// 이 연결에서 detach한 tag. 서버가 detach를 받기 전에 보낸 출력을 잡아 두지 않고 버린다.
  final _detached = <String>{};
  int _pendingCount = 0;
  int _pendingBytes = 0;
  PtySend? _send;

  /// [_pending]에서 [id]의 출력을 꺼내고 개수·바이트 합에서 뺀다.
  List<Uint8List>? _takePending(String id) {
    final held = _pending.remove(id);
    if (held == null) return null;
    _pendingCount -= held.length;
    for (final c in held) {
      _pendingBytes -= c.length;
    }
    return held;
  }

  bool get isConnected => _send != null;

  /// 연결이 (다시) 열렸다. 이전 출력은 버리고 보고 있는 터미널만 다시 attach한다.
  void connected(PtySend send) {
    _cancelReviewInputs();
    for (final line in _lines.values) {
      line.commit();
    }
    _send = send;
    _pending.clear();
    _pendingReset.clear();
    _detached.clear();
    _pendingCount = 0;
    _pendingBytes = 0;
    var resetViews = false;
    for (final tag in _entries.keys.toList()) {
      final entry = _entries[tag]!;
      entry.chunks.clear();
      entry.size = 0;
      entry.attached = false;
      if (entry.views.isEmpty) {
        // 새 연결에서는 attach한 적이 없으니 detach도 필요 없다.
        _entries.remove(tag);
        _typedAt.remove(tag);
        continue;
      }
      for (final feed in entry.views.values.toList()) {
        feed.clear(); // 지우기 전 연결의 남은 조각을 새 화면에 그리지 않는다.
        feed.view.reset();
        resetViews = true;
      }
      _attach(tag, entry);
    }
    // 진단: 이 reset이 세션 바꾸기가 아니라 다시 연결 때문인 것을 가른다.
    if (resetViews) diag.ptyReconnect();
    if (_inputLost.isNotEmpty) {
      _inputLost.clear();
      onInputLost?.call();
    }
  }

  void disconnected() {
    _send = null;
    _cancelReviewInputs();
    for (final e in _entries.values) {
      e.attached = false;
    }
  }

  /// 세션 스냅샷에서 id → tag를 배운다. 잡아 둔 출력이 있으면 흘려보낸다.
  void noteSession(Session s) {
    final origin = s.origin;
    if (origin is! OwnedOrigin) return;
    // id가 tag에서 claude id로 바뀌었다 = 첫 hook (진단: 세션 시작 시간).
    if (diag.launching && s.id != origin.tag) diag.launchHook(origin.tag);
    _idToTag[s.id] = origin.tag;
    final held = _takePending(s.id);
    if (held == null) return;
    if (_pendingReset.remove(s.id)) _clear(origin.tag);
    for (final chunk in held) {
      _append(origin.tag, chunk);
    }
  }

  /// `session.removed`: 그 id → tag를 잊는다 (오래 켜 두어도 지워진 세션 id가 쌓이지 않게).
  /// owned 세션의 id 교체(옛 id 지움 → 새 id upsert)에서도 옛 id만 잊으므로 출력은 그대로 이어진다.
  void forgetSession(String sessionId) {
    _idToTag.remove(sessionId);
    _takePending(sessionId);
    _pendingReset.remove(sessionId);
  }

  /// REST로 목록을 통째로 다시 받았을 때: 목록에 없는 id(끊긴 사이 지워진 세션)를 잊는다.
  void retainSessions(Set<String> ids) => _idToTag.removeWhere((id, _) => !ids.contains(id));

  @visibleForTesting
  int get knownIdCount => _idToTag.length;

  /// [reset]이면 서버가 그려 둔 화면부터 다시 보낸 것이다. 그 터미널의 화면과 보관 출력을 먼저 지운다.
  /// [sizes]가 있으면 다시 그릴 출력이다: 조각에 크기 표시를 붙여 그때 크기로 그리게 한다 (DESIGN.md 4.5).
  void handleOutput(String sessionId, String data, {bool reset = false, List<SizeMark> sizes = const []}) {
    final Uint8List bytes;
    try {
      bytes = base64Decode(data);
    } on FormatException {
      return;
    }
    handleOutputBytes(sessionId, bytes, reset: reset, sizes: sizes);
  }

  /// [handleOutput]과 같고, base64를 이미 푼 바이트를 받는다(큰 메시지는 다른 isolate에서 푼다, `ws_decode.dart`).
  void handleOutputBytes(String sessionId, Uint8List bytes, {bool reset = false, List<SizeMark> sizes = const []}) {
    if (diag.launching) diag.launchOutput(_idToTag[sessionId] ?? sessionId);
    if (sizes.isNotEmpty) {
      final marks = [
        for (final m in sizes)
          if (m.offset <= bytes.length) m,
      ]..sort((a, b) => a.offset.compareTo(b.offset));
      if (marks.isNotEmpty) _marks[bytes] = marks;
    } else if (bytes.isEmpty && !reset) {
      return;
    }
    _sweep();
    final tag = _entries.containsKey(sessionId) ? sessionId : _idToTag[sessionId];
    if (tag != null) {
      if (diag.active && !reset && bytes.isNotEmpty) diag.arrived(tag, bytes);
      if (reset) {
        _clear(tag);
        _forgetInputLost(tag);
      }
      _append(tag, bytes);
      return;
    }
    if (_detached.contains(sessionId)) return;
    if (reset) {
      _takePending(sessionId);
      _pendingReset.remove(sessionId);
    }
    if (_pendingCount >= maxPending) return;
    if (_pendingBytes + bytes.length > maxPendingBytes) {
      if (!reset) return;
      // 데이터가 너무 커도 초기화는 한 칸에 보관한다. 초기화 표지만 무한히 쌓이지 않게 한다.
      bytes = Uint8List(0);
    }
    if (reset) _pendingReset.add(sessionId);
    (_pending[sessionId] ??= []).add(bytes);
    _pendingCount++;
    _pendingBytes += bytes.length;
  }

  /// 붙어 있는 터미널 화면 수(보이는 칸과 숨은 탭으로 남긴 것). 진단 기록이 메모리와 함께 본다.
  int get liveViews => _entries.values.fold(0, (n, e) => n + e.views.length);

  /// 터미널 화면을 붙인다. 보관한 출력을 먼저 그려 준다. 반환값으로 뗀다.
  VoidCallback subscribe(String tag, PtyView view) {
    _detached.remove(tag);
    final entry = _entries.putIfAbsent(tag, () => _suspended.remove(tag) ?? _Entry());
    entry.idleSince = null;
    // 화면이 모두 떨어졌다 다시 열면 보관 출력(최근 [maxBuffer]만) 대신 다시 attach해서 서버가 그려 둔 화면(지난 줄
    // 전부)을 `reset`으로 받는다 (DESIGN.md 4.5). 연결이 없거나 화면이 하나 더 붙을 때만 보관 출력을 그린다.
    final reopen = entry.attached && entry.views.isEmpty && _send != null;
    final feed = _Feed(
      view,
      sliceBytes,
      _defer,
      urgent: () => outputInterval == Duration.zero || _typing(tag, entry),
      onHold: _hold,
      account: _account,
    );
    entry.views[view]?.close();
    entry.views[view] = feed;
    if (reopen) {
      entry.chunks.clear();
      entry.size = 0;
      _attach(tag, entry);
    } else {
      feed.addAll(entry.chunks);
      if (!entry.attached) _attach(tag, entry);
    }
    _sweep(force: true);
    return () {
      if (identical(entry.views[view], feed)) entry.views.remove(view);
      feed.close();
      if (entry.views.isEmpty) entry.idleSince ??= _clock();
    };
  }

  int _wireId = 0;

  bool _sendInput(String tag, String data, int id) =>
      _send?.call({'type': 'pty.input', 'session_id': tag, 'input_id': id, 'data': data}) ?? false;

  /// 터미널이 출력 해석 중 보내는 응답. 입력 우선 처리와 응답 시간 측정에서 제외한다.
  bool reply(String tag, String data) => _sendInput(tag, data, ++_wireId);

  /// 키 입력. 연결이 없으면 보내지 못하고 false.
  bool input(String tag, String data) {
    _typedAt[tag] = _clock();
    _inputs[tag] = (_inputs[tag] ?? 0) + 1;
    // 모아 둔 출력이 있으면 바로 넘긴다(입력에 대한 답이 그 뒤에 이어진다).
    for (final f in [...?_entries[tag]?.views.values]) {
      if (_heldFeeds.remove(f)) f.release();
    }
    final id = ++_wireId;
    final sent = _sendInput(tag, data, id);
    if (sent) _trackLine(tag, data, id);
    _entries[tag]?.waitingForOutput = sent;
    if (diag.active) {
      if (sent) {
        diag.inputSent(pane: tag, maySilent: maySilent(data));
      } else {
        diag.note(Incident.session);
      }
    }
    return sent;
  }

  int _reviewId = 0;
  int _connectionEpoch = 0;
  int get connectionEpoch => _connectionEpoch;
  final _reviewInputs = <String, ({int id, Completer<bool> result})>{};

  void _cancelReviewInputs() {
    _connectionEpoch++;
    for (final pending in _reviewInputs.values) {
      if (!pending.result.isCompleted) pending.result.complete(false);
    }
    _reviewInputs.clear();
  }

  void handleReviewResult(ReviewInputResult reply) {
    final pending = _reviewInputs[reply.tag];
    if (pending == null || pending.id != reply.inputId || pending.result.isCompleted) return;
    pending.result.complete(reply.accepted);
  }

  /// 리뷰는 키 입력과 달리 서버가 큐에 넣은 것까지 확인한다. 응답이 없으면 다시 보내지 않는다.
  Future<bool> reviewInput(String tag, String conversationId, String data) async {
    final send = _send;
    if (send == null || _reviewInputs.containsKey(tag) || asking(tag)) return false;
    final id = ++_reviewId;
    final result = Completer<bool>();
    _reviewInputs[tag] = (id: id, result: result);
    final count = _inputs[tag] = inputCount(tag) + 1;
    try {
      final sent = send({
        'type': 'pty.review_input',
        'session_id': tag,
        'conversation_id': conversationId,
        'input_id': id,
        'data': data,
      });
      if (!sent) return false;
      final ok = await result.future.timeout(const Duration(seconds: 3), onTimeout: () => false);
      if (!ok || _reviewInputs[tag]?.id != id) return false;
      if (inputCount(tag) == count) _trackLine(tag, data);
      return true;
    } finally {
      if (_reviewInputs[tag]?.id == id) _reviewInputs.remove(tag);
    }
  }

  final _lines = <String, _InputLine>{};
  final _inputs = <String, int>{};
  final _asking = <String>{};

  /// Esc 두 번이 입력 줄을 비우는 간격(서버 팀 허브 `DOUBLE_ESC`와 같은 값).
  static const doubleEsc = Duration(milliseconds: 800);

  /// 입력칸에 사용자가 쓰다 만 글이 있는지(M6.2 [세션에 보내기]). 모르면 false.
  bool lineDirty(String tag) => _lines[tag]?.dirty ?? false;

  /// 세션이 권한·질문 메뉴를 띄우고 있는지. 그동안 고르는 키(숫자·화살표)는 글로 치지 않는다.
  void setAsking(String tag, bool asking) => asking ? _asking.add(tag) : _asking.remove(tag);

  /// 처음 연결하거나 재연결하면 끊긴 동안 바뀐 메뉴 상태까지 맞춘다.
  void replaceAsking(Iterable<Session> sessions) {
    _asking.clear();
    for (final s in sessions) {
      if (s.isOwned && s.status.isWaiting) _asking.add(s.key);
    }
  }

  /// 세션이 메뉴를 띄우고 있는지([setAsking]).
  bool asking(String tag) => _asking.contains(tag);

  /// 그 세션에 보낸 입력 수. 두 시점 사이에 다른 입력이 있었는지 볼 때 쓴다.
  int inputCount(String tag) => _inputs[tag] ?? 0;

  void _trackLine(String tag, String data, [int? id]) {
    final line = _lines.putIfAbsent(tag, _InputLine.new);
    final effect = asking(tag) && isDialogKey(data) ? null : lineEffect(data);
    line.add(id, effect, data == '\x1b' ? _clock() : null);
  }

  /// 화면에 아무것도 오지 않을 수 있는 입력: 글자 없는 제어 키(백스페이스, Tab, Ctrl+…)와 ESC로 시작하는 키
  /// (방향키, Delete…). 빈 프롬프트에서 누르면 답이 없다. 붙여넣기와 Enter는 늘 답이 온다.
  @visibleForTesting
  static bool maySilent(String data) {
    if (data.isEmpty || data.startsWith('\x1b[200~')) return false;
    if (data.startsWith('\x1b')) return true;
    for (final c in data.codeUnits) {
      if (c == 0x0d || c == 0x0a || (c >= 0x20 && c != 0x7f)) return false;
    }
    return true;
  }

  /// 그 터미널 화면에 포커스를 옮긴다. 화면이 없으면 아무것도 하지 않는다.
  void focus(String tag) {
    for (final v in [...?_entries[tag]?.views.keys]) {
      v.focus();
    }
  }

  /// 다른 창의 폭으로 그려진 출력이 남았을 때 현재 칸에 맞춘 화면을 다시 받는다.
  /// 새 스냅샷이 도착하기 전에는 보관 출력과 화면을 지우지 않는다.
  void refreshScreen(String tag) {
    final entry = _entries[tag];
    final size = entry?.lastSize;
    if (entry == null || !entry.attached || entry.views.isEmpty || size == null) return;
    if (resize(tag, size.$1, size.$2)) {
      _send?.call({'type': 'pty.attach', 'session_id': tag});
    }
  }

  bool resize(String tag, int cols, int rows) {
    if (_isSuspended) {
      // 뗀 동안은 보내지 않고 기억만 한다. 다시 붙일 때 이 크기를 보낸다.
      (_entries[tag] ?? _suspended[tag])?.lastSize = (cols, rows);
      return false;
    }
    final entry = _entries[tag];
    if (entry != null) {
      entry.lastSize = (cols, rows);
      // 이 뒤 보관 출력은 이 크기로 그린 것이다. 화면을 다시 열 때 그 크기로 다시 그린다 (DESIGN.md 4.5).
      // 보고 있는 화면에는 넘기지 않는다: 그 화면이 이미 이 크기다.
      // 크기만 바뀌고 출력이 없었으면 앞 표시를 바꾼다: 출력 없이 크기만 여러 번 바꾸면(분할 끌기, 창 크기)
      // 0바이트 표시가 바이트 상한에 걸리지 않고 끝없이 쌓였다.
      if (entry.chunks.isNotEmpty && entry.chunks.last.isEmpty && _marks[entry.chunks.last] != null) {
        entry.chunks.removeLast();
      }
      final mark = Uint8List(0);
      _marks[mark] = [SizeMark(offset: 0, cols: cols, rows: rows)];
      entry.chunks.add(mark);
    }
    return _send?.call({'type': 'pty.resize', 'session_id': tag, 'cols': cols, 'rows': rows}) ?? false;
  }

  @visibleForTesting
  int bufferedBytes(String tag) => _entries[tag]?.size ?? 0;

  /// 보관 중인 터미널 수 (화면이 있거나 detach를 기다리는 것).
  @visibleForTesting
  int get entryCount => _entries.length;

  /// 화면이 없는 채로 [detachAfter]가 지난 터미널을 detach하고 보관 출력을 버린다.
  /// 연결이 없으면 보내지 않고 버리기만 한다(다음 연결에서는 attach한 적이 없다).
  void _sweep({bool force = false}) {
    final now = _clock();
    final last = _lastSweep;
    if (!force && last != null && now.difference(last) < detachAfter ~/ 5) return;
    _lastSweep = now;
    for (final tag in _entries.keys.toList()) {
      final entry = _entries[tag]!;
      final idle = entry.idleSince;
      if (idle == null || now.difference(idle) < detachAfter) continue;
      _entries.remove(tag);
      _typedAt.remove(tag);
      _lines[tag]?.commit();
      _forgetInputLost(tag);
      if (entry.attached && (_send?.call({'type': 'pty.detach', 'session_id': tag}) ?? false)) {
        _detached.add(tag);
        // 다시 열지 않는 세션의 tag가 끝없이 쌓이지 않게 오래된 것부터 잊는다.
        if (_detached.length > maxPending) _detached.remove(_detached.first);
      }
    }
    _pruneTags();
  }

  /// 지난 정리에서 주인이 없던 tag. 이번에도 없으면 입력 기록을 지운다.
  var _orphanTags = <String>{};

  /// 세션이 사라진 tag의 입력 기록([_lines]·[_inputs]·[_asking]·[_typedAt])을 잊는다. 주인 = 그 tag에 묶인
  /// 세션 id, 열린 터미널, 보내는 중인 리뷰. owned id 교체(옛 id 지움 → 새 id) 틈에 지우지 않게 정리 두 번
  /// 연속 주인이 없을 때만 지운다.
  void _pruneTags() {
    if (_lines.isEmpty && _inputs.isEmpty && _typedAt.isEmpty && _orphanTags.isEmpty) return;
    final owners = {..._idToTag.values, ..._entries.keys, ..._suspended.keys, ..._reviewInputs.keys};
    final orphans = {
      for (final tag in [..._lines.keys, ..._inputs.keys, ..._typedAt.keys])
        if (!owners.contains(tag)) tag,
    };
    for (final tag in orphans.intersection(_orphanTags)) {
      _lines.remove(tag);
      _inputs.remove(tag);
      _asking.remove(tag);
      _typedAt.remove(tag);
    }
    _orphanTags = orphans.difference(_orphanTags);
  }

  @visibleForTesting
  int get tagStateCount => _lines.length + _inputs.length + _typedAt.length;

  void _attach(String tag, _Entry entry) {
    final send = _send;
    if (send == null || _isSuspended) return;
    entry.attached = send({'type': 'pty.attach', 'session_id': tag});
    final size = entry.lastSize;
    if (entry.attached && size != null) {
      send({'type': 'pty.resize', 'session_id': tag, 'cols': size.$1, 'rows': size.$2});
    }
  }

  void _clear(String tag) {
    final entry = _entries[tag];
    if (entry == null) return;
    entry.waitingForOutput = false;
    entry.chunks.clear();
    entry.size = 0;
    for (final feed in entry.views.values.toList()) {
      feed.clear(); // 아직 넘기지 않은 옛 조각을 지운 화면에 그리지 않는다.
      feed.view.reset();
    }
  }

  void _append(String tag, Uint8List bytes) {
    final entry = _entries[tag];
    if (entry == null) return;
    if (bytes.isEmpty && _marks[bytes] == null) return;
    entry.chunks.add(bytes);
    entry.size += bytes.length;
    SizeMark? dropped;
    while (entry.size > maxBuffer && entry.chunks.length > 1) {
      final old = entry.chunks.removeFirst();
      entry.size -= old.length;
      dropped = _marks[old]?.last ?? dropped;
    }
    // 잘려 나간 구간의 마지막 크기가 남은 출력 맨 앞 시점의 크기다.
    if (dropped != null) {
      final start = Uint8List(0);
      _marks[start] = [SizeMark(offset: 0, cols: dropped.cols, rows: dropped.rows)];
      entry.chunks.addFirst(start);
    }
    if (entry.views.isEmpty) return;
    if (entry.views.length == 1) {
      entry.views.values.first.add(bytes);
    } else {
      for (final feed in entry.views.values.toList()) {
        feed.add(bytes);
      }
    }
    if (entry.waitingForOutput && !syncMarkerOnly(bytes)) entry.waitingForOutput = false;
  }

  /// 보관 중인 조각 수(크기 표시 포함, 테스트).
  @visibleForTesting
  int bufferedChunks(String tag) => _entries[tag]?.chunks.length ?? 0;

  /// 아직 화면에 넘기지 않은 조각 수 (테스트).
  @visibleForTesting
  int queuedChunks(String tag) => _entries[tag]?.views.values.fold<int>(0, (n, f) => n + f.queuedChunks) ?? 0;
}
