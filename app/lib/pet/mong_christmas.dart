part of 'crew_painter.dart';

// 좌표는 각 원화에서 모자 털 밑단의 가운데와 목도리 방울의 중심, 너비, 회전각이다.
typedef _Fit = (double, double, double, double);

class _MongChristmas {
  _MongChristmas(this.c, this.art);
  final Canvas c;
  final ui.Image art;
  final ink = Paint()..filterQuality = FilterQuality.medium;

  static const _hat = Rect.fromLTRB(2, 108, 613, 541);
  static const _scarf = Rect.fromLTRB(616, 167, 1254, 518);
  static const _tree = Rect.fromLTRB(67, 632, 574, 1240);
  static const _candy = Rect.fromLTRB(687, 702, 1169, 1177);

  static final _drift = Path()
    ..moveTo(21, 554)
    ..cubicTo(10, 521, 81, 502, 170, 515)
    ..cubicTo(241, 526, 309, 487, 423, 509)
    ..cubicTo(529, 527, 581, 500, 604, 544)
    ..cubicTo(650, 585, 546, 606, 449, 601)
    ..cubicTo(342, 625, 249, 601, 179, 605)
    ..cubicTo(89, 613, 7, 583, 21, 554)
    ..close();
  static final _snow = Paint()
    ..shader = ui.Gradient.linear(
      const Offset(0, 521),
      const Offset(0, 614),
      const [Color(0xffdeefff), Color(0xfffffdfa), Color(0xffbad9f4)],
      const [0, .54, 1],
    );

  static final _crystal = _makeCrystal();
  static final _frost = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeWidth = 2.7;

  static Path _makeCrystal() {
    final path = Path();
    for (var i = 0; i < 6; i++) {
      final a = pi * i / 3;
      final arm = Offset.fromDirection(a, 15);
      path
        ..moveTo(0, 0)
        ..lineTo(arm.dx, arm.dy);
      for (final side in [-1, 1]) {
        final tip = arm * .54 + Offset.fromDirection(a + side, 6);
        path
          ..moveTo(arm.dx * .54, arm.dy * .54)
          ..lineTo(tip.dx, tip.dy);
      }
    }
    return path;
  }

  void _flake(Offset at, double scale, double tilt, Color color) {
    c.save();
    c.translate(at.dx, at.dy);
    c.rotate(tilt);
    c.scale(scale);
    c.drawPath(_crystal, _frost..color = color);
    c.restore();
  }

  // 640 화면 안에 눈밭을 한 번만 그린 뒤, 모자가 점프할 여백을 발밑 기준으로 남긴다.
  void scene(double seconds) {
    final fluff = Paint();
    for (var i = 0; i < 25; i++) {
      final f = (i * .38197 + seconds * (.126 + .019 * (i % 4))) % 1;
      final x = 40 + (i * 163 % 548) + 17 * sin(i + f * 9);
      final point = Offset(x, 15 + f * 548);
      final radius = 3.0 + i % 5;
      final opacity = min(1.0, min(f, 1 - f) * 8);
      if (i == 0 || i == 3 || i == 17) {
        _flake(point, 1.14, f * 3, const Color(0xffaddbff).withValues(alpha: opacity));
      } else {
        c.drawCircle(point, radius + 1.6, fluff..color = const Color(0xff9bc9ee).withValues(alpha: .52 * opacity));
        c.drawCircle(point, radius, fluff..color = const Color(0xfff6fcff).withValues(alpha: .95 * opacity));
      }
    }
    c.drawPath(_drift, _snow);
    c.drawOval(const Rect.fromLTWH(128, 535, 412, 51), fluff..color = const Color(0x295e94c8));
    c.drawImageRect(art, _tree, const Rect.fromLTWH(11, 302, 210, 252), ink);
    for (final dot in const [Offset(74, 572), Offset(138, 581), Offset(492, 583), Offset(580, 553)]) {
      c.drawOval(Rect.fromCenter(center: dot, width: 26, height: 11), fluff..color = const Color(0xffcfe7fc));
      c.drawOval(
        Rect.fromCenter(center: dot.translate(-2, -3), width: 23, height: 9),
        fluff..color = const Color(0xffffffff),
      );
    }
    c.translate(338, 562);
    c.scale(.90);
    c.translate(-320, -562);
  }

