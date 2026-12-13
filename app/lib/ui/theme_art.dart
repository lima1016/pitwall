// 테마 바탕 층. 창 맨 아래 층에 그려서 사이드바 경계에 잘리지 않는다.
// 이 층이 사이드바 바탕(panel)도 칠하므로, 바탕 층이 있는 테마에서는 사이드바 틀이 바탕을 칠하지 않는다.
// - 무궁화: 왼쪽 아래 무궁화 그림(사이드바를 펼쳤을 때만).
// - 그랑프리: 시간대별 해안 서킷. 창 아래에 차체가 보이도록 원화의 비율을 유지한다.
// - 숲: 창 아래 전체 산·숲 + 시간대 하늘(낮은 위가 밝게, 밤은 별, 라이트 밤은 위가 어둡게).
//   움직이지 않는 그림이다. 시간대가 바뀔 때(하루 네 번)와 창 크기가 바뀔 때만 다시 그린다.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/day_phase.dart';
import '../theme/tokens.dart';

/// 그림 진하기. 글자 색(fg)을 이 알파로 깐다.
const themeArtOpacity = 0.1;

/// 시간대가 바뀔 때 겹쳐 넘어가는 시간.
const sceneryFade = Duration(milliseconds: 1400);

/// 숲 풍경 띠 높이(창 아래).
const sceneryBandHeight = 300.0;

class ThemeArt extends StatefulWidget {
  const ThemeArt({super.key, required this.sidebarWidth, this.collapsed = false, this.clock});

  /// 사이드바 폭(접혔으면 띠 폭). 이 폭만큼 panel 색 띠를 칠한다.
  final double sidebarWidth;

  /// 사이드바가 접혔다. 무궁화 그림은 펼쳤을 때만 그린다.
  final bool collapsed;

  /// 숲과 서킷의 시간대. 없으면 PC 시계를 보는 시계를 스스로 만든다.
  final DayClock? clock;

  @override
  State<ThemeArt> createState() => _ThemeArtState();
}

class _ThemeArtState extends State<ThemeArt> {
  DayClock? _own;

  DayClock get _clock => widget.clock ?? (_own ??= DayClock());

