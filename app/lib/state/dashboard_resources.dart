import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../notify/desktop_shell.dart';

typedef Utilization = ({double? cpu, double? gpu});

/// 앱 프로세스 한 개의 사용률. 측정하지 못한 항목은 0으로 표시하지 않는다.
Future<Utilization> sampleUtilization() async {
  const channel = MethodChannel(ChannelDesktopShell.channelName);
  const unknown = (cpu: null, gpu: null);
  if (!Platform.isWindows && !Platform.isMacOS) return unknown;
  try {
    Object? result = await channel.invokeMethod<Object>('dashboardSample');
    for (var i = 0; result == false && i < 10; i++) {
      await Future<void>.delayed(Duration(milliseconds: i == 0 ? 670 : 150));
      result = await channel.invokeMethod<Object>('dashboardPoll');
    }
    double? percent(int n) => n >= 0 && n <= 1000 ? n / 10 : null;
    if (result case [final int cpu, final int gpu]) {
      return (cpu: percent(cpu), gpu: percent(gpu));
    }
  } on MissingPluginException {
    return unknown;
  } on PlatformException {
    return unknown;
  }
  return unknown;
}

/// 한 번에 한 요청. 화면이 사라진 뒤 도착한 표본은 버린다.
class DashboardResources extends ChangeNotifier {
  DashboardResources({this.read = sampleUtilization, required this.readMemory});
  final Future<Utilization> Function() read;
  final Future<(int, int?)> Function() readMemory;
  final _clock = Stopwatch()..start();
  final history = <({Duration at, Utilization value, int memory})>[];
  (int, int?)? memory;
  Utilization current = (cpu: null, gpu: null);
  Duration interval = const Duration(seconds: 5);
  bool sampled = false;
  bool live = false;
  bool _busy = false;
  bool _closed = false;
  int _epoch = 0;
  Timer? _timer;

  void setLive(bool enabled) {
    if (_closed || enabled == live) return;
    live = enabled;
    _timer?.cancel();
    history.clear();
    if (enabled) {
      measure();
    } else {
      _epoch++;
    }
    notifyListeners();
  }

  void hide() {
    if (live) {
      setLive(false);
    } else {
      _epoch++;
    }
  }

  Future<void> measure() async {
    if (_closed || _busy) return;
    _timer?.cancel();
    _busy = true;
    final epoch = _epoch;
    final start = _clock.elapsed;
    try {
      final value = await read();
      if (_closed || epoch != _epoch) return;
      // 단발 새로고침은 이미 관리 패널에서 메모리를 읽는다.
      final mem = live ? await readMemory() : null;
      if (_closed || epoch != _epoch) return;
      memory = mem;
      sampled = true;
      current = value;
      if (live && mem != null) {
        final now = _clock.elapsed;
        history.removeWhere((e) => now - e.at > const Duration(minutes: 1));
        history.add((at: now, value: value, memory: mem.$1 + (mem.$2 ?? 0)));
      }
      notifyListeners();
    } finally {
      _busy = false;
      if (!_closed && live) {
        final remaining = interval - (_clock.elapsed - start);
        _timer = Timer(remaining.isNegative ? interval : remaining, measure);
      }
    }
  }

  @override
  void dispose() {
    _closed = true;
    _timer?.cancel();
    super.dispose();
  }
}
