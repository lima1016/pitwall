// 가짜 HttpServer(dart:io)로 REST + /ws 연결, 헤더(DESIGN.md 7.1), 재연결을 확인한다.
// testWidgets가 아닌 test라서 HttpClient가 진짜 소켓을 쓴다.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/state/board_controller.dart';

const token = 'test-token-0123456789abcdef';

class FakeServer {
  late HttpServer _server;
  int get port => _server.port;

  final restHeaders = <String, HttpHeaders>{};
  final wsHeaders = <HttpHeaders>[];
  final sockets = <WebSocket>[];
  int restCalls = 0;

  List<Object?> projects = [
    {'id': 'p1', 'name': 'app', 'path': r'C:\git\app', 'session_count': 1, 'waiting_count': 0},
  ];
  List<Object?> sessions = [
    {'id': 's1', 'project_id': 'p1', 'workspace': r'C:\git\app', 'origin': {'kind': 'observed'}, 'status': 'working'},
  ];

  Future<void> start({int port = 0}) async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    _server.listen(_handle);
  }

  bool _authed(HttpRequest r) => r.headers.value(HttpHeaders.authorizationHeader) == 'Bearer $token';

  Future<void> _handle(HttpRequest r) async {
    if (r.uri.path == '/ws') {
      wsHeaders.add(r.headers);
      if (!_authed(r)) {
        r.response.statusCode = HttpStatus.unauthorized;
        await r.response.close();
        return;
      }
      final ws = await WebSocketTransformer.upgrade(r);
      sockets.add(ws);
      ws.listen((_) {});
      return;
    }
    restHeaders[r.uri.path] = r.headers;
    restCalls++;
    if (!_authed(r)) {
      r.response.statusCode = HttpStatus.unauthorized;
      await r.response.close();
      return;
    }
    final body = switch (r.uri.path) {
      '/api/projects' => projects,
      '/api/sessions' => sessions,
      _ => null,
    };
    if (body == null) {
      r.response.statusCode = HttpStatus.notFound;
    } else {
      r.response.headers.contentType = ContentType.json;
      r.response.write(jsonEncode(body));
    }
    await r.response.close();
  }

  void push(Map<String, Object?> event) {
    for (final ws in sockets) {
      ws.add(jsonEncode(event));
    }
  }

  Future<void> dropSockets() async {
    for (final ws in List.of(sockets)) {
      await ws.close();
    }
    sockets.clear();
  }

  /// 실서버는 프로세스가 끝나며 업그레이드된 소켓도 닫힌다. HttpServer.close는 그 소켓을 닫지 않아 직접 닫는다.
  Future<void> stop() async {
    await dropSockets();
    await _server.close(force: true);
  }
}

