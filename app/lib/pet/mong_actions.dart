part of 'crew_painter.dart';

double _ease(double t, double start, double end) {
  final u = ((t - start) / (end - start)).clamp(0.0, 1.0);
  return u * u * (3 - 2 * u);
}

extension _MongActions on _Mong {
  // 1448 × 1086 원화의 접지점. 발과 소품이 제자리에 있도록 칸마다 기준을 잡는다.
  // 뛰는 자세는 발끝을 기준으로 잡고, 뜨는 높이는 아래에서 시간에 따라 계산한다.
  static const _feet = <MongMotion, List<(double, double)>>{
    MongMotion.roll: [(180, 650), (528, 670), (887, 677), (1260, 650)],
    MongMotion.ball: [(174, 1040), (534, 1040), (893, 1014), (1247, 1049)],
    MongMotion.delivery: [(178, 668), (537, 616), (910, 665), (1274, 662)],
    MongMotion.beg: [(174, 1065), (536, 1064), (895, 1065), (1257, 1064)],
    MongMotion.trophy: [(172, 347), (535, 340), (890, 341), (1253, 341)],
    MongMotion.horn: [(161, 696), (524, 696), (885, 697), (1247, 696)],
    MongMotion.frisbee: [(179, 1056), (542, 1043), (904, 1026), (1273, 1055)],
  };

