// 사용량 API 타입 파싱과 가짜 서버로 요청 경로·헤더를 확인한다 (DESIGN.md 6.1, 9장 M5.4).

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/usage.dart';

void main() {
  group('ProjectUsage.fromJson', () {
    test('웹 ProjectUsage와 같은 모양을 읽는다', () {
      final u = ProjectUsage.fromJson({
        'total_cost_usd': 12.5,
        'by_model': [
          {
            'model': 'claude-opus',
            'input_tokens': 100,
            'output_tokens': 200,
            'thinking_tokens': 7,
            'cache_read_tokens': 3000,
            'cache_creation_tokens': 400,
            'cost_usd': 10.25,
          },
          {'model': 'claude-haiku', 'input_tokens': 1, 'cost_usd': 2.25},
        ],
        'sessions': [
          {'session_id': 's1', 'cost_usd': 12.5, 'input_tokens': 101},
        ],
      });
      expect(u.totalCostUsd, 12.5);
      expect(u.byModel, hasLength(2));
      final m = u.byModel.first;
      expect(m.model, 'claude-opus');
      expect(m.inputTokens, 100);
      expect(m.outputTokens, 200);
      expect(m.thinkingTokens, 7);
      expect(m.cacheReadTokens, 3000);
      expect(m.cacheCreationTokens, 400);
      expect(m.costUsd, 10.25);
      // 빠진 필드는 0
      expect(u.byModel[1].outputTokens, 0);
      expect(u.sessions.single.sessionId, 's1');
      expect(u.sessions.single.inputTokens, 101);
    });

    test('정수 비용과 큰 토큰 수', () {
      final u = ProjectUsage.fromJson({
        'total_cost_usd': 3,
        'by_model': [
          {'model': 'm', 'input_tokens': 9007199254740, 'cost_usd': 3},
        ],
      });
      expect(u.totalCostUsd, 3.0);
      expect(u.byModel.single.inputTokens, 9007199254740);
    });

    test('모르는 필드·숫자 아닌 값·못 읽는 항목은 건너뛴다', () {
      final u = ProjectUsage.fromJson({
        'total_cost_usd': 'abc',
        'extra': true,
        'by_model': [
          {'model': 'ok', 'input_tokens': 'x', 'cost_usd': null, 'new_field': 1},
          {'input_tokens': 5}, // 모델 이름 없음
          'not a map',
          {'model': ''},
        ],
        'sessions': 'nope',
      });
      expect(u.totalCostUsd, 0);
      expect(u.byModel.single.model, 'ok');
      expect(u.byModel.single.inputTokens, 0);
      expect(u.byModel.single.costUsd, 0);
      expect(u.sessions, isEmpty);
    });

    test('본문이 객체가 아니면 빈 결과', () {
      for (final v in [null, 1, 'x', <Object?>[]]) {
        final u = ProjectUsage.fromJson(v);
        expect(u.totalCostUsd, 0);
        expect(u.byModel, isEmpty);
        expect(u.sessions, isEmpty);
      }
    });

    test('NaN·무한대·음수 비용은 0으로 본다', () {
      final u = ProjectUsage.fromJson({
        'total_cost_usd': -1,
        'by_model': [
          {'model': 'm', 'cost_usd': double.nan, 'input_tokens': -4},
        ],
      });
      expect(u.totalCostUsd, 0);
      expect(u.byModel.single.costUsd, 0);
      expect(u.byModel.single.inputTokens, 0);
    });
  });

  group('PitwallApi.usage', () {
    late HttpServer server;
    final seen = <HttpRequest>[];
    var status = HttpStatus.ok;
    Object? body;

    setUp(() async {
      seen.clear();
      status = HttpStatus.ok;
      body = {
        'total_cost_usd': 1.5,
        'by_model': [
          {'model': 'm', 'cost_usd': 1.5},
        ],
        'sessions': <Object?>[],
      };
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((r) async {
        seen.add(r);
        r.response.statusCode = status;
        r.response.headers.contentType = ContentType.json;
        r.response.write(jsonEncode(body));
        await r.response.close();
      });
    });
    tearDown(() => server.close(force: true));

    test('GET /api/projects/:id/usage 를 토큰 헤더로 부르고 Origin을 붙이지 않는다', () async {
      final api = PitwallApi(RuntimeInfo(port: server.port, token: 'tok-123', pid: 1));
      addTearDown(api.close);
      final u = await api.usage('p/1 한');
      expect(u.totalCostUsd, 1.5);
      final r = seen.single;
      expect(r.method, 'GET');
      expect(r.uri.path, '/api/projects/${Uri.encodeComponent('p/1 한')}/usage');
      expect(r.headers.value(HttpHeaders.authorizationHeader), 'Bearer tok-123');
      expect(r.headers.value('origin'), isNull);
      expect(r.headers.value(HttpHeaders.hostHeader), '127.0.0.1:${server.port}');
    });

    test('404면 ApiException', () async {
      status = HttpStatus.notFound;
      body = {'error': 'no such project'};
      final api = PitwallApi(RuntimeInfo(port: server.port, token: 't', pid: 1));
      addTearDown(api.close);
      await expectLater(
        api.usage('x'),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 404)),
      );
    });
  });
}
