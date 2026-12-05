// 버전 리소스(VS_VERSION_INFO)만 든 가짜 pitwall_app.exe. Flutter Windows 러너가 pubspec version을 넣는 자리다.

import 'dart:typed_data';

/// [version] `X.Y.Z`의 파일 버전을 가진 가짜 exe 바이트.
Uint8List fakeAppExe(String version) {
  final [major, minor, patch] = version.split('.').map(int.parse).toList();
  final b = BytesBuilder()
    ..add(List.filled(64, 0x4d))
    ..add(_utf16('VS_VERSION_INFO'))
    ..add([0, 0, 0, 0]);
  final info = ByteData(16)
    ..setUint32(0, 0xFEEF04BD, Endian.little)
    ..setUint32(4, 0x00010000, Endian.little)
    ..setUint32(8, major << 16 | minor, Endian.little)
    ..setUint32(12, patch << 16 | 9, Endian.little);
  b
    ..add(info.buffer.asUint8List())
    ..add(List.filled(32, 0));
  return b.takeBytes();
}

List<int> _utf16(String s) => [for (final c in s.codeUnits) ...[c & 0xff, c >> 8]];
