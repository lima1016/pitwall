// 팀 현황 화면 (M6.5-J3, spec 2026-12-02-jira-easy §7): 보드 고르기, 숫자 칸, 팀원별 진행, 먼저 챙길 이슈,
// too_many·스프린트 없음·오류·받는 중, 팀원 요약(요청 0번), 라이트/다크·한/영 넘침 없음.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/jira_types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/ui/jira/jira_team.dart';

import '../state/jira_fake.dart';
import 'jira_workspace_view_test.dart' show pumpJira;
import 'language_test.dart' show expectClean;

final richTeam = JiraTeam(
  scope: JiraTeamScope(
    kind: JiraTeamScopeKind.sprint,
    name: 'Sprint 24',
    start: DateTime(2026, 12, 2),
    end: DateTime(2026, 12, 13),
    jql: 'sprint = 7',
  ),
  total: 6,
  counts: const JiraTeamCounts(todo: 2, inProgress: 3, done: 1, stalled: 1, overdue: 1, unassigned: 1, stale: 1),
  stalledAvailable: true,
  people: [
    JiraTeamPerson(
      user: const JiraUser(id: 'kim', name: 'Kim with a really long display name for the table'),
      todo: 1,
      inProgress: 2,
      done: 1,
      stalled: 1,
      overdue: 1,
      issues: [
        row('PW-41', summary: 'Settings are lost after restart and this summary is long', due: DateTime(2020)),
        row('PW-42'),
        row('PW-43', cat: JiraStatusCategory.todo, status: 'To Do'),
        row('PW-44', cat: JiraStatusCategory.done, status: 'Done'),
      ],
    ),
    const JiraTeamPerson(user: JiraUser(id: 'lee', name: 'Lee'), todo: 1),
  ],
  attention: [
    JiraAttention(issue: row('PW-42'), reason: JiraAttentionReason.flagged),
    JiraAttention(issue: row('PW-41', due: DateTime(2020)), reason: JiraAttentionReason.overdue, days: 3),
    JiraAttention(issue: row('PW-29'), reason: JiraAttentionReason.unassigned),
    JiraAttention(issue: row('PW-12'), reason: JiraAttentionReason.stale, days: 16),
  ],
);

/// 보드 1을 고른 저장소로 열고 팀 보드를 누른다.
Future<FakeWorkspaceApi> openTeam(
  WidgetTester tester, {
  FakeWorkspaceApi? api,
  MemoryEasyStore? store,
  Size size = const Size(1280, 800),
  bool light = false,
  bool settle = true,
}) async {
  final a = api ?? (FakeWorkspaceApi()..team = richTeam);
  await pumpJira(tester, api: a, easyStore: store ?? MemoryEasyStore(boards: {'s1': [1]}), size: size, light: light, mine: false);
  await tester.tap(find.byKey(const ValueKey('jira-nav-team-1')));
  if (settle) await tester.pumpAndSettle();
  return a;
}

