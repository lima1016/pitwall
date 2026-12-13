// 펫 그림과 움직임.
// 상태 움직임 값(크기 비례, 눈에 보이는 idle), SVG 자체 애니메이션이 있으면 줄인 움직임,
// 층 그리기와 시간에 따른 변환, 창 포커스를 잃어도(inactive) 3초까지 움직이고 그 뒤·숨김/최소화에서 멈춤,
// 애니메이션 줄이기면 정지.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/pet/pet_anim.dart';
import 'package:pitwall_app/pet/pet_figure.dart';
import 'package:pitwall_app/pet/pet_mood.dart';
import 'package:pitwall_app/theme/tokens.dart';

import 'pet_fixtures.dart';

Matcher near(double v) => closeTo(v, 1e-9);

/// 펫 그림 바깥(상태 움직임) 변환.
Matrix4 moodMatrix(WidgetTester tester) =>
    tester.widget<Transform>(find.byKey(const ValueKey('pet-pose'))).transform;

Matrix4 layerMatrix(WidgetTester tester, int i) =>
    tester.widget<Transform>(find.byKey(ValueKey('pet-layer-$i'))).transform;

Future<void> pumpFigure(
  WidgetTester tester, {
  PetMood mood = PetMood.idle,
  PetArt? art,
  double size = 96,
  bool reduce = false,
  bool builtin = false,
  bool visible = true,
}) async {
  // 테스트 공통 설정은 플랫폼 "애니메이션 줄이기"를 켜 둔다(flutter_test_config.dart). 켜져 있으면
  // AnimationController가 forward를 빨리 끝내므로 실제 앱처럼 시간을 재려면 플랫폼 값도 맞춘다.
  tester.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(disableAnimations: reduce);
  await tester.pumpWidget(
    MaterialApp(
      theme: themeFor(Palette.dark),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduce),
        child: TickerMode(
          enabled: visible,
          child: Center(child: PetFigure(mood: mood, art: art, size: size, builtin: builtin)),
        ),
      ),
    ),
  );
}

void setLife(WidgetTester tester, AppLifecycleState s) => tester.binding.handleAppLifecycleStateChanged(s);

