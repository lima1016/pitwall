// 세션 구별: 마지막 지시는 늘 보이게 두지 않고 툴팁에만 (DESIGN.md 2026-12-01 사용자 요청으로 바뀜).
// 크게 보기 탭의 작업 중 세션은 보드 카드와 같은 정지 아이콘.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/ui/common.dart' show RunSpinner, StatusPainter, StatusShape;
import 'package:pitwall_app/ui/session_card.dart' show promptSnippet, shownReply;

import '../widget_test.dart' show pumpApp, session;

Tooltip tipAbove(WidgetTester tester, Finder f) =>
    tester.widget<Tooltip>(find.ancestor(of: f, matching: find.byType(Tooltip)).first);

void main() {
  test('promptSnippet: 공백을 한 칸으로, 길면 말줄임, 비면 null', () {
    expect(promptSnippet(null), isNull);
    expect(promptSnippet('  \n '), isNull);
    expect(promptSnippet('로그인\n  버그   고쳐줘'), '로그인 버그 고쳐줘');
    expect(promptSnippet('a' * 100, max: 10), '${'a' * 10}…');
    // 앞이 빈 줄뿐인 긴 지시도 내용이 보인다. 아주 긴 지시는 앞부분만 보고 말줄임.
    expect(promptSnippet('${'\n' * 5000}fix the bug'), 'fix the bug');
    expect(promptSnippet('${'a ' * 5000}z', max: 4000), endsWith('…'));
  });

  testWidgets('카드: 마지막 지시를 글자로 보이지 않고 이름 툴팁에만 둔다', (tester) async {
    await pumpApp(tester, sessions: [session('obsa1111', prompt: '로그인 버그 고쳐줘'), session('obsb2222')]);
    expect(find.text('로그인 버그 고쳐줘'), findsNothing);
    expect(find.byKey(const ValueKey('card-prompt-obsa1111')), findsNothing);
    expect(tipAbove(tester, find.byKey(const ValueKey('card-name-obsa1111'))).message, contains('로그인 버그 고쳐줘'));
  });

  testWidgets('보드: 끝난 차례의 마지막 답 한 줄은 쉬는·끝난 세션에만', (tester) async {
    await pumpApp(
      tester,
      sessions: [
        session('obsa1111', status: Status.idle, reply: '로그인 버그를 고쳤다'),
        session('obsb2222', status: Status.ended, reply: '정리 끝'),
        session('obsc3333', reply: '지난 답'),
        session('obsd4444', status: Status.needsInput, pending: const InputPending('?'), reply: '대기 답'),
      ],
    );
    expect(find.textContaining('로그인 버그를 고쳤다'), findsOneWidget);
    expect(find.textContaining('정리 끝'), findsOneWidget);
    expect(find.textContaining('지난 답'), findsNothing, reason: '작업 중');
    expect(find.textContaining('대기 답'), findsNothing, reason: '대기 중');
  });

  test('shownReply: 쉼·끝남에서만, 빈 값은 null', () {
    expect(shownReply(session('a', status: Status.idle, reply: 'x')), 'x');
    expect(shownReply(session('a', status: Status.ended, reply: 'x')), 'x');
    expect(shownReply(session('a', status: Status.working, reply: 'x')), isNull);
    expect(shownReply(session('a', status: Status.failed, reply: 'x')), isNull);
    expect(shownReply(session('a', status: Status.idle, reply: '  ')), isNull);
    expect(shownReply(session('a', status: Status.idle)), isNull);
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

  testWidgets('탭: 상태마다 다른 정지 아이콘 (작업 중 파형), 도는 고리 없음', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [
        session('obsa1111'),
        session('obsb2222', status: Status.idle),
        session(
          'obsc3333',
          status: Status.needsInput,
          pending: const InputPending('?'),
        ),
      ],
    );
    c.openSession(c.board.byKey('obsa1111')!);
    await tester.pump();
    await tester.pump();
    Finder icon(String key, StatusShape shape) => find.descendant(
      of: find.byKey(ValueKey('focus-tab-status-$key')),
      matching: find.byWidgetPredicate(
        (w) =>
            w is CustomPaint &&
            w.painter is StatusPainter &&
            (w.painter as StatusPainter).shape == shape,
      ),
    );
    expect(icon('obsa1111', StatusShape.wave), findsOneWidget);
    expect(icon('obsb2222', StatusShape.check), findsOneWidget);
    expect(icon('obsc3333', StatusShape.bubble), findsOneWidget);
    expect(find.byType(RunSpinner), findsNothing);
  });
}
