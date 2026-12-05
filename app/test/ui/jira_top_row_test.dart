// Jira 화면: 가운데 머리 줄(제목·개수·검색·필터·↻)이 창 맨 위 줄을 겸한다(창 버튼 줄 따로 없음, 2026-12-05 사용자 요청).
// 머리 줄은 상세 칸 위까지 가고 창 버튼은 그 오른쪽 끝, 상세 칸은 머리 줄 아래부터. 다른 화면은 그대로.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/main.dart';
import 'package:pitwall_app/notify/desktop_shell.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';

import '../state/jira_fake.dart';
import '../widget_test.dart' show FakeController, projects, session;
import 'language_test.dart' show expectClean;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('window_manager');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<FakeController> pumpChrome(WidgetTester tester, double w, {bool jira = true}) async {
    messenger.setMockMethodCallHandler(channel, (call) async => call.method == 'isMaximized' ? false : null);
    tester.view.physicalSize = Size(w, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = FakeController();
    addTearDown(c.dispose);
    c.board.replace(projects, [session('tag-1', tag: 'tag-1')]);
    c.debugSet(status: ConnectionStatus.open);
    c.jira.hasJira = true;
    c.jiraWorkspaceApiOverride = FakeWorkspaceApi();
    final chrome = WindowChrome();
    addTearDown(chrome.dispose);
    await tester.pumpWidget(PitwallApp(controller: c, theme: ThemeController(SettingsStore(null)), chrome: chrome));
    if (jira) {
      c.setView(AppView.jira);
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
      // J2 목록("맡은 일")을 연다.
      await tester.tap(find.byKey(const ValueKey('jira-nav-mine-assigned')));
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
    }
    return c;
  }

  testWidgets('보드도 따로 된 창 버튼 줄 없이 머리 줄 끝에 창 버튼', (tester) async {
    await pumpChrome(tester, 1600, jira: false);
    expect(find.byKey(const ValueKey('window-strip')), findsNothing);
    expect(find.byKey(const ValueKey('board-head')), findsOneWidget);
    expect(tester.getRect(find.byKey(const ValueKey('window-close'))).top, 0);
  });

  for (final w in const [1600.0, 1024.0]) {
    testWidgets('${w.toInt()}: Jira 화면은 창 버튼 줄이 없고 머리 줄과 창 버튼이 맨 위 한 줄', (tester) async {
      await pumpChrome(tester, w);
      expect(find.byKey(const ValueKey('window-strip')), findsNothing);
      expect(find.byKey(const ValueKey('jira-window-row')), findsOneWidget);
      final refresh = tester.getRect(find.byKey(const ValueKey('jira-refresh')));
      final close = tester.getRect(find.byKey(const ValueKey('window-close')));
      expect(close.top, 0);
      expect(close.right, w);
      expect(refresh.top, lessThan(close.bottom), reason: '↻가 창 버튼과 같은 줄');
      expect(refresh.right, lessThanOrEqualTo(close.left));
      expectClean(tester);
    });
  }

  testWidgets('상세 칸을 열어도 창 버튼은 머리 줄 끝에 있고 상세 칸은 머리 줄 아래부터', (tester) async {
    await pumpChrome(tester, 1600);
    await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    final pane = tester.getRect(find.byKey(const ValueKey('jira-detail-pane')));
    final close = tester.getRect(find.byKey(const ValueKey('window-close')));
    final refresh = tester.getRect(find.byKey(const ValueKey('jira-refresh')));
    expect(close.top, 0);
    expect(close.right, 1600);
    expect(refresh.right, greaterThan(pane.left), reason: '머리 줄이 상세 칸 위까지');
    expect(pane.top, greaterThanOrEqualTo(refresh.bottom));
    expect(pane.top, greaterThanOrEqualTo(close.bottom));
    expect(find.byKey(const ValueKey('window-close')), findsOneWidget, reason: '상세 칸 줄에 창 버튼을 두지 않는다');
    expectClean(tester);
  });
}
