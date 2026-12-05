// 글꼴과 M6.0 토큰.

import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Color;

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/theme/tokens.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('본문은 Pitwall Sans(줄인 Pretendard), 코드는 JetBrains Mono. 대체 글꼴 목록은 그대로', () {
    expect(F.sans, 'Pitwall Sans');
    expect(F.mono, 'JetBrains Mono');
    expect(F.sansFallback, contains('Malgun Gothic'));
    expect(F.text().fontFamily, 'Pitwall Sans');
    expect(F.code().fontFamily, 'JetBrains Mono');
  });

  test('글꼴 파일이 앱에 등록되어 있다 (굵기별)', () async {
    final manifest = jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
    Map<String, List<String>> families() => {
      for (final f in manifest.cast<Map>())
        f['family'] as String: [for (final a in (f['fonts'] as List).cast<Map>()) a['asset'] as String],
    };
    final all = families();
    expect(all['Pitwall Sans'], hasLength(3));
    expect(all['Pitwall Sans']!.join(' '), allOf(contains('Regular'), contains('Medium'), contains('SemiBold')));
    expect(all['JetBrains Mono'], hasLength(2));
  });

  // 설치 크기: 한글 11172자 전체(굵기마다 1.6MB)가 아니라 KS X 1001 2350자 + 라틴·기호만 넣는다.
  test('본문 글꼴은 굵기마다 600KB 이하, 원본 라이선스는 그대로 있다', () {
    for (final w in ['Regular', 'Medium', 'SemiBold']) {
      expect(File('assets/fonts/PitwallSans-$w.otf').lengthSync(), lessThan(600 * 1024), reason: w);
    }
    expect(File('assets/fonts/Pretendard-OFL.txt').existsSync(), isTrue);
  });

  test('목업 단계 토큰(surface2, lineStrong, hotLine 등)이 두 테마에 다 있다', () {
    for (final p in [Palette.dark, Palette.light]) {
      expect(p.surface2, isNot(p.surface));
      expect(p.lineStrong.a, greaterThan(p.line.a));
      expect(p.hotLine.a, greaterThan(p.hotBg.a));
      expect(p.okBg.a, lessThan(0.2));
      expect(p.run, p.accent);
      expect(p.runBg.a, lessThan(0.2));
    }
    expect(Palette.dark.termBg, const Color(0xFF21222C));
    expect(Palette.light.termBg, const Color(0xFFFFFFFF));
  });

  test('다크는 Dracula 색이다 (DESIGN.md 8.1 "다크 = Dracula")', () {
    const d = Palette.dark;
    expect(d.bg, const Color(0xFF282A36));
    expect(d.panel, const Color(0xFF21222C));
    expect(d.fg, const Color(0xFFF8F8F2));
    expect(d.brand, const Color(0xFFBD93F9));
    expect(d.onBrand, const Color(0xFF282A36));
    expect(d.hot, const Color(0xFFFFB86C));
    expect(d.ok, const Color(0xFF50FA7B));
    expect(d.bad, const Color(0xFFFF5555));
    expect(d.ready, const Color(0xFF8BE9FD));
    expect(d.terminal.background, const Color(0xFF282A36));
    expect(d.terminal.magenta, const Color(0xFFFF79C6));
  });

  test('준비됨(starting)과 작업 중(working)은 다른 색이다', () {
    for (final p in [Palette.dark, Palette.light]) {
      expect(p.status(Status.working), p.run);
      expect(p.status(Status.starting), p.ready);
      expect(p.ready, isNot(p.run));
      expect(p.ready, isNot(p.ok));
      expect(p.readyBg.a, lessThan(0.2));
    }
  });
}
