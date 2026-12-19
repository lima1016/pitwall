// 가짜 HttpServer(dart:io)로 REST + /ws 연결, 헤더(DESIGN.md 7.1), 재연결을 확인한다.
// testWidgets가 아닌 test라서 HttpClient가 진짜 소켓을 쓴다.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/hooks_types.dart';
import 'package:pitwall_app/api/pty.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/board_controller.dart';

const token = 'test-token-0123456789abcdef';

class FakeServer {
  late HttpServer _server;
  int get port => _server.port;

  final restHeaders = <String, HttpHeaders>{};
  final wsHeaders = <HttpHeaders>[];
  final sockets = <WebSocket>[];
  int restCalls = 0;

  /// GET이 아닌 요청 (권한 응답, 중지, 지우기).
  final writes = <({String method, String path, Object? body})>[];
  int writeStatus = HttpStatus.noContent;

  /// 있으면 성공한 쓰기 응답 본문 (hook 설치 응답).
  Object? writeBody;

  /// `GET /api/hooks/status` 본문. null이면 404.
  Object? hooksStatus = {'state': 'missing', 'settings_path': r'C:\Users\u\.claude\settings.json'};

  /// 있으면 쓰기 응답을 이 신호까지 미룬다 (보내는 중 상태 확인용).
  Completer<void>? holdWrites;

  /// /ws가 열리자마자 보내는 메시지 (서버의 첫 스냅샷 흉내).
  List<Map<String, Object?>> greeting = [];

  /// 클라이언트가 /ws로 보낸 메시지 (pty.*).
  final wsReceived = <Map<String, Object?>>[];

