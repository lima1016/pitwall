// Jira 쉽게 쓰기 API 타입 (spec 2026-12-02-jira-easy §7·§8·§9). 서버 응답 모양 그대로 파싱하고,
// REST는 가짜 HttpServer로 경로·본문·오류 코드를 확인한다.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/jira_types.dart';
import 'package:pitwall_app/api/runtime.dart';

Map<String, Object?> _row(String key, {String cat = 'in_progress'}) => {
  'key': key,
  'summary': '$key 제목',
  'status': {'name': 'S', 'category': cat},
};

void main() {
  group('파싱', () {
    test('보드 목록: project_key는 선택, 깨진 줄은 버린다', () {
      final b = JiraBoard.parseList({
        'boards': [
          {'id': 123, 'name': 'PW 보드', 'type': 'scrum', 'project_key': 'PW'},
          {'id': 7, 'name': 'Ops', 'type': 'kanban'},
          {'name': 'no id', 'type': 'scrum'},
          'garbage',
        ],
      });
      expect(b, hasLength(2));
      expect((b[0].id, b[0].name, b[0].scrum, b[0].projectKey), (123, 'PW 보드', true, 'PW'));
      expect((b[1].id, b[1].scrum, b[1].projectKey), (7, false, null));
      expect(JiraBoard.parseList(null), isEmpty);
    });

    test('범위 JQL과 줄의 parent(에픽)', () {
      final t = JiraTeam.parse({
        'scope': {'kind': 'sprint', 'name': 'S', 'jql': 'sprint = 7'},
        'counts': <String, Object?>{},
      })!;
      expect(t.scope.jql, 'sprint = 7');
      expect(JiraTeam.parse({'scope': {'kind': 'sprint', 'name': 'S'}})!.scope.jql, '', reason: '예전 서버');
      final r = JiraIssueRow.parse({
        'key': 'PW-2',
        'summary': 's',
        'status': {'name': 'To Do', 'category': 'todo'},
        'parent': {'key': 'PW-1', 'summary': '에픽'},
      })!;
      expect((r.parent?.key, r.parent?.summary), ('PW-1', '에픽'));
      expect(JiraIssueRow.parse({'key': 'PW-3', 'parent': 'x'})!.parent, isNull);
      final d = JiraIssueDetail.parse({
        'key': 'PW-2',
        'parent': {'key': 'PW-1', 'summary': '에픽'},
        'comments': <Object>[],
      })!;
      expect(d.parent?.key, 'PW-1');
      expect(d.row.parent?.key, 'PW-1');
    });

    test('팀 현황: 범위·숫자·팀원·먼저 챙길 이슈', () {
      final t = JiraTeam.parse({
        'scope': {'kind': 'sprint', 'name': 'Sprint 12', 'start': '2026-11-25T00:00:00Z', 'end': '2026-12-09T00:00:00Z'},
        'total': 46,
        'counts': {
          'todo': 10,
          'in_progress': 20,
          'done': 16,
          'stalled': 3,
          'overdue': 4,
          'unassigned': 2,
          'stale': 5,
        },
        'stalled_available': true,
        'people': [
          {
            'user': {'id': 'acc:1', 'name': 'Kim'},
            'todo': 2,
            'in_progress': 3,
            'done': 1,
            'stalled': 1,
            'overdue': 0,
            'issues': [_row('PW-1'), _row('PW-2', cat: 'done')],
          },
          {'todo': 1},
        ],
        'attention': [
          {'issue': _row('PW-3'), 'reason': 'flagged'},
          {'issue': _row('PW-4'), 'reason': 'overdue', 'days': 3},
          {'issue': _row('PW-5'), 'reason': 'stalled_status'},
          {'issue': _row('PW-6'), 'reason': 'unassigned'},
          {'issue': _row('PW-7'), 'reason': 'stale', 'days': 20},
          {'issue': _row('PW-8'), 'reason': 'something_new'},
          {'reason': 'flagged'},
        ],
      })!;
      expect((t.scope.kind, t.scope.name), (JiraTeamScopeKind.sprint, 'Sprint 12'));
      expect((t.scope.start, t.scope.end), (DateTime.utc(2026, 11, 25), DateTime.utc(2026, 12, 9)));
      expect(t.total, 46);
      final c = t.counts;
      expect((c.todo, c.inProgress, c.done, c.stalled, c.overdue, c.unassigned, c.stale), (10, 20, 16, 3, 4, 2, 5));
      expect(t.stalledAvailable, isTrue);
      expect(t.people, hasLength(1), reason: 'user 없는 줄은 버린다');
      final p = t.people.single;
      expect((p.user.name, p.todo, p.inProgress, p.done, p.stalled, p.overdue, p.total), ('Kim', 2, 3, 1, 1, 0, 6));
      expect(p.issues.map((r) => r.key), ['PW-1', 'PW-2']);
      expect(t.attention.map((a) => (a.issue.key, a.reason, a.days)), [
        ('PW-3', JiraAttentionReason.flagged, null),
        ('PW-4', JiraAttentionReason.overdue, 3),
        ('PW-5', JiraAttentionReason.stalledStatus, null),
        ('PW-6', JiraAttentionReason.unassigned, null),
        ('PW-7', JiraAttentionReason.stale, 20),
      ]);
    });

    test('팀 현황: 칸반 범위, 빠진 값은 0·false, 모양이 틀리면 null', () {
      final t = JiraTeam.parse({
        'scope': {'kind': 'board_filter', 'name': 'Ops'},
        'counts': {},
      })!;
      expect((t.scope.kind, t.scope.start, t.scope.end), (JiraTeamScopeKind.boardFilter, null, null));
      expect((t.total, t.counts.todo, t.counts.stale, t.stalledAvailable), (0, 0, 0, false));
      expect(t.people, isEmpty);
      expect(t.attention, isEmpty);
      expect(JiraTeam.parse(null), isNull);
      expect(JiraTeam.parse({'total': 1}), isNull, reason: 'scope 없음');
    });

    test('오류 코드: too_many, no_active_sprint, unknown_result', () {
      expect(JiraError.of(const ApiException(422, 'too_many')).kind, JiraErrorKind.tooMany);
      expect(JiraError.of(const ApiException(404, 'no_active_sprint')).kind, JiraErrorKind.noActiveSprint);
      expect(JiraError.of(const ApiException(504, 'unknown_result')).kind, JiraErrorKind.unknownResult);
      expect(JiraError.of(const ApiException(403, null)).kind, JiraErrorKind.unauthorized);
    });
  });

  group('REST', () {
    late HttpServer server;
    late PitwallApi api;
    final requests = <(String, String, Object?)>[];
    var status = HttpStatus.ok;
    Object? body;

    setUp(() async {
      requests.clear();
      status = HttpStatus.ok;
      body = null;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((r) async {
        final text = await utf8.decoder.bind(r).join();
        requests.add((r.method, r.requestedUri.toString().replaceFirst('http://${r.requestedUri.authority}', ''),
            text.isEmpty ? null : jsonDecode(text)));
        r.response.statusCode = status;
        if (body != null) {
          r.response.headers.contentType = ContentType.json;
          r.response.write(jsonEncode(body));
        }
        await r.response.close();
      });
      api = PitwallApi(RuntimeInfo(port: server.port, token: 't', pid: 1));
    });

    tearDown(() async {
      api.close();
      await server.close(force: true);
    });

    test('보드·플래그 필드', () async {
      body = {
        'boards': [
          {'id': 1, 'name': 'B', 'type': 'scrum'},
        ],
      };
      expect((await api.jiraBoards('s 1')).single.id, 1);
      body = {'id': 'customfield_10021'};
      expect(await api.jiraFlaggedField('s1'), 'customfield_10021');
      body = <String, Object?>{};
      expect(await api.jiraFlaggedField('s1'), isNull);
      expect(requests.map((r) => '${r.$1} ${r.$2}'), [
        'GET /api/jira/s%201/boards',
        'GET /api/jira/s1/flagged-field',
        'GET /api/jira/s1/flagged-field',
      ]);
    });

    test('팀 현황: board_id·stalled_statuses를 보내고, too_many는 타입 있는 오류', () async {
      body = {
        'scope': {'kind': 'sprint', 'name': 'S'},
        'total': 1,
        'counts': {'todo': 1},
      };
      final t = await api.jiraTeam('s1', 123, stalledStatuses: ['10001']);
      expect(t.total, 1);
      expect(requests.single.$2, '/api/jira/s1/team');
      expect(requests.single.$3, {
        'board_id': 123,
        'stalled_statuses': ['10001'],
      });
      status = 422;
      body = {'error': 'too_many'};
      final err = await api.jiraTeam('s1', 123).then<Object?>((_) => null, onError: (Object e) => e);
      expect(JiraError.of(err!).kind, JiraErrorKind.tooMany);
    });

    test('담당자 후보·바꾸기', () async {
      body = [
        {'id': 'acc:1', 'name': 'Kim'},
      ];
      expect((await api.jiraAssignable('s1', 'PW-1', '김')).single.name, 'Kim');
      body = null;
      status = HttpStatus.noContent;
      await api.jiraAssign('s1', 'PW-1', 'acc:1');
      expect(requests[0].$1, 'GET');
      expect(Uri.parse(requests[0].$2).path, '/api/jira/s1/issues/PW-1/assignable');
      expect(Uri.parse(requests[0].$2).queryParameters, {'q': '김'});
      expect((requests[1].$1, requests[1].$2), ('PUT', '/api/jira/s1/issues/PW-1/assignee'));
      expect(requests[1].$3, {'id': 'acc:1'});
      status = 504;
      body = {'error': 'unknown_result'};
      final err = await api.jiraAssign('s1', 'PW-1', 'acc:1').then<Object?>((_) => null, onError: (Object e) => e);
      expect(JiraError.of(err!).kind, JiraErrorKind.unknownResult);
    });
  });
}
