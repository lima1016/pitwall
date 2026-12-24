// M5.3 쓰기 동작: 가짜 HttpServer로 discover / 프로젝트 추가·해제 / 새 세션 / 바로 시작 / worktree 목록을 확인한다.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:pitwall_app/state/split_layout.dart' show DropEdge;
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/launch_types.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart' show SessionRestarted;
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/board_state.dart';
import 'package:pitwall_app/i18n/strings.dart';

const token = 'test-token-0123456789abcdef';

typedef Reply = ({int status, Object? body});

class FakeServer {
  late HttpServer _server;
  int get port => _server.port;
  final sockets = <WebSocket>[];

  /// GET이 아닌 요청.
  final writes = <({String method, String path, Object? body})>[];
  final gets = <String>[];

  /// 쓰기 응답. 없으면 204.
  Reply Function(String method, String path, Object? body)? onWrite;

  /// 있으면 쓰기 응답을 이 신호까지 미룬다.
  Completer<void>? holdWrites;

  List<Object?> projects = [
    {'id': 'p1', 'name': 'app', 'path': r'C:\git\app'},
    {'id': 'p2', 'name': 'web', 'path': r'C:\git\web'},
  ];
  List<Object?> sessions = [];
  Object? discover = [
    {'path': r'C:\git\api', 'name': 'api'},
  ];
  Map<String, Reply> git = {};

  /// `GET /api/sessions/resumable` (M6.3). 상태를 바꿔 실패를 흉내 낸다.
  Object? resumable = [];
  int resumableStatus = 200;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> _handle(HttpRequest r) async {
    if (r.headers.value(HttpHeaders.authorizationHeader) != 'Bearer $token') {
      r.response.statusCode = HttpStatus.unauthorized;
      await r.response.close();
      return;
    }
    if (r.uri.path == '/ws') {
      sockets.add(await WebSocketTransformer.upgrade(r));
      return;
    }
    final path = r.uri.path;
    Reply reply;
    if (r.method == 'GET') {
      gets.add(path);
      reply = switch (path) {
        '/api/projects' => (status: 200, body: projects),
        '/api/sessions' => (status: 200, body: sessions),
        '/api/discover' => (status: 200, body: discover),
        '/api/sessions/resumable' => (status: resumableStatus, body: resumableStatus == 200 ? resumable : {'error': 'boom'}),
        _ => git[path] ?? (status: 404, body: {'error': 'not found'}),
      };
    } else {
      final text = await utf8.decoder.bind(r).join();
      final body = text.isEmpty ? null : jsonDecode(text);
      writes.add((method: r.method, path: path, body: body));
      final gate = holdWrites;
      if (gate != null) await gate.future;
      reply = onWrite?.call(r.method, path, body) ?? (status: 204, body: null);
    }
    r.response.statusCode = reply.status;
    if (reply.body != null) {
      r.response.headers.contentType = ContentType.json;
      r.response.write(jsonEncode(reply.body));
    }
    await r.response.close();
  }

  void push(Map<String, Object?> event) {
    for (final ws in sockets) {
      ws.add(jsonEncode(event));
    }
  }

  Future<void> stop() async {
    for (final ws in List.of(sockets)) {
      await ws.close();
    }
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

Map<String, Object?> owned(String id, String tag, {String status = 'starting', String project = 'p1'}) => {
  'id': id,
  'project_id': project,
  'workspace': r'C:\git\app',
  'origin': {'kind': 'owned', 'tag': tag},
  'status': status,
};

void main() {
  late Directory dir;
  late FakeServer server;
  BoardController? controller;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('pitwall_actions_');
    server = FakeServer();
    await server.start();
  });

  tearDown(() async {
    controller?.dispose();
    controller = null;
    await server.stop();
    dir.deleteSync(recursive: true);
  });

  Future<BoardController> connectedBoard() async {
    final rt = File('${dir.path}${Platform.pathSeparator}runtime.json')
      ..writeAsStringSync(jsonEncode({'port': server.port, 'token': token, 'pid': 1}));
    final c = controller = BoardController(
      loadRuntime: () => readRuntimeFile(rt),
      backoff: (_) => const Duration(milliseconds: 20),
    )..start();
    await until(() => c.status == ConnectionStatus.open && c.board.projects.isNotEmpty, what: 'connect');
    return c;
  }

