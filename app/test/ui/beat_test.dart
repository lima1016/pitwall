// 공용 박자 (lib/ui/beat.dart): 작업 중 고리와 펫이 같은 프레임에 움직이고, 입력이 30초 없으면 쉰다.

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/pet/pet_figure.dart';
import 'package:pitwall_app/pet/pet_mood.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/beat.dart';
import 'package:pitwall_app/ui/common.dart';

Future<void> pumpBoth(WidgetTester tester) async {
  tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures();
  await tester.pumpWidget(
    MaterialApp(
      theme: themeFor(Palette.dark),
      home: const Column(
        children: [
          RunSpinner(color: Color(0xFFBD93F9)),
          PetFigure(mood: PetMood.working, art: null, size: 64),
        ],
      ),
    ),
  );
  await tester.pump();
}

double turns(WidgetTester tester) => tester
    .widget<RotationTransition>(find.descendant(of: find.byType(RunSpinner), matching: find.byType(RotationTransition)))
    .turns
    .value;

void main() {
  testWidgets('박자 도중 구독을 바꾸면 해제한 콜백은 건너뛰고 다음 박자부터 새 콜백을 부른다', (tester) async {
    final log = <String>[];
    void old(int _) => log.add('old');
    void next(int _) => log.add('next');
    void first(int _) {
      log.add('first');
      Beat.remove(old);
      Beat.add(next);
    }

    Beat.add(first);
    Beat.add(old);
    addTearDown(() {
      Beat.remove(first);
      Beat.remove(old);
      Beat.remove(next);
    });
    await tester.pump(Beat.interval * 3);
    expect(log, ['first', 'first', 'next', 'first', 'next']);
  });

  testWidgets('고리와 펫이 한 박자를 같이 듣는다: 박자 사이에는 프레임을 요청하지 않는다', (tester) async {
    await pumpBoth(tester);
    expect(Beat.debugRunning, isTrue);
    expect(Beat.debugListeners, 2, reason: '고리 시계 하나 + 펫 하나');
    // 박자(42ms)마다 한 번만 다시 그린다: 박자 사이(1/4·3/4 지점)에는 예약된 프레임이 없다.
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(microseconds: 10417));
      expect(tester.binding.hasScheduledFrame, isFalse, reason: '박자 $i 직후');
      await tester.pump(const Duration(microseconds: 20833));
      expect(tester.binding.hasScheduledFrame, isFalse, reason: '박자 $i 사이');
      await tester.pump(const Duration(microseconds: 10416));
    }
    expect(turns(tester), greaterThan(0));
    await tester.pumpWidget(const SizedBox());
    expect(Beat.debugListeners, 0);
    expect(Beat.debugRunning, isFalse);
  });

  testWidgets('입력이 30초 없으면 쉬고, 마우스를 움직이거나 키를 누르면 다시 뛴다', (tester) async {
    await pumpBoth(tester);
    await tester.pump(const Duration(seconds: 29));
    expect(Beat.debugRunning, isTrue, reason: '30초 전에는 뛴다');
    await tester.pump(const Duration(seconds: 2));
    expect(Beat.debugRunning, isFalse);
    final frozen = turns(tester);
    await tester.pump(const Duration(seconds: 2));
    expect(turns(tester), frozen);
    expect(tester.binding.hasScheduledFrame, isFalse, reason: '자리를 비운 동안 다시 그리지 않는다');

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(5, 5));
    await mouse.moveTo(const Offset(20, 20));
    expect(Beat.debugRunning, isTrue);
    await tester.pump(const Duration(milliseconds: 200));
    expect(turns(tester), isNot(frozen));

    await tester.pump(const Duration(seconds: 31));
    expect(Beat.debugRunning, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
    expect(Beat.debugRunning, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('쉬던 중 새로 듣는 것이 생기면(새로 작업 중이 된 세션) 다시 센다', (tester) async {
    await pumpBoth(tester);
    await tester.pump(const Duration(seconds: 31));
    expect(Beat.debugRunning, isFalse);
    await tester.pumpWidget(const SizedBox());
    await pumpBoth(tester);
    expect(Beat.debugRunning, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('박자를 끄면(개발자 비교 측정) 듣는 것이 있어도 멈추고 입력에도 뛰지 않는다. 켜면 다시 뛴다', (tester) async {
    addTearDown(() => Beat.off = false);
    await pumpBoth(tester);
    Beat.off = true;
    expect(Beat.debugRunning, isFalse);
    final frozen = turns(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump(const Duration(seconds: 1));
    expect(Beat.debugRunning, isFalse);
    expect(turns(tester), frozen);
    expect(tester.binding.hasScheduledFrame, isFalse);

    Beat.off = false;
    expect(Beat.debugRunning, isTrue);
    await tester.pump(const Duration(milliseconds: 200));
    expect(turns(tester), isNot(frozen));
    await tester.pumpWidget(const SizedBox());
  });
}
