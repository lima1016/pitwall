// 펫 SVG 안 `<style>`의 CSS 애니메이션 부분 집합.
// flutter_svg는 CSS 애니메이션을 그리지 않는다. 여기서 읽은 값으로 층마다 Flutter 변환을 건다.
//
// 지원: 선택자 `#id`/`.class`(태그 붙여도 됨, 쉼표 목록), animation 축약과 개별 속성
// (이름, 길이, timing-function: linear/ease/ease-in/ease-out/ease-in-out/cubic-bezier, delay(음수 포함),
// iteration-count: infinite/숫자, direction: normal/reverse/alternate/alternate-reverse),
// transform-origin(px/%/키워드), transform-box, @keyframes(퍼센트/from/to, 묶음 `0%,100%`).
// 키프레임 속성은 transform(rotate/scale/translate/translateX/translateY)과 opacity만. 나머지는 무시한다.
// 어떤 입력에도 예외를 밖으로 내지 않는다: 구조가 깨지면 빈 시트(정지 그림).
//
// Flutter에 의존하지 않는다(isolate에서 파싱).

import 'dart:math' as math;

import 'pet_affine.dart';

// ---- 변환 함수 ----

sealed class PetTOp {
  const PetTOp();
  PetAffine get matrix;
}

class PetRotate extends PetTOp {
  const PetRotate(this.deg);
  final double deg;
  @override
  PetAffine get matrix => PetAffine.rotate(deg);
  @override
  bool operator ==(Object other) => other is PetRotate && other.deg == deg;
  @override
  int get hashCode => deg.hashCode;
  @override
  String toString() => 'rotate(${deg}deg)';
}

class PetScale extends PetTOp {
  const PetScale(this.sx, this.sy);
  final double sx, sy;
  @override
  PetAffine get matrix => PetAffine.scale(sx, sy);
  @override
  bool operator ==(Object other) => other is PetScale && other.sx == sx && other.sy == sy;
  @override
  int get hashCode => Object.hash(sx, sy);
  @override
  String toString() => 'scale($sx, $sy)';
}

class PetTranslate extends PetTOp {
  const PetTranslate(this.tx, this.ty);
  final double tx, ty;
  @override
  PetAffine get matrix => PetAffine.translate(tx, ty);
  @override
  bool operator ==(Object other) => other is PetTranslate && other.tx == tx && other.ty == ty;
  @override
  int get hashCode => Object.hash(tx, ty);
  @override
  String toString() => 'translate($tx, $ty)';
}

final _cssFn = RegExp(r'([a-zA-Z]+)\(([^()]*)\)');
final _number = RegExp(r'^[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?$');
final _dimension = RegExp(r'^([+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?)([a-zA-Z%]*)$');

double? _num(String s) => _number.hasMatch(s) ? double.tryParse(s) : null;

double? _angle(String s) {
  final m = _dimension.firstMatch(s.trim());
  if (m == null) return null;
  final v = double.parse(m.group(1)!);
  return switch (m.group(2)!.toLowerCase()) {
    'deg' => v,
    'turn' => v * 360,
    'rad' => v * 180 / math.pi,
    'grad' => v * 0.9,
    '' when v == 0 => 0,
    _ => null,
  };
}

/// px 길이. 단위 없는 숫자도 px로 받는다(브라우저보다 너그럽게). %와 다른 단위는 null.
double? _px(String s) {
  final m = _dimension.firstMatch(s.trim());
  if (m == null) return null;
  final unit = m.group(2)!.toLowerCase();
  return unit == 'px' || unit.isEmpty ? double.parse(m.group(1)!) : null;
}

List<String> _args(String s) => s.split(RegExp(r'[\s,]+')).where((x) => x.isNotEmpty).toList();

