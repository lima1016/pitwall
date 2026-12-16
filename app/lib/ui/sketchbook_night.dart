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

  void owl() {
    stroke(ink, [-93, 50, -54, 45, 22, 49, 93, 40, 71, 46, -42, 53], width: 5);
    stroke(violet, [
      -43,
      -50,
      -17,
      -35,
      11,
      -36,
      41,
      -52,
      38,
      -17,
      46,
      9,
      35,
      33,
      13,
      44,
      -20,
      43,
      -44,
      24,
      -43,
      -6,
      -37,
      -21,
      -43,
      -50,
    ], fill: true);
    for (final side in [-1.0, 1.0]) {
      oval(ink, side * 17, -9, 15, 16, fill: true);
      stroke(_ink, [side * 24, -7, side * 18, -13, side * 11, -7]);
      stroke(gold, [side * 11, 40, side * 10, 50, side * 15, 42, side * 18, 50]);
      stroke(green, [side * 62, 47, side * 80, 23, side * 85, 34, side * 62, 47], fill: true);
    }
    stroke(gold, [-7, 4, 8, 4, 1, 14, -7, 4], fill: true);
    stroke(pink, [-10, 23, 0, 28, 10, 22]);
  }
}
