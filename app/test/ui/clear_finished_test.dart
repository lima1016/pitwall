// 끝난 세션 정리 (DESIGN.md 2026-12-01): 보드 "완료" 묶음의 [끝난 세션 지우기]와
// 사이드바 트리의 "끝난 N개" 접기.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';

import '../widget_test.dart' show pumpApp, session;

const _clear = ValueKey('clear-finished');

void main() {
  testWidgets('[끝난 세션 지우기]: 확인 창에서 눌러야만 끝난 세션(ended/failed/stopped)만 하나씩 지운다', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [
        session('idle1111', status: Status.idle),
        session('endd2222', status: Status.ended),
        session('fail3333', status: Status.failed),
        session('stop4444', status: Status.stopped),
        session('work5555'),
      ],
    );
    await tester.tap(find.byKey(_clear));
    await tester.pumpAndSettle();
    expect(find.text(ko.clearFinishedBody(3)), findsOneWidget);
    await tester.tap(find.text(ko.permCancel));
    await tester.pumpAndSettle();
    expect(c.dismissals, isEmpty, reason: '취소하면 아무것도 지우지 않는다');

    await tester.tap(find.byKey(_clear));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-ok')));
    await tester.pumpAndSettle();
    expect(c.dismissals, ['endd2222', 'fail3333', 'stop4444']);
  });

  testWidgets('버튼은 상태 탭 줄 오른쪽 끝에 하나: 머리줄의 카드/목록 전환은 버튼이 생겨도 움직이지 않는다', (tester) async {
    await pumpApp(tester, sessions: [session('work1111')]);
    final toggle = find.byKey(const ValueKey('board-view-cards'));
    final before = tester.getRect(toggle);
    expect(find.byKey(_clear), findsNothing);

    await pumpApp(
      tester,
      sessions: [
        session('work1111'),
        session('endd2222', status: Status.ended),
        session('webe3333', project: 'p2', workspace: r'C:\work\web', status: Status.failed),
      ],
    );
    expect(find.byKey(_clear), findsOneWidget);
    expect(tester.getRect(toggle), before);
    expect(find.descendant(of: find.byKey(const ValueKey('board-status-tabs')), matching: find.byKey(_clear)), findsOneWidget);
    final done = tester.getRect(find.byKey(const ValueKey('board-filter-done')));
    final clear = tester.getRect(find.byKey(_clear));
    expect(clear.left, greaterThan(done.right), reason: '완료 탭 오른쪽');
    expect((clear.center.dy - done.center.dy).abs(), lessThan(8), reason: '같은 줄');
  });

  testWidgets('끝난 세션이 없으면(응답 완료만) 버튼이 없다', (tester) async {
    await pumpApp(tester, sessions: [session('idle1111', status: Status.idle)]);
    expect(find.byKey(_clear), findsNothing);
  });

  testWidgets('사이드바 트리: 끝난 세션은 "끝난 N개"로 접힌다. 지금 보는 끝난 세션은 접혀도 보인다', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [session('live1111'), session('endd2222', status: Status.ended), session('endd3333', status: Status.ended)],
    );
    await tester.tap(find.byKey(const ValueKey('tree-chevron-p1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tree-session-live1111')), findsOneWidget);
    expect(find.byKey(const ValueKey('tree-session-endd2222')), findsNothing);
    expect(find.text(ko.treeEnded(2)), findsOneWidget);

    c.openSession(c.board.byKey('endd2222')!);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tree-session-endd2222')), findsOneWidget);
    expect(find.byKey(const ValueKey('tree-session-endd3333')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('tree-ended-p1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tree-session-endd3333')), findsOneWidget);
  });
}
