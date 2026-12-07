// 내 할 일 화면과 세션 칩 (M6.5-J3, spec 2026-12-02-jira-easy §3·§6): 세 칸, 좁으면 탭, [표로 보기]와 [돌아가기],
// 카드 → 상세, 세션 칩(+N·누르면 열기·[시작]), 라이트/다크·한/영 넘침 없음.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/jira_types.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/en.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/state/jira_notices.dart';
import 'package:pitwall_app/ui/jira/jira_my_work.dart';
import 'package:pitwall_app/ui/jira/jira_session_chip.dart';

import '../state/jira_fake.dart';
import 'jira_workspace_view_test.dart' show pumpJira;
import 'language_test.dart' show expectClean;

/// 보드 대신 세션 목록을 주고, 연 세션을 기록한다.
class FakeSessions extends ChangeNotifier {
  FakeSessions(this.list);
  List<Session> list;
  final opened = <Session>[];

  JiraSessionSource get source => JiraSessionSource(changes: this, sessions: () => list, open: opened.add);

  void set(List<Session> next) {
    list = next;
    notifyListeners();
  }
}

Session sess(String id, String? branch, Status status) => Session(
  id: id,
  projectId: 'p1',
  workspace: 'w',
  branch: branch,
  origin: const ObservedOrigin(),
  status: status,
  currentActivity: null,
  lastPrompt: null,
  pending: null,
  stale: false,
  startedAt: null,
  updatedAt: null,
);

bool _inProgress(String jql) => jql.contains('statusCategory = "In Progress"');
bool _next(String jql) => jql.contains('statusCategory = "To Do"');

/// 지금 하는 중 PW-1, 다음 할 일 PW-3.
FakeWorkspaceApi myWorkApi() => FakeWorkspaceApi()
  ..onSearch = (jql, _) => JiraSearchPage(
    issues: _inProgress(jql)
        ? [row('PW-1')]
        : _next(jql)
        ? [row('PW-3', cat: JiraStatusCategory.todo, status: 'To Do')]
        : const [],
    total: 1,
  );

/// 세 칸이 나란히 보이는 크기 (가운데 800px).
const wide = Size(1600, 900);

