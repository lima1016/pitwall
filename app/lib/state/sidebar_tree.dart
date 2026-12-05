// 사이드바 트리의 펼침 상태.
// 펼친 프로젝트 id만 기억하고 바뀔 때마다 앱 설정 파일(`sidebar_expanded`)에 저장한다. 기본은 접힘.
// 사이드바 전체 접기(`sidebar_collapsed`, 8.1 "사이드바 접기")도 같이 기억한다. 기본은 펼침.

import 'package:flutter/foundation.dart';

import '../settings/app_settings.dart';

class SidebarTree extends ChangeNotifier {
  SidebarTree(this._store)
    : _expanded = _store.loadExpandedProjects(),
      _collapsed = _store.loadSidebarCollapsed(),
      _order = _store.loadProjectOrder();

  final SettingsStore _store;
  final Set<String> _expanded;
  bool _collapsed;

  /// 저장된 프로젝트 순서 (`project_order`).
  List<String> _order;

  /// 저장된 순서에 있는 것 먼저(그 순서), 없는 것은 들어온 순서대로 뒤에. 모르는 id는 무시한다.
  List<T> ordered<T>(List<T> items, String Function(T) idOf) {
    final rank = {for (var i = 0; i < _order.length; i++) _order[i]: i};
    final known = [
      for (final it in items)
        if (rank.containsKey(idOf(it))) it,
    ]..sort((a, b) => rank[idOf(a)]!.compareTo(rank[idOf(b)]!));
    return [
      ...known,
      for (final it in items)
        if (!rank.containsKey(idOf(it))) it,
    ];
  }

  /// [visibleIds](지금 화면 순서)에서 [id]를 빼서 [newIndex](뺀 뒤 기준)에 넣고 그 순서를 저장한다.
  void moveProject(List<String> visibleIds, String id, int newIndex) {
    final next = [...visibleIds];
    if (!next.remove(id)) return;
    next.insert(newIndex.clamp(0, next.length), id);
    _order = next;
    notifyListeners();
    saved = _store.saveProjectOrder(next);
  }

  /// 사이드바 전체를 접어 두었다 (상단 바 버튼).
  bool get collapsed => _collapsed;

  /// 사이드바 접기/펴기.
  void toggleCollapsed() {
    _collapsed = !_collapsed;
    notifyListeners();
    saved = _store.saveSidebarCollapsed(_collapsed);
  }

  /// 마지막 저장. 테스트가 파일을 읽기 전에 기다린다.
  @visibleForTesting
  Future<void> saved = Future.value();

  bool isExpanded(String projectId) => _expanded.contains(projectId);

  /// 펼친다. 이미 펼쳐져 있으면 아무것도 하지 않는다 (프로젝트 줄 누르기).
  void expand(String projectId) {
    if (_expanded.add(projectId)) _changed();
  }

  /// 펼침/접힘을 바꾼다 (꺾쇠).
  void toggle(String projectId) {
    if (!_expanded.remove(projectId)) _expanded.add(projectId);
    _changed();
  }

  int? _seenEpoch;
  Set<String> _seenIds = const {};

  /// 연결([epoch])마다 서버가 준 프로젝트 목록. 같은 연결에서 앞 목록에 있다가 빠진 id만 펼침·순서에서 뺀다
  /// (주인이 지워진 값). 다시 연결되면 다른 서버(다른 `PITWALL_HOME`)일 수 있어 처음 목록은 비교하지 않는다.
  void seeProjects(int epoch, Set<String> ids) {
    final before = _seenEpoch == epoch ? _seenIds : null;
    _seenEpoch = epoch;
    _seenIds = ids;
    if (before != null) _forgetProjects(before.difference(ids));
  }

  /// 펼침·순서에서 [gone]을 뺀다. 바뀐 것이 있을 때만 쓴다.
  void _forgetProjects(Set<String> gone) {
    if (gone.isEmpty) return;
    final expanded = _expanded.length;
    _expanded.removeAll(gone);
    final order = _order.where((id) => !gone.contains(id)).toList();
    final orderChanged = order.length != _order.length;
    if (expanded == _expanded.length && !orderChanged) return;
    final saves = <Future<void>>[];
    if (expanded != _expanded.length) saves.add(_store.saveExpandedProjects(_expanded));
    if (orderChanged) {
      _order = order;
      saves.add(_store.saveProjectOrder(order));
    }
    notifyListeners();
    saved = Future.wait(saves);
  }

  void _changed() {
    notifyListeners();
    saved = _store.saveExpandedProjects(_expanded);
  }
}
