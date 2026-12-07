// 창 한 장을 그리는 비용(GPU raster). Windows(Impeller)는 펫이 한 장 바뀔 때도 창 전체를 다시 그려서,
// 그 비용이 큰 PC(회사 PC 진단: 평균 8~14ms, 16ms 넘는 프레임 12~24%)에서만 펫 장 수를 줄인다.
// 빠른 PC는 그대로 초당 12장(초당 8장은 버벅여 보였다, DESIGN.md 13장 2026-12-02).
// 평균은 프레임마다 조금씩 따라가고(튀는 몇 장에 흔들리지 않게), 들어갈 때와 나올 때 문턱을 달리한다.

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

abstract final class FrameCost {
  /// 평균이 이보다 길면 무겁다.
  static const heavyOverUs = 6000;

  /// 무거운 동안은 평균이 이보다 짧아야 가볍다.
  static const lightUnderUs = 4000;

  /// 한 장이 평균에 주는 몫(1/32)과 한 장 값의 상한(두 프레임): 시작·창 크기 바꾸기의 몇 장으로 바뀌지 않게.
  static const _weight = 32;
  static const _capUs = 33000;

  static double _avgUs = 0;
  static bool _heavy = false;
  static bool _started = false;

  /// 지금 그리기가 무거운 PC로 보는지.
  static bool get heavy => _heavy;

  /// 앱 시작 때 한 번. 엔진이 프레임 시간을 묶어서(약 1초마다) 알려 준다.
  static void start() {
    if (_started) return;
    _started = true;
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }

  static void _onTimings(List<FrameTiming> timings) {
    for (final t in timings) {
      record(t.rasterDuration);
    }
  }

  @visibleForTesting
  static void record(Duration raster) {
    final us = raster.inMicroseconds.clamp(0, _capUs);
    _avgUs += (us - _avgUs) / _weight;
    if (_heavy) {
      if (_avgUs < lightUnderUs) _heavy = false;
    } else if (_avgUs > heavyOverUs) {
      _heavy = true;
    }
  }

  @visibleForTesting
  static void debugReset() {
    _avgUs = 0;
    _heavy = false;
  }

  @visibleForTesting
  static set debugHeavy(bool value) => _heavy = value;
}
