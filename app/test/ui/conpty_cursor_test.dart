import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/ui/conpty_cursor.dart';
import 'package:xterm2/xterm.dart';

void main() {
  test('Windows 10 ConPTY의 커서 숨기기 ESC[25l을 ESC[?25l로 바꾼다', () {
    final f = ConptyCursorFix();
    expect(f.apply('\x1b[25l\x1b[64;96H\x1b[K\x1b[?25h'), '\x1b[?25l\x1b[64;96H\x1b[K\x1b[?25h');
    expect(f.apply('a\x1b[25lb\x1b[25lc'), 'a\x1b[?25lb\x1b[?25lc');
  });

  test('다른 출력은 그대로 둔다', () {
    final f = ConptyCursorFix();
    for (final s in ['hello', '\x1b[?25l', '\x1b[250l', '\x1b[2J', '\x1b[25h', '한글 \x1b[1;25H']) {
      expect(f.apply(s), s);
    }
  });

  test('조각 경계에 걸친 ESC[25l도 바꾼다: 끝의 앞부분은 다음 조각까지 잡아 둔다', () {
    for (var cut = 1; cut < 5; cut++) {
      final f = ConptyCursorFix();
      const seq = '\x1b[25l';
      final a = f.apply('x${seq.substring(0, cut)}');
      final b = f.apply('${seq.substring(cut)}y');
      expect(a + b, 'x\x1b[?25ly', reason: 'cut $cut');
    }
    // 잡아 둔 앞부분이 다른 시퀀스로 이어지면 그대로 내보낸다.
    final f = ConptyCursorFix();
    expect(f.apply('x\x1b[2') + f.apply('J'), 'x\x1b[2J');
  });

  test('터미널이 고친 시퀀스로 커서를 숨겼다가 ESC[?25h로 다시 보인다', () {
    final f = ConptyCursorFix();
    final raw = Terminal()..write('[25l');
    expect(raw.cursorVisibleMode, isTrue, reason: '고치지 않으면 숨지 않는다');
    final t = Terminal()..write(f.apply('[25l[3;4H'));
    expect(t.cursorVisibleMode, isFalse);
    t.write(f.apply('[?25h'));
    expect(t.cursorVisibleMode, isTrue);
  });
}