  Future<BoardController> connected() => connectedBoard();

  test('연결만 해서는 쓰기 요청을 하나도 보내지 않는다', () async {
    await connected();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(server.writes, isEmpty);
    expect(server.gets, isNot(contains('/api/discover')));
  });

  test('resumeSession: POST /api/sessions/resumable/:id/resume, 응답 세션을 돌려준다', () async {
    final c = await connected();
    server.onWrite = (m, p, b) => (status: 201, body: owned('abc', 't-1'));
    final s = await c.api!.resumeSession('abc');
    final w = server.writes.single;
    expect((w.method, w.path, w.body), ('POST', '/api/sessions/resumable/abc/resume', null));
    expect(s.id, 'abc');
  });

  test('forgetResumable: DELETE /api/sessions/resumable/:id', () async {
    final c = await connected();
    await c.api!.forgetResumable('abc');
    final w = server.writes.single;
    expect((w.method, w.path), ('DELETE', '/api/sessions/resumable/abc'));
  });

  test('discover: GET /api/discover 후보', () async {
    final c = await connected();
    final found = await c.discover();
    expect(found.map((x) => x.path), [r'C:\git\api']);
  });

  test('addProject: POST /api/projects {path} 뒤 프로젝트 목록을 다시 받는다', () async {
    final c = await connected();
    server.onWrite = (m, p, b) {
      server.projects = [...server.projects, {'id': 'p3', 'name': 'api', 'path': r'C:\git\api'}];
      return (status: 201, body: {'id': 'p3', 'name': 'api', 'path': r'C:\git\api'});
    };
    await c.addProject(r'C:\git\api');
    final w = server.writes.single;
    expect((w.method, w.path), ('POST', '/api/projects'));
    expect(w.body, {'path': r'C:\git\api'});
    expect(c.board.projectName('p3'), 'api');
  });

  test('addProject 실패: 서버 오류 문구를 담은 ApiException을 던진다', () async {
    final c = await connected();
    server.onWrite = (m, p, b) => (status: 409, body: {'error': 'already registered'});
    await expectLater(
      c.addProject('C:/x'),
      throwsA(isA<ApiException>().having((e) => e.toString(), 'message', 'already registered')),
    );
  });

  test('removeProject: DELETE /api/projects/:id, 보던 필터면 전체로, 목록을 다시 받는다', () async {
    final c = await connected();
    c.setFilter(const ProjectFilter('p2'));
    server.onWrite = (m, p, b) {
      server.projects = [server.projects.first];
      return (status: 204, body: null);
    };
    await c.removeProject(c.board.projects[1]);
    expect(server.writes.single.method, 'DELETE');
    expect(server.writes.single.path, '/api/projects/p2');
    expect(c.filter, const AllFilter());
    expect(c.board.projects.map((p) => p.id), ['p1']);
    expect(c.sidebarError, isNull);
  });

  test('크게 보는 프로젝트를 등록 해제해도 크게 보기의 배치는 남고, 세션이 미분류로 바뀌면 따라간다', () async {
    final c = await connected();
    server.push({'type': 'session.upserted', 'session': owned('tag-a', 'tag-a', status: 'working')});
    await until(() => c.board.byKey('tag-a') != null);
    c.openSession(c.board.byKey('tag-a')!);
    server.onWrite = (m, p, b) {
      server.projects = [server.projects[1]];
      return (status: 204, body: null);
    };
    await c.removeProject(c.board.projects.first);
    expect(c.focused, isNotNull);
    expect(c.split, isNotNull, reason: '크게 보기 중이면 배치가 늘 있다 (화면이 split!을 쓴다)');
    // 서버는 그 세션의 project_id를 비운다.
    final moved = {...owned('tag-a', 'tag-a', status: 'working')}..['project_id'] = null;
    server.push({'type': 'session.upserted', 'session': moved});
    await until(() => c.board.byKey('tag-a')?.projectId == null);
    expect(c.split!.projectId, isNull);
    expect(c.split!.activeKey, 'tag-a');
  });

