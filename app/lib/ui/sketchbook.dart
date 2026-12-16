import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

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

/// 창 왼쪽 위의 작은 로고와 낙서에 같은 얼굴을 쓴다.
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
    c.drawOval(
      Rect.fromCenter(center: Offset(x, 63), width: 6 + pen / 2, height: 9),
      Paint()..color = _ink,
    );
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
  const SketchbookArt({super.key, required this.dark, this.compact = false});
  final bool dark, compact;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: CustomPaint(painter: _Doodle(dark, compact), size: Size.infinite),
    ),
  );
}

class _Doodle extends CustomPainter {
  const _Doodle(this.dark, this.compact);
  final bool dark, compact;

  @override
  void paint(Canvas c, Size size) {
    if (size.isEmpty) return;
    final grid = _line(
      dark ? const Color(0x12E3CFF9) : const Color(0x197490AA),
      .8,
    );
    final step = compact ? 12.0 : 26.0;
    for (double x = 6; x < size.width; x += step) {
      c.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    for (double y = 6; y < size.height; y += step) {
      c.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    final scale = math
        .min(
          size.width / (compact ? 315 : 780),
          size.height / (compact ? 170 : 550),
        )
        .clamp(0.0, 1.45);
    c.save();
    c.translate(size.width - (compact ? 245 : 285) * scale, size.height - 166 * scale);
    c.scale(scale);
    final rose = dark ? _pink : const Color(0xFFDD5775);
    final gold = dark ? const Color(0xFFFFDB87) : const Color(0xFFE99A27);
    // 두 번 그은 선의 굴곡과 끝을 어긋나게 해 색연필 자국을 남긴다.
    c.drawPath(
      Path()
        ..moveTo(92, 136)
        ..cubicTo(22, 148, -5, 118, 22, 100)
        ..cubicTo(41, 88, 78, 127, 44, 128)
        ..cubicTo(14, 129, 3, 74, 27, 76)
        ..quadraticBezierTo(40, 76, 43, 89)
        ..cubicTo(60, 57, 87, 90, 46, 117),
      _line(rose, 3.3),
    );
    c.drawPath(
      Path()
        ..moveTo(94, 138)
        ..cubicTo(10, 147, 5, 128, 18, 105)
        ..quadraticBezierTo(40, 86, 56, 116),
      _line(rose.withValues(alpha: .6), 1.5),
    );
    for (final (x, y, r) in [
      (89.0, 51.0, 10.0),
      (221.0, 65.0, 7.0),
      (53.0, 44.0, 4.0),
    ]) {
      c.drawPath(
        Path()
          ..moveTo(x, y - r * 1.4)
          ..quadraticBezierTo(x + 1, y - 1, x + r, y)
          ..quadraticBezierTo(x, y + 2, x, y + r * 1.4)
          ..quadraticBezierTo(x - 2, y, x - r, y)
          ..quadraticBezierTo(x - 1, y - 1, x, y - r * 1.4),
        _line(gold, 2.6),
      );
    }
    c.drawPath(
      Path()
        ..moveTo(109, 140)
        ..quadraticBezierTo(162, 135, 212, 140)
        ..lineTo(130, 144)
        ..lineTo(196, 146),
      _line(const Color(0x557B98AB), 5),
    );
    _sticker(
      c,
      Path()
        ..moveTo(137, 92)
        ..quadraticBezierTo(99, 149, 184, 138)
        ..quadraticBezierTo(213, 137, 186, 91)
        ..close(),
      _paper,
      3,
    );
    c.save();
    c.translate(106, 22);
    c.rotate(-.09);
    paintBunny(c, 100);
    c.restore();
    // 두 앞발 사이에 비스듬히 놓인 색연필
    c.save();
    c.translate(90, 137);
    c.rotate(-.25);
    _sticker(
      c,
      Path()
        ..moveTo(0, 0)
        ..lineTo(19, -9)
        ..lineTo(104, -10)
        ..quadraticBezierTo(112, 0, 105, 9)
        ..lineTo(19, 9)
        ..close(),
      _pink,
      3,
    );
    c.drawPath(
      Path()
        ..moveTo(4, 0)
        ..lineTo(19, -7)
        ..lineTo(18, 7)
        ..close(),
      Paint()..color = _paper,
    );
    c.drawLine(const Offset(2, 0), const Offset(8, 0), _line(rose, 4));
    c.drawLine(const Offset(23, -4), const Offset(95, -5), _line(_paper, 2));
    c.restore();
    for (final center in [const Offset(132, 122), const Offset(177, 115)]) {
      _sticker(
        c,
        Path()..addOval(Rect.fromCenter(center: center, width: 21, height: 17)),
        _paper,
        2.7,
      );
    }
    c.restore();
  }

  @override
  bool shouldRepaint(_Doodle old) => dark != old.dark || compact != old.compact;
}
