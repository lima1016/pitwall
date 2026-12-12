// 글꼴과 M6.0 토큰.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show Brightness, Color;

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/main.dart' show themeFor;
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

  double lum(Color c) {
    double f(double v) => v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
    return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b);
  }

  double contrast(Color a, Color b) {
    final x = lum(a), y = lum(b);
    return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
  }

  group('무궁화 테마 (색은 dancheong.nvim)', () {
    test('배경·글자·터미널은 dancheong night/dawn 원본 값', () {
      const d = Palette.mugunghwaDark, l = Palette.mugunghwaLight;
      expect(d.brightness, Brightness.dark);
      expect(l.brightness, Brightness.light);
      expect(d.bg, const Color(0xFF16181F));
      expect(d.fg, const Color(0xFFD8DAE5));
      expect(d.terminal.red, const Color(0xFFE05A4E));
      expect(d.terminal.brightWhite, const Color(0xFFF0F1F7));
      expect(l.bg, const Color(0xFFF6F3EA));
      expect(l.fg, const Color(0xFF393D56));
      expect(l.terminal.blue, const Color(0xFF2C71B0));
      expect(l.terminal.red, const Color(0xFFCE3224));
    });

    test('글자와 상태 색은 배경·사이드바·카드 위에서 4.5:1 이상', () {
      for (final p in [Palette.mugunghwaDark, Palette.mugunghwaLight]) {
        for (final (name, c) in [
          ('fg', p.fg), ('muted', p.muted), ('brand', p.brand), ('ready', p.ready),
          ('hot', p.hot), ('ok', p.ok), ('bad', p.bad),
        ]) {
          for (final (where, bg) in [('bg', p.bg), ('panel', p.panel), ('surface', p.surface)]) {
            expect(contrast(c, bg), greaterThanOrEqualTo(4.5), reason: '${p.brightness} $name on $where');
          }
        }
        expect(contrast(p.onBrand, p.brand), greaterThanOrEqualTo(4.5), reason: '${p.brightness} onBrand');
      }
    });

    test('작업 중·준비됨·완료는 서로 다른 색, 목업 단계 토큰 규칙도 같다', () {
      for (final p in [Palette.mugunghwaDark, Palette.mugunghwaLight]) {
        expect(p.run, p.accent);
        expect(p.ready, isNot(p.run));
        expect(p.ready, isNot(p.ok));
        expect(p.surface2, isNot(p.surface));
        expect(p.lineStrong.a, greaterThan(p.line.a));
        expect(p.hotLine.a, greaterThan(p.hotBg.a));
      }
    });

    test('무궁화만 바탕 그림이 있다', () {
      expect(Palette.dark.art, isNull);
      expect(Palette.light.art, isNull);
      expect(Palette.forestDark.art, isNull);
      expect(Palette.forestLight.art, isNull);
      expect(Palette.mugunghwaDark.art, 'assets/theme/mugunghwa.png');
      expect(Palette.mugunghwaLight.art, 'assets/theme/mugunghwa.png');
    });
  });

  group('테마 묶음의 모양·글꼴·로고 (Look)', () {
    tearDown(() => Look.current = Look.basic);

    test('묶음마다 라이트·다크가 같은 Look을 쓴다', () {
      for (final p in [Palette.dark, Palette.light]) {
        expect(p.look, same(Look.basic));
      }
      for (final p in [Palette.mugunghwaDark, Palette.mugunghwaLight]) {
        expect(p.look, same(Look.mugunghwa));
      }
      for (final p in [Palette.forestDark, Palette.forestLight]) {
        expect(p.look, same(Look.forest));
      }
    });

    test('숲은 더 둥글고 버튼은 알약, 글꼴은 고운돋움, 풍경을 그린다. 나머지는 지금 모양 그대로', () {
      expect(Look.forest.md, greaterThan(Look.basic.md));
      expect(Look.forest.button, R.pill);
      expect(Look.forest.family, 'Gowun Dodum');
      expect(Look.forest.scenery, isTrue);
      for (final l in [Look.basic, Look.mugunghwa]) {
        expect(l.scenery, isFalse);
        expect(l.family, isNull);
        expect((l.xs, l.sm, l.md, l.lg, l.button), (4.0, 6.0, 8.0, 12.0, 6.0));
      }
    });

    test('바탕 층이 있으면 사이드바·접힌 띠·오른쪽 패널·가운데가 바탕을 칠하지 않는다', () {
      for (final p in [Palette.dark, Palette.light]) {
        expect((p.sidebarFill, p.panelFill, p.mainFill), (p.panel, p.panel, p.bg));
      }
      // 무궁화 그림은 펼친 사이드바에만 있다: 접힌 띠와 가운데는 그대로 칠한다.
      for (final p in [Palette.mugunghwaDark, Palette.mugunghwaLight]) {
        expect((p.sidebarFill, p.panelFill, p.mainFill), (null, p.panel, p.bg));
      }
      // 숲 풍경은 창 전체에 깔린다(Jira 화면 포함).
      for (final p in [Palette.forestDark, Palette.forestLight]) {
        expect((p.sidebarFill, p.panelFill, p.mainFill), (null, null, null));
      }
    });

    test('로고: 기본 터미널, 무궁화 태극, 숲 나무', () {
      expect(Look.basic.mark, BrandMarkStyle.terminal);
      expect(Look.mugunghwa.mark, BrandMarkStyle.taegeuk);
      expect(Look.forest.mark, BrandMarkStyle.tree);
    });

    test('R과 F.title·F.text는 지금 묶음 값을 읽는다. 코드 글꼴은 그대로', () {
      expect(R.md, 8);
      expect(F.title().fontFamily, F.sans);
      expect(F.text().fontFamily, F.sans);
      Look.current = Look.forest;
      expect(R.md, Look.forest.md);
      expect(R.button, R.pill);
      // 숲은 한국어·영어 모든 글자가 고운돋움. 고운돋움에 없는 글자는 본문 글꼴이 그린다.
      for (final s in [F.title(), F.text(), F.text(size: 12, weight: 590)]) {
        expect(s.fontFamily, 'Gowun Dodum');
        expect(s.fontFamilyFallback, contains(F.sans));
      }
      expect(F.code().fontFamily, F.mono);
    });

    test('앱 기본 글자 테마(입력칸·메뉴 등)도 숲이면 고운돋움', () {
      expect(themeFor(Palette.forestDark).textTheme.bodyMedium!.fontFamily, 'Gowun Dodum');
      expect(themeFor(Palette.dark).textTheme.bodyMedium!.fontFamily, F.sans);
    });
  });

  group('숲 테마 (색은 sainnhe/everforest medium)', () {
    test('다크 바탕·글자·터미널은 원본 값, 라이트는 바탕과 터미널 글자가 원본 값', () {
      const d = Palette.forestDark, l = Palette.forestLight;
      expect(d.brightness, Brightness.dark);
      expect(l.brightness, Brightness.light);
      expect(d.bg, const Color(0xFF2D353B));
      expect(d.panel, const Color(0xFF232A2E));
      expect(d.fg, const Color(0xFFD3C6AA));
      expect(d.ok, const Color(0xFFA7C080));
      expect(d.terminal.background, const Color(0xFF2D353B));
      expect(d.terminal.red, const Color(0xFFE67E80));
      expect(d.terminal.cyan, const Color(0xFF83C092));
      expect(l.bg, const Color(0xFFFDF6E3));
      expect(l.panel, const Color(0xFFEFEBD4));
      expect(l.terminal.foreground, const Color(0xFF5C6A72));
    });

    test('글자와 상태 색은 배경·사이드바·카드 위에서 4.5:1 이상', () {
      for (final p in [Palette.forestDark, Palette.forestLight]) {
        for (final (name, c) in [
          ('fg', p.fg), ('muted', p.muted), ('brand', p.brand), ('ready', p.ready),
          ('hot', p.hot), ('ok', p.ok), ('bad', p.bad),
        ]) {
          for (final (where, bg) in [('bg', p.bg), ('panel', p.panel), ('surface', p.surface)]) {
            expect(contrast(c, bg), greaterThanOrEqualTo(4.5), reason: '${p.brightness} $name on $where');
          }
        }
        expect(contrast(p.onBrand, p.brand), greaterThanOrEqualTo(4.5), reason: '${p.brightness} onBrand');
      }
    });

    test('터미널 글자 색은 터미널 바탕 위에서 4.5:1 이상 (흐린 글자는 4:1)', () {
      for (final p in [Palette.forestDark, Palette.forestLight]) {
        final t = p.terminal;
        for (final (name, c) in [
          ('foreground', t.foreground), ('red', t.red), ('green', t.green), ('yellow', t.yellow),
          ('blue', t.blue), ('magenta', t.magenta), ('cyan', t.cyan),
        ]) {
          expect(contrast(c, t.background), greaterThanOrEqualTo(4.5), reason: '${p.brightness} $name');
        }
        expect(contrast(t.brightBlack, t.background), greaterThanOrEqualTo(4.0), reason: '${p.brightness} brightBlack');
      }
    });

    test('작업 중·준비됨·완료는 서로 다른 색, 목업 단계 토큰 규칙도 같다', () {
      for (final p in [Palette.forestDark, Palette.forestLight]) {
        expect(p.run, p.accent);
        expect(p.ready, isNot(p.run));
        expect(p.ready, isNot(p.ok));
        expect(p.ok, isNot(p.run));
        expect(p.surface2, isNot(p.surface));
        expect(p.lineStrong.a, greaterThan(p.line.a));
        expect(p.hotLine.a, greaterThan(p.hotBg.a));
        expect(p.status(Status.working), p.run);
        expect(p.status(Status.starting), p.ready);
      }
    });
  });
}
