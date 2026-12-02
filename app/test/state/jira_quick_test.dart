// 빠른 보기 칩 → JQL 조각, 멈춤 조건 (spec 2026-12-02-jira-easy §4·§5).

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/state/jira_query.dart';

void main() {
  group('멈춤 조건', () {
    test('플래그 필드와 상태를 OR로 묶고 괄호로 싼다', () {
      expect(stalledClause('customfield_10021', ['10001', '10002']), '(cf[10021] is not EMPTY OR status in (10001, 10002))');
    });

    test('하나만 있으면 그것만', () {
      expect(stalledClause('customfield_10021', const []), 'cf[10021] is not EMPTY');
      expect(stalledClause(null, ['3']), 'status in (3)');
    });

    test('둘 다 없으면 null. 숫자가 아닌 id는 버린다', () {
      expect(stalledClause(null, const []), isNull);
      expect(stalledClause('summary', ['abc', '1) OR (x']), isNull);
      expect(stalledClause('', ['7', 'x']), 'status in (7)');
    });
  });

  group('빠른 보기 칩', () {
    test('칩마다 JQL 조각', () {
      expect(JiraQuick.overdue.clause(), 'duedate < now() AND statusCategory != Done');
      expect(JiraQuick.stale.clause(), 'statusCategory = "In Progress" AND updated < -14d');
      expect(JiraQuick.sprint.clause(), 'sprint in openSprints()');
      expect(JiraQuick.unassigned.clause(), 'assignee is EMPTY');
      expect(JiraQuick.recent.clause(), 'issuekey in issueHistory()');
      expect(JiraQuick.stalled.clause(stalled: 'status in (3)'), 'status in (3)');
      expect(JiraQuick.stalled.clause(), isNull, reason: '멈춤 조건이 없으면 칩을 쓸 수 없다');
    });

    test('켠 칩을 AND로 붙이고 정렬은 맨 뒤에 둔다', () {
      final base = buildJql(JiraBase.assigned, JiraChips.none);
      expect(withQuick(base, {JiraQuick.unassigned, JiraQuick.overdue}),
          'assignee = currentUser() AND statusCategory != Done AND duedate < now() AND statusCategory != Done '
          'AND assignee is EMPTY ORDER BY updated DESC');
    });

    test('칩이 없으면 그대로, OR이 든 앞 조건은 괄호로 싼다', () {
      expect(withQuick('project = A ORDER BY created DESC', const {}), 'project = A ORDER BY created DESC');
      expect(withQuick('project = A OR project = B', {JiraQuick.sprint}),
          '(project = A OR project = B) AND sprint in openSprints()');
    });

    test('멈춘 이슈 칩은 조건이 없으면 빠지고, 있으면 괄호째 붙는다', () {
      expect(withQuick('project = A', {JiraQuick.stalled}), 'project = A');
      expect(withQuick('project = A', {JiraQuick.stalled}, stalled: '(cf[1] is not EMPTY OR status in (3))'),
          'project = A AND (cf[1] is not EMPTY OR status in (3))');
    });

    test('앞 조건이 비어 있으면 칩만', () {
      expect(withQuick('', {JiraQuick.recent}), 'issuekey in issueHistory()');
      expect(withQuick('ORDER BY rank', {JiraQuick.recent}), 'issuekey in issueHistory() ORDER BY rank');
    });
  });
}
