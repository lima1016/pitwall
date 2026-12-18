// 터미널 글꼴 크기: 설정 값을 따르고, Ctrl+휠로 바꾸며, 칸 수가 바뀌면 PTY 크기를 알린다 (#338).

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/agent.dart';
import 'package:pitwall_app/api/pty.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/terminal_pane.dart';
import 'package:xterm2/xterm.dart';

void main() {
  late List<Map<String, Object?>> sent;
  late ValueNotifier<bool> readOnly;

  Future<ThemeController?> pump(WidgetTester tester, {bool scoped = true, Agent agent = Agent.claude}) async {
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
      builder: (_, locked, _) => TerminalPane(hub: hub, tag: 't1', readOnly: locked, agent: agent),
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

  testWidgets('Codex가 휠을 요청하면 이전 기록 한 줄이 있어도 연속으로 전달한다', (tester) async {
    await pump(tester, agent: Agent.codex);
    readOnly.value = false;
    await tester.pumpAndSettle();
    final terminal = view(tester).terminal;
    terminal.write('line\r\n' * terminal.viewHeight);
    terminal.write('\x1b[?1003h\x1b[?1006h');
    await tester.pumpAndSettle();
    expect(terminal.buffer.scrollBack, 1);
    for (var i = 0; i < 2; i++) {
      sent.clear();
      await wheel(tester, -120);
      expect(sent.where((m) => m['type'] == 'pty.input').map((m) => m['data']), contains(startsWith('\x1b[<64;')));
    }
    readOnly.value = true;
    await tester.pumpAndSettle();
    final pos = view(tester).scrollController!.position;
    pos.jumpTo(pos.maxScrollExtent);
    sent.clear();
    await wheel(tester, -120);
    expect(pos.pixels, lessThan(pos.maxScrollExtent));
    expect(sent.where((m) => m['type'] == 'pty.input'), isEmpty);
  });

  testWidgets('일반 화면에 기록이 있으면 연결 여부와 관계없이 휠로 올리고 내린다', (tester) async {
    await pump(tester);
    final terminal = view(tester).terminal;
    final lines = 'line\r\n' * 200;
    terminal.write('\x1b[?1003h\x1b[?1006h$lines');
    await tester.pumpAndSettle();

    for (final locked in [true, false, true]) {
      readOnly.value = locked;
      await tester.pumpAndSettle();
      final pos = view(tester).scrollController!.position;
      pos.jumpTo(pos.maxScrollExtent);
      sent.clear();
      await wheel(tester, -120);
      final top = pos.pixels;
      expect(top, lessThan(pos.maxScrollExtent));
      await wheel(tester, 120);
      expect(pos.pixels, greaterThan(top));
      expect(sent.where((m) => m['type'] == 'pty.input'), isEmpty);
    }
  });

  testWidgets('기록이 없는 화면과 대체 화면에서는 연결 중에만 프로그램에 휠을 보낸다', (tester) async {
    await pump(tester);
    final terminal = view(tester).terminal;
    for (final screen in ['', '\x1b[?1049h']) {
      terminal.write('$screen\x1b[?1003h\x1b[?1006h');
      for (final locked in [false, true]) {
        readOnly.value = locked;
        await tester.pumpAndSettle();
        sent.clear();
        await wheel(tester, -120);
        expect(sent.any((m) => m['type'] == 'pty.input'), !locked);
      }
    }
  });

  testWidgets('대화 중 휠을 올리다가 마우스 보고가 켜지고 출력이 계속돼도 이전 기록을 읽는다', (tester) async {
    await pump(tester);
    readOnly.value = false;
    await tester.pump();
    final terminal = view(tester).terminal;
    final scroll = view(tester).scrollController!;
    terminal.write('line\r\n' * 200);
    await tester.pumpAndSettle();
    await wheel(tester, -120);
    var top = scroll.offset;
    expect(top, lessThan(scroll.position.maxScrollExtent));

    for (final mode in ['\x1b[?1003h\x1b[?1006h', '', '\x1b[?1003l']) {
      terminal.write('$mode새 답변\r\n');
      await tester.pumpAndSettle();
      expect(scroll.offset, top);
      sent.clear();
      await wheel(tester, -120);
      expect(scroll.offset, lessThan(top));
      expect(sent.where((m) => m['type'] == 'pty.input'), isEmpty);
      top = scroll.offset;
    }
  });

  testWidgets('터치패드로 올리는 도중 마우스 보고가 켜지고 꺼져도 계속 움직인다', (tester) async {
    await pump(tester);
    readOnly.value = false;
    await tester.pump();
    final terminal = view(tester).terminal;
    terminal.write('line\r\n' * 200);
    await tester.pumpAndSettle();
    final scroll = view(tester).scrollController!;
    final at = tester.getCenter(find.byType(TerminalView));
    final gesture = await tester.createGesture(kind: PointerDeviceKind.trackpad);
    await gesture.panZoomStart(at);
    for (var i = 1; i <= 10; i++) {
      final before = scroll.offset;
      if (i == 5) terminal.write('\x1b[?1003h\x1b[?1006h');
      if (i == 8) terminal.write('\x1b[?1003l');
      terminal.write('output\r\n');
      await gesture.panZoomUpdate(at, pan: Offset(0, i * 30.0));
      await tester.pump(const Duration(milliseconds: 16));
      if (i > 2) expect(scroll.offset, lessThan(before));
    }
    await gesture.panZoomEnd();
    await tester.pumpAndSettle();
  });

  testWidgets('긴 기록을 올리다 글자를 키워도 다음 휠 방향이 뒤집히지 않는다', (tester) async {
    await pump(tester);
    readOnly.value = false;
    await tester.pump();
    final terminal = view(tester).terminal;
    terminal.write('\x1b[?1003h\x1b[?1006h');
    terminal.write('line\r\n' * 500);
    await tester.pumpAndSettle();
    final scroll = view(tester).scrollController!;
    await wheel(tester, -4320);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await wheel(tester, -120);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    final top = scroll.offset;
    await wheel(tester, -120);
    expect(scroll.offset, lessThan(top));
  });

  testWidgets('기록이 있어도 프로그램에 마우스 누름과 해제를 모두 보낸다', (tester) async {
    await pump(tester);
    readOnly.value = false;
    await tester.pump();
    final terminal = view(tester).terminal;
    terminal.write('\x1b[?1003h\x1b[?1006h');
    terminal.write('line\r\n' * 200);
    await tester.pumpAndSettle();
    sent.clear();
    await tester.tap(find.byType(TerminalView), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    final inputs = sent.where((m) => m['type'] == 'pty.input').map((m) => m['data']);
    expect(inputs, containsAllInOrder([endsWith('M'), endsWith('m')]));
  });

  testWidgets('대화 화면만 지워 상태를 다시 그려도 읽던 기록은 같은 위치에 남는다', (tester) async {
    await pump(tester);
    readOnly.value = false;
    await tester.pump();
    final terminal = view(tester).terminal;
    final scroll = view(tester).scrollController!;
    final render = tester.state<TerminalViewState>(find.byType(TerminalView)).renderTerminal;
    terminal.write(List.generate(300, (i) => 'row-$i\r\n').join());
    await tester.pumpAndSettle();
    await wheel(tester, -700);
    final index = (scroll.offset / render.lineHeight).floor() + 3;
    final marker = terminal.buffer.lines[index].toString();
    double height() => render.getOffset(CellOffset(0, index)).dy;
    final before = height();

    for (final start in ['', '\x1b[?2026h']) {
      terminal.write('$start\x1b[2J\x1b[Hstatus');
      await tester.pump();
      if (start.isNotEmpty) terminal.write('\x1b[?2026l');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(terminal.buffer.lines[index].toString(), marker);
      expect(height(), before);
    }
    scroll.jumpTo(scroll.position.maxScrollExtent);
    terminal.write('\x1b[2J\x1b[Hstatus');
    await tester.pump();
    terminal.write('next\r\n' * 100);
    await tester.pumpAndSettle();
    expect(scroll.position.extentAfter, 0);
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
