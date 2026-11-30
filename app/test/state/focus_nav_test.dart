// 크게 보기 이동 규칙 (DESIGN.md 8장 "같은 프로젝트 탭", 8.1 "크게 보기 이동"). 웹 shortcuts.ts nextKey·session.ts sameProject와 같다.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/focus_nav.dart';

Session s(String id, {String? project = 'p1', Status status = Status.working}) => Session(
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
  updatedAt: null,
);

void main() {
  group('nextKey', () {
    test('다음/이전, 끝에서 돌아간다', () {
      const keys = ['a', 'b', 'c'];
      expect(nextKey(keys, 'a', 1), 'b');
      expect(nextKey(keys, 'c', 1), 'a');
      expect(nextKey(keys, 'a', -1), 'c');
    });
    test('지금 것이 목록에 없으면 처음(다음)이나 끝(이전)부터', () {
      const keys = ['a', 'b'];
      expect(nextKey(keys, 'x', 1), 'a');
      expect(nextKey(keys, null, -1), 'b');
    });
    test('빈 목록은 null', () => expect(nextKey(const [], 'a', 1), isNull));
  });

  test('sameProject: 같은 project_id만, 미분류는 미분류끼리, 순서 유지', () {
    final list = [s('1'), s('2', project: 'p2'), s('3'), s('4', project: null), s('5', project: null)];
    expect(sameProject(list, list[0]).map((x) => x.id), ['1', '3']);
    expect(sameProject(list, list[3]).map((x) => x.id), ['4', '5']);
  });

  test('waitingKeys: 대기 상태 세션만', () {
    final list = [
      s('1'),
      s('2', status: Status.needsPermission),
      s('3', status: Status.needsInput, project: 'p2'),
      s('4', status: Status.idle),
    ];
    expect(waitingKeys(list), ['2', '3']);
  });
}
