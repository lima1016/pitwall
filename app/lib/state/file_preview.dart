// 파일 시트 미리 보기: 그림 종류·크기, 마크다운 블록·글자 모양.
// 화면과 떼어 둔 순수 로직이다. 마크다운은 제목·문단·굵게·기울임·코드·목록·코드 블록·인용·링크만 본다.

import 'dart:typed_data';

const _imageExts = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp'};

String _ext(String path) {
  final name = path.substring(path.lastIndexOf('/') + 1);
  final dot = name.lastIndexOf('.');
  return dot <= 0 ? '' : name.substring(dot + 1).toLowerCase();
}

/// 서버 `files/raw`가 내주는 그림 확장자인지.
bool isImagePath(String path) => _imageExts.contains(_ext(path));

bool isMarkdownPath(String path) => const {'md', 'markdown'}.contains(_ext(path));

/// 그림 머리에서 읽은 가로·세로 픽셀. 모르면 null. 그림을 풀지 않는다.
(int, int)? imageSize(Uint8List b) {
  int be16(int i) => (b[i] << 8) | b[i + 1];
  int le16(int i) => b[i] | (b[i + 1] << 8);
  int be32(int i) => (be16(i) << 16) | be16(i + 2);
  int le32(int i) => le16(i) | (le16(i + 2) << 16);
  bool starts(List<int> m, [int at = 0]) {
    if (b.length < at + m.length) return false;
    for (var i = 0; i < m.length; i++) {
      if (b[at + i] != m[i]) return false;
    }
    return true;
  }

  if (starts(const [0x89, 0x50, 0x4E, 0x47]) && b.length >= 24) return (be32(16), be32(20));
  if (starts('GIF8'.codeUnits) && b.length >= 10) return (le16(6), le16(8));
  if (starts('BM'.codeUnits) && b.length >= 26) return (le32(18), le32(22).toSigned(32).abs());
  if (starts('RIFF'.codeUnits) && starts('WEBP'.codeUnits, 8) && b.length >= 30) {
    if (starts('VP8X'.codeUnits, 12)) {
      return ((b[24] | b[25] << 8 | b[26] << 16) + 1, (b[27] | b[28] << 8 | b[29] << 16) + 1);
    }
    if (starts('VP8L'.codeUnits, 12)) {
      final v = le32(21);
      return ((v & 0x3FFF) + 1, ((v >> 14) & 0x3FFF) + 1);
    }
    if (starts('VP8 '.codeUnits, 12)) return (le16(26) & 0x3FFF, le16(28) & 0x3FFF);
    return null;
  }
  if (starts(const [0xFF, 0xD8])) {
    // JPEG: 표식을 따라가다 SOF(C0~CF, C4·C8·CC 제외)에서 크기를 읽는다.
    var i = 2;
    while (i + 9 < b.length) {
      if (b[i] != 0xFF) return null;
      final m = b[i + 1];
      if (m == 0xFF) {
        i++;
        continue;
      }
      if (m >= 0xC0 && m <= 0xCF && m != 0xC4 && m != 0xC8 && m != 0xCC) return (be16(i + 7), be16(i + 5));
      i += 2 + be16(i + 2);
    }
  }
  return null;
}

/// 글자 조각 하나의 모양.
class MdSpan {
  const MdSpan(this.text, {this.bold = false, this.italic = false, this.code = false, this.link});
  final String text;
  final bool bold, italic, code;

  /// 링크 주소(있으면). 여는 일은 화면이 http·https만 한다.
  final String? link;

  @override
  bool operator ==(Object other) =>
      other is MdSpan &&
      other.text == text &&
      other.bold == bold &&
      other.italic == italic &&
      other.code == code &&
      other.link == link;

  @override
  int get hashCode => Object.hash(text, bold, italic, code, link);

  @override
  String toString() =>
      'MdSpan($text${bold ? ' b' : ''}${italic ? ' i' : ''}${code ? ' c' : ''}${link == null ? '' : ' $link'})';
}

sealed class MdBlock {
  const MdBlock();
}

class MdHeading extends MdBlock {
  const MdHeading(this.level, this.text);
  final int level;
  final String text;
}

class MdParagraph extends MdBlock {
  const MdParagraph(this.text);
  final String text;
}

/// 목록 항목 하나. [marker]는 `•` 또는 `1.` 같은 번호, [depth]는 들여쓰기 단계.
class MdItem extends MdBlock {
  const MdItem(this.marker, this.text, this.depth);
  final String marker;
  final String text;
  final int depth;
}

class MdQuote extends MdBlock {
  const MdQuote(this.text);
  final String text;
}

class MdCode extends MdBlock {
  const MdCode(this.text);
  final String text;
}

class MdRule extends MdBlock {
  const MdRule();
}

