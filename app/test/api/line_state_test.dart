// 입력칸에 쓰던 글이 있는지 (M6.2 보내기). 서버 `team/delivery.rs` 테스트와 같은 값.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/line_state.dart';

void main() {
  test('typingAfter cases', () {
    expect(typingAfter(false, 'ab'), isTrue);
    expect(typingAfter(true, '\r'), isFalse);
    expect(typingAfter(true, 'x\r'), isFalse);
    expect(typingAfter(true, '\x03'), isFalse);
    expect(typingAfter(true, '\x1b'), isTrue, reason: 'Esc 한 번은 글을 지우지 않는다');
    expect(typingAfter(false, '\x1b'), isFalse);
    expect(typingAfter(true, '\x1b\x1b'), isFalse);
    for (final k in ['\x1b[Z', '\x1b[C', '\x1bOD', '\x7f']) {
      expect(typingAfter(false, k), isFalse, reason: k);
      expect(typingAfter(true, k), isTrue, reason: k);
    }
    expect(typingAfter(false, '\x1b[A'), isTrue, reason: '지난 글을 불러온다');
    expect(typingAfter(true, ''), isTrue);
    expect(typingAfter(false, ''), isFalse);
    expect(typingAfter(false, '\x1b[200~a\rb\x1b[201~'), isTrue);
  });

  test('terminal reports do not change typing', () {
    const reports = [
      '\x1b[?0u',
      '\x1b[8;30;120t',
      '\x1b[I',
      '\x1b[O',
      '\x1b[12;40R',
      '\x1b[?1;2c',
      '\x1b[>0;276;0c',
      '\x1b[0n',
      '\x1b[?2004;1\$y',
      '\x1b]11;rgb:0000/0000/0000\x07',
      '\x1b]10;rgb:ffff/ffff/ffff\x1b\\',
      '\x1bP1\$r0m\x1b\\',
      '\x1b[<0;10;5M\x1b[<0;10;5m',
      '\x1b[M #!\x1b[I',
    ];
    for (final r in reports) {
      expect(isTerminalReport(r), isTrue, reason: r);
      expect(typingAfter(false, r), isFalse, reason: r);
      expect(typingAfter(true, r), isTrue, reason: r);
    }
    for (final k in ['\x1b[A', '\x1b[3~', '\x1b[Z', '\x1b[97u', '\x1b[13;2u', '\x1bOP', '\x1b[Ia', 'a\x1b[I', '\x1b', '\x1b[', '\x1b]11;rgb']) {
      expect(isTerminalReport(k), isFalse, reason: k);
    }
  });

  test('dialog keys', () {
    expect(isDialogKey('1'), isTrue);
    expect(isDialogKey('\x1b[B'), isTrue);
    expect(isDialogKey('\x1b[200~x'), isFalse);
    expect(isDialogKey('a'), isFalse);
  });
}
