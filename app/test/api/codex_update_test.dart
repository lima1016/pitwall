import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/runtime.dart';

void main() {
  test('Codex 업데이트는 루프백으로 설정만 보내고 대기 중인 버전을 읽는다', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((r) async {
      expect(r.uri.path, '/api/codex/update');
      r.response.headers.contentType = ContentType.json;
      if (r.method == 'GET') {
        r.response.write('{"enabled":false,"state":"off"}');
      } else {
        expect(r.method, 'PUT');
        expect(jsonDecode(await utf8.decoder.bind(r).join()), {'enabled': true});
        r.response.write('{"enabled":true,"state":"waiting","current":"1.1.1","latest":"1.1.2"}');
      }
      await r.response.close();
    });
    final api = PitwallApi(RuntimeInfo(port: server.port, token: 'test', pid: 1));
    addTearDown(api.close);
    expect((await api.codexUpdate()).enabled, isFalse);
    final info = await api.setCodexUpdate(true);
    expect(info.enabled, isTrue);
    expect(info.current, '1.1.1');
    expect(info.latest, '1.1.2');
    expect(info.state, 'waiting');
  });
}
