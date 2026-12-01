// 끝난 세션 정리 (DESIGN.md 8.1 "끝난 세션 정리", 2026-12-01): 보드 "완료" 묶음의 [끝난 세션 지우기]와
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

  testWidgets('버튼은 보드 머리줄에 하나: 프로젝트 묶음 머리줄 안이 아니라 제목과 같은 머리줄', (tester) async {
    await pumpApp(
      tester,
      sessions: [
        session('endd2222', status: Status.ended),
        session('webe3333', project: 'p2', workspace: r'C:\work\web', status: Status.failed),
      ],
    );
    expect(find.byKey(_clear), findsOneWidget);
    for (final id in ['p1', 'p2']) {
      expect(find.descendant(of: find.byKey(ValueKey('board-project-$id')), matching: find.byKey(_clear)), findsNothing);
    }
    final title = tester.getRect(find.byKey(const ValueKey('board-title')));
    final first = tester.getRect(find.byKey(const ValueKey('board-project-p1')));
    expect(tester.getRect(find.byKey(_clear)).top, lessThan(first.top), reason: '프로젝트 묶음보다 위(보드 머리줄)');
    expect(tester.getRect(find.byKey(_clear)).bottom, greaterThan(title.top - 40));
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
