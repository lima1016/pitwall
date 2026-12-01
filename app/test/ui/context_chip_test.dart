// 세션 컨텍스트 사용률 칩 (DESIGN.md 4.5 "세션 컨텍스트"): 카드·크게 보기 탭·사이드바 세션 줄.
// 70% 이상 주황(hot), 90% 이상 빨강(bad), 모르면 그리지 않는다. 사용률만 바뀌어도 가볍게 다시 그린다.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/context_chip.dart';

import '../widget_test.dart' show pumpApp, session;

Finder chip(String key) => find.byKey(ValueKey('context-$key'));

void main() {
  testWidgets('값이 없으면 그리지 않고, 있으면 NN%와 툴팁', (tester) async {
    await pumpApp(tester, sessions: [session('a1', tag: 't-a1'), session('b1', tag: 't-b1', context: 42)]);
    expect(chip('t-a1'), findsNothing);
    expect(find.descendant(of: chip('t-b1').first, matching: find.text('42%')), findsOneWidget);
    expect(find.byTooltip(ko.contextTip(42)), findsWidgets);
  });

  testWidgets('70% 이상 주황, 90% 이상 빨강, 그 아래는 흐린 글자', (tester) async {
    await pumpApp(
      tester,
      sessions: [
        session('a1', tag: 't-a1', context: 69),
        session('b1', tag: 't-b1', context: 70),
        session('c1', tag: 't-c1', context: 90),
      ],
    );
    final pal = tester.element(chip('t-a1').first).pal;
    Color colorOf(String key, String text) =>
        tester.widget<Text>(find.descendant(of: chip(key).first, matching: find.text(text))).style!.color!;
    expect(colorOf('t-a1', '69%'), pal.muted);
    expect(colorOf('t-b1', '70%'), pal.hot);
    expect(colorOf('t-c1', '90%'), pal.bad);
    expect(find.byTooltip(ko.contextTip(90)), findsWidgets);
  });

  testWidgets('카드·사이드바 줄에 보이고, 크게 보기 탭에도 보인다', (tester) async {
    final s = session('a1', tag: 't-a1', context: 55);
    final c = await pumpApp(tester, sessions: [s]);
    expect(chip('t-a1'), findsOneWidget, reason: '보드 카드');
    // 사이드바 프로젝트를 펼치면 세션 줄에도.
    await tester.tap(find.byKey(const ValueKey('tree-chevron-p1')));
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byKey(const ValueKey('tree-session-t-a1')), matching: chip('t-a1')), findsOneWidget);
    expect(chip('t-a1'), findsNWidgets(2), reason: '카드 + 사이드바');
    c.openSession(s);
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byKey(const ValueKey('focus-tab-t-a1')), matching: chip('t-a1')), findsOneWidget);
  });

  testWidgets('사용률만 바뀐 갱신에도 칩이 바뀐다(가벼운 다시 그리기)', (tester) async {
    final c = await pumpApp(tester, sessions: [session('a1', tag: 't-a1', context: 10)]);
    expect(find.text('10%'), findsWidgets);
    c.debugApplyLive(SessionUpserted(session('a1', tag: 't-a1', context: 88)));
    await tester.pump();
    expect(find.text('10%'), findsNothing);
    expect(find.text('88%'), findsWidgets);
  });

  test('칩 색 기준', () {
    expect(contextLevel(null), ContextLevel.none);
    expect(contextLevel(0), ContextLevel.normal);
    expect(contextLevel(69), ContextLevel.normal);
    expect(contextLevel(70), ContextLevel.high);
    expect(contextLevel(89), ContextLevel.high);
    expect(contextLevel(90), ContextLevel.full);
  });
}
