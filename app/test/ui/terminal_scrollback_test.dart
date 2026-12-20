// 터미널 스크롤백 줄 수: 새 터미널은 설정 값으로 만들고, 숨겨 둔 터미널은 값이 다르면 다시 열 때 새로 만든다.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/agent.dart';
import 'package:pitwall_app/api/pty.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/terminal_pane.dart';
import 'package:xterm2/xterm.dart';

void main() {
  late ValueNotifier<String> tag;

  Future<void> pump(WidgetTester tester, ThemeController? theme) async {
    tag = ValueNotifier('t1');
    addTearDown(tag.dispose);
    final hub = PtyHub()..connected((_) => true);
    Widget pane = ValueListenableBuilder<String>(
      valueListenable: tag,
      builder: (_, t, _) => TerminalPane(hub: hub, tag: t, readOnly: true, agent: Agent.claude),
    );
    if (theme != null) pane = TerminalFontScope(theme: theme, child: pane);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: const [Palette.dark]),
        home: Scaffold(body: pane),
      ),
    );
    await tester.pump();
  }

  Terminal terminal(WidgetTester tester) => tester.widget<TerminalView>(find.byType(TerminalView)).terminal;

  testWidgets('설정이 없으면 기본 5천 줄로 만든다', (tester) async {
    await pump(tester, null);
    expect(terminal(tester).maxLines, terminalScrollbackDefault);
  });

  testWidgets('설정 값으로 만들고, 숨겨 둔 터미널은 값이 바뀌었으면 다시 열 때 새로 만든다', (tester) async {
    final theme = ThemeController(SettingsStore(null));
    await theme.setTerminalScrollback(25000);
    await pump(tester, theme);
    final first = terminal(tester);
    expect(first.maxLines, 25000);

    // 값이 같으면 숨겨 둔 터미널을 그대로 이어 쓴다.
    tag.value = 't2';
    await tester.pump();
    tag.value = 't1';
    await tester.pump();
    expect(identical(terminal(tester), first), isTrue);

    first.write('line\r\n' * 100);
    expect(first.buffer.scrollBack, greaterThan(0));
    await theme.setTerminalScrollback(10000);
    await tester.pump();
    expect(identical(terminal(tester), first), isTrue, reason: '보이는 터미널은 다시 열 때까지 그대로 둔다');
    tag.value = 't2';
    await tester.pump();
    expect(terminal(tester).maxLines, 10000);
    tag.value = 't1';
    await tester.pump();
    expect(identical(terminal(tester), first), isFalse);
    expect(terminal(tester).maxLines, 10000);
    expect(first.buffer.scrollBack, 0, reason: '버린 터미널의 줄은 비워 메모리를 놓는다');
  });
}
