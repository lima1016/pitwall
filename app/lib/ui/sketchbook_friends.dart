part of 'sketchbook.dart';

const _title = 'My Best Friends';

enum _Friend {
  elizabeth('Elizabeth'),
  daizy('Daizy'),
  lima('Lima'),
  olivia('Olivia');

  const _Friend(this.label);
  final String label;
}

class SketchbookFriends extends StatelessWidget {
  const SketchbookFriends({super.key, required this.dark, required this.action});
  final bool dark;
  final Widget action;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      // 넓은 화면에서는 양옆의 연과 행성이 들어갈 공간을 둔다.
      final available = box.maxWidth * (box.maxWidth < 700 ? .91 : .60);
      final width = math.min(580.0, math.min(available, box.maxHeight * .86));
      return Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                key: const ValueKey('sketchbook-friends'),
                image: true,
                label: '$_title — ${_Friend.values.map((f) => f.label).join(', ')}',
                child: RepaintBoundary(
                  child: CustomPaint(size: Size(width, width * .44), painter: _FriendsPainter(dark)),
                ),
              ),
              const SizedBox(height: 10),
              action,
            ],
          ),
        ),
      );
    },
  );
}

class _FriendsPainter extends CustomPainter {
  const _FriendsPainter(this.dark);
  final bool dark;

  @override
  void paint(Canvas c, Size size) {
    c.save();
    c.scale(size.width / 500);
    final pencil = _Pencil(c, dark);
    pencil.write(_title, 250, 7, 1.95, pencil.violet);
    pencil.stroke(pencil.pink, [115, 44, 189, 42, 272, 44, 376, 41], width: 2.3);
    pencil.star(72, 26, pencil.gold);
    pencil.star(428, 23, pencil.gold);
    for (final friend in _Friend.values) {
      final x = 70.0 + 120 * friend.index;
      final color = switch (friend) {
        _Friend.elizabeth => dark ? Colors.white : const Color(0xFF72829B),
        _Friend.daizy => dark ? const Color(0xFF9CB4F0) : const Color(0xFF203D78),
        _Friend.lima => pencil.violet,
        _Friend.olivia => pencil.red,
      };
      pencil.at(x, 90, () => pencil.friend(friend, color));
      pencil.write(friend.label, x, 191, 1.22, color);
    }
    c.restore();
  }

  @override
  bool shouldRepaint(_FriendsPainter old) => old.dark != dark;
}

extension _Friends on _Pencil {
  void friend(_Friend person, Color color) {
    final hair = dark ? const Color(0xFFD69D69) : const Color(0xFF774537);
    final bob = person == _Friend.olivia;
    final wavy = person == _Friend.lima;
    final length = bob || wavy ? 22.0 : 59.0;
    // 양쪽 친구와 손을 잇고 맨 바깥쪽 손은 흔든다.
    for (final side in [-1.0, 1.0]) {
      final wave = person.index == 0 && side < 0 || person.index == _Friend.values.length - 1 && side > 0;
      final hand = wave ? 9.0 : 56.0;
      stroke(ink, [side * 14, 37, side * 38, wave ? 31 : 47, side * 59, hand], width: 2.8);
      if (wave) {
        for (final x in [52.0, 60.0, 68.0]) {
          stroke(ink, [side * 59, hand, side * x, hand - 10 + (x - 60).abs() / 2], width: 2.6);
        }
      } else if (side > 0) {
        oval(ink, 60, 56, 4, 3);
      }
      stroke(ink, [side * 9, 66, side * 12, 86, side * 23, 86], width: 3);
      stroke(color, [side * 12, 85, side * 24, 85], width: 5);
    }
    const dress = <double>[-11, 28, 11, 27, 24, 44, 15, 47, 26, 70, -26, 69, -15, 47, -24, 44, -11, 28];
    // 흰옷과 남색 옷은 종이 색에 묻히지 않도록 옷감과 테두리 색을 나눈다.
    if (person == _Friend.elizabeth || person == _Friend.daizy) {
      final fabric = person == _Friend.elizabeth ? Colors.white : const Color(0xFF182F65);
      final path = Path()..moveTo(dress[0], dress[1]);
      for (var j = 2; j < dress.length; j += 2) {
        path.lineTo(dress[j], dress[j + 1]);
      }
      c.drawPath(path, Paint()..color = fabric);
      stroke(color, dress, width: 2.6);
    } else {
      stroke(color, dress, fill: true);
    }
    if (person == _Friend.elizabeth || person == _Friend.daizy) {
      stroke(gold, [0, 58, -9, 48, -6, 43, 0, 47, 6, 43, 10, 48, 0, 58], fill: true);
    } else {
      stroke(gold, [-17, 54, 18, 54], width: 5);
    }
    c.save();
    c.rotate([-.09, .06, .04, -.06][person.index]);
    if (dark) {
      c.drawOval(const Rect.fromLTWH(-28, -28, 56, 56), Paint()..color = const Color(0xFFFFD8B6));
    }
    final faceInk = dark ? _ink : ink;
    oval(faceInk, 0, 0, 28, 28);
    smile(0, 2, color: faceInk);
    stroke(pink, [-22, 9, -16, 8], width: 4);
    stroke(pink, [16, 8, 22, 9], width: 4);
    for (final s in [-1.0, 1.0]) {
      final tip = bob
          ? 35.0
          : person == _Friend.daizy
          ? 43.0
          : 34.0;
      stroke(hair, [
        0,
        -31,
        s * 15,
        -30,
        s * 29,
        -20,
        s * 34,
        -3,
        if (wavy) ...[s * 31, 7, s * 34, 16, s * 39, 19, s * 34, 23, s * 28, 23] else ...[s * tip, length],
        s * 24,
        length - 2,
        s * 26,
        3,
        s * 23,
        -11,
        s * 10,
        -15,
        0,
        -23,
      ], fill: true);
      if (wavy) {
        stroke(hair, [s * 27, -17, s * 30, -5, s * 28, 7, s * 30, 16, s * 35, 20], width: 2);
      } else {
        stroke(hair, [s * 27, -17, s * 29, 10, s * (tip - 4), length - 3], width: 2);
      }
    }
    if (bob) {
      stroke(hair, [-23, -17, -20, -9, -11, -13, -7, -8, -2, -14, 4, -9, 13, -12, 20, -8, 24, -19, 0, -29], fill: true);
    }
    if (!bob && !wavy) {
      at(person == _Friend.daizy ? -25 : 25, -22, () {
        stroke(person == _Friend.daizy ? red : violet, [-12, -7, 12, 5, 11, -8, -11, 7], fill: true);
        oval(gold, 0, 0, 3, 3, fill: true);
      });
    }
    c.restore();
  }

