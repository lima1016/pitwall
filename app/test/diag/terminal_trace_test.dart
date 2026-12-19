import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/diag/terminal_trace.dart';

List<Map<String, dynamic>> lines(TerminalTrace t) => [
  for (final l in const LineSplitter().convert(t.toJsonl())) jsonDecode(l) as Map<String, dynamic>,
];

void main() {
  late DateTime now;
  TerminalTrace make({int maxBytes = 1 << 20}) {
    now = DateTime(2026, 12, 7);
    return TerminalTrace(header: {'os': 'Windows 10'}, maxBytes: maxBytes, clock: () => now);
  }

  test('첫 줄은 환경, 이어서 칸 시작(화면·커서·크기)과 출력·크기·키를 시간 순서로', () {
    final t = make();
    final p = t.begin(cols: 80, rows: 24, cursorX: 2, cursorY: 5, screen: ['❯ a']);
    now = now.add(const Duration(milliseconds: 15));
    t.output(p, utf8.encode('a\x08\x1b[K'));
    t.size(p, 'sent', 100, 30);
    t.key(p, 'backspace');
    t.text(p, 3);

    final l = lines(t);
    expect(l[0], {'k': 'env', 'os': 'Windows 10'});
    expect(l[1], {
      'ms': 0,
      'p': p,
      'k': 'begin',
      'cols': 80,
      'rows': 24,
      'x': 2,
      'y': 5,
      'screen': ['❯ x'],
    });
    expect(l[2], {'ms': 15, 'p': p, 'k': 'out', 'd': base64Encode(utf8.encode('x\x08\x1b[K'))});
    expect(l[3], {'ms': 15, 'p': p, 'k': 'sent', 'cols': 100, 'rows': 30});
    expect(l[4], {'ms': 15, 'p': p, 'k': 'key', 'name': 'backspace'});
    expect(l[5], {'ms': 15, 'p': p, 'k': 'text', 'n': 3});
  });

  test('상한을 넘으면 오래된 앞부분을 버리고 env·cut 뒤에 남은 부분을 둔다. 바이트 수는 파일과 같다', () {
    final t = make(maxBytes: 2000);
    final p = t.begin(cols: 60, rows: 1, cursorX: 0, cursorY: 0, screen: ['한' * 60]);
    for (var i = 0; i < 100; i++) {
      t.output(p, List.filled(40, 0x61));
    }
    expect(t.cut, isTrue);
    expect(utf8.encode(t.toJsonl()).length, t.bytes);
    expect(t.bytes, lessThanOrEqualTo(2000));
    final l = lines(t);
    expect(l[0]['k'], 'env');
    expect(l[1], {'k': 'cut'});
    expect(l.where((e) => e['k'] == 'out'), isNotEmpty);
  });

  test('칸마다 다른 번호', () {
    final t = make();
    final a = t.begin(cols: 1, rows: 1, cursorX: 0, cursorY: 0, screen: const []);
    final b = t.begin(cols: 1, rows: 1, cursorX: 0, cursorY: 0, screen: const []);
    expect(a, isNot(b));
  });

  test('조각을 넘길 때마다 generation이 바뀌고, 다시 시작한 칸은 같은 번호로 그 조각 맨 앞에 남는다', () {
    final t = make(maxBytes: 2000);
    final p = t.begin(cols: 1, rows: 1, cursorX: 0, cursorY: 0, screen: const []);
    var gen = t.generation;
    var again = 0;
    for (var i = 0; i < 100; i++) {
      // 칸은 기록에 쓰기 전에 generation을 보고 화면부터 다시 남긴다(TerminalPane._trace).
      if (t.generation != gen) {
        gen = t.generation;
        expect(t.begin(pane: p, again: 'segment', cols: 1, rows: 1, cursorX: 0, cursorY: 0, screen: const []), p);
        again++;
      }
      t.output(p, List.filled(40, 0x61));
    }
    expect(again, greaterThan(3));
    final l = lines(t);
    final firstOfPane = l.firstWhere((e) => e['p'] == p);
    expect(firstOfPane['k'], 'begin');
    expect(firstOfPane['again'], 'segment');
  });

  test('한 줄이 조각보다 크면 내용 대신 skip만 남긴다', () {
    final t = make(maxBytes: 2000);
    final p = t.begin(cols: 1, rows: 1, cursorX: 0, cursorY: 0, screen: const []);
    t.output(p, List.filled(1000, 0x61));
    expect(lines(t).last, {'ms': 0, 'p': p, 'k': 'skip'});
    expect(t.cut, isFalse);
  });

  test('출력·화면은 글자를 가려 남긴다. 칸마다 걸친 UTF-8을 따로 잇는다', () {
    final t = make();
    final a = t.begin(cols: 80, rows: 1, cursorX: 0, cursorY: 0, screen: ['secret 한글']);
    final b = t.begin(cols: 80, rows: 1, cursorX: 0, cursorY: 0, screen: const []);
    final han = utf8.encode('한');
    t.output(a, [...utf8.encode('\x1b[31mTOKEN-123 '), han[0]]);
    t.output(b, utf8.encode('z'));
    t.output(a, han.sublist(1));
    final text = t.toJsonl();
    for (final word in ['secret', 'TOKEN', '123', '한글']) {
      expect(text, isNot(contains(word)));
    }
    final outs = [
      for (final l in lines(t))
        if (l['k'] == 'out') (l['p'], utf8.decode(base64Decode(l['d'] as String))),
    ];
    expect(outs, [(a, '\x1b[31mxxxxx-xxx '), (b, 'x'), (a, '가')]);
    expect(lines(t)[1]['screen'], ['xxxxxx 가가']);
  });

  test('포커스가 없던 동안 끊긴 칸은 가리개를 새로 시작하고, 새 조각은 이어서 본다', () {
    String last(TerminalTrace t) => utf8.decode(base64Decode(lines(t).last['d'] as String));
    for (final (again, expected) in [('focus', 'xxx'), ('segment', '')]) {
      final t = make();
      final p = t.begin(cols: 80, rows: 1, cursorX: 0, cursorY: 0, screen: const []);
      t.output(p, utf8.encode('\x1b]52;c;'));
      t.begin(pane: p, again: again, cols: 80, rows: 1, cursorX: 0, cursorY: 0, screen: const []);
      t.output(p, utf8.encode('abc'));
      expect(last(t), expected, reason: again);
    }
  });
}

