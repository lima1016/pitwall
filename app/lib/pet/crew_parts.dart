part of 'crew_painter.dart';

// 원화 픽셀 기준으로 경계와 회전축을 기록한다. 경로 연산은 한 번만 한다.
class _Outline implements PathProxy {
  final path = Path();
  @override
  void moveTo(double x, double y) => path.moveTo(x, y);
  @override
  void lineTo(double x, double y) => path.lineTo(x, y);
  @override
  void cubicTo(double x1, double y1, double x2, double y2, double x3, double y3) =>
      path.cubicTo(x1, y1, x2, y2, x3, y3);
  @override
  void close() => path.close();
}

Path _path(String data) {
  final b = _Outline();
  writeSvgPathDataToPath(data, b);
  return b.path;
}

typedef _Joint = ({Offset pivot, Path mask});
typedef _Eyes = (double, double, double, double, double, double, double);

class _Rig {
  _Rig({
    String? mark,
    String? back,
    String? top,
    this.neck = Offset.zero,
    this.eyes,
    this.ear,
    this.other,
    this.tail,
    this.flag,
    String? paw,
  }) : mark = mark == null ? null : _path(mark) {
    Path cut(String? shape, List<Path?> holes) {
      var mask = _path(shape ?? 'M0 0H627V627H0Z');
      for (final hole in holes) {
        if (hole != null) mask = Path.combine(PathOperation.difference, mask, hole);
      }
      return mask;
    }

    final holes = [ear?.mask, other?.mask, tail?.mask, flag?.mask, this.mark];
    body = cut(back, holes);
    head = top == null ? null : cut(top, holes);
    hand = paw == null ? null : cut(paw, [flag?.mask]);
  }
  final _Eyes? eyes;
  final Offset neck;
  final Path? mark;
  final _Joint? ear, other, tail, flag;
  late final Path body;
  late final Path? head, hand;
}

final _rigs = <(BuiltinPet, PetMood), _Rig>{
  (BuiltinPet.pit, PetMood.working): _Rig(
    neck: const Offset(320, 350),
    eyes: (287, 255, 414, 221, 1.24, 1.04, -.26),
    top: 'M0 0H570V335L447 335Q375 372 251 360L203 348L173 332L154 319H0Z',
    back: 'M0 315L144 314L222 345L255 353L397 342L421 352L452 394H627V627H0Z',
  ),
  (BuiltinPet.pit, PetMood.waiting): _Rig(
    neck: const Offset(294, 346),
    eyes: (276, 242, 380, 197, 1.18, 1.02, -.4),
    ear: (pivot: const Offset(150, 158), mask: _path('M48 30L205 55L208 115Q150 167 136 211L51 199Z')),
    other: (pivot: const Offset(320, 72), mask: _path('M220 0H410L405 157L382 143Q360 90 266 71Z')),
    top: 'M0 0H449L449 145L548 178V257Q452 250 428 306Q395 340 321 356L234 357L165 337L134 314L0 308Z',
    back: 'M0 303L139 318L288 335L412 321L425 295L511 222L596 326V627H0Z',
    tail: (pivot: const Offset(170, 375), mask: _path('M0 294L133 310L180 343L213 363L204 419Q136 412 104 477H0Z')),
    mark: 'M444 3H575V167H454L445 132Z',
  ),
  (BuiltinPet.pit, PetMood.done): _Rig(
    mark: 'M415 8H563V122H425Z',
    flag: (pivot: const Offset(445, 303), mask: _path('M464 120H611V292L460 251L449 283L434 276Z')),
  ),
  (BuiltinPet.pit, PetMood.idle): _Rig(
    neck: const Offset(307, 379),
    top: 'M0 0H600V362L438 367Q394 391 369 384Q314 372 295 395L266 398L225 407L180 394L128 365L0 341Z',
    back: 'M0 330L152 357L226 386L381 362L480 383L594 483V627H0Z',
    tail: (pivot: const Offset(152, 410), mask: _path('M0 303L117 341L189 394L193 431Q121 439 100 495H0Z')),
    mark: 'M450 21H605V177H455Z',
  ),
  (BuiltinPet.bunny, PetMood.done): _Rig(
    ear: (pivot: const Offset(157, 265), mask: _path('M0 229L183 182L151 270L145 337L190 364L142 425H0Z')),
    other: (pivot: const Offset(454, 251), mask: _path('M469 212L548 268V412L432 365L448 289Z')),
    mark: 'M427 0H559V107L484 108L438 95Z',
    flag: (pivot: const Offset(432, 296), mask: _path('M449 104L480 106L621 133V271L452 231L443 264L426 261Z')),
  ),
  (BuiltinPet.bunny, PetMood.idle): _Rig(
    mark: 'M434 118L458 0H611V162H463Z',
  ),
};
