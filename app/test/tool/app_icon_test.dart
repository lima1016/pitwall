// 앱 아이콘 생성 스크립트(tool/app_icon.dart)와 커밋된 windows/runner/resources/app_icon.ico
//.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/app_icon.dart';

/// ICO 항목: (폭, 높이, 이미지 바이트).
List<(int, int, Uint8List)> entries(Uint8List ico) {
  final b = ByteData.sublistView(ico);
  expect(b.getUint16(0, Endian.little), 0);
  expect(b.getUint16(2, Endian.little), 1, reason: '1 = 아이콘');
  final n = b.getUint16(4, Endian.little);
  return [
    for (var i = 0; i < n; i++)
      () {
        final e = 6 + i * 16;
        final w = b.getUint8(e) == 0 ? 256 : b.getUint8(e);
        final h = b.getUint8(e + 1) == 0 ? 256 : b.getUint8(e + 1);
        expect(b.getUint16(e + 4, Endian.little), 1, reason: 'planes');
        expect(b.getUint16(e + 6, Endian.little), 32, reason: 'bit count');
        final len = b.getUint32(e + 8, Endian.little);
        final off = b.getUint32(e + 12, Endian.little);
        return (w, h, Uint8List.sublistView(ico, off, off + len));
      }(),
  ];
}

/// BMP 항목의 (x, y) 픽셀 RGBA (y는 위에서부터).
int bmpPixel(Uint8List img, int size, int x, int y) {
  final b = ByteData.sublistView(img);
  final o = 40 + ((size - 1 - y) * size + x) * 4;
  final bl = b.getUint8(o), g = b.getUint8(o + 1), r = b.getUint8(o + 2), a = b.getUint8(o + 3);
  return (r << 24) | (g << 16) | (bl << 8) | a;
}

int rgba(int rgb, [int a = 0xFF]) => (rgb << 8) | a;

void main() {
  late Uint8List ico;
  setUpAll(() => ico = buildAppIcon());

  test('크기 16/24/32/48/64는 32비트 BMP, 256은 PNG', () {
    final list = entries(ico);
    expect([for (final e in list) e.$1], [16, 24, 32, 48, 64, 256]);
    for (final (w, h, img) in list) {
      expect(w, h);
      final b = ByteData.sublistView(img);
      if (w == 256) {
        expect(img.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
        expect(String.fromCharCodes(img.sublist(12, 16)), 'IHDR');
        expect(b.getUint32(16), 256);
        expect(b.getUint32(20), 256);
        expect(img[25], 6, reason: 'RGBA');
      } else {
        expect(b.getUint32(0, Endian.little), 40, reason: 'BITMAPINFOHEADER');
        expect(b.getInt32(4, Endian.little), w);
        expect(b.getInt32(8, Endian.little), w * 2, reason: 'XOR + AND');
        expect(b.getUint16(14, Endian.little), 32);
        final maskStride = ((w + 31) ~/ 32) * 4;
        expect(img.length, 40 + w * w * 4 + maskStride * w);
      }
    }
  });

  test('PNG 청크 CRC가 맞고 IDAT를 풀면 256줄 × (필터 1 + 256 × 4)', () {
    final png = entries(ico).last.$3;
    final b = ByteData.sublistView(png);
    var o = 8;
    final idat = BytesBuilder();
    final types = <String>[];
    while (o < png.length) {
      final len = b.getUint32(o);
      final type = String.fromCharCodes(png.sublist(o + 4, o + 8));
      types.add(type);
      expect(b.getUint32(o + 8 + len), crc32(png.sublist(o + 4, o + 8 + len)), reason: type);
      if (type == 'IDAT') idat.add(png.sublist(o + 8, o + 8 + len));
      o += 12 + len;
    }
    expect(types, ['IHDR', 'IDAT', 'IEND']);
    final raw = ZLibCodec().decode(idat.toBytes());
    expect(raw.length, 256 * (1 + 256 * 4));
    // 가운데 줄 첫 바이트(필터)는 0, 모서리 픽셀은 투명
    expect(raw[128 * (1 + 1024)], 0);
    expect(raw[1 + 3], 0);
  });

  test('crc32: 알려진 값', () {
    expect(crc32('IEND'.codeUnits), 0xAE426082);
  });

  test('모양: 모서리 투명, 어두운 바탕, 밝은 > 와 체커기, 주황 커서 (BrandMark와 같은 64단위 좌표)', () {
    for (final (size, _, img) in entries(ico).where((e) => e.$1 < 256)) {
      int at(double x64, double y64) => bmpPixel(img, size, (x64 * size / 64).floor(), (y64 * size / 64).floor());
      expect(bmpPixel(img, size, 0, 0) & 0xFF, 0, reason: '$size 모서리');
      expect(at(32, 54), rgba(bgColor), reason: '$size 바탕');
      // 16px에서는 획이 1.5px라 가장자리가 섞인다
      if (size >= 24) {
        expect(at(20, 27), rgba(fgColor), reason: '$size > 위쪽 획');
        expect(at(20, 37), rgba(fgColor), reason: '$size > 아래쪽 획');
      }
      expect(at(37.5, 41.75), rgba(hotColor), reason: '$size 커서');
      expect(at(41.5, 13.5), rgba(fgColor), reason: '$size 체커 칸');
      if (size >= 32) expect(at(46.5, 13.5), rgba(bgColor), reason: '$size 체커 빈 칸');
    }
  });

  test('macOS 아이콘 PNG가 스크립트 결과와 같다', () {
    for (final size in macIconSizes) {
      expect(File(macIconPath(size)).readAsBytesSync(), encodePng(size, renderIcon(size)), reason: '$size');
    }
  });

  test('AND 마스크는 완전히 투명한 픽셀만 표시한다', () {
    final (size, _, img) = entries(ico).firstWhere((e) => e.$1 == 32);
    final maskStart = 40 + size * size * 4;
    final stride = ((size + 31) ~/ 32) * 4;
    bool masked(int x, int y) => (img[maskStart + (size - 1 - y) * stride + x ~/ 8] & (0x80 >> (x % 8))) != 0;
    expect(masked(0, 0), isTrue);
    expect(masked(16, 16), isFalse);
  });

  test('커밋된 app_icon.ico가 스크립트 결과와 같다 (cd app && dart run tool/app_icon.dart)', () {
    expect(File(iconPath).readAsBytesSync(), ico);
  });
}
