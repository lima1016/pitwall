// 진단 기록: 설정 버전 글자를 10번 눌러야 시작 버튼이 보이고, 기록 중에는 위 줄에 [끝내기], 끝내면 요약.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/diag/diag_recorder.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/beat.dart';
import 'package:pitwall_app/ui/diag_controls.dart';

import '../widget_test.dart' show pumpApp;

void main() {
  group('DiagUnlock', () {
    final t0 = DateTime(2026, 12, 5);

    test('1초 안에 이어서 10번 눌러야 열린다', () {
      final u = DiagUnlock();
      for (var i = 0; i < 9; i++) {
        expect(u.tap(t0.add(Duration(milliseconds: 900 * i))), isFalse);
      }
      expect(u.tap(t0.add(const Duration(milliseconds: 900 * 9))), isTrue);
    });

    test('누름 사이가 1초를 넘으면 처음부터 다시 센다', () {
      final u = DiagUnlock();
      var t = t0;
      for (var i = 0; i < 5; i++) {
        u.tap(t = t.add(const Duration(milliseconds: 100)));
      }
      t = t.add(const Duration(milliseconds: 1100));
      for (var i = 0; i < 5; i++) {
        expect(u.tap(t = t.add(const Duration(milliseconds: 100))), isFalse);
      }
    });
  });

  testWidgets('버전 10번 → 업데이트 아래 [개발자] 탭 → 진단 기록 시작·끝내기 → 요약과 [복사]', (tester) async {
    addTearDown(() => diagUnlock.unlocked = false);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> openSettings() async {
      await tester.tap(find.byKey(const ValueKey('topbar-settings')));
      await settle();
    }

    await pumpApp(tester);
    await openSettings();
    const devNav = ValueKey('settings-nav-developer');
    final version = find.byKey(const ValueKey('settings-nav-version'));
    for (var i = 0; i < 9; i++) {
      await tester.tap(version);
    }
    await tester.pump();
    expect(find.byKey(devNav), findsNothing);
    await tester.tap(version);
    await settle();
    expect(find.byKey(devNav), findsOneWidget);
    expect(find.text(const KoStrings().settingsDeveloperDesc), findsOneWidget, reason: '열리면 개발자 탭으로 간다');

    await tester.tap(find.byKey(const ValueKey('diag-start')));
    await settle();
    expect(diag.active, isTrue);
    expect(find.byKey(const ValueKey('settings-diag-stop')), findsOneWidget);
    expect(find.byKey(const ValueKey('diag-start')), findsNothing);

    // 설정을 닫으면 위 줄에 [끝내기]. 다시 열어도 개발자 탭이 남아 있다.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle();
    expect(find.byKey(const ValueKey('diag-stop')), findsOneWidget);
    // 경과 시간은 실제 시계라 값은 보지 않고 mm:ss 모양만 본다.
    expect(find.textContaining(RegExp(r'^\d\d:\d\d$')), findsOneWidget);
    await openSettings();
    await tester.tap(find.byKey(devNav));
    await settle();

    await tester.tap(find.byKey(const ValueKey('settings-diag-stop')));
    await settle();
    expect(diag.active, isFalse);
    expect(find.text(const KoStrings().diagSummaryTitle), findsOneWidget);
    expect(find.textContaining('ime commits 0'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('diag-copy')));
    await tester.pump();
    expect(copied, startsWith('pitwall diag '));
    expect(copied, contains('memory '));
  });

  testWidgets('개발자 탭은 10번 누르기 전에는 없다', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byKey(const ValueKey('topbar-settings')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('settings-nav-developer')), findsNothing);
    expect(find.byKey(const ValueKey('diag-start')), findsNothing);
  });

  testWidgets('[움직임] 버튼이 박자를 끄고 켠다 (같은 작업을 켜고·끄고 재서 비교)', (tester) async {
    addTearDown(() => Beat.off = false);
    await tester.pumpWidget(MaterialApp(theme: themeFor(Palette.dark), home: const Material(child: BeatSwitch())));
    const ko = KoStrings();
    expect(find.text(ko.diagBeatStop), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('diag-beat')));
    await tester.pump();
    expect(Beat.off, isTrue);
    expect(find.text(ko.diagBeatStart), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('diag-beat')));
    await tester.pump();
    expect(Beat.off, isFalse);
  });
}
