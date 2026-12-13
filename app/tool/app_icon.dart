// 앱 아이콘 만들기. 패키지 없이 dart:io만 쓴다.
//
//   cd app && dart run tool/app_icon.dart
//
// windows/runner/resources/app_icon.ico와 macOS AppIcon.appiconset의 PNG를 다시 쓴다.
// Windows는 창·작업 표시줄·트레이 아이콘이 모두 이 리소스(IDI_APP_ICON)다.
// 64단위 좌표로 서킷 모양 P와 터미널 화살표, 커서를 그린다.
// ICO는 16/24/32/48/64를 32비트 BMP(DIB + AND 마스크), 256을 PNG로 담는다.
// test/tool/app_icon_test.dart가 커밋된 파일들이 이 스크립트 결과와 같은지 확인한다.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

const iconSizes = [16, 24, 32, 48, 64, 256];

/// macOS AppIcon.appiconset에 있는 크기 (Contents.json).
const macIconSizes = [16, 32, 64, 128, 256, 512, 1024];

const fgColor = 0xFFFFFF;
const hotColor = 0xFF7900;

const iconPath = 'windows/runner/resources/app_icon.ico';

String macIconPath(int size) => 'macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_$size.png';

void main() {
  final bytes = buildAppIcon();
  File(iconPath).writeAsBytesSync(bytes);
  stdout.writeln('$iconPath: ${bytes.length} bytes, sizes $iconSizes');
  for (final size in macIconSizes) {
    File(macIconPath(size)).writeAsBytesSync(encodePng(size, renderIcon(size)));
  }
  stdout.writeln('macOS: sizes $macIconSizes');
}

/// 수평선과 반지름 r인 원이 만나는 지점까지의 거리.
double _arc(double r, double dy) => math.sqrt(math.max(0, r * r - dy * dy));

/// 가로로 한 줄씩 도형을 채운다. 작은 아이콘은 수평 획을 픽셀 경계에 맞춘다.
Uint8List renderIcon(int size) {
  const ss = 8;
  final scale = size / 64;
  final out = Uint8List(size * size * 4);
  final row = Float64List(size * 4);
  double snap(double v) => size <= 32 ? (v * scale).round() / scale : v;

  void span(double left, double right, int rgb) {
    final a = left * scale, b = right * scale;
    for (var x = a.floor(); x < b.ceil(); x++) {
      final weight = math.min(x + 1.0, b) - math.max(x.toDouble(), a);
      final i = x * 4;
      row[i] += weight * (rgb >> 16);
      row[i + 1] += weight * ((rgb >> 8) & 255);
      row[i + 2] += weight * (rgb & 255);
      row[i + 3] += weight;
    }
  }

  for (var py = 0; py < size; py++) {
    row.fillRange(0, row.length, 0);
    for (var j = 0; j < ss; j++) {
      final y = (py + (j + 0.5) / ss) / scale;
      final edge = 16 - _arc(16, math.max(0, (y - 32).abs() - 16));
      final light = (1 - y / 48).clamp(0.0, 1.0);
      final glow = light * light;
      final bg = 0x060C13 + ((glow * 14).round() << 16) + ((glow * 28).round() << 8) + (glow * 42).round();
      var start = edge;
      // 각 줄에서 왼쪽부터 겹치지 않게 바탕과 로고를 번갈아 채운다.
      void ink(double a, double b, int color) {
        assert(start <= a && a <= b);
        span(start, a, bg);
        span(a, b, color);
        start = b;
      }

      final top = snap(11), bottom = snap(41);
      final innerTop = snap(16.5), innerBottom = snap(35.5);
      final center = (top + bottom) / 2;
      final outer = 42 + _arc(center - top, y - center);
      final inner = 42 + _arc((innerBottom - innerTop) / 2, y - (innerTop + innerBottom) / 2);

      // 왼쪽 차선은 코너에서 직선으로 이어진다.
      if (y >= 29.2 && y < snap(53.5)) {
        final x = y < 39 ? 27.864 - _arc(15.2, 44.4 - y) : 8 + (53.5 - y) * 0.39;
        final end = math.min(26 - (y - 29.2) * 0.46, x + 5.3);
        if (end > x) ink(x, end, fgColor);
      }
      if (y >= top && y < innerTop) {
        ink(22 - (y - top) * 0.45, outer, fgColor);
      } else if (y >= innerTop && y < innerBottom) {
        final tip = 48 - (y - 26).abs() * 0.9;
        if (y >= snap(19) && y < snap(23.5)) {
          ink(13 - (y - snap(19)) * 0.45, tip, hotColor);
        } else if (y >= snap(23.5) && y < snap(28.5)) {
          ink(tip - 6, tip, hotColor);
        } else if (y >= snap(28.5) && y < snap(33)) {
          ink(28 - (y - snap(28.5)) * 0.45, tip, hotColor);
        }
        ink(inner, outer, fgColor);
      } else if (y >= innerBottom && y < snap(53.5)) {
        final x = y < 44 ? 31.902 - _arc(13, 48.5 - y) : 16 + (53.5 - y) * 0.39;
        final end = y < 46 ? 31.5 - _arc(7.5, 48.5 - y) : x + 5.5;
        ink(x, y < bottom ? outer : end, fgColor);
        if (y >= snap(47.5)) {
          final shift = (53.5 - y) * 0.5;
          ink(26 + shift, 51 + shift, hotColor);
        }
      }
      span(start, 64 - edge, bg);
    }
    for (var i = 0; i < row.length; i += 4) {
      final alpha = row[i + 3];
      if (alpha == 0) continue;
      final offset = py * size * 4 + i;
      for (var c = 0; c < 3; c++) {
        out[offset + c] = (row[i + c] / alpha).round();
      }
      out[offset + 3] = (255 * alpha / ss).round();
    }
  }
  return out;
}