final _heading = RegExp(r'^ {0,3}(#{1,6})\s+(.*?)\s*#*\s*$');
final _fence = RegExp(r'^ {0,3}(```|~~~)');
final _bullet = RegExp(r'^(\s*)[-*+]\s+(.*)$');
final _ordered = RegExp(r'^(\s*)(\d{1,9})[.)]\s+(.*)$');
final _rule = RegExp(r'^ {0,3}([-*_])(\s*\1){2,}\s*$');
final _quote = RegExp(r'^ {0,3}>\s?(.*)$');

/// 마크다운 글을 블록으로 나눈다. 모르는 문법은 문단 글자로 남긴다.
List<MdBlock> parseMarkdown(String source) {
  final lines = source.replaceAll('\r\n', '\n').replaceAll('\t', '    ').split('\n');
  final out = <MdBlock>[];
  final para = <String>[];
  final quote = <String>[];
  void flush() {
    if (para.isNotEmpty) out.add(MdParagraph(para.join(' ')));
    if (quote.isNotEmpty) out.add(MdQuote(quote.join(' ')));
    para.clear();
    quote.clear();
  }

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (_fence.firstMatch(line) case final f?) {
      flush();
      final close = f.group(1)!;
      final code = <String>[];
      for (i++; i < lines.length && !lines[i].trimLeft().startsWith(close); i++) {
        code.add(lines[i]);
      }
      out.add(MdCode(code.join('\n')));
      continue;
    }
    if (line.trim().isEmpty) {
      flush();
      continue;
    }
    if (_heading.firstMatch(line) case final h?) {
      flush();
      out.add(MdHeading(h.group(1)!.length, h.group(2)!));
    } else if (_rule.hasMatch(line)) {
      flush();
      out.add(const MdRule());
    } else if (_bullet.firstMatch(line) case final m?) {
      flush();
      out.add(MdItem('•', m.group(2)!, m.group(1)!.length ~/ 2));
    } else if (_ordered.firstMatch(line) case final m?) {
      flush();
      out.add(MdItem('${m.group(2)}.', m.group(3)!, m.group(1)!.length ~/ 2));
    } else if (_quote.firstMatch(line) case final q?) {
      if (para.isNotEmpty) flush();
      quote.add(q.group(1)!);
    } else if (out.lastOrNull is MdItem && para.isEmpty && quote.isEmpty && line.startsWith('  ')) {
      // 목록 항목이 다음 줄로 이어진다.
      final last = out.removeLast() as MdItem;
      out.add(MdItem(last.marker, '${last.text} ${line.trim()}', last.depth));
    } else {
      if (quote.isNotEmpty) flush();
      para.add(line.trim());
    }
  }
  flush();
  return out;
}

final _link = RegExp(r'^\[([^\]]*)\]\(([^)\s]*)(?:\s+"[^"]*")?\)');

/// 한 줄 글자를 모양별 조각으로. `` `코드` ``, `**굵게**`·`__굵게__`, `*기울임*`·`_기울임_`, `[글](주소)`, `\` 이스케이프.
List<MdSpan> parseInline(String text) {
  final out = <MdSpan>[];
  final buf = StringBuffer();
  var bold = false;
  var italic = false;
  void emit() {
    if (buf.isEmpty) return;
    out.add(MdSpan(buf.toString(), bold: bold, italic: italic));
    buf.clear();
  }

  bool wordChar(int i) => i >= 0 && i < text.length && RegExp(r'[A-Za-z0-9]').hasMatch(text[i]);

  var i = 0;
  while (i < text.length) {
    final c = text[i];
    if (c == r'\' && i + 1 < text.length) {
      buf.write(text[i + 1]);
      i += 2;
      continue;
    }
    if (c == '`') {
      final end = text.indexOf('`', i + 1);
      if (end > i) {
        emit();
        out.add(MdSpan(text.substring(i + 1, end), bold: bold, italic: italic, code: true));
        i = end + 1;
        continue;
      }
    }
    if (c == '[') {
      final m = _link.firstMatch(text.substring(i));
      if (m != null) {
        emit();
        for (final s in parseInline(m.group(1)!)) {
          out.add(MdSpan(s.text, bold: bold || s.bold, italic: italic || s.italic, code: s.code, link: m.group(2)));
        }
        i += m.group(0)!.length;
        continue;
      }
    }
    // 여는 표시는 닫는 표시가 뒤에 있고 바로 뒤가 공백이 아닐 때만(`2 * 3`은 글자 그대로).
    bool opens(int len) => i + len < text.length && text[i + len] != ' ' && text.indexOf(c * len, i + len + 1) > 0;
    if ((c == '*' || c == '_') && i + 1 < text.length && text[i + 1] == c && (bold || opens(2))) {
      emit();
      bold = !bold;
      i += 2;
      continue;
    }
    // `_`는 낱말 가운데(snake_case)면 글자 그대로.
    if ((c == '*' || (c == '_' && !(wordChar(i - 1) && wordChar(i + 1)))) && (italic || opens(1))) {
      emit();
      italic = !italic;
      i++;
      continue;
    }
    buf.write(c);
    i++;
  }
  emit();
  return out;
}
