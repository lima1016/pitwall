// Jira 왼쪽 메뉴 이름 (2026-12-03, 사용자 "내 담당… 별로", "맡은 일·올린 일 진짜 별로"): 내 이슈 아래 담당·등록·멘션·지켜보기, 저장한 필터.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/i18n/en.dart';
import 'package:pitwall_app/i18n/ko.dart';

import 'jira_workspace_view_test.dart' show pumpJira;

void main() {
  testWidgets('왼쪽 메뉴: 내 이슈 아래 담당·등록·멘션·지켜보기, 아이콘과 개수, 저장한 필터', (tester) async {
    await pumpJira(tester, mine: false);
    expect(ko.jiraMineAssigned, '담당');
    expect(ko.jiraMineReported, '등록');
    expect((ko.jiraMwInProgress, ko.jiraMwWaiting, ko.jiraMwNext), ('진행 중', '확인 필요', '할 일'));
    expect((ko.jiraTeamPick, ko.jiraTeamRemove), ('보드', '빼기'));
    expect(ko.jiraMineMentioned, '멘션');
    expect(ko.jiraMineWatching, '지켜보기');
    expect(ko.jiraSaveView, '＋ 필터 저장');
    expect(ko.jiraSavedViews, '저장한 필터');
    expect(en.jiraMineAssigned, 'Assigned');
    expect(en.jiraMineMentioned, 'Mentions');
    for (final m in ['assigned', 'reported', 'mentioned', 'watching']) {
      final item = find.byKey(ValueKey('jira-nav-mine-$m'));
      expect(find.descendant(of: item, matching: find.byType(Icon)), findsOneWidget, reason: m);
    }
    expect(find.descendant(of: find.byKey(const ValueKey('jira-nav-mine-assigned')), matching: find.text('12')), findsOneWidget);
    expect(find.text(ko.jiraMyIssues.toUpperCase()), findsOneWidget);
    expect(find.text(ko.jiraSavedViews.toUpperCase()), findsOneWidget);
    expect(find.text('내 담당'), findsNothing);
    expect(find.text('맡은 일'), findsNothing);
    expect(find.text('+ 지금 보기를 저장'), findsNothing);
  });

  testWidgets('필터 저장 창 제목은 "필터 저장"', (tester) async {
    await pumpJira(tester);
    await tester.tap(find.byKey(const ValueKey('jira-nav-save-view')));
    await tester.pumpAndSettle();
    expect(find.text(ko.jiraSaveViewTitle), findsOneWidget);
    expect(ko.jiraSaveViewTitle, '필터 저장');
  });
}
