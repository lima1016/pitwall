import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

part 'sketchbook_friends.dart';
part 'sketchbook_night.dart';

const _ink = Color(0xFF563945);
const _paper = Color(0xFFFFF9E9);
const _pink = Color(0xFFFF9FAD);

Paint _line(Color color, double width) => Paint()
  ..color = color
  ..style = PaintingStyle.stroke
  ..strokeWidth = width
  ..strokeCap = StrokeCap.round
  ..strokeJoin = StrokeJoin.round;

void _sticker(Canvas c, Path path, Color color, double width) {
  c.drawPath(path, Paint()..color = color);
  c.drawPath(path, _line(_ink, width));
}

/// 창 왼쪽 위의 토끼 로고.
void paintBunny(Canvas c, double width) {
  c.save();
  c.scale(width / 100);
  final pen = width < 40 ? 5.0 : 2.9;
  _sticker(
    c,
    Path()
      ..moveTo(22, 42)
      ..cubicTo(-4, -3, 27, -13, 40, 34)
      ..quadraticBezierTo(48, 32, 56, 34)
      ..cubicTo(63, -11, 94, -6, 77, 41)
      ..cubicTo(112, 68, 90, 97, 51, 96)
      ..cubicTo(0, 98, -10, 63, 22, 42)
      ..close(),
    _paper,
    pen,
  );
  final blush = _line(_pink, 6);
  c.drawLine(const Offset(22, 18), const Offset(29, 34), blush);
  c.drawLine(const Offset(71, 17), const Offset(67, 33), blush);
  for (final x in [28.0, 61.0]) {
    c.drawOval(Rect.fromCenter(center: Offset(x, 63), width: 6 + pen / 2, height: 9), Paint()..color = _ink);
    final cheek = x < 40 ? x - 8 : x + 9;
    c.drawLine(Offset(cheek - 4, 73), Offset(cheek + 4, 72), blush);
  }
  c.drawPath(
    Path()
      ..moveTo(38, 70)
      ..quadraticBezierTo(41, 76, 45, 70)
      ..quadraticBezierTo(49, 76, 52, 69),
    _line(_ink, pen),
  );
  c.restore();
}

class SketchbookArt extends StatelessWidget {
  const SketchbookArt({super.key, required this.dark, this.compact = false, this.nav = false});
  final bool dark, compact;

  /// 설정 창 왼쪽 목록처럼 좁고 긴 자리: 아래에 집, 그 위에 해(밤은 달).
  final bool nav;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: CustomPaint(painter: _Doodle(dark, compact, nav: nav), size: Size.infinite),
    ),
  );
}

