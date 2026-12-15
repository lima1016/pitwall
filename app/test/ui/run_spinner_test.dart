// 불러오는 중 고리: 실제 앱에서는 12단계(초당 12번, orca와 같음)로 끊어 돌고,
// 세션 상태 표시는 돌지 않는 아이콘이다(2026-12-05). 고리는 불러오는 중 표시에만 남는다.
// "애니메이션 줄이기"(MediaQuery.disableAnimations)면 멈춘다. 테스트 공통 설정은 애니메이션 줄이기를 켜 두므로
// 다른 테스트의 pumpAndSettle이 끝없는 회전에 걸리지 않는다.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/common.dart';
import 'package:pitwall_app/ui/session_card.dart';

/// 실제 앱처럼 애니메이션 줄이기를 끈다 (이 테스트 안에서만).
void allowAnimations(WidgetTester tester) {
  tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures();
}

Future<void> pumpPill(WidgetTester tester, Status status) => tester.pumpWidget(
  MaterialApp(
    theme: themeFor(Palette.dark),
    home: Center(child: StatusPill(status)),
  ),
);

const _spin = RunSpinner(color: Color(0xFFBD93F9));

Future<void> pumpSpin(WidgetTester tester) => tester.pumpWidget(
  MaterialApp(
    theme: themeFor(Palette.dark),
    home: const Center(child: _spin),
  ),
);

double turns(WidgetTester tester) =>
    tester.widget<RotationTransition>(find.descendant(of: find.byType(RunSpinner), matching: find.byType(RotationTransition))).turns.value;

