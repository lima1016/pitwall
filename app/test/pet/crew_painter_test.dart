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
  for (final (pet, frame, x, y) in [
    (BuiltinPet.pit, 16, 310, 228),
    (BuiltinPet.nori, 32, 120, 311),
    (BuiltinPet.bunny, 32, 113, 248),
  ]) {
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
          switch (pet) {
            case BuiltinPet.pit:
              expect(data.getUint8(offset + 3), greaterThan(220));
            case BuiltinPet.nori:
              expect(data.getUint8(offset + 2), greaterThan(70));
            case BuiltinPet.bunny:
              expect(data.getUint8(offset + 3), lessThan(40));
          }
        } finally {
          image.dispose();
          picture.dispose();
        }
      });
    });
  }

  // 움직임과 무관하게 양쪽 눈 안에만 나타나는 집중 표시를 원화 좌표에서 확인한다.
  for (final (pet, left, right, gleam) in [
    (BuiltinPet.pit, const Offset(287, 255), const Offset(414, 221), const Color(0xff6bfaff)),
    (BuiltinPet.nori, const Offset(258, 284), const Offset(411, 234), const Color(0xffffc770)),
    (BuiltinPet.bunny, const Offset(311, 244), const Offset(447, 201), const Color(0xffffdfb0)),
  ]) {
    testWidgets('${pet.name} 작업 시작 후 양쪽 눈에 집중 표시가 나타난다', (tester) async {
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
      expect(await highlights(), everyElement(greaterThan(25)));
    });
  }
  for (final pet in [BuiltinPet.pit, BuiltinPet.nori, BuiltinPet.bunny]) {
    testWidgets('${pet.name} 작업 시작 때만 눈빛이 바뀌고 작업이 이어지면 유지된다', (tester) async {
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
  for (final pet in BuiltinPet.values) {
    testWidgets('${pet.name} 작업 중 화면 갱신에 맞추고 포커스를 잃으면 즉시 멈춘다', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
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
