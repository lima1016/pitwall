// 크게 보기 분할 배치와 컨트롤러: 프로젝트마다 배치, 탭이 들어오고 나가는 규칙, 저장.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/split_layout.dart';

Session s(String id, {String? project = 'p1', String? tag}) => Session(
  id: id,
  projectId: project,
  workspace: r'C:\git\app',
  branch: null,
  origin: OwnedOrigin(tag ?? id),
  status: Status.working,
  currentActivity: null,
  lastPrompt: null,
  pending: null,
  startedAt: null,
  updatedAt: null,
);

const projects = [
  ProjectSummary(id: 'p1', name: 'app', path: r'C:\git\app', sessionCount: 0, waitingCount: 0),
  ProjectSummary(id: 'p2', name: 'web', path: r'C:\git\web', sessionCount: 0, waitingCount: 0),
];

class MemStore implements SplitLayoutsStore {
  Map<String, Object?> data = {};
  int saves = 0;
  int loads = 0;
  @override
  Map<String, Object?> loadSplitLayouts() {
    loads++;
    return {...data};
  }
  @override
  Future<void> saveSplitLayouts(Map<String, Object?> byProject) async {
    saves++;
    data = {...byProject};
  }

  @override
  String? loadLastFocusProject() => null;
  @override
  Future<void> saveLastFocusProject(String? key) async {}
}

BoardController controller(List<Session> sessions, {SplitLayoutsStore? store}) {
  final c = BoardController(loadRuntime: () => const RuntimeMissing())
    ..splitStore = store
    ..splitSaveDelay = Duration.zero;
  addTearDown(c.dispose);
  c.board.replace(projects, sessions);
  return c;
}

Session at(BoardController c, String key) => c.board.byKey(key)!;

