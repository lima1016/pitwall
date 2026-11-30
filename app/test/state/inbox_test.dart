// "나를 기다리는 세션" 인박스 정렬 (DESIGN.md 8.1 "M6.0 UI 개편" 사이드바).

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/inbox.dart';

Session _s(String id, Status status, {DateTime? at, String? project = 'p1'}) => Session(
  id: id,
  projectId: project,
  workspace: r'C:\git\app',
  branch: null,
  origin: const ObservedOrigin(),
  status: status,
  currentActivity: null,
  lastPrompt: null,
  pending: null,
  stale: false,
  startedAt: null,
  updatedAt: at,
);

void main() {
  final t0 = DateTime.utc(2026, 11, 30, 12);

  test('대기 세션만, 권한 요청 먼저, 같은 종류면 오래 기다린 것 먼저', () {
    final list = inboxSessions([
      _s('work', Status.working, at: t0),
      _s('input-old', Status.needsInput, at: t0),
      _s('perm-new', Status.needsPermission, at: t0.add(const Duration(minutes: 2))),
      _s('done', Status.idle, at: t0),
      _s('perm-old', Status.needsPermission, at: t0.add(const Duration(minutes: 1))),
      _s('input-new', Status.needsInput, at: t0.add(const Duration(minutes: 5))),
    ]);
    expect(list.map((s) => s.id), ['perm-old', 'perm-new', 'input-old', 'input-new']);
  });

  test('시각이 없으면 뒤로, 그래도 같으면 보드 순서. 거른 범위·프로젝트와 상관없다', () {
    final list = inboxSessions([
      _s('b-none', Status.needsInput, project: null),
      _s('a-none', Status.needsInput, project: 'p2'),
      _s('c-time', Status.needsInput, at: t0),
    ]);
    expect(list.map((s) => s.id), ['c-time', 'b-none', 'a-none']);
  });

  test('대기가 없으면 빈 목록', () {
    expect(inboxSessions([_s('w', Status.working)]), isEmpty);
    expect(inboxSessions(const []), isEmpty);
  });
}
