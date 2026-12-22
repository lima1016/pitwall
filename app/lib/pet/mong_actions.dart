part of 'crew_painter.dart';

double _ease(double t, double start, double end) {
  final u = ((t - start) / (end - start)).clamp(0.0, 1.0);
  return u * u * (3 - 2 * u);
}

double _jump(double t, double start, double end) {
  final u = ((t - start) / (end - start)).clamp(0.0, 1.0);
  return 4 * u * (1 - u);
}

// 도약과 착지 때만 속도를 서서히 바꾸고, 공중에서는 포물선을 따른다.
double _hop(double t, double start, double end, [double edge = .105]) {
  var u = ((t - start) / (end - start)).clamp(0.0, 1.0);
  final d = min(u, 1 - u);
  if (d < edge) {
    final v = d / edge;
    final eased = d * v * (2 - v);
    u = u < .5 ? eased : 1 - eased;
  }
  return 4 * u * (1 - u);
}

// 전환 시각(초), 다음 원화 열, 두 자세를 이을 때의 위치(640 기준)와 회전(라디안) 보정값.
class _PoseChange {
  const _PoseChange(this.at, this.column, this.dx, this.dy, this.turn);

  final double at;
  final int column;
  final double dx, dy, turn;

  int frame(int fps) => (at * fps - 1e-7).ceil();
}

class _MongPose {
  const _MongPose(this.column, this.foot, this.shift, this.lift, this.tilt, this.pivot);

  final int column;
  final Offset foot;
  final double shift, lift, tilt, pivot;

  static const scale = 1.35;
  static const floor = 562.0;
  Offset get _origin => Offset(320 + shift, floor - lift - pivot * scale);
  Offset get _anchor => foot - Offset(0, pivot);

  void apply(Canvas canvas) {
    canvas.translate(_origin.dx, _origin.dy);
    canvas.scale(scale);
    canvas.rotate(tilt);
    canvas.translate(-_anchor.dx, -_anchor.dy);
  }

  // 손이나 입에 소품이 닿는 점에도 몸을 그릴 때와 같은 변환을 적용한다.
  Offset point(Offset pixel) {
    final d = pixel - _anchor;
    final s = sin(tilt), c = cos(tilt);
    return _origin + Offset(d.dx * c - d.dy * s, d.dx * s + d.dy * c) * scale;
  }
}

