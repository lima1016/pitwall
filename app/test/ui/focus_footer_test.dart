// 크게 보기 아래 세션 정보 줄.
// 오른쪽 검사 패널은 없다. 컨텍스트·지금 하는 일·작업 위치·브랜치를 아래 한 줄에(시작 시각은 2026-12-02에 뺌),
// 권한 요청은 터미널 위 상자 한 벌.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/pr_types.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/ui/focus_footer.dart';
import 'package:pitwall_app/ui/new_session_dialog.dart';

import '../widget_test.dart' show answerable, pumpApp;
import 'focus_split_test.dart' show moveToSplit;
import 'language_test.dart' show expectClean;

final _started = DateTime.now().subtract(const Duration(minutes: 14, seconds: 10));

Session s(
  String id, {
  Status status = Status.working,
  PendingRequest? pending,
  String? tag,
  String workspace = r'C:\git\pitwall-wt-en',
  String? branch = 'feat/app-english',
  DateTime? started,
  bool noStart = false,
  String? activity,
  int? context,
}) => Session(
  id: id,
  projectId: 'p1',
  workspace: workspace,
  branch: branch,
  origin: tag == null ? const ObservedOrigin() : OwnedOrigin(tag),
  status: status,
  currentActivity: activity,
  lastPrompt: null,
  pending: pending,
  stale: false,
  startedAt: noStart ? null : (started ?? _started),
  updatedAt: null,
  contextPercent: context,
);

Finder get footer => find.byKey(const ValueKey('focus-footer'));
String? item(WidgetTester tester, String id) => tester.widget<Text>(find.byKey(ValueKey('footer-$id'))).data;

