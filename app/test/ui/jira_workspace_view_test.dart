// Jira 작업 공간 화면 (DESIGN.md M6.5-J2, spec §6 app): 목록·칩·JQL·상세·상태 바꾸기·댓글·멘션·저장한 보기,
// 화면을 닫으면 요청 0번, 라이트/다크·한/영·좁은 창에서 넘치지 않음.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/jira_types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/state/jira_notices.dart';
import 'package:pitwall_app/state/jira_screen.dart';
import 'package:pitwall_app/state/jira_team.dart' show JiraEasyStore;
import 'package:pitwall_app/state/jira_query.dart' show JiraSavedView;
import 'package:pitwall_app/state/jira_workspace.dart' show JiraViewsStore;
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/jira/jira_comment_box.dart';
import 'package:pitwall_app/ui/dialog_kit.dart' show PwTextField;
import 'package:pitwall_app/ui/jira/jira_common.dart';
import 'package:pitwall_app/ui/jira/jira_session_chip.dart' show JiraSessionSource;
import 'package:pitwall_app/ui/jira_view.dart';

import '../state/jira_fake.dart';
import 'language_test.dart' show expectClean;

Future<(FakeWorkspaceApi, JiraNotices)> pumpJira(
  WidgetTester tester, {
  FakeWorkspaceApi? api,
  JiraNotices? notices,
  Size size = const Size(1280, 800),
  bool light = false,
  Palette? palette,
  void Function(JiraIssueDetail)? onStart,
  bool? mine,
  JiraSessionSource? sessions,
  JiraEasyStore? easyStore,
  JiraViewsStore? store,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final a = api ?? FakeWorkspaceApi();
  final j = notices ?? (JiraNotices()..hasJira = true);
  await tester.pumpWidget(
    MaterialApp(
      theme: themeFor(palette ?? (light ? Palette.light : Palette.dark)),
      home: Scaffold(
        // 앱 셸처럼: 사이드바 자리(240)에 Jira 메뉴, 옆에 가운데 | 상세. 같은 화면 상태를 같이 본다.
        body: JiraScreenScope(
          create: () => JiraScreen(jira: j, api: a, store: store, easyStore: easyStore, debounce: const Duration(milliseconds: 300)),
          builder: (context, screen) => Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: 240, child: JiraScreenNav(screen: screen!)),
              Expanded(
                child: JiraView(screen: screen, onStartWorktree: onStart, sessions: sessions),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  // 안 읽은 알림이 없으면 기본은 "내 할 일"(J3)이다. J2 목록을 보는 테스트는 "맡은 일"을 고른다.
  if (mine ?? j.unread == 0) {
    await tester.tap(find.byKey(const ValueKey('jira-nav-mine-assigned')));
    await tester.pumpAndSettle();
  }
  return (a, j);
}

void main() {
  testWidgets('세로 창에서도 검색과 새로고침을 누를 수 있다', (t) async {
    await pumpJira(t, size: const Size(480, 960));
    expect(find.byKey(const ValueKey('jira-search')).hitTestable(), findsOneWidget);
    expect(find.byKey(const ValueKey('jira-refresh')).hitTestable(), findsOneWidget);
  });
  testWidgets('서버에 다시 붙어 API가 바뀌면 Jira 화면 상태를 새 API로 다시 만든다', (tester) async {
    final j = JiraNotices()..hasJira = true;
    final first = FakeWorkspaceApi(), second = FakeWorkspaceApi();
    JiraWorkspaceApi? api = first;
    late StateSetter setApi;
    final seen = <JiraScreen?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            setApi = setState;
            final now = api;
            return JiraScreenScope(
              api: now,
              create: () => JiraScreen(jira: j, api: now),
              builder: (context, screen) {
                seen.add(screen);
                return const SizedBox();
              },
            );
          },
        ),
      ),
    );
    final old = seen.last!;
    expect(old.ws!.api, same(first));
    // 다시 연결하는 동안(API 없음)은 보던 화면을 그대로 둔다.
    setApi(() => api = null);
    await tester.pump();
    expect(seen.last, same(old));
    setApi(() => api = second);
    await tester.pump();
    expect(seen.last!.ws!.api, same(second));
    await tester.pump();
    expect(old.disposed, isTrue);
  });

  testWidgets('안 읽은 알림이 없으면 기본은 내 할 일이고 J2 목록은 받지 않는다', (tester) async {
    final (api, _) = await pumpJira(tester, mine: false);
    expect(api.count('search'), 2, reason: '내 할 일 두 칸만 (멈춤 조건이 없다)');
    expect(api.searches.map((s) => s.$1), everyElement(anyOf(contains('"In Progress"'), contains('"To Do"'))));
    expect(find.byKey(const ValueKey('jira-row-PW-1')), findsNothing);
  });

  testWidgets('맡은 일을 고르면 목록과 개수, 줄을 누르면 상세', (tester) async {
    final (api, _) = await pumpJira(tester);
    expect(find.byKey(const ValueKey('jira-nav-mine-assigned')), findsOneWidget);
    expect(find.text('12'), findsOneWidget, reason: '맡은 일 개수');
    expect(find.byKey(const ValueKey('jira-row-PW-1')), findsOneWidget);
    expect(find.text('리뷰 대기'), findsOneWidget, reason: '즐겨찾기 필터');
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    expect(find.text('PW-1 설명'), findsOneWidget);
    expect(api.count('issue:PW-1'), 1);
  });

  testWidgets('상세 칸 왼쪽 가장자리를 끌어 폭을 바꾸고, 290~720 안에서 기억한다', (tester) async {
    final store = _WidthStore();
    await pumpJira(tester, store: store, size: const Size(1600, 900));
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    final pane = find.byKey(const ValueKey('jira-detail-pane'));
    expect(tester.getSize(pane).width, 340);
    final handle = find.byKey(const ValueKey('jira-detail-resize'));
    await tester.drag(handle, const Offset(-120, 0), touchSlopX: 0);
    await tester.pumpAndSettle();
    expect(tester.getSize(pane).width, 460);
    expect(store.width, 460, reason: '끌기를 마치면 저장');
    await tester.drag(handle, const Offset(-900, 0), touchSlopX: 0);
    await tester.pumpAndSettle();
    expect(tester.getSize(pane).width, 720);
    await tester.drag(handle, const Offset(900, 0), touchSlopX: 0);
    await tester.pumpAndSettle();
    expect(tester.getSize(pane).width, 290);
  });

  testWidgets('끄는 가장자리는 커서를 따라간다: 최소 폭을 넘겼다 돌아와도 커서 밑. 화면 상태는 놓을 때 한 번만 알리고 한 번 저장', (tester) async {
    final store = _WidthStore();
    await pumpJira(tester, store: store, size: const Size(1600, 900));
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    final pane = find.byKey(const ValueKey('jira-detail-pane'));
    final ws = tester.widget<JiraView>(find.byType(JiraView)).screen.ws!;
    var notified = 0;
    void count() => notified++;
    ws.addListener(count);
    addTearDown(() => ws.removeListener(count));
    final handle = find.byKey(const ValueKey('jira-detail-resize'));
    final start = tester.getCenter(handle);
    expect(tester.getSize(pane).width, 340);
    final g = await tester.startGesture(start);
    await g.moveBy(const Offset(30, 0));
    await tester.pump();
    expect(tester.getSize(pane).width, 310);
    await g.moveBy(const Offset(100, 0)); // 최소(290)를 넘긴다.
    await tester.pump();
    expect(tester.getSize(pane).width, 290);
    await g.moveBy(const Offset(-100, 0)); // 시작점에서 +30: 다시 310.
    await tester.pump();
    expect(tester.getSize(pane).width, 310);
    expect(tester.getRect(pane).left, closeTo(start.dx + 30 + 3, 0.01), reason: '가장자리가 커서 밑(손잡이 폭 6의 가운데)');
    await g.moveBy(const Offset(-90, 0));
    await tester.pump();
    expect(tester.getSize(pane).width, 400);
    expect(notified, 0, reason: '끄는 동안은 화면 상태를 바꾸지 않는다');
    expect(store.saves, 0);
    await g.up();
    await tester.pumpAndSettle();
    expect(notified, 1);
    expect(store.saves, 1);
    expect(store.width, 400);
    expect(tester.getSize(pane).width, 400);
  });

  testWidgets('저장한 폭이 창에 맞춰 줄어 보이면 보이는 폭에서 끌기를 시작한다 (튀지 않는다)', (tester) async {
    final store = _WidthStore()..width = 700;
    await pumpJira(tester, store: store, size: const Size(1100, 900));
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    final pane = find.byKey(const ValueKey('jira-detail-pane'));
    final shown = tester.getSize(pane).width;
    expect(shown, lessThan(700));
    final g = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('jira-detail-resize'))));
    await g.moveBy(const Offset(20, 0));
    await tester.pump();
    expect(tester.getSize(pane).width, shown - 20);
    await g.up();
    await tester.pumpAndSettle();
    expect(store.width, shown - 20);
  });

  testWidgets('머리 줄은 상세 칸 위까지 가고, 상세 칸은 머리 줄 아래부터', (tester) async {
    await pumpJira(tester, size: const Size(1600, 900));
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    final pane = tester.getRect(find.byKey(const ValueKey('jira-detail-pane')));
    final refresh = tester.getRect(find.byKey(const ValueKey('jira-refresh')));
    expect(refresh.left, greaterThan(pane.left), reason: '머리 줄 오른쪽 끝(↻)이 상세 칸 위에 있다');
    expect(pane.top, greaterThanOrEqualTo(refresh.bottom));
    expect(tester.getRect(find.byKey(const ValueKey('jira-detail-resize'))).top, pane.top);
    expect(find.byKey(const ValueKey('jira-detail-close')), findsOneWidget, reason: '상세 닫기는 칸 안에 그대로');
  });

  testWidgets('저장한 폭으로 상세 칸을 연다', (tester) async {
    await pumpJira(tester, store: _WidthStore()..width = 500, size: const Size(1600, 900));
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(const ValueKey('jira-detail-pane'))).width, 500);
  });

  testWidgets('키보드 ↓·Enter로 상세를 연다', (tester) async {
    final (api, _) = await pumpJira(tester);
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(api.count('issue:PW-2'), 1);
  });

  testWidgets('칩 드롭다운에서 고르면 300ms 뒤 한 번 검색한다', (tester) async {
    final (api, _) = await pumpJira(tester);
    final before = api.count('search');
    await tester.tap(find.byKey(const ValueKey('jira-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-chip-project')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-opt-PW')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(api.count('search'), before);
    await tester.pump(const Duration(milliseconds: 300));
    expect(api.count('search'), before + 1);
    expect(api.searches.last.$1, contains('project in ("PW")'));
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-active-project-clear')), findsOneWidget);
  });

  testWidgets('JQL 모드: 오류 문구를 입력칸 아래에 보인다', (tester) async {
    final (api, _) = await pumpJira(tester);
    await tester.tap(find.byKey(const ValueKey('jira-jql-toggle')));
    await tester.pumpAndSettle();
    api.searchError = const ApiException(400, 'jql', {'error': 'jql', 'message': "Field 'foo' does not exist"});
    await tester.enterText(find.byKey(const ValueKey('jira-jql')), 'foo = 1');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text("Field 'foo' does not exist"), findsOneWidget);
  });

  testWidgets('상태 바꾸기: 메뉴 → 한 번 보내고 다시 받는다, needs_screen 문구', (tester) async {
    final (api, _) = await pumpJira(tester);
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-status-pill')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-transition-31')));
    await tester.pumpAndSettle();
    expect(api.count('transition:PW-1:31'), 1);
    expect(api.count('issue:PW-1'), 2);
    api.transitionError = needsScreen;
    await tester.tap(find.byKey(const ValueKey('jira-status-pill')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-transition-31')));
    await tester.pumpAndSettle();
    expect(find.text(ko.jiraNeedsScreen), findsOneWidget);
  });

  testWidgets('댓글: @로 사람을 골라 조각으로 보내고, 결과를 모르면 글을 남긴다', (tester) async {
    final (api, _) = await pumpJira(tester);
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    final box = find.byKey(const ValueKey('jira-comment'));
    await tester.enterText(box, '확인 @ki');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(api.count('users:ki'), 1);
    await tester.tap(find.byKey(const ValueKey('jira-mention-acc:1')));
    await tester.pumpAndSettle();
    final ctl = tester.widget<TextField>(box).controller! as MentionTextController;
    expect(ctl.text, '확인 @Kim ');
    api.commentError = unknownResult;
    await tester.tap(find.byKey(const ValueKey('jira-comment-send')));
    await tester.pumpAndSettle();
    expect(api.count('comment:PW-1'), 1);
    expect(api.commentBodies.single.map((p) => p.toJson()).toList(), [
      {'text': '확인 '},
      {
        'mention': {'id': 'acc:1', 'name': 'Kim'},
      },
      {'text': ' '},
    ]);
    expect(find.byKey(const ValueKey('jira-comment-unknown')), findsOneWidget);
    expect(ctl.text, '확인 @Kim ', reason: '결과를 모르면 글을 남긴다');
    api.commentError = null;
    await tester.tap(find.byKey(const ValueKey('jira-comment-send')));
    await tester.pumpAndSettle();
    expect(api.count('comment:PW-1'), 2);
    expect(ctl.text, '', reason: '성공하면 비운다');
  });

  testWidgets('댓글: 보낸 뒤 상세를 다시 받는 동안 다시 눌러도(버튼·Ctrl+Enter) 한 번만 보낸다', (tester) async {
    final (api, _) = await pumpJira(tester);
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    final box = find.byKey(const ValueKey('jira-comment'));
    await tester.enterText(box, '확인');
    await tester.pump();
    final reload = api.issuePending = Completer<void>();
    await tester.tap(find.byKey(const ValueKey('jira-comment-send')));
    await tester.pump();
    await tester.pump();
    expect(api.count('comment:PW-1'), 1);
    await tester.tap(find.byKey(const ValueKey('jira-comment-send')));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(api.count('comment:PW-1'), 1, reason: '보내는 중에는 다시 보내지 않는다');
    api.issuePending = null;
    reload.complete();
    await tester.pumpAndSettle();
    final ctl = tester.widget<TextField>(box).controller!;
    expect(ctl.text, '');
    expect(api.count('comment:PW-1'), 1);
  });

  testWidgets('댓글: macOS는 Cmd+Enter로 보낸다', variant: TargetPlatformVariant.only(TargetPlatform.macOS), (tester) async {
    final (api, _) = await pumpJira(tester);
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    final box = find.byKey(const ValueKey('jira-comment'));
    await tester.enterText(box, '확인');
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    expect(api.count('comment:PW-1'), 1);
  });

  testWidgets('댓글: 사람 목록이 줄어든 뒤 Enter를 눌러도 깨지지 않는다', (tester) async {
    final (api, _) = await pumpJira(tester);
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    final box = find.byKey(const ValueKey('jira-comment'));
    api.users = const [JiraUser(id: 'acc:1', name: 'Kim'), JiraUser(id: 'acc:2', name: 'Kang')];
    await tester.enterText(box, '@k');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-mention-acc:2')), findsOneWidget);
    // 새 글자를 친 뒤 결과가 오기 전에 옛 목록에서 두 번째를 고른다. 새 결과는 한 명.
    api.users = const [JiraUser(id: 'acc:1', name: 'Kim')];
    await tester.enterText(box, '@ki');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.widget<TextField>(box).controller!.text, '@Kim ');
  });

  testWidgets('저장한 필터는 [필터] 창 안: 조건이 없으면 저장할 수 없고, 켜면 이름을 미리 채워 저장한다', (tester) async {
    final (api, _) = await pumpJira(tester);
    expect(find.text(ko.jiraSavedViews.toUpperCase()), findsNothing, reason: '왼쪽 메뉴에는 없다');
    await tester.tap(find.byKey(const ValueKey('jira-filter')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-saved-empty')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('jira-view-save-start')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-view-name')), findsNothing, reason: '조건이 없으면 눌리지 않는다');
    await tester.tap(find.byKey(const ValueKey('jira-quick-overdue')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-view-save-start')));
    await tester.pumpAndSettle();
    final field = tester.widget<PwTextField>(find.byKey(const ValueKey('jira-view-name')));
    expect(field.controller.text, '${ko.jiraMineAssigned} · ${ko.jiraQuickOverdue}');
    await tester.enterText(find.byKey(const ValueKey('jira-view-name')), 'PW 기한');
    await tester.tap(find.byKey(const ValueKey('jira-view-save')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-saved-PW 기한')), findsOneWidget);
    // 누르면 그 조건으로 목록이 열리고 창은 닫힌다.
    final before = api.count('search');
    await tester.tap(find.byKey(const ValueKey('jira-saved-PW 기한')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-saved-PW 기한')), findsNothing);
    expect(api.count('search'), greaterThan(before));
    expect(api.searches.last.$1, contains('duedate < now()'));
    expect(find.text('PW 기한'), findsOneWidget, reason: '목록 제목');
  });

  testWidgets('저장한 필터 ⋯: 그 자리에서 이름 바꾸기, 삭제', (tester) async {
    await pumpJira(tester);
    await tester.tap(find.byKey(const ValueKey('jira-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-quick-overdue')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-view-save-start')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('jira-view-name')), 'A');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-view-menu-A')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-view-rename')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('jira-view-name')), 'B');
    await tester.tap(find.byKey(const ValueKey('jira-view-save')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-saved-A')), findsNothing);
    expect(find.byKey(const ValueKey('jira-saved-B')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('jira-view-menu-B')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-view-delete')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-saved-B')), findsNothing);
    expect(find.byKey(const ValueKey('jira-saved-empty')), findsOneWidget);
  });

  testWidgets('[worktree에서 시작]은 브랜치와 첫 지시를 넘긴다', (tester) async {
    JiraIssueDetail? got;
    await pumpJira(tester, onStart: (d) => got = d);
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-start-worktree')));
    expect(got?.row.key, 'PW-1');
    expect(jiraBranchFor('PW-45', '로그인 Login bug: empty list!'), 'issue-PW-45-login-bug-empty-list');
    expect(jiraBranchFor('PW-1', '한글만'), 'issue-PW-1');
    expect(jiraFirstPrompt(detailOf('PW-1')), 'PW-1 PW-1 제목 PW-1 설명');
  });

  test('첫 지시는 한 줄이고 cmd.exe가 해석하는 문자가 없다 (claude.cmd로 띄워도 시작된다)', () {
    final d = JiraIssueDetail(
      row: row('PW-2'),
      description: '1. "로그인" 버튼(위)\r\n2. 100% & a|b <x> ^!\n\n끝',
      comments: const [],
      commentTotal: 0,
    );
    final p = jiraFirstPrompt(d);
    expect(p, 'PW-2 PW-2 제목 1. 로그인 버튼 위 2. 100 a b x 끝');
    expect(RegExp('["%^&|<>!()\r\n]').hasMatch(p), isFalse);
  });

  testWidgets('화면을 닫으면 그 뒤 요청이 0번이다', (tester) async {
    final (api, _) = await pumpJira(tester);
    await tester.enterText(find.byKey(const ValueKey('jira-search')), 'abc');
    final before = api.calls.length;
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    expect(api.calls.length, before);
  });

  for (final size in const [Size(1280, 800), Size(1024, 700)]) {
    for (final light in [false, true]) {
      for (final lang in AppLanguage.values) {
        testWidgets('넘치지 않는다 ${size.width.toInt()} ${light ? 'light' : 'dark'} ${lang.name}', (tester) async {
          setLanguage(lang);
          final api = FakeWorkspaceApi()
            ..rows = [
              row('PW-1', summary: 'A very long issue summary that should be cut off with an ellipsis in the table row', due: DateTime(2020)),
              row('OPS-212', cat: JiraStatusCategory.todo, status: 'Waiting for customer review'),
            ];
          await pumpJira(tester, api: api, size: size, light: light);
          expectClean(tester, reason: 'list');
          await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
          await tester.pumpAndSettle();
          expectClean(tester, reason: 'detail');
          await tester.tap(find.byKey(const ValueKey('jira-jql-toggle')));
          await tester.pumpAndSettle();
          expectClean(tester, reason: 'jql');
          await tester.tap(find.byKey(const ValueKey('jira-nav-notices')));
          await tester.pumpAndSettle();
          expectClean(tester, reason: 'notices');
        });
      }
    }
  }
}

class _WidthStore implements JiraViewsStore {
  double? width;

  @override
  List<JiraSavedView> loadJiraViews() => const [];

  @override
  Future<void> saveJiraViews(List<JiraSavedView> views) async {}

  @override
  double? loadJiraDetailWidth() => width;

  int saves = 0;

  @override
  Future<void> saveJiraDetailWidth(double w) async {
    saves++;
    width = w;
  }
}
