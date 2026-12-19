// M5.5 메모리/Git API (DESIGN.md 6.1 메모리·git API 세부, 6.2 memory.changed).
// 파싱은 관대하게, REST는 가짜 HttpServer로 경로·본문·오류 코드를 확인한다.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/project_types.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/board_controller.dart';

const token = 'panel-token-0123456789';

class _Req {
  _Req(this.method, this.path, this.auth, this.body, [this.query = const {}]);
  final String method;
  final Map<String, String> query;
  final String path;
  final String? auth;
  final Object? body;
}

/// /api/projects, /api/sessions, /ws, 메모리, git만 아는 가짜 서버.
class _Server {
  late HttpServer _server;
  int get port => _server.port;
  final requests = <_Req>[];
  final sockets = <WebSocket>[];

  int status = HttpStatus.ok;
  Object? body;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> _handle(HttpRequest r) async {
    if (r.uri.path == '/ws') {
      sockets.add(await WebSocketTransformer.upgrade(r)..listen((_) {}));
      return;
    }
    final text = await utf8.decoder.bind(r).join();
    // 인코딩된 경로 그대로 본다 (프로젝트 id에 공백이 있을 때).
    requests.add(_Req(r.method, r.requestedUri.path, r.headers.value(HttpHeaders.authorizationHeader),
        text.isEmpty ? null : jsonDecode(text), r.uri.queryParameters));
    final Object? out = switch (r.uri.path) {
      '/api/projects' => [
        {'id': 'p1', 'name': 'app', 'path': r'C:\git\app'},
      ],
      '/api/sessions' => <Object?>[],
      _ => body,
    };
    final st = r.uri.path.startsWith('/api/projects/') ? status : HttpStatus.ok;
    r.response.statusCode = st;
    r.response.headers.contentType = ContentType.json;
    r.response.write(jsonEncode(out));
    await r.response.close();
  }

  void push(Map<String, Object?> e) {
    for (final ws in sockets) {
      ws.add(jsonEncode(e));
    }
  }

