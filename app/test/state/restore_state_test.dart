// M6.3 세션 복원 (DESIGN.md 9장 M6.3 "앱 화면: 사이드바 '이어서 하기'"): 컨트롤러가 목록을 받고
// 이어서 하기·지우기를 처리한다. 가짜 HttpServer로 확인한다.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/board_controller.dart';

import 'project_actions_test.dart' show FakeServer, owned, token, until;

Map<String, Object?> item(String id, String project) => {
  'session_id': id,
  'project_id': project,
  'workspace': r'C:\git\app',
  'location': 'main_folder',
  'branch': 'main',
  'started_at': '2026-12-01T01:00:00Z',
  'last_at': '2026-12-01T03:00:00Z',
  'last_status': 'idle',
};

void main() {
  late Directory dir;
  late FakeServer server;
  BoardController? controller;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('pitwall_restore_');
    server = FakeServer();
    server.resumable = [item('s1', 'p1'), item('s2', 'p2')];
    await server.start();
  });

  tearDown(() async {
    controller?.dispose();
    controller = null;
    await server.stop();
    dir.deleteSync(recursive: true);
  });

  Future<BoardController> connected({bool waitList = true}) async {
    final rt = File('${dir.path}${Platform.pathSeparator}runtime.json')
      ..writeAsStringSync(jsonEncode({'port': server.port, 'token': token, 'pid': 1}));
    final c = controller = BoardController(
      loadRuntime: () => readRuntimeFile(rt),
      backoff: (_) => const Duration(milliseconds: 20),
    )..start();
    await until(() => c.status == ConnectionStatus.open && c.board.projects.isNotEmpty, what: 'connect');
    if (waitList) await until(() => server.gets.contains('/api/sessions/resumable'), what: 'resumable fetch');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    return c;
  }

  int listGets() => server.gets.where((p) => p == '/api/sessions/resumable').length;

  test('연결되면 이어서 할 세션 목록을 한 번 받는다', () async {
    final c = await connected();
    expect(c.resumable.map((r) => r.sessionId), ['s1', 's2']);
    expect(c.resumableFor('p1').map((r) => r.sessionId), ['s1']);
    expect(listGets(), 1);
  });

  test('목록을 못 받으면 빈 목록이고 사이드바 오류는 없다', () async {
    server.resumableStatus = 500;
    final c = await connected();
    expect(c.resumable, isEmpty);
    expect(c.sidebarError, isNull);
  });

  test('이어서 하기 성공: 그 세션 크게 보기를 열고 목록을 다시 받는다', () async {
    final c = await connected();
    server.onWrite = (m, p, b) {
      server.resumable = [item('s2', 'p2')];
      return (status: 201, body: owned('s1', 'tag-1'));
    };
    await c.resumeSession(c.resumableFor('p1').single);
    expect(server.writes.single.path, '/api/sessions/resumable/s1/resume');
    expect(c.focused?.id, 's1');
    expect(c.resumable.map((r) => r.sessionId), ['s2'], reason: '응답을 받자마자 목록에서 뺀다');
    await until(() => listGets() == 2, what: 'refetch');
    expect(c.isResuming('s1'), isFalse);
  });

  test('이어서 하기 실패: 서버 오류를 사이드바 오류로 보이고 세션을 열지 않는다', () async {
    final c = await connected();
    server.onWrite = (m, p, b) => (status: 409, body: {'error': 'a session with this id is already running'});
    await c.resumeSession(c.resumableFor('p1').single);
    expect(c.sidebarError, contains('a session with this id is already running'));
    expect(c.focused, isNull);
    await until(() => listGets() == 2, what: 'refetch after failure');
  });

  test('이어서 하기: 보내는 중 두 번째 호출은 무시한다', () async {
    final c = await connected();
    final gate = server.holdWrites = Completer<void>();
    server.onWrite = (m, p, b) => (status: 201, body: owned('s1', 'tag-1'));
    final r = c.resumableFor('p1').single;
    final first = c.resumeSession(r);
    await until(() => server.writes.isNotEmpty, what: 'first POST');
    expect(c.isResuming('s1'), isTrue);
    await c.resumeSession(r);
    gate.complete();
    await first;
    expect(server.writes.length, 1);
  });

  test('지우기: DELETE 뒤 목록에서 빠진다. 404도 조용히 뺀다', () async {
    final c = await connected();
    await c.forgetResumable(c.resumableFor('p1').single);
    expect(server.writes.single.method, 'DELETE');
    expect(c.resumableFor('p1'), isEmpty);
    server.onWrite = (m, p, b) => (status: 404, body: {'error': 'no resumable session with this id'});
    await c.forgetResumable(c.resumableFor('p2').single);
    expect(c.resumableFor('p2'), isEmpty);
    expect(c.sidebarError, isNull);
  });

  test('자동 펼침은 앱을 켠 뒤 한 번만: 다시 연결해도 다시 주지 않는다', () async {
    final c = await connected();
    expect(c.takeResumeAutoExpand(), {'p1', 'p2'});
    expect(c.takeResumeAutoExpand(), isEmpty);
    for (final ws in List.of(server.sockets)) {
      await ws.close();
    }
    server.sockets.clear();
    await until(() => c.status != ConnectionStatus.open, what: 'drop');
    await until(() => c.status == ConnectionStatus.open && listGets() >= 2, what: 'reconnect + refetch');
    expect(c.takeResumeAutoExpand(), isEmpty);
  });

  test('목록이 비어 있으면 자동 펼침도 없다', () async {
    server.resumable = [];
    final c = await connected();
    expect(c.takeResumeAutoExpand(), isEmpty);
  });

  test('프로젝트 등록 해제 뒤 목록을 다시 받는다', () async {
    final c = await connected();
    server.resumable = [item('s2', 'p2')];
    await c.removeProject(c.board.projects.first);
    await until(() => c.resumableFor('p1').isEmpty, what: 'refetch after remove');
    expect(listGets(), 2);
  });

  // 2026-12-02: 서버가 켜져 있는 동안 끝난 세션도 바로 목록에 들어간다(앱을 닫아도 서버는 계속 돈다).
  test('owned 세션이 끝나면 목록을 다시 받는다. observed나 살아 있는 변화로는 받지 않는다', () async {
    server.sessions = [owned('c1', 't1', status: 'working'), {'id': 'o1', 'project_id': 'p1', 'status': 'working'}];
    final c = await connected();
    final before = listGets();
    server.push({'type': 'session.upserted', 'session': owned('c1', 't1', status: 'idle')});
    server.push({'type': 'session.upserted', 'session': {'id': 'o1', 'project_id': 'p1', 'status': 'ended'}});
    await Future<void>.delayed(const Duration(milliseconds: 900));
    expect(listGets(), before, reason: '살아 있는 owned 변화와 observed 종료는 다시 받지 않는다');
    server.push({'type': 'session.upserted', 'session': owned('c1', 't1', status: 'stopped')});
    await until(() => listGets() == before + 1, what: 'refetch after end');
    server.push({'type': 'session.removed', 'session_id': 'c1'});
    await until(() => listGets() == before + 2, what: 'refetch after remove');
    expect(c.board.sessions.where((s) => s.id == 'c1'), isEmpty);
  });

  test('세션 타입: 이어서 연 세션은 보드에 owned로 들어간다', () async {
    final c = await connected();
    server.onWrite = (m, p, b) => (status: 201, body: owned('s1', 'tag-1'));
    await c.resumeSession(c.resumableFor('p1').single);
    expect(c.board.sessions.single.origin, isA<OwnedOrigin>());
  });
}
