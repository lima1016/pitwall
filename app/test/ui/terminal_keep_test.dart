// 숨은 탭 보관(TerminalKeep): 스크롤백이 길면 붙여 두는 수를 줄이고, 숨은 시간은 칸이 사라져도 이어서 잰다.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/pty.dart';
import 'package:pitwall_app/ui/terminal_faint.dart';
import 'package:pitwall_app/ui/terminal_keep.dart';

KeptTerminal _kept(FaintTerminal t, List<String> unsubscribed, String tag) => KeptTerminal(
  terminal: t,
  decoder: const Utf8Decoder().startChunkedConversion(StringConversionSink.fromStringSink(StringBuffer())),
  relay: TerminalRelay(null),
  unsubscribe: () => unsubscribed.add(tag),
);

void main() {
  test('기본 스크롤백(5천 줄)에서는 성능 모드 수 그대로, 길면 줄 수 × 탭 수가 비슷하게 줄인다(최소 1)', () {
    final keep = TerminalKeep.of(PtyHub());
    var changed = 0;
    keep.capacityChanged.addListener(() => changed++);
    expect(keep.capacity, 4);
    keep.scrollback = 10000;
    expect(keep.capacity, 2);
    keep.scrollback = 25000;
    expect(keep.capacity, 1);
    keep.scrollback = 50000;
    expect(keep.capacity, 1);
    keep.capacity = 8;
    keep.scrollback = 10000;
    expect(keep.capacity, 4);
    keep.scrollback = 5000;
    expect(keep.capacity, 8);
    keep.capacity = 1;
    keep.scrollback = 50000;
    expect(keep.capacity, 1);
    expect(changed, greaterThan(0));
  });

  test('스크롤백을 바꾸면 남겨 둔 터미널에 그 자리에서 맞추고, 넘치는 것은 뗀다', () {
    final keep = TerminalKeep.of(PtyHub());
    final gone = <String>[];
    final a = FaintTerminal(maxLines: 5000), b = FaintTerminal(maxLines: 5000);
    a.write('x\r\n' * 6000);
    expect(keep.keep('a', _kept(a, gone, 'a')), isTrue);
    expect(keep.keep('b', _kept(b, gone, 'b')), isTrue);
    keep.scrollback = 25000;
    expect(gone, ['a'], reason: '25k 줄이면 하나만 남긴다(오래된 것부터 뗀다)');
    expect(keep.keptTags, ['b']);
    expect(b.scrollback, 25000);
    expect(b.buffer.lines.maxLength, 25000);
  });

  testWidgets('숨은 시간은 처음 숨긴 때부터 재고, 시계를 돌리는 화면이 없으면 멈춘다', (tester) async {
    TerminalKeep.now = () => tester.binding.clock.now();
    addTearDown(() => TerminalKeep.now = DateTime.now);
    final keep = TerminalKeep.of(PtyHub());
    final gone = <String>[];
    final stop = keep.attach();
    keep.hidden('a'); // 칸 뒤에 숨었다.
    await tester.pump(const Duration(minutes: 10));
    expect(keep.keep('a', _kept(FaintTerminal(), gone, 'a')), isTrue, reason: '칸이 사라져 남긴다');
    await tester.pump(const Duration(minutes: 4));
    expect(keep.keptTags, ['a']);
    await tester.pump(const Duration(minutes: 1));
    expect(keep.keptTags, isEmpty, reason: '처음 숨긴 때부터 15분');
    expect(gone, ['a']);
    expect(keep.isExpired('a'), isTrue);

    // 보이면 지난 시간을 지운다.
    keep.shown('a');
    expect(keep.isExpired('a'), isFalse);

    keep.hidden('b');
    stop();
    await tester.pump(const Duration(minutes: 20));
    expect(keep.isExpired('b'), isFalse, reason: '화면이 없으면 시계가 멈춘다');
    final again = keep.attach();
    await tester.pump(const Duration(milliseconds: 1));
    expect(keep.isExpired('b'), isTrue, reason: '다시 돌리면 지난 시간을 본다');
    again();
  });
}
