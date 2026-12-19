// 보드 데이터(프로젝트, 세션)와 이벤트 적용. 네트워크를 모르는 순수 상태라 테스트가 쉽다.

import '../api/types.dart';

/// 사이드바에서 고른 범위.
sealed class BoardFilter {
  const BoardFilter();
  bool matches(Session s);
}

class AllFilter extends BoardFilter {
  const AllFilter();
  @override
  bool matches(Session s) => true;
  @override
  bool operator ==(Object other) => other is AllFilter;
  @override
  int get hashCode => 1;
}

/// project_id가 null인 세션.
class UnclassifiedFilter extends BoardFilter {
  const UnclassifiedFilter();
  @override
  bool matches(Session s) => s.projectId == null;
  @override
  bool operator ==(Object other) => other is UnclassifiedFilter;
  @override
  int get hashCode => 2;
}

class ProjectFilter extends BoardFilter {
  const ProjectFilter(this.projectId);
  final String projectId;
  @override
  bool matches(Session s) => s.projectId == projectId;
  @override
  bool operator ==(Object other) => other is ProjectFilter && other.projectId == projectId;
  @override
  int get hashCode => projectId.hashCode;
}

/// 범위 하나의 세션 개수. `live`는 끝나지 않은 세션.
class Counts {
  const Counts({required this.live, required this.waiting, required this.finished});
  final int live;
  final int waiting;
  final int finished;
}

/// 화면 뼈대(사이드바·상단 바)에 보이는 것은 그대로이고 활동 글자(`current_activity`,
/// `last_prompt`, `updated_at`)만 바뀐 갱신인지.
/// hook은 도구를 쓸 때마다 오므로 작업 중 갱신은 대부분 이것이다. 대기 중인 세션은
/// 인박스가 `updated_at`을 보이므로 가리지 않는다.
bool onlyActivityChanged(Session before, Session after) =>
    before.id == after.id &&
    before.key == after.key &&
    before.origin.runtimeType == after.origin.runtimeType &&
    before.projectId == after.projectId &&
    before.workspace == after.workspace &&
    before.branch == after.branch &&
    before.status == after.status &&
    !before.status.isWaiting &&
    before.stale == after.stale &&
    before.startedAt == after.startedAt &&
    // 이름·그룹은 사이드바 트리와 탭에 보인다 (8.1 "탭 이름 바꾸기", "세션 그룹").
    before.customName == after.customName &&
    before.group == after.group &&
    before.team == after.team &&
    // 답 한 줄은 사이드바 툴팁에 보인다. 쉬는 중에 Stop이 또 오면 이것만 바뀐다.
    before.lastReply == after.lastReply &&
    before.pending.runtimeType == after.pending.runtimeType;

class BoardState {
  List<ProjectSummary> _projects = const [];
  final Map<String, Session> _byId = {};
  List<Session>? _sorted;

  // 그랑프리 화면에서만 배정한다. 순위·필터·재연결이 바뀌어도 같은 세션은 번호를 유지한다.
  Map<String, int> _numbers = {};
  int _nextNumber = 1;
  bool _numbersCurrent = false;

  int raceNumber(Session session) {
    if (!_numbersCurrent) {
      _numbers = {for (final s in sessions) s.key: _numbers[s.key] ?? _nextNumber++};
      _numbersCurrent = true;
    }
    return _numbers[session.key] ??= _nextNumber++;
  }

  /// key(owned는 tag, observed는 id) → 세션. 목록이 바뀌면 버리고 다시 만든다.
  Map<String, Session>? _byKey;

  /// 프로젝트 id → 그 프로젝트 세션(시작 순). 사이드바가 프로젝트마다 전체 세션을 훑지 않게 한 번에 나눈다.
  Map<String, List<Session>>? _byProject;

  void _changed() {
    _sorted = null;
    _numbersCurrent = false;
    _byKey = null;
    _byProject = null;
  }

  /// [projectId] 프로젝트의 세션(시작 순). 목록이 바뀔 때까지 같은 목록을 돌려준다.
  List<Session> sessionsOf(String projectId) => (_byProject ??= _groupByProject())[projectId] ?? const [];

