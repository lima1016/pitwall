// 낙서장 테마의 연필 점선. 작업 패널·계획 카드 칩·사이드바 팀 줄이 같이 쓴다.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// [path]를 [on]만큼 긋고 [off]만큼 띄운다.
void drawDashed(Canvas canvas, Path path, Paint paint, double on, double off) {
  for (final metric in path.computeMetrics()) {
    for (var d = 0.0; d < metric.length; d += on + off) {
      canvas.drawPath(metric.extractPath(d, math.min(d + on, metric.length)), paint);
    }
  }
}

/// 둥근 사각 점선 테두리 (`CustomPaint.foregroundPainter`).
class DashedBorder extends CustomPainter {
  const DashedBorder({required this.color, required this.radius, this.width = 1.5});
  final Color color;
  final double radius;
  final double width;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = RRect.fromRectAndRadius((Offset.zero & size).deflate(width / 2), Radius.circular(radius));
    drawDashed(
      canvas,
      Path()..addRRect(rect),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = width,
      5,
      3,
    );
  }

  @override
  bool shouldRepaint(DashedBorder old) => old.color != color || old.radius != radius || old.width != width;
}

/// 왼쪽 세로 점선 한 줄.
class DashedLeftLine extends CustomPainter {
  const DashedLeftLine({required this.color, this.width = 2});
  final Color color;
  final double width;

  @override
  void paint(Canvas canvas, Size size) {
    final x = width / 2;
    drawDashed(
      canvas,
      Path()
        ..moveTo(x, 1)
        ..lineTo(x, size.height - 1),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = width,
      4,
      3,
    );
  }

  @override
  bool shouldRepaint(DashedLeftLine old) => old.color != color || old.width != width;
}
