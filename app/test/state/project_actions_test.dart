// M5.3 쓰기 동작: 가짜 HttpServer로 discover / 프로젝트 추가·해제 / 새 세션 / 바로 시작 / worktree 목록을 확인한다.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:pitwall_app/state/split_layout.dart' show DropEdge;
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/launch_types.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/board_state.dart';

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

  Future<BoardController> connected() async {
    final rt = File('${dir.path}${Platform.pathSeparator}runtime.json')
      ..writeAsStringSync(jsonEncode({'port': server.port, 'token': token, 'pid': 1}));
    final c = controller = BoardController(
      loadRuntime: () => readRuntimeFile(rt),
      backoff: (_) => const Duration(milliseconds: 20),
    )..start();
    await until(() => c.status == ConnectionStatus.open && c.board.projects.isNotEmpty, what: 'connect');
    return c;
  }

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
    expect(server.writes.single.body, {'project_id': 'p1', 'location': 'new_worktree', 'branch': 'feat/x', 'prompt': 'go'});
    expect(s.key, 'tag-n');
    expect(c.board.byKey('tag-n'), isNotNull);
    expect(c.focused?.key, 'tag-n');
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

  test('quickStart: 새 worktree + 자동 브랜치, 첫 지시 없음. 보내는 중엔 그 프로젝트를 다시 보내지 않고, 끝나면 크게 보기', () async {
    final c = await connected();
    c.clock = () => DateTime(2026, 12, 1, 9, 5, 7);
    server.holdWrites = Completer<void>();
    server.onWrite = (m, p, b) => (status: 201, body: owned('tag-q', 'tag-q'));
    final first = c.quickStart(c.board.projects.first);
    await until(() => server.writes.isNotEmpty);
    expect(c.isQuickStarting('p1'), isTrue);
    await c.quickStart(c.board.projects.first);
    server.holdWrites!.complete();
    await first;
    expect(server.writes.length, 1);
    expect(server.writes.single.body, {'project_id': 'p1', 'location': 'new_worktree', 'branch': 'session-20261201-090507'});
    expect(c.isQuickStarting('p1'), isFalse);
    expect(c.focused?.key, 'tag-q');
  });

  test('quickStart 실패는 프로젝트 이름과 서버 오류를 사이드바 오류로', () async {
    final c = await connected();
    server.onWrite = (m, p, b) => (status: 400, body: {'error': 'not a git repository'});
    await c.quickStart(c.board.projects.first);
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

  test('artifact.copied: 복사 알림 한 줄, 실패면 오류. 올 때마다 새 알림', () async {
    final c = await connected();
    server.push({
      'type': 'artifact.copied',
      'project_id': 'p1',
      'file': 'app-1.0.jar',
      'dir': 'build/libs',
      'dest': r'C:\git\app\build\libs\app-1.0.jar',
    });
    await until(() => c.artifactNotice != null, what: 'notice');
    final first = c.artifactNotice!;
    expect(first.failed, isFalse);
    expect(first.message, allOf(contains('app-1.0.jar'), contains('build/libs')));
    server.push({
      'type': 'artifact.copied',
      'project_id': 'p1',
      'file': 'app-1.0.jar',
      'dir': 'build/libs',
      'dest': r'C:\git\app\build\libs\app-1.0.jar',
      'error': 'file is in use',
    });
    await until(() => !identical(c.artifactNotice, first), what: 'second notice');
    expect(c.artifactNotice!.failed, isTrue);
    expect(c.artifactNotice!.message, contains('file is in use'));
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

    test('ended도 묻는다. failed·메인 폴더·정리 불가·observed는 묻지 않는다', () async {
      final c = await connected();
      cleanable(['C:/git/app-monza', 'C:/git/app']);
      for (final (tag, workspace, origin) in [
        ('tag-f', wt, null),
        ('tag-m', r'C:\git\app', null),
        ('tag-x', r'C:\git\app-other', null),
        ('tag-o', wt, {'kind': 'observed'}),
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

  test('quickStartMain([⋯] 메인 폴더에서 시작): 메인 폴더 + 첫 지시 없음', () async {
    final c = await connected();
    server.onWrite = (m, p, b) => (status: 201, body: owned('tag-m', 'tag-m'));
    await c.quickStartMain(c.board.projects.first);
    expect(server.writes.single.body, {'project_id': 'p1', 'location': 'main_folder'});
  });

  test('openPastConversation([⋯] 이전 대화 열기): 메인 폴더 + resume, 실패는 사이드바 오류 줄', () async {
    final c = await connected();
    server.onWrite = (m, p, b) => (status: 201, body: owned('tag-r', 'tag-r'));
    await c.openPastConversation(c.board.projects.first);
    expect(server.writes.single.body, {'project_id': 'p1', 'location': 'main_folder', 'resume': true});
    expect(c.sidebarError, isNull);
    server.onWrite = (m, p, b) => (status: 500, body: {'error': 'boom'});
    await c.openPastConversation(c.board.projects.first);
    expect(c.sidebarError, contains('boom'));
  });

  test('quickRequest: 같은 초에 같은 프로젝트로 또 만들면 -2, -3을 붙인다. 다른 프로젝트는 그대로', () {
    final c = BoardController(loadRuntime: () => const RuntimeMissing());
    addTearDown(c.dispose);
    c.clock = () => DateTime(2026, 12, 1, 9, 5, 7);
    expect(c.quickRequest('p1').branch, 'session-20261201-090507');
    expect(c.quickRequest('p1').branch, 'session-20261201-090507-2');
    expect(c.quickRequest('p1').branch, 'session-20261201-090507-3');
    expect(c.quickRequest('p2').branch, 'session-20261201-090507');
    expect(c.quickRequest('p2').location, LaunchLocation.newWorktree);
    expect(c.quickRequest('p2').prompt, isNull);
  });
}
