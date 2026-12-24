// 세션을 띄우는 동안 탭 자리에 "시작 중"을 보이고, 그사이 떠난 세션은 "새 세션"으로 표시한다.
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/ui/starting_tab.dart';

import '../widget_test.dart' show FakeController, projects, pumpApp, session;

typedef _Reply = ({Session session, int includeSkipped});

/// 응답을 [replies]로 미룬다. 누른 순서대로 하나씩.
Future<(BoardController, List<Completer<_Reply>>)> _open(WidgetTester tester, {bool withSession = true}) async {
  final replies = <Completer<_Reply>>[];
  final c = await pumpApp(
    tester,
    sessions: [if (withSession) session('aaaa1111', tag: 'aaaa1111')],
    setup: (FakeController c) => c.onRequestSession = (_) {
      final r = Completer<_Reply>();
      replies.add(r);
      return r.future;
    },
  );
  return (c, replies);
}

_Reply _created(String tag) => (session: session(tag, tag: tag, status: Status.starting), includeSkipped: 0);

void main() {
  testWidgets('누른 만큼 바로 보이고, 뜨면 탭으로 바뀐다', (tester) async {
    final (c, replies) = await _open(tester);
    c.openSession(c.board.byKey('aaaa1111')!);
    await tester.pump();
    final pane = c.split!.activeId;
    unawaited(c.quickStartInPane(projects.first, pane));
    unawaited(c.quickStartInPane(projects.first, pane, agent: Agent.codex));
    await tester.pump();
    expect(find.byType(StartingTab), findsNWidgets(2));
    expect(
      tester.getTopLeft(find.byType(StartingTab).first).dx,
      greaterThan(tester.getTopLeft(find.byKey(const ValueKey('focus-tab-aaaa1111'))).dx),
    );

    replies.first.complete(_created('bbbb2222'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(StartingTab), findsOneWidget);
    expect(find.byKey(const ValueKey('focus-tab-bbbb2222')), findsOneWidget);
    replies.last.completeError(StateError('x'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(StartingTab), findsNothing, reason: '실패해도 지운다');
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('빈 프로젝트 화면에서도 보인다', (tester) async {
    final (c, replies) = await _open(tester, withSession: false);
    c.openProject('p1');
    await tester.pump();
    unawaited(c.quickStart(projects.first));
    await tester.pump();
    expect(find.byKey(const ValueKey('home-starting-0')), findsOneWidget);
    replies.single.complete(_created('bbbb2222'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(StartingTab), findsNothing);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('기다리다 대시보드로 갔으면 목록에 "새 세션" 칩, 열면 사라진다', (tester) async {
    final (c, replies) = await _open(tester);
    c.openSession(c.board.byKey('aaaa1111')!);
    await tester.pump();
    unawaited(c.quickStart(projects.first));
    c.setView(AppView.dashboard);
    await tester.pump();
    replies.single.complete(_created('bbbb2222'));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('tree-chevron-p1')));
    await tester.pump(const Duration(milliseconds: 300));
    final chip = find.byKey(const ValueKey('unseen-new-chip-bbbb2222'));
    expect(chip, findsOneWidget);
    c.openSession(c.board.byKey('aaaa1111')!);
    await tester.pump();
    expect(find.byKey(const ValueKey('unseen-tab-bbbb2222')), findsOneWidget);
    c.openSession(c.board.byKey('bbbb2222')!);
    await tester.pump();
    expect(chip, findsNothing);
    await tester.pump(const Duration(seconds: 1));
  });
}
