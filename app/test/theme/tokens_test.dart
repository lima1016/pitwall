// 글꼴과 M6.0 토큰 (DESIGN.md 8.1 "M6.0 UI 개편").

import 'dart:convert';
import 'dart:ui' show Color;

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/theme/tokens.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('본문은 Pretendard, 코드는 JetBrains Mono. 대체 글꼴 목록은 그대로', () {
    expect(F.sans, 'Pretendard');
    expect(F.mono, 'JetBrains Mono');
    expect(F.sansFallback, contains('Malgun Gothic'));
    expect(F.text().fontFamily, 'Pretendard');
    expect(F.code().fontFamily, 'JetBrains Mono');
  });

  test('글꼴 파일이 앱에 등록되어 있다 (굵기별)', () async {
    final manifest = jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
    Map<String, List<String>> families() => {
      for (final f in manifest.cast<Map>())
        f['family'] as String: [for (final a in (f['fonts'] as List).cast<Map>()) a['asset'] as String],
    };
    final all = families();
    expect(all['Pretendard'], hasLength(4));
    expect(all['Pretendard']!.join(' '), allOf(contains('Regular'), contains('Medium'), contains('SemiBold'), contains('Bold')));
    expect(all['JetBrains Mono'], hasLength(2));
  });

  test('목업 단계 토큰(surface2, lineStrong, hotLine 등)이 두 테마에 다 있다', () {
    for (final p in [Palette.dark, Palette.light]) {
      expect(p.surface2, isNot(p.surface));
      expect(p.lineStrong.a, greaterThan(p.line.a));
      expect(p.hotLine.a, greaterThan(p.hotBg.a));
      expect(p.okBg.a, lessThan(0.2));
      expect(p.run, p.accent);
      expect(p.runBg.a, lessThan(0.2));
      expect(p.kbd.a, lessThan(0.1));
    }
    expect(Palette.dark.termBg, const Color(0xFF08090A));
    expect(Palette.light.termBg, const Color(0xFFFFFFFF));
  });
}
