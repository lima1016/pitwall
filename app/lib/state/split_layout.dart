// 크게 보기 분할 배치 (orca 방식).
// 이진 트리: 칸(leaf)을 나누면 그 자리가 [기존 칸 | 새 칸] 묶음(branch)이 되고, 칸이 비면 형제가 부모 자리를 채운다.
// 칸마다 탭(세션 key) 목록과 활성 탭이 있다. 세션 하나는 칸 하나에만 있고, 빈 칸은 없다(마지막 한 칸만 빌 수 있다).
// 칸 수 제한은 없다. 나눌 공간은 화면이 칸 크기로 판단한다. 화면을 모르는 순수 상태라 테스트가 쉽다.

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
  _Pane([Iterable<String> tabs = const []]) : tabs = [...tabs], recent = [...tabs];

  final List<String> tabs;

  /// 칸 안 최근 사용 순서 (앞이 최근). 탭이 빠지면 다음 활성 탭을 여기서 고른다.
  final List<String> recent;
  String? active;

  void touch(String key) {
    active = key;
    recent
      ..remove(key)
      ..insert(0, key);
  }

  void drop(String key) {
    tabs.remove(key);
    recent.remove(key);
    if (active == key) {
      active = recent.isNotEmpty ? recent.first : (tabs.isNotEmpty ? tabs.first : null);
    }
  }
}

/// 비율을 칸 최소 크기(`min`)에 맞게 자른다. 공간(`total`)이 두 칸 최소보다 작으면 반반.
double clampRatio(double ratio, double total, double min) => clampSplit(ratio, total, min, min);

/// 첫 쪽이 `firstMin`, 둘째 쪽이 `secondMin` 이상이 되게 비율을 자른다.
/// 공간이 두 최소의 합보다 작으면 두 최소의 비로 나눈다(음수 크기가 나오지 않는다).
double clampSplit(double ratio, double total, double firstMin, double secondMin) {
  if (total <= 0 || firstMin + secondMin <= 0) return 0.5;
  final lo = firstMin / total, hi = 1 - secondMin / total;
  // 합과 같을 때 반올림으로 lo > hi가 될 수 있다(clamp가 던진다).
  if (lo >= hi) return firstMin / (firstMin + secondMin);
  return ratio.clamp(lo, hi);
}

/// 탭을 놓은 칸 안의 자리.
enum DropEdge { left, right, top, bottom, center }

/// 분할 배치 저장소 (`app_settings.json` `split_layouts`). 키는 프로젝트 id, 미분류는 [unsortedKey].
abstract interface class SplitLayoutsStore {
  static const unsortedKey = '_';
  Map<String, Object?> loadSplitLayouts();
  Future<void> saveSplitLayouts(Map<String, Object?> byProject);

  /// 마지막 크게 보기 프로젝트 key (`last_focus_project`). 앱을 켜면 그 배치로 연다. 없으면 null.
  String? loadLastFocusProject();

  /// null이면 지운다(보드로 나감).
  Future<void> saveLastFocusProject(String? key);
}

class SplitLayout extends ChangeNotifier {
  /// 칸 하나. [tabs]의 첫 탭이 활성.
  SplitLayout({this.projectId, Iterable<String> tabs = const []}) {
    final pane = _Pane();
    for (final k in tabs) {
      if (!pane.tabs.contains(k)) pane.tabs.add(k);
    }
    if (pane.tabs.isNotEmpty) pane.touch(pane.tabs.first);
    _panes[_nextId] = pane;
    _root = SplitLeaf(_nextId);
    _active = _nextId++;
  }

  /// 이 배치의 프로젝트 (미분류면 null). 분할은 프로젝트마다 따로다.
  final String? projectId;

  final _panes = <int, _Pane>{};
  late SplitNode _root;
  late int _active;
  int _nextId = 1;

  SplitNode get root => _root;
  int get activeId => _active;

  /// 칸 id. 화면 순서(왼쪽 → 오른쪽, 위 → 아래).
  List<int> get paneIds => [..._leaves(_root)];

  /// 오른쪽 위 칸. 나눈 화면에서 창 버튼이 이 칸 탭 줄 끝에 붙는다.
  int get topRightPane {
    var n = _root;
    while (n is SplitBranch) {
      n = n.axis == Axis.horizontal ? n.second : n.first;
    }
    return (n as SplitLeaf).id;
  }

