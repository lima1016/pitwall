// Jira 작업 공간 API 타입 (DESIGN.md M6.5-J2, 6.1 `/api/jira/...`). 서버 응답 모양 그대로 파싱한다.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/jira_types.dart';

void main() {
  test('사이트 목록: kind·me를 읽고 깨진 줄은 버린다', () {
    final s = JiraSite.parseList([
      {
        'site_id': 's1',
        'label': 'acme',
        'kind': 'cloud',
        'base_url': 'https://acme.atlassian.net',
        'me': {'id': '557058:abc', 'name': 'Kim'},
      },
      {'site_id': 's2', 'kind': 'server', 'base_url': 'https://jira.corp', 'me': null},
      {'label': 'no id'},
    ]);
    expect(s, hasLength(2));
    expect((s[0].cloud, s[0].title, s[0].me?.id), (true, 'acme', '557058:abc'));
    expect((s[1].cloud, s[1].title, s[1].me), (false, 'jira.corp', null));
  });

  test('이슈 줄: 상태 범주, 선택 필드, 객체·문자열 둘 다 받는 우선순위', () {
    final r = JiraIssueRow.parse({
      'key': 'PW-45',
      'summary': '로그인 후 세션 목록이 비어 보임',
      'status': {'name': 'In Review', 'category': 'in_progress'},
      'priority': {'id': '2', 'name': 'High'},
      'issue_type': {'id': '1', 'name': 'Bug'},
      'assignee': {'id': 'me', 'name': '나'},
      'reporter': {'id': 'k', 'name': '김OO'},
      'updated': '2026-12-02T01:00:00Z',
      'due': '2026-12-05',
    })!;
    expect(r.key, 'PW-45');
    expect(r.status.category, JiraStatusCategory.inProgress);
    expect((r.priority?.name, r.issueType?.name, r.assignee?.name, r.reporter?.initial), ('High', 'Bug', '나', '김'));
    expect(r.updated, DateTime.utc(2026, 12, 2, 1));
    expect(r.due, DateTime(2026, 12, 5));
    final bare = JiraIssueRow.parse({'key': 'PW-1', 'summary': 's', 'status': {'name': 'Done', 'category': 'done'}})!;
    expect((bare.priority, bare.assignee, bare.due, bare.updated), (null, null, null, null));
    expect(JiraIssueRow.parse({'summary': 'no key'}), isNull);
    expect(JiraStatusCategory.parse('todo'), JiraStatusCategory.todo);
    expect(JiraStatusCategory.parse('??'), JiraStatusCategory.todo);
  });

  test('검색 페이지: 다음 토큰과 전체 수(Cloud는 없음)', () {
    final p = JiraSearchPage.parse({
      'issues': [
        {'key': 'PW-1', 'summary': 'a', 'status': {'name': 'Open', 'category': 'todo'}},
        {'bad': 1},
      ],
      'next_page_token': 'tok',
    });
    expect((p.issues.length, p.nextPageToken, p.total), (1, 'tok', null));
    final s = JiraSearchPage.parse({'issues': [], 'total': 12});
    expect((s.nextPageToken, s.total), (null, 12));
  });

  test('상세: 줄 필드가 평평해도 row 안에 있어도, 댓글·에픽', () {
    final comments = [
      {'id': '10', 'author': {'id': 'l', 'name': '이OO'}, 'created': '2026-12-02T00:50:00Z', 'text': '@나 재현돼요', 'mentions_me': true},
    ];
    final flat = JiraIssueDetail.parse({
      'key': 'PW-45',
      'summary': 's',
      'status': {'name': 'In Progress', 'category': 'in_progress'},
      'parent': {'key': 'PW-10', 'summary': '앱 안정화'},
      'description': '재현: …',
      'comments': comments,
      'comment_total': 23,
    })!;
    expect((flat.row.key, flat.parent?.key, flat.parent?.summary, flat.description), ('PW-45', 'PW-10', '앱 안정화', '재현: …'));
    expect((flat.comments.single.mentionsMe, flat.comments.single.author.name, flat.commentTotal), (true, '이OO', 23));
    final server = JiraIssueDetail.parse({
      'key': 'PW-45',
      'summary': 's',
      'status': {'name': 'Open', 'category': 'todo'},
      'description': '',
      'comments': [],
      'comment_total': 0,
    })!;
    expect((server.row.key, server.parent), ('PW-45', null), reason: 'Server는 에픽이 빠진다');
  });

  test('전환·값 목록·필터·개수·사용자', () {
    final t = JiraTransition.parseList([
      {'id': '31', 'name': '리뷰 요청', 'to': {'name': 'In Review', 'category': 'in_progress'}},
    ]);
    expect((t.single.id, t.single.to.category), ('31', JiraStatusCategory.inProgress));
    final f = JiraFields.parse({
      'projects': [{'key': 'PW', 'name': 'pitwall'}],
      'statuses': [{'id': '1', 'name': 'Open', 'category': 'todo'}],
      'issue_types': [{'id': '1', 'name': 'Bug'}],
      'priorities': [{'id': '2', 'name': 'High'}],
    });
    expect((f.projects.single.key, f.statuses.single.category, f.issueTypes.single.name, f.priorities.single.name),
        ('PW', JiraStatusCategory.todo, 'Bug', 'High'));
    expect(JiraFilter.parseList([{'id': '100', 'name': '리뷰 대기', 'jql': 'status = Review'}]).single.jql, 'status = Review');
    final c = JiraCounts.parse({'assigned': 12, 'reported': 5});
    expect((c.assigned, c.reported, c.watching), (12, 5, null));
    expect(JiraUser.parseList([{'id': 'a', 'name': 'Ann'}, {'x': 1}]).single.name, 'Ann');
    expect(JiraIssueRow.parseList({'issues': [{'key': 'PW-1', 'summary': '', 'status': {'name': 'x', 'category': 'done'}}]}).single.key, 'PW-1');
    expect(JiraIssueRow.parseList([{'key': 'PW-2', 'summary': '', 'status': {'name': 'x', 'category': 'done'}}]).single.key, 'PW-2');
  });

  test('댓글 조각은 서버 모양으로 바뀐다', () {
    final parts = [const JiraCommentPart.text('확인 부탁 '), const JiraCommentPart.mention(JiraUser(id: 'acc:1', name: 'Kim'))];
    expect(parts.map((p) => p.toJson()).toList(), [
      {'text': '확인 부탁 '},
      {'mention': {'id': 'acc:1', 'name': 'Kim'}},
    ]);
  });

  test('알림: at·status·read를 읽는다 (없으면 null)', () {
    final n = JiraNotice.parse({
      'site_id': 's1',
      'kind': 'mentioned',
      'issue_key': 'PW-45',
      'summary': 's',
      'actor': '이OO',
      'url': 'https://j/browse/PW-45',
      'key': 'mentioned:10',
      'at': '2026-12-02T00:50:00Z',
      'status': {'name': 'In Progress', 'category': 'in_progress'},
      'read': true,
    })!;
    expect((n.at, n.status?.category, n.read), (DateTime.utc(2026, 12, 2, 0, 50), JiraStatusCategory.inProgress, true));
    expect(n.commentId, '10');
    final old = JiraNotice.parse({'site_id': 's1', 'kind': 'assigned', 'issue_key': 'PW-1', 'url': 'u', 'key': 'assigned:PW-1:t'})!;
    expect((old.at, old.status, old.read, old.commentId), (null, null, null, null));
  });

  test('오류 코드: jql 문구, needs_screen, unknown_result, 7.3 코드', () {
    expect(JiraError.of(const ApiException(400, 'jql', {'error': 'jql', 'message': "Field 'x' does not exist"})),
        const JiraError(JiraErrorKind.jql, "Field 'x' does not exist"));
    expect(JiraError.of(const ApiException(422, 'needs_screen')).kind, JiraErrorKind.needsScreen);
    expect(JiraError.of(const ApiException(504, 'unknown_result')).kind, JiraErrorKind.unknownResult);
    expect(JiraError.of(const ApiException(400, 'jql', {'error': 'jql'})), const JiraError(JiraErrorKind.jql));
    expect(JiraError.of(const ApiException(401, 'unauthorized')).kind, JiraErrorKind.unauthorized);
    expect(JiraError.of(const ApiException(404, 'not_found')).kind, JiraErrorKind.notFound);
    expect(JiraError.of(const ApiException(400, 'bad_request')).kind, JiraErrorKind.badRequest);
    expect(JiraError.of(const ApiException(502, 'network')), const JiraError(JiraErrorKind.other, 'network'));
    expect(JiraError.of(StateError('x')).kind, JiraErrorKind.other);
  });
}
