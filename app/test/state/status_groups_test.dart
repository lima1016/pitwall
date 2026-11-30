// 보드 상태 묶음과 필터·보기 상태 (DESIGN.md 8.1 "M6.0 UI 개편" 보드).

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/status_groups.dart';

Session _s(String id, Status status) => Session(
  id: id,
  projectId: 'p1',
  workspace: 'w',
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
  test('상태 → 묶음: 대기 / 작업 중(working·starting) / 완료(그 밖 모두)', () {
    expect(statusGroupOf(Status.needsPermission), StatusGroup.waiting);
    expect(statusGroupOf(Status.needsInput), StatusGroup.waiting);
    expect(statusGroupOf(Status.working), StatusGroup.working);
    expect(statusGroupOf(Status.starting), StatusGroup.working);
    for (final s in [Status.idle, Status.ended, Status.failed, Status.stopped, Status.unknown]) {
      expect(statusGroupOf(s), StatusGroup.done, reason: s.name);
    }
  });

  test('나누기: 묶음 순서 고정, 안의 순서는 보드 순서, 빈 묶음도 키는 있다', () {
    final split = splitByStatus([
      _s('d1', Status.idle),
      _s('w1', Status.working),
      _s('p1', Status.needsPermission),
      _s('w2', Status.starting),
      _s('d2', Status.failed),
    ]);
    expect(split.keys, StatusGroup.values);
    expect(split[StatusGroup.waiting]!.map((s) => s.id), ['p1']);
    expect(split[StatusGroup.working]!.map((s) => s.id), ['w1', 'w2']);
    expect(split[StatusGroup.done]!.map((s) => s.id), ['d1', 'd2']);
    expect(splitByStatus(const [])[StatusGroup.waiting], isEmpty);
  });

  test('컨트롤러: 필터(전체/한 묶음)와 카드·목록 보기. 바뀔 때만 알린다', () {
    final c = BoardController(loadRuntime: () => const RuntimeMissing());
    addTearDown(c.dispose);
    var n = 0;
    c.addListener(() => n++);
    expect(c.boardGroup, isNull);
    expect(c.boardList, isFalse);
    c.setBoardGroup(StatusGroup.working);
    c.setBoardGroup(StatusGroup.working);
    expect(c.boardGroup, StatusGroup.working);
    c.setBoardList(true);
    c.setBoardList(true);
    expect(c.boardList, isTrue);
    c.setBoardGroup(null);
    expect(c.boardGroup, isNull);
    expect(n, 3);
  });
}