  List<Object?> projects = [
    {'id': 'p1', 'name': 'app', 'path': r'C:\git\app', 'session_count': 1, 'waiting_count': 0},
  ];
  List<Object?> sessions = [
    {'id': 's1', 'project_id': 'p1', 'workspace': r'C:\git\app', 'origin': {'kind': 'owned', 'tag': 's1'}, 'status': 'working'},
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
      for (final m in greeting) {
        ws.add(jsonEncode(m));
      }
      ws.listen((m) {
        if (m is String) wsReceived.add(jsonDecode(m) as Map<String, Object?>);
      });
      return;
    }
    restHeaders[r.uri.path] = r.headers;
    restCalls++;
    if (!_authed(r)) {
      r.response.statusCode = HttpStatus.unauthorized;
      await r.response.close();
      return;
    }
    if (r.method != 'GET') {
      final text = await utf8.decoder.bind(r).join();
      writes.add((method: r.method, path: r.uri.path, body: text.isEmpty ? null : jsonDecode(text)));
      final gate = holdWrites;
      if (gate != null) await gate.future;
      r.response.statusCode = writeStatus;
      if (writeStatus >= 400) {
        r.response.headers.contentType = ContentType.json;
        r.response.write(jsonEncode({'error': 'server says no'}));
      } else if (writeBody case final b?) {
        r.response.headers.contentType = ContentType.json;
        r.response.write(jsonEncode(b));
      }
      await r.response.close();
      return;
    }
    final body = switch (r.uri.path) {
      '/api/projects' => projects,
      '/api/sessions' => sessions,
      '/api/hooks/status' => hooksStatus,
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

  test('/ws는 15초마다 ping을 보낸다: 서버가 멈추면 pong이 없어 끊고 다시 연결한다', () async {
    final api = PitwallApi(RuntimeInfo(port: server.port, token: token));
    addTearDown(api.close);
    final ws = await api.openSocket();
    addTearDown(ws.close);
    expect(wsPingInterval, const Duration(seconds: 15));
    expect(ws.pingInterval, wsPingInterval);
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

  test('한 번에 몰려온 상태 변경은 화면 알림을 이벤트마다 울리지 않고 모아서 울린다 (렉 개선 2026-12-08)', () async {
    writeRuntime(server.port);
    final c = make()..start();
    await until(() => c.status == ConnectionStatus.open && c.board.sessions.isNotEmpty);
    var content = 0;
    var all = 0;
    c.content.addListener(() => content++);
    c.addListener(() => all++);
    const n = 40;
    for (var i = 0; i < n; i++) {
      server.push({
        'type': 'session.upserted',
        'session': {'id': 'b$i', 'project_id': 'p1', 'status': i.isEven ? 'working' : 'idle'},
      });
    }
    await until(() => c.board.sessions.length == n + 1, what: 'all applied');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(content, inInclusiveRange(1, n ~/ 4), reason: '이벤트 $n개에 가운데 다시 빌드 $content번');
    expect(all, inInclusiveRange(1, n ~/ 4));
  });

  group('board.snapshot_begin/end 사이의 세션이 서버의 전부다 (유령 카드 지우기)', () {
    const begin = {'type': 'board.snapshot_begin'};
    const end = {'type': 'board.snapshot_end'};
    Map<String, Object?> up(String id, [String status = 'idle']) => {
      'type': 'session.upserted',
      'session': {'id': id, 'project_id': 'p1', 'status': status},
    };

    test('다시 맞출 때(밀림) 스냅샷에 없는 세션은 지우고 알림은 끝에서 한 번', () async {
      server.sessions = [
        {'id': 's1', 'project_id': 'p1', 'status': 'working'},
        {'id': 's2', 'project_id': 'p1', 'status': 'working'},
      ];
      writeRuntime(server.port);
      final c = make()..start();
      await until(() => c.status == ConnectionStatus.open && c.board.sessions.length == 2 && c.hooks != null);
      var notified = 0;
      c.addListener(() => notified++);

      server.push(begin);
      server.push(up('s2', 'needs_input'));
      server.push(up('s3'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(notified, 0, reason: '끝 표시 전에는 화면을 바꾸지 않는다');
      expect(c.board.sessions.map((x) => x.id), ['s1', 's2']);

      server.push(end);
      await until(() => notified > 0, what: 'snapshot applied');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(notified, 1);
      expect(c.board.sessions.map((x) => x.id).toList()..sort(), ['s2', 's3']);
      expect(c.board.byId('s2')!.status, Status.needsInput);

      // 끝난 뒤 오는 이벤트는 바로 적용한다.
      server.push(up('s4'));
      await until(() => c.board.byId('s4') != null, what: 'live after snapshot');
    });

    test('연결 직후 스냅샷이 REST보다 먼저 와도 스냅샷에 없는 세션은 남지 않는다', () async {
      server.sessions = [
        {'id': 'ghost', 'project_id': 'p1', 'status': 'working'},
        {'id': 's9', 'project_id': 'p1', 'status': 'idle'},
      ];
      server.greeting = [begin, up('s9'), end];
      writeRuntime(server.port);
      final c = make()..start();
      await until(() => c.status == ConnectionStatus.open);
      await until(() => c.board.sessions.map((x) => x.id).join(',') == 's9', what: 'ghost removed');
    });

    test('끝 표시 없이 끊기면 모아 둔 것은 버린다 (다음 연결이 다시 맞춘다)', () async {
      writeRuntime(server.port);
      final c = make()..start();
      await until(() => c.status == ConnectionStatus.open && c.board.sessions.isNotEmpty);
      server.push(begin);
      server.push(up('half'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(c.board.byId('half'), isNull);
      expect(c.board.byId('s1'), isNotNull);
    });
  });

  group('팀 (DESIGN.md 4.9)', () {
    Map<String, Object?> teamUp(String id) => {
      'type': 'team.upserted',
      'team': {'id': id, 'project_id': 'p1', 'name': id, 'members': [], 'paused': false},
    };
    Map<String, Object?> teamMsg(int id, {String? from = 's1'}) => {
      'type': 'team.message',
      'message': {'id': id, 'team_id': 't1', 'from': from, 'to': ['s2'], 'text': 'x', 'deliveries': {}},
    };

    test('스냅샷의 팀·실시간 팀 이벤트가 teams에 들어간다', () async {
      server.greeting = [
        {'type': 'board.snapshot_begin'},
        teamUp('t1'),
        {'type': 'board.snapshot_end'},
      ];
      writeRuntime(server.port);
      final c = make()..start();
      await until(() => c.teams.teams('p1').isNotEmpty, what: 'team snapshot');
      server.push(teamMsg(1));
      await until(() => c.teams.unread('t1') == 1, what: 'unread');
      server.push({'type': 'team.paused', 'team_id': 't1'});
      await until(() => c.teams.paused('t1'), what: 'paused');
      server.push({'type': 'team.removed', 'team_id': 't1'});
      await until(() => c.teams.teams('p1').isEmpty, what: 'removed');
    });
  });

  test('활동만 바뀐 upsert는 activity만 울리고 전체 알림·shell(사이드바)은 울리지 않는다 (DESIGN.md M6.7)', () async {
    writeRuntime(server.port);
    final c = make()..start();
    // 연결 직후 hook 상태 읽기(#40)가 끝난 뒤부터 센다.
    await until(() => c.status == ConnectionStatus.open && c.board.sessions.isNotEmpty && c.hooks != null);
    var all = 0, shell = 0, activity = 0;
    c.addListener(() => all++);
    c.shell.addListener(() => shell++);
    c.activity.addListener(() => activity++);

    Map<String, Object?> s2({String status = 'working', String? activity}) => {
      'type': 'session.upserted',
      'session': {'id': 's2', 'project_id': 'p1', 'status': status, 'current_activity': ?activity},
    };
    server.push(s2());
    await until(() => all == 1, what: 'new session');
    expect(shell, 1, reason: '새 세션은 사이드바에 보인다');

    server.push(s2(activity: 'Bash: ls'));
    await until(() => activity == 1, what: 'activity');
    expect((all, shell), (1, 1), reason: '활동만 바뀌었다');
    expect(c.board.byId('s2')!.currentActivity, 'Bash: ls');

    server.push(s2(status: 'needs_input', activity: 'Bash: ls'));
    await until(() => all == 2, what: 'status');
    expect(shell, 2);

    server.push(s2(status: 'needs_input', activity: 'waiting'));
    await until(() => all == 3, what: 'waiting activity');
    expect(shell, 3, reason: '대기 세션은 인박스가 시간을 보인다');

    server.push({'type': 'session.removed', 'session_id': 's2'});
    await until(() => all == 4, what: 'remove');
    expect(shell, 4);
  });

  test('연결되면 hook 상태를 읽는다(#40). 서버가 모르면(404) null이라 카드를 그리지 않는다', () async {
    writeRuntime(server.port);
    final c = make()..start();
    await until(() => c.hooks != null, what: 'hooks');
    expect(c.hooks!.state, HookState.missing);
    expect(server.writes, isEmpty, reason: '상태 읽기는 쓰지 않는다');

    server.hooksStatus = null;
    await c.refreshHooks();
    expect(c.hooks, isNull);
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

  group('붙었다가 서버가 죽으면 다시 연결 몇 번 뒤 serverDown([다시 시도]). 스스로 띄우지 않는다', () {
    BoardController makeWithEnsure(Future<bool> Function() ensure) => controller = BoardController(
      loadRuntime: () => readRuntimeFile(rtFile),
      backoff: (_) => const Duration(milliseconds: 20),
      ensureServer: ensure,
    );

    test('연속 실패가 serverGoneAfter번이면 serverDown. ensureServer는 다시 부르지 않는다', () async {
      writeRuntime(server.port);
      var calls = 0;
      final c = makeWithEnsure(() async {
        calls++;
        return true;
      })..start();
      await until(() => c.status == ConnectionStatus.open);

      await server.stop();
      rtFile.deleteSync(); // 서버가 죽었다: runtime.json도 없다.
      await until(() => c.status == ConnectionStatus.serverDown, what: 'server gone');
      expect(c.downReason, DownReason.noRuntime);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(c.status, ConnectionStatus.serverDown, reason: '뒤에서 다시 붙어 보는 동안에도 serverDown을 유지한다');
      expect(calls, 1, reason: '사용자가 끈 서버를 스스로 되살리지 않는다');

      // 사용자가 서버를 다시 켜면 그대로 붙는다.
      server = FakeServer();
      await server.start();
      writeRuntime(server.port);
      await until(() => c.status == ConnectionStatus.open, what: 'reconnect in background');
      expect(calls, 1);
    });

    test('그 상태의 [다시 시도]는 ensureServer부터 다시 탄다', () async {
      writeRuntime(server.port);
      var calls = 0;
      final c = makeWithEnsure(() async {
        calls++;
        if (calls > 1) {
          server = FakeServer();
          await server.start();
          writeRuntime(server.port);
        }
        return true;
      })..start();
      await until(() => c.status == ConnectionStatus.open);
      await server.stop();
      rtFile.deleteSync();
      await until(() => c.status == ConnectionStatus.serverDown, what: 'server gone');

      c.retry();
      await until(() => c.status == ConnectionStatus.open, what: 'retry');
      expect(calls, 2);
    });

    test('토큰 거절(unauthorized)은 서버가 살아 있다는 뜻이라 다시 연결 중으로 둔다', () async {
      writeRuntime(server.port);
      final c = makeWithEnsure(() async => true)..start();
      await until(() => c.status == ConnectionStatus.open);
      writeRuntime(server.port, 'wrong-token-zzz');
      await server.dropSockets();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(c.status, ConnectionStatus.reconnecting);
    });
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

  // ---- M5.2: 권한 응답, 중지, 지우기, 터미널 ----

  Map<String, Object?> permissionSession({String id = 'perm', String? requestId = 'req-1', Map<String, Object?>? origin}) => {
    'id': id,
    'project_id': 'p1',
    'workspace': r'C:\git\app',
    'origin': origin ?? {'kind': 'owned', 'tag': id},
    'status': 'needs_permission',
    'pending': {'kind': 'permission', 'request_id': requestId, 'tool_name': 'Bash', 'summary': 'Bash: rm -rf x'},
  };

  Future<BoardController> connected() async {
    writeRuntime(server.port);
    final c = make()..start();
    await until(() => c.status == ConnectionStatus.open && c.board.sessions.isNotEmpty);
    return c;
  }

  test('권한 요청이 있어도 사용자가 누르지 않으면 아무것도 보내지 않는다', () async {
    server.sessions = [permissionSession()];
    final c = await connected();
    server.push({'type': 'request.created', 'session_id': 'perm', 'request_id': 'req-1', 'tool_name': 'Bash', 'summary': 's'});
    server.push({'type': 'session.upserted', 'session': permissionSession()});
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(server.writes, isEmpty);
    expect(c.board.sessions.single.answerableRequestId, 'req-1');
  });

  test('[허용] 한 번 = POST 한 번. 본문은 request_id + allow, 보내는 중 다시 불러도 보내지 않는다', () async {
    server.sessions = [permissionSession()];
    final c = await connected();
    final s = c.board.sessions.single;
    server.holdWrites = Completer<void>();
    final first = c.answerPermission(s, Decision.allow);
    await until(() => server.writes.isNotEmpty, what: 'first POST');
    expect(c.isAnswering(s), isTrue);
    await c.answerPermission(s, Decision.allow); // 보내는 중 두 번째 클릭
    server.holdWrites!.complete();
    await first;
    expect(c.isAnswering(s), isFalse);
    expect(server.writes.length, 1);
    final w = server.writes.single;
    expect(w.method, 'POST');
    expect(w.path, '/api/sessions/perm/permission');
    expect(w.body, {'request_id': 'req-1', 'decision': 'allow'});
    expect(c.actionError, isNull);
  });

  test('[거부] 사유 있으면 message, 없으면 빼고 보낸다. owned 세션은 tag로 부른다', () async {
    server.sessions = [
      permissionSession(id: 'claude-1', requestId: 'req-2', origin: {'kind': 'owned', 'tag': 'tag-1'}),
    ];
    final c = await connected();
    final s = c.board.sessions.single;
    await c.answerPermission(s, Decision.deny, message: 'npm ci를 쓰세요');
    await c.answerPermission(s, Decision.deny);
    expect(server.writes.map((w) => w.path), ['/api/sessions/tag-1/permission', '/api/sessions/tag-1/permission']);
    expect(server.writes[0].body, {'request_id': 'req-2', 'decision': 'deny', 'message': 'npm ci를 쓰세요'});
    expect(server.writes[1].body, {'request_id': 'req-2', 'decision': 'deny'});
  });

  test('답할 수 없는 요청(request_id 없음)은 보내지 않는다', () async {
    server.sessions = [permissionSession(requestId: null)];
    final c = await connected();
    await c.answerPermission(c.board.sessions.single, Decision.allow);
    expect(server.writes, isEmpty);
  });

  test('404면 "이미 처리됨" 오류, 그 밖은 실패 오류', () async {
    server.sessions = [permissionSession()];
    final c = await connected();
    server.writeStatus = HttpStatus.notFound;
    await c.answerPermission(c.board.sessions.single, Decision.allow);
    expect(c.actionError, contains('이미 처리된'));
    server.writeStatus = HttpStatus.internalServerError;
    await c.answerPermission(c.board.sessions.single, Decision.allow);
    expect(c.actionError, contains('server says no'));
  });

  test('중지하면 POST /stop, 세션이 끝난 상태가 되면 DELETE로 자동 지운다', () async {
    server.sessions = [
      {'id': 'claude-1', 'project_id': 'p1', 'origin': {'kind': 'owned', 'tag': 'tag-1'}, 'status': 'working'},
    ];
    final c = await connected();
    await c.stopSession(c.board.sessions.single);
    expect(server.writes.single.path, '/api/sessions/tag-1/stop');
    server.push({
      'type': 'session.upserted',
      'session': {'id': 'claude-1', 'project_id': 'p1', 'origin': {'kind': 'owned', 'tag': 'tag-1'}, 'status': 'stopped'},
    });
    await until(() => server.writes.length == 2, what: 'auto dismiss');
    expect(server.writes[1].method, 'DELETE');
    expect(server.writes[1].path, '/api/sessions/tag-1');
  });

  test('스스로 끝난 세션은 자동으로 지우지 않는다. [×]는 DELETE 한 번', () async {
    final c = await connected();
    server.push({'type': 'session.upserted', 'session': {'id': 's1', 'project_id': 'p1', 'status': 'ended'}});
    await until(() => c.board.sessions.single.status == Status.ended);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(server.writes, isEmpty);
    await c.dismissSession(c.board.sessions.single);
    expect(server.writes.single.method, 'DELETE');
    expect(server.writes.single.path, '/api/sessions/s1');
  });

  test('터미널: 붙어 있으면 연결 때 attach 한 번, 출력은 그 터미널로, 재연결하면 reset 후 다시 attach', () async {
    server.sessions = [
      {'id': 'tag-1', 'project_id': 'p1', 'origin': {'kind': 'owned', 'tag': 'tag-1'}, 'status': 'working'},
    ];
    final c = await connected();
    final view = _View();
    c.pty.subscribe('tag-1', view);
    await until(() => server.wsReceived.where((m) => m['type'] == 'pty.attach').length == 1, what: 'attach');

    server.push({'type': 'pty.output', 'session_id': 'tag-1', 'data': base64Encode(utf8.encode('hi'))});
    await until(() => view.text == 'hi', what: 'output');
    // 첫 hook: id가 바뀌고 새 id로 출력이 온다.
    server.push({'type': 'session.removed', 'session_id': 'tag-1'});
    server.push({
      'type': 'session.upserted',
      'session': {'id': 'claude-1', 'project_id': 'p1', 'origin': {'kind': 'owned', 'tag': 'tag-1'}, 'status': 'working'},
    });
    server.push({'type': 'pty.output', 'session_id': 'claude-1', 'data': base64Encode(utf8.encode('!'))});
    await until(() => view.text == 'hi!', what: 'output after id swap');

    expect(c.pty.input('tag-1', '한글\r'), isTrue);
    await until(() => server.wsReceived.any((m) => m['type'] == 'pty.input'), what: 'input');
    expect(server.wsReceived.firstWhere((m) => m['type'] == 'pty.input'),
        {'type': 'pty.input', 'session_id': 'tag-1', 'input_id': 1, 'data': '한글\r'});

    c.pty.input('tag-1', '가');
    c.pty.input('tag-1', '나');
    server.push({'type': 'pty.input_failed', 'session_id': 'tag-1', 'input_id': 2});
    await until(() => c.pty.inputLost('tag-1'));
    expect(c.pty.lineDirty('tag-1'), isTrue);
    server.push({'type': 'pty.input_failed', 'session_id': 'tag-1', 'input_id': 3});
    await until(() => !c.pty.lineDirty('tag-1'));

    await server.dropSockets();
    await until(() => view.resets == 1, what: 'reset on reconnect');
    await until(() => server.wsReceived.where((m) => m['type'] == 'pty.attach').length == 2, what: 'reattach');
  });
}

class _View implements PtyView {
  final _bytes = <int>[];
  int resets = 0;
  String get text => utf8.decode(_bytes, allowMalformed: true);

  @override
  void write(Uint8List data) => _bytes.addAll(data);

  @override
  void reset() {
    resets++;
    _bytes.clear();
  }

  @override
  void focus() {}

  @override
  void replaySize(int cols, int rows) {}

  @override
  void replayDone() {}
}
