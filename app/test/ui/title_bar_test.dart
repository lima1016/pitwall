// 커스텀 제목 표시줄.
// 실제 창 끌기·스냅·최대화는 런너에서만 확인된다. 여기서는 앱이 보내는 창 명령과 모양을 본다.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/main.dart';
import 'package:pitwall_app/notify/desktop_shell.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart' show ConnectionStatus;
import 'package:pitwall_app/theme/tokens.dart' show Palette;
import 'package:pitwall_app/ui/sidebar.dart';
import 'package:pitwall_app/ui/title_bar.dart';

import '../widget_test.dart' show FakeController, projects;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(WindowChrome.channelName);
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<(List<String>, WindowChrome)> pump(WidgetTester tester, {Size size = const Size(1400, 900)}) async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return call.method == 'isMaximized' ? false : null;
    });
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = FakeController();
    addTearDown(c.dispose);
    c.board.replace(projects, const []);
    c.debugSet(status: ConnectionStatus.open);
    final chrome = WindowChrome();
    addTearDown(chrome.dispose);
    await tester.pumpWidget(PitwallApp(controller: c, theme: ThemeController(SettingsStore(null)), chrome: chrome));
    return (calls, chrome);
  }

  testWidgets('기본과 파노라마 사이를 바꿔도 사이드바가 앱 아이콘을 표시한다', (tester) async {
    const asset = AssetImage('macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_64.png');
    for (final p in [Palette.dark, Palette.midnight, Palette.aurora, Palette.sunset, Palette.light]) {
      await tester.pumpWidget(MaterialApp(theme: themeFor(p), home: const Center(child: BrandMark(size: 18))));
      await tester.pumpAndSettle();
      expect(find.image(asset), findsOneWidget);
      expect(tester.getSize(find.image(asset)), const Size.square(18));
    }
  });

  testWidgets('상단 바가 없다: 사이드바는 창 맨 위부터, 보드 머리 줄이 가운데 영역 맨 위 줄과 창 버튼을 겸한다', (tester) async {
    await pump(tester);
    final side = tester.getRect(find.byType(Sidebar));
    expect(side.topLeft, Offset.zero);
    expect(side.height, 900);
    // 보드는 머리 줄이 창 맨 위 줄을 겸하므로 따로 된 창 버튼 줄이 없다 (2026-12-05 "맨 위 줄 하나").
    expect(find.byKey(const ValueKey('window-strip')), findsNothing);
    final head = tester.getRect(find.byKey(const ValueKey('board-head')));
    expect(head.top, 0);
    expect(head.left, side.right);
    final close = tester.getRect(find.byKey(const ValueKey('window-close')));
    expect(close.top, 0);
    expect(close.right, 1400);
    expect(WindowStripMetrics.height, 32);
    // 로고는 사이드바 머리에 있다.
    expect(side.contains(tester.getCenter(find.byKey(const ValueKey('titlebar-brand')))), isTrue);
  });

  testWidgets('창 버튼: 최소화, 최대화, 닫기 → 런너 명령 하나씩', (tester) async {
    final (calls, _) = await pump(tester);
    await tester.tap(find.byKey(const ValueKey('window-minimize')));
    await tester.tap(find.byKey(const ValueKey('window-maximize')));
    await tester.tap(find.byKey(const ValueKey('window-close')));
    await tester.pump();
    expect(calls.where((m) => m != 'isMaximized'), ['minimize', 'toggleMaximize', 'close']);
  });

  testWidgets('최대화되면 버튼이 [복원]으로 바뀐다', (tester) async {
    final (_, chrome) = await pump(tester);
    expect(find.byTooltip(ko.windowMaximize), findsOneWidget);
    await messenger.handlePlatformMessage(
      WindowChrome.channelName,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('maximizedChanged', {'maximized': true})),
      (_) {},
    );
    await tester.pump();
    expect(chrome.maximized, isTrue);
    expect(find.byTooltip(ko.windowRestore), findsOneWidget);
    expect(find.byTooltip(ko.windowMaximize), findsNothing);
  });

  testWidgets('빈 곳을 끌면 창 끌기, 두 번 누르면 최대화 전환', (tester) async {
    final (calls, _) = await pump(tester);
    final logo = tester.getCenter(find.byKey(const ValueKey('titlebar-brand')));
    await tester.dragFrom(logo, const Offset(40, 20));
    await tester.pump();
    expect(calls, contains('drag'));
    calls.clear();
    await tester.tapAt(logo);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(logo);
    await tester.pumpAndSettle();
    expect(calls.where((m) => m != 'isMaximized'), ['toggleMaximize']);
  });

  testWidgets('위쪽 가장자리를 끌면 크기 조절 (최대화가 아닐 때)', (tester) async {
    final (calls, _) = await pump(tester);
    await tester.dragFrom(const Offset(700, 1), const Offset(0, -30));
    await tester.pump();
    expect(calls, contains('resizeTop'));
  });

  testWidgets('macOS는 기본 제목 표시줄을 쓴다: 창 버튼과 위쪽 크기 조절이 없다', (tester) async {
    await pump(tester);
    expect(find.byKey(const ValueKey('window-close')), findsNothing);
    expect(find.byKey(const ValueKey('titlebar-resize-top')), findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  // 사용자 보고: 4K(3840px)에서 최대화하면 창 버튼이 x≈2930에 머물렀다.
  for (final w in const [1280.0, 1920.0, 3840.0]) {
    testWidgets('폭 ${w.toInt()}: 닫기 버튼이 창 오른쪽 끝에 붙는다', (tester) async {
      await pump(tester, size: Size(w, 900));
      expect(tester.getRect(find.byKey(const ValueKey('window-close'))).right, w);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('창 명령 채널이 없으면(테스트 셸) 창 버튼을 그리지 않는다', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = FakeController();
    addTearDown(c.dispose);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pumpWidget(PitwallApp(controller: c, theme: ThemeController(SettingsStore(null))));
    expect(find.byKey(const ValueKey('window-strip')), findsNothing, reason: '업데이트 알약도 없으면 줄 자체가 없다');
    expect(find.byKey(const ValueKey('window-close')), findsNothing);
    expect(find.byKey(const ValueKey('titlebar-brand')), findsOneWidget);
  });
}
