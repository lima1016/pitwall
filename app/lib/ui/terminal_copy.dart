// 터미널에서 복사한 글자 정리. Claude Code는 답변 줄마다 앞에 2칸을 넣고, 화면 폭에서 넘어간 줄은
// 윗줄 끝 빈칸·다음 줄 들여쓰기가 그대로 따라와 사이가 벌어진다. 붙여 넣은 뒤 손으로 고치지 않게:
// 넘어간 줄은 이어 붙이고(사이 공백은 한 칸, 낱말 중간이면 그대로), 고른 줄들의 공통 앞 공백을 빼고,
// 줄 끝 공백과 끝의 빈 줄을 지운다. 블록(사각형) 선택은 화면 모양 그대로 둔다.

import 'package:xterm2/xterm.dart';

/// 고른 범위의 화면 한 줄. [wrapped]는 윗줄이 화면 폭에서 넘어와 이어지는 줄,
/// [fromLineStart]는 줄 맨 앞부터 고른 것(줄 가운데부터 고른 첫 줄은 들여쓰기 계산에서 뺀다).
class CopyRow {
  const CopyRow(this.text, {this.wrapped = false, this.fromLineStart = true});
  final String text;
  final bool wrapped;
  final bool fromLineStart;
}

/// 블록 선택이면 null(xterm 기본 복사를 쓴다).
String? terminalSelectionText(Buffer buffer, BufferRange range) {
  if (range is BufferRangeBlock) return null;
  final norm = range.normalized;
  final rows = <CopyRow>[];
  for (final seg in norm.toSegments()) {
    if (seg.line < 0 || seg.line >= buffer.height) continue;
    final line = buffer.lines[seg.line];
    rows.add(
      CopyRow(
        line.getText(seg.start, seg.end),
        wrapped: rows.isNotEmpty && line.isWrapped,
        fromLineStart: (seg.start ?? 0) == 0,
      ),
    );
  }
  return cleanTerminalCopy(rows);
}

String cleanTerminalCopy(List<CopyRow> rows) {
  // 1) 넘어간 줄 잇기
  final lines = <({String text, bool fromLineStart})>[];
  for (final row in rows) {
    if (row.wrapped && lines.isNotEmpty) {
      final prev = lines.removeLast();
      final head = prev.text.trimRight();
      final tail = row.text.trimLeft();
      final gap = head.length != prev.text.length || tail.length != row.text.length;
      final joined = head.isEmpty || tail.isEmpty || !gap ? '$head$tail' : '$head $tail';
      lines.add((text: joined, fromLineStart: prev.fromLineStart));
    } else {
      lines.add((text: row.text, fromLineStart: row.fromLineStart));
    }
  }
  // 2) 줄 끝 공백
  final trimmed = [for (final l in lines) (text: l.text.trimRight(), fromLineStart: l.fromLineStart)];
  // 3) 공통 앞 공백(빈 줄과 줄 가운데부터 고른 줄은 계산에서 뺀다)
  int? indent;
  for (final l in trimmed) {
    if (l.text.isEmpty || !l.fromLineStart) continue;
    final n = _leadingSpaces(l.text);
    if (indent == null || n < indent) indent = n;
  }
  final cut = indent ?? 0;
  final out = [for (final l in trimmed) l.text.substring(_leadingSpaces(l.text) < cut ? _leadingSpaces(l.text) : cut)];
  // 4) 끝의 빈 줄
  while (out.isNotEmpty && out.last.isEmpty) {
    out.removeLast();
  }
  return out.join('\n');
}

int _leadingSpaces(String s) {
  var i = 0;
  while (i < s.length && s.codeUnitAt(i) == 0x20) {
    i++;
  }
  return i;
}
