// 탭을 바꿔 터미널 칸이 사라져도 최근 탭 몇 개의 터미널은 붙여 둔다 (렉 개선 2026-12-08, 사용자 결정).
// 다시 열 때 서버가 그려 둔 화면(최대 1 MiB)을 처음부터 다시 그리지 않는다. 대신 숨은 탭도 출력을 받아 그린다.

import 'dart:async';
import 'dart:convert' show ByteConversionSink;

import 'package:flutter/foundation.dart';

import '../api/pty.dart';
import '../diag/diag_recorder.dart';
import '../settings/app_settings.dart' show PerformanceMode, terminalScrollbackDefault;
import 'terminal_faint.dart';

/// 허브에 붙는 화면. 칸이 있으면 칸에 넘기고, 없으면(숨은 탭) 남겨 둔 터미널에 바로 쓴다.
class TerminalRelay implements PtyView {
  TerminalRelay(this.target);

  /// 지금 보이는 칸. null이면 숨은 탭이다.
  PtyView? target;

  /// 숨은 탭일 때 쓸 디코더(칸이 넘겨준다).
  ByteConversionSink? _hidden;
  int _hiddenBytes = 0;

  /// 숨은 탭이 다시 그려야 할 일(다시 연결)을 만났다. 남겨 둔 터미널을 버린다.
  VoidCallback? onStale;

  /// 숨긴다: 출력은 [decoder]로 터미널에 바로 쓴다. 다시 그려야 할 일을 만나면 [stale].
  void hide(ByteConversionSink decoder, VoidCallback stale) {
    target = null;
    _hiddenBytes = 0;
    _hidden = decoder;
    onStale = stale;
  }

  /// 다시 보인다: 출력을 [view]에 넘긴다.
  void show(PtyView view) {
    _hidden = null;
    onStale = null;
    target = view;
  }

  @override
  void write(Uint8List data) {
    final t = target;
    if (t != null) {
      diag.cause(DiagCause.term);
      t.write(data);
    } else {
      // 숨은 동안 화면 복원 한 벌만큼 처리했다면 탭을 다시 열 때 최신 상태로 복원한다.
      _hiddenBytes += data.length;
      if (_hiddenBytes >= 1024 * 1024) {
        onStale?.call();
      } else {
        _hidden?.add(data);
      }
    }
  }

  @override
  void reset() {
    final t = target;
    if (t != null) {
      t.reset();
    } else {
      onStale?.call();
    }
  }

  @override
  void focus() => target?.focus();

  @override
  void replaySize(int cols, int rows) {
    final t = target;
    if (t != null) {
      t.replaySize(cols, rows);
    } else {
      onStale?.call();
    }
  }

  @override
  void replayDone() => target?.replayDone();
}

/// 숨은 탭 하나: 터미널, 이어 쓰는 디코더, 허브 구독.
class KeptTerminal {
  KeptTerminal({required this.terminal, required this.decoder, required this.relay, required this.unsubscribe});
  final FaintTerminal terminal;
  final ByteConversionSink decoder;
  final TerminalRelay relay;
  final VoidCallback unsubscribe;
}

/// 허브마다 숨은 탭을 최근 순으로 [capacity]개까지.
class TerminalKeep {
  TerminalKeep._(this._hub);
  final PtyHub _hub;

  static final _byHub = Expando<TerminalKeep>('terminal keep');

  static TerminalKeep of(PtyHub hub) => _byHub[hub] ??= TerminalKeep._(hub);

  /// 붙여 둘 숨은 탭 수(성능 모드). 탭 하나에 수 MB(스크롤백), 출력이 많을 때 CPU를 조금 더 쓴다.
  int _capacity = PerformanceMode.balanced.keep;

  set capacity(int value) {
    if (value == _capacity) return;
    final before = capacity;
    _capacity = value;
    _capacityMoved(before);
  }

