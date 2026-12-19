part of 'crew_painter.dart';

// 화면은 640 정사각형, 쉬는 중·작업 중은 512 원화 두 장을 가로로 붙였다.
class _Mong {
  _Mong(this.c, this.image);
  final Canvas c;
  final ui.Image image;
  final ink = Paint()..filterQuality = FilterQuality.medium;
  static final _tail = _path('M0 286H113L143 359Q113 378 106 425H0Z');
  static final _body = _path('M0 0H512V512H0V422H105Q112 376 140 356L110 289H0Z');

  void draw(PetMood mood, double seconds) {
    final idle = mood == PetMood.idle, work = mood == PetMood.working, done = mood == PetMood.done;
    // 완료 시계가 1.1초에 멈출 때 꽃가루까지 사라져야 한다.
    final t = done ? min(seconds / 1.1, 1.0) * 1.42 : seconds;
    final q = t % MongMotion.cycle;
    final flight = done ? max(0.0, 1 - pow((t - .53) / .31, 2).toDouble()) : 0.0;
    final h = 60 * flight;
    c.drawOval(
      Rect.fromCenter(center: const Offset(320, 562), width: (idle ? 416 : 322) - h * .9, height: 28),
      Paint()..color = const Color(0xff905622).withValues(alpha: .17 - h / 1050),
    );
    if (mood == PetMood.waiting) {
      waiting(q);
      return;
    }
    final nod = work ? _pulse(q - 1.31, .24) + .65 * _pulse(q - 1.69, .19) : 0.0;
    final squat = done ? .095 * _pulse(t - .16, .12) + .07 * _pulse(t - .88, .115) : 0.0;
    final smile = work && ((q > 1.23 && q < 1.54) || (q > 3.6 && q < 3.73));
    final second = smile || (idle && q > 2.65 && q < 3.18);
    final src = Rect.fromLTWH(second ? 512 : 0, 0, 512, 512);
    void frame() => c.drawImageRect(image, src, const Rect.fromLTWH(0, 0, 512, 512), ink);
    c.save();
    c.translate(320, 562 - h);
    c.scale(1 + squat * .45, 1 + (idle ? .022 * sin(t * 2.15) : .008 * sin(t * 4)) - squat - .034 * nod);
    c.translate(0, -176);
    c.rotate(work ? .02 * sin(5 * t) - .035 * nod : .054 * flight);
    c.translate(
      smile ? -258 : -256,
      idle
          ? -270
          : done
          ? -295
          : -304,
    );
    if (work) {
      c.save();
      c.translate(117, 395);
      c.rotate(.19 * sin(12 * t) + .05);
      c.translate(-117, -395);
      c.clipPath(_tail);
      frame();
      c.restore();
      c.clipPath(_body);
    }
    frame();
    c.restore();
    if (done) {
      celebrate(t);
    }
    if (work) {
      rays(const Offset(488, 154), -1.1, .43, 23, 23 + 7 * sin(8 * t), 12, const Color(0xffffb51c));
    }
    if (idle) {
      for (var j = 0; j < 3; j++) {
        final v = (t + j) % 3 / 3;
        c.save();
        c.translate(414 + 70 * v + 10 * sin(v * 2 * pi), 267 - 140 * v);
        c.scale(1 + v);
        c.drawPath(
          _sleep,
          Paint()
            ..strokeWidth = 5
            ..style = PaintingStyle.stroke
            ..strokeJoin = StrokeJoin.round
            ..color = const Color(0xffdf8720).withValues(alpha: sin(pi * v)),
        );
        c.restore();
      }
    }
  }

  static final _sleep = _path('M-7 -14H7L-7 0H7');

  void rays(Offset origin, double angle, double step, double distance, double length, double width, Color color) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round;
    for (var j = 0; j < 3; j++) {
      final dir = Offset.fromDirection(angle + step * j);
      c.drawLine(origin + dir * distance, origin + dir * (distance + length), paint);
    }
  }

  static final _arm = _path('M850 550L928 410L1100 365L1160 610L830 847L787 765L806 623Z');
  static final _tuft = _path('M40 734H268L290 904Q239 950 229 1078H40Z');
  static final _head = _path('M0 0H1254V340L920 350L880 430L809 504L750 524Q510 660 385 556L336 686H0Z');
  static final _chest = _path(
    'M0 1254V701H333L385 562Q490 521 725 463L808 565L823 590Q787 732 863 831L1160 840H1254V1254H0V1080H221Q232 945 283 897L268 730H0Z',
  );

  void piece(Path mask, double x, double y, double angle, {double scale = 1, double drop = 0}) {
    c.save();
    c.translate(x, y + drop);
    c.rotate(angle);
    c.scale(scale);
    c.translate(-x, -y);
    c.clipPath(mask);
    c.drawImage(image, Offset.zero, ink);
    c.restore();
  }

  void waiting(double q) {
    final phase = q * 2 * pi / MongMotion.cycle;
    final tap = _pulse(q - .87, .24) + .88 * _pulse(q - 1.4, .23);
    final lift = _pulse(q - 1.12, 1.1);
    final peek = _pulse(q - 2.93, .77), bob = _pulse(q - 3.88, .28);
    final wag = .22 * sin(phase * 6) + (.13 + .12 * lift) * sin(phase * 9 - .4);
    c.save();
    c.translate(320, 562);
    c.scale(.38, .38 * (1 + .012 * sin(phase * 3) + .028 * lift - .025 * tap - .022 * bob));
    c.skew((.009 * sin(phase * 2) - .011 * lift) / .38, 0);
    c.translate(-605, -1230);
    piece(_tuft, 248, 990, wag);
    piece(_arm, 830, 698, .26 - .38 * lift + .21 * tap + .07 * sin(phase * 3), scale: 1 + .16 * tap);
    piece(_chest, 0, 0, 0);
    piece(_head, 589, 526, .035 * sin(phase * 2) + .18 * peek - .062 * lift, drop: 13 * bob + 6 * tap);
    c.restore();
    for (final beat in const [.87, 1.4]) {
      final f = (q - beat + .04) / .38;
      if (f >= 0 && f < 1) {
        rays(
          const Offset(487, 298),
          -1.05,
          .62,
          60 + 38 * f,
          18,
          7 * (1 - f) + 2,
          const Color(0xfff4ac43).withValues(alpha: 1 - f),
        );
      }
    }
  }

  void celebrate(double t) {
    final v = (t - .32) / 1.1;
    if (v <= 0 || v >= 1) return;
    const colors = [0xfffa775b, 0xfffeae19, 0xff66bcac, 0xffab82f3, 0xffffc339];
    final paint = Paint();
    for (var j = 0; j < 24; j++) {
      final side = j.isEven ? 1 : -1;
      c.save();
      c.translate(
        320 + side * (141 + (110 + j % 7 * 15) * v),
        220 + 58 * sin(j * 11) - (460 + 16 * (j % 6)) * v + 680 * v * v,
      );
      c.rotate(j + v * 8);
      paint.color = Color(colors[j % 5]).withValues(alpha: min(1, 3 * (1 - v)));
      c.drawRect(const Rect.fromLTWH(-5, -10, 10, 20), paint);
      c.restore();
    }
  }
}
