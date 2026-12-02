// 크게 보기의 제자리 분할 배치 (DESIGN.md 8.1 "분할 화면" 구현 세부).
// 이진 트리: 칸(leaf)을 나누면 그 자리가 [기존 칸 | 새 칸] 묶음(branch)이 되고, 닫으면 형제가 부모 자리를 채운다.
// 화면을 모르는 순수 상태라 테스트가 쉽다.

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Axis;

sealed class SplitNode {}

/// 칸 하나. 칸 id는 배치 안에서 바뀌지 않는다 (화면이 GlobalKey로 칸 위젯을 옮겨 붙인다).
class SplitLeaf extends SplitNode {
  SplitLeaf(this.id);
  final int id;
}

/// 두 칸(또는 묶음)을 `axis` 방향으로 나란히. `ratio`는 첫 쪽이 차지하는 비율.
class SplitBranch extends SplitNode {
  SplitBranch(this.axis, this.first, this.second);
  final Axis axis;
  SplitNode first;
  SplitNode second;
  double ratio = 0.5;
}

class _Pane {
  _Pane(this.sessionKey, this.projectId);

  /// null이면 "세션 고르기" 칸.
  String? sessionKey;

  /// 고르기 목록을 만들 프로젝트 (나눈 칸 세션의 프로젝트, 미분류면 null).
  final String? projectId;
}

/// 비율을 칸 최소 크기(`min`)에 맞게 자른다. 공간(`total`)이 두 칸 최소보다 작으면 반반.
double clampRatio(double ratio, double total, double min) {
  if (total <= 0 || total < min * 2) return 0.5;
  final lo = min / total;
  return ratio.clamp(lo, 1 - lo);
}

/// 탭을 놓은 칸 안의 자리 (DESIGN.md 8.1 "탭 끌어다 나누기").
enum DropEdge { left, right, top, bottom, center }

class SplitLayout extends ChangeNotifier {
  SplitLayout(String sessionKey, {this.projectId}) {
    _panes[_nextId] = _Pane(sessionKey, projectId);
    _root = SplitLeaf(_nextId);
    _active = _nextId++;
  }

  /// 칸마다 터미널과 PTY 구독이 하나씩 붙는다 (웹 MAX_PINNED와 같은 이유).
  static const maxPanes = 4;

  /// 이 배치의 프로젝트 (미분류면 null). 분할은 프로젝트마다 따로다 (DESIGN.md 8.1 "분할은 프로젝트마다").
  final String? projectId;

  final _panes = <int, _Pane>{};
  late SplitNode _root;
  late int _active;
  int _nextId = 1;

  SplitNode get root => _root;
  int get activeId => _active;

  /// 칸 id. 화면 순서(왼쪽 → 오른쪽, 위 → 아래).
  List<int> get paneIds => [..._leaves(_root)];

  bool get isSplit => _panes.length > 1;
  bool get canSplit => _panes.length < maxPanes;

  String? keyOf(int id) => _panes[id]?.sessionKey;
  String? projectOf(int id) => _panes[id]?.projectId;

  /// 세션이 열린 칸.
  int? paneOf(String key) {
    for (final e in _panes.entries) {
      if (e.value.sessionKey == key) return e.key;
    }
    return null;
  }

  static Iterable<int> _leaves(SplitNode n) sync* {
    switch (n) {
      case SplitLeaf(:final id):
        yield id;
      case SplitBranch(:final first, :final second):
        yield* _leaves(first);
        yield* _leaves(second);
    }
  }

  /// 활성 칸을 `axis` 방향으로 나눈다. 새 칸은 고르기 칸이고 활성이 된다. 4칸이면 null.
  int? split(Axis axis) {
    if (!canSplit) return null;
    final id = _nextId++;
    _panes[id] = _Pane(null, _panes[_active]?.projectId);
    _root = _replace(_root, _active, (leaf) => SplitBranch(axis, leaf, SplitLeaf(id)));
    _active = id;
    notifyListeners();
    return id;
  }

  SplitNode _replace(SplitNode n, int id, SplitNode Function(SplitLeaf) f) => switch (n) {
    SplitLeaf() when n.id == id => f(n),
    SplitLeaf() => n,
    SplitBranch() => n
      ..first = _replace(n.first, id, f)
      ..second = _replace(n.second, id, f),
  };

  void activate(int id) {
    if (!_panes.containsKey(id) || _active == id) return;
    _active = id;
    notifyListeners();
  }

  /// 칸에 세션을 넣는다 (고르기에서 고름, 탭 누름).
  void assign(int id, String key) {
    final pane = _panes[id];
    if (pane == null || pane.sessionKey == key) return;
    pane.sessionKey = key;
    notifyListeners();
  }

  /// 세션을 보여 준다: 이미 칸에 있으면 그 칸을 활성, 없으면 활성 칸을 그 세션으로.
  void show(String key) {
    final at = paneOf(key);
    if (at != null) {
      activate(at);
    } else {
      assign(_active, key);
    }
  }

  /// 칸을 닫는다. 형제가 부모 자리를 채운다. 마지막 한 칸은 닫지 않는다.
  void close(int id) {
    if (!_panes.containsKey(id) || _panes.length == 1) return;
    SplitNode? filler;
    SplitNode remove(SplitNode n) {
      if (n case SplitBranch(:final first, :final second)) {
        if (first is SplitLeaf && first.id == id) return filler = second;
        if (second is SplitLeaf && second.id == id) return filler = first;
        n.first = remove(first);
        n.second = remove(second);
      }
      return n;
    }

    _root = remove(_root);
    _panes.remove(id);
    if (_active == id) _active = _leaves(filler!).first;
    notifyListeners();
  }

  /// 탭을 끌어 [target] 칸의 [edge]에 놓는다. 가장자리면 그 방향으로 나눠 새 칸에, 가운데면 그 칸을 [key]로.
  /// 다른 칸에 있던 세션이면 그 칸을 닫는다(옮기기). 그 세션을 보이게 된 칸 id, 아무 일도 없으면 null.
  int? dropAt(int target, String key, DropEdge edge) {
    if (!_panes.containsKey(target)) return null;
    final source = paneOf(key);
    if (source == target) return null;
    final int shown;
    if (edge == DropEdge.center) {
      _panes[target]!.sessionKey = key;
      shown = target;
    } else {
      if (!canSplit) return null;
      shown = _nextId++;
      _panes[shown] = _Pane(key, _panes[target]!.projectId);
      final axis = edge == DropEdge.left || edge == DropEdge.right ? Axis.horizontal : Axis.vertical;
      final before = edge == DropEdge.left || edge == DropEdge.top;
      _root = _replace(
        _root,
        target,
        (leaf) => before ? SplitBranch(axis, SplitLeaf(shown), leaf) : SplitBranch(axis, leaf, SplitLeaf(shown)),
      );
    }
    _active = shown;
    // 옮기기면 close가 알린다. 한 번만 알린다.
    if (source != null) {
      close(source);
    } else {
      notifyListeners();
    }
    return shown;
  }

  /// 경계선 드래그. 자르기(최소 크기)는 화면이 크기를 알고 [clampRatio]로 한다.
  void setRatio(SplitBranch b, double ratio) {
    if (b.ratio == ratio) return;
    b.ratio = ratio;
    notifyListeners();
  }
}
