// 다시 빌드 범위 (DESIGN.md M6.7 "5. 셸 다시 빌드 줄이기", 13장 2026-12-01).
// hook은 도구를 쓸 때마다 오므로 작업 중에는 대부분이 활동 글자만 바뀐 upsert다. 그때 가운데 영역 전체
// (보드 전체, 크게 보기, 칸마다 터미널, 오른쪽 패널)를 다시 빌드하지 않고 그 글자를 보이는 작은 위젯만 다시 그린다.
// 위젯 객체가 그대로(identical)면 부모가 다시 빌드하지 않은 것이다.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/state/board_controller.dart' show RightPanelTab;
import 'package:pitwall_app/ui/board_view.dart' show BoardGrid, FocusView, MainArea;
import 'package:pitwall_app/ui/files_tab.dart' show FilesTab;
import 'package:pitwall_app/ui/focus_screen.dart' show FocusScreen;
import 'package:pitwall_app/ui/right_panel.dart' show RightPanel;
import 'package:pitwall_app/ui/session_card.dart' show SessionCard;
import 'package:pitwall_app/ui/terminal_pane.dart' show TerminalPane;

import '../widget_test.dart' show FakeController, pumpApp, session;

Session owned(String id, {String? activity, Status status = Status.working}) =>
    session(id, tag: id, status: status, activity: activity);

/// 실제 `/ws` 이벤트와 같은 길(`_applyLive`)로 넣는다.
Future<void> live(WidgetTester tester, FakeController c, Session s) async {
  c.debugApplyLive(SessionUpserted(s));
  await tester.pump();
}

