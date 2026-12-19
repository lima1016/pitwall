// pitwall로 가져오기 (DESIGN.md 6.1 `POST /api/sessions/:id/adopt`):
// 끝난 observed 세션만 가져올 수 있고, 성공하면 받은 세션 크게 보기를 연다. 가짜 HttpServer로 확인한다.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/board_controller.dart';

import 'project_actions_test.dart' show FakeServer, owned, token, until;

Map<String, Object?> observed(String id, {String status = 'ended', String? project = 'p1'}) => {
  'id': id,
  'project_id': project,
  'workspace': r'C:\git\app',
  'origin': {'kind': 'observed'},
  'status': status,
};

void main() {
  late Directory dir;
  late FakeServer server;
  BoardController? controller;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('pitwall_adopt_');
    server = FakeServer();
    server.sessions = [
      observed('done1'),
      observed('live1', status: 'working'),
      observed('loose1', project: null),
      owned('own1', 'tag-own', status: 'ended'),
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
    await until(() => c.status == ConnectionStatus.open && c.board.sessions.length == 4, what: 'connect');
    return c;
  }

  Session byId(BoardController c, String id) => c.board.sessions.firstWhere((s) => s.id == id);

  test('끝난 observed 세션이고 프로젝트가 있을 때만 가져올 수 있다', () async {
    final c = await connected();
    expect(c.canAdopt(byId(c, 'done1')), isTrue);
    expect(c.canAdopt(byId(c, 'live1')), isFalse, reason: '돌고 있으면 두 프로세스가 같은 대화를 쓴다');
    expect(c.canAdopt(byId(c, 'loose1')), isFalse, reason: '미분류');
    expect(c.canAdopt(byId(c, 'own1')), isFalse, reason: 'owned');
  });

  test('성공: POST /api/sessions/:id/adopt, 받은 세션 크게 보기를 연다', () async {
    final c = await connected();
    server.onWrite = (m, p, b) => (status: 201, body: owned('done1', 'tag-new'));
    await c.adoptSession(byId(c, 'done1'));
    final w = server.writes.single;
    expect((w.method, w.path, w.body), ('POST', '/api/sessions/done1/adopt', null));
    expect(c.focused?.key, 'tag-new');
    expect(c.adoptError('done1'), isNull);
    expect(c.isAdopting('done1'), isFalse);
  });

  test('가져오기 응답 전에 서버가 외부 카드를 빼도 가져온 세션을 연다', () async {
    final c = await connected();
    final old = byId(c, 'done1');
    c.openSession(old);
    final gate = server.holdWrites = Completer<void>();
    server.onWrite = (m, p, b) => (status: 201, body: owned('done1', 'tag-new'));
    final pending = c.adoptSession(old);
    await until(() => server.writes.isNotEmpty);
    server.push({'type': 'session.removed', 'session_id': 'done1'});
    await until(() => c.board.byId('done1') == null);
    gate.complete();
    await pending;
    expect(c.focusKey, 'tag-new');
  });

  test('실패: 그 세션의 오류 한 줄을 남기고 열지 않는다. 보내는 중 두 번째 호출은 무시한다', () async {
    final c = await connected();
    c.openSession(byId(c, 'done1'));
    final gate = server.holdWrites = Completer<void>();
    server.onWrite = (m, p, b) => (status: 409, body: {'error': 'a session with this id is already running'});
    final first = c.adoptSession(byId(c, 'done1'));
    await until(() => server.writes.isNotEmpty, what: 'first POST');
    expect(c.isAdopting('done1'), isTrue);
    await c.adoptSession(byId(c, 'done1'));
    gate.complete();
    await first;
    expect(server.writes.length, 1);
    expect(c.adoptError('done1'), contains('already running'));
    expect(c.focused?.key, 'done1');
    expect(c.actionError, isNull);
  });

  test('크게 보고 있지 않은 세션(보드 목록)에서 실패하면 화면 위 배너로 알린다', () async {
    final c = await connected();
    server.onWrite = (m, p, b) => (status: 409, body: {'error': 'a session with this id is already running'});
    await c.adoptSession(byId(c, 'done1'));
    expect(c.actionError, contains('already running'));
    expect(c.adoptError('done1'), isNull);
    expect(c.focused, isNull);
  });
}
