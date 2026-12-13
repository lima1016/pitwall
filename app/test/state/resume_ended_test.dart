// 끝난 owned 세션 [이어서]: 기록 API로 같은 폴더에서 다시 띄우고, 있던 칸에 연다. 가짜 HttpServer로 확인한다.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/board_controller.dart';

import 'project_actions_test.dart' show FakeServer, owned, token, until;

void main() {
  late Directory dir;
  late FakeServer server;
  BoardController? controller;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('pitwall_resume_ended_');
    server = FakeServer();
    server.sessions = [
      owned('done1', 'tag-done', status: 'ended'),
      owned('live1', 'tag-live', status: 'working'),
      {...owned('tag-unbound', 'tag-unbound', status: 'failed'), 'agent': 'codex'},
    ];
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
    await until(() => c.status == ConnectionStatus.open && c.board.sessions.length == 3, what: 'connect');
    return c;
  }

  Session byId(BoardController c, String id) => c.board.sessions.firstWhere((s) => s.id == id);

  test('끝났고 Claude 세션 id가 있는 owned만 이어서 열 수 있다', () async {
    final c = await connected();
    expect(c.canResumeEnded(byId(c, 'done1')), isTrue);
    expect(c.canResumeEnded(byId(c, 'live1')), isFalse);
    expect(c.canResumeEnded(byId(c, 'tag-unbound')), isFalse, reason: '대화가 시작되지 않았다');
  });

  test('대화 ID 없는 Codex도 같은 칸에서 새로 시작하고 중복 클릭을 막는다', () async {
    final c = await connected();
    final s = byId(c, 'tag-unbound');
    c.openSession(s);
    final pane = c.split!.paneOf(s.key);
    server.onWrite = (m, p, b) => (status: 201, body: owned('new', 'new'));
    await Future.wait([c.restartEnded(s), c.restartEnded(s, pickConversation: true)]);
    expect(server.writes.single.path, '/api/sessions');
    expect(server.writes.single.body, {
      'project_id': 'p1', 'location': 'main_folder', 'agent': 'codex',
      'codex_reviewer': 'auto_review',
    });
    expect(c.focused?.key, 'new');
    expect(c.split!.paneOf('new'), pane);
    expect(c.split!.paneOf(s.key), isNull);
  });

  test('Codex 이전 대화 선택은 원래 작업 폴더에서 열고 실패하면 마지막 화면을 유지한다', () async {
    const path = r'C:\git\wt';
    (server.sessions.last as Map)['workspace'] = path;
    final c = await connected();
    final s = byId(c, 'tag-unbound');
    c.openSession(s);
    server.onWrite = (m, p, b) => (status: 404, body: {'error': 'missing folder'});
    await c.restartEnded(s, pickConversation: true);
    expect(server.writes.single.body, {
      'project_id': 'p1', 'location': 'existing_worktree', 'worktree': path, 'agent': 'codex', 'resume': true,
      'codex_reviewer': 'auto_review',
    });
    expect(c.focused?.key, s.key);
    expect(c.resumeError(s.id), contains('missing folder'));
  });

  test('성공: 그 폴더로 기록 API를 부르고 새 세션을 크게 본다', () async {
    final c = await connected();
    final s = byId(c, 'done1');
    c.openSession(s);
    server.onWrite = (m, p, b) => (status: 201, body: owned('tag-new', 'tag-new'));
    await c.resumeEnded(s);
    final w = server.writes.single;
    expect((w.method, w.path), ('POST', '/api/history/done1/resume'));
    expect(w.body, {'cwd': s.workspace});
    expect(c.focused?.key, 'tag-new');
    expect(c.resumeError('done1'), isNull);
    expect(c.isResuming('done1'), isFalse);
  });

  test('실패: 오류 한 줄을 남기고 보던 세션에 머문다. 이어갈 대화가 없으면(404) 그렇게 알린다', () async {
    final c = await connected();
    final s = byId(c, 'done1');
    c.openSession(s);
    server.onWrite = (m, p, b) => (status: 409, body: {'error': 'already running'});
    await c.resumeEnded(s);
    expect(c.resumeError('done1'), contains('already running'));
    expect(c.focused?.key, 'tag-done');
    server.onWrite = (m, p, b) => (status: 404, body: {'error': 'no resumable session with this id'});
    await c.resumeEnded(s);
    expect(c.resumeError('done1'), isNot(contains('no resumable')));
    expect(c.resumeError('done1'), isNotNull);
    expect(c.actionError, isNull, reason: '그 세션 화면에 보인다');
  });

  test('크게 보고 있지 않은 세션(보드 목록)에서 실패하면 화면 위 배너로 알린다', () async {
    final c = await connected();
    server.onWrite = (m, p, b) => (status: 409, body: {'error': 'already running'});
    await c.resumeEnded(byId(c, 'done1'));
    expect(c.actionError, contains('already running'));
    expect(c.resumeError('done1'), isNull, reason: '한 곳에만');
    server.onWrite = (m, p, b) => (status: 201, body: owned('tag-new', 'tag-new'));
    await c.resumeEnded(byId(c, 'done1'));
    expect(c.actionError, isNull, reason: '다시 누르면 지운다');
  });
}
