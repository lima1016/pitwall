// 파일 끌어다 놓기 (DESIGN.md M6.6 "파일 끌어다 놓기"): 경로 글자 만들기, 놓은 자리의 터미널 칸 고르기,
// 런너 채널 `filesDropped` 받기.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/pty.dart';
import 'package:pitwall_app/notify/desktop_shell.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/file_drop.dart';
import 'package:pitwall_app/ui/terminal_pane.dart';

void main() {
  group('dropText (Windows Terminal과 같이)', () {
    test('공백 없는 경로는 그대로', () {
      expect(dropText([r'C:\work\a.txt']), r'C:\work\a.txt');
    });

    test('공백이 있으면 큰따옴표로 감싼다', () {
      expect(dropText([r'C:\My Files\shot 1.png']), r'"C:\My Files\shot 1.png"');
    });

    test('여러 개는 공백 하나로 잇는다', () {
      expect(dropText([r'C:\a.txt', r'D:\b c\d.md', r'E:\dir']), r'C:\a.txt "D:\b c\d.md" E:\dir');
    });

    test('빈 경로는 버리고, 하나도 없으면 빈 글자', () {
      expect(dropText(['', r'C:\a.txt']), r'C:\a.txt');
      expect(dropText(const []), '');
    });
  });

  group('놓은 자리의 터미널 칸', () {
    late List<(String, String)> sent; // (tag, data)

    Future<void> pumpPanes(WidgetTester tester, {bool rightReadOnly = false, bool hideRight = false}) async {
      sent = [];
      tester.view.physicalSize = const Size(1000, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final hub = PtyHub()
        ..connected((msg) {
          if (msg['type'] == 'pty.input') sent.add((msg['session_id'] as String, msg['data'] as String));
          return true;
        });
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: const [Palette.dark]),
          home: Scaffold(
            body: Row(
              children: [
                const SizedBox(width: 200, child: Text('sidebar')),
                Expanded(child: TerminalPane(hub: hub, tag: 'left', autofocus: false)),
                Expanded(
                  child: IndexedStack(
                    index: hideRight ? 1 : 0,
                    children: [
                      TerminalPane(hub: hub, tag: 'right', readOnly: rightReadOnly, autofocus: false),
                      TerminalPane(hub: hub, tag: 'other', autofocus: false),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
    }

    String to(String tag) => sent.where((s) => s.$1 == tag).map((s) => s.$2).join();

    testWidgets('놓은 자리를 덮는 칸 하나에만 경로를 넣는다', (tester) async {
      await pumpPanes(tester);
      expect(terminalDropTargets.drop([r'C:\a b\c.png'], const Offset(800, 300), viewId: tester.view.viewId), isTrue);
      await tester.pump();
      expect(to('right'), contains(r'"C:\a b\c.png"'));
      expect(to('left'), isEmpty);
      expect(to('other'), isEmpty, reason: 'IndexedStack 뒤에 숨은 칸은 받지 않는다');
    });

    testWidgets('왼쪽 칸에 놓으면 왼쪽으로', (tester) async {
      await pumpPanes(tester);
      terminalDropTargets.drop([r'C:\x.txt'], const Offset(400, 300), viewId: tester.view.viewId);
      await tester.pump();
      expect(to('left'), contains(r'C:\x.txt'));
      expect(to('right'), isEmpty);
    });

    testWidgets('숨은 칸이 앞에 나오면 그 칸이 받는다', (tester) async {
      await pumpPanes(tester, hideRight: true);
      terminalDropTargets.drop([r'C:\x.txt'], const Offset(800, 300), viewId: tester.view.viewId);
      await tester.pump();
      expect(to('other'), contains(r'C:\x.txt'));
      expect(to('right'), isEmpty);
    });

    testWidgets('터미널이 아닌 곳에 놓으면 아무것도 하지 않는다', (tester) async {
      await pumpPanes(tester);
      expect(terminalDropTargets.drop([r'C:\x.txt'], const Offset(100, 300), viewId: tester.view.viewId), isFalse);
      await tester.pump();
      expect(sent, isEmpty);
    });

    testWidgets('끝난 세션(readOnly) 칸에 놓으면 아무것도 보내지 않는다', (tester) async {
      await pumpPanes(tester, rightReadOnly: true);
      expect(terminalDropTargets.drop([r'C:\x.txt'], const Offset(800, 300), viewId: tester.view.viewId), isFalse);
      await tester.pump();
      expect(sent, isEmpty);
    });

    testWidgets('물리 픽셀은 dpr로 나눠 논리 좌표로 본다', (tester) async {
      await pumpPanes(tester);
      // dpr 2라면 물리 (1600, 600) = 논리 (800, 300) = 오른쪽 칸.
      terminalDropTargets.dropPhysical([r'C:\x.txt'], const Offset(1600, 600), dpr: 2, viewId: tester.view.viewId);
      await tester.pump();
      expect(to('right'), contains(r'C:\x.txt'));
    });

    testWidgets('칸이 사라지면 목록에서도 빠진다', (tester) async {
      await pumpPanes(tester);
      await tester.pumpWidget(const SizedBox());
      expect(terminalDropTargets.drop([r'C:\x.txt'], const Offset(800, 300), viewId: tester.view.viewId), isFalse);
    });
  });

  group('WindowChrome filesDropped (런너 → 앱)', () {
    Future<void> fromRunner(WidgetTester tester, Object? args) async {
      const codec = StandardMethodCodec();
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        WindowChrome.channelName,
        codec.encodeMethodCall(MethodCall('filesDropped', args)),
        (_) {},
      );
    }

    testWidgets('경로와 물리 픽셀 자리를 넘긴다', (tester) async {
      final chrome = WindowChrome();
      addTearDown(chrome.dispose);
      final got = <(List<String>, Offset)>[];
      chrome.onFilesDropped = (paths, at) => got.add((paths, at));
      await fromRunner(tester, {
        'paths': [r'C:\a.txt', r'C:\b c.png'],
        'x': 120,
        'y': 45,
      });
      expect(got, hasLength(1));
      expect(got.single.$1, [r'C:\a.txt', r'C:\b c.png']);
      expect(got.single.$2, const Offset(120, 45));
    });

    testWidgets('깨진 인자는 무시한다', (tester) async {
      final chrome = WindowChrome();
      addTearDown(chrome.dispose);
      var calls = 0;
      chrome.onFilesDropped = (_, _) => calls++;
      await fromRunner(tester, null);
      await fromRunner(tester, {'paths': 'C:\\a.txt', 'x': 1, 'y': 2});
      await fromRunner(tester, {'paths': <String>[], 'x': 1, 'y': 2});
      await fromRunner(tester, {
        'paths': [r'C:\a.txt'],
      });
      expect(calls, 0);
    });
  });
}
