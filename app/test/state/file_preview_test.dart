// 파일 시트 미리 보기: 그림 종류·크기, 마크다운.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/state/file_preview.dart';

Uint8List bytes(List<int> b) => Uint8List.fromList(b);

/// 자리를 0으로 채운 [n]바이트에 [at]부터 [b]를 쓴다.
Uint8List padded(int n, Map<int, List<int>> at) {
  final out = Uint8List(n);
  at.forEach((i, b) => out.setRange(i, i + b.length, b));
  return out;
}

void main() {
  test('그림·마크다운 확장자 (대소문자 무시, 점으로 시작하는 이름은 확장자 없음)', () {
    for (final p in ['a.png', 'x/b.JPG', 'c.jpeg', 'd.gif', 'e.webp', 'f.bmp']) {
      expect(isImagePath(p), isTrue, reason: p);
    }
    for (final p in ['a.svg', 'png', '.png', 'x.png/readme', 'a.ico']) {
      expect(isImagePath(p), isFalse, reason: p);
    }
    expect([isMarkdownPath('README.md'), isMarkdownPath('a.MARKDOWN'), isMarkdownPath('a.mdx')], [true, true, false]);
  });

  group('그림 크기', () {
    test('png·gif·bmp', () {
      final png = padded(24, {
        0: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
        16: [0, 0, 0x01, 0x40, 0, 0, 0, 0xF0],
      });
      expect(imageSize(png), (320, 240));
      expect(
        imageSize(
          padded(10, {
            0: 'GIF89a'.codeUnits,
            6: [0x10, 0, 0x08, 0],
          }),
        ),
        (16, 8),
      );
      // bmp 세로가 음수(위에서 아래로)여도 크기는 양수.
      expect(
        imageSize(
          padded(26, {
            0: 'BM'.codeUnits,
            18: [100, 0, 0, 0, 0xCE, 0xFF, 0xFF, 0xFF],
          }),
        ),
        (100, 50),
      );
    });

    test('jpeg: APP0을 건너뛰고 SOF0에서 읽는다', () {
      final jpg = bytes([
        0xFF, 0xD8, //
        0xFF, 0xE0, 0x00, 0x04, 0x00, 0x00, // APP0 (길이 4)
        0xFF, 0xC0, 0x00, 0x11, 0x08, 0x01, 0xE0, 0x02, 0x80, 0x03, // SOF0 480x640
        ...List.filled(12, 0),
      ]);
      expect(imageSize(jpg), (640, 480));
    });

    test('webp: VP8X·VP8L·VP8', () {
      Uint8List webp(String kind, Map<int, List<int>> at) =>
          padded(30, {0: 'RIFF'.codeUnits, 8: 'WEBP'.codeUnits, 12: kind.codeUnits, ...at});
      expect(
        imageSize(
          webp('VP8X', {
            24: [0x3F, 0x01, 0x00, 0xC7, 0x00, 0x00],
          }),
        ),
        (320, 200),
      );
      // VP8L: 14비트 (가로-1), 14비트 (세로-1)
      final v = (99) | (49 << 14);
      expect(
        imageSize(
          webp('VP8L', {
            21: [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF],
          }),
        ),
        (100, 50),
      );
      expect(
        imageSize(
          webp('VP8 ', {
            26: [0x40, 0x01, 0xF0, 0x00],
          }),
        ),
        (320, 240),
      );
    });

    test('모르거나 잘린 것은 null', () {
      expect(imageSize(bytes([1, 2, 3])), isNull);
      expect(imageSize(bytes([0x89, 0x50, 0x4E, 0x47])), isNull);
      expect(imageSize(bytes([0xFF, 0xD8, 0x00])), isNull);
    });
  });

  group('마크다운 블록', () {
    String kind(MdBlock b) => switch (b) {
      MdHeading(:final level, :final text) => 'h$level $text',
      MdParagraph(:final text) => 'p $text',
      MdItem(:final marker, :final text, :final depth) => '${'  ' * depth}$marker $text',
      MdQuote(:final text) => '> $text',
      MdCode(:final text) => 'code[$text]',
      MdRule() => '---',
    };

    test('제목·문단·목록·코드·인용·가로줄', () {
      const src =
          '# 제목 #\n'
          '첫 줄\n'
          '이어지는 줄\n'
          '\n'
          '- 하나\n'
          '  이어짐\n'
          '  * 안쪽\n'
          '2. 번호\n'
          '\n'
          '```dart\n'
          'void main() {}\n'
          '\n'
          '# 코드 안 제목 아님\n'
          '```\n'
          '> 인용\n'
          '> 둘째\n'
          '***\n'
          '###### 작은 제목';
      expect(parseMarkdown(src).map(kind), [
        'h1 제목',
        'p 첫 줄 이어지는 줄',
        '• 하나 이어짐',
        '  • 안쪽',
        '2. 번호',
        'code[void main() {}\n\n# 코드 안 제목 아님]',
        '> 인용 둘째',
        '---',
        'h6 작은 제목',
      ]);
    });

    test('닫히지 않은 코드 블록은 끝까지, CRLF도 같다', () {
      expect(parseMarkdown('a\r\n```\r\nx\r\ny').map(kind), ['p a', 'code[x\ny]']);
      expect(parseMarkdown(''), isEmpty);
    });
  });

  group('마크다운 글자', () {
    test('굵게·기울임·코드·링크·이스케이프', () {
      expect(parseInline('a **b** *c* `d*e` [f](https://x.y) \\*g'), [
        const MdSpan('a '),
        const MdSpan('b', bold: true),
        const MdSpan(' '),
        const MdSpan('c', italic: true),
        const MdSpan(' '),
        const MdSpan('d*e', code: true),
        const MdSpan(' '),
        const MdSpan('f', link: 'https://x.y'),
        const MdSpan(' *g'),
      ]);
    });

    test('짝 없는 표시·snake_case는 글자 그대로', () {
      expect(parseInline('2 * 3 = 6'), [const MdSpan('2 * 3 = 6')]);
      expect(parseInline('my_var_name'), [const MdSpan('my_var_name')]);
      expect(parseInline('**열림만'), [const MdSpan('**열림만')]);
      expect(parseInline('_a_'), [const MdSpan('a', italic: true)]);
    });
  });
}
