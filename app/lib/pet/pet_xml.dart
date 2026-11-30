// 펫 SVG를 층으로 나누기 위한 아주 작은 XML 토크나이저 (DESIGN.md 8.1 "펫 (앱)" 움직이는 SVG).
// 원본 글자에서의 위치(start/end)를 기억해, 요소를 지우거나 시작 태그만 바꾼 새 SVG를 글자 이어 붙이기로 만든다.
// 검사(checkPetSvg)를 통과한 SVG만 들어온다(DOCTYPE/ENTITY 없음). 깨졌으면 FormatException.
// Flutter에 의존하지 않는다(isolate에서 쓴다).

class PetXmlAttr {
  const PetXmlAttr(this.name, this.raw, this.quote);

  /// 접두 포함 이름 (`xlink:href`).
  final String name;

  /// 따옴표 안 원래 글자(엔티티 그대로).
  final String raw;
  final String quote;

  String get value => decodeXmlEntities(raw);
}

class PetXmlNode {
  PetXmlNode._(this.qname, this.start, this.parent);

  /// 접두 포함 이름 (`svg:g`).
  final String qname;

  /// 접두를 뺀 이름.
  String get name {
    final i = qname.indexOf(':');
    return i < 0 ? qname : qname.substring(i + 1);
  }

  /// `<` 위치.
  final int start;

  /// 시작 태그 끝(`>` 다음).
  int tagEnd = 0;

  /// 닫는 태그 `</` 위치. 스스로 닫히면 [tagEnd].
  int innerEnd = 0;

  /// 요소 끝(닫는 태그의 `>` 다음).
  int end = 0;
  bool selfClosing = false;
  final PetXmlNode? parent;
  final attrs = <PetXmlAttr>[];
  final children = <PetXmlNode>[];

  /// 접두를 뺀 이름으로 찾는다(`href`는 `xlink:href`도). 엔티티를 푼 값.
  String? attr(String local) {
    for (final a in attrs) {
      if (a.name == local) return a.value;
    }
    for (final a in attrs) {
      final i = a.name.indexOf(':');
      if (i >= 0 && a.name.substring(i + 1) == local) return a.value;
    }
    return null;
  }

  List<String> get classes =>
      (attr('class') ?? '').split(RegExp(r'\s+')).where((c) => c.isNotEmpty).toList(growable: false);

  /// 안쪽 글자. CDATA로 감쌌으면 벗긴다.
  String innerText(String src) {
    final t = src.substring(tagEnd, innerEnd).trim();
    if (t.startsWith('<![CDATA[') && t.endsWith(']]>')) return t.substring(9, t.length - 3);
    return t;
  }

  /// [skip] 속성을 뺀 시작 태그.
  String startTagWithout(Set<String> skip) {
    final b = StringBuffer('<$qname');
    for (final a in attrs) {
      if (skip.contains(a.name)) continue;
      b.write(' ${a.name}=${a.quote}${a.raw}${a.quote}');
    }
    b.write(selfClosing ? '/>' : '>');
    return b.toString();
  }

  /// 문서 순서로 자신과 모든 자손.
  Iterable<PetXmlNode> get descendantsAndSelf sync* {
    yield this;
    for (final c in children) {
      yield* c.descendantsAndSelf;
    }
  }
}

final _entity = RegExp(r'&(#x[0-9a-fA-F]+|#\d+|amp|lt|gt|quot|apos);');

String decodeXmlEntities(String s) {
  if (!s.contains('&')) return s;
  return s.replaceAllMapped(_entity, (m) {
    final e = m.group(1)!;
    switch (e) {
      case 'amp':
        return '&';
      case 'lt':
        return '<';
      case 'gt':
        return '>';
      case 'quot':
        return '"';
      case 'apos':
        return "'";
    }
    final code = e.startsWith('#x') ? int.tryParse(e.substring(2), radix: 16) : int.tryParse(e.substring(1));
    if (code == null || code < 0 || code > 0x10FFFF) return m.group(0)!;
    return String.fromCharCode(code);
  });
}

