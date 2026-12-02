// Jira 오른쪽 상세 칸 (2026-12-03, 사용자 "이슈 안 골랐을 때 오른쪽 탭 빈칸으로 열려 있는데 열고 닫을 수 있도록,
// 이슈 눌렀을 때 열려서 보이게"): 고른 이슈가 없으면 칸이 없고, 이슈를 누르면 열리고, 닫기로 닫는다.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/ui/jira/jira_detail.dart';

import 'jira_workspace_view_test.dart' show pumpJira;

void main() {
  testWidgets('이슈를 고르지 않았으면 오른쪽 상세 칸이 없다', (tester) async {
    await pumpJira(tester);
    expect(find.byType(JiraDetailPane), findsNothing);
    expect(find.byKey(const ValueKey('jira-row-PW-1')), findsOneWidget);
  });

  testWidgets('이슈를 누르면 상세 칸이 열리고, 닫기를 누르면 닫힌다', (tester) async {
    final (api, _) = await pumpJira(tester);
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    expect(find.byType(JiraDetailPane), findsOneWidget);
    expect(find.text('PW-1 설명'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('jira-detail-close')));
    await tester.pumpAndSettle();
    expect(find.byType(JiraDetailPane), findsNothing);
    expect(find.text('PW-1 설명'), findsNothing);

    // 같은 이슈를 다시 누르면 다시 열린다.
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    expect(find.byType(JiraDetailPane), findsOneWidget);
    expect(api.count('issue:PW-1'), 2);
  });

  testWidgets('상세를 닫으면 목록이 넓어진다', (tester) async {
    await pumpJira(tester);
    final closed = tester.getSize(find.byKey(const ValueKey('jira-row-PW-1'))).width;
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    final open = tester.getSize(find.byKey(const ValueKey('jira-row-PW-1'))).width;
    expect(open, lessThan(closed));
  });
}
