// 터미널 드래그 선택: 드래그 중에 스크롤해도 시작점이 내용에 붙어 있고, 위·아래 끝으로 끌면 저절로 스크롤된다.

import 'dart:convert';

import 'package:flutter/gestures.dart' show PointerDeviceKind, kPrimaryButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/pty.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/terminal_pane.dart';
import 'package:xterm2/xterm.dart';

void main() {
  Future<void> pump(WidgetTester tester) async {
    final hub = PtyHub();
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: const [Palette.dark]),
        home: Scaffold(
          body: SizedBox(
            width: 600,
            height: 300,
            child: TerminalPane(hub: hub, tag: 't1', readOnly: true, workspace: r'C:\work\app'),
          ),
        ),
      ),
    );
    final text = [for (var i = 0; i < 200; i++) 'line ${i.toString().padLeft(3, '0')}'].join('\r\n');
    hub.handleOutput('t1', base64Encode(utf8.encode(text)));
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
}