/// CSS `transform` 값. `none`은 빈 목록, 지원 안 하는 함수·단위가 하나라도 있으면 null(그 속성 무시).
List<PetTOp>? parsePetTransformOps(String value) {
  final text = value.trim();
  if (text.toLowerCase() == 'none') return const [];
  final ops = <PetTOp>[];
  var covered = 0;
  for (final m in _cssFn.allMatches(text)) {
    if (text.substring(covered, m.start).trim().isNotEmpty) return null;
    covered = m.end;
    final args = _args(m.group(2)!);
    final PetTOp? op = switch ((m.group(1)!.toLowerCase(), args.length)) {
      ('rotate', 1) => _maybe(_angle(args[0]), (a) => PetRotate(a)),
      ('translate', 1) => _maybe(_px(args[0]), (x) => PetTranslate(x, 0)),
      ('translate', 2) => _maybe2(_px(args[0]), _px(args[1]), (x, y) => PetTranslate(x, y)),
      ('translatex', 1) => _maybe(_px(args[0]), (x) => PetTranslate(x, 0)),
      ('translatey', 1) => _maybe(_px(args[0]), (y) => PetTranslate(0, y)),
      ('scale', 1) => _maybe(_num(args[0]), (s) => PetScale(s, s)),
      ('scale', 2) => _maybe2(_num(args[0]), _num(args[1]), (x, y) => PetScale(x, y)),
      ('scalex', 1) => _maybe(_num(args[0]), (x) => PetScale(x, 1)),
      ('scaley', 1) => _maybe(_num(args[0]), (y) => PetScale(1, y)),
      _ => null,
    };
    if (op == null) return null;
    ops.add(op);
  }
  if (text.substring(covered).trim().isNotEmpty) return null;
  return ops;
}

T? _maybe<T>(double? v, T Function(double) f) => v == null ? null : f(v);
T? _maybe2<T>(double? a, double? b, T Function(double, double) f) => a == null || b == null ? null : f(a, b);

PetAffine petOpsMatrix(List<PetTOp> ops) {
  var m = PetAffine.identity;
  for (final op in ops) {
    m = m * op.matrix;
  }
  return m;
}

PetTOp _identityLike(PetTOp op) => switch (op) {
  PetRotate() => const PetRotate(0),
  PetScale() => const PetScale(1, 1),
  PetTranslate() => const PetTranslate(0, 0),
};

double _lerp(double a, double b, double t) => a + (b - a) * t;

/// 두 변환 목록 보간. 함수 종류가 순서대로 같으면 함수별로(짧은 쪽은 항등 함수로 채운다),
/// 아니면 행렬 성분 보간(끝값은 정확하고 가운데는 근사).
PetAffine lerpPetOps(List<PetTOp> from, List<PetTOp> to, double t) {
  final n = math.max(from.length, to.length);
  final a = [for (var i = 0; i < n; i++) i < from.length ? from[i] : _identityLike(to[i])];
  final b = [for (var i = 0; i < n; i++) i < to.length ? to[i] : _identityLike(from[i])];
  final out = <PetTOp>[];
  for (var i = 0; i < n; i++) {
    final PetTOp? mixed = switch ((a[i], b[i])) {
      (PetRotate x, PetRotate y) => PetRotate(_lerp(x.deg, y.deg, t)),
      (PetScale x, PetScale y) => PetScale(_lerp(x.sx, y.sx, t), _lerp(x.sy, y.sy, t)),
      (PetTranslate x, PetTranslate y) => PetTranslate(_lerp(x.tx, y.tx, t), _lerp(x.ty, y.ty, t)),
      _ => null,
    };
    if (mixed == null) return PetAffine.lerp(petOpsMatrix(from), petOpsMatrix(to), t);
    out.add(mixed);
  }
  return petOpsMatrix(out);
}

// ---- 타이밍 ----

class PetTiming {
  const PetTiming(this.x1, this.y1, this.x2, this.y2) : _isLinear = false;
  const PetTiming._straight() : x1 = 0, y1 = 0, x2 = 1, y2 = 1, _isLinear = true;

  static const linear = PetTiming._straight();
  static const ease = PetTiming(0.25, 0.1, 0.25, 1);
  static const easeIn = PetTiming(0.42, 0, 1, 1);
  static const easeOut = PetTiming(0, 0, 0.58, 1);
  static const easeInOut = PetTiming(0.42, 0, 0.58, 1);

