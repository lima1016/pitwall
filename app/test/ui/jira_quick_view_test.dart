// 빠른 보기 칩 줄과 목록의 "pitwall 세션" 칸 (M6.5-J3, spec 2026-12-02-jira-easy §4·§6).

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/jira_types.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';

import '../state/jira_fake.dart';
import 'jira_my_work_view_test.dart' show FakeSessions, sess;
import 'jira_list_header_test.dart' show openFilter;
import 'jira_workspace_view_test.dart' show pumpJira;
import 'language_test.dart' show expectClean;

void main() {
  tearDown(() => setLanguage(AppLanguage.ko));

  testWidgets('빠른 보기 칩: 켜면 300ms 뒤 JQL에 AND로 붙고, 끄면 빠진다', (tester) async {
    final (api, _) = await pumpJira(tester);
    await openFilter(tester);
    final before = api.count('search');
    await tester.tap(find.byKey(const ValueKey('jira-quick-overdue')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(api.count('search'), before);
    await tester.pump(const Duration(milliseconds: 300));
    expect(api.count('search'), before + 1);
    expect(api.searches.last.$1, contains('AND duedate < now() AND statusCategory != Done'));
    await tester.tap(find.byKey(const ValueKey('jira-quick-overdue')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(api.searches.last.$1, isNot(contains('duedate')));
  });

  testWidgets('멈춤 조건이 없으면 [멈춘 이슈]는 흐리고 눌러도 검색하지 않는다 (툴팁 안내)', (tester) async {
    final (api, _) = await pumpJira(tester);
    await openFilter(tester);
    final chip = find.byKey(const ValueKey('jira-quick-stalled'));
    expect(tester.widget<Tooltip>(chip).message, ko.jiraQuickStalledOff);
    final before = api.count('search');
    await tester.tap(chip);
    await tester.pump(const Duration(milliseconds: 400));
    expect(api.count('search'), before);
  });

  testWidgets('설정에서 멈춤 상태를 골랐으면 [멈춘 이슈]가 켜진다', (tester) async {
    final store = MemoryEasyStore(stalled: {'s1': ['3']});
    final (api, _) = await pumpJira(tester, easyStore: store);
    await openFilter(tester);
    final chip = find.byKey(const ValueKey('jira-quick-stalled'));
    expect(tester.widget(chip), isNot(isA<Tooltip>()));
    await tester.tap(chip);
    await tester.pump(const Duration(milliseconds: 400));
    expect(api.searches.last.$1, contains('AND status in (3)'));
  });

  testWidgets('에픽별 묶기: 켜면 에픽 머리줄, 에픽 없음은 맨 뒤, 검색은 다시 하지 않는다', (tester) async {
    JiraIssueRow withEpic(String key, String? epic) {
      final r = row(key);
      return JiraIssueRow(
        key: r.key,
        summary: r.summary,
        status: r.status,
        updated: r.updated,
        parent: epic == null ? null : JiraParent(key: epic, summary: '$epic 에픽'),
      );
    }

    final (api, _) = await pumpJira(tester, size: const Size(1600, 900));
    api.rows = [withEpic('PW-1', null), withEpic('PW-2', 'PW-100'), withEpic('PW-3', 'PW-100')];
    await tester.tap(find.byKey(const ValueKey('jira-nav-mine-reported')));
    await tester.pumpAndSettle();
    await openFilter(tester);
    final before = api.count('search');
    await tester.tap(find.byKey(const ValueKey('jira-quick-epic')));
    await tester.pumpAndSettle();
    expect(api.count('search'), before);
    expect(find.text('PW-100 에픽 (PW-100)'), findsOneWidget);
    final epicY = tester.getTopLeft(find.byKey(const ValueKey('jira-epic-PW-100'))).dy;
    final noneY = tester.getTopLeft(find.byKey(const ValueKey('jira-epic-none'))).dy;
    final pw1Y = tester.getTopLeft(find.text('PW-1')).dy;
    expect(epicY < noneY && noneY < pw1Y, isTrue, reason: '에픽 없음이 맨 뒤');
    await tester.tap(find.byKey(const ValueKey('jira-quick-epic')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-epic-none')), findsNothing);
    expectClean(tester);
  });

  testWidgets('목록 "pitwall 세션" 칸: 넓으면 보이고 누르면 열린다, 좁으면 숨긴다', (tester) async {
    final sessions = FakeSessions([sess('a', 'issue-PW-1-x', Status.working)]);
    addTearDown(sessions.dispose);
    await pumpJira(tester, size: const Size(1800, 900), sessions: sessions.source);
    expect(find.text(ko.jiraColSession), findsOneWidget);
    expect(find.text('—'), findsOneWidget, reason: 'PW-2는 세션이 없다');
    await tester.tap(find.byKey(const ValueKey('jira-session-PW-1')));
    expect(sessions.opened.single.id, 'a');
    await pumpJira(tester, size: const Size(1280, 800), sessions: sessions.source);
    expect(find.text(ko.jiraColSession), findsNothing);
  });

  for (final size in const [Size(1280, 800), Size(900, 700)]) {
    for (final light in [false, true]) {
      for (final lang in AppLanguage.values) {
        testWidgets('빠른 보기 넘치지 않는다 ${size.width.toInt()} ${light ? 'light' : 'dark'} ${lang.name}', (tester) async {
          setLanguage(lang);
          final sessions = FakeSessions([sess('a', 'issue-PW-1-x', Status.needsPermission)]);
          addTearDown(sessions.dispose);
          await pumpJira(tester, size: size, light: light, sessions: sessions.source);
          await openFilter(tester);
          await tester.tap(find.byKey(const ValueKey('jira-quick-sprint')));
          await tester.pump(const Duration(milliseconds: 400));
          await tester.pumpAndSettle();
          expectClean(tester, reason: 'quick');
        });
      }
    }
  }
}