  test('removeProject 실패는 사이드바 오류로 보인다', () async {
    final c = await connected();
    server.onWrite = (m, p, b) => (status: 500, body: {'error': 'boom'});
    await c.removeProject(c.board.projects.first);
    expect(c.sidebarError, contains('boom'));
    expect(c.board.projects.length, 2);
  });

  test('createSession: 본문 그대로 POST, 응답 세션을 보드에 넣고 크게 보기를 연다', () async {
    final c = await connected();
    server.onWrite = (m, p, b) => (status: 201, body: owned('tag-n', 'tag-n'));
    const req = CreateSessionRequest(projectId: 'p1', location: LaunchLocation.newWorktree, branch: 'feat/x', prompt: 'go');
    final s = await c.createSession(req);
    expect(server.writes.single.path, '/api/sessions');
    expect(server.writes.single.body, {'project_id': 'p1', 'location': 'new_worktree', 'branch': 'feat/x', 'prompt': 'go', 'claude_permission': 'auto'});
    expect(s.key, 'tag-n');
    expect(c.board.byKey('tag-n'), isNotNull);
    expect(c.focused?.key, 'tag-n');
  });

  test('createSession: .worktreeinclude에서 복사 못 한 항목이 있으면 사이드바에 한 줄', () async {
    final c = await connected();
    server.onWrite = (m, p, b) => (status: 201, body: {...owned('tag-n', 'tag-n'), 'include_skipped': 2});
    await c.createSession(const CreateSessionRequest(projectId: 'p1', location: LaunchLocation.newWorktree));
    expect(c.sidebarError, L.includeSkipped(2));

    c.sidebarError = 'boom';
    server.onWrite = (m, p, b) => (status: 201, body: {...owned('tag-k', 'tag-k'), 'include_skipped': 1});
    await c.createSession(const CreateSessionRequest(projectId: 'p1', location: LaunchLocation.newWorktree));
    expect(c.sidebarError, 'boom', reason: '이미 있는 오류는 덮지 않는다');

    c.sidebarError = null;
    server.onWrite = (m, p, b) => (status: 201, body: owned('tag-m', 'tag-m'));
    await c.createSession(const CreateSessionRequest(projectId: 'p1', location: LaunchLocation.newWorktree));
    expect(c.sidebarError, isNull);
  });

  test('restoreWorktree: 복사 못 한 항목 수를 돌려준다', () async {
    final c = await connected();
    server.onWrite = (m, p, b) => (status: 201, body: {'path': 'C:/w', 'branch': 'wip', 'include_skipped': 1});
    expect(await c.restoreWorktree('p1', 'wip'), 1);
    server.onWrite = (m, p, b) => (status: 201, body: {'path': 'C:/w', 'branch': 'wip'});
    expect(await c.restoreWorktree('p1', 'wip'), 0);
  });

  test('createSession: 팀원은 보드에만 넣고 열지 않는다, 팀에 못 들어갔으면 연다', () async {
    final c = await connected();
    const req = CreateSessionRequest(projectId: 'p1', location: LaunchLocation.mainFolder, team: 't1');
    server.onWrite = (m, p, b) => (status: 201, body: {...owned('tag-n', 'tag-n'), 'team': 't1'});
    await c.createSession(req);
    expect(c.board.byKey('tag-n'), isNotNull);
    expect(c.focused, isNull);
    expect(c.tagHasTab('tag-n'), isFalse);
    // `/ws`가 응답보다 먼저 와 탭이 생겼어도 뺀다.
    c.openSession(c.board.byKey('tag-n')!);
    expect(c.tagHasTab('tag-n'), isTrue);
    c.closeSession();
    await c.createSession(req);
    expect(c.tagHasTab('tag-n'), isFalse);
    server.onWrite = (m, p, b) => (status: 201, body: owned('tag-m', 'tag-m'));
    await c.createSession(req);
    expect(c.focused?.key, 'tag-m');
  });