  /// 터미널 스크롤백 줄 수(설정). 바꾸면 남겨 둔 터미널에도 그 자리에서 적용한다.
  int _scrollback = terminalScrollbackDefault;
  int get scrollback => _scrollback;

  set scrollback(int lines) {
    if (lines == _scrollback) return;
    final before = capacity;
    _scrollback = lines;
    _capacityMoved(before); // 뗄 것부터 뗀다.
    for (final k in _kept.values) {
      k.terminal.scrollback = lines;
    }
  }

  void _capacityMoved(int before) {
    _trim();
    if (capacity != before) capacityChanged.value++;
  }

  /// [capacity]가 바뀌었다. 칸 뒤에 붙여 둔 탭 수도 줄이거나 늘린다.
  final capacityChanged = ValueNotifier<int>(0);

  void _trim() {
    while (_kept.length > capacity) {
      _drop(_kept.keys.first);
    }
  }

  /// 탭이 열려 있는 tag. null이면 아무 tag나 남긴다(테스트·처음).
  bool Function(String tag)? isOpen;

  final _kept = <String, KeptTerminal>{}; // 뒤가 최근

  /// 크게 보기에서 본 탭 key, 뒤가 최근. 화면 뒤 선반([WarmShelf])이 무엇을 붙여 둘지 고른다.
  final _seen = <String>[];

  void sawTab(String key) => _seen
    ..remove(key)
    ..add(key);

  /// [visible]이 아닌 최근 탭 중 붙여 둘 [capacity]개.
  List<String> recentHidden(Iterable<String> visible) {
    final hidden = [for (final k in _seen) if (!visible.contains(k) && !isExpired(k)) k];
    return hidden.length > capacity ? hidden.sublist(hidden.length - capacity) : hidden;
  }

  /// 선반이 이번 빌드에 칸으로 돌려보낸 탭. 같은 프레임에 칸이 가져가 이어서 붙여 둔다.
  Set<String> handoff = const {};

  @visibleForTesting
  Iterable<String> get keptTags => _kept.keys;

  /// 칸이 사라질 때. 남기면 true(구독은 그대로 둔다), 아니면 false(칸이 직접 뗀다).
  bool keep(String tag, KeptTerminal k) {
    if (!(isOpen?.call(tag) ?? true) || _expired.contains(tag)) return false;
    _drop(tag);
    k.relay.hide(k.decoder, () => _drop(tag));
    // 숨은 동안 키 입력은 없다. 터미널이 스스로 내는 응답(커서 위치 질의 등)은 그대로 보낸다.
    k.terminal.onOutput = (data) => _hub.reply(tag, data);
    k.terminal.onResize = null;
    _kept[tag] = k;
    _trim();
    hidden(tag); // 칸 뒤에 숨어 있던 탭이면 그때부터 잰다.
    return true;
  }

  /// 칸이 다시 열릴 때. 남겨 둔 것이 있으면 꺼내 준다(구독째로).
  KeptTerminal? take(String tag) {
    _expired.remove(tag);
    final k = _kept.remove(tag);
    if (k == null) return null;
    k.relay
      .._hidden = null
      ..onStale = null;
    return k;
  }

  /// 붙여 둘 숨은 탭 수(칸마다 화면 뒤에 붙여 두는 탭 수도 이 값을 따른다). 스크롤백이 기본보다 길면
  /// 줄 수 × 탭 수가 기본 스크롤백일 때와 비슷하게 줄인다(최소 1). 50k 줄이면 터미널 하나가 100MB 가깝다.
  int get capacity => capacityFor(_capacity, _scrollback);

  /// 성능 모드의 [keep]개를 [scrollback] 줄에 맞춰 줄인 수. 설정 화면 안내도 이 값을 보인다.
  static int capacityFor(int keep, int scrollback) =>
      (keep * terminalScrollbackDefault ~/ scrollback).clamp(1, keep < 1 ? 1 : keep);

