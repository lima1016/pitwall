// Orca식 내비게이션: 사이드바 트리, 프로젝트 = 터미널, 프로젝트 빈 화면, 프로젝트별로 묶은 보드
// (DESIGN.md 8.1 "사이드바 트리와 프로젝트 = 터미널", 13장).

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/launch_types.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/main.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/board_state.dart';
import 'package:pitwall_app/state/sidebar_tree.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/dialog_kit.dart' show PwPressable;
import 'package:pitwall_app/ui/focus_screen.dart' show SplitPaneView;
import 'package:pitwall_app/ui/sidebar.dart' show Sidebar;

class FakeController extends BoardController {
  FakeController() : super(loadRuntime: () => const RuntimeMissing());

  final quick = <String>[];
  final creates = <CreateSessionRequest>[];
  Object? createError;

  @override
  Future<void> quickStart(ProjectSummary p) async => quick.add(p.id);

  @override
  Future<Session> createSession(CreateSessionRequest req, {int? intoPane}) async {
    if (createError != null) throw createError!;
    creates.add(req);
    final s = session('new11111', project: req.projectId, status: Status.starting);
    board.apply(SessionUpserted(s));
    intoPane == null ? openSession(s) : openInPane(intoPane, s);
    return s;
  }

  @override
  Future<List<WorktreeEntry>> worktrees(ProjectSummary p) async => const [];
}

Session session(String id, {String? project = 'p1', Status status = Status.working, String? branch}) => Session(
  id: id,
  projectId: project,
  workspace: r'C:\git\app',
  branch: branch,
  origin: const ObservedOrigin(),
  status: status,
  currentActivity: null,
  lastPrompt: null,
  pending: null,
  stale: false,
  startedAt: null,
  updatedAt: null,
);

const projects = [
  ProjectSummary(id: 'p1', name: 'app', path: r'C:\git\app', sessionCount: 0, waitingCount: 0),
  ProjectSummary(id: 'p2', name: 'web', path: r'C:\git\web', sessionCount: 0, waitingCount: 0),
  ProjectSummary(id: 'p3', name: 'docs', path: r'C:\git\docs', sessionCount: 0, waitingCount: 0),
];

