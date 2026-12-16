// 숲 테마의 창 바탕: 사이드바 바탕 띠 + 창 아래 전체 산·숲 + 시간대 하늘(낮 밝음, 밤 별).
// 글자 위에는 그리지 않는다(맨 아래 층). 시간대가 바뀔 때만 다시 그린다.

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/theme/day_phase.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/ui/common.dart' show StatusGlyph, StatusShape;
import 'package:pitwall_app/ui/theme_art.dart';

void main() {
  testWidgets('동작 줄이기에서는 숲의 시간대 전환을 바로 끝낸다', (tester) async {
    final clock = DayClock.fixed(DayPhase.day);
    addTearDown(clock.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: themeFor(Palette.forestDark),
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Scaffold(body: ThemeArt(sidebarWidth: 240, clock: clock)),
        ),
      ),
    );
    clock.set(DayPhase.night);
    await tester.pump();
    await tester.pump();
    expect(find.byType(Image), findsOneWidget);
  });

  Future<DayClock> pump(WidgetTester tester, Palette p, {DayPhase phase = DayPhase.day, double sidebar = 248}) async {
    tester.view.physicalSize = const Size(1200, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final clock = DayClock.fixed(phase);
    addTearDown(clock.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: themeFor(p),
        home: Scaffold(
          body: ThemeArt(sidebarWidth: sidebar, clock: clock),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return clock;
  }

  ForestScenePainter painter(WidgetTester tester) => tester
      .widgetList<CustomPaint>(
        find.descendant(of: find.byKey(const ValueKey('forest-scenery')), matching: find.byType(CustomPaint)),
      )
      .map((c) => c.painter)
      .whereType<ForestScenePainter>()
      .last;

  testWidgets('숲은 두 밝기에서 새벽·낮·저녁 하늘과 호수를 함께 교체하고 밤에는 별을 그린다', (tester) async {
    for (final palette in [Palette.forestLight, Palette.forestDark]) {
      final clock = await pump(tester, palette);
      for (final phase in DayPhase.values) {
        clock.set(phase);
        await tester.pumpAndSettle();
        final layer = find.byKey(const ValueKey('forest-sky'));
        final sky = painter(tester).sky;
        expect(sky.phase, phase);
        expect(sky.dark, palette.brightness == Brightness.dark);
        expect(find.byKey(ValueKey('lake-${sky.id}')), findsOneWidget);
        if (phase == DayPhase.night) {
          expect(layer, findsNothing);
        } else {
          expect(tester.getTopLeft(layer), Offset.zero);
          expect(tester.getSize(layer).width, 1200);
          expect(
            tester.getBottomLeft(layer).dy,
            greaterThan(tester.getTopLeft(find.byKey(ValueKey('lake-${sky.id}'))).dy),
          );
          final provider = tester.widget<Image>(layer).image;
          expect(
            provider is ResizeImage ? provider.imageProvider : provider,
            AssetImage('assets/theme/lake/${phase.name}-sky.webp'),
          );
        }
      }
    }
  });

  testWidgets('기본·낙서장 테마에는 풍경이 없다', (tester) async {
    for (final p in [Palette.dark, Palette.light, Palette.sketchbookLight, Palette.grandPrixDark]) {
      await pump(tester, p);
      expect(find.byKey(const ValueKey('forest-scenery')), findsNothing, reason: '$p');
    }
  });

  testWidgets('숲: 사이드바 폭만큼 panel 띠, 풍경은 창 전체 폭, 맨 아래 층에서 따로 칠한다', (tester) async {
    await pump(tester, Palette.forestDark);
    final strip = find.byKey(const ValueKey('theme-art-panel'));
    expect(tester.widget<ColoredBox>(strip).color, Palette.forestDark.panel);
    expect(tester.getSize(strip).width, 248);
    final scene = find.byKey(const ValueKey('forest-scenery'));
    expect(tester.getSize(scene), const Size(1200, 760));
    expect(find.ancestor(of: scene, matching: find.byType(RepaintBoundary)), findsWidgets);
    expect(tester.widget(scene), isA<IgnorePointer>());
    expect(painter(tester).phase, DayPhase.day);
    expect(painter(tester).dark, isTrue);
    expect(find.byKey(const ValueKey('lake-day-dark')), findsOneWidget);
    final lake = tester.widget<Image>(find.byKey(const ValueKey('lake-day-dark')));
    expect(lake.image, const AssetImage('assets/theme/lake/day.webp'));
    expect(lakeDecodeWidth(1200, 350, 2), isNull);
    expect(lakeDecodeWidth(900, 210, 1), 1024);
  });

  testWidgets('시간대가 바뀌면 그 시간대로 다시 그린다', (tester) async {
    final clock = await pump(tester, Palette.forestLight);
    expect(painter(tester).phase, DayPhase.day);
    expect(painter(tester).dark, isFalse);
    clock.set(DayPhase.night);
    await tester.pumpAndSettle();
    expect(painter(tester).phase, DayPhase.night);
    expect(find.byKey(const ValueKey('lake-night-light')), findsOneWidget);
    expect(find.byKey(const ValueKey('lake-day-light')), findsNothing);
  });

  test('하늘: 낮은 위가 밝아지고, 밤은 별(라이트는 위가 어두워짐), 저녁은 옅은 별, 새벽은 별 없음', () {
    final dayDark = SkyLook.of(DayPhase.day, dark: true), dayLight = SkyLook.of(DayPhase.day, dark: false);
    expect(dayDark.lift, isNotNull);
    expect(dayLight.lift, isNotNull);
    expect(dayDark.stars, 0);
    final nightDark = SkyLook.of(DayPhase.night, dark: true), nightLight = SkyLook.of(DayPhase.night, dark: false);
    expect(nightDark.stars, greaterThan(100));
    expect(nightDark.lift, isNull);
    expect(nightLight.lift, isNotNull);
    expect(nightLight.lift!.computeLuminance(), lessThan(0.1), reason: '라이트 밤은 어두운 색으로 덮는다');
    final dusk = SkyLook.of(DayPhase.dusk, dark: true);
    expect(dusk.stars, inExclusiveRange(1, nightDark.stars));
    expect(SkyLook.of(DayPhase.dawn, dark: true).stars, 0);
  });

  test('시간대별 원화는 두 밝기에서 공유하고 밤하늘은 상단에도 별이 있다', () async {
    final paths = <String>{};
    for (final phase in DayPhase.values) {
      for (final dark in [true, false]) {
        final sky = SkyLook.of(phase, dark: dark);
        paths.add(sky.asset);
        expect((await rootBundle.load(sky.asset)).lengthInBytes, greaterThan(5000));
        final stars = sky.starPositions(const Size(1280, 800));
        expect(stars.length, sky.stars);
        if (phase == DayPhase.dusk || phase == DayPhase.night) {
          expect(stars.any((s) => s.dy < 80), isTrue);
          expect(stars.any((s) => s.dx < 240 && s.dy < 350), isTrue);
        }
      }
    }
    expect(paths, hasLength(4));
  });

  testWidgets('접힌 띠: panel 띠는 띠 폭, 풍경은 그대로', (tester) async {
    await pump(tester, Palette.forestDark, sidebar: 56);
    expect(tester.getSize(find.byKey(const ValueKey('theme-art-panel'))).width, 56);
    expect(find.byKey(const ValueKey('forest-scenery')), findsOneWidget);
  });

  test('숲 상태 아이콘: 준비됨만 새싹이고 나머지는 기본 테마와 같다', () {
    addTearDown(() => Look.current = Look.basic);
    final basic = {for (final st in Status.values) st: StatusGlyph.iconOf(st)};
    expect(basic[Status.starting], StatusShape.play);
    expect(basic[Status.working], StatusShape.wave);
    expect(basic[Status.idle], StatusShape.check);
    expect(basic[Status.needsPermission], StatusShape.shield);
    expect(basic[Status.needsInput], StatusShape.bubble);
    Look.current = Look.forest;
    expect(StatusGlyph.iconOf(Status.starting), StatusShape.sprout);
    for (final st in Status.values.where((s) => s != Status.starting)) {
      expect(StatusGlyph.iconOf(st), basic[st], reason: '$st');
    }
    // 모든 상태 모양이 서로 다르다.
    final icons = Status.values.map(StatusGlyph.iconOf).toList();
    expect(icons.toSet().length, icons.length);
  });
}