  @override
  void dispose() {
    _own?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    if (p.racing) return _circuit(p);
    if (p.look.scenery) return _forest(p);
    final art = p.art;
    if (art == null || widget.collapsed) return const SizedBox.shrink();
    // 목업(사이드바 210px에 260×402, 왼쪽 -36 아래 -10)을 사이드바 폭에 맞춰 늘린 크기.
    final k = widget.sidebarWidth / 210;
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          _panel(p),
          Positioned(
            left: -36 * k,
            bottom: -10 * k,
            width: 260 * k,
            height: 402 * k,
            child: IgnorePointer(
              child: Image.asset(
                art,
                key: const ValueKey('mugunghwa-art'),
                fit: BoxFit.contain,
                alignment: Alignment.bottomLeft,
                color: p.fg.withValues(alpha: themeArtOpacity),
                colorBlendMode: BlendMode.srcIn,
                filterQuality: FilterQuality.medium,
                excludeFromSemantics: true,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _panel(Palette p) => Positioned(
    left: 0,
    top: 0,
    bottom: 0,
    width: widget.sidebarWidth,
    child: ColoredBox(key: const ValueKey('theme-art-panel'), color: p.panel),
  );

  Widget _circuit(Palette p) {
    final dark = p.brightness == Brightness.dark;
    return RepaintBoundary(
      child: IgnorePointer(
        key: const ValueKey('circuit-scenery'),
        child: ListenableBuilder(
          listenable: _clock,
          builder: (context, _) {
            final phase = _clock.phase;
            final daytime = phase == DayPhase.dawn || phase == DayPhase.day;
            final strongTint = dark == daytime;
            final tint = switch (phase) {
              DayPhase.dawn => const Color(0xFFCD829B),
              DayPhase.day => const Color(0xFF459FEA),
              DayPhase.dusk => const Color(0xFF536AD6),
              DayPhase.night => const Color(0xFF174886),
            };
            final sky = Color.lerp(p.bg, tint, dark ? .17 : .10)!;
            // 세로 창은 차를 중심으로 좌우를 자르고, 넓은 창은 하늘을 먼저 잘라낸다.
            return AnimatedSwitcher(
              duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : sceneryFade,
              layoutBuilder: (current, previous) => Stack(fit: StackFit.expand, children: [...previous, ?current]),
              child: LayoutBuilder(
                key: ValueKey(phase),
                builder: (context, box) {
                  if (box.biggest.isEmpty) return const SizedBox.shrink();
                  final height = math.min(box.maxWidth * .50, box.maxHeight * .54).floorToDouble();
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [p.bg, sky, sky],
                            stops: [0, 1 - height / box.maxHeight, 1],
                          ),
                        ),
                      ),
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: height,
                        child: DecoratedBox(
                          position: DecorationPosition.foreground,
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              stops: const [0, .24, .59, .84, 1],
                              colors: [
                                sky,
                                sky.withValues(alpha: .80),
                                p.bg.withValues(alpha: strongTint ? .52 : .28),
                                p.bg.withValues(alpha: strongTint ? .36 : .14),
                                p.bg.withValues(alpha: .46),
                              ],
                            ),
                          ),
                          child: Image.asset(
                            'assets/theme/circuit/${phase.name}.webp',
                            fit: BoxFit.cover,
                            alignment: const Alignment(.65, .58),
                            filterQuality: FilterQuality.medium,
                            excludeFromSemantics: true,
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _forest(Palette p) {
    final dark = p.brightness == Brightness.dark;
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          _panel(p),
          Positioned.fill(
            child: IgnorePointer(
              key: const ValueKey('forest-scenery'),
              child: ListenableBuilder(
                listenable: _clock,
                builder: (context, _) {
                  final phase = _clock.phase;
                  return AnimatedSwitcher(
                    duration: sceneryFade,
                    layoutBuilder: (current, previous) =>
                        Stack(fit: StackFit.expand, children: [...previous, ?current]),
                    child: CustomPaint(
                      key: ValueKey('scene-${phase.name}-$dark'),
                      isComplex: true,
                      painter: ForestScenePainter(
                        phase: phase,
                        dark: dark,
                        sidebarWidth: widget.sidebarWidth,
                        bg: p.bg,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 시간대 × 밝기마다의 하늘·산 색. 산은 먼 쪽이 [haze], 가까운 쪽이 [near]에 가깝다.
@immutable
class SkyLook {
  const SkyLook({
    required this.haze,
    required this.near,
    required this.orb,
    required this.orbRadius,
    this.moon = false,
    this.birds = false,
    this.stars = 0,
    this.starColor = const Color(0xFFFFFFFF),
    this.faintStars = false,
    this.fireflies,
    this.lift,
    this.mist = 0.4,
  });

  final Color haze, near, orb;
  final double orbRadius;
  final bool moon, birds;

  /// 창 전체에 뿌리는 별 개수. 0이면 없다.
  final int stars;
  final Color starColor;

  /// 저녁 별: 적고 옅게, 반짝이는 십자 없음.
  final bool faintStars;

  /// 숲 속 반딧불 색. 없으면 없다.
  final Color? fireflies;

  /// 창 위쪽을 덮는 색(알파 포함). 낮은 밝게, 라이트 밤은 어둡게. 없으면 없다.
  final Color? lift;

  /// 산 사이 안개 진하기.
  final double mist;

  static SkyLook of(DayPhase phase, {required bool dark}) => dark ? _dark[phase]! : _light[phase]!;

  static const _dark = {
    DayPhase.dawn: SkyLook(
      haze: Color(0xFF6B5D58),
      near: Color(0xFF1C2523),
      orb: Color(0xFFE69875),
      orbRadius: 9,
      birds: true,
      mist: .5,
    ),
    DayPhase.day: SkyLook(
      haze: Color(0xFF577069),
      near: Color(0xFF1B2A23),
      orb: Color(0xFFDBBC7F),
      orbRadius: 8,
      mist: .35,
      lift: Color(0x17C9DDD3), // 0.09
    ),
    DayPhase.dusk: SkyLook(
      haze: Color(0xFF6A5566),
      near: Color(0xFF1D2226),
      orb: Color(0xFFE69875),
      orbRadius: 11,
      birds: true,
      mist: .45,
      stars: 60,
      starColor: Color(0xFFE3D7BA),
      faintStars: true,
    ),
    DayPhase.night: SkyLook(
      haze: Color(0xFF3A474C),
      near: Color(0xFF161D20),
      orb: Color(0xFFE3D7BA),
      orbRadius: 7,
      moon: true,
      mist: .3,
      stars: 170,
      starColor: Color(0xFFD3C6AA),
      fireflies: Color(0xFFDBBC7F),
    ),
  };

  static const _light = {
    DayPhase.dawn: SkyLook(
      haze: Color(0xFFE2CDBE),
      near: Color(0xFF5E7A55),
      orb: Color(0xFFF2A27A),
      orbRadius: 9,
      birds: true,
      mist: .6,
    ),
    DayPhase.day: SkyLook(
      haze: Color(0xFFC9D7C1),
      near: Color(0xFF4C6E45),
      orb: Color(0xFFF3D27D),
      orbRadius: 8,
      mist: .55,
      lift: Color(0xBFFFFFFF), // 0.75
    ),
    DayPhase.dusk: SkyLook(
      haze: Color(0xFFD9C1C6),
      near: Color(0xFF5A5560),
      orb: Color(0xFFEE9A78),
      orbRadius: 11,
      birds: true,
      mist: .55,
      stars: 60,
      starColor: Color(0xFF8C7A86),
      faintStars: true,
    ),
    DayPhase.night: SkyLook(
      haze: Color(0xFFAEBAC2),
      near: Color(0xFF3D4B55),
      orb: Color(0xFF8E9DAA),
      orbRadius: 7,
      moon: true,
      mist: .45,
      stars: 170,
      starColor: Color(0xFF7D8C99),
      fireflies: Color(0xFFF3D27D),
      lift: Color(0x212E3B48), // 0.13
    ),
  };
}

/// 숲 풍경. 시드를 고정해서 매번 같은 모양이다.
class ForestScenePainter extends CustomPainter {
  ForestScenePainter({required this.phase, required this.dark, required this.sidebarWidth, required this.bg});

  final DayPhase phase;
  final bool dark;
  final double sidebarWidth;

  /// 산 색을 이 색 쪽으로 섞어 흐리게 한다(창 바탕).
  final Color bg;

  static const _base = [.46, .57, .67, .78, .88];
  static const _amp = [.09, .08, .07, .055, .045];
  static const _depth = [.18, .36, .55, .76, 1.0];

  @override
  void paint(Canvas canvas, Size size) {
    final s = SkyLook.of(phase, dark: dark);
    _sky(canvas, size, s);
    canvas.save();
    final bandTop = size.height - sceneryBandHeight;
    canvas.translate(0, bandTop);
    _land(canvas, Size(size.width, sceneryBandHeight), s);
    canvas.restore();
  }

  void _sky(Canvas canvas, Size size, SkyLook s) {
    final lift = s.lift;
    if (lift != null) {
      final rect = Offset.zero & size;
      canvas.drawRect(
        rect,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              lift,
              lift.withValues(alpha: lift.a * .55),
              lift.withValues(alpha: 0),
            ],
            stops: const [0, .18, .45],
          ).createShader(rect),
      );
    }
    if (s.stars == 0) return;
    final q = _Rng(5);
    final dot = Paint();
    final cross = Paint()..strokeWidth = .5;
    for (var i = 0; i < s.stars; i++) {
      final x = q.next() * size.width, y = q.next() * size.height;
      final big = q.next() < .08;
      final a = (s.faintStars ? .15 + q.next() * .3 : .3 + q.next() * .6) * (1 - .35 * y / size.height);
      dot.color = s.starColor.withValues(alpha: a);
      canvas.drawCircle(Offset(x, y), big ? 1.3 : .65, dot);
      if (big && !s.faintStars) {
        cross.color = s.starColor.withValues(alpha: a * .6);
        canvas.drawLine(Offset(x - 3.5, y), Offset(x + 3.5, y), cross);
        canvas.drawLine(Offset(x, y - 3.5), Offset(x, y + 3.5), cross);
      }
    }
  }

  void _land(Canvas canvas, Size size, SkyLook s) {
    final w = size.width, h = size.height;
    final r = _Rng(7);
    final soft = dark ? .55 : .5;
    Color col(int i) => Color.lerp(bg, Color.lerp(s.haze, s.near, _depth[i])!, soft)!;

    // 능선 다섯 겹 (먼 → 가까운)
    final ridges = <List<Offset>>[];
    final sc = w / 248;
    for (var i = 0; i < 5; i++) {
      final k = [r.next() * 6, r.next() * 6, r.next() * 6];
      final pts = <Offset>[];
      for (var x = -10.0; x <= w + 10; x += 5) {
        final y =
            h * _base[i] -
            h *
                _amp[i] *
                (.55 * math.sin(x / (60 * sc) + k[0]) +
                    .3 * math.sin(x / (24 * sc) + k[1]) +
                    .15 * math.sin(x / (9 * sc) + k[2]));
        pts.add(Offset(x, y));
      }
      ridges.add(pts);
    }

    // 해·달 (사이드바 빈 곳 위)
    final orb = Offset(sidebarWidth * .5, h * .24);
    final or = s.orbRadius * 1.2;
    canvas.drawCircle(
      orb,
      or * 5,
      Paint()
        ..shader = RadialGradient(
          colors: [
            s.orb.withValues(alpha: .5 * soft),
            s.orb.withValues(alpha: .18 * soft),
            s.orb.withValues(alpha: 0),
          ],
          stops: const [0, .35, 1],
        ).createShader(Rect.fromCircle(center: orb, radius: or * 5)),
    );
    final disc = Path()..addOval(Rect.fromCircle(center: orb, radius: or));
    canvas.drawPath(
      s.moon
          ? Path.combine(
              PathOperation.difference,
              disc,
              Path()..addOval(Rect.fromCircle(center: orb + Offset(or * .5, -or * .3), radius: or * .9)),
            )
          : disc,
      Paint()..color = s.orb,
    );
    if (s.birds) {
      final q = _Rng(16);
      final bird = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..strokeCap = StrokeCap.round
        ..color = col(3).withValues(alpha: .8);
      for (var i = 0; i < 4; i++) {
        final bx = orb.dx + (q.next() - .5) * 140, by = orb.dy - 20 - q.next() * 40, bw = 3 + q.next() * 2.5;
        canvas.drawPath(
          Path()
            ..moveTo(bx - bw, by)
            ..quadraticBezierTo(bx - bw / 2, by - bw * .55, bx, by)
            ..quadraticBezierTo(bx + bw / 2, by - bw * .55, bx + bw, by),
          bird,
        );
      }
    }

    // 산·숲·안개
    final trees = [
      null,
      null,
      _forest(r, ridges[2], w, 7, 12, 8, .5, .95),
      _forest(r, ridges[3], w, 10, 19, 7, .55, .9),
      _forest(r, ridges[4], w, 15, 30, 8, .5, .8),
    ];
    final mistRect = Rect.fromLTWH(0, 0, w, h * .11);
    for (var i = 0; i < 5; i++) {
      final c = col(i);
      canvas.drawPath(_ridgePath(ridges[i], w, h), Paint()..color = c);
      final t = trees[i];
      if (t != null) {
        canvas.drawPath(t.$1, Paint()..color = c);
        canvas.drawPath(t.$2, Paint()..color = Color.lerp(c, Color.lerp(bg, s.haze, soft)!, .12)!);
      }
      if (i == 1 || i == 2) {
        final y = h * _base[i + 1] - h * .06;
        final haze = Color.lerp(bg, s.haze, soft)!;
        canvas.save();
        canvas.translate(0, y);
        canvas.drawRect(
          mistRect,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                haze.withValues(alpha: 0),
                haze.withValues(alpha: s.mist),
                haze.withValues(alpha: 0),
              ],
            ).createShader(mistRect),
        );
        canvas.restore();
      }
    }
    final fly = s.fireflies;
    if (fly != null) {
      final q = _Rng(28);
      final n = math.min(30, (9 * w / 248).round());
      for (var i = 0; i < n; i++) {
        final c = Offset(q.next() * w, h * (.76 + q.next() * .16));
        canvas.drawCircle(c, 3.2, Paint()..color = fly.withValues(alpha: .18));
        canvas.drawCircle(c, 1, Paint()..color = fly);
      }
    }
  }

  /// Catmull-Rom 곡선으로 이은 능선 + 아래를 채운 면.
  static Path _ridgePath(List<Offset> p, double w, double h) {
    final path = Path()..moveTo(p.first.dx, p.first.dy);
    for (var i = 0; i < p.length - 1; i++) {
      final p0 = i == 0 ? p[i] : p[i - 1], p1 = p[i], p2 = p[i + 1], p3 = i + 2 < p.length ? p[i + 2] : p2;
      path.cubicTo(
        p1.dx + (p2.dx - p0.dx) / 6,
        p1.dy + (p2.dy - p0.dy) / 6,
        p2.dx - (p3.dx - p1.dx) / 6,
        p2.dy - (p3.dy - p1.dy) / 6,
        p2.dx,
        p2.dy,
      );
    }
    return path
      ..lineTo(w + 10, h)
      ..lineTo(-10, h)
      ..close();
  }

  static double _yAt(List<Offset> p, double x) {
    for (var i = 0; i < p.length - 1; i++) {
      if (p[i + 1].dx >= x) {
        final t = (x - p[i].dx) / (p[i + 1].dx - p[i].dx);
        return p[i].dy + t * (p[i + 1].dy - p[i].dy);
      }
    }
    return p.last.dy;
  }

  /// 능선 위 나무: 전나무·가문비·덤불을 섞는다. (진한 것, 조금 옅은 것) 두 묶음.
  static (Path, Path) _forest(
    _Rng r,
    List<Offset> ridge,
    double w,
    double minH,
    double maxH,
    double gap,
    double fir,
    double spruce,
  ) {
    final a = Path(), b = Path();
    final scale = w > 300 ? 1.15 : 1.0;
    for (var x = -6.0; x < w + 8; x += gap * (.5 + r.next() * .9)) {
      if (r.next() < .12) continue;
      final th = (minH + (maxH - minH) * math.pow(r.next(), 1.3)) * scale;
      final y = _yAt(ridge, x) + th * .08;
      final kind = r.next();
      final Path t;
      if (kind < fir) {
        t = _fir(x, y, th, (r.next() - .5) * .6);
      } else if (kind < spruce) {
        t = _spruce(x, y, th * 1.05);
      } else {
        t = _bush(x, y, th * .55);
      }
      (r.next() < .3 ? b : a).addPath(t, Offset.zero);
    }
    return (a, b);
  }

  static Path _fir(double x, double y, double h, double lean) {
    final p = Path();
    const tiers = 4;
    final w = h * .3;
    for (var t = 0; t < tiers; t++) {
      final top = y - h + t * h * .2, bot = y - h * .38 + t * h * .13, ww = w * (.38 + t * .22);
      final tx = x + lean * (tiers - t), mid = (top + bot) / 2;
      p
        ..moveTo(tx, top)
        ..quadraticBezierTo(x + ww * .5, mid, x + ww, bot)
        ..lineTo(x - ww, bot)
        ..quadraticBezierTo(x - ww * .5, mid, tx, top)
        ..close();
    }
    return p..addRect(Rect.fromLTWH(x - .8, y - h * .06, 1.6, h * .1));
  }

  static Path _spruce(double x, double y, double h) {
    final w = h * .17;
    return Path()
      ..moveTo(x, y - h)
      ..cubicTo(x + w * .4, y - h * .6, x + w * 1.2, y - h * .2, x + w, y)
      ..lineTo(x - w, y)
      ..cubicTo(x - w * 1.2, y - h * .2, x - w * .4, y - h * .6, x, y - h)
      ..close();
  }

  static Path _bush(double x, double y, double h) {
    final q = h * .42;
    return Path()
      ..addOval(Rect.fromCircle(center: Offset(x - q * .6, y - q * .5), radius: q * .9))
      ..addOval(Rect.fromCircle(center: Offset(x + q * .3, y - q * .9), radius: q * 1.1))
      ..addOval(Rect.fromCircle(center: Offset(x + q * 1.1, y - q * .4), radius: q * .8));
  }

  @override
  bool shouldRepaint(ForestScenePainter old) =>
      old.phase != phase || old.dark != dark || old.sidebarWidth != sidebarWidth || old.bg != bg;
}

/// 목업과 같은 고정 시드 난수(Park–Miller).
class _Rng {
  _Rng(this._seed);
  int _seed;

  double next() {
    _seed = (_seed * 16807) % 2147483647;
    return (_seed - 1) / 2147483646;
  }
}