void main() {
  test('세션을 열면 그 프로젝트 세션 모두가 한 칸 탭, 연 세션이 활성', () {
    final c = controller([s('a'), s('b'), s('x', project: 'p2'), s('c')]);
    c.openSession(at(c, 'b'));
    final l = c.split!;
    expect(l.paneIds, hasLength(1));
    expect(l.tabsOf(l.activeId), ['a', 'b', 'c']);
    expect(l.activeKey, 'b');
    expect(c.focusKey, 'b');
  });

  test('프로젝트에 새로 생긴 세션은 활성 칸 끝에 붙고 지금 세션은 그대로', () {
    final c = controller([s('a'), s('b')]);
    c.openSession(at(c, 'a'));
    c.dropTab(c.split!.activeId, at(c, 'b'), DropEdge.right);
    c.openSession(at(c, 'a'));
    c.debugApplyLive(SessionUpserted(s('n')));
    final l = c.split!;
    expect(l.tabsOf(l.activeId), ['a', 'n']);
    expect(c.focusKey, 'a');
  });

  test('막 만든 세션도 탭이 둘이면 오른쪽으로 나눠진다', () {
    final c = controller([s('a')]);
    c.openSession(at(c, 'a'));
    c.debugApplyLive(SessionUpserted(s('n', tag: 'tn')));
    c.dropTab(c.split!.activeId, at(c, 'tn'), DropEdge.right);
    expect(c.split!.paneIds, hasLength(2));
    expect(c.focusKey, 'tn');
  });

  test('칸 [+]: 다른 칸을 활성으로 바꿔도 만든 세션은 그 칸에 들어간다', () {
    final c = controller([s('a'), s('b')]);
    c.openSession(at(c, 'a'));
    final left = c.split!.activeId;
    c.dropTab(left, at(c, 'b'), DropEdge.right);
    final right = c.split!.activeId;
    c.activatePane(left);
    // 응답보다 /ws upsert가 먼저 와서 활성 칸(왼쪽)에 붙었다가, 응답에서 [+] 칸으로 옮겨진다.
    c.debugApplyLive(SessionUpserted(s('n')));
    c.openInPane(right, at(c, 'n'));
    expect(c.split!.paneOf('n'), right);
    expect(c.split!.activeId, right);
    expect(c.focusKey, 'n');
  });

  test('보드에서 사라진 세션의 탭은 (id 교체 틈 뒤에) 빠지고 빈 칸은 닫힌다', () async {
    final c = controller([s('a'), s('b')])..ownedSwapGraceOverride = const Duration(milliseconds: 10);
    c.openSession(at(c, 'a'));
    c.dropTab(c.split!.activeId, at(c, 'b'), DropEdge.right);
    expect(c.focusKey, 'b');
    c.debugApplyLive(const SessionRemoved('b'));
    expect(c.split!.paneIds, hasLength(2));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(c.split!.paneIds, hasLength(1));
    expect(c.focusKey, 'a');
  });

  test('마지막 세션이 사라지면 (id 교체 틈 뒤에) 크게 보기를 닫는다', () async {
    final c = controller([s('a')])..ownedSwapGraceOverride = const Duration(milliseconds: 10);
    c.openSession(at(c, 'a'));
    c.debugApplyLive(const SessionRemoved('a'));
    expect(c.focusKey, 'a');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(c.split, isNull);
    expect(c.focusKey, isNull);
  });

  test('owned id 교체 틈(removed → upserted)에는 탭과 칸이 그대로', () {
    final c = controller([s('a'), s('o1', tag: 't')]);
    c.openSession(at(c, 'a'));
    c.dropTab(c.split!.activeId, at(c, 't'), DropEdge.right);
    c.debugApplyLive(const SessionRemoved('o1'));
    expect(c.split!.paneIds, hasLength(2));
    expect(c.split!.paneOf('t'), isNotNull);
    c.debugApplyLive(SessionUpserted(s('o2', tag: 't')));
    expect(c.split!.paneIds, hasLength(2));
    expect(c.focusKey, 't');
  });

  test('owned가 교체 틈이 지나도 안 돌아오면 그 탭을 뺀다', () async {
    final c = controller([s('a'), s('o1', tag: 't')])..ownedSwapGraceOverride = const Duration(milliseconds: 10);
    c.openSession(at(c, 'a'));
    c.dropTab(c.split!.activeId, at(c, 't'), DropEdge.right);
    c.debugApplyLive(const SessionRemoved('o1'));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(c.split!.paneIds, hasLength(1));
    expect(c.focusKey, 'a');
  });

  test('닫은 탭은 갱신으로 다시 붙지 않고, openSession으로 활성 칸에 돌아온다', () {
    final c = controller([s('a'), s('b')]);
    c.openSession(at(c, 'a'));
    c.hideTab('b');
    expect(c.split!.paneOf('b'), isNull);
    c.debugApplyLive(SessionUpserted(s('b')));
    expect(c.split!.paneOf('b'), isNull);
    c.openSession(at(c, 'b'));
    expect(c.split!.paneOf('b'), c.split!.activeId);
    expect(c.focusKey, 'b');
  });

  test('보드로 나갔다 와도 배치가 남는다', () {
    final c = controller([s('a'), s('b')]);
    c.openSession(at(c, 'a'));
    c.dropTab(c.split!.activeId, at(c, 'b'), DropEdge.right);
    c.closeSession();
    expect(c.split, isNull);
    c.openSession(at(c, 'a'));
    expect(c.split!.paneIds, hasLength(2));
    expect(c.focusKey, 'a');
  });

  test('프로젝트를 오가도 각 프로젝트 배치가 남는다', () {
    final c = controller([s('a'), s('b'), s('x', project: 'p2')]);
    c.openSession(at(c, 'a'));
    c.dropTab(c.split!.activeId, at(c, 'b'), DropEdge.right);
    c.openSession(at(c, 'x'));
    expect(c.split!.paneIds, hasLength(1));
    expect(c.split!.projectId, 'p2');
    c.openSession(at(c, 'b'));
    expect(c.split!.paneIds, hasLength(2));
  });

  test('배치는 저장되고 다음에 열 때 복원된다. 없는 세션은 빠진다', () async {
    final store = MemStore();
    final c1 = controller([s('a'), s('b'), s('c')], store: store);
    c1.openSession(at(c1, 'a'));
    c1.dropTab(c1.split!.activeId, at(c1, 'b'), DropEdge.right);
    c1.dropTab(c1.split!.activeId, at(c1, 'c'), DropEdge.bottom);
    await Future<void>.delayed(Duration.zero);
    expect(store.data.keys, ['p1']);

    final c2 = controller([s('a'), s('b')], store: store);
    c2.openSession(at(c2, 'a'));
    final l = c2.split!;
    expect(l.paneIds.map(l.tabsOf).toList(), [
      ['a'],
      ['b'],
    ]);
    expect(c2.focusKey, 'a');
  });

  test('저장은 짧은 시간에 여러 번 바뀌어도 한 번', () async {
    final store = MemStore();
    final c = controller([s('a'), s('b')], store: store)..splitSaveDelay = const Duration(milliseconds: 20);
    c.openSession(at(c, 'a'));
    c.dropTab(c.split!.activeId, at(c, 'b'), DropEdge.right);
    c.activatePane(c.split!.paneIds.first);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(store.saves, 1);
  });

  test('저장할 때마다 파일을 다시 읽지 않는다 (처음 한 번만)', () async {
    final store = MemStore()..data = {'p2': 'keep'};
    final c = controller([s('a'), s('b'), s('x', project: 'p2')], store: store);
    c.openSession(at(c, 'a'));
    c.dropTab(c.split!.activeId, at(c, 'b'), DropEdge.right);
    await Future<void>.delayed(Duration.zero);
    c.activatePane(c.split!.paneIds.first);
    await Future<void>.delayed(Duration.zero);
    c.openSession(at(c, 'x'));
    await Future<void>.delayed(Duration.zero);
    expect(store.loads, 1);
    expect(store.saves, greaterThanOrEqualTo(2));
    expect(store.data.keys, containsAll(['p1', 'p2']));
  });

  test('dispose 뒤에는 배치가 바뀌어도 저장하지 않는다', () async {
    final store = MemStore();
    final c = BoardController(loadRuntime: () => const RuntimeMissing())
      ..splitStore = store
      ..splitSaveDelay = Duration.zero;
    c.board.replace(projects, [s('a'), s('b')]);
    c.openSession(at(c, 'a'));
    c.dropTab(c.split!.activeId, at(c, 'b'), DropEdge.right);
    final layout = c.split!;
    await Future<void>.delayed(Duration.zero);
    c.dispose();
    final saves = store.saves;
    layout.activate(layout.paneIds.first);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(store.saves, saves);
  });

  test('세션의 프로젝트가 바뀌면 예전 배치에서 빠지고, 지금 세션이면 새 프로젝트 배치로 따라간다', () {
    final c = controller([s('a'), s('b')]);
    c.openSession(at(c, 'a'));
    c.debugApplyLive(SessionUpserted(s('a', project: null)));
    expect(c.split!.projectId, isNull);
    expect(c.split!.activeKey, 'a');
    c.openSession(at(c, 'b'));
    expect(c.split!.paneOf('a'), isNull, reason: 'p1 배치에 남지 않는다');
  });

  test('owned 탭을 닫은 뒤 id 교체(removed → upserted)가 와도 다시 붙지 않는다', () {
    final c = controller([s('a'), s('o1', tag: 't')]);
    c.openSession(at(c, 'a'));
    c.hideTab('t');
    c.debugApplyLive(const SessionRemoved('o1'));
    c.debugApplyLive(SessionUpserted(s('o2', tag: 't')));
    expect(c.split!.paneOf('t'), isNull);
  });

  test('여러 탭이 한꺼번에 사라져도 남은 탭이 있으면 그 탭으로 (보드로 나가지 않는다)', () async {
    final c = controller([s('a'), s('b'), s('c')])..ownedSwapGraceOverride = const Duration(milliseconds: 10);
    c.openSession(at(c, 'c'));
    c.openSession(at(c, 'b'));
    c.openSession(at(c, 'a'));
    c.board.replace(projects, [s('c')]);
    c.debugSet();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(c.focusKey, 'c');
    expect(c.split!.tabsOf(c.split!.activeId), ['c']);
  });

  test('연결이 없으면 중지는 실패로 알리고 false', () async {
    final c = controller([s('o1', tag: 't')]);
    expect(await c.stopSession(at(c, 't')), isFalse);
    expect(c.actionError, isNotNull);
  });

  test('dismissSession은 분할이면 그 탭만 빼고 남은 칸으로', () async {
    final c = controller([s('a'), s('b')]);
    c.openSession(at(c, 'a'));
    c.dropTab(c.split!.activeId, at(c, 'b'), DropEdge.right);
    c.leaveTab('b');
    expect(c.split!.paneIds, hasLength(1));
    expect(c.focusKey, 'a');
  });

  group('session.restarted (새 버전 적용으로 다시 뜸)', () {
    test('이벤트 파싱: 필드가 빠지면 무시', () {
      final e = BoardEvent.parse('{"type":"session.restarted","old_tag":"a","new_tag":"b"}');
      expect(e, isA<SessionRestarted>());
      expect((e! as SessionRestarted).oldTag, 'a');
      expect((e as SessionRestarted).newTag, 'b');
      expect(BoardEvent.parse('{"type":"session.restarted","old_tag":"a"}'), isNull);
      expect(BoardEvent.parse('{"type":"session.restarted","new_tag":"b"}'), isNull);
    });

    test('session.restarted moves the split tab and focus to the new tag', () {
      final c = controller([s('a'), s('o1', tag: 't1')]);
      c.openSession(at(c, 'a'));
      c.dropTab(c.split!.activeId, at(c, 't1'), DropEdge.right);
      expect(c.focusKey, 't1');
      final tabs = c.split!.allKeys.length;
      c.debugApplyLive(SessionUpserted(s('n1', tag: 't2')));
      c.debugApplyLive(const SessionRestarted('t1', 't2'));
      c.debugApplyLive(const SessionRemoved('o1'));
      final l = c.split!;
      expect(l.paneOf('t1'), isNull);
      expect(l.paneOf('t2'), isNotNull);
      expect(l.paneIds, hasLength(2));
      expect(l.allKeys.length, tabs);
      expect(c.focusKey, 't2');
    });

    test('session.restarted after the old removal still moves the tab', () {
      final c = controller([s('a'), s('o1', tag: 't1')]);
      c.openSession(at(c, 'a'));
      c.dropTab(c.split!.activeId, at(c, 't1'), DropEdge.right);
      c.debugApplyLive(const SessionRemoved('o1'));
      c.debugApplyLive(SessionUpserted(s('n1', tag: 't2')));
      c.debugApplyLive(const SessionRestarted('t1', 't2'));
      final l = c.split!;
      expect(l.paneOf('t1'), isNull);
      expect(l.paneOf('t2'), isNotNull);
      expect(l.paneIds, hasLength(2));
      expect(c.focusKey, 't2');
    });

    test('restarted 뒤 다른 upsert가 와도 옛 tag 탭은 다시 붙지 않는다', () {
      final c = controller([s('a'), s('o1', tag: 't1')]);
      c.openSession(at(c, 'a'));
      c.dropTab(c.split!.activeId, at(c, 't1'), DropEdge.right);
      c.debugApplyLive(SessionUpserted(s('n1', tag: 't2')));
      final tabs = c.split!.allKeys.length - 1; // 옛·새 탭이 하나로 합쳐진다
      c.debugApplyLive(const SessionRestarted('t1', 't2'));
      void check() {
        expect(c.split!.paneOf('t1'), isNull);
        expect(c.split!.paneOf('t2'), isNotNull);
        expect(c.split!.allKeys.length, tabs);
      }

      check();
      c.debugApplyLive(SessionUpserted(s('n1', tag: 't2')));
      check();
      c.debugApplyLive(SessionUpserted(s('x', tag: 'tx')));
      expect(c.split!.paneOf('t1'), isNull);
      c.debugApplyLive(const SessionRemoved('o1'));
      expect(c.split!.paneOf('t1'), isNull);
      expect(c.split!.paneOf('t2'), isNotNull);
      expect(c.focusKey, 't2');
    });

    test('diff 리뷰는 새 세션이 아직 보드에 없어도 새 tag로 옮겨 간다', () {
      final c = controller([s('a'), s('o1', tag: 't1')]);
      c.openSession(at(c, 'a'));
      c.dropTab(c.split!.activeId, at(c, 't1'), DropEdge.right);
      c.openReview(at(c, 't1'), 'C:/fake/repo', 'src/a.rs');
      c.debugApplyLive(const SessionRestarted('t1', 't2'));
      expect(c.reviewOf('t1'), isNull);
      expect(c.reviewOf('t2')?.path, 'src/a.rs');
    });

    test('closed tab stays closed after restart', () {
      final c = controller([s('a'), s('o1', tag: 't1')]);
      c.openSession(at(c, 'a'));
      c.hideTab('t1');
      c.debugApplyLive(SessionUpserted(s('n1', tag: 't2')));
      c.debugApplyLive(const SessionRestarted('t1', 't2'));
      c.debugApplyLive(const SessionRemoved('o1'));
      expect(c.split!.paneOf('t2'), isNull);
      expect(c.split!.paneOf('t1'), isNull);
      expect(c.focusKey, 'a');
    });
  });
}
