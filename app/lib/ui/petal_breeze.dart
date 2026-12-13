// 한 번의 바람이 지나가면 다음 바람까지 그리기 타이머를 두지 않는다.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';
import 'beat.dart';
import 'frame_cost.dart';

class PetalBreeze extends StatefulWidget {
  const PetalBreeze({super.key});

  @override
  State<PetalBreeze> createState() => _PetalBreezeState();
}

class _PetalBreezeState extends State<PetalBreeze> with WidgetsBindingObserver {
  final _random = math.Random();
  // 음수인 동안은 다음 바람까지 대기한다. 이때는 화면을 갱신하지 않는다.
  int _ticks = 0;
  int _ms = 0;
  List<_Petal> _petals = const [];
  bool _running = false;
  bool _enabled = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _enabled = TickerMode.valuesOf(context).enabled;
    _sync(WidgetsBinding.instance.lifecycleState);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() => _sync(state));
  }

  void _sync(AppLifecycleState? state) {
    final run = _enabled && (state == null || state == AppLifecycleState.resumed);
    if (run == _running) return;
    _running = run;
    if (run) {
      Beat.add(_tick);
      if (!Beat.idle) _scatter();
    } else {
      Beat.remove(_tick);
      _petals = const [];
    }
  }

  void _scatter() {
    final start = .12 + _random.nextDouble() * .37;
    final drift = .16 + _random.nextDouble() * .13;
    _ticks = 0;
    _ms = 0;
    _petals = List.generate(
      3 + _random.nextInt(2),
      (i) => _Petal(
        start: start + .051 * i + _random.nextDouble() * .03,
        drift: drift,
        phase: _random.nextDouble() * math.pi * 2,
        scale: .63 + _random.nextDouble() * .42,
        end: .79 + _random.nextDouble() * .23,
        delay: i * 380,
        duration: 9300 + _random.nextInt(2401),
      ),
    );
  }

  void _tick(int beat) {
    if (Beat.idle) {
      _ticks = 0;
      if (_petals.isNotEmpty) setState(() => _petals = const []);
      return;
    }
    if (++_ticks < 0) return;
    if (beat % (FrameCost.heavy ? 2 * Beat.slow : Beat.slow) != 0) return;
    if (_petals.isEmpty) {
      setState(_scatter);
      return;
    }
    setState(() {
      _ms = _ticks * 1000 ~/ Beat.perSecond;
      if (_petals.every((p) => _ms >= p.delay + p.duration)) {
        _petals = const [];
        _ticks = -(14 + _random.nextInt(13)) * Beat.perSecond;
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    Beat.remove(_tick);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_petals.isEmpty) return const SizedBox.shrink();
    final ink = context.pal.petalInk;
    return LayoutBuilder(
      builder: (_, box) => Stack(
        clipBehavior: Clip.hardEdge,
        children: [for (var i = 0; i < _petals.length; i++) _petals[i].build(box.biggest, _ms, i, ink)],
      ),
    );
  }
}

class _Petal {
  const _Petal({
    required this.start,
    required this.drift,
    required this.phase,
    required this.scale,
    required this.end,
    required this.delay,
    required this.duration,
  });
  final double start, drift, phase, scale, end;
  final int delay, duration;

  Widget build(Size size, int ms, int index, Color ink) {
    final t = ((ms - delay) / duration).clamp(0.0, 1.0);
    final a = t * math.pi * 2;
    final x = start + drift * (t + .09 * math.sin(a)) + .029 * math.sin(1.75 * a + phase);
    final y = .025 + (end - .025) * t + .017 * math.sin(2 * a + phase);
    final tilt = math.cos(phase + a * 1.55);
    final fade = math.min(1.0, math.min(t * 12, (1 - t) * 7));
    // 글자가 많은 가운데에서는 옅게, 위아래 여백에서는 선명하게.
    final space = math.max((y - .62) / .106, 1 - (y - .117).abs() / .076).clamp(0.0, 1.0);
    final alpha = (.22 + .41 * space) * fade * (.55 + scale * .48) * (tilt < 0 ? .8 : 1);
    return Transform.translate(
      offset: Offset(size.width * x - 14, size.height * y - 11),
      child: Transform.rotate(
        angle: phase + (index.isEven ? -a : a) + .8 * math.sin(2 * a + phase),
        child: Transform.scale(
          scaleX: scale,
          scaleY: scale * (.24 + .76 * tilt.abs()),
          child: Opacity(
            opacity: alpha,
            child: RepaintBoundary(
              child: CustomPaint(
                key: ValueKey('hanji-petal-$index'),
                size: const Size(28, 22),
                painter: _PetalPainter(ink),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PetalPainter extends CustomPainter {
  const _PetalPainter(this.ink);
  final Color ink;
  @override
  void paint(Canvas canvas, Size size) {
    final leaf = Path()
      ..moveTo(2, 13)
      ..cubicTo(7, 10, 8, 2, 17, 2)
      ..quadraticBezierTo(23, 1, 23, 5)
      ..quadraticBezierTo(30, 6, 23, 14)
      ..quadraticBezierTo(18, 22, 2, 13);
    canvas.drawPath(
      leaf,
      Paint()
        ..shader = LinearGradient(
          colors: [Color.lerp(ink, const Color(0xFF862645), .48)!, ink, Color.lerp(ink, const Color(0xFFFFEDEB), .4)!],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      Path()
        ..moveTo(3, 13)
        ..quadraticBezierTo(15, 10, 22, 5)
        ..moveTo(7, 13)
        ..quadraticBezierTo(16, 15, 22, 11),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = .65
        ..color = const Color(0x7794435C),
    );
  }

  @override
  bool shouldRepaint(_PetalPainter old) => old.ink != ink;
}