  final double x1, y1, x2, y2;
  final bool _isLinear;

  static double _bez(double p1, double p2, double s) {
    final u = 1 - s;
    return 3 * u * u * s * p1 + 3 * u * s * s * p2 + s * s * s;
  }

  /// 진행도 [x](0~1) → 늦춘 진행도.
  double transform(double x) {
    if (_isLinear || x <= 0 || x >= 1) return x.clamp(0, 1).toDouble();
    // x(s) = x를 이분법으로 푼다(단조 증가, x1·x2는 0~1).
    var lo = 0.0;
    var hi = 1.0;
    var s = x;
    for (var i = 0; i < 40; i++) {
      final v = _bez(x1, x2, s);
      if ((v - x).abs() < 1e-7) break;
      if (v < x) {
        lo = s;
      } else {
        hi = s;
      }
      s = (lo + hi) / 2;
    }
    return _bez(y1, y2, s);
  }

  @override
  bool operator ==(Object other) =>
      other is PetTiming &&
      other._isLinear == _isLinear &&
      other.x1 == x1 &&
      other.y1 == y1 &&
      other.x2 == x2 &&
      other.y2 == y2;
  @override
  int get hashCode => Object.hash(_isLinear, x1, y1, x2, y2);
}

PetTiming _parseTiming(String v) {
  final t = v.trim().toLowerCase();
  switch (t) {
    case 'linear':
      return PetTiming.linear;
    case 'ease':
      return PetTiming.ease;
    case 'ease-in':
      return PetTiming.easeIn;
    case 'ease-out':
      return PetTiming.easeOut;
    case 'ease-in-out':
      return PetTiming.easeInOut;
  }
  final m = RegExp(r'^cubic-bezier\(([^()]*)\)$').firstMatch(t);
  if (m != null) {
    final a = _args(m.group(1)!).map(_num).toList();
    if (a.length == 4 && a.every((x) => x != null)) {
      final x1 = a[0]!, x2 = a[2]!;
      if (x1 >= 0 && x1 <= 1 && x2 >= 0 && x2 <= 1) return PetTiming(x1, a[1]!, x2, a[3]!);
    }
  }
  return PetTiming.linear; // steps() 등 모르는 값
}

bool _isTiming(String t) =>
    const {'linear', 'ease', 'ease-in', 'ease-out', 'ease-in-out', 'step-start', 'step-end'}.contains(t) ||
    t.startsWith('cubic-bezier(') ||
    t.startsWith('steps(');

// ---- 애니메이션 ----

enum PetDirection { normal, reverse, alternate, alternateReverse }

PetDirection? _parseDirection(String v) => switch (v.trim().toLowerCase()) {
  'normal' => PetDirection.normal,
  'reverse' => PetDirection.reverse,
  'alternate' => PetDirection.alternate,
  'alternate-reverse' => PetDirection.alternateReverse,
  _ => null,
};

class PetAnimation {
  const PetAnimation({
    required this.name,
    required this.duration,
    this.timing = PetTiming.ease,
    this.delay = 0,
    this.iterations = 1,
    this.direction = PetDirection.normal,
  });

  final String name;

  /// 초.
  final double duration;
  final PetTiming timing;

  /// 초. 음수면 그만큼 앞에서 시작한다.
  final double delay;

  /// [double.infinity]면 무한.
  final double iterations;
  final PetDirection direction;
}

double? _time(String s) {
  final m = _dimension.firstMatch(s.trim());
  if (m == null) return null;
  final v = double.parse(m.group(1)!);
  return switch (m.group(2)!.toLowerCase()) {
    's' => v,
    'ms' => v / 1000,
    _ => null,
  };
}

class PetFrame {
  const PetFrame(this.offset, {this.transform, this.opacity});
  final double offset;
  final List<PetTOp>? transform;
  final double? opacity;
}

class PetKeyframes {
  const PetKeyframes(this.name, this.frames);
  final String name;

  /// offset 순.
  final List<PetFrame> frames;

  bool get hasTransform => frames.any((f) => f.transform != null);
  bool get hasOpacity => frames.any((f) => f.opacity != null);

