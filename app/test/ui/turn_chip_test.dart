// 이번 차례 기록 칩 (DESIGN.md 4.10): 서버 요약 읽기, 사이드바 줄 아래 칩, 정보 줄 칩 → 기록 창.

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/ui/focus_footer.dart';
import 'package:pitwall_app/ui/sidebar_tree.dart';

Session s({TurnSummary? turn, Status status = Status.idle}) => Session(
  id: 'id-1',
  projectId: 'p1',
  workspace: r'C:\w',
  branch: null,
  origin: const OwnedOrigin('tag-1'),
  status: status,
  currentActivity: null,
  lastPrompt: null,
  pending: null,
  stale: false,
  startedAt: null,
  updatedAt: null,
  turn: turn,
);

Widget wrap(Widget child) => MaterialApp(
  home: Scaffold(
    body: Align(
      alignment: Alignment.bottomLeft,
      child: SizedBox(width: 1000, child: child),
    ),
  ),
);

void main() {
  setUp(() => setLanguage(AppLanguage.ko));

  test('요약과 기록을 읽고, 모르는 값은 버린다', () {
    final session = Session.fromJson({
      'id': 'a',
      'origin': {'kind': 'observed'},
      'status': 'idle',
      'turn': {'test': 'fail', 'files': 6},
    })!;
    expect(session.turn, const TurnSummary(test: TurnTest.fail, files: 6));
    expect(TurnSummary.parse({'test': 'weird', 'files': 1}), isNull);
    expect(TurnSummary.parse({'test': 'pass', 'files': -1}), isNull);

    final log = TurnLog.parse({
      'tests': [
        {'command': 'cargo test', 'result': 'fail'},
        {'nope': 1},
      ],
      'files': ['src/a.rs', 3],
      'commands': [
        {'command': 'git status', 'result': 'pass'},
      ],
      'denied': ['Bash: git push'],
      'truncated': true,
    });
    expect(log.tests.single.result, TurnTest.fail);
    expect(log.files, ['src/a.rs']);
    expect(log.commands.single.command, 'git status');
    expect(log.denied, ['Bash: git push']);
    expect(log.truncated, isTrue);
    expect(TurnLog.parse(null).isEmpty, isTrue);
  });

  testWidgets('사이드바 줄은 요약이 있을 때만 이름 아래 칩 줄을 둔다', (tester) async {
    Widget row(Session session) =>
        wrap(SidebarSessionRow(session: session, selected: false, onTap: () {}, tint: const Color(0xFF8BE9FD)));
    await tester.pumpWidget(row(s()));
    final oneLine = tester.getSize(find.byType(SidebarSessionRow)).height;
    expect(find.byKey(const ValueKey('sidebar-turn-tag-1')), findsNothing);

    await tester.pumpWidget(row(s(turn: const TurnSummary(test: TurnTest.fail, files: 6))));
    expect(find.byKey(const ValueKey('sidebar-turn-tag-1')), findsOneWidget);
    expect(find.text('실패'), findsOneWidget);
    expect(find.text('6'), findsOneWidget);
    expect(tester.getSize(find.byType(SidebarSessionRow)).height, greaterThan(oneLine));

    await tester.pumpWidget(row(s(turn: const TurnSummary(test: TurnTest.none, files: 1))));
    expect(find.text('안 돌림'), findsOneWidget);
  });

  testWidgets('정보 줄 칩을 누르면 기록을 한 번 묻고 위로 창을 띄운다, Esc로 닫는다', (tester) async {
    var asked = 0;
    Future<TurnLog> load(String id) async {
      asked++;
      expect(id, 'id-1');
      return const TurnLog(
        tests: [TurnRun('cargo test -p pitwall-core worktree', TurnTest.fail)],
        files: ['crates/pitwall-core/src/git.rs'],
        commands: [TurnRun('cargo fmt', TurnTest.pass)],
        denied: ['Bash: git push origin feat/x'],
      );
    }

    await tester.pumpWidget(
      wrap(
        FocusFooter(
          session: s(turn: const TurnSummary(test: TurnTest.fail, files: 1)),
          loadTurn: load,
        ),
      ),
    );
    expect(find.byKey(const ValueKey('turn-panel')), findsNothing);
    expect(asked, 0, reason: '누르기 전에는 묻지 않는다');

    await tester.tap(find.byKey(const ValueKey('turn-chip')));
    await tester.pumpAndSettle();
    expect(asked, 1);
    expect(find.byKey(const ValueKey('turn-panel')), findsOneWidget);
    expect(find.text('cargo test -p pitwall-core worktree'), findsOneWidget);
    expect(find.text('crates/pitwall-core/src/git.rs'), findsOneWidget);
    expect(find.text('Bash: git push origin feat/x'), findsOneWidget);
    expect(find.text('cargo fmt'), findsOneWidget);
    // 창은 칩 위로 뜬다(터미널 크기를 바꾸지 않는다).
    expect(
      tester.getRect(find.byKey(const ValueKey('turn-panel'))).bottom,
      lessThanOrEqualTo(tester.getRect(find.byKey(const ValueKey('turn-chip'))).top),
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('turn-panel')), findsNothing);
  });

  testWidgets('요약이 없으면 정보 줄에 칩이 없다', (tester) async {
    await tester.pumpWidget(wrap(FocusFooter(session: s(), loadTurn: (_) async => const TurnLog())));
    expect(find.byKey(const ValueKey('turn-chip')), findsNothing);
  });
}
