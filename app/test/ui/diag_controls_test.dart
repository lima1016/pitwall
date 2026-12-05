// 진단 기록: 설정 버전 글자를 10번 눌러야 시작 버튼이 보이고, 기록 중에는 위 줄에 [끝내기], 끝내면 요약.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/diag/diag_recorder.dart';
import 'package:pitwall_app/i18n/ko.dart';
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

  testWidgets('버전 10번 → [진단 기록 시작] → 위 줄 [끝내기] → 요약과 [복사]', (tester) async {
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

    await pumpApp(tester);
    await tester.tap(find.byKey(const ValueKey('topbar-settings')));
    await settle();
    final version = find.byKey(const ValueKey('settings-nav-version'));
    for (var i = 0; i < 9; i++) {
      await tester.tap(version);
    }
    await tester.pump();
    expect(find.byKey(const ValueKey('diag-start')), findsNothing);
    expect(find.byKey(const ValueKey('diag-stop')), findsNothing);
    await tester.tap(version);
    await tester.pump();
    expect(find.text(const KoStrings().diagStart), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('diag-start')));
    await settle();
    expect(diag.active, isTrue);
    expect(find.byKey(const ValueKey('settings-nav-version')), findsNothing, reason: '시작하면 설정 창을 닫는다');
    expect(find.byKey(const ValueKey('diag-stop')), findsOneWidget);
    // 경과 시간은 실제 시계라 값은 보지 않고 mm:ss 모양만 본다.
    await tester.pump(const Duration(seconds: 2));
    expect(find.textContaining(RegExp(r'^\d\d:\d\d$')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('diag-stop')));
    await settle();
    expect(diag.active, isFalse);
    expect(find.byKey(const ValueKey('diag-stop')), findsNothing);
    expect(find.text(const KoStrings().diagSummaryTitle), findsOneWidget);
    expect(find.textContaining('ime commits 0'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('diag-copy')));
    await tester.pump();
    expect(copied, startsWith('pitwall diag '));
    expect(copied, contains('memory '));
  });
}
