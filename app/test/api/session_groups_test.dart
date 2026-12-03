// 세션 그룹 (DESIGN.md 8.1 "세션 그룹", 6.1 `/api/projects/:id/groups`, `PATCH /api/sessions/:id`).
// 파싱, 사이드바 나누기, REST 경로·본문.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/session_groups.dart';

const token = 'groups-token-0123456789';

Session session(String id, {String? group}) =>
    Session.fromJson({'id': id, 'workspace': r'C:\git\app', 'project_id': 'p1', 'group': ?group})!;

void main() {
  group('파싱', () {
    test('프로젝트 groups: 못 읽는 항목은 건너뛰고, 없으면 빈 목록', () {
      final p = ProjectSummary.fromJson({
        'id': 'p1',
        'name': 'app',
        'groups': [
          {'id': 'a1', 'name': '대응'},
          {'id': '', 'name': 'x'},
          {'id': 'b2'},
          5,
          {'id': 'c3', 'name': '개발'},
        ],
      })!;
      expect(p.groups, const [SessionGroup(id: 'a1', name: '대응'), SessionGroup(id: 'c3', name: '개발')]);
      expect(ProjectSummary.fromJson({'id': 'p1'})!.groups, isEmpty);
    });

    test('세션 group: 비었거나 문자열이 아니면 null', () {
      expect(session('s1', group: 'a1').group, 'a1');
      for (final v in [null, '', 5]) {
        expect(Session.fromJson({'id': 's1', 'group': v})!.group, isNull, reason: '$v');
      }
    });
  });

  group('나누기', () {
    const a = SessionGroup(id: 'a', name: '대응');
    const b = SessionGroup(id: 'b', name: '개발');

    test('그룹이 없으면 빈 목록(예전 모양)', () {
      expect(groupSessions([session('s1')], const []), isEmpty);
    });

    // v2 (2026-12-04): 그룹 없는 세션은 맨 위(제목 줄 없이), 그다음 그룹들.
    test('그룹 없음은 맨 앞·있을 때만, 그다음 저장 순서, 빈 그룹도, 모르는 id는 그룹 없음', () {
      final list = [session('s1', group: 'b'), session('s2'), session('s3', group: 'a'), session('s4', group: 'gone')];
      final sections = groupSessions(list, const [a, b, SessionGroup(id: 'c', name: '빈')]);
      expect([for (final x in sections) x.group?.id], [null, 'a', 'b', 'c']);
      expect(
        [for (final x in sections) x.sessions.map((s) => s.id).toList()],
        [
          ['s2', 's4'],
          ['s3'],
          ['s1'],
          <String>[],
        ],
      );
      expect(groupSessions([session('s1', group: 'a')], const [a]).map((x) => x.group?.id), ['a']);
    });
  });

  group('REST', () {
    late HttpServer server;
    late PitwallApi api;
    final seen = <(String, String, Object?)>[];

    setUp(() async {
      seen.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((r) async {
        final text = await utf8.decoder.bind(r).join();
        expect(r.headers.value(HttpHeaders.authorizationHeader), 'Bearer $token');
        final body = text.isEmpty ? null : jsonDecode(text);
        seen.add((r.method, r.requestedUri.path, body));
        r.response.headers.contentType = ContentType.json;
        if (r.method == 'POST') {
          r.response.statusCode = HttpStatus.created;
          r.response.write(jsonEncode({'id': 'a1', 'name': (body as Map)['name']}));
        } else {
          r.response.statusCode = r.method == 'DELETE' ? HttpStatus.noContent : HttpStatus.ok;
        }
        await r.response.close();
      });
      api = PitwallApi(RuntimeInfo(port: server.port, token: token, pid: 1));
    });

    tearDown(() => server.close(force: true));

    test('그룹 만들기·이름 바꾸기·순서 옮기기·풀기, 세션 옮기기는 group 키만', () async {
      expect(await api.createGroup('p 1', '대응'), const SessionGroup(id: 'a1', name: '대응'));
      await api.renameGroup('p 1', 'a1', 'CS');
      await api.moveGroup('p 1', 'a1', 0);
      await api.deleteGroup('p 1', 'a1');
      await api.setSessionGroup('s1', 'a1');
      await api.setSessionGroup('s1', null);
      expect(
        [for (final r in seen) (r.$1, r.$2)],
        [
          ('POST', '/api/projects/p%201/groups'),
          ('PATCH', '/api/projects/p%201/groups/a1'),
          ('PATCH', '/api/projects/p%201/groups/a1'),
          ('DELETE', '/api/projects/p%201/groups/a1'),
          ('PATCH', '/api/sessions/s1'),
          ('PATCH', '/api/sessions/s1'),
        ],
      );
      expect(
        [for (final r in seen) r.$3],
        [
          {'name': '대응'},
          {'name': 'CS'},
          {'position': 0},
          null,
          {'group': 'a1'},
          {'group': null},
        ],
      );
    });
  });
}
