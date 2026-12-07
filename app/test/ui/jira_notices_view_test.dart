// Jira 알림 화면 (DESIGN.md M6.5-J2, spec §5.6): 날짜 묶기, 거르기, 누른 것만 읽음, 숨기기, 배지 수.

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/jira_types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/state/jira_notices.dart';
import 'package:pitwall_app/ui/common.dart' show PwIconButton;
import 'package:pitwall_app/ui/jira/jira_notices_pane.dart';

import '../state/jira_notices_test.dart' show FakeJiraApi;
import 'language_test.dart' show expectClean;
import 'jira_workspace_view_test.dart' show pumpJira;

JiraNotice n(String key, {JiraNoticeKind kind = JiraNoticeKind.assigned, DateTime? at, bool? read, String? excerpt}) => JiraNotice(
  siteId: 's1',
  kind: kind,
  issueKey: key,
  summary: '$key 제목',
  actor: '김OO',
  url: 'https://jira/browse/$key',
  key: kind == JiraNoticeKind.mentioned ? 'mentioned:c-$key' : 'assigned:$key:t',
  at: at,
  read: read,
  excerpt: excerpt,
  status: const JiraStatus(name: 'In Progress', category: JiraStatusCategory.inProgress),
);

void main() {
  final now = DateTime(2026, 12, 2, 15);

  test('날짜 묶기: 오늘·어제·이전, 시각이 없으면 이전', () {
    expect(jiraDayOf(DateTime(2026, 12, 2, 0, 1), now), JiraDay.today);
    expect(jiraDayOf(DateTime(2026, 12, 1, 23, 59), now), JiraDay.yesterday);
    expect(jiraDayOf(DateTime(2026, 11, 30), now), JiraDay.earlier);
    expect(jiraDayOf(null, now), JiraDay.earlier);
    final items = jiraNoticeItems([
      n('PW-1', at: DateTime(2026, 12, 2, 10)),
      n('PW-2', at: DateTime(2026, 12, 1, 10), kind: JiraNoticeKind.mentioned),
      n('PW-3', at: DateTime(2026, 11, 1)),
    ], JiraNoticeFilter.all, now);
    expect(items.map((e) => e is JiraNotice ? e.issueKey : (e as JiraDay).name), ['today', 'PW-1', 'yesterday', 'PW-2', 'earlier', 'PW-3']);
    final mentions = jiraNoticeItems([n('PW-1'), n('PW-2', kind: JiraNoticeKind.mentioned)], JiraNoticeFilter.mentioned, now);
    expect(mentions.whereType<JiraNotice>().single.issueKey, 'PW-2');
  });

  test('읽음 상태: 서버 read가 있으면 그것, 없으면 앞쪽 unread개', () async {
    final api = FakeJiraApi(
      overview: JiraOverview(notices: [n('PW-1', read: false), n('PW-2', read: true), n('PW-3', read: false)], unread: 2, sites: const []),
    );
    final j = JiraNotices();
    await j.reload(api);
    expect(j.notices.map(j.isUnread), [true, false, true]);
    j.markOne('assigned:PW-2:t');
    expect(api.readKeys, isEmpty, reason: '이미 읽은 것은 보내지 않는다');
    j.markOne('assigned:PW-3:t');
    expect(api.readKeys.single, ['assigned:PW-3:t']);
    expect(j.unread, 1);
    j.hide('assigned:PW-1:t');
    expect(api.hidden.single, ['assigned:PW-1:t']);
    expect((j.unread, j.notices.length), (0, 2));
    final legacy = JiraNotices()
      ..onNotice(n('OLD-1'))
      ..onNotice(n('OLD-2'))
      ..onUnread(1);
    expect(legacy.notices.map(legacy.isUnread), [true, true], reason: '새 이벤트는 안 읽음');
  });

  test('새 알림: 목록을 보고 나간 뒤에는 안 읽었어도 새것이 아니다. 그 뒤에 온 것만 새것', () async {
    final api = FakeJiraApi(
      overview: JiraOverview(notices: [n('PW-1', read: false), n('PW-2', read: true)], unread: 1, sites: const []),
    );
    final j = JiraNotices();
    await j.reload(api);
    expect(j.notices.map(j.isNew), [true, false]);
    j.looked();
    expect(j.notices.map(j.isNew), [false, false]);
    expect(j.isUnread(j.notices.first), isTrue, reason: '보기만 해서는 읽음이 아니다');
    j.onNotice(n('PW-3'));
    expect(j.isNew(j.notices.first), isTrue);
  });

  group('화면', () {
    Future<(FakeJiraApi, JiraNotices)> pump(WidgetTester tester, {Size size = const Size(1280, 800), bool light = false}) async {
      final today = DateTime.now();
      final api = FakeJiraApi(
        overview: JiraOverview(
          notices: [
            n('PW-45', kind: JiraNoticeKind.mentioned, at: today, read: false, excerpt: '재현돼요'),
            n('OPS-212', at: today, read: false),
            n('PW-38', at: today.subtract(const Duration(days: 3)), read: true),
          ],
          unread: 2,
          sites: const [],
        ),
      );
      final j = JiraNotices();
      await j.reload(api);
      await pumpJira(tester, notices: j, size: size, light: light);
      return (api, j);
    }

    for (final size in const [Size(1280, 800), Size(1024, 700)]) {
      for (final light in [false, true]) {
        for (final lang in AppLanguage.values) {
          testWidgets('넘치지 않는다 ${size.width.toInt()} ${light ? 'light' : 'dark'} ${lang.name}', (tester) async {
            setLanguage(lang);
            await pump(tester, size: size, light: light);
            expectClean(tester);
            await tester.tap(find.byKey(const ValueKey('jira-notice-mentioned:c-PW-45')));
            await tester.pumpAndSettle();
            expectClean(tester, reason: 'detail');
          });
        }
      }
    }

    testWidgets('안 읽은 알림이 있으면 알림이 먼저 열리고, 보이기만 해서는 읽음이 아니다', (tester) async {
      final (api, j) = await pump(tester);
      expect(find.byKey(const ValueKey('jira-notice-feed')), findsOneWidget);
      expect(find.byKey(const ValueKey('jira-day-today')), findsOneWidget);
      expect(find.byKey(const ValueKey('jira-day-earlier')), findsOneWidget);
      expect(find.text('재현돼요'), findsOneWidget);
      expect((api.reads, api.readKeys.length, j.unread), (0, 0, 2));
    });

    testWidgets('새 알림만 파란 줄. 다른 화면에 갔다 오면 안 읽은 것은 점만', (tester) async {
      final (_, j) = await pump(tester);
      const bar = ValueKey('jira-notice-new-mentioned:c-PW-45');
      const dot = ValueKey('jira-notice-dot-mentioned:c-PW-45');
      expect(find.byKey(bar), findsOneWidget);
      expect(find.byKey(dot), findsNothing);
      expect(find.byKey(const ValueKey('jira-notice-new-assigned:PW-38:t')), findsNothing, reason: '읽은 것');
      await tester.tap(find.byKey(const ValueKey('jira-nav-mywork')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('jira-nav-notices')));
      await tester.pumpAndSettle();
      expect(find.byKey(bar), findsNothing);
      expect(find.byKey(dot), findsOneWidget);
      expect(j.unread, 2, reason: '읽음은 그대로');
    });

    testWidgets('줄을 누르면 그 알림만 읽음이 되고 상세가 열린다', (tester) async {
      final (api, j) = await pump(tester);
      await tester.tap(find.byKey(const ValueKey('jira-notice-mentioned:c-PW-45')));
      await tester.pumpAndSettle();
      expect(api.readKeys.single, ['mentioned:c-PW-45']);
      expect(j.unread, 1);
      expect(find.text('PW-45 설명'), findsOneWidget);
    });

    testWidgets('거르기와 [모두 읽음]', (tester) async {
      final (api, j) = await pump(tester);
      await tester.tap(find.byKey(const ValueKey('jira-notice-filter-mentioned')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('jira-notice-assigned:OPS-212:t')), findsNothing);
      expect(find.byKey(const ValueKey('jira-notice-mentioned:c-PW-45')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('jira-read-all')));
      await tester.pumpAndSettle();
      expect((api.reads, j.unread), (1, 0));
      expect(find.byTooltip(ko.jiraReadAll), findsOneWidget);
    });

    testWidgets('[모두 지우기]는 지금 보이는 알림을 한 번에 뺀다', (tester) async {
      final (api, j) = await pump(tester);
      await tester.tap(find.byKey(const ValueKey('jira-notice-filter-mentioned')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('jira-clear-all')));
      await tester.pumpAndSettle();
      expect(api.hidden.single, ['mentioned:c-PW-45'], reason: '거른 것만');
      expect(j.unread, 1);
      await tester.tap(find.byKey(const ValueKey('jira-notice-filter-all')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('jira-notice-assigned:OPS-212:t')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('jira-clear-all')));
      await tester.pumpAndSettle();
      expect(api.hidden.last, unorderedEquals(['assigned:OPS-212:t', 'assigned:PW-38:t']));
      expect((j.unread, j.notices.length), (0, 0));
      expect(find.text(ko.jiraNoNotices), findsOneWidget);
      final b = tester.widget<PwIconButton>(find.byKey(const ValueKey('jira-clear-all')));
      expect(b.onPressed, isNull, reason: '지울 게 없으면 누를 수 없다');
    });

    testWidgets('지우기가 서버에서 실패해도 지운 채로 두고 오류를 띄우지 않는다 (다시 연결될 때 다시 보낸다)', (tester) async {
      final (api, j) = await pump(tester);
      api.down = Exception('down');
      await tester.tap(find.byKey(const ValueKey('jira-clear-all')));
      await tester.pumpAndSettle();
      expect((j.notices.length, j.unread), (0, 0));
      expect(find.text(ko.jiraNoNotices), findsOneWidget);
    });

    testWidgets('[숨기기]는 목록에서 뺀다', (tester) async {
      final (api, j) = await pump(tester);
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: tester.getCenter(find.byKey(const ValueKey('jira-notice-assigned:OPS-212:t'))));
      addTearDown(gesture.removePointer);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('jira-notice-hide-assigned:OPS-212:t')));
      await tester.pumpAndSettle();
      expect(api.hidden.single, ['assigned:OPS-212:t']);
      expect(find.byKey(const ValueKey('jira-notice-assigned:OPS-212:t')), findsNothing);
      expect(j.unread, 1);
    });
  });
}
