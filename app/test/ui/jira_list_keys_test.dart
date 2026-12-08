// Jira 데이터 목록 ↑/↓ (2026-12-09, DESIGN.md 8장): 왼쪽 메뉴를 고르면 목록이 키를 받고, 이동하면 잠깐 멈춘 뒤
// 상세를 연다(꾹 누를 때 줄마다 Jira 요청이 나가지 않게). 왼쪽 메뉴 자체는 방향키가 없다.

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/jira_types.dart';

import '../state/jira_fake.dart';
import 'jira_list_header_test.dart' show openFilter;
import 'jira_workspace_view_test.dart' show pumpJira;

Future<void> key(WidgetTester tester, LogicalKeyboardKey k) async {
  await tester.sendKeyEvent(k);
  await tester.pump();
}

JiraIssueRow withEpic(String key, String epic) {
  final r = row(key);
  return JiraIssueRow(
    key: r.key,
    summary: r.summary,
    status: r.status,
    parent: JiraParent(key: epic, summary: '$epic 에픽'),
  );
}

void main() {
  testWidgets('메뉴를 고르면 바로 ↓로 이동하고, 멈춘 뒤에만 상세를 받는다', (tester) async {
    final api = FakeWorkspaceApi()..rows = [row('PW-1'), row('PW-2'), row('PW-3')];
    await pumpJira(tester, api: api);

    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 100));
    expect(api.count('issue:'), 0, reason: '꾹 누르는 동안은 받지 않는다');

    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(api.count('issue:PW-1'), 0);
    expect(api.count('issue:PW-2'), 1);
    expect(find.text('PW-2 설명'), findsOneWidget);

    await key(tester, LogicalKeyboardKey.arrowUp);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('PW-1 설명'), findsOneWidget);

    await key(tester, LogicalKeyboardKey.arrowUp);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(api.count('issue:PW-1'), 1, reason: '맨 위에서 ↑는 그대로, 다시 받지 않는다');
  });

  testWidgets('줄을 누른 뒤에도 ↓로 이어서 간다', (tester) async {
    final api = FakeWorkspaceApi()..rows = [row('PW-1'), row('PW-2')];
    await pumpJira(tester, api: api);
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    await key(tester, LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('PW-2 설명'), findsOneWidget);
  });

  testWidgets('화면 밖 줄로 가면 목록이 따라 내려간다', (tester) async {
    final api = FakeWorkspaceApi()..rows = [for (var i = 1; i <= 40; i++) row('PW-$i')];
    await pumpJira(tester, api: api, size: const Size(1280, 500));
    expect(find.byKey(const ValueKey('jira-row-PW-30')), findsNothing);
    for (var i = 0; i < 30; i++) {
      await key(tester, LogicalKeyboardKey.arrowDown);
    }
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-row-PW-30')).hitTestable(), findsOneWidget);
  });

  testWidgets('에픽별로 묶으면 화면 순서대로 간다', (tester) async {
    final api = FakeWorkspaceApi()..rows = [row('PW-1'), withEpic('PW-2', 'PW-E'), row('PW-3')];
    await pumpJira(tester, api: api);
    await openFilter(tester);
    await tester.tap(find.byKey(const ValueKey('jira-quick-epic')));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-epic-PW-E')), findsOneWidget);
    // 화면: [PW-E] PW-2, [에픽 없음] PW-1, PW-3. 필터 창을 닫으면 키는 [필터] 버튼으로 돌아가니 목록에 다시 준다.
    Focus.of(tester.element(find.byKey(const ValueKey('jira-table')))).requestFocus();
    await tester.pump();
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(api.count('issue:PW-2'), 0);
    expect(find.text('PW-1 설명'), findsOneWidget, reason: '줄 차례(PW-2)가 아니라 화면 차례');
  });
}
