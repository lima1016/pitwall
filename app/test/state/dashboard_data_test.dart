// 대시보드 세션 수: 웹 session.ts countByGroup과 같은 결과인지 (DESIGN.md 9장 M5.4).

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/dashboard_data.dart';

Session s(String id, Status status) => Session(
  id: id,
  projectId: 'p1',
  workspace: r'C:\git\app',
  branch: null,
  origin: const ObservedOrigin(),
  status: status,
  currentActivity: null,
  lastPrompt: null,
  pending: null,
  stale: false,
  startedAt: null,
  updatedAt: null,
);

void main() {
  test('countByGroup: 입력 대기·작업 중·완료 (웹 규칙)', () {
    final c = countByGroup([
      s('a', Status.needsPermission),
      s('b', Status.needsInput),
      s('c', Status.working),
      s('d', Status.starting),
      s('e', Status.idle),
      s('f', Status.ended),
      s('g', Status.failed),
      s('h', Status.stopped),
      s('i', Status.unknown),
    ]);
    expect((c.waiting, c.working, c.done), (2, 2, 2));
    expect(c.total, 6);
  });
}
