// 터미널 경로 Ctrl+클: 밑줄과 탐색기 열기.

import 'dart:convert';
import 'dart:io' show FileSystemEntityType;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/pty.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/terminal_links.dart';
import 'package:pitwall_app/ui/terminal_pane.dart';
import 'package:xterm2/xterm.dart';

void main() {
  final launched = <List<String>>[];
  final opened = <String>[];
  late void Function(List<String>) savedLauncher;
  late void Function(String) savedUrlLauncher;
  late Future<FileSystemEntityType> Function(String) savedType;
  final looked = <String>[];

  setUp(() {
    launched.clear();
    opened.clear();
    looked.clear();
    savedLauncher = explorerLauncher;
    savedUrlLauncher = urlLauncher;
    urlLauncher = opened.add;
    savedType = terminalPathType;
    explorerLauncher = launched.add;
    terminalPathType = (p) async {
      looked.add(p);
      return switch (p) {
        r'C:\work\app\src\main.dart' => FileSystemEntityType.file,
        r'C:\work\app\build\libs' || r'C:\work\app' => FileSystemEntityType.directory,
        _ => FileSystemEntityType.notFound,
      };
    };
  });

  tearDown(() {
    explorerLauncher = savedLauncher;
    urlLauncher = savedUrlLauncher;
    terminalPathType = savedType;
  });

  Future<void> pump(WidgetTester tester, String text) async {
    final hub = PtyHub();
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: const [Palette.dark]),
        home: Scaffold(
          body: TerminalPane(hub: hub, tag: 't1', readOnly: true, workspace: r'C:\work\app'),
        ),
      ),
    );
    hub.handleOutput('t1', base64Encode(utf8.encode(text)));
    await tester.pump();
  }

  /// 0번 줄 [col]번 칸 가운데의 화면 좌표.
  Offset cell(WidgetTester tester, int col, [int row = 0]) {
    final rt = tester.state<TerminalViewState>(find.byType(TerminalView)).renderTerminal;
    final size = rt.cellSize;
    return rt.localToGlobal(rt.getOffset(CellOffset(col, row)) + Offset(size.width / 2, size.height / 2));
  }

  List<TerminalUnderline> underlines(WidgetTester tester) =>
      tester.widget<TerminalView>(find.byType(TerminalView)).controller!.underlines;

  testWidgets('Ctrl+클릭한 파일 경로는 그 폴더를 열고 파일을 고른다(:줄은 뗀다)', (tester) async {
    await pump(tester, 'see src/main.dart:12 ok');
    await tester.tapAt(cell(tester, 6));
    await tester.pump();
    expect(launched, isEmpty, reason: 'Ctrl 없는 누르기는 그대로');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tapAt(cell(tester, 6));
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(launched, [
      ['/select,', r'C:\work\app\src\main.dart'],
    ]);
  });

  for (final os in [TargetPlatform.macOS, TargetPlatform.windows]) {
    final mac = os == TargetPlatform.macOS;
    testWidgets('Cmd+클릭은 macOS에서만 경로를 연다 ($os)', variant: TargetPlatformVariant.only(os), (tester) async {
      await pump(tester, 'see src/main.dart:12 ok');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.tapAt(cell(tester, 6));
      await tester.pump();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      expect(launched, mac ? hasLength(1) : isEmpty);
    });
  }

  testWidgets('Ctrl+클릭한 폴더는 그 폴더를 연다. 없는 경로·빈 칸은 아무 일 없음', (tester) async {
    await pump(tester, r'out C:\work\app\build\libs and nope.txt');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    // 이어 누르면 두 번 누르기(단어 선택)로 묶이므로 사이를 둔다.
    for (final col in [8, 33, 3]) {
      await tester.tapAt(cell(tester, col));
      await tester.pump(const Duration(milliseconds: 600));
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(launched, [
      [r'C:\work\app\build\libs'],
    ]);
  });

  for (final row in [0, 1]) {
    testWidgets('두 줄로 나뉜 경로는 어느 줄을 눌러도 전체 경로를 열고, 두 줄 모두 밑줄 ($row)', (tester) async {
      await pump(tester, '');
      final cols = tester.state<TerminalViewState>(find.byType(TerminalView)).renderTerminal;
      final width = cols.size.width ~/ cols.cellSize.width;
      // Claude Code처럼 들여쓰고, 다음 조각이 안 들어가는 자리에서 줄을 바꾼다.
      final pad = ' ' * (width - r'C:\work\app\'.length - 6);
      await pump(tester, '${pad}C:\\work\\app\\\r\n  src\\main.dart');
      final at = cell(tester, row == 0 ? pad.length + 3 : 4, row);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: at);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await mouse.moveTo(at + const Offset(1, 0));
      await tester.pumpAndSettle();
      expect(
        [for (final u in underlines(tester)) (u.range!.begin.y, u.range!.begin.x, u.range!.end.x)],
        [(0, pad.length, pad.length + 12), (1, 2, 15)],
      );
      await tester.tapAt(at);
      await tester.pump();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(underlines(tester), isEmpty);
      expect(launched, [
        ['/select,', r'C:\work\app\src\main.dart'],
      ]);
    });
  }

  testWidgets('창 폭보다 일찍 나뉜 경로는 첫 줄과 중간 줄, 끝 줄 어디를 눌러도 같은 파일을 고른다', (tester) async {
    await pump(tester, '  C:\\work\\app\\\r\n  src\\ma\r\n  in.dart');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    for (var row = 0; row < 3; row++) {
      await tester.tapAt(cell(tester, 4, row));
      await tester.pumpAndSettle();
      expect(launched, [
        ['/select,', r'C:\work\app\src\main.dart'],
      ]);
      launched.clear();
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  });

  testWidgets('Ctrl을 누른 채 경로 위에 올리면 밑줄, Ctrl을 떼면 지운다', (tester) async {
    await pump(tester, 'see src/main.dart:12 ok');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: cell(tester, 0));
    await mouse.moveTo(cell(tester, 6));
    await tester.pump();
    expect(underlines(tester), isEmpty, reason: 'Ctrl 없음');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(underlines(tester), hasLength(1));
    final range = underlines(tester).single.range!;
    expect((range.begin.x, range.end.x), (4, 'see src/main.dart:12'.length));
    await mouse.moveTo(cell(tester, 1));
    await tester.pump();
    expect(underlines(tester), isEmpty, reason: '경로가 아닌 곳');
    await mouse.moveTo(cell(tester, 6));
    await tester.pump();
    expect(underlines(tester), hasLength(1));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(underlines(tester), isEmpty);
  });

  testWidgets('Ctrl을 누른 채 움직여도 같은 경로는 디스크를 한 번만 본다', (tester) async {
    await pump(tester, 'see src/main.dart:12 ok');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: cell(tester, 6));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    for (final col in [6, 7, 8, 1, 9, 10, 6]) {
      await mouse.moveTo(cell(tester, col));
      await tester.pump();
    }
    expect(underlines(tester), hasLength(1));
    await tester.tapAt(cell(tester, 8));
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(looked, [r'C:\work\app\src\main.dart', r'C:\work\app\see'], reason: '경로마다 한 번, 잠깐 기억해 둔다');
    expect(launched, hasLength(1));
  });

  testWidgets('Ctrl+클릭한 http·https 주소는 브라우저로 열고 디스크는 보지 않는다', (tester) async {
    await pump(tester, 'see https://claude.ai/artifact/1B1A:8080 ok');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: cell(tester, 0));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await mouse.moveTo(cell(tester, 10));
    await tester.pump();
    final range = underlines(tester).single.range!;
    expect((range.begin.x, range.end.x), (4, 'see https://claude.ai/artifact/1B1A:8080'.length));
    await tester.tapAt(cell(tester, 10));
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(opened, ['https://claude.ai/artifact/1B1A:8080']);
    expect(launched, isEmpty);
    expect(looked, isEmpty);
  });

  testWidgets('Ctrl 없는 누르기, http·https가 아닌 주소는 열지 않는다', (tester) async {
    await pump(tester, 'see https://claude.ai/x and file:///C:/a.txt');
    await tester.tapAt(cell(tester, 10));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tapAt(cell(tester, 35));
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(opened, isEmpty);
  });
}
