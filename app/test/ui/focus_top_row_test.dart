// 크게 보기 한 칸: 탭 줄이 창 맨 위 줄을 겸한다(창 버튼 줄 따로 없음), 터미널은 카드·여백 없이 꽉 (2026-12-05 사용자 요청).
// 보드·대시보드·분할은 window_top_row_test.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/main.dart';
import 'package:pitwall_app/notify/desktop_shell.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/split_layout.dart' show DropEdge;
import 'package:pitwall_app/ui/right_panel.dart' show rightPanelWidth;
import 'package:xterm2/xterm.dart' show TerminalView;

import '../widget_test.dart' show FakeController, projects, session;
import 'language_test.dart' show expectClean;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('window_manager');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<FakeController> pumpChrome(WidgetTester tester, double w) async {
    messenger.setMockMethodCallHandler(channel, (call) async => call.method == 'isMaximized' ? false : null);
    tester.view.physicalSize = Size(w, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = FakeController();
    addTearDown(c.dispose);
    c.board.replace(projects, [session('tag-1', tag: 'tag-1')]);
    c.debugSet(status: ConnectionStatus.open);
    final chrome = WindowChrome();
    addTearDown(chrome.dispose);
    await tester.pumpWidget(PitwallApp(controller: c, theme: ThemeController(SettingsStore(null)), chrome: chrome));
    return c;
  }

  Future<void> openTerminal(WidgetTester tester) async {
    await tester.tap(find.text('feat/tag-1'));
    await tester.pump();
    expect(find.byType(TerminalView), findsOneWidget);
  }

  for (final w in const [1600.0, 900.0]) {
    testWidgets('${w.toInt()}: 한 칸 크게 보기는 창 버튼 줄이 없고 탭과 창 버튼이 맨 위 한 줄', (tester) async {
      await pumpChrome(tester, w);
      await openTerminal(tester);
      expect(find.byKey(const ValueKey('window-strip')), findsNothing);
      final tab = tester.getRect(find.byKey(const ValueKey('focus-tab-tag-1')));
      final close = tester.getRect(find.byKey(const ValueKey('window-close')));
      expect(close.top, 0);
      expect(close.right, w);
      expect(tab.top, lessThan(close.bottom), reason: '탭이 창 버튼과 같은 줄');
      expectClean(tester);
    });
  }

  testWidgets('좌우로 나누면 왼쪽 칸 탭 줄도 끌어 창을 옮긴다, 창 버튼은 오른쪽 칸에만', (tester) async {
    // worktree 패널이 접힌 폭: 창 버튼이 오른쪽 위 칸 탭 줄에 붙는다.
    final c = await pumpChrome(tester, 900);
    c.board.replace(projects, [session('tag-1', tag: 'tag-1'), session('tag-2', tag: 'tag-2')]);
    await tester.pump();
    await openTerminal(tester);
    c.openSession(c.board.byKey('tag-2')!);
    await tester.pump();
    c.dropTab(c.split!.activeId, c.board.byKey('tag-2')!, DropEdge.right);
    await tester.pump();
    await tester.pump();
    final rows = find.byWidgetPredicate(
      (w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('pane-tabs-'),
    );
    expect(rows, findsNWidgets(2));
    final firstLeft = tester.getRect(rows.at(0)).left < tester.getRect(rows.at(1)).left;
    final left = rows.at(firstLeft ? 0 : 1);
    final right = rows.at(firstLeft ? 1 : 0);
    expect(find.descendant(of: left, matching: find.byKey(const ValueKey('titlebar-drag'))), findsOneWidget);
    expect(find.descendant(of: right, matching: find.byKey(const ValueKey('titlebar-drag'))), findsOneWidget);
    expect(find.descendant(of: left, matching: find.byKey(const ValueKey('window-close'))), findsNothing);
    expect(find.descendant(of: right, matching: find.byKey(const ValueKey('window-close'))), findsOneWidget);
    expectClean(tester);
  });

  testWidgets('터미널은 카드·여백 없이 탭 줄 바로 아래, 오른쪽 패널 선까지', (tester) async {
    await pumpChrome(tester, 1600);
    await openTerminal(tester);
    final term = tester.getRect(find.byType(TerminalView));
    final tabs = tester.getRect(
      find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('pane-tabs-')),
    );
    expect(term.top, tabs.bottom);
    expect(tabs.height, 36, reason: '탭 줄은 탭(28) 위아래 4씩');
    expect(term.right, 1600 - rightPanelWidth);
    // 키 안내 아이콘·문구는 없다 (2026-12-08 사용자 결정).
    expect(find.byKey(const ValueKey('footer-keys')), findsNothing);
  });
}
