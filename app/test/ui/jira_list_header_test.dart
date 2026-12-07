// 목록 머리 줄 한 줄 정리 (2026-12-03, 사용자 "3줄씩 있으니까 별로"): 제목·개수 | 검색 · [필터 (n)] · {} · ↻,
// 켠 것만 둘째 줄 칩, [필터] 창에 빠른 보기 + 조건, {}로 JQL.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/jira_types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/ui/jira/jira_common.dart' show jiraTopRowHeight;
import 'package:pitwall_app/ui/jira/jira_list.dart' show JiraListPane;
import 'package:pitwall_app/ui/jira/jira_notices_pane.dart' show JiraNoticesPane;

import '../state/jira_fake.dart';
import 'jira_workspace_view_test.dart' show pumpJira;
import 'language_test.dart' show expectClean;

/// [필터] 창을 연다.
Future<void> openFilter(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('jira-filter')));
  await tester.pumpAndSettle();
}

/// 떠 있는 작은 창을 모두 닫는다 (바깥 누르기).
Future<void> closePopups(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
  }
}

double _midY(WidgetTester tester, String key) => tester.getCenter(find.byKey(ValueKey(key))).dy;

/// 머리 줄 오른쪽 끝 버튼 [key]가 대시보드 머리 줄과 같은 자리인지: 창 버튼 줄(36px) 세로 가운데, 칸 오른쪽 끝에서 8px.
void expectHeadEnd(WidgetTester tester, Finder pane, String key) {
  final box = tester.getRect(pane);
  final b = tester.getRect(find.byKey(ValueKey(key)));
  expect(b.center.dy - box.top, moreOrLessEquals(jiraTopRowHeight / 2, epsilon: 0.5), reason: '$key 세로 가운데');
  expect(box.right - b.right, moreOrLessEquals(8, epsilon: 0.5), reason: '$key 오른쪽 여백');
}

