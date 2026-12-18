// 크게 보기 분할 배치: 칸마다 탭 목록 (orca 방식).

import 'package:flutter/painting.dart' show Axis;
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/state/split_layout.dart';

void main() {
  test('clampSplit: 전체가 두 최소의 합과 같아 반올림으로 범위가 뒤집혀도 던지지 않는다', () {
    // 50/346 > 1 - 296/346 (부동소수점). 탭 줄 36px에서 칸 많은 배치를 작은 창에 열 때 났다.
    expect(clampSplit(0.5, 346, 50, 296), closeTo(50 / 346, 1e-9));
  });

  test('add는 활성 칸 끝에 붙이고 중복은 무시한다', () {
    final l = SplitLayout(tabs: ['a'])
      ..add('b')
      ..add('a');
    expect(l.tabsOf(l.activeId), ['a', 'b']);
    expect(l.activeKey, 'a');
  });

  test('빈 배치에 add하면 그 탭이 활성 탭이 된다', () {
    final l = SplitLayout()..add('a');
    expect(l.activeKey, 'a');
  });

  test('show는 그 탭이 있는 칸과 탭을 활성으로', () {
    final l = SplitLayout(tabs: ['a', 'b']);
    final right = l.splitWith('b', l.activeId, DropEdge.right)!;
    final left = l.paneIds.first;
    l.show('a');
    expect(l.activeId, left);
    expect(l.activeKey, 'a');
    l.show('b');
    expect(l.activeId, right);
  });

  test('show는 모르는 탭을 활성 칸에 붙이고 활성으로', () {
    final l = SplitLayout(tabs: ['a'])..show('z');
    expect(l.tabsOf(l.activeId), ['a', 'z']);
    expect(l.activeKey, 'z');
  });

  test('splitWith 오른쪽: 대상 칸 뒤에 그 탭 하나만 든 새 칸', () {
    final l = SplitLayout(tabs: ['a', 'b']);
    final p = l.activeId;
    final made = l.splitWith('b', p, DropEdge.right);
    expect(made, isNotNull);
    expect(l.paneIds, [p, made]);
    expect(l.tabsOf(made!), ['b']);
    expect(l.tabsOf(p), ['a']);
    expect(l.activeKey, 'b');
    final root = l.root as SplitBranch;
    expect(root.axis, Axis.horizontal);
    expect(root.ratio, 0.5);
  });

  test('splitWith 왼쪽·위는 새 칸이 앞, 위·아래는 세로', () {
    final l = SplitLayout(tabs: ['a', 'b', 'c']);
    final p = l.activeId;
    final left = l.splitWith('b', p, DropEdge.left)!;
    expect(l.paneIds, [left, p]);
    final top = l.splitWith('c', p, DropEdge.top)!;
    expect(l.paneIds, [left, top, p]);
    final root = l.root as SplitBranch;
    expect((root.second as SplitBranch).axis, Axis.vertical);
  });

  test('칸 수 제한이 없다: 5칸', () {
    final l = SplitLayout(tabs: ['a', 'b', 'c', 'd', 'e']);
    final first = l.activeId;
    for (final k in ['b', 'c', 'd', 'e']) {
      expect(l.splitWith(k, first, DropEdge.right), isNotNull);
    }
    expect(l.paneIds, hasLength(5));
    expect(l.tabsOf(first), ['a']);
  });

  test('마지막 탭을 옮기면 그 칸이 닫히고 형제가 채운다', () {
    final l = SplitLayout(tabs: ['a', 'b', 'c']);
    final pa = l.activeId;
    final pb = l.splitWith('b', pa, DropEdge.right)!;
    final pc = l.splitWith('c', pb, DropEdge.right)!;
    l.moveTo('a', pc);
    expect(l.paneIds, [pb, pc]);
    expect(l.tabsOf(pc), ['c', 'a']);
    expect(l.paneOf('a'), pc);
  });

  test('moveTo index로 그 자리에 끼운다', () {
    final l = SplitLayout(tabs: ['a', 'b', 'c']);
    final pa = l.activeId;
    final pc = l.splitWith('c', pa, DropEdge.right)!;
    l.moveTo('b', pc, index: 0);
    expect(l.tabsOf(pc), ['b', 'c']);
    expect(l.activeKey, 'b');
    expect(l.activeId, pc);
  });

  test('활성 칸이 닫히면 형제의 첫 칸이 활성', () {
    final l = SplitLayout(tabs: ['a', 'b', 'c']);
    final pa = l.activeId;
    final pb = l.splitWith('b', pa, DropEdge.right)!;
    final pc = l.splitWith('c', pb, DropEdge.bottom)!;
    l.activate(pa);
    l.remove('a');
    expect(l.paneIds, [pb, pc]);
    expect(l.activeId, pb);
  });

  test('remove 뒤 다음 활성 탭은 칸 안 최근 사용 순서', () {
    final l = SplitLayout(tabs: ['a', 'b', 'c'])
      ..show('c')
      ..show('b');
    l.remove('b');
    expect(l.activeKey, 'c');
  });

  test('마지막 칸의 마지막 탭을 빼면 빈 한 칸이 남고 true', () {
    final l = SplitLayout(tabs: ['a']);
    expect(l.remove('a'), isTrue);
    expect(l.paneIds, hasLength(1));
    expect(l.activeKey, isNull);
    expect(SplitLayout(tabs: ['a', 'b']).remove('a'), isFalse);
  });

  test('visibleKeys는 칸마다 활성 탭', () {
    final l = SplitLayout(tabs: ['a', 'b', 'c']);
    l.splitWith('c', l.activeId, DropEdge.right);
    expect(l.visibleKeys, ['a', 'c']);
  });

  test('reorder는 칸 안에서 순서를 바꾼다', () {
    final l = SplitLayout(tabs: ['a', 'b', 'c'])..reorder(1, 0, 2);
    expect(l.tabsOf(l.activeId), ['b', 'c', 'a']);
  });

  group('isNoOpDrop', () {
    test('탭 하나 칸을 자기 가장자리에 놓으면 되돌리기', () {
      final l = SplitLayout(tabs: ['a', 'b']);
      final pa = l.activeId;
      final pb = l.splitWith('b', pa, DropEdge.right)!;
      expect(l.isNoOpDrop('b', pb, DropEdge.left), isTrue);
      expect(l.isNoOpDrop('b', pb, DropEdge.top), isTrue);
      expect(l.isNoOpDrop('b', pb, DropEdge.center), isTrue);
    });

    test('맞닿은 형제 칸의 붙은 쪽 가장자리도 되돌리기', () {
      final l = SplitLayout(tabs: ['a', 'b']);
      final pa = l.activeId;
      final pb = l.splitWith('b', pa, DropEdge.right)!;
      expect(l.isNoOpDrop('b', pa, DropEdge.right), isTrue);
      expect(l.isNoOpDrop('b', pa, DropEdge.left), isFalse);
      expect(l.isNoOpDrop('a', pb, DropEdge.left), isTrue);
    });

    test('탭 둘 칸 자기 가장자리, 다른 칸 가운데는 된다', () {
      final l = SplitLayout(tabs: ['a', 'b', 'c']);
      final pa = l.activeId;
      final pc = l.splitWith('c', pa, DropEdge.right)!;
      expect(l.isNoOpDrop('a', pa, DropEdge.left), isFalse);
      expect(l.isNoOpDrop('a', pc, DropEdge.center), isFalse);
    });
  });

  test('prune은 없는 탭을 빼고 빈 칸을 접는다', () {
    final l = SplitLayout(tabs: ['a', 'b', 'c']);
    final pa = l.activeId;
    l.splitWith('b', pa, DropEdge.right);
    l.prune((k) => k != 'b');
    expect(l.paneIds, [pa]);
    expect(l.tabsOf(pa), ['a', 'c']);
  });

  group('replaceKey (잠든 탭을 깨운 새 세션)', () {
    test('같은 칸, 같은 자리, 활성도 그대로', () {
      final l = SplitLayout(tabs: ['a', 'old', 'c']);
      final pa = l.activeId;
      final pb = l.splitWith('c', pa, DropEdge.right)!;
      l.show('old');
      expect(l.replaceKey('old', 'new'), isTrue);
      expect(l.tabsOf(pa), ['a', 'new']);
      expect(l.activeTabOf(pa), 'new');
      expect(l.activeId, pa);
      expect(l.paneOf('old'), isNull);
      expect(l.tabsOf(pb), ['c']);
    });

    test('새 key가 먼저 다른 칸에 붙었으면 거기서 빼고 빈 칸은 닫는다', () {
      final l = SplitLayout(tabs: ['old', 'a']);
      final pa = l.activeId;
      final pb = l.splitWith('a', pa, DropEdge.right)!;
      l.add('new', pane: pb);
      l.moveTo('new', pb);
      l.remove('a');
      expect(l.replaceKey('old', 'new'), isTrue);
      expect(l.paneIds, [pa]);
      expect(l.tabsOf(pa), ['new']);
      expect(l.activeKey, 'new');
    });

    test('옛 key가 없으면 false, 아무것도 바꾸지 않는다', () {
      final l = SplitLayout(tabs: ['a']);
      expect(l.replaceKey('x', 'y'), isFalse);
      expect(l.allKeys, ['a']);
    });

    test('활성이 아닌 탭이면 칸의 활성 탭은 그대로', () {
      final l = SplitLayout(tabs: ['a', 'old']);
      expect(l.replaceKey('old', 'new'), isTrue);
      expect(l.tabsOf(l.activeId), ['a', 'new']);
      expect(l.activeKey, 'a');
    });
  });

  test('JSON 왕복: 트리, 비율, 탭, 활성', () {
    final l = SplitLayout(tabs: ['a', 'b', 'c']);
    final pa = l.activeId;
    final pb = l.splitWith('b', pa, DropEdge.right)!;
    l.splitWith('c', pb, DropEdge.bottom);
    l.setRatio(l.root as SplitBranch, 0.3);
    l.show('b');
    final back = SplitLayout.fromJson(l.toJson())!;
    expect(back.paneIds.map(back.tabsOf).toList(), [
      ['a'],
      ['b'],
      ['c'],
    ]);
    expect(back.activeKey, 'b');
    final root = back.root as SplitBranch;
    expect(root.ratio, 0.3);
    expect(root.axis, Axis.horizontal);
    expect((root.second as SplitBranch).axis, Axis.vertical);
  });

  test('fromJson은 잘못된 값이면 null', () {
    expect(SplitLayout.fromJson('x'), isNull);
    expect(SplitLayout.fromJson({}), isNull);
    expect(
      SplitLayout.fromJson({
        'tree': {'pane': 3},
        'panes': [
          {'tabs': ['a'], 'active': 'a'},
        ],
        'active_pane': 0,
      }),
      isNull,
    );
    expect(
      SplitLayout.fromJson({
        'tree': {
          'axis': 'h',
          'ratio': 0.5,
          'first': {'pane': 0},
          'second': {'pane': 1},
        },
        'panes': [
          {'tabs': ['a'], 'active': 'a'},
          {'tabs': ['a'], 'active': 'a'},
        ],
        'active_pane': 0,
      }),
      isNull,
      reason: '같은 세션이 두 칸에',
    );
  });

  test('clampRatio는 최소 크기에 맞춘다', () {
    expect(clampRatio(0.05, 1000, 240), 0.24);
    expect(clampRatio(0.5, 300, 240), 0.5);
  });
}
