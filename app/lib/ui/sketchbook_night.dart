part of 'sketchbook.dart';

extension _Night on _Pencil {
  void moon() {
    stroke(
      gold,
      [
        78,
        5,
        53,
        3,
        29,
        12,
        12,
        30,
        7,
        55,
        11,
        79,
        29,
        101,
        56,
        111,
        84,
        108,
        104,
        93,
        115,
        72,
        94,
        82,
        72,
        79,
        53,
        65,
        48,
        42,
        57,
        20,
        78,
        5,
      ],
      fill: true,
      width: 4,
    );
    stroke(_ink, [19, 50, 24, 54, 29, 51], width: 2.5);
    stroke(_ink, [36, 50, 40, 53, 44, 49], width: 2.5);
    stroke(_ink, [28, 62, 34, 65, 39, 61], width: 2.5);
    stroke(pink, [18, 60, 22, 59]);
    star(99, 37, ink);
    star(157, 15, blue);
    star(139, 110, pink);
  }

  void comet() {
    stroke(blue, [49, 64, 89, 48, 136, 32, 203, 27], width: 5);
    stroke(violet, [51, 76, 112, 57, 174, 51], width: 4);
    stroke(pink, [43, 53, 106, 26, 152, 14, 193, 10], width: 4);
    stroke(gold, [10, 49, 33, 60, 53, 46, 51, 70, 70, 83, 46, 88, 39, 111, 25, 91, 1, 95, 15, 74, 10, 49], fill: true);
    star(102, 94, ink);
    star(190, 77, gold);
    star(4, 8, violet);
  }

  void constellation() {
    const stars = [(-27.0, -18.0), (17.0, 4.0), (35.0, 43.0), (4.0, 68.0), (-20.0, 41.0)];
    stroke(blue, [
      for (final (x, y) in stars) ...[x, y],
    ], width: 1.8);
    for (final (x, y) in stars) {
      oval(gold, x, y, 4, 4, fill: true);
    }
    star(-16, 104, pink);
  }

  void sleepyFace(double x, double y, Color pen) {
    at(x, y, () {
      stroke(pen, [-18, -2, -13, 2, -9, 2, -5, -2], width: 2.8);
      stroke(pen, [5, -2, 10, 2, 14, 1, 18, -3], width: 2.8);
      stroke(pen, [-5, 9, 0, 12, 6, 8], width: 2.5);
    });
  }

  void saucer() {
    c.rotate(-.18);
    // 유리 돔 안에서 별을 보며 웃는 조종사.
    stroke(blue, [-47, 1, -44, -23, -32, -43, -14, -51, 9, -53, 30, -44, 42, -27, 47, 1], fill: true);
    stroke(ink, [-36, -23, -30, -34, -22, -39], width: 4);
    for (final side in [-1.0, 1.0]) {
      stroke(green, [side * 11, -23, side * 19, -35]);
      oval(gold, side * 19, -35, 3, 3, fill: true);
    }
    c.save();
    c.clipRect(const Rect.fromLTRB(-30, -30, 30, 1));
    c.drawOval(const Rect.fromLTWH(-27, -27, 54, 42), Paint()..color = green);
    oval(green, 0, -6, 27, 21);
    smile(0, -16, color: _ink);
    stroke(pink, [-20, -8, -16, -8], width: 5);
    stroke(pink, [16, -8, 20, -8], width: 5);
    c.restore();

    stroke(violet, [-76, 12, -45, 0, 4, 2, 46, 0, 76, 12, 68, 25, 37, 36, -28, 36, -63, 27], fill: true);
    stroke(ink, [-74, 13, -42, 18, 0, 20, 44, 17, 75, 12], width: 3);
    for (final x in [-40.0, 0.0, 40.0]) {
      oval(gold, x, x == 0 ? 28 : 25, 5, 4, fill: true);
    }
    stroke(blue, [-26, 46, -37, 59], width: 4);
    stroke(blue, [0, 48, -3, 68], width: 4);
    stroke(blue, [23, 47, 30, 59], width: 4);
  }
}