Future<FakeController> pumpApp(
  WidgetTester tester, {
  List<Session> sessions = const [],
  ThemeChoice theme = ThemeChoice.dark,
  Size size = const Size(1400, 900),
  SidebarTree? tree,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final c = FakeController();
  addTearDown(c.dispose);
  c.board.replace(projects, sessions);
  c.debugSet(status: ConnectionStatus.open);
  final themes = ThemeController(SettingsStore(null));
  await themes.setChoice(theme);
  await tester.pumpWidget(PitwallApp(controller: c, theme: themes, tree: tree));
  return c;
}

Finder projectRow(String id) => find.byKey(ValueKey('project-$id'));
Finder sessionRow(String key) => find.byKey(ValueKey('tree-session-$key'));

bool rowSelected(WidgetTester tester, String key) =>
    tester.widget<PwPressable>(find.descendant(of: sessionRow(key), matching: find.byType(PwPressable)).first).selected;

Future<void> tapProject(WidgetTester tester, String id) async {
  await tester.tap(find.descendant(of: projectRow(id), matching: find.text(projects.firstWhere((p) => p.id == id).name)));
  await tester.pumpAndSettle();
}

void main() {
  group('트리', () {
    testWidgets('기본은 접힘. 프로젝트 줄을 누르면 펼쳐져 세션이 한 줄씩(브랜치 또는 이름, 짧은 상태)', (tester) async {
      await pumpApp(tester, sessions: [
        session('aaaa1111', branch: 'feat/login'),
        session('bbbb2222', status: Status.needsPermission),
        session('cccc3333', status: Status.ended),
        session('wwww1111', project: 'p2'),
      ]);
      expect(sessionRow('aaaa1111'), findsNothing);
      await tapProject(tester, 'p1');
      expect(sessionRow('aaaa1111'), findsOneWidget);
      expect(sessionRow('wwww1111'), findsNothing, reason: '다른 프로젝트는 접힌 그대로');
      expect(find.descendant(of: sessionRow('aaaa1111'), matching: find.text('feat/login')), findsOneWidget);
      expect(find.descendant(of: sessionRow('aaaa1111'), matching: find.text(ko.navStatus(Status.working))), findsOneWidget);
      expect(find.descendant(of: sessionRow('bbbb2222'), matching: find.text('app · bbbb2222')), findsOneWidget);
      expect(find.descendant(of: sessionRow('bbbb2222'), matching: find.text(ko.navStatus(Status.needsPermission))), findsOneWidget);
      expect(find.descendant(of: sessionRow('cccc3333'), matching: find.text(ko.navStatus(Status.ended))), findsOneWidget);
      // 보드 순서 그대로
      expect(tester.getTopLeft(sessionRow('aaaa1111')).dy, lessThan(tester.getTopLeft(sessionRow('bbbb2222')).dy));
      expect(tester.getTopLeft(sessionRow('bbbb2222')).dy, lessThan(tester.getTopLeft(sessionRow('cccc3333')).dy));
    });

    testWidgets('대기 세션 줄은 상태 글자를 hot 색 굵게', (tester) async {
      await pumpApp(tester, sessions: [session('bbbb2222', status: Status.needsInput), session('aaaa1111')]);
      await tapProject(tester, 'p1');
      final hot = tester.widget<Text>(
        find.descendant(of: sessionRow('bbbb2222'), matching: find.text(ko.navStatus(Status.needsInput))),
      );
      final calm = tester.widget<Text>(
        find.descendant(of: sessionRow('aaaa1111'), matching: find.text(ko.navStatus(Status.working))),
      );
      expect(hot.style!.color, Palette.dark.hot);
      expect(hot.style!.color, isNot(calm.style!.color));
      expect(hot.style!.fontVariations, isNot(calm.style!.fontVariations));
    });

    testWidgets('꺾쇠는 이동 없이 펼침/접힘만', (tester) async {
      final c = await pumpApp(tester, sessions: [session('aaaa1111')]);
      await tester.tap(find.byKey(const ValueKey('tree-chevron-p1')));
      await tester.pumpAndSettle();
      expect(sessionRow('aaaa1111'), findsOneWidget);
      expect(c.focused, isNull, reason: '꺾쇠는 터미널을 열지 않는다');
      await tester.tap(find.byKey(const ValueKey('tree-chevron-p1')));
      await tester.pumpAndSettle();
      expect(sessionRow('aaaa1111'), findsNothing);
    });

    testWidgets('펼침 상태는 넘겨준 SidebarTree에 남는다', (tester) async {
      final tree = SidebarTree(SettingsStore(null))..expand('p2');
      addTearDown(tree.dispose);
      await pumpApp(tester, sessions: [session('wwww1111', project: 'p2')], tree: tree);
      expect(sessionRow('wwww1111'), findsOneWidget);
      await tapProject(tester, 'p1');
      expect(tree.isExpanded('p1'), isTrue);
    });

    // M6.0: "세션 없음 · ▶ 시작" 줄은 없앴다. 시작은 프로젝트 줄의 [▶] (DESIGN.md 8.1 "M6.0 UI 개편").
    testWidgets('세션이 없는 프로젝트는 펼쳐도 아래 줄이 없다', (tester) async {
      final c = await pumpApp(tester);
      await tester.tap(find.byKey(const ValueKey('tree-chevron-p3')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tree-empty-p3')), findsNothing);
      expect(find.text(ko.navNoSessions), findsNothing);
      expect(c.quick, isEmpty);
    });
  });

  group('프로젝트 = 터미널', () {
    testWidgets('프로젝트를 누르면 카드 대신 대기 세션의 크게 보기, 그 세션 줄이 강조된다', (tester) async {
      final c = await pumpApp(tester, sessions: [
        session('aaaa1111'),
        session('bbbb2222', status: Status.needsPermission),
        session('wwww1111', project: 'p2'),
      ]);
      await tapProject(tester, 'p1');
      expect(c.focused?.key, 'bbbb2222');
      expect(find.text(ko.detailBack), findsOneWidget, reason: '크게 보기 머리줄');
      expect(find.byKey(const ValueKey('card-aaaa1111')), findsNothing, reason: '카드 보드가 아니다');
      expect(rowSelected(tester, 'bbbb2222'), isTrue);
      expect(rowSelected(tester, 'aaaa1111'), isFalse);
    });

    testWidgets('세션 줄을 누르면 그 세션 터미널', (tester) async {
      final c = await pumpApp(tester, sessions: [session('aaaa1111'), session('bbbb2222')]);
      await tapProject(tester, 'p1');
      expect(c.focused?.key, 'bbbb2222', reason: '대기가 없으면 최근(시각 없으면 뒤쪽)');
      await tester.tap(sessionRow('aaaa1111'));
      await tester.pumpAndSettle();
      expect(c.focused?.key, 'aaaa1111');
      expect(rowSelected(tester, 'aaaa1111'), isTrue);
      expect(rowSelected(tester, 'bbbb2222'), isFalse);
    });

    testWidgets('분할 중 세션 줄은 활성 칸에 연다', (tester) async {
      final c = await pumpApp(tester, sessions: [session('aaaa1111'), session('bbbb2222'), session('cccc3333')]);
      await tester.tap(find.byKey(const ValueKey('tree-chevron-p1')));
      await tester.pumpAndSettle();
      await tester.tap(sessionRow('aaaa1111'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(ko.splitRight));
      await tester.pumpAndSettle();
      await tester.tap(sessionRow('cccc3333'));
      await tester.pumpAndSettle();
      final panes = tester.widgetList<SplitPaneView>(find.byType(SplitPaneView)).map((p) => p.sessionKey);
      expect(panes, ['aaaa1111', 'cccc3333'], reason: '새(활성) 칸에 들어간다');
      expect(c.focused?.key, 'cccc3333');
    });

    testWidgets('살아 있는 세션이 없으면 빈 화면, [바로 시작]은 메인 폴더 요청 1건 후 터미널이 열린다', (tester) async {
      final c = await pumpApp(tester, sessions: [session('dddd1111', project: 'p3', status: Status.ended)]);
      await tapProject(tester, 'p3');
      expect(c.focused, isNull);
      expect(find.byKey(const ValueKey('project-home')), findsOneWidget);
      expect(find.text(ko.projectHomeFinished(1)), findsOneWidget);
      expect(c.creates, isEmpty, reason: '누르기 전에는 아무 요청도 없다');
      await tester.tap(find.byKey(const ValueKey('home-quick-start')));
      await tester.pumpAndSettle();
      expect(c.creates, [const CreateSessionRequest(projectId: 'p3', location: LaunchLocation.mainFolder)]);
      expect(c.focused?.key, 'new11111');
      expect(find.byKey(const ValueKey('project-home')), findsNothing);
    });

    testWidgets('빈 화면 [바로 시작] 실패는 그 아래 오류, [새 worktree로…]는 그 프로젝트의 새 세션 창', (tester) async {
      final c = await pumpApp(tester);
      c.createError = const NotConnectedException();
      await tapProject(tester, 'p2');
      expect(find.text(ko.projectHomeEmpty), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('home-quick-start')));
      await tester.pumpAndSettle();
      expect(find.text(ko.newFailed(ko.notConnected)), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('home-new-worktree')));
      await tester.pumpAndSettle();
      expect(find.text(ko.newTitle), findsOneWidget);
      expect(find.byKey(const ValueKey('new-project-p2')), findsOneWidget);
    });

    testWidgets('빈 화면의 프로젝트 줄이 강조되고, "전체 세션"을 누르면 묶음 보드로', (tester) async {
      final c = await pumpApp(tester, sessions: [session('aaaa1111')]);
      await tapProject(tester, 'p2');
      expect(c.projectHome, 'p2');
      await tester.tap(find.text(ko.projectsAll));
      await tester.pumpAndSettle();
      expect(c.projectHome, isNull);
      expect(find.byKey(const ValueKey('card-aaaa1111')), findsOneWidget);
    });
  });

  group('전체 세션 보드는 프로젝트별로', () {
    testWidgets('등록 순서대로 머리글 + 카드, 미분류는 맨 뒤. 세션 없는 프로젝트는 머리글 없음', (tester) async {
      await pumpApp(tester, sessions: [
        session('uuuu1111', project: null),
        session('wwww1111', project: 'p2', status: Status.needsInput),
        session('aaaa1111'),
      ]);
      final app = find.byKey(const ValueKey('board-group-p1'));
      final web = find.byKey(const ValueKey('board-group-p2'));
      final none = find.byKey(const ValueKey('board-group-unclassified'));
      expect(app, findsOneWidget);
      expect(web, findsOneWidget);
      expect(none, findsOneWidget);
      expect(find.byKey(const ValueKey('board-group-p3')), findsNothing);
      double y(Finder f) => tester.getTopLeft(f).dy;
      expect(y(app), lessThan(y(find.byKey(const ValueKey('card-aaaa1111')))));
      expect(y(find.byKey(const ValueKey('card-aaaa1111'))), lessThan(y(web)));
      expect(y(web), lessThan(y(find.byKey(const ValueKey('card-wwww1111')))));
      expect(y(find.byKey(const ValueKey('card-wwww1111'))), lessThan(y(none)));
      expect(y(none), lessThan(y(find.byKey(const ValueKey('card-uuuu1111')))));
    });

    testWidgets('머리글 이름을 누르면 그 프로젝트 터미널', (tester) async {
      final c = await pumpApp(tester, sessions: [session('aaaa1111'), session('wwww1111', project: 'p2')]);
      await tester.tap(find.byKey(const ValueKey('board-group-open-p2')));
      await tester.pumpAndSettle();
      expect(c.focused?.key, 'wwww1111');
    });

    testWidgets('미분류 범위는 묶지 않는다', (tester) async {
      final c = await pumpApp(tester, sessions: [session('uuuu1111', project: null), session('aaaa1111')]);
      c.setFilter(const UnclassifiedFilter());
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('board-group-unclassified')), findsNothing);
      expect(find.byKey(const ValueKey('card-uuuu1111')), findsOneWidget);
      expect(find.byKey(const ValueKey('card-aaaa1111')), findsNothing);
    });
  });

  for (final theme in [ThemeChoice.dark, ThemeChoice.light]) {
    testWidgets('${theme.name}: 긴 이름·많은 세션도 좁은 창에서 넘치지 않는다', (tester) async {
      await pumpApp(
        tester,
        theme: theme,
        size: const Size(900, 600),
        sessions: [
          for (final st in Status.values) session('s${st.index}aaaaaaa', status: st, branch: 'feature/a-very-long-branch-name-${st.name}'),
          session('wwww1111', project: 'p2'),
        ],
      );
      await tapProject(tester, 'p1');
      // M6.0: 인박스가 위에 있어 좁은 창에서는 아래 줄까지 스크롤한다.
      await tester.dragUntilVisible(
        find.byKey(const ValueKey('tree-chevron-p3')),
        find.descendant(of: find.byType(Sidebar), matching: find.byType(Scrollable)).first,
        const Offset(0, -80),
      );
      await tester.tap(find.byKey(const ValueKey('tree-chevron-p3')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.dragUntilVisible(
        find.text(ko.projectsAll),
        find.descendant(of: find.byType(Sidebar), matching: find.byType(Scrollable)).first,
        const Offset(0, 80),
      );
      await tester.tap(find.text(ko.projectsAll));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.dragUntilVisible(
        projectRow('p3'),
        find.descendant(of: find.byType(Sidebar), matching: find.byType(Scrollable)).first,
        const Offset(0, -80),
      );
      await tapProject(tester, 'p3');
      expect(tester.takeException(), isNull);
    });
  }
}
