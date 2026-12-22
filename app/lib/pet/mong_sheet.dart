import 'dart:math' as math;

import 'mong_motion.dart';
import 'pet_mood.dart';

typedef MongStep = ({MongSheet sheet, double origin, double end});

/// 몽이 한 동작(또는 연결 장면)의 프레임 시계. 그림은 원화에서 매 프레임 그린다.
class MongSheet {
  MongSheet(this.motion, {this.link, this.christmas = false})
    : mood = PetMood.values.firstWhere((m) => MongMotion.of(m).contains(motion));

  final MongMotion motion;
  final PetMood mood;
  final MongLink? link;
  final bool christmas;

  static String asset(PetMood mood, {required bool action, required bool christmas}) {
    final name = christmas
        ? (action ? 'mong-santa-${mood.name}' : 'mong-santa')
        : '${action ? 'mong-actions' : 'mong'}-${mood.name}';
    return 'assets/pets/$name.png';
  }

  /// 이 구간을 그리는 데 쓰는 원화. 연결 장면은 상태 원화, 동작 원화, 앞발(대기 동작) 원화 순서.
  List<String> get originals => [
    if (link != null || motion.row == null) asset(mood, action: false, christmas: christmas),
    if (link != null || motion.row != null) asset(mood, action: true, christmas: christmas),
    if (link != null) asset(PetMood.waiting, action: true, christmas: christmas),
  ];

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

  int index(double seconds) {
    final t = math.max(0.0, seconds);
    final local = link != null || mood == PetMood.done ? math.min(duration, t) : t % duration;
    return math.min(frames - 1, (local * fps + 1e-7).floor());
  }

  // 동작이 바뀔 때만 만든다. 같은 연결 장면을 경계 양쪽에서 나눠 쓰고 시간만 옮긴다.
  static List<MongStep> timeline(MongMotion motion, {required bool continuing, bool christmas = false}) {
    final base = MongSheet(motion, christmas: christmas);
    if (base.mood == PetMood.done) return [(sheet: base, origin: 0.0, end: double.infinity)];
    final steps = <MongStep>[];
    if (continuing) {
      final entry = MongLink.into(motion);
      steps.add((
        sheet: MongSheet(motion, link: entry, christmas: christmas),
        origin: -entry.before / entry.fps,
        end: entry.afterFrames / entry.fps,
      ));
    }
    final exit = MongLink.after(motion);
    final cut = MongMotion.cycle - exit.before / exit.fps;
    if (steps.isEmpty || steps.last.end < cut) steps.add((sheet: base, origin: 0.0, end: cut));
    steps.add((sheet: MongSheet(motion, link: exit, christmas: christmas), origin: cut, end: double.infinity));
    return steps;
  }
}
