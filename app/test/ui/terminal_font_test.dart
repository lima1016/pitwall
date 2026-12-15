// 터미널 글꼴 크기: 설정 값을 따르고, Ctrl+휠로 바꾸며, 칸 수가 바뀌면 PTY 크기를 알린다 (#338).

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/pty.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/terminal_pane.dart';
import 'package:xterm2/xterm.dart';

void main() {
  late List<Map<String, Object?>> sent;
  late ValueNotifier<bool> readOnly;

  Future<ThemeController?> pump(WidgetTester tester, {bool scoped = true}) async {
    sent = [];
    readOnly = ValueNotifier(true);
    addTearDown(readOnly.dispose);
    final hub = PtyHub()
      ..connected((msg) {
        sent.add(msg);
        return true;
      });
    final theme = scoped ? ThemeController(SettingsStore(null)) : null;
    Widget pane = ValueListenableBuilder<bool>(
      valueListenable: readOnly,
      builder: (_, locked, _) => TerminalPane(hub: hub, tag: 't1', readOnly: locked),
    );
    if (theme != null) pane = TerminalFontScope(theme: theme, child: pane);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: const [Palette.dark]),
        home: Scaffold(body: pane),
      ),
    );
    await tester.pump();
    return theme;
  }

  TerminalView view(WidgetTester tester) => tester.widget<TerminalView>(find.byType(TerminalView));

  List<(Object?, Object?)> resizes() => [
    for (final m in sent)
      if (m['type'] == 'pty.resize') (m['cols'], m['rows']),
  ];

  Future<void> wheel(WidgetTester tester, double dy) async {
    final at = tester.getCenter(find.byType(TerminalView));
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(at));
    await tester.sendEventToBinding(pointer.scroll(Offset(0, dy)));
    await tester.pumpAndSettle(); // 휠 스크롤은 애니메이션으로 움직인다.
  }

  testWidgets('마우스 보고가 켜져도 읽기 전용이면 기록을 올리고 연결되면 휠을 프로그램에 보낸다', (tester) async {
    await pump(tester);
    final terminal = view(tester).terminal;
    final lines = 'line\r\n' * 200;
    terminal.write('\x1b[?1003h\x1b[?1006h$lines');
    await tester.pumpAndSettle();

    for (final locked in [true, false, true]) {
      readOnly.value = locked;
      await tester.pumpAndSettle();
      final pos = view(tester).scrollController!.position;
      expect(pos.maxScrollExtent, greaterThan(0));
      pos.jumpTo(pos.maxScrollExtent);
      sent.clear();
      await wheel(tester, -120);
      final inputs = sent.where((m) => m['type'] == 'pty.input');
      if (locked) {
        expect(pos.pixels, lessThan(pos.maxScrollExtent));
        expect(inputs, isEmpty);
      } else {
        expect(pos.pixels, pos.maxScrollExtent);
        expect(inputs, isNotEmpty);
      }
    }
  });

  testWidgets('설정 값으로 그리고, 바꾸면 열린 터미널에 바로 반영되고 새 칸 수를 보낸다', (tester) async {
    final theme = (await pump(tester))!;
    expect(view(tester).textStyle.fontSize, 13);
    final before = resizes().last;
    sent.clear();

    await theme.setTerminalFontSize(18);
    await tester.pump();
    expect(view(tester).textStyle.fontSize, 18);
    await tester.pump(const Duration(milliseconds: 120));
    final terminal = view(tester).terminal;
    expect(resizes(), [(terminal.viewWidth, terminal.viewHeight)]);
    expect(resizes().single, isNot(before), reason: '글자가 커지면 칸 수가 줄어든다');
  });

  testWidgets('Ctrl+휠 위로는 키우고 아래로는 줄인다. 버퍼는 스크롤하지 않는다', (tester) async {
    final theme = (await pump(tester))!;
    final terminal = view(tester).terminal;
    terminal.write(List.filled(200, 'line').join('\r\n'));
    await tester.pump();
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
    expect(scroll.pixels, scroll.maxScrollExtent);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await wheel(tester, -120);
    expect(theme.terminalFontSize, 14);
    await wheel(tester, 120);
    await wheel(tester, 120);
    expect(theme.terminalFontSize, 12);
    expect(view(tester).textStyle.fontSize, 12);
    expect(scroll.pixels, scroll.maxScrollExtent, reason: 'Ctrl+휠은 글꼴만 바꾸고 맨 아래에 그대로 있다');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);

    expect(
      identical(tester.state<ScrollableState>(find.byType(Scrollable).first).position, scroll),
      isTrue,
      reason: '다시 그려도 스크롤 위치 객체를 새로 만들지 않는다',
    );
    await wheel(tester, -120);
    expect(theme.terminalFontSize, 12, reason: 'Ctrl 없이 휠은 스크롤만 한다');
    expect(scroll.pixels, lessThan(scroll.maxScrollExtent));
  });

  testWidgets('Ctrl+휠도 범위(10~20) 밖으로는 가지 않는다', (tester) async {
    final theme = (await pump(tester))!;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    for (var i = 0; i < 12; i++) {
      await wheel(tester, -120);
    }
    expect(theme.terminalFontSize, terminalFontMax);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  });

  testWidgets('글꼴 설정이 없으면(scope 없음) 기본 크기로 그린다', (tester) async {
    await pump(tester, scoped: false);
    expect(view(tester).textStyle.fontSize, terminalFontDefault);
  });
}
