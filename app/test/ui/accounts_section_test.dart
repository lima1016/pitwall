// 설정 → 연결된 계정 (DESIGN.md M6.5, spec 6장). 가짜 API로 화면 동작만 본다.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/accounts_types.dart';
import 'package:pitwall_app/api/client.dart' show ApiException;
import 'package:pitwall_app/api/jira_types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/accounts_section.dart';
import 'package:pitwall_app/ui/common.dart' show PwButton;

import '../state/jira_fake.dart';

class FakeAccountsApi implements AccountsApi {
  FakeAccountsApi({this.github, List<ConnectedAccount>? accounts, this.addError})
    : list = [...?accounts];

  GithubStatus? github;
  GithubStatus nextGithub = const GithubStatus(GithubState.loggedOut);
  final List<ConnectedAccount> list;
  String? addError;
  int githubChecks = 0;
  int loads = 0;
  final List<String> removed = [];
  String? lastToken;
  String? lastBaseUrl;
  JiraKind? lastKind;

  @override
  Future<AccountsOverview> accounts() async {
    loads++;
    return AccountsOverview(github: github, accounts: [...list]);
  }

  @override
  Future<GithubStatus> checkGithub() async {
    githubChecks++;
    return github = nextGithub;
  }

  @override
  Future<ConnectedAccount> addAccount({
    required AccountProvider provider,
    JiraKind? kind,
    required String baseUrl,
    String? email,
    required String token,
    String? label,
    bool allowInsecure = false,
  }) async {
    lastToken = token;
    lastBaseUrl = baseUrl;
    lastKind = kind;
    if (addError != null) throw ApiException(422, addError, {'error': addError});
    final a = ConnectedAccount(
      id: 'n${list.length}',
      provider: provider,
      kind: kind,
      baseUrl: baseUrl,
      login: 'kim',
      allowInsecure: allowInsecure,
      status: AccountCheck.ok,
    );
    list.add(a);
    return a;
  }

  @override
  Future<ConnectedAccount> checkAccount(String id, {bool ifStale = false}) async => list.firstWhere((a) => a.id == id);

  @override
  Future<ConnectedAccount> replaceToken(String id, String token) async => list.firstWhere((a) => a.id == id);

  @override
  Future<void> removeAccount(String id) async {
    removed.add(id);
    list.removeWhere((a) => a.id == id);
  }
}

