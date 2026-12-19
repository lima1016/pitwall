part of 'crew_painter.dart';

// 앉거나 서 있는 동작은 발을 고정하고 관절과 소품을 따로 그린다.
// 좌표는 원화 기준이다. 겹치는 털 쪽으로 경계를 두어 목과 어깨가 벌어지지 않게 한다.
extension _MongJoints on _Mong {
  void _joint(Path mask, Offset pivot, Offset target, double angle) {
    c.save();
    c.translate(target.dx, target.dy);
    c.rotate(angle);
    c.translate(-pivot.dx, -pivot.dy);
    c.clipPath(mask);
    c.drawImage(image, Offset.zero, ink);
    c.restore();
  }

  static final _wag = _path('M4 124H84L99 148L65 191L64 216H4Z');
  static final _standing = _path('M8 354V234L56 199Q97 183 146 176L250 183L278 258V354Z');
  static final _barkHeads = [
    _path('M48 6H329V232H243Q189 219 152 191L120 173L97 151L102 128L46 107Z'),
    _path('M425 55H720V292H634Q563 286 524 248L451 257L430 234L454 164L484 126Z'),
    _path('M742 6H1060V201L960 206Q909 207 879 187L822 172L744 168Z'),
    _path('M1118 0H1433V203H1343L1242 164L1175 144H1119Z'),
  ];
  static const _barkNoses = [Offset(260, 140), Offset(637, 210), Offset(974, 103), Offset(1345, 79)];

  void _bark(double t, int col) {
    final breath = _pulse(t - .39, .31) + .77 * _pulse(t - .89, .18);
    final call = _pulse(t - .62, .21) + 1.24 * _pulse(t - 1.14, .25);
    final settle = _pulse(t - 1.49, .21);
    final nose = Offset(260 + 9 * breath - 12 * call, 140 + 46 * breath - 35 * call + 9 * settle + 3 * sin(5 * t));
    piece(_wag, 60, 206, .28 * sin(15 * t) + .12 * sin(8 * t));
    piece(_standing, 166, 347, 0);
    // 입을 벌린 원화 자체에 이미 턱을 쳐든 각도가 들어 있다.
    final angle = const [0.0, -.03, .29, .46][col] + .16 * breath - .35 * call + .04 * settle;
    _joint(_barkHeads[col], _barkNoses[col], nose, angle);
    if (col >= 2) {
      final voice = col == 2 ? _pulse(t - .65, .13) : _pulse(t - 1.175, .175);
      rays(
        nose + const Offset(42, 49),
        -.81,
        .41,
        38 + 14 * voice,
        23 * voice,
        8,
        const Color(0xffffae30).withValues(alpha: voice),
      );
    }
  }

  static final _sitting = _path('M716 190L800 196L852 169L946 188L951 252L993 292V348H716Z');
  static final _playHead = _path('M45 14H339V218L278 203L238 238Q194 253 135 227Q89 251 72 229L56 198L55 183Z');
  static final _playEyes = [
    _path('M1196 152Q1208 128 1230 138L1232 159Q1216 171 1200 165Z'),
    _path('M1270 127Q1272 113 1293 115L1295 136L1273 140Z'),
  ];
  static final _rabbit = _path(
    'M553 228Q563 220 576 225L583 246Q617 244 632 290Q635 302 611 296L606 312Q627 339 596 340H554Q528 341 543 313L542 294Q514 303 519 287Q526 251 554 248Z',
  );

  void _plush(double t, int col) {
    // 귀를 물고 고개를 든다. 인형은 머리보다 조금 늦게 따라오다가 바닥에 내려앉는다.
    final bite = _ease(t, .10, .54) - _ease(t, 3.92, 4.37);
    final lift = _ease(t, .68, 1.14) - _ease(t, 3.31, 3.87);
    final swing = _pulse(t - 1.38, .32) + _pulse(t - 1.99, .32) + .85 * _pulse(t - 3.02, .41);
    final lag = _pulse(t - 1.49, .35) + _pulse(t - 2.10, .35) + .85 * _pulse(t - 3.16, .41);
    final nose = Offset(206 - 21 * lift + 37 * swing, 180 + 24 * bite - 74 * lift + 29 * swing + 3 * sin(5 * t));
    final tilt = .14 * bite - .36 * lift + .41 * swing;
    _joint(_sitting, const Offset(868, 334), const Offset(173, 334), 0);
    c.save();
    c.translate(nose.dx, nose.dy);
    c.rotate(tilt);
    c.translate(-206, -184);
    piece(_playHead, 0, 0, 0);
    if (col >= 2) {
      _joint(_playEyes[0], const Offset(1214, 151), const Offset(159, 169), .12);
      _joint(_playEyes[1], const Offset(1282, 127), const Offset(229, 152), .12);
    }
    c.restore();
    final grip = Offset.lerp(const Offset(210, 221), nose + Offset.fromDirection(pi / 2 + tilt, 16), bite)!;
    final angle = -.36 * lift - .78 * lag + .24 * _pulse(t - 2.47, .32) + .13 * _pulse(t - 3.81, .22);
    _joint(_rabbit, const Offset(566, 224), grip, angle);
  }

