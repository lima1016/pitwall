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
  testWidgets('활성 창에서만 작업 박자 사이에 한 장을 더 그리고 숨기면 멈춘다', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    Future<void> show(PetMood mood) => showPet(tester, BuiltinPet.bunny, mood);
    Future<int> count() async {
      var frames = 0;
      double time() => painter(tester).seconds;
      for (var i = 0; i < 200; i++) {
        final before = time();
        await tester.pump(const Duration(milliseconds: 5));
        if (time() != before) frames++;
      }
      return frames;
    }

    await show(PetMood.idle);
    expect(await count(), inInclusiveRange(23, 25));
    await show(PetMood.working);
    expect(await count(), inInclusiveRange(46, 49));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(await count(), inInclusiveRange(3, 5));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(await count(), 0);
    expect(debugPetClocksRunning, 0);
    await tester.pumpWidget(const SizedBox());
  });
}
