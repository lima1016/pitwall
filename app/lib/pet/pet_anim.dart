// 움직이는 펫 SVG (DESIGN.md 8.1 "펫 (앱)" 움직이는 SVG).
// flutter_svg는 SVG 안 CSS 애니메이션을 그리지 않는다. 그래서 가져온/불러온 SVG를 한 번만(isolate에서)
// 층으로 나눈다: 움직이는 요소마다 "그 요소의 그림만 남긴" 같은 viewBox의 SVG 한 장, 그 사이의 정적 그림도
// 문서 순서대로 한 장씩. 위젯은 층을 Stack에 쌓고 층마다 Flutter 변환·불투명도만 바꾼다(프레임마다 파싱 없음).
//
// 층 변환 (viewBox 좌표): 움직이는 조상-자신 체인 e마다 P_e · C_e(t) · P_e⁻¹를 바깥부터 곱한다.
// P_e는 e 부모의 정적 CTM(체인 요소의 transform 속성은 CSS가 덮으므로 빼고 계산), C_e는
// T(origin) · 애니메이션 변환 · T(-origin) (변환을 움직이지 않으면 요소 자신의 transform 속성).
// 층 SVG에서도 체인 요소의 transform 속성을 지워 둘이 맞는다.
//
// 지원하지 않는 경우(깨진 XML·CSS, defs 안 요소, 중첩 svg 안 요소, 그려지는 요소를 가리키는 use,
// fill-box 기준 회전·크기 등)는 그 요소가 정지하거나 그림 전체가 정지 그림이다. 예외를 밖으로 내지 않는다.
// Flutter에 의존하지 않는다.

import 'dart:isolate';
import 'dart:math' as math;

import 'pet_affine.dart';
import 'pet_css.dart';
import 'pet_svg.dart';
import 'pet_xml.dart';

/// 펫 그림 하나의 최대 층 수(정적 층 포함). 넘는 움직이는 요소는 정적으로 그린다.
/// 층마다 합성 한 장이라 합성 비용이 층 수에 비례한다 (docs/perf/2026-12-02, 32에서 낮춤).
const petMaxLayers = 16;

class PetAnimLink {
  const PetAnimLink({
    required this.label,
    required this.parent,
    required this.originX,
    required this.originY,
    required this.base,
    required this.animation,
    required this.keyframes,
  });

  final String label;

  /// 부모의 정적 CTM (요소 좌표 → viewBox 좌표).
  final PetAffine parent;

  /// 기준점 (부모 좌표).
  final double originX, originY;

  /// 요소 자신의 transform 속성 (애니메이션이 변환을 정하지 않을 때).
  final PetAffine base;
  final PetAnimation animation;
  final PetKeyframes keyframes;
}

class PetArtLayer {
  const PetArtLayer({required this.svg, required this.label, required this.chain});
  final String svg;

  /// 정적 층은 'static', 움직이는 층은 요소 id(없으면 첫 class, 그것도 없으면 태그).
  final String label;

  /// 바깥에서 안쪽 순. 비었으면 정적 층.
  final List<PetAnimLink> chain;
}

class PetArt {
  const PetArt({required this.svg, this.layers = const [], this.vx = 0, this.vy = 0, this.vw = 1, this.vh = 1});

  /// 움직이지 않는 그림(층 없음).
  const PetArt.still(this.svg) : layers = const [], vx = 0, vy = 0, vw = 1, vh = 1;

  /// 검사·정리된 전체 SVG. 층이 없거나 애니메이션 줄이기면 이것을 그린다.
  final String svg;
  final List<PetArtLayer> layers;
  final double vx, vy, vw, vh;

  bool get animated => layers.isNotEmpty;

  /// viewBox 좌표 → [size]×[size] 위젯 좌표 (flutter_svg의 BoxFit.contain, 가운데 정렬과 같다).
  PetAffine viewToBox(double size) {
    final s = math.min(size / vw, size / vh);
    return PetAffine.translate((size - vw * s) / 2, (size - vh * s) / 2) *
        PetAffine.scale(s, s) *
        PetAffine.translate(-vx, -vy);
  }
}