void main() {
  test('앱 코드에 vsync로 도는 기본 스피너가 없다 (모두 박자를 따르는 RunSpinner)', () {
    final offenders = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.dart') && !f.path.contains('server_launch') && f.readAsStringSync().contains('ProgressIndicator('))
          f.path,
    ];
    expect(offenders, isEmpty);
  });

  testWidgets('상태 pill은 돌지 않는다: 작업 중도 파형 아이콘, 프레임 요청 없음', (tester) async {
    allowAnimations(tester);
    for (final s in Status.values) {
      await pumpPill(tester, s);
      expect(find.byType(RunSpinner), findsNothing, reason: s.name);
      await tester.pump(const Duration(seconds: 1));
      expect(tester.binding.hasScheduledFrame, isFalse, reason: s.name);
    }
    await pumpPill(tester, Status.working);
    final paint = find.descendant(of: find.byType(StatusGlyph), matching: find.byType(CustomPaint));
    expect((tester.widget<CustomPaint>(paint).painter as StatusPainter).shape, StatusShape.wave);
  });

  testWidgets('테스트 기본값(애니메이션 줄이기)에서는 멈춰 있고 pumpAndSettle이 끝난다', (tester) async {
    await pumpSpin(tester);
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(turns(tester), 0);
  });

  testWidgets('애니메이션을 허용하면 돈다 (한 바퀴 1초, 12단계: 초당 12번만 다시 그린다)', (tester) async {
    allowAnimations(tester);
    await pumpSpin(tester);
    expect(RunSpinner.period, const Duration(milliseconds: 1000));
    expect(RunSpinner.steps, 12);
    await tester.pump(const Duration(milliseconds: 250));
    expect(turns(tester), closeTo(3 / 12, 0.01));
    await tester.pump(const Duration(milliseconds: 500));
    expect(turns(tester), closeTo(9 / 12, 0.01));
  });

  testWidgets('단계 사이에는 프레임을 요청하지 않는다 (매 vsync로 창 전체를 다시 그리지 않게)', (tester) async {
    allowAnimations(tester);
    await pumpSpin(tester);
    await tester.pump(const Duration(milliseconds: 90));
    final a = turns(tester);
    expect(a, closeTo(1 / 12, 0.001));
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pump(const Duration(milliseconds: 70)); // 다음 단계(166ms) 전
    expect(turns(tester), a);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pump(const Duration(milliseconds: 10));
    expect(turns(tester), closeTo(2 / 12, 0.001));
  });

  testWidgets('돌던 중 애니메이션 줄이기를 켜면 처음 자리에 멈춘다', (tester) async {
    allowAnimations(tester);
    await pumpSpin(tester);
    await tester.pump(const Duration(milliseconds: 500));
    expect(turns(tester), greaterThan(0));
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    await tester.pumpAndSettle();
    expect(turns(tester), 0);
  });

  testWidgets('TickerMode가 꺼진 곳에서는 프레임을 요청하지 않는다', (tester) async {
    allowAnimations(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: themeFor(Palette.dark),
        home: const TickerMode(enabled: false, child: Center(child: _spin)),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(turns(tester), 0);
  });

  testWidgets('고리가 여러 개여도 시계(Timer)는 하나: 같이 돌고, 단계마다 프레임 한 번', (tester) async {
    allowAnimations(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: themeFor(Palette.dark),
        home: const Column(children: [_spin, _spin, _spin]),
      ),
    );
    expect(RunSpinner.debugClockRunning, isTrue);
    List<double> all() => [
      for (final r in tester.widgetList<RotationTransition>(
        find.descendant(of: find.byType(RunSpinner), matching: find.byType(RotationTransition)),
      ))
        r.turns.value,
    ];
    await tester.pump(const Duration(milliseconds: 90));
    expect(all(), [for (var i = 0; i < 3; i++) closeTo(1 / 12, 0.001)]);
    // 고리마다 따로 돌면 위상이 어긋나 단계 사이에도 프레임이 생긴다. 하나면 단계 사이에는 없다.
    await tester.pump(const Duration(milliseconds: 70));
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pumpWidget(const SizedBox());
    expect(RunSpinner.debugClockRunning, isFalse, reason: '고리가 다 사라지면 시계도 멈춘다');
  });

  testWidgets('멈춘 고리(애니메이션 줄이기)는 시계를 돌리지 않는다', (tester) async {
    await pumpSpin(tester);
    expect(RunSpinner.debugClockRunning, isFalse);
  });

  group('창 상태 (#199)', () {
    void setLife(WidgetTester tester, AppLifecycleState s) => tester.binding.handleAppLifecycleStateChanged(s);

    testWidgets('포커스를 잃고(inactive) 3초가 지나면 멈추고, resumed면 다시 돈다', (tester) async {
      addTearDown(() => setLife(tester, AppLifecycleState.resumed));
      allowAnimations(tester);
      await pumpSpin(tester);
      expect(RunSpinner.inactiveGrace, const Duration(seconds: 3));
      setLife(tester, AppLifecycleState.inactive);
      await tester.pump(const Duration(seconds: 2));
      expect(RunSpinner.debugClockRunning, isTrue, reason: '3초 전에는 돈다');
      await tester.pump(const Duration(seconds: 2));
      expect(RunSpinner.debugClockRunning, isFalse);
      final frozen = turns(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(turns(tester), frozen);
      expect(tester.binding.hasScheduledFrame, isFalse, reason: '뒤에 있는 창이 프레임을 요청하지 않는다');

      setLife(tester, AppLifecycleState.resumed);
      expect(RunSpinner.debugClockRunning, isTrue);
      await tester.pump(const Duration(milliseconds: 600));
      expect(turns(tester), isNot(frozen));
    });

    testWidgets('숨김·최소화(hidden, paused)면 바로 멈춘다', (tester) async {
      addTearDown(() => setLife(tester, AppLifecycleState.resumed));
      allowAnimations(tester);
      await pumpSpin(tester);
      setLife(tester, AppLifecycleState.inactive);
      setLife(tester, AppLifecycleState.hidden);
      expect(RunSpinner.debugClockRunning, isFalse);
      setLife(tester, AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 1));
      expect(RunSpinner.debugClockRunning, isFalse);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('멈춘 채 고리가 다 사라졌다가 돌아와도 창이 활성이면 돈다', (tester) async {
      addTearDown(() => setLife(tester, AppLifecycleState.resumed));
      allowAnimations(tester);
      await pumpSpin(tester);
      setLife(tester, AppLifecycleState.hidden);
      await tester.pumpWidget(const SizedBox());
      setLife(tester, AppLifecycleState.resumed);
      expect(RunSpinner.debugClockRunning, isFalse, reason: '고리가 없으면 돌지 않는다');
      await pumpSpin(tester);
      expect(RunSpinner.debugClockRunning, isTrue);
    });
  });
}
