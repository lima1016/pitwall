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
    required String mark,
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
    bool running = false,
  }) : mark = _path(mark) {
    Path cut(String? shape, List<Path?> holes) {
      var mask = _path(shape ?? 'M0 0H640V640H0Z');
      for (final hole in holes) {
        if (hole != null) mask = Path.combine(PathOperation.difference, mask, hole);
      }
      return mask;
    }

    final holes = [ear?.mask, other?.mask, tail?.mask, flag?.mask, this.mark];
    body = cut(back, running ? [_path(paw!), _path('M195 424L244 425L261 476L239 485Z')] : holes);
    head = top == null ? null : cut(top, running ? [ear?.mask, other?.mask, flag?.mask, _path(paw!)] : holes);
    hand = paw == null ? null : cut(paw, [flag?.mask]);
    fist = raised == null ? null : (pivot: const Offset(380, 387), mask: cut(raised, [_path(top!), this.mark]));
  }
  final _Eyes? eyes;
  final Offset neck;
  final Path mark;
  final _Joint? ear, other, tail, flag;
  late final _Joint? fist;
  late final Path body;
  late final Path? head, hand;
}

final _rigs = <(BuiltinPet, PetMood), _Rig>{
  (BuiltinPet.pit, PetMood.working): _Rig(
    neck: const Offset(287, 310),
    eyes: (280, 226, 378, 198, 1, 0.82, -0.3),
    top: 'M118 0H490V275L400 298Q372 331 335 323L287 314L225 329L242 320L207 312L223 306L197 302L211 294L162 277L120 234Z',
    back: 'M0 218H120L159 264L237 290L388 280L500 301L548 400V548H0Z',
    mark: 'M0 218H136L151 239L144 251L161 276Q132 284 119 326L117 351L134 375L125 413L124 443H0Z',
  ),
  (BuiltinPet.pit, PetMood.waiting): _Rig(
    neck: const Offset(238, 306),
    eyes: (230, 220, 329, 178, 1, 0.88, -0.4),
    ear: (
      pivot: const Offset(146, 155),
      mask: _path('M44 51L189 59L178 99Q175 111 149 140Q129 167 121 191Q109 202 78 195Z'),
    ),
    other: (pivot: const Offset(284, 81), mask: _path('M216 35L302 0L355 48L368 124Q347 114 320 91Q287 70 221 67Z')),
    top: 'M38 0H350L380 151L446 188L415 233Q376 226 365 266L337 308Q330 330 278 318L243 315L221 321L199 334L169 330L178 320L148 318L167 306L146 303L156 299Q99 286 81 242Z',
    back: 'M0 244H78Q112 283 163 290L201 305L300 301L359 268L380 230L460 239L530 270V530H0Z',
    tail: (
      pivot: const Offset(167, 338),
      mask: _path('M0 230L81 244Q97 276 147 300L171 315L186 341L159 369Q110 348 78 394L0 408Z'),
    ),
    mark: 'M361 5H470V144H380Z',
  ),
  (BuiltinPet.pit, PetMood.done): _Rig(
    mark: 'M409 14H567V167H462L409 126Z',
    flag: (pivot: const Offset(380, 302), mask: _path('M375 275L411 143L425 138L435 164L561 176V338L411 271L388 279Z')),
  ),
  (BuiltinPet.pit, PetMood.idle): _Rig(
    neck: const Offset(218, 289),
    top: 'M25 0H310L334 140L397 208L336 274Q283 261 271 296L246 299Q221 259 187 291L143 309L112 297L126 293Q84 280 61 237Z',
    back: 'M0 236H80L145 286L318 246L368 199H500V500H0Z',
    mark: 'M328 106L395 0H495V123L347 156Z',
    tail: (pivot: const Offset(363, 299), mask: _path('M339 276L380 206H493V328L414 353L360 341Q372 298 339 276Z')),
  ),
  (BuiltinPet.nori, PetMood.working): _Rig(
    neck: const Offset(248, 344),
    eyes: (189, 254, 327, 200, 1.16, 0.94, -0.38),
    top: 'M0 0H382L431 207L457 228L453 339L359 380L330 368L323 320Q265 354 150 343L0 323Z',
    back: 'M75 356L156 301L315 286L337 351L377 411L384 515H0Z',
    mark: 'M393 20H514V166H428L392 119Z',
    tail: (pivot: const Offset(120, 393), mask: _path('M30 339L120 333L121 376Q95 400 98 445L20 443Z')),
  ),
  (BuiltinPet.nori, PetMood.waiting): _Rig(
    neck: const Offset(265, 364),
    eyes: (239, 280, 366, 197, 1.2, 0.94, -0.52),
    top: 'M5 0H381L389 109L487 223L443 300Q382 291 362 338Q280 392 196 374L135 383L29 342Z',
    back: 'M60 386L202 341L310 295L383 281L447 303L512 397V540H60Z',
    mark: 'M393 0H520V127H412Z',
    tail: (pivot: const Offset(162, 450), mask: _path('M67 383L155 384L169 410Q140 450 155 486L70 493Z')),
  ),
  (BuiltinPet.nori, PetMood.done): _Rig(
    tail: (pivot: const Offset(101, 394), mask: _path('M0 298H87L122 354L91 423L0 420Z')),
    mark: 'M396 19H546V201L452 190L421 135Z',
    flag: (
      pivot: const Offset(327, 284),
      mask: _path('M327 274Q377 249 421 258L456 225H558V410H401L411 327Q372 301 326 294Z'),
    ),
  ),
  (BuiltinPet.nori, PetMood.idle): _Rig(
    neck: const Offset(237, 335),
    top: 'M10 0H326L346 135L416 202L394 251L338 322Q261 305 240 351L225 353Q198 306 137 341L74 346L3 288Z',
    back: 'M0 319H111L243 316L354 276L402 209H510V510H0Z',
    mark: 'M333 98L388 0H484V87L350 142Z',
  ),
  (BuiltinPet.bunny, PetMood.working): _Rig(
    neck: const Offset(315, 392),
    eyes: (263, 308, 378, 268, 1.08, 0.88, -0.34),
    top: 'M159 294L175 224Q215 143 288 151L363 146L413 193L408 252L428 274Q450 342 389 370Q311 410 217 397L178 358Z',
    back: 'M160 447L221 458L270 397L353 366L390 393L433 610H150Z',
    ear: (pivot: const Offset(220, 190), mask: _path('M63 36L230 38L257 167Q217 177 193 224L152 206L71 210Z')),
    other: (pivot: const Offset(303, 163), mask: _path('M211 0H398L355 179Q304 154 256 170Z')),
    mark: 'M416 124H540V228H460L418 193Z',
    flag: (
      pivot: const Offset(219, 415),
      mask: _path(
        'M0 210L161 212L168 237L162 246L218 383Q239 378 246 404L245 427L238 430L258 475L243 483L225 447Q194 449 188 414L199 383L192 369L0 442Z',
      ),
    ),
    paw: 'M225 390L260 401L294 397Q321 427 282 453L252 461L244 448L223 452L200 434Z',
    raised: 'M376 373L419 262L471 245L519 295L472 371L394 417Z',
    running: true,
  ),
  (BuiltinPet.bunny, PetMood.waiting): _Rig(
    neck: const Offset(324, 395),
    eyes: (292, 303, 405, 247, 1.17, 0.91, -0.45),
    top: 'M36 0H363L420 157L503 289L452 342Q411 337 397 374Q314 420 229 400L126 331L68 227Z',
    back: 'M87 419L267 372L346 338L404 306L457 337L521 590H86Z',
    ear: (pivot: const Offset(217, 193), mask: _path('M55 50L204 52L259 168Q221 197 208 245L49 231Z')),
    other: (pivot: const Offset(285, 159), mask: _path('M180 0H362L362 153Q310 141 260 166Z')),
    mark: 'M402 42H530V186L432 198Z',
    paw: 'M398 386Q406 334 451 346L492 367L442 426L411 423Z',
  ),
  (BuiltinPet.bunny, PetMood.done): _Rig(
    ear: (pivot: const Offset(181, 181), mask: _path('M15 34H179L223 159Q176 184 163 231L17 218Z')),
    other: (pivot: const Offset(261, 151), mask: _path('M164 0H344L328 151Q266 131 218 160Z')),
    mark: 'M369 41H530V205H403Z',
    flag: (pivot: const Offset(378, 363), mask: _path('M391 331L412 206H569V399L407 354Z')),
  ),
  (BuiltinPet.bunny, PetMood.idle): _Rig(
    neck: const Offset(305, 378),
    top: 'M37 0H383L393 212L458 258L479 341L450 366Q384 340 372 389L350 390Q314 370 283 409L232 422L166 383L64 220Z',
    back: 'M74 418L197 403L308 375L412 345L469 354L591 550V605H73Z',
    ear: (pivot: const Offset(227, 201), mask: _path('M65 44H213L274 198Q222 217 208 242L85 244Z')),
    other: (pivot: const Offset(315, 188), mask: _path('M200 0H388L360 187Q317 177 274 199Z')),
    mark: 'M389 176L461 82H530V177L413 220Z',
  ),
};
