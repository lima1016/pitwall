part of 'crew_painter.dart';

class _MongChristmas {
  _MongChristmas(this.c, this.art);
  final Canvas c;
  final ui.Image art;
  final ink = Paint()..filterQuality = FilterQuality.medium;

  static const _tree = Rect.fromLTRB(67, 632, 574, 1240);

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

  // 산타 원화는 털과 코트, 모자, 앞발까지 한 그림이다. 각 칸의 발끝을 같은 바닥에 놓는다.
  void still(ui.Image image, PetMood mood, bool alternate) {
    final left = alternate ? 512.0 : 0.0;
    final (src, feet, scale) = switch (mood) {
      PetMood.idle => (Rect.fromLTWH(left, 0, 512, 401), Offset(left + 256, 374), 1.0),
      PetMood.working => (Rect.fromLTWH(left, 401, 512, 551), Offset(left + 264, 923), .93),
      PetMood.waiting => (const Rect.fromLTRB(0, 952, 512, 1536), const Offset(257, 1513), .88),
      PetMood.done => (const Rect.fromLTRB(512, 952, 1024, 1536), const Offset(768, 1513), .89),
    };
    c.scale(scale);
    c.drawImageRect(image, src, src.shift(-feet), ink);
  }

  // 구를 때 방울이 왼쪽으로 튀어나오므로 이 줄만 칸 경계를 다르게 잡는다.
  Rect? cell(MongMotion motion, int col) {
    if (motion != MongMotion.roll) return null;
    const edges = [0.0, 356.0, 699.0, 1064.0, 1448.0];
    return Rect.fromLTRB(edges[col], 362, edges[col + 1], 707);
  }
}
