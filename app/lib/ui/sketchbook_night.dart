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

  void pine() {
    stroke(ink, [0, 112, 1, 136], width: 5);
    stroke(green, [
      0,
      0,
      -25,
      45,
      -14,
      42,
      -36,
      80,
      -18,
      75,
      -44,
      117,
      43,
      114,
      20,
      76,
      36,
      78,
      14,
      43,
      26,
      46,
      0,
      0,
    ], fill: true);
  }

  void camp() {
    stroke(green, [2, 151, 73, 143, 158, 148, 260, 145, 218, 153, 65, 152], width: 4);
    at(205, 6, pine);
    at(11, 20, () {
      stroke(blue, [19, 124, 80, 27, 145, 31, 184, 121, 19, 124], fill: true);
      stroke(gold, [19, 124, 80, 27, 126, 121, 19, 124], fill: true);
      stroke(violet, [48, 122, 79, 71, 100, 122, 48, 122], fill: true);
      stroke(ink, [80, 28, 79, -5], width: 3);
      stroke(pink, [79, -5, 113, 4, 80, 15], fill: true);
      stroke(ink, [145, 31, 204, 123]);
      stroke(ink, [81, 30, 1, 126]);
    });
    star(36, 32, gold);
    star(150, 10, violet);
  }

  void fire() {
    stroke(ink, [-32, 79, 36, 63, -28, 66, 29, 81], width: 5);
    stroke(red, [-17, 60, -29, 42, -23, 19, -13, 32, 3, 1, 15, 31, 24, 21, 27, 42, 16, 61, -17, 60], fill: true);
    stroke(gold, [-10, 60, -14, 47, -4, 33, 2, 44, 10, 28, 16, 52, 9, 61, -10, 60], fill: true);
    stroke(gold, [-36, 17, -41, 9]);
    stroke(gold, [25, 7, 29, 1]);
  }

  void bear() {
    // 별 이불을 덮고 잠든 곰.
    oval(ink, 62, 56, 15, 15, fill: true);
    oval(ink, 140, 54, 16, 15, fill: true);
    oval(ink, 102, 80, 51, 39, fill: true);
    stroke(_ink, [66, 77, 73, 82, 82, 78]);
    stroke(_ink, [120, 76, 129, 81, 137, 75]);
    stroke(_ink, [95, 84, 107, 84, 101, 90, 95, 84], fill: true);
    stroke(pink, [66, 90, 77, 89], width: 5);
    stroke(pink, [130, 89, 140, 88], width: 5);
    stroke(violet, [16, 143, 32, 115, 70, 100, 127, 105, 181, 111, 208, 142, 16, 143], fill: true);
    oval(ink, 67, 107, 14, 10, fill: true);
    oval(ink, 139, 106, 14, 10, fill: true);
    star(102, 124, gold);
    star(166, 126, blue);
    stroke(blue, [152, 26, 166, 24, 156, 37, 170, 35]);
    stroke(blue, [178, 4, 198, 1, 184, 18, 205, 15]);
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
