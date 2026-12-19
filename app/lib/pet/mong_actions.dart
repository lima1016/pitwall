part of 'crew_painter.dart';

extension _MongActions on _Mong {
  // 1448 × 1086 원화의 접지점. 발과 소품이 제자리에 있도록 칸마다 기준을 잡는다.
  // 뛰는 자세는 발끝을 기준으로 잡고, 뜨는 높이는 아래에서 시간에 따라 계산한다.
  static const _feet = <MongMotion, List<(double, double)>>{
    MongMotion.plush: [(189, 339), (547, 339), (868, 334), (1226, 332)],
    MongMotion.roll: [(180, 650), (528, 670), (887, 677), (1260, 650)],
    MongMotion.ball: [(174, 1040), (534, 1040), (893, 1014), (1247, 1049)],
    MongMotion.typing: [(183, 344), (547, 344), (907, 344), (1271, 343)],
    MongMotion.delivery: [(178, 668), (537, 616), (910, 665), (1274, 662)],
    MongMotion.read: [(175, 1050), (538, 1050), (901, 1050), (1262, 1050)],
    MongMotion.bark: [(166, 347), (527, 347), (889, 348), (1251, 348)],
    MongMotion.bell: [(173, 694), (534, 694), (897, 694), (1259, 694)],
    MongMotion.beg: [(174, 1065), (536, 1064), (895, 1065), (1257, 1064)],
    MongMotion.trophy: [(172, 347), (535, 340), (890, 341), (1253, 341)],
    MongMotion.horn: [(161, 696), (524, 696), (885, 697), (1247, 696)],
    MongMotion.frisbee: [(179, 1056), (542, 1043), (904, 1026), (1273, 1055)],
  };

  void action(MongMotion motion, double seconds) {
    final t = motion.phase(seconds);
    final col = motion.frameAt(seconds);
    final row = motion.row!;
    final (x, y) = _feet[motion]![col];
    // 인형과 꼬리 일부가 정사각형 칸 경계를 넘어가므로 투명한 여백에서 자른다.
    final edges = motion == MongMotion.plush || motion == MongMotion.roll || motion == MongMotion.ball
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
      case MongMotion.bark:
        final call = _pulse(t - .61, .19) + _pulse(t - 1.13, .23);
        squash = .037 * (_pulse(t - .44, .16) + _pulse(t - .91, .14)) - .022 * call;
        lean = -.045 * call;
        if (col >= 2) {
          rays(
            Offset(517, col == 2 ? 283 : 239),
            -.92,
            .39,
            36 + 21 * call,
            20 + 15 * call,
            12,
            const Color(0xffffae30),
          );
        }
      case MongMotion.bell:
        final hit = _pulse(t - .84, .15) + _pulse(t - 1.39, .15);
        squash = .039 * hit;
        if (hit > 0 && col == 2) {
          rays(const Offset(486, 482), -1.55, .59, 59, 39 * hit, 11, const Color(0xffffba34));
        }
      case MongMotion.beg:
        lean = .06 * sin(5 * t);
        squash = -.044 * (_pulse(t - .95, .26) + _pulse(t - 1.66, .26));
      case MongMotion.plush:
        // 입에 문 인형을 들었다 놓는 동안 뒷발은 바닥에 둔다.
        lean = .084 * sin((t - 1.2) * 10) * _pulse(t - 1.78, 1.01) + .065 * _pulse(t - 3.02, .25);
        squash = .048 * (_pulse(t - .76, .31) + _pulse(t - 3.8, .31));
      case MongMotion.roll:
        shift = 34 * sin(2 * pi * t / MongMotion.cycle);
        lean = .11 * sin((t - .42) * 7) * _pulse(t - 1.42, 1.16);
      case MongMotion.ball:
        lift = 62 * jump(.73, 1.25);
        shift = -23 + 50 * _pulse(t - 1.35, .77);
        squash = .05 * (_pulse(t - .68, .14) + _pulse(t - 1.31, .16));
      case MongMotion.typing:
        squash = col == 2 ? .028 * sin(t * 18) : 0;
      case MongMotion.delivery:
        lift = 54 * jump(.05, .34) + 12 * jump(.41, .57);
        shift = 30 * sin(seconds * 2 * pi / MongMotion.cycle);
        squash = .04 * _pulse(t - .38, .095);
      case MongMotion.read:
        lean = -.025 * cos(3 * t);
      case MongMotion.trophy:
        lift = 39 * jump(.37, .77);
        squash = .05 * (_pulse(t - .27, .14) + _pulse(t - .81, .12));
        if (col == 2) {
          rays(const Offset(449, 131), -1.35, .46, 82, 31, 12, const Color(0xffffb51c));
        }
      case MongMotion.horn:
        lean = -.062 * _pulse(t - .47, .22);
        squash = .044 * _pulse(t - .28, .15);
        celebrate(min(1.0, t / 1.1) * 1.42);
      case MongMotion.frisbee:
        lift = 97 * jump(.21, .78);
        shift = -39 * cos(pi * ((t - .21) / .57).clamp(0.0, 1.0));
        squash = .055 * (_pulse(t - .16, .11) + _pulse(t - .83, .14));
      default:
        return;
    }

    c.drawOval(
      Rect.fromCenter(center: Offset(320 + shift, 562), width: 345 - lift, height: 28),
      Paint()..color = const Color(0xff905622).withValues(alpha: .17 - lift / 1050),
    );
    c.save();
    c.translate(320 + shift, 562 - lift);
    c.rotate(lean);
    const scale = 1.35;
    c.scale(scale, scale * (1 - squash + .011 * sin(4.6 * t)));
    final flying = motion == MongMotion.frisbee && col < 2;
    if (flying) {
      // 잡기 전 두 자세에서는 원반을 별도로 그려 강아지의 점프와 분리한다.
      final disc = col == 0 ? _disc : const Rect.fromLTRB(619, 733, 713, 793);
      c.clipRect(disc.shift(Offset(-x, -y)), clipOp: ui.ClipOp.difference);
    }
    c.drawImageRect(image, src, src.shift(Offset(-x, -y)), ink);
    c.restore();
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

  static const _disc = Rect.fromLTRB(254, 757, 348, 811);
}
