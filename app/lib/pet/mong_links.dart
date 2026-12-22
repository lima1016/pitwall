part of 'crew_painter.dart';

/// 동작 사이 연결 장면. 시간을 동작 경계 기준으로 맞추고 원화는 한 자세만 그린다.
class _MongLinkPainter {
  _MongLinkPainter(this.original, this.actions, this.waiting, this.winter);
  final ui.Image original, actions, waiting;
  final _MongChristmas? winter;

  static final _toy = Path()
    ..moveTo(147, 290)
    ..quadraticBezierTo(163, 242, 202, 241)
    ..quadraticBezierTo(239, 243, 262, 295)
    ..quadraticBezierTo(254, 307, 248, 313)
    ..quadraticBezierTo(248, 348, 214, 339)
    ..lineTo(187, 338)
    ..quadraticBezierTo(160, 348, 159, 319)
    ..lineTo(149, 302)
    ..close();
  static final _paper = Path()
    ..moveTo(236, 531)
    ..lineTo(264, 522)
    ..lineTo(290, 521)
    ..lineTo(318, 504)
    ..lineTo(343, 558)
    ..lineTo(258, 589)
    ..close();
  static final _santaPen = Path()
    ..moveTo(196, 647)
    ..lineTo(355, 609)
    ..lineTo(391, 618)
    ..lineTo(363, 630)
    ..lineTo(201, 667)
    ..close();
  static final _pen = Path()
    ..moveTo(213, 224)
    ..lineTo(295, 202)
    ..lineTo(307, 197)
    ..lineTo(370, 184)
    ..lineTo(386, 190)
    ..lineTo(372, 199)
    ..lineTo(221, 239)
    ..quadraticBezierTo(209, 239, 213, 224)
    ..close();
  static final _book = Path()
    ..moveTo(35, 1036)
    ..lineTo(52, 981)
    ..lineTo(60, 978)
    ..quadraticBezierTo(96, 988, 115, 978)
    ..quadraticBezierTo(165, 970, 191, 997)
    ..quadraticBezierTo(212, 977, 252, 974)
    ..lineTo(322, 954)
    ..lineTo(337, 965)
    ..lineTo(297, 1031)
    ..lineTo(199, 1052)
    ..lineTo(171, 1051)
    ..close();
  static final _pc = Path()
    ..moveTo(145, 319)
    ..lineTo(172, 314)
    ..quadraticBezierTo(211, 316, 235, 305)
    ..lineTo(261, 242)
    ..lineTo(277, 227)
    ..lineTo(345, 214)
    ..lineTo(354, 228)
    ..lineTo(321, 326)
    ..lineTo(239, 348)
    ..lineTo(149, 340)
    ..close();
  static final _bellClear = Path()
    ..moveTo(224, 704)
    ..lineTo(224, 666)
    ..lineTo(240, 634)
    ..lineTo(264, 626)
    ..lineTo(264, 601)
    ..lineTo(304, 601)
    ..lineTo(304, 628)
    ..lineTo(329, 645)
    ..lineTo(348, 676)
    ..lineTo(348, 704)
    ..close();
  static final _ballCut = Path()..addOval(Rect.fromCircle(center: _MongProps._normalBall.center, radius: 42));
  static final _santaBallCut = Path()..addOval(Rect.fromCircle(center: _MongProps._santaBall.center, radius: 46));

