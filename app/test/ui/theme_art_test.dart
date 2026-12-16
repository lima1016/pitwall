// 테마 배경의 화면 배율, 자르기, 시간대 전환과 펫 풍경을 검증한다.

import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/theme/day_phase.dart';
import 'package:pitwall_app/ui/theme_art.dart';

void main() {
  testWidgets('낙서장은 사이드바를 뺀 종이 네 귀퉁이에 색연필 그림을 그린다', (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      theme: themeFor(Palette.sketchbookLight),
      home: RepaintBoundary(
        key: key,
        child: ColoredBox(color: Palette.sketchbookLight.bg, child: const ThemeArt(sidebarWidth: 200)),
      ),
    ));
    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
    await tester.runAsync(() async {
      final image = await boundary.toImage();
      try {
        final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        int strokes(int left, int top) {
          var count = 0;
          for (var y = top; y < top + 180; y++) {
            for (var x = left; x < left + 180; x++) {
              final i = (y * image.width + x) * 4;
              if ((data.getUint8(i) - data.getUint8(i + 2)).abs() > 50) count++;
            }
          }
          return count;
        }
        for (final x in [200, 620]) {
          for (final y in [0, 420]) {
            expect(strokes(x, y), greaterThan(100), reason: '$x, $y');
          }
        }
        expect(strokes(410, 210), 0);
      } finally {
        image.dispose();
      }
    });
  });

  testWidgets('노을이 반 픽셀에 걸려도 하늘 경계에 밝은 줄이 생기지 않는다', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(tester.view.reset);
    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        theme: themeFor(Palette.sunset),
        home: RepaintBoundary(
          key: key,
          child: ColoredBox(color: Palette.sunset.bg, child: const ThemeArt(sidebarWidth: 248)),
        ),
      ),
    );
    final image = tester.widget<Image>(find.byType(Image));
    await tester.runAsync(() => precacheImage(image.image, key.currentContext!));
    await tester.pumpAndSettle();
    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
    final top = tester.getTopLeft(find.byType(PanoramaArt)).dy;
    await tester.runAsync(() async {
      final frame = await boundary.toImage(pixelRatio: .75);
      try {
        final pixels = (await frame.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        int red(int y) => pixels.getUint8(4 * (frame.width * y + 400));
        final start = (top * .75).floor();
        for (var y = start - 2; y <= start + 2; y++) {
          expect((red(y) - red(start - 4)).abs(), lessThan(5), reason: '하늘 경계 $y');
        }
      } finally {
        frame.dispose();
      }
    });
  });

  for (final palette in [Palette.forestDark, Palette.grandPrixLight]) {
    testWidgets('창 비율과 배율이 달라도 하단에서 ${palette.racing ? '서킷은 확대를 제한한다' : '숲은 창 너비를 채운다'}', (tester) async {
      final clock = DayClock.fixed(DayPhase.dusk);
      addTearDown(clock.dispose);
      addTearDown(tester.view.reset);
      const circuit = Size(2172, 724);
      await tester.pumpWidget(
        MaterialApp(
          theme: themeFor(palette),
          home: Scaffold(body: ThemeArt(sidebarWidth: 56, clock: clock)),
        ),
      );
      for (final (size, dpr) in const [
        (Size(1080, 1920), 1.0),
        (Size(1920, 1080), 1.0),
        (Size(3440, 1440), 1.0),
        (Size(3840, 2160), 2.0),
        (Size(5120, 1440), 1.25),
        (Size(2160, 3840), 2.0),
      ]) {
        tester.view.devicePixelRatio = dpr;
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        final image = palette.racing ? find.byType(Image) : find.byKey(const ValueKey('lake-dusk-dark'));
        final widget = tester.widget<Image>(image);
        expect(widget.fit, BoxFit.cover);
        final rect = tester.getRect(image);
        expect(rect.center.dx, closeTo(size.width / dpr / 2, .01));
        expect(rect.bottom, closeTo(size.height / dpr, .01));
        if (palette.racing) {
          expect(rect.width * dpr, closeTo(size.width.clamp(0, circuit.width * 1.25), .01));
          expect(rect.height * dpr, lessThanOrEqualTo(circuit.height * 1.25 + .01));
          if (size.width > circuit.width * 1.25) {
            expect(find.ancestor(of: image, matching: find.byType(ShaderMask)), findsNWidgets(2));
          }
        } else {
          expect(rect.width * dpr, closeTo(size.width, .01));
          expect(rect.height * dpr, closeTo((size.width * .26).clamp(0, size.height * .48), .01));
        }
        expect(tester.takeException(), isNull);
      }
    });
  }

  for (final palette in [Palette.grandPrixDark, Palette.grandPrixLight]) {
    testWidgets('그랑프리 ${palette.brightness.name}는 좁은 창과 넓은 창에서 시간에 맞춰 서킷을 교체한다', (tester) async {
      final clock = DayClock.fixed(DayPhase.dawn);
      addTearDown(clock.dispose);
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(
        MaterialApp(
          theme: themeFor(palette),
          home: Scaffold(body: ThemeArt(sidebarWidth: 56, clock: clock)),
        ),
      );
      for (final size in const [Size(640, 1080), Size(1360, 860), Size(1920, 620)]) {
        tester.view.physicalSize = size;
        for (final phase in DayPhase.values) {
          clock.set(phase);
          await tester.pumpAndSettle();
          final scene = find.byKey(const ValueKey('circuit-scenery'));
          expect(tester.widget(scene), isA<IgnorePointer>());
          expect(find.byKey(const ValueKey('circuit-sky-fade')), findsOneWidget);
          final image = find.descendant(of: scene, matching: find.byType(Image));
          final asset = tester.widget<Image>(image);
          final resized = asset.image as ResizeImage;
          expect(resized.width, {640: 1024, 1360: 1536, 1920: 2048}[size.width]);
          expect((resized.imageProvider as AssetImage).assetName, 'assets/theme/circuit/${phase.name}.webp');
          expect(asset.fit, BoxFit.cover);
          expect(asset.gaplessPlayback, isTrue);
          final rect = tester.getRect(image);
          expect(rect.width, size.width);
          expect(rect.bottom, size.height);
          expect(find.byKey(const ValueKey('forest-scenery')), findsNothing);
          expect(tester.takeException(), isNull);
        }
      }
      tester.view.physicalSize = const Size(2720, 1720);
      tester.view.devicePixelRatio = 2;
      await tester.pumpAndSettle();
      expect(tester.widget<Image>(find.byType(Image)).image, isA<AssetImage>());
    });
  }

  Future<void> pump(WidgetTester tester, Palette p) => tester.pumpWidget(
    MaterialApp(
      theme: themeFor(p),
      home: const MediaQuery(
        data: MediaQueryData(disableAnimations: false),
        child: Scaffold(body: ThemeArt(sidebarWidth: 240)),
      ),
    ),
  );

  testWidgets('기본 테마에서는 아무것도 그리지 않는다', (tester) async {
    await pump(tester, Palette.dark);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('펫 배경은 테마별 원화를 한 장만 그리고 화면 아래에 맞춘다', (tester) async {
    for (final p in [Palette.pit, Palette.pi, Palette.coni]) {
      await pump(tester, p);
      await tester.pumpAndSettle();
      final art = find.byKey(const ValueKey('pet-scenery'));
      final image = tester.widget<Image>(art);
      final provider = image.image;
      expect(provider is ResizeImage ? provider.imageProvider : provider, AssetImage(p.art!));
      expect(image.fit, BoxFit.cover);
      expect(tester.getBottomLeft(art).dy, tester.getBottomLeft(find.byType(ThemeArt)).dy);
    }
  });

  for (final palette in [Palette.pit, Palette.pi, Palette.coni]) {
    testWidgets('펫 배경은 창을 키우거나 배율을 바꿔도 전체 폭을 채운다 ${palette.art}', (tester) async {
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: themeFor(palette),
          home: const Scaffold(body: ThemeArt(sidebarWidth: 240)),
        ),
      );
      final art = find.byKey(const ValueKey('pet-scenery'));
      for (final (size, dpr) in const [
        (Size(1920, 1080), 1.0),
        (Size(3840, 2160), 2.0),
        (Size(3440, 1440), 1.25),
        (Size(5120, 1440), 1.0),
        (Size(1080, 1920), 1.5),
      ]) {
        tester.view.devicePixelRatio = dpr;
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        final rect = tester.getRect(art);
        expect(rect.left, closeTo(0, .01));
        expect(rect.right, closeTo(size.width / dpr, .01));
        expect(rect.bottom, closeTo(size.height / dpr, .01));
        expect(rect.top, greaterThanOrEqualTo(0));
        // 창에 들어가는 높이라면 원화 위아래가 잘리지 않아야 한다.
        final fullHeight = size.width / dpr * 416 / 1254;
        if (fullHeight <= size.height / dpr) {
          expect(rect.height, greaterThanOrEqualTo(fullHeight - .01));
        }
        expect(tester.takeException(), isNull);
      }
    });
  }
}