void main() {
  for (final mood in [PetMood.idle, PetMood.waiting]) {
    testWidgets('기본 펫 ${mood.name}의 재킷과 발을 그릴 때 기존 움직임을 유지한다', (tester) async {
      final path = mood == PetMood.idle ? 'assets/pets/default.svg' : 'assets/pets/default-waiting.svg';
      final svg = File(path).readAsStringSync();
      expect(svg, contains('fill="url(#jacket)"'));
      final art = buildPetArt(svg);
      await pumpFigure(tester, mood: mood, art: art, builtin: true);
      await tester.pump();
      final layers = find.byWidgetPredicate((w) => w is Transform && w.key.toString().contains('pet-layer-'));
      expect(layers, findsWidgets);
      final initial = tester.widgetList<Transform>(layers).map((w) => w.transform.clone()).toList();
      await tester.pump(const Duration(milliseconds: 800));
      expect(tester.widgetList<Transform>(layers).map((w) => w.transform), isNot(orderedEquals(initial)));
      expect(tester.takeException(), isNull);
    });
  }

  test('내장 펫은 호흡만 느리게 그리고 눈과 귀가 움직일 때 매 박자 그린다', () {
    expect(peteDetailMoving(1), isFalse);
    expect(peteDetailMoving(2.34), isTrue);
    expect(peteDetailMoving(3.13), isTrue);
    expect(peteDetailMoving(6.25), isTrue);
    expect(peteDetailMoving(9.34), isTrue);
  });

  group('상태 움직임 값', () {
    test('idle도 눈에 보이게 숨쉰다: 위아래 크기의 3%, 0.95~1.0배, 불투명도 0.9', () {
      final low = petPose(PetMood.idle, 0, size: 100);
      final high = petPose(PetMood.idle, 0.5, size: 100);
      expect(low.lift, near(0));
      expect(high.lift, near(3));
      expect(low.scale, near(0.95));
      expect(high.scale, near(1.0));
      expect(low.opacity, 0.9);
      expect(petPeriod(PetMood.idle), const Duration(milliseconds: 3200));
    });

    test('working/waiting/done은 크기에 비례해 뜬다', () {
      expect(petPose(PetMood.working, 0.5, size: 100).lift, near(4));
      expect(petPose(PetMood.working, 0.5, size: 200).lift, near(8));
      expect(petPose(PetMood.waiting, 0.5, size: 100).lift, near(8));
      expect(petPose(PetMood.waiting, 0.5, size: 100).scale, near(1.04));
      expect(petPose(PetMood.done, 0.5, size: 100).lift, near(10));
      expect(petPose(PetMood.done, 1, size: 100).lift, near(0)); // 한 번 뛰고 제자리
      for (final m in PetMood.values) {
        expect(petPose(m, 0.5, size: 100).opacity, greaterThanOrEqualTo(0.9));
      }
    });

    test('가장 높이 뛴 때 윗변이 올라가는 높이: 뜬 높이 + 커진 만큼 (말풍선 자리)', () {
      expect(petPeakRise(PetMood.waiting, 100), near(8 + 4));
      expect(petPeakRise(PetMood.waiting, 200), near(24));
      expect(petPeakRise(PetMood.idle, 100), near(3));
    });

    // 한 장 사이에 튀는 폭을 작게 둔다. 무거운 PC(초당 6장)는 폭을 반으로 줄인다.
    test('한 장 사이에 움직이는 폭은 크기의 2.5% 이하 (무거운 PC 포함)', () {
      const size = 152.0;
      for (final heavy in [false, true]) {
        for (final m in PetMood.values) {
          final dt = petFrameInterval(m, animatedSvg: false, heavy: heavy).inMicroseconds /
              petPeriod(m).inMicroseconds;
          var worst = 0.0;
          for (var t = 0.0; t + dt <= 1.0; t += 0.005) {
            final a = petPose(m, t, size: size, heavy: heavy);
            final b = petPose(m, t + dt, size: size, heavy: heavy);
            worst = math.max(worst, (b.lift - a.lift).abs() + (b.scale - a.scale).abs() * size);
          }
          expect(worst, lessThanOrEqualTo(0.025 * size), reason: '$m heavy=$heavy');
        }
      }
    });

    test('무거운 PC는 폭이 절반', () {
      for (final m in PetMood.values) {
        final full = petPose(m, 0.5, size: 100);
        final half = petPose(m, 0.5, size: 100, heavy: true);
        expect(half.lift, near(full.lift / 2), reason: '$m');
      }
    });

    test('SVG가 스스로 움직이면 상태 움직임은 절반으로 얹는다', () {
      for (final m in PetMood.values) {
        final full = petPose(m, 0.5, size: 100);
        final half = petPose(m, 0.5, size: 100, damped: true);
        expect(half.lift, near(full.lift / 2), reason: '$m');
        expect(half.scale - 1, near((full.scale - 1) / 2), reason: '$m');
      }
    });
  });

  group('움직이는 SVG 층', () {
    final art = buildPetArt(animatedPetSvg);

    testWidgets('층마다 Transform 하나, 시간이 지나면 변환이 바뀐다', (tester) async {
      await pumpFigure(tester, art: art);
      for (var i = 0; i < art.layers.length; i++) {
        expect(find.byKey(ValueKey('pet-layer-$i')), findsOneWidget);
      }
      expect(find.byKey(const ValueKey('pet-custom')), findsNothing);
      final flower0 = layerMatrix(tester, 1).clone();
      final kid0 = layerMatrix(tester, 2).clone();
      await tester.pump(const Duration(milliseconds: 400));
      expect(layerMatrix(tester, 1), isNot(flower0));
      expect(layerMatrix(tester, 2), isNot(kid0));
      // 정적 층은 그대로(단위 행렬)
      expect(layerMatrix(tester, 0), Matrix4.identity());
    });

    testWidgets('층 그림은 한 번 비트맵으로 구워 그린다 (Impeller는 층의 마스크·블러를 프레임마다 다시 그린다)', (tester) async {
      await pumpFigure(tester, art: art);
      final first = find.descendant(of: find.byKey(const ValueKey('pet-layer-0')), matching: find.byType(RawImage));
      for (var n = 0; n < 100 && first.evaluate().isEmpty; n++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      for (var i = 0; i < art.layers.length; i++) {
        final layer = find.byKey(ValueKey('pet-layer-$i'));
        expect(find.descendant(of: layer, matching: find.byType(RawImage)), findsOneWidget, reason: 'layer $i');
        expect(find.descendant(of: layer, matching: find.byType(SvgPicture)), findsNothing, reason: 'layer $i');
      }
      final raw = tester.widget<RawImage>(first);
      expect(raw.width, 96);
      // 움직임(확대·회전·소수 픽셀 이동)에 늘어나 흐려지지 않게 화면 픽셀보다 조금 크게(1.25배) 굽는다.
      final dpr = MediaQuery.devicePixelRatioOf(tester.element(first));
      expect(raw.image!.width, ((96 * dpr).round() * 1.25).round());
      // 구운 뒤에도 층 변환은 시간에 따라 바뀐다.
      final m = layerMatrix(tester, 1).clone();
      await tester.pump(const Duration(milliseconds: 400));
      expect(layerMatrix(tester, 1), isNot(m));
    });

    testWidgets('구운 층은 Opacity 위젯 없이 RawImage 불투명도로 그린다 (층마다 합성 레이어를 만들지 않게)', (tester) async {
      await pumpFigure(tester, art: art); // idle: 상태 불투명도 0.9
      final first = find.descendant(of: find.byKey(const ValueKey('pet-layer-0')), matching: find.byType(RawImage));
      for (var n = 0; n < 100 && first.evaluate().isEmpty; n++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      expect(first, findsOneWidget);
      expect(find.descendant(of: find.byType(PetFigure), matching: find.byType(Opacity)), findsNothing,
          reason: '층 불투명도·상태 불투명도(idle 0.9) 모두 그리기 알파로');
      double rawOpacity(int i) => tester
          .widget<RawImage>(find.descendant(of: find.byKey(ValueKey('pet-layer-$i')), matching: find.byType(RawImage)))
          .opacity!
          .value;
      expect(rawOpacity(0), closeTo(0.9, 1e-9), reason: '정적 층에도 idle 불투명도');
      final a = rawOpacity(4);
      await tester.pump(const Duration(milliseconds: 900));
      expect(rawOpacity(4), isNot(a), reason: 'mote 층은 불투명도가 움직인다');
    });

    testWidgets('층 변환은 viewBox 기준점을 위젯 좌표로 옮긴 회전이다 (flower: 50,50 → 위젯 가운데)', (tester) async {
      await pumpFigure(tester, art: art, size: 96);
      await tester.pump(const Duration(milliseconds: 700));
      final m = layerMatrix(tester, 1);
      final center = MatrixUtils.transformPoint(m, const Offset(48, 48));
      expect(center.dx, closeTo(48, 1e-6));
      expect(center.dy, closeTo(48, 1e-6));
      expect(MatrixUtils.transformPoint(m, const Offset(96, 48)), isNot(const Offset(96, 48)));
    });

    testWidgets('mote 층은 불투명도도 움직인다', (tester) async {
      await pumpFigure(tester, art: art);
      double opacity() => tester
          .widget<Opacity>(find.descendant(of: find.byKey(const ValueKey('pet-layer-4')), matching: find.byType(Opacity)))
          .opacity;
      final a = opacity();
      await tester.pump(const Duration(milliseconds: 900));
      expect(opacity(), isNot(a));
    });

    testWidgets('애니메이션 줄이기면 층 없이 원래 그림 한 장, 프레임 요청 없음', (tester) async {
      await pumpFigure(tester, art: art, reduce: true);
      expect(find.byKey(const ValueKey('pet-custom')), findsOneWidget);
      expect(find.byKey(const ValueKey('pet-layer-0')), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      expect(debugPetClocksRunning, 0);
    });

    testWidgets('층이 없는 SVG는 한 장으로 그린다', (tester) async {
      await pumpFigure(
        tester,
        art: buildPetArt('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 4 4"><rect width="4" height="4"/></svg>'),
      );
      expect(find.byKey(const ValueKey('pet-custom')), findsOneWidget);
      expect(find.byKey(const ValueKey('pet-layer-0')), findsNothing);
    });

    testWidgets('art가 없으면 내장 펫', (tester) async {
      await pumpFigure(tester);
      expect(find.byKey(const ValueKey('pet-builtin')), findsOneWidget);
    });
  });

  group('정지 그림도 굽는다 (창이 다시 그려질 때마다 Impeller가 벡터·블러를 다시 그리지 않게)', () {
    Future<void> waitBaked(WidgetTester tester, Finder within) async {
      final img = find.descendant(of: within, matching: find.byType(RawImage));
      for (var n = 0; n < 100 && img.evaluate().isEmpty; n++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
    }

    void expectBaked(WidgetTester tester, Finder within) {
      expect(find.descendant(of: within, matching: find.byType(RawImage)), findsOneWidget);
      expect(find.descendant(of: within, matching: find.byType(SvgPicture)), findsNothing);
      final raw = tester.widget<RawImage>(find.descendant(of: within, matching: find.byType(RawImage)));
      expect(raw.width, 96);
      expect(raw.image!.width, ((96 * MediaQuery.devicePixelRatioOf(tester.element(within))).round() * 1.25).round());
    }

    testWidgets('층이 없는 가져온 SVG', (tester) async {
      await pumpFigure(
        tester,
        art: buildPetArt('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 4 4"><rect width="4" height="4"/></svg>'),
      );
      final custom = find.byKey(const ValueKey('pet-custom'));
      await waitBaked(tester, custom);
      expectBaked(tester, custom);
    });

    testWidgets('내장 펫', (tester) async {
      await pumpFigure(tester);
      final builtin = find.byKey(const ValueKey('pet-builtin'));
      await waitBaked(tester, builtin);
      expectBaked(tester, builtin);
    });

    testWidgets('상태별 그림이 바뀌면 굽는 동안 전 비트맵을 그리고, 이미 구운 그림으로 돌아가면 다시 굽지 않는다', (tester) async {
      final a = buildPetArt('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 4 4"><rect width="4" height="4"/></svg>');
      final b = buildPetArt('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 4 4"><circle cx="2" cy="2" r="2"/></svg>');
      final figure = find.byType(PetFigure);
      ui.Image shown() => tester.widget<RawImage>(find.descendant(of: figure, matching: find.byType(RawImage))).image!;

      await pumpFigure(tester, art: a, mood: PetMood.working);
      await waitBaked(tester, figure);
      final imgA = shown();

      // b로 바뀐 직후: 아직 굽는 중이라도 SvgPicture로 떨어지지 않고 a 비트맵을 그대로 그린다.
      await pumpFigure(tester, art: b, mood: PetMood.waiting);
      expect(find.descendant(of: figure, matching: find.byType(SvgPicture)), findsNothing);
      expect(identical(shown(), imgA), isTrue);
      for (var n = 0; n < 100 && identical(shown(), imgA); n++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      final imgB = shown();
      expect(identical(imgB, imgA), isFalse);

      // a로 돌아오면 첫 프레임부터 구워 둔 a 비트맵(다시 굽지 않는다).
      await pumpFigure(tester, art: a, mood: PetMood.working);
      expect(identical(shown(), imgA), isTrue);
      tester.binding.handleMemoryPressure();
      await tester.pump();
      expect(imgB.debugDisposed, isTrue);
      expect(imgA.debugDisposed, isFalse);
      expect(identical(shown(), imgA), isTrue);
      expect(find.descendant(of: figure, matching: find.byType(SvgPicture)), findsNothing);
    });

    testWidgets('애니메이션 줄이기의 한 장 그림도', (tester) async {
      await pumpFigure(tester, art: buildPetArt(animatedPetSvg), reduce: true);
      final custom = find.byKey(const ValueKey('pet-custom'));
      await waitBaked(tester, custom);
      expectBaked(tester, custom);
    });
  });

  group('끊어 그리기 (Orca처럼, vsync마다 그리지 않는다)', () {
    test('간격: 움직이는 SVG나 idle이 아니면 매 박자(약 42ms, 24fps), 움직이는 SVG 없는 idle은 2박자(약 83ms, 고리와 같은 12fps)', () {
      const beat = Duration(microseconds: 41666);
      for (final m in PetMood.values) {
        expect(petFrameInterval(m, animatedSvg: true), beat, reason: '$m');
      }
      expect(petFrameInterval(PetMood.working, animatedSvg: false), beat);
      expect(petFrameInterval(PetMood.waiting, animatedSvg: false), beat);
      expect(petFrameInterval(PetMood.done, animatedSvg: false), beat);
      expect(petFrameInterval(PetMood.idle, animatedSvg: false), beat * 2);
    });

    test('그리기가 무거운 PC면 예전처럼: 움직이는 장은 4박자마다(초당 6장), 정지 idle은 6박자(초당 4장)', () {
      const beat = Duration(microseconds: 41666);
      for (final m in PetMood.values) {
        expect(petFrameInterval(m, animatedSvg: true, heavy: true), beat * 4, reason: '$m');
      }
      expect(petFrameInterval(PetMood.working, animatedSvg: false, heavy: true), beat * 4);
      expect(petFrameInterval(PetMood.idle, animatedSvg: false, heavy: true), beat * 6);
    });

    /// vsync(60Hz)마다 한 번씩 [total] 동안 그려 보고, 펫 자세가 바뀐 장 수를 센다.
    Future<int> framesOver(WidgetTester tester, Duration total) async {
      var frames = 0;
      const vsync = Duration(microseconds: 16667);
      var last = moodMatrix(tester).clone();
      for (var t = Duration.zero; t < total; t += vsync) {
        await tester.pump(vsync);
        final m = moodMatrix(tester);
        if (m != last) frames++;
        last = m.clone();
      }
      return frames;
    }

    testWidgets('기본 펫은 호흡만 천천히 그리고 깜빡일 때와 작업·대기 상태는 부드럽게 그린다', (tester) async {
      final art = buildPetArt(animatedPetSvg);
      await pumpFigure(tester, art: art, builtin: true);
      await tester.pump();
      expect(await framesOver(tester, const Duration(seconds: 2)), inInclusiveRange(21, 26));
      expect(await framesOver(tester, const Duration(milliseconds: 500)), inInclusiveRange(9, 13));
      for (final mood in [PetMood.working, PetMood.waiting]) {
        await pumpFigure(tester, art: art, mood: mood, builtin: true);
        expect(await framesOver(tester, const Duration(seconds: 1)), inInclusiveRange(21, 26));
      }
    });

    testWidgets('움직이는 SVG는 1초에 24장 안팎만 그린다 (60장이 아니라)', (tester) async {
      await pumpFigure(tester, art: buildPetArt(animatedPetSvg), mood: PetMood.working);
      await tester.pump();
      final frames = await framesOver(tester, const Duration(seconds: 1));
      expect(frames, inInclusiveRange(21, 26));
    });

    testWidgets('움직이는 SVG 없는 idle은 1초에 12장 안팎', (tester) async {
      await pumpFigure(tester);
      await tester.pump();
      final frames = await framesOver(tester, const Duration(seconds: 2));
      expect(frames, inInclusiveRange(21, 26));
    });

    testWidgets('장 사이에는 그림이 그대로이고, 간격이 지나면 바뀐다', (tester) async {
      await pumpFigure(tester, mood: PetMood.working);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 45));
      final a = moodMatrix(tester).clone();
      await tester.pump(const Duration(milliseconds: 20));
      expect(moodMatrix(tester), a, reason: '한 박자(42ms) 안에서는 다시 그리지 않는다');
      await tester.pump(const Duration(milliseconds: 30));
      expect(moodMatrix(tester), isNot(a));
    });

    testWidgets('위치는 실제 경과 시간으로 계산한다 (Timer가 늦게 깨어나도 움직임이 밀리지 않는다)', (tester) async {
      await pumpFigure(tester, mood: PetMood.working);
      await tester.pump();
      // working을 정확히 한 주기 지나서 그리면 처음 자세와 같다(늦게 그려도 진행은 시각대로).
      final start = moodMatrix(tester).clone();
      await tester.pump(petPeriod(PetMood.working));
      await tester.pump();
      final m = moodMatrix(tester);
      for (var i = 0; i < 16; i++) {
        expect(m.storage[i], closeTo(start.storage[i], 0.5), reason: 'cell $i');
      }
    });

    testWidgets('idle(83ms 간격)에서 working으로 바뀌면 남은 간격을 기다리지 않고 바로 움직인다', (tester) async {
      await pumpFigure(tester); // 내장 펫 idle: 83ms
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      await pumpFigure(tester, mood: PetMood.working);
      final a = moodMatrix(tester).clone();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
      expect(moodMatrix(tester), isNot(a), reason: '바뀐 뒤 50ms 안에 한 장은 그려야 한다');
    });

    testWidgets('가려진 화면의 펫은 멈췄다가 보이면 다시 움직인다', (tester) async {
      await pumpFigure(tester, mood: PetMood.working);
      expect(debugPetClocksRunning, 1);
      await pumpFigure(tester, mood: PetMood.working, visible: false);
      expect(debugPetClocksRunning, 0);
      await pumpFigure(tester, mood: PetMood.working);
      expect(debugPetClocksRunning, 1);
    });

    testWidgets('펫을 없애면 시계도 멈춘다', (tester) async {
      await pumpFigure(tester, mood: PetMood.working);
      await tester.pump();
      expect(debugPetClocksRunning, 1);
      await tester.pumpWidget(const SizedBox());
      expect(debugPetClocksRunning, 0);
    });
  });

  group('창 상태', () {
    testWidgets('창이 포커스를 잃어도(inactive) 계속 움직이고, 숨김(hidden)이면 멈추고, 돌아오면 다시 움직인다', (tester) async {
      addTearDown(() => setLife(tester, AppLifecycleState.resumed));
      await pumpFigure(tester, art: buildPetArt(animatedPetSvg));
      setLife(tester, AppLifecycleState.inactive);
      await tester.pump();
      final a = layerMatrix(tester, 1).clone();
      final pose = moodMatrix(tester).clone();
      await tester.pump(const Duration(milliseconds: 500));
      expect(layerMatrix(tester, 1), isNot(a));
      expect(moodMatrix(tester), isNot(pose));

      setLife(tester, AppLifecycleState.hidden);
      await tester.pump();
      final frozen = layerMatrix(tester, 1).clone();
      await tester.pump(const Duration(milliseconds: 500));
      expect(layerMatrix(tester, 1), frozen);
      expect(debugPetClocksRunning, 0);

      setLife(tester, AppLifecycleState.inactive);
      setLife(tester, AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(layerMatrix(tester, 1), isNot(frozen));
    });

    testWidgets('inactive가 3초 이어지면 멈추고, resumed가 되면 바로 다시 움직인다', (tester) async {
      addTearDown(() => setLife(tester, AppLifecycleState.resumed));
      await pumpFigure(tester, art: buildPetArt(animatedPetSvg));
      expect(petInactiveGrace, const Duration(seconds: 3));
      setLife(tester, AppLifecycleState.inactive);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(debugPetClocksRunning, greaterThan(0), reason: '3초 전에는 움직인다');
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      final frozen = layerMatrix(tester, 1).clone();
      final pose = moodMatrix(tester).clone();
      await tester.pump(const Duration(milliseconds: 500));
      expect(layerMatrix(tester, 1), frozen);
      expect(moodMatrix(tester), pose);
      expect(debugPetClocksRunning, 0, reason: '뒤에 깔린 창이 프레임을 요청하지 않는다');

      setLife(tester, AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(layerMatrix(tester, 1), isNot(frozen));
      // resumed에서는 시간이 지나도 멈추지 않는다.
      await tester.pump(const Duration(seconds: 15));
      expect(debugPetClocksRunning, greaterThan(0));
    });

    testWidgets('inactive로 멈춘 뒤 펫 상태가 바뀌면 바로 움직이고, 다시 3초 뒤 멈춘다', (tester) async {
      addTearDown(() => setLife(tester, AppLifecycleState.resumed));
      await pumpFigure(tester, mood: PetMood.idle);
      setLife(tester, AppLifecycleState.inactive);
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      expect(debugPetClocksRunning, 0);

      await pumpFigure(tester, mood: PetMood.waiting);
      final pose = moodMatrix(tester).clone();
      await tester.pump(const Duration(milliseconds: 200));
      expect(moodMatrix(tester), isNot(pose), reason: '상태가 바뀌면 바로 움직인다');
      await tester.pump(const Duration(seconds: 4));
      await tester.pump();
      expect(debugPetClocksRunning, 0, reason: '다시 3초 뒤 멈춘다');
    });

    testWidgets('쉬는(idle) 상태가 30초 이어지면 창이 앞이어도 멈추고, 상태가 바뀌면 다시 움직인다 (#199)', (tester) async {
      await pumpFigure(tester, mood: PetMood.idle);
      expect(petIdleRest, const Duration(seconds: 30));
      await tester.pump(const Duration(seconds: 29));
      expect(debugPetClocksRunning, greaterThan(0), reason: '30초 전에는 숨쉰다');
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(debugPetClocksRunning, 0);
      final frozen = moodMatrix(tester).clone();
      await tester.pump(const Duration(seconds: 1));
      expect(moodMatrix(tester), frozen);

      await pumpFigure(tester, mood: PetMood.working);
      final pose = moodMatrix(tester).clone();
      await tester.pump(const Duration(milliseconds: 200));
      expect(moodMatrix(tester), isNot(pose), reason: '상태가 바뀌면 바로 움직인다');
      await tester.pump(const Duration(seconds: 40));
      expect(debugPetClocksRunning, greaterThan(0), reason: '작업 중에는 쉬지 않는다');
    });

    testWidgets('쉬다 멈춘 펫은 창이 다시 활성이 되면 잠깐 움직였다 30초 뒤 다시 멈춘다', (tester) async {
      addTearDown(() => setLife(tester, AppLifecycleState.resumed));
      await pumpFigure(tester, mood: PetMood.idle);
      await tester.pump(const Duration(seconds: 31));
      await tester.pump();
      expect(debugPetClocksRunning, 0);
      setLife(tester, AppLifecycleState.inactive);
      setLife(tester, AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(debugPetClocksRunning, greaterThan(0));
      await tester.pump(const Duration(seconds: 31));
      await tester.pump();
      expect(debugPetClocksRunning, 0);
    });

    testWidgets('최소화(paused)여도 멈춘다 (내장 펫, 상태 움직임)', (tester) async {
      addTearDown(() => setLife(tester, AppLifecycleState.resumed));
      await pumpFigure(tester, mood: PetMood.working);
      setLife(tester, AppLifecycleState.inactive);
      setLife(tester, AppLifecycleState.hidden);
      setLife(tester, AppLifecycleState.paused);
      await tester.pump();
      final frozen = moodMatrix(tester).clone();
      await tester.pump(const Duration(milliseconds: 400));
      expect(moodMatrix(tester), frozen);
      expect(debugPetClocksRunning, 0);
    });

    testWidgets('done은 한 번 뛰고 멈춘다 (SVG가 스스로 움직이지 않으면 프레임 요청도 멈춤)', (tester) async {
      await pumpFigure(tester, mood: PetMood.working);
      await pumpFigure(tester, mood: PetMood.done);
      await tester.pump(const Duration(milliseconds: 300));
      expect(debugPetClocksRunning, greaterThan(0));
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(debugPetClocksRunning, 0);
    });
  });

  group('굽기는 한 프레임에 한 장 (켤 때 한 프레임에 몰리지 않게)', () {
    testWidgets('장 사이마다 다음 프레임을 기다린다 (첫 장 앞·끝 장 뒤는 아님)', (tester) async {
      final loaders = [for (var i = 0; i < 3; i++) const SvgStringLoader(animatedPetSvg)];
      var waits = 0;
      final images = await tester.runAsync(
        () => bakePetSvgs(
          loaders,
          48,
          1,
          nextFrame: () async => waits++,
        ),
      );
      expect(waits, 2);
      expect(images, hasLength(3));
      for (final i in images!) {
        i.dispose();
      }
    });
  });

  group('그림 속 사진은 부드럽게 줄인다 (작게 하면 자글자글해지던 문제)', () {
    // 1px 검정·흰 체크무늬 160×160 PNG를 넣은 SVG. 20px로 구우면 평균인 회색이어야 한다.
    // flutter_svg(vector_graphics)는 사진을 보간 없이(가장 가까운 픽셀) 그려서 검정이나 흰색 하나만 남았다.
    Future<String> checkerSvg() async {
      const n = 160;
      final rec = ui.PictureRecorder();
      final c = Canvas(rec)..drawRect(const Rect.fromLTWH(0, 0, n + 0.0, n + 0.0), Paint()..color = const Color(0xFFFFFFFF));
      final black = Paint()..color = const Color(0xFF000000);
      for (var y = 0; y < n; y++) {
        for (var x = y % 2; x < n; x += 2) {
          c.drawRect(Rect.fromLTWH(x + 0.0, y + 0.0, 1, 1), black);
        }
      }
      final img = await rec.endRecording().toImage(n, n);
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      final b64 = base64Encode(png!.buffer.asUint8List());
      return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 $n $n">'
          '<image width="$n" height="$n" href="data:image/png;base64,$b64"/></svg>';
    }

    testWidgets('사진이 든 SVG는 크게 그린 뒤 줄여서 평균색이 된다', (tester) async {
      final grays = await tester.runAsync(() async {
        final svg = await checkerSvg();
        expect(petSvgHasRaster(svg), isTrue);
        final images = await bakePetSvgs([SvgStringLoader(svg)], 16, 1, raster: {0}, nextFrame: () async {});
        final img = images.single;
        final data = await img.toByteData();
        final w = img.width;
        int at(int x, int y) => data!.getUint8((y * w + x) * 4);
        final out = [at(w ~/ 2, w ~/ 2), at(w ~/ 4, w ~/ 3), at(3 * w ~/ 4, 2 * w ~/ 3)];
        img.dispose();
        return out;
      });
      for (final g in grays!) {
        expect(g, inInclusiveRange(80, 175), reason: '검정(0)·흰색(255)이 아니라 회색');
      }
    });

    test('사진이 없는 SVG는 그대로 굽는다(벡터는 크게 그릴 필요 없음)', () {
      expect(petSvgHasRaster('<svg viewBox="0 0 10 10"><rect width="10" height="10"/><use href="#a"/></svg>'), isFalse);
      expect(petSvgHasRaster(animatedPetSvg), isTrue, reason: '사용자 펫 모양(base64 PNG)');
      expect(petSvgHasRaster('<svg><image href="data:image/jpeg;base64,AAAA"/></svg>'), isTrue);
    });

    test('크게 그리는 배수는 2의 거듭제곱, 임시 캔버스는 petBakeScratchPixels를 넘지 않는다', () {
      expect(petBakeSupersample(285), 4); // 1140
      expect(petBakeSupersample(60), 16); // 960
      expect(petBakeSupersample(1500), 1); // 이미 크다
      for (final px in [1, 20, 100, 285, 700, 1024]) {
        expect(px * petBakeSupersample(px), lessThanOrEqualTo(petBakeScratchPixels));
      }
    });
  });

  group('굽는 해상도 (흐림 방지)', () {
    test('화면 픽셀의 1.25배. 층이 많아 예산을 넘으면 줄이되 화면 픽셀 밑으로는 내리지 않는다', () {
      expect(petBakePixels(96, 1.25, 1), 150);
      expect(petBakePixels(96, 1, 4), 120);
      // 216px · 1.0배 · 32층(실측한 사용자 펫): 2배였을 때 432 → 270. 텍스처 픽셀이 약 2.6분의 1
      expect(petBakePixels(216, 1, 32), 270);
      // 400px · 1.5배 · 32층: 1.25배(750)면 예산을 넘는다 → 줄인다
      final big = petBakePixels(400, 1.5, 32);
      expect(big, lessThan(750));
      expect(big, greaterThanOrEqualTo(600));
      expect(big * big * 32, lessThanOrEqualTo(petBakeBudgetPixels));
      // 예산이 화면 픽셀에도 못 미치면 화면 픽셀 그대로 (흐리게 굽지 않는다)
      expect(petBakePixels(320, 3, 64), 960);
      expect(petBakePixels(0.1, 1, 1), 1, reason: '최소 1픽셀');
    });
  });

  testWidgets('펫 위젯이 생기면 flutter_svg 전역 캐시를 petSvgCacheBytes로 줄인다 (구운 뒤 컴파일 바이트를 오래 들고 있지 않게)', (
    tester,
  ) async {
    final before = svg.cache.maximumByteSize;
    addTearDown(() => svg.cache.maximumByteSize = before);
    svg.cache.maximumByteSize = 32 * 1024 * 1024;
    await pumpFigure(tester);
    expect(svg.cache.maximumByteSize, petSvgCacheBytes);
    expect(petSvgCacheBytes, lessThanOrEqualTo(4 * 1024 * 1024));
  });
}
