import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/agent.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/runtime.dart';

void main() {
  test('훅 요청 네 종류 모두 Codex만 쿼리에 에이전트를 보낸다', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final seen = <String>[];
    server.listen((r) async {
      seen.add('${r.method} ${r.uri}');
      r.response.headers.contentType = ContentType.json;
      r.response.write(jsonEncode({'state': 'outdated', 'settings_path': 'test', 'changes': []}));
      await r.response.close();
    });
    final api = PitwallApi(RuntimeInfo(port: server.port, token: 'test', pid: 1));
    addTearDown(api.close);
    for (final agent in [Agent.codex, Agent.claude]) {
      seen.clear();
      await api.hooksStatus(agent: agent);
      await api.hooksPreview(agent: agent);
      await api.hooksInstall(agent: agent);
      await api.hooksUninstall(agent: agent);
      final query = agent == Agent.codex ? '?agent=codex' : '';
      expect(seen, [
        'GET /api/hooks/status$query',
        'GET /api/hooks/preview$query',
        'POST /api/hooks/install$query',
        'POST /api/hooks/uninstall$query',
      ]);
    }
  });
}
