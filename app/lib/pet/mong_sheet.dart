import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';

import 'mong_motion.dart';
import 'pet_mood.dart';

typedef MongStep = ({MongSheet sheet, double origin, double end});

/// 생성 도구와 재생기가 같은 배치와 시계를 쓴다.
class MongSheet {
  MongSheet(this.motion, {this.page = 0, this.link})
    : mood = PetMood.values.firstWhere((m) => MongMotion.of(m).contains(motion));

  final MongMotion motion;
  final PetMood mood;

  // 한 칸은 원화의 362픽셀짜리 자세를 거의 그대로 담는다. 한 장은 최대 4032 × 3584.
  static const side = 448;
  static const capacity = 72;
  final int page;
  final MongLink? link;
  String get path => link != null
      ? 'assets/mong/links/${link!.from.name}.webp'
      : 'assets/mong/${motion.name}${page == 0 ? '' : '-$page'}.webp';
  int get fps => link?.fps ?? (motion == MongMotion.nap ? 24 : 60);

  // 발걸음과 숨까지 같은 구간만 반복한다.
  double get duration => link != null
      ? (link!.before + link!.afterFrames) / fps
      : switch (motion) {
          MongMotion.delivery => MongMotion.cycle / 4,
          _ => mood == PetMood.done ? 1.1 : MongMotion.cycle / motion.repeats,
        };

  late final int frames = link != null
      ? link!.before + link!.afterFrames
      : mood == PetMood.done
      ? (duration * fps).round() + 1
      : (duration * fps).ceil();
  late final int pages = (frames + capacity - 1) ~/ capacity;
  late final int first = page * capacity;
  late final int count = math.min(capacity, frames - first);
  late final int columns = math.sqrt(count).ceil();
  late final int rows = (count + columns - 1) ~/ columns;

  int index(double seconds) {
    final t = math.max(0.0, seconds);
    final local = link != null || mood == PetMood.done ? math.min(duration, t) : t % duration;
    return math.min(frames - 1, (local * fps + 1e-7).floor());
  }

  // 동작이 바뀔 때만 만든다. 같은 연결 시트를 경계 양쪽에서 나눠 쓰고 시간만 옮긴다.
  static List<MongStep> timeline(MongMotion motion, {required bool continuing}) {
    final base = MongSheet(motion);
    if (base.mood == PetMood.done) return [(sheet: base, origin: 0.0, end: double.infinity)];
    final steps = <MongStep>[];
    if (continuing) {
      final entry = MongLink.into(motion);
      steps.add((
        sheet: MongSheet(motion, link: entry),
        origin: -entry.before / entry.fps,
        end: entry.afterFrames / entry.fps,
      ));
    }
    final exit = MongLink.after(motion);
    final cut = MongMotion.cycle - exit.before / exit.fps;
    for (var repeat = 0; repeat * base.duration < cut; repeat++) {
      for (var page = 0; page < base.pages; page++) {
        final part = MongSheet(motion, page: page);
        final start = repeat * base.duration + part.first / part.fps;
        if (start >= cut) break;
        final end = math.min(cut, repeat * base.duration + (part.first + part.count) / part.fps);
        if (steps.isNotEmpty && end <= steps.last.end) continue;
        steps.add((sheet: part, origin: 0.0, end: end));
      }
    }
    steps.add((sheet: MongSheet(motion, link: exit), origin: cut, end: double.infinity));
    return steps;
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