  /// 지원하는 속성(transform·opacity)이 하나라도 있으면 true.
  bool get hasMotion => hasTransform || hasOpacity;

  /// 회전·크기 변환이 있어 기준점(transform-origin)이 결과에 영향을 주면 true.
  bool get needsOrigin => frames.any((f) => f.transform?.any((op) => op is! PetTranslate) ?? false);
}

/// 한 시점의 값. [transform]이 null이면 애니메이션이 변환을 정하지 않는다(요소의 원래 변환).
typedef PetSample = ({PetAffine? transform, double opacity});

const PetSample _rest = (transform: null, opacity: 1.0);

/// [t]초(시계 시작부터)에서 [anim]·[keys]의 값. 기준점은 반영하지 않는다(부르는 쪽에서 감싼다).
PetSample samplePetAnimation(PetAnimation anim, PetKeyframes keys, double t) {
  final dur = anim.duration;
  if (!(dur > 0) || !t.isFinite) return _rest;
  final local = t - anim.delay;
  if (local < 0) return _rest; // 시작 전 (fill-mode는 지원하지 않는다: none)
  if (anim.iterations.isFinite && local >= anim.iterations * dur) return _rest;
  final cycles = local / dur;
  // 아주 짧은 시간(1e-320s)이면 반복 수가 무한대: 셀 수 없으니 정지. 정수로 바꾸지 않아 큰 값에도 던지지 않는다.
  if (!cycles.isFinite) return _rest;
  final iter = cycles.floorToDouble();
  var p = cycles - iter;
  final odd = iter % 2 == 1;
  final reversed = switch (anim.direction) {
    PetDirection.normal => false,
    PetDirection.reverse => true,
    PetDirection.alternate => odd,
    PetDirection.alternateReverse => !odd,
  };
  if (reversed) p = 1 - p;

  PetAffine? transform;
  if (keys.hasTransform) {
    final track = [
      for (final f in keys.frames)
        if (f.transform != null) (f.offset, f.transform!),
    ];
    final seg = _segment(track, p, const <PetTOp>[]);
    transform = lerpPetOps(seg.$1, seg.$2, anim.timing.transform(seg.$3));
  }
  var opacity = 1.0;
  if (keys.hasOpacity) {
    final track = [
      for (final f in keys.frames)
        if (f.opacity != null) (f.offset, f.opacity!),
    ];
    final seg = _segment(track, p, 1.0);
    opacity = _lerp(seg.$1, seg.$2, anim.timing.transform(seg.$3)).clamp(0.0, 1.0);
  }
  return (transform: transform, opacity: opacity);
}

/// 속성 하나의 키프레임 목록에서 [p]가 든 구간 (시작 값, 끝 값, 구간 안 진행도).
/// 0%·100%가 없으면 원래 값([rest])이 그 자리에 있다.
(T, T, double) _segment<T>(List<(double, T)> track, double p, T rest) {
  final pts = [
    if (track.first.$1 > 0) (0.0, rest),
    ...track,
    if (track.last.$1 < 1) (1.0, rest),
  ];
  for (var i = 0; i < pts.length - 1; i++) {
    final (o0, v0) = pts[i];
    final (o1, v1) = pts[i + 1];
    if (p >= o0 && p <= o1) {
      final span = o1 - o0;
      return (v0, v1, span <= 0 ? 1.0 : (p - o0) / span);
    }
  }
  final last = pts.last.$2;
  return (last, last, 1);
}

// ---- 스타일시트 ----

/// transform-origin 한 축. [percent]면 [value]는 0~100(viewBox 크기 기준).
class PetLength {
  const PetLength(this.value, this.percent);
  final double value;
  final bool percent;

  double resolve(double ref) => percent ? ref * value / 100 : value;

  @override
  bool operator ==(Object other) => other is PetLength && other.value == value && other.percent == percent;
  @override
  int get hashCode => Object.hash(value, percent);
  @override
  String toString() => percent ? '$value%' : '${value}px';
}

class PetComputedStyle {
  const PetComputedStyle({this.animation, this.originX, this.originY, this.originInvalid = false, this.transformBox});
  final PetAnimation? animation;
  final PetLength? originX;
  final PetLength? originY;

