// "나를 기다리는 세션" 인박스. 사이드바 목록과 상단 바 인박스 버튼이 같이 쓴다.

import '../api/types.dart';

/// 대기(`needs_permission`/`needs_input`) 세션을 인박스 순서로. 거른 범위와 상관없이 전체에서 고른다.
/// 권한 요청 먼저(시간이 지나면 터미널로 넘어가 더 급하다), 같은 종류면 오래 기다린 것(`status_since`, 옛 서버면
/// `updated_at`이 이른 것, 없으면 뒤), 그래도 같으면 보드 순서.
List<Session> inboxSessions(List<Session> sessions) {
  final picked = [
    for (final (i, s) in sessions.indexed)
      if (s.status.isWaiting) (i, s),
  ];
  picked.sort((a, b) {
    final kind = _rank(a.$2).compareTo(_rank(b.$2));
    if (kind != 0) return kind;
    final ta = waitingSince(a.$2), tb = waitingSince(b.$2);
    if (ta != null && tb != null && ta != tb) return ta.compareTo(tb);
    if (ta != null && tb == null) return -1;
    if (ta == null && tb != null) return 1;
    return a.$1.compareTo(b.$1);
  });
  return [for (final (_, s) in picked) s];
}

/// 지금 상태가 된 시각. 옛 서버(`status_since` 없음)면 `updated_at`.
DateTime? waitingSince(Session s) => s.statusSince ?? s.updatedAt;

int _rank(Session s) => s.status == Status.needsPermission ? 0 : 1;
