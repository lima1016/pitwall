// 상단 바 구: 사이드바 접기(로고 바로 뒤), 화면 전환 버튼 없음
// (사이드바 맨 위 메뉴로 옮김, M6.5-J3), 상단 바 새 세션 버튼·단축키 없음, 세션 수 칩(대기·작업·완료). 찾기 자리는 없다.
// 라이트·다크, 한·영, 좁은 창에서 넘치지 않는다.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/en.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/main.dart';
import 'package:pitwall_app/notify/desktop_shell.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/sidebar_tree.dart';
import 'package:pitwall_app/ui/common.dart' show StatusGlyph;
import 'package:pitwall_app/ui/sidebar.dart' show Sidebar;
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/top_bar.dart';

import '../widget_test.dart' show FakeController, answerable, projects, pumpApp, session;
import 'language_test.dart' show expectClean;

void main() {
  final t0 = DateTime.now().toUtc();
  Session waiting(String id, Status status, Duration ago) {
    final s = session(id, status: status, pending: status == Status.needsPermission ? answerable : const InputPending('?'));
    return Session(
      id: s.id,
      projectId: s.projectId,
      workspace: s.workspace,
      branch: s.branch,
      origin: s.origin,
      status: s.status,
      currentActivity: null,
      lastPrompt: null,
      pending: s.pending,
      startedAt: null,
      updatedAt: t0.subtract(ago),
    );
  }

  testWidgets('상단 바가 없다. 사이드바 머리에는 화면 전환 버튼이 없다 (화면 메뉴는 그 아래)', (tester) async {
    await pumpApp(tester);
    expect(find.byKey(const ValueKey('window-strip')), findsNothing, reason: '테스트 셸: 창 버튼·업데이트 없음');
    final bar = find.byType(SidebarHeader);
    expect(find.byKey(const ValueKey('view-board')), findsNothing, reason: '[보드] 칸은 없다');
    expect(find.descendant(of: bar, matching: find.text('보드')), findsNothing);
    expect(find.descendant(of: bar, matching: find.byKey(const ValueKey('view-dashboard'))), findsNothing);
    expect(find.descendant(of: bar, matching: find.text(ko.viewDashboard)), findsNothing);
    // 로고는 사이드바 맨 위 왼쪽.
    final brand = tester.getRect(find.byKey(const ValueKey('titlebar-brand')));
    expect(brand.top, lessThan(SidebarHeader.rowHeight));
    expect(brand.right, lessThan(Sidebar.width));
  });

  testWidgets('찾기 자리·돋보기가 없다', (tester) async {
    for (final size in const [Size(1920, 900), Size(640, 480)]) {
      await pumpApp(tester, size: size);
      expect(find.byKey(const ValueKey('topbar-search')), findsNothing);
      expect(find.byKey(const ValueKey('topbar-search-icon')), findsNothing);
      expect(find.text('Ctrl K'), findsNothing);
      expect(find.descendant(of: find.byType(SidebarHeader), matching: find.byIcon(Icons.search)), findsNothing);
    }
  });

  testWidgets('설정 버튼은 맨 위 머리가 아니라 맨 아래 줄 펫 버튼 오른쪽', (tester) async {
    await pumpApp(tester, sessions: [session('work1111')]);
    final settings = find.byKey(const ValueKey('topbar-settings'));
    expect(settings, findsOneWidget);
    expect(find.descendant(of: find.byType(SidebarHeader), matching: settings), findsNothing);
    expect(find.descendant(of: find.byType(Sidebar), matching: settings), findsOneWidget);
    final sidebar = tester.getRect(find.byType(Sidebar));
    final rect = tester.getRect(settings);
    expect(rect.bottom, greaterThan(sidebar.bottom - 40), reason: '맨 아래 줄');
    final pet = find.byKey(const ValueKey('pet-quick'));
    if (pet.evaluate().isNotEmpty) expect(rect.left, greaterThan(tester.getRect(pet).right - 1), reason: '펫 오른쪽');
  });

  testWidgets('사이드바 접기: 머리 오른쪽 버튼. 누르면 좁은 띠만 남고 가운데가 넓어진다. 띠의 버튼으로 돌아온다', (tester) async {
    final tree = SidebarTree(SettingsStore(null));
    addTearDown(tree.dispose);
    await pumpApp(tester, tree: tree, sessions: [session('work1111')]);
    final button = find.byKey(const ValueKey('topbar-sidebar'));
    expect(button, findsOneWidget);
    expect(find.byTooltip(ko.sidebarCollapse), findsOneWidget);
    expect(find.descendant(of: find.byType(SidebarHeader), matching: button), findsOneWidget);
    expect(find.byType(Sidebar), findsOneWidget);
    expect(find.byKey(const ValueKey('sidebar-rail')), findsNothing);

    await tester.tap(button);
    await tester.pump();
    expect(tree.collapsed, isTrue);
    expect(find.byType(Sidebar), findsNothing);
    final rail = find.byKey(const ValueKey('sidebar-rail'));
    expect(tester.getRect(rail).width, SidebarRail.width);
    expect(find.byTooltip(ko.sidebarExpand), findsOneWidget);
    // 접어도 세션 수는 띠에 수만 남는다.
    expect(find.descendant(of: rail, matching: find.byKey(const ValueKey('topbar-inbox'))), findsOneWidget);
    expect(find.descendant(of: rail, matching: find.byKey(const ValueKey('topbar-working'))), findsOneWidget);
    expect(find.descendant(of: rail, matching: find.byKey(const ValueKey('topbar-settings'))), findsOneWidget);
    expectClean(tester);

    await tester.tap(find.byKey(const ValueKey('topbar-sidebar')));
    await tester.pump();
    expect(tree.collapsed, isFalse);
    expect(find.byType(Sidebar), findsOneWidget);
    expect(rail, findsNothing);
  });

  testWidgets('접어 둔 상태로 켜면 처음부터 띠만 있다', (tester) async {
    final tree = SidebarTree(SettingsStore(null))..toggleCollapsed();
    addTearDown(tree.dispose);
    await pumpApp(tester, tree: tree);
    expect(find.byType(Sidebar), findsNothing);
    expect(find.byKey(const ValueKey('sidebar-rail')), findsOneWidget);
    expect(find.byTooltip(ko.sidebarExpand), findsOneWidget);
  });

  testWidgets('접힌 띠의 칩은 색 점 대신 세션 줄과 같은 상태 아이콘', (tester) async {
    final tree = SidebarTree(SettingsStore(null))..toggleCollapsed();
    addTearDown(tree.dispose);
    await pumpApp(
      tester,
      tree: tree,
      sessions: [
        session('work1111'),
        session('redy1111', status: Status.starting),
        session('done1111', status: Status.idle),
        waiting('perm1111', Status.needsPermission, const Duration(minutes: 1)),
      ],
    );
    final rail = find.byKey(const ValueKey('sidebar-rail'));
    for (final (key, status) in [
      ('topbar-working', Status.working),
      ('topbar-ready', Status.starting),
      ('topbar-done', Status.idle),
      ('topbar-inbox', Status.needsPermission),
    ]) {
      final chip = find.descendant(of: rail, matching: find.byKey(ValueKey(key)));
      final glyph = tester.widget<StatusGlyph>(find.descendant(of: chip, matching: find.byType(StatusGlyph)));
      expect(glyph.status, status, reason: key);
      expect(glyph.size, 13);
    }
    expectClean(tester);
  });

  testWidgets('tree가 없으면(테스트 셸) 접기 버튼이 없다', (tester) async {
    await pumpApp(tester);
    expect(find.byKey(const ValueKey('topbar-sidebar')), findsNothing);
  });

  testWidgets('사이드바 머리(설정 옆)에 [+ 새 세션] 버튼이 없다', (tester) async {
    await pumpApp(tester, sessions: [session('work1111')]);
    expect(find.byKey(const ValueKey('topbar-new-session')), findsNothing);
    expect(find.descendant(of: find.byType(SidebarHeader), matching: find.text(ko.newSession)), findsNothing);
    expect(find.descendant(of: find.byType(SidebarHeader), matching: find.byIcon(Icons.add)), findsNothing);
  });

  // 2026-12-01 (DESIGN.md 13장): 앱 자체 단축키는 없다. 키는 모두 Claude Code로 간다.
  testWidgets('N 키를 눌러도 새 세션 창이 뜨지 않는다 (앱 단축키 없음)', (tester) async {
    await pumpApp(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.pumpAndSettle();
    expect(find.text(ko.newTitle), findsNothing);
  });

  testWidgets('연결되지 않았으면 화면 메뉴·세션 수 칩이 없다', (tester) async {
    await pumpApp(tester, status: ConnectionStatus.serverDown);
    expect(find.byKey(const ValueKey('view-dashboard')), findsNothing);
    expect(find.byKey(const ValueKey('topbar-inbox')), findsNothing);
    expect(find.byKey(const ValueKey('topbar-working')), findsNothing);
  });

  testWidgets('세션 수 칩: 대기(주황, 누르면 승인함) · 작업 · 준비 · 완료', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [
        session('work1111'),
        session('redy1111', status: Status.starting),
        waiting('input111', Status.needsInput, const Duration(minutes: 9)),
        waiting('perm1111', Status.needsPermission, const Duration(seconds: 5)),
      ],
    );
    // 아이콘만이 아니라 글자: "대기 2". 채운 캡슐 없이 주황 글자 + 주황 밑줄(2026-12-05 사용자 요청).
    final pill = find.byKey(const ValueKey('topbar-inbox'));
    expect(find.descendant(of: pill, matching: find.text(ko.inboxWaiting(2))), findsOneWidget);
    expect(ko.inboxWaiting(2), '대기 2');
    expect(en.inboxWaiting(2), '2 waiting');
    expect(find.byTooltip(ko.inboxOpenTip(2)), findsOneWidget);
    final pal = tester.element(pill).pal;
    final box = tester.widget<Container>(find.descendant(of: pill, matching: find.byType(Container)).first);
    final deco = box.decoration! as BoxDecoration;
    expect(deco.color, isNull, reason: '채운 캡슐 없음');
    final border = deco.border! as Border;
    expect(border.bottom.color, pal.hot, reason: '밑줄');
    expect(border.top, BorderSide.none);
    expect(
      tester.widget<Text>(find.descendant(of: pill, matching: find.text(ko.inboxWaiting(2)))).style?.color,
      pal.hot,
    );
    // 작업·준비·완료 칩: countByGroup 규칙(작업 = working, 준비 = starting, 완료 = idle+ended).
    expect(find.descendant(of: find.byKey(const ValueKey('topbar-working')), matching: find.text(ko.chipWorking(1))),
        findsOneWidget);
    final ready = find.byKey(const ValueKey('topbar-ready'));
    expect(find.descendant(of: ready, matching: find.text(ko.chipReady(1))), findsOneWidget);
    expect(ko.chipReady(1), '준비 1');
    expect(en.chipReady(1), '1 ready');
    // 준비됨이 없으면 준비 칩은 칸을 차지하지 않는다.
    c.board.replace(projects, [session('work1111')]);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pump();
    expect(ready, findsNothing);
    c.board.replace(projects, [
      session('work1111'),
      waiting('input111', Status.needsInput, const Duration(minutes: 9)),
      waiting('perm1111', Status.needsPermission, const Duration(seconds: 5)),
    ]);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pump();
    expect(find.descendant(of: find.byKey(const ValueKey('topbar-done')), matching: find.text(ko.chipDone(0))),
        findsOneWidget);
    expect(ko.chipWorking(1), '작업 1');
    expect(en.chipDone(3), '3 done');
    await tester.tap(pill);
    await tester.pump();
    expect(c.focused, isNull);
    expect(find.byKey(const ValueKey('approval-inbox')), findsOneWidget);
    expect(c.answers, isEmpty, reason: '여는 것만, 응답은 버튼을 눌렀을 때만');
    String wait(String id) => '${tester.widget<Text>(find.descendant(of: find.byKey(ValueKey('approval-wait-$id')), matching: find.byType(Text))).data}';
    expect(wait('input111'), ko.waitFor(const Duration(minutes: 9)));
    expect(wait('perm1111'), ko.waitFor(Duration.zero));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('approval-inbox')),
        matching: find.text(ko.permAllow),
      ),
    );
    await tester.pump();
    expect(c.answers, [('perm1111', Decision.allow, null)]);
    expect(c.focused, isNull);
  });

  testWidgets('새 요청 팝업을 닫아도 허용하지 않고 만료된 요청은 지운다', (tester) async {
    final c = await pumpApp(tester, sessions: [session('work1111')]);
    c.board.replace(projects, [
      waiting('perm1111', Status.needsPermission, Duration.zero),
    ]);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pump();
    await tester.pump();
    final popup = find.byKey(const ValueKey('approval-popup'));
    expect(popup, findsOneWidget);
    await tester.tap(
      find.descendant(of: popup, matching: find.byTooltip(ko.panelClose)),
    );
    await tester.pump();
    await tester.pump();
    expect(popup, findsNothing);
    expect(c.answers, isEmpty);
    await tester.tap(find.byKey(const ValueKey('topbar-inbox')));
    await tester.pumpAndSettle();
    c.board.replace(projects, [session('work1111')]);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pump();
    expect(find.text(ko.permAllow), findsNothing);
    expect(find.text(ko.approvalEmpty), findsOneWidget);
  });

  testWidgets('대기가 없으면 "대기 0"이 흐리게 보이고 눌러도 아무것도 열지 않는다', (tester) async {
    final c = await pumpApp(tester, sessions: [session('work1111')]);
    final pill = find.byKey(const ValueKey('topbar-inbox'));
    expect(find.descendant(of: pill, matching: find.text(ko.inboxWaiting(0))), findsOneWidget);
    final pal = tester.element(pill).pal;
    // 이름은 흐리게, 수는 fg2 (아래 "가로 줄" 테스트).
    expect(tester.widget<Text>(find.descendant(of: pill, matching: find.text(ko.inboxWaiting(0)))).style?.color, pal.muted);
    await tester.tap(pill);
    await tester.pump();
    expect(c.focused, isNull);
    c.board.replace(projects, [waiting('input111', Status.needsInput, const Duration(seconds: 3))]);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pumpAndSettle();
    expect(find.descendant(of: pill, matching: find.text(ko.inboxWaiting(1))), findsOneWidget);
  });

  testWidgets('가로 줄: 작업·준비·완료와 대기 0은 알약 없이 글자, 수에만 상태 색', (tester) async {
    await pumpApp(tester, sessions: [session('work1111'), session('redy1111', status: Status.starting)]);
    final pal = tester.element(find.byKey(const ValueKey('topbar-working'))).pal;
    for (final (key, color) in [
      ('topbar-working', pal.run),
      ('topbar-ready', pal.ready),
      ('topbar-done', pal.ok),
      ('topbar-inbox', pal.fg2),
    ]) {
      final item = find.byKey(ValueKey(key));
      final boxes = tester.widgetList<Container>(find.descendant(of: item, matching: find.byType(Container)));
      expect(boxes.where((b) => b.decoration != null), isEmpty, reason: '$key: 알약 없음');
      final span = tester.widget<Text>(find.descendant(of: item, matching: find.byType(Text))).textSpan!;
      final digits = <Color?>[];
      span.visitChildren((s) {
        if (s is TextSpan && s.text != null && RegExp(r'^\d+$').hasMatch(s.text!)) digits.add(s.style?.color);
        return true;
      });
      expect(digits, [color], reason: '$key: 수 색');
    }
  });

  testWidgets('대기 칩은 0에서 생길 때 한 번만 짧게 강조한다. 애니메이션 줄이기면 생략', (tester) async {
    // 공통 설정(애니메이션 줄이기 켬): 움직임이 없다.
    final c = await pumpApp(tester, sessions: [waiting('input111', Status.needsInput, const Duration(seconds: 3))]);
    // 보드의 worktree 패널이 처음 읽는 동안 도는 표시가 끝나기를 기다린다.
    await tester.pump();
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);

    // 줄이기를 끄고 다시 생기게 하면 한 번 움직이고 끝난다(끝없이 돌지 않아 pumpAndSettle이 끝난다).
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures();
    c.board.replace(projects, const []);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pump();
    expect(find.descendant(of: find.byKey(const ValueKey('topbar-inbox')), matching: find.text(ko.inboxWaiting(0))),
        findsOneWidget);
    c.board.replace(projects, [waiting('input111', Status.needsInput, const Duration(seconds: 3))]);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpAndSettle();
    expect(tester.hasRunningAnimations, isFalse);
    // 수가 바뀌는 것만으로는 다시 강조하지 않는다.
    c.board.replace(projects, [
      waiting('input111', Status.needsInput, const Duration(seconds: 3)),
      waiting('input222', Status.needsInput, const Duration(seconds: 2)),
    ]);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
    expect(
      find.descendant(of: find.byKey(const ValueKey('topbar-inbox')), matching: find.text(ko.inboxWaiting(2))),
      findsOneWidget,
    );
  });

  group('넘치지 않는다', () {
    for (final lang in AppLanguage.values) {
      for (final light in [false, true]) {
        for (final size in const [Size(1400, 900), Size(1100, 700), Size(900, 600), Size(640, 480)]) {
          testWidgets('${lang.name} ${light ? 'light' : 'dark'} ${size.width.toInt()}', (tester) async {
            setLanguage(lang);
            final t = ThemeController(SettingsStore(null));
            await t.setChoice(light ? ThemeChoice.light : ThemeChoice.dark);
            await pumpApp(
              tester,
              theme: t,
              size: size,
              sessions: [for (var i = 0; i < 12; i++) waiting('w$i', Status.needsInput, Duration(minutes: i))],
            );
            expectClean(tester);
            expectTopBarInvariants(tester, lang == AppLanguage.en ? en : ko, size.width);
          });
        }
      }
    }
  });

  // D·: 실제 앱처럼 창 버튼이 있는 상단 바.
  group('창 버튼이 있는 상단 바 배치', () {
    const channel = MethodChannel(WindowChrome.channelName);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    Future<void> pumpChrome(WidgetTester tester, double w, {List<Session> sessions = const []}) async {
      messenger.setMockMethodCallHandler(channel, (call) async => call.method == 'isMaximized' ? false : null);
      tester.view.physicalSize = Size(w, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final c = FakeController();
      addTearDown(c.dispose);
      c.board.replace(projects, sessions);
      c.debugSet(status: ConnectionStatus.open);
      final chrome = WindowChrome();
      addTearDown(chrome.dispose);
      await tester.pumpWidget(PitwallApp(controller: c, theme: ThemeController(SettingsStore(null)), chrome: chrome));
    }

    for (final lang in [AppLanguage.ko, AppLanguage.en]) {
      for (final w in const [640.0, 800.0, 1000.0, 1280.0, 1920.0, 3840.0]) {
        testWidgets('${lang.name} ${w.toInt()}: 넘침 없음, 닫기 버튼은 오른쪽 끝, 칩 글자가 보인다', (tester) async {
          setLanguage(lang);
          addTearDown(() => setLanguage(AppLanguage.ko));
          await pumpChrome(
            tester,
            w,
            sessions: [for (var i = 0; i < 3; i++) waiting('w$i', Status.needsInput, Duration(minutes: i))],
          );
          expectClean(tester);
          expect(tester.getRect(find.byKey(const ValueKey('window-close'))).right, w);
          expectTopBarInvariants(tester, lang == AppLanguage.en ? en : ko, w);
          // 칩은 사이드바 폭 안에서 넘치면 다음 줄로 간다. 창 폭과 상관없이 라벨이 보인다.
          expect(
            find.descendant(of: find.byKey(const ValueKey('topbar-working')), matching: find.text((lang == AppLanguage.en ? en : ko).chipWorking(0))),
            findsOneWidget,
          );
        });
      }
    }

    testWidgets('en 640: 넘치지 않고 칩 넷(준비 포함)의 글자가 모두 보인다', (tester) async {
      setLanguage(AppLanguage.en);
      addTearDown(() => setLanguage(AppLanguage.ko));
      await pumpChrome(
        tester,
        640,
        sessions: [
          for (var i = 0; i < 3; i++) waiting('w$i', Status.needsInput, Duration(minutes: i)),
          session('redy1111', status: Status.starting),
        ],
      );
      expect(find.byKey(const ValueKey('topbar-ready')), findsOneWidget);
      final pill = find.byKey(const ValueKey('topbar-inbox'));
      expect(find.descendant(of: pill, matching: find.text(en.inboxWaiting(3))), findsOneWidget);
      expect(find.text(en.chipReady(1)), findsOneWidget);
      expect(find.text(en.chipDone(0)), findsOneWidget);
      // 칩은 모두 사이드바 안, 한 줄(2026-12-05 사용자 요청).
      final side = tester.getRect(find.byType(Sidebar));
      final first = tester.getRect(find.byKey(const ValueKey('topbar-inbox')));
      for (final k in ['topbar-inbox', 'topbar-working', 'topbar-ready', 'topbar-done']) {
        final r = tester.getRect(find.byKey(ValueKey(k)));
        expect(r.right, lessThanOrEqualTo(side.right), reason: k);
        expect(r.center.dy, closeTo(first.center.dy, 0.5), reason: '$k: 한 줄');
      }
      expectClean(tester);
    });
  });
}

/// 어느 폭에서나 지키는 창 틀 규칙 (E).
void expectTopBarInvariants(WidgetTester tester, Strings s, double w) {
  expect(find.byKey(const ValueKey('topbar-search')), findsNothing);
  // 칩 묶음은 사이드바 안에 있다.
  final chips = tester.getRect(find.byKey(const ValueKey('topbar-right')));
  expect(chips.right, lessThanOrEqualTo(Sidebar.width));
  // 화면 전환은 사이드바 화면 메뉴에만 있다(머리에는 없다).
  final bar = find.byType(SidebarHeader);
  expect(find.descendant(of: bar, matching: find.byKey(const ValueKey('view-dashboard'))), findsNothing);
  expect(find.descendant(of: bar, matching: find.byKey(const ValueKey('view-jira'))), findsNothing);
  expect(find.descendant(of: bar, matching: find.text(s.viewDashboard)), findsNothing);
}