  /// transform-origin이 있지만 읽을 수 없는 값(em 등).
  final bool originInvalid;
  final String? transformBox;
}

class _Selector {
  const _Selector(this.tag, this.id, this.cls);
  final String? tag;
  final String? id;
  final String? cls;

  int get specificity => (id != null ? 100 : 0) + (cls != null ? 10 : 0) + (tag != null ? 1 : 0);

  bool matches(String tag, String? id, List<String> classes) =>
      (this.tag == null || this.tag == tag) &&
      (this.id == null || this.id == id) &&
      (cls == null || classes.contains(cls));
}

class _Rule {
  const _Rule(this.selectors, this.decls, this.order);
  final List<_Selector> selectors;
  final List<(String, String)> decls;
  final int order;
}

class PetStyleSheet {
  const PetStyleSheet._(this.keyframes, this._rules);
  static const empty = PetStyleSheet._({}, []);

  final Map<String, PetKeyframes> keyframes;
  final List<_Rule> _rules;

  /// 요소 하나의 계산된 값. 우선순위: 구체성(태그 < class < id) → 나중 규칙 → 인라인 style.
  PetComputedStyle styleFor({required String tag, String? id, List<String> classes = const [], String? inlineStyle}) {
    final hits = <(int, int, List<(String, String)>)>[];
    final lowTag = tag.toLowerCase();
    for (final r in _rules) {
      var best = -1;
      for (final s in r.selectors) {
        if (s.matches(lowTag, id, classes)) best = math.max(best, s.specificity);
      }
      if (best >= 0) hits.add((best, r.order, r.decls));
    }
    hits.sort((x, y) => x.$1 != y.$1 ? x.$1.compareTo(y.$1) : x.$2.compareTo(y.$2));
    final props = <String, String>{};
    for (final h in hits) {
      for (final (k, v) in h.$3) {
        props[k] = v;
      }
    }
    if (inlineStyle != null) {
      try {
        for (final (k, v) in _declarations(inlineStyle)) {
          props[k] = v;
        }
      } on FormatException {
        // 깨진 인라인 style은 무시
      }
    }
    return _compute(props);
  }
}

PetComputedStyle _compute(Map<String, String> p) {
  PetAnimation? anim;
  final name = p['animation-name']?.trim();
  final dur = _time(_first(p['animation-duration'] ?? '0s')) ?? 0;
  if (name != null && name.isNotEmpty && name.toLowerCase() != 'none' && dur > 0) {
    final iterRaw = _first(p['animation-iteration-count'] ?? '1').toLowerCase();
    final iterations = iterRaw == 'infinite' ? double.infinity : (_num(iterRaw) ?? 1);
    if (iterations > 0) {
      anim = PetAnimation(
        name: name,
        duration: dur,
        timing: _parseTiming(_first(p['animation-timing-function'] ?? 'ease')),
        delay: _time(_first(p['animation-delay'] ?? '0s')) ?? 0,
        iterations: iterations,
        direction: _parseDirection(_first(p['animation-direction'] ?? 'normal')) ?? PetDirection.normal,
      );
    }
  }
  PetLength? ox, oy;
  var bad = false;
  final origin = p['transform-origin'];
  if (origin != null) {
    final parsed = _parseOrigin(origin);
    if (parsed == null) {
      bad = true;
    } else {
      (ox, oy) = parsed;
    }
  }
  return PetComputedStyle(
    animation: anim,
    originX: ox,
    originY: oy,
    originInvalid: bad,
    transformBox: p['transform-box']?.trim().toLowerCase(),
  );
}

/// 쉼표 목록이면 첫 번째(여러 애니메이션은 첫 번째만).
String _first(String v) => _splitTop(v, ',').first.trim();