Future<void> pumpSection(WidgetTester tester, AccountsApi? api) async {
  tester.view.physicalSize = const Size(900, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: themeFor(Palette.dark),
      home: Scaffold(body: SingleChildScrollView(child: AccountsSection(api: api))),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('서버가 없으면 안내만', (tester) async {
    await pumpSection(tester, null);
    expect(find.text(ko.accNoServer), findsOneWidget);
  });

  testWidgets('GitHub: 캐시가 없을 때만 gh를 한 번 확인하고 세 상태 문구를 보인다', (tester) async {
    final api = FakeAccountsApi()..nextGithub = const GithubStatus(GithubState.notInstalled);
    await pumpSection(tester, api);
    expect(api.githubChecks, 1);
    expect(find.text(ko.accGhMissing), findsOneWidget);

    api.nextGithub = const GithubStatus(GithubState.loggedOut);
    await tester.tap(find.byKey(const ValueKey('github-recheck')));
    await tester.pumpAndSettle();
    expect(find.text(ko.accGhLoggedOut), findsOneWidget);

    api.nextGithub = const GithubStatus(GithubState.hosts, [GhHost(host: 'github.com', login: 'octo', ok: true)]);
    await tester.tap(find.byKey(const ValueKey('github-recheck')));
    await tester.pumpAndSettle();
    expect(find.text('@octo (github.com)'), findsOneWidget);
    expect(api.githubChecks, 3);
  });

  testWidgets('GitHub 캐시가 있으면 열 때 gh를 실행하지 않는다', (tester) async {
    final api = FakeAccountsApi(github: const GithubStatus(GithubState.loggedOut));
    await pumpSection(tester, api);
    expect(api.githubChecks, 0);
  });

  testWidgets('추가 실패: 문구를 보이고 토큰은 가린 채 남긴다 (orca)', (tester) async {
    final api = FakeAccountsApi(github: const GithubStatus(GithubState.loggedOut), addError: 'unreachable');
    await pumpSection(tester, api);
    await tester.tap(find.byKey(const ValueKey('account-add-gitlab')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('account-url')), 'https://gitlab.corp');
    await tester.enterText(find.byKey(const ValueKey('account-token')), 'glpat-secret');
    await tester.pump(); // [연결]은 칸이 다 찬 뒤에 켜진다
    await tester.tap(find.byKey(const ValueKey('account-connect')));
    await tester.pumpAndSettle();
    expect(api.lastToken, 'glpat-secret');
    expect(find.text(ko.accCheckMessage(AccountCheck.unreachable)), findsOneWidget);
    final field = tester.widget<TextField>(
      find.descendant(of: find.byKey(const ValueKey('account-token')), matching: find.byType(TextField)),
    );
    expect(field.controller!.text, 'glpat-secret', reason: '주소만 고쳐 다시 누를 수 있다');
    expect(field.obscureText, isTrue);

    await tester.enterText(find.byKey(const ValueKey('account-url')), 'https://gitlab.corp2');
    await tester.pump();
    expect(find.text(ko.accCheckMessage(AccountCheck.unreachable)), findsNothing, reason: '고치기 시작하면 문구를 지운다');
  });

  testWidgets('주소와 토큰이 비어 있으면 [연결]이 꺼져 있다', (tester) async {
    final api = FakeAccountsApi(github: const GithubStatus(GithubState.loggedOut));
    await pumpSection(tester, api);
    await tester.tap(find.byKey(const ValueKey('account-add-gitlab')));
    await tester.pumpAndSettle();
    PwButton connect() => tester.widget<PwButton>(find.byKey(const ValueKey('account-connect')));
    expect(connect().onPressed, isNull);
    await tester.enterText(find.byKey(const ValueKey('account-url')), 'gitlab.corp');
    await tester.pump();
    expect(connect().onPressed, isNull);
    await tester.enterText(find.byKey(const ValueKey('account-token')), 'pat');
    await tester.pump();
    expect(connect().onPressed, isNotNull);
  });

  testWidgets('https://가 빠지면 붙여 보내고, atlassian.net 주소는 Jira Cloud로 고른다', (tester) async {
    final api = FakeAccountsApi(github: const GithubStatus(GithubState.loggedOut));
    await pumpSection(tester, api);
    await tester.tap(find.byKey(const ValueKey('account-add-jira')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('account-url')), 'corp.atlassian.net/');
    await tester.pump();
    expect(find.byKey(const ValueKey('account-email')), findsOneWidget, reason: 'Cloud 칸(이메일)이 보인다');
    await tester.enterText(find.byKey(const ValueKey('account-email')), 'kim@corp.com');
    await tester.enterText(find.byKey(const ValueKey('account-token')), 'tok');
    await tester.pump(); // [연결]은 칸이 다 찬 뒤에 켜진다
    await tester.tap(find.byKey(const ValueKey('account-connect')));
    await tester.pumpAndSettle();
    expect(api.lastBaseUrl, 'https://corp.atlassian.net/');
    expect(api.lastKind, JiraKind.cloud);
  });

  testWidgets('입력 중에는 바깥을 눌러도 창이 닫히지 않는다', (tester) async {
    final api = FakeAccountsApi(github: const GithubStatus(GithubState.loggedOut));
    await pumpSection(tester, api);
    await tester.tap(find.byKey(const ValueKey('account-add-gitlab')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('account-token')), 'pat');
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('account-connect')), findsOneWidget);
  });

  testWidgets('추가 성공: 창이 닫히고 목록에 보인다', (tester) async {
    final api = FakeAccountsApi(github: const GithubStatus(GithubState.loggedOut));
    await pumpSection(tester, api);
    expect(find.text(ko.accNone), findsNWidgets(2));
    await tester.tap(find.byKey(const ValueKey('account-add-jira')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('account-url')), 'https://jira.corp');
    await tester.enterText(find.byKey(const ValueKey('account-token')), 'pat');
    await tester.pump(); // [연결]은 칸이 다 찬 뒤에 켜진다
    await tester.tap(find.byKey(const ValueKey('account-connect')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('account-connect')), findsNothing);
    expect(find.textContaining('jira.corp  ·  kim  ·  Server'), findsOneWidget);
  });

  testWidgets('http 주소일 때만 "암호화 안 된 연결 허용"이 보인다', (tester) async {
    final api = FakeAccountsApi(github: const GithubStatus(GithubState.loggedOut));
    await pumpSection(tester, api);
    await tester.tap(find.byKey(const ValueKey('account-add-gitlab')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('account-url')), 'https://git.local');
    await tester.pump();
    expect(find.byKey(const ValueKey('account-insecure')), findsNothing);
    await tester.enterText(find.byKey(const ValueKey('account-url')), 'http://git.local');
    await tester.pump();
    expect(find.byKey(const ValueKey('account-insecure')), findsOneWidget);
  });

  testWidgets('연결 해제는 확인 창에서 눌러야 1건', (tester) async {
    final api = FakeAccountsApi(
      github: const GithubStatus(GithubState.loggedOut),
      accounts: [
        const ConnectedAccount(
          id: 'g1',
          provider: AccountProvider.gitlab,
          baseUrl: 'https://gitlab.corp',
          login: 'kim',
          status: AccountCheck.ok,
        ),
      ],
    );
    await pumpSection(tester, api);
    await tester.tap(find.byTooltip(ko.accDisconnect));
    await tester.pumpAndSettle();
    expect(api.removed, isEmpty);
    await tester.tap(find.byKey(const ValueKey('confirm-ok')));
    await tester.pumpAndSettle();
    expect(api.removed, ['g1']);
    expect(find.text(ko.accNone), findsNWidgets(2));
  });

  testWidgets('토큰이 만료된 계정에만 [토큰 바꾸기]', (tester) async {
    final api = FakeAccountsApi(
      github: const GithubStatus(GithubState.loggedOut),
      accounts: [
        const ConnectedAccount(id: 'g1', provider: AccountProvider.gitlab, baseUrl: 'https://a', status: AccountCheck.ok),
        const ConnectedAccount(
          id: 'g2',
          provider: AccountProvider.gitlab,
          baseUrl: 'https://b',
          status: AccountCheck.unauthorized,
        ),
      ],
    );
    await pumpSection(tester, api);
    expect(find.byTooltip(ko.accReplaceToken), findsOneWidget);
    expect(find.text(ko.accCheckMessage(AccountCheck.unauthorized)), findsOneWidget);
  });

  testWidgets('서버에 다시 붙어 API가 바뀌면 새 API로 다시 읽는다', (tester) async {
    final a = FakeAccountsApi(github: const GithubStatus(GithubState.loggedOut));
    final b = FakeAccountsApi(github: const GithubStatus(GithubState.loggedOut));
    await pumpSection(tester, a);
    await pumpSection(tester, b);
    expect(a.loads, 1);
    expect(b.loads, 1);
  });

  testWidgets('Jira Cloud는 표시 이름을 보인다', (tester) async {
    final api = FakeAccountsApi(
      github: const GithubStatus(GithubState.loggedOut),
      accounts: [
        const ConnectedAccount(
          id: 'j1',
          provider: AccountProvider.jira,
          kind: JiraKind.cloud,
          baseUrl: 'https://x.atlassian.net',
          login: '557058:abc',
          displayName: 'Kim',
          status: AccountCheck.ok,
        ),
      ],
    );
    await pumpSection(tester, api);
    expect(find.textContaining('x.atlassian.net  ·  Kim  ·  Cloud'), findsOneWidget);
  });

  testWidgets('Jira 사이트 "멈춤으로 볼 상태": 상태 값(완료 제외)에서 골라 사이트별로 저장한다', (tester) async {
    final api = FakeAccountsApi(
      github: const GithubStatus(GithubState.loggedOut),
      accounts: const [
        ConnectedAccount(id: 's1', provider: AccountProvider.jira, kind: JiraKind.cloud, baseUrl: 'https://acme.atlassian.net', status: AccountCheck.ok),
      ],
    );
    final jira = FakeWorkspaceApi()
      ..fields = const JiraFields(
        statuses: [
          JiraStatusValue(id: '3', name: 'Blocked', category: JiraStatusCategory.inProgress),
          JiraStatusValue(id: '10001', name: 'Waiting', category: JiraStatusCategory.todo),
          JiraStatusValue(id: '5', name: 'Done', category: JiraStatusCategory.done),
        ],
      );
    final store = MemoryEasyStore(stalled: {'other': ['9']});
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: themeFor(Palette.dark),
        home: Scaffold(
          body: SingleChildScrollView(child: AccountsSection(api: api, jiraApi: jira, jiraStore: store)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(jira.count('fields'), 0, reason: '열기 전에는 묻지 않는다');
    await tester.tap(find.byKey(const ValueKey('account-stalled-s1')));
    await tester.pumpAndSettle();
    expect(jira.count('fields'), 1);
    expect(find.byKey(const ValueKey('jira-stalled-5')), findsNothing, reason: '완료 범주는 고를 수 없다');
    await tester.tap(find.byKey(const ValueKey('jira-stalled-10001')));
    await tester.tap(find.byKey(const ValueKey('jira-stalled-3')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('jira-stalled-save')));
    await tester.pumpAndSettle();
    expect(store.stalled, {
      'other': ['9'],
      's1': ['3', '10001'],
    });
    expect(find.textContaining(ko.jiraStalledCount(2)), findsOneWidget);
    // 다시 열면 고른 것이 체크되어 있고, 모두 끄고 저장하면 그 사이트만 지운다.
    await tester.tap(find.byKey(const ValueKey('account-stalled-s1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-stalled-3')));
    await tester.tap(find.byKey(const ValueKey('jira-stalled-10001')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('jira-stalled-save')));
    await tester.pumpAndSettle();
    expect(store.stalled, {
      'other': ['9'],
    });
  });

  testWidgets('Jira 작업 공간이 없으면 "멈춤으로 볼 상태" 버튼이 없다', (tester) async {
    final api = FakeAccountsApi(
      github: const GithubStatus(GithubState.loggedOut),
      accounts: const [ConnectedAccount(id: 's1', provider: AccountProvider.jira, baseUrl: 'https://acme.atlassian.net')],
    );
    await pumpSection(tester, api);
    expect(find.byKey(const ValueKey('account-stalled-s1')), findsNothing);
  });

  testWidgets('Jira 계정을 지우면 그 사이트의 저장 값(팀 보드·멈춤 상태)도 지운다', (tester) async {
    final api = FakeAccountsApi(
      github: const GithubStatus(GithubState.loggedOut),
      accounts: const [
        ConnectedAccount(id: 's1', provider: AccountProvider.jira, baseUrl: 'https://acme.atlassian.net', status: AccountCheck.ok),
      ],
    );
    final store = MemoryEasyStore(boards: {'s1': [1], 'other': [2]}, stalled: {'s1': ['3']});
    final removed = <String>[];
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: themeFor(Palette.dark),
        home: Scaffold(
          body: SingleChildScrollView(
            child: AccountsSection(
              api: api,
              jiraApi: FakeWorkspaceApi(),
              jiraStore: store,
              onRemoved: removed.add,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(ko.accDisconnect));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-ok')));
    await tester.pumpAndSettle();
    expect(api.removed, ['s1']);
    expect(store.boards, {'other': [2]});
    expect(store.stalled, isEmpty);
    expect(removed, ['s1']);
  });
}
