import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';

import 'mong_motion.dart';
import 'pet_mood.dart';

/// 생성 도구와 재생기가 같은 배치와 시계를 쓴다.
class MongSheet {
  MongSheet(this.motion, {this.page = 0}) : mood = PetMood.values.firstWhere((m) => MongMotion.of(m).contains(motion));

  final MongMotion motion;
  final PetMood mood;

  // 한 칸은 원화의 362픽셀짜리 자세를 거의 그대로 담는다. 한 장은 최대 4032 × 3584.
  static const side = 448;
  static const capacity = 72;
  final int page;
  String get path => 'assets/mong/${motion.name}${page == 0 ? '' : '-$page'}.webp';
  int get fps => motion == MongMotion.nap ? 24 : 60;

  // 발걸음과 숨까지 같은 구간만 반복한다.
  double get duration => switch (motion) {
    MongMotion.delivery => MongMotion.cycle / 4,
    _ => mood == PetMood.done ? 1.1 : MongMotion.cycle / motion.repeats,
  };

  late final int frames = mood == PetMood.done ? (duration * fps).round() + 1 : (duration * fps).ceil();
  late final int pages = (frames + capacity - 1) ~/ capacity;
  late final int first = page * capacity;
  late final int count = math.min(capacity, frames - first);
  late final int columns = math.sqrt(count).ceil();
  late final int rows = (count + columns - 1) ~/ columns;

  int index(double seconds) {
    final t = math.max(0.0, seconds);
    final local = mood == PetMood.done ? math.min(duration, t) : t % duration;
    return math.min(frames - 1, (local * fps + 1e-7).floor());
  }

  ui.Rect source(int index, int pixels) => ui.Rect.fromLTWH(
    ((index - first) % columns * pixels).toDouble(),
    ((index - first) ~/ columns * pixels).toDouble(),
    pixels.toDouble(),
    pixels.toDouble(),
  );

  Future<ui.Image> decode(AssetBundle bundle, int pixels) async {
    final buffer = await bundle.loadBuffer(path);
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      try {
        if (descriptor.width != columns * side || descriptor.height != rows * side) {
          throw FormatException('${descriptor.width}×${descriptor.height}', path);
        }
        final codec = await descriptor.instantiateCodec(targetWidth: columns * pixels, targetHeight: rows * pixels);
        try {
          return (await codec.getNextFrame()).image;
        } finally {
          codec.dispose();
        }
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
  }
}