(PetLength, PetLength)? _parseOrigin(String v) {
  final parts = _args(v.trim().toLowerCase());
  if (parts.isEmpty || parts.length > 3) return null;
  PetLength? axis(String s, {required bool x}) {
    switch (s) {
      case 'center':
        return const PetLength(50, true);
      case 'left' when x:
      case 'top' when !x:
        return const PetLength(0, true);
      case 'right' when x:
      case 'bottom' when !x:
        return const PetLength(100, true);
    }
    final m = _dimension.firstMatch(s);
    if (m == null) return null;
    final n = double.parse(m.group(1)!);
    return switch (m.group(2)!) {
      '%' => PetLength(n, true),
      'px' || '' => PetLength(n, false),
      _ => null,
    };
  }

  var a = parts[0];
  var b = parts.length > 1 ? parts[1] : 'center';
  if (a == 'top' || a == 'bottom' || b == 'left' || b == 'right') (a, b) = (b, a);
  final x = axis(a, x: true);
  final y = axis(b, x: false);
  return x == null || y == null ? null : (x, y);
}

/// 괄호 밖의 [sep]로 나눈다.
List<String> _splitTop(String s, String sep) {
  final out = <String>[];
  var depth = 0;
  var start = 0;
  for (var i = 0; i < s.length; i++) {
    final ch = s[i];
    if (ch == '(') depth++;
    if (ch == ')') depth = math.max(0, depth - 1);
    if (ch == sep && depth == 0) {
      out.add(s.substring(start, i));
      start = i + 1;
    }
  }
  out.add(s.substring(start));
  return out;
}

/// `a:b; c:d` → [(a, b), (c, d)]. `animation` 축약은 개별 속성 여섯 개로 펼친다.
List<(String, String)> _declarations(String body) {
  final out = <(String, String)>[];
  for (final raw in _splitTop(body, ';')) {
    final colon = raw.indexOf(':');
    if (colon <= 0) continue;
    final prop = raw.substring(0, colon).trim().toLowerCase();
    var value = raw.substring(colon + 1).trim();
    value = value.replaceAll(RegExp(r'!\s*important\s*$', caseSensitive: false), '').trim();
    if (prop.isEmpty || value.isEmpty) continue;
    if (prop == 'animation') {
      out.addAll(_expandAnimation(value));
    } else {
      out.add((prop, value));
    }
  }
  return out;
}

List<(String, String)> _expandAnimation(String value) {
  final tokens = _splitTop(_first(value).replaceAll(RegExp(r'\s+'), ' '), ' ').map((t) => t.trim()).where((t) => t.isNotEmpty);
  String? name, timing, iter, dir;
  final times = <String>[];
  for (final t in tokens) {
    final low = t.toLowerCase();
    if (_time(low) != null && times.length < 2) {
      times.add(low);
    } else if (_isTiming(low) && timing == null) {
      timing = low;
    } else if ((low == 'infinite' || _num(low) != null) && iter == null) {
      iter = low;
    } else if (_parseDirection(low) != null && dir == null) {
      dir = low;
    } else if (const {'none', 'forwards', 'backwards', 'both', 'running', 'paused'}.contains(low)) {
      // fill-mode·play-state는 지원하지 않는다
    } else {
      name ??= t;
    }
  }
  return [
    ('animation-name', name ?? 'none'),
    ('animation-duration', times.isNotEmpty ? times[0] : '0s'),
    ('animation-delay', times.length > 1 ? times[1] : '0s'),
    ('animation-timing-function', timing ?? 'ease'),
    ('animation-iteration-count', iter ?? '1'),
    ('animation-direction', dir ?? 'normal'),
  ];
}

final _simpleSelector = RegExp(r'^([a-zA-Z][\w-]*)?([#.])([\w-]+)$');

List<_Selector> _selectors(String text) {
  final out = <_Selector>[];
  for (final part in text.split(',')) {
    final m = _simpleSelector.firstMatch(part.trim());
    if (m == null) continue; // 자손·자식·의사·속성 선택자는 지원하지 않는다
    final tag = m.group(1)?.toLowerCase();
    final isId = m.group(2) == '#';
    out.add(_Selector(tag, isId ? m.group(3) : null, isId ? null : m.group(3)));
  }
  return out;
}

