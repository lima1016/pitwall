// Jira 작업 공간 상태 (DESIGN.md M6.5-J2, spec §5.2·§5.3·§5.5·§5.9).

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/jira_types.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/jira_query.dart';
import 'package:pitwall_app/state/jira_workspace.dart';

import 'jira_fake.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

const assigned = JiraNavMine(JiraMine.assigned);

void main() {
  group('JQL 만들기', () {
    test('내 목록: 상태 칩 할 일·진행 중으로 시작하고, 숨은 조건은 없다', () {
      for (final b in [JiraBase.assigned, JiraBase.reported, JiraBase.watching]) {
        expect(b.startChips.categories, {JiraStatusCategory.todo, JiraStatusCategory.inProgress});
      }
      expect(buildJql(JiraBase.assigned, JiraBase.assigned.startChips),
          'assignee = currentUser() AND statusCategory in ("To Do", "In Progress") ORDER BY updated DESC');
      expect(buildJql(JiraBase.assigned, JiraChips.none), 'assignee = currentUser() ORDER BY updated DESC',
          reason: '상태를 다 끄면 완료도 보인다');
      expect(const JiraBase('project = A').startChips, JiraChips.none);
    });

    test('칩은 AND로 묶이고 상태 칩이 있으면 완료 제외를 뺀다', () {
      final jql = buildJql(
        JiraBase.assigned,
        const JiraChips(projects: {'PW', 'OPS'}, categories: {JiraStatusCategory.done}, statuses: {'In Review'}, people: {JiraChips.meId, 'kim'}),
      );
      expect(jql,
          'assignee = currentUser() AND project in ("PW", "OPS") AND (statusCategory in ("Done") OR status in ("In Review")) '
          'AND reporter in (currentUser(), "kim") ORDER BY updated DESC');
      expect(jql.contains('statusCategory != Done'), isFalse);
    });

    test('담당자 칩은 내 담당이 아닌 목록에서 assignee를 거른다', () {
      expect(buildJql(JiraBase.reported, const JiraChips(people: {'lee'}, updated: JiraUpdated.week)),
          'reporter = currentUser() AND assignee in ("lee") AND updated >= -7d ORDER BY updated DESC');
    });

    test('검색: 키 모양이면 key =, 아니면 따옴표·역슬래시를 이스케이프한 summary ~', () {
      expect(buildJql(JiraBase.reported, const JiraChips(text: 'pw-45')), contains('key = PW-45'));
      expect(buildJql(JiraBase.reported, const JiraChips(text: r'say "hi" \ ok')), contains(r'summary ~ "say \"hi\" \\ ok"'));
    });

    test('필터 JQL: OR이 있으면 괄호로 싸고 필터의 정렬을 지킨다', () {
      expect(buildJql(const JiraBase('project = A OR project = B ORDER BY created DESC'), const JiraChips(priorities: {'High'})),
          '(project = A OR project = B) AND priority in ("High") ORDER BY created DESC');
      expect(buildJql(const JiraBase('status = Review ORDER BY created DESC'), JiraChips.none),
          'status = Review ORDER BY created DESC');
    });
  });

  group('컨트롤러', () {
    late FakeWorkspaceApi api;
    late JiraWorkspaceController c;
    setUp(() {
      api = FakeWorkspaceApi();
      c = JiraWorkspaceController(api: api, debounce: const Duration(milliseconds: 300));
    });
    tearDown(() {
      if (!c.disposed) c.dispose();
    });

    test('열면 사이트·값 목록·필터·개수·플래그 필드를 한 번 받고, 안 읽은 알림이 없으면 내 할 일 (목록은 받지 않는다)', () async {
      await c.open();
      await settle();
      expect(c.site?.siteId, 's1');
      expect(c.nav, const JiraNavMyWork());
      expect((api.count('fields'), api.count('filters'), api.count('counts'), api.count('flagged')), (1, 1, 1, 1));
      expect(api.count('search'), 0, reason: '내 할 일은 JiraMyWorkController가 묻는다');
      expect(c.searchable, isFalse);
      expect(c.counts.assigned, 12);
    });

    test('내 담당을 고르면 목록을 받는다', () async {
      await c.open(nav: assigned);
      await settle();
      expect(c.nav, const JiraNavMine(JiraMine.assigned));
      expect(api.count('search'), 1);
      expect(c.rows.map((r) => r.key), ['PW-1', 'PW-2']);
      expect(c.chips.categories, {JiraStatusCategory.todo, JiraStatusCategory.inProgress}, reason: '필터 창에 체크로 보인다');
      expect(api.searches.last.$1, 'assignee = currentUser() AND statusCategory in ("To Do", "In Progress") ORDER BY updated DESC');
    });

    test('완료를 체크하면 완료도 받는다', () async {
      await c.open(nav: assigned);
      await settle();
      c.setChips(c.chips.copyWith(categories: {...c.chips.categories, JiraStatusCategory.done}));
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(api.searches.last.$1, 'assignee = currentUser() AND statusCategory in ("To Do", "In Progress", "Done") ORDER BY updated DESC');
    });

    test('팀을 고르면 목록을 받지 않고, 사이트를 바꾸면 내 할 일로 돌아간다', () async {
      final api2 = FakeWorkspaceApi(sites: [site1, const JiraSite(siteId: 's2', cloud: false, baseUrl: 'https://j')]);
      final c2 = JiraWorkspaceController(api: api2);
      addTearDown(c2.dispose);
      await c2.open();
      await settle();
      c2.selectNav(const JiraNavTeam(7));
      expect(c2.nav, const JiraNavTeam(7));
      expect(c2.nav == const JiraNavTeam(8), isFalse);
      expect((api2.count('search'), c2.searchable), (0, false));
      await c2.refresh();
      expect(api2.count('search'), 0);
      c2.setSite('s2');
      expect(c2.nav, const JiraNavMyWork());
    });

    test('빠른 보기 칩: 300ms 뒤 한 번, JQL에 AND로 붙고, 다른 목록을 고르면 꺼진다', () async {
      await c.open(nav: assigned);
      await settle();
      final before = api.count('search');
      c.setQuick({JiraQuick.unassigned});
      c.setQuick({JiraQuick.unassigned, JiraQuick.sprint});
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(api.count('search'), before + 1);
      expect(api.searches.last.$1,
          'assignee = currentUser() AND statusCategory in ("To Do", "In Progress") AND sprint in openSprints() AND assignee is EMPTY ORDER BY updated DESC');
      c.selectNav(const JiraNavMine(JiraMine.reported));
      expect(c.quick, isEmpty);
    });

    test('멈춤 조건: 플래그 필드와 고른 상태로 만들고, 없으면 null', () async {
      api.flaggedField = 'customfield_10021';
      final c2 = JiraWorkspaceController(api: api, stalledStatuses: (site) => site == 's1' ? ['3'] : const []);
      addTearDown(c2.dispose);
      expect(c2.stalled, isNull, reason: '사이트를 열기 전');
      await c2.open(nav: assigned);
      await settle();
      expect(c2.stalled, '(cf[10021] is not EMPTY OR status in (3))');
      c2.setQuick({JiraQuick.stalled});
      expect(c2.builtJql, contains('AND (cf[10021] is not EMPTY OR status in (3)) ORDER BY'));
    });

    test('안 읽은 알림이 있으면 알림을 고르고 목록을 받지 않는다', () async {
      await c.open(hasUnread: true);
      await settle();
      expect(c.nav, const JiraNavNotices());
      expect(api.count('search'), 0);
    });

    test('디바운스: 연달아 바꾸면 마지막 것으로 한 번', () async {
      await c.open(nav: assigned);
      await settle();
      final before = api.count('search');
      c.setChips(const JiraChips(text: 'a'));
      c.setChips(const JiraChips(text: 'ab'));
      c.setChips(const JiraChips(text: 'abc'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(api.count('search'), before, reason: '300ms 전에는 보내지 않는다');
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(api.count('search'), before + 1);
      expect(api.searches.last.$1, contains('summary ~ "abc"'));
    });

    test('앞선 요청의 늦은 응답은 버린다', () async {
      await c.open(nav: assigned);
      await settle();
      final first = Completer<JiraSearchPage>(), second = Completer<JiraSearchPage>();
      api.pending.addAll([first, second]);
      c.selectNav(const JiraNavMine(JiraMine.reported));
      c.selectNav(const JiraNavMine(JiraMine.watching));
      second.complete(JiraSearchPage(issues: [row('NEW-1')]));
      await settle();
      first.complete(JiraSearchPage(issues: [row('OLD-1')]));
      await settle();
      expect(c.rows.map((r) => r.key), ['NEW-1']);
    });

    test('페이지: 토큰으로 이어 받고 500개에서 멈춘다', () async {
      var n = 0;
      api.onSearch = (jql, token) {
        final start = n;
        n += 50;
        return JiraSearchPage(issues: [for (var i = start; i < start + 50; i++) row('PW-$i')], nextPageToken: 't$n');
      };
      await c.open(nav: assigned);
      await settle();
      expect(c.rows, hasLength(50));
      for (var i = 0; i < 20; i++) {
        await c.loadMore();
      }
      expect(c.rows, hasLength(JiraWorkspaceController.maxRows));
      expect(api.count('search'), 10, reason: '500개 = 10페이지, 그 뒤로는 요청하지 않는다');
      expect(api.searches[1].$2, 't50');
      expect((c.capped, c.hasMore), (true, false));
    });

    test('나를 멘션은 /mentions를 쓰고 검색할 수 없다', () async {
      await c.open(nav: assigned);
      await settle();
      c.selectNav(const JiraNavMine(JiraMine.mentioned));
      await settle();
      expect(api.count('mentions'), 1);
      expect(c.rows.single.key, 'PW-9');
      expect(c.searchable, isFalse);
    });

    test('JQL 모드: 칩 JQL을 보이고, 고치면 jqlEdited, 서버 jql 오류 문구를 담는다', () async {
      await c.open(nav: assigned);
      await settle();
      c.setJqlMode(true);
      expect(c.jqlText, c.builtJql);
      expect(c.jqlEdited, isFalse);
      api.pending.clear();
      api.searchError = const ApiException(400, 'jql', {'error': 'jql', 'message': 'Field x does not exist'});
      c.submitJql('x = 1');
      await settle();
      expect(c.jqlEdited, isTrue);
      expect(c.listError, const JiraError(JiraErrorKind.jql, 'Field x does not exist'));
      c.submitJql('a' * (maxJql + 1));
      await settle();
      expect(c.listError?.kind, JiraErrorKind.jql);
      expect(api.searches.last.$1, 'x = 1', reason: '4000자를 넘으면 보내지 않는다');
    });

    test('상세: 상태 바꾸기는 한 번 보내고 다시 받는다, needs_screen이면 남긴다', () async {
      await c.open(nav: assigned);
      await settle();
      await c.select('PW-1');
      expect(c.detail?.row.key, 'PW-1');
      await c.loadTransitions();
      expect(c.transitions?.single.id, '31');
      await c.transition(c.transitions!.single);
      expect(api.count('transition:PW-1:31'), 1);
      expect(api.count('issue:PW-1'), 2, reason: '성공 뒤 상세를 다시 받는다');
      api.transitionError = needsScreen;
      await c.transition(api.transitions.single);
      expect(c.transitionError?.kind, JiraErrorKind.needsScreen);
      expect(api.count('transition:'), 2);
      expect(api.count('issue:PW-1'), 2, reason: 'needs_screen은 다시 받지 않는다');
    });

    test('상세: 전환 목록을 받는 중에 다른 이슈를 골라도 상태 알약이 잠기지 않는다', () async {
      await c.open(nav: assigned);
      await settle();
      await c.select('PW-1');
      final gate = api.transitionsPending = Completer<void>();
      final f = c.loadTransitions();
      expect(c.transitionsLoading, isTrue);
      await c.select('PW-2');
      expect(c.transitionsLoading, isFalse);
      gate.complete();
      await f;
      expect(c.transitions, isNull, reason: '앞 이슈의 늦은 응답은 버린다');
      api.transitionsPending = null;
      await c.loadTransitions();
      expect(c.transitions?.single.id, '31');
      expect(api.count('transitions:PW-2'), 1);
    });

    test('상세: 전환을 보내는 중에 상세를 닫아도 다음 이슈에서 상태를 바꿀 수 있다', () async {
      await c.open(nav: assigned);
      await settle();
      await c.select('PW-1');
      final gate = api.transitionPending = Completer<void>();
      final f = c.transition(api.transitions.single);
      expect(c.transitioning, isTrue);
      c.closeDetail();
      expect(c.transitioning, isFalse);
      gate.complete();
      await f;
      api.transitionPending = null;
      await c.select('PW-2');
      await c.transition(api.transitions.single);
      expect(api.count('transition:PW-2:31'), 1);
      expect(c.transitioning, isFalse);
    });

    test('상세: 전환 목록을 받는 중에 같은 이슈를 다시 받아도 목록을 담고 잠금을 푼다', () async {
      await c.open(nav: assigned);
      await settle();
      await c.select('PW-1');
      final gate = api.transitionsPending = Completer<void>();
      final f = c.loadTransitions();
      expect(await c.sendComment([const JiraCommentPart.text('hi')]), isTrue);
      gate.complete();
      await f;
      expect(c.transitionsLoading, isFalse);
      expect(c.transitions?.single.id, '31');
    });

    test('댓글: 결과를 모르면 다시 보내지 않고 상세만 다시 받는다', () async {
      await c.open(nav: assigned);
      await settle();
      await c.select('PW-1');
      api.commentError = unknownResult;
      final ok = await c.sendComment([const JiraCommentPart.text('hi')]);
      expect(ok, isFalse);
      expect(api.count('comment:'), 1, reason: '재시도 0번');
      expect(c.commentState, JiraCommentState.unknownResult);
      expect(api.count('issue:PW-1'), 2);
      api.commentError = null;
      expect(await c.sendComment([const JiraCommentPart.text('hi')]), isTrue);
      expect(c.commentState, JiraCommentState.idle);
    });

    test('담당자 바꾸기: 한 번만 보내고 보내는 동안 잠근다, 성공하면 상세를 다시 받는다', () async {
      await c.open(nav: assigned);
      await settle();
      await c.select('PW-1');
      final gate = api.assignPending = Completer<void>();
      final f = c.assign(const JiraUser(id: 'acc:1', name: 'Kim'));
      expect(c.assigning, isTrue);
      await c.assign(const JiraUser(id: 'acc:2', name: 'Lee'));
      expect(api.count('assign:'), 1, reason: '보내는 동안 두 번째는 보내지 않는다');
      gate.complete();
      await f;
      expect(c.assigning, isFalse);
      expect(c.assignError, isNull);
      expect(api.calls.where((x) => x.startsWith('assign:')), ['assign:PW-1:acc:1']);
      expect(api.count('issue:PW-1'), 2);
    });

    test('담당자 바꾸기: 403은 다시 받지 않고 남긴다, 결과를 모르면 다시 보내지 않고 상세만 받는다', () async {
      await c.open(nav: assigned);
      await settle();
      await c.select('PW-1');
      api.assignError = const ApiException(403, 'forbidden');
      await c.assign(const JiraUser(id: 'acc:1', name: 'Kim'));
      expect(c.assignError?.kind, JiraErrorKind.unauthorized);
      expect(api.count('issue:PW-1'), 1);
      api.assignError = unknownResult;
      await c.assign(const JiraUser(id: 'acc:1', name: 'Kim'));
      expect(c.assignError?.kind, JiraErrorKind.unknownResult);
      expect(api.count('assign:'), 2, reason: '누를 때마다 한 번, 재시도 0번');
      expect(api.count('issue:PW-1'), 2);
      await c.select('PW-2');
      expect(c.assignError, isNull, reason: '다른 이슈를 열면 지운다');
    });

    test('담당자 후보: 빈 글자도 묻고(Server 빈 검색), 10명까지', () async {
      await c.open(nav: assigned);
      await settle();
      await c.select('PW-1');
      api.users = [for (var i = 0; i < 12; i++) JiraUser(id: 'u$i', name: 'U$i')];
      expect(await c.searchAssignable(''), hasLength(10));
      expect(api.calls.last, 'assignable:PW-1:');
    });

    test('에픽별 묶기: 요청 없이 켜고 끄며, 목록을 바꾸면 꺼진다. Server는 에픽 있는 줄이 있을 때만', () async {
      await c.open(nav: assigned);
      await settle();
      expect(c.canGroupByEpic, isTrue, reason: 'Cloud');
      final calls = api.calls.length;
      c.setEpicGroups(true);
      expect(c.epicGroups, isTrue);
      expect(api.calls.length, calls);
      c.selectNav(const JiraNavMine(JiraMine.reported));
      expect(c.epicGroups, isFalse);

      final server = FakeWorkspaceApi(
        sites: const [JiraSite(siteId: 's2', cloud: false, baseUrl: 'https://jira.corp')],
      );
      final s = JiraWorkspaceController(api: server, debounce: Duration.zero);
      addTearDown(s.dispose);
      await s.open(nav: assigned);
      await settle();
      expect(s.canGroupByEpic, isFalse);
      server.rows = [
        JiraIssueRow(
          key: 'OPS-1',
          summary: 's',
          status: const JiraStatus(name: 'x', category: JiraStatusCategory.todo),
          parent: const JiraParent(key: 'OPS-0', summary: 'e'),
        ),
      ];
      await s.refresh();
      expect(s.canGroupByEpic, isTrue);
    });

    test('사람 찾기: 빈 글자는 요청하지 않는다', () async {
      await c.open(nav: assigned);
      await settle();
      await c.select('PW-1');
      expect(await c.searchUsers(' '), isEmpty);
      expect(api.count('users:'), 0);
      expect((await c.searchUsers('ki')).single.name, 'Kim');
    });

    test('화면을 닫으면 디바운스가 취소되고 늦은 응답은 무시한다', () async {
      await c.open(nav: assigned);
      await settle();
      final late = Completer<JiraSearchPage>();
      api.pending.add(late);
      c.selectNav(const JiraNavMine(JiraMine.reported));
      c.setChips(const JiraChips(text: 'x'));
      final before = api.calls.length;
      c.dispose();
      late.complete(JiraSearchPage(issues: [row('LATE-1')]));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(api.calls.length, before, reason: '닫은 뒤 요청 0번');
    });
  });

  test('상세 칸 폭은 app_settings.json jira_detail_width 숫자 하나. 범위 밖·깨진 값은 없음', () async {
    final dir = await Directory.systemTemp.createTemp('pw-jira-width');
    addTearDown(() => dir.delete(recursive: true));
    final f = File('${dir.path}/app_settings.json');
    expect(SettingsStore(f).loadJiraDetailWidth(), isNull);
    await SettingsStore(f).saveJiraDetailWidth(455.6);
    expect(SettingsStore(f).loadJiraDetailWidth(), 456);
    for (final bad in ['"x"', '10', '5000']) {
      f.writeAsStringSync('{"jira_detail_width": $bad}');
      expect(SettingsStore(f).loadJiraDetailWidth(), isNull, reason: bad);
    }
  });

  test('저장한 보기: 추가·이름 바꾸기·지우기가 app_settings.json에 남는다', () async {
    final dir = await Directory.systemTemp.createTemp('pw-jira-views');
    addTearDown(() => dir.delete(recursive: true));
    final store = SettingsStore(File('${dir.path}/app_settings.json'));
    final api = FakeWorkspaceApi();
    final c = JiraWorkspaceController(api: api, store: store);
    await c.open(nav: assigned);
    await settle();
    expect(c.saveView('  '), isFalse);
    expect(c.saveView('PW 진행 중'), isTrue);
    c.renameView(c.views.single, '바뀐 이름');
    await c.saved; // 정해진 시간이 아니라 저장이 끝날 때까지 기다린다 (바쁠 때 50ms를 넘겼다).
    final loaded = SettingsStore(File('${dir.path}/app_settings.json')).loadJiraViews();
    expect(loaded.single.name, '바뀐 이름');
    expect(loaded.single.jql, c.builtJql);
    c.deleteView(c.views.single);
    await c.saved; // 정해진 시간이 아니라 저장이 끝날 때까지 기다린다 (바쁠 때 50ms를 넘겼다).
    expect(store.loadJiraViews(), isEmpty);
    for (var i = 0; i < 31; i++) {
      c.saveView('v$i');
    }
    expect(c.views, hasLength(JiraSavedView.max), reason: '최대 30');
    // 남은 저장이 끝난 뒤 임시 폴더를 지운다(쓰는 중에 지우면 Windows에서 실패한다).
    await c.saved;
    c.dispose();
  });

  test('화면을 연 채 계정을 지운 뒤 다른 보기를 저장해도 지운 사이트의 보기가 되살아나지 않는다', () async {
    final dir = await Directory.systemTemp.createTemp('pw-jira-views-gone');
    addTearDown(() => dir.delete(recursive: true));
    final store = SettingsStore(File('${dir.path}/app_settings.json'));
    await store.saveJiraViews(const [
      JiraSavedView(siteId: 'gone', name: '지운 계정', jql: 'a'),
      JiraSavedView(siteId: 's1', name: '남는 보기', jql: 'b'),
    ]);
    final c = JiraWorkspaceController(api: FakeWorkspaceApi(), store: store);
    await c.open(nav: assigned);
    await settle();
    expect(c.views, hasLength(2));
    await store.forgetJiraSite('gone'); // 설정 창에서 계정을 지웠다.
    expect(c.saveView('새 보기'), isTrue);
    await c.saved;
    expect(store.loadJiraViews().map((v) => v.name), ['남는 보기', '새 보기']);
    c.dispose();
  });

  group('계정을 더하거나 지우면 사이트를 다시 받는다', () {
    const site2 = JiraSite(siteId: 's2', cloud: false, baseUrl: 'https://jira.corp');
    late FakeWorkspaceApi api;
    late JiraWorkspaceController c;
    setUp(() {
      api = FakeWorkspaceApi(sites: [site1, site2]);
      c = JiraWorkspaceController(api: api, debounce: const Duration(milliseconds: 300));
    });
    tearDown(() {
      if (!c.disposed) c.dispose();
    });

    test('보던 사이트가 남아 있으면 그대로 둔다 (목록·상세·값 목록을 다시 받지 않는다)', () async {
      await c.open(siteId: 's2', nav: assigned);
      await settle();
      await c.select('PW-1');
      final fields = api.count('fields'), searches = api.count('search');
      api.sites = [site2];
      await c.reloadSites();
      await settle();
      expect(c.sites.map((s) => s.siteId), ['s2']);
      expect(c.site?.siteId, 's2');
      expect(c.nav, assigned);
      expect(c.selectedKey, 'PW-1');
      expect((api.count('fields'), api.count('search')), (fields, searches));
    });

    test('왼쪽에서 다른 목록을 고르면 상세를 닫고, 같은 것을 다시 누르면 둔다', () async {
      await c.open(siteId: 's1', nav: assigned);
      await settle();
      await c.select('PW-1');
      c.selectNav(assigned);
      expect(c.selectedKey, 'PW-1');
      c.selectNav(const JiraNavNotices());
      expect((c.selectedKey, c.detail), (null, null));
    });

    test('보던 사이트를 지웠으면 남은 첫 사이트로 바꾼다 (상세를 닫고 그 사이트 값 목록을 받는다)', () async {
      await c.open(siteId: 's1', nav: assigned);
      await settle();
      await c.select('PW-1');
      final fields = api.count('fields');
      api.sites = [site2];
      await c.reloadSites();
      await settle();
      expect(c.sites.map((s) => s.siteId), ['s2']);
      expect(c.site?.siteId, 's2');
      expect(c.selectedKey, isNull);
      expect(c.nav, JiraWorkspaceController.defaultNav);
      expect(api.count('fields'), fields + 1);
    });

    test('남은 사이트가 없으면 사이트 없음', () async {
      await c.open(nav: assigned);
      await settle();
      api.sites = [];
      await c.reloadSites();
      await settle();
      expect(c.sites, isEmpty);
      expect(c.site, isNull);
      expect(c.rows, isEmpty);
      expect(c.selectedKey, isNull);
    });

    test('사이트가 없다가 생기면 그 사이트를 연다', () async {
      api.sites = [];
      await c.open();
      await settle();
      expect(c.site, isNull);
      api.sites = [site2];
      await c.reloadSites();
      await settle();
      expect(c.site?.siteId, 's2');
      expect(c.nav, JiraWorkspaceController.defaultNav);
      expect(api.count('fields'), 1);
    });

    test('받기에 실패하면 그대로 둔다', () async {
      await c.open();
      await settle();
      api.sitesError = const SocketException('down');
      await c.reloadSites();
      expect(c.sites.length, 2);
      expect(c.site?.siteId, 's1');
    });
  });
}
