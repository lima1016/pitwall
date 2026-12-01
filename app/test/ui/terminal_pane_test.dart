// 터미널은 스트림이 닫히지 않아도(close 없이) 받은 출력을 바로 그려야 한다 (DESIGN.md 10장).

import 'dart:convert';

import 'package:flutter/services.dart';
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

  group('이미지 붙여넣기 (DESIGN.md M6.6)', () {
    late List<String> sent;
    String? clipboard;

    setUp(() {
      sent = [];
      clipboard = null;
    });

    Future<void> pumpLive(WidgetTester tester, {bool readOnly = false}) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') return clipboard == null ? null : {'text': clipboard};
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final hub = PtyHub()
        ..connected((msg) {
          if (msg['type'] == 'pty.input') sent.add(msg['data'] as String);
          return true;
        });
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: const [Palette.dark]),
          home: Scaffold(
            body: TerminalPane(hub: hub, tag: 't1', readOnly: readOnly),
          ),
        ),
      );
      await tester.pump();
    }

    Future<void> press(WidgetTester tester, LogicalKeyboardKey mod, {LogicalKeyboardKey? mod2}) async {
      await tester.sendKeyDownEvent(mod);
      if (mod2 != null) await tester.sendKeyDownEvent(mod2);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      if (mod2 != null) await tester.sendKeyUpEvent(mod2);
      await tester.sendKeyUpEvent(mod);
      await tester.pumpAndSettle();
    }

    testWidgets('Alt+V는 클립보드를 읽지 않고 ESC v를 보낸다', (tester) async {
      await pumpLive(tester);
      clipboard = 'should not be pasted';
      await press(tester, LogicalKeyboardKey.altLeft);
      expect(sent, [imagePasteKey]);
    });

    testWidgets('Ctrl+V: 클립보드에 텍스트가 있으면 텍스트를 붙인다', (tester) async {
      await pumpLive(tester);
      clipboard = 'hello';
      await press(tester, LogicalKeyboardKey.controlLeft);
      expect(sent.join(), contains('hello'));
      expect(sent, isNot(contains(imagePasteKey)));
    });

    testWidgets('Ctrl+V: 텍스트가 없으면(이미지만) ESC v를 넘긴다', (tester) async {
      await pumpLive(tester);
      clipboard = null;
      await press(tester, LogicalKeyboardKey.controlLeft);
      expect(sent, [imagePasteKey]);
    });

    testWidgets('Ctrl+V: 빈 텍스트도 텍스트가 없는 것으로 본다', (tester) async {
      await pumpLive(tester);
      clipboard = '';
      await press(tester, LogicalKeyboardKey.controlLeft);
      expect(sent, [imagePasteKey]);
    });

    testWidgets('Ctrl+Shift+V는 텍스트만 붙이고 텍스트가 없으면 아무것도 보내지 않는다', (tester) async {
      await pumpLive(tester);
      clipboard = null;
      await press(tester, LogicalKeyboardKey.controlLeft, mod2: LogicalKeyboardKey.shiftLeft);
      expect(sent, isEmpty);
      clipboard = 'abc';
      await press(tester, LogicalKeyboardKey.controlLeft, mod2: LogicalKeyboardKey.shiftLeft);
      expect(sent.join(), contains('abc'));
    });

    testWidgets('끝난 세션(readOnly)에서는 Alt+V·Ctrl+V가 아무것도 보내지 않는다', (tester) async {
      await pumpLive(tester, readOnly: true);
      await press(tester, LogicalKeyboardKey.altLeft);
      await press(tester, LogicalKeyboardKey.controlLeft);
      expect(sent, isEmpty);
    });
  });
}