/// ICO 파일 전체: 헤더(6) + 항목(16 × n) + 이미지들.
Uint8List buildAppIcon() {
  final images = [
    for (final size in iconSizes)
      size >= 256 ? encodePng(size, renderIcon(size)) : encodeIconBmp(size, renderIcon(size)),
  ];
  final out = BytesBuilder();
  final head = ByteData(6)
    ..setUint16(0, 0, Endian.little)
    ..setUint16(2, 1, Endian.little) // 1 = 아이콘
    ..setUint16(4, iconSizes.length, Endian.little);
  out.add(head.buffer.asUint8List());
  var offset = 6 + 16 * iconSizes.length;
  for (var i = 0; i < iconSizes.length; i++) {
    final size = iconSizes[i];
    final e = ByteData(16)
      ..setUint8(0, size >= 256 ? 0 : size) // 0 = 256
      ..setUint8(1, size >= 256 ? 0 : size)
      ..setUint8(2, 0) // 팔레트 없음
      ..setUint8(3, 0)
      ..setUint16(4, 1, Endian.little) // planes
      ..setUint16(6, 32, Endian.little) // bit count
      ..setUint32(8, images[i].length, Endian.little)
      ..setUint32(12, offset, Endian.little);
    out.add(e.buffer.asUint8List());
    offset += images[i].length;
  }
  for (final img in images) {
    out.add(img);
  }
  return out.toBytes();
}

/// ICO 안의 BMP: BITMAPINFOHEADER(높이는 XOR+AND 두 장이라 2배) + 아래에서 위로 BGRA + 1비트 AND 마스크.
Uint8List encodeIconBmp(int size, Uint8List rgba) {
  final maskStride = ((size + 31) ~/ 32) * 4;
  final pixelBytes = size * size * 4;
  final maskBytes = maskStride * size;
  final b = ByteData(40 + pixelBytes + maskBytes)
    ..setUint32(0, 40, Endian.little)
    ..setInt32(4, size, Endian.little)
    ..setInt32(8, size * 2, Endian.little)
    ..setUint16(12, 1, Endian.little)
    ..setUint16(14, 32, Endian.little)
    ..setUint32(16, 0, Endian.little) // BI_RGB
    ..setUint32(20, pixelBytes + maskBytes, Endian.little);
  var o = 40;
  for (var y = size - 1; y >= 0; y--) {
    for (var x = 0; x < size; x++) {
      final i = (y * size + x) * 4;
      b
        ..setUint8(o++, rgba[i + 2])
        ..setUint8(o++, rgba[i + 1])
        ..setUint8(o++, rgba[i])
        ..setUint8(o++, rgba[i + 3]);
    }
  }
  // AND 마스크: 완전히 투명한 픽셀만 1.
  for (var y = size - 1; y >= 0; y--) {
    for (var x = 0; x < size; x++) {
      if (rgba[(y * size + x) * 4 + 3] == 0) {
        final at = o + x ~/ 8;
        b.setUint8(at, b.getUint8(at) | (0x80 >> (x % 8)));
      }
    }
    o += maskStride;
  }
  return b.buffer.asUint8List();
}

/// RGBA 8비트 PNG. 줄마다 필터 0(없음), 압축은 dart:io ZLibCodec(zlib 형식).
Uint8List encodePng(int size, Uint8List rgba) {
  final raw = BytesBuilder();
  for (var y = 0; y < size; y++) {
    raw.addByte(0);
    raw.add(Uint8List.sublistView(rgba, y * size * 4, (y + 1) * size * 4));
  }
  final ihdr = ByteData(13)
    ..setUint32(0, size)
    ..setUint32(4, size)
    ..setUint8(8, 8) // 비트 깊이
    ..setUint8(9, 6) // RGBA
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);
  final out = BytesBuilder()
    ..add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add(_chunk('IHDR', ihdr.buffer.asUint8List()))
    ..add(_chunk('IDAT', ZLibCodec(level: 9).encode(raw.toBytes())))
    ..add(_chunk('IEND', const []));
  return out.toBytes();
}

Uint8List _chunk(String type, List<int> data) {
  final typeBytes = type.codeUnits;
  final b = ByteData(12 + data.length)..setUint32(0, data.length);
  final bytes = b.buffer.asUint8List();
  bytes.setRange(4, 8, typeBytes);
  bytes.setRange(8, 8 + data.length, data);
  b.setUint32(8 + data.length, crc32([...typeBytes, ...data]));
  return bytes;
}

final _crcTable = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

/// PNG 청크 CRC (ISO 3309).
int crc32(List<int> bytes) {
  var c = 0xFFFFFFFF;
  for (final b in bytes) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}
