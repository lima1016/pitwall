// 확인하지 않은 완료 표시와 탭의 상태 기호 (DESIGN.md 8.1 "완료 표시", 2026-12-01). 앱 메모리에만 둔다.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/ui/common.dart' show StatusGlyph;

import '../state/open_project_test.dart' show controller, s;
import '../widget_test.dart' show pumpApp, session;

void main() {
  group('컨트롤러', () {
    test('작업 중 → 응답 완료면 확인하지 않은 완료. 열어 보면 지워진다', () {
      final c = controller([s('a'), s('b')]);
      c.debugApplyLive(SessionUpserted(s('a', status: Status.idle)));
      expect(c.isUnseenDone(c.board.byKey('a')!), isTrue);
      c.openSession(c.board.byKey('a')!);
      expect(c.isUnseenDone(c.board.byKey('a')!), isFalse);
    });

    test('대기 → 실패도 표시. 다시 작업 중이 되면 지운다', () {
      final c = controller([s('a', status: Status.needsInput)]);
      c.debugApplyLive(SessionUpserted(s('a', status: Status.failed)));
      expect(c.isUnseenDone(c.board.byKey('a')!), isTrue);
      c.debugApplyLive(SessionUpserted(s('a', status: Status.working)));
      expect(c.isUnseenDone(c.board.byKey('a')!), isFalse);
    });

    test('보고 있는 세션이 끝나면 표시하지 않는다. 처음 보는 끝난 세션·중지도 표시하지 않는다', () {
      final c = controller([s('a'), s('b')]);
      c.openSession(c.board.byKey('a')!);
      c.debugApplyLive(SessionUpserted(s('a', status: Status.ended)));
      expect(c.isUnseenDone(c.board.byKey('a')!), isFalse);
      c.debugApplyLive(SessionUpserted(s('n', status: Status.ended)));
      expect(c.isUnseenDone(c.board.byKey('n')!), isFalse);
      c.debugApplyLive(SessionUpserted(s('b', status: Status.stopped)));
      expect(c.isUnseenDone(c.board.byKey('b')!), isFalse);
    });

    test('대시보드에 있으면 크게 보던 세션도 보이지 않는 것으로 본다', () {
      final c = controller([s('a')]);
      c.openSession(c.board.byKey('a')!);
      c.setView(AppView.dashboard);
      c.debugApplyLive(SessionUpserted(s('a', status: Status.idle)));
      expect(c.isUnseenDone(c.board.byKey('a')!), isTrue);
    });
  });

  testWidgets('탭: 끝난 세션은 체크·오류 모양, 열어 보지 않은 완료는 점. 사이드바 트리·목록 줄에도 점', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [session('obsa1111'), session('obsb2222'), session('obsf3333', status: Status.failed)],
    );
    c.debugApplyLive(SessionUpserted(session('obsb2222', status: Status.idle)));
    await tester.pump();
    expect(find.byKey(const ValueKey('unseen-obsb2222')), findsOneWidget, reason: '보드 완료 목록 줄');

    c.openSession(c.board.byKey('obsa1111')!);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('unseen-tab-obsb2222')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tree-chevron-p1')));
    await tester.pump();
    expect(find.byKey(const ValueKey('unseen-tree-obsb2222')), findsOneWidget, reason: '펼친 프로젝트 트리 줄');
    final glyphs = tester.widgetList<StatusGlyph>(find.byType(StatusGlyph)).map((g) => g.status).toSet();
    expect(glyphs, containsAll([Status.idle, Status.failed]));
    expect(
      find.descendant(of: find.byKey(const ValueKey('focus-tab-obsf3333')), matching: find.byIcon(Icons.error_outline)),
      findsOneWidget,
    );

    c.openSession(c.board.byKey('obsb2222')!);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('unseen-tab-obsb2222')), findsNothing);
  });
}
