part of 'crew_painter.dart';

extension _MongProps on _Mong {
  void _paint(Rect src) => c.drawImageRect(image, src, src, ink);

  void _without(Rect src, Path cut) {
    c.save();
    c.clipPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(src)
        ..addPath(cut, Offset.zero),
    );
    _paint(src);
    c.restore();
  }

  Rect get _disc => winter == null ? const Rect.fromLTRB(254, 757, 348, 811) : const Rect.fromLTRB(252, 753, 352, 815);
  Rect get _secondDisc => winter == null ? const Rect.fromLTRB(619, 733, 713, 793) : const Rect.fromLTRB(618, 730, 713, 797);

  static const _normalBall = Rect.fromLTRB(255, 962, 337, 1044);
  static const _santaBall = Rect.fromLTRB(254, 967, 342, 1055);
  Rect get _ball => winter == null ? _normalBall : _santaBall;
  Offset get _pawBall => winter == null ? const Offset(655, 1003) : const Offset(657, 1011);
  Offset get _heldBall => winter == null ? const Offset(1295, 1010) : const Offset(1291, 1016);

  void _poseWithProps(MongMotion motion, int col, Rect src, double t) {
    switch (motion) {
      case MongMotion.plush when col == 2:
        var swing = 0.0;
        for (final at in const [1.321, 2.153, 3.04]) {
          swing = max(swing, _pulse(t - at, .294));
        }
        for (final at in const [1.75, 2.62, 3.43]) {
          swing = max(swing, _pulse(t - at, .285));
        }
        final arc = 1 - 1.35 * swing;
        _turn(src, _rabbit, _heldEar, const Offset(961, 154), -.17 + .252 * arc);
      case MongMotion.bell when col == 1:
        _bell(src, t);
      case MongMotion.typing when col < 2:
        _typing(src, col, t);
      case MongMotion.horn when col == 2:
        _horn(src, t);
      case MongMotion.ball when col == 1 && t > 1.8:
        _without(src, Path()..addOval(Rect.fromCircle(center: _pawBall, radius: winter == null ? 42 : 46)));
      case MongMotion.ball when col == 2:
        final ball = winter == null
            ? Rect.fromCircle(center: const Offset(1013, 966), radius: 43)
            : Rect.fromCircle(center: const Offset(1015, 968), radius: 48);
        _without(src, Path()..addOval(ball));
      case MongMotion.frisbee when col < 2:
        _without(src, Path()..addRect(col == 0 ? _disc : _secondDisc));
      default:
        _paint(src);
    }
    if (motion == MongMotion.read) {
      // 원화에 그려진 책장 앞뒤로만 종이를 넘긴다.
      if (col == 1 && t > .91) _page(554, .27 * _ease(t, .906, 1.157));
      if (col == 3 && t < 1.94) _page(1279, .266 + .734 * _ease(t, 1.61, 1.928));
    }
  }

  void _foreground(MongSheet sheet, int col, double t) {
    switch (sheet.motion) {
      case MongMotion.frisbee when col < 2:
        final frame = _MongActions._poses[MongMotion.frisbee]!.changes[1].frame(sheet.fps);
        final grab = _poseAt(sheet, frame);
        final end = grab.point(const Offset(999, 837));
        final q = (t * sheet.fps / frame).clamp(0.0, 1.0);
        final s = q * (1.18 - .18 * q);
        final center = Offset(565 + (end.dx - 565) * s, 140 + (end.dy - 140) * q - 144 * q * (1 - q));
        _flight(_disc, center, (.405 + grab.tilt) * _ease(q, 0, 1), 1.35 + .47 * s);
      case MongMotion.ball when col == 2:
        // 앞발에서 튀어 올라 품에 안기는 두 시점의 원화에서 공의 중심을 구한다.
        final changes = _MongActions._poses[MongMotion.ball]!.changes;
        final launch = changes[1].frame(sheet.fps);
        final caught = changes[2].frame(sheet.fps);
        final start = _poseAt(sheet, launch - 1).point(_pawBall);
        final end = _poseAt(sheet, caught).point(_heldBall);
        final u = ((t * sheet.fps - launch) / (caught - launch)).clamp(0.0, 1.0);
        final center = Offset(
          start.dx + (end.dx - start.dx) * _ease(u, .26, 1) + 45 * sin(pi * u),
          start.dy + (end.dy - start.dy) * u - 95 * 4 * u * (1 - u),
        );
        _flight(_ball, center, 2.79 * u, _MongPose.scale);
      case MongMotion.ball when col == 1 && t > 1.8:
        final changes = _MongActions._poses[MongMotion.ball]!.changes;
        final start = _poseAt(sheet, changes[3].frame(sheet.fps) - 1).point(_heldBall);
        final end = _poseAt(sheet, changes[4].frame(sheet.fps)).point(_ball.center);
        final u = _ease(t, 1.876, 2.095);
        final center = Offset.lerp(start, end, u)! - Offset(0, 16 * u * (1 - u));
        _flight(_ball, center, -.56 * (1 - u), _MongPose.scale);
      case MongMotion.bark:
        _glow(const Offset(473, 290), -.48, 1.15, _pulse(t - .661, .152) + _pulse(t - 1.16, .176));
      case MongMotion.bell:
        _glow(const Offset(479, 461), -.76, 1.02, _pulse(t - .912, .132) + _pulse(t - 1.417, .127));
      case MongMotion.trophy:
        _glow(const Offset(455, 102), -.73, 1.25, _pulse(t - .6, .209));
      case MongMotion.horn:
        _streamers(t);
      default:
        break;
    }
  }

  void _glow(Offset point, double angle, double size, double strength) {
    if (strength < .01) return;
    rays(
      point,
      angle - .55,
      .55,
      42 * size,
      (11 + 9 * strength) * size,
      7 * size,
      const Color(0xffe89122).withValues(alpha: strength),
    );
  }

  void _flight(Rect src, Offset center, double tilt, double scale) {
    c.save();
    c.translate(center.dx, center.dy);
    c.rotate(tilt);
    c.scale(scale);
    c.drawImageRect(image, src, src.shift(-src.center), ink);
    c.restore();
  }

  void _streamers(double t) {
    final q = (t - .405) / .692;
    if (q <= 0 || q >= 1) return;
    const colors = [0xffdd7454, 0xffe7af46, 0xff46a995, 0xff8187b7];
    final paint = Paint();
    for (var j = 0; j < 19; j++) {
      c.save();
      c.translate(
        310 + (j.isOdd ? 1 : -1) * (135 + (80 + j % 4 * 17) * q),
        190 + 37 * sin(j * 7) - (340 + j % 6 * 24) * q + 563 * q * q,
      );
      c.rotate(q * 9 + j);
      paint.color = Color(colors[j % colors.length]).withValues(alpha: min(1, (1 - q) * 4));
      c.drawRect(const Rect.fromLTWH(-4, -7, 8, 14), paint);
      c.restore();
    }
  }

  // 인형은 물고 있는 귀, 앞발은 어깨를 축으로 돌린다. 축 안쪽은 겹쳐 두어 틈이 나지 않는다.
  void _turn(Rect src, Path moving, Path cut, Offset pivot, double angle, {Path? foreground, double scale = 1}) {
    _without(src, cut);
    c.save();
    c.translate(pivot.dx, pivot.dy);
    c.rotate(angle);
    c.scale(scale);
    c.translate(-pivot.dx, -pivot.dy);
    c.clipPath(moving);
    _paint(src);
    c.restore();
    if (foreground != null) {
      c.save();
      c.clipPath(foreground);
      _paint(src);
      c.restore();
    }
  }

  static final _rabbit = Path()
    ..moveTo(954, 160)
    ..quadraticBezierTo(950, 148, 965, 148)
    ..quadraticBezierTo(976, 146, 988, 152)
    ..lineTo(1069, 152)
    ..lineTo(1069, 281)
    ..lineTo(976, 281)
    ..lineTo(971, 247)
    ..lineTo(953, 245)
    ..lineTo(952, 216)
    ..lineTo(949, 188)
    ..lineTo(956, 164)
    ..close();
  static final _heldEar = Path()
    ..moveTo(956, 159)
    ..lineTo(996, 146)
    ..lineTo(1069, 152)
    ..lineTo(1069, 281)
    ..lineTo(976, 281)
    ..lineTo(971, 247)
    ..lineTo(953, 245)
    ..lineTo(952, 216)
    ..lineTo(949, 188)
    ..lineTo(956, 164)
    ..close();

  static final _bellPaw = Path()
    ..moveTo(560, 588)
    ..lineTo(588, 555)
    ..lineTo(603, 544)
    ..lineTo(646, 529)
    ..lineTo(672, 551)
    ..lineTo(668, 597)
    ..lineTo(612, 601)
    ..lineTo(551, 626)
    ..close();
  static final _bellGap = Path()
    ..moveTo(590, 554)
    ..lineTo(628, 527)
    ..lineTo(671, 533)
    ..lineTo(673, 600)
    ..lineTo(587, 614)
    ..close();

  void _bell(Rect src, double t) {
    final strike = _ease(t, .613, .812) - _ease(t, .966, 1.117) + _ease(t, 1.132, 1.326) - _ease(t, 1.492, 1.663);
    final up = _pulse(t - .5, .21) + _pulse(t - 1.146, .149);
    _turn(src, _bellPaw, _bellGap, const Offset(571, 586), .39 * strike - .113 * up);
  }

  static final _keyPaw = Path()
    ..moveTo(199, 241)
    ..lineTo(245, 203)
    ..lineTo(266, 170)
    ..lineTo(304, 170)
    ..lineTo(304, 209)
    ..lineTo(261, 239)
    ..lineTo(220, 272)
    ..lineTo(197, 258)
    ..close();
  static final _keyGap = Path()
    ..moveTo(236, 216)
    ..lineTo(240, 201)
    ..lineTo(252, 189)
    ..lineTo(265, 178)
    ..lineTo(304, 169)
    ..lineTo(305, 210)
    ..lineTo(259, 240)
    ..lineTo(235, 264)
    ..close();
  static final _screen = Path()
    ..moveTo(234, 345)
    ..lineTo(261, 241)
    ..lineTo(287, 224)
    ..lineTo(354, 205)
    ..lineTo(331, 352)
    ..close();

  void _typing(Rect src, int col, double t) {
    var strike = 0.0;
    for (final at in const [.17, .47, .72, .92, 1.47]) {
      strike += _pulse(t - at, t < at ? .121 : .109);
    }
    final delta = Offset(362.0 * col, 0);
    _turn(
      src,
      _keyPaw.shift(delta),
      _keyGap.shift(delta),
      const Offset(214, 242) + delta,
      .36 * strike,
      foreground: _screen.shift(delta),
    );
  }

  void _page(double spine, double turn) {
    final fold = pi * turn;
    final h = sin(fold), side = cos(fold);
    final tip = Offset(spine + 104 * side, 963 - 65 * h + 9 * max(0.0, -side));
    final curl = Path()
      ..moveTo(spine, 1010)
      ..quadraticBezierTo(spine + 37 * side + 16 * h, 959 - 16 * h, tip.dx, tip.dy)
      ..lineTo(tip.dx + 3 * side, tip.dy + 7)
      ..quadraticBezierTo(spine + 59 * side + 3 * h, 978 - 8 * h, spine, 1014)
      ..close();
    final opacity = min(1.0, 4 * h);
    c.drawPath(
      curl,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(spine, 1012),
          tip,
          [
            const Color(0xffce915d).withValues(alpha: opacity),
            const Color(0xfffff0d5).withValues(alpha: opacity),
            const Color(0xfff9deba).withValues(alpha: opacity),
          ],
          const [0, .48, 1],
        ),
    );
    c.drawPath(
      curl,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = .84
        ..color = const Color(0xffd2935c).withValues(alpha: opacity),
    );
  }

  void _horn(Rect src, double t) {
    // 피리 끝은 같은 크기로 옮기고 감춰진 종이만 드러낸다.
    final paper = _ease(t, .35, .554) - _ease(t, .59, .80);
    final end = 1048 - 62 * (1 - paper);
    c.save();
    c.clipRect(Rect.fromLTRB(end, 470, 1093, 532), clipOp: ui.ClipOp.difference);
    _paint(src);
    c.restore();
    const tip = Rect.fromLTRB(1045, 459, 1088, 515);
    c.drawImageRect(image, tip, tip.shift(Offset(end - 1048, (1 - paper) * 8)), ink);
  }
}
