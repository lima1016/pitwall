import 'dart:math';

import 'pet_mood.dart';

enum MongMotion {
  nap,
  plush(0),
  roll(1),
  ball(2, 2),
  nod,
  typing(0, 2),
  delivery(1, 8),
  read(2, 2),
  tap,
  bark(0, 2),
  bell(1, 2),
  beg(2, 2),
  confetti,
  trophy(0),
  horn(1),
  frisbee(2);

  // 전용 원화는 행 번호가 없고, 나머지는 상태별 원화에서 한 행을 쓴다.
  const MongMotion([this.row, this.repeats = 1]);
  final int? row;
  final int repeats;
  static const cycle = 4.6;
  double phase(double seconds) => repeats == 1 ? seconds : seconds % (cycle / repeats);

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