void main() {
  tearDown(() => setLanguage(AppLanguage.ko));

  testWidgets('아무것도 켜지 않으면 머리 줄은 한 줄: 검색 · 필터 · {} · ↻, 배지 없음', (tester) async {
    await pumpJira(tester);
    final y = _midY(tester, 'jira-filter');
    for (final k in ['jira-search', 'jira-jql-toggle', 'jira-refresh', 'jira-list-sub']) {
      expect((_midY(tester, k) - y).abs() < 4, isTrue, reason: '$k가 같은 줄');
    }
    expect(find.byKey(const ValueKey('jira-active-row')), findsNothing);
    expect(find.byKey(const ValueKey('jira-filter-count')), findsNothing);
    expect(find.byKey(const ValueKey('jira-quick-overdue')), findsNothing, reason: '빠른 보기는 필터 창 안');
    expect(find.byKey(const ValueKey('jira-chip-project')), findsNothing, reason: '조건도 필터 창 안');
    expect(find.text('기본'), findsNothing);
  });

  testWidgets('↻·알림 버튼은 대시보드처럼 첫 줄 세로 가운데, 오른쪽 끝에서 8px', (tester) async {
    await pumpJira(tester);
    expectHeadEnd(tester, find.byType(JiraListPane), 'jira-refresh');
    await tester.tap(find.byKey(const ValueKey('jira-nav-notices')));
    await tester.pumpAndSettle();
    expectHeadEnd(tester, find.byType(JiraNoticesPane), 'jira-clear-all');
  });

  testWidgets('내 목록: 필터 창 상태는 할 일·진행 중 체크, 완료를 체크하면 완료도 받고 모두 지우기는 처음으로', (tester) async {
    final (api, _) = await pumpJira(tester);
    expect(api.searches.last.$1, contains('statusCategory in ("To Do", "In Progress")'));
    await openFilter(tester);
    expect(
      find.descendant(of: find.byKey(const ValueKey('jira-chip-status')), matching: find.text('${ko.jiraCatTodo}, ${ko.jiraCatProgress}')),
      findsOneWidget,
      reason: '숨은 조건 없이 필터 창에 보인다',
    );
    await tester.tap(find.byKey(const ValueKey('jira-chip-status')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-opt-cat:done')));
    await tester.pumpAndSettle();
    await closePopups(tester);
    await tester.pump(const Duration(milliseconds: 400));
    expect(api.searches.last.$1, contains('statusCategory in ("To Do", "In Progress", "Done")'));
    expect(find.descendant(of: find.byKey(const ValueKey('jira-filter-count')), matching: find.text('1')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('jira-clear-all')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-filter-count')), findsNothing);
    expect(api.searches.last.$1, contains('statusCategory in ("To Do", "In Progress")'));
    expect(api.searches.last.$1, isNot(contains('Done')));
  });

  testWidgets('필터 창: 빠른 보기 칩과 조건 여섯 줄', (tester) async {
    await pumpJira(tester);
    await openFilter(tester);
    expect(find.text(ko.jiraQuickViews), findsOneWidget);
    expect(find.text(ko.jiraConditions), findsOneWidget);
    for (final q in ['overdue', 'stale', 'sprint', 'stalled', 'unassigned', 'recent']) {
      expect(find.byKey(ValueKey('jira-quick-$q')), findsOneWidget, reason: q);
    }
    for (final c in ['project', 'status', 'type', 'priority', 'people', 'updated']) {
      expect(find.byKey(ValueKey('jira-chip-$c')), findsOneWidget, reason: c);
    }
    expectClean(tester);
  });

  testWidgets('켜면 배지 수와 둘째 줄 칩, ×는 그것만 끄고 모두 지우기는 줄을 없앤다', (tester) async {
    final (api, _) = await pumpJira(tester);
    await openFilter(tester);
    await tester.tap(find.byKey(const ValueKey('jira-quick-overdue')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-chip-project')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-opt-PW')));
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-chip-status')), findsOneWidget, reason: '필터 창은 그대로');
    await tester.tap(find.byKey(const ValueKey('jira-chip-status')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-opt-cat:done')));
    await tester.pumpAndSettle();
    await closePopups(tester);
    await tester.pump(const Duration(milliseconds: 400));
    final jql = api.searches.last.$1;
    expect(jql, contains('project in ("PW")'));
    expect(jql, contains('duedate < now()'));

    expect(find.descendant(of: find.byKey(const ValueKey('jira-filter-count')), matching: find.text('3')), findsOneWidget);
    expect(find.byKey(const ValueKey('jira-active-row')), findsOneWidget);
    expect(find.byKey(const ValueKey('jira-active-quick-overdue')), findsOneWidget);
    expect(find.text('${ko.jiraChipProject}: PW'), findsOneWidget);
    expect(find.text('${ko.jiraChipStatus}: ${ko.jiraCatTodo}, ${ko.jiraCatProgress}, ${ko.jiraCatDone}'), findsOneWidget);
    expect(_midY(tester, 'jira-active-row') > _midY(tester, 'jira-filter'), isTrue);

    await tester.tap(find.byKey(const ValueKey('jira-active-project-clear')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-active-project')), findsNothing);
    expect(find.byKey(const ValueKey('jira-active-quick-overdue')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('jira-filter-count')), matching: find.text('2')), findsOneWidget);
    expect(api.searches.last.$1, isNot(contains('project in')));

    await tester.tap(find.byKey(const ValueKey('jira-clear-all')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-active-row')), findsNothing);
    expect(find.byKey(const ValueKey('jira-filter-count')), findsNothing);
    expect(api.searches.last.$1, isNot(contains('duedate')));
  });

  testWidgets('{}를 누르면 머리 줄이 JQL 입력칸으로 바뀌고, 다시 누르면 돌아온다', (tester) async {
    await pumpJira(tester);
    await tester.tap(find.byKey(const ValueKey('jira-jql-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-jql')), findsOneWidget);
    expect(find.byKey(const ValueKey('jira-search')), findsNothing);
    expect(find.byKey(const ValueKey('jira-filter')), findsNothing);
    expect((_midY(tester, 'jira-jql') - _midY(tester, 'jira-refresh')).abs() < 6, isTrue, reason: '같은 줄');
    final field = tester.widget<TextField>(find.descendant(of: find.byKey(const ValueKey('jira-jql')), matching: find.byType(TextField)));
    expect(field.controller!.text, 'assignee = currentUser() AND statusCategory in ("To Do", "In Progress") ORDER BY updated DESC');
    await tester.tap(find.byKey(const ValueKey('jira-jql-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-jql')), findsNothing);
    expect(find.byKey(const ValueKey('jira-filter')), findsOneWidget);
  });

  for (final size in const [Size(1280, 800), Size(900, 700)]) {
    for (final light in [false, true]) {
      for (final lang in AppLanguage.values) {
        testWidgets('머리 줄 넘치지 않는다 ${size.width.toInt()} ${light ? 'light' : 'dark'} ${lang.name}', (tester) async {
          setLanguage(lang);
          final api = FakeWorkspaceApi()..rows = [row('PW-1'), row('OPS-212', cat: JiraStatusCategory.todo)];
          await pumpJira(tester, api: api, size: size, light: light);
          expectClean(tester, reason: 'one row');
          await openFilter(tester);
          expectClean(tester, reason: 'popover');
          await tester.tap(find.byKey(const ValueKey('jira-quick-stale')));
          await tester.tap(find.byKey(const ValueKey('jira-quick-sprint')));
          await tester.tap(find.byKey(const ValueKey('jira-quick-unassigned')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('jira-chip-project')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('jira-opt-PW')));
          await closePopups(tester);
          await tester.pump(const Duration(milliseconds: 400));
          await tester.pumpAndSettle();
          expectClean(tester, reason: 'chips');
          await tester.tap(find.byKey(const ValueKey('jira-jql-toggle')));
          await tester.pumpAndSettle();
          expectClean(tester, reason: 'jql');
        });
      }
    }
  }
}
