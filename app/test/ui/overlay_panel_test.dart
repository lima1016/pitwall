// 좁은 창에서 겹쳐 뜨는 오른쪽 패널: 그림자 없이 `lineStrong` 선으로 층을 나눈다 (DESIGN.md 8.1 "테마 토큰", 2026-12-01).

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/theme/tokens.dart';

import '../widget_test.dart' show session;
import 'focus_split_test.dart' show open;
import 'right_panel_test.dart' show panel, pumpWithGit, rail, settle;

void main() {
  testWidgets('겹쳐 뜬 패널에는 그림자가 없고 왼쪽에 lineStrong 선', (tester) async {
    await pumpWithGit(tester, sessions: [session('obsa1111')], size: const Size(1000, 700));
    await open(tester, 'obsa1111');
    await settle(tester);
    await tester.tap(rail);
    await settle(tester);
    expect(panel, findsOneWidget);
    final box = tester.widget<DecoratedBox>(find.byKey(const ValueKey('right-panel-overlay')));
    final d = box.decoration as BoxDecoration;
    expect(d.boxShadow, isNull);
    final pal = Theme.of(tester.element(panel)).extension<Palette>()!;
    expect((d.border! as Border).left.color, pal.lineStrong);
  });
}
