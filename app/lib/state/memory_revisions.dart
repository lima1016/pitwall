// 프로젝트별 `memory.changed` 번호 (DESIGN.md 8.1 "M5.5 메모리/Git 패널").
// 열린 메모리 패널이 자기 프로젝트 번호가 바뀌면 목록을 다시 읽는다. 내용·해시는 담지 않는다.

import 'package:flutter/foundation.dart';

class MemoryRevisions extends ChangeNotifier {
  final _byProject = <String, int>{};
  int _all = 0;
  bool _disposed = false;

  /// 이 프로젝트의 지금 번호. 값 자체는 의미가 없고 바뀌었는지만 본다.
  int of(String projectId) => _all + (_byProject[projectId] ?? 0);

  /// `memory.changed { project_id }`
  void bump(String projectId) {
    _byProject[projectId] = (_byProject[projectId] ?? 0) + 1;
    _notify();
  }

  /// `/ws`가 다시 열렸다: 끊긴 사이 이벤트를 놓쳤을 수 있어 모든 프로젝트를 다시 읽게 한다.
  void bumpAll() {
    _all++;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
