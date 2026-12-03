// 사이드바 트리의 세션 그룹 나누기 (DESIGN.md 8.1 "세션 그룹"). 그리기와 상관없는 순수 함수만 둔다.

import '../api/types.dart';

/// 그룹 하나와 그 세션들. [group]이 null이면 "그룹 없음".
class GroupSection {
  const GroupSection(this.group, this.sessions);
  final SessionGroup? group;
  final List<Session> sessions;
}

/// [sessions](보드 순서)를 [groups](저장 순서)로 나눈다. 빈 그룹도 넣는다(옮겨 넣을 자리).
/// 맨 앞 "그룹 없음"(사이드바는 제목 줄 없이 그린다)은 그룹 없는 세션이 있을 때만이다. 모르는 그룹 id(그 사이 풀린 그룹)는 "그룹 없음"으로 본다.
/// 그룹이 하나도 없으면 빈 목록이다(사이드바는 예전 모양).
List<GroupSection> groupSessions(List<Session> sessions, List<SessionGroup> groups) {
  if (groups.isEmpty) return const [];
  final ids = {for (final g in groups) g.id};
  final loose = [
    for (final s in sessions)
      if (!ids.contains(s.group)) s,
  ];
  return [
    if (loose.isNotEmpty) GroupSection(null, loose),
    for (final g in groups)
      GroupSection(g, [
        for (final s in sessions)
          if (s.group == g.id) s,
      ]),
  ];
}
