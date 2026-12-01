// 세션 구별: 마지막 지시는 늘 보이게 두지 않고 툴팁에만 (DESIGN.md 8.1 "세션 구별", 2026-12-01 사용자 요청으로 바뀜).
// 크게 보기 탭의 작업 중 세션은 보드 카드처럼 도는 고리.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/ui/common.dart' show RunSpinner;
import 'package:pitwall_app/ui/session_card.dart' show promptSnippet;

import '../widget_test.dart' show pumpApp, session;

Tooltip tipAbove(WidgetTester tester, Finder f) =>
    tester.widget<Tooltip>(find.ancestor(of: f, matching: find.byType(Tooltip)).first);

void main() {
  test('promptSnippet: 공백을 한 칸으로, 길면 말줄임, 비면 null', () {
    expect(promptSnippet(null), isNull);
    expect(promptSnippet('  \n '), isNull);
    expect(promptSnippet('로그인\n  버그   고쳐줘'), '로그인 버그 고쳐줘');
    expect(promptSnippet('a' * 100, max: 10), '${'a' * 10}…');
  });

  testWidgets('카드: 마지막 지시를 글자로 보이지 않고 이름 툴팁에만 둔다', (tester) async {
    await pumpApp(tester, sessions: [session('obsa1111', prompt: '로그인 버그 고쳐줘'), session('obsb2222')]);
    expect(find.text('로그인 버그 고쳐줘'), findsNothing);
    expect(find.byKey(const ValueKey('card-prompt-obsa1111')), findsNothing);
    expect(tipAbove(tester, find.byKey(const ValueKey('card-name-obsa1111'))).message, contains('로그인 버그 고쳐줘'));
  });

  testWidgets('탭: 지시를 글자로 붙이지 않고 툴팁에만 넣는다', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [session('obsa1111', prompt: '로그인 버그 고쳐줘'), session('obsb2222', prompt: '테스트 추가')],
    );
    c.openSession(c.board.byKey('obsa1111')!);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('focus-tab-prompt-obsa1111')), findsNothing);
    expect(find.text('테스트 추가'), findsNothing);
    expect(tipAbove(tester, find.byKey(const ValueKey('focus-tab-obsb2222'))).message, contains('테스트 추가'));
  });

  testWidgets('탭: 작업 중 세션만 도는 고리, 다른 상태는 모양 글리프', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [
        session('obsa1111'),
        session('obsb2222', status: Status.idle),
        session('obsc3333', status: Status.needsInput, pending: const InputPending('?')),
      ],
    );
    c.openSession(c.board.byKey('obsa1111')!);
    await tester.pump();
    await tester.pump();
    final spin = find.byKey(const ValueKey('focus-tab-spinner-obsa1111'));
    expect(spin, findsOneWidget);
    expect(find.descendant(of: spin, matching: find.byType(RunSpinner)), findsOneWidget);
    expect(find.byKey(const ValueKey('focus-tab-spinner-obsb2222')), findsNothing);
    expect(find.byKey(const ValueKey('focus-tab-spinner-obsc3333')), findsNothing);
  });
}
