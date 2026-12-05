// Jira 화면 상태: 설정에서 계정을 더하거나 지우면 열려 있는 Jira 화면이 사이트 목록을 바로 다시 받는다
// (설정 창은 Jira 화면 위에 열려서 화면이 새로 만들어지지 않는다).

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/jira_types.dart';
import 'package:pitwall_app/state/jira_notices.dart';
import 'package:pitwall_app/state/jira_screen.dart';

import 'jira_fake.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  const site2 = JiraSite(siteId: 's2', cloud: false, baseUrl: 'https://jira.corp');
  late JiraNotices jira;
  late FakeWorkspaceApi api;
  late JiraScreen screen;

  setUp(() async {
    jira = JiraNotices()..hasJira = true;
    api = FakeWorkspaceApi(sites: [site1, site2]);
    screen = JiraScreen(jira: jira, api: api);
    await settle();
  });
  tearDown(() {
    screen.dispose();
    jira.dispose();
  });

  test('계정이 바뀌었다고 알리면 사이트를 다시 받는다', () async {
    expect(api.count('sites'), 1);
    jira.accountsChanged(null);
    await settle();
    expect(api.count('sites'), 2);
  });

  test('계정과 상관없는 알림 변화로는 다시 받지 않는다', () async {
    jira.onUnread(3);
    await settle();
    expect(api.count('sites'), 1);
  });

  test('보던 사이트를 지우면 남은 사이트로 바꾸고 내 할 일·팀도 그 사이트 것으로 바꾼다', () async {
    final ws = screen.ws!;
    expect(ws.site?.siteId, 's1');
    expect(screen.myWork?.siteId, 's1');
    api.sites = [site2];
    jira.accountsChanged(null);
    await settle();
    await settle();
    expect(ws.sites.map((s) => s.siteId), ['s2']);
    expect(ws.site?.siteId, 's2');
    expect(screen.myWork?.siteId, 's2');
    expect(screen.team?.siteId, 's2');
  });

  test('남은 사이트가 없으면 사이트 없음, 내 할 일·팀은 버린다', () async {
    api.sites = [];
    jira.accountsChanged(null);
    await settle();
    await settle();
    expect(screen.ws!.site, isNull);
    expect(screen.myWork, isNull);
    expect(screen.team, isNull);
  });
}
