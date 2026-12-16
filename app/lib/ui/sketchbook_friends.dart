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
  const SketchbookFriends({super.key, required this.dark, this.action});
  final bool dark;
  final Widget? action;

  static Widget miniature({required bool dark, Key? key}) => FittedBox(
    key: key,
    child: CustomPaint(size: const Size(500, 140), painter: _FriendsPainter(dark, miniature: true)),
  );

  Widget _picture(double width) => Semantics(
    key: const ValueKey('sketchbook-friends'),
    image: true,
    label: '$_title — ${_Friend.values.map((f) => f.label).join(', ')}',
    child: RepaintBoundary(
      child: CustomPaint(size: Size(width, width * .44), painter: _FriendsPainter(dark)),
    ),
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      // 넓은 화면에서는 양옆의 연과 행성이 들어갈 공간을 둔다.
      final available = box.maxWidth * (box.maxWidth < 700 ? .91 : .60);
      final width = math.min(580.0, math.min(available, box.maxHeight * .86));
      final picture = _picture(width);
      if (action == null) return Center(child: picture);
      return Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              picture,
              const SizedBox(height: 10),
              action!,
            ],
          ),
        ),
      );
    },
  );
}

class _FriendsPainter extends CustomPainter {
  const _FriendsPainter(this.dark, {this.miniature = false});
  final bool dark;
  final bool miniature;

  @override
  void paint(Canvas c, Size size) {
    c.save();
    c.scale(size.width / 500);
    final pencil = _Pencil(c, dark);
    if (miniature) {
      c.translate(0, -48);
    } else {
      pencil.write(_title, 250, 7, 1.95, pencil.violet);
      pencil.stroke(pencil.pink, [115, 44, 189, 42, 272, 44, 376, 41], width: 2.3);
      pencil.star(72, 26, pencil.gold);
      pencil.star(428, 23, pencil.gold);
    }
    for (final friend in _Friend.values) {
      final x = 70.0 + 120 * friend.index;
      final color = switch (friend) {
        _Friend.elizabeth => dark ? Colors.white : const Color(0xFF72829B),
        _Friend.daizy => dark ? const Color(0xFF9CB4F0) : const Color(0xFF203D78),
        _Friend.lima => pencil.violet,
        _Friend.olivia => pencil.red,
      };
      pencil.at(x, 90, () => pencil.friend(friend, color));
      if (!miniature) pencil.write(friend.label, x, 191, 1.22, color);
    }
    c.restore();
  }

  @override
  bool shouldRepaint(_FriendsPainter old) => old.dark != dark || old.miniature != miniature;
}

