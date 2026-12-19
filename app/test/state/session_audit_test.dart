import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/pty.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/board_state.dart';
import 'package:pitwall_app/state/review.dart';

import 'project_actions_test.dart' show FakeServer, owned, until, token;
import 'sleeping_tabs_test.dart' show Store, item, twoPanes;

void main() {
  late FakeServer server;
  late BoardController c;
  late Store store;
  setUp(() async {
    server = FakeServer();
    await server.start();
    store = Store();
    c = BoardController(
      loadRuntime: () => RuntimeOk(RuntimeInfo(port: server.port, token: token, pid: 1)),
    )..splitStore = store;
  });
  tearDown(() async {
    c.dispose();
    await server.stop();
  });
  Future<void> start() async {
    c.start();
    await until(() => c.status == ConnectionStatus.open && server.gets.contains('/api/sessions/resumable'));
    await c.reloadResumable();
  }

  Future<Session> setupFailed() async {
    server.sessions = [owned('s1', 't1', status: 'failed')];
    server.resumable = [
      {...item('s1', 't1'), 'last_status': 'failed'},
    ];
    await start();
    final old = c.board.byKey('t1')!;
    c.openSession(old);
    return old;
  }

  test('삭제 알림이 먼저 와도 삭제한 세션을 자동으로 다시 열지 않는다', () async {
    final old = await setupFailed();
    server.holdWrites = Completer<void>();
    server.onWrite = (m, p, b) => m == 'DELETE' ? (status: 204, body: null) : (status: 201, body: owned('new', 'new'));
    final deleting = c.dismissSession(old);
    await until(() => server.writes.isNotEmpty);
    server.push({'type': 'session.removed', 'session_id': 's1'});
    await until(() => c.board.byKey('t1') == null);
    expect(c.isWaking('t1'), isFalse);
    server.holdWrites!.complete();
    await deleting;
    await Future<void>.delayed(Duration.zero);
    expect(c.focusKey, isNull);
    expect(server.writes.map((x) => '${x.method} ${x.path}'), ['DELETE /api/sessions/t1']);
  });

  test('복원 응답 전 전체 세션으로 나가면 그 화면을 유지한다', () async {
    final old = await setupFailed();
    server.holdWrites = Completer<void>();
    server.onWrite = (m, p, b) => (status: 201, body: owned('new', 'new'));
    final pending = c.resumeEnded(old);
    await until(() => server.writes.isNotEmpty);
    c.setFilter(const AllFilter());
    expect([c.focusKey, store.last], [null, null]);
    server.push({'type': 'session.removed', 'session_id': 's1'});
    await until(() => c.board.byKey('t1') == null);
    server.resumable = [];
    server.holdWrites!.complete();
    await pending;
    expect([c.focusKey, store.last], [null, null]);
    expect(c.board.byKey('new'), isNotNull);
  });

  for (final eventFirst in [false, true]) {
    test('복원 중 닫은 탭은 새 태그가 도착해도 다시 열지 않는다 (갱신 먼저 $eventFirst)', () async {
      store.data = {
        'p1': twoPanes(left: ['t1'], right: ['t2']),
      };
      store.last = 'p1';
      server.sessions = [owned('s2', 't2', status: 'working')];
      server.resumable = [item('s1', 't1')];
      server.holdWrites = Completer<void>();
      server.onWrite = (m, p, b) => (status: 201, body: owned('new', 'new'));
      await start();
      await until(() => server.writes.isNotEmpty);
      expect(c.isWaking('t1'), isTrue);
      c.hideTab('t1');
      expect(c.split!.allKeys, ['t2']);
      server.resumable = [];
      if (eventFirst) {
        server.push({'type': 'session.upserted', 'session': owned('new', 'new')});
        await until(() => c.board.byKey('new') != null);
      }
      server.holdWrites!.complete();
      await until(() => !c.isWaking('t1'));
      expect(c.board.byKey('new'), isNotNull);
      server.push({'type': 'session.removed', 'session_id': 'new'});
      server.push({'type': 'session.upserted', 'session': owned('s1', 'new', status: 'working')});
      await until(() => c.board.byId('s1') != null);
      expect(c.split!.allKeys.toList(), ['t2']);
      expect(c.closedTabCount, 1);
    });
  }

  test('복원 요청이 실패하면 같은 항목으로 다시 시도할 수 있다', () async {
    server.sessions = [owned('s1', 't1', status: 'failed')];
    server.resumable = [
      {...item('s1', 't1'), 'last_status': 'failed'},
    ];
    server.onWrite = (m, p, b) => (status: 500, body: {'error': '실행 실패'});
    await start();
    final r = c.resumable.single;
    expect(await c.resumeSession(r), isNotNull);
    expect(c.isResuming('s1'), isFalse);
    server.onWrite = (m, p, b) => (status: 201, body: owned('n1', 'n1'));
    expect(await c.resumeSession(r), isNull);
    expect(server.writes, hasLength(2));
    expect(c.focusKey, 'n1');
  });

  test('프로젝트가 비어 있어도 이전 프로젝트를 자동 복원하지 않는다', () async {
    server.sessions = [owned('s1', 't1', status: 'working')];
    await start();
    c.openProject('p1');
    c.openProject('p2');
    expect(c.projectHome, 'p2');
    expect(store.last, isNull);
  });

  test('비정상 종료된 탭이 있으면 기록에서 이어서 실제로 실행', () async {
    server.sessions = [owned('s1', 't1', status: 'failed'), owned('s2', 't2', status: 'working')];
    server.resumable = [
      {...item('s1', 't1'), 'last_status': 'failed'},
    ];
    server.onWrite = (m, p, b) => (status: 201, body: owned('n1', 'n1'));
    await start();
    c.openSession(c.board.byKey('t2')!);
    expect(c.split!.allKeys, contains('t1'));
    final err = await c.resumeSession(c.resumable.single);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect([err, server.writes.length, c.focused?.status], [null, 1, Status.starting]);
  });
  test('전체 세션으로 돌아간 뒤 마지막 프로젝트 비움', () async {
    server.sessions = [owned('s1', 't1', status: 'working')];
    await start();
    c.openProject('p1');
    expect(store.last, 'p1');
    c.setFilter(const AllFilter());
    expect([c.focusKey, store.last], [null, null]);
  });
  test('새로 연결했을 때 이미 권한 대기 중인 터미널에서 메뉴 키를 글로 세지 않음', () async {
    server.sessions = [owned('s1', 't1', status: 'needs_permission')];
    await start();
    expect(c.board.byKey('t1')!.status, Status.needsPermission);
    c.pty.input('t1', '1');
    expect([c.pty.asking('t1'), c.pty.lineDirty('t1')], [true, false]);
  });
  test('복원할 탭이 보이기 전에 전체 목록으로 돌아가면 자동 복원하지 않음', () async {
    server.sessions = [owned('s1', 't1', status: 'working')];
    await start();
    c.openProject('p1');
    c.setFilter(const AllFilter());
    c.dispose();
    store.data = {
      'p1': twoPanes(left: ['t1'], right: ['s3']),
    };
    c = BoardController(
      loadRuntime: () => RuntimeOk(RuntimeInfo(port: server.port, token: token, pid: 1)),
    )..splitStore = store;
    server.sessions = [];
    server.resumable = [item('s1', 't1')];
    server.onWrite = (m, p, b) => (status: 201, body: owned('n1', 'n1'));
    await start();
    expect(server.writes.map((e) => e.path), isEmpty);
  });
  test('붙여넣기 실패 응답이 오면 Enter를 보내지 않고 댓글 보존', () async {
    final sent = <String>[];
    final h = PtyHub();
    h.connected((msg) {
      sent.add(msg['data'] as String);
      h.handleReviewResult(ReviewInputResult('tag', msg['input_id'] as int, true));
      return true;
    });
    final r = ReviewState()
      ..add('root', ReviewComment(path: 'a', start: 1, end: 1, side: Side.added, text: '댓글', quoted: '줄'));
    final ok = await sendReview(
      r,
      h,
      'tag',
      'root',
      '댓글',
      wait: (_) async {
        h.handleInputFailed('tag');
      },
    );
    expect([h.inputLost('tag'), ok, sent.contains('\r'), r.count('root')], [true, false, false, 1]);
  });
  for (final reject in [1, 2, 0]) {
    test('리뷰 전송은 두 입력이 모두 확인돼야 댓글을 지운다 (거절 순번 $reject)', () async {
      server.sessions = [owned('s1', 't1', status: 'working')];
      await start();
      final s = c.board.byKey('t1')!;
      final sent = <Map>[];
      server.sockets.single.listen((raw) {
        final msg = jsonDecode(raw as String) as Map;
        if (msg['type'] != 'pty.review_input') return;
        sent.add(msg);
        server.push({
          'type': 'pty.review_result',
          'session_id': 't1',
          'input_id': msg['input_id'],
          'accepted': sent.length != reject,
        });
      });
      c.review.add(s.workspace, ReviewComment(path: 'a', start: 1, end: 1, side: Side.added, text: '댓글', quoted: '줄'));
      final ok = await c.sendReview(s, s.workspace, '댓글');
      expect(sent, hasLength(reject == 1 ? 1 : 2));
      expect(sent.every((m) => m['session_id'] == 't1' && m['conversation_id'] == 's1'), isTrue);
      expect(ok, reject == 0);
      expect(c.review.count(s.workspace), ok ? 0 : 1);
    });
  }
  test('대기 중 수신한 세션 메뉴가 재연결 후 사라졌다면 리뷰 제출 가능', () async {
    server.sessions = [owned('s1', 't1', status: 'working')];
    await start();
    server.push({'type': 'session.upserted', 'session': owned('s1', 't1', status: 'needs_permission')});
    await until(() => c.pty.asking('t1'));
    c.retry();
    await until(() => c.status == ConnectionStatus.open && c.connectionEpoch == 2);
    expect([c.board.byKey('t1')!.status, c.pty.asking('t1')], [Status.working, false]);
  });

  test('실패한 탭의 이어서 한 번으로 두 복원 경로를 호출하지 않음', () async {
    server.sessions = [owned('s1', 't1', status: 'failed')];
    server.resumable = [
      {...item('s1', 't1'), 'last_status': 'failed'},
    ];
    server.onWrite = (m, p, b) => (
      status: 201,
      body: owned(p.startsWith('/api/history/') ? 'nh' : 'nr', p.startsWith('/api/history/') ? 'nh' : 'nr'),
    );
    await start();
    final s = c.board.byKey('t1')!;
    c.openSession(s);
    server.holdWrites = Completer<void>();
    final pending = c.resumeEnded(s);
    await until(() => server.writes.isNotEmpty);
    server.push({'type': 'session.removed', 'session_id': 's1'});
    await until(() => c.board.byKey('t1') == null);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    server.holdWrites!.complete();
    await pending;
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(server.writes.map((w) => w.path), ['/api/history/s1/resume']);
  });
  test('전체 세션으로 나간 뒤 저장한 실제 배치로 재시작해도 자동 실행하지 않음', () async {
    server.sessions = [owned('s1', 't1', status: 'working'), owned('s2', 't2', status: 'working')];
    await start();
    c.openSession(c.board.byKey('t2')!);
    c.openSession(c.board.byKey('t1')!);
    c.setFilter(const AllFilter());
    c.dispose();
    c = BoardController(
      loadRuntime: () => RuntimeOk(RuntimeInfo(port: server.port, token: token, pid: 1)),
    )..splitStore = store;
    expect(store.data.containsKey('p1'), isTrue);
    server.sessions = [];
    server.resumable = [item('s1', 't1'), item('s2', 't2')];
    server.onWrite = (m, p, b) => (status: 201, body: owned('n1', 'n1'));
    await start();
    expect(server.writes.map((e) => e.path), isEmpty);
  });
}