  /// 탭이 닫힌 tag를 뗀다.
  void retain(bool Function(String tag) open) {
    for (final tag in _kept.keys.where((t) => !open(t)).toList()) {
      _drop(tag);
    }
    _expired.removeWhere((t) => !open(t));
    _seen.removeWhere((t) => !open(t));
    _hiddenAt.removeWhere((t, _) => !open(t));
  }

  /// 숨은 채 이만큼 지난 탭은 터미널(스크롤백)과 구독을 버린다. 다시 열면 서버 화면을 새로 받는다(orca와 같다).
  static const hiddenFor = Duration(minutes: 15);

  /// [hiddenFor]가 지나 버린 tag. 다시 열 때([take])까지는 남기지 않는다.
  final _expired = <String>{};

  /// [hiddenFor]가 지났다: 남겨 둔 것을 버리고, 칸이 사라져도 남기지 않는다.
  void expire(String tag) {
    _hiddenAt.remove(tag);
    _expired.add(tag);
    _drop(tag);
  }

  /// 숨은 시간을 재는 시계. 테스트는 가짜 시계로 바꾼다.
  @visibleForTesting
  static DateTime Function() now = DateTime.now;

  /// 숨긴 때. 칸 뒤에 붙여 둔 탭([hidden])과 칸이 사라져 남겨 둔 탭([keep]) 모두 여기서 잰다.
  /// 칸(크게 보기)이 사라져도 시계는 이어 간다.
  final _hiddenAt = <String, DateTime>{};

  /// 가장 먼저 숨긴 탭의 [hiddenFor]가 지날 때 한 번 울린다.
  Timer? _timer;

  /// 시계를 돌릴 수 있는 동안 1 이상([attach]). 앱 화면이 사라지면 멈춘다.
  int _owners = 0;

  /// [hiddenFor]가 지나 탭을 버렸다. 칸이 붙여 둔 화면을 뗀다.
  final expired = ValueNotifier<int>(0);

  /// 앱 화면이 시계를 돌린다. 돌려준 함수로 멈춘다.
  VoidCallback attach() {
    _owners++;
    _schedule();
    var done = false;
    return () {
      if (done) return;
      done = true;
      if (--_owners == 0) {
        _timer?.cancel();
        _timer = null;
      }
    };
  }

  /// 탭이 숨었다. 이미 숨어 있던 탭이면 처음 숨긴 때를 그대로 둔다.
  void hidden(String tag) {
    if (_expired.contains(tag) || _hiddenAt.containsKey(tag)) return;
    _hiddenAt[tag] = now();
    if (_timer == null) _schedule();
  }

  /// 탭이 보인다: 시계를 멈추고, 그 사이 지나 버렸어도([expire]) 다시 남길 수 있게 한다.
  void shown(String tag) {
    _expired.remove(tag);
    _hiddenAt.remove(tag);
    if (_hiddenAt.isEmpty) {
      _timer?.cancel();
      _timer = null;
    }
  }

  void _schedule() {
    _timer?.cancel();
    _timer = null;
    if (_owners == 0 || _hiddenAt.isEmpty) return;
    final first = _hiddenAt.values.reduce((a, b) => a.isBefore(b) ? a : b);
    final wait = first.add(hiddenFor).difference(now());
    _timer = Timer(wait.isNegative ? Duration.zero : wait, _expireDue);
  }

  void _expireDue() {
    _timer = null;
    final t = now();
    final due = [
      for (final e in _hiddenAt.entries)
        if (!t.isBefore(e.value.add(hiddenFor))) e.key,
    ];
    due.forEach(expire);
    if (due.isNotEmpty) expired.value++;
    _schedule();
  }

  bool isExpired(String tag) => _expired.contains(tag);

  void _drop(String tag) {
    final k = _kept.remove(tag);
    if (k == null) return;
    k.relay
      ..onStale = null
      .._hidden = null;
    k.unsubscribe();
  }
}
