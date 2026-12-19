import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:path_parsing/path_parsing.dart';

import 'mong_motion.dart';
import 'pet_mood.dart';
import 'pet_settings.dart';

part 'crew_parts.dart';
part 'mong_painter.dart';
part 'mong_actions.dart';
part 'mong_joints.dart';
part 'somi_painter.dart';

double _pulse(double t, double width) => t.abs() >= width ? 0 : .5 + .5 * cos(pi * t / width);

/// 원화는 Image 위젯이 소유한다. 공용 시계가 바뀌면 그림만 다시 그린다.
class CrewPainter extends CustomPainter {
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
    canvas.scale(size.width / 640, size.height / 640);
    final mong = _Mong(canvas, image);
    final motion = mongMotion;
    if (motion == null || motion.row == null) {
      mong.draw(mood, seconds);
    } else {
      mong.action(motion, seconds);
    }
    canvas.restore();
  }
}
