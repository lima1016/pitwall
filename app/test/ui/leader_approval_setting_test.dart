// 설정 → 에이전트 → Claude Code의 "리더가 팀원 권한 승인" 스위치 (DESIGN.md 4.9).

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/settings_dialog.dart';

Future<void> _pump(WidgetTester tester, Widget child) => tester.pumpWidget(
  MaterialApp(
    theme: themeFor(Palette.dark),
    home: Scaffold(body: child),
  ),
);

void main() {
  testWidgets('서버 값을 보여 주고 끄면 저장한다', (tester) async {
    final saved = <bool>[];
    await _pump(
      tester,
      LeaderApprovalSetting(
        load: () async => true,
        save: (on) async {
          saved.add(on);
          return on;
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('leader-approval')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('leader-approval-switch')));
    await tester.pumpAndSettle();
    expect(saved, [false]);
  });

  testWidgets('저장에 실패하면 원래 값으로 돌아간다', (tester) async {
    final tried = <bool>[];
    await _pump(
      tester,
      LeaderApprovalSetting(
        load: () async => true,
        save: (on) async {
          tried.add(on);
          throw Exception('down');
        },
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('leader-approval-switch')));
    await tester.pumpAndSettle();
    expect(tried, [false]);
    // 다시 누르면 또 끄려고 한다(값이 켬으로 돌아왔다).
    await tester.tap(find.byKey(const ValueKey('leader-approval-switch')));
    await tester.pumpAndSettle();
    expect(tried, [false, false]);
  });

  testWidgets('못 읽으면 숨긴다', (tester) async {
    await _pump(tester, LeaderApprovalSetting(load: () async => throw Exception('down'), save: (on) async => on));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('leader-approval')), findsNothing);
  });
}
