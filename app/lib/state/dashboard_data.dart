// 대시보드 세션 수. 웹 session.ts `countByGroup`에서 왔고, 준비됨(`starting`)만 따로 센다 (DESIGN.md 9장 M5.4, M6.9, 13장 2026-12-02).
// 위젯을 모르는 순수 함수라 테스트가 쉽다.

import '../api/types.dart';

/// 상단 바·대시보드의 세션 분류 (웹 `countByGroup`). 실패·중지는 어디에도 세지 않는다.
/// 준비됨(`starting`)은 작업 중과 따로 센다 (DESIGN.md 13장 2026-12-02).
class GroupCounts {
  const GroupCounts({required this.waiting, required this.working, required this.ready, required this.done});
  final int waiting;
  final int working;
  final int ready;
  final int done;
  int get total => waiting + working + ready + done;
}

GroupCounts countByGroup(Iterable<Session> list) {
  var waiting = 0, working = 0, ready = 0, done = 0;
  for (final s in list) {
    switch (s.status) {
      case Status.needsPermission || Status.needsInput:
        waiting++;
      case Status.working:
        working++;
      case Status.starting:
        ready++;
      case Status.idle || Status.ended:
        done++;
      default:
    }
  }
  return GroupCounts(waiting: waiting, working: working, ready: ready, done: done);
}
