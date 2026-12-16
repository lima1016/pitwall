import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/pet/crew_painter.dart';
import 'package:pitwall_app/pet/pet_figure.dart';
import 'package:pitwall_app/pet/pet_settings.dart';
import 'package:pitwall_app/pet/pet_mood.dart';
import 'package:pitwall_app/theme/tokens.dart';

const _frame = ValueKey('crew-frame');
Future<void> showPet(WidgetTester tester, BuiltinPet pet, PetMood mood, {bool reduce = false}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: themeFor(Palette.dark),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduce),
        child: Center(
          child: RepaintBoundary(
            key: _frame,
            child: PetFigure(mood: mood, art: null, crew: pet, size: 136),
          ),
        ),
      ),
    ),
  );
  final context = tester.element(find.byKey(_frame));
  await tester.runAsync(() => precacheImage(AssetImage('assets/pets/${pet.name}-${mood.name}.png'), context));
  await tester.pump();
}

CrewPainter painter(WidgetTester tester) =>
    tester.widget<CustomPaint>(find.byWidgetPredicate((w) => w is CustomPaint && w.painter is CrewPainter)).painter
        as CrewPainter;

Future<List<int>> pixels(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      return (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  testWidgets('솜이의 동작 줄이기는 점프를 건너뛰고 꽃을 안은 마지막 장면을 보여 준다', (tester) async {
    await showPet(tester, BuiltinPet.somi, PetMood.done);
    await tester.pump(const Duration(seconds: 2));
    final end = await pixels(tester);
    await showPet(tester, BuiltinPet.somi, PetMood.done, reduce: true);
    expect(painter(tester).clock, isNull);
    expect(await pixels(tester), equals(end));
    expect(debugPetClocksRunning, 0);
  });

  testWidgets('쉬는 코니의 양쪽 귀와 뺨 사이에 투명한 틈이 없다', (tester) async {
    await showPet(tester, BuiltinPet.bunny, PetMood.idle);
    for (final ms in [0, 1460, 3240]) {
      await tester.pump(Duration(milliseconds: ms));
      final rgba = await pixels(tester);
      for (var y = 61; y < 77; y++) {
        for (var x = 30; x < 105; x++) {
          expect(rgba[(136 * y + x) * 4 + 3], greaterThan(240), reason: '($x, $y)');
        }
      }
    }
  });

  // 시안과 같은 24fps 시계에서 볼 아래, 꼬리, 깃발 뒤쪽을 확인한다.
  for (final (pet, frame, x, y) in [(BuiltinPet.pit, 16, 310, 228)]) {
    testWidgets('${pet.name} 작업 중 볼과 꼬리의 원화를 보존하고 깃발 잔상을 남기지 않는다', (tester) async {
      await showPet(tester, pet, PetMood.working);
      final clock = ValueNotifier(frame / 24);
      addTearDown(clock.dispose);
      final active = CrewPainter(pet: pet, mood: PetMood.working, image: painter(tester).image, clock: clock, start: 0);
      final recorder = ui.PictureRecorder();
      active.paint(Canvas(recorder)..translate(16, 16), const Size.square(416));
      final picture = recorder.endRecording();
      await tester.runAsync(() async {
        final image = await picture.toImage(448, 448);
        try {
          final data = (await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba))!;
          final offset = (y * image.width + x) * 4;
          expect(data.getUint8(offset + 3), greaterThan(220));
        } finally {
          image.dispose();
          picture.dispose();
        }
      });
    });
  }

  testWidgets('코니는 두 번 작게 뛰고 마지막에 높이 뛰며 별이 나타난다', (tester) async {
    await showPet(tester, BuiltinPet.bunny, PetMood.working);
    Future<int> top(int ms) async {
      await tester.pump(Duration(milliseconds: ms));
      final data = await pixels(tester);
      for (var y = 0; y < 136; y++) {
        if (data[(y * 136 + 68) * 4 + 3] > 160) return y;
      }
      return 136;
    }

    final start = await top(0);
    final first = await top(380);
    final second = await top(950);
    final high = await top(1145);
    expect(first, lessThan(start));
    expect(second, lessThanOrEqualTo(first));
    expect(high, lessThan(second - 3));
    expect((await pixels(tester))[(31 * 136 + 111) * 4 + 3], greaterThan(60));
    expect(await top(2025), start);
  });

  testWidgets('승인 대기 코니가 오른쪽 위를 보고 앞발을 든다', (tester) async {
    await showPet(tester, BuiltinPet.bunny, PetMood.waiting);
    final data = await pixels(tester);
    int channel(int x, int y, int i) => data[(136 * y + x) * 4 + i];
    // 양쪽 눈과 분홍색 발바닥을 확인한다.
    for (final (x, y) in [(66, 54), (84, 49)]) {
      expect(channel(x, y, 3), greaterThan(220));
      expect(channel(x, y, 1), lessThan(130));
    }
    expect(channel(83, 74, 0) - channel(83, 74, 1), greaterThan(50));
  });

  for (final mood in [PetMood.waiting, PetMood.working]) {
    testWidgets('코니 ${mood.name} 동작 줄이기에서도 한 마리만 정지해 있다', (tester) async {
      await showPet(tester, BuiltinPet.bunny, mood, reduce: true);
      final data = await pixels(tester);
      expect(data[(66 * 136 + 68) * 4 + 3], greaterThan(230));
      expect(data[(12 * 136 + 12) * 4 + 3], 0);
      await tester.pump(const Duration(seconds: 1));
      expect(await pixels(tester), equals(data));
    });
  }

  // 움직임과 무관하게 양쪽 눈 안에만 나타나는 집중 표시를 원화 좌표에서 확인한다.
  for (final (pet, left, right, gleam) in [
    (BuiltinPet.pit, const Offset(287, 255), const Offset(414, 221), const Color(0xff6bfaff)),
  ]) {
    testWidgets('피트는 작업 중에도 원래 눈빛을 유지한다', (tester) async {
      await showPet(tester, pet, PetMood.working);
      final active = painter(tester);
      final source = active.image;
      expect((source.width, source.height), (627, 627));
      Future<List<int>> highlights() async {
        final recorder = ui.PictureRecorder();
        active.paint(Canvas(recorder), const Size.square(627));
        final picture = recorder.endRecording();
        return (await tester.runAsync(() async {
          final image = await picture.toImage(627, 627);
          try {
            final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
            int count(Offset eye) {
              var n = 0;
              for (var y = eye.dy.toInt() - 10; y < eye.dy + 54; y++) {
                for (var x = eye.dx.toInt() - 48; x < eye.dx + 48; x++) {
                  if (data.getUint32((627 * y + x) * 4) == ((gleam.toARGB32() << 8 | 255) & 0xffffffff)) n++;
                }
              }
              return n;
            }

            return [count(left), count(right)];
          } finally {
            image.dispose();
            picture.dispose();
          }
        }))!;
      }

      expect(await highlights(), everyElement(lessThan(10)));
      await tester.pump(const Duration(milliseconds: 145));
      expect(await highlights(), everyElement(lessThan(10)));
    });
  }
  testWidgets('몽이는 동작 줄이기에서도 두 장 중 첫 표정만 한 마리 크기로 그린다', (tester) async {
    for (final mood in [PetMood.idle, PetMood.working]) {
      await showPet(tester, BuiltinPet.mong, mood, reduce: true);
      final image = painter(tester).image;
      expect((image.width, image.height), (1024, 512));
      final frame = await pixels(tester);
      expect(frame[(68 * 136 + 68) * 4 + 3], greaterThan(220));
      await tester.pump(const Duration(seconds: 3));
      expect(await pixels(tester), equals(frame));
    }
  });
  testWidgets('몽이는 대기 중 앞발로 두 번 톡톡 신호를 보낸다', (tester) async {
    await showPet(tester, BuiltinPet.mong, PetMood.waiting);
    final clock = ValueNotifier(0.0);
    addTearDown(clock.dispose);
    final active = CrewPainter(
      pet: BuiltinPet.mong,
      mood: PetMood.waiting,
      image: painter(tester).image,
      clock: clock,
      start: 0,
    );
    for (final t in [0.0, .84, 1.3, 1.37, 2.94]) {
      clock.value = t;
      final recorder = ui.PictureRecorder();
      active.paint(Canvas(recorder), const Size.square(640));
      final picture = recorder.endRecording();
      await tester.runAsync(() async {
        final image = await picture.toImage(640, 640);
        try {
          final rgba = (await image.toByteData())!;
          final alpha = rgba.getUint8((269 * 640 + 550) * 4 + 3);
          expect(alpha, t == .84 || t == 1.37 ? greaterThan(180) : equals(0), reason: '시간 $t');
        } finally {
          image.dispose();
          picture.dispose();
        }
      });
    }
  });
  for (final pet in BuiltinPet.values) {
    if (pet == BuiltinPet.pit) {
      testWidgets('${pet.name} 작업 시작 효과는 한 번만 진행되고 동작 줄이기에서는 정지한다', (tester) async {
        await showPet(tester, pet, PetMood.working);
        expect(painter(tester).focus, 0);
        await tester.pump(const Duration(milliseconds: 65));
        expect(painter(tester).focus, inExclusiveRange(0, 1));
        await tester.pump(const Duration(milliseconds: 80));
        expect(painter(tester).focus, 1);
        await tester.pump(const Duration(seconds: 7));
        await showPet(tester, pet, PetMood.working);
        expect(painter(tester).focus, 1);
        await showPet(tester, pet, PetMood.waiting);
        expect(painter(tester).focus, 0);
        await showPet(tester, pet, PetMood.working, reduce: true);
        expect(painter(tester).focus, 1);
        expect(debugPetClocksRunning, 0);
        final still = await pixels(tester);
        await tester.pump(const Duration(seconds: 1));
        expect(await pixels(tester), equals(still));
      });
    }
    testWidgets('${pet.name} 네 상태 모두 움직이고 완료 후에는 한 번만 뛴다', (tester) async {
      for (final mood in PetMood.values) {
        await showPet(tester, pet, mood);
        final before = await pixels(tester);
        await tester.pump(const Duration(milliseconds: 530));
        final after = await pixels(tester);
        expect(after, isNot(equals(before)), reason: mood.name);
        expect(after.where((e) => e != 0).length, greaterThan(10000));
        await tester.pump(const Duration(seconds: 2));
        expect(debugPetClocksRunning, mood == PetMood.done ? 0 : 1);
      }
    });
  }
  testWidgets('144Hz 화면에서는 작업 중 펫을 화면 갱신 두 번에 한 장(초당 72장) 고른 간격으로 그린다', (tester) async {
    tester.view.display.refreshRate = 144;
    addTearDown(tester.view.display.resetRefreshRate);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await showPet(tester, BuiltinPet.values.first, PetMood.working);
    await tester.pump();
    final stamps = <int>[];
    var t = 0;
    double time() => painter(tester).seconds;
    for (var i = 0; i < 144; i++) {
      final before = time();
      await tester.pump(const Duration(microseconds: 6944));
      t += 6944;
      if (time() != before) stamps.add(t);
    }
    expect(stamps.length, inInclusiveRange(70, 73));
    for (var i = 1; i < stamps.length; i++) {
      expect(stamps[i] - stamps[i - 1], 2 * 6944, reason: '간격 $i');
    }
    await tester.pumpWidget(const SizedBox());
  });

  for (final pet in BuiltinPet.values) {
    testWidgets('${pet.name} 작업 중 화면 갱신에 맞추고 포커스를 잃으면 즉시 멈춘다', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      Future<void> show(PetMood mood) => showPet(tester, pet, mood);
      Future<int> count() async {
        var frames = 0;
        double time() => painter(tester).seconds;
        for (var i = 0; i < 60; i++) {
          final before = time();
          await tester.pump(const Duration(microseconds: 16667));
          if (time() != before) frames++;
        }
        return frames;
      }

      await show(PetMood.idle);
      expect(await count(), inInclusiveRange(23, 25));
      await show(PetMood.working);
      expect(await count(), 60);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(debugPetClocksRunning, 0);
      final frozen = painter(tester).seconds;
      expect(await count(), 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(painter(tester).seconds, closeTo(frozen, .001));
      expect(await count(), 60);
      await tester.pump(const Duration(seconds: 31));
      expect(await count(), 0);
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.tapAt(Offset.zero);
      await tester.pump(const Duration(milliseconds: 100));
      expect(await count(), 60);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      expect(await count(), 0);
      expect(debugPetClocksRunning, 0);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
