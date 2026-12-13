// 테마 배경의 화면 배율, 자르기, 시간대 전환과 무궁화 꽃잎을 검증한다.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/theme/day_phase.dart';
import 'package:pitwall_app/ui/beat.dart';
import 'package:pitwall_app/ui/frame_cost.dart';
import 'package:pitwall_app/ui/theme_art.dart';

void main() {
  for (final palette in [Palette.forestDark, Palette.grandPrixLight]) {
    testWidgets('풍경은 창 비율과 배율이 달라도 원본 비율로 하단에 맞추고 과도하게 확대하지 않는다 ${palette.racing ? '서킷' : '숲'}', (tester) async {
      final clock = DayClock.fixed(DayPhase.dusk);
      addTearDown(clock.dispose);
      addTearDown(tester.view.reset);
      final source = palette.racing ? const Size(2172, 724) : const Size(2400, 705);
      await tester.pumpWidget(
        MaterialApp(
          theme: themeFor(palette),
          home: Scaffold(body: ThemeArt(sidebarWidth: 56, collapsed: true, clock: clock)),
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
        final image = find.byType(Image);
        final widget = tester.widget<Image>(image);
        expect(widget.fit, BoxFit.cover);
        final rect = tester.getRect(image);
        expect(rect.center.dx, closeTo(size.width / dpr / 2, .01));
        expect(rect.bottom, closeTo(size.height / dpr, .01));
        expect(rect.width * dpr, closeTo(size.width.clamp(0, source.width * 1.25), .01));
        expect(rect.height * dpr, lessThanOrEqualTo(source.height * 1.25 + .01));
        if (size.width > source.width * 1.25) {
          expect(find.ancestor(of: image, matching: find.byType(ShaderMask)), findsNWidgets(2));
        }
        expect(tester.takeException(), isNull);
      }
    });
  }

  testWidgets('고배율에서 무궁화 원화가 과도하게 확대되지 않는다', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize = const Size(3840, 2400);
    await tester.pumpWidget(
      MaterialApp(
        theme: themeFor(Palette.mugunghwaDark),
        home: const Scaffold(body: ThemeArt(sidebarWidth: 248, petals: false)),
      ),
    );
    final art = find.byKey(const ValueKey('mugunghwa-art'));
    expect(tester.widget<Image>(art).fit, BoxFit.contain);
    expect(tester.getSize(art).width * 3, lessThanOrEqualTo(471 * 1.25 + .01));
  });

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

  final petals = find.byWidgetPredicate(
    (w) => w.key is ValueKey<String> && (w.key as ValueKey<String>).value.startsWith('hanji-petal-'),
  );

  testWidgets('꽃잎은 펫과 박자를 공유하고 화면에서 사라지면 구독을 해제한다', (tester) async {
    final before = Beat.debugListeners;
    await pump(tester, Palette.mugunghwaDark);
    expect(Beat.debugListeners, before + 1);
    await pump(tester, Palette.dark);
    await tester.pumpAndSettle();
    expect(petals, findsNothing);
    expect(Beat.debugListeners, before);
  });

  testWidgets('그리기 부하가 크면 꽃잎 갱신을 초당 여섯 번으로 줄인다', (tester) async {
    FrameCost.debugHeavy = true;
    addTearDown(FrameCost.debugReset);
    await pump(tester, Palette.mugunghwaDark);
    var changes = 0;
    var last = tester.getCenter(petals.first);
    for (var i = 0; i < Beat.perSecond; i++) {
      await tester.pump(Beat.interval);
      final position = tester.getCenter(petals.first);
      if (position != last) changes++;
      last = position;
    }
    expect(changes, 6);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('입력이 없으면 꽃잎이 다시 시작하지 않고 입력 후에만 재개한다', (tester) async {
    final prior = Beat.idleAfter;
    addTearDown(() => Beat.idleAfter = prior);
    Beat.idleAfter = const Duration(seconds: 15);
    await pump(tester, Palette.mugunghwaDark);
    await tester.pump(const Duration(seconds: 16));
    expect(Beat.debugRunning, isFalse);
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(seconds: 1));
      expect(petals, findsNothing);
    }
    Beat.input();
    await tester.pump(const Duration(seconds: 1));
    expect(petals, findsWidgets);
    await tester.pumpWidget(const SizedBox());
    expect(Beat.debugListeners, 0);
  });

  testWidgets('한 번에 서너 장만 흩날리고 모두 사라진 뒤 쉬었다가 다시 시작한다', (tester) async {
    await pump(tester, Palette.mugunghwaDark);
    expect(petals.evaluate().length, inInclusiveRange(3, 4));
    final start = tester.getCenter(petals.first);
    await tester.pump(const Duration(seconds: 2));
    expect(tester.getCenter(petals.first), isNot(start));
    // 마지막 꽃잎이 사라진 시각을 기준으로 휴식 구간을 잰다.
    await tester.pump(const Duration(seconds: 7));
    expect(petals, findsWidgets);
    for (var i = 0; i < 16 && petals.evaluate().isNotEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(petals, findsNothing);
    Beat.input();
    await tester.pump(const Duration(seconds: 13));
    expect(petals, findsNothing);
    for (var i = 0; i < 14 && petals.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(petals.evaluate().length, inInclusiveRange(3, 4));
    await pump(tester, Palette.dark);
    await tester.pumpAndSettle();
    expect(petals, findsNothing);
  });

  testWidgets('비활성 창과 동작 줄이기에서는 꽃잎이 멈춘다', (tester) async {
    await pump(tester, Palette.mugunghwaLight);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump(const Duration(seconds: 35));
    expect(petals, findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(petals.evaluate().length, inInclusiveRange(3, 4));
    await tester.pumpWidget(
      MaterialApp(
        theme: themeFor(Palette.mugunghwaDark),
        home: const MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: Scaffold(body: ThemeArt(sidebarWidth: 220)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(petals, findsNothing);
  });

  testWidgets('기본 테마에서는 아무것도 그리지 않는다', (tester) async {
    await pump(tester, Palette.dark);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('한지와 꽃잎은 무궁화 전용이고 접힌 상태에도 남는다', (tester) async {
    final paper = find.byKey(const ValueKey('mugunghwa-paper'));
    for (final p in [Palette.mugunghwaDark, Palette.mugunghwaLight]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: themeFor(p),
          home: const Scaffold(body: ThemeArt(sidebarWidth: 48, collapsed: true)),
        ),
      );
      await tester.pumpAndSettle();
      expect(paper, findsOneWidget);
      expect(tester.getSize(paper), tester.getSize(find.byType(Scaffold)));
      expect(find.byKey(const ValueKey('mugunghwa-art')), findsNothing);
    }
    for (final p in [Palette.dark, Palette.grandPrixDark, Palette.forestLight]) {
      await pump(tester, p);
      await tester.pumpAndSettle();
      expect(paper, findsNothing);
    }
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
    expect(resized.width, 384);
    expect(themeDecodeWidth(297, 2, 471), isNull);
    expect(themeDecodeWidth(300, 1, 471), themeDecodeWidth(301, 1, 471));
    expect(img.color!.r, greaterThan(img.color!.g));
    expect(img.color!.a, lessThan(.4));
    // 사이드바 띠는 panel 색, 폭은 사이드바와 같다.
    final strip = tester.widget<ColoredBox>(find.byKey(const ValueKey('theme-art-panel')));
    expect(strip.color, Palette.mugunghwaDark.panel);
    expect(tester.getSize(find.byKey(const ValueKey('theme-art-panel'))).width, 240);
    // 그림은 왼쪽 아래에 붙고, 오른쪽 끝이 사이드바 경계를 넘는다 (잘리지 않는다).
    final box = tester.renderObject<RenderBox>(art);
    final r = MatrixUtils.transformRect(box.getTransformTo(null), box.paintBounds);
    expect(r.bottom, greaterThanOrEqualTo(800));
    expect(r.right, greaterThan(240));
    expect(find.ancestor(of: art, matching: find.byType(RepaintBoundary)), findsWidgets);
  });
}
