// 테마 배경의 화면 배율, 자르기, 시간대 전환을 검증한다.

import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/theme/day_phase.dart';
import 'package:pitwall_app/ui/theme_art.dart';
import 'package:pitwall_app/ui/sketchbook.dart';

void main() {
  testWidgets('낙서장 밤 사이드바의 비행접시 안에 연두색 외계인이 보인다', (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: RepaintBoundary(
          key: key,
          child: const SizedBox(
            width: 225,
            height: 185,
            child: CustomScrollView(slivers: [SketchbookMargin(dark: true)]),
          ),
        ),
      ),
    ));
    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
    await tester.runAsync(() async {
      final image = await boundary.toImage();
      try {
        final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        var green = 0;
        for (var y = 50; y < 100; y++) {
          for (var x = 80; x < 145; x++) {
            final i = (y * image.width + x) * 4;
            if (data.getUint8(i + 1) - data.getUint8(i) > 30) green++;
          }
        }
        expect(green, greaterThan(250));
      } finally {
        image.dispose();
      }
    });
  });


  for (final dark in [false, true]) {
    testWidgets('낙서장 밝기 모드(dark=$dark)에서 네 얼굴 모두 배경이 비치지 않는다', (tester) async {
      final key = GlobalKey();
      await tester.pumpWidget(MaterialApp(
        home: RepaintBoundary(
          key: key,
          child: SketchbookFriends(dark: dark, action: const SizedBox.shrink()),
        ),
      ));
      final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
      final rect = tester.getRect(find.byKey(const ValueKey('sketchbook-friends')));
      await tester.runAsync(() async {
        final image = await boundary.toImage();
        try {
          final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
          for (var i = 0; i < 4; i++) {
            final x = (rect.left + rect.width * (70 + 120 * i) / 500).round();
            final y = (rect.top + rect.height * 90 / 220).round();
            final pixel = (y * image.width + x) * 4;
            expect(data.getUint8(pixel + 3), 255);
            expect(data.getUint8(pixel), greaterThan(200));
          }
        } finally {
          image.dispose();
        }
      });
    });
  }

  for (final palette in [Palette.sketchbookLight, Palette.sketchbookDark]) {
    testWidgets('낙서장 ${palette.brightness.name} 모드에서 빨간 지붕을 유지하고 밤에만 창문을 밝힌다', (tester) async {
      final key = GlobalKey();
      await tester.pumpWidget(MaterialApp(
        theme: themeFor(palette),
        home: RepaintBoundary(
          key: key,
          child: ColoredBox(color: palette.bg, child: const ThemeArt(sidebarWidth: 200)),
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
          // 800×600 창에서 왼쪽 아래 집의 창문 안쪽을 검사한다.
          var roof = 0;
          for (var y = 505; y < 520; y++) {
            for (var x = 272; x < 296; x++) {
              final i = (y * image.width + x) * 4;
              if (data.getUint8(i) - data.getUint8(i + 1) > 32) roof++;
            }
          }
          expect(roof, greaterThan(60));
          var lit = 0;
          for (var y = 542; y < 553; y++) {
            for (var x = 263; x < 277; x++) {
              final i = (y * image.width + x) * 4;
              if (data.getUint8(i) > 200 && data.getUint8(i + 2) < 160) lit++;
            }
          }
          expect(lit, palette.brightness == Brightness.dark ? greaterThan(50) : isZero);
        } finally {
          image.dispose();
        }
      });
    });
  }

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
}