  test('createSession: 응답보다 첫 hook(id 변경)이 먼저 왔으면 옛 id로 다시 넣지 않는다', () async {
    final c = await connected();
    server.holdWrites = Completer<void>();
    server.onWrite = (m, p, b) => (status: 201, body: owned('tag-n', 'tag-n'));
    final pending = c.createSession(const CreateSessionRequest(projectId: 'p1', location: LaunchLocation.mainFolder));
    await until(() => server.writes.isNotEmpty);
    server.push({'type': 'session.upserted', 'session': owned('claude-1', 'tag-n', status: 'working')});
    await until(() => c.board.byKey('tag-n') != null, what: 'hook first');
    server.holdWrites!.complete();
    await pending;
    expect(c.board.sessions.map((x) => x.id), ['claude-1']);
    expect(c.focused?.id, 'claude-1');
  });

  test('createSession(intoPane): 분할 새 칸에서 만든 세션은 그 칸에 열리고 그 칸이 활성', () async {
    final c = await connected();
    server.push({'type': 'session.upserted', 'session': owned('tag-a', 'tag-a', status: 'working')});
    await until(() => c.board.byKey('tag-a') != null);
    server.push({'type': 'session.upserted', 'session': owned('tag-b', 'tag-b', status: 'working')});
    await until(() => c.board.byKey('tag-b') != null);
    c.openSession(c.board.byKey('tag-a')!);
    c.dropTab(c.split!.activeId, c.board.byKey('tag-b')!, DropEdge.right);
    final picker = c.split!.activeId;
    c.activatePane(c.split!.paneIds.first); // 응답을 기다리는 동안 다른 칸을 눌렀다.
    server.onWrite = (m, p, b) => (status: 201, body: owned('tag-n', 'tag-n'));
    await c.createSession(
      const CreateSessionRequest(projectId: 'p1', location: LaunchLocation.mainFolder),
      intoPane: picker,
    );
    expect(c.split!.tabsOf(picker), ['tag-b', 'tag-n']);
    expect(c.split!.activeId, picker);
    expect(c.focused?.key, 'tag-n');
  });

  test('createSession 실패: ApiException을 던지고 보드는 그대로', () async {
    final c = await connected();
    server.onWrite = (m, p, b) => (status: 400, body: {'error': 'invalid branch'});
    await expectLater(
      c.createSession(const CreateSessionRequest(projectId: 'p1', location: LaunchLocation.newWorktree, branch: 'x')),
      throwsA(isA<ApiException>()),
    );
    expect(c.board.sessions, isEmpty);
    expect(c.focused, isNull);
  });

  test('quickStart: 메인 폴더(세션 이름은 서버가 서킷 이름), 첫 지시 없음. 보내는 중에도 또 누르면 또 보내고, 끝나면 크게 보기', () async {
    final c = await connected();
    server.holdWrites = Completer<void>();
    server.onWrite = (m, p, b) => (status: 201, body: owned('tag-q', 'tag-q'));
    final first = c.quickStart(c.board.projects.first);
    await until(() => server.writes.isNotEmpty);
    expect(c.startingIn('p1'), hasLength(1));
    expect(c.startingIn('p2'), isEmpty);
    final second = c.quickStart(c.board.projects.first);
    await until(() => server.writes.length == 2);
    server.holdWrites!.complete();
    await first;
    await second;
    expect(server.writes.length, 2);
    expect(server.writes.map((w) => w.body), everyElement({'project_id': 'p1', 'location': 'main_folder', 'claude_permission': 'auto'}));
    expect(c.startingIn('p1'), isEmpty);
    expect(c.focused?.key, 'tag-q');
  });

  test('기다리는 동안 다른 화면으로 가면 열지 않고 "새 세션"으로 표시하고, 열어 보면 지운다', () async {
    final c = await connected();
    server.holdWrites = Completer<void>();
    server.onWrite = (m, p, b) => (status: 201, body: owned('tag-n', 'tag-n'));
    final start = c.quickStart(c.board.projects.first);
    await until(() => server.writes.isNotEmpty);
    c.setView(AppView.dashboard);
    server.holdWrites!.complete();
    await start;
    final s = c.board.byKey('tag-n')!;
    expect(c.view, AppView.dashboard);
    expect(c.isUnseenNew(s), isTrue);
    c.openSession(s);
    expect(c.isUnseenNew(s), isFalse);
  });

