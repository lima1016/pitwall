// 잠든 탭 (DESIGN.md M6.3): 서버가 다시 켜져도 분할 배치를 남기고, 끊긴 탭은 칸에 보일 때만 이어서 띄운다.
// 앱은 마지막 크게 보기 프로젝트로 시작한다. 가짜 HttpServer로 확인한다.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/split_layout.dart';

import 'project_actions_test.dart' show FakeServer, owned, token, until;

Map<String, Object?> item(String id, String tag, {String project = 'p1'}) => {
  'session_id': id,
  'tag': tag,
  'project_id': project,
  'workspace': r'C:\git\app',
  'location': 'main_folder',
  'branch': 'main',
  'started_at': '2026-12-01T01:00:00Z',
  'last_at': '2026-12-01T03:00:00Z',
  'last_status': 'working',
};

/// 왼쪽 칸 [t1, t2](t1 활성), 오른쪽 칸 [t3]. 왼쪽 칸이 활성.
Map<String, Object?> twoPanes({List<String> left = const ['t1', 't2'], List<String> right = const ['t3']}) => {
  'tree': {
    'axis': 'h',
    'ratio': 0.5,
    'first': {'pane': 0},
    'second': {'pane': 1},
  },
  'panes': [
    {'tabs': left, 'active': left.first},
    {'tabs': right, 'active': right.first},
  ],
  'active_pane': 0,
};

class Store implements SplitLayoutsStore {
  Map<String, Object?> data = {};
  String? last;
  int lastSaves = 0;
  @override
  Map<String, Object?> loadSplitLayouts() => {...data};
  @override
  Future<void> saveSplitLayouts(Map<String, Object?> byProject) async => data = {...byProject};
  @override
  String? loadLastFocusProject() => last;
  @override
  Future<void> saveLastFocusProject(String? key) async {
    lastSaves++;
    last = key;
  }
}

void main() {
  late Directory dir;
  late FakeServer server;
  late Store store;
  BoardController? controller;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('pitwall_sleeping_');
    server = FakeServer();
    server.resumable = [item('s1', 't1'), item('s2', 't2'), item('s3', 't3')];
    server.onWrite = (m, p, b) => switch (p) {
      '/api/sessions/resumable/s1/resume' => (status: 201, body: owned('s1', 'n1')),
      '/api/sessions/resumable/s2/resume' => (status: 201, body: owned('s2', 'n2')),
      '/api/sessions/resumable/s3/resume' => (status: 201, body: owned('s3', 'n3')),
      _ => (status: 204, body: null),
    };
    store = Store()
      ..data = {'p1': twoPanes()}
      ..last = 'p1';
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
    )
      ..splitStore = store
      ..splitSaveDelay = Duration.zero
      ..start();
    await until(() => c.status == ConnectionStatus.open && c.board.projects.isNotEmpty, what: 'connect');
    await until(() => server.gets.contains('/api/sessions/resumable'), what: 'resumable fetch');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return c;
  }

  List<String> resumes() => [
    for (final w in server.writes)
      if (w.path.endsWith('/resume')) w.path,
  ];

  test('마지막 프로젝트로 열고, 보이는 칸(각 칸 활성 탭)만 그 자리에서 깨운다', () async {
    final c = await connected();
    await until(() => c.split?.allKeys.contains('n3') ?? false, what: 'wake');
    expect(resumes()..sort(), ['/api/sessions/resumable/s1/resume', '/api/sessions/resumable/s3/resume']);
    final l = c.split!;
    expect(l.paneIds, hasLength(2));
    expect(l.tabsOf(l.paneIds.first), ['n1', 't2']);
    expect(l.tabsOf(l.paneIds.last), ['n3']);
    expect(c.focusKey, 'n1');
    expect(c.isSleeping('t2'), isTrue);
    expect(c.tabSession('t2')?.name, isNotEmpty);
  });

  test('잠든 탭을 열면 그때 깨운다', () async {
    final c = await connected();
    await until(() => c.split?.allKeys.contains('n3') ?? false, what: 'wake');
    c.openSession(c.tabSession('t2')!);
    await until(() => c.split!.allKeys.contains('n2'), what: 'wake t2');
    expect(c.split!.tabsOf(c.split!.paneIds.first), ['n1', 'n2']);
    expect(c.focusKey, 'n2');
  });

  test('깨우기 실패: 탭은 남고 한 줄 오류, [다시 시도]로 또 보낸다', () async {
    server.onWrite = (m, p, b) => (status: 404, body: {'error': 'not found'});
    store.data = {'p1': twoPanes(left: ['t1'], right: ['t3'])};
    final c = await connected();
    await until(() => c.wakeError('t1') != null, what: 'error');
    expect(c.split!.allKeys, containsAll(['t1', 't3']));
    expect(c.focusKey, 't1');
    final before = resumes().length;
    server.onWrite = (m, p, b) => (status: 201, body: owned('s1', 'n1'));
    c.retryWake('t1');
    await until(() => c.split!.allKeys.contains('n1'), what: 'retry');
    expect(resumes().length, greaterThan(before));
    expect(c.wakeError('t1'), isNull);
  });

  test('이어서 하기 목록에 없는 탭은 배치에서 빠진다', () async {
    store.data = {'p1': twoPanes(left: ['t1', 'gone'], right: ['t3'])};
    final c = await connected();
    await until(() => c.split?.allKeys.contains('n3') ?? false, what: 'wake');
    expect(c.split!.allKeys, isNot(contains('gone')));
  });

  test('목록을 못 받으면 지금처럼 끊긴 탭을 지우고 보드에 남는다', () async {
    server.resumableStatus = 500;
    final c = await connected();
    expect(c.focusKey, isNull);
    expect(resumes(), isEmpty);
  });

  test('잠든 탭 닫기는 서버에 아무것도 보내지 않는다', () async {
    final c = await connected();
    await until(() => c.split?.allKeys.contains('n3') ?? false, what: 'wake');
    final writes = server.writes.length;
    c.hideTab('t2');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(c.split!.allKeys, isNot(contains('t2')));
    expect(server.writes.length, writes);
  });

  test('크게 보기 프로젝트를 기억하고, 보드로 나가면 지운다', () async {
    store
      ..data = {}
      ..last = null;
    server.sessions = [owned('a', 'ta', status: 'working')];
    final c = await connected();
    c.openSession(c.board.byKey('ta')!);
    expect(store.last, 'p1');
    final saves = store.lastSaves;
    c.openSession(c.board.byKey('ta')!);
    expect(store.lastSaves, saves, reason: '같은 프로젝트면 다시 쓰지 않는다');
    c.closeSession();
    expect(store.last, isNull);
  });
}
