// 제자리 분할 배치 (DESIGN.md 8.1 "분할 화면" 구현 세부).

import 'package:flutter/painting.dart' show Axis;
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/state/split_layout.dart';

void main() {
  test('처음은 한 칸, 그 칸이 활성이고 세션을 갖는다', () {
    final l = SplitLayout('a', projectId: 'p1');
    expect(l.paneIds, hasLength(1));
    expect(l.isSplit, isFalse);
    expect(l.keyOf(l.activeId), 'a');
    expect(l.canSplit, isTrue);
  });

  test('나누면 기존 칸 옆에 고르기 칸이 생기고 새 칸이 활성', () {
    final l = SplitLayout('a', projectId: 'p1');
    final first = l.activeId;
    final added = l.split(Axis.horizontal);
    expect(added, isNotNull);
    expect(l.paneIds, [first, added]);
    expect(l.keyOf(first), 'a', reason: '기존 세션은 그대로');
    expect(l.keyOf(added!), isNull, reason: '새 칸은 고르기');
    expect(l.projectOf(added), 'p1', reason: '나눈 칸의 프로젝트에서 고른다');
    expect(l.activeId, added);
    final root = l.root as SplitBranch;
    expect(root.axis, Axis.horizontal);
    expect(root.ratio, 0.5);
  });

  test('활성 칸을 나눈다: 아래로 나누면 그 칸 자리만 위아래로', () {
    final l = SplitLayout('a', projectId: 'p1');
    final a = l.activeId;
    final b = l.split(Axis.horizontal)!;
    l.activate(a);
    final c = l.split(Axis.vertical)!;
    expect(l.paneIds, [a, c, b], reason: '왼쪽 칸이 위/아래로 나뉜다');
    final root = l.root as SplitBranch;
    expect(root.axis, Axis.horizontal);
    expect((root.first as SplitBranch).axis, Axis.vertical);
  });

  test('최대 4칸. 다 차면 나누지 않는다', () {
    final l = SplitLayout('a', projectId: 'p1');
    expect(l.split(Axis.horizontal), isNotNull);
    expect(l.split(Axis.horizontal), isNotNull);
    expect(l.split(Axis.vertical), isNotNull);
    expect(l.paneIds, hasLength(SplitLayout.maxPanes));
    expect(l.canSplit, isFalse);
    expect(l.split(Axis.horizontal), isNull);
    expect(l.paneIds, hasLength(4));
  });

  test('닫으면 형제가 그 자리를 채운다. 닫은 칸이 활성이었으면 채운 칸이 활성', () {
    final l = SplitLayout('a', projectId: 'p1');
    final a = l.activeId;
    final b = l.split(Axis.horizontal)!;
    l.activate(a);
    final c = l.split(Axis.vertical)!; // [a / c] | b
    l.close(c);
    expect(l.paneIds, [a, b]);
    expect(l.activeId, a);
    expect((l.root as SplitBranch).axis, Axis.horizontal);
    l.close(a);
    expect(l.paneIds, [b]);
    expect(l.root, isA<SplitLeaf>());
    expect(l.activeId, b);
    expect(l.isSplit, isFalse);
  });

  test('활성이 아닌 칸을 닫으면 활성은 그대로', () {
    final l = SplitLayout('a', projectId: 'p1');
    final a = l.activeId;
    final b = l.split(Axis.horizontal)!;
    l.assign(b, 'b');
    l.activate(a);
    l.close(b);
    expect(l.activeId, a);
  });

  test('마지막 한 칸은 닫지 않는다', () {
    final l = SplitLayout('a', projectId: 'p1');
    l.close(l.activeId);
    expect(l.paneIds, hasLength(1));
  });

  test('show: 이미 칸에 있으면 그 칸을 활성, 없으면 활성 칸을 바꾼다', () {
    final l = SplitLayout('a', projectId: 'p1');
    final a = l.activeId;
    final b = l.split(Axis.horizontal)!;
    l.show('x');
    expect(l.keyOf(b), 'x');
    l.show('a');
    expect(l.activeId, a);
    expect(l.keyOf(b), 'x');
    expect(l.paneOf('x'), b);
    expect(l.paneOf('nope'), isNull);
  });

  test('바뀌면 알린다', () {
    final l = SplitLayout('a', projectId: 'p1');
    var n = 0;
    l.addListener(() => n++);
    l.split(Axis.horizontal);
    l.activate(l.paneIds.first);
    l.close(l.paneIds.last);
    expect(n, 3);
  });

  group('clampRatio: 칸 최소 크기를 지킨다', () {
    test('범위 안이면 그대로', () => expect(clampRatio(0.3, 1000, 240), 0.3));
    test('너무 작으면 최소', () => expect(clampRatio(0.1, 1000, 240), 0.24));
    test('너무 크면 1 - 최소', () => expect(clampRatio(0.95, 1000, 240), closeTo(0.76, 1e-9)));
    test('공간이 두 최소보다 작으면 반반', () => expect(clampRatio(0.2, 400, 240), 0.5));
  });

  group('dropAt: 탭을 끌어 칸에 놓기 (2026-12-01)', () {
    SplitLayout two() {
      final l = SplitLayout('a', projectId: 'p1');
      l.split(Axis.horizontal);
      l.assign(2, 'b');
      return l;
    }

    test('오른쪽 가장자리: 대상 칸 오른쪽에 새 칸이 생기고 그 세션, 새 칸이 활성', () {
      final l = SplitLayout('a', projectId: 'p1');
      final added = l.dropAt(1, 'b', DropEdge.right);
      expect(added, isNotNull);
      expect(l.paneIds, [1, added]);
      expect(l.keyOf(added!), 'b');
      expect(l.projectOf(added), 'p1');
      expect(l.activeId, added);
      expect((l.root as SplitBranch).axis, Axis.horizontal);
    });

    test('왼쪽·위: 새 칸이 앞에 온다', () {
      final l = SplitLayout('a');
      final left = l.dropAt(1, 'b', DropEdge.left)!;
      expect(l.paneIds, [left, 1]);
      expect((l.root as SplitBranch).axis, Axis.horizontal);
      final top = l.dropAt(1, 'c', DropEdge.top)!;
      expect(l.paneIds, [left, top, 1]);
      final inner = (l.root as SplitBranch).second as SplitBranch;
      expect(inner.axis, Axis.vertical);
    });

    test('다른 칸 세션을 가장자리에 놓으면 옮긴다: 원래 칸은 닫힌다', () {
      final l = two();
      final moved = l.dropAt(1, 'b', DropEdge.bottom)!;
      expect(l.paneIds, [1, moved]);
      expect(l.paneIds, isNot(contains(2)));
      expect(l.paneOf('b'), moved);
      expect((l.root as SplitBranch).axis, Axis.vertical);
      expect(l.activeId, moved);
    });

    test('가운데: 나누지 않고 바꾼다. 다른 칸에 있던 세션이면 원래 칸을 닫는다', () {
      final l = two();
      expect(l.dropAt(1, 'b', DropEdge.center), 1);
      expect(l.paneIds, [1]);
      expect(l.keyOf(1), 'b');
      expect(l.activeId, 1);
    });

    test('고르기 칸 가운데에 놓으면 그 칸이 그 세션', () {
      final l = SplitLayout('a');
      final picker = l.split(Axis.horizontal)!;
      expect(l.dropAt(picker, 'c', DropEdge.center), picker);
      expect(l.keyOf(picker), 'c');
    });

    test('옮기기는 한 번만 알린다', () {
      final l = two();
      var calls = 0;
      l.addListener(() => calls++);
      l.dropAt(1, 'b', DropEdge.right);
      expect(calls, 1);
      calls = 0;
      final l2 = two()..addListener(() => calls++);
      l2.dropAt(1, 'b', DropEdge.center);
      expect(calls, 1);
    });

    test('자기 칸에 놓으면 아무 일도 없다', () {
      final l = SplitLayout('a');
      var calls = 0;
      l.addListener(() => calls++);
      expect(l.dropAt(1, 'a', DropEdge.right), isNull);
      expect(l.dropAt(1, 'a', DropEdge.center), isNull);
      expect(l.paneIds, [1]);
      expect(calls, 0);
    });

    test('4칸이면 가장자리는 받지 않고 가운데는 동작', () {
      final l = SplitLayout('a');
      for (var i = 0; i < 3; i++) {
        l.split(Axis.horizontal);
      }
      expect(l.canSplit, isFalse);
      final target = l.paneIds.first;
      expect(l.dropAt(target, 'z', DropEdge.right), isNull);
      expect(l.paneIds, hasLength(4));
      expect(l.dropAt(target, 'z', DropEdge.center), target);
      expect(l.keyOf(target), 'z');
    });
  });
}
