// 오른쪽 [Jira] 탭 (DESIGN.md M6.5-J2, spec §5.8): 브랜치 → 이슈 카드, 맞지 않으면 카드 없음,
// 펼칠 때 한 번만 받기, 누르면 큰 화면을 그 이슈로.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/jira_types.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/state/jira_notices.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/jira/jira_session_tab.dart';

import '../state/jira_fake.dart';
import 'language_test.dart' show expectClean;

class _Host extends StatefulWidget {
  const _Host({required this.api, required this.jira, required this.branch, required this.opened});
  final FakeWorkspaceApi api;
  final JiraNotices jira;
  final ValueNotifier<String?> branch;
  final List<JiraOpenRequest> opened;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: widget.branch,
    builder: (context, b, _) => Align(
      alignment: Alignment.topRight,
      child: SizedBox(
        width: 300,
        height: 560,
        child: JiraSessionTab(api: widget.api, jira: widget.jira, branch: b, onOpen: widget.opened.add),
      ),
    ),
  );
}

Future<(FakeWorkspaceApi, List<JiraOpenRequest>, ValueNotifier<String?>)> pump(
  WidgetTester tester, {
  String? branch,
  FakeWorkspaceApi? api,
  bool light = false,
}) async {
  final a = api ?? FakeWorkspaceApi();
  final opened = <JiraOpenRequest>[];
  final b = ValueNotifier<String?>(branch);
  addTearDown(b.dispose);
  final jira = JiraNotices()..hasJira = true;
  await tester.pumpWidget(
    MaterialApp(
      theme: themeFor(light ? Palette.light : Palette.dark),
      home: Scaffold(body: _Host(api: a, jira: jira, branch: b, opened: opened)),
    ),
  );
  await tester.pumpAndSettle();
  return (a, opened, b);
}

void main() {
  test('브랜치 이름에서 이슈 키', () {
    expect(issueKeyFromBranch('issue-PW-45-login-empty-list'), 'PW-45');
    expect(issueKeyFromBranch('issue-OPS_2-7'), 'OPS_2-7');
    expect(issueKeyFromBranch('feat/issue-PW-45'), isNull);
    expect(issueKeyFromBranch('issue-pw-45'), isNull);
    expect(issueKeyFromBranch(null), isNull);
  });

  testWidgets('브랜치가 맞으면 이슈 카드, 누르면 큰 화면을 그 이슈로', (tester) async {
    final (api, opened, _) = await pump(tester, branch: 'issue-PW-45-login');
    expect(find.byKey(const ValueKey('jira-session-issue')), findsOneWidget);
    expect(find.text('PW-45 제목'), findsOneWidget);
    expect(api.count('issue:PW-45'), 1);
    expect(api.searches.single.$1, jiraMyInProgressJql);
    await tester.tap(find.byKey(const ValueKey('jira-session-issue')));
    expect((opened.single.siteId, opened.single.issueKey, opened.single.notices), ('s1', 'PW-45', false));
    await tester.tap(find.byKey(const ValueKey('jira-mini-mine-PW-2')));
    expect(opened.last.issueKey, 'PW-2');
    await tester.tap(find.byKey(const ValueKey('jira-see-all')));
    expect(opened.last.issueKey, isNull);
  });

  testWidgets('브랜치가 맞지 않으면 카드가 없고 이슈를 묻지 않는다', (tester) async {
    final (api, _, _) = await pump(tester, branch: 'feat/sidebar');
    expect(find.byKey(const ValueKey('jira-session-issue')), findsNothing);
    expect(api.count('issue:'), 0);
    expect(find.byKey(const ValueKey('jira-mini-mine-PW-1')), findsOneWidget);
  });

  testWidgets('펼칠 때 한 번만 받고, 다시 그려도 묻지 않는다. 세션이 바뀌면 다시 받는다', (tester) async {
    final (api, _, branch) = await pump(tester, branch: 'issue-PW-45-x');
    final before = api.calls.length;
    await tester.pump(const Duration(minutes: 10));
    expect(api.calls.length, before, reason: '주기적으로 묻지 않는다');
    branch.value = 'issue-PW-46-y';
    await tester.pumpAndSettle();
    expect(api.count('issue:PW-46'), 1);
    expect(api.count('search'), 2);
  });

  testWidgets('사이트가 여럿이면 값 목록의 프로젝트 키로 사이트를 고른다', (tester) async {
    final api = FakeWorkspaceApi(sites: [
      site1,
      const JiraSite(siteId: 's2', cloud: false, baseUrl: 'https://jira.corp'),
    ])..fields = const JiraFields(projects: [JiraProject(key: 'OPS', name: 'ops')]);
    final (_, opened, _) = await pump(tester, branch: 'issue-PW-45-x', api: api);
    await tester.tap(find.byKey(const ValueKey('jira-session-issue')));
    expect(opened.single.siteId, 's1', reason: '못 찾으면 첫 사이트');
    expect(api.count('fields'), 2);
  });

  for (final light in [false, true]) {
    for (final lang in AppLanguage.values) {
      testWidgets('넘치지 않는다 ${light ? 'light' : 'dark'} ${lang.name}', (tester) async {
        setLanguage(lang);
        final api = FakeWorkspaceApi()
          ..rows = [row('PW-1', summary: 'A very long summary that keeps going', status: 'Waiting for customer review')]
          ..details = {'PW-45': detailOf('PW-45')};
        await pump(tester, branch: 'issue-PW-45-x', api: api, light: light);
        expectClean(tester);
      });
    }
  }
}
