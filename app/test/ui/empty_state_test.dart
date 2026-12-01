// M6.0 빈 상태 (DESIGN.md 8.1 "M6.0 UI 개편" 빈 상태): 아이콘 상자, 제목, 설명, 선택인 명령 칩(복사), [+ 새 세션].
// 보드 빈 상태에는 `pitwall init` 칩이 없다(hook 연결은 보드 위 연결 카드, #40). 필터로 비었으면 버튼 없이.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/board_state.dart';
import 'package:pitwall_app/ui/common.dart';

import '../widget_test.dart' show pumpApp;
import 'language_test.dart' show expectClean;

void main() {
  testWidgets('빈 보드: 제목·설명, [+ 새 세션]은 새 세션 창. pitwall init 칩은 없다', (tester) async {
    await pumpApp(tester);
    expect(find.text(ko.boardEmptyTitle), findsOneWidget);
    expect(find.text(ko.boardEmpty), findsOneWidget);
    expect(find.text('pitwall init'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('empty-new-session')));
    await tester.pumpAndSettle();
    expect(find.text(ko.newTitle), findsOneWidget);
  });

  testWidgets('명령 칩 [복사]는 클립보드에 명령만 넣는다', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: EmptyState(icon: Icons.terminal, title: 't', lines: ['l'], command: 'pitwall init'),
        ),
      ),
    );
    await tester.tap(find.byTooltip(ko.copyCommand));
    await tester.pump();
    expect(copied, ['pitwall init']);
    expect(find.byTooltip(ko.copied), findsOneWidget);
  });

  testWidgets('필터로 비었으면 칩과 버튼 없이 제목과 설명만', (tester) async {
    final c = await pumpApp(tester);
    c.setFilter(const ProjectFilter('p2'));
    await tester.pump();
    expect(find.text(ko.boardEmptyFilteredTitle), findsOneWidget);
    expect(find.text('pitwall init'), findsNothing);
    expect(find.byKey(const ValueKey('empty-new-session')), findsNothing);
  });

  testWidgets('서버 없음 화면도 같은 빈 상태 위젯', (tester) async {
    await pumpApp(tester, status: ConnectionStatus.serverDown, reason: DownReason.noRuntime);
    expect(find.byType(EmptyState), findsOneWidget);
    expect(find.byKey(const ValueKey('empty-icon')), findsOneWidget);
  });

  group('넘치지 않는다', () {
    for (final lang in AppLanguage.values) {
      for (final light in [false, true]) {
        for (final size in const [Size(1400, 900), Size(640, 480)]) {
          testWidgets('${lang.name} ${light ? 'light' : 'dark'} ${size.width.toInt()}', (tester) async {
            setLanguage(lang);
            final t = ThemeController(SettingsStore(null));
            await t.setChoice(light ? ThemeChoice.light : ThemeChoice.dark);
            await pumpApp(tester, theme: t, size: size);
            expect(find.byKey(const ValueKey('empty-new-session')), findsOneWidget);
            expectClean(tester);
          });
        }
      }
    }
  });
}