  static final _keys = _path('M5 214L89 206L124 180L227 190L221 268L242 266L263 235L362 204V354H5Z');
  static final _keyPaw = _path('M188 245L241 204L266 170H304V208L261 239L220 272H190Z');
  static final _typeHead = _path('M28 2H324V171L268 164Q245 210 202 213L164 212L114 198L32 224Z');
  static final _grin = _path('M1104 0H1394V161L1343 151Q1318 198 1263 195L1201 178L1103 198Z');
  static final _screen = _path('M234 345L261 241L287 224L354 205L331 352Z');

  void _type(double t, int col) {
    // 두 번 치고 잠시 확인한 뒤, 세 번 더 치고 고개를 든다.
    final key =
        _pulse(t - .18, .16) +
        _pulse(t - .47, .16) +
        _pulse(t - .91, .16) +
        _pulse(t - 1.15, .12) +
        _pulse(t - 1.36, .13);
    final smile = _pulse(t - 1.73, .35);
    final nod = _pulse(t - .51, .38) + .85 * _pulse(t - 1.23, .32);
    piece(_keyPaw, 217, 245, .21 + .94 * key - .23 * smile);
    piece(_keys, 0, 0, 0);
    final nose = Offset(219 + 12 * nod - 13 * smile, 164 + 29 * nod + 4 * key - 22 * smile);
    final happy = col == 3;
    _joint(
      happy ? _grin : _typeHead,
      happy ? const Offset(1285, 114) : const Offset(219, 164),
      nose,
      .20 * nod - .18 * smile + (happy ? .16 : 0),
    );
    piece(_screen, 0, 0, 0);
  }

  static final _counter = _path('M370 563L419 542L501 514L586 530L569 599L572 619L604 635L617 604H702V705H370Z');
  static final _ringPaw = _path('M542 588L600 548L646 529L672 551V599L612 599L552 627Z');
  static final _ask = _path('M397 365H674V520L620 511Q590 567 496 540L405 539Z');
  static final _blink = _path('M777 365H1041V558L990 563Q928 598 858 550L780 539Z');

  void _bell(double t, int col) {
    final raise = _ease(t, .09, .52) - _ease(t, 1.63, 2.11);
    final hit = _pulse(t - .84, .22) + _pulse(t - 1.39, .23);
    final dip = _pulse(t - .91, .26) + _pulse(t - 1.46, .26);
    final look = _pulse(t - 1.91, .36);
    piece(_ringPaw, 561, 591, 1.64 * (1 - raise) + .63 * hit - .07 * raise);
    piece(_counter, 0, 0, 0);
    final nose = Offset(576 - 6 * dip, 511 + 24 * dip - 6 * raise - 7 * look);
    final blink = col == 2;
    _joint(
      blink ? _blink : _ask,
      blink ? const Offset(936, 532) : const Offset(573, 487),
      nose,
      .13 - .14 * raise + .23 * dip - .29 * look - (blink ? .21 : 0),
    );
    for (final beat in const [.84, 1.39]) {
      final u = (t - beat) / .32;
      if (u < 0 || u > 1) continue;
      rays(
        const Offset(642, 636),
        -1.49,
        .59,
        43 + 23 * u,
        24 * sin(pi * u),
        7,
        const Color(0xffffba34).withValues(alpha: 1 - u),
      );
    }
  }

  static final _reader = _path('M368 795H436L462 880L566 909L610 920L645 904L705 937V1063H368Z');
  static final _readHead = _path('M449 727H689V873L646 882L619 919Q565 952 495 925Q411 928 435 850L456 802Z');
  static final _book = _path('M400 952L454 945Q488 910 525 961L551 996Q595 948 646 953L706 935V1066H400Z');

  void _read(double t) {
    final scan = _ease(t, .12, 1.02) - _ease(t, 1.86, 2.29);
    final look = _ease(t, .74, 1.23) - _ease(t, 1.67, 2.26);
    piece(_reader, 0, 0, 0);
    _joint(
      _readHead,
      const Offset(595, 904),
      Offset(563 + 31 * scan, 952 - 53 * look + 3 * sin(t * 9)),
      .21 - .29 * look + .05 * sin(6 * t),
    );
    piece(_book, 0, 0, 0);
    // 책등을 축으로 종이 끝이 들렸다가 왼쪽에 내려앉는다.
    final turn = _ease(t, 1.04, 1.65);
    if (turn <= 0 || turn >= 1) return;
    final x = 552 + 113 * cos(pi * turn);
    final h = sin(pi * turn);
    final edge = 955 - 82 * h;
    final page = Path()
      ..moveTo(552, 1007)
      ..quadraticBezierTo((x + 552) / 2, edge + 4, x, edge + 6)
      ..lineTo(x + 17, edge + 23)
      ..quadraticBezierTo(609 - 110 * turn, edge + 15, 552, 1013)
      ..close();
    c.drawPath(page, Paint()..color = const Color(0xffffedcf).withValues(alpha: min(1, h * 3)));
    c.drawPath(
      page,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = const Color(0xffd69d69).withValues(alpha: h),
    );
  }
}
