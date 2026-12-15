// 터미널 드래그 선택: 드래그 중에 스크롤해도 시작점이 내용에 붙어 있고, 위·아래 끝으로 끌면 저절로 스크롤된다.

import 'dart:convert';

import 'package:flutter/gestures.dart' show PointerScrollEvent, PointerDeviceKind, kPrimaryButton;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/pty.dart';
import 'package:pitwall_app/api/types.dart' show Agent;
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/terminal_copy.dart';
import 'package:pitwall_app/ui/terminal_pane.dart';
import 'package:xterm2/xterm.dart';

void main() {
  final sent = <String>[];
  Future<void> pump(WidgetTester tester, {bool readOnly = true, String before = '', Agent agent = Agent.claude}) async {
    sent.clear();
    final hub = PtyHub()
      ..connected((msg) {
        if (msg['type'] == 'pty.input') sent.add(msg['data'] as String);
        return true;
      });
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: const [Palette.dark]),
        home: Scaffold(
          body: SizedBox(
            width: 600,
            height: 300,
            child: TerminalPane(hub: hub, tag: 't1', agent: agent, readOnly: readOnly, workspace: r'C:\work\app'),
          ),
        ),
      ),
    );
    final text = [for (var i = 0; i < 200; i++) 'line ${i.toString().padLeft(3, '0')}'].join('\r\n');
    hub.handleOutput('t1', base64Encode(utf8.encode(before + text)));
    await tester.pump();
  }

  TerminalViewState view(WidgetTester tester) => tester.state<TerminalViewState>(find.byType(TerminalView));
  ScrollPosition scroll(WidgetTester tester) => view(tester).scrollableState!.position;
  BufferRange? selection(WidgetTester tester) =>
      tester.widget<TerminalView>(find.byType(TerminalView)).controller!.selection?.normalized;

  /// 지금 화면 [row]번째 줄 [col]번 칸 가운데의 화면 좌표.
  Offset at(WidgetTester tester, int col, int row) {
    final rt = view(tester).renderTerminal;
    final top = (scroll(tester).pixels / rt.lineHeight).round();
    final size = rt.cellSize;
    return rt.localToGlobal(rt.getOffset(CellOffset(col, top + row)) + Offset(size.width / 2, size.height / 2));
  }

  testWidgets('한글 오른쪽 반 칸부터 드래그해도 양쪽 글자 전체를 선택한다', (tester) async {
    await pump(tester, readOnly: false, before: '\x1b[?1003h\x1b[?1006h가나다라\r\n');
    scroll(tester).jumpTo(0);
    await tester.pump();
    final g = await tester.startGesture(at(tester, 3, 0), kind: PointerDeviceKind.mouse);
    await g.moveTo(at(tester, 4, 0));
    await g.up();
    await tester.pumpAndSettle();
    final buffer = tester.widget<TerminalView>(find.byType(TerminalView)).terminal.buffer;
    expect(terminalSelectionText(buffer, selection(tester)!), '나다');
  });

  testWidgets('드래그 중 휠로 스크롤해도 시작 줄은 그대로, 끝 줄만 늘어난다', (tester) async {
    await pump(tester);
    final lh = view(tester).renderTerminal.lineHeight;
    scroll(tester).jumpTo(0);
    await tester.pump();

    final g = await tester.startGesture(at(tester, 0, 2), kind: PointerDeviceKind.mouse, buttons: kPrimaryButton);
    await g.moveTo(at(tester, 4, 5));
    await tester.pump();
    expect((selection(tester)!.begin.y, selection(tester)!.end.y), (2, 5));

    scroll(tester).jumpTo(30 * lh);
    await tester.pump();
    expect(selection(tester)!.begin.y, 2, reason: '스크롤만 해도 시작은 그대로');
    expect(selection(tester)!.end.y, 35, reason: '끝은 마우스 아래 줄을 따라간다');

    await g.moveTo(at(tester, 6, 5) + const Offset(1, 0));
    await tester.pump();
    expect(selection(tester)!.begin.y, 2, reason: '스크롤 뒤에 마우스를 움직여도 시작은 그대로');
    expect(selection(tester)!.end.y, 35);
    await g.up();
    await tester.pump();
    expect(selection(tester)!.begin.y, 2, reason: '놓은 뒤에도 남는다');
  });

  testWidgets('아래 끝 밖으로 끌면 저절로 스크롤되며 선택이 늘어나고, 안으로 들어오면 멈춘다', (tester) async {
    await pump(tester);
    scroll(tester).jumpTo(0);
    await tester.pump();
    final rt = view(tester).renderTerminal;
    final bottom = rt.localToGlobal(Offset(rt.size.width / 2, rt.size.height));

    final g = await tester.startGesture(at(tester, 0, 1), kind: PointerDeviceKind.mouse, buttons: kPrimaryButton);
    await g.moveTo(at(tester, 3, 3));
    await tester.pump();
    await g.moveTo(bottom + const Offset(0, 30));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final moved = scroll(tester).pixels;
    expect(moved, greaterThan(0), reason: '저절로 스크롤');
    expect(selection(tester)!.begin.y, 1);
    expect(selection(tester)!.end.y, greaterThan((rt.size.height / rt.lineHeight).floor()), reason: '화면 밖 줄까지');

    await g.moveTo(at(tester, 3, 3));
    await tester.pump(const Duration(milliseconds: 200));
    expect(scroll(tester).pixels, moved, reason: '안으로 들어오면 멈춘다');
    await g.up();
    await tester.pump(const Duration(milliseconds: 200));
  });

  // Windows ConPTY는 Codex가 요청한 마우스 추적과 좌표 형식을 한 시퀀스에 묶기도 한다.
  for (final mode in ['1002h\x1b[?1006h', '1003;1006h']) {
    final tracking = mode.substring(0, 4);
    testWidgets('Codex 대체 화면에서 누름·이동·첫 줄·놓기를 순서대로 보낸다 (?$tracking)', (tester) async {
      await pump(tester, agent: Agent.codex, readOnly: false, before: '\x1b[?1049h\x1b[?$mode');
      sent.clear();
      final g = await tester.startGesture(at(tester, 5, 7), kind: PointerDeviceKind.mouse);
      await g.moveTo(at(tester, 3, 3));
      await g.moveTo(at(tester, 2, 0));
      await tester.pump(const Duration(milliseconds: 150));
      await g.up();
      expect(sent, ['\x1b[<0;6;8M', '\x1b[<32;4;4M', '\x1b[<32;3;1M', '\x1b[<0;3;1m']);
      expect(selection(tester), isNull);
    });
  }

  for (final (kind, shift, locked, tracking) in [
    ('Shift', true, false, true),
    ('읽기 전용', false, true, true),
    ('마우스 추적 해제', false, false, false),
  ]) {
    testWidgets('Codex $kind 드래그는 로컬에서 선택하고 PTY로 보내지 않는다', (tester) async {
      await pump(tester, agent: Agent.codex, readOnly: locked, before: tracking ? '\x1b[?1003h\x1b[?1006h' : '');
      final pos = scroll(tester);
      pos.jumpTo(pos.maxScrollExtent);
      await tester.pump();
      final bottom = pos.pixels;
      if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      sent.clear();
      final g = await tester.startGesture(at(tester, 5, 7), kind: PointerDeviceKind.mouse);
      await g.moveTo(at(tester, 3, 0));
      await tester.pump(const Duration(milliseconds: 200));
      await g.up();
      if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(sent, isEmpty);
      expect(pos.pixels, lessThan(bottom));
      expect(selection(tester)!.end.y, greaterThan(selection(tester)!.begin.y));
    });
  }

  testWidgets('Codex에서 Shift로 선택을 시작하면 먼저 Shift를 놓아도 이동을 보내지 않는다', (tester) async {
    await pump(tester, agent: Agent.codex, readOnly: false, before: '\x1b[?1003h\x1b[?1006h');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    sent.clear();
    final g = await tester.startGesture(at(tester, 5, 7), kind: PointerDeviceKind.mouse);
    await g.moveTo(at(tester, 3, 3));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await g.moveTo(at(tester, 2, 2));
    await g.up();
    expect(sent, isEmpty);
    expect(selection(tester), isNotNull);
    final click = await tester.startGesture(at(tester, 5, 7), kind: PointerDeviceKind.mouse);
    await click.up();
    expect(sent, ['\x1b[<0;6;8M', '\x1b[<0;6;8m']);
  });

  // 다른 에이전트의 마우스 추적은 기존 로컬 선택을 유지한다.
  for (final mode in ['1000', '1002', '1003']) {
    testWidgets('마우스를 잡는 TUI(?$mode)에서도 그냥 드래그가 글자를 고른다', (tester) async {
      await pump(tester, readOnly: false, before: '\x1b[?${mode}h\x1b[?1006h');
      expect(tester.widget<TerminalView>(find.byType(TerminalView)).terminal.mouseMode, isNot(MouseMode.none));
      scroll(tester).jumpTo(0);
      await tester.pump();
      final g = await tester.startGesture(at(tester, 0, 1), kind: PointerDeviceKind.mouse, buttons: kPrimaryButton);
      await g.moveTo(at(tester, 4, 3));
      await tester.pump();
      expect((selection(tester)?.begin.y, selection(tester)?.end.y), (1, 3));
      await g.up();
      await tester.pump(const Duration(milliseconds: 200));
      expect(selection(tester), isNotNull, reason: '놓은 뒤에도 남는다');
    });
  }

  for (final up in [true, false]) {
    testWidgets('화면 안쪽 ${up ? '첫' : '마지막'} 줄에서 멈춰도 선택이 계속 늘어난다', (tester) async {
      await pump(tester, readOnly: false, before: '\x1b[?1003h\x1b[?1006h');
      final rt = view(tester).renderTerminal;
      final pos = scroll(tester);
      pos.jumpTo(100 * rt.lineHeight);
      await tester.pump();
      final g = await tester.startGesture(at(tester, 4, 5), kind: PointerDeviceKind.mouse);
      await g.moveTo(at(tester, 3, up ? 3 : 7));
      await g.moveTo(rt.localToGlobal(Offset(20, up ? 4 : rt.size.height - 4)));
      await tester.pump();
      final initial = pos.pixels;
      for (var i = 0; i < 2; i++) {
        final before = pos.pixels;
        await tester.pump(const Duration(milliseconds: 200));
        expect(pos.pixels, up ? lessThan(before) : greaterThan(before));
        final range = selection(tester)!;
        expect(up ? range.end.y : range.begin.y, 105);
        final edge = rt.getCellOffset(Offset(20, up ? 4 : rt.size.height - 4));
        expect(up ? range.begin.y : range.end.y, edge.y);
        final buffer = tester.widget<TerminalView>(find.byType(TerminalView)).terminal.buffer;
        expect(terminalSelectionText(buffer, range), contains(up ? 'line 104' : 'line 106'));
      }
      expect((pos.pixels - initial).abs(), greaterThan(rt.lineHeight));
      await g.up();
      final released = pos.pixels;
      await tester.pump(const Duration(milliseconds: 200));
      expect(pos.pixels, released);
    });
  }

  testWidgets('위로 길게 끌 때 아래쪽 시작 글자가 계속 남는다', (tester) async {
    await pump(tester, readOnly: false, before: '\x1b[?1003h\x1b[?1006h');
    final rt = view(tester).renderTerminal;
    scroll(tester).jumpTo(120 * rt.lineHeight);
    await tester.pump();
    final g = await tester.startGesture(at(tester, 6, 7), kind: PointerDeviceKind.mouse);
    await g.moveTo(at(tester, 3, 4));
    await tester.pump();
    expect(selection(tester)?.end.y, 127);
    await g.moveTo(rt.localToGlobal(const Offset(12, -32)));
    for (var i = 0; i < 45; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      expect(selection(tester)?.end.y, 127, reason: '스크롤 중 ${i + 1}번째 화면');
    }
    await g.up();
    await tester.pumpAndSettle();
    final range = selection(tester)!;
    expect(range.begin.y, lessThan(120));
    final buffer = tester.widget<TerminalView>(find.byType(TerminalView)).terminal.buffer;
    final copied = terminalSelectionText(buffer, range)!;
    expect(copied, contains('line 120\nline 121'));
    expect(copied, endsWith('line 126\nline 12'));
    expect(selection(tester)?.end.y, 127);
  });

  for (final tracking in [false, true]) {
    testWidgets('위로 드래그하며 휠을 올리면 처음 누른 글자까지 선택한다 (마우스 추적 $tracking)', (tester) async {
      await pump(tester, readOnly: false, before: tracking ? '\x1b[?1003h\x1b[?1006h' : '');
      final rt = view(tester).renderTerminal;
      scroll(tester).jumpTo(120 * rt.lineHeight);
      await tester.pump();
      final g = await tester.startGesture(at(tester, 6, 7), kind: PointerDeviceKind.mouse);
      final p = at(tester, 3, 4);
      await g.moveTo(p);
      await tester.pump();
      await tester.sendEventToBinding(PointerScrollEvent(position: p, scrollDelta: Offset(0, -10 * rt.lineHeight)));
      await tester.pumpAndSettle();
      await g.up();
      final range = selection(tester)!;
      expect(range.end, const CellOffset(7, 127));
      expect(range.begin, const CellOffset(3, 114));
    });
  }
}
