// 크게 보기에서 권한에 답한 뒤 칩: 다른 대기 세션이 있으면 "다음 대기", 없으면 "이전 세션" (DESIGN.md 2026-12-01).

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';

import '../widget_test.dart' show FakeController, answerable, pumpApp, session;

Finder get chip => find.byKey(const ValueKey('after-answer-chip'));

Future<void> show(WidgetTester tester, FakeController c, String key) async {
  c.openSession(c.board.byKey(key)!);
  await tester.pump();
  await tester.pump();
}

void main() {
  testWidgets('답하기 전에는 칩이 없다. 답한 뒤 다른 대기가 없으면 "이전 세션"으로 돌아간다', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [session('obsa1111'), session('obsp2222', status: Status.needsPermission, pending: answerable)],
    );
    await show(tester, c, 'obsa1111');
    await show(tester, c, 'obsp2222');
    expect(chip, findsNothing);
    await tester.pump(); // 팝업은 다음 프레임에 뜬다
    await tester.tap(find.textContaining(ko.permAllow));
    await tester.pump();
    expect(c.answers.single.$1, 'obsp2222');
    expect(find.text(ko.afterAnswerBack('feat/obsa1111')), findsOneWidget);
    await tester.tap(chip);
    await tester.pump();
    await tester.pump();
    expect(c.focusKey, 'obsa1111');
    expect(chip, findsNothing, reason: '다른 세션으로 옮기면 칩은 사라진다');
  });

  testWidgets('다른 대기 세션이 있으면 "다음 대기"가 먼저다', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [
        session('obsa1111'),
        session('obsp2222', status: Status.needsPermission, pending: answerable),
        session('obsw3333', status: Status.needsInput),
      ],
    );
    await show(tester, c, 'obsa1111');
    await show(tester, c, 'obsp2222');
    await tester.pump(); // 팝업은 다음 프레임에 뜬다
    await tester.tap(find.textContaining(ko.permAllow));
    await tester.pump();
    expect(find.text(ko.afterAnswerNext('feat/obsw3333')), findsOneWidget);
    await tester.tap(chip);
    await tester.pump();
    await tester.pump();
    expect(c.focusKey, 'obsw3333');
  });

  testWidgets('보드에서 바로 열어 답했고 다른 대기도 없으면 칩이 없다', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [session('obsp2222', status: Status.needsPermission, pending: answerable)],
    );
    await show(tester, c, 'obsp2222');
    await tester.pump(); // 팝업은 다음 프레임에 뜬다
    await tester.tap(find.textContaining(ko.permAllow));
    await tester.pump();
    expect(chip, findsNothing);
  });
}
