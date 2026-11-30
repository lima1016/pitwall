// 상단 바 구성 (DESIGN.md 8.1 "M6.0 UI 개편" 상단 바 구성): 보드/대시보드 탭, 찾기 자리(동작 없음),
// [+ 새 세션](N), 대기 인박스 버튼. 라이트·다크, 한·영, 좁은 창에서 넘치지 않는다.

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
    await tester.tap(find.byKey(const ValueKey('view-dashboard')));
    await tester.pump();
    expect(c.view, AppView.dashboard);
    await tester.tap(find.byKey(const ValueKey('view-board')));
    await tester.pump();
    expect(c.view, AppView.board);
  });

  testWidgets('찾기 자리: Ctrl K 표시, 눌러도 아무 일 없고 "곧 지원" 툴팁', (tester) async {
    final c = await pumpApp(tester);
    expect(find.text(ko.searchPlaceholder), findsOneWidget);
    expect(find.text('Ctrl K'), findsOneWidget);
    expect(find.byTooltip(ko.soon), findsWidgets);
    await tester.tap(find.text(ko.searchPlaceholder));
    await tester.pumpAndSettle();
    expect(c.view, AppView.board);
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('[+ 새 세션]은 새 세션 창을 연다', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byKey(const ValueKey('topbar-new-session')));
    await tester.pumpAndSettle();
    expect(find.text(ko.newTitle), findsOneWidget);
  });

  testWidgets('프로젝트가 없으면 [+ 새 세션]은 프로젝트 추가 창을 연다', (tester) async {
    final c = await pumpApp(tester);
    c.board.replace(const [], const []);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('topbar-new-session')));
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

  testWidgets('연결되지 않았으면 탭이 없고 [+ 새 세션]은 막힌다', (tester) async {
    await pumpApp(tester, status: ConnectionStatus.serverDown);
    expect(find.byKey(const ValueKey('view-board')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('topbar-new-session')), warnIfMissed: false);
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
        testWidgets('${lang.name} ${w.toInt()}: 넘침 없음, 오른쪽 묶음은 끝, 찾기는 범위 안·가운데', (tester) async {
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
          final bar = find.byKey(const ValueKey('topbar-search'));
          if (w >= 1280) {
            expect(bar, findsOneWidget, reason: '넓으면 찾기 자리가 펼쳐져 있다');
            final r = tester.getRect(bar);
            // 양쪽 묶음과 안 겹치면 창 전체 폭의 가운데, 겹치면 그 사이 남는 공간의 가운데.
            final a = tester.getRect(find.byType(Segmented<AppView>)).right + AppTopBar.gap;
            final b = tester.getRect(find.byKey(const ValueKey('topbar-new-session'))).left - AppTopBar.gap;
            final fits = w / 2 - r.width / 2 >= a && w / 2 + r.width / 2 <= b;
            if (w >= 1920) expect(fits, isTrue, reason: '넓은 창에서는 겹칠 일이 없다');
            expect((r.center.dx - (fits ? w / 2 : (a + b) / 2)).abs(), lessThanOrEqualTo(1), reason: '가운데');
          }
        });
      }
    }

    testWidgets('en 640: 찾기는 돋보기로 접히고 세그먼트·[+ 새 세션]은 아이콘만', (tester) async {
      setLanguage(AppLanguage.en);
      addTearDown(() => setLanguage(AppLanguage.ko));
      await pumpChrome(tester, 640);
      expect(find.byKey(const ValueKey('topbar-search')), findsNothing);
      expect(find.byTooltip(en.searchIconTip), findsOneWidget);
      // 빈 보드에도 [+ 새 세션]이 있으므로 상단 바 안만 본다.
      expect(find.descendant(of: find.byType(AppTopBar), matching: find.text(en.newSession)), findsNothing);
      expect(find.byTooltip(en.newSessionTip), findsOneWidget);
      expect(find.text(en.viewBoard), findsNothing);
      expect(find.byTooltip(en.viewBoard), findsOneWidget);
    });

    testWidgets('en 640: 인박스 알약은 수만 보인다', (tester) async {
      setLanguage(AppLanguage.en);
      addTearDown(() => setLanguage(AppLanguage.ko));
      await pumpChrome(
        tester,
        640,
        sessions: [for (var i = 0; i < 3; i++) waiting('w$i', Status.needsInput, Duration(minutes: i))],
      );
      final pill = find.byKey(const ValueKey('topbar-inbox'));
      expect(find.descendant(of: pill, matching: find.text('3')), findsOneWidget);
      expect(find.descendant(of: pill, matching: find.text(en.inboxWaiting(3))), findsNothing);
      expect(find.byTooltip(en.inboxOpenTip(3)), findsOneWidget);
      expectClean(tester);
    });

    testWidgets('창을 줄이면 찾기 자리가 부드럽게 줄어든다(최대 360, 최소 180)', (tester) async {
      final widths = <double>[];
      for (final w in const [1600.0, 1200.0, 1100.0, 1000.0, 960.0]) {
        await pumpChrome(tester, w);
        final bar = find.byKey(const ValueKey('topbar-search'));
        if (bar.evaluate().isEmpty) break;
        widths.add(tester.getSize(bar).width);
      }
      expect(widths.first, AppTopBar.searchMax);
      expect(widths, everyElement(inInclusiveRange(AppTopBar.searchMin, AppTopBar.searchMax)));
      for (var i = 1; i < widths.length; i++) {
        expect(widths[i], lessThanOrEqualTo(widths[i - 1]));
      }
      expect(widths.toSet().length, greaterThan(1), reason: '한 번에 사라지지 않고 줄어든다');
    });
  });
}

/// 어느 폭에서나 지키는 상단 바 규칙 (E).
void expectTopBarInvariants(WidgetTester tester, Strings s, double w) {
  final bar = find.byKey(const ValueKey('topbar-search'));
  final icon = find.byKey(const ValueKey('topbar-search-icon'));
  expect(bar.evaluate().length + icon.evaluate().length, 1, reason: '찾기 자리나 돋보기 중 하나만');
  final newBtn = tester.getRect(find.byKey(const ValueKey('topbar-new-session')));
  final seg = find.byType(Segmented<AppView>);
  if (bar.evaluate().isNotEmpty) {
    final r = tester.getRect(bar);
    expect(r.width, inInclusiveRange(AppTopBar.searchMin, AppTopBar.searchMax));
    expect(r.right, lessThanOrEqualTo(newBtn.left), reason: '오른쪽 묶음과 겹치지 않는다');
    if (seg.evaluate().isNotEmpty) expect(r.left, greaterThanOrEqualTo(tester.getRect(seg).right));
  } else {
    expect(find.byTooltip(s.searchIconTip), findsOneWidget);
  }
  // 접히는 순서: 찾기 → 세그먼트·[+ 새 세션]. 버튼이 아이콘만이면 찾기도 접혀 있다.
  if (find.descendant(of: find.byType(AppTopBar), matching: find.text(s.newSession)).evaluate().isEmpty) {
    expect(bar, findsNothing);
    expect(find.byTooltip(s.newSessionTip), findsOneWidget);
  }
}
