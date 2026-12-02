// 이슈 ↔ pitwall 세션 연결 (spec 2026-12-02-jira-easy §6). 요청 0번, 브랜치 이름만 본다.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/jira_session_link.dart';

Session _s(String id, String? branch, Status status) => Session(
  id: id,
  projectId: 'p1',
  workspace: 'w',
  branch: branch,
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
  test('issue-<KEY> 또는 issue-<KEY>-… 브랜치만, 키는 대소문자를 가리지 않는다', () {
    final sessions = [
      _s('a', 'issue-PW-1-login-fix', Status.idle),
      _s('b', 'issue-pw-1', Status.ended),
      _s('c', 'issue-PW-12-other', Status.working),
      _s('d', 'feature/issue-PW-1', Status.working),
      _s('e', null, Status.working),
      _s('f', 'main', Status.working),
    ];
    final link = jiraSessionLink('PW-1', sessions)!;
    expect(link.session.id, 'a');
    expect(link.extra, 1);
    expect(jiraSessionLink('pw-12', sessions)!.session.id, 'c');
    expect(jiraSessionLink('PW-2', sessions), isNull);
  });

  test('가장 급한 상태 하나: 승인 대기 > 작업 중 > 준비됨 > 대기 > 완료', () {
    final order = [
      Status.ended,
      Status.idle,
      Status.needsInput,
      Status.starting,
      Status.working,
      Status.needsPermission,
    ];
    for (var i = 0; i < order.length; i++) {
      final sessions = [for (var j = 0; j <= i; j++) _s('s$j', 'issue-PW-1-x$j', order[j])];
      final link = jiraSessionLink('PW-1', sessions)!;
      expect(link.session.status, order[i], reason: '${order[i]}');
      expect(link.extra, i);
    }
  });

  test('같은 급이면 앞에 있는 세션(보드 순서)', () {
    final link = jiraSessionLink('PW-1', [
      _s('a', 'issue-PW-1', Status.working),
      _s('b', 'issue-PW-1-x', Status.working),
    ])!;
    expect((link.session.id, link.extra), ('a', 1));
  });

  test('여러 이슈를 한 번에: 키(대문자) → 연결', () {
    final map = jiraSessionLinks([
      _s('a', 'issue-pw-1-a', Status.idle),
      _s('b', 'issue-PW-1-b', Status.needsPermission),
      _s('c', 'issue-OPS-7', Status.working),
      _s('d', 'main', Status.working),
    ]);
    expect(map.keys.toSet(), {'PW-1', 'OPS-7'});
    expect((map['PW-1']!.session.id, map['PW-1']!.extra), ('b', 1));
    expect(issueKeyOfBranch('issue-ops-7'), 'OPS-7');
    expect(issueKeyOfBranch('issue-'), isNull);
  });
}
