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
  testWidgets('크기 변경을 먼저 적용해도 끌기 중 마지막 크기만 뒤이어 반영한다', (tester) async {
    final terminal = FaintTerminal();
    terminal.resize(80, 30);
    terminal.resize(90, 30);
    terminal.flushResize();
    expect(terminal.viewWidth, 90);
    terminal.resize(95, 30);
    terminal.resize(100, 30);
    expect(terminal.viewWidth, 90);
    await tester.pump(FaintTerminal.resizeSettle);
    expect(terminal.viewWidth, 100);
    terminal.resize(110, 30);
    terminal.resize(120, 30);
    terminal.cancelResize();
    await tester.pump(FaintTerminal.resizeSettle);
    expect(terminal.viewWidth, 110);
  });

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

  // DataGrip 표처럼 탭·줄바꿈이 든 글자를 묶음 표시 없이 보내면 claude가 Tab·Enter로 받아
  // 탭이 사라지고 줄마다 제출된다(사용자 보고 2026-12-12).
  group('붙여넣기는 늘 묶음(bracketed paste)으로 보낸다', () {
    const table = 'value1\t123\t321\r\nvalue2\t567\t576';
    late FaintTerminal t;
    late List<String> sent;
    setUp(() {
      sent = [];
      t = FaintTerminal(maxLines: 10)..resize(40, 3);
      t.onOutput = sent.add;
    });

    test('claude가 켰다는 신호를 놓쳤어도 묶는다', () {
      t.paste(table);
      expect(sent, ['\x1b[200~$table\x1b[201~']);
      expect(t.bracketedPasteMode, isFalse, reason: '기억한 모드는 그대로 둔다');
    });

    test('신호를 받았으면 한 번만 묶는다', () {
      t.write('\x1b[?2004h');
      t.paste(table);
      expect(sent, ['\x1b[200~$table\x1b[201~']);
      expect(t.bracketedPasteMode, isTrue);
    });

    test('글자 안의 묶음 끝 표시로 빠져나가지 못한다', () {
      t.paste('a\x1b[201~\rb');
      expect('\x1b[201~'.allMatches(sent.single).length, 1);
    });
  });

  // 회사 PC(Windows 10 19045) 기록의 실제 바이트. ConPTY는 SI(0x0F)를 한 칸 차지한 글자로 보고 Backspace로 돌아온다.
  group('Windows ConPTY의 SI', () {
    String row(Terminal t) => t.buffer.lines[0].toString().trimRight();

    test('SI 뒤 Backspace로 쓴 첫 글자가 앞 공백을 덮지 않는다', () {
      final t = FaintTerminal(maxLines: 10, windowsPtyMode: true)..resize(40, 3);
      t.write('❯ [?2004h');
      t.write('[25le[K');
      expect(row(t), '❯ e');
    });

    test('질문 입력칸: 지웠다 다시 그린 안내 글자 앞에 남는 글자가 없다', () {
      final t = FaintTerminal(maxLines: 10, windowsPtyMode: true)..resize(40, 3);
      t.write('❯ 5. Type something.[1;6H');
      t.write('[?2004h');
      t.write('s[K');
      t.write('b');
      t.write('[1C'); // 공백
      expect(row(t), '❯ 5. sb');
      t.write('');
      t.write('[K');
      t.write('[25lType something.[1;6H[?25h');
      expect(row(t), '❯ 5. Type something.');
    });

    test('첫 글자가 공백이어도 다음 글자 자리가 맞다', () {
      final t = FaintTerminal(maxLines: 10, windowsPtyMode: true)..resize(40, 3);
      t.write('❯ [?2004h');
      t.write('[1C');
      t.write('문');
      expect(row(t), '❯  문');
    });

    // 새 ConPTY(2026-12-19 기록): Claude Code가 보낸 글자 집합 되돌리기(ESC ( B, SI)가 그대로 온다. 칸을 차지하지 않는다.
    test('ESC ( B 뒤의 SI는 커서를 옮기지 않는다', () {
      final t = FaintTerminal(maxLines: 10, windowsPtyMode: true)..resize(40, 3);
      t.write('\u276f\u00a0\r\x1b[2C');
      t.write('\x1b(B\x0f\x1b[?2004h\x1b(B\x0f\x1b[?2004h');
      expect(t.buffer.cursorX, 2);
      t.write('a');
      expect(row(t), '\u276f\u00a0a');
    });

    test('ESC ( B와 SI가 조각 경계에 걸쳐도 커서를 옮기지 않는다', () {
      final t = FaintTerminal(maxLines: 10, windowsPtyMode: true)..resize(40, 3);
      t.write('ab\x1b(');
      t.write('B\x0fc');
      expect(row(t), 'abc');
    });

    test('ESC ( B 뒤 다른 출력이 지난 뒤 홀로 온 SI는 그대로 한 칸 옮긴다', () {
      final t = FaintTerminal(maxLines: 10, windowsPtyMode: true)..resize(40, 3);
      t.write('\x1b(B\x0f\r\x1b[K\u276f ');
      t.write('\x1b[?2004h\x0f');
      t.write('\x1b[25l\x08e\x1b[K');
      expect(row(t), '\u276f e');
    });

    test('Windows가 아니면 SI는 커서를 옮기지 않는다', () {
      final t = FaintTerminal(maxLines: 10)..resize(40, 3);
      t.write('abc');
      expect(row(t), 'abc');
    });
  });
}
