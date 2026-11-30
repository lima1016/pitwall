// 보드 상태 묶음 (DESIGN.md 8.1 "M6.0 UI 개편" 보드): 나를 기다림 / 작업 중 / 완료.

import '../api/types.dart';

enum StatusGroup { waiting, working, done }

/// 대기 = `needs_permission`/`needs_input`, 작업 중 = `working`/`starting`, 완료 = 그 밖 모두
/// (`idle`/`ended`/`failed`/`stopped`/모르는 상태. 화면에서는 상태 글자로 구분된다).
StatusGroup statusGroupOf(Status s) {
  if (s.isWaiting) return StatusGroup.waiting;
  if (s == Status.working || s == Status.starting) return StatusGroup.working;
  return StatusGroup.done;
}

/// 묶음 순서(대기 → 작업 중 → 완료)로 나눈다. 묶음 안 순서는 받은 순서(보드 순서) 그대로.
Map<StatusGroup, List<Session>> splitByStatus(Iterable<Session> sessions) {
  final out = {for (final g in StatusGroup.values) g: <Session>[]};
  for (final s in sessions) {
    out[statusGroupOf(s.status)]!.add(s);
  }
  return out;
}
