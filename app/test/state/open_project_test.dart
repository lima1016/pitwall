// 프로젝트 줄 누르기 = 그 프로젝트 터미널 (DESIGN.md 13장).

import 'package:pitwall_app/state/split_layout.dart' show DropEdge;
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/board_state.dart';

Session s(String id, {String? project = 'p1', Status status = Status.working, String? team}) => Session(
  id: id,
  projectId: project,
  workspace: r'C:\git\app',
  branch: null,
  origin: OwnedOrigin(id),
  status: status,
  currentActivity: null,
  lastPrompt: null,
  pending: null,
  startedAt: null,
  updatedAt: null,
  team: team,
);

const projects = [
  ProjectSummary(id: 'p1', name: 'app', path: r'C:\git\app', sessionCount: 0, waitingCount: 0),
  ProjectSummary(id: 'p2', name: 'web', path: r'C:\git\web', sessionCount: 0, waitingCount: 0),
];

BoardController controller(List<Session> sessions) {
  final c = BoardController(loadRuntime: () => const RuntimeMissing());
  addTearDown(c.dispose);
  c.board.replace(projects, sessions);
  return c;
}

void main() {
  test('대기 세션을 크게 보기로 연다. 대시보드면 보드로, 거르기는 전체로', () {
    final c = controller([s('a'), s('b', status: Status.needsInput), s('w', project: 'p2')]);
    c.setFilter(const UnclassifiedFilter());
    c.setView(AppView.dashboard);
    c.openProject('p1');
    expect(c.focused?.key, 'b');
    expect(c.view, AppView.board);
    expect(c.filter, const AllFilter());
    expect(c.projectHome, isNull);
  });

  test('살아 있는 세션이 없으면 프로젝트 빈 화면: 크게 보기 없음, 거르기는 그 프로젝트', () {
    final c = controller([s('a'), s('done', project: 'p2', status: Status.ended)]);
    c.openSession(c.board.byKey('a')!);
    c.openProject('p2');
    expect(c.projectHome, 'p2');
    expect(c.focused, isNull);
    expect(c.split, isNull);
    expect(c.filter, const ProjectFilter('p2'));
  });

  test('빈 화면에서 세션을 열면 빈 화면이 끝나고 거르기는 전체로 ([← 전체 보기]가 전체로 간다)', () {
    final c = controller([s('a')]);
    c.openProject('p2');
    c.openSession(c.board.byKey('a')!);
    expect(c.projectHome, isNull);
    expect(c.focused?.key, 'a');
    c.closeSession();
    expect(c.filter, const AllFilter());
    expect(c.projectHome, isNull);
  });

  test('범위 고르기·크게 보기 닫기는 빈 화면을 끝낸다', () {
    final c = controller(const []);
    c.openProject('p1');
    c.setFilter(const AllFilter());
    expect(c.projectHome, isNull);
    c.openProject('p1');
    c.closeSession();
    expect(c.projectHome, isNull);
  });

  test('분할 중: 다른 프로젝트는 그 프로젝트 배치로. 같은 프로젝트로 돌아오면 나눈 그대로, 보던 칸이 활성', () {
    final c = controller([
      s('a'),
      s('b', status: Status.needsInput),
      s('w', project: 'p2', status: Status.needsPermission),
    ]);
    c.openSession(c.board.byKey('a')!);
    final layout = c.split!;
    final first = layout.activeId;
    c.dropTab(first, c.board.byKey('b')!, DropEdge.right);
    final second = layout.activeId;
    c.openSession(c.board.byKey('a')!);
    expect(c.split!.activeId, first);

    c.openProject('p2');
    expect(c.split!.visibleKeys, ['w'], reason: '분할은 프로젝트마다 (2026-12-02): a 칸이 섞이지 않는다');
    expect(c.focused?.key, 'w');

    c.openProject('p1');
    expect(c.split, same(layout));
    expect(c.split!.visibleKeys, ['a', 'b']);
    expect(c.split!.activeId, first, reason: '대기 세션(b)이 있어도 보던 칸(a)으로 돌아온다 (orca)');
    expect(second, isNot(first));
  });

  test('분할 중 살아 있는 세션이 없는 프로젝트를 누르면 빈 화면', () {
    final c = controller([s('a'), s('b')]);
    c.openSession(c.board.byKey('a')!);
    c.dropTab(c.split!.activeId, c.board.byKey('b')!, DropEdge.right);
    c.openProject('p2');
    expect(c.split, isNull);
    expect(c.projectHome, 'p2');
    c.openSession(c.board.byKey('b')!);
    expect(c.split!.paneIds.length, 2, reason: '배치는 프로젝트마다 남는다 (2026-12-03)');
  });

  test('프로젝트로 돌아오면 최근 갱신된 탭이 아니라 보던 탭을 연다 (orca)', () {
    final c = controller([s('a'), s('b'), s('w', project: 'p2')]);
    c.openSession(c.board.byKey('a')!);
    c.openSession(c.board.byKey('b')!);
    c.openProject('p2');
    c.board.apply(SessionUpserted(s('a', status: Status.needsPermission)));
    c.openProject('p1');
    expect(c.focused?.key, 'b');
  });

  test('보던 탭이 끝났으면 지금 규칙(대기 > 최근 활동)으로 고른다', () {
    final c = controller([s('a'), s('b'), s('w', project: 'p2')]);
    c.openSession(c.board.byKey('b')!);
    c.openProject('p2');
    c.board.apply(SessionUpserted(s('b', status: Status.ended)));
    c.board.apply(SessionUpserted(s('a', status: Status.needsInput)));
    c.openProject('p1');
    expect(c.focused?.key, 'a');
  });
}
