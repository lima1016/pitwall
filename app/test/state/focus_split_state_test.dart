// 크게 보기·분할 배치가 화면 이동 상태(view·focusKey)와 한 곳(BoardController)에 있는지 (DESIGN.md 8.1 "분할 화면" 구현 세부, 13장).

import 'package:flutter/painting.dart' show Axis;
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/board_state.dart';
import 'package:pitwall_app/state/split_layout.dart' show DropEdge;

Session s(String id, {String? project = 'p1'}) => Session(
  id: id,
  projectId: project,
  workspace: r'C:\git\app',
  branch: null,
  origin: const ObservedOrigin(),
  status: Status.working,
  currentActivity: null,
  lastPrompt: null,
  pending: null,
  stale: false,
  startedAt: null,
  updatedAt: null,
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

/// a를 열고 오른쪽으로 나눠 새 칸에 b를 넣는다. 칸 id를 돌려준다.
(int, int) splitAB(BoardController c) {
  final a = c.board.byKey('a')!, b = c.board.byKey('b')!;
  c.openSession(a);
  final layout = c.split!;
  final first = layout.activeId;
  final second = layout.split(Axis.horizontal)!;
  c.openInPane(second, b);
  return (first, second);
}

void main() {
  test('크게 보기를 열면 한 칸 배치가 생기고, 닫으면 버린다', () {
    final c = controller([s('a')]);
    expect(c.split, isNull);
    c.openSession(c.board.byKey('a')!);
    expect(c.split!.paneIds.length, 1);
    expect(c.split!.keyOf(c.split!.activeId), 'a');
    c.closeSession();
    expect(c.split, isNull);
    expect(c.focusKey, isNull);
  });

  test('대시보드로 가도 분할은 남고, 돌아오면(view=board) 그대로', () {
    final c = controller([s('a'), s('b')]);
    final (_, second) = splitAB(c);
    final layout = c.split;
    c.setView(AppView.dashboard);
    expect(c.split, same(layout));
    c.setView(AppView.board);
    expect(c.split, same(layout));
    expect(c.split!.activeId, second);
    expect(c.focused?.key, 'b');
  });

  test('분할 중 openSession(알림·카드·사이드바): 칸에 있으면 그 칸 활성, 없으면 활성 칸을 바꾼다. 분할은 유지', () {
    final c = controller([s('a'), s('b'), s('c')]);
    final (first, second) = splitAB(c);
    c.setView(AppView.dashboard);

    c.openSession(c.board.byKey('a')!);
    expect(c.view, AppView.board);
    expect(c.split!.activeId, first);
    expect(c.focused?.key, 'a');

    c.openSession(c.board.byKey('c')!);
    expect(c.split!.paneIds.map(c.split!.keyOf), ['c', 'b'], reason: '활성 칸(a)이 c로 바뀐다');
    expect(c.split!.paneIds, [first, second], reason: '칸 수는 늘지 않는다');
    expect(c.focused?.key, 'c');
  });

  test('사이드바 범위 고르기는 크게 보기와 함께 분할을 버린다', () {
    final c = controller([s('a'), s('b')]);
    splitAB(c);
    c.setFilter(const AllFilter());
    expect(c.split, isNull);
    c.openSession(c.board.byKey('a')!);
    expect(c.split!.paneIds.length, 1, reason: '다시 열면 한 칸부터');
  });

  test('closePane: 활성 칸을 닫으면 남은 칸 세션이 지금 세션, 세션 칸이 없으면 보드로', () {
    final c = controller([s('a'), s('b')]);
    final (first, second) = splitAB(c);
    c.closePane(second);
    expect(c.split!.isSplit, isFalse);
    expect(c.split!.activeId, first);
    expect(c.focused?.key, 'a');

    // 고르기 칸만 남으면 보드로 간다.
    final picker = c.split!.split(Axis.horizontal)!;
    c.closePane(first);
    expect(c.split, isNull);
    expect(c.focused, isNull);
    expect(picker, isNot(first));
  });

  test('openInPane: 그 칸에 넣고 활성으로. 칸이 없어졌으면 openSession 규칙', () {
    final c = controller([s('a'), s('b'), s('c')]);
    c.openSession(c.board.byKey('a')!);
    final picker = c.split!.split(Axis.vertical)!;
    c.openInPane(picker, c.board.byKey('c')!);
    expect(c.split!.keyOf(picker), 'c');
    expect(c.split!.activeId, picker);
    expect(c.focused?.key, 'c');

    c.openInPane(999, c.board.byKey('b')!);
    expect(c.split!.keyOf(picker), 'b', reason: '없는 칸이면 활성 칸을 바꾼다');
  });

  test('dropTab: 가장자리에 놓으면 나눠 새 칸에 그 세션, 지금 세션이 된다', () {
    final c = controller([s('a'), s('b')]);
    c.openSession(c.board.byKey('a')!);
    final first = c.split!.activeId;
    c.dropTab(first, c.board.byKey('b')!, DropEdge.right);
    expect(c.split!.paneIds, hasLength(2));
    expect(c.split!.keyOf(c.split!.activeId), 'b');
    expect(c.focusKey, 'b');
  });

  test('dropTab: 4칸이면 가장자리는 무시하고 지금 세션도 그대로', () {
    final c = controller([s('a'), s('b'), s('z')]);
    c.openSession(c.board.byKey('a')!);
    for (var i = 0; i < 3; i++) {
      c.split!.split(Axis.horizontal);
    }
    final target = c.split!.paneIds.first;
    final before = c.focusKey;
    c.dropTab(target, c.board.byKey('z')!, DropEdge.right);
    expect(c.split!.paneIds, hasLength(4));
    expect(c.focusKey, before);
  });

  test('dropTab: 크게 보기가 아니면 아무 일도 없다', () {
    final c = controller([s('a')]);
    c.dropTab(1, c.board.byKey('a')!, DropEdge.center);
    expect(c.split, isNull);
    expect(c.focusKey, isNull);
  });

  group('분할은 프로젝트마다 (2026-12-02)', () {
    test('다른 프로젝트 세션을 열면 그 프로젝트 배치(한 칸)로, 앞 프로젝트 칸이 섞이지 않는다', () {
      final c = controller([s('a'), s('b'), s('x', project: 'p2')]);
      splitAB(c);
      c.openSession(c.board.byKey('x')!);
      expect(c.split!.paneIds.map(c.split!.keyOf), ['x'], reason: '"x | b"가 되면 안 된다');
      expect(c.focused?.key, 'x');
    });

    test('원래 프로젝트로 돌아오면 나눠 둔 배치 그대로, 연 세션 칸이 활성', () {
      final c = controller([s('a'), s('b'), s('x', project: 'p2')]);
      final (first, second) = splitAB(c);
      final layout = c.split;
      c.openSession(c.board.byKey('x')!);

      c.openSession(c.board.byKey('a')!);
      expect(c.split, same(layout));
      expect(c.split!.paneIds, [first, second]);
      expect(c.split!.paneIds.map(c.split!.keyOf), ['a', 'b']);
      expect(c.split!.activeId, first);
      expect(c.focused?.key, 'a');
    });

    test('다른 프로젝트에서 나눈 배치도 따로 남는다', () {
      final c = controller([s('a'), s('b'), s('x', project: 'p2'), s('y', project: 'p2')]);
      splitAB(c);
      c.openSession(c.board.byKey('x')!);
      final picker = c.split!.split(Axis.horizontal)!;
      c.openInPane(picker, c.board.byKey('y')!);

      c.openSession(c.board.byKey('b')!);
      expect(c.split!.paneIds.map(c.split!.keyOf), ['a', 'b']);
      expect(c.focused?.key, 'b');
      c.openSession(c.board.byKey('x')!);
      expect(c.split!.paneIds.map(c.split!.keyOf), ['x', 'y']);
      expect(c.focused?.key, 'x');
    });

    test('남겨 둔 동안 목록에서 사라진 세션의 칸은 돌아올 때 닫는다', () {
      final c = controller([s('a'), s('b'), s('x', project: 'p2')]);
      splitAB(c);
      c.openSession(c.board.byKey('x')!);
      c.board.apply(const SessionRemoved('b'));

      c.openSession(c.board.byKey('a')!);
      expect(c.split!.paneIds.map(c.split!.keyOf), ['a']);
      expect(c.focused?.key, 'a');
    });

    test('미분류도 한 프로젝트처럼 따로 둔다', () {
      final c = controller([s('a'), s('b'), s('u', project: null)]);
      splitAB(c);
      c.openSession(c.board.byKey('u')!);
      expect(c.split!.paneIds.map(c.split!.keyOf), ['u']);
      c.openSession(c.board.byKey('a')!);
      expect(c.split!.paneIds.map(c.split!.keyOf), ['a', 'b']);
    });

    test('openInPane: 다른 프로젝트 배치의 같은 번호 칸에 넣지 않고 세션 프로젝트 배치로 간다', () {
      // a 칸에서 [바로 시작]을 누르고, 만들어지기 전에 b 프로젝트로 가서 나눴다 (칸 id는 배치마다 1부터).
      final c = controller([s('a'), s('x', project: 'p2'), s('y', project: 'p2')]);
      c.openSession(c.board.byKey('a')!);
      final picker = c.split!.split(Axis.horizontal)!;
      c.openSession(c.board.byKey('x')!);
      final other = c.split!.split(Axis.horizontal)!;
      c.openInPane(other, c.board.byKey('y')!);
      expect(other, picker, reason: '번호가 겹치는 상황');

      c.board.apply(SessionUpserted(s('n')));
      c.openInPane(picker, c.board.byKey('n')!);
      expect(c.split!.projectId, 'p1');
      expect(c.split!.paneIds.map(c.split!.keyOf), ['a', 'n'], reason: '나눠 둔 a 배치의 고르기 칸에');
      expect(c.focused?.key, 'n');
      c.openSession(c.board.byKey('x')!);
      expect(c.split!.paneIds.map(c.split!.keyOf), ['x', 'y'], reason: 'p2 배치는 그대로');
    });

    test('크게 보기를 닫으면 남겨 둔 배치도 버린다', () {
      final c = controller([s('a'), s('b'), s('x', project: 'p2')]);
      splitAB(c);
      c.openSession(c.board.byKey('x')!);
      c.closeSession();
      c.openSession(c.board.byKey('a')!);
      expect(c.split!.paneIds.map(c.split!.keyOf), ['a'], reason: '다시 열면 한 칸부터');
    });
  });
}
