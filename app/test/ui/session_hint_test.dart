// 같은 폴더 세션 구별: 마지막 지시 앞부분을 카드 부제·탭(이름이 겹칠 때)·툴팁에 (DESIGN.md 8.1 "세션 구별", 2026-12-01).

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/ui/session_card.dart' show promptSnippet;

import '../widget_test.dart' show pumpApp, session;

void main() {
  test('promptSnippet: 공백을 한 칸으로, 길면 말줄임, 비면 null', () {
    expect(promptSnippet(null), isNull);
    expect(promptSnippet('  \n '), isNull);
    expect(promptSnippet('로그인\n  버그   고쳐줘'), '로그인 버그 고쳐줘');
    expect(promptSnippet('a' * 100, max: 10), '${'a' * 10}…');
  });

  testWidgets('카드 부제에 마지막 지시 앞부분', (tester) async {
    await pumpApp(tester, sessions: [session('obsa1111', prompt: '로그인 버그 고쳐줘'), session('obsb2222')]);
    expect(find.byKey(const ValueKey('card-prompt-obsa1111')), findsOneWidget);
    expect(find.text('로그인 버그 고쳐줘'), findsOneWidget);
    expect(find.byKey(const ValueKey('card-prompt-obsb2222')), findsNothing, reason: '지시가 없으면 부제도 없다');
  });

  testWidgets('탭: 작업 폴더가 같은 탭끼리는 지시 앞부분을 붙이고, 툴팁에도 넣는다. 혼자인 폴더는 붙이지 않는다', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [
        session('obsa1111', prompt: '로그인 버그 고쳐줘'),
        session('obsb2222', prompt: '테스트 추가'),
        session('obsc3333', workspace: r'C:\work\app-login', prompt: '혼자'),
      ],
    );
    c.openSession(c.board.byKey('obsa1111')!);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('focus-tab-prompt-obsa1111')), findsOneWidget);
    expect(find.byKey(const ValueKey('focus-tab-prompt-obsb2222')), findsOneWidget);
    expect(find.byKey(const ValueKey('focus-tab-prompt-obsc3333')), findsNothing);
    final tip = tester.widget<Tooltip>(
      find.ancestor(of: find.byKey(const ValueKey('focus-tab-obsc3333')), matching: find.byType(Tooltip)).first,
    );
    expect(tip.message, contains('혼자'));
  });
}
