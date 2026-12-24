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

/// 몽이 재생 구간과 그 구간들을 그릴 원화(에셋 경로별). 원화는 MongPlayer가 소유한다.
class MongPlayback {
  const MongPlayback(this.steps, this.originals);
  final List<MongStep> steps;
  final Map<String, ui.Image> originals;
}

/// 원화는 Image 위젯이나 MongPlayer가 소유한다. 시계가 바뀌면 원화에서 그림만 다시 그린다.
class CrewPainter extends CustomPainter {
  CrewPainter({
    required this.pet,
    required this.mood,
    required this.image,
    required this.clock,
    required this.start,
    this.mongMotion,
    this.playback,
  }) : super(repaint: clock);
  final MongMotion? mongMotion;
  /// 있으면 연결 장면까지 구간을 이어 그린다. [image]는 동작 구간의 원화.
  final MongPlayback? playback;
  final BuiltinPet pet;
  final PetMood mood;
  final ui.Image image;
  final ValueListenable<double>? clock;
  final double start;
  double get seconds => max(0, (clock?.value ?? start) - start);
  @override
  bool shouldRepaint(CrewPainter old) =>
      old.image != image ||
      old.playback != playback ||
      old.pet != pet ||
      old.mood != mood ||
      old.clock != clock ||
      old.start != start ||
      old.mongMotion != mongMotion;
  /// 지금 그리는 구간과 그 구간의 프레임 번호. [playback]이 있을 때만.
  (MongSheet, int) frame() {
    final steps = playback!.steps;
    final t = (clock?.value ?? start) - start;
    final step = steps.firstWhere((s) => t < s.end, orElse: () => steps.last);
    return (step.sheet, step.sheet.index(t - step.origin));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final play = playback;
    if (play == null) {
      _paint(canvas, size, seconds);
      return;
    }
    final (sheet, index) = frame();
    final link = sheet.link;
    if (link == null) {
      _paint(canvas, size, index / sheet.fps);
      return;
    }
    final [original, actions, waiting] = [for (final path in sheet.originals) play.originals[path]!];
    canvas.save();
    canvas.scale(size.width / 640, size.height / 640);
    MongLinkPainter(original, actions, waiting).paint(canvas, link, (index - link.before) / link.fps);
    canvas.restore();
  }

  void _paint(Canvas canvas, Size size, double seconds) {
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
}
