// 상단 바 구성 (DESIGN.md 8.1 "M6.0 UI 개편" 상단 바 구성): 사이드바 접기, 보드/대시보드 탭(로고 바로 뒤),
// 새 세션 단축키 N(상단 바 버튼은 없다), 대기 인박스 버튼. 찾기 자리는 없다. 라이트·다크, 한·영, 좁은 창에서 넘치지 않는다.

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
import 'package:pitwall_app/ui/sidebar.dart' show Sidebar;
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/common.dart' show Segmented;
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
      stale: false,
      startedAt: null,
      updatedAt: t0.subtract(ago),
    );
  }

  testWidgets('보드/대시보드: 로고 칸 바로 뒤의 세그먼트 하나가 보기를 바꾼다', (tester) async {
    final c = await pumpApp(tester);
    expect(find.text(ko.viewBoard), findsOneWidget);
    expect(find.byType(Segmented<AppView>), findsOneWidget);
    final brand = tester.getRect(find.byKey(const ValueKey('titlebar-brand')));
    final seg = tester.getRect(find.byType(Segmented<AppView>));
    expect(seg.left - brand.right, inInclusiveRange(0, 8));
    // 로고 칸은 글자 폭만: 사이드바 폭(248)만큼 떨어져 있지 않다.
    expect(brand.right, lessThan(200));
    await tester.tap(find.byKey(const ValueKey('view-dashboard')));
    await tester.pump();
    expect(c.view, AppView.dashboard);
    await tester.tap(find.byKey(const ValueKey('view-board')));
    await tester.pump();
    expect(c.view, AppView.board);
  });

  testWidgets('찾기 자리·돋보기가 없다', (tester) async {
    for (final size in const [Size(1920, 900), Size(640, 480)]) {
      await pumpApp(tester, size: size);
      expect(find.byKey(const ValueKey('topbar-search')), findsNothing);
      expect(find.byKey(const ValueKey('topbar-search-icon')), findsNothing);
      expect(find.text('Ctrl K'), findsNothing);
      expect(find.descendant(of: find.byType(AppTopBar), matching: find.byIcon(Icons.search)), findsNothing);
    }
  });

  testWidgets('사이드바 접기: 로고 바로 뒤 버튼. 누르면 사이드바가 사라지고 가운데가 넓어진다. 다시 누르면 돌아온다', (tester) async {
    final tree = SidebarTree(SettingsStore(null));
    addTearDown(tree.dispose);
    await pumpApp(tester, tree: tree);
    final button = find.byKey(const ValueKey('topbar-sidebar'));
    expect(button, findsOneWidget);
    expect(find.byTooltip(ko.sidebarCollapse), findsOneWidget);
    final brand = tester.getRect(find.byKey(const ValueKey('titlebar-brand')));
    expect(tester.getRect(button).left - brand.right, inInclusiveRange(0, 8));
    expect(tester.getRect(find.byType(Segmented<AppView>)).left, greaterThan(tester.getRect(button).right));
    expect(find.byType(Sidebar), findsOneWidget);

    await tester.tap(button);
    await tester.pump();
    expect(tree.collapsed, isTrue);
    expect(find.byType(Sidebar), findsNothing);
    expect(find.byTooltip(ko.sidebarExpand), findsOneWidget);
    expectClean(tester);

    await tester.tap(button);
    await tester.pump();
    expect(tree.collapsed, isFalse);
    expect(find.byType(Sidebar), findsOneWidget);
  });

  testWidgets('접어 둔 상태로 켜면 처음부터 사이드바가 없다', (tester) async {
    final tree = SidebarTree(SettingsStore(null))..toggleCollapsed();
    addTearDown(tree.dispose);
    await pumpApp(tester, tree: tree);
    expect(find.byType(Sidebar), findsNothing);
    expect(find.byTooltip(ko.sidebarExpand), findsOneWidget);
  });

  testWidgets('tree가 없으면(테스트 셸) 접기 버튼이 없다', (tester) async {
    await pumpApp(tester);
    expect(find.byKey(const ValueKey('topbar-sidebar')), findsNothing);
  });

  testWidgets('상단 바(설정 옆)에 [+ 새 세션] 버튼이 없다', (tester) async {
    await pumpApp(tester, sessions: [session('work1111')]);
    expect(find.byKey(const ValueKey('topbar-new-session')), findsNothing);
    expect(find.descendant(of: find.byType(AppTopBar), matching: find.text(ko.newSession)), findsNothing);
    expect(find.descendant(of: find.byType(AppTopBar), matching: find.byIcon(Icons.add)), findsNothing);
  });

  testWidgets('프로젝트가 없으면 N 키는 프로젝트 추가 창을 연다', (tester) async {
    final c = await pumpApp(tester);
    c.board.replace(const [], const []);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byType(Dialog), matching: find.text(ko.addTitle)), findsOneWidget);
    expect(find.text(ko.newTitle), findsNothing);
  });

  testWidgets('N 키: 새 세션 창. 입력칸에 포커스가 있으면 양보한다', (tester) async {
    await pumpApp(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.pumpAndSettle();
    expect(find.text(ko.newTitle), findsOneWidget);
    // 창 안(입력칸)에서 n을 쳐도 창이 하나 더 뜨지 않는다.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.pumpAndSettle();
    expect(find.text(ko.newTitle), findsOneWidget);
  });

  testWidgets('수식키와 함께 누른 N은 무시한다', (tester) async {
    await pumpApp(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text(ko.newTitle), findsNothing);
  });

  testWidgets('연결되지 않았으면 탭이 없고 N 키도 막힌다', (tester) async {
    await pumpApp(tester, status: ConnectionStatus.serverDown);
    expect(find.byKey(const ValueKey('view-board')), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.pumpAndSettle();
    expect(find.text(ko.newTitle), findsNothing);
  });

  testWidgets('인박스 버튼: 대기 수 배지, 누르면 인박스 맨 위(권한 먼저) 세션 크게 보기', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [
        session('work1111'),
        waiting('input111', Status.needsInput, const Duration(minutes: 9)),
        waiting('perm1111', Status.needsPermission, const Duration(seconds: 5)),
      ],
    );
    // 아이콘만이 아니라 글자가 있는 주황 알약: "대기 2".
    final pill = find.byKey(const ValueKey('topbar-inbox'));
    expect(find.descendant(of: pill, matching: find.text(ko.inboxWaiting(2))), findsOneWidget);
    expect(ko.inboxWaiting(2), '대기 2');
    expect(en.inboxWaiting(2), '2 waiting');
    expect(find.byTooltip(ko.inboxOpenTip(2)), findsOneWidget);
    final pal = tester.element(pill).pal;
    final box = tester.widget<Container>(find.descendant(of: pill, matching: find.byType(Container)).first);
    final deco = box.decoration! as BoxDecoration;
    expect(deco.color, pal.hotBg);
    expect((deco.border! as Border).top.color, pal.hotLine);
    expect(
      tester.widget<Text>(find.descendant(of: pill, matching: find.text(ko.inboxWaiting(2)))).style?.color,
      pal.hot,
    );
    await tester.tap(pill);
    await tester.pump();
    expect(c.focused?.id, 'perm1111');
    expect(c.answers, isEmpty, reason: '여는 것만, 응답은 버튼을 눌렀을 때만');
  });

  testWidgets('대기가 없으면 인박스 버튼을 그리지 않는다. 생기면 나타난다', (tester) async {
    final c = await pumpApp(tester, sessions: [session('work1111')]);
    expect(find.byKey(const ValueKey('topbar-inbox')), findsNothing);
    expect(find.byIcon(Icons.inbox_outlined), findsNothing);
    c.board.replace(projects, [waiting('input111', Status.needsInput, const Duration(seconds: 3))]);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byKey(const ValueKey('topbar-inbox')), matching: find.text(ko.inboxWaiting(1))), findsOneWidget);
  });

  testWidgets('인박스 알약은 새로 생길 때 한 번만 짧게 강조한다. 애니메이션 줄이기면 생략', (tester) async {
    // 공통 설정(애니메이션 줄이기 켬): 움직임이 없다.
    final c = await pumpApp(tester, sessions: [waiting('input111', Status.needsInput, const Duration(seconds: 3))]);
    expect(tester.hasRunningAnimations, isFalse);

    // 줄이기를 끄고 다시 생기게 하면 한 번 움직이고 끝난다(끝없이 돌지 않아 pumpAndSettle이 끝난다).
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures();
    c.board.replace(projects, const []);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pump();
    expect(find.byKey(const ValueKey('topbar-inbox')), findsNothing);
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

  // D·E (DESIGN.md 8.1 "M6.0 UI 개편" 상단 바 배치): 실제 앱처럼 창 버튼이 있는 상단 바.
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
        testWidgets('${lang.name} ${w.toInt()}: 넘침 없음, 세그먼트는 로고 바로 뒤, 오른쪽 묶음은 끝', (tester) async {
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
          final brand = tester.getRect(find.byKey(const ValueKey('titlebar-brand')));
          expect(tester.getRect(find.byType(Segmented<AppView>)).left - brand.right, inInclusiveRange(0, 8));
          if (w >= 1000) {
            expect(
              find.descendant(of: find.byType(AppTopBar), matching: find.text((lang == AppLanguage.en ? en : ko).viewBoard)),
              findsOneWidget,
              reason: '넓으면 세그먼트 글자가 보인다',
            );
          }
        });
      }
    }

    testWidgets('en 640: 찾기 자리가 없어 인박스 알약 글자가 다 보인다', (tester) async {
      setLanguage(AppLanguage.en);
      addTearDown(() => setLanguage(AppLanguage.ko));
      await pumpChrome(
        tester,
        640,
        sessions: [for (var i = 0; i < 3; i++) waiting('w$i', Status.needsInput, Duration(minutes: i))],
      );
      final pill = find.byKey(const ValueKey('topbar-inbox'));
      expect(find.descendant(of: pill, matching: find.text(en.inboxWaiting(3))), findsOneWidget);
      expectClean(tester);
    });

    test('TopBarFit: 두 묶음 글자 폭 + 간격이 안 들어가면 아이콘(수)만', () {
      expect(TopBarFit.of(width: 400, left: 180, right: 200).compact, isFalse);
      expect(TopBarFit.of(width: 387, left: 180, right: 200).compact, isTrue);
      expect(TopBarFit.of(width: 388, left: 180, right: 200).compact, isFalse);
    });
  });
}

/// 어느 폭에서나 지키는 상단 바 규칙 (E).
void expectTopBarInvariants(WidgetTester tester, Strings s, double w) {
  expect(find.byKey(const ValueKey('topbar-search')), findsNothing);
  final right = tester.getRect(find.byKey(const ValueKey('topbar-right')));
  final seg = find.byType(Segmented<AppView>);
  if (seg.evaluate().isNotEmpty) {
    expect(tester.getRect(seg).right, lessThanOrEqualTo(right.left), reason: '오른쪽 묶음과 겹치지 않는다');
    // 세그먼트가 아이콘만이면 이름은 툴팁으로.
    if (find.descendant(of: find.byType(AppTopBar), matching: find.text(s.viewBoard)).evaluate().isEmpty) {
      expect(find.byTooltip(s.viewBoard), findsOneWidget);
    }
  }
}
