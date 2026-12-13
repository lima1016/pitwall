// 무궁화 테마의 바탕 그림 (창 왼쪽 아래, 사이드바 경계를 넘어 그린다).

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/theme/day_phase.dart';
import 'package:pitwall_app/ui/theme_art.dart';

void main() {
  for (final palette in [Palette.grandPrixDark, Palette.grandPrixLight]) {
    testWidgets('그랑프리 ${palette.brightness.name}는 좁은 창과 넓은 창에서 시간에 맞춰 서킷을 교체한다', (tester) async {
      final clock = DayClock.fixed(DayPhase.dawn);
      addTearDown(clock.dispose);
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(
        MaterialApp(
          theme: themeFor(palette),
          home: Scaffold(body: ThemeArt(sidebarWidth: 56, collapsed: true, clock: clock)),
        ),
      );
      for (final size in const [Size(640, 1080), Size(1360, 860), Size(1920, 620)]) {
        tester.view.physicalSize = size;
        for (final phase in DayPhase.values) {
          clock.set(phase);
          await tester.pumpAndSettle();
          final scene = find.byKey(const ValueKey('circuit-scenery'));
          expect(tester.widget(scene), isA<IgnorePointer>());
          final image = find.descendant(of: scene, matching: find.byType(Image));
          final asset = tester.widget<Image>(image);
          expect((asset.image as AssetImage).assetName, 'assets/theme/circuit/${phase.name}.webp');
          expect(asset.fit, BoxFit.cover);
          final rect = tester.getRect(image);
          expect(rect.width, size.width);
          expect(rect.bottom, size.height);
          expect(find.byKey(const ValueKey('forest-scenery')), findsNothing);
          expect(tester.takeException(), isNull);
        }
      }
    });
  }

  Future<void> pump(WidgetTester tester, Palette p) => tester.pumpWidget(
    MaterialApp(
      theme: themeFor(p),
      home: const Scaffold(body: ThemeArt(sidebarWidth: 240)),
    ),
  );

  testWidgets('기본 테마에서는 아무것도 그리지 않는다', (tester) async {
    await pump(tester, Palette.dark);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('무궁화: 사이드바 바탕 띠 + 왼쪽 아래 그림, 옅게, 한 번만 칠한다', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pump(tester, Palette.mugunghwaDark);
    final art = find.byKey(const ValueKey('mugunghwa-art'));
    expect(art, findsOneWidget);
    final img = tester.widget<Image>(art);
    final resized = img.image as ResizeImage;
    expect((resized.imageProvider as AssetImage).assetName, 'assets/theme/mugunghwa.png');
    expect(resized.width, 320);
    expect(themeDecodeWidth(297, 2, 471), isNull);
    expect(themeDecodeWidth(300, 1, 471), themeDecodeWidth(301, 1, 471));
    expect(img.color!.a, lessThanOrEqualTo(0.11));
    // 사이드바 띠는 panel 색, 폭은 사이드바와 같다.
    final strip = tester.widget<ColoredBox>(find.byKey(const ValueKey('theme-art-panel')));
    expect(strip.color, Palette.mugunghwaDark.panel);
    expect(tester.getSize(find.byKey(const ValueKey('theme-art-panel'))).width, 240);
    // 그림은 왼쪽 아래에 붙고, 오른쪽 끝이 사이드바 경계를 넘는다 (잘리지 않는다).
    final r = tester.getRect(art);
    expect(r.bottom, greaterThanOrEqualTo(800));
    expect(r.right, greaterThan(240));
    expect(find.ancestor(of: art, matching: find.byType(RepaintBoundary)), findsWidgets);
  });
}
