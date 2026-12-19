import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';

import 'mong_motion.dart';
import 'mong_sheet.dart';
import 'pet_mood.dart';
import 'pet_settings.dart';

part 'mong_painter.dart';
part 'mong_actions.dart';
part 'mong_props.dart';
part 'mong_tap.dart';
part 'mong_links.dart';
part 'somi_painter.dart';

double _pulse(double t, double width) => t.abs() >= width ? 0 : .5 + .5 * cos(pi * t / width);

/// 원화는 Image 위젯, 동작 시트는 MongPlayer가 소유한다. 시계가 바뀌면 그림만 다시 그린다.
class CrewPainter extends CustomPainter {
  CrewPainter({
    required this.pet,
    required this.mood,
    required this.image,
    required this.clock,
    required this.start,
    this.mongMotion,
    this.sheet,
  }) : super(repaint: clock);
  final MongMotion? mongMotion;
  final MongSheet? sheet;
  final BuiltinPet pet;
  final PetMood mood;
  final ui.Image image;
  final ValueListenable<double>? clock;
  final double start;
  double get seconds => max(0, (clock?.value ?? start) - start);
  @override
  bool shouldRepaint(CrewPainter old) =>
      old.image != image ||
      old.sheet != sheet ||
      old.pet != pet ||
      old.mood != mood ||
      old.clock != clock ||
      old.start != start ||
      old.mongMotion != mongMotion;
  @override
  void paint(Canvas canvas, Size size) {
    final frames = sheet;
    if (frames != null) {
      final src = frames.source(frames.index(seconds), image.width ~/ frames.columns);
      canvas.drawImageRect(image, src, Offset.zero & size, _ink);
      return;
    }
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
    if (motion == MongMotion.tap) {
      mong.tap(seconds % MongMotion.cycle);
    } else if (motion == null || motion.row == null) {
      mong.draw(mood, seconds);
    } else {
      mong.action(motion, seconds);
    }
    canvas.restore();
  }

  static final _ink = Paint()..filterQuality = FilterQuality.low;
}