/// 층 하나의 [t]초 값 (viewBox 좌표의 행렬, 불투명도).
({PetAffine matrix, double opacity}) samplePetLayer(PetArtLayer layer, double t) {
  var m = PetAffine.identity;
  var opacity = 1.0;
  for (final link in layer.chain) {
    final s = samplePetAnimation(link.animation, link.keyframes, t);
    final c = s.transform == null
        ? link.base
        : PetAffine.translate(link.originX, link.originY) *
              s.transform! *
              PetAffine.translate(-link.originX, -link.originY);
    m = m * link.parent.conjugate(c);
    opacity *= s.opacity;
  }
  return (matrix: m.isFinite ? m : PetAffine.identity, opacity: opacity.clamp(0.0, 1.0));
}

/// 가져오기·불러오기 때 한 번: 별도 isolate에서 층을 만들고 층마다 [verify](기본: flutter_svg 파서로
/// 미리 파싱)한다. 하나라도 실패하면 정지 그림.
Future<PetArt> preparePetArt(String svg, {bool Function(String)? verify}) async {
  final check = verify ?? petSvgParses;
  try {
    return await Isolate.run(() {
      final art = buildPetArt(svg);
      for (final l in art.layers) {
        if (!check(l.svg)) return PetArt.still(svg);
      }
      return art;
    });
  } on Object {
    return PetArt.still(svg);
  }
}

// ---- 층 만들기 ----

const _containers = {'g', 'a', 'switch'};
const _graphics = {'path', 'rect', 'circle', 'ellipse', 'line', 'polyline', 'polygon', 'image', 'use', 'text', 'svg'};
const _definitions = {
  'mask',
  'clipPath',
  'pattern',
  'linearGradient',
  'radialGradient',
  'filter',
  'symbol',
  'marker',
};

final _urlRef = RegExp(r'''url\(\s*['"]?#([^'")\s]+)''');
final _hrefRef = RegExp(r'''href\s*=\s*["']\s*#([^"']+)''');

Set<String> _refs(String text) => {
  for (final m in _urlRef.allMatches(text)) m.group(1)!,
  for (final m in _hrefRef.allMatches(text)) m.group(1)!,
};

class _Candidate {
  _Candidate(this.node, this.animation, this.keyframes, this.originX, this.originY);
  final PetXmlNode node;
  final PetAnimation animation;
  final PetKeyframes keyframes;
  final double originX, originY;
}

/// 동기 버전(테스트·isolate 안). 예외를 내지 않는다.
PetArt buildPetArt(String svg, {int maxLayers = petMaxLayers}) {
  try {
    final root = parsePetXml(svg);
    final vb = _viewBox(root);
    if (vb == null) return PetArt.still(svg);
    final (vx, vy, vw, vh) = vb;
    final layers = _layers(svg, root, vw, vh, maxLayers) ?? const [];
    return PetArt(svg: svg, layers: layers, vx: vx, vy: vy, vw: vw, vh: vh);
  } on Object {
    return PetArt.still(svg);
  }
}

double? _len(String? v) {
  if (v == null) return null;
  final m = RegExp(r'^\s*([+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?)\s*(px)?\s*$').firstMatch(v);
  return m == null ? null : double.parse(m.group(1)!);
}

/// viewBox (없으면 0 0 width height). flutter_svg와 같은 규칙.
(double, double, double, double)? _viewBox(PetXmlNode root) {
  double vx = 0, vy = 0, vw, vh;
  final vb = root.attr('viewBox');
  if (vb != null && vb.trim().isNotEmpty) {
    final parts = vb.trim().split(RegExp(r'[\s,]+')).map(double.tryParse).toList();
    if (parts.length < 4 || parts.any((p) => p == null)) return null;
    (vx, vy, vw, vh) = (parts[0]!, parts[1]!, parts[2]!, parts[3]!);
  } else {
    final w = _len(root.attr('width'));
    final h = _len(root.attr('height'));
    if (w == null || h == null) return null;
    (vw, vh) = (w, h);
  }
  if (!(vw > 0) || !(vh > 0) || !vw.isFinite || !vh.isFinite) return null;
  return (vx, vy, vw, vh);
}