Future<void> until(bool Function() cond, {String? what}) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!cond()) {
    if (DateTime.now().isAfter(deadline)) fail('timeout waiting for ${what ?? 'condition'}');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late Directory dir;
  late File rtFile;
  late FakeServer server;
  BoardController? controller;

  void writeRuntime(int port, [String tok = token]) =>
      rtFile.writeAsStringSync(jsonEncode({'port': port, 'token': tok, 'pid': 1}));

  BoardController make() => controller = BoardController(
    loadRuntime: () => readRuntimeFile(rtFile),
    backoff: (_) => const Duration(milliseconds: 20),
  );

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('pitwall_conn_');
    rtFile = File('${dir.path}${Platform.pathSeparator}runtime.json');
    server = FakeServer();
    await server.start();
  });

  tearDown(() async {
    controller?.dispose();
    controller = null;
    await server.stop();
    dir.deleteSync(recursive: true);
  });

  test('REST와 /ws 헤더: Host는 127.0.0.1:<port>, Origin 없음, Bearer 토큰, 하위 프로토콜 없음', () async {
    writeRuntime(server.port);
    final c = make()..start();
    await until(() => c.status == ConnectionStatus.open && c.board.sessions.isNotEmpty);

    final expectedHost = '127.0.0.1:${server.port}';
    for (final path in ['/api/projects', '/api/sessions']) {
      final h = server.restHeaders[path]!;
      expect(h.value(HttpHeaders.hostHeader), expectedHost, reason: path);
      expect(h.value('origin'), isNull, reason: path);
      expect(h.value(HttpHeaders.authorizationHeader), 'Bearer $token', reason: path);
    }
    final ws = server.wsHeaders.single;
    expect(ws.value(HttpHeaders.hostHeader), expectedHost);
    expect(ws.value('origin'), isNull);
    expect(ws.value(HttpHeaders.authorizationHeader), 'Bearer $token');
    expect(ws.value('sec-websocket-protocol'), isNull, reason: '토큰을 하위 프로토콜에 싣지 않는다');

    expect(c.board.projects.single.name, 'app');
    expect(c.board.sessions.single.id, 's1');
  });

  test('실시간 upsert/remove 반영', () async {
    writeRuntime(server.port);
    final c = make()..start();
    await until(() => c.status == ConnectionStatus.open && c.board.sessions.isNotEmpty);

    server.push({
      'type': 'session.upserted',
      'session': {'id': 's2', 'project_id': 'p1', 'status': 'needs_input'},
    });
    await until(() => c.board.sessions.length == 2, what: 'upsert');
    server.push({'type': 'request.created', 'session_id': 's2', 'request_id': 'r', 'tool_name': 'x', 'summary': 'y'});
    server.push({'type': 'session.removed', 'session_id': 's1'});
    await until(() => c.board.sessions.length == 1, what: 'remove');
    expect(c.board.sessions.single.id, 's2');
    server.push({'type': 'garbage'});
    // 깨진 메시지도 연결을 끊지 않는다.
    for (final ws in server.sockets) {
      ws.add('not json at all');
    }
    server.push({'type': 'session.upserted', 'session': {'id': 's3', 'project_id': 'p1', 'status': 'idle'}});
    await until(() => c.board.sessions.length == 2, what: 'after garbage');
    expect(c.status, ConnectionStatus.open);
  });

  test('모르는 project_id의 세션이 오면 프로젝트 목록을 다시 받는다', () async {
    writeRuntime(server.port);
    final c = make()..start();
    await until(() => c.status == ConnectionStatus.open && c.board.projects.isNotEmpty);
    server.projects = [
      ...server.projects,
      {'id': 'p2', 'name': 'other', 'path': r'C:\git\other'},
    ];
    server.push({'type': 'session.upserted', 'session': {'id': 'x', 'project_id': 'p2', 'status': 'idle'}});
    await until(() => c.board.projects.length == 2, what: 'projects refetch');
    expect(c.board.projectName('p2'), 'other');
  });

  test('끊기면 다시 붙고, 붙을 때 REST로 목록을 통째로 바꾼다', () async {
    writeRuntime(server.port);
    final c = make()..start();
    await until(() => c.status == ConnectionStatus.open && c.board.sessions.isNotEmpty);
    final callsBefore = server.restCalls;

    // 끊긴 사이 s1이 지워지고 s9가 생겼다.
    server.sessions = [
      {'id': 's9', 'project_id': 'p1', 'status': 'idle'},
    ];
    await server.dropSockets();
    await until(() => c.status != ConnectionStatus.open, what: 'notice drop');
    expect(c.status, ConnectionStatus.reconnecting);

    await until(() => c.status == ConnectionStatus.open && server.restCalls > callsBefore, what: 'reconnect');
    await until(() => c.board.sessions.map((x) => x.id).join(',') == 's9', what: 'resync');
    expect(server.wsHeaders.length, 2);
  });

  test('서버가 다른 포트·토큰으로 다시 뜨면 runtime.json을 다시 읽고 붙는다', () async {
    writeRuntime(server.port);
    final c = make()..start();
    await until(() => c.status == ConnectionStatus.open);

    await server.stop();
    await until(() => c.status == ConnectionStatus.reconnecting);
    server = FakeServer();
    await server.start();
    writeRuntime(server.port);
    await until(() => c.status == ConnectionStatus.open, what: 'reconnect to new port');
    expect(server.wsHeaders, isNotEmpty);
  });

  test('runtime.json이 없으면 서버 없음(noRuntime), 다시 시도하면 붙는다', () async {
    final c = make()..start();
    await until(() => c.status == ConnectionStatus.serverDown);
    expect(c.downReason, DownReason.noRuntime);
    // 처음부터 서버가 없으면 자동 재시도하지 않는다 ([다시 시도] 버튼).
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(c.status, ConnectionStatus.serverDown);

    writeRuntime(server.port);
    c.retry();
    await until(() => c.status == ConnectionStatus.open);
  });

  test('runtime.json이 깨졌으면 badRuntime', () async {
    rtFile.writeAsStringSync('{oops');
    final c = make()..start();
    await until(() => c.status == ConnectionStatus.serverDown);
    expect(c.downReason, DownReason.badRuntime);
  });

  test('포트에 아무도 없으면 unreachable', () async {
    final dead = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = dead.port;
    await dead.close();
    writeRuntime(port);
    final c = make()..start();
    await until(() => c.status == ConnectionStatus.serverDown);
    expect(c.downReason, DownReason.unreachable);
  });

  test('토큰이 틀리면 unauthorized. 오류 어디에도 토큰이 나오지 않는다', () async {
    writeRuntime(server.port, 'wrong-token-zzz');
    final c = make()..start();
    await until(() => c.status == ConnectionStatus.serverDown);
    expect(c.downReason, DownReason.unauthorized);
    expect(c.toString(), isNot(contains('wrong-token-zzz')));
    expect(c.lastError ?? '', isNot(contains('wrong-token-zzz')));
  });

  test('ensureServer: 서버가 준비된 뒤에 연결하고, 실패하면 serverDown. [다시 시도]마다 다시 부른다', () async {
    var calls = 0;
    var ready = false;
    final c = controller = BoardController(
      loadRuntime: () => readRuntimeFile(rtFile),
      backoff: (_) => const Duration(milliseconds: 20),
      ensureServer: () async {
        calls++;
        if (ready) writeRuntime(server.port);
        return ready;
      },
    )..start();
    await until(() => c.status == ConnectionStatus.serverDown);
    expect(calls, 1);
    expect(server.wsHeaders, isEmpty, reason: '준비되지 않으면 연결하지 않는다');

    ready = true;
    c.retry();
    await until(() => c.status == ConnectionStatus.open);
    expect(calls, 2);
  });

  test('dispose하면 다시 연결하지 않는다', () async {
    writeRuntime(server.port);
    final c = make()..start();
    await until(() => c.status == ConnectionStatus.open);
    c.dispose();
    controller = null;
    await server.dropSockets();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(server.wsHeaders.length, 1);
  });
}
