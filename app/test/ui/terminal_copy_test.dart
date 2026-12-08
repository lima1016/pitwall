// 터미널 복사 정리: 공통 앞 공백 빼기, 넘어간 줄 잇기(사이 공백 한 칸), 줄 끝 공백 지우기.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/ui/terminal_copy.dart';
import 'package:xterm2/xterm.dart';

CopyRow r(String text, {bool wrapped = false, bool fromLineStart = true}) =>
    CopyRow(text, wrapped: wrapped, fromLineStart: fromLineStart);

void main() {
  test('Claude Code 답변의 공통 앞 2칸을 뺀다', () {
    final out = cleanTerminalCopy([r('  한글'), r('  1. 오늘 아침'), r(''), r('  English')]);
    expect(out, '한글\n1. 오늘 아침\n\nEnglish');
  });

  test('공통보다 깊은 들여쓰기는 남긴다', () {
    expect(cleanTerminalCopy([r('  - a'), r('    - b'), r('  - c')]), '- a\n  - b\n- c');
  });

  test('넘어간 줄은 이어 붙이고, 사이 공백은 한 칸', () {
    final out = cleanTerminalCopy([
      r('  On an evening after the rain had stopped, I opened the window wide for a        '),
      r('  while.', wrapped: true),
      r('  The smell'),
    ]);
    expect(out, 'On an evening after the rain had stopped, I opened the window wide for a while.\nThe smell');
  });

  test('낱말 중간에서 넘어간 줄은 공백 없이 붙인다', () {
    expect(cleanTerminalCopy([r('  hello wor'), r('ld again', wrapped: true)]), 'hello world again');
  });

  test('줄 가운데서 고르기 시작해도 나머지 줄의 공통 들여쓰기는 뺀다', () {
    final out = cleanTerminalCopy([r('1. 오늘', fromLineStart: false), r('  2. 카페'), r('  3. 요즘')]);
    expect(out, '1. 오늘\n2. 카페\n3. 요즘');
  });

  test('줄 끝 공백과 끝의 빈 줄은 지운다', () {
    expect(cleanTerminalCopy([r('  a   '), r('  b  '), r('   '), r('')]), 'a\nb');
  });

  group('실제 터미널 버퍼', () {
    Terminal term(String text) {
      final t = Terminal();
      t.resize(20, 6);
      t.write(text);
      return t;
    }

    String? copyAll(Terminal t, int rows) =>
        terminalSelectionText(t.buffer, BufferRangeLine(const CellOffset(0, 0), CellOffset(20, rows - 1)));

    test('화면 폭에서 넘어간 문장을 한 줄로', () {
      // 20칸: "  hello world this i" | "s long text"
      expect(copyAll(term('  hello world this is long text'), 2), 'hello world this is long text');
    });

    test('빈칸으로 채운 뒤 넘어가고 다음 줄도 들여쓴 경우', () {
      // Claude Code가 줄 끝까지 빈칸을 채우고 다음 칸을 다시 2칸 들여쓰는 모양
      expect(
        copyAll(
          term(
            '  hello world       '
            '  again\r\n  next',
          ),
          3,
        ),
        'hello world again\nnext',
      );
    });

    test('블록(사각형) 선택은 건드리지 않는다', () {
      final t = term('  ab');
      expect(terminalSelectionText(t.buffer, BufferRangeBlock(const CellOffset(0, 0), const CellOffset(4, 0))), isNull);
    });
  });
}
