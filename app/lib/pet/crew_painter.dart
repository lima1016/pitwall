import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:path_parsing/path_parsing.dart';

import 'mong_motion.dart';
import 'pet_mood.dart';
import 'pet_settings.dart';

part 'crew_parts.dart';
part 'coni.dart';
part 'crew_eyes.dart';
part 'mong_painter.dart';
part 'mong_actions.dart';
part 'mong_joints.dart';
part 'somi_painter.dart';

double _pulse(double t, double width) => t.abs() >= width ? 0 : .5 + .5 * cos(pi * t / width);

/// 원화는 Image 위젯이 소유한다. 공용 시계가 바뀌면 그림만 다시 그린다.
class CrewPainter extends CustomPainter {
  static bool usesSheet(BuiltinPet pet, PetMood mood) =>
      pet == BuiltinPet.mong ||
      pet == BuiltinPet.somi ||
      pet == BuiltinPet.bunny && (mood == PetMood.working || mood == PetMood.waiting);

  CrewPainter({
    required this.pet,
    required this.mood,
    required this.image,
    required this.clock,
    required this.start,
    this.mongMotion,
  }) : super(repaint: clock);
  final MongMotion? mongMotion;
  final BuiltinPet pet;
  final PetMood mood;
  final ui.Image image;
  final ValueListenable<double>? clock;
  final double start;
  double get seconds => max(0, (clock?.value ?? start) - start);
  double get focus {
    if (mood != PetMood.working) return 0;
    if (clock == null) return 1;
    final z = min(1.0, seconds / .11);
    return z * z * (3 - 2 * z);
  }

  @override
  bool shouldRepaint(CrewPainter old) =>
      old.image != image ||
      old.pet != pet ||
      old.mood != mood ||
      old.clock != clock ||
      old.start != start ||
      old.mongMotion != mongMotion;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    if (pet == BuiltinPet.somi) {
      canvas.scale(size.width / 400, size.height / 400);
      _drawSomi(canvas, image, mood, seconds, clock == null);
      canvas.restore();
      return;
    }
    if (pet == BuiltinPet.mong) {
      canvas.scale(size.width / 640, size.height / 640);
      final mong = _Mong(canvas, image);
      final motion = mongMotion;
      if (motion == null || motion.row == null) {
        mong.draw(mood, seconds);
      } else {
        mong.action(motion, seconds);
      }
      canvas.restore();
      return;
    }
    if (usesSheet(pet, mood)) {
      canvas.scale(size.width / 680, size.height / 700);
      final coni = _Coni(canvas, image);
      if (mood == PetMood.working) {
        coni.jump(seconds);
      } else {
        coni.wait(seconds);
      }
      canvas.restore();
      return;
    }
    canvas.scale(size.width / image.width, size.height / image.height);
    _Frame(canvas, image, _rigs[(pet, mood)]!, pet, mood, focus).draw(seconds);
    canvas.restore();
  }
}

class _Frame {
  _Frame(this.c, this.image, this.r, this.pet, this.mood, this.k);
  final Canvas c;
  final ui.Image image;
  final _Rig r;
  final BuiltinPet pet;
  final PetMood mood;
  final double k;
  final ink = Paint()..filterQuality = FilterQuality.medium;
  void layer(Path? mask, {double x = 0, double y = 0, double opacity = 1}) {
    if (mask == null || opacity <= 0) return;
    c.save();
    c.translate(x, y);
    c.clipPath(mask);
    ink.color = const Color(0xffffffff).withValues(alpha: opacity.clamp(0, 1));
    c.drawImage(image, Offset.zero, ink);
    c.restore();
  }

  void rotate(Offset pivot, double angle, {double dy = 0}) {
    c.translate(pivot.dx, pivot.dy + dy);
    c.rotate(angle);
    c.translate(-pivot.dx, -pivot.dy);
  }

  void joint(_Joint? part, double angle) {
    if (part == null) return;
    c.save();
    rotate(part.pivot, angle);
    layer(part.mask);
    c.restore();
  }

  void dot(double x, double y, double w, double h, int color) {
    c.drawOval(Rect.fromCenter(center: Offset(x, y), width: w * 2, height: h * 2), Paint()..color = Color(color));
  }

