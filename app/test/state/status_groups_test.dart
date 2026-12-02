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

Session _p(String id, String? project, Status status) => Session(
  id: id,
  projectId: project,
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
  group('프로젝트별 묶기', () {
    List<String> ids(ProjectGroup g) => [for (final s in g.sessions) s.id];

    test('대기 세션이 있는 프로젝트 먼저, 그다음 등록 순서, 미분류는 맨 끝. 안은 대기→작업 중→준비됨→완료', () {
      final groups = groupByProject([
        _p('u1', null, Status.needsInput),
        _p('a-done', 'a', Status.idle),
        _p('a-ready', 'a', Status.starting),
        _p('b-work', 'b', Status.working),
        _p('a-work', 'a', Status.working),
        _p('c-ask', 'c', Status.needsPermission),
        _p('c-done', 'c', Status.ended),
      ], ['a', 'b', 'c']);
      expect([for (final g in groups) g.projectId], ['c', 'a', 'b', null]);
      expect(ids(groups[0]), ['c-ask', 'c-done']);
      expect(ids(groups[1]), ['a-work', 'a-ready', 'a-done']);
      expect(groups[0].waiting, 1);
      expect(groups[3].waiting, 1, reason: '미분류는 대기가 있어도 맨 끝');
    });

    test('등록 목록에 없는 프로젝트는 등록된 것 뒤, 처음 나온 순서. 빈 입력은 빈 목록', () {
      final groups = groupByProject([_p('x', 'z', Status.idle), _p('y', 'a', Status.idle), _p('w', 'q', Status.idle)], ['a']);
      expect([for (final g in groups) g.projectId], ['a', 'z', 'q']);
      expect(groupByProject(const [], ['a']), isEmpty);
    });
  });

  test('상태 → 묶음: 대기 / 작업 중(working) / 준비됨(starting) / 완료(그 밖 모두)', () {
    expect(statusGroupOf(Status.needsPermission), StatusGroup.waiting);
    expect(statusGroupOf(Status.needsInput), StatusGroup.waiting);
    expect(statusGroupOf(Status.working), StatusGroup.working);
    expect(statusGroupOf(Status.starting), StatusGroup.ready);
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
    expect(split.keys, [StatusGroup.waiting, StatusGroup.working, StatusGroup.ready, StatusGroup.done]);
    expect(split[StatusGroup.waiting]!.map((s) => s.id), ['p1']);
    expect(split[StatusGroup.working]!.map((s) => s.id), ['w1']);
    expect(split[StatusGroup.ready]!.map((s) => s.id), ['w2']);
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
