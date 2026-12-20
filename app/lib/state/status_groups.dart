// 보드 상태 묶: 나를 기다림 / 작업 중 / 준비됨 / 완료.

import '../api/types.dart';

enum StatusGroup { waiting, working, ready, done }

/// 대기 = `needs_permission`/`needs_input`, 작업 중 = `working`, 준비됨 = `starting`(첫 지시를 기다림),
/// 완료 = 그 밖 모두 (`idle`/`ended`/`failed`/`stopped`/모르는 상태. 화면에서는 상태 글자로 구분된다).
StatusGroup statusGroupOf(Status s) {
  if (s.isWaiting) return StatusGroup.waiting;
  if (s == Status.working) return StatusGroup.working;
  if (s == Status.starting) return StatusGroup.ready;
  return StatusGroup.done;
}

/// 보드의 프로젝트 묶음 하나. [projectId]가 null이면 미분류.
class ProjectGroup {
  const ProjectGroup({required this.projectId, required this.sessions});
  final String? projectId;

  /// 받은 순서(보드 순서, 시작 순) 그대로. 상태로 다시 늘어놓지 않는다: 누르려던 카드가 밀리지 않게(herdr 기본).
  final List<Session> sessions;
}

/// 프로젝트별로 묶는다. [projectOrder](등록 순서) 순, 상태와 관계없이 고정.
/// 목록에 없는 프로젝트 id는 등록된 것 뒤에 처음 나온 순서로. 미분류는 맨 끝. 빈 묶음은 만들지 않는다.
List<ProjectGroup> groupByProject(Iterable<Session> sessions, List<String> projectOrder) {
  final byProject = <String?, List<Session>>{};
  for (final s in sessions) {
    (byProject[s.projectId] ??= <Session>[]).add(s);
  }
  final rank = {for (var i = 0; i < projectOrder.length; i++) projectOrder[i]: i};
  final seen = [...byProject.keys];
  int order(String? id) => id == null ? 1 << 30 : rank[id] ?? projectOrder.length + seen.indexOf(id);
  return [
    for (final MapEntry(key: id, value: list) in byProject.entries) ProjectGroup(projectId: id, sessions: list),
  ]..sort((a, b) => order(a.projectId).compareTo(order(b.projectId)));
}

/// 묶음 순서(대기 → 작업 중 → 준비됨 → 완료)로 나눈다. 묶음 안 순서는 받은 순서(보드 순서) 그대로.
Map<StatusGroup, List<Session>> splitByStatus(Iterable<Session> sessions) {
  final out = {for (final g in StatusGroup.values) g: <Session>[]};
  for (final s in sessions) {
    out[statusGroupOf(s.status)]!.add(s);
  }
  return out;
}