  Future<void> dropSockets() async {
    for (final ws in List.of(sockets)) {
      await ws.close();
    }
    sockets.clear();
  }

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
  test('로컬 API는 리디렉션을 따라가지 않는다', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final api = PitwallApi(RuntimeInfo(port: server.port, token: token, pid: 1));
    addTearDown(() async {
      api.close();
      await server.close(force: true);
    });
    var calls = 0;
    server.listen((r) {
      if (++calls == 1) {
        r.response.statusCode = HttpStatus.found;
        r.response.headers.set(HttpHeaders.locationHeader, '/other');
      } else {
        r.response.write('[]');
      }
      r.response.close();
    });
    await expectLater(api.sessions(), throwsA(isA<ApiException>()));
    expect(calls, 1);
  });

  group('파싱', () {
    test('메모리 목록: 파일과 건너뛴 파일, 못 읽는 항목은 그 항목만 건너뛴다', () {
      final l = MemoryListing.parse({
        'files': [
          {'path': 'CLAUDE.md', 'content': '# hi', 'hash': 'h1', 'extra': 1},
          {'path': '.claude/a.md', 'content': '', 'hash': 'h2'},
          {'content': 'no path', 'hash': 'h3'},
          'garbage',
          {'path': 'x.md', 'content': 'no hash'},
        ],
        'skipped': [
          {'path': '.claude/img.png', 'reason': 'binary'},
          {'path': '.claude/big.md', 'reason': 'something_new'},
          {'reason': 'binary'},
        ],
      });
      expect(l.files.map((f) => f.path), ['CLAUDE.md', '.claude/a.md']);
      expect(l.files.first.content, '# hi');
      expect(l.files.first.hash, 'h1');
      expect(l.skipped.map((s) => '${s.path}:${s.reason}'), ['.claude/img.png:binary', '.claude/big.md:something_new']);
    });

    test('메모리 목록: 모양이 틀리면 빈 목록', () {
      for (final bad in [null, 'x', 3, <Object?>[], {'files': 'no'}]) {
        final l = MemoryListing.parse(bad);
        expect(l.files, isEmpty, reason: '$bad');
        expect(l.skipped, isEmpty, reason: '$bad');
      }
    });

    test('withFile: 같은 경로는 바꾸고 새 경로는 끝에 붙인다', () {
      const l = MemoryListing(files: [MemoryFile(path: 'a', content: '1', hash: 'h1')], skipped: []);
      final a = l.withFile(const MemoryFile(path: 'a', content: '2', hash: 'h2'));
      expect(a.files.single.content, '2');
      final b = l.withFile(const MemoryFile(path: 'b', content: '3', hash: 'h3'));
      expect(b.files.map((f) => f.path), ['a', 'b']);
    });

    test('git 요약: 브랜치(detached면 null), worktree, 변경 수, 커밋', () {
      final g = GitSummary.parse({
        'branch': null,
        'default_base': 'origin/main',
        'last_fetch': '2026-12-04T01:02:03Z',
        'changed_files': 3,
        'worktrees': [
          {'path': r'C:\git\app', 'head': 'abc', 'branch': 'main', 'detached': false, 'bare': false},
          {'path': r'C:\git\app-x', 'head': 'def', 'branch': null, 'detached': true, 'bare': false},
          {'branch': 'no-path'},
        ],
        'recent_commits': [
          {'hash': 'a' * 40, 'short_hash': 'aaaaaaa', 'author': '김', 'date': '2026-11-14T09:00:00+09:00', 'subject': 's'},
          {'short_hash': 'no hash'},
        ],
      });
      expect(g.branch, isNull);
      expect(g.defaultBase, 'origin/main');
      expect(g.lastFetch, DateTime.utc(2026, 12, 4, 1, 2, 3));
      expect(g.changedFiles, 3);
      expect(g.worktrees.length, 2);
      expect(g.worktrees[0].branch, 'main');
      expect(g.worktrees[1].detached, isTrue);
      expect(g.recentCommits.single.shortHash, 'aaaaaaa');
      expect(g.recentCommits.single.author, '김');
      expect(shortCommitDate(g.recentCommits.single.date), '2026-11-14 09:00');
    });

    test('git 요약: 필드가 빠져도 기본값', () {
      final g = GitSummary.parse({'branch': 'main'});
      expect(g.branch, 'main');
      expect(g.defaultBase, isNull);
      expect(g.lastFetch, isNull);
      expect(g.changedFiles, 0);
      expect(g.worktrees, isEmpty);
      expect(g.recentCommits, isEmpty);
      expect(GitSummary.parse('x').worktrees, isEmpty);
      expect(shortCommitDate('short'), 'short');
    });

    test('memory.changed 이벤트', () {
      final e = BoardEvent.parse(jsonEncode({'type': 'memory.changed', 'project_id': 'p1', 'path': 'CLAUDE.md'}));
      expect(e, isA<MemoryChanged>());
      expect((e! as MemoryChanged).projectId, 'p1');
      expect((e as MemoryChanged).path, 'CLAUDE.md');
      expect(BoardEvent.parse(jsonEncode({'type': 'memory.changed'})), isNull, reason: 'project_id 없음');
    });

    test('없앤 artifact.copied는 모르는 이벤트로 무시한다 (예전 서버)', () {
      final e = BoardEvent.parse(
        jsonEncode({'type': 'artifact.copied', 'project_id': 'p1', 'file': 'a.jar', 'dir': 'build/libs', 'dest': 'C:/x/a.jar'}),
      );
      expect(e, isA<IgnoredEvent>());
    });
  });

  group('REST', () {
    late _Server server;
    late PitwallApi api;

    setUp(() async {
      server = _Server();
      await server.start();
      api = PitwallApi(RuntimeInfo(port: server.port, token: token, pid: 1));
    });

    tearDown(() async {
      api.close();
      await server.stop();
    });

    test('GET memory: 프로젝트 id를 경로 조각으로 인코딩하고 Bearer를 보낸다', () async {
      server.body = {
        'files': [
          {'path': 'CLAUDE.md', 'content': 'x', 'hash': 'h'},
        ],
        'skipped': [],
      };
      final l = await api.memory('p 1');
      expect(l.files.single.hash, 'h');
      final r = server.requests.single;
      expect(r.method, 'GET');
      expect(r.path, '/api/projects/p%201/memory');
      expect(r.auth, 'Bearer $token');
    });

    test('PUT memory: path, content, base_hash를 보낸다. 새 파일이면 base_hash null', () async {
      server.body = {'path': 'CLAUDE.md', 'hash': 'new'};
      final saved = await api.saveMemory('p1', path: 'CLAUDE.md', content: '한글\n', baseHash: 'old');
      expect(saved.hash, 'new');
      await api.saveMemory('p1', path: 'CLAUDE.local.md', content: '', baseHash: null);
      expect(server.requests.map((r) => '${r.method} ${r.path}'), [
        'PUT /api/projects/p1/memory',
        'PUT /api/projects/p1/memory',
      ]);
      expect(server.requests[0].body, {'path': 'CLAUDE.md', 'content': '한글\n', 'base_hash': 'old'});
      final second = server.requests[1].body! as Map;
      expect(second.containsKey('base_hash'), isTrue);
      expect(second['base_hash'], isNull);
    });

    test('PUT memory 409: ApiException(409)과 서버 문구', () async {
      server.status = HttpStatus.conflict;
      server.body = {'error': 'file changed since it was read', 'current_hash': 'h3'};
      final err = await api
          .saveMemory('p1', path: 'CLAUDE.md', content: 'x', baseHash: 'h1')
          .then<Object?>((_) => null, onError: (Object e) => e);
      expect(err, isA<ApiException>());
      expect((err! as ApiException).statusCode, 409);
      expect(err.toString(), 'file changed since it was read');
    });

    test('GET git: 요약을 읽고, 422면 git 오류 문구', () async {
      server.body = {'branch': 'main', 'worktrees': [], 'changed_files': 2, 'recent_commits': []};
      expect((await api.git('p1')).changedFiles, 2);
      expect(server.requests.single.path, '/api/projects/p1/git');

      server.status = HttpStatus.unprocessableEntity;
      server.body = {'error': 'fatal: not a git repository'};
      final err = await api.git('p1').then<Object?>((_) => null, onError: (Object e) => e);
      expect((err! as ApiException).statusCode, 422);
      expect(err.toString(), 'fatal: not a git repository');
    });

    test('GET diff·diff/file: root·base·path를 쿼리로 보내고 읽는다 (M6.2)', () async {
      server.body = {'root': 'C:/w', 'base': 'origin/develop', 'auto': true, 'candidates': [], 'files': [], 'truncated': false};
      expect((await api.diff('p1', 'C:/w', base: 'main')).base, 'origin/develop');
      server.body = {'path': 'a.rs', 'binary': false, 'too_large': false, 'hunks': []};
      expect((await api.fileDiff('p1', 'C:/w', 'a.rs')).path, 'a.rs');
      await api.fileDiff('p1', 'C:/w', 'b.rs', base: 'HEAD', oldPath: 'a.rs');
      expect(server.requests.map((r) => r.path), [
        '/api/projects/p1/diff',
        '/api/projects/p1/diff/file',
        '/api/projects/p1/diff/file',
      ]);
      expect(server.requests[0].query, {'root': 'C:/w', 'base': 'main'});
      expect(server.requests[1].query, {'root': 'C:/w', 'path': 'a.rs'});
      expect(server.requests[2].query, {'root': 'C:/w', 'path': 'b.rs', 'base': 'HEAD', 'old_path': 'a.rs'});
    });

    test('GET worktrees/cleanable: 경로 목록과 정리 못 하는 이유. 이상한 값은 건너뛴다 (M6.1 정리 가능)', () async {
      server.body = {
        'paths': ['C:/git/app-a', '', 3, 'C:/git/app-b'],
        'blocked': [
          {'path': 'C:/git/app-x', 'reason': 'not_merged', 'unmerged': 3},
          {'path': 'C:/git/app-w', 'reason': 'not_merged', 'unmerged': 'x'},
          {'path': 'C:/git/app-y', 'reason': 'no_commits'},
          {'path': 'C:/git/app-l', 'reason': 'locked'},
          {'path': 'C:/git/app-z', 'reason': 'someday'},
          {'path': '', 'reason': 'link'},
          'junk',
        ],
        'archived': [
          {'branch': 'wip', 'date': '2026-12-01T10:00:00+09:00'},
          {'branch': ''},
          7,
        ],
      };
      final r = await api.cleanableWorktrees('p 1');
      expect(r.paths, ['C:/git/app-a', 'C:/git/app-b']);
      expect(r.blocked, [
        ('C:/git/app-x', CleanBlock.notMerged),
        ('C:/git/app-w', CleanBlock.notMerged),
        ('C:/git/app-y', CleanBlock.noCommits),
        ('C:/git/app-l', CleanBlock.locked),
      ]);
      expect(r.archived, ['wip']);
      expect(r.unmerged, {'C:/git/app-x': 3}, reason: '안 합친 커밋 수, 이상한 값은 없는 것으로');
      expect(server.requests.single.method, 'GET');
      expect(server.requests.single.path, '/api/projects/p%201/worktrees/cleanable');
      expect(parseCleanable('x').paths, isEmpty);
      expect(parseCleanable({'paths': 'C:/x'}).paths, isEmpty);
      expect(parseCleanable({'paths': <String>[]}).blocked, isEmpty, reason: '옛 서버는 blocked가 없다');
    });

    test('POST worktrees/remove: 확인한 것만 본문에 넣는다. 409 changes는 줄로 읽는다', () async {
      server.body = {'branch': 'feat/x', 'branch_deleted': true};
      final r = await api.removeWorktree('p1', 'C:/git/app-x', force: true, deleteBranch: true);
      expect(r.branchDeleted, isTrue);
      expect(server.requests.single.body, {'path': 'C:/git/app-x', 'force': true, 'delete_branch': true});
      expect(
        changedLines(const ApiException(409, 'x', {'error': 'x', 'changes': [' M a.rs']})),
        [' M a.rs'],
      );
      expect(changedLines(const ApiException(409, 'locked')), isNull);
    });
  });

  group('memory.changed 전달', () {
    late _Server server;
    late Directory dir;
    late File rt;
    BoardController? c;

    setUp(() async {
      server = _Server();
      await server.start();
      dir = Directory.systemTemp.createTempSync('pitwall_panel_');
      rt = File('${dir.path}${Platform.pathSeparator}runtime.json')
        ..writeAsStringSync(jsonEncode({'port': server.port, 'token': token, 'pid': 1}));
    });

    tearDown(() async {
      c?.dispose();
      await server.stop();
      dir.deleteSync(recursive: true);
    });

    test('memory.changed가 오면 그 프로젝트 번호만 오르고, 다시 연결되면 모두 오른다', () async {
      final ctrl = c = BoardController(
        loadRuntime: () => readRuntimeFile(rt),
        backoff: (_) => const Duration(milliseconds: 20),
      )..start();
      await until(() => ctrl.status == ConnectionStatus.open);
      expect(ctrl.api, isNotNull, reason: '연결되면 패널이 REST를 부를 수 있다');
      final p1 = ctrl.memory.of('p1');
      final p2 = ctrl.memory.of('p2');
      var notified = 0;
      ctrl.memory.addListener(() => notified++);

      server.push({'type': 'memory.changed', 'project_id': 'p1', 'path': 'CLAUDE.md'});
      await until(() => ctrl.memory.of('p1') == p1 + 1, what: 'bump p1');
      expect(ctrl.memory.of('p2'), p2);
      expect(notified, 1);

      await server.dropSockets();
      await until(() => ctrl.status == ConnectionStatus.reconnecting, what: 'drop');
      await until(() => ctrl.status == ConnectionStatus.open, what: 'reconnect');
      await until(() => ctrl.memory.of('p2') > p2, what: 'bump all on reconnect');
      expect(ctrl.memory.of('p1'), greaterThan(p1 + 1));
    });

    test('연결이 없으면 api는 null', () async {
      final ctrl = c = BoardController(loadRuntime: () => const RuntimeMissing());
      expect(ctrl.api, isNull);
    });
  });
}