bool _isSpace(int c) => c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D;

/// 루트 `<svg>` 요소. 깨졌거나 루트가 svg가 아니면 FormatException.
PetXmlNode parsePetXml(String src) {
  final n = src.length;
  PetXmlNode? root;
  PetXmlNode? cur;
  var i = 0;

  int need(int at, String what) {
    if (at < 0) throw FormatException('unclosed $what');
    return at;
  }

  while (i < n) {
    final lt = src.indexOf('<', i);
    if (lt < 0) break;
    if (src.startsWith('<!--', lt)) {
      i = need(src.indexOf('-->', lt + 4), 'comment') + 3;
      continue;
    }
    if (src.startsWith('<![CDATA[', lt)) {
      i = need(src.indexOf(']]>', lt + 9), 'cdata') + 3;
      continue;
    }
    if (src.startsWith('<?', lt)) {
      i = need(src.indexOf('?>', lt + 2), 'processing instruction') + 2;
      continue;
    }
    if (src.startsWith('<!', lt)) {
      i = need(src.indexOf('>', lt + 2), 'declaration') + 1;
      continue;
    }
    if (src.startsWith('</', lt)) {
      final gt = need(src.indexOf('>', lt + 2), 'end tag');
      final name = src.substring(lt + 2, gt).trim();
      final open = cur;
      if (open == null || open.qname != name) throw FormatException('mismatched </$name>');
      open.innerEnd = lt;
      open.end = gt + 1;
      cur = open.parent;
      i = gt + 1;
      if (cur == null) break; // 루트가 닫혔다
      continue;
    }
    // 시작 태그
    var j = lt + 1;
    while (j < n && !_isSpace(src.codeUnitAt(j)) && src[j] != '>' && src[j] != '/') {
      j++;
    }
    final qname = src.substring(lt + 1, j);
    if (qname.isEmpty) throw const FormatException('empty tag name');
    if (root != null && cur == null) throw const FormatException('content after root');
    final node = PetXmlNode._(qname, lt, cur);
    while (true) {
      while (j < n && _isSpace(src.codeUnitAt(j))) {
        j++;
      }
      if (j >= n) throw const FormatException('unclosed start tag');
      if (src.startsWith('/>', j)) {
        node.selfClosing = true;
        j += 2;
        break;
      }
      if (src[j] == '>') {
        j += 1;
        break;
      }
      final nameStart = j;
      while (j < n && !_isSpace(src.codeUnitAt(j)) && src[j] != '=' && src[j] != '>' && src[j] != '/') {
        j++;
      }
      final attrName = src.substring(nameStart, j);
      if (attrName.isEmpty) throw const FormatException('bad attribute');
      while (j < n && _isSpace(src.codeUnitAt(j))) {
        j++;
      }
      if (j >= n || src[j] != '=') throw FormatException('attribute $attrName has no value');
      j++;
      while (j < n && _isSpace(src.codeUnitAt(j))) {
        j++;
      }
      if (j >= n) throw const FormatException('unclosed start tag');
      final q = src[j];
      if (q != '"' && q != "'") throw FormatException('unquoted attribute $attrName');
      final close = need(src.indexOf(q, j + 1), 'attribute value');
      node.attrs.add(PetXmlAttr(attrName, src.substring(j + 1, close), q));
      j = close + 1;
    }
    node.tagEnd = j;
    if (cur == null) {
      if (node.name != 'svg') throw const FormatException('root is not svg');
      root = node;
    } else {
      cur.children.add(node);
    }
    if (node.selfClosing) {
      node.innerEnd = j;
      node.end = j;
      if (cur == null) break;
    } else {
      cur = node;
    }
    i = j;
  }
  if (root == null) throw const FormatException('no root');
  if (cur != null) throw const FormatException('unclosed element');
  return root;
}