  test('quickStart 실패는 프로젝트 이름과 서버 오류를 사이드바 오류로', () async {
    final c = await connected();
    server.onWrite = (m, p, b) => (status: 400, body: {'error': 'not a git repository'});
    await c.quickStart(c.board.projects.first);
    expect(c.startingIn('p1'), isEmpty);
    expect(c.sidebarError, allOf(contains('app'), contains('not a git repository')));
    expect(c.focused, isNull);
  });

  test('worktrees: GET /api/projects/:id/git에서 메인 폴더를 뺀 목록', () async {
    final c = await connected();
    server.git['/api/projects/p1/git'] = (
      status: 200,
      body: {
        'branch': 'main',
        'worktrees': [
          {'path': 'C:/git/app', 'branch': 'main', 'detached': false, 'bare': false},
          {'path': 'C:/git/app-login', 'branch': 'feat/login', 'detached': false, 'bare': false},
        ],
        'changed_files': 0,
        'recent_commits': [],
      },
    );
    final list = await c.worktrees(c.board.projects.first);
    expect(list.map((w) => w.path), ['C:/git/app-login']);
  });

  group('세션이 끝날 때 정리 안내 (M6.1)', () {
    const wt = r'C:\git\app-monza';
    const cleanableUrl = '/api/projects/p1/worktrees/cleanable';
    Map<String, Object?> inWorktree(String status, {String tag = 'tag-w', String workspace = wt, Object? origin}) => {
      ...owned('id-$tag', tag, status: status),
      'workspace': workspace,
      'branch': 'monza',
      'origin': ?origin,
    };
    void cleanable(List<String> paths) => server.git[cleanableUrl] = (status: 200, body: {'paths': paths});
    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 150));
    // `stopped` 안내는 교체 틈만큼 미룬다. 여기서는 짧게.
    Future<BoardController> connected() async => (await connectedBoard())..ownedSwapGraceOverride = const Duration(milliseconds: 20);

    test('새 버전 적용으로 옮겨 간 세션은 정리 목록을 읽지도 묻지도 않는다', () async {
      final c = await connected();
      c.ownedSwapGraceOverride = const Duration(milliseconds: 300);
      cleanable(['C:/git/app-monza']);
      server.push({'type': 'session.upserted', 'session': inWorktree('working')});
      await until(() => c.board.sessions.isNotEmpty);
      server.push({'type': 'session.upserted', 'session': inWorktree('stopped')});
      server.push({'type': 'session.upserted', 'session': inWorktree('starting', tag: 'tag-n')});
      server.push({'type': 'session.restarted', 'old_tag': 'tag-w', 'new_tag': 'tag-n'});
      server.push({'type': 'session.removed', 'session_id': 'id-tag-w'});
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(c.cleanupOffer, isNull);
      expect(server.gets, isNot(contains(cleanableUrl)));
    });

    test('정리 목록을 받았을 때 같은 폴더에 살아 있는 owned 세션이 있으면 묻지 않는다', () async {
      final c = await connected();
      cleanable(['C:/git/app-monza']);
      server.push({'type': 'session.upserted', 'session': inWorktree('working')});
      await until(() => c.board.sessions.isNotEmpty);
      // 늦은 session.restarted: 새 세션은 먼저 떠 있다.
      server.push({'type': 'session.upserted', 'session': inWorktree('stopped')});
      server.push({'type': 'session.upserted', 'session': inWorktree('starting', tag: 'tag-n')});
      await until(() => server.gets.contains(cleanableUrl), what: 'cleanable');
      await settle();
      expect(c.cleanupOffer, isNull);
    });

    test('안내가 뜬 뒤 session.restarted가 오면 안내를 거두고 다음에 다시 묻는다', () async {
      final c = await connected();
      cleanable(['C:/git/app-monza']);
      server.push({'type': 'session.upserted', 'session': inWorktree('working')});
      server.push({'type': 'session.upserted', 'session': inWorktree('stopped')});
      await until(() => c.cleanupOffer != null, what: 'offer');
      server.push({'type': 'session.upserted', 'session': inWorktree('starting', tag: 'tag-n')});
      server.push({'type': 'session.restarted', 'old_tag': 'tag-w', 'new_tag': 'tag-n'});
      await until(() => c.cleanupOffer == null, what: 'offer cleared');
      server.push({'type': 'session.upserted', 'session': inWorktree('stopped', tag: 'tag-n')});
      await until(() => c.cleanupOffer != null, what: 'asked again');
    });

