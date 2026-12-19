// 팀 API 타입·이벤트·REST (DESIGN.md 4.9, 6.1 "팀", 6.2 team.*).
// 파싱은 관대하게(모르는 필드·상태값 허용), REST는 가짜 HttpServer로 경로·본문·오류 코드를 확인한다.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/launch_types.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/team_types.dart';
import 'package:pitwall_app/api/types.dart';

const token = 'team-token-0123456789';

Map<String, Object?> teamJson({String id = 'ab12cd34', String name = '리뷰', bool paused = false}) => {
  'id': id,
  'project_id': 'p1',
  'name': name,
  'members': ['00000000-0000-0000-0000-000000000000'],
  'paused': paused,
  'created_at': '2026-12-09T01:02:03Z',
};

Map<String, Object?> messageJson({int id = 1, Object? from, Object? deliveries}) => {
  'id': id,
  'team_id': 'ab12cd34',
  'at': '2026-12-09T01:02:03Z',
  'from': from,
  'from_name': from == null ? null : '리뷰어',
  'to': ['s1', 's2'],
  'text': '안녕',
  'deliveries': deliveries ?? {'s1': 'delivered', 's2': 'queued'},
};

void main() {
  group('Team', () {
    test('읽기: 모르는 필드는 무시, paused 없으면 false', () {
      final t = Team.fromJson({...teamJson(), 'future': 1})!;
      expect((t.id, t.projectId, t.name, t.paused), ('ab12cd34', 'p1', '리뷰', false));
      expect(Team.fromJson({'id': 'x', 'project_id': 'p1', 'name': 'n'})!.paused, isFalse);
      expect(Team.fromJson(teamJson(paused: true))!.paused, isTrue);
    });

    test('id가 없거나 모양이 틀리면 null, 목록은 그 항목만 건너뛴다', () {
      expect(Team.fromJson({'name': 'n'}), isNull);
      expect(Team.fromJson({'id': ''}), isNull);
      expect(Team.fromJson(5), isNull);
      expect(
        parseTeams([
          teamJson(id: 'a'),
          5,
          {'id': 3},
          teamJson(id: 'b'),
        ]).map((t) => t.id),
        ['a', 'b'],
      );
      expect(parseTeams('x'), isEmpty);
    });
  });

  group('리더·계획', () {
    Map<String, Object?> task(Object? status, {int id = 1}) => {
      'id': id,
      'title': '화면',
      'assignee': '철수',
      'deps': [0],
      'status': status,
    };

    test('parses_plan_and_tasks', () {
      final t = Team.fromJson({
        ...teamJson(),
        'plan': {
          'state': 'started',
          'tasks': [
            {...task('running'), 'result': '끝'},
            task('done', id: 2),
          ],
          'new_members': [
            {'name': '영희', 'duty': '검수', 'face': 3},
            {'name': '민수'},
          ],
        },
      })!;
      final p = t.plan!;
      expect(p.started, isTrue);
      expect(p.tasks.map((x) => (x.id, x.status, x.assignee)), [(1, TaskStatus.running, '철수'), (2, TaskStatus.done, '철수')]);
      expect(p.tasks.map((x) => x.deps), [
        [0],
        [0],
      ]);
      expect(p.tasks[0].result, '끝');
      expect(p.tasks[1].result, isNull);
      // 팀 JSON에는 spec이 없다(서버가 뺀다).
      expect(p.tasks[0].spec, '');
      expect(p.newMembers.map((m) => (m.name, m.duty, m.face)), [('영희', '검수', 3), ('민수', null, null)]);
      expect(Team.fromJson({...teamJson(), 'plan': {'state': 'proposed', 'tasks': [], 'new_members': []}})!.plan!.started,
          isFalse);
      expect(Team.fromJson({...teamJson(), 'plan': null})!.plan, isNull);
      expect(Team.fromJson(teamJson())!.plan, isNull);
    });

    test('unknown_task_status_is_pending', () {
      final p = Team.fromJson({
        ...teamJson(),
        'plan': {
          'state': 'proposed',
          'tasks': [task('whatever'), task(null, id: 2), 5],
        },
      })!.plan!;
      expect(p.tasks.map((x) => x.status), [TaskStatus.pending, TaskStatus.pending]);
    });

    test('leader_tag_parsed', () {
      expect(Team.fromJson({...teamJson(), 'leader': 'tag-1'})!.leader, 'tag-1');
      expect(Team.fromJson(teamJson())!.leader, isNull);
      expect(Team.fromJson({...teamJson(), 'leader': 3})!.leader, isNull);
    });

    test('with_paused_keeps_leader_and_plan', () {
      final t = Team.fromJson({
        ...teamJson(),
        'leader': 'tag-1',
        'plan': {'state': 'proposed', 'tasks': [], 'new_members': []},
      })!;
      final p = t.withPaused(true);
      expect((p.leader, p.plan, p.paused), ('tag-1', t.plan, true));
    });

    test('member_spec_serializes_leader_only_when_true', () {
      expect(const TeamMemberSpec(name: 'a').toJson(), {'name': 'a'});
      expect(const TeamMemberSpec(name: 'a', leader: true).toJson(), {'name': 'a', 'leader': true});
    });
  });

  group('TeamMessage', () {
    test('ask_message_has_options', () {
      final m = TeamMessage.fromJson({
        ...messageJson(),
        'kind': 'ask',
        'options': ['예', '아니오', 3],
        'task': 4,
        'answer': '예',
      })!;
      expect((m.kind, m.task, m.answer), (TeamMessageKind.ask, 4, '예'));
      expect(m.options, ['예', '아니오']);
      final plain = TeamMessage.fromJson(messageJson())!;
      expect(plain.options, isEmpty);
      expect((plain.task, plain.answer), (null, null));
      for (final k in ['plan', 'permission', 'task']) {
        expect(TeamMessage.fromJson({...messageJson(), 'kind': k})!.kind.wire, k);
      }
      expect(TeamMessage.fromJson({...messageJson(), 'kind': 'zzz'})!.kind, TeamMessageKind.unknown);
    });

    test('kind_defaults_to_message_and_parses_reply', () {
      expect(TeamMessage.fromJson({'id': 1, 'team_id': 't'})!.kind, TeamMessageKind.message);
      expect(TeamMessage.fromJson({'id': 1, 'team_id': 't', 'kind': 'reply'})!.isReply, isTrue);
      expect(TeamMessage.fromJson({'id': 1, 'team_id': 't', 'kind': 'zzz'})!.kind, TeamMessageKind.unknown);
    });

    test('읽기: from null = 사용자, 전달 상태 맵', () {
      final m = TeamMessage.fromJson(messageJson())!;
      expect((m.id, m.teamId, m.from, m.fromName, m.text), (1, 'ab12cd34', null, null, '안녕'));
      expect(m.to, ['s1', 's2']);
      expect(m.at, DateTime.utc(2026, 12, 9, 1, 2, 3));
      expect(m.deliveries, {'s1': DeliveryState.delivered, 's2': DeliveryState.queued});
      expect(m.fromUser, isTrue);
      final s = TeamMessage.fromJson(messageJson(from: 's9'))!;
      expect((s.from, s.fromName, s.fromUser), ('s9', '리뷰어', false));
      // from null + from_name = pitwall 안내(소개 메시지), 사용자가 아니다.
      final intro = TeamMessage.fromJson({...messageJson(), 'from_name': 'pitwall'})!;
      expect((intro.from, intro.fromName, intro.fromUser), (null, 'pitwall', false));
    });

    test('모르는 전달 상태는 unknown, 모르는 필드는 무시', () {
      final m = TeamMessage.fromJson({
        ...messageJson(deliveries: {'s1': 'teleported', 's2': 'held', 's3': 7, 's4': 'dropped'}),
        'extra': true,
      })!;
      expect(m.deliveries, {
        's1': DeliveryState.unknown,
        's2': DeliveryState.held,
        's3': DeliveryState.unknown,
        's4': DeliveryState.dropped,
      });
    });

    test('id·team_id가 없으면 null, 나머지는 기본값', () {
      expect(TeamMessage.fromJson({'team_id': 't'}), isNull);
      expect(TeamMessage.fromJson({'id': 1}), isNull);
      final m = TeamMessage.fromJson({'id': 2, 'team_id': 't'})!;
      expect(m.to, isEmpty);
      expect(m.deliveries, isEmpty);
      expect((m.text, m.at), ('', null));
      expect(parseTeamMessages([messageJson(id: 1), 'x', messageJson(id: 2)]).map((m) => m.id), [1, 2]);
    });
  });

  group('이벤트', () {
    test('team.upserted · team.removed · team.message · team.paused', () {
      final up = BoardEvent.parse(jsonEncode({'type': 'team.upserted', 'team': teamJson()}));
      expect((up as TeamUpserted).team.name, '리뷰');
      final rm = BoardEvent.parse('{"type":"team.removed","team_id":"ab12cd34"}');
      expect((rm as TeamRemoved).teamId, 'ab12cd34');
      final msg = BoardEvent.parse(jsonEncode({'type': 'team.message', 'message': messageJson()}));
      expect((msg as TeamMessageEvent).message.id, 1);
      final pa = BoardEvent.parse('{"type":"team.paused","team_id":"ab12cd34"}');
      expect((pa as TeamPausedEvent).teamId, 'ab12cd34');
    });

    test('필수 값이 없으면 null(크래시 없음)', () {
      for (final j in [
        {'type': 'team.upserted'},
        {
          'type': 'team.upserted',
          'team': {'name': 'n'},
        },
        {'type': 'team.removed'},
        {
          'type': 'team.message',
          'message': {'id': 1},
        },
        {'type': 'team.paused', 'team_id': 3},
      ]) {
        expect(BoardEvent.parse(jsonEncode(j)), isNull, reason: '$j');
      }
    });
  });

  test('Session.team: 팀 id, 비었거나 문자열이 아니면 null', () {
    expect(Session.fromJson({'id': 's1', 'team': 'ab12cd34'})!.team, 'ab12cd34');
    for (final v in [null, '', 5]) {
      expect(Session.fromJson({'id': 's1', 'team': v})!.team, isNull, reason: '$v');
    }
  });

  test('새 세션 요청: team은 있을 때만 싣는다', () {
    const base = CreateSessionRequest(projectId: 'p1', location: LaunchLocation.mainFolder);
    expect(base.toJson().containsKey('team'), isFalse);
    const withTeam = CreateSessionRequest(projectId: 'p1', location: LaunchLocation.mainFolder, team: 'ab12cd34');
    expect(withTeam.toJson()['team'], 'ab12cd34');
    expect(withTeam == base, isFalse);
    expect(withTeam.toJson().containsKey('member'), isFalse);
    const withMember = CreateSessionRequest(
      projectId: 'p1',
      location: LaunchLocation.mainFolder,
      team: 'ab12cd34',
      member: TeamMemberSpec(name: '프론트', face: 2),
    );
    expect(withMember.toJson()['member'], {'name': '프론트', 'face': 2});
  });

  group('REST', () {
    late HttpServer server;
    late PitwallApi api;
    final seen = <(String, String, Object?)>[];
    int status = HttpStatus.ok;
    Object? reply;

    setUp(() async {
      seen.clear();
      status = HttpStatus.ok;
      reply = null;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((r) async {
        final text = await utf8.decoder.bind(r).join();
        expect(r.headers.value(HttpHeaders.authorizationHeader), 'Bearer $token');
        seen.add((r.method, r.requestedUri.path, text.isEmpty ? null : jsonDecode(text)));
        r.response.statusCode = status;
        if (reply != null) {
          r.response.headers.contentType = ContentType.json;
          r.response.write(jsonEncode(reply));
        }
        await r.response.close();
      });
      api = PitwallApi(RuntimeInfo(port: server.port, token: token, pid: 1));
    });

    tearDown(() => server.close(force: true));

    test('만들기·이름 바꾸기: 경로·본문, 응답은 Team', () async {
      status = HttpStatus.created;
      reply = {...teamJson(), 'agent': 'codex'};
      final made = await api.createTeam('p 1', '리뷰', agent: Agent.codex);
      expect(made.id, 'ab12cd34');
      expect(made.withPaused(true).agent, Agent.codex);
      status = HttpStatus.ok;
      reply = teamJson(name: '새 이름');
      expect((await api.renameTeam('ab12cd34', '새 이름')).name, '새 이름');
      expect(
        [for (final r in seen) (r.$1, r.$2)],
        [('POST', '/api/projects/p%201/teams'), ('PATCH', '/api/teams/ab12cd34')],
      );
      expect(
        [for (final r in seen) r.$3],
        [
          {'name': '리뷰', 'agent': 'codex'},
          {'name': '새 이름'},
        ],
      );
    });

    test('지우기·멤버 빼기·이어가기는 204', () async {
      status = HttpStatus.noContent;
      await api.deleteTeam('t1');
      await api.removeMember('t1', 's 1');
      await api.resumeTeam('t1');
      expect(
        [for (final r in seen) (r.$1, r.$2)],
        [('DELETE', '/api/teams/t1'), ('DELETE', '/api/teams/t1/members/s%201'), ('POST', '/api/teams/t1/resume')],
      );
    });

    test('멤버 넣기: PUT, 응답은 Session(team 포함)', () async {
      reply = {'id': 's1', 'team': 't1'};
      final s = await api.addMember('t1', 's1');
      expect((s.id, s.team), ('s1', 't1'));
      expect((seen.single.$1, seen.single.$2), ('PUT', '/api/teams/t1/members/s1'));
    });

    test('팀원 그림 바꾸기: PATCH, 응답은 Team(profiles 포함)', () async {
      reply = {
        ...teamJson(),
        'profiles': {
          's 1': {'face': 6, 'duty': '화면만'},
          's2': {'face': 99, 'duty': null},
          's3': 3,
        },
      };
      final t = await api.setMemberFace('t1', 's 1', 6);
      expect(t.profiles, {'s 1': const TeamProfile(face: 6, duty: '화면만'), 's2': const TeamProfile(face: 11)});
      expect((seen.single.$1, seen.single.$2), ('PATCH', '/api/teams/t1/members/s%201'));
      expect(seen.single.$3, {'face': 6});
    });

    test('메시지 읽기: 못 읽는 항목은 건너뛴다', () async {
      reply = [messageJson(id: 1), 3, messageJson(id: 2, from: 's1')];
      final list = await api.teamMessages('t1');
      expect(list.map((m) => m.id), [1, 2]);
      expect((seen.single.$1, seen.single.$2), ('GET', '/api/teams/t1/messages'));
    });

    test('계획 시작·취소·질문 답', () async {
      reply = {...teamJson(), 'plan': {'state': 'started', 'tasks': [], 'new_members': []}};
      expect((await api.startPlan('t1')).plan!.started, isTrue);
      await api.startPlan('t1', permission: ClaudePermission.auto);
      await api.startPlan('t1', permission: ClaudePermission.claude);
      status = HttpStatus.noContent;
      reply = null; // 204는 본문이 없어야 한다 (남아 있으면 연결이 깨진다)
      await api.cancelPlan('t1');
      status = HttpStatus.created;
      reply = {...messageJson(id: 9), 'kind': 'ask', 'answer': '예'};
      expect((await api.answerAsk('t1', 9, '예')).answer, '예');
      expect([for (final r in seen) (r.$1, r.$2)], [
        ('POST', '/api/teams/t1/plan/start'),
        ('POST', '/api/teams/t1/plan/start'),
        ('POST', '/api/teams/t1/plan/start'),
        ('POST', '/api/teams/t1/plan/cancel'),
        ('POST', '/api/teams/t1/asks/9'),
      ]);
      expect(seen[1].$3, {'claude_permission': ClaudePermission.auto.wire});
      expect(seen[2].$3, anyOf(isNull, isEmpty));
      expect(seen[4].$3, {'text': '예'});
      status = HttpStatus.conflict;
      reply = {'error': 'already_answered'};
      await expectLater(
        api.answerAsk('t1', 9, 'x'),
        throwsA(isA<ApiException>().having((e) => e.serverMessage, 'code', 'already_answered')),
      );
    });

    test('보내기: to는 "all" 또는 목록 그대로, 응답은 TeamMessage', () async {
      status = HttpStatus.created;
      reply = messageJson(id: 7);
      expect((await api.sendTeamMessage('t1', null, '안녕')).id, 7);
      await api.sendTeamMessage('t1', ['s1', 's2'], '둘에게');
      expect(seen[0].$3, {'to': 'all', 'text': '안녕'});
      expect(seen[1].$3, {
        'to': ['s1', 's2'],
        'text': '둘에게',
      });
      expect((seen[0].$1, seen[0].$2), ('POST', '/api/teams/t1/messages'));
    });

    test('오류 코드는 ApiException.serverMessage', () async {
      status = HttpStatus.conflict;
      reply = {'error': 'team_paused'};
      await expectLater(
        api.sendTeamMessage('t1', null, 'x'),
        throwsA(isA<ApiException>().having((e) => e.serverMessage, 'code', 'team_paused')),
      );
      status = HttpStatus.badRequest;
      reply = {'error': 'invalid_name'};
      await expectLater(
        api.createTeam('p1', ''),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 400)),
      );
    });

    test('응답을 못 읽으면 FormatException', () async {
      status = HttpStatus.created;
      reply = {'nope': 1};
      await expectLater(api.createTeam('p1', 'x'), throwsFormatException);
    });
  });
}
