// 내 할 일 세 칸 (spec 2026-12-02-jira-easy §3): 받기, 20개씩 더 받기, 스프린트 없는 사이트 다시 묻기,
// 알림 합치기·중복 빼기, 늦은 응답 버림.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/jira_types.dart';
import 'package:pitwall_app/state/jira_my_work.dart';
import 'package:pitwall_app/state/jira_notices.dart';

import 'jira_fake.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

JiraNotice _notice(String issue, JiraNoticeKind kind, DateTime at, {String site = 's1'}) => JiraNotice(
  siteId: site,
  kind: kind,
  issueKey: issue,
  summary: '$issue 제목',
  actor: 'Kim',
  url: 'u',
  key: '${kind.name}:$issue:${at.millisecondsSinceEpoch}',
  at: at,
);

JiraIssueRow _at(String key, DateTime updated) => JiraIssueRow(
  key: key,
  summary: key,
  status: const JiraStatus(name: 'Blocked', category: JiraStatusCategory.inProgress),
  updated: updated,
);

bool _inProgress(String jql) => jql.contains('statusCategory = "In Progress"');
bool _next(String jql) => jql.contains('statusCategory = "To Do"');
bool _stalled(String jql) => jql.contains('statusCategory != Done');

void main() {
  late FakeWorkspaceApi api;
  late JiraNotices notices;
  late JiraMyWorkController c;
  final t0 = DateTime.utc(2026, 12, 2, 9);

  setUp(() {
    api = FakeWorkspaceApi();
    notices = JiraNotices();
    c = JiraMyWorkController(api: api, siteId: 's1', notices: notices);
  });
  tearDown(() {
    if (!c.disposed) c.dispose();
    notices.dispose();
  });

  test('JQL: 세 칸', () {
    expect(c.jqlFor(JiraMyWorkColumn.inProgress),
        'assignee = currentUser() AND statusCategory = "In Progress" ORDER BY updated DESC');
    expect(c.jqlFor(JiraMyWorkColumn.next),
        'assignee = currentUser() AND statusCategory = "To Do" AND sprint in openSprints() ORDER BY priority DESC, updated DESC');
    expect(c.jqlFor(JiraMyWorkColumn.waiting), isNull, reason: '멈춤 조건이 없으면 묻지 않는다');
    c.stalled = 'status in (3)';
    expect(c.jqlFor(JiraMyWorkColumn.waiting),
        'assignee = currentUser() AND statusCategory != Done AND (status in (3)) ORDER BY updated DESC');
    c.stalled = '(cf[1] is not EMPTY OR status in (3))';
    expect(c.jqlFor(JiraMyWorkColumn.waiting),
        'assignee = currentUser() AND statusCategory != Done AND (cf[1] is not EMPTY OR status in (3)) ORDER BY updated DESC');
  });

  test('받기: 멈춤 조건이 없으면 두 번만, 칸마다 20개', () async {
    api.onSearch = (jql, _) => JiraSearchPage(
      issues: _inProgress(jql) ? [row('PW-1')] : [row('PW-2', cat: JiraStatusCategory.todo)],
      total: _inProgress(jql) ? 7 : null,
      nextPageToken: _next(jql) ? 'n2' : null,
    );
    await c.load();
    expect(api.count('search'), 2);
    expect(api.searches.every((s) => s.$2 == null), isTrue);
    final ip = c.column(JiraMyWorkColumn.inProgress), nx = c.column(JiraMyWorkColumn.next);
    expect(ip.rows.map((r) => r.key), ['PW-1']);
    expect((ip.count, ip.more), (7, false), reason: 'Server는 total');
    expect(nx.rows.map((r) => r.key), ['PW-2']);
    expect((nx.count, nx.more), (1, true), reason: 'Cloud는 받은 개수 + 더 있음');
    expect(c.nextWithoutSprint, isFalse);
  });

  test('다음 할 일: openSprints()를 거절하면 스프린트 조건을 빼고 한 번만 다시 묻는다', () async {
    api.onSearch = (jql, _) {
      if (jql.contains('openSprints()')) throw const ApiException(400, 'jql', {'error': 'jql'});
      return JiraSearchPage(issues: [row(_next(jql) ? 'PW-3' : 'PW-1')]);
    };
    await c.load();
    final nextJqls = [for (final s in api.searches) if (_next(s.$1)) s.$1];
    expect(nextJqls, hasLength(2));
    expect(nextJqls.last, 'assignee = currentUser() AND statusCategory = "To Do" ORDER BY priority DESC, updated DESC');
    expect(c.nextWithoutSprint, isTrue);
    expect(c.column(JiraMyWorkColumn.next).rows.map((r) => r.key), ['PW-3']);
    expect(c.column(JiraMyWorkColumn.next).error, isNull);
    expect(c.jqlFor(JiraMyWorkColumn.next), nextJqls.last);
  });

  test('다시 물어도 jql 오류면 오류로 둔다 (세 번 묻지 않는다)', () async {
    api.onSearch = (jql, _) {
      if (_next(jql)) throw const ApiException(400, 'jql', {'error': 'jql'});
      return JiraSearchPage(issues: [row('PW-1')]);
    };
    await c.load();
    expect(api.searches.where((s) => _next(s.$1)), hasLength(2));
    expect(c.column(JiraMyWorkColumn.next).error?.kind, JiraErrorKind.jql);
  });

  test('다른 오류는 다시 묻지 않는다', () async {
    api.onSearch = (jql, _) {
      if (_next(jql)) throw const ApiException(401, 'unauthorized');
      return const JiraSearchPage(issues: []);
    };
    await c.load();
    expect(api.searches.where((s) => _next(s.$1)), hasLength(1));
    expect(c.nextWithoutSprint, isFalse);
    expect(c.column(JiraMyWorkColumn.next).error?.kind, JiraErrorKind.unauthorized);
  });

  test('더 받기: 다음 토큰으로 20개 더, 끝이면 받지 않는다', () async {
    api.onSearch = (jql, token) => !_inProgress(jql)
        ? const JiraSearchPage(issues: [])
        : token == null
        ? JiraSearchPage(issues: [row('PW-1')], nextPageToken: 't2')
        : JiraSearchPage(issues: [row('PW-5')]);
    await c.load();
    await c.loadMore(JiraMyWorkColumn.inProgress);
    final ip = c.column(JiraMyWorkColumn.inProgress);
    expect(ip.rows.map((r) => r.key), ['PW-1', 'PW-5']);
    expect((ip.hasMore, ip.count, ip.more), (false, 2, false));
    expect(api.searches.last.$2, 't2');
    final before = api.count('search');
    await c.loadMore(JiraMyWorkColumn.inProgress);
    expect(api.count('search'), before);
  });

  test('나를 기다림: 이 사이트의 할당·멘션 알림 + 내 멈춘 이슈, 같은 이슈는 한 번, 최근 순', () async {
    notices.notices = [
      _notice('PW-10', JiraNoticeKind.mentioned, t0),
      _notice('PW-11', JiraNoticeKind.assigned, t0.subtract(const Duration(hours: 3))),
      _notice('PW-10', JiraNoticeKind.assigned, t0.subtract(const Duration(hours: 5))),
      _notice('OT-1', JiraNoticeKind.assigned, t0, site: 's2'),
    ];
    c.stalled = 'status in (3)';
    api.onSearch = (jql, _) => _stalled(jql)
        ? JiraSearchPage(issues: [
            _at('PW-11', t0.subtract(const Duration(hours: 1))),
            _at('PW-12', t0.subtract(const Duration(hours: 2))),
          ])
        : const JiraSearchPage(issues: []);
    await c.load();
    expect(api.count('search'), 3);
    final w = c.waiting;
    expect(w.map((i) => i.key), ['PW-10', 'PW-11', 'PW-12']);
    expect(w[0].notice?.kind, JiraNoticeKind.mentioned, reason: '같은 이슈는 가장 최근 알림');
    expect((w[1].notice?.kind, w[1].row?.key), (JiraNoticeKind.assigned, 'PW-11'), reason: '알림과 멈춘 줄을 합친다');
    expect(w[1].at, t0.subtract(const Duration(hours: 1)));
    expect((w[2].notice, w[2].row?.key), (null, 'PW-12'));
    expect(c.waitingCount, 3);
  });

  test('나를 기다림: 알림이 바뀌면 요청 없이 다시 합친다', () async {
    var hits = 0;
    c.addListener(() => hits++);
    await c.load();
    final searches = api.count('search');
    notices.onNotice(_notice('PW-20', JiraNoticeKind.assigned, t0));
    expect(c.waiting.map((i) => i.key), ['PW-20']);
    expect(hits, greaterThan(0));
    expect(api.count('search'), searches);
  });

  test('늦은 응답은 버린다: 다시 받으면 앞 응답을 쓰지 않는다', () async {
    final first = Completer<JiraSearchPage>(), firstNext = Completer<JiraSearchPage>();
    api.pending.addAll([first, firstNext]);
    final a = c.load();
    api.onSearch = (jql, _) => JiraSearchPage(issues: [row(_inProgress(jql) ? 'NEW-1' : 'NEW-2')]);
    final b = c.refresh();
    await b;
    first.complete(JiraSearchPage(issues: [row('OLD-1')]));
    firstNext.complete(JiraSearchPage(issues: [row('OLD-2')]));
    await a;
    expect(c.column(JiraMyWorkColumn.inProgress).rows.map((r) => r.key), ['NEW-1']);
    expect(c.column(JiraMyWorkColumn.next).rows.map((r) => r.key), ['NEW-2']);
  });

  test('닫으면 그 뒤 응답을 버리고 알림 구독을 끊는다', () async {
    final late = Completer<JiraSearchPage>();
    api.pending.add(late);
    final f = c.load();
    c.dispose();
    late.complete(JiraSearchPage(issues: [row('LATE-1')]));
    await f;
    expect(c.column(JiraMyWorkColumn.inProgress).rows, isEmpty);
    notices.onNotice(_notice('PW-1', JiraNoticeKind.assigned, t0));
  });

  test('멈춤 조건을 바꾸면 받은 뒤에만 나를 기다림 칸 하나를 다시 받는다', () async {
    await c.setStalled('status in (3)');
    expect(api.count('search'), 0, reason: '아직 받지 않았다');
    expect(c.loaded, isFalse);
    await c.load();
    expect(c.loaded, isTrue);
    final before = api.count('search');
    await c.setStalled('status in (3)');
    expect(api.count('search'), before, reason: '같으면 묻지 않는다');
    await c.setStalled('(cf[10021] is not EMPTY OR status in (3))');
    expect(api.count('search'), before + 1);
    expect(api.searches.last.$1, contains('cf[10021] is not EMPTY'));
  });
}
