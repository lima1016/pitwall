// 빠른 보기 칩 → JQL 조각, 멈춤 조건 (spec 2026-12-02-jira-easy §4·§5).

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/jira_types.dart';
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

  group('에픽별 묶기', () {
    JiraIssueRow r(String key, [String? epic]) => JiraIssueRow(
      key: key,
      summary: key,
      status: const JiraStatus(name: 'To Do', category: JiraStatusCategory.todo),
      parent: epic == null ? null : JiraParent(key: epic, summary: '$epic 제목'),
    );

    test('처음 나온 에픽 순서로 묶고 에픽 없는 줄은 맨 뒤', () {
      final g = groupByEpic([r('A-1', 'E-2'), r('A-2'), r('A-3', 'E-1'), r('A-4', 'E-2')]);
      expect(g.map((x) => x.epic?.key), ['E-2', 'E-1', null]);
      expect(g.map((x) => x.rows), [
        [0, 3],
        [2],
        [1],
      ]);
      expect(g.first.epic?.summary, 'E-2 제목');
    });

    test('에픽이 하나도 없으면 "에픽 없음" 한 묶음, 빈 목록이면 없음', () {
      expect(groupByEpic([r('A-1')]).single.epic, isNull);
      expect(groupByEpic(const []), isEmpty);
    });
  });

  group('팀 현황 → 목록 조건', () {
    test('숫자 칸마다 조건, 멈춤은 사이트 조건, 없으면 null', () {
      expect(teamTileCondition('overdue'), 'duedate < now() AND statusCategory != Done');
      expect(teamTileCondition('unassigned'), 'assignee is EMPTY AND statusCategory != Done');
      expect(teamTileCondition('stale'), 'statusCategory = "In Progress" AND updated < -14d');
      expect(teamTileCondition('stalled', stalled: '(cf[1] is not EMPTY OR status in (3))'), '(cf[1] is not EMPTY OR status in (3))');
      expect(teamTileCondition('stalled'), isNull);
      expect(teamTileCondition('progress'), isNull);
    });

    test('팀원은 id를 따옴표로 싸고 이스케이프한다', () {
      expect(teamPersonCondition('557058:abc'), 'assignee = "557058:abc"');
      expect(teamPersonCondition('a"b'), r'assignee = "a\"b"');
    });
  });

  group('조건 붙이기', () {
    test('범위 JQL을 괄호로 싸고 조건을 AND로 붙인다', () {
      expect(andJql('filter = 1 AND (statusCategory != Done OR resolved >= -14d)', 'assignee is EMPTY'),
          '(filter = 1 AND (statusCategory != Done OR resolved >= -14d)) AND assignee is EMPTY');
      expect(andJql('sprint = 7', null), 'sprint = 7');
      expect(andJql('sprint = 7', 'assignee = ${jqlString('a"b')}'), r'(sprint = 7) AND assignee = "a\"b"');
    });
  });
}
