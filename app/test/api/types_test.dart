import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';

Map<String, Object?> sessionJson([Map<String, Object?> over = const {}]) => {
  'id': 'abcdef1234567890',
  'project_id': 'p1',
  'workspace': r'C:\git\pitwall',
  'branch': 'main',
  'origin': {'kind': 'observed'},
  'status': 'working',
  'current_activity': 'Bash: cargo test',
  'last_prompt': '테스트 돌려줘',
  'pending': null,
  'stale': false,
  'started_at': '2026-11-30T01:02:03Z',
  'updated_at': '2026-11-30T01:05:00Z',
  ...over,
};

void main() {
  group('Status', () {
    test('서버 값 8개를 읽는다', () {
      expect(Status.parse('starting'), Status.starting);
      expect(Status.parse('working'), Status.working);
      expect(Status.parse('needs_permission'), Status.needsPermission);
      expect(Status.parse('needs_input'), Status.needsInput);
      expect(Status.parse('idle'), Status.idle);
      expect(Status.parse('ended'), Status.ended);
      expect(Status.parse('failed'), Status.failed);
      expect(Status.parse('stopped'), Status.stopped);
    });

    test('모르는 값과 문자열이 아닌 값은 unknown', () {
      expect(Status.parse('compacting'), Status.unknown);
      expect(Status.parse(null), Status.unknown);
      expect(Status.parse(3), Status.unknown);
    });

    test('살아 있음/대기/끝남 분류', () {
      expect(Status.needsInput.isWaiting, isTrue);
      expect(Status.working.isWaiting, isFalse);
      expect(Status.stopped.isFinished, isTrue);
      expect(Status.idle.isFinished, isFalse);
      expect(Status.unknown.isFinished, isFalse);
    });
  });

  group('Session.fromJson', () {
    test('status_since: 있으면 읽고, 옛 서버(없음)면 null', () {
      expect(
        Session.fromJson(sessionJson({'status_since': '2026-11-30T01:04:00Z'}))!.statusSince,
        DateTime.utc(2026, 11, 30, 1, 4),
      );
      expect(Session.fromJson(sessionJson())!.statusSince, isNull);
    });

    test('last_reply: 있으면 읽고, 없으면 null', () {
      expect(Session.fromJson(sessionJson({'last_reply': '테스트 통과'}))!.lastReply, '테스트 통과');
      expect(Session.fromJson(sessionJson())!.lastReply, isNull);
      expect(Session.fromJson(sessionJson({'last_reply': 3}))!.lastReply, isNull);
    });

    test('정상 세션', () {
      final s = Session.fromJson(sessionJson())!;
      expect(s.id, 'abcdef1234567890');
      expect(s.projectId, 'p1');
      expect(s.branch, 'main');
      expect(s.origin, isA<ObservedOrigin>());
      expect(s.status, Status.working);
      expect(s.currentActivity, 'Bash: cargo test');
      expect(s.lastPrompt, '테스트 돌려줘');
      expect(s.pending, isNull);
      expect(s.stale, isFalse);
      expect(s.startedAt, DateTime.utc(2026, 11, 30, 1, 2, 3));
      expect(s.key, 'abcdef1234567890');
      expect(s.name, 'main');
    });

    test('owned 세션의 key는 tag', () {
      final s = Session.fromJson(sessionJson({
        'origin': {'kind': 'owned', 'tag': 'tag-1'},
      }))!;
      expect((s.origin as OwnedOrigin).tag, 'tag-1');
      expect(s.key, 'tag-1');
    });

    test('모르는 상태값·필드·origin 종류가 와도 크래시하지 않는다', () {
      final s = Session.fromJson(sessionJson({
        'status': 'teleporting',
        'origin': {'kind': 'remote', 'where': 'mars'},
        'new_field': {'a': 1},
        'stale': 'yes',
        'started_at': 'not a date',
      }))!;
      expect(s.status, Status.unknown);
      expect(s.origin, isA<UnknownOrigin>());
      expect(s.key, s.id);
      expect(s.stale, isFalse);
      expect(s.startedAt, isNull);
    });

    test('필드가 빠지면 기본값', () {
      final s = Session.fromJson({'id': 's1'})!;
      expect(s.projectId, isNull);
      expect(s.workspace, '');
      expect(s.branch, isNull);
      expect(s.origin, isA<UnknownOrigin>());
      expect(s.status, Status.unknown);
      expect(s.name, 's1');
    });

    test('id가 없거나 문자열이 아니면 null', () {
      expect(Session.fromJson({'status': 'working'}), isNull);
      expect(Session.fromJson({'id': 5}), isNull);
      expect(Session.fromJson('nope'), isNull);
    });

    test('대기 요청: permission, input, 모르는 종류', () {
      final p = Session.fromJson(sessionJson({
        'status': 'needs_permission',
        'pending': {
          'kind': 'permission',
          'request_id': null,
          'tool_name': 'Bash',
          'summary': 'Bash: rm -rf node_modules',
        },
      }))!;
      final perm = p.pending as PermissionPending;
      expect(perm.requestId, isNull);
      expect(perm.toolName, 'Bash');
      expect(perm.summary, 'Bash: rm -rf node_modules');

      final i = Session.fromJson(sessionJson({
        'pending': {'kind': 'input', 'message': '어느 쪽으로 할까요?'},
      }))!;
      expect((i.pending as InputPending).message, '어느 쪽으로 할까요?');

      final u = Session.fromJson(sessionJson({
        'pending': {'kind': 'telepathy'},
      }))!;
      expect(u.pending, isNull);
    });

    test('workspace 이름은 / 와 \\ 모두 구분자', () {
      expect(Session.fromJson(sessionJson({'workspace': '/home/u/app-a/', 'branch': null}))!.name, 'app-a');
    });

    test('자동 이름은 브랜치, 없으면 폴더 이름. id는 붙이지 않는다 (orca)', () {
      Session s(String ws, String? branch) => Session.fromJson(sessionJson({'workspace': ws, 'branch': branch}))!;
      expect(s(r'C:\git\pitwall-jarama', 'jarama').name, 'jarama');
      expect(s('/w/app-login', 'feat/login').name, 'feat/login');
      expect(s(r'C:\git\pitwall', 'main').name, 'main');
      expect(s('/w/elsewhere', 'jarama').name, 'jarama');
      expect(s('/w/app-x', null).name, 'app-x');
      expect(s('/w/app-x', '').name, 'app-x');
    });
  });

  // 서버 `DELETE /api/sessions/:id` 규칙과 같다: 끝난 세션, 또는 stale observed 세션 (DESIGN.md 2.1).
  test('canDismiss: 끝났거나 stale observed', () {
    Session s(Status status, {bool stale = false, bool owned = false}) => Session.fromJson(sessionJson({
      'status': status.wire,
      'stale': stale,
      if (owned) 'origin': {'kind': 'owned', 'tag': 'tag-1'},
    }))!;
    expect(s(Status.ended).canDismiss, isTrue);
    expect(s(Status.stopped, owned: true).canDismiss, isTrue);
    expect(s(Status.working).canDismiss, isFalse);
    expect(s(Status.working, stale: true).canDismiss, isTrue);
    expect(s(Status.needsPermission, stale: true).canDismiss, isTrue);
    expect(s(Status.working, stale: true, owned: true).canDismiss, isFalse);
  });

  group('ProjectSummary.fromJson', () {
    test('정상과 누락', () {
      final p = ProjectSummary.fromJson({
        'id': 'p1',
        'name': 'pitwall',
        'path': r'C:\git\pitwall',
        'session_count': 2,
        'waiting_count': 1,
        'extra': 1,
      })!;
      expect(p.id, 'p1');
      expect(p.name, 'pitwall');
      expect(p.sessionCount, 2);
      expect(p.waitingCount, 1);
      final q = ProjectSummary.fromJson({'id': 'p2'})!;
      expect(q.name, 'p2');
      expect(q.sessionCount, 0);
      expect(ProjectSummary.fromJson({'name': 'x'}), isNull);
    });

    test('목록 파싱은 못 읽는 항목만 건너뛴다', () {
      final list = parseProjects([
        {'id': 'p1', 'name': 'a'},
        42,
        {'name': 'no id'},
      ]);
      expect(list.map((p) => p.id), ['p1']);
      expect(parseProjects({'not': 'a list'}), isEmpty);
      expect(parseSessions([sessionJson(), 'x', {}]).length, 1);
    });
  });

  group('BoardEvent.parse', () {

    test('session.upserted', () {
      final e = BoardEvent.parse(
        '{"type":"session.upserted","session":{"id":"s1","status":"idle"}}',
      );
      expect(e, isA<SessionUpserted>());
      expect((e as SessionUpserted).session.status, Status.idle);
    });

    test('session.removed', () {
      final e = BoardEvent.parse('{"type":"session.removed","session_id":"s1"}');
      expect((e as SessionRemoved).sessionId, 's1');
    });

    test('board.snapshot_begin / board.snapshot_end', () {
      expect(BoardEvent.parse('{"type":"board.snapshot_begin"}'), isA<BoardSnapshotBegin>());
      expect(BoardEvent.parse('{"type":"board.snapshot_end"}'), isA<BoardSnapshotEnd>());
    });

    test('pty.output', () {
      final e = BoardEvent.parse('{"type":"pty.output","session_id":"s1","data":"aGk="}');
      expect((e as PtyOutputEvent).sessionId, 's1');
      expect(e.data, 'aGk=');
      expect(e.reset, isFalse);
      final r = BoardEvent.parse('{"type":"pty.output","session_id":"s1","data":"aGk=","reset":true}');
      expect((r as PtyOutputEvent).reset, isTrue);
      expect(BoardEvent.parse('{"type":"pty.output","session_id":"s1"}'), isNull);
    });

    test('pty.input_failed', () {
      final e = BoardEvent.parse('{"type":"pty.input_failed","session_id":"t1"}');
      expect((e as PtyInputFailed).sessionId, 't1');
      expect(BoardEvent.parse('{"type":"pty.input_failed"}'), isNull);
    });

    test('answerableRequestId: needs_permission이고 request_id가 있을 때만', () {
      Session with_(String status, String? rid) => Session.fromJson(sessionJson({
        'status': status,
        'pending': {'kind': 'permission', 'request_id': rid, 'tool_name': 'Bash', 'summary': 's'},
      }))!;
      expect(with_('needs_permission', 'r1').answerableRequestId, 'r1');
      expect(with_('needs_permission', null).answerableRequestId, isNull);
      expect(with_('working', 'r1').answerableRequestId, isNull);
    });

    test('Decision 값', () {
      expect(Decision.allow.wire, 'allow');
      expect(Decision.deny.wire, 'deny');
    });

    test('쓰지 않는 이벤트와 모르는 type은 IgnoredEvent (memory.changed는 M5.5부터 MemoryChanged)', () {
      for (final t in ['request.created', 'request.resolved', 'brand.new']) {
        final e = BoardEvent.parse('{"type":"$t","session_id":"s1"}');
        expect(e, isA<IgnoredEvent>(), reason: t);
        expect((e as IgnoredEvent).type, t);
      }
    });

    test('깨진 메시지는 null', () {
      expect(BoardEvent.parse('not json'), isNull);
      expect(BoardEvent.parse('[1,2]'), isNull);
      expect(BoardEvent.parse('{"no":"type"}'), isNull);
      expect(BoardEvent.parse('{"type":"session.upserted","session":{"status":"idle"}}'), isNull);
      expect(BoardEvent.parse('{"type":"session.removed"}'), isNull);
    });
  });
}
