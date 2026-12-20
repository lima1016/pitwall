// 탭을 바꿔 터미널 칸이 사라져도 최근 탭 몇 개의 터미널은 붙여 둔다 (렉 개선 2026-12-08, 사용자 결정).
// 다시 열 때 서버가 그려 둔 화면(최대 1 MiB)을 처음부터 다시 그리지 않는다. 대신 숨은 탭도 출력을 받아 그린다.

import 'dart:convert' show ByteConversionSink;

import 'package:flutter/foundation.dart';

import '../api/pty.dart';
import '../diag/diag_recorder.dart';
import '../settings/app_settings.dart' show PerformanceMode;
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

  /// 붙여 둘 숨은 탭 수. 탭 하나에 수 MB(스크롤백), 출력이 많을 때 CPU를 조금 더 쓴다.
  int _capacity = PerformanceMode.balanced.keep;

  set capacity(int value) {
    if (value == _capacity) return;
    _capacity = value;
    _trim();
    capacityChanged.value++;
  }

  /// [capacity]가 바뀌었다. 칸 뒤에 붙여 둔 탭 수도 줄이거나 늘린다.
  final capacityChanged = ValueNotifier<int>(0);

  void _trim() {
    while (_kept.length > _capacity) {
      _drop(_kept.keys.first);
    }
  }

  /// 탭이 열려 있는 tag. null이면 아무 tag나 남긴다(테스트·처음).
  bool Function(String tag)? isOpen;

  final _kept = <String, KeptTerminal>{}; // 뒤가 최근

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

  /// 붙여 둘 숨은 탭 수(칸마다 화면 뒤에 붙여 두는 탭 수도 이 값을 따른다).
  int get capacity => _capacity;

  /// 탭이 닫힌 tag를 뗀다.
  void retain(bool Function(String tag) open) {
    for (final tag in _kept.keys.where((t) => !open(t)).toList()) {
      _drop(tag);
    }
    _expired.removeWhere((t) => !open(t));
  }

  /// 숨은 채 이만큼 지난 탭은 터미널(스크롤백)과 구독을 버린다. 다시 열면 서버 화면을 새로 받는다(orca와 같다).
  static const hiddenFor = Duration(minutes: 15);

  /// [hiddenFor]가 지나 버린 tag. 다시 열 때([take])까지는 남기지 않는다.
  final _expired = <String>{};

  /// [hiddenFor]가 지났다: 남겨 둔 것을 버리고, 칸이 사라져도 남기지 않는다.
  void expire(String tag) {
    _expired.add(tag);
    _drop(tag);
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
