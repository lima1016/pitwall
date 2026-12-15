part of 'crew_painter.dart';

// 눈꺼풀 가장자리를 털 색에 맞춰 흐리게 섞는다.
final _lids = {
  BuiltinPet.pit: ui.Gradient.linear(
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
  ),
  BuiltinPet.nori: ui.Gradient.linear(
    const Offset(-30, -30),
    const Offset(20, 29),
    const [Color(0xffc66a24), Color(0xfff9ac4b), Color(0xffffde9e)],
    const [0, .5, 1],
  ),
  BuiltinPet.bunny: ui.Gradient.linear(
    const Offset(-30, -30),
    const Offset(20, 29),
    const [Color(0xffe5bfb4), Color(0xfffff5f0), Color(0xfffff1ee)],
    const [0, .5, 1],
  ),
};
final _fade = ui.Gradient.radial(
  Offset.zero,
  51,
  const [Color(0xffffffff), Color(0xedffffff), Color(0x00ffffff)],
  const [.667, .75, 1],
);
void _cover(Canvas c, Path cover, BuiltinPet pet, double alpha) {
  const bounds = Rect.fromLTWH(-55, -55, 110, 110);
  c.save();
  c.clipPath(cover);
  c.saveLayer(bounds, Paint()..color = const Color(0xffffffff).withValues(alpha: alpha));
  c.drawRect(bounds, Paint()..shader = _lids[pet]);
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

void _eyes(Canvas c, _Eyes eyes, BuiltinPet pet, double focus, double blink) {
  if (focus == 0 && blink < .001) return;
  final (x, y, u, v, a, b, angle) = eyes;
  final pit = pet == BuiltinPet.pit;
  for (final right in [false, true]) {
    c.save();
    c.translate(right ? u : x, right ? v : y);
    c.rotate(angle);
    c.scale(right ? -b : a, right ? b : a);
    if (focus == 0) {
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
      _cover(c, cover, pet, alpha);
      c.drawPath(
        line,
        Paint()
          ..color = const Color(0xff2c191c).withValues(alpha: alpha)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 6
          ..strokeCap = StrokeCap.round,
      );
    } else {
      final top = -41 + 16 * focus, inside = -35 + (pit ? 31 : 27) * focus;
      final cover = Path()
        ..moveTo(-39, top)
        ..quadraticBezierTo(-4, top + 6, 36, inside)
        ..lineTo(64, inside)
        ..lineTo(64, -65)
        ..lineTo(-64, -65)
        ..lineTo(-64, top)
        ..close();
      c.save();
      c.scale(118 / 110, 1);
      _cover(c, cover, pet, 1);
      c.restore();
      if (!pit) {
        c.translate(0, -4);
        c.scale(.9, .82);
      }
      final brow = Path()
        ..moveTo(-48, top - 6)
        ..quadraticBezierTo(-20, top - 9, 36, inside - 3)
        ..quadraticBezierTo(41, inside + 6, 30, inside + 4)
        ..quadraticBezierTo(-28, top + 8, -48, top - 6);
      c.drawPath(brow, Paint()..color = const Color(0xff21152e).withValues(alpha: focus));
      final gleam = pit
          ? (Path()
              ..moveTo(-13, 14)
              ..quadraticBezierTo(0, 24, 15, 14))
          : (Path()
              ..moveTo(-11, 22)
              ..quadraticBezierTo(0, 32, 13, 22));
      final color = Color(
        pit
            ? 0xff6bfaff
            : pet == BuiltinPet.nori
            ? 0xffffc770
            : 0xffffdfb0,
      );
      c.drawPath(
        gleam,
        Paint()
          ..color = color.withValues(alpha: focus)
          ..style = PaintingStyle.stroke
          ..strokeWidth = pit ? 4.6 : 3.9
          ..strokeCap = StrokeCap.round,
      );
    }
    c.restore();
  }
  if (focus == 0) return;
  c.save();
  c.translate((x + u) / 2, (y + v) / 2);
  c.rotate(angle);
  c.scale(Offset(u - x, v - y).distance / 106, pet == BuiltinPet.nori ? 1.13 : 1);
  for (final dx in [-59.0, 59.0]) {
    c.drawCircle(Offset(dx, -3), pit ? 5.8 : 3.6, Paint()..color = const Color(0xffffffff).withValues(alpha: focus));
  }
  c.restore();
}
