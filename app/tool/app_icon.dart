// 앱 아이콘 만들기. 패키지 없이 dart:io만 쓴다.
//
//   cd app && dart run tool/app_icon.dart
//
// windows/runner/resources/app_icon.ico와 macOS AppIcon.appiconset의 PNG를 다시 쓴다.
// Windows는 창·작업 표시줄·트레이 아이콘이 모두 이 리소스(IDI_APP_ICON)다.
// 모양은 상단 바 로고(`BrandMark`, title_bar.dart)와 같은 64단위 좌표: 어두운 둥근 사각형(반경 14) 안에
// 터미널 프롬프트 `>`와 주황 커서, 오른쪽 위 체커기.
// ICO는 16/24/32/48/64를 32비트 BMP(DIB + AND 마스크), 256을 PNG로 담는다. 48 미만은 사각형을 픽셀 격자에 맞춘다.
// test/tool/app_icon_test.dart가 커밋된 파일들이 이 스크립트 결과와 같은지 확인한다.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

const iconSizes = [16, 24, 32, 48, 64, 256];

/// macOS AppIcon.appiconset에 있는 크기 (Contents.json).
const macIconSizes = [16, 32, 64, 128, 256, 512, 1024];

/// 바탕 #16181B, `>`·체커기 #F0F1F2, 커서 #FB923C (목업 `--hot`).
const bgColor = 0x16181B;
const fgColor = 0xF0F1F2;
const hotColor = 0xFB923C;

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

/// 도형 하나: 둥근 사각형, 또는 두께 [w]의 끝이 둥근 선분.
abstract class _Shape {
  const _Shape(this.rgb);
  final int rgb;
  bool inside(double px, double py);
}

class _RRect extends _Shape {
  const _RRect(this.x, this.y, this.w, this.h, this.r, int rgb) : super(rgb);
  final double x, y, w, h, r;

  @override
  bool inside(double px, double py) {
    if (px < x || py < y || px > x + w || py > y + h) return false;
    final rr = r.clamp(0.0, w < h ? w / 2 : h / 2);
    final cx = px < x + rr ? x + rr : (px > x + w - rr ? x + w - rr : px);
    final cy = py < y + rr ? y + rr : (py > y + h - rr ? y + h - rr : py);
    final dx = px - cx, dy = py - cy;
    return dx * dx + dy * dy <= rr * rr;
  }
}

class _Stroke extends _Shape {
  const _Stroke(this.ax, this.ay, this.bx, this.by, this.w, int rgb) : super(rgb);
  final double ax, ay, bx, by, w;

  @override
  bool inside(double px, double py) {
    final vx = bx - ax, vy = by - ay;
    final t = (((px - ax) * vx + (py - ay) * vy) / (vx * vx + vy * vy)).clamp(0.0, 1.0);
    final dx = px - (ax + t * vx), dy = py - (ay + t * vy);
    return math.sqrt(dx * dx + dy * dy) <= w / 2;
  }
}

/// `BrandMark`와 같은 도형. [snap]이면 사각형을 픽셀 격자에 맞춘다(작은 크기).
List<_Shape> _shapes(int size, {required bool snap}) {
  final k = size / 64;
  double s(double v) => snap ? (v * k).roundToDouble() : v * k;
  _RRect rect(double x, double y, double w, double h, double r, int rgb) =>
      _RRect(s(x), s(y), s(x + w) - s(x), s(y + h) - s(y), r * k, rgb);
  _Stroke stroke(double ax, double ay, double bx, double by) => _Stroke(ax * k, ay * k, bx * k, by * k, 6 * k, fgColor);

  return [
    _RRect(0, 0, size.toDouble(), size.toDouble(), 14 * k, bgColor),
    stroke(14, 22, 26, 32),
    stroke(26, 32, 14, 42),
    rect(30, 39, 15, 5.5, 2, hotColor),
    for (final (x, y) in const [(39.0, 11.0), (49.0, 11.0), (44.0, 16.0), (39.0, 21.0), (49.0, 21.0)])
      rect(x, y, 5, 5, 0, fgColor),
  ];
}

/// RGBA(위에서 아래, 곧은 알파) 픽셀. 픽셀마다 8×8 표본으로 덮인 비율을 구해 도형을 차례로 얹는다.
Uint8List renderIcon(int size) {
  const ss = 8;
  final shapes = _shapes(size, snap: size < 48);
  final out = Uint8List(size * size * 4);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      var r = 0.0, g = 0.0, b = 0.0, a = 0.0; // 미리 곱한 알파
      for (final s in shapes) {
        var hit = 0;
        for (var j = 0; j < ss; j++) {
          for (var i = 0; i < ss; i++) {
            if (s.inside(x + (i + 0.5) / ss, y + (j + 0.5) / ss)) hit++;
          }
        }
        if (hit == 0) continue;
        final cov = hit / (ss * ss);
        r = ((s.rgb >> 16) & 0xFF) * cov + r * (1 - cov);
        g = ((s.rgb >> 8) & 0xFF) * cov + g * (1 - cov);
        b = (s.rgb & 0xFF) * cov + b * (1 - cov);
        a = cov + a * (1 - cov);
      }
      final o = (y * size + x) * 4;
      if (a > 0) {
        out[o] = (r / a).round().clamp(0, 255);
        out[o + 1] = (g / a).round().clamp(0, 255);
        out[o + 2] = (b / a).round().clamp(0, 255);
        out[o + 3] = (a * 255).round().clamp(0, 255);
      }
    }
  }
  return out;
}

/// ICO 파일 전체: 헤더(6) + 항목(16 × n) + 이미지들.
Uint8List buildAppIcon() {
  final images = [
    for (final size in iconSizes) size >= 256 ? encodePng(size, renderIcon(size)) : encodeIconBmp(size, renderIcon(size)),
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
