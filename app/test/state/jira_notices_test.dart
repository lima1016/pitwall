// Jira 알림 (DESIGN.md M6.5-J1): 이벤트 파싱, 묶음, 읽음, Windows 알림, 배지·화면.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/jira_types.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/notify/desktop_notifier.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/jira_notices.dart';

import '../notify/desktop_notifier_test.dart' show FakeShell;
import '../widget_test.dart' show pumpApp;

class FakeJiraApi implements JiraApi {
  FakeJiraApi({this.has = true, this.overview});
  bool has;
  JiraOverview? overview;
  int reads = 0;
  JiraNotifySettings settings = JiraNotifySettings.defaults;

  @override
  Future<bool> hasJiraAccount() async => has;
  @override
  Future<JiraOverview> jiraNotices() async =>
      overview ?? const JiraOverview(notices: [], unread: 0, sites: []);
  final readSeqs = <int>[];
  @override
  Future<void> jiraMarkRead(int seq) async {
    reads++;
    readSeqs.add(seq);
    if (down case final e?) throw e;
  }

  /// 있으면 읽음·숨기기 요청이 이것으로 실패한다 (서버가 끊긴 때).
  Object? down;
  final readKeys = <List<String>>[];
  final hidden = <List<String>>[];
  @override
  Future<void> jiraReadNotices(List<String> keys) async {
    readKeys.add(keys);
    if (down case final e?) throw e;
  }
  @override
  Future<void> jiraHideNotices(List<String> keys) async {
    hidden.add(keys);
    if (down case final e?) throw e;
  }
  @override
  Future<JiraNotifySettings> jiraSettings() async => settings;
  @override
  Future<JiraNotifySettings> putJiraSettings(JiraNotifySettings s) async => settings = s;
}

JiraNotice notice(String key, {JiraNoticeKind kind = JiraNoticeKind.assigned, String siteId = 's1'}) => JiraNotice(
  siteId: siteId,
  kind: kind,
  issueKey: key,
  summary: '$key 제목',
  actor: '김OO',
  url: 'https://jira.corp/browse/$key',
  key: 'k-$key',
);