  Map<String, List<Session>> _groupByProject() {
    final out = <String, List<Session>>{};
    for (final s in sessions) {
      final id = s.projectId;
      if (id != null) (out[id] ??= []).add(s);
    }
    return out;
  }

  List<ProjectSummary> get projects => _projects;

  /// 시작 시각 순(없으면 뒤), 같으면 id 순. 카드 자리가 갱신마다 흔들리지 않게 한다.
  List<Session> get sessions => _sorted ??= _byId.values.toList()..sort(_compare);

  static int _compare(Session a, Session b) {
    final sa = a.startedAt, sb = b.startedAt;
    if (sa != null && sb != null) {
      final c = sa.compareTo(sb);
      if (c != 0) return c;
    } else if (sa != null) {
      return -1;
    } else if (sb != null) {
      return 1;
    }
    return a.id.compareTo(b.id);
  }

  /// REST로 받은 목록으로 통째로 바꾼다 (연결·재연결 때).
  void replace(List<ProjectSummary> projects, List<Session> sessions) {
    _projects = List.unmodifiable(projects);
    _byId.clear();
    for (final s in sessions) {
      _upsert(s);
    }
    _changed();
  }

  /// 세션만 통째로 바꾼다 (프로젝트는 그대로). `/ws` 세션 스냅샷이 끝났을 때.
  void replaceSessions(Iterable<Session> sessions) {
    _byId.clear();
    for (final s in sessions) {
      _upsert(s);
    }
    _changed();
  }

  void setProjects(List<ProjectSummary> projects) => _projects = List.unmodifiable(projects);

  /// 이벤트 하나를 적용한다. 화면이 바뀌어야 하면 true.
  bool apply(BoardEvent e) {
    switch (e) {
      case SessionUpserted(:final session):
        _upsert(session);
        _changed();
        return true;
      case SessionRemoved(:final sessionId):
        final removed = _byId.remove(sessionId) != null;
        if (removed) _changed();
        return removed;
      case IgnoredEvent() ||
          PtyOutputEvent() ||
          PtyInputFailed() ||
          ReviewInputResult() ||
          MemoryChanged() ||
          JiraNoticeEvent() ||
          JiraUnreadEvent() ||
          TeamUpserted() ||
          TeamRemoved() ||
          TeamMessageEvent() ||
          TeamPausedEvent() ||
          BoardSnapshotBegin() ||
          BoardSnapshotEnd():
        return false;
    }
  }

  void _upsert(Session s) {
    // owned 세션은 첫 hook에서 id가 바뀐다. 같은 tag의 옛 항목은 새 항목이 대신한다 (DESIGN.md 4.5).
    if (s.origin case OwnedOrigin(:final tag)) {
      _byId.removeWhere((id, old) => id != s.id && old.origin is OwnedOrigin && old.key == tag);
    }
    _byId[s.id] = s;
  }

  Session? byKey(String? key) {
    if (key == null) return null;
    final index = _byKey ??= () {
      final m = <String, Session>{};
      for (final s in _byId.values) {
        m.putIfAbsent(s.key, () => s);
      }
      return m;
    }();
    return index[key];
  }

  Session? byId(String id) => _byId[id];

  /// 프로젝트 목록에 없는 project_id. 프로젝트 이벤트가 없어서 목록을 다시 받아야 한다.
  Set<String> get unknownProjectIds {
    final known = {for (final p in _projects) p.id};
    return {
      for (final s in _byId.values)
        if (s.projectId != null && !known.contains(s.projectId)) s.projectId!,
    };
  }

  bool get hasUnclassified => _byId.values.any((s) => s.projectId == null);

  String? projectName(String? id) {
    if (id == null) return null;
    for (final p in _projects) {
      if (p.id == id) return p.name;
    }
    return null;
  }

  List<Session> filtered(BoardFilter f) => sessions.where(f.matches).toList();

  Counts counts(BoardFilter f) {
    var live = 0, waiting = 0, finished = 0;
    final Iterable<Session> pool = f is ProjectFilter ? sessionsOf(f.projectId) : _byId.values;
    for (final s in pool) {
      if (!f.matches(s)) continue;
      if (s.status.isFinished) {
        finished++;
      } else {
        live++;
        if (s.status.isWaiting) waiting++;
      }
    }
    return Counts(live: live, waiting: waiting, finished: finished);
  }
}