  void draw(double seconds) {
    final working = mood == PetMood.working, waiting = mood == PetMood.waiting, idle = mood == PetMood.idle;
    final pit = pet == BuiltinPet.pit, bunny = pet == BuiltinPet.bunny;
    final elapsed = working ? seconds + 1.22 : seconds;
    final t = mood == PetMood.done ? min(seconds / 1.1, 1.0) * 1.84 : elapsed % 6;
    final p = t * pi / 3;
    if (pit || mood == PetMood.done) {
      c.translate(313, 313);
      c.scale(.94);
      c.translate(-313, -313);
    }
    final q = p + (pit ? 0 : 1.46);
    final bob = (1 - cos(2 * q)) * .5;
    final watch = waiting && pit;
    final look = watch ? _pulse(t - 3.8, 1.14) : _pulse(t - 3.65 + .25 * pet.index, 1.24);
    if (mood == PetMood.done) {
      final leap = _pulse(t - .82, .49), rebound = _pulse(t - 1.52, .21);
      rotate(const Offset(310, 470), -.091 * leap + .027 * rebound + .025 * sin(4 * q), dy: -34 * leap - 10 * rebound);
    }
    if (working && pit) {
      speed(seconds);
      c.translate(
        -15 + k * (28 + 10 * sin(3 * p)) + 11 * _pulse(t - 1.48, .16),
        k * (2.9 * sin(8 * p) + 1.2 * sin(14 * p)),
      );
    }
    if (idle && pit) dot(146, 409, 38, 35, 0xff76586b);
    if (watch) dot(150, 378, 41, 42, 0xff624a57);
    joint(r.tail, watch ? .18 * sin(2 * p) + .06 * sin(3 * p) : .14 * sin((idle ? 2 : 6) * q) + .05 * sin(4 * q));
    if (r.head == null) ears(t, q, look);
    if (idle && bunny) {
      // 귀와 뺨이 이어져 있어 발밑을 고정하고 원화 전체로 숨을 쉰다.
      c.save();
      c.translate(313, 598);
      c.rotate(.009 * sin(2 * q));
      c.scale(1, 1.009 - .018 * bob);
      c.translate(-313, -598);
      layer(r.body);
      c.restore();
    } else {
      layer(r.body);
    }
    if (r.head != null) {
      final (tilt, drop) = switch (mood) {
        PetMood.working => (
          k * (pit ? -.096 - .044 * cos(2 * pi * (seconds - .055) / 1.6) : .053 * sin(3 * q)),
          k * (pit ? 5 : 4 * sin(6 * q)),
        ),
        PetMood.waiting when pit => (.035 * sin(2 * p) - .078 * look, -8 * bob - 4 * look),
        PetMood.waiting => (.032 * sin(2 * q) - .066 * look, -3 * bob - look),
        PetMood.idle => (.025 * sin(2 * q) - .032 * look, 8 * bob - 4 + 4 * look),
        PetMood.done => (0.0, 0.0),
      };
      c.save();
      rotate(r.neck, tilt, dy: drop);
      ears(t, q, look);
      layer(r.head);
      if (waiting || (working && !pit)) {
        _eyes(c, r.eyes!, pet, k, working ? 0 : _pulse(t - 2.02, .125) + _pulse(t - 5.26, .116));
      }
      c.restore();
    }
    layer(r.hand);
    joint(r.flag, bunny ? .065 * sin(4 * q) : 0);
    switch (mood) {
      case PetMood.working:
        if (!pit) layer(r.mark, x: 4 * sin(6 * q), y: -3 * sin(6 * q), opacity: k * (.67 + .33 * sin(6 * q)));
      case PetMood.waiting:
        layer(r.mark, y: -(pit ? 8 : 12) * look - 4 * sin(3 * q));
      case PetMood.done:
        layer(r.mark, y: -5 * sin(4 * q), opacity: .66 + .34 * sin(4 * q));
      case PetMood.idle:
        layer(r.mark, x: 4 * sin(2 * q), y: -12 * bob, opacity: .72 + .28 * cos(2 * q));
    }
  }

  void ears(double t, double q, double look) {
    if (r.ear == null) return;
    if (pet == BuiltinPet.pit) {
      dot(147, 152, 26, 38, 0xff8c6979);
      dot(315, 76, 39, 23, 0xff8c6979);
      joint(r.ear, .19 * _pulse(t - .94, .155) - .057 * _pulse(t - 1.145, .16) + .084 * _pulse(t - 1.34, .13));
      joint(r.other, -.165 * _pulse(t - 4.58, .20) + .04 * _pulse(t - 4.84, .18));
      return;
    }
    // 늘어진 귀가 흔들려도 뺨과 맞닿는 쪽은 털로 이어진다.
    switch (mood) {
      case PetMood.done:
        dot(164, 263, 25, 58, 0xfff4d1c6);
        dot(462, 292, 23, 64, 0xfff4d1c6);
      case PetMood.idle:
      case PetMood.waiting:
      case PetMood.working:
        break;
    }
    final flick = _pulse(t - 1.46, .24) - .35 * _pulse(t - 1.78, .29);
    joint(r.ear, .061 * sin(3 * q) + .135 * flick + .05 * look);
    joint(r.other, -.066 * sin(2 * q - .68) - .11 * _pulse(t - 4.7, .33));
  }

  static final _lines = [
    _path('M14 274l121 -21M10 406l87 -15M0 343l114 -19'),
    _path('M6 240l114 -20M15 370l95 -16M5 306l78 -13'),
  ];
  void speed(double seconds) {
    c.save();
    c.clipRect(Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()));
    for (var i = 0; i < 2; i++) {
      final z = ((seconds - .055 + i * .22) % .45) / .45;
      final color = Color(i == 0 ? 0xff69f9ff : 0xffff89c9);
      c.save();
      c.translate(68 - 120 * z, 0);
      c.drawPath(
        _lines[i],
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 10
          ..color = color.withValues(alpha: k * min(1, min(z, 1 - z) / .3)),
      );
      c.restore();
    }
    c.restore();
  }
}
