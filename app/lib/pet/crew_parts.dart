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
    String? raised,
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
    head = top == null ? null : cut(top, [...holes, if (raised != null) _path(raised)]);
    hand = paw == null ? null : cut(paw, [flag?.mask]);
    fist = raised == null ? null : (pivot: const Offset(441, 355), mask: _path(raised));
  }
  final _Eyes? eyes;
  final Offset neck;
  final Path? mark;
  final _Joint? ear, other, tail, flag;
  late final _Joint? fist;
  late final Path body;
  late final Path? head, hand;
}

final _rigs = <(BuiltinPet, PetMood), _Rig>{
  (BuiltinPet.pit, PetMood.working): _Rig(
    neck: const Offset(320, 350),
    eyes: (287, 255, 414, 221, 1.24, 1.04, -.26),
    top: 'M0 0H570V320L446 319Q381 375 251 360L173 340L154 319H0Z',
    back: 'M0 315L144 314L222 345L415 328L452 394H627V627H0Z',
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
  (BuiltinPet.nori, PetMood.working): _Rig(
    neck: const Offset(310, 381),
    eyes: (258, 284, 411, 234, 1.4, 1.17, -.31),
    top: 'M0 0H482L583 208L542 377L457 438L411 430L400 370Q307 405 212 395L147 382H0Z',
    back: 'M0 394L175 394L209 372L388 350L411 421L461 452L514 519V627H0Z',
    mark: 'M450 5H610V175H511L462 127Z',
    tail: (pivot: const Offset(177, 466), mask: _path('M72 390H181L192 452Q156 474 161 523H72Z')),
  ),
  (BuiltinPet.nori, PetMood.waiting): _Rig(
    neck: const Offset(311, 388),
    eyes: (228, 280, 381, 226, 1.47, 1.2, -.34),
    top: 'M0 0H439L523 252L493 320Q448 274 395 310L367 357Q312 409 209 401L160 391H0Z',
    back: 'M0 406H165L263 370L354 349L403 287L459 341L465 429L519 493V627H0Z',
    paw: 'M369 368Q371 302 420 288L479 302L466 386L392 418Z',
    mark: 'M459 12H600V191H506L462 151Z',
    tail: (pivot: const Offset(164, 460), mask: _path('M75 398H150L190 449Q141 471 145 522H60Z')),
  ),
  (BuiltinPet.nori, PetMood.done): _Rig(
    mark: 'M476 34H612V162L523 158L464 114Z',
    tail: (pivot: const Offset(124, 445), mask: _path('M0 355H117L159 417Q106 422 114 487H0Z')),
    flag: (
      pivot: const Offset(381, 318),
      mask: _path('M371 312Q409 311 475 350L487 288L626 258V465L448 424L458 377L375 329Z'),
    ),
  ),
  (BuiltinPet.nori, PetMood.idle): _Rig(
    neck: const Offset(310, 478),
    top: 'M0 0H518V350L482 402L487 470L450 512L391 497Q341 472 302 507Q270 477 204 498L80 503H0Z',
    back: 'M0 492L205 465L397 462L452 461L529 341H627V627H0Z',
    mark: 'M421 138L505 14H626V201H443Z',
  ),
  (BuiltinPet.bunny, PetMood.working): _Rig(
    neck: const Offset(352, 338),
    eyes: (311, 244, 447, 201, 1.29, 1.12, -.31),
    top: 'M119 229L203 0H602V401L494 375L444 327Q374 362 279 349L248 399L173 456L84 417Z',
    back: 'M125 432L264 411L280 321L434 311L461 358L488 373L444 404L542 520V627H118Z',
    ear: (pivot: const Offset(243, 314), mask: _path('M108 248L226 250L257 345L241 424L131 452Z')),
    other: (
      pivot: const Offset(507, 213),
      mask: _path('M488 143L603 170V399L481 388L497 284L512 265Q504 185 488 143Z'),
    ),
    mark: 'M474 23H605V150L512 146L479 106Z',
    flag: (
      pivot: const Offset(256, 362),
      mask: _path('M0 146H182L255 327Q291 327 285 377L316 430L287 435L265 392Q221 391 228 342L217 316L173 324L0 440Z'),
    ),
    raised: 'M432 337L465 301Q493 252 534 286L543 344L487 389L447 400Z',
  ),
  (BuiltinPet.bunny, PetMood.waiting): _Rig(
    neck: const Offset(320, 357),
    eyes: (246, 250, 387, 212, 1.39, 1.18, -.26),
    top: 'M0 0H611V468L470 433L418 354L384 308L359 351L221 371L172 442L0 465Z',
    back: 'M114 391L232 349L343 333L395 300L451 335L495 559V627H114Z',
    ear: (pivot: const Offset(163, 247), mask: _path('M0 283L147 213L192 220Q168 280 214 368L161 473H0Z')),
    other: (
      pivot: const Offset(445, 217),
      mask: _path('M406 158L483 189L603 341V448L442 403L424 292Q452 246 406 158Z'),
    ),
    paw: 'M365 347Q382 258 453 290L469 343L410 393L368 377Z',
    mark: 'M459 20H592V177H460Z',
  ),
  (BuiltinPet.bunny, PetMood.done): _Rig(
    ear: (pivot: const Offset(157, 265), mask: _path('M0 229L183 182L151 270L145 337L190 364L142 425H0Z')),
    other: (pivot: const Offset(454, 251), mask: _path('M469 212L548 268V412L432 365L448 289Z')),
    mark: 'M427 0H559V107L484 108L438 95Z',
    flag: (pivot: const Offset(432, 296), mask: _path('M449 104L480 106L621 133V271L452 231L443 264L426 261Z')),
  ),
  (BuiltinPet.bunny, PetMood.idle): _Rig(
    neck: const Offset(315, 384),
    top: 'M32 0H612V438L483 462L402 379L355 384L295 378L233 401L161 474H0Z',
    back: 'M70 481L215 392L308 365L404 370L431 414L520 528V627H45Z',
    ear: (pivot: const Offset(161, 291), mask: _path('M0 294L181 237Q135 323 200 399L162 483H0Z')),
    other: (pivot: const Offset(450, 245), mask: _path('M437 187L592 219V452L452 435L404 362Q461 310 437 187Z')),
    mark: 'M434 118L458 0H611V162H463Z',
  ),
};