extension _MongActions on _Mong {
  static const _poses = <MongMotion, ({List<Offset> feet, List<_PoseChange> changes})>{
    MongMotion.plush: (
      feet: [Offset(173, 338), Offset(540, 339), Offset(895, 336), Offset(1252, 333)],
      changes: [
        _PoseChange(.42, 1, -4, 1, -.018),
        _PoseChange(.92, 2, 3, -5, -.041),
        _PoseChange(1.32, 3, -4, 9, .011),
        _PoseChange(1.75, 2, 4, -9, -.015),
        _PoseChange(2.15, 3, -4, 9, .005),
        _PoseChange(2.62, 2, 5, -9, -.009),
        _PoseChange(3.04, 3, -4, 9, .011),
        _PoseChange(3.43, 2, 4, -9, -.013),
        _PoseChange(3.71, 1, -3, 4, .037),
        _PoseChange(4.12, 0, 4, -1, .019),
      ],
    ),
    MongMotion.roll: (
      feet: [Offset(180, 650), Offset(528, 670), Offset(887, 677), Offset(1260, 650)],
      changes: [
        _PoseChange(.5, 1, 3, 0, .024),
        _PoseChange(.94, 2, -11, 0, -.085),
        _PoseChange(1.38, 1, -3, 0, .11),
        _PoseChange(1.86, 2, 0, 0, -.085),
        _PoseChange(2.43, 3, -3, 0, -.11),
        _PoseChange(4.08, 0, 2, 0, .064),
      ],
    ),
    MongMotion.ball: (
      feet: [Offset(174, 1040), Offset(534, 1040), Offset(893, 1014), Offset(1247, 1049)],
      changes: [
        _PoseChange(.37, 1, 0, 0, -.012),
        _PoseChange(.723, 2, 9, -15, -.034),
        _PoseChange(1.245, 3, 15, 0, -.067),
        _PoseChange(1.89, 1, -5, 1, -.011),
        _PoseChange(2.09, 0, -2, 0, .029),
      ],
    ),
    MongMotion.typing: (
      feet: [Offset(183, 344), Offset(545, 344), Offset(907, 344), Offset(1269, 344)],
      changes: [
        _PoseChange(.28, 1, 0, 0, -.003),
        _PoseChange(.57, 0, 0, 0, .002),
        _PoseChange(.84, 1, 0, 0, -.002),
        _PoseChange(.995, 2, 0, 0, .007),
        _PoseChange(1.38, 1, 0, 0, -.007),
        _PoseChange(1.56, 3, 0, 0, -.01),
        _PoseChange(2.04, 0, 0, 0, .01),
      ],
    ),
    MongMotion.read: (
      feet: [Offset(176, 1050), Offset(538, 1050), Offset(900, 1050), Offset(1262, 1050)],
      changes: [
        _PoseChange(.52, 1, 1, 0, 0),
        _PoseChange(1.13, 2, 0, -1, -.008),
        _PoseChange(1.63, 3, 0, 0, -.003),
        _PoseChange(2.02, 1, 0, 0, .002),
        _PoseChange(2.21, 0, -1, 0, .001),
      ],
    ),
    MongMotion.bark: (
      feet: [Offset(166, 346), Offset(538, 346), Offset(902, 347), Offset(1268, 347)],
      changes: [
        _PoseChange(.272, 1, -6, 3, .042),
        _PoseChange(.529, 2, -5, -14, -.12),
        _PoseChange(.763, 1, 6, 14, .12),
        _PoseChange(.99, 3, -2, -9, -.114),
        _PoseChange(1.34, 0, -4, 0, .094),
      ],
    ),
    MongMotion.bell: (
      feet: [Offset(174, 694), Offset(534, 694), Offset(894, 694), Offset(1260, 694)],
      changes: [
        _PoseChange(.355, 1, 0, 0, -.007),
        _PoseChange(.808, 2, 1, 0, .015),
        _PoseChange(.977, 1, -1, 0, -.015),
        _PoseChange(1.322, 2, 1, 0, .014),
        _PoseChange(1.506, 1, -1, 0, -.012),
        _PoseChange(1.68, 3, -2, 0, -.035),
        _PoseChange(2.14, 0, 1, 0, .012),
      ],
    ),
    MongMotion.beg: (
      feet: [Offset(174, 1065), Offset(536, 1064), Offset(895, 1065), Offset(1257, 1064)],
      changes: [
        _PoseChange(.36, 1, -1, -4, -.045),
        _PoseChange(.78, 2, 5, -4, -.003),
        _PoseChange(1.16, 3, 1, 4, -.024),
        _PoseChange(1.55, 2, -1, -4, .017),
        _PoseChange(1.88, 1, -4, 4, 0),
        _PoseChange(2.13, 0, 2, 5, .047),
      ],
    ),
    MongMotion.trophy: (
      feet: [Offset(172, 347), Offset(535, 340), Offset(890, 341), Offset(1253, 341)],
      changes: [
        _PoseChange(.188, 1, 2, 0, -.021),
        _PoseChange(.374, 2, 3, -8, -.061),
        _PoseChange(.807, 3, 1, 10, .004),
      ],
    ),
    MongMotion.horn: (
      feet: [Offset(161, 696), Offset(524, 696), Offset(885, 697), Offset(1247, 696)],
      changes: [
        _PoseChange(.173, 1, 1, 2, -.018),
        _PoseChange(.352, 2, -3, -3, -.073),
        _PoseChange(.797, 3, 6, 3, .063),
      ],
    ),
    MongMotion.frisbee: (
      feet: [Offset(179, 1056), Offset(542, 1043), Offset(904, 1026), Offset(1273, 1055)],
      changes: [
        _PoseChange(.182, 1, -11, -4, -.015),
        _PoseChange(.451, 2, 18, -3, .032),
        _PoseChange(.811, 3, 2, 26, .12),
      ],
    ),
  };

