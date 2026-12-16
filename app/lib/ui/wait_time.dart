// 대기(`needs_permission`/`needs_input`) 세션이 사용자를 기다린 시간: "방금", "3분", "1시간 5분".
// 줄마다 타이머를 두지 않고, 대기 줄이 하나라도 화면에 있을 때만 도는 30초 시계 하나를 같이 듣는다.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../diag/diag_recorder.dart';
import '../i18n/strings.dart';
import '../state/inbox.dart';

class WaitTime extends StatefulWidget {
  const WaitTime({super.key, required this.session, this.clock, this.style});
  final Session session;

  /// 지금 시각. 테스트에서 바꿔 끼운다.
  final DateTime Function()? clock;
  final TextStyle? style;

  /// 공유 시계를 듣는 줄 수(테스트용).
  @visibleForTesting
  static int get debugListeners => _WaitClock._listeners.length;

  /// 공유 시계가 도는 중인지(테스트용).
  @visibleForTesting
  static bool get debugRunning => _WaitClock._timer != null;

  @override
  State<WaitTime> createState() => _WaitTimeState();
}

class _WaitTimeState extends State<WaitTime> {
  bool _listening = false;

  void _tick() {
    if (mounted) setState(() {});
  }

  void _listen(bool on) {
    if (on == _listening) return;
    _listening = on;
    on ? _WaitClock.add(_tick) : _WaitClock.remove(_tick);
  }

  @override
  void dispose() {
    _listen(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    final since = waitingSince(s);
    final show = s.status.isWaiting && since != null;
    _listen(show);
    if (!show) return const SizedBox.shrink();
    final now = (widget.clock ?? DateTime.now)();
    return Text(L.waitFor(now.difference(since)), maxLines: 1, softWrap: false, style: widget.style);
  }
}

abstract final class _WaitClock {
  static const period = Duration(seconds: 30);
  static final _listeners = <VoidCallback>{};
  static Timer? _timer;

  static void add(VoidCallback l) {
    _listeners.add(l);
    _timer ??= Timer.periodic(period, (_) {
      diag.cause(DiagCause.clock);
      for (final l in [..._listeners]) {
        l();
      }
    });
  }

  static void remove(VoidCallback l) {
    _listeners.remove(l);
    if (_listeners.isEmpty) {
      _timer?.cancel();
      _timer = null;
    }
  }
}
