// 숲 테마의 시간대. PC 시계의 시각만 본다(위치·해 뜨는 시각은 쓰지 않는다).
// 경계 시각에 타이머를 하나만 걸어 두고, 깨면 그때 시각으로 다시 고른다(절전 복귀에도 맞는다).

import 'dart:async';

import 'package:flutter/foundation.dart';

enum DayPhase {
  dawn,
  day,
  dusk,
  night;

  /// 경계 시각(시): 새벽 5, 낮 8, 저녁 17, 밤 20.
  static const _starts = [(5, DayPhase.dawn), (8, DayPhase.day), (17, DayPhase.dusk), (20, DayPhase.night)];

  static DayPhase at(DateTime t) {
    var phase = DayPhase.night;
    for (final (h, p) in _starts) {
      if (t.hour >= h) phase = p;
    }
    return phase;
  }

  /// [t] 다음에 오는 첫 경계 시각.
  static DateTime nextChange(DateTime t) {
    for (final (h, _) in _starts) {
      final b = DateTime(t.year, t.month, t.day, h);
      if (b.isAfter(t)) return b;
    }
    return DateTime(t.year, t.month, t.day + 1, _starts.first.$1);
  }
}

/// 지금 시간대. 바뀔 때만 알린다.
class DayClock extends ChangeNotifier {
  DayClock({DateTime Function()? now}) : _now = now ?? DateTime.now, _fixed = false {
    _phase = DayPhase.at(_now());
    _schedule();
  }

  /// 시계를 보지 않고 [phase]에 머문다(테스트, 미리보기). [set]으로만 바뀐다.
  DayClock.fixed(DayPhase phase) : _now = DateTime.now, _fixed = true, _phase = phase;

  final DateTime Function() _now;
  final bool _fixed;
  late DayPhase _phase;
  Timer? _timer;

  DayPhase get phase => _phase;

  void set(DayPhase p) {
    if (p == _phase) return;
    _phase = p;
    notifyListeners();
  }

  void _schedule() {
    if (_fixed) return;
    final now = _now();
    _timer = Timer(DayPhase.nextChange(now).difference(now), () {
      set(DayPhase.at(_now()));
      _schedule();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