  // 한 글자씩 기울기와 높이를 달리해서 공책에 쓴 글씨처럼 그린다.
  void write(String text, double center, double y, double scale, Color color) {
    double advance(String ch) => ch == 'i' || ch == 'l'
        ? 6
        : ch == ' '
        ? 7
        : ch == 'M' || ch == 'm'
        ? 14
        : 11;
    final width = text.split('').fold<double>(0, (w, ch) => w + advance(ch));
    c.save();
    c.translate(center - width * scale / 2, y);
    c.scale(scale);
    for (final ch in text.split('')) {
      if (ch != ' ') {
        c.save();
        c.translate(0, jitter() * 1.2);
        c.rotate(jitter() * .085);
        for (final line in _letters[ch]!) {
          stroke(color, line, width: 1.85);
        }
        c.restore();
      }
      c.translate(advance(ch), 0);
    }
    c.restore();
  }
}

const _letters = <String, List<List<double>>>{
  'M': [
    [0, 14, 1, 0, 6, 8, 11, 0, 12, 14],
  ],
  'y': [
    [0, 5, 4, 13],
    [9, 5, 2, 19],
  ],
  'B': [
    [1, 14, 0, 0, 6, 0, 8, 3, 6, 6, 1, 7, 7, 7, 9, 11, 6, 14, 0, 14],
  ],
  'e': [
    [1, 10, 8, 9, 7, 6, 4, 5, 1, 7, 1, 12, 4, 14, 8, 13],
  ],
  's': [
    [8, 6, 4, 5, 1, 7, 3, 9, 7, 10, 8, 12, 5, 14, 1, 13],
  ],
  't': [
    [4, 1, 4, 13, 7, 14],
    [0, 6, 8, 5],
  ],
  'F': [
    [1, 14, 1, 0, 9, 0],
    [1, 7, 7, 6],
  ],
  'r': [
    [1, 5, 1, 14],
    [1, 10, 4, 6, 8, 5],
  ],
  'i': [
    [2, 5, 2, 14],
    [2, 0, 2, 1],
  ],
  'n': [
    [1, 5, 1, 14],
    [1, 9, 5, 5, 8, 6, 8, 14],
  ],
  'd': [
    [8, 0, 8, 14, 8, 7, 4, 5, 1, 8, 1, 12, 4, 14, 8, 12],
  ],
  'D': [
    [1, 14, 1, 0, 6, 1, 9, 5, 8, 11, 5, 14, 1, 14],
  ],
  'a': [
    [8, 6, 4, 5, 1, 8, 1, 12, 4, 14, 8, 11, 8, 5, 8, 14],
  ],
  'z': [
    [1, 5, 8, 5, 1, 14, 9, 14],
  ],
  'O': [
    [5, 0, 1, 2, 0, 9, 2, 13, 6, 14, 9, 10, 9, 4, 6, 0, 4, 0],
  ],
  'l': [
    [2, 0, 2, 14],
  ],
  'v': [
    [0, 5, 4, 14, 9, 5],
  ],
  'E': [
    [9, 0, 1, 0, 1, 14, 9, 14],
    [1, 7, 7, 7],
  ],
  'b': [
    [1, 0, 1, 14, 1, 9, 5, 5, 8, 7, 8, 12, 5, 14, 1, 13],
  ],
  'h': [
    [1, 0, 1, 14, 1, 9, 5, 5, 8, 6, 8, 14],
  ],
  'L': [
    [1, 0, 1, 14, 9, 14],
  ],
  'm': [
    [1, 5, 1, 14, 1, 9, 4, 5, 6, 7, 6, 14, 6, 9, 10, 5, 12, 7, 12, 14],
  ],
};
