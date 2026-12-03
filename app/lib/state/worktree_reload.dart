// worktree 패널 다시 읽기 대상 (DESIGN.md M6.1 "모든 프로젝트 보기").
// 세션이 생기거나 없어질 때 모든 프로젝트의 git을 다시 읽지 않고, 작업 폴더 모음이 바뀐 프로젝트만 읽는다.

/// 프로젝트별 작업 폴더 모음이 [before]에서 [now]로 바뀐 프로젝트. 한쪽에만 있는 프로젝트도 바뀐 것이다.
Set<String> changedProjects(Map<String, Set<String>> before, Map<String, Set<String>> now) => {
  for (final id in {...before.keys, ...now.keys})
    if (!_sameSet(before[id] ?? const {}, now[id] ?? const {})) id,
};

bool _sameSet(Set<String> a, Set<String> b) => a.length == b.length && a.containsAll(b);