void main() {
  test('jira.notice·jira.unread 이벤트를 파싱하고 깨진 것은 버린다', () {
    final e = BoardEvent.parse(
      '{"type":"jira.notice","notice":{"site_id":"s1","kind":"mentioned","issue_key":"PW-1","summary":"s","actor":"Lee","excerpt":"hi","url":"https://j/browse/PW-1","key":"mentioned:9"}}',
    );
    expect(e, isA<JiraNoticeEvent>());
    final n = (e as JiraNoticeEvent).notice;
    expect((n.kind, n.issueKey, n.excerpt), (JiraNoticeKind.mentioned, 'PW-1', 'hi'));
    expect(n.toString().contains('hi'), isFalse, reason: '댓글 내용은 문자열에 넣지 않는다');
    final u = BoardEvent.parse(
      '{"type":"jira.unread","count":3,"seq":7,"sites":[{"site_id":"s1","state":"failing","error":"unauthorized"}]}',
    ) as JiraUnreadEvent;
    expect((u.count, u.seq, u.sites.single.state, u.sites.single.error), (3, 7, JiraSiteState.failing, 'unauthorized'));
    expect(BoardEvent.parse('{"type":"jira.notice","notice":{"kind":"x"}}'), isNull);
  });

  test('한 번 확인의 알림은 jira.unread가 올 때 한 묶음으로 넘긴다', () {
    final j = JiraNotices();
    final batches = <List<JiraNotice>>[];
    j.onNew = batches.add;
    j.onNotice(notice('PW-1'));
    j.onNotice(notice('PW-2'));
    expect(batches, isEmpty);
    j.onUnread(2);
    expect(batches.single.map((n) => n.issueKey), ['PW-1', 'PW-2']);
    expect(j.unread, 2);
    expect(j.notices.first.issueKey, 'PW-2', reason: '최신이 위');
    j.onUnread(0);
    expect(batches, hasLength(1), reason: '읽음 이벤트는 토스트가 아니다');
  });

  test('읽음·숨기기가 실패하면 화면은 그대로 두고, 다시 연결될 때(reload) 한 번 다시 보낸다', () async {
    final api = FakeJiraApi(
      overview: JiraOverview(notices: [notice('PW-1'), notice('PW-2'), notice('PW-3')], unread: 3, sites: const [], seq: 7),
    );
    final j = JiraNotices();
    await j.reload(api);
    api.down = Exception('down');
    j.markOne('k-PW-1');
    j.hide('k-PW-2');
    await Future<void>.delayed(Duration.zero);
    expect((j.notices.map((n) => n.issueKey).join(','), j.unread), ('PW-1,PW-3', 1), reason: '되돌리지 않는다');
    expect(j.isUnread(j.notices.first), isFalse);
    // 끊긴 동안 다시 연결해도 실패하면 기억한 채로 둔다.
    await j.reload(api);
    expect((api.readKeys.length, api.hidden.length), (2, 2));
    expect(j.notices.map((n) => n.issueKey), isNot(contains('PW-2')), reason: '못 보낸 숨기기는 받은 목록에서도 뺀다');
    expect(j.hasPending, isTrue);
    api.down = null;
    api.overview = JiraOverview(notices: [notice('PW-3')], unread: 1, sites: const [], seq: 7);
    await j.reload(api);
    expect(api.readKeys.last, ['k-PW-1']);
    expect(api.hidden.last, ['k-PW-2']);
    await j.reload(api);
    expect((api.readKeys.length, api.hidden.length), (3, 3), reason: '보낸 뒤에는 다시 보내지 않는다');
    expect(j.hasPending, isFalse);
  });

  test('[모두 읽음]이 실패하면 다시 연결될 때 그 번호로 다시 보낸다', () async {
    final api = FakeJiraApi(overview: JiraOverview(notices: [notice('PW-1')], unread: 1, sites: const [], seq: 9));
    final j = JiraNotices();
    await j.reload(api);
    api.down = Exception('down');
    j.markRead();
    await Future<void>.delayed(Duration.zero);
    expect(j.unread, 0);
    api.down = null;
    api.overview = JiraOverview(notices: [notice('PW-1')], unread: 0, sites: const [], seq: 9);
    await j.reload(api);
    expect(api.readSeqs, [9, 9]);
    expect(j.unread, 0);
  });

  test('읽음은 안 읽은 게 있을 때만 서버에 보낸다', () async {
    final api = FakeJiraApi();
    final j = JiraNotices();
    await j.reload(api);
    j.markRead();
    expect(api.reads, 0);
    j.onNotice(notice('PW-1'));
    j.onUnread(1, seq: 4);
    j.markRead();
    await Future<void>.delayed(Duration.zero);
    expect((api.reads, j.unread, api.readSeqs.single), (1, 0, 4));
  });

  group('Windows 알림', () {
    late BoardController c;
    late FakeShell shell;
    late DesktopNotifier n;
    setUp(() {
      c = BoardController(loadRuntime: () => const RuntimeMissing());
      shell = FakeShell();
      n = DesktopNotifier(controller: c, shell: shell)..start();
    });
    tearDown(() {
      n.dispose();
      c.dispose();
    });

    test('하나면 이슈 키로, 여러 개면 한 토스트로 묶는다', () async {
      c.jira.onNotice(notice('PW-45'));
      c.jira.onUnread(1);
      await Future<void>.delayed(Duration.zero);
      expect(shell.toasts.single.title, ko.jiraToastAssigned('PW-45'));
      expect(shell.toasts.single.key, 'jira:s1:PW-45', reason: '키는 jira:<site>:<issue>');
      for (final k in ['PW-1', 'PW-2', 'PW-3']) {
        c.jira.onNotice(notice(k, kind: JiraNoticeKind.mentioned));
      }
      c.jira.onUnread(4);
      await Future<void>.delayed(Duration.zero);
      expect(shell.toasts, hasLength(2));
      expect(shell.toasts.last.title, ko.jiraToastMany(3));
    });

    test('Jira 화면을 앞에서 보고 있으면 띄우지 않는다', () async {
      c.jira.hasJira = true;
      c.setView(AppView.jira);
      shell.foreground = true;
      c.jira.onNotice(notice('PW-1'));
      c.jira.onUnread(1);
      await Future<void>.delayed(Duration.zero);
      expect(shell.toasts, isEmpty);
    });

    test('알림을 누르면 창을 앞으로 가져오고 Jira 화면을 연다', () {
      shell.onClick!(DesktopNotifier.jiraKey);
      expect(shell.fronts, 1);
      expect(c.view, AppView.jira);
      expect(c.jira.openRequest?.notices, isTrue);
      expect(c.jira.openRequest?.issueKey, isNull, reason: '묶음 알림은 알림 화면만');
    });

    test('알림 하나를 누르면 알림 화면에서 그 이슈(멘션이면 그 댓글)를 연다', () {
      c.jira.onNotice(JiraNotice.parse({
        'site_id': 's1',
        'kind': 'mentioned',
        'issue_key': 'PW-12',
        'url': 'u',
        'key': 'mentioned:777',
      })!);
      shell.onClick!('jira:s1:PW-12');
      expect(c.view, AppView.jira);
      final r = c.jira.takeOpenRequest()!;
      expect((r.siteId, r.issueKey, r.commentId, r.notices), ('s1', 'PW-12', '777', true));
    });
  });

  group('화면', () {
    testWidgets('낙서장의 네 친구는 화면을 옮겨도 중앙 배경에 계속 남는다', (tester) async {
      final theme = ThemeController(SettingsStore(null));
      await theme.setPalette(PaletteChoice.sketchbook);
      final c = await pumpApp(tester, theme: theme);
      await c.jira.reload(FakeJiraApi());
      await tester.pump();
      final friends = find.byKey(const ValueKey('sketchbook-friends'));
      final initial = tester.element(friends);
      final center = tester.getCenter(friends);
      for (final view in [AppView.jira, AppView.dashboard, AppView.board]) {
        c.setView(view);
        await tester.pumpAndSettle();
        expect(friends, findsOneWidget, reason: view.name);
        expect(tester.element(friends), same(initial));
        expect(tester.getCenter(friends), center);
      }
      await theme.setArt(false);
      await tester.pumpAndSettle();
      expect(friends, findsNothing);
    });

    Future<(BoardController, FakeJiraApi)> pump(WidgetTester tester, {bool has = true, int unread = 2}) async {
      final api = FakeJiraApi(
        has: has,
        overview: JiraOverview(notices: [notice('PW-1'), notice('PW-2')], unread: unread, sites: const []),
      );
      final c = await pumpApp(tester);
      await c.jira.reload(api);
      await tester.pump();
      return (c as BoardController, api);
    }

    testWidgets('Jira 계정이 없으면 사이드바 메뉴에 Jira 줄이 없다', (tester) async {
      await pump(tester, has: false);
      expect(find.byKey(const ValueKey('view-jira')), findsNothing);
    });

    testWidgets('Jira 줄에 안 읽은 수, 누르면 목록이 보이지만 보이기만 해서는 읽음이 아니다', (tester) async {
      final (c, api) = await pump(tester);
      expect(
        find.descendant(of: find.byKey(const ValueKey('view-jira')), matching: find.text('2')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('view-jira')));
      await tester.pumpAndSettle();
      expect(c.view, AppView.jira);
      expect(find.byKey(const ValueKey('jira-view')), findsOneWidget);
      expect(find.text('PW-1 제목'), findsOneWidget);
      expect(api.reads, 0, reason: 'M6.5-J2: 보이기만 해서는 읽음이 아니다');
      expect(c.jira.unread, 2);
      await tester.tap(find.byKey(const ValueKey('view-sessions')));
      await tester.pumpAndSettle();
      expect(c.view, AppView.board, reason: '[세션]을 누르면 돌아간다');
    });

    testWidgets('목록이 보이지 않으면 읽음이 아니다', (tester) async {
      final (c, api) = await pump(tester);
      expect(c.view, AppView.board);
      expect(api.reads, 0);
      expect(c.jira.unread, 2);
    });
  });

  test('목록 응답보다 이벤트가 먼저 오면 이벤트를 지키고 합친다', () async {
    final api = FakeJiraApi(overview: JiraOverview(notices: [notice('PW-1')], unread: 1, sites: const [], seq: 1));
    final j = JiraNotices();
    j.onNotice(notice('PW-2'));
    j.onUnread(2, seq: 2);
    await j.reload(api);
    expect(j.notices.map((n) => n.issueKey), ['PW-2', 'PW-1']);
    expect((j.unread, j.seq), (2, 2));
  });

  test('Jira 계정을 지우면 그 사이트의 알림·상태만 메모리에서 뺀다 (다시 읽어도 돌아오지 않는다)', () async {
    final api = FakeJiraApi(
      overview: JiraOverview(notices: [notice('PW-2', siteId: 's2')], unread: 1, sites: const [], seq: 3),
    );
    final j = JiraNotices();
    j.onNotice(notice('PW-1'));
    j.onNotice(notice('PW-2', siteId: 's2'));
    j.onNotice(notice('PW-3'));
    j.onUnread(3, seq: 3, sites: const [
      JiraSiteStatus(siteId: 's1', state: JiraSiteState.ok),
      JiraSiteStatus(siteId: 's2', state: JiraSiteState.ok),
    ]);
    j.requestOpen(const JiraOpenRequest(siteId: 's1', issueKey: 'PW-1'));
    j.forgetSite('s1');
    expect(j.notices.map((n) => n.issueKey), ['PW-2']);
    expect(j.unread, 1);
    expect(j.sites.map((s) => s.siteId), ['s2']);
    expect(j.openRequest, isNull);
    await j.accountsChanged(api);
    expect(j.notices.map((n) => n.issueKey), ['PW-2']);
  });
}
