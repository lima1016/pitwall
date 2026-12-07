import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/ui/terminal_faint.dart';
import 'package:xterm2/xterm.dart';

/// 첫 줄 [x]칸의 글자색과 흐림 여부.
({int fg, bool faint}) cell(Terminal t, int x) {
  final data = CellData.empty();
  t.buffer.lines[0].getCellData(x, data);
  return (fg: data.foreground, faint: data.flags & CellFlags.faint != 0);
}

const _dim = 8 | CellColor.named; // brightBlack

void main() {
  group('FaintTerminal', () {
    late FaintTerminal t;
    setUp(() => t = FaintTerminal(maxLines: 10)..resize(40, 3));

    test('기본 글자색의 흐린 글자(Claude Code 추천 문구)는 테마의 brightBlack으로 그린다', () {
      t.write('\x1b[2mTry\x1b[22mX');
      expect(cell(t, 0), (fg: _dim, faint: false));
      expect(cell(t, 3), (fg: 0, faint: false)); // 흐림이 끝나면 기본 글자색
    });

    test('SGR 0으로 끝나도 기본 글자색으로 돌아온다', () {
      t.write('\x1b[2ma\x1b[mb');
      expect(cell(t, 0).fg, _dim);
      expect(cell(t, 1), (fg: 0, faint: false));
    });

    test('색이 정해진 흐린 글자는 그대로 흐림 표시를 둔다', () {
      t.write('\x1b[31m\x1b[2ma');
      expect(cell(t, 0), (fg: 1 | CellColor.named, faint: true));
    });

    test('흐린 동안 색을 정하면 그 색을 쓰고, 기본 글자색으로 되돌리면 다시 흐린 색', () {
      t.write('\x1b[2m\x1b[32ma\x1b[39mb');
      expect(cell(t, 0).fg, 2 | CellColor.named);
      expect(cell(t, 1), (fg: _dim, faint: false));
    });
  });
}