  void paint(Canvas c, MongLink link, double t) {
    final from = link.from, to = link.to;
    final end = MongMotion.cycle + t, start = max(0.0, t);
    double ease(double a, double b) => _ease(t, a, b);
    double bump(double a, double b) => _hop(t, a, b);
    final actor = _Mong(c, actions, winter);
    final still = _Mong(c, original, winter);
    void draw(
      MongMotion motion,
      double at, {
      double x = 0,
      double h = 0,
      double tilt = 0,
      double k = 1,
      Path? cut,
      bool? eyes,
      double effect = 1,
    }) {
      c.save();
      c.translate(320 + x, 562 - h);
      c.rotate(tilt);
      c.scale(k);
      c.translate(-320, -562);
      if (motion.row == null) {
        still.draw(MongSheet(motion).mood, at, eyes: eyes, effect: effect);
      } else if (motion == MongMotion.tap) {
        actor.tap(at);
      } else {
        final dog = motion == MongMotion.bark || motion == MongMotion.bell ? _Mong(c, waiting, winter) : actor;
        dog.action(motion, at, cut: cut);
      }
      c.restore();
    }

    // 움직이는 소품은 원화 좌표에 맞춰 잘라서 한 번만 그린다.
    void prop(Path path, Offset center, double x, double y, double angle, {double scale = 1.35, bool base = false}) {
      c.save();
      c.translate(x, y);
      c.rotate(angle);
      c.scale(scale);
      if (base && winter != null) {
        // 연필을 문 산타 원화는 두 번째 줄에 있다.
        c.translate(-294, -639);
        c.clipPath(_santaPen);
        still._paint(_santaPen.getBounds());
        c.restore();
        return;
      }
      c.translate(-center.dx, -center.dy);
      c.clipPath(path);
      (base ? still : actor)._paint(path.getBounds());
      c.restore();
    }

    final ballCut = winter == null ? _ballCut : _santaBallCut;
    final bellClear = winter == null ? _bellClear : _MongTap._santaBell;
    switch (link) {
      case MongLink.ball:
        final p = ease(-.17, .53), d = bump(-.16, .26);
        if (t < .065) {
          draw(from, min(end, 4.59), cut: ballCut, x: -34 * d, tilt: -.095 * d, h: 7 * d);
        } else {
          draw(
            to,
            start,
            x: 35 * (1 - ease(.065, .46)),
            tilt: .14 * (1 - ease(.065, .48)),
            h: -4 * (1 - ease(.065, .4)),
          );
        }
        actor._flight(actor._ball, Offset(458 - 530 * p, 512 + 20 * bump(-.15, .48)), -9 * p, 1.35);
      case MongLink.roll:
        // 구른 뒤 다시 고개를 드는 자세를 생략하고 눈을 감은 채 잠든다.
        final p = ease(-.86, .66), q = ease(-.59, -.06);
        if (t < -.07) {
          draw(from, min(end, 3.75), x: 52 * p + 14 * q, tilt: -.05 * q, h: -10 * q);
        } else {
          draw(
            to,
            start,
            x: -36 * (1 - p),
            h: 10 * (1 - ease(-.07, .34)),
            tilt: .04 * (1 - p),
            eyes: false,
            effect: ease(.02, .74),
          );
        }
      case MongLink.nap:
        final v = ease(-.53, .04), p = ease(-.69, -.035), rise = bump(-.42, .35);
        if (t < -.44) {
          final wake = ease(-.67, -.44);
          draw(
            from,
            end,
            eyes: t > -.74,
            effect: 1 - ease(-.97, -.57),
            h: 9 * wake,
            tilt: -.085 * wake,
            k: 1 + .045 * wake,
          );
        } else if (t < -.035) {
          draw(MongMotion.roll, .02, x: 39 + 26 * v, tilt: -.18 + .38 * v, h: 30 * v - 12 * (1 - v));
        } else {
          draw(to, start, h: -4 * rise, x: -3 * rise, tilt: -.048 * rise, k: 1 - .039 * rise);
        }
        if (t < -.035) prop(_toy, const Offset(205, 297), 734 - 372 * p, 508 - 26 * bump(-.6, -.075), .66 * (p - 1));
      case MongLink.plush:
        final p = ease(-.47, -.30), h = bump(-.39, .14);
        if (t < -.3) {
          draw(from, end, h: -5 * p, tilt: .03 * p, k: 1 - .02 * p);
        } else {
          if (t < .22) {
            draw(to, start, cut: ballCut, tilt: -.056 * h, x: 27 * h, h: 4 * h);
            final u = ease(-.27, .22);
            actor._flight(actor._ball, Offset(731 - 273 * u, 512 - 12 * _jump(t, -.19, .16)), -5 * (u - 1), 1.35);
          } else {
            draw(to, start);
          }
          final v = ease(-.3, .31);
          prop(_toy, const Offset(205, 297), 362 - 481 * v, 507 + 23 * v - 15 * _jump(t, -.3, .03), -.7 * v);
        }
      case MongLink.nod:
        final p = ease(-.71, -.25), dip = bump(-.42, .28);
        if (t < -.29) {
          draw(from, end, eyes: t > -.5, tilt: .08 * p, h: -5 * p, k: 1 - .055 * p, effect: 1 - p);
          final u = 1 - ease(-.67, -.15);
          prop(_book, const Offset(191, 1008), 340 + 52 * u, 505 + 278 * u, .19 * u);
        } else {
          if (t < .045) {
            final v = ease(-.29, .045);
            draw(to, .76, tilt: -.057 + .118 * v, h: 18 - 27 * v);
          } else {
            draw(to, start, tilt: -.037 * dip, h: 7 * dip);
          }
          final z = ease(-.29, .32);
          prop(
            _pen,
            const Offset(300, 211),
            380 - 500 * z,
            377 + 230 * z + 74 * bump(-.29, .28),
            -.04 - 2.1 * z,
            scale: 1,
            base: true,
          );
        }
      case MongLink.read:
        final p = ease(-.46, -.17), v = bump(-.36, .25);
        if (t < -.19) {
          draw(from, min(end, 4.28), tilt: -.026 * p, h: 5 * p);
        } else {
          if (t < .042) {
            draw(to, 1.81, tilt: -.03 * v, h: 8 * v);
          } else {
            draw(to, start, h: 4 * v);
          }
          final u = ease(-.23, .41);
          prop(_book, const Offset(191, 1008), 340 - 205 * u, 505 + 278 * u, -.27 * u);
        }
      case MongLink.typing:
        final p = ease(-.19, 0), d = bump(-.48, .05);
        if (t < -.56) {
          draw(from, end, k: 1 - .028 * ease(-.76, -.56));
        } else if (t < -.39) {
          draw(from, .065, tilt: .026 * d, h: -3 * d);
        } else if (t < -.21) {
          draw(from, 1.12, tilt: .03 * d, h: -4 * d);
        } else {
          draw(to, start, x: -18 * (1 - p), tilt: .056 * (1 - p), k: 1 + .109 * (1 - p), h: 5 * (1 - p));
          final u = ease(-.22, .4);
          prop(_pc, const Offset(247, 291), 406 - 158 * u, 490 + 326 * u, -.34 * u);
        }
        if (t >= -.74 && t < -.21) {
          final v = ease(-.74, -.21);
          prop(
            _paper,
            const Offset(297, 552),
            530 - 95 * v,
            451 - 6 * v - 4 * bump(-.74, -.21),
            .42 * (1 - v),
            scale: 1.1 * (.08 + v),
          );
        }
      case MongLink.delivery:
        final p = ease(0, .48), h = bump(-.19, .28);
        if (t < 0) {
          final close = ease(-.23, 0);
          draw(
            from,
            t > -.075 ? 0 : end,
            k: 1 + .12 * close,
            h: 12 * close,
            x: 10 * close + 65 * (t > -.075 ? sin(t * 2 * pi / 1.15) : 0.0),
          );
        } else {
          if (t < .133) {
            draw(MongMotion.bark, .39, x: -8 * p, tilt: -.037 * h, k: .946 + .054 * p);
          } else if (t < .34) {
            draw(MongMotion.bell, 0, cut: bellClear, tilt: .038 * h, x: 5 * (1 - p));
            final v = ease(.14, .344);
            prop(_pen, const Offset(300, 211), -106 + 470 * v, 462 - 120 * v, .63 * (v - 1), scale: 1, base: true);
          } else {
            draw(to, start, tilt: .027 * h, effect: ease(.35, .57));
          }
          final u = t / .65;
          prop(
            _paper,
            const Offset(297, 552),
            463 + u * (380 - 18 * u),
            428 - 104 * u - 236 * u * u,
            .05 * sin(9 * u) + 1.16 * u,
            scale: 1.1 - .36 * u,
          );
        }
      case MongLink.bark:
        final p = ease(-.64, -.24), d = bump(-.42, .27);
        if (t < -.25) {
          draw(from, end, tilt: -.086 * p, x: -15 * p);
        } else if (t < .22) {
          draw(to, start, cut: bellClear, tilt: .055 * d, x: -7 * d);
        } else {
          draw(to, start);
        }
        if (t < .22) {
          final q = ease(-.57, .22);
          prop(
            winter == null ? _MongTap._bellShape : _MongTap._santaBell,
            Offset(winter == null ? 281 : 270, 653),
            737 - 272 * q,
            507 - 59 * bump(-.57, .07) - 10 * bump(.07, .22),
            -.38 * (1 - q),
          );
        }
      case MongLink.bell:
        if (t < -.42) {
          draw(from, min(end, 4.39));
        } else {
          actor.tap(t, movingBell: true);
        }
      case MongLink.tap:
        if (t < -.055) {
          actor.tap(end);
        } else {
          final v = bump(-.62, .4);
          draw(to, start, tilt: .043 * v, k: 1 + .024 * v);
        }
      case MongLink.beg:
        final v = bump(-.38, .23);
        if (t < -.22) {
          draw(from, end, tilt: .06 * v);
        } else if (t < -.027) {
          draw(MongMotion.bell, 0, cut: bellClear, tilt: .072 * v);
        } else {
          draw(to, start, tilt: -.025 * v, x: 8 * v);
        }
    }
  }
}
