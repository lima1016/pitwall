// 사이드바 트리·프로젝트 = 터미널·보드 묶음 규칙 (DESIGN.md 8.1 "사이드바 트리와 프로젝트 = 터미널").

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/project_nav.dart';

Session s(
  String id, {
  String? project = 'p1',
  Status status = Status.working,
  DateTime? updated,
  DateTime? started,
}) => Session(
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
  startedAt: started,
  updatedAt: updated,
);

DateTime t(int m) => DateTime.utc(2026, 11, 30, 9, m);

const projects = [
  ProjectSummary(id: 'p1', name: 'app', path: r'C:\git\app', sessionCount: 0, waitingCount: 0),
  ProjectSummary(id: 'p2', name: 'web', path: r'C:\git\web', sessionCount: 0, waitingCount: 0),
  ProjectSummary(id: 'p3', name: 'docs', path: r'C:\git\docs', sessionCount: 0, waitingCount: 0),
];

void main() {
  group('pickProjectSession', () {
    test('승인 대기가 입력 대기보다, 입력 대기가 작업 중보다 먼저 (최근 활동과 상관없이)', () {
      final list = [
        s('work', updated: t(30)),
        s('input', status: Status.needsInput, updated: t(20)),
        s('perm', status: Status.needsPermission, updated: t(1)),
      ];
      expect(pickProjectSession(list, 'p1')?.id, 'perm');
      expect(pickProjectSession(list.sublist(0, 2), 'p1')?.id, 'input');
    });

    test('대기가 없으면 가장 최근 활동(updated_at, 없으면 started_at). 같으면 목록 뒤쪽', () {
      expect(pickProjectSession([s('a', updated: t(5)), s('b', updated: t(9)), s('c', updated: t(7))], 'p1')?.id, 'b');
      expect(pickProjectSession([s('a', started: t(10)), s('b', updated: t(9))], 'p1')?.id, 'a');
      expect(pickProjectSession([s('a'), s('b')], 'p1')?.id, 'b', reason: '시각이 없으면 보드 순서의 뒤쪽');
      expect(pickProjectSession([s('a', updated: t(3)), s('b')], 'p1')?.id, 'a', reason: '시각이 있는 쪽이 더 최근');
    });

    test('같은 대기 종류끼리도 최근 활동 순', () {
      final list = [
        s('old', status: Status.needsInput, updated: t(1)),
        s('new', status: Status.needsInput, updated: t(8)),
      ];
      expect(pickProjectSession(list, 'p1')?.id, 'new');
    });

    test('다른 프로젝트·끝난 세션은 고르지 않는다. 살아 있는 세션이 없으면 null', () {
      final list = [
        s('other', project: 'p2', status: Status.needsPermission),
        s('ended', status: Status.ended, updated: t(50)),
        s('failed', status: Status.failed),
        s('stopped', status: Status.stopped),
      ];
      expect(pickProjectSession(list, 'p1'), isNull);
      expect(pickProjectSession([...list, s('idle', status: Status.idle)], 'p1')?.id, 'idle');
      expect(pickProjectSession(const [], 'p1'), isNull);
    });
  });

  test('projectSessions: 그 프로젝트 세션만 보드 순서 그대로', () {
    final list = [s('a'), s('b', project: 'p2'), s('c'), s('d', project: null)];
    expect(projectSessions(list, 'p1').map((x) => x.id), ['a', 'c']);
    expect(projectSessions(list, 'p9'), isEmpty);
  });

  group('groupByProject', () {
    test('등록된 프로젝트 순서로 묶고 세션 없는 프로젝트는 뺀다. 미분류와 모르는 프로젝트는 맨 뒤 한 묶음', () {
      final list = [
        s('u1', project: null),
        s('w1', project: 'p2'),
        s('a1'),
        s('x1', project: 'gone'),
        s('a2'),
      ];
      final groups = groupByProject(list, projects);
      expect(groups.map((g) => g.project?.id), ['p1', 'p2', null]);
      expect(groups[0].sessions.map((x) => x.id), ['a1', 'a2']);
      expect(groups[1].sessions.map((x) => x.id), ['w1']);
      expect(groups[2].sessions.map((x) => x.id), ['u1', 'x1'], reason: '보드 순서 그대로');
    });

    test('미분류가 없으면 미분류 묶음도 없다. 세션이 없으면 빈 목록', () {
      expect(groupByProject([s('a1')], projects).map((g) => g.project?.id), ['p1']);
      expect(groupByProject(const [], projects), isEmpty);
    });
  });
}
