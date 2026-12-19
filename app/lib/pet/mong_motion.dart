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
  tap(1),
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

/// 한 상태 안에서만 재생하는 연결 장면. 경계 앞뒤의 프레임 수를 따로 둔다.
/// 잠에 들고 깨는 구간만 느리게 샘플링해 한 장에 담는다.
enum MongLink {
  ball(MongMotion.ball, MongMotion.roll, 10, 34),
  roll(MongMotion.roll, MongMotion.nap, 39, 32, 40),
  nap(MongMotion.nap, MongMotion.plush, 46, 18, 48),
  plush(MongMotion.plush, MongMotion.ball, 28, 30),
  nod(MongMotion.nod, MongMotion.read, 48, 21),
  read(MongMotion.read, MongMotion.typing, 41, 26),
  typing(MongMotion.typing, MongMotion.delivery, 46, 26),
  delivery(MongMotion.delivery, MongMotion.nod, 14, 36),
  bark(MongMotion.bark, MongMotion.bell, 38, 19),
  bell(MongMotion.bell, MongMotion.tap, 42, 26),
  tap(MongMotion.tap, MongMotion.beg, 12, 27),
  beg(MongMotion.beg, MongMotion.bark, 24, 15);

  const MongLink(this.from, this.to, this.before, this.afterFrames, [this.fps = 60]);
  final MongMotion from, to;
  final int before, afterFrames, fps;

  static MongLink after(MongMotion motion) => values.firstWhere((link) => link.from == motion);
  static MongLink into(MongMotion motion) => values.firstWhere((link) => link.to == motion);
}

/// 처음 시작할 때는 무작위로 고르고, 같은 상태가 계속되면 이어지는 동작을 고른다.
/// 상태가 바뀌어도 남은 동작은 보존한다. 완료는 한 번씩만 재생하므로 매번 섞는다.
class MongMotions {
  MongMotions([Random? random]) : _random = random ?? Random();

  final Random _random;
  final _remaining = <PetMood, List<MongMotion>>{};
  final _last = <PetMood, MongMotion>{};

  MongMotion next(PetMood mood, {bool continuing = false}) {
    final moves = _remaining.putIfAbsent(mood, () => []);
    if (moves.isEmpty) {
      final last = _last[mood];
      final choices = MongMotion.of(mood).where((m) => m != last).toList();
      if (mood == PetMood.done) {
        moves.addAll(MongMotion.of(mood));
        moves.shuffle(_random);
        if (moves.last == last) {
          final i = _random.nextInt(moves.length - 1);
          moves.last = moves[i];
          moves[i] = last!;
        }
      } else {
        var first = continuing && last != null ? MongLink.after(last).to : choices[_random.nextInt(choices.length)];
        for (var i = 0; i < MongMotion.of(mood).length; i++) {
          moves.insert(0, first);
          first = MongLink.after(first).to;
        }
      }
    }
    return _last[mood] = moves.removeLast();
  }
}
