// 2D 아핀 변환 (DESIGN.md 8.1 "펫 (앱)" 움직이는 SVG). Flutter에 의존하지 않아 isolate에서도 쓴다.
// SVG 행렬과 같은 뜻: x' = a·x + c·y + e, y' = b·x + d·y + f.

import 'dart:math' as math;

class PetAffine {
  const PetAffine(this.a, this.b, this.c, this.d, this.e, this.f);

  static const identity = PetAffine(1, 0, 0, 1, 0, 0);

  factory PetAffine.translate(double x, double y) => PetAffine(1, 0, 0, 1, x, y);
  factory PetAffine.scale(double sx, double sy) => PetAffine(sx, 0, 0, sy, 0, 0);
  factory PetAffine.rotate(double deg) {
    final r = deg * math.pi / 180;
    final cs = math.cos(r);
    final sn = math.sin(r);
    return PetAffine(cs, sn, -sn, cs, 0, 0);
  }

  final double a, b, c, d, e, f;

  /// this × [o]: [o]를 먼저 적용하고 그 다음 this.
  PetAffine operator *(PetAffine o) => PetAffine(
    a * o.a + c * o.b,
    b * o.a + d * o.b,
    a * o.c + c * o.d,
    b * o.c + d * o.d,
    a * o.e + c * o.f + e,
    b * o.e + d * o.f + f,
  );

  (double, double) applyTo(double x, double y) => (a * x + c * y + e, b * x + d * y + f);

  /// 역행렬. 거의 특이하면 단위 행렬(그리기를 깨뜨리지 않는다).
  PetAffine inverse() {
    final det = a * d - b * c;
    if (det.abs() < 1e-12 || !det.isFinite) return identity;
    return PetAffine(d / det, -b / det, -c / det, a / det, (c * f - d * e) / det, (b * e - a * f) / det);
  }

  /// 같은 행렬로 [m]을 [this] 좌표계에서 본 것: this · m · this⁻¹.
  PetAffine conjugate(PetAffine m) => this * m * inverse();

  double get rotationDeg => math.atan2(b, a) * 180 / math.pi;
  double get scaleX => math.sqrt(a * a + b * b);

  bool get isFinite => [a, b, c, d, e, f].every((v) => v.isFinite);

  static PetAffine lerp(PetAffine x, PetAffine y, double t) => PetAffine(
    x.a + (y.a - x.a) * t,
    x.b + (y.b - x.b) * t,
    x.c + (y.c - x.c) * t,
    x.d + (y.d - x.d) * t,
    x.e + (y.e - x.e) * t,
    x.f + (y.f - x.f) * t,
  );

  @override
  bool operator ==(Object other) =>
      other is PetAffine && other.a == a && other.b == b && other.c == c && other.d == d && other.e == e && other.f == f;

  @override
  int get hashCode => Object.hash(a, b, c, d, e, f);

  @override
  String toString() => 'PetAffine($a, $b, $c, $d, $e, $f)';
}

final _svgFn = RegExp(r'([a-zA-Z]+)\s*\(([^)]*)\)');
final _svgNum = RegExp(r'[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?');

/// SVG `transform` 속성(matrix/translate/scale/rotate/skewX/skewY 목록). 읽을 수 없으면 null.
PetAffine? parseSvgTransform(String? raw) {
  if (raw == null) return PetAffine.identity;
  final text = raw.trim();
  if (text.isEmpty) return PetAffine.identity;
  var m = PetAffine.identity;
  var covered = 0;
  for (final fn in _svgFn.allMatches(text)) {
    final gap = text.substring(covered, fn.start);
    if (gap.replaceAll(RegExp(r'[\s,]'), '').isNotEmpty) return null;
    covered = fn.end;
    final args = [for (final n in _svgNum.allMatches(fn.group(2)!)) double.parse(n.group(0)!)];
    final PetAffine? op = switch ((fn.group(1)!, args.length)) {
      ('matrix', 6) => PetAffine(args[0], args[1], args[2], args[3], args[4], args[5]),
      ('translate', 1) => PetAffine.translate(args[0], 0),
      ('translate', 2) => PetAffine.translate(args[0], args[1]),
      ('scale', 1) => PetAffine.scale(args[0], args[0]),
      ('scale', 2) => PetAffine.scale(args[0], args[1]),
      ('rotate', 1) => PetAffine.rotate(args[0]),
      ('rotate', 3) =>
        PetAffine.translate(args[1], args[2]) * PetAffine.rotate(args[0]) * PetAffine.translate(-args[1], -args[2]),
      ('skewX', 1) => PetAffine(1, 0, math.tan(args[0] * math.pi / 180), 1, 0, 0),
      ('skewY', 1) => PetAffine(1, math.tan(args[0] * math.pi / 180), 0, 1, 0, 0),
      _ => null,
    };
    if (op == null) return null;
    m = m * op;
  }
  if (text.substring(covered).replaceAll(RegExp(r'[\s,]'), '').isNotEmpty) return null;
  return m.isFinite ? m : null;
}
