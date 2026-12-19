import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/diag/trace_mask.dart';
import 'package:xterm2/xterm.dart';

/// 글자·이스케이프를 섞은 출력. 터미널이 실제로 받는 것과 비슷한 조각들.
String randomOutput(Random rnd) {
  const words = ['secret', 'TOKEN', 'C:/work/app', 'a.b', '  ', '-123', '한글', '漢字', 'é', '👍', '╭─╮', '❯ ', '[1]'];
  final out = StringBuffer();
  final n = 5 + rnd.nextInt(30);
  for (var i = 0; i < n; i++) {
    switch (rnd.nextInt(10)) {
      case 0:
        out.write('\x1b[${rnd.nextInt(30) + 1};${rnd.nextInt(80) + 1}H');
      case 1:
        out.write('\x1b[${rnd.nextInt(5) + 1}${'ABCD'[rnd.nextInt(4)]}');
      case 2:
        out.write('\x1b[38;2;${rnd.nextInt(256)};${rnd.nextInt(256)};${rnd.nextInt(256)}m');
      case 3:
        out.write(
          ['\x1b[K', '\x1b[2K', '\x1b[0m', '\x1b7', '\x1b8', '\x1b(B', '\x1b[?2026h', '\x1b[?2026l'][rnd.nextInt(8)],
        );
      case 4:
        out.write('\x1b]${[0, 2, 7, 8][rnd.nextInt(4)]};title ${words[rnd.nextInt(words.length)]}\x07');
      case 5:
        out.write('\x1b]52;c;c2VjcmV0\x1b\\');
      case 6:
        out.write(['\r\n', '\r', '\n', '\t', '\x08'][rnd.nextInt(5)]);
      default:
        out.write(words[rnd.nextInt(words.length)]);
    }
  }
  return out.toString();
}

/// 이스케이프 시퀀스(매개변수 포함)를 뺀 글.
String withoutEscapes(String s) => s
    .replaceAll(RegExp(r'\x1b\[[0-?]*[ -/]*[@-~]'), '')
    .replaceAll(RegExp(r'\x1b\][0-9]*;?'), '')
    .replaceAll(RegExp(r'\x1b[78\\]|\x1b\(B'), '');

void main() {
  test('무작위 출력을 무작위 조각으로 나눠도 가린 출력은 커서가 같은 자리로 가고 글자·숫자가 남지 않는다', () {
    final rnd = Random(20261219);
    for (var c = 0; c < 200; c++) {
      final bytes = utf8.encode(randomOutput(rnd));
      final original = Terminal(maxLines: 100)..resize(40, 10);
      final masked = Terminal(maxLines: 100)..resize(40, 10);
      final mask = TraceMask();
      final masks = StringBuffer();
      // 조각마다 바로 그리도록 글을 모았다가 터미널에 쓴다.
      final origText = StringBuffer();
      final maskText = StringBuffer();
      final decodeOrig = const Utf8Decoder(allowMalformed: true)
          .startChunkedConversion(StringConversionSink.fromStringSink(origText));
      final decodeMask = const Utf8Decoder(allowMalformed: true)
          .startChunkedConversion(StringConversionSink.fromStringSink(maskText));
      var i = 0;
      while (i < bytes.length) {
        final end = min(bytes.length, i + 1 + rnd.nextInt(12));
        final chunk = bytes.sublist(i, end);
        i = end;
        decodeOrig.add(chunk);
        final m = mask.output(chunk);
        decodeMask.add(m);
        original.write(origText.toString());
        origText.clear();
        final mt = maskText.toString();
        masked.write(mt);
        masks.write(mt);
        maskText.clear();
        expect(
          (masked.buffer.cursorX, masked.buffer.cursorY),
          (original.buffer.cursorX, original.buffer.cursorY),
          reason: 'case $c: ${jsonEncode(utf8.decode(bytes, allowMalformed: true))}',
        );
      }
      expect(withoutEscapes(masks.toString()), isNot(matches(RegExp('[A-Za-wyz0-9]'))), reason: 'case $c');
    }
  });
}