void main() {
  test('활동만 바뀐 upsert는 content를 울리지 않고 activity만 울린다. 상태가 바뀌면 content가 울린다', () {
    final c = FakeController();
    addTearDown(c.dispose);
    c.board.replace(const [], [session('aaaa1111', activity: 'Bash: a')]);
    var all = 0, content = 0, activity = 0, shell = 0;
    c.addListener(() => all++);
    c.content.addListener(() => content++);
    c.activity.addListener(() => activity++);
    c.shell.addListener(() => shell++);

    c.debugApplyLive(SessionUpserted(session('aaaa1111', activity: 'Bash: b')));
    expect((all, content, activity, shell), (1, 0, 1, 0));

    c.debugApplyLive(SessionUpserted(session('aaaa1111', activity: 'Bash: b', status: Status.idle)));
    expect((all, content, shell), (2, 1, 1));

    // hook 상태는 가운데 영역(연결 카드)만 본다: content는 울리고 shell은 울리지 않는다.
    c.debugSetHooks(null);
    c.debugSetHooks(null);
    expect((content, shell), (1, 1), reason: '같은 값이면 울리지 않는다');
  });

  testWidgets('보드: 활동만 바뀌면 보드·카드는 그대로이고 활동 줄만 새 글자', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [session('aaaa1111', activity: 'Bash: first'), session('bbbb2222', activity: 'Read: other')],
    );
    final main = tester.widget(find.byType(MainArea));
    final grid = tester.widget(find.byType(BoardGrid));
    final card = tester.widget(find.byKey(const ValueKey('card-aaaa1111')));
    expect(find.text('first'), findsOneWidget);

    await live(tester, c, session('aaaa1111', activity: 'Bash: second'));
    expect(find.text('second'), findsOneWidget);
    expect(find.text('first'), findsNothing);
    expect(identical(tester.widget(find.byType(MainArea)), main), isTrue, reason: '가운데 영역을 다시 빌드하지 않는다');
    expect(identical(tester.widget(find.byType(BoardGrid)), grid), isTrue, reason: '보드 전체를 다시 빌드하지 않는다');
    expect(identical(tester.widget(find.byKey(const ValueKey('card-aaaa1111'))), card), isTrue);
    expect(tester.widgetList(find.byType(SessionCard)), hasLength(2));

    // 상태가 바뀌면 보드를 다시 빌드한다(묶음이 바뀐다).
    await live(tester, c, session('aaaa1111', activity: 'Bash: second', status: Status.needsInput));
    expect(identical(tester.widget(find.byType(BoardGrid)), grid), isFalse);
  });

  testWidgets('크게 보기: 활동만 바뀌면 터미널·크게 보기·오른쪽 패널을 다시 빌드하지 않는다', (tester) async {
    final c = await pumpApp(tester, sessions: [owned('tttt1111', activity: 'Bash: a'), owned('uuuu2222')]);
    c.openSession(c.board.byKey('tttt1111')!);
    await tester.pump();
    await tester.pump();
    expect(find.byType(TerminalPane), findsOneWidget);
    expect(find.byType(RightPanel), findsOneWidget);
    final terminal = tester.widget(find.byType(TerminalPane));
    final screen = tester.widget(find.byType(FocusScreen));
    Widget panelChild() => tester.widget(find.descendant(of: find.byType(RightPanel), matching: find.byType(Container)).first);
    final panel = panelChild();

    for (var i = 0; i < 5; i++) {
      await live(tester, c, owned('tttt1111', activity: 'Bash: step $i'));
      await live(tester, c, owned('uuuu2222', activity: 'Read: step $i'));
    }
    expect(identical(tester.widget(find.byType(TerminalPane)), terminal), isTrue, reason: '터미널은 그대로');
    expect(identical(tester.widget(find.byType(FocusScreen)), screen), isTrue);
    expect(identical(panelChild(), panel), isTrue, reason: '오른쪽 패널은 setState하지 않는다');

    // 같은 프로젝트 세션의 상태가 바뀌면 오른쪽 패널의 세션 줄은 다시 그린다.
    await live(tester, c, owned('uuuu2222', activity: 'Read: step 4', status: Status.needsInput));
    expect(identical(panelChild(), panel), isFalse);
  });

  testWidgets('observed 크게 보기의 현재 활동 줄은 활동만 바뀌어도 새 글자', (tester) async {
    final c = await pumpApp(tester, sessions: [session('oooo1111', activity: 'Bash: before')]);
    c.openSession(c.board.byKey('oooo1111')!);
    await tester.pump();
    final view = tester.widget(find.byType(FocusView));
    expect(find.text('Bash: before'), findsOneWidget);

    await live(tester, c, session('oooo1111', activity: 'Bash: after'));
    expect(find.text('Bash: after'), findsOneWidget);
    expect(identical(tester.widget(find.byType(FocusView)), view), isTrue);
  });

  testWidgets('오른쪽 패널 [파일]/[worktree] 탭: 탭 전환은 바로 보이고, 활동만 바뀌면 어느 탭도 다시 빌드하지 않는다', (tester) async {
    final c = await pumpApp(tester, sessions: [owned('tttt1111', activity: 'Bash: a'), owned('uuuu2222')]);
    c.openSession(c.board.byKey('tttt1111')!);
    await tester.pump();
    await tester.pump();
    expect(c.rightPanelTab, RightPanelTab.files);
    final files = tester.widget(find.byType(FilesTab));
    for (var i = 0; i < 3; i++) {
      await live(tester, c, owned('tttt1111', activity: 'Bash: files $i'));
    }
    expect(identical(tester.widget(find.byType(FilesTab)), files), isTrue, reason: '[파일] 탭은 그대로');

    c.setRightPanelTab(RightPanelTab.worktrees);
    await tester.pump();
    await tester.pump();
    expect(c.gitCalls, contains('p1'), reason: '[worktree] 탭으로 오면 바로 읽는다');
    Widget panelChild() => tester.widget(find.descendant(of: find.byType(RightPanel), matching: find.byType(Container)).first);
    final panel = panelChild();
    final calls = c.gitCalls.length;
    for (var i = 0; i < 3; i++) {
      await live(tester, c, owned('uuuu2222', activity: 'Read: wt $i'));
    }
    expect(identical(panelChild(), panel), isTrue);
    expect(c.gitCalls, hasLength(calls), reason: '활동만 바뀌면 git 요약을 다시 읽지 않는다');

    c.setRightPanelTab(RightPanelTab.files);
    await tester.pump();
    await tester.pump();
    expect(c.rightPanelTab, RightPanelTab.files);
    expect(identical(panelChild(), panel), isFalse, reason: '탭 전환은 다시 그린다');
  });
}
