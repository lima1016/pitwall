import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/diag/trace_mask.dart';

String mask(String text) => utf8.decode(TraceMask().output(utf8.encode(text)));

/// 같은 가리개에 조각을 차례로 넣은 결과를 이어 붙인다.
String chunks(List<List<int>> parts) {
  final m = TraceMask();
  return utf8.decode([for (final p in parts) ...m.output(p)]);
}

void main() {
  test('ASCII 영문자·숫자는 x, 공백·문장 부호는 그대로', () {
    expect(mask('secret-TOKEN_123 = "a.b"; ok?'), 'xxxxxx-xxxxx_xxx = "x.x"; xx?');
  });

  test('CSI 색·커서 시퀀스와 제어 문자는 그대로', () {
    const seq = '\x1b[38;2;255;0;0m\x1b[2K\x1b[?2026h\x1b[12;40H\r\n\t\x08\x07\x1b[0m';
    expect(mask(seq), seq);
    expect(mask('\x1b[1mhi\x1b[0m'), '\x1b[1mxx\x1b[0m');
  });

  test('짧은 ESC 시퀀스(문자 집합·커서 저장)는 그대로이고 뒤 글자는 가린다', () {
    expect(mask('\x1b(Babc\x1b7\x1b8\x1b=z'), '\x1b(Bxxx\x1b7\x1b8\x1b=x');
  });

  test('한글·한자·이모지는 폭 2면 가, 폭 1이면 ?, 결합 문자는 뺀다', () {
    expect(mask('한글 漢字'), '가가 가가');
    expect(mask('é'), '?');
    expect(mask('e\u0301'), 'x');
    // 그림 문자는 내용이 없고 칸 계산이 까다로워 그대로 둔다.
    expect(mask('👍🏽 👨‍👩‍👧 ❤️'), '👍🏽 👨‍👩‍👧 ❤️');
  });

  test('선·블록·프롬프트 기호는 그대로', () {
    expect(mask('╭─╮│█▌❯ ⎿ ⏺ ✻ ⠋ … ·'), '╭─╮│█▌❯ ⎿ ⏺ ✻ ⠋ … ·');
  });

  test('조각 사이에 걸친 UTF-8 글자를 이어서 본다', () {
    final b = utf8.encode('가a');
    expect(chunks([b.sublist(0, 1), b.sublist(1, 2), b.sublist(2)]), '가x');
  });

  test('조각 사이에 걸친 CSI·OSC를 이어서 본다', () {
    expect(chunks([utf8.encode('\x1b'), utf8.encode('[3'), utf8.encode('1mab')]), '\x1b[31mxx');
    expect(
      chunks([utf8.encode('\x1b]0;my'), utf8.encode(' title\x1b'), utf8.encode('\\done')]),
      '\x1b]0;xxxxxxxx\x1b\\xxxx',
    );
  });

  test('OSC 8 링크 주소와 OSC 0 제목, OSC 7 폴더는 x로 가리고 번호·끝맺음은 둔다', () {
    expect(
      mask('\x1b]8;;https://corp.example/secret\x1b\\link\x1b]8;;\x1b\\'),
      '\x1b]8;;${'x' * 'https://corp.example/secret'.length}\x1b\\xxxx\x1b]8;;\x1b\\',
    );
    expect(mask('\x1b]0;프로젝트\x07a'), '\x1b]0;xxxx\x07x');
    expect(mask('\x1b]7;file://host/C:/work\x07'), '\x1b]7;${'x' * 'file://host/C:/work'.length}\x07');
  });

  test('OSC 52 클립보드는 내용을 뺀다', () {
    expect(mask('\x1b]52;c;c2VjcmV0\x07x'), '\x1b]52;\x07x');
    expect(chunks([utf8.encode('\x1b]52;c;c2Vj'), utf8.encode('cmV0\x1b\\')]), '\x1b]52;\x1b\\');
  });

  test('DCS는 앞머리만, APC는 내용을 모두 가린다', () {
    expect(mask('\x1bP=1s\x1b\\'), '\x1bP=1s\x1b\\');
    expect(mask('\x1bP1\$rdata\x1b\\'), '\x1bP1\$rxxxx\x1b\\');
    expect(mask('\x1b_Gsecret\x1b\\a'), '\x1b_xxxxxxx\x1b\\x');
  });

  test('끝맺지 않은 OSC 뒤 ESC는 새 시퀀스로 본다', () {
    expect(mask('\x1b]0;ab\x1b[1mz'), '\x1b]0;xx\x1b[1mx');
  });

  test('깨진 UTF-8은 ?', () {
    expect(utf8.decode(TraceMask().output([0x61, 0xff, 0x62])), 'x?x');
  });

  test('화면 줄도 같은 규칙', () {
    expect(TraceMask.screen('❯ git push 한글'), '❯ xxx xxxx 가가');
  });

  test('국기 글자는 짝이 같게, 태그 글자는 하나로 바꾸고 끝 태그는 둔다', () {
    expect(mask('🇰🇷'), '\u{1F1FD}\u{1F1FD}');
    expect(mask('🏴\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F}'), '🏴${'\u{E0078}' * 5}\u{E007F}');
  });

  test('글자·숫자를 닮은 기호는 남기지 않는다', () {
    for (final c in ['🄰', '🅐', '🅰', '🄁', '🈚', '❶', '➀', '①', 'ℂ', 'Ⅻ', '²', 'Ａ', '１', '𝐀']) {
      expect(mask(c), matches(RegExp(r'^[?가]$')), reason: c);
    }
  });

  test('8비트 C1 CSI·OSC도 ESC 형태와 같이 본다. C1 OSC 52도 내용을 뺀다', () {
    expect(mask('\u009B31mab'), '\u009B31mxx');
    expect(mask('\u009D0;ti\u0007a'), '\u009D0;xx\u0007x');
    expect(mask('\u009D52;c;c2Vj\u009Cz'), '\u009D52;\u009Cx');
    expect(mask('\u0090=1s\u009C'), '\u0090=1s\u009C');
  });

  test('너무 긴 CSI 매개변수는 숫자를 가리고 시퀀스로 보지 않는다', () {
    expect(mask('\x1b[${'1' * 60}Hab'), '\x1b[${'1' * 48}${'x' * 12}xxx');
    const truecolor = '\x1b[0;1;3;4;38;2;255;255;255;48;2;255;255;255m';
    expect(mask(truecolor), truecolor);
  });
}