  /// 탭 줄이 창 맨 위에 닿는 칸들. 좌우로 나눈 곳은 양쪽, 위아래로 나눈 곳은 위쪽만.
  Set<int> get topPanes {
    final out = <int>{};
    void walk(SplitNode n) {
      if (n is SplitBranch) {
        walk(n.first);
        if (n.axis == Axis.horizontal) walk(n.second);
      } else {
        out.add((n as SplitLeaf).id);
      }
    }

    walk(_root);
    return out;
  }

  bool get isSplit => _panes.length > 1;

  List<String> tabsOf(int pane) => List.unmodifiable(_panes[pane]?.tabs ?? const <String>[]);
  String? activeTabOf(int pane) => _panes[pane]?.active;

  /// 활성 칸의 활성 탭 = 크게 보기의 지금 세션.
  String? get activeKey => _panes[_active]?.active;

  /// 화면에 보이는 탭(칸마다 활성 탭). 화면 순서.
  List<String> get visibleKeys => [for (final id in paneIds) ?_panes[id]!.active];

  /// 모든 칸의 탭.
  Iterable<String> get allKeys => _panes.values.expand((p) => p.tabs);

  /// 세션이 든 칸.
  int? paneOf(String key) {
    for (final e in _panes.entries) {
      if (e.value.tabs.contains(key)) return e.key;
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

  /// 탭을 붙인다. [pane]이 없으면(또는 닫혔으면) 활성 칸 끝에. 이미 어느 칸에 있으면 무시한다.
  /// 칸에 탭이 없었으면 그 탭이 활성 탭이 된다.
  void add(String key, {int? pane}) {
    if (paneOf(key) != null) return;
    final p = _panes[pane] ?? _panes[_active]!;
    p.tabs.add(key);
    if (p.active == null) {
      p.touch(key);
    } else {
      p.recent.add(key);
    }
    notifyListeners();
  }

  /// 세션을 보여 준다: 그 탭이 있는 칸과 탭을 활성으로. 없으면 활성 칸에 붙이고 활성으로.
  void show(String key) {
    final at = paneOf(key) ?? _active;
    final p = _panes[at]!;
    if (!p.tabs.contains(key)) p.tabs.add(key);
    if (at == _active && p.active == key) return;
    _active = at;
    p.touch(key);
    notifyListeners();
  }

  void activate(int pane) {
    if (!_panes.containsKey(pane) || _active == pane) return;
    _active = pane;
    notifyListeners();
  }

  /// 탭을 [pane] 칸으로 옮긴다([index] 자리, 없으면 끝). 옮긴 칸과 탭이 활성이 된다. 원래 칸이 비면 닫는다.
  /// 같은 칸이면 순서만 바꾼다.
  void moveTo(String key, int pane, {int? index}) {
    final target = _panes[pane];
    if (target == null) return;
    final from = paneOf(key);
    if (from == pane) {
      final i = target.tabs.indexOf(key);
      if (index != null) reorder(pane, i, index > i ? index - 1 : index);
      show(key);
      return;
    }
    if (from != null) _panes[from]!.drop(key);
    final at = index == null ? target.tabs.length : index.clamp(0, target.tabs.length);
    target.tabs.insert(at, key);
    target.touch(key);
    _active = pane;
    if (from != null && _panes[from]!.tabs.isEmpty) _dropPane(from);
    notifyListeners();
  }

  /// [target] 칸을 [edge] 방향으로 나누고 새 칸에 [key] 하나만 둔다. 새 칸이 활성. 원래 칸이 비면 닫는다.
  /// 가운데면 [moveTo]. 되돌리기([isNoOpDrop])면 아무것도 하지 않고 null.
  int? splitWith(String key, int target, DropEdge edge) {
    if (!_panes.containsKey(target) || isNoOpDrop(key, target, edge)) return null;
    if (edge == DropEdge.center) {
      moveTo(key, target);
      return target;
    }
    final from = paneOf(key);
    if (from != null) _panes[from]!.drop(key);
    final id = _nextId++;
    _panes[id] = _Pane()
      ..tabs.add(key)
      ..touch(key);
    final axis = edge == DropEdge.left || edge == DropEdge.right ? Axis.horizontal : Axis.vertical;
    final before = edge == DropEdge.left || edge == DropEdge.top;
    _root = _replace(
      _root,
      target,
      (leaf) => before ? SplitBranch(axis, SplitLeaf(id), leaf) : SplitBranch(axis, leaf, SplitLeaf(id)),
    );
    _active = id;
    if (from != null && _panes[from]!.tabs.isEmpty) _dropPane(from);
    notifyListeners();
    return id;
  }

  /// 놓아도 결과가 지금과 같은 자리 (orca `pane-column-split-drop-no-op`).
  /// 자기 칸 가운데, 탭 하나뿐인 칸의 자기 가장자리, 그 칸과 맞닿은 형제 칸의 붙은 쪽 가장자리.
  bool isNoOpDrop(String key, int target, DropEdge edge) {
    final from = paneOf(key);
    if (from == null) return false;
    if (from == target) return edge == DropEdge.center || _panes[from]!.tabs.length == 1;
    if (edge == DropEdge.center || _panes[from]!.tabs.length != 1) return false;
    final b = _parentOf(_root, target);
    if (b == null) return false;
    final axis = edge == DropEdge.left || edge == DropEdge.right ? Axis.horizontal : Axis.vertical;
    if (b.axis != axis) return false;
    bool isLeaf(SplitNode n, int id) => n is SplitLeaf && n.id == id;
    final towardSecond = edge == DropEdge.right || edge == DropEdge.bottom;
    return towardSecond
        ? isLeaf(b.first, target) && isLeaf(b.second, from)
        : isLeaf(b.second, target) && isLeaf(b.first, from);
  }

  /// 탭을 뺀다(세션이 끝났거나 지워졌다). 칸이 비면 닫는다. 마지막 칸까지 비었으면 true.
  bool remove(String key) {
    final from = paneOf(key);
    if (from == null) return activeKey == null;
    _panes[from]!.drop(key);
    if (_panes[from]!.tabs.isEmpty && isSplit) _dropPane(from);
    notifyListeners();
    return activeKey == null;
  }

  /// 칸 안에서 [from] 자리 탭을 [to] 자리로 (빼고 나서의 자리).
  void reorder(int pane, int from, int to) {
    final p = _panes[pane];
    if (p == null || from < 0 || from >= p.tabs.length) return;
    final key = p.tabs.removeAt(from);
    p.tabs.insert(to.clamp(0, p.tabs.length), key);
    notifyListeners();
  }

  /// 살아 있지 않은 세션 탭을 모두 뺀다(복원 직후, 세션이 사라졌을 때).
  void prune(bool Function(String key) alive) {
    final dead = [for (final k in allKeys) if (!alive(k)) k];
    if (dead.isEmpty) return;
    for (final k in dead) {
      final from = paneOf(k)!;
      _panes[from]!.drop(k);
      if (_panes[from]!.tabs.isEmpty && isSplit) _dropPane(from);
    }
    notifyListeners();
  }

  /// [from] 탭 자리(칸·순서·활성)에 [to]를 넣는다(잠든 탭을 깨운 새 세션). [to]가 다른 칸에 먼저 붙었으면
  /// 거기서 빼고 빈 칸은 닫는다. [from]이 없으면 아무것도 바꾸지 않고 false.
  bool replaceKey(String from, String to) {
    if (from == to || paneOf(from) == null) return false;
    if (paneOf(to) case final other?) {
      _panes[other]!.drop(to);
      if (_panes[other]!.tabs.isEmpty && isSplit) _dropPane(other);
    }
    final p = _panes[paneOf(from)!]!;
    p.tabs[p.tabs.indexOf(from)] = to;
    final r = p.recent.indexOf(from);
    if (r >= 0) p.recent[r] = to;
    if (p.active == from) p.active = to;
    notifyListeners();
    return true;
  }

  /// 경계선 드래그. 자르기(최소 크기)는 화면이 크기를 알고 [clampRatio]로 한다.
  void setRatio(SplitBranch b, double ratio) {
    if (b.ratio == ratio) return;
    b.ratio = ratio;
    notifyListeners();
  }

  SplitNode _replace(SplitNode n, int id, SplitNode Function(SplitLeaf) f) => switch (n) {
    SplitLeaf() when n.id == id => f(n),
    SplitLeaf() => n,
    SplitBranch() => n
      ..first = _replace(n.first, id, f)
      ..second = _replace(n.second, id, f),
  };

  SplitBranch? _parentOf(SplitNode n, int id) {
    if (n case SplitBranch(:final first, :final second)) {
      if ((first is SplitLeaf && first.id == id) || (second is SplitLeaf && second.id == id)) return n;
      return _parentOf(first, id) ?? _parentOf(second, id);
    }
    return null;
  }

  /// 칸을 지운다. 형제가 부모 자리를 채우고, 활성 칸이었으면 형제의 첫 칸이 활성. 마지막 한 칸은 남긴다.
  void _dropPane(int id) {
    if (!_panes.containsKey(id) || _panes.length == 1) return;
    SplitNode? filler;
    SplitNode cut(SplitNode n) {
      if (n case SplitBranch(:final first, :final second)) {
        if (first is SplitLeaf && first.id == id) return filler = second;
        if (second is SplitLeaf && second.id == id) return filler = first;
        n.first = cut(first);
        n.second = cut(second);
      }
      return n;
    }

    _root = cut(_root);
    _panes.remove(id);
    if (_active == id) _active = _leaves(filler!).first;
  }

  // ---- 저장 (app_settings.json `split_layouts`의 한 프로젝트 값) ----

  /// `{tree, panes, active_pane}`. 칸 번호는 화면 순서. 세션 key와 칸 구조만 넣는다.
  Map<String, Object?> toJson() {
    final ids = paneIds;
    Object node(SplitNode n) => switch (n) {
      SplitLeaf(:final id) => {'pane': ids.indexOf(id)},
      SplitBranch() => {
        'axis': n.axis == Axis.horizontal ? 'h' : 'v',
        'ratio': n.ratio,
        'first': node(n.first),
        'second': node(n.second),
      },
    };
    return {
      'tree': node(_root),
      'panes': [
        for (final id in ids) {'tabs': [..._panes[id]!.tabs], 'active': _panes[id]!.active},
      ],
      'active_pane': ids.indexOf(_active),
    };
  }

  /// [toJson]의 반대. 모양이 틀리거나(칸 번호 범위 밖·두 번 쓰임·안 쓰인 칸, 같은 세션이 두 칸) 탭이 하나도 없으면 null.
  /// 탭이 빈 칸은 접는다.
  static SplitLayout? fromJson(Object? json, {String? projectId}) {
    if (json is! Map) return null;
    final rawPanes = json['panes'];
    if (rawPanes is! List || rawPanes.isEmpty) return null;
    final panes = <_Pane>[];
    final seen = <String>{};
    for (final raw in rawPanes) {
      if (raw is! Map || raw['tabs'] is! List) return null;
      final pane = _Pane();
      for (final k in raw['tabs'] as List) {
        if (k is! String || !seen.add(k)) return null;
        pane.tabs.add(k);
      }
      final active = raw['active'];
      if (pane.tabs.isNotEmpty) pane.touch(active is String && pane.tabs.contains(active) ? active : pane.tabs.first);
      panes.add(pane);
    }
    final used = <int>{};
    SplitNode? node(Object? raw) {
      if (raw is! Map) return null;
      final i = raw['pane'];
      if (i is int) return i >= 0 && i < panes.length && used.add(i) ? SplitLeaf(i + 1) : null;
      final axis = switch (raw['axis']) {
        'h' => Axis.horizontal,
        'v' => Axis.vertical,
        _ => null,
      };
      final first = node(raw['first']);
      final second = node(raw['second']);
      if (axis == null || first == null || second == null) return null;
      final r = raw['ratio'];
      return SplitBranch(axis, first, second)..ratio = r is num && r > 0 && r < 1 ? r.toDouble() : 0.5;
    }

    final root = node(json['tree']);
    if (root == null || used.length != panes.length || seen.isEmpty) return null;
    final layout = SplitLayout(projectId: projectId);
    layout._panes
      ..clear()
      ..addAll({for (var i = 0; i < panes.length; i++) i + 1: panes[i]});
    layout._root = root;
    layout._nextId = panes.length + 1;
    final ap = json['active_pane'];
    layout._active = ap is int && ap >= 0 && ap < panes.length ? ap + 1 : 1;
    for (final id in [...layout._panes.keys]) {
      if (layout._panes[id]!.tabs.isEmpty) layout._dropPane(id);
    }
    if (!layout._panes.containsKey(layout._active)) layout._active = layout.paneIds.first;
    return layout;
  }
}
