// 세션 컨텍스트 사용률: 카드·크게 보기 아래 정보 줄·오른쪽 패널.
// 70% 이상 주황(hot), 90% 이상 빨강(bad), 모르면 그리지 않는다. 사용률만 바뀌어도 가볍게 다시 그린다.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/context_chip.dart';

import '../widget_test.dart' show pumpApp, session;
import 'focus_split_test.dart' show open;
import 'right_panel_test.dart' show pumpWithGit, settle;

Finder chip(String key) => find.byKey(ValueKey('context-$key'));

void main() {
  testWidgets('값이 없으면 그리지 않고, 있으면 NN%와 툴팁', (tester) async {
    await pumpApp(tester, sessions: [session('a1', tag: 't-a1'), session('b1', tag: 't-b1', context: 42)]);
    expect(chip('t-a1'), findsNothing);
    expect(find.descendant(of: chip('t-b1').first, matching: find.text('42%')), findsOneWidget);
    expect(find.byTooltip(ko.contextTip(42)), findsWidgets);
  });

  testWidgets('막대 게이지 + 숫자: 70% 이상 주황, 90% 이상 빨강, 그 아래는 또렷한 글자', (tester) async {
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
    expect(colorOf('t-a1', '69%'), pal.fg2);
    // 막대는 사용률만큼 찬다.
    final bar = tester.widget<FractionallySizedBox>(find.byKey(const ValueKey('context-bar-t-a1')).first);
    expect(bar.widthFactor, closeTo(0.69, 0.001));
    expect(colorOf('t-b1', '70%'), pal.hot);
    expect(colorOf('t-c1', '90%'), pal.bad);
    expect(find.byTooltip(ko.contextTip(90)), findsWidgets);
  });

  testWidgets('카드에 보인다. 사이드바 줄과 크게 보기 탭에는 없다(아래 정보 줄에 있다)', (tester) async {
    final s = session('a1', tag: 't-a1', context: 55);
    final c = await pumpApp(tester, sessions: [s]);
    expect(chip('t-a1'), findsOneWidget, reason: '보드 카드');
    await tester.tap(find.byKey(const ValueKey('tree-chevron-p1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tree-session-t-a1')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('tree-session-t-a1')), matching: chip('t-a1')), findsNothing);
    expect(chip('t-a1'), findsOneWidget, reason: '카드만');
    c.openSession(s);
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byKey(const ValueKey('focus-tab-t-a1')), matching: chip('t-a1')), findsNothing);
    expect(find.descendant(of: find.byKey(const ValueKey('focus-footer')), matching: chip('t-a1')), findsOneWidget);
  });

  testWidgets('오른쪽 worktree 패널 세션 줄과 크게 보기 아래 정보 줄에도 보인다', (tester) async {
    // 메인 폴더 카드는 없으므로 패널 세션 줄은 worktree에서 도는 세션으로 본다.
    await pumpWithGit(tester, sessions: [
      session('aaaa1111', tag: 'tttt1111', context: 77),
      session('bbbb2222', tag: 'tttt2222', context: 55, workspace: 'C:/git/app-api'),
    ]);
    await open(tester, 'aaaa1111');
    await settle(tester);
    expect(find.descendant(of: find.byKey(const ValueKey('right-panel')), matching: chip('tttt2222')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('focus-footer')), matching: chip('tttt1111')), findsOneWidget);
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
