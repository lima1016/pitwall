import 'dart:math';

import 'pet_mood.dart';

enum MongMotion {
  nap,
  plush(0, [(.45, 1), (.92, 2), (1.25, 3), (1.55, 2), (1.83, 3), (2.2, 2), (2.84, 3), (3.18, 2), (3.55, 1), (4, 0)]),
  roll(1, [(.5, 1), (.92, 2), (1.32, 1), (1.75, 2), (2.22, 3), (3.7, 0)]),
  ball(2, [(.48, 1), (.77, 2), (1.24, 3), (1.94, 0)], 2),
  nod,
  typing(0, [(.17, 2), (.33, 1), (.53, 2), (.7, 0), (.92, 2), (1.08, 1), (1.25, 2), (1.46, 3), (2, 0)], 2),
  delivery(1, [(.12, 1), (.3, 2), (.44, 3)], 8),
  read(2, [(.63, 1), (1.13, 2), (1.54, 3), (2.08, 0)], 2),
  tap,
  bark(0, [(.3, 1), (.52, 2), (.78, 1), (1, 3), (1.35, 0)], 2),
  bell(1, [(.38, 1), (.78, 2), (1.02, 1), (1.33, 2), (1.58, 3)], 2),
  beg(2, [(.42, 1), (.84, 2), (1.22, 3), (1.55, 2), (1.94, 1)], 2),
  confetti,
  trophy(0, [(.19, 1), (.4, 2), (.81, 3)]),
  horn(1, [(.18, 1), (.36, 2), (.78, 3)]),
  frisbee(2, [(.22, 1), (.46, 2), (.77, 3)]);

  // 새 원화는 상태별 한 장에 세 줄이다. 기존 동작은 전용 원화와 그리기를 유지한다.
  const MongMotion([this.row, this._poses = const [], this._repeats = 1]);
  final int? row;
  final List<(double, int)> _poses; // 동작을 시작한 뒤 자세를 바꾸는 시각(초)과 원화의 열
  final int _repeats;

  static const cycle = 4.6;

  double phase(double seconds) => _repeats == 1 ? seconds : seconds % (cycle / _repeats);

  int frameAt(double seconds) {
    final t = phase(seconds);
    var column = 0;
    for (final (at, pose) in _poses) {
      if (t < at) break;
      column = pose;
    }
    return column;
  }

  static List<MongMotion> of(PetMood mood) => switch (mood) {
    PetMood.idle => const [nap, plush, roll, ball],
    PetMood.working => const [nod, typing, delivery, read],
    PetMood.waiting => const [tap, bark, bell, beg],
    PetMood.done => const [confetti, trophy, horn, frisbee],
  };
}

/// 한 상태에서 전부 한 번씩 보여 준 뒤 다시 섞는다. 다른 상태를 거쳐도 순서가 이어진다.
class MongMotions {
  MongMotions([Random? random]) : _random = random ?? Random();

  final Random _random;
  final _remaining = <PetMood, List<MongMotion>>{};
  final _last = <PetMood, MongMotion>{};

  MongMotion next(PetMood mood) {
    final moves = _remaining.putIfAbsent(mood, () => []);
    if (moves.isEmpty) {
      moves.addAll(MongMotion.of(mood));
      moves.shuffle(_random);
      if (moves.last == _last[mood]) {
        final i = _random.nextInt(moves.length - 1);
        final previous = moves.last;
        moves.last = moves[i];
        moves[i] = previous;
      }
    }
    return _last[mood] = moves.removeLast();
  }
}
