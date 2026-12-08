// 탭을 많이 띄워 탭 줄이 넘칠 때: 그냥 휠로 가로로 넘기고, 고른 탭은 보이게 따라간다.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/main.dart';
import 'package:pitwall_app/notify/desktop_shell.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';

import '../widget_test.dart' show FakeController, projects, session;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('window_manager');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  const n = 14;

  Future<FakeController> pumpTabs(WidgetTester tester) async {
    messenger.setMockMethodCallHandler(channel, (call) async => call.method == 'isMaximized' ? false : null);
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = FakeController();
    addTearDown(c.dispose);
    c.board.replace(projects, [for (var i = 1; i <= n; i++) session('tag-$i', tag: 'tag-$i')]);
    c.debugSet(status: ConnectionStatus.open);
    final chrome = WindowChrome();
    addTearDown(chrome.dispose);
    await tester.pumpWidget(PitwallApp(controller: c, theme: ThemeController(SettingsStore(null)), chrome: chrome));
    for (var i = 1; i <= n; i++) {
      c.openSession(c.board.byKey('tag-$i')!);
      await tester.pump();
    }
    await tester.pumpAndSettle();
    return c;
  }

  Finder strip() => find
      .descendant(
        of: find.byWidgetPredicate(
          (w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('pane-tabs-'),
        ),
        matching: find.byType(SingleChildScrollView),
      )
      .first;

  ScrollPosition position(WidgetTester tester) =>
      tester.state<ScrollableState>(find.descendant(of: strip(), matching: find.byType(Scrollable))).position;

  /// 탭이 탭 줄 보이는 곳 안에 다 들어와 있다.
  bool visible(WidgetTester tester, String tag) {
    final view = tester.getRect(strip());
    final tab = tester.getRect(find.byKey(ValueKey('focus-tab-$tag')));
    return tab.left >= view.left - 0.5 && tab.right <= view.right + 0.5;
  }

  testWidgets('탭이 넘치면 새로 연(고른) 탭이 보이게 탭 줄이 따라간다', (tester) async {
    await pumpTabs(tester);
    expect(position(tester).maxScrollExtent, greaterThan(0), reason: '탭이 넘친다');
    expect(visible(tester, 'tag-$n'), isTrue);
  });

  testWidgets('왼쪽 끝 탭을 고르면 다시 왼쪽으로 따라간다', (tester) async {
    final c = await pumpTabs(tester);
    c.openSession(c.board.byKey('tag-1')!);
    await tester.pumpAndSettle();
    expect(visible(tester, 'tag-1'), isTrue);
    expect(position(tester).pixels, 0);
  });

  testWidgets('탭 줄 위에서 그냥 휠을 굴리면 가로로 넘어간다', (tester) async {
    await pumpTabs(tester);
    final pos = position(tester);
    final before = pos.pixels;
    final at = tester.getCenter(strip());
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(at));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, -120))); // 위로 굴림 → 왼쪽
    await tester.pump();
    expect(pos.pixels, lessThan(before));
    final mid = pos.pixels;
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 60))); // 아래로 굴림 → 오른쪽
    await tester.pump();
    expect(pos.pixels, greaterThan(mid));
  });
}
