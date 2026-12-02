// 크게 보기 이동 규칙 (DESIGN.md 8장 "같은 프로젝트 탭", 8.1 "크게 보기 이동").
// 예전 웹의 `nextKey`, `sameProject`와 같은 규칙이다(웹은 2026-12-02 지움).

import '../api/types.dart';

/// `current`와 같은 프로젝트의 세션들 (미분류는 미분류끼리). 순서는 목록 그대로.
List<Session> sameProject(List<Session> list, Session current) =>
    list.where((s) => s.projectId == current.projectId).toList();

/// 대기 세션(`needs_permission`/`needs_input`)의 key. 답한 뒤 "다음 대기" 칩(`afterAnswer`)이 쓴다.
List<String> waitingKeys(List<Session> list) => [
  for (final s in list)
    if (s.status.isWaiting) s.key,
];

/// 목록에서 다음(1)/이전(-1) key. 지금 것이 목록에 없으면 처음(또는 끝)부터. 끝에서는 돌아간다.
String? nextKey(List<String> keys, String? current, int dir) {
  if (keys.isEmpty) return null;
  final i = current == null ? -1 : keys.indexOf(current);
  if (i == -1) return dir > 0 ? keys.first : keys.last;
  return keys[(i + dir + keys.length) % keys.length];
}