    test('닫은 탭이 옮겨 가도 거둔 안내를 바로 알린다', () async {
      final c = await connected();
      cleanable(['C:/git/app-monza']);
      server.push({'type': 'session.upserted', 'session': inWorktree('working')});
      await until(() => c.board.sessions.isNotEmpty);
      c.hideTab('tag-w');
      server.push({'type': 'session.upserted', 'session': inWorktree('stopped')});
      await until(() => c.cleanupOffer != null, what: 'offer');
      var clearedSeen = false;
      c.addListener(() => clearedSeen |= c.cleanupOffer == null);
      server.push({'type': 'session.upserted', 'session': inWorktree('starting', tag: 'tag-n')});
      await until(() => c.board.byKey('tag-n') != null, what: 'new session');
      await settle(); // 앞 이벤트로 미뤄 둔 알림이 다 나간 뒤
      clearedSeen = false;
      c.debugApplyLive(const SessionRestarted('tag-w', 'tag-n'));
      expect(c.cleanupOffer, isNull);
      expect(clearedSeen, isTrue, reason: '듣는 쪽이 안내가 사라진 것을 바로 안다');
    });

    test('옮겨 가지 않은 stopped 세션은 교체 틈 뒤에 묻는다', () async {
      final c = await connected();
      c.ownedSwapGraceOverride = const Duration(milliseconds: 300);
      cleanable(['C:/git/app-monza']);
      server.push({'type': 'session.upserted', 'session': inWorktree('working')});
      await until(() => c.board.sessions.isNotEmpty);
      server.push({'type': 'session.upserted', 'session': inWorktree('stopped')});
      await settle();
      expect(server.gets, isNot(contains(cleanableUrl)), reason: '아직 교체 틈');
      await until(() => c.cleanupOffer != null, what: 'offer');
    });

    test('owned 세션이 stopped로 바뀌고 그 worktree가 정리 가능이면 안내를 하나 만든다', () async {
      final c = await connected();
      cleanable(['C:/git/app-monza']);
      server.push({'type': 'session.upserted', 'session': inWorktree('working')});
      await until(() => c.board.sessions.isNotEmpty);
      expect(c.cleanupOffer, isNull);
      server.push({'type': 'session.upserted', 'session': inWorktree('stopped')});
      await until(() => c.cleanupOffer != null, what: 'offer');
      expect((c.cleanupOffer!.projectId, c.cleanupOffer!.path, c.cleanupOffer!.label), ('p1', wt, 'monza'));
    });

    test('ended도 묻는다. failed·메인 폴더·정리 불가·모르는 origin은 묻지 않는다', () async {
      final c = await connected();
      cleanable(['C:/git/app-monza', 'C:/git/app']);
      for (final (tag, workspace, origin) in [
        ('tag-f', wt, null),
        ('tag-m', r'C:\git\app', null),
        ('tag-x', r'C:\git\app-other', null),
        ('tag-o', wt, {'kind': 'mystery'}),
      ]) {
        server.push({'type': 'session.upserted', 'session': inWorktree('working', tag: tag, workspace: workspace, origin: origin)});
        server.push({
          'type': 'session.upserted',
          'session': inWorktree(tag == 'tag-f' ? 'failed' : 'ended', tag: tag, workspace: workspace, origin: origin),
        });
      }
      await settle();
      expect(c.cleanupOffer, isNull);
      server.push({'type': 'session.upserted', 'session': inWorktree('working', tag: 'tag-e')});
      server.push({'type': 'session.upserted', 'session': inWorktree('ended', tag: 'tag-e')});
      await until(() => c.cleanupOffer != null, what: 'offer');
    });