  void _wear(Rect src, _Fit fit) {
    final (x, y, w, angle) = fit;
    final h = w * src.height / src.width;
    c.save();
    c.translate(x, y);
    c.rotate(angle);
    final dst = src == _hat ? Rect.fromLTWH(-w * .56, -h * .92, w, h) : Rect.fromLTWH(-w * .5, -h * .54, w, h);
    c.drawImageRect(art, src, dst, ink);
    c.restore();
  }

  void still(PetMood mood, Offset feet, bool open) {
    c.save();
    c.translate(-feet.dx, -feet.dy);
    switch (mood) {
      case PetMood.idle:
        _wear(_hat, open ? (154, 225, 251, -.39) : (160, 218, 251, -.39));
        _wear(_scarf, (372, 270, 180, -1.19));
      case PetMood.working:
        _wear(_hat, (222, 89, 215, -.32));
        _wear(_scarf, (268, 284, 189, -.07));
      case PetMood.waiting:
        _wear(_hat, (487, 205, 578, -.41));
        _wear(_scarf, (640, 685, 485, -.12));
      case PetMood.done:
        _wear(_hat, (211, 78, 196, -.31));
        _wear(_scarf, (273, 266, 172, .02));
    }
    c.restore();
  }

  // 동작마다 원화 네 칸의 자세가 다르다. 앞발이나 소품에 가려진 목도리는 그리지 않는다.
  static const _fits = <MongMotion, List<(_Fit, _Fit?)>>{
    MongMotion.plush: [
      ((171, 105, 181, -.27), (193, 251, 141, .01)),
      ((535, 120, 181, -.25), (554, 263, 114, .04)),
      ((860, 74, 163, -.39), (896, 232, 125, -.02)),
      ((1212, 96, 156, -.35), (1240, 239, 118, .02)),
    ],
    MongMotion.roll: [
      ((93, 481, 150, -.55), (203, 571, 78, -1.1)),
      ((483, 442, 136, -.38), (539, 542, 98, -.19)),
      ((804, 471, 145, -.68), (934, 536, 69, -.58)),
      ((1171, 503, 158, -.43), (1273, 576, 86, -1.03)),
    ],
    MongMotion.ball: [
      ((171, 878, 147, -.14), (157, 995, 71, .14)),
      ((516, 838, 151, -.29), (525, 960, 91, .13)),
      ((886, 778, 126, -.35), (898, 898, 91, .16)),
      ((1241, 804, 145, -.2), (1270, 917, 106, -.04)),
    ],
    MongMotion.typing: [
      ((157, 90, 153, -.3), (178, 231, 110, .17)),
      ((519, 90, 153, -.3), (540, 231, 110, .17)),
      ((903, 142, 163, .03), (907, 266, 64, .22)),
      ((1259, 63, 146, -.33), (1276, 217, 88, .03)),
    ],
    MongMotion.delivery: [
      ((206, 457, 113, -.19), (208, 565, 78, .34)),
      ((563, 444, 121, -.22), (565, 543, 75, .45)),
      ((932, 464, 116, -.23), (939, 572, 75, .27)),
      ((1288, 482, 116, -.2), (1303, 586, 78, .24)),
    ],
    MongMotion.read: [
      ((183, 854, 162, -.08), null),
      ((544, 821, 156, -.27), (553, 950, 93, .01)),
      ((894, 808, 151, -.25), (915, 940, 77, .15)),
      ((1250, 803, 153, -.31), (1267, 935, 115, .1)),
    ],
    MongMotion.bark: [
      ((184, 88, 149, -.43), (206, 231, 116, .08)),
      ((554, 142, 158, -.29), (572, 286, 104, .09)),
      ((905, 75, 151, -.46), (935, 234, 134, .07)),
      ((1257, 54, 139, -.4), (1310, 214, 128, .07)),
    ],
    MongMotion.bell: [
      ((161, 444, 146, -.28), (180, 575, 118, .07)),
      ((506, 439, 143, -.36), (538, 560, 108, .07)),
      ((903, 470, 160, -.02), (894, 589, 101, .22)),
      ((1219, 434, 153, -.39), (1252, 568, 126, .02)),
    ],
    MongMotion.beg: [
      ((164, 800, 148, -.29), (196, 939, 118, .08)),
      ((516, 778, 147, -.35), null),
      ((876, 781, 144, -.29), (919, 914, 97, .04)),
      ((1224, 794, 148, -.33), null),
    ],
    MongMotion.trophy: [
      ((159, 80, 149, -.37), (199, 211, 120, .02)),
      ((512, 81, 147, -.37), null),
      ((835, 67, 113, -.49), (918, 195, 90, -.21)),
      ((1222, 81, 148, -.34), null),
    ],
    MongMotion.horn: [
      ((152, 459, 159, -.3), (188, 583, 117, .03)),
      ((511, 463, 159, -.29), (549, 584, 117, .03)),
      ((859, 462, 159, -.31), (903, 580, 116, .06)),
      ((1232, 464, 159, -.3), (1272, 583, 117, .03)),
    ],
    MongMotion.frisbee: [
      ((164, 860, 132, -.44), (185, 981, 91, .08)),
      ((531, 798, 126, -.44), (532, 901, 74, .15)),
      ((890, 776, 124, -.48), (904, 879, 84, .08)),
      ((1297, 852, 143, -.34), (1299, 959, 92, .13)),
    ],
  };

