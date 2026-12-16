// "나를 기다리는 세션" 인박스 정렬.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/inbox.dart';

Session _s(String id, Status status, {DateTime? at, DateTime? since, String? project = 'p1'}) => Session(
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
  statusSince: since,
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

  test('대기 시작(status_since)이 있으면 그것으로 고른다. updated_at은 하위 에이전트 이벤트로도 움직인다', () {
    final list = inboxSessions([
      _s('later', Status.needsPermission, at: t0, since: t0),
      _s('earlier', Status.needsPermission, at: t0.add(const Duration(minutes: 5)), since: t0.subtract(const Duration(minutes: 3))),
    ]);
    expect(list.map((s) => s.id), ['earlier', 'later']);
  });

  test('대기가 없으면 빈 목록', () {
    expect(inboxSessions([_s('w', Status.working)]), isEmpty);
    expect(inboxSessions(const []), isEmpty);
  });
}