    test('같은 경로는 한 번만 묻는다. 정리 목록 읽기 실패는 조용히 넘어간다', () async {
      final c = await connected();
      server.push({'type': 'session.upserted', 'session': inWorktree('working', tag: 'tag-1')});
      server.push({'type': 'session.upserted', 'session': inWorktree('stopped', tag: 'tag-1')});
      await settle();
      expect(c.cleanupOffer, isNull, reason: '정리 목록 404');
      cleanable(['C:/git/app-monza']);
      server.push({'type': 'session.upserted', 'session': inWorktree('working', tag: 'tag-2')});
      server.push({'type': 'session.upserted', 'session': inWorktree('stopped', tag: 'tag-2')});
      await until(() => c.cleanupOffer != null, what: 'offer');
      final first = c.cleanupOffer!;
      c.dismissCleanupOffer(first);
      expect(c.cleanupOffer, isNull);
      server.push({'type': 'session.upserted', 'session': inWorktree('working', tag: 'tag-3')});
      server.push({'type': 'session.upserted', 'session': inWorktree('stopped', tag: 'tag-3')});
      await settle();
      expect(c.cleanupOffer, isNull, reason: '이미 물은 경로');
    });

    test('acceptCleanup: 정리 API를 부르고 결과 한 줄, 패널 다시 읽기 신호', () async {
      final c = await connected();
      cleanable(['C:/git/app-monza']);
      server.push({'type': 'session.upserted', 'session': inWorktree('working')});
      server.push({'type': 'session.upserted', 'session': inWorktree('stopped')});
      await until(() => c.cleanupOffer != null, what: 'offer');
      final rev = c.worktreesRevision;
      server.onWrite = (m, p, b) => (status: 200, body: {'branch': 'monza', 'branch_deleted': true});
      final ok = await c.acceptCleanup(c.cleanupOffer!);
      expect(server.writes.single.path, '/api/projects/p1/worktrees/remove');
      expect(server.writes.single.body, {'path': wt});
      expect(ok.done, isTrue);
      expect(c.cleanupOffer, isNull);
      expect(c.worktreesRevision, rev + 1);
    });

    test('acceptCleanup 실패: 서버 오류를 그대로, 패널 신호 없음', () async {
      final c = await connected();
      cleanable(['C:/git/app-monza']);
      server.push({'type': 'session.upserted', 'session': inWorktree('working')});
      server.push({'type': 'session.upserted', 'session': inWorktree('stopped')});
      await until(() => c.cleanupOffer != null, what: 'offer');
      final rev = c.worktreesRevision;
      server.onWrite = (m, p, b) => (status: 409, body: {'error': 'worktree has uncommitted changes'});
      final r = await c.acceptCleanup(c.cleanupOffer!);
      expect(r.done, isFalse);
      expect(r.message, contains('worktree has uncommitted changes'));
      expect(c.worktreesRevision, rev);
    });
  });

  test('연결 전에는 쓰기 메서드가 "연결 안 됨"으로 실패한다', () async {
    final c = controller = BoardController(loadRuntime: () => const RuntimeMissing());
    await expectLater(c.discover(), throwsA(isA<NotConnectedException>()));
    expect(c.errorText(const NotConnectedException()), isNotEmpty);
  });

  test('openPastConversation([⋯] 이전 대화 열기): 메인 폴더 + resume, 실패는 사이드바 오류 줄', () async {
    final c = await connected();
    server.onWrite = (m, p, b) => (status: 201, body: owned('tag-r', 'tag-r'));
    await c.openPastConversation(c.board.projects.first);
    expect(server.writes.single.body, {'project_id': 'p1', 'location': 'main_folder', 'resume': true, 'claude_permission': 'auto'});
    expect(c.sidebarError, isNull);
    server.onWrite = (m, p, b) => (status: 500, body: {'error': 'boom'});
    await c.openPastConversation(c.board.projects.first);
    expect(c.sidebarError, contains('boom'));
  });

  test('quickRequest: 메인 폴더, 브랜치·첫 지시 없음. 여러 번 눌러도 같다', () {
    final c = BoardController(loadRuntime: () => const RuntimeMissing());
    addTearDown(c.dispose);
    const want = CreateSessionRequest(projectId: 'p1', location: LaunchLocation.mainFolder);
    expect(c.quickRequest('p1'), want);
    expect(c.quickRequest('p1'), want);
  });
}