  void action(MongMotion motion, double seconds, {Path? cut}) {
    if (motion == MongMotion.delivery) {
      _deliver(motion.phase(seconds), seconds);
      return;
    }
    // 원화로 재생하는 동안에도 배포 시트와 같은 프레임을 쓴다.
    final sheet = MongSheet(motion);
    final frame = sheet.index(seconds);
    final t = frame / sheet.fps;
    final pose = _poseAt(sheet, frame);
    final col = pose.column;
    final row = motion.row!;
    const rows = [0.0, 359.0, 711.0, 1086.0];
    final edges = motion == MongMotion.plush || motion == MongMotion.roll || motion == MongMotion.ball
        ? const [0.0, 358.0, 717.0, 1073.0, 1448.0]
        : const [0.0, 358.0, 717.0, 1094.0, 1448.0];
    final src = Rect.fromLTRB(edges[col], rows[row], edges[col + 1], rows[row + 1]);

    _shadow(pose.shift, pose.lift);
    c.save();
    pose.apply(c);
    if (cut == null) {
      _poseWithProps(motion, col, src, t);
    } else {
      _without(src, cut);
    }
    winter?.dress(motion, col);
    c.restore();
    _foreground(sheet, col, t);
  }

  _MongPose _poseAt(MongSheet sheet, int frame) {
    final motion = sheet.motion;
    final t = frame / sheet.fps;
    final poses = _poses[motion]!;
    final changes = poses.changes;
    final window = motion == MongMotion.roll || motion == MongMotion.plush ? .188 : .145;
    var col = 0;
    double dx = 0, dy = 0, turn = 0;
    for (var j = 0; j < changes.length; j++) {
      final change = changes[j];
      final next = change.frame(sheet.fps);
      final before = frame < next;
      if (!before) col = change.column;

      // 두 프레임의 중간을 경계로 이전 자세는 다가가고 다음 자세는 이어서 빠져나간다.
      final cut = (next - .5) / sheet.fps;
      final previousAt = j == 0 ? 0.0 : changes[j - 1].at;
      final followingAt = j + 1 == changes.length ? sheet.duration : changes[j + 1].at;
      final span = min(window, .63 * (before ? cut - previousAt : followingAt - cut));
      final distance = (t - cut).abs();
      if (distance >= span) continue;
      final u = distance / span;
      final weight = (before ? .5 : -.5) * (1 - u) * (1 - u) * (1 + u);
      dx += change.dx * weight;
      dy += change.dy * weight;
      turn += change.turn * weight;
    }
    final foot = poses.feet[col];
    double shift = 0, lift = 0, tilt = 0, pivot = 0;
    switch (motion) {
      case MongMotion.plush:
        final hold = _ease(t, .78, 1.08) - _ease(t, 3.36, 3.86);
        tilt = .047 * _pulse(t - .705, .3) - .042 * _pulse(t - 3.66, .27) + .055 * hold * sin((t - .89) * pi / .43);
        shift = 17 * hold * sin((t - 1.03) * pi / .43);
        pivot = 72;
      case MongMotion.roll:
        final roll =
            _ease(t, .15, .77) - 1.74 * _ease(t, .77, 1.42) + 1.43 * _ease(t, 1.53, 2.04) - .69 * _ease(t, 2, 2.61);
        tilt = .351 * roll - .035 * _pulse(t - 3.97, .164);
        shift = 56 * roll;
        pivot = 98;
      case MongMotion.ball:
        lift = 58 * _hop(t, .66, 1.29);
        shift = -27 + 41 * (_ease(t, .53, 1.32) - _ease(t, 1.7, 2.13));
        tilt = .047 * _pulse(t - .6, .225) - .092 * _pulse(t - .82, .22) + .059 * _pulse(t - 1.2, .22);
        pivot = 82;
      case MongMotion.typing:
        tilt = .0075 * _pulse(t - 1.135, .255) - .008 * _pulse(t - 1.734, .247);
        pivot = 42;
      case MongMotion.bell:
        pivot = 40;
      case MongMotion.read:
        // 책장을 잡고 몸을 기울일 때에도 등과 앞발은 같은 원화로 움직인다.
        tilt = -.012 * _pulse(t - .52, .2) + .014 * _pulse(t - 1.215, .15) - .014 * _pulse(t - 1.48, .15);
        pivot = 40;
      case MongMotion.bark:
        final shout = _hop(t, .49, .802, .15) + _hop(t, .953, 1.348, .15);
        lift = 15 * shout;
        tilt = .043 * (_pulse(t - .422, .212) + _pulse(t - .852, .186)) - .045 * shout;
        pivot = 52;
      case MongMotion.beg:
        final f = t * pi / 1.15;
        tilt = .044 * sin(f) - .023 * sin(3 * f) - .011 * _pulse(t - .935, .16) + .011 * _pulse(t - 1.677, .159);
        lift = 14 * _hop(t, .735, 1.196) + 11 * _hop(t, 1.50, 1.937);
        pivot = 56;
      case MongMotion.trophy:
        tilt =
            .034 * _pulse(t - .239, .178) -
            .054 * _pulse(t - .543, .255) +
            .026 * _pulse(t - .851, .165) -
            .006 * _pulse(t - 1.028, .087);
        lift = 54 * _hop(t, .307, .837, .117);
      case MongMotion.horn:
        tilt = .019 * _pulse(t - .251, .14) - .051 * _pulse(t - .496, .19) + .019 * _pulse(t - .805, .132);
      case MongMotion.frisbee:
        shift = -46 + 72 * _ease(t, .155, .831);
        lift = 87 * _hop(t, .15, .849, .095);
        tilt =
            .048 * _pulse(t - .143, .142) -
            .069 * _pulse(t - .332, .181) +
            .104 * _pulse(t - .751, .212) -
            .022 * _pulse(t - .967, .122);
        pivot = 88;
      default:
        break;
    }

    tilt += turn;
    if (motion == MongMotion.roll) lift = _rollContact(col, foot, pivot, tilt);
    return _MongPose(col, foot, shift + dx, lift - dy, tilt, pivot);
  }

