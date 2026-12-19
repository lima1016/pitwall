// 터미널은 스트림이 닫히지 않아도(close 없이) 받은 출력을 바로 그려야 한다.

import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/pty.dart';
import 'package:pitwall_app/api/types.dart' show Agent, SizeMark;
import 'package:pitwall_app/diag/diag_recorder.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/terminal_faint.dart';
import 'package:pitwall_app/ui/terminal_pane.dart';
import 'package:xterm2/xterm.dart';

import 'terminal_typing.dart';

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
  testWidgets('그랑프리는 터미널 뒤로 서킷이 옅게 비치고 기본 테마는 불투명하다', (tester) async {
    for (final p in [Palette.grandPrixDark, Palette.grandPrixLight, Palette.dark]) {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(extensions: [p]),
        home: Scaffold(body: TerminalPane(hub: PtyHub(), tag: 't1', readOnly: true)),
      ));
      await tester.pumpAndSettle();
      final view = tester.widget<TerminalView>(find.byType(TerminalView));
      expect(view.backgroundOpacity, p.racing ? inInclusiveRange(.8, .94) : equals(1));
    }
  });

  for (final (label, resume, drag) in [
    ('다른 창에서 돌아오면 첫 입력 전에 세로 창 크기를 한 번 다시 알린다', true, false),
    ('세로 창으로 바꾸고 바로 한글을 입력하면 크기를 먼저 보낸다', false, false),
    ('창을 연속으로 좁힌 뒤 입력하면 최종 크기만 보낸다', false, true),
  ]) {
    testWidgets(label, (tester) async {
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 650);
      final sent = <Map<String, Object?>>[];
      final hub = PtyHub()..connected((msg) {
        sent.add(msg);
        return true;
      });
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(extensions: const [Palette.dark]),
        home: Scaffold(body: TerminalPane(hub: hub, tag: 't1', readOnly: false)),
      ));
      await tester.pump(const Duration(milliseconds: 150));
      sent.clear();
      if (drag) {
        tester.view.physicalSize = const Size(850, 900);
        await tester.pump();
      }
      tester.view.physicalSize = const Size(630, 1100);
      await tester.pump();
      if (resume) {
        await tester.pump(const Duration(milliseconds: 150));
        sent.clear();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
      }
      await typeKey(tester, LogicalKeyboardKey.keyA, '가');
      await typeKey(tester, LogicalKeyboardKey.keyB, '나');
      await tester.pump(const Duration(milliseconds: 200));
      final terminal = tester.widget<TerminalView>(find.byType(TerminalView)).terminal;
      expect(sent.map((m) => m['type']), ['pty.resize', 'pty.input', 'pty.input']);
      expect((sent.first['cols'], sent.first['rows']), (terminal.viewWidth, terminal.viewHeight));
      expect(sent.skip(1).map((m) => m['data']).join(), '가나');
    });
  }

  testWidgets('숲·그랑프리·낙서장에서 터미널 바탕을 비추고 글자와 선택 색은 그대로 둔다', (tester) async {
    final hub = PtyHub();
    for (final (p, opacity) in [
      (Palette.dark, 1.0),
      (Palette.forestDark, .91),
      (Palette.forestLight, .92),
      (Palette.grandPrixDark, .90),
      (Palette.grandPrixLight, .92),
      (Palette.sketchbookLight, .98),
      (Palette.sketchbookDark, .98),
    ]) {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(extensions: [p]),
        themeAnimationDuration: Duration.zero,
        home: Scaffold(body: TerminalPane(hub: hub, tag: 't1', readOnly: true)),
      ));
      await tester.pumpAndSettle();
      final view = tester.widget<TerminalView>(find.byType(TerminalView));
      expect(view.backgroundOpacity, opacity);
      expect(view.theme.foreground, p.terminal.foreground);
      expect(view.theme.selection, p.terminal.selection);
    }
  });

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

  testWidgets('세션을 열 때의 reset은 아직 빈 터미널을 그대로 쓴다(새로 만들지 않는다)', (tester) async {
    final hub = await pump(tester);
    Terminal terminal() => tester.widget<TerminalView>(find.byType(TerminalView)).terminal;
    final first = terminal();
    (tester.state(find.byType(TerminalPane)) as PtyView).reset();
    await tester.pump();
    expect(terminal(), same(first));
    hub.handleOutput('t1', base64Encode(utf8.encode('old')));
    await tester.pump();
    (tester.state(find.byType(TerminalPane)) as PtyView).reset();
    await tester.pump();
    expect(terminal(), isNot(same(first)));
    expect(screen(tester), isNot(contains('old')));
  });

  testWidgets('reset은 다시 빌드하기 전에(창이 숨어 프레임이 없어도) 옛 터미널의 줄을 놓는다', (tester) async {
    final hub = await pump(tester);
    hub.handleOutput('t1', base64Encode(utf8.encode('old\r\n' * 50)));
    await tester.pump();
    final old = tester.widget<TerminalView>(find.byType(TerminalView)).terminal;
    expect(old.buffer.getText(), contains('old'));
    (tester.state(find.byType(TerminalPane)) as PtyView).reset();
    expect(old.buffer.getText(), isNot(contains('old')));
    expect(old.buffer.lines.length, old.viewHeight);
  });

  testWidgets('숨은 칸이 구독을 뗄 때(stale) 들고 있던 터미널의 줄을 놓는다', (tester) async {
    final hub = PtyHub()..connected((_) => true);
    Widget app(bool hidden) => MaterialApp(
      theme: ThemeData(extensions: const [Palette.dark]),
      home: Scaffold(body: TerminalPane(hub: hub, tag: 't1', readOnly: true, hidden: hidden)),
    );
    await tester.pumpWidget(app(false));
    hub.handleOutput('t1', base64Encode(utf8.encode('old\r\n' * 50)));
    await tester.pump();
    final old = tester.widget<TerminalView>(find.byType(TerminalView)).terminal;
    await tester.pumpWidget(app(true));
    expect(old.buffer.getText(), contains('old'), reason: '숨기만 해서는 그대로 둔다(warm)');
    hub.handleOutput('t1', base64Encode(utf8.encode('new')), reset: true);
    expect(old.buffer.getText(), isNot(contains('old')));
    await tester.pumpWidget(app(false));
    await tester.pump();
    expect(screen(tester), isNot(contains('old')));
  });

  group('크기 기록 (DESIGN.md 4.5): 다시 그릴 때 그때 크기로 그린다', () {
    // ConPTY처럼: 3줄 터미널에 a~e를 찍어 a·b가 스크롤백으로 넘어간 뒤, 6줄로 커지면 맨 위부터 다시 그린다.
    final before = utf8.encode('a\r\nb\r\nc\r\nd\r\ne');
    final repaint = utf8.encode('\x1b[Ha\r\nb\r\nc\r\nd\r\ne');
    final data = base64Encode([...before, ...repaint]);
    final sizes = [
      const SizeMark(offset: 0, cols: 40, rows: 3),
      SizeMark(offset: before.length, cols: 40, rows: 6),
    ];

    Future<(PtyHub, List<Map<String, Object?>>)> pumpSized(WidgetTester tester) async {
      final sent = <Map<String, Object?>>[];
      final hub = PtyHub()
        ..connected((msg) {
          sent.add(msg);
          return true;
        });
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: const [Palette.dark]),
          home: Scaffold(body: TerminalPane(hub: hub, tag: 't1', readOnly: true)),
        ),
      );
      await tester.pump();
      return (hub, sent);
    }

    int countLines(WidgetTester tester, String text) {
      final buffer = tester.widget<TerminalView>(find.byType(TerminalView)).terminal.buffer;
      return [for (var i = 0; i < buffer.lines.length; i++) buffer.lines[i].toString().trim()]
          .where((l) => l == text)
          .length;
    }

    testWidgets('그때 크기로 그리면 다시 그린 화면이 스크롤백에 겹치지 않는다', (tester) async {
      final (hub, _) = await pumpSized(tester);
      hub.handleOutput('t1', data, sizes: sizes);
      await tester.pump();
      expect(countLines(tester, 'a'), 1);
      expect(countLines(tester, 'b'), 1);
    });

    testWidgets('넓게 그린 화면이 좁아진 뒤 ConPTY가 맨 위부터 다시 그려도 줄이 겹치지 않는다(reflow 끔)', (tester) async {
      final (hub, _) = await pumpSized(tester);
      final terminal = tester.widget<TerminalView>(find.byType(TerminalView)).terminal;
      final (cols, rows) = (terminal.viewWidth, terminal.viewHeight);
      final wide = cols + 30;
      // 서버 스냅샷처럼 줄 끝까지 공백으로 채운 줄들.
      final snap = [for (final l in ['a', 'b', 'c']) l.padRight(wide)].join('\r\n');
      hub.handleOutput('t1', base64Encode(utf8.encode(snap)),
          sizes: [SizeMark(offset: 0, cols: wide, rows: rows)]);
      await tester.pump();
      await tester.pump();
      expect((terminal.viewWidth, terminal.viewHeight), (cols, rows));
      // 크기가 바뀐 뒤 ConPTY의 다시 그리기.
      hub.handleOutput('t1', base64Encode(utf8.encode('\x1b[Ha\x1b[K\r\nb\x1b[K\r\nc\x1b[K')));
      await tester.pump();
      expect(countLines(tester, 'a'), 1);
      expect(countLines(tester, 'b'), 1);
      expect(terminal.reflowEnabled, isFalse);
    });

    testWidgets('크기 표시가 없으면(지금 크기 하나로 그리면) 겹친다: 위 테스트가 무엇을 막는지', (tester) async {
      final (hub, _) = await pumpSized(tester);
      final terminal = tester.widget<TerminalView>(find.byType(TerminalView)).terminal;
      (terminal as FaintTerminal).resizeNow(40, 3); // 끌기 미루기(resizeSettle) 없이 바로.
      hub.handleOutput('t1', data);
      await tester.pump();
      expect(countLines(tester, 'a'), greaterThan(1));
    });

    testWidgets('다시 그린 뒤 화면 크기로 돌아오고, 지난 크기는 서버에 보내지 않는다', (tester) async {
      final (hub, sent) = await pumpSized(tester);
      final terminal = tester.widget<TerminalView>(find.byType(TerminalView)).terminal;
      final view = (terminal.viewWidth, terminal.viewHeight);
      expect(view.$2, greaterThan(6), reason: '테스트 화면은 기록된 크기보다 크다');
      sent.clear();
      hub.handleOutput('t1', data, sizes: sizes);
      await tester.pump();
      await tester.pump();
      expect((terminal.viewWidth, terminal.viewHeight), view);
      final resizes = sent.where((m) => m['type'] == 'pty.resize').map((m) => (m['cols'], m['rows'])).toList();
      expect(resizes, isNot(contains((40, 3))));
      expect(resizes, isNot(contains((40, 6))));
    });
  });

  testWidgets('창 크기를 바꾸는 동안의 크기 변경은 100ms 모아 마지막 크기만 보낸다 (#199)', (tester) async {
    addTearDown(tester.view.reset);
    final sent = <Map<String, Object?>>[];
    final hub = PtyHub()
      ..connected((msg) {
        sent.add(msg);
        return true;
      });
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: const [Palette.dark]),
        home: Scaffold(body: TerminalPane(hub: hub, tag: 't1', readOnly: true)),
      ),
    );
    await tester.pump();
    List<(Object?, Object?)> resizes() =>
        [for (final m in sent) if (m['type'] == 'pty.resize') (m['cols'], m['rows'])];
    expect(resizes(), hasLength(1), reason: '처음 크기는 바로 보낸다');
    expect(TerminalPane.resizeDebounce, const Duration(milliseconds: 100));
    sent.clear();

    for (final w in [700.0, 650.0, 600.0, 550.0]) {
      tester.view.physicalSize = Size(w, 600);
      tester.view.devicePixelRatio = 1;
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(resizes(), isEmpty, reason: '끌고 있는 동안은 보내지 않는다');
    await tester.pump(const Duration(milliseconds: 120));
    final terminal = tester.widget<TerminalView>(find.byType(TerminalView)).terminal;
    expect(resizes(), [(terminal.viewWidth, terminal.viewHeight)]);
  });

  // 렉 개선 2026-12-08: 칸 수가 바뀔 때마다 스크롤백(1만 줄)을 고쳐 한 번에 수~10 ms. 끄는 동안은 미룬다.
  testWidgets('끄는 동안의 터미널 크기는 멈춘 뒤 한 번만 바꾸고, 그 크기는 서버에 바로 보낸다', (tester) async {
    addTearDown(tester.view.reset);
    final sent = <Map<String, Object?>>[];
    final hub = PtyHub()
      ..connected((msg) {
        sent.add(msg);
        return true;
      });
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: const [Palette.dark]),
        home: Scaffold(body: TerminalPane(hub: hub, tag: 't1', readOnly: true)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    final terminal = tester.widget<TerminalView>(find.byType(TerminalView)).terminal;
    final start = terminal.viewWidth;
    final widths = <int>[start];
    void sample() {
      if (widths.last != terminal.viewWidth) widths.add(terminal.viewWidth);
    }

    sent.clear();
    for (final w in [760.0, 720.0, 680.0, 640.0, 600.0]) {
      tester.view.physicalSize = Size(w, 600);
      await tester.pump(const Duration(milliseconds: 16));
      sample();
    }
    final firstStep = terminal.viewWidth;
    expect(firstStep, lessThan(start), reason: '첫 변경은 바로');
    await tester.pump(FaintTerminal.resizeSettle);
    sample();
    final end = terminal.viewWidth;
    expect(end, lessThan(firstStep));
    expect(widths.where((w) => w != start), [firstStep, end], reason: '중간 크기는 건너뛴다');
    expect([for (final m in sent) if (m['type'] == 'pty.resize') m['cols']], [end], reason: '멈춘 크기만 바로 보낸다');
  });

  testWidgets('xterm2 설정: 커서는 깜박이지 않고, Windows에서는 ConPTY 줄바꿈 모드 (DESIGN.md 13장 2026-12-01)', (tester) async {
    await pump(tester);
    final view = tester.widget<TerminalView>(find.byType(TerminalView));
    expect(view.cursorBlink, isFalse, reason: '깜박일 때마다 다시 그린다');
    expect(view.terminal.windowsPtyMode, Platform.isWindows);
  });

  testWidgets('동기화 출력(mode 2026) 중에는 터미널이 갱신을 알리지 않고, 끝나면 한 번에 보인다', (tester) async {
    final hub = await pump(tester);
    final terminal = tester.widget<TerminalView>(find.byType(TerminalView)).terminal;
    var changes = 0;
    terminal.addListener(() => changes++);
    hub.handleOutput('t1', base64Encode(utf8.encode('\x1b[?2026h')));
    hub.handleOutput('t1', base64Encode(utf8.encode('half ')));
    hub.handleOutput('t1', base64Encode(utf8.encode('frame')));
    expect(terminal.synchronizedUpdateMode, isTrue);
    final during = changes;
    hub.handleOutput('t1', base64Encode(utf8.encode('\x1b[?2026l')));
    await tester.pump();
    expect(terminal.synchronizedUpdateMode, isFalse);
    expect(changes, greaterThan(during));
    expect(screen(tester), contains('half frame'));
  });

  group('이미지 붙여넣기 (DESIGN.md M6.6)', () {
    late List<String> sent;
    String? clipboard;

    setUp(() {
      sent = [];
      clipboard = null;
    });

    Future<void> pumpLive(WidgetTester tester, {bool readOnly = false, Agent agent = Agent.claude}) async {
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
            body: TerminalPane(hub: hub, tag: 't1', readOnly: readOnly, agent: agent),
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

    testWidgets('macOS Cmd+V로 여러 줄과 이미지를 한 번씩 붙인다', (tester) async {
      await pumpLive(tester);
      clipboard = '첫 줄\n둘째 줄';
      await press(tester, LogicalKeyboardKey.metaLeft);
      clipboard = null;
      await press(tester, LogicalKeyboardKey.metaLeft);
      expect(sent, ['\x1b[200~첫 줄\n둘째 줄\x1b[201~', '\x16']);
      expect(terminalShortcuts[const SingleActivator(LogicalKeyboardKey.keyC, meta: true)], CopySelectionTextIntent.copy);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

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
      expect(sent, ['\x1b[200~hello\x1b[201~']);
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

    Future<void> shiftInsert(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft, platform: 'windows');
      await tester.sendKeyEvent(LogicalKeyboardKey.insert, platform: 'windows');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft, platform: 'windows');
      await tester.pumpAndSettle();
    }

    testWidgets('Shift+Insert: Ctrl+V처럼 텍스트를 붙이고 Insert 키 코드는 보내지 않는다', (tester) async {
      await pumpLive(tester);
      clipboard = 'from shift insert';
      await shiftInsert(tester);
      expect(sent, ['\x1b[200~from shift insert\x1b[201~'], reason: 'Insert 키 코드(ESC [2;2~)가 PTY로 가면 안 된다');
    });

    testWidgets('Shift+Insert: 텍스트가 없으면(이미지만) ESC v를 넘긴다', (tester) async {
      await pumpLive(tester);
      clipboard = null;
      await shiftInsert(tester);
      expect(sent, [imagePasteKey]);
    });

    testWidgets('복사는 앞 들여쓰기를 빼고 넣는다', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final hub = PtyHub()..connected((_) => true);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: const [Palette.dark]),
          home: Scaffold(body: TerminalPane(hub: hub, tag: 't1')),
        ),
      );
      hub.handleOutput('t1', base64Encode(utf8.encode('  hello\r\n  world')));
      await tester.pump();
      final view = tester.getRect(find.byType(TerminalView));
      // 첫 줄 맨 앞에서 둘째 줄 끝 너머까지 끌어 고른다.
      final g = await tester.startGesture(view.topLeft + const Offset(9, 7), kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 50));
      await g.moveTo(view.topLeft + const Offset(400, 30));
      await g.up();
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(copied, 'hello\nworld');
    });

    test('Ctrl+Insert는 복사 (Windows 터미널 표준 키)', () {
      expect(
        terminalShortcuts[const SingleActivator(LogicalKeyboardKey.insert, control: true)],
        CopySelectionTextIntent.copy,
      );
    });

    testWidgets('끝난 세션(readOnly)에서는 Alt+V·Ctrl+V·Shift+Insert가 아무것도 보내지 않는다', (tester) async {
      await pumpLive(tester, readOnly: true);
      await press(tester, LogicalKeyboardKey.altLeft);
      await press(tester, LogicalKeyboardKey.controlLeft);
      clipboard = 'x';
      await shiftInsert(tester);
      expect(sent, isEmpty);
    });

    // Claude Code 공식 문서(interactive-mode "Multiline input", terminal-config): 줄바꿈은 Ctrl+J(LF).
    // 테스트 키 표에 Windows 숫자패드 Enter가 없어 숫자패드는 기본 플랫폼으로 보낸다.
    Future<void> shiftEnter(
      WidgetTester tester, {
      LogicalKeyboardKey key = LogicalKeyboardKey.enter,
      bool repeat = false,
      String platform = 'windows',
    }) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft, platform: platform);
      await tester.sendKeyDownEvent(key, platform: platform);
      if (repeat) await tester.sendKeyRepeatEvent(key, platform: platform);
      await tester.sendKeyUpEvent(key, platform: platform);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft, platform: platform);
      await tester.pump();
    }

    testWidgets('Shift+Enter는 줄바꿈(LF)을 보낸다. 키 반복·숫자패드 Enter도. 그냥 Enter는 그대로 CR', (tester) async {
      await pumpLive(tester);
      await shiftEnter(tester);
      expect(sent, ['\n']);
      await shiftEnter(tester, repeat: true);
      expect(sent, ['\n', '\n', '\n']);
      await shiftEnter(tester, key: LogicalKeyboardKey.numpadEnter, platform: 'android');
      expect(sent, ['\n', '\n', '\n', '\n']);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter, platform: 'windows');
      await tester.pump();
      expect(sent.last, '\r', reason: 'Enter는 제출');
    });

    testWidgets('Codex에서 Shift+Enter는 Windows의 Ctrl+J를 누르고 떼며 일반 Enter는 제출한다', (tester) async {
      await pumpLive(tester, agent: Agent.codex);
      await shiftEnter(tester);
      expect(sent, [Platform.isWindows ? '\x1b[74;36;10;1;8;1_\x1b[74;36;10;0;8;1_' : '\n']);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter, platform: 'windows');
      await tester.pump();
      expect(sent.last, '\r');
    });

    testWidgets('끝난 세션(readOnly)에서는 Shift+Enter도 아무것도 보내지 않는다', (tester) async {
      await pumpLive(tester, readOnly: true);
      await shiftEnter(tester);
      expect(sent, isEmpty);
    });
  });

  group('글자는 한 번만 들어간다', () {
    late List<String> sent;

    Future<PtyHub> pumpLive(WidgetTester tester) async {
      sent = [];
      final hub = PtyHub()
        ..connected((msg) {
          if (msg['type'] == 'pty.input') sent.add(msg['data'] as String);
          return true;
        });
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: const [Palette.dark]),
          home: Scaffold(body: TerminalPane(hub: hub, tag: 't1')),
        ),
      );
      await tester.pump();
      expect(tester.testTextInput.hasAnyClients, isTrue);
      return hub;
    }

    /// 엔진이 보내는 입력 버퍼 값. [composing]은 끝의 조합 중 글자 수.
    Future<void> engine(WidgetTester tester, String text, {int composing = 0}) async {
      tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
          composing: composing == 0
              ? TextRange.empty
              : TextRange(start: text.length - composing, end: text.length),
        ),
      );
      await tester.pump();
    }

    int resets(WidgetTester tester) =>
        tester.testTextInput.log.where((c) => c.method == 'TextInput.setEditingState').length;

    /// 스크롤백을 채우고 맨 위로 올린 터미널의 스크롤 위치.
    Future<ScrollPosition> scrolledUp(WidgetTester tester, PtyHub hub) async {
      hub.handleOutput('t1', base64Encode(utf8.encode(List.generate(300, (i) => 'line $i').join('\r\n'))));
      await tester.pump();
      final pos = tester.state<ScrollableState>(find.descendant(of: find.byType(TerminalView), matching: find.byType(Scrollable))).position;
      expect(pos.maxScrollExtent, greaterThan(0));
      pos.jumpTo(0);
      await tester.pump();
      return pos;
    }

    testWidgets('macOS 트랙패드로 지난 출력을 스크롤해도 터미널 입력은 보내지 않는다', (tester) async {
      final hub = await pumpLive(tester);
      final pos = await scrolledUp(tester, hub);
      final center = tester.getCenter(find.byType(TerminalView));
      final pad = await tester.createGesture(kind: PointerDeviceKind.trackpad);
      await pad.panZoomStart(center);
      await pad.panZoomUpdate(center, pan: const Offset(0, -40));
      await pad.panZoomUpdate(center, pan: const Offset(0, -120));
      await pad.panZoomEnd();
      await tester.pumpAndSettle();
      expect(pos.pixels, greaterThan(0));
      expect(pos.pixels, lessThan(pos.maxScrollExtent));
      expect(sent, isEmpty);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('위로 올린 채 글자를 치면 맨 아래(입력칸)로 내려간다. 조합을 시작해도', (tester) async {
      final hub = await pumpLive(tester);
      var pos = await scrolledUp(tester, hub);
      await engine(tester, 'a');
      expect(pos.pixels, pos.maxScrollExtent);

      pos.jumpTo(0);
      await tester.pump();
      await engine(tester, 'aㅎ', composing: 1);
      expect(pos.pixels, pos.maxScrollExtent, reason: '조합 글자는 커서 자리에 그려지니 보이게');
    });

    testWidgets('위로 올린 채 Shift+Enter·붙여넣기도 맨 아래로 내려간다', (tester) async {
      final hub = await pumpLive(tester);
      final pos = await scrolledUp(tester, hub);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft, platform: 'windows');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter, platform: 'windows');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft, platform: 'windows');
      await tester.pump();
      expect(pos.pixels, pos.maxScrollExtent);
    });

    testWidgets('위로 올린 채 Shift만 누르면 그대로 둔다', (tester) async {
      final hub = await pumpLive(tester);
      final pos = await scrolledUp(tester, hub);
      await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft, platform: 'windows');
      await tester.pump();
      expect(pos.pixels, 0);
    });

    testWidgets('빨리 치면 엔진 버퍼에 앞 글자가 남아 있어도 새로 늘어난 글자만 보낸다', (tester) async {
      await pumpLive(tester);
      await engine(tester, '안');
      // 예전에는 여기서 버퍼를 비웠는데, 비우기가 닿기 전에 다음 확정 값이 오면 '안'을 또 보냈다.
      await engine(tester, '안녕');
      await engine(tester, '안녕하');
      expect(sent.join(), '안녕하');
    });

    testWidgets('조합 글자는 여백을 포함해 확정된 한글 바로 다음 칸에 그린다', (tester) async {
      final hub = await pumpLive(tester);
      hub.handleOutput('t1', base64Encode(utf8.encode('견')));
      await tester.pump();
      await engine(tester, '치', composing: 1);
      final view = tester.state<TerminalViewState>(find.byType(TerminalView));
      final overlay = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter.runtimeType.toString() == '_ImePainter',
      );
      final dynamic painter = tester.widget<CustomPaint>(overlay).painter;
      final Rect caret = painter.caret();
      expect(tester.getTopLeft(overlay) + caret.topLeft, view.globalCursorRect.topLeft);
      await engine(tester, '치');
    });

    testWidgets('조합 중 글자는 보내지 않고, 확정되면 그 글자만 보낸다', (tester) async {
      await pumpLive(tester);
      await engine(tester, 'ㅇ', composing: 1);
      await engine(tester, '아', composing: 1);
      await engine(tester, '안', composing: 1);
      expect(sent, isEmpty);
      await engine(tester, '안ㄴ', composing: 1);
      expect(sent.join(), '안');
      await engine(tester, '안녀', composing: 1);
      await engine(tester, '안녕');
      expect(sent.join(), '안녕');
    });

    testWidgets('조합 중에는 밑줄 커서다 (블록이면 조합 글자 둘레에 네모 테두리가 보였다)', (tester) async {
      await pumpLive(tester);
      TerminalCursorType cursor() => tester.widget<TerminalView>(find.byType(TerminalView)).cursorType;
      expect(cursor(), TerminalCursorType.block);
      await engine(tester, 'ㅅ', composing: 1);
      expect(cursor(), TerminalCursorType.underline);
      // 조합 글자만 바뀔 때도, 앞 글자가 확정되며 다음 조합이 이어질 때도 밑줄 그대로.
      await engine(tester, '스', composing: 1);
      await engine(tester, '스ㅌ', composing: 1);
      expect(cursor(), TerminalCursorType.underline);
      await engine(tester, '스트');
      expect(cursor(), TerminalCursorType.block);
      expect(sent.join(), '스트');
    });

    testWidgets('엔진이 이미 보낸 글자를 바꾸면서 새 글자를 더하면, 바뀐 만큼 지우고 새로 보낸다', (tester) async {
      await pumpLive(tester);
      await engine(tester, '가나');
      await engine(tester, '가다라');
      expect(sent.join(), '가나\x7f다라');
    });

    testWidgets('엔진 버퍼가 짧아지기만 하면 아무것도 보내지 않는다 (Backspace는 키로 이미 보냈다)', (tester) async {
      await pumpLive(tester);
      await engine(tester, '가나');
      await engine(tester, '가');
      await engine(tester, '가다');
      expect(sent.join(), '가나다');
    });

    // macOS 한글 입력기는 조합 표시 없이 앞 글자를 바꿔 넣는다. 키를 터미널만 받으면 입력기는 계속 조합 중인 줄 안다.
    group('macOS 입력기', () {
      final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
      int attaches(WidgetTester tester) => tester.testTextInput.log.where((c) => c.method == 'TextInput.setClient').length;
      /// 앱이 처리하지 않은 Backspace는 테스트 입력기가 엔진처럼 `deleteBackward:`로 돌려준다.
      Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key, platform: 'macos');
        await tester.pump();
      }

      testWidgets('입력기가 이모지를 교체하면 온전한 문자로 바꾼다', (tester) async {
        await pumpLive(tester);
        await engine(tester, '한😀');
        await engine(tester, '한😁');
        expect(sent.join(), '한😀\x7f😁');
      }, variant: mac);

      testWidgets('입력기가 자모만 지우면 바뀐 글자를 보낸다', (tester) async {
        await pumpLive(tester);
        await engine(tester, '간');
        await engine(tester, '가');
        expect(sent.join(), '간\x7f가');
      }, variant: mac);

      testWidgets('입력기가 글자를 통째로 지우면 그만큼 지운다', (tester) async {
        await pumpLive(tester);
        await engine(tester, 'aㄱ');
        await engine(tester, 'a');
        expect(sent.join(), 'aㄱ\x7f');
      }, variant: mac);

      testWidgets('조합이 없어 입력기가 지우기 명령을 돌려주면 한 번 지우고 새로 시작한다', (tester) async {
        await pumpLive(tester);
        await engine(tester, 'ab');
        final before = attaches(tester);
        await press(tester, LogicalKeyboardKey.backspace);
        expect(sent.join(), 'ab\x7f');
        expect(attaches(tester), before + 1);
        // 버퍼가 비었으니 다음 Backspace는 키로 바로 보낸다.
        await press(tester, LogicalKeyboardKey.backspace);
        expect(sent.join(), 'ab\x7f\x7f');
        await engine(tester, 'c');
        expect(sent.join(), 'ab\x7f\x7fc');
      }, variant: mac);

      for (final (key, bytes) in [(LogicalKeyboardKey.enter, '\r'), (LogicalKeyboardKey.arrowLeft, '\x1b[D')]) {
        testWidgets('${key.keyLabel}를 누르면 입력 연결을 새로 붙여 조합을 끝낸다', (tester) async {
          await pumpLive(tester);
          await engine(tester, '가');
          final before = attaches(tester);
          await press(tester, key);
          expect(attaches(tester), before + 1);
          expect(tester.testTextInput.hasAnyClients, isTrue);
          await engine(tester, 'ㄴ');
          expect(sent, ['가', bytes, 'ㄴ']);
        }, variant: mac);
      }

      testWidgets('Shift·Cmd만 누르면 조합을 끊지 않는다', (tester) async {
        await pumpLive(tester);
        await engine(tester, '가');
        final before = attaches(tester);
        await press(tester, LogicalKeyboardKey.shiftLeft);
        await press(tester, LogicalKeyboardKey.metaLeft);
        expect(attaches(tester), before);
      }, variant: mac);

      testWidgets('긴 버퍼는 한글로 끝나면 비우지 않는다 (아직 조합 중일 수 있다)', (tester) async {
        await pumpLive(tester);
        final before = attaches(tester);
        await engine(tester, '가' * 64);
        await tester.pump(TerminalPane.inputResetIdle);
        expect(attaches(tester), before);
        await engine(tester, '${'가' * 64} ');
        await tester.pump(TerminalPane.inputResetIdle);
        expect(attaches(tester), before + 1);
        await engine(tester, '나');
        expect(sent.join(), '${'가' * 64} 나');
      }, variant: mac);
    });

    testWidgets('같은 글자를 이어 쳐도 빠뜨리지 않는다', (tester) async {
      await pumpLive(tester);
      await engine(tester, 'ㅋ');
      await engine(tester, 'ㅋㅋ');
      await engine(tester, 'ㅋㅋㅋ');
      expect(sent.join(), 'ㅋㅋㅋ');
    });

    testWidgets('버퍼는 64자를 넘을 때만 비우고, 엔진이 비우기 전·후 값을 모두 맞게 받는다', (tester) async {
      await pumpLive(tester);
      final before = resets(tester);
      final long = 'a' * 64;
      await engine(tester, 'a' * 10);
      await tester.pump(TerminalPane.inputResetIdle);
      expect(resets(tester), before, reason: '짧으면 비우지 않는다');
      await engine(tester, long);
      expect(resets(tester), before, reason: '치는 중에는 비우지 않는다');
      await tester.pump(TerminalPane.inputResetIdle);
      expect(resets(tester), before + 1, reason: '64자면 입력이 멈춘 뒤 비운다');
      expect(sent.join(), long);
      // 비우기가 아직 엔진에 닿지 않았다: 옛 버퍼에 덧붙은 값.
      await engine(tester, '${long}b');
      expect(sent.join(), '${long}b');
      // 엔진이 비웠다: 빈 버퍼부터 다시.
      await engine(tester, 'c');
      await engine(tester, 'ca');
      expect(sent.join(), '${long}bca');
    });

    // 조합 중에 비우기가 엔진에 닿으면 엔진은 조합이 끝난 줄 알고 이어지는 조합 글자를 덧붙인다("세요요요").
    testWidgets('버퍼 비우기는 확정 직후가 아니라 입력이 멈춘 뒤에 하고, 그 사이 조합이 오면 미룬다', (tester) async {
      await pumpLive(tester);
      final before = resets(tester);
      final long = 'a' * 64;
      await engine(tester, long);
      await tester.pump(TerminalPane.inputResetIdle ~/ 2);
      await engine(tester, '$longㅎ', composing: 1);
      await tester.pump(TerminalPane.inputResetIdle);
      expect(resets(tester), before, reason: '조합 중에는 비우지 않는다');
      await engine(tester, '$long하');
      await tester.pump(TerminalPane.inputResetIdle);
      expect(resets(tester), before + 1);
      expect(sent.join(), '$long하');
    });

    testWidgets('글자 키는 텍스트 입력으로만 들어간다 (키 이벤트와 두 번 가지 않는다)', (tester) async {
      await pumpLive(tester);
      // 키 이벤트로는 보내지 않고 처리하지 않은 것으로 돌려 엔진이 텍스트 입력으로 넘기게 한다.
      expect(await tester.sendKeyEvent(LogicalKeyboardKey.keyH, platform: 'windows'), isFalse);
      expect(await tester.sendKeyEvent(LogicalKeyboardKey.space, platform: 'windows'), isFalse);
      await tester.pump();
      expect(sent, isEmpty);
      await typeKey(tester, LogicalKeyboardKey.keyH, 'h');
      await typeKey(tester, LogicalKeyboardKey.keyI, 'i');
      expect(sent, ['h', 'i']);
    });

    testWidgets('Enter·화살표·Ctrl+C는 키 이벤트로 간다', (tester) async {
      await pumpLive(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter, platform: 'windows');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp, platform: 'windows');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft, platform: 'windows');
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC, platform: 'windows');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft, platform: 'windows');
      await tester.pump();
      expect(sent, ['\r', '\x1b[A', '\x03']);
    });

    group('터미널 출력 기록 (DESIGN.md 7장 10)', () {
      const env = DiagEnv(appVersion: 't', os: 't', locale: 't', dpr: 1);
      setUp(() {
        diag.traceTerminal = true;
        diag.start(env);
      });
      tearDown(() {
        diag.stop();
        diag.traceTerminal = false;
      });

      List<Map<String, dynamic>> traced() => [
        for (final l in const LineSplitter().convert(diag.stop()!.trace!.toJsonl()))
          jsonDecode(l) as Map<String, dynamic>,
      ];

      testWidgets('자동 커서 응답을 보내되 입력 대기와 동기화 표지만으로 프레임 지연을 만들지 않는다', (tester) async {
        final hub = await pumpLive(tester);
        void output(String s) => hub.handleOutput('t1', base64Encode(utf8.encode(s)));
        output('\x1b[6n');
        await tester.pump();
        expect(sent.single, endsWith('R'));
        final summary = diag.current!;
        final count = summary.timeline.stageTimes['outputToFrame']?.first ?? 0;
        output('\x1b[?2026h\x1b[?25l');
        await tester.pump(const Duration(milliseconds: 160));
        expect(summary.echoMs, isEmpty);
        expect(summary.timeline.stageTimes['outputToFrame']?.first ?? 0, count);
        output('abc\x1b[?25h\x1b[?2026l');
        await tester.pump();
        expect(summary.timeline.stageTimes['outputToFrame']!.first, count + 1);
        await engine(tester, '한');
        output('한');
        await tester.pump();
        expect(summary.echoMs, hasLength(1));
      });

      testWidgets('한글 조합 중 동기화가 만료돼도 커서가 숨은 동안에는 입력 위치를 유지한다', (tester) async {
        final hub = await pumpLive(tester);
        void output(String s) => hub.handleOutput('t1', base64Encode(utf8.encode(s)));
        Object? caret() => tester.testTextInput.log.lastWhere((c) => c.method == 'TextInput.setCaretRect').arguments;
        output('\x1b[8;3H');
        await tester.pump();
        await engine(tester, 'ㅎ', composing: 1);
        final original = caret();
        output('\x1b[?2026h\x1b[?25l');
        await tester.pump(const Duration(milliseconds: 160));
        output('\x1b[2;1Habc');
        await tester.pump();
        await engine(tester, '하', composing: 1);
        expect(caret(), original);
        expect(diag.current!.rowJump, 0);
        output('\x1b[8;4H\x1b[?25h\x1b[?2026l');
        await tester.pump();
        expect(diag.current!.rowJump, 0);
        expect(caret(), isNot(original));
        output('\x1b[9;1H');
        await tester.pump();
        expect(diag.current!.rowJump, 1, reason: '실제로 줄이 바뀌면 기록한다');
        await engine(tester, '한');
        expect(sent, ['한']);
      });

      testWidgets('포커스된 칸은 화면부터 남기고, 출력·보낸 크기·키 이름·확정 글자 수를 남긴다', (tester) async {
        final hub = await pumpLive(tester);
        hub.handleOutput('t1', base64Encode(utf8.encode('a\x08\x1b[K')));
        await tester.pump();
        await engine(tester, 'apple');
        await tester.sendKeyEvent(LogicalKeyboardKey.backspace, platform: 'windows');
        await tester.pump();

        final l = traced();
        final kinds = [for (final e in l) e['k']];
        expect(kinds.first, 'env');
        expect(kinds.indexOf('begin'), lessThan(kinds.indexOf('out')));
        final begin = l.firstWhere((e) => e['k'] == 'begin');
        expect(begin['sent'], [begin['cols'], begin['rows']]);
        final out = l.firstWhere((e) => e['k'] == 'out');
        // 출력 글자는 가려서 남긴다(이스케이프·제어 문자는 그대로).
        expect(utf8.decode(base64Decode(out['d'] as String)), 'x\x08\x1b[K');
        expect(l.where((e) => e['k'] == 'text').single['n'], 5);
        expect(l.where((e) => e['k'] == 'key').single['name'], 'backspace');
        // 친 글자 내용은 남기지 않는다.
        expect(l.any((e) => jsonEncode(e).contains('apple')), isFalse);
      });

      testWidgets('포커스 없는 칸(분할 화면의 다른 칸)의 출력은 남기지 않는다', (tester) async {
        final hub = await pumpLive(tester);
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();
        hub.handleOutput('t1', base64Encode(utf8.encode('x')));
        await tester.pump();
        expect(traced().any((e) => e['k'] == 'out'), isFalse);
      });

      testWidgets('포커스가 없던 동안 출력을 놓쳤으면 다시 포커스를 얻은 뒤 같은 칸 번호로 화면부터 다시 남긴다', (tester) async {
        final hub = await pumpLive(tester);
        hub.handleOutput('t1', base64Encode(utf8.encode('a')));
        await tester.pump();
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();
        hub.handleOutput('t1', base64Encode(utf8.encode('b')));
        await tester.pump();
        hub.focus('t1');
        await tester.pump();
        hub.handleOutput('t1', base64Encode(utf8.encode('c')));
        await tester.pump();

        final begins = traced().where((e) => e['k'] == 'begin').toList();
        expect(begins, hasLength(2));
        expect(begins.first.containsKey('again'), isFalse);
        expect(begins.last['again'], 'focus');
        expect(begins.last['p'], begins.first['p']);
        expect((begins.last['screen'] as List).first, startsWith('xx'), reason: '화면 글자도 가려서 남긴다');
      });
    });

    group('진단 기록 훅', () {
      const env = DiagEnv(appVersion: 't', os: 't', locale: 't', dpr: 1);
      setUp(() => diag.start(env));
      tearDown(diag.stop);

      testWidgets('확정되어 보낸 글자만 센다', (tester) async {
        await pumpLive(tester);
        await engine(tester, '아', composing: 1);
        await engine(tester, '안', composing: 1);
        await engine(tester, '안ㄴ', composing: 1);
        await engine(tester, '안녕');
        final s = diag.stop()!;
        expect(s.commits, 2);
        expect(s.chars, 2);
        expect(s.diverged, 0);
        expect(s.rowJump, 0);
      });

      testWidgets('포커스 없는 칸(분할 화면의 다른 칸)의 출력은 세지 않는다', (tester) async {
        final hub = await pumpLive(tester);
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();
        hub.handleOutput('t1', base64Encode(utf8.encode('\x1b[2J')));
        await tester.pump();
        expect(diag.stop()!.clears, 0);
      });

      testWidgets('서버와 끊긴 동안은 크기 어긋남을 세지 않는다', (tester) async {
        addTearDown(tester.view.reset);
        final hub = await pumpLive(tester);
        hub.disconnected();
        tester.view.physicalSize = const Size(500, 400);
        tester.view.devicePixelRatio = 1;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(diag.stop()!.sizeMismatch, 0);
      });

      testWidgets('엔진 버퍼가 보낸 글자 중간부터 바뀌면 어긋남으로 센다', (tester) async {
        await pumpLive(tester);
        await engine(tester, '가나');
        await engine(tester, '가다');
        expect(diag.stop()!.diverged, 1);
      });

      testWidgets('조합 중 Backspace는 IME, 확정 뒤 Backspace는 PTY로 센다', (tester) async {
        await pumpLive(tester);
        await engine(tester, '가', composing: 1);
        await tester.sendKeyEvent(LogicalKeyboardKey.backspace, platform: 'windows');
        await engine(tester, '가');
        await tester.sendKeyEvent(LogicalKeyboardKey.backspace, platform: 'windows');
        await tester.pump();
        expect(sent.last, '\x7f');
        final s = diag.stop()!;
        expect(s.bsIme, 1);
        expect(s.bsPty, 1);
      });

      testWidgets('조합 중 출력이 커서를 다른 줄로 옮기면 줄 튐으로 센다', (tester) async {
        final hub = await pumpLive(tester);
        await engine(tester, '가', composing: 1);
        hub.handleOutput('t1', base64Encode(utf8.encode('\r\nnext')));
        await tester.pump();
        expect(diag.stop()!.rowJump, 1);
      });

      testWidgets('확정과 함께 다음 조합이 시작되면 새 조합의 첫 행부터 잰다 (확정 글자 echo로 줄이 넘어간 것은 줄 튐이 아니다)', (tester) async {
        final hub = await pumpLive(tester);
        await engine(tester, '가', composing: 1);
        // 같은 프레임에: '가' 확정 echo가 줄을 넘기고, 다음 조합 'ㄴ'이 시작된다.
        hub.handleOutput('t1', base64Encode(utf8.encode('\r\n')));
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: '가ㄴ',
            selection: TextSelection.collapsed(offset: 2),
            composing: TextRange(start: 1, end: 2),
          ),
        );
        await tester.pump();
        expect(diag.stop()!.rowJump, 0);
      });

      testWidgets('입력 버퍼 값 모양과 이미 보낸 글자가 지워진 것을 센다', (tester) async {
        await pumpLive(tester);
        await engine(tester, '가나');
        await engine(tester, '가');
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: '가ㄴ다',
            selection: TextSelection.collapsed(offset: 2),
            composing: TextRange(start: 1, end: 2),
          ),
        );
        await tester.pump();
        final s = diag.stop()!;
        expect(s.updates, 3);
        expect(s.shrinks, 1);
        expect(s.shrinkChars, 1);
        expect(s.composingMid, 1);
        expect(s.caretNotEnd, 1);
      });

      testWidgets('보낸 뒤 첫 출력까지 시간과 화면 지우기를 센다', (tester) async {
        final hub = await pumpLive(tester);
        await engine(tester, '가');
        hub.handleOutput('t1', base64Encode(utf8.encode('\x1b[2J가')));
        await tester.pump();
        final s = diag.stop()!;
        expect(s.echoMs, hasLength(1));
        expect(s.clears, 1);
      });

      testWidgets('입력 연결이 붙고 끊긴 것, 터미널 리셋과 크기를 센다', (tester) async {
        await pumpLive(tester);
        tester.testTextInput.closeConnection();
        await tester.pump();
        final pane = tester.state(find.byType(TerminalPane)) as PtyView;
        pane.focus();
        await tester.pump();
        pane.reset();
        await tester.pump();
        tester.view.physicalSize = const Size(900, 500);
        addTearDown(tester.view.resetPhysicalSize);
        await tester.pump();
        final s = diag.stop()!;
        expect(s.dropped, 1);
        expect(s.attach, greaterThanOrEqualTo(1));
        expect(s.terminalResets, 1);
        expect(s.term, isNotNull);
        expect(s.resizes, greaterThanOrEqualTo(1));
      });

      testWidgets('입력 연결이 끊긴 동안 키로 간 글자를 다시 붙은 IME가 또 보내면 두 번 보냄으로 센다', (tester) async {
        await pumpLive(tester);
        tester.testTextInput.closeConnection();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.keyH, platform: 'windows');
        (tester.state(find.byType(TerminalPane)) as PtyView).focus();
        await tester.pump();
        await engine(tester, 'h');
        expect(sent, ['h', 'h']);
        expect(diag.stop()!.doubleSend, 1);
      });

      testWidgets('기록 중 크기를 바꾸고 바로 닫아도 남는 타이머·예외가 없다', (tester) async {
        await pumpLive(tester);
        tester.view.physicalSize = const Size(900, 500);
        addTearDown(tester.view.resetPhysicalSize);
        await tester.pump();
        await tester.pumpWidget(const SizedBox());
        expect(diag.stop(), isNotNull);
      });
    });
  });
}
