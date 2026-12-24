// 이번 차례 기록 칩 (DESIGN.md 4.10): 서버 요약 읽기, 사이드바 줄 이름 아래 칩.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/strings.dart';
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

  test('요약을 읽고, 모르는 값은 버린다', () {
    final session = Session.fromJson({
      'id': 'a',
      'origin': {'kind': 'owned', 'tag': 'a'},
      'status': 'idle',
      'turn': {'test': 'fail', 'files': 6},
    })!;
    expect(session.turn, const TurnSummary(test: TurnTest.fail, files: 6));
    expect(TurnSummary.parse({'files': 2}), const TurnSummary(test: null, files: 2));
    expect(TurnSummary.parse({'test': 'weird', 'files': 1}), isNull);
    expect(TurnSummary.parse({'test': 'pass', 'files': -1}), isNull);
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
    Color? iconColor(IconData i) => tester.widget<Icon>(find.byIcon(i)).color;
    expect(iconColor(Icons.science_outlined), iconColor(Icons.description_outlined), reason: '흐린 색');

    // 문서만 고쳤으면 파일 수만.
    await tester.pumpWidget(row(s(turn: const TurnSummary(test: null, files: 3))));
    expect(find.byIcon(Icons.science_outlined), findsNothing);
    expect(find.text('3'), findsOneWidget);
  });
}
