// 탭 이름 바꾸기 (DESIGN.md 6.1 `PATCH /api/sessions/:id`). 이름 파싱과 REST 경로·본문.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/restore_types.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';

const token = 'rename-token-0123456789';

void main() {
  group('이름', () {
    Session parse(Object? name) =>
        Session.fromJson({'id': 'abcdef1234567890', 'workspace': r'C:\git\pitwall', 'name': name})!;

    test('서버 이름이 있으면 그 이름, 없거나 비었으면 자동 이름', () {
      expect(parse('로그인 고치기').name, '로그인 고치기');
      expect(parse('로그인 고치기').customName, '로그인 고치기');
      expect(parse('로그인 고치기').autoName, 'pitwall · abcdef12');
      for (final v in [null, '', '   ', 5]) {
        expect(parse(v).name, 'pitwall · abcdef12', reason: '$v');
        expect(parse(v).customName, isNull, reason: '$v');
      }
    });

    test('이어서 하기 목록도 이름이 먼저', () {
      final r = Resumable.fromJson({
        'session_id': 'abc',
        'project_id': 'p1',
        'workspace': r'C:\git\app',
        'branch': 'feat/x',
        'name': '로그인',
      })!;
      expect(r.label, '로그인');
    });
  });

  group('REST', () {
    late HttpServer server;
    late PitwallApi api;
    final seen = <(String, String, Object?)>[];
    var status = HttpStatus.ok;

    setUp(() async {
      seen.clear();
      status = HttpStatus.ok;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((r) async {
        final text = await utf8.decoder.bind(r).join();
        expect(r.headers.value(HttpHeaders.authorizationHeader), 'Bearer $token');
        final body = text.isEmpty ? null : jsonDecode(text);
        seen.add((r.method, r.requestedUri.path, body));
        r.response.statusCode = status;
        r.response.headers.contentType = ContentType.json;
        r.response.write(jsonEncode(status == HttpStatus.ok
            ? {'id': 's 1', 'name': (body as Map?)?['name']}
            : {'error': 'name is longer than 40 characters'}));
        await r.response.close();
      });
      api = PitwallApi(RuntimeInfo(port: server.port, token: token, pid: 1));
    });

    tearDown(() => server.close(force: true));

    test('PATCH /api/sessions/:id, 이름 또는 null', () async {
      await api.renameSession('s 1', '로그인');
      await api.renameSession('s 1', null);
      expect([for (final r in seen) (r.$1, r.$2)], [('PATCH', '/api/sessions/s%201'), ('PATCH', '/api/sessions/s%201')]);
      expect(seen[0].$3, {'name': '로그인'});
      expect(seen[1].$3, {'name': null});
    });

    test('400이면 ApiException', () async {
      status = HttpStatus.badRequest;
      await expectLater(
        api.renameSession('s1', 'x' * 41),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 400)),
      );
    });
  });
}
