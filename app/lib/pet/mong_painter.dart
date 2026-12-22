part of 'crew_painter.dart';

// 화면은 640 정사각형, 쉬는 중·작업 중은 512 원화 두 장을 가로로 붙였다.
class _Mong {
  _Mong(this.c, this.image, this.winter);
  final Canvas c;
  final ui.Image image;
  final _MongChristmas? winter;
  final ink = Paint()..filterQuality = FilterQuality.high;

  void draw(PetMood mood, double seconds, {bool? eyes, double effect = 1}) {
    final idle = mood == PetMood.idle, work = mood == PetMood.working, done = mood == PetMood.done;
    // 완료 시계가 1.1초에 멈출 때 꽃가루까지 사라져야 한다.
    final t = done ? min(seconds / 1.1, 1.0) * 1.42 : seconds;
    final q = t % MongMotion.cycle;
    final phase = q * 2 * pi / MongMotion.cycle;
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
    final open = idle && (eyes ?? (q > 2.65 && q < 3.18));
    final smile = work && (eyes ?? ((q > 1.23 && q < 1.54) || (q > 3.6 && q < 3.73)));
    final src = Rect.fromLTWH(smile || open ? 512 : 0, 0, 512, 512);
    final feet = Offset(
      src.left + (smile ? 258 : 256),
      idle
          ? 446
          : done
          ? 471
          : 480,
    );
    // 눈을 뜨거나 감을 때는 해당 표정의 원화로 바꾼다. 몸의 비율은 항상 고정한다.
    c.save();
    c.translate(320, 562 - h);
    if (work) {
      c.translate(0, -155);
      c.rotate(.012 * sin(phase * 3) - .055 * nod);
      c.translate(0, 155);
    } else if (done) {
      c.rotate(-.045 * flight + .022 * _pulse(t - .92, .17));
    }
    if (winter == null) {
      c.drawImageRect(image, src, src.shift(-feet), ink);
    } else {
      winter!.still(image, mood, open || smile);
    }
    c.restore();
    if (done) {
      celebrate(t);
    }
    if (work) {
      rays(
        const Offset(488, 154),
        -1.1,
        .43,
        23,
        23 + 7 * sin(phase * 6),
        12,
        const Color(0xffffb51c).withValues(alpha: effect),
      );
    }
    if (idle) {
      for (var j = 0; j < 3; j++) {
        final v = (q * 2 / MongMotion.cycle + j / 3) % 1;
        c.save();
        c.translate(414 + 70 * v + 10 * sin(v * 2 * pi), 267 - 140 * v);
        c.scale(1 + v);
        c.drawPath(
          _sleep,
          Paint()
            ..strokeWidth = 5
            ..style = PaintingStyle.stroke
            ..strokeJoin = StrokeJoin.round
            ..color = const Color(0xffdf8720).withValues(alpha: sin(pi * v) * effect),
        );
        c.restore();
      }
    }
  }

  static final _sleep = Path()
    ..moveTo(-7, -14)
    ..lineTo(7, -14)
    ..lineTo(-7, 0)
    ..lineTo(7, 0);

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

  void waiting(double q) {
    final phase = q * 2 * pi / MongMotion.cycle;
    final tap = _pulse(q - .87, .24) + .88 * _pulse(q - 1.4, .23);
    final peek = _pulse(q - 2.93, .77);
    c.save();
    c.translate(320 + 5 * tap, 562);
    c.rotate(.005 * sin(phase * 2) + .029 * tap - .036 * peek);
    if (winter == null) {
      c.scale(.38);
      c.drawImage(image, const Offset(-605, -1230), ink);
    } else {
      winter!.still(image, PetMood.waiting, false);
    }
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
