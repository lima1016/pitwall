// 확인하지 않은 완료 표시와 탭의 상태 기호 (DESIGN.md 2026-12-01). 앱 메모리에만 둔다.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/team_types.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/split_layout.dart' show DropEdge;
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

    test('팀원의 완료는 채널을 열면 지워지고, 채널을 보는 중에는 표시하지 않는다', () {
      Session m(String id, String team, {Status status = Status.working}) =>
          s(id, team: team, status: status);
      final c = controller([m('a', 't1'), m('b', 't1'), m('x', 't2')]);
      for (final t in ['t1', 't2']) {
        c.teams.apply(TeamUpserted(Team(id: t, projectId: 'p1', name: t)));
      }
      bool unseen(String id) => c.isUnseenDone(c.board.byKey(id)!);
      c.debugApplyLive(SessionUpserted(m('a', 't1', status: Status.idle)));
      c.debugApplyLive(SessionUpserted(m('x', 't2', status: Status.idle)));
      expect((unseen('a'), unseen('x')), (true, true));
      c.openTeamChannel('t1');
      expect((unseen('a'), unseen('x')), (false, true), reason: '연 팀만');
      c.debugApplyLive(SessionUpserted(m('b', 't1', status: Status.idle)));
      expect(unseen('b'), isFalse, reason: '채널에 답이 보인다');
      c.openSession(c.board.byKey('x')!);
      c.debugApplyLive(SessionUpserted(m('b', 't1')));
      c.debugApplyLive(SessionUpserted(m('b', 't1', status: Status.idle)));
      expect(unseen('b'), isTrue, reason: '채널을 떠난 뒤');
      c.openTeamChannel('t1');
      c.debugApplyLive(SessionUpserted(m('a', 't1')));
      c.debugApplyLive(SessionUpserted(m('a', 't1', status: Status.failed)));
      expect(unseen('a'), isTrue, reason: '죽은 팀원은 채널에 안 보인다');
    });

    test('분할: 보이지만 지금 칸이 아닌 세션이 끝나면 표시하고, 그 칸을 누르면 지운다', () {
      final c = controller([s('a'), s('b')]);
      c.openSession(c.board.byKey('a')!);
      c.openSession(c.board.byKey('b')!);
      final paneA = c.split!.paneOf('a')!;
      c.dropTab(paneA, c.board.byKey('b')!, DropEdge.right);
      expect(c.split!.paneOf('a'), isNot(c.split!.paneOf('b')), reason: '두 칸');
      expect(c.focusKey, 'b');
      c.debugApplyLive(SessionUpserted(s('a', status: Status.idle)));
      expect(c.isUnseenDone(c.board.byKey('a')!), isTrue);
      c.activatePane(c.split!.paneOf('a')!);
      expect(c.isUnseenDone(c.board.byKey('a')!), isFalse);
    });

    test('pitwall 창이 앞에 없으면 보던 세션이 끝나도 표시하고, 그 칸을 누르면 지운다', () {
      final c = controller([s('a')]);
      var focused = false;
      c.debugWindowFocused = () => focused;
      c.openSession(c.board.byKey('a')!);
      c.debugApplyLive(SessionUpserted(s('a', status: Status.idle)));
      expect(c.isUnseenDone(c.board.byKey('a')!), isTrue);
      focused = true;
      c.activatePane(c.split?.activeId ?? 0);
      expect(c.isUnseenDone(c.board.byKey('a')!), isFalse, reason: '돌아와서 칸(터미널)을 누름');
    });

    test('분할: 창이 앞에 없으면 지금 칸도 표시하고, 이미 지금 칸이어도 누르면 지운다', () {
      final c = controller([s('a'), s('b')]);
      c.debugWindowFocused = () => false;
      c.openSession(c.board.byKey('a')!);
      c.openSession(c.board.byKey('b')!);
      c.dropTab(c.split!.paneOf('a')!, c.board.byKey('b')!, DropEdge.right);
      expect(c.focusKey, 'b');
      c.debugApplyLive(SessionUpserted(s('b', status: Status.idle)));
      expect(c.isUnseenDone(c.board.byKey('b')!), isTrue);
      c.activatePane(c.split!.paneOf('b')!);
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

  testWidgets('탭: 끝난 세션은 체크·오류 모양, 열어 보지 않은 완료는 점. 사이드바 트리 줄은 점 대신 진한 이름', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [session('obsa1111'), session('obsb2222'), session('obsf3333', status: Status.failed)],
    );
    c.debugApplyLive(SessionUpserted(session('obsb2222', status: Status.idle)));
    await tester.pump();
    expect(find.byKey(const ValueKey('unseen-obsb2222')), findsOneWidget, reason: '보드 카드(턴만 끝난 세션은 카드 그대로)');

    c.openSession(c.board.byKey('obsa1111')!);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('unseen-tab-obsb2222')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tree-chevron-p1')));
    await tester.pump();
    // 2026-12-07: 트리 줄은 끝의 점 대신 이름을 진하게(안 읽음).
    Text treeName(String id) => tester.widget<Text>(
      find.descendant(of: find.byKey(ValueKey('tree-session-$id')), matching: find.byType(Text)).first,
    );
    expect(find.byKey(const ValueKey('unseen-tree-obsb2222')), findsNothing);
    expect(treeName('obsb2222').style!.fontWeight, FontWeight.w600, reason: '안 본 완료');
    // 2026-12-12: 진한 이름에 더해 오른쪽에 "새 답변" 칩.
    expect(
      find.descendant(of: find.byKey(const ValueKey('unseen-chip-obsb2222')), matching: find.text(L.unseenChip)),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('unseen-chip-obsa1111')), findsNothing);
    final glyphs = tester.widgetList<StatusGlyph>(find.byType(StatusGlyph)).map((g) => g.status).toSet();
    expect(glyphs, containsAll([Status.idle, Status.failed]));
    expect(
      find.descendant(of: find.byKey(const ValueKey('focus-tab-obsf3333')), matching: find.byIcon(Icons.close_rounded)),
      findsOneWidget,
    );

    c.openSession(c.board.byKey('obsb2222')!);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('unseen-tab-obsb2222')), findsNothing);
    c.openSession(c.board.byKey('obsa1111')!);
    await tester.pump();
    expect(treeName('obsb2222').style!.fontWeight, isNot(FontWeight.w600), reason: '열어 봤으니 보통 굵기');
    expect(find.byKey(const ValueKey('unseen-chip-obsb2222')), findsNothing);
  });

  testWidgets('분할: 지금 칸이 아닌 칸의 세션이 끝나면 칸 테두리, 그 칸을 누르면 사라진다', (tester) async {
    final c = await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
    c.openSession(c.board.byKey('obsa1111')!);
    c.openSession(c.board.byKey('obsb2222')!);
    c.dropTab(c.split!.paneOf('obsa1111')!, c.board.byKey('obsb2222')!, DropEdge.right);
    await tester.pump();
    final paneA = c.split!.paneOf('obsa1111')!;
    expect(find.byKey(ValueKey('pane-done-$paneA')), findsNothing);
    // 테두리가 켜지고 꺼져도 칸 안(터미널)은 다시 만들지 않는다.
    final body = tester.element(find.byKey(ValueKey('pane-drop-$paneA')));

    c.debugApplyLive(SessionUpserted(session('obsa1111', status: Status.idle)));
    await tester.pump();
    expect(find.byKey(ValueKey('pane-done-$paneA')), findsOneWidget);
    expect(identical(tester.element(find.byKey(ValueKey('pane-drop-$paneA'))), body), isTrue, reason: '켤 때');
    final ring = find.descendant(of: find.byKey(ValueKey('pane-done-$paneA')), matching: find.byType(DecoratedBox));
    final first = (tester.widget<DecoratedBox>(ring).decoration as BoxDecoration).border;
    await tester.pump(const Duration(milliseconds: 350));
    expect((tester.widget<DecoratedBox>(ring).decoration as BoxDecoration).border, first, reason: '숨쉬지 않는 선');
    await tester.pump(const Duration(seconds: 5));

    c.activatePane(paneA);
    await tester.pump();
    expect(find.byKey(ValueKey('pane-done-$paneA')), findsNothing);
    expect(identical(tester.element(find.byKey(ValueKey('pane-drop-$paneA'))), body), isTrue, reason: '끌 때');
  });
}
