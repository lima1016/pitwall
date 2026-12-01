// 사이드바 트리의 펼침 상태 (DESIGN.md 8.1 "사이드바 트리와 프로젝트 = 터미널" 펼침).
// 펼친 프로젝트 id만 기억하고 바뀔 때마다 앱 설정 파일(`sidebar_expanded`)에 저장한다. 기본은 접힘.
// 사이드바 전체 접기(`sidebar_collapsed`, 8.1 "사이드바 접기")도 같이 기억한다. 기본은 펼침.

import 'package:flutter/foundation.dart';

import '../settings/app_settings.dart';

class SidebarTree extends ChangeNotifier {
  SidebarTree(this._store) : _expanded = _store.loadExpandedProjects(), _collapsed = _store.loadSidebarCollapsed();

  final SettingsStore _store;
  final Set<String> _expanded;
  bool _collapsed;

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

  void _changed() {
    notifyListeners();
    saved = _store.saveExpandedProjects(_expanded);
  }
}
