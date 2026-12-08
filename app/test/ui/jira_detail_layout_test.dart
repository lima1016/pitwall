// Jira 오른쪽 상세 칸 A-1 모양 (#272): 머리 줄의 [브라우저로 열기]·[닫기], 값이 없는 속성은 빠짐,
// 설명의 제목·글머리 줄, 댓글은 이니셜 없이 이름만, 나를 부른 댓글은 `-hl`.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/jira_types.dart';

import '../state/jira_fake.dart';
import 'jira_workspace_view_test.dart' show pumpJira;

Finder inDetail(Finder f) => find.descendant(of: find.byKey(const ValueKey('jira-detail')), matching: f);

void main() {
  testWidgets('값이 없는 속성은 빼고, 있는 것만 보인다', (tester) async {
    final api = FakeWorkspaceApi()
      ..details['PW-1'] = const JiraIssueDetail(
        row: JiraIssueRow(
          key: 'PW-1',
          summary: '제목',
          status: JiraStatus(name: 'In Progress', category: JiraStatusCategory.inProgress),
          assignee: JiraUser(id: 'me', name: '나'),
        ),
        description: '',
        comments: [],
        commentTotal: 0,
      );
    await pumpJira(tester, api: api);
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-assignee')), findsOneWidget);
    for (final k in ['reporter', 'priority', 'due', 'epic']) {
      expect(find.byKey(ValueKey('jira-prop-$k')), findsNothing, reason: k);
    }
    expect(find.byKey(const ValueKey('jira-description')), findsNothing, reason: '설명이 없으면 상자도 없다');
    expect(find.byKey(const ValueKey('jira-open-browser')), findsOneWidget);
    expect(find.byKey(const ValueKey('jira-detail-close')), findsOneWidget);
  });

  testWidgets('머리 줄의 [브라우저로 열기]·[닫기]는 이슈 종류가 있어도 오른쪽 끝에 붙는다', (tester) async {
    await pumpJira(tester, api: FakeWorkspaceApi());
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    expect(find.text('Bug'), findsWidgets, reason: '이슈 종류(Flexible)가 머리 줄에 있다');
    final list = tester.getRect(find.byKey(const ValueKey('jira-detail')));
    final close = tester.getRect(find.byKey(const ValueKey('jira-detail-close')));
    final open = tester.getRect(find.byKey(const ValueKey('jira-open-browser')));
    expect(list.right - close.right, lessThanOrEqualTo(6.5), reason: '닫기는 칸 오른쪽 끝(6)');
    expect(close.left - open.right, lessThanOrEqualTo(1), reason: '두 아이콘은 붙어 있다');
  });

  testWidgets('있는 속성은 모두 보이고, 설명은 제목·글머리 줄로', (tester) async {
    final api = FakeWorkspaceApi()
      ..details['PW-1'] = JiraIssueDetail(
        row: JiraIssueRow(
          key: 'PW-1',
          summary: '제목',
          status: const JiraStatus(name: 'In Progress', category: JiraStatusCategory.inProgress),
          priority: const JiraNamed(id: '2', name: 'High'),
          assignee: const JiraUser(id: 'me', name: '나'),
          reporter: const JiraUser(id: 'kim', name: '김OO'),
          due: DateTime(2020),
          parent: const JiraParent(key: 'PW-100', summary: '인증 개편'),
        ),
        parent: const JiraParent(key: 'PW-100', summary: '인증 개편'),
        description: '## 할 일\n\n• 401 받으면 안내\n- 다시 로그인',
        comments: const [],
        commentTotal: 0,
      );
    await pumpJira(tester, api: api);
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    for (final k in ['reporter', 'priority', 'due', 'epic']) {
      expect(find.byKey(ValueKey('jira-prop-$k')), findsOneWidget, reason: k);
    }
    expect(inDetail(find.text('김OO')), findsOneWidget);
    expect(inDetail(find.text('할 일')), findsOneWidget, reason: '## 는 떼고 굵게');
    expect(inDetail(find.text('401 받으면 안내')), findsOneWidget);
    expect(inDetail(find.text('다시 로그인')), findsOneWidget);
    expect(inDetail(find.textContaining('##')), findsNothing);
  });

  testWidgets('댓글: 나를 부른 댓글은 -hl, 이니셜 원이 없다', (tester) async {
    final api = FakeWorkspaceApi()
      ..details['PW-1'] = detailOf(
        'PW-1',
        comments: [
          JiraComment(id: '1', author: const JiraUser(id: 'lee', name: 'Lee'), text: '첫 댓글', created: DateTime.now()),
          const JiraComment(id: '2', author: JiraUser(id: 'park', name: 'Park'), text: '@나 봐 주세요', mentionsMe: true),
        ],
      );
    await pumpJira(tester, api: api);
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-comment-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('jira-comment-2-hl')), findsOneWidget);
    expect(inDetail(find.text('L')), findsNothing, reason: '이니셜 없음');
    expect(inDetail(find.text('P')), findsNothing, reason: '이니셜 없음');
    expect(inDetail(find.text('김')), findsNothing, reason: '보고자 이니셜도 없음');
  });
}