extension _Friends on _Pencil {
  void friend(_Friend person, Color color) {
    final hair = switch (person) {
      _Friend.elizabeth => const Color(0xFF80503E),
      _Friend.daizy => const Color(0xFF623D38),
      _Friend.lima => const Color(0xFF955737),
      _Friend.olivia => const Color(0xFF70433D),
    };
    final bob = person == _Friend.olivia;
    final wavy = person == _Friend.lima;
    final skin = dark ? const Color(0xFFF3BC9D) : const Color(0xFFFFDABD);
    void limb(Path path) {
      c.drawPath(path, _line(_ink, 7.5));
      c.drawPath(path, _line(skin, 5));
    }

    // 이웃끼리 같은 손 위치를 공유한다. 가운데 두 친구는 손을 높이 든다.
    const hands = [1.0, 53.0, 18.0, 49.0, -8.0];
    for (final side in [-1.0, 1.0]) {
      final joint = person.index + (side > 0 ? 1 : 0);
      final wave = joint == 0 || joint == hands.length - 1;
      final hand = hands[joint];
      limb(
        Path()
          ..moveTo(side * 16, 38)
          ..quadraticBezierTo(side * 43, wave ? 41 : hand * .55 + 23, side * 60, hand),
      );
      if (wave || side < 0) {
        final x = side * 60;
        c.drawCircle(Offset(x, hand), 5.5, Paint()..color = _ink);
        c.drawCircle(Offset(x, hand), 4.5, Paint()..color = skin);
        if (wave) {
          stroke(skin, [x, hand, x - side * 5, hand - 5], width: 5);
          stroke(gold, [x - side * 10, hand - 12, x - side * 13, hand - 18], width: 3);
          stroke(gold, [x, hand - 13, x + side * 2, hand - 22], width: 3);
        }
      }
      final kick = person == _Friend.elizabeth && side < 0 || person == _Friend.olivia && side > 0;
      final foot = side * (kick ? 35.0 : 15.0);
      final y = kick ? 74.0 : 86.0;
      limb(
        Path()
          ..moveTo(side * 10, 66)
          ..lineTo(side * 14, 81)
          ..lineTo(foot, y),
      );
      c.drawLine(Offset(foot, y), Offset(foot + side * 8, y - (kick ? 5 : 0)), _line(color, 8));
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
    c.translate(0, [3.0, 0.0, 4.0, 1.0][person.index]);
    c.rotate([.18, -.10, .15, -.19][person.index]);
    // 머리카락은 얼굴 뒤에서 한 덩어리로 그리고 앞머리만 볼 위에 겹친다.
    final locks = Path()
      ..moveTo(0, -34)
      ..cubicTo(25, -35, 37, -20, 36, 2);
    if (wavy) {
      locks
        ..cubicTo(30, 17, 46, 19, 40, 24)
        ..quadraticBezierTo(34, 30, 18, 23);
    } else if (bob) {
      locks
        ..lineTo(37, 21)
        ..lineTo(18, 23);
    } else {
      locks
        ..lineTo(40, 49)
        ..quadraticBezierTo(30, 58, 21, 48)
        ..lineTo(18, 23);
    }
    locks
      ..lineTo(0, 9)
      ..lineTo(-18, 23);
    if (wavy) {
      locks
        ..quadraticBezierTo(-34, 30, -40, 23)
        ..cubicTo(-44, 19, -31, 17, -36, 2);
    } else if (bob) {
      locks
        ..lineTo(-37, 22)
        ..lineTo(-36, 2);
    } else {
      locks
        ..lineTo(-21, 48)
        ..quadraticBezierTo(-31, 58, -40, 48)
        ..lineTo(-36, 2);
    }
    locks
      ..cubicTo(-36, -21, -20, -35, 0, -34)
      ..close();
    c.drawPath(locks, Paint()..color = hair);
    c.drawPath(locks, _line(dark ? const Color(0xFFD9A580) : _ink, 2.3));
    c.drawOval(const Rect.fromLTWH(-31, -23, 62, 54), Paint()..color = skin);
    oval(_ink, 0, 4, 31, 27);
    final fringe = Path()
      ..moveTo(-31, 1)
      ..quadraticBezierTo(-32, -30, 0, -30)
      ..quadraticBezierTo(31, -31, 31, 0);
    if (bob) {
      fringe
        ..lineTo(24, -6)
        ..lineTo(14, -5)
        ..lineTo(11, -11)
        ..lineTo(9, -5)
        ..lineTo(-19, -6)
        ..lineTo(-26, -9);
    } else {
      fringe
        ..quadraticBezierTo(11, -6, -4, -18)
        ..quadraticBezierTo(-12, -6, -31, 1);
    }
    c.drawPath(fringe..close(), Paint()..color = hair);
    stroke(const Color(0xFFCF9270), [-24, -16, -19, -21, -14, -23], width: 2.7);
    for (final side in [-1.0, 1.0]) {
      c.drawOval(
        Rect.fromCenter(center: Offset(20 * side, 13), width: 12, height: 7),
        Paint()..color = const Color(0xFFFF9089),
      );
      final x = side * 12;
      if (person == _Friend.elizabeth || person == _Friend.olivia) {
        c.drawPath(
          Path()
            ..moveTo(x - 5, 6)
            ..quadraticBezierTo(x, person == _Friend.olivia ? -4 : -1, x + 5, 6),
          _line(_ink, 3.4),
        );
      } else if (person == _Friend.daizy && side > 0) {
        stroke(_ink, [x + 4, 1, x - 4, 5, x + 5, 7], width: 3.6);
      } else {
        c.drawCircle(Offset(x, 4), 3.1, Paint()..color = _ink);
      }
    }
    if (person == _Friend.olivia || person == _Friend.daizy) {
      final r = person == _Friend.olivia ? 10.0 : 7.5;
      c.drawPath(
        Path()
          ..moveTo(-r, 12)
          ..lineTo(r, 11)
          ..cubicTo(r, 26, -r, 26, -r, 12),
        Paint()..color = _ink,
      );
      c.drawOval(const Rect.fromLTWH(-4, 17, 9, 4), Paint()..color = const Color(0xFFFF8891));
    } else {
      final r = person == _Friend.lima ? 6.0 : 9.0;
      c.drawPath(
        Path()
          ..moveTo(-r, 12)
          ..quadraticBezierTo(0, 22, r, 11),
        _line(_ink, 3),
      );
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