  // 자세에 따라 바닥에 닿는 꼬리, 엉덩이, 뒷발이 달라져 회전 뒤 가장 낮은 점을 바닥에 맞춘다.
  double _rollContact(int col, Offset foot, double pivot, double tilt) {
    const outline = [
      [Offset(60, 639), Offset(114, 647), Offset(220, 647), Offset(307, 650), Offset(337, 635)],
      [Offset(438, 657), Offset(464, 666), Offset(526, 670), Offset(611, 659), Offset(673, 606)],
      [Offset(853, 659), Offset(884, 668), Offset(950, 672), Offset(996, 677), Offset(1020, 663)],
      [Offset(1144, 642), Offset(1193, 650), Offset(1307, 647), Offset(1410, 650), Offset(1426, 641)],
    ];
    final s = sin(tilt), k = cos(tilt);
    var lowest = double.negativeInfinity;
    for (final point in outline[col]) {
      final d = point - foot;
      lowest = max(lowest, d.dx * s + (pivot + d.dy) * k - pivot);
    }
    return lowest * _MongPose.scale;
  }

  void _deliver(double t, double seconds) {
    // 앞발이 뜨고, 네 발이 뻗고, 땅을 짚고, 뒷발이 모이는 원화 순서. 편지 봉인 위치를 맞춘다.
    const poses = [
      (0.0, 358.0, 297.0, 552.0),
      (358.0, 717.0, 662.0, 532.0),
      (717.0, 1094.0, 1027.0, 556.0),
      (1094.0, 1448.0, 1387.0, 574.0),
    ];
    final k = t < .115
        ? 0
        : t < .293
        ? 1
        : t < .428
        ? 2
        : 3;
    final (x, right, sealX, sealY) = poses[k];
    final shift = 65 * sin(seconds * 2 * pi / 1.15);
    final lift = 43 * _jump(t, .026, .365) - 10 * _pulse(t - .5, .081);
    final src = Rect.fromLTRB(x, 359, right, 711);
    _shadow(shift, lift);
    c.save();
    c.translate(320 + shift + 131, _MongPose.floor - 123 - lift);
    // 달릴 공간을 남겨 속도를 높일 때도 편지와 뒷발이 화면에 들어오게 한다.
    c.scale(1.10);
    c.rotate(-.03 * sin(2 * pi * t / .575));
    c.translate(-sealX, -sealY);
    _paint(src);
    winter?.dress(MongMotion.delivery, k);
    c.restore();
  }

  void _shadow(double shift, double lift) {
    c.drawOval(
      Rect.fromCenter(center: Offset(320 + shift, _MongPose.floor), width: 345 - lift, height: 28),
      Paint()..color = const Color(0xff905622).withValues(alpha: .17 - lift / 1050),
    );
  }
}