void main() {
  tearDown(() => setLanguage(AppLanguage.ko));

  testWidgets('넓으면 세 칸: 칸마다 JQL 한 번, 숫자, 알림은 요청 없이 나를 기다림에', (tester) async {
    final notices = JiraNotices()..hasJira = true;
    final api = myWorkApi();
    await pumpJira(tester, api: api, notices: notices, size: wide, mine: false);
    expect(find.byKey(const ValueKey('jira-mywork-inProgress')), findsOneWidget);
    expect(find.byKey(const ValueKey('jira-mywork-waiting')), findsOneWidget);
    expect(find.byKey(const ValueKey('jira-mywork-next')), findsOneWidget);
    expect(find.byKey(const ValueKey('jira-mywork-tab-inProgress')), findsNothing);
    expect(api.count('search'), 2, reason: '멈춤 조건이 없으면 나를 기다림은 묻지 않는다');
    expect(find.byKey(const ValueKey('jira-card-PW-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('jira-card-PW-3')), findsOneWidget);
    expect(find.text(ko.jiraMwNextWhy), findsOneWidget);
    expect(find.byKey(const ValueKey('jira-mywork-table-waiting')), findsNothing, reason: '나를 기다림 JQL이 없다');
    notices.onNotice(
      JiraNotice(
        siteId: 's1',
        kind: JiraNoticeKind.mentioned,
        issueKey: 'PW-7',
        summary: 'PW-7 제목',
        actor: 'Kim',
        url: 'u',
        key: 'mentioned:PW-7:1',
        at: DateTime.now(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-card-PW-7')), findsOneWidget);
    expect(find.textContaining(ko.jiraMentionedBy('Kim')), findsOneWidget);
    expect(api.count('search'), 2);
  });

  testWidgets('↻는 머리 줄 오른쪽 끝에 붙는다', (tester) async {
    await pumpJira(tester, api: myWorkApi(), size: wide, mine: false);
    final pane = tester.getRect(find.byType(JiraMyWorkPane));
    final refresh = tester.getRect(find.byKey(const ValueKey('jira-mywork-refresh')));
    expect(refresh.right, greaterThan(pane.right - 20));
  });

  testWidgets('카드를 누르면 오른쪽에 상세', (tester) async {
    final api = myWorkApi();
    await pumpJira(tester, api: api, size: wide, mine: false);
    await tester.tap(find.byKey(const ValueKey('jira-card-PW-1')));
    await tester.pumpAndSettle();
    expect(api.count('issue:PW-1'), 1);
    expect(find.text('PW-1 설명'), findsOneWidget);
  });

  testWidgets('스프린트 없는 사이트: 다음 할 일 설명이 바뀐다', (tester) async {
    final api = FakeWorkspaceApi()
      ..onSearch = (jql, _) {
        if (jql.contains('openSprints()')) throw const ApiException(400, 'jql', {'error': 'jql'});
        return JiraSearchPage(issues: [row('PW-3')]);
      };
    await pumpJira(tester, api: api, size: wide, mine: false);
    expect(find.text(ko.jiraMwNextNoSprint), findsOneWidget);
    expect(find.byKey(const ValueKey('jira-card-PW-3')), findsWidgets);
  });

  testWidgets('[표로 보기]는 그 칸 JQL로 J2 목록을 열고 [돌아가기]로 돌아온다', (tester) async {
    final api = myWorkApi();
    await pumpJira(tester, api: api, size: wide, mine: false);
    await tester.tap(find.byKey(const ValueKey('jira-mywork-table-inProgress')));
    await tester.pumpAndSettle();
    expect(api.searches.last.$1, startsWith('assignee = currentUser() AND statusCategory = "In Progress"'));
    expect(find.byKey(const ValueKey('jira-row-PW-1')), findsOneWidget);
    expect(find.text(ko.jiraMwInProgress), findsOneWidget, reason: '목록 제목');
    final searches = api.count('search');
    await tester.tap(find.byKey(const ValueKey('jira-list-back')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-mywork-inProgress')), findsOneWidget);
    expect(api.count('search'), searches, reason: '이미 받은 내 할 일은 다시 받지 않는다');
    await tester.tap(find.byKey(const ValueKey('jira-nav-mine-assigned')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-list-back')), findsNothing, reason: '왼쪽에서 고른 목록에는 돌아가기가 없다');
  });

  testWidgets('설정의 멈춤 상태로 나를 기다림의 멈춘 이슈를 묻고, ↻는 설정을 다시 읽는다', (tester) async {
    final store = MemoryEasyStore(stalled: {'s1': ['3']});
    final api = myWorkApi();
    await pumpJira(tester, api: api, size: wide, mine: false, easyStore: store);
    expect(api.count('search'), 3);
    expect(api.searches.map((s) => s.$1), contains(contains('statusCategory != Done AND (status in (3))')));
    expect(find.byKey(const ValueKey('jira-mywork-table-waiting')), findsOneWidget);
    store.stalled = {
      's1': ['3', '4'],
    };
    await tester.tap(find.byKey(const ValueKey('jira-mywork-refresh')));
    await tester.pumpAndSettle();
    expect(api.searches.map((s) => s.$1), contains(contains('status in (3, 4)')));
  });

  testWidgets('760px보다 좁으면 위에 탭 세 개', (tester) async {
    final api = myWorkApi();
    await pumpJira(tester, api: api, mine: false, size: const Size(900, 800));
    expect(find.byKey(const ValueKey('jira-mywork-tab-inProgress')), findsOneWidget);
    expect(find.byKey(const ValueKey('jira-card-PW-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('jira-card-PW-3')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('jira-mywork-tab-next')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-card-PW-3')), findsOneWidget);
    expect(find.byKey(const ValueKey('jira-card-PW-1')), findsNothing);
  });

  testWidgets('세션 칩: 가장 급한 세션과 +N, 누르면 그 세션을 연다, 없으면 [시작]', (tester) async {
    final sessions = FakeSessions([
      sess('a', 'issue-PW-1-login', Status.working),
      sess('b', 'issue-pw-1', Status.needsPermission),
    ]);
    addTearDown(sessions.dispose);
    JiraIssueDetail? started;
    final api = myWorkApi();
    await pumpJira(tester, api: api, size: wide, mine: false, sessions: sessions.source, onStart: (d) => started = d);
    expect(find.text('issue-PW-1 · ${ko.navStatus(Status.needsPermission)}'), findsOneWidget);
    expect(find.text('+1'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('jira-session-PW-1')));
    expect(sessions.opened.single.id, 'b');
    // 세션 목록이 바뀌면 칩도 바뀐다 (요청 0번).
    final calls = api.calls.length;
    sessions.set([sess('a', 'issue-PW-1-login', Status.working)]);
    await tester.pumpAndSettle();
    expect(find.text('issue-PW-1 · ${ko.navStatus(Status.working)}'), findsOneWidget);
    expect(find.text('+1'), findsNothing);
    expect(api.calls.length, calls);
    // 세션이 없는 카드는 [시작]: 상세를 받아 J2 [worktree에서 시작]과 같이 넘긴다.
    await tester.tap(find.byKey(const ValueKey('jira-session-start-PW-3')));
    await tester.pumpAndSettle();
    expect(started?.row.key, 'PW-3');
  });

  testWidgets('상세 맨 위에 세션 줄, [세션 열기]', (tester) async {
    final sessions = FakeSessions([sess('a', 'issue-PW-1-login', Status.idle)]);
    addTearDown(sessions.dispose);
    await pumpJira(tester, api: myWorkApi(), size: wide, mine: false, sessions: sessions.source);
    await tester.tap(find.byKey(const ValueKey('jira-card-PW-1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-session-banner-PW-1')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('jira-session-open-PW-1')));
    expect(sessions.opened.single.id, 'a');
    await tester.tap(find.byKey(const ValueKey('jira-card-PW-3')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-session-banner-PW-3')), findsNothing);
  });

  for (final size in const [Size(1280, 800), Size(900, 700), wide]) {
    for (final light in [false, true]) {
      for (final lang in AppLanguage.values) {
        testWidgets('내 할 일 넘치지 않는다 ${size.width.toInt()} ${light ? 'light' : 'dark'} ${lang.name}', (tester) async {
          setLanguage(lang);
          final sessions = FakeSessions([sess('a', 'issue-PW-1-a-very-long-branch-name-for-testing', Status.needsPermission)]);
          addTearDown(sessions.dispose);
          final api = FakeWorkspaceApi()
            ..onSearch = (jql, _) => JiraSearchPage(
              issues: [
                row(
                  _inProgress(jql) ? 'PW-1' : 'OPS-212',
                  summary: 'A very long issue summary that should be cut off with an ellipsis in the card',
                  status: 'Waiting for customer review',
                  due: DateTime(2020),
                ),
              ],
              nextPageToken: 't',
            );
          await pumpJira(tester, api: api, size: size, light: light, mine: false, sessions: sessions.source, onStart: (_) {});
          expectClean(tester, reason: 'my work');
          expect(find.text(lang == AppLanguage.ko ? ko.jiraNavMyWork : en.jiraNavMyWork), findsWidgets);
          await tester.tap(find.byKey(const ValueKey('jira-card-PW-1')));
          await tester.pumpAndSettle();
          expectClean(tester, reason: 'detail');
        });
      }
    }
  }
}
