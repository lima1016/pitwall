// 프로젝트 단위 내비게이션 규칙 (DESIGN.md 8.1 "사이드바 트리와 프로젝트 = 터미널").
// 사이드바 트리, 프로젝트 줄 누르기(`BoardController.openProject`), 프로젝트별로 묶은 보드가 같이 쓴다.
// 화면을 모르는 순수 함수라 테스트가 쉽다.

import '../api/types.dart';

/// 그 프로젝트의 세션들. 순서는 목록(보드 순서) 그대로.
List<Session> projectSessions(List<Session> list, String projectId) =>
    list.where((s) => s.projectId == projectId).toList();

/// 프로젝트를 누르면 열 세션. 끝나지 않은 세션 중 ① 승인 대기 ② 입력 대기 ③ 나머지,
/// 같은 순위면 최근 활동(`updated_at`, 없으면 `started_at`)이 가장 늦은 것, 그래도 같으면 목록 뒤쪽.
/// 살아 있는 세션이 없으면 null (프로젝트 빈 화면).
Session? pickProjectSession(List<Session> list, String projectId) {
  Session? best;
  for (final s in list) {
    if (s.projectId != projectId || s.status.isFinished) continue;
    if (best == null || _compare(s, best) >= 0) best = s;
  }
  return best;
}

int _rank(Status s) => switch (s) {
  Status.needsPermission => 2,
  Status.needsInput => 1,
  _ => 0,
};

/// a가 b보다 앞서면 양수. 같으면 0 (호출하는 쪽이 목록 뒤쪽을 고른다).
int _compare(Session a, Session b) {
  final r = _rank(a.status) - _rank(b.status);
  if (r != 0) return r;
  final ta = a.updatedAt ?? a.startedAt, tb = b.updatedAt ?? b.startedAt;
  if (ta == null && tb == null) return 0;
  if (ta == null) return -1;
  if (tb == null) return 1;
  return ta.compareTo(tb);
}

/// "전체 세션" 보드의 한 묶음. `project`가 null이면 미분류(목록에 아직 없는 프로젝트 id 포함).
class BoardGroup {
  const BoardGroup(this.project, this.sessions);
  final ProjectSummary? project;
  final List<Session> sessions;
}

/// 등록된 프로젝트 순서로 묶는다. 세션 없는 프로젝트는 빼고, 미분류 묶음은 맨 뒤.
List<BoardGroup> groupByProject(List<Session> sessions, List<ProjectSummary> projects) {
  final known = {for (final p in projects) p.id};
  final groups = <BoardGroup>[
    for (final p in projects)
      if (projectSessions(sessions, p.id) case final list when list.isNotEmpty) BoardGroup(p, list),
  ];
  final rest = [
    for (final s in sessions)
      if (s.projectId == null || !known.contains(s.projectId)) s,
  ];
  if (rest.isNotEmpty) groups.add(BoardGroup(null, rest));
  return groups;
}
