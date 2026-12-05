// 이슈 ↔ pitwall 세션 연결 (M6.5-J3, spec 2026-12-02-jira-easy §6).
// 앱이 이미 가진 세션 목록의 브랜치 이름만 본다 (Jira·서버 요청 0번).
// 브랜치 규칙은 J2 [worktree에서 시작]과 같다: `issue-<KEY>` 또는 `issue-<KEY>-<slug>`.

import '../api/types.dart';

/// 한 이슈의 세션: 가장 급한 세션 하나와 나머지 개수("+N").
class JiraSessionLink {
  const JiraSessionLink({required this.session, required this.extra});
  final Session session;
  final int extra;
}

final _branchKey = RegExp(r'^issue-([A-Za-z][A-Za-z0-9_]*-\d+)(?:-|$)', caseSensitive: false);

/// 브랜치 이름의 이슈 키(대문자). 규칙에 맞지 않으면 null.
/// Jira 칩이 세션 목록이 바뀔 때마다 (칩 수 × 세션 수)번 부르므로 브랜치별 결과를 기억한다(브랜치 이름은 몇 개 안 된다).
String? issueKeyOfBranch(String? branch) {
  if (branch == null || branch.isEmpty) return null;
  final hit = _keyOfBranch[branch];
  if (hit != null || _keyOfBranch.containsKey(branch)) return hit;
  if (_keyOfBranch.length >= _keyCacheMax) _keyOfBranch.remove(_keyOfBranch.keys.first);
  return _keyOfBranch[branch] = _branchKey.firstMatch(branch)?.group(1)?.toUpperCase();
}

final _keyOfBranch = <String, String?>{};
const _keyCacheMax = 512;

/// 급한 순서 (작을수록 급하다): 승인 대기 > 작업 중 > 준비됨 > 대기(입력 대기, 그다음 쉼) > 완료.
int _urgency(Status s) => switch (s) {
  Status.needsPermission => 0,
  Status.working => 1,
  Status.starting => 2,
  Status.needsInput => 3,
  Status.idle => 4,
  _ => 5,
};

/// [key] 이슈의 세션 연결. 없으면 null. 같은 급이면 앞에 있는 세션(보드 순서).
JiraSessionLink? jiraSessionLink(String key, Iterable<Session> sessions) {
  final k = key.toUpperCase();
  return _pick([
    for (final s in sessions)
      if (issueKeyOfBranch(s.branch) == k) s,
  ]);
}

/// 모든 세션을 한 번 훑어 이슈 키(대문자) → 연결. 목록·카드가 줄마다 다시 훑지 않게.
Map<String, JiraSessionLink> jiraSessionLinks(Iterable<Session> sessions) {
  final byKey = <String, List<Session>>{};
  for (final s in sessions) {
    final k = issueKeyOfBranch(s.branch);
    if (k != null) (byKey[k] ??= <Session>[]).add(s);
  }
  return {for (final MapEntry(:key, :value) in byKey.entries) key: _pick(value)!};
}

JiraSessionLink? _pick(List<Session> list) {
  if (list.isEmpty) return null;
  var best = list.first;
  for (final s in list.skip(1)) {
    if (_urgency(s.status) < _urgency(best.status)) best = s;
  }
  return JiraSessionLink(session: best, extra: list.length - 1);
}
