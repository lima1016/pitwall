// 끊어 그리는 움직임(불러오는 중 고리, 펫, "N초" 표시)이 같이 듣는 박자 하나. orca의 shared-animation-clock과 같은 생각.
// Windows Flutter는 프레임마다 창 전체를 다시 그리므로, 시계가 따로 돌면 위상이 어긋나 시계 수만큼 더 자주 그린다
// (2026-12-05 측정: 고리 초당 12번 + 펫 15장 → 창 전체를 초당 약 25번). 한 박자에 모두 움직이면 한 프레임으로 모인다.
// 마우스·키보드 입력이 [Beat.idleAfter] 동안 없으면 박자가 쉬고(자리를 비운 동안 다시 그리지 않음), 입력이 오면 다시 뛴다.
// 듣는 것이 없다가 처음 생기면(새로 작업 중이 된 세션 등) 그때부터 다시 센다.
// 세션 상태는 돌지 않는 아이콘이라(#236) 사용 중 박자를 계속 쓰는 것은 펫과 무궁화 꽃잎이다.
// 박자는 초당 24번: 움직이는 펫만 매 박자 그리고, 고리·쉬는 펫은 [slow]박자마다(초당 12번) 같은 프레임에 모인다.
// 개발자 탭에서 끌 수 있다([Beat.off]): 같은 작업을 켜고·끄고 진단 기록해 박자가 그리기에 드는 몫을 잰다. 저장하지 않는다.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';

import '../diag/diag_recorder.dart';

abstract final class Beat {
  /// 초당 박자 수. 움직이는 펫이 이만큼 그린다.
  static const perSecond = 24;

  /// 고리·쉬는 펫은 이만큼 박자마다(초당 12번, orca 고리와 같다). 짝수 박자라 펫과 같은 프레임에 모인다.
  static const slow = 2;
  static const interval = Duration(microseconds: 1000000 ~/ perSecond);

  /// 입력이 이만큼 없으면 일반 박자는 쉬고 보이는 펫만 느리게 그린다.
  static Duration idleAfter = const Duration(seconds: 30);
  static int get _idleBeats => idleAfter.inSeconds * perSecond;

  static final _listeners = <void Function(int beat)>{};
  static List<void Function(int)>? _snapshot;
  static final _pending = <void Function()>[];

  /// 이미 돌고 있는 고리·펫의 느린 박자에만 합류한다. 출력 때문에 박자를 새로 시작하지 않는다.
  static void onSlowFrame(void Function() callback) {
    if (_timer != null) _pending.add(callback);
  }

  static Timer? _timer;
  static Timer? _idleTimer;
  static final _idleListeners = <void Function(int)>{};
  static int _beat = 0;
  static int _quiet = 0;
  static bool _pointerRoute = false;
  static bool _off = false;

  /// 꺼져 있으면 듣는 것이 있어도 뛰지 않는다(고리·펫이 그 자리에 멈춤).
  static bool get off => _off;
  static set off(bool value) {
    if (_off == value) return;
    _off = value;
    if (value) {
      _stop();
    } else {
      input();
    }
  }

  /// 마지막 박자에서 장식을 정리할 수 있게 한다.
  static bool get idle => _quiet >= _idleBeats;

  /// 박자가 뛰는 중인지(테스트용).
  @visibleForTesting
  static bool get debugRunning => _timer != null;

  @visibleForTesting
  static int get debugListeners => _listeners.length;

  /// [listener]를 박자마다 부른다. 인자는 지금까지의 박자 수(나눠서 더 느린 간격을 만든다).
  static void add(void Function(int beat) listener, {bool keepAlive = false}) {
    if (keepAlive) _idleListeners.add(listener);
    if (_listeners.isEmpty) {
      _quiet = 0;
      _watchInput();
    }
    if (_listeners.add(listener)) _snapshot = null;
    _start();
  }

  static void remove(void Function(int beat) listener) {
    _idleListeners.remove(listener);
    if (_idleListeners.isEmpty) {
      _idleTimer?.cancel();
      _idleTimer = null;
    }
    if (_listeners.remove(listener)) _snapshot = null;
    if (_listeners.isEmpty) _stop();
  }

  /// 사용자 입력이 있었다. 쉬던 박자를 다시 뛰게 한다.
  static void input() {
    _quiet = 0;
    _start();
  }

  static void _start() {
    if (_off || _timer != null || _listeners.isEmpty) return;
    if (idle) {
      if (_idleListeners.isNotEmpty) {
        _idleTimer ??= Timer.periodic(const Duration(milliseconds: 250), (_) {
          _beat += 6;
          for (final listener in _idleListeners.toList()) {
            if (_idleListeners.contains(listener)) listener(_beat);
          }
        });
      }
      return;
    }
    _idleTimer?.cancel();
    _idleTimer = null;
    _timer = Timer.periodic(interval, (_) {
      _beat++;
      _quiet++;
      diag.beat();
      if (_pending.isNotEmpty && _beat % slow == 0) {
        final callbacks = _pending.toList();
        _pending.clear();
        for (final callback in callbacks) {
          callback();
        }
      }
      // 콜백 안에서 구독을 바꿀 수 있다. 구독자가 그대로면 같은 목록을 쓴다.
      final listeners = _snapshot ??= _listeners.toList(growable: false);
      for (final l in listeners) {
        if (_listeners.contains(l)) l(_beat);
      }
      if (idle) {
        _stop();
        _start();
      }
    });
  }

  static void _stop() {
    _idleTimer?.cancel();
    _idleTimer = null;
    _pending.clear();
    _timer?.cancel();
    _timer = null;
  }

  /// 키 처리기는 듣는 것이 처음 생길 때마다 다시 건다(같은 함수라 겹치지 않는다).
  static void _watchInput() {
    // 마우스 움직임(hover)도 전역 경로로 온다. 키는 소비하지 않고 보기만 한다.
    if (!_pointerRoute) {
      _pointerRoute = true;
      GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    }
    HardwareKeyboard.instance.removeHandler(_onKey);
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  static void _onPointer(PointerEvent _) => input();

  static bool _onKey(KeyEvent _) {
    input();
    return false;
  }
}