void main() {
  tearDown(() => setLanguage(AppLanguage.ko));

  testWidgets('[보드 고르기]: 보드 목록을 받아 고르면 메뉴에 생기고 저장된다, 5개까지', (tester) async {
    final store = MemoryEasyStore();
    final (api, _) = await pumpJira(tester, easyStore: store, mine: false);
    expect(api.count('boards'), 0, reason: '고른 보드가 없으면 보드 목록을 묻지 않는다');
    await tester.tap(find.byKey(const ValueKey('jira-nav-team-pick')));
    await tester.pumpAndSettle();
    expect(api.count('boards'), 1);
    expect(find.text('PW · ${ko.jiraTeamScrum}'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('jira-team-board-1')));
    await tester.pumpAndSettle();
    expect(store.boards, {
      's1': [1],
    });
    await tester.tap(find.byKey(const ValueKey('jira-team-pick-done')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-nav-team-1')), findsOneWidget);
    expect(find.text('PW 보드'), findsOneWidget);
    expect(api.count('team'), 0, reason: '보드를 누르기 전에는 세지 않는다');
  });

  testWidgets('보드 목록을 못 받으면 창 안 [다시 시도]로 다시 받는다', (tester) async {
    final api = FakeWorkspaceApi()..boardsError = const ApiException(500, 'jira_down');
    await pumpJira(tester, api: api, easyStore: MemoryEasyStore(), mine: false);
    await tester.tap(find.byKey(const ValueKey('jira-nav-team-pick')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-team-boards-retry')), findsOneWidget);
    api.boardsError = null;
    await tester.tap(find.byKey(const ValueKey('jira-team-boards-retry')));
    await tester.pumpAndSettle();
    expect(api.count('boards'), 2);
    expect(find.byKey(const ValueKey('jira-team-board-1')), findsOneWidget);
  });

  testWidgets('[보드 고르기]: 5개가 찼으면 더 고를 수 없다', (tester) async {
    final store = MemoryEasyStore(
      boards: {
        's1': [11, 12, 13, 14, 15],
      },
    );
    await pumpJira(tester, easyStore: store, mine: false);
    await tester.tap(find.byKey(const ValueKey('jira-nav-team-pick')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-team-board-2')));
    await tester.pumpAndSettle();
    expect(store.boards['s1'], [11, 12, 13, 14, 15]);
  });

  testWidgets('메뉴의 보드 [×]로 바로 빼고 저장한다, 보던 보드면 내 할 일로 돌아간다', (tester) async {
    final store = MemoryEasyStore(
      boards: {
        's1': [1, 2],
      },
    );
    await openTeam(tester, store: store);
    expect(find.byKey(const ValueKey('jira-team')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('jira-team-remove-2')));
    await tester.pumpAndSettle();
    expect(store.boards['s1'], [1]);
    expect(find.byKey(const ValueKey('jira-nav-team-2')), findsNothing);
    expect(find.byKey(const ValueKey('jira-team')), findsOneWidget, reason: '다른 보드를 빼면 보던 화면 그대로');
    await tester.tap(find.byKey(const ValueKey('jira-team-remove-1')));
    await tester.pumpAndSettle();
    expect(store.boards.containsKey('s1'), isFalse);
    expect(find.byKey(const ValueKey('jira-nav-team-1')), findsNothing);
    expect(find.byKey(const ValueKey('jira-team')), findsNothing, reason: '뺀 보드 화면이 남지 않는다');
    expect(find.byKey(const ValueKey('jira-mywork-refresh')), findsOneWidget);
  });

  testWidgets('[보드 고르기]에서 보던 보드를 풀어도 내 할 일로 돌아간다', (tester) async {
    await openTeam(tester);
    await tester.tap(find.byKey(const ValueKey('jira-nav-team-pick')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-team-board-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-team-pick-done')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-team')), findsNothing);
    expect(find.byKey(const ValueKey('jira-mywork-refresh')), findsOneWidget);
  });

  testWidgets('보드를 누르면 한 번 센다: 범위·숫자 칸·팀원·먼저 챙길 이슈, 멈춤 상태를 함께 보낸다', (tester) async {
    final api = await openTeam(
      tester,
      store: MemoryEasyStore(
        boards: {
          's1': [1],
        },
        stalled: {
          's1': ['3'],
        },
      ),
    );
    expect(api.teamRequests.single.$1, 1);
    expect(api.teamRequests.single.$2, ['3']);
    expect(find.textContaining('Sprint 24'), findsWidgets);
    expect(find.byKey(const ValueKey('jira-kpi-progress')), findsOneWidget);
    expect(find.byKey(const ValueKey('jira-kpi-stalled')), findsOneWidget);
    expect(find.byKey(const ValueKey('jira-team-person-kim')), findsOneWidget);
    expect(find.text(ko.jiraTagFlagged), findsOneWidget);
    expect(find.text(ko.jiraTagOverdue(3)), findsOneWidget);
    expect(find.text(ko.jiraTagStale(16)), findsOneWidget);
    expect(find.text(ko.jiraTeamCounted(6)), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('jira-team-refresh')));
    await tester.pumpAndSettle();
    expect(api.count('team'), 2, reason: '↻');
  });

  testWidgets('↻는 머리 줄 오른쪽 끝에 붙는다', (tester) async {
    await openTeam(tester);
    final pane = tester.getRect(find.byType(JiraTeamPane));
    final refresh = tester.getRect(find.byKey(const ValueKey('jira-team-refresh')));
    expect(refresh.right, greaterThan(pane.right - 20));
  });

  testWidgets('↻는 설정의 멈춤 상태를 다시 읽고 센다', (tester) async {
    final store = MemoryEasyStore(
      boards: {
        's1': [1],
      },
    );
    final api = await openTeam(tester, store: store);
    expect(api.teamRequests.last.$2, isEmpty);
    store.stalled = {
      's1': ['3'],
    };
    await tester.tap(find.byKey(const ValueKey('jira-team-refresh')));
    await tester.pumpAndSettle();
    expect(api.teamRequests.last.$2, ['3']);
  });

  testWidgets('멈춤 조건이 없으면 멈춘 이슈 칸·열을 숨긴다', (tester) async {
    final api = FakeWorkspaceApi()
      ..team = JiraTeam(
        scope: const JiraTeamScope(kind: JiraTeamScopeKind.boardFilter, name: 'Ops'),
        total: 1,
        counts: const JiraTeamCounts(todo: 1),
        stalledAvailable: false,
        people: [JiraTeamPerson(user: const JiraUser(id: 'kim', name: 'Kim'), todo: 1, issues: [row('OPS-1')])],
      );
    await openTeam(tester, api: api);
    expect(find.byKey(const ValueKey('jira-kpi-stalled')), findsNothing);
    expect(find.text(ko.jiraTeamColStalled), findsNothing);
    expect(find.textContaining(ko.jiraTeamBoardFilter), findsOneWidget);
    expect(find.text(ko.jiraTeamNoAttention), findsOneWidget);
  });

  testWidgets('범위가 넓으면 too_many 안내, 스프린트가 없으면 안내, 오류는 다시 시도', (tester) async {
    final api = FakeWorkspaceApi()..teamError = const ApiException(422, 'too_many');
    await openTeam(tester, api: api);
    expect(find.byKey(const ValueKey('jira-team-too-many')), findsOneWidget);
    expect(find.text(ko.jiraErrTooMany), findsOneWidget);

    api.teamError = const ApiException(404, 'no_active_sprint');
    await tester.tap(find.byKey(const ValueKey('jira-team-refresh')));
    await tester.pumpAndSettle();
    expect(find.text(ko.jiraErrNoActiveSprint), findsOneWidget);

    api.teamError = const ApiException(500, 'jira_down');
    await tester.tap(find.byKey(const ValueKey('jira-team-refresh')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-team-error')), findsOneWidget);
    api.teamError = null;
    api.team = richTeam;
    await tester.tap(find.text(ko.jiraRetry));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-kpi-progress')), findsOneWidget);
  });

  testWidgets('받는 중에는 진행 표시', (tester) async {
    final api = FakeWorkspaceApi();
    final pending = Completer<JiraTeam>();
    api.pendingTeams.add(pending);
    await openTeam(tester, api: api, settle: false);
    await tester.pump();
    expect(find.byKey(const ValueKey('jira-team-loading')), findsOneWidget);
    pending.complete(richTeam);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-team-loading')), findsNothing);
  });

  testWidgets('팀원을 누르면 오른쪽에 요약 (요청 0번), 이슈를 누르면 상세', (tester) async {
    final api = await openTeam(tester);
    final calls = api.calls.length;
    await tester.tap(find.byKey(const ValueKey('jira-team-person-kim')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-person')), findsOneWidget);
    expect(api.calls.length, calls);
    expect(find.text(ko.jiraPersonFirst), findsOneWidget);
    // 먼저 챙길 것: 플래그(PW-42)·기한 지남(PW-41). 완료는 접혀 있다.
    expect(find.byKey(const ValueKey('jira-person-issue-PW-41')), findsOneWidget);
    expect(find.byKey(const ValueKey('jira-person-issue-PW-42')), findsOneWidget);
    expect(find.byKey(const ValueKey('jira-person-issue-PW-44')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('jira-person-show-done')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-person-issue-PW-44')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('jira-person-issue-PW-43')));
    await tester.pumpAndSettle();
    expect(api.count('issue:PW-43'), 1);
    expect(find.byKey(const ValueKey('jira-person')), findsNothing);
    expect(find.text('PW-43 설명'), findsOneWidget);
  });

  testWidgets('숫자 칸을 누르면 범위 JQL에 조건을 붙여 목록을 열고, [돌아가기]로 팀 현황', (tester) async {
    final api = await openTeam(tester, store: MemoryEasyStore(boards: {'s1': [1]}, stalled: {'s1': ['3']}));
    final cases = {
      'overdue': '(sprint = 7) AND duedate < now() AND statusCategory != Done',
      'unassigned': '(sprint = 7) AND assignee is EMPTY AND statusCategory != Done',
      'stale': '(sprint = 7) AND statusCategory = "In Progress" AND updated < -14d',
      'stalled': '(sprint = 7) AND status in (3)',
    };
    for (final MapEntry(key: id, value: jql) in cases.entries) {
      await tester.tap(find.byKey(ValueKey('jira-kpi-$id')));
      await tester.pumpAndSettle();
      expect(api.searches.last.$1, startsWith(jql), reason: id);
      await tester.tap(find.byKey(const ValueKey('jira-list-back')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('jira-team')), findsOneWidget, reason: id);
    }
  });

  testWidgets('범위 JQL이 없으면(예전 서버) 숫자 칸을 눌러도 목록을 열지 않는다', (tester) async {
    final api = FakeWorkspaceApi()
      ..team = JiraTeam(
        scope: const JiraTeamScope(kind: JiraTeamScopeKind.sprint, name: 'S'),
        total: 1,
        counts: const JiraTeamCounts(overdue: 1),
        stalledAvailable: false,
        people: const [],
        attention: const [],
      );
    await openTeam(tester, api: api);
    final before = api.count('search');
    await tester.tap(find.byKey(const ValueKey('jira-kpi-overdue')));
    await tester.pumpAndSettle();
    expect(api.count('search'), before);
    expect(find.byKey(const ValueKey('jira-team')), findsOneWidget);
  });

  testWidgets('팀원 요약의 [목록으로 보기]: assignee를 따옴표로 붙여 목록을 연다', (tester) async {
    final api = await openTeam(tester);
    await tester.tap(find.byKey(const ValueKey('jira-team-person-kim')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-person-list')));
    await tester.pumpAndSettle();
    expect(api.searches.last.$1, startsWith('(sprint = 7) AND assignee = "kim"'));
    expect(find.byKey(const ValueKey('jira-list-back')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('jira-list-back')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-team')), findsOneWidget);
  });

  testWidgets('먼저 챙길 이슈를 누르면 오른쪽에 상세', (tester) async {
    final api = await openTeam(tester);
    await tester.tap(find.byKey(const ValueKey('jira-team-att-PW-29')));
    await tester.pumpAndSettle();
    expect(api.count('issue:PW-29'), 1);
  });

  for (final size in const [Size(1280, 800), Size(900, 700), Size(1800, 900)]) {
    for (final light in [false, true]) {
      for (final lang in AppLanguage.values) {
        testWidgets('팀 현황 넘치지 않는다 ${size.width.toInt()} ${light ? 'light' : 'dark'} ${lang.name}', (tester) async {
          setLanguage(lang);
          await openTeam(tester, size: size, light: light);
          expectClean(tester, reason: 'team');
          await tester.tap(find.byKey(const ValueKey('jira-team-person-kim')));
          await tester.pumpAndSettle();
          expectClean(tester, reason: 'person');
          await tester.tap(find.byKey(const ValueKey('jira-nav-team-pick')));
          await tester.pumpAndSettle();
          expectClean(tester, reason: 'picker');
        });
      }
    }
  }
}
