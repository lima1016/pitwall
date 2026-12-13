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
      'screen': ['❯ a'],
    });
    expect(l[2], {'ms': 15, 'p': p, 'k': 'out', 'd': base64Encode(utf8.encode('a\x08\x1b[K'))});
    expect(l[3], {'ms': 15, 'p': p, 'k': 'sent', 'cols': 100, 'rows': 30});
    expect(l[4], {'ms': 15, 'p': p, 'k': 'key', 'name': 'backspace'});
    expect(l[5], {'ms': 15, 'p': p, 'k': 'text', 'n': 3});
  });

  test('한글 화면과 마지막 표시까지 UTF-8 바이트 상한을 지킨다', () {
    final t = make(maxBytes: 300);
    for (var i = 0; i < 4; i++) {
      t.begin(cols: 60, rows: 1, cursorX: 0, cursorY: 0, screen: ['한' * 60]);
    }
    expect(t.full, isTrue);
    expect(utf8.encode(t.toJsonl()).length, t.bytes);
    expect(t.bytes, lessThanOrEqualTo(300));
    expect(lines(t).last['k'], 'full');
  });

  test('칸마다 다른 번호', () {
    final t = make();
    final a = t.begin(cols: 1, rows: 1, cursorX: 0, cursorY: 0, screen: const []);
    final b = t.begin(cols: 1, rows: 1, cursorX: 0, cursorY: 0, screen: const []);
    expect(a, isNot(b));
  });

  test('상한을 넘으면 그 뒤는 남기지 않고 full 한 줄로 끝낸다', () {
    final t = make(maxBytes: 300);
    final p = t.begin(cols: 1, rows: 1, cursorX: 0, cursorY: 0, screen: const []);
    for (var i = 0; i < 20; i++) {
      t.output(p, List.filled(40, 0x61));
    }
    expect(t.full, isTrue);
    final l = lines(t);
    expect(l.last['k'], 'full');
    expect(l.where((e) => e['k'] == 'full'), hasLength(1));
    expect(t.toJsonl().length, lessThan(300 + 100));
  });
}