  // 인형 머리와 물고 있는 귀, 앞으로 뻗은 발은 목도리 앞에 보인다.
  static final _scarfClips =
      <(MongMotion, int), Path>{
        (MongMotion.plush, 0): _MongLinkPainter._toy,
        (MongMotion.plush, 1): Path()
          ..moveTo(554, 221)
          ..lineTo(580, 218)
          ..lineTo(588, 245)
          ..quadraticBezierTo(636, 251, 634, 316)
          ..lineTo(515, 316)
          ..quadraticBezierTo(521, 253, 560, 246)
          ..close(),
        (MongMotion.ball, 2): Path()
          ..moveTo(838, 942)
          ..quadraticBezierTo(887, 867, 928, 899)
          ..lineTo(949, 897)
          ..lineTo(949, 935)
          ..close(),
        (MongMotion.delivery, 1): Path()
          ..moveTo(499, 563)
          ..quadraticBezierTo(550, 545, 608, 557)
          ..lineTo(608, 590)
          ..lineTo(499, 590)
          ..close(),
      }.map(
        (key, front) => MapEntry(
          key,
          Path()
            ..fillType = PathFillType.evenOdd
            ..addRect(const Rect.fromLTWH(0, 0, 1448, 1086))
            ..addPath(front, Offset.zero),
        ),
      );

  void dress(MongMotion motion, int col) {
    final (hat, scarf) = _fits[motion]![col];
    _wear(_hat, hat);
    if (scarf == null) return;
    final clip = _scarfClips[(motion, col)];
    if (clip == null) {
      _wear(_scarf, scarf);
    } else {
      c.save();
      c.clipPath(clip);
      _wear(_scarf, scarf);
      c.restore();
    }
  }

  // 공중에 뜬 공과 원반, 입에 문 인형은 각 소품을 따로 회전할 때 꾸민다.
  void toys(MongMotion motion, int col, double t) {
    switch (motion) {
      case MongMotion.plush when col != 2:
        bunny(col);
      case MongMotion.ball when col == 0 || col == 1 && t <= 1.8 || col == 3:
        _ball(col);
      case MongMotion.bell:
        bell(col);
      case MongMotion.frisbee when col == 2:
        disc(const Offset(999, 832), 0);
      case MongMotion.frisbee when col == 3:
        disc(const Offset(1379, 933), .43);
      default:
        break;
    }
  }

  void bunny(int col) {
    const collars = <_Fit>[(207, 307, 47, 0), (577, 307, 47, 0), (999, 215, 47, -.26), (1392, 227, 46, -.94)];
    _wear(_scarf, collars[col]);
  }

  void bell(int col) {
    const centers = [Offset(281, 656), Offset(641, 656), Offset(1000, 658), Offset(1367, 656)];
    _flake(centers[col], .96, .5, const Color(0xfffff2c9));
  }

  void disc(Offset center, double angle) => _flake(center, 1.16, angle, const Color(0xfffff5cd));

  void peppermint(Offset center) {
    c.drawImageRect(art, _candy, Rect.fromCircle(center: center, radius: 41.5), ink);
  }

  static final _underPaws = Path()
    ..moveTo(1250, 1049)
    ..lineTo(1250, 991)
    ..quadraticBezierTo(1299, 999, 1299, 973)
    ..quadraticBezierTo(1318, 993, 1340, 980)
    ..lineTo(1340, 1054)
    ..lineTo(1250, 1054)
    ..close();

  void _ball(int col) {
    if (col == 3) {
      c.save();
      c.clipPath(_underPaws);
      peppermint(_MongProps._heldBall);
      c.restore();
    } else {
      peppermint(col == 0 ? _MongProps._ball.center : _MongProps._pawBall);
    }
  }
}
