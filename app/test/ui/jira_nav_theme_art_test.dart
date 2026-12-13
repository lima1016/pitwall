// Jira 왼쪽 메뉴는 바탕을 칠하지 않는다: 사이드바 틀(또는 무궁화 테마의 ThemeArt 층)이 칠한다.
// 메뉴가 panel을 칠하면 무궁화 그림이 Jira 화면에서만 가려진다 (2026-12-08 사용자 보고).

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/jira/jira_nav.dart';

import 'jira_workspace_view_test.dart' show pumpJira;

void main() {
  for (final palette in [Palette.grandPrixDark, Palette.grandPrixLight]) {
    testWidgets('그랑프리 ${palette.brightness.name}의 Jira 메뉴에는 서킷 위에 차량을 중복 표시하지 않는다', (tester) async {
      await pumpJira(tester, palette: palette);
      expect(find.byKey(const ValueKey('grand-prix-car')), findsNothing);
      expect(palette.sidebarFill, palette.panelFill);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Jira 왼쪽 메뉴는 panel 바탕을 칠하지 않는다', (tester) async {
    await pumpJira(tester, mine: false);
    final nav = find.byType(JiraNavPane);
    expect(nav, findsOneWidget);
    expect(find.byKey(const ValueKey('grand-prix-car')), findsNothing);
    final panel = tester.element(nav).pal.panel;
    final painted = find.descendant(
      of: nav,
      matching: find.byWidgetPredicate((w) => w is ColoredBox && w.color == panel),
    );
    expect(painted, findsNothing);
  });
}
