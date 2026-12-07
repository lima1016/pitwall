// Pitwall Sans(줄인 Pretendard)에 앱 문구의 모든 글자가 있는지 (tool/subset_font.py).
// 글꼴의 cmap을 직접 읽는다. 원본 Pretendard에도 없는 글자는 tool/subset_font_missing.txt에 있어야 한다.
// 실패하면 tool/subset_font.py를 다시 돌려 글꼴과 목록을 새로 만든다.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

/// OpenType `cmap`의 유니코드 코드 포인트 (format 4, 12).
Set<int> cmapCodePoints(Uint8List bytes) {
  final d = ByteData.sublistView(bytes);
  final numTables = d.getUint16(4);
  int? cmap;
  for (var i = 0; i < numTables; i++) {
    final rec = 12 + i * 16;
    if (String.fromCharCodes(bytes.sublist(rec, rec + 4)) == 'cmap') cmap = d.getUint32(rec + 8);
  }
  if (cmap == null) throw StateError('no cmap');
  final out = <int>{};
  final n = d.getUint16(cmap + 2);
  for (var i = 0; i < n; i++) {
    final platform = d.getUint16(cmap + 4 + i * 8);
    if (platform != 0 && platform != 3) continue;
    final sub = cmap + d.getUint32(cmap + 4 + i * 8 + 4);
    switch (d.getUint16(sub)) {
      case 4:
        final segs = d.getUint16(sub + 6) ~/ 2;
        final ends = sub + 14, starts = ends + segs * 2 + 2, deltas = starts + segs * 2, offsets = deltas + segs * 2;
        for (var s = 0; s < segs; s++) {
          final end = d.getUint16(ends + s * 2), start = d.getUint16(starts + s * 2);
          final delta = d.getUint16(deltas + s * 2), roAt = offsets + s * 2, ro = d.getUint16(roAt);
          for (var c = start; c <= end && c != 0xFFFF; c++) {
            final glyph = ro == 0 ? (c + delta) & 0xFFFF : d.getUint16(roAt + ro + (c - start) * 2);
            if (glyph != 0) out.add(c);
          }
        }
      case 12:
        final groups = d.getUint32(sub + 12);
        for (var g = 0; g < groups; g++) {
          final at = sub + 16 + g * 12;
          for (var c = d.getUint32(at); c <= d.getUint32(at + 4); c++) {
            out.add(c);
          }
        }
    }
  }
  return out;
}

void main() {
  test('앱 문구(lib, 릴리스 노트)의 모든 글자가 Pitwall Sans 세 굵기에 있다 (원본에 없는 글자 목록 제외)', () {
    final used = <int>{
      for (final f in [
        ...Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')),
        File('assets/release_notes.json'),
      ])
        for (final r in f.readAsStringSync().runes)
          if (r >= 0x20) r,
    };
    final missingOk = {
      for (final l in File('tool/subset_font_missing.txt').readAsLinesSync())
        if (l.startsWith('U+')) int.parse(l.substring(2), radix: 16),
    };
    for (final w in ['Regular', 'Medium', 'SemiBold']) {
      final cmap = cmapCodePoints(File('assets/fonts/PitwallSans-$w.otf').readAsBytesSync());
      expect(cmap.where((c) => c >= 0xAC00 && c <= 0xD7A3).length, greaterThanOrEqualTo(2350), reason: '$w: KS X 1001 한글');
      final lost = used.difference(cmap).difference(missingOk).map((c) => 'U+${c.toRadixString(16).toUpperCase()}');
      expect(lost, isEmpty, reason: '$w: tool/subset_font.py를 다시 돌린다');
    }
  });

  // 숲 테마 제목 글꼴. 제목에만 쓰므로 앱 문구 글자는 원본에 있는 것만 넣고, 없는 글자는 본문 글꼴이 그린다.
  test('숲 제목 글꼴(줄인 고운돋움): KS X 1001 한글, 1.3MB 이하, 라이선스, pubspec 등록', () {
    final f = File('assets/fonts/GowunDodum-Regular.ttf');
    final cmap = cmapCodePoints(f.readAsBytesSync());
    expect(cmap.where((c) => c >= 0xAC00 && c <= 0xD7A3).length, greaterThanOrEqualTo(2350));
    expect(cmap.containsAll('pitwall 숲 세션 0123456789'.runes), isTrue);
    expect(f.lengthSync(), lessThan(1300 * 1024));
    expect(File('assets/fonts/GowunDodum-OFL.txt').existsSync(), isTrue);
    expect(File('pubspec.yaml').readAsStringSync(), contains('- family: Gowun Dodum'));
  });
}
