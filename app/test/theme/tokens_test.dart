// 글꼴과 M6.0 토큰.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show Brightness, Color;

import 'package:flutter/painting.dart' show HSLColor;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/settings/app_settings.dart' show PaletteChoice;
import 'package:pitwall_app/theme/palettes.dart';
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

  test('기본 테마는 흑연색과 라벤더를 쓰고 터미널 색을 유지한다', () {
    const d = Palette.dark, l = Palette.light;
    expect(d.bg, const Color(0xFF1E1F24));
    expect(d.panel, const Color(0xFF18191D));
    expect(d.surface, const Color(0xFF27292F));
    expect(d.brand, const Color(0xFFB39AF8));
    expect(d.hot, const Color(0xFFFFB663));
    expect(d.ok, const Color(0xFF68C9A0));
    expect(l.bg, const Color(0xFFF8F8F6));
    expect(l.panel, const Color(0xFFEFEFEC));
    expect(l.surface, const Color(0xFFFFFFFF));
    expect(l.brand, const Color(0xFF694DBB));
    expect(l.hot, const Color(0xFFA85209));
    expect(l.ok, const Color(0xFF24785B));
    for (final p in [d, l]) {
      expect(p.sidebarSelection, p.accent.withValues(alpha: .12));
      expect(p.sidebarSelection, isNot(p.fillHover));
    }
    expect(d.terminal.background, const Color(0xFF282A36));
    expect(d.terminal.magenta, const Color(0xFFDA97BE));
    expect(l.terminal.background, const Color(0xFFFFFFFF));
    expect(l.terminal.blue, const Color(0xFF405C9B));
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

  test('낙서장 라이트는 종이와 터미널 밝기를 낮추고 보조 글자 대비를 유지한다', () {
    const p = Palette.sketchbookLight;
    expect(p.termBg, p.terminal.background);
    for (final bg in [p.bg, p.panel, p.surface, p.surface2, p.fill, p.termBg, p.terminal.background]) {
      expect(lum(bg), lessThan(.85));
      for (final fg in [p.fg, p.muted, p.faint, p.brand, p.accent, p.ready, p.hot, p.ok, p.bad]) {
        expect(contrast(fg, bg), greaterThanOrEqualTo(4.5), reason: '$fg / $bg');
      }
    }
  });

  test('터미널 본문은 과도한 명암을 줄이고 풍경 위에서도 본문과 강조색을 읽을 수 있다', () {
    final palettes = <Palette>{};
    for (final choice in PaletteChoice.values) {
      final (light, dark) = palettesOf(choice);
      palettes.addAll([light, dark]);
    }
    for (final p in palettes) {
      final t = p.terminal;
      final dark = p.brightness == Brightness.dark;
      final art = dark ? const Color(0xffffffff) : const Color(0xff000000);
      final bg = Color.alphaBlend(t.background.withValues(alpha: p.terminalOpacity), art);
      expect(contrast(t.foreground, t.background), inInclusiveRange(8, 13));
      expect(contrast(t.foreground, bg), greaterThanOrEqualTo(7));
      expect(contrast(t.foreground, Color.alphaBlend(t.selection, bg)), greaterThanOrEqualTo(4.5));
      // 어두운 테마의 ANSI 검정은 반전 글자와 배경에도 쓰므로 유지한다.
      for (final color in [
        if (!dark) t.black, t.red, t.green, t.yellow, t.blue, t.magenta, t.cyan, t.white,
        t.brightBlack, t.brightRed, t.brightGreen, t.brightYellow, t.brightBlue,
        t.brightMagenta, t.brightCyan, t.brightWhite,
      ]) {
        expect(contrast(color, bg), greaterThanOrEqualTo(4.5), reason: '$color / $bg');
      }
    }
  });

  test('기본 테마의 보조 글자와 상태 색은 패널·카드·배경 위에서 대비가 4.5 이상이다', () {
    for (final p in [Palette.dark, Palette.light]) {
      for (final bg in [p.panel, p.surface, p.bg]) {
        for (final fg in [p.faint, p.muted, p.brand, p.ready, p.hot, p.ok, p.bad]) {
          expect(contrast(fg, bg), greaterThanOrEqualTo(4.5), reason: '$fg / $bg');
        }
      }
      expect(contrast(p.onBrand, p.brand), greaterThanOrEqualTo(4.5));
    }
  });

  group('펫 테마', () {
    test('글자와 상태 색은 배경·사이드바·카드 위에서 4.5:1 이상', () {
      for (final p in [Palette.pit, Palette.pi, Palette.coni]) {
        for (final (name, c) in [
          ('fg', p.fg), ('muted', p.muted), ('brand', p.brand), ('ready', p.ready), ('입력 대기', p.question),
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
      for (final p in [Palette.pit, Palette.pi, Palette.coni]) {
        expect(p.run, p.accent);
        expect(p.question, isNot(p.hot));
        expect(p.ready, isNot(p.run));
        expect(p.ready, isNot(p.ok));
        expect(p.surface2, isNot(p.surface));
        expect(p.lineStrong.a, greaterThan(p.line.a));
        expect(p.hotLine.a, greaterThan(p.hotBg.a));
      }
    });

    test('파이의 바탕·강조색·터미널 선택은 노란 계열이다', () {
      const pi = Palette.pi;
      for (final color in [pi.bg, pi.panel, pi.brand, pi.accent, pi.terminal.selection]) {
        expect(HSLColor.fromColor(color).hue, inInclusiveRange(40, 60));
      }
    });

    test('세 펫은 각자 다른 색과 배경 그림을 쓴다', () {
      final pets = [Palette.pit, Palette.pi, Palette.coni];
      expect(pets.map((p) => p.art).whereType<String>().toSet(), hasLength(3));
      expect(pets.map((p) => p.brand).toSet(), hasLength(3));
      expect(Palette.dark.art, isNull);
      expect(Palette.light.art, isNull);
    });
  });

  group('테마 묶음의 모양·글꼴·로고 (Look)', () {
    tearDown(() => Look.current = Look.basic);

    test('묶음마다 라이트·다크가 같은 Look을 쓴다', () {
      for (final p in [Palette.dark, Palette.light]) {
        expect(p.look, same(Look.basic));
      }
      for (final p in [Palette.pit, Palette.pi, Palette.coni]) {
        expect(p.look, same(Look.pet));
      }
      for (final p in [Palette.forestDark, Palette.forestLight]) {
        expect(p.look, same(Look.forest));
      }
    });

    test('숲은 더 둥글고 버튼은 알약, 글꼴은 고운돋움, 풍경을 그린다. 나머지는 지금 모양 그대로', () {
      expect(Look.pet.md, greaterThan(Look.basic.md));
      expect(Look.forest.md, greaterThan(Look.basic.md));
      expect(Look.forest.button, R.pill);
      expect(Look.forest.family, 'Gowun Dodum');
      expect(Look.forest.scenery, isTrue);
      const l = Look.basic;
      expect(l.scenery, isFalse);
      expect(l.family, isNull);
      expect((l.xs, l.sm, l.md, l.lg, l.button), (4.0, 6.0, 8.0, 12.0, 6.0));
    });

    test('바탕 층이 있으면 사이드바·접힌 띠·오른쪽 패널·가운데가 바탕을 칠하지 않는다', () {
      for (final p in [Palette.dark, Palette.light]) {
        expect((p.sidebarFill, p.panelFill, p.mainFill), (p.panel, p.panel, p.bg));
      }
      // 펫 풍경은 가운데에 비치고 양쪽 패널은 자체 바탕을 쓴다.
      for (final p in [Palette.pit, Palette.pi, Palette.coni]) {
        expect((p.sidebarFill, p.panelFill, p.mainFill), (p.panel, p.panel, null));
      }
      // 숲 풍경은 창 전체에 깔린다(Jira 화면 포함).
      for (final p in [Palette.forestDark, Palette.forestLight]) {
        expect((p.sidebarFill, p.panelFill, p.mainFill), (null, null, null));
      }
    });

    test('로고: 기본과 파노라마는 앱 아이콘, 펫 발바닥, 숲 나무', () {
      for (final p in [Palette.dark, Palette.light, Palette.midnight, Palette.aurora, Palette.sunset]) {
        expect(p.look.mark, BrandMarkStyle.appIcon);
      }
      expect(Look.pet.mark, BrandMarkStyle.paw);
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

  group('숲 테마 (호숫가)', () {
    test('다크·라이트 배경과 터미널 색이 어울리고 질문과 승인을 구분한다', () {
      const d = Palette.forestDark, l = Palette.forestLight;
      expect(d.brightness, Brightness.dark);
      expect(l.brightness, Brightness.light);
      expect(d.bg, const Color(0xFF122725));
      expect(l.bg, const Color(0xFFF3F4E8));
      for (final p in [d,l]) {
        expect(p.terminal.background, p.termBg);
        expect(p.status(Status.needsInput), isNot(p.status(Status.needsPermission)));
        expect(contrast(p.question, p.surface), greaterThanOrEqualTo(4.5));
      }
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
