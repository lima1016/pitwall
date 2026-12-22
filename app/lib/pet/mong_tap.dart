part of 'crew_painter.dart';

// 종을 치던 두 번째 자세를 그대로 쓴다. 어깨만 축으로 두고 스카프는 원래 자리에 덮는다.
extension _MongTap on _Mong {
  static final _paw = Path()
    ..moveTo(585, 552)
    ..lineTo(620, 528)
    ..lineTo(669, 531)
    ..lineTo(672, 598)
    ..lineTo(618, 606)
    ..lineTo(590, 610)
    ..quadraticBezierTo(576, 610, 565, 605)
    ..quadraticBezierTo(560, 601, 564, 593)
    ..lineTo(577, 571)
    ..close();
  static final _gap = _gapWithBell(_bellMask);
  static final _santaGap = _gapWithBell(_bellMask.shift(const Offset(-12, 0)));
  static Path _gapWithBell(Path bell) => Path()
    ..moveTo(587.5, 550)
    ..lineTo(620, 526)
    ..lineTo(674, 530)
    ..lineTo(674, 600)
    ..lineTo(622, 607)
    ..lineTo(570, 615)
    ..quadraticBezierTo(575, 601, 573, 590)
    ..quadraticBezierTo(585, 566, 587.5, 550)
    ..close()
    ..addPath(bell, Offset.zero);
  static final _scarf = Path()
    ..moveTo(524, 531)
    ..lineTo(586, 530)
    ..lineTo(587, 551)
    ..quadraticBezierTo(583, 568, 558, 603.4)
    ..lineTo(523, 581)
    ..close();
  static final _bellMask = Path()
    ..moveTo(583, 704)
    ..lineTo(591, 676)
    ..lineTo(596, 665)
    ..lineTo(595, 648)
    ..lineTo(610, 630)
    ..lineTo(623, 606)
    ..lineTo(661, 606)
    ..lineTo(681, 631)
    ..lineTo(703, 673)
    ..lineTo(701, 704)
    ..close();
  static final _bellShape = Path()
    ..moveTo(232, 697)
    ..lineTo(231, 674)
    ..lineTo(241, 660)
    ..lineTo(250, 640)
    ..lineTo(268, 633)
    ..lineTo(268, 613)
    ..lineTo(287, 600)
    ..lineTo(296, 611)
    ..lineTo(294, 631)
    ..lineTo(312, 636)
    ..lineTo(323, 662)
    ..lineTo(336, 676)
    ..lineTo(334, 700)
    ..close();
  static final _santaBell = Path()
    ..moveTo(216, 701)
    ..lineTo(222, 673)
    ..lineTo(232, 644)
    ..lineTo(253, 632)
    ..lineTo(253, 601)
    ..lineTo(335, 601)
    ..lineTo(335, 701)
    ..close();

  void tap(double t, {bool movingBell = false}) {
    final down = _ease(t, 3.69, 4.48);
    final wave = _ease(t, -.42, .42) - down;
    double knock(double at, double lead, double rest) => _ease(t, at - lead, at) - _ease(t, at + .024, at + rest);
    final beat = knock(.87, .158, .235) + .90 * knock(1.4, .15, .29);
    final wind = _pulse(t - .62, .22) + .84 * _pulse(t - 1.174, .16);
    final look = _pulse(t - 2.85, .9);
    final h = 1.65 * wave + 2 * look - 1.5 * beat;
    final tilt = -.049 * wave + .034 * beat - .055 * look - .023 * _pulse(t - 4.24, .35);
    final x = -6 * wave + 10 * beat - 6 * look - 12 * down;
    final angle = -.018 - .37 * wave - .066 * wind + .227 * beat + .064 * look + .10 * down;
    final scale = 1 + .02 * wave + .105 * beat;
    const src = Rect.fromLTRB(358, 359, 717, 711);
    final pose = _MongPose(1, const Offset(534, 694), x, h, tilt, 40);
    _shadow(x, h);
    c.save();
    pose.apply(c);
    _turn(src, _paw, winter == null ? _gap : _santaGap, const Offset(573, 586), angle, foreground: _scarf, scale: scale);
    c.restore();
    if (movingBell && t < .4) {
      final u = _ease(t, -.39, .4);
      c.save();
      c.translate(464 + 279 * u, 507 + 39 * u);
      c.rotate(-.18 * u);
      c.scale(1.35);
      c.translate(winter == null ? -281 : -270, -653);
      final bell = winter == null ? _bellShape : _santaBell;
      c.clipPath(bell);
      _paint(winter == null ? const Rect.fromLTRB(229, 598, 338, 701) : bell.getBounds());
      c.restore();
    }
    for (final at in const [.87, 1.4]) {
      final q = (t - at + .024) / .32;
      if (q <= 0 || q >= 1) continue;
      final u = 1 - (1 - q) * (1 - q);
      final center = pose.point(
        const Offset(573, 586) + Offset(58 * cos(angle) + 17 * sin(angle), 58 * sin(angle) - 17 * cos(angle)) * scale,
      );
      final paint = Paint()
        ..strokeWidth = 6 - 2.4 * u
        ..strokeCap = StrokeCap.round
        ..color = const Color(0xffe58b2c).withValues(alpha: min(1.0, q * 11) * (1 - q * q));
      for (var i = -1; i <= 1; i++) {
        final dir = Offset.fromDirection(-.44 + .57 * i);
        final start = center + dir * (43 + 23 * u);
        c.drawLine(start, start + dir * ((i == 0 ? 20 : 13) * (1 - .4 * u)), paint);
      }
    }
  }
}