void main() {
  testWidgets('세로 창에서 화면 다시 맞추기는 입력 없이 현재 세션의 화면만 다시 받는다', (tester) async {
    final c = await pumpApp(tester, size: const Size(660, 1040), sessions: [s('t1', tag: 't1')]);
    final sent = <Map<String, Object?>>[];
    c.pty.connected((msg) { sent.add(msg); return true; });
    c.openSession(c.board.sessions.single);
    await tester.pumpAndSettle();
    sent.clear();
    await tester.tap(find.byKey(const ValueKey('refresh-terminal-screen')));
    await tester.pump();
    expect(sent.map((msg) => msg['type']), ['pty.resize', 'pty.attach']);
    expect(c.focusKey, 't1');
    expectClean(tester);
  });

  // Flexible 옆 Spacer는 남는 자리를 flex 비율로만 나눠 가져, 오른쪽 끝 것이 줄 가운데쯤에 놓였다.
  testWidgets('PR 칩은 작업 위치·브랜치가 짧아도 줄 오른쪽 끝에 붙는다', (tester) async {
    Future<PrChip?> load(String id, {bool refresh = false}) async => const PrChip(
      number: 7,
      title: 't',
      url: 'https://github.com/o/r/pull/7',
      state: PrState.open,
      ci: null,
      failed: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 1200,
              child: FocusFooter(
                session: s('tag-9', tag: 'tag-9', workspace: r'C:\w', branch: 'b'),
                loadPr: load,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final row = tester.getRect(find.byType(FocusFooter));
    final chip = tester.getRect(find.byKey(const ValueKey('pr-chip')));
    expect(
      row.right - chip.right,
      lessThanOrEqualTo(16),
      reason: '줄 안쪽 여백(16)만. 칩 오른쪽 ${chip.right}, 줄 오른쪽 ${row.right}',
    );
  });

  testWidgets('새 세션 창 프로젝트 고르기의 ▾는 오른쪽 끝에 붙는다', (tester) async {
    final c = await pumpApp(tester, sessions: [s('tag-8', tag: 'tag-8')]);
    showNewSessionDialog(tester.element(find.byType(Scaffold).first), c, projectId: 'p1');
    await tester.pumpAndSettle();
    final line = tester.getRect(find.byKey(const ValueKey('new-project-p1')));
    final icon = tester.getRect(
      find.descendant(of: find.byKey(const ValueKey('new-project-p1')), matching: find.byIcon(Icons.unfold_more)),
    );
    expect(line.right - icon.right, lessThan(1), reason: '▾ 오른쪽 ${icon.right}, 줄 오른쪽 ${line.right}');
  });

  testWidgets('아래 정보 줄: 컨텍스트 게이지·작업 위치·브랜치. 시작 시각·하는 일은 없다', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [s('tag-1', tag: 'tag-1', activity: 'Bash: cargo test', context: 42)],
    );
    c.openSession(c.board.sessions.single);
    await tester.pump();
    expect(footer, findsOneWidget);
    expect(find.byKey(const ValueKey('focus-inspector')), findsNothing);
    expect(find.descendant(of: footer, matching: find.text('시작')), findsNothing);
    expect(find.descendant(of: footer, matching: find.text(ko.detailContext)), findsOneWidget);
    expect(find.descendant(of: footer, matching: find.byKey(const ValueKey('context-tag-1'))), findsOneWidget);
    expect(find.descendant(of: footer, matching: find.text('42%')), findsOneWidget);
    expect(find.byKey(const ValueKey('footer-activity')), findsNothing);
    expect(item(tester, 'workspace'), r'C:\git\pitwall-wt-en');
    expect(item(tester, 'branch'), 'feat/app-english');
    // 줄은 창 아래쪽, 터미널보다 아래.
    final term = find.byKey(const ValueKey('terminal-tag-1'));
    expect(tester.getTopLeft(footer).dy, greaterThanOrEqualTo(tester.getBottomLeft(term).dy));
  });

  testWidgets('사용률을 모르면 그 칸을 빼고, 브랜치가 없으면 "브랜치 없음"', (tester) async {
    final c = await pumpApp(tester, sessions: [s('tag-2', tag: 'tag-2', branch: null)]);
    c.openSession(c.board.sessions.single);
    await tester.pump();
    expect(find.descendant(of: footer, matching: find.text(ko.detailContext)), findsNothing);
    expect(item(tester, 'branch'), ko.cardNoBranch);
  });

  testWidgets('사용률만 바뀐 갱신에도 아래 줄이 바뀐다(가벼운 다시 그리기)', (tester) async {
    final c = await pumpApp(tester, sessions: [s('tag-6', tag: 'tag-6', activity: 'Read: a.rs', context: 10)]);
    c.openSession(c.board.sessions.single);
    await tester.pump();
    c.debugApplyLive(SessionUpserted(s('tag-6', tag: 'tag-6', activity: 'Edit: b.rs', context: 75)));
    await tester.pump();
    expect(find.descendant(of: footer, matching: find.text('75%')), findsOneWidget);
  });

  testWidgets('넓은 창에서도 권한 요청은 터미널 위 상자 한 벌. 누르기 전 0건, 누르면 1건', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [s('tag-3', tag: 'tag-3', status: Status.needsPermission, pending: answerable)],
    );
    c.openSession(c.board.sessions.single);
    await tester.pump();
    expect(find.byKey(const ValueKey('inspector-permission')), findsNothing);
    expect(find.text(ko.permAllow), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(c.answers, isEmpty);
    await tester.tap(find.text(ko.permAllow));
    await tester.pump();
    expect(c.answers, [('tag-3', Decision.allow, null)]);
  });

  testWidgets('분할 중: 줄은 하나, 활성 칸 세션 정보', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [
        s('tag-4', tag: 'tag-4', workspace: r'C:\a', branch: 'one'),
        s('tag-5', tag: 'tag-5', workspace: r'C:\b', branch: 'two'),
      ],
    );
    c.openSession(c.board.byKey('tag-4')!);
    await tester.pump();
    await moveToSplit(tester, 'tag-5', ko.splitRight);
    expect(footer, findsOneWidget);
    expect(item(tester, 'branch'), 'two', reason: '옮긴 탭의 새 칸이 활성');
    expect(item(tester, 'workspace'), r'C:\b');
    c.openSession(c.board.byKey('tag-4')!);
    await tester.pump();
    expect(item(tester, 'branch'), 'one');
  });

  group('넘치지 않는다', () {
    for (final lang in AppLanguage.values) {
      for (final light in [false, true]) {
        for (final size in const [Size(1400, 900), Size(1000, 700)]) {
          testWidgets('${lang.name} ${light ? 'light' : 'dark'} ${size.width.toInt()}', (tester) async {
            setLanguage(lang);
            final t = ThemeController(SettingsStore(null));
            await t.setChoice(light ? ThemeChoice.light : ThemeChoice.dark);
            final long = 'x' * 200;
            final c = await pumpApp(
              tester,
              theme: t,
              size: size,
              sessions: [
                s(
                  'tag-6',
                  tag: 'tag-6',
                  workspace: 'C:\$long',
                  branch: long,
                  status: Status.needsPermission,
                  pending: PermissionPending(requestId: 'r', toolName: 'Bash', summary: 'Bash: $long'),
                ),
              ],
            );
            c.openSession(c.board.sessions.single);
            await tester.pump();
            expect(footer, findsOneWidget);
            expectClean(tester);
          });
        }
      }
    }
  });
}
