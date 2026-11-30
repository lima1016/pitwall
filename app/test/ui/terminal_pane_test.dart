// 터미널은 스트림이 닫히지 않아도(close 없이) 받은 출력을 바로 그려야 한다 (DESIGN.md 10장).

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/pty.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/terminal_pane.dart';
import 'package:xterm/xterm.dart';

Future<PtyHub> pump(WidgetTester tester) async {
  final hub = PtyHub();
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(extensions: const [Palette.dark]),
      home: Scaffold(body: TerminalPane(hub: hub, tag: 't1', readOnly: true)),
    ),
  );
  return hub;
}

String screen(WidgetTester tester) =>
    tester.widget<TerminalView>(find.byType(TerminalView)).terminal.buffer.getText();

void main() {
  testWidgets('받은 출력은 close 없이 바로 터미널 버퍼에 보인다', (tester) async {
    final hub = await pump(tester);
    hub.handleOutput('t1', base64Encode(utf8.encode('hello pitwall')));
    await tester.pump();
    expect(screen(tester), contains('hello pitwall'));
  });

  testWidgets('조각 경계에서 잘린 한글 멀티바이트도 이어 붙여 그린다', (tester) async {
    final hub = await pump(tester);
    final bytes = Uint8List.fromList(utf8.encode('abc 한글 끝'));
    // '한'(3바이트) 가운데에서 자른다.
    final cut = 'abc '.length + 1;
    hub.handleOutput('t1', base64Encode(bytes.sublist(0, cut)));
    hub.handleOutput('t1', base64Encode(bytes.sublist(cut)));
    await tester.pump();
    final text = screen(tester);
    expect(text, contains('abc 한글 끝'));
    expect(text, isNot(contains('�')));
  });
}