/// 움직이는 층들. 나눌 수 없거나 움직일 것이 없으면 null.
List<PetArtLayer>? _layers(String src, PetXmlNode root, double vw, double vh, int maxLayers) {
  final css = StringBuffer();
  for (final n in root.descendantsAndSelf) {
    if (n.name == 'style') css.writeln(n.innerText(src));
  }
  if (css.isEmpty) return null;
  final sheet = parsePetCss(css.toString());
  if (sheet.keyframes.isEmpty) return null;

  // 그리는 트리를 문서 순서로 훑는다.
  final leaves = <PetXmlNode>[]; // 그림 요소(층 하나에만 들어간다)
  final keepAlways = <PetXmlNode>[]; // 그리지 않는 요소(style, title, id 없는 defs 항목 등): 모든 층에
  final definitions = <String, PetXmlNode>{}; // id 있는 정의(쓰는 층에만)
  final containers = <PetXmlNode>[root];
  final candidates = <_Candidate>[];
  final renderedIds = <String>{};

  void define(PetXmlNode n) {
    final id = n.attr('id');
    if (id != null && id.isNotEmpty) {
      definitions[id] = n;
    } else {
      keepAlways.add(n);
    }
  }

  void visit(PetXmlNode n) {
    final name = n.name;
    if (name == 'defs') {
      containers.add(n);
      n.children.forEach(define);
      return;
    }
    if (_definitions.contains(name)) {
      define(n);
      return;
    }
    final isContainer = _containers.contains(name);
    if (!isContainer && !_graphics.contains(name)) {
      keepAlways.add(n); // style, title, desc, metadata, 모르는 요소: flutter_svg가 그리지 않는다
      return;
    }
    final id = n.attr('id');
    if (id != null) renderedIds.add(id);
    final c = name == 'svg' ? null : _candidate(n, sheet, vw, vh);
    if (c != null) candidates.add(c);
    if (isContainer) {
      containers.add(n);
      n.children.forEach(visit);
    } else {
      leaves.add(n);
      if (name == 'svg' || name == 'text') {
        for (final d in n.descendantsAndSelf) {
          final did = d.attr('id');
          if (did != null) renderedIds.add(did);
        }
      }
    }
  }

  root.children.forEach(visit);
  if (candidates.isEmpty) return null;

  // 그려지는 요소를 가리키는 use가 있으면 층으로 나눌 수 없다(가리키는 요소가 다른 층에서 지워진다).
  for (final n in root.descendantsAndSelf) {
    if (n.name != 'use') continue;
    final href = n.attr('href')?.trim();
    if (href != null && href.startsWith('#') && renderedIds.contains(href.substring(1))) return null;
  }

  // 층 상한: 문서 순서로 하나씩 더해 보고 넘으면 그 요소는 정적.
  final byNode = {for (final c in candidates) c.node: c};
  PetXmlNode? ownerOf(PetXmlNode leaf, Set<PetXmlNode> chosen) {
    for (PetXmlNode? p = leaf; p != null; p = p.parent) {
      if (chosen.contains(p)) return p;
    }
    return null;
  }

  int segments(Set<PetXmlNode> chosen) {
    var count = 0;
    Object? last = const Object();
    for (final l in leaves) {
      final o = ownerOf(l, chosen);
      if (count == 0 || o != last) count++;
      last = o;
    }
    return count;
  }

  final chosen = <PetXmlNode>{};
  for (final c in candidates) {
    chosen.add(c.node);
    if (segments(chosen) > maxLayers) chosen.remove(c.node);
  }
  if (chosen.isEmpty) return null;

  // 부모의 정적 CTM (고른 요소의 transform 속성은 CSS가 덮으므로 단위 행렬).
  final parentCtm = <PetXmlNode, PetAffine>{};
  void ctm(PetXmlNode n, PetAffine parent) {
    parentCtm[n] = parent;
    final own = chosen.contains(n) ? PetAffine.identity : (parseSvgTransform(n.attr('transform')) ?? PetAffine.identity);
    final mine = parent * own;
    for (final ch in n.children) {
      ctm(ch, mine);
    }
  }

  ctm(root, PetAffine.identity);

  // 구간(같은 주인이 이어지는 그림 요소 묶음) = 층.
  final groups = <(PetXmlNode?, List<PetXmlNode>)>[];
  for (final l in leaves) {
    final o = ownerOf(l, chosen);
    if (groups.isEmpty || groups.last.$1 != o) groups.add((o, []));
    groups.last.$2.add(l);
  }

  // 참조는 요소마다 한 번만 훑는다(base64 이미지가 커서).
  final refCache = <PetXmlNode, Set<String>>{};
  Set<String> fullRefs(PetXmlNode n) => refCache[n] ??= _refs(src.substring(n.start, n.end));
  final containerRefs = <PetXmlNode, Set<String>>{
    for (final c in containers) c: _refs(src.substring(c.start, c.tagEnd)),
  };
  final alwaysRefs = <String>{for (final k in keepAlways) ...fullRefs(k)};

  final stripped = <PetXmlNode, String>{
    for (final n in chosen)
      if (n.attrs.any((a) => a.name == 'transform')) n: n.startTagWithout(const {'transform'}),
  };

  final layers = <PetArtLayer>[];
  for (final (owner, members) in groups) {
    final keep = members.toSet();
    // 이 층에 필요한 정의: 남는 요소·그룹·항상 남는 요소가 가리키는 것과 그것이 다시 가리키는 것.
    final need = <String>{...alwaysRefs};
    for (final c in containers) {
      need.addAll(containerRefs[c]!);
    }
    for (final m in members) {
      need.addAll(fullRefs(m));
    }
    final queue = need.toList();
    while (queue.isNotEmpty) {
      final d = definitions[queue.removeLast()];
      if (d == null) continue;
      for (final r in fullRefs(d)) {
        if (need.add(r)) queue.add(r);
      }
    }

    final edits = <(int, int, String)>[
      for (final l in leaves)
        if (!keep.contains(l)) (l.start, l.end, ''),
      for (final e in definitions.entries)
        if (!need.contains(e.key)) (e.value.start, e.value.end, ''),
      for (final e in stripped.entries) (e.key.start, e.key.tagEnd, e.value),
    ]..sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : (b.$2 - b.$1).compareTo(a.$2 - a.$1));
    final out = StringBuffer();
    var cursor = 0;
    for (final (s, e, text) in edits) {
      if (s < cursor) continue; // 이미 지운 범위 안
      out
        ..write(src.substring(cursor, s))
        ..write(text);
      cursor = e;
    }
    out.write(src.substring(cursor));

    final chain = <PetAnimLink>[];
    for (PetXmlNode? p = owner; p != null; p = p.parent) {
      if (!chosen.contains(p)) continue;
      final c = byNode[p]!;
      chain.insert(
        0,
        PetAnimLink(
          label: _label(p),
          parent: parentCtm[p] ?? PetAffine.identity,
          originX: c.originX,
          originY: c.originY,
          base: parseSvgTransform(p.attr('transform')) ?? PetAffine.identity,
          animation: c.animation,
          keyframes: c.keyframes,
        ),
      );
    }
    layers.add(PetArtLayer(svg: out.toString(), label: owner == null ? 'static' : _label(owner), chain: chain));
  }
  return layers;
}

String _label(PetXmlNode n) {
  final id = n.attr('id');
  if (id != null && id.isNotEmpty) return id;
  final cls = n.classes;
  return cls.isNotEmpty ? cls.first : n.name;
}

_Candidate? _candidate(PetXmlNode n, PetStyleSheet sheet, double vw, double vh) {
  final style = sheet.styleFor(tag: n.name, id: n.attr('id'), classes: n.classes, inlineStyle: n.attr('style'));
  final anim = style.animation;
  if (anim == null) return null;
  final keys = sheet.keyframes[anim.name];
  if (keys == null || !keys.hasMotion) return null;
  if (keys.needsOrigin) {
    // 기준점이 필요한데 기준 상자가 viewBox가 아니면(fill-box 등: 요소 경계 상자를 계산하지 않는다) 정지.
    final box = style.transformBox;
    if (style.originInvalid || (box != null && box != 'view-box')) return null;
  }
  return _Candidate(n, anim, keys, style.originX?.resolve(vw) ?? 0, style.originY?.resolve(vh) ?? 0);
}
