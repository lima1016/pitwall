// 맨 위 줄 하나 (2026-12-05 사용자 요청): 보드·대시보드·크게 보기에서 화면 머리 줄(탭 줄)이 창 맨 위 줄을 겸한다.
// 셸의 창 버튼 줄은 없고, 창 버튼은 그 줄 오른쪽 끝. 오른쪽 패널은 그 줄 아래부터. 대시보드 제목은 한 번.

import 'dart:ui' show Tristate;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/main.dart';
import 'package:pitwall_app/notify/desktop_shell.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/ui/board_view.dart' show TopBar;
import 'package:pitwall_app/ui/focus_screen.dart' show SplitPaneView;

import '../widget_test.dart' show FakeController, projects, session;
import 'language_test.dart' show expectClean;

const strip = ValueKey('window-strip');
const close = ValueKey('window-close');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('window_manager');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<FakeController> pumpChrome(WidgetTester tester, double w, {int sessions = 1}) async {
    messenger.setMockMethodCallHandler(channel, (call) async => call.method == 'isMaximized' ? false : null);
    tester.view.physicalSize = Size(w, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = FakeController();
    addTearDown(c.dispose);
    c.board.replace(projects, [for (var i = 1; i <= sessions; i++) session('tag-$i', tag: 'tag-$i')]);
    c.debugSet(status: ConnectionStatus.open);
    final chrome = WindowChrome();
    addTearDown(chrome.dispose);
    await tester.pumpWidget(PitwallApp(controller: c, theme: ThemeController(SettingsStore(null)), chrome: chrome));
    await tester.pump();
    return c;
  }

  /// 창 버튼이 창 오른쪽 위 끝에 하나.
  void expectButtonsTopRight(WidgetTester tester, double w) {
    expect(find.byKey(strip), findsNothing);
    expect(find.byKey(close), findsOneWidget);
    final r = tester.getRect(find.byKey(close));
    expect(r.top, 0);
    expect(r.right, w);
  }

  group('보드', () {
    for (final w in const [1600.0, 1024.0]) {
      testWidgets('${w.toInt()}: 제목·필터 줄이 맨 위 줄, 따로 된 제목 줄 없음, worktree 패널은 그 아래', (tester) async {
        await pumpChrome(tester, w);
        expectButtonsTopRight(tester, w);
        expect(find.byType(TopBar), findsNothing, reason: '"세션" 제목 줄 없음');
        final head = tester.getRect(find.byKey(const ValueKey('board-head')));
        expect(head.top, 0);
        expect(head.height, 35);
        // 상태 탭은 머리 줄이 아니라 본문 맨 위에 있다(#262).
        final filter = tester.getRect(find.byKey(const ValueKey('board-filter-all')));
        expect(filter.top, greaterThanOrEqualTo(36));
        if (w >= 1600) {
          final panel = tester.getRect(find.byKey(const ValueKey('board-right-panel')));
          expect(panel.top, 36, reason: '패널은 맨 위 줄 아래');
          expect(panel.right, w);
        }
        expectClean(tester);
      });
    }
  });

  group('프로젝트 빈 화면', () {
    testWidgets('이름·[+] 줄이 맨 위 줄, 창 버튼은 그 줄 끝(빈 줄 없음)', (tester) async {
      final c = await pumpChrome(tester, 1280, sessions: 0);
      c.openProject(projects.first.id);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey('project-home')), findsOneWidget);
      expectButtonsTopRight(tester, 1280);
      expect(find.byType(TopBar), findsNothing, reason: '따로 된 머리 줄 없음');
      final add = tester.getRect(find.byKey(const ValueKey('home-tab-new')));
      expect(add.bottom, lessThanOrEqualTo(36), reason: '[+]가 맨 위 줄 안');
      expectClean(tester);
    });
  });

  group('대시보드', () {
    testWidgets('제목은 맨 위 줄에 한 번, [새로고침]은 창 버튼 앞', (tester) async {
      final c = await pumpChrome(tester, 1280);
      c.setView(AppView.dashboard);
      await tester.pump();
      await tester.pump();
      expectButtonsTopRight(tester, 1280);
      expect(find.byType(TopBar), findsNothing);
      expect(find.byKey(const ValueKey('dash-head')), findsOneWidget);
      expect(tester.getRect(find.byKey(const ValueKey('dash-head'))).top, 0);
      final title = find.descendant(of: find.byKey(const ValueKey('dash-head')), matching: find.text(ko.dashManageTitle));
      expect(title, findsOneWidget);
      final refresh = tester.getRect(find.byKey(const ValueKey('dash-remeasure')));
      expect(refresh.bottom, lessThanOrEqualTo(36));
      expect(refresh.right, lessThanOrEqualTo(tester.getRect(find.byKey(close)).left));
      expect(find.byKey(const ValueKey('resume-chip')), findsNothing, reason: '세션을 보다 오지 않았다');
      expectClean(tester);
    });

    testWidgets('세션을 보다 오면 제목 옆에 돌아가기 칩', (tester) async {
      final c = await pumpChrome(tester, 1280);
      await tester.tap(find.text('feat/tag-1'));
      await tester.pump();
      c.setView(AppView.dashboard);
      await tester.pump();
      await tester.pump();
      final chip = find.descendant(of: find.byKey(const ValueKey('dash-head')), matching: find.byKey(const ValueKey('resume-chip')));
      expect(chip, findsOneWidget);
      expect(
        tester.getRect(chip).left,
        greaterThan(tester.getRect(find.byKey(const ValueKey('dash-title'))).right),
      );
      expectClean(tester);
    });
  });

  group('크게 보기 오른쪽 패널', () {
    testWidgets('패널은 탭 줄 아래부터, 첫 줄은 밑줄 탭(36)', (tester) async {
      await pumpChrome(tester, 1600);
      await tester.tap(find.text('feat/tag-1'));
      await tester.pump();
      expectButtonsTopRight(tester, 1600);
      final panel = tester.getRect(find.byKey(const ValueKey('right-panel')));
      expect(panel.top, 36);
      final head = tester.getRect(find.byKey(const ValueKey('right-panel-head')));
      expect(head.top, 36);
      expect(head.height, 36);
      for (final id in const ['files', 'worktrees', 'history']) {
        expect(find.byKey(ValueKey('right-panel-tab-$id')), findsOneWidget);
      }
      // 패널 위 칸도 탭 줄과 같은 높이·위치 (빈 끌기 영역 + 창 버튼).
      final cap = tester.getRect(find.byKey(const ValueKey('focus-window-row')));
      final tabs = tester.getRect(find.byKey(ValueKey('pane-tabs-${tester.widget<SplitPaneView>(find.byType(SplitPaneView)).paneId}')));
      expect((cap.top, cap.height), (tabs.top, tabs.height));
      expectClean(tester);
    });

    testWidgets('밑줄 탭을 누르면 그 탭으로 바뀐다', (tester) async {
      final c = await pumpChrome(tester, 1600);
      await tester.tap(find.text('feat/tag-1'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('right-panel-tab-history')));
      await tester.pump();
      expect(c.rightPanelTab.name, 'history');
      final on = tester.getSemantics(find.byKey(const ValueKey('right-panel-tab-history-option')));
      expect(on.flagsCollection.isSelected, Tristate.isTrue);
    });
  });
}
