part of 'crew_painter.dart';

// 눈꺼풀 가장자리를 털 색에 맞춰 흐리게 섞는다.
final _lid = ui.Gradient.linear(
  const Offset(-30, -30),
  const Offset(20, 29),
  const [
    Color(0xff866c74),
    Color(0xffa78689),
    Color(0xffceafb0),
    Color(0xffefd6d4),
    Color(0xfffff4ee),
    Color(0xffffeaea),
  ],
  const [0, .24, .48, .67, .86, 1],
);
final _fade = ui.Gradient.radial(
  Offset.zero,
  51,
  const [Color(0xffffffff), Color(0xedffffff), Color(0x00ffffff)],
  const [.667, .75, 1],
);
void _cover(Canvas c, Path cover, double alpha) {
  const bounds = Rect.fromLTWH(-55, -55, 110, 110);
  c.save();
  c.clipPath(cover);
  c.saveLayer(bounds, Paint()..color = const Color(0xffffffff).withValues(alpha: alpha));
  c.drawRect(bounds, Paint()..shader = _lid);
  c.drawRect(
    // 회전한 눈꺼풀 가장자리에 얇은 사각 테두리가 남지 않게 바깥까지 지운다.
    bounds.inflate(8),
    Paint()
      ..shader = _fade
      ..blendMode = BlendMode.dstIn,
  );
  c.restore();
  c.restore();
}

void _blink(Canvas c, _Eyes eyes, double blink) {
  if (blink < .001) return;
  final (x, y, u, v, a, b, angle) = eyes;
  for (final right in [false, true]) {
    c.save();
    c.translate(right ? u : x, right ? v : y);
    c.rotate(angle);
    c.scale(right ? -b : a, right ? b : a);
    if (right) c.scale(1, 1.04);
    final top = -47 + 66 * blink, edge = -3 + 4 * blink, bottom = 51 - 35 * blink;
    final line = Path()
      ..moveTo(-32, edge)
      ..cubicTo(-23, top, 20, top, 32, edge);
    final cover = Path.from(line)
      ..lineTo(55, -3)
      ..lineTo(55, -57)
      ..lineTo(-55, -57)
      ..lineTo(-55, -3)
      ..close()
      ..moveTo(-55, -3)
      ..lineTo(-32, edge)
      ..cubicTo(-23, bottom, 20, bottom, 32, edge)
      ..lineTo(55, -3)
      ..lineTo(55, 56)
      ..lineTo(-55, 56)
      ..close();
    final alpha = min(1.0, blink * 6);
    _cover(c, cover, alpha);
    c.drawPath(
      line,
      Paint()
        ..color = const Color(0xff2c191c).withValues(alpha: alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6
        ..strokeCap = StrokeCap.round,
    );
    c.restore();
  }
}