  void action(MongMotion motion, double seconds) {
    final t = motion.phase(seconds);
    final col = motion.frameAt(seconds);
    final feet = _feet[motion];
    if (feet == null) {
      _shadow(0, 0);
      c.save();
      c.translate(320, 562);
      c.scale(1.35);
      switch (motion) {
        case MongMotion.bark:
          c.translate(-166, -347);
          _bark(t, col);
        case MongMotion.plush:
          c.translate(-173, -334);
          _plush(t, col);
        case MongMotion.typing:
          c.translate(-183, -344);
          _type(t, col);
        case MongMotion.read:
          c.translate(-538, -1050);
          _read(t);
        case MongMotion.bell:
          c.translate(-534, -694);
          _bell(t, col);
        default:
          throw ArgumentError.value(motion, 'motion');
      }
      c.restore();
      return;
    }
    final row = motion.row!;
    final (x, y) = feet[col];
    // 꼬리 일부가 정사각형 칸 경계를 넘어가므로 투명한 여백에서 자른다.
    final edges = motion == MongMotion.roll || motion == MongMotion.ball
        ? const [0.0, 358.0, 717.0, 1073.0, 1448.0]
        : const [0.0, 358.0, 717.0, 1094.0, 1448.0];
    const rows = [0.0, 359.0, 711.0, 1086.0];
    final src = Rect.fromLTRB(edges[col], rows[row], edges[col + 1], rows[row + 1]);

    // 공중에 뜰 때와 착지할 때의 궤적은 원화를 바꾸는 순간에도 이어진다.
    double jump(double start, double end) {
      final u = ((t - start) / (end - start)).clamp(0.0, 1.0);
      return 4 * u * (1 - u);
    }

    double shift = 0, lift = 0, lean = 0, squash = 0;
    switch (motion) {
      case MongMotion.beg:
        lean = .042 * sin(4 * pi * t / 2.3);
        squash =
            .032 * (_pulse(t - .72, .17) + _pulse(t - 1.46, .14)) -
            .044 * (_pulse(t - .95, .26) + _pulse(t - 1.66, .26));
      case MongMotion.roll:
        shift = -24 + 48 * (_ease(t, .23, 1.03) - _ease(t, 1.83, 2.52));
        lean = .13 * sin((t - .42) * 7) * _pulse(t - 1.42, 1.16) - .055 * _pulse(t - 2.27, .35);
        lift = 11 * jump(.33, .69) + 8 * jump(2.04, 2.39);
      case MongMotion.ball:
        lift = 62 * jump(.73, 1.25);
        shift = -23 + 50 * _pulse(t - 1.35, .77);
        squash = .05 * (_pulse(t - .68, .14) + _pulse(t - 1.31, .16));
      case MongMotion.delivery:
        lift = 33 * jump(.04, .34) + 19 * _pulse(t - .21, .13) + 9 * jump(.41, .57);
        shift = 30 * sin(seconds * 2 * pi / MongMotion.cycle);
        lean = -.038 * _pulse(t - .12, .11) + .04 * _pulse(t - .30, .13);
        squash = .05 * _pulse(t - .38, .095);
      case MongMotion.trophy:
        lift = 39 * jump(.37, .77) + 7 * jump(.86, 1.03);
        lean = -.038 * _pulse(t - .46, .19) + .022 * _pulse(t - .79, .16);
        squash = .05 * (_pulse(t - .27, .14) + _pulse(t - .81, .12));
        if (col == 2) {
          final glow = _pulse(t - .605, .205);
          rays(
            const Offset(434, 131),
            -1.35,
            .46,
            74 + 8 * glow,
            31 * glow,
            12,
            const Color(0xffffb51c).withValues(alpha: glow),
          );
        }
      case MongMotion.horn:
        lean = -.062 * _pulse(t - .47, .22);
        squash = .044 * _pulse(t - .28, .15);
        celebrate(min(1.0, t / 1.1) * 1.42);
      case MongMotion.frisbee:
        lift = 97 * jump(.21, .78) + 9 * jump(.88, 1.05);
        shift = -39 * cos(pi * ((t - .21) / .57).clamp(0.0, 1.0));
        squash = .055 * (_pulse(t - .16, .11) + _pulse(t - .83, .14));
      default:
        return;
    }

    _shadow(shift, lift);
    c.save();
    c.translate(320 + shift, 562 - lift);
    c.rotate(lean);
    const scale = 1.35;
    c.scale(scale, scale * (1 - squash + .011 * sin(6 * pi * seconds / MongMotion.cycle)));
    final flying = motion == MongMotion.frisbee && col < 2;
    if (flying) {
      // 잡기 전 두 자세에서는 원반을 별도로 그려 강아지의 점프와 분리한다.
      final disc = col == 0 ? _disc : const Rect.fromLTRB(619, 733, 713, 793);
      c.clipRect(disc.shift(Offset(-x, -y)), clipOp: ui.ClipOp.difference);
    }
    final chasing = motion == MongMotion.ball && col == 2;
    if (chasing) {
      c.translate(-x, -y);
      piece(_chase, 0, 0, 0);
    } else if (motion == MongMotion.horn && col == 2) {
      // 피리의 말린 끝이 움직이며 종이가 드러나는 길이를 바꾼다.
      final paper = _ease(t, .36, .53) - _ease(t, .60, .78);
      final end = 1048 - 75 * (1 - paper);
      c.save();
      c.clipRect(Rect.fromLTRB(end - x, 450 - y, 1093 - x, 532 - y), clipOp: ui.ClipOp.difference);
      c.drawImageRect(image, src, src.shift(Offset(-x, -y)), ink);
      c.restore();
      const tip = Rect.fromLTRB(1046, 459, 1087, 514);
      c.drawImageRect(image, tip, tip.shift(Offset(end - 1048 - x, (1 - paper) * 9 - y)), ink);
    } else {
      c.drawImageRect(image, src, src.shift(Offset(-x, -y)), ink);
    }
    c.restore();
    if (chasing) {
      // 공이 먼저 튀고 회전하며 앞발 사이에 내려온다.
      final u = ((t - .77) / .47).clamp(0.0, 1.0);
      c.save();
      c.translate(463 + 49 * sin(pi * u) - 55 * _ease(t, .91, 1.24), 509 - 100 * jump(.73, 1.22));
      c.rotate(3.2 * u);
      c.scale(scale);
      c.drawImageRect(image, _ball, _ball.shift(-_ball.center), ink);
      c.restore();
    }
    if (flying) {
      final u = t / .46;
      c.save();
      c.translate(565 - 132 * u, 140 - 70 * u + 139 * u * u);
      c.rotate(.55 * u);
      c.scale(1.35 + .43 * u);
      c.drawImageRect(image, _disc, _disc.shift(-_disc.center), ink);
      c.restore();
    }
  }

  void _shadow(double shift, double lift) {
    c.drawOval(
      Rect.fromCenter(center: Offset(320 + shift, 562), width: 345 - lift, height: 28),
      Paint()..color = const Color(0xff905622).withValues(alpha: .17 - lift / 1050),
    );
  }

  static final _chase = _path('M717 711H1073V921H1003L966 939V1086H717Z');
  static const _ball = Rect.fromLTRB(255, 962, 337, 1044);
  static const _disc = Rect.fromLTRB(254, 757, 348, 811);
}