/// [start]의 `{` 짝 `}` 위치. 없으면 FormatException.
int _blockEnd(String s, int start) {
  var depth = 0;
  for (var i = start; i < s.length; i++) {
    final ch = s.codeUnitAt(i);
    if (ch == 0x7B) depth++;
    if (ch == 0x7D) {
      depth--;
      if (depth == 0) return i;
    }
  }
  throw const FormatException('unclosed block');
}

/// `<style>` 내용을 읽는다. 구조가 깨졌으면 빈 시트.
PetStyleSheet parsePetCss(String css) {
  try {
    return _parse(css);
  } on Object {
    return PetStyleSheet.empty;
  }
}

PetStyleSheet _parse(String raw) {
  final s = raw.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), ' ');
  if (s.contains('/*')) throw const FormatException('unclosed comment');
  final keyframes = <String, PetKeyframes>{};
  final rules = <_Rule>[];
  var i = 0;
  while (i < s.length) {
    final open = s.indexOf('{', i);
    final close = s.indexOf('}', i);
    if (open < 0) {
      if (close >= 0 || s.substring(i).replaceAll(';', '').trim().isNotEmpty) {
        throw const FormatException('stray text');
      }
      break;
    }
    if (close >= 0 && close < open) throw const FormatException('stray }');
    var prelude = s.substring(i, open).trim();
    // `@import …;` 같은 문장 at-rule은 건너뛴다.
    while (prelude.startsWith('@') && prelude.contains(';')) {
      prelude = prelude.substring(prelude.indexOf(';') + 1).trim();
    }
    final end = _blockEnd(s, open);
    final body = s.substring(open + 1, end);
    if (prelude.startsWith('@')) {
      final m = RegExp(r'^@(-[a-z]+-)?keyframes\s+([\w-]+)$', caseSensitive: false).firstMatch(prelude);
      if (m != null) keyframes[m.group(2)!] = _parseKeyframes(m.group(2)!, body);
    } else {
      if (body.contains('{')) throw const FormatException('nested block');
      final sel = _selectors(prelude);
      if (sel.isNotEmpty) rules.add(_Rule(sel, _declarations(body), rules.length));
    }
    i = end + 1;
  }
  return PetStyleSheet._(keyframes, rules);
}

PetKeyframes _parseKeyframes(String name, String body) {
  final byOffset = <double, ({List<PetTOp>? transform, double? opacity})>{};
  var i = 0;
  while (i < body.length) {
    final open = body.indexOf('{', i);
    if (open < 0) {
      if (body.substring(i).trim().isNotEmpty) throw const FormatException('stray text in keyframes');
      break;
    }
    final close = body.indexOf('}', open);
    if (close < 0) throw const FormatException('unclosed keyframe');
    final offsets = <double>[];
    for (final sel in body.substring(i, open).split(',')) {
      final t = sel.trim().toLowerCase();
      if (t == 'from') {
        offsets.add(0);
      } else if (t == 'to') {
        offsets.add(1);
      } else if (t.endsWith('%')) {
        final v = _num(t.substring(0, t.length - 1));
        if (v != null && v >= 0 && v <= 100) offsets.add(v / 100);
      }
    }
    List<PetTOp>? transform;
    double? opacity;
    for (final (k, v) in _declarations(body.substring(open + 1, close))) {
      if (k == 'transform') transform = parsePetTransformOps(v);
      if (k == 'opacity') {
        final t = v.trim();
        final o = t.endsWith('%') ? _num(t.substring(0, t.length - 1)).let((x) => x / 100) : _num(t);
        if (o != null) opacity = o.clamp(0.0, 1.0);
      }
    }
    for (final o in offsets) {
      final prev = byOffset[o];
      byOffset[o] = (transform: transform ?? prev?.transform, opacity: opacity ?? prev?.opacity);
    }
    i = close + 1;
  }
  final keys = byOffset.keys.toList()..sort();
  return PetKeyframes(name, [
    for (final k in keys) PetFrame(k, transform: byOffset[k]!.transform, opacity: byOffset[k]!.opacity),
  ]);
}

extension on double? {
  double? let(double Function(double) f) => this == null ? null : f(this!);
}