class SketchbookMargin extends StatelessWidget {
  const SketchbookMargin({super.key, required this.dark});
  final bool dark;

  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(
    builder: (context, constraints) {
      final room = constraints.viewportMainAxisExtent - constraints.precedingScrollExtent;
      if (room < 90) return const SliverToBoxAdapter();
      return SliverToBoxAdapter(
        child: SizedBox(
          height: room,
          child: Align(
            alignment: Alignment.bottomCenter,
            child: IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  key: const ValueKey('sketchbook-sidebar'),
                  size: Size(225, math.min(185, room)),
                  painter: _MarginPainter(dark),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _MarginPainter extends CustomPainter {
  const _MarginPainter(this.dark);
  final bool dark;
  @override
  void paint(Canvas c, Size size) {
    c.save();
    final scale = math.min(size.width / 225, size.height / 185);
    c.translate((size.width - 225 * scale) / 2, size.height - 185 * scale);
    c.scale(scale);
    final p = _Pencil(c, dark);
    if (dark) {
      p.at(112, 99, p.saucer);
      p.star(36, 39, p.gold);
      p.star(163, 23, p.pink);
      p.star(197, 69, p.blue);
      c.restore();
      return;
    }
    // 나비가 꽃밭으로 날아온 길.
    for (int i = 0; i < 14; i++) {
      final x = 14 + i * 9.0;
      final y = 56 + 18 * math.sin(i * .42);
      p.stroke(p.violet, [x, y, x + 3, y + 2 * math.cos(i * .42)], width: 2);
    }
    p.at(170, 37, () {
      c.rotate(.32);
      for (final s in [-1.0, 1.0]) {
        p.stroke(p.pink, [
          0,
          0,
          15 * s,
          -22,
          28 * s,
          -21,
          32 * s,
          -10,
          27 * s,
          0,
          15 * s,
          6,
          22 * s,
          10,
          22 * s,
          20,
          13 * s,
          24,
          1 * s,
          12,
        ], fill: true);
        p.oval(p.gold, 20 * s, -9, 5, 5, fill: true);
        p.stroke(p.ink, [0, -5, 7 * s, -16], width: 2);
      }
      p.stroke(p.ink, [0, -6, 1, 15], width: 5);
    });
    p.stroke(p.green, [7, 160, 47, 156, 106, 160, 166, 155, 216, 157, 148, 161, 36, 163], width: 4);
    p.at(24, 126, p.flower);
    p.at(185, 124, p.flower);
    p.at(151, 135, p.flower);
    p.stroke(p.gold, [47, 153, 97, 135, 111, 116, 128, 120, 130, 133, 119, 151, 102, 157, 48, 155], fill: true);
    p.stroke(p.ink, [113, 117, 108, 102], width: 2.5);
    p.stroke(p.ink, [124, 118, 133, 102], width: 2.5);
    p.oval(p.ink, 108, 101, 2, 2, fill: true);
    p.oval(p.ink, 133, 101, 2, 2, fill: true);
    p.stroke(p.ink, [113, 129, 118, 134, 124, 130], width: 2.5);
    p.oval(p.blue, 79, 126, 26, 25, fill: true);
    p.stroke(p.violet, [
      90,
      145,
      99,
      132,
      92,
      115,
      77,
      110,
      64,
      120,
      65,
      135,
      79,
      140,
      88,
      132,
      84,
      121,
      74,
      122,
      76,
      129,
    ]);
    c.restore();
  }

  @override
  bool shouldRepaint(_MarginPainter old) => old.dark != dark;
}

class _Doodle extends CustomPainter {
  const _Doodle(this.dark, this.compact, {this.nav = false});
  final bool dark, compact, nav;

  @override
  void paint(Canvas c, Size size) {
    if (size.isEmpty) return;
    final grid = _line(dark ? const Color(0x12E3CFF9) : const Color(0x197490AA), .8);
    final step = compact || nav ? 12.0 : 26.0;
    for (double x = 6; x < size.width; x += step) {
      c.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    for (double y = 6; y < size.height; y += step) {
      c.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    if (nav) {
      // 집(약 290×160)이 폭에 맞게: 폭 300 단위, 높이가 모자라면 더 줄인다.
      final scale = math.min(size.width / 300, size.height / 300);
      c.save();
      c.scale(scale);
      final h = size.height / scale;
      final pencil = _Pencil(c, dark);
      pencil.at(150, h - 290, dark ? pencil.moon : pencil.sun);
      pencil.at(6, h - 165, pencil.house);
      c.restore();
      return;
    }
    final scale = math.min(size.width / (compact ? 600 : 800), size.height / (compact ? 380 : 660));
    c.save();
    c.scale(scale);
    final w = size.width / scale, h = size.height / scale;
    final pencil = _Pencil(c, dark);
    if (compact) {
      pencil.at(w * .30, dark ? 26 : 22, dark ? pencil.moon : pencil.sun);
      pencil.at(w * .31, h - 180, pencil.house);
      pencil.at(w - (dark ? 153 : 125), dark ? 24 : 20, dark ? pencil.planet : pencil.rocket);
    } else {
      if (dark) {
        pencil.at(36, 25, pencil.moon);
        pencil.at(w * .34, 42, pencil.comet);
        pencil.at(w - 148, 78, pencil.planet);
        if (size.width >= 700) {
          pencil.at(65, h * .47, pencil.constellation);
          pencil.star(w - 90, h * .46, pencil.gold);
          pencil.star(w - 61, h * .56, pencil.violet);
        }
      } else {
        pencil.at(31, 18, pencil.sun);
        pencil.at(w * .32, 48, pencil.rainbow);
        pencil.at(w - 165, 36, pencil.rocket);
        if (size.width >= 700) {
          pencil.at(w - 140, h * .45, pencil.planet);
          pencil.at(40, h * .43, pencil.kite);
        }
      }
      pencil.at(20, h - 182, pencil.house);
      if (size.height >= 480) pencil.at(w * .43, h - 100, pencil.cat);
      pencil.at(w - 254, h - 171, pencil.dino);
    }
    c.restore();
  }

  @override
  bool shouldRepaint(_Doodle old) => dark != old.dark || compact != old.compact || nav != old.nav;
}

/// 같은 크기로 다시 그릴 때는 연필 자국도 같은 자리에 남긴다.
class _Pencil {
  _Pencil(this.c, this.dark);
  final Canvas c;
  final bool dark;
  final random = math.Random(17);
  Color get red => dark ? const Color(0xFFFF8588) : const Color(0xFFE84951);
  Color get pink => dark ? const Color(0xFFFF9CD2) : const Color(0xFFEC689B);
  Color get blue => dark ? const Color(0xFF87C7FF) : const Color(0xFF3388DC);
  Color get green => dark ? const Color(0xFFA0DD80) : const Color(0xFF59A542);
  Color get violet => dark ? const Color(0xFFC2A6FF) : const Color(0xFF8D63BB);
  Color get gold => dark ? const Color(0xFFFFDC63) : const Color(0xFFFFBA19);
  Color get ink => dark ? const Color(0xFFFFE7CE) : const Color(0xFF664638);

  void at(double x, double y, void Function() draw) {
    c.save();
    c.translate(x, y);
    draw();
    c.restore();
  }

  double jitter() => random.nextDouble() * 2 - 1;

  void stroke(Color color, List<double> points, {double width = 3.4, bool fill = false}) {
    final path = Path()..moveTo(points[0], points[1]);
    for (int i = 2; i < points.length; i += 2) {
      path.lineTo(points[i], points[i + 1]);
    }
    if (fill) {
      path.close();
      // 밤에는 색연필 사이로 바탕이 너무 많이 비치지 않게 밑색을 깐다.
      if (dark) {
        final opacity = color == gold || color == ink ? .55 : .22;
        c.drawPath(path, Paint()..color = color.withValues(alpha: opacity));
      }
      c.save();
      c.clipPath(path);
      final box = path.getBounds().inflate(2);
      final slant = box.height * (.35 + jitter() * .3);
      for (var x = box.left; x < box.right + slant; x += 2.6) {
        c.drawLine(
          Offset(x, box.top),
          Offset(x - slant + jitter() * 4, box.bottom),
          _line(color.withValues(alpha: .36 + jitter() * .17), 3 + jitter()),
        );
      }
      c.restore();
    }
    for (final metric in path.computeMetrics()) {
      for (var pass = 0; pass < 4; pass++) {
        final line = Path();
        for (double d = 0; d < metric.length; d += 3.2) {
          final p = metric.getTangentForOffset(d)!.position;
          final x = p.dx + jitter() * width * .38, y = p.dy + jitter() * width * .38;
          if (d == 0) {
            line.moveTo(x, y);
          } else {
            line.lineTo(x, y);
          }
        }
        final end = metric.getTangentForOffset(metric.length)!.position;
        line.lineTo(end.dx, end.dy);
        c.drawPath(line, _line(color.withValues(alpha: .52), width * (.38 + .22 * jitter())));
      }
    }
  }

  void oval(Color color, double x, double y, double rx, double ry, {bool fill = false}) {
    final points = <double>[];
    for (var i = 0; i <= 30; i++) {
      final a = i * math.pi / 15;
      points.addAll([x + rx * math.cos(a) + jitter() * .9, y + ry * math.sin(a) + jitter() * .9]);
    }
    stroke(color, points, fill: fill);
  }

  void smile(double x, double y, {Color? color}) {
    final pen = color ?? ink;
    at(x, y, () {
      stroke(pen, [-11, -4, -11, 1]);
      stroke(pen, [10, -6, 11, 0]);
      stroke(pen, [-9, 7, -5, 12, 2, 13, 8, 9, 10, 6], width: 2.5);
    });
  }

  void sun() {
    for (int i = 0; i < 12; i++) {
      final a = i * .524;
      final r = 62 + jitter() * 9;
      stroke(gold, [
        67 + 44 * math.cos(a),
        65 + 44 * math.sin(a),
        67 + r * math.cos(a + .035),
        65 + r * math.sin(a + .035),
      ], width: 5);
    }
    oval(gold, 67, 65, 35, 34, fill: true);
    smile(66, 61);
    stroke(red, [43, 69, 49, 68]);
    stroke(red, [84, 68, 91, 67]);
    stroke(blue, [130, 113, 139, 108, 147, 115, 154, 105, 163, 104], width: 2.6);
    stroke(blue, [164, 87, 174, 91, 178, 98, 184, 90, 193, 88], width: 2.6);
  }

  void rainbow() {
    var r = 83.0;
    for (final color in [red, gold, green, blue, violet]) {
      final arc = <double>[];
      for (int i = 0; i <= 32; i++) {
        final a = i * math.pi / 32;
        arc.addAll([97 - r * math.cos(a), 96 - r * math.sin(a) - i * .23 + jitter()]);
      }
      stroke(color, arc, width: 7);
      r -= 8;
    }
    stroke(blue, [
      -4,
      103,
      -10,
      91,
      -4,
      82,
      6,
      81,
      11,
      70,
      23,
      69,
      30,
      76,
      42,
      75,
      49,
      85,
      60,
      87,
      64,
      98,
      54,
      105,
      28,
      103,
      8,
      107,
      -4,
      101,
    ]);
    stroke(blue, [
      141,
      96,
      139,
      86,
      145,
      78,
      155,
      78,
      163,
      65,
      177,
      64,
      183,
      73,
      195,
      73,
      202,
      84,
      211,
      87,
      209,
      97,
      190,
      99,
      158,
      97,
      142,
      96,
    ]);
  }

  void star(double x, double y, Color color) {
    at(x, y, () => stroke(color, [0, -13, 9, 11, -13, -5, 14, -6, -8, 12, 0, -13], width: 2.7));
  }

  void rocket() {
    stroke(blue, [36, 66, 45, 39, 67, 16, 97, 4, 95, 37, 82, 61, 59, 84, 35, 66]);
    stroke(red, [67, 16, 97, 4, 95, 37], fill: true);
    stroke(red, [39, 50, 18, 55, 5, 73, 36, 66], fill: true);
    stroke(red, [59, 84, 56, 109, 75, 91, 76, 70], fill: true);
    oval(blue, 67, 45, 10, 11, fill: true);
    stroke(gold, [36, 72, 13, 98, 29, 90, 11, 118, 52, 84], fill: true);
    star(-22, 25, gold);
    star(-56, 86, pink);
    star(94, 133, violet);
  }

  void planet() {
    oval(violet, 40, 32, 33, 31, fill: true);
    stroke(gold, [11, 32, -13, 52, -14, 59, 0, 60, 49, 44, 84, 25, 98, 10, 93, 5, 69, 10], width: 5);
    star(2, -24, blue);
    star(74, 88, gold);
  }

  void kite() {
    stroke(pink, [8, 18, 33, 2, 66, 20, 42, 62], fill: true);
    stroke(violet, [33, 2, 42, 62, 48, 78, 41, 94, 20, 100, 14, 110, 23, 125, 16, 142], width: 2.7);
    stroke(violet, [8, 18, 66, 20]);
    stroke(blue, [32, 79, 56, 91, 56, 74, 35, 90, 32, 79]);
    stroke(gold, [5, 109, 23, 121, 25, 107, 7, 121, 4, 108]);
  }

  void house() {
    stroke(green, [0, 154, 38, 149, 95, 153, 173, 146, 263, 151, 288, 145, 229, 156, 111, 158, 30, 154], width: 5);
    stroke(ink, [53, 76, 56, 150, 155, 149, 151, 73], fill: false);
    stroke(ink, [122, 45, 120, 14, 138, 16, 138, 58]);
    stroke(red, [33, 79, 98, 20, 168, 74, 111, 78, 36, 77], fill: true);
    if (dark) {
      const center = Offset(78, 106);
      final glow = const RadialGradient(colors: [Color(0x88FFB247), Color(0x00FFB247)]);
      c.drawCircle(center, 39, Paint()..shader = glow.createShader(Rect.fromCircle(center: center, radius: 39)));
      c.drawRect(const Rect.fromLTWH(66, 95, 23, 23), Paint()..color = gold);
    }
    final frame = dark ? _ink : blue;
    stroke(frame, [66, 96, 89, 94, 90, 117, 66, 119, 66, 95, 78, 95, 78, 118]);
    stroke(frame, [66, 106, 89, 105]);
    stroke(dark ? blue : gold, [108, 149, 108, 101, 139, 102, 141, 149], fill: true);
    stroke(ink, [115, 125, 118, 125]);
    stroke(ink, [133, 8, 127, 0, 145, -7, 137, -15], width: 2);
    stroke(ink, [211, 148, 215, 95, 228, 92, 233, 149], fill: true);
    stroke(green, [
      207,
      108,
      188,
      102,
      182,
      88,
      190,
      74,
      185,
      58,
      195,
      43,
      206,
      44,
      218,
      28,
      236,
      29,
      248,
      45,
      262,
      50,
      265,
      65,
      258,
      75,
      269,
      88,
      255,
      106,
      232,
      109,
      207,
      108,
    ], fill: true);
    for (final (x, y) in [(205.0, 68.0), (231.0, 48.0), (241.0, 88.0)]) {
      oval(red, x, y, 6, 7, fill: true);
    }
    at(22, 121, flower);
    at(180, 118, flower);
  }

  void flower() {
    stroke(green, [0, 0, 2, 30, -10, 17, 1, 22, 12, 13]);
    for (int i = 0; i < 5; i++) {
      oval(pink, 8 * math.cos(i * 1.257), 8 * math.sin(i * 1.257), 4, 5, fill: true);
    }
    oval(gold, 0, 0, 4, 4, fill: true);
  }

  void cat() {
    stroke(ink, [1, 33, -1, 0, 16, 13, 39, 11, 53, -3, 56, 38, 48, 54, 25, 59, 6, 51, 0, 32]);
    if (dark) {
      sleepyFace(27, 30, ink);
    } else {
      smile(27, 30);
    }
    stroke(ink, [-12, 33, 10, 35, -12, 43], width: 2);
    stroke(ink, [67, 29, 47, 35, 71, 39], width: 2);
    stroke(red, [81, 21, 68, 7, 69, -1, 74, -4, 80, 2, 88, -7, 95, -2, 93, 6, 80, 21], fill: true);
  }

  void dino() {
    stroke(gold, [92, 54, 109, 24, 118, 58, 141, 35, 139, 72, 167, 58, 160, 91], fill: true);
    stroke(green, [
      64,
      18,
      46,
      14,
      22,
      19,
      11,
      34,
      12,
      51,
      31,
      61,
      56,
      58,
      59,
      99,
      65,
      113,
      68,
      141,
      93,
      141,
      96,
      123,
      122,
      124,
      127,
      142,
      149,
      140,
      151,
      117,
      178,
      109,
      206,
      85,
      176,
      92,
      156,
      87,
      139,
      67,
      113,
      56,
      91,
      55,
      84,
      31,
      65,
      18,
    ], fill: true);
    if (dark) {
      sleepyFace(42, 35, _ink);
      stroke(blue, [74, 6, 87, 4, 78, 17, 91, 15]);
      stroke(violet, [98, -12, 116, -14, 102, 2, 120, 0]);
    } else {
      smile(42, 35);
    }
    stroke(pink, [22, 42, 27, 42]);
    oval(blue, 89, 85, 5, 5, fill: true);
    oval(blue, 118, 94, 7, 6, fill: true);
    oval(blue, 110, 73, 4, 4, fill: true);
    at(187, 108, flower);
    stroke(green, [37, 145, 77, 148, 166, 143, 201, 146], width: 4);
  }
}
