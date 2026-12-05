// 팀 현황 상태 (spec 2026-12-02-jira-easy §7): 보드 목록, 고른 보드 기억(최대 5), 멈춤 상태 기억,
// 팀 현황 받기·too_many·스프린트 없음·늦은 응답 버림·↻.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/jira_types.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/jira_team.dart';

import 'jira_fake.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

JiraTeam _team(String name) => JiraTeam(
  scope: JiraTeamScope(kind: JiraTeamScopeKind.sprint, name: name),
  total: 1,
  counts: const JiraTeamCounts(todo: 1),
  stalledAvailable: false,
);

/// 메모리 저장소.
class _Store implements JiraEasyStore {
  Map<String, List<int>> boards = {};
  Map<String, List<String>> stalled = {};
  int saves = 0;

  @override
  Map<String, List<int>> loadJiraTeamBoards() => boards;

  @override
  Future<void> saveJiraTeamBoards(Map<String, List<int>> v) async {
    saves++;
    boards = v;
  }

  @override
  Map<String, List<String>> loadJiraStalledStatuses() => stalled;

  @override
  Future<void> forgetJiraSite(String siteId) async {}

  @override
  Future<void> saveJiraStalledStatuses(Map<String, List<String>> v) async {
    saves++;
    stalled = v;
  }
}

void main() {
  late FakeWorkspaceApi api;
  late _Store store;
  late JiraTeamController c;
  setUp(() {
    api = FakeWorkspaceApi();
    store = _Store()
      ..boards = {
        's1': [2],
        'other': [9],
      }
      ..stalled = {
        's1': ['10001'],
      };
    c = JiraTeamController(api: api, siteId: 's1', store: store);
  });
  tearDown(() {
    if (!c.disposed) c.dispose();
  });

  test('만들 때 그 사이트의 고른 보드와 멈춤 상태를 읽고, 요청은 하지 않는다', () {
    expect(c.selectedBoards, [2]);
    expect(c.stalledStatuses, ['10001']);
    expect(c.state, JiraTeamState.idle);
    expect(api.calls, isEmpty);
  });

  test('보드 목록은 고를 때 한 번 받는다', () async {
    await c.loadBoards();
    expect(c.boards.map((b) => b.id), [1, 2]);
    expect(c.boardsLoading, isFalse);
    expect(api.count('boards'), 1);
  });

  test('보드 고르기: 최대 5개, 같은 보드는 한 번, 다른 사이트 값은 그대로 저장', () {
    for (final id in [1, 2, 3, 4, 5, 6]) {
      c.addBoard(id);
    }
    expect(c.selectedBoards, [2, 1, 3, 4, 5]);
    expect(c.addBoard(6), isFalse);
    expect(store.boards, {
      's1': [2, 1, 3, 4, 5],
      'other': [9],
    });
    c.removeBoard(2);
    expect(store.boards['s1'], [1, 3, 4, 5]);
  });

  test('멈춤 상태를 바꾸면 사이트별로 저장한다', () {
    c.setStalledStatuses(['3', '4']);
    expect(c.stalledStatuses, ['3', '4']);
    expect(store.stalled, {
      's1': ['3', '4'],
    });
    c.setStalledStatuses(const []);
    expect(store.stalled, <String, List<String>>{}, reason: '비면 그 사이트 키를 뺀다');
  });

  test('팀 현황: 멈춤 상태를 보내고 loaded', () async {
    await c.load(1);
    expect(c.state, JiraTeamState.loaded);
    expect(c.boardId, 1);
    expect(c.team?.scope.name, 'Sprint 1');
    expect(api.teamRequests.single.$1, 1);
    expect(api.teamRequests.single.$2, ['10001']);
  });

  test('too_many·no_active_sprint·그 밖 오류', () async {
    api.teamError = const ApiException(422, 'too_many');
    await c.load(1);
    expect((c.state, c.team), (JiraTeamState.tooMany, null));
    api.teamError = const ApiException(404, 'no_active_sprint');
    await c.load(1);
    expect(c.state, JiraTeamState.noActiveSprint);
    api.teamError = const ApiException(401, 'unauthorized');
    await c.load(1);
    expect((c.state, c.error?.kind), (JiraTeamState.error, JiraErrorKind.unauthorized));
  });

  test('늦은 응답은 버린다: 다른 보드를 고르면 앞 응답을 쓰지 않는다', () async {
    final first = Completer<JiraTeam>(), second = Completer<JiraTeam>();
    api.pendingTeams.addAll([first, second]);
    final a = c.load(1);
    final b = c.load(2);
    expect(c.state, JiraTeamState.loading);
    second.complete(_team('B'));
    await b;
    first.complete(_team('A'));
    await a;
    expect((c.boardId, c.team?.scope.name, c.state), (2, 'B', JiraTeamState.loaded));
  });

  test('↻는 지금 보드를 다시 센다. 고른 보드가 없으면 요청하지 않는다', () async {
    await c.refresh();
    expect(api.count('team'), 0);
    await c.load(1);
    await c.refresh();
    expect(api.teamRequests.map((r) => r.$1), [1, 1]);
  });

  test('닫은 뒤 온 응답은 버리고 알리지 않는다', () async {
    final late = Completer<JiraTeam>();
    api.pendingTeams.add(late);
    final f = c.load(1);
    c.dispose();
    late.complete(_team('A'));
    await f;
    expect(c.team, isNull);
  });

  test('app_settings.json: jira_team_boards·jira_stalled_statuses를 읽고 쓰고 깨진 값은 버린다', () async {
    final dir = await Directory.systemTemp.createTemp('pw-jira-team');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/app_settings.json');
    file.writeAsStringSync(
      '{"theme":"light","jira_team_boards":{"s1":[1,"x",2,3,4,5,6],"s2":"bad"},'
      '"jira_stalled_statuses":{"s1":["10001",7,"10002"],"s2":[]}}',
    );
    final s = SettingsStore(file);
    expect(s.loadJiraTeamBoards(), {
      's1': [1, 2, 3, 4, 5],
    });
    expect(s.loadJiraStalledStatuses(), {
      's1': ['10001', '10002'],
    });
    await s.saveJiraTeamBoards({
      's1': [9],
    });
    await s.saveJiraStalledStatuses({
      's3': ['1'],
    });
    final again = SettingsStore(file);
    expect(again.loadJiraTeamBoards(), {
      's1': [9],
    });
    expect(again.loadJiraStalledStatuses(), {
      's3': ['1'],
    });
    expect(again.loadTheme(), ThemeChoice.light, reason: '다른 필드는 그대로');
  });
}
