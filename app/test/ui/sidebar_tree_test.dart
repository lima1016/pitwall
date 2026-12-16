// Orca식 내비게이션: 사이드바 트리, 프로젝트 = 터미널, 프로젝트 빈 화면, 프로젝트별로 묶은 보드
// (DESIGN.md 13장).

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
import 'package:pitwall_app/ui/board_view.dart' show MainArea;
import 'package:pitwall_app/ui/dialog_kit.dart' show PwPressable;
import 'package:pitwall_app/ui/focus_screen.dart' show SplitPaneView;
import 'package:pitwall_app/ui/sidebar.dart' show Sidebar;

import 'focus_split_test.dart' show moveToSplit;

class FakeController extends BoardController {
  FakeController() : super(loadRuntime: () => const RuntimeMissing());

  final quick = <String>[];
  final creates = <CreateSessionRequest>[];
  Object? createError;

  @override
  Future<void> quickStart(ProjectSummary p, {Agent agent = Agent.claude}) async => quick.add(p.id);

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

Session session(
  String id, {
  String? project = 'p1',
  Status status = Status.working,
  String? branch,
  int? context,
  String workspace = r'C:\git\app',
  String? name,
  String? reply,
}) => Session(
  id: id,
  projectId: project,
  workspace: workspace,
  branch: branch,
  origin: const ObservedOrigin(),
  status: status,
  currentActivity: null,
  lastPrompt: null,
  lastReply: reply,
  pending: null,
  stale: false,
  startedAt: null,
  updatedAt: null,
  contextPercent: context,
  customName: name,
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
      // 2026-12-02: 대기가 아니면 상태 글자 없이 점만.
      expect(find.descendant(of: sessionRow('aaaa1111'), matching: find.text(ko.navStatus(Status.working))), findsNothing);
      expect(find.descendant(of: sessionRow('bbbb2222'), matching: find.text('app')), findsOneWidget);
      expect(find.descendant(of: sessionRow('bbbb2222'), matching: find.text(ko.navStatus(Status.needsPermission))), findsOneWidget);
      // 2026-12-01: 끝난 세션은 "끝난 N개" 줄로 접혀 있다. 누르면 펴진다.
      expect(sessionRow('cccc3333'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('tree-ended-p1')));
      await tester.pumpAndSettle();
      expect(sessionRow('cccc3333'), findsOneWidget);
      expect(find.descendant(of: sessionRow('cccc3333'), matching: find.text(ko.navStatus(Status.ended))), findsNothing);
      // 보드 순서 그대로
      expect(tester.getTopLeft(sessionRow('aaaa1111')).dy, lessThan(tester.getTopLeft(sessionRow('bbbb2222')).dy));
      expect(tester.getTopLeft(sessionRow('bbbb2222')).dy, lessThan(tester.getTopLeft(sessionRow('cccc3333')).dy));
    });

    testWidgets('메인 폴더 세션은 아이콘 없이 툴팁에만 메인 폴더 (2026-12-07)', (tester) async {
      await pumpApp(tester, sessions: [
        session('aaaa1111', branch: 'main', name: 'monza'),
        session('bbbb2222', branch: 'feat/login', workspace: 'C:/git/app-login'),
      ]);
      await tapProject(tester, 'p1');
      expect(find.descendant(of: sessionRow('aaaa1111'), matching: find.byIcon(Icons.home_outlined)), findsNothing);
      expect(find.descendant(of: sessionRow('aaaa1111'), matching: find.text('monza')), findsOneWidget, reason: '서버가 붙인 서킷 이름');
      Tooltip tip(String id) => tester.widget<Tooltip>(find.descendant(of: sessionRow(id), matching: find.byType(Tooltip)).first);
      expect(tip('aaaa1111').message, contains(ko.mainBadge));
      expect(tip('bbbb2222').message, isNot(contains(ko.mainBadge)), reason: 'worktree 세션');
    });

    testWidgets('쉬는 세션 툴팁에 마지막 답 한 줄, 작업 중이면 없다', (tester) async {
      await pumpApp(tester, sessions: [
        session('aaaa1111', status: Status.idle, reply: '테스트 통과'),
        session('bbbb2222', reply: '지난 답'),
      ]);
      await tapProject(tester, 'p1');
      Tooltip tip(String id) => tester.widget<Tooltip>(find.descendant(of: sessionRow(id), matching: find.byType(Tooltip)).first);
      expect(tip('aaaa1111').message, contains('테스트 통과'));
      expect(tip('bbbb2222').message, isNot(contains('지난 답')));
      expect(find.descendant(of: sessionRow('aaaa1111'), matching: find.textContaining('테스트 통과')), findsNothing);
    });

    testWidgets('worktree 세션 줄 끝에만 갈래 아이콘, 메인 폴더(하위 폴더 포함)는 없다 (2026-12-08)', (tester) async {
      await pumpApp(tester, sessions: [
        session('aaaa1111', name: 'monza'),
        session('cccc3333', name: 'spa', workspace: 'C:/git/app/docs'),
        session('bbbb2222', branch: 'feat/login', workspace: 'C:/git/app-login'),
      ]);
      await tapProject(tester, 'p1');
      Finder fork(String id) => find.descendant(of: sessionRow(id), matching: find.byIcon(Icons.call_split));
      expect(fork('aaaa1111'), findsNothing, reason: '메인 폴더');
      expect(fork('cccc3333'), findsNothing, reason: '메인 폴더 안 하위 폴더');
      expect(fork('bbbb2222'), findsOneWidget, reason: 'worktree');
      final tip = tester.widget<Tooltip>(find.descendant(of: sessionRow('bbbb2222'), matching: find.byType(Tooltip)).first);
      expect(tip.message, contains(ko.worktreeBadge));
    });

    testWidgets('대기 중인 worktree 세션은 pill만, 갈래 아이콘은 툴팁으로 (좁은 사이드바에서 넘치지 않게)', (tester) async {
      await pumpApp(tester, sessions: [
        session('bbbb2222', branch: 'feat/login', workspace: 'C:/git/app-login', status: Status.needsPermission),
      ]);
      await tapProject(tester, 'p1');
      expect(find.descendant(of: sessionRow('bbbb2222'), matching: find.byIcon(Icons.call_split)), findsNothing);
      final tip = tester.widget<Tooltip>(find.descendant(of: sessionRow('bbbb2222'), matching: find.byType(Tooltip)).first);
      expect(tip.message, contains(ko.worktreeBadge));
    });

    testWidgets('바꾼 이름이 있으면 브랜치 대신 그 이름 (탭과 같은 이름)', (tester) async {
      await pumpApp(tester, sessions: [session('aaaa1111', branch: 'feat/login', name: '로그인 고치기')]);
      await tapProject(tester, 'p1');
      expect(find.descendant(of: sessionRow('aaaa1111'), matching: find.text('로그인 고치기')), findsOneWidget);
      expect(find.descendant(of: sessionRow('aaaa1111'), matching: find.text('feat/login')), findsNothing);
    });

    testWidgets('대기 세션 줄만 상태 글자(hot 색 pill). 컨텍스트 게이지는 두지 않는다', (tester) async {
      await pumpApp(tester, sessions: [session('bbbb2222', status: Status.needsInput), session('aaaa1111', context: 42)]);
      await tapProject(tester, 'p1');
      final hot = tester.widget<Text>(
        find.descendant(of: sessionRow('bbbb2222'), matching: find.text(ko.navStatus(Status.needsInput))),
      );
      expect(hot.style!.color, Palette.dark.hot);
      expect(find.descendant(of: sessionRow('aaaa1111'), matching: find.text(ko.navStatus(Status.working))), findsNothing);
      expect(find.descendant(of: sessionRow('aaaa1111'), matching: find.text('42%')), findsNothing);
      expect(find.descendant(of: sessionRow('aaaa1111'), matching: find.byKey(const ValueKey('context-aaaa1111'))), findsNothing);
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

    testWidgets('꺾쇠로 펼치고 접기만 하면 가운데 영역(터미널 칸)은 다시 빌드하지 않는다 (렉 개선 2026-12-08)', (tester) async {
      final tree = SidebarTree(SettingsStore(null));
      addTearDown(tree.dispose);
      await pumpApp(tester, sessions: [session('aaaa1111'), session('wwww1111', project: 'p2')], tree: tree);
      await tapProject(tester, 'p1');
      MainArea.debugBuilds = 0;
      await tester.tap(find.byKey(const ValueKey('tree-chevron-p2')));
      await tester.pumpAndSettle();
      expect(sessionRow('wwww1111'), findsOneWidget, reason: '사이드바는 바뀐다');
      expect(MainArea.debugBuilds, 0);
    });

    testWidgets('펼침 상태는 넘겨준 SidebarTree에 남는다', (tester) async {
      final tree = SidebarTree(SettingsStore(null))..expand('p2');
      addTearDown(tree.dispose);
      await pumpApp(tester, sessions: [session('wwww1111', project: 'p2')], tree: tree);
      expect(sessionRow('wwww1111'), findsOneWidget);
      await tapProject(tester, 'p1');
      expect(tree.isExpanded('p1'), isTrue);
    });

    // M6.0: "세션 없음 · ▶ 시작" 줄은 없앴다. 시작은 프로젝트 줄의 [▶].
    testWidgets('세션이 없는 프로젝트는 펼쳐도 아래 줄이 없다', (tester) async {
      final c = await pumpApp(tester);
      await tester.tap(find.byKey(const ValueKey('tree-chevron-p3')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tree-empty-p3')), findsNothing);
      // 예전 줄의 문구 (사전에서는 지웠다)
      expect(find.text('세션 없음'), findsNothing);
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
      expect(find.byKey(const ValueKey('focus-tab-bbbb2222')), findsOneWidget, reason: '크게 보기 탭 줄');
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
      await moveToSplit(tester, 'bbbb2222', ko.splitRight);
      await tester.pumpAndSettle();
      await tester.tap(sessionRow('cccc3333'));
      await tester.pumpAndSettle();
      final panes = tester.widgetList<SplitPaneView>(find.byType(SplitPaneView)).map((p) => p.sessionKey);
      expect(panes, ['cccc3333', 'bbbb2222'], reason: '그 세션 탭이 있는 칸·탭을 활성으로');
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
      await tester.tap(find.byKey(const ValueKey('new-agent-menu-claude')));
      await tester.pumpAndSettle();
      expect(c.creates, [
        const CreateSessionRequest(projectId: 'p3', location: LaunchLocation.mainFolder),
      ]);
      expect(c.focused?.key, 'new11111');
      expect(find.byKey(const ValueKey('project-home')), findsNothing);
    });

    testWidgets('빈 화면 머리 줄 [▾]에서 새 worktree 창', (tester) async {
      final c = await pumpApp(tester);
      await tapProject(tester, 'p2');
      await tester.tap(find.byKey(const ValueKey('home-tab-new-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(ko.tabNewWorktree));
      await tester.pumpAndSettle();
      expect(find.text(ko.newTitle), findsOneWidget);
      expect(find.byKey(const ValueKey('new-project-p2')), findsOneWidget);
      expect(c.creates, isEmpty);
    });

    testWidgets('빈 화면 머리 줄 [+]는 탭 줄 [+]처럼 그 프로젝트 바로 시작', (tester) async {
      final c = await pumpApp(tester);
      await tapProject(tester, 'p2');
      expect(find.byKey(const ValueKey('project-home')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('home-tab-new')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('new-agent-menu-claude')));
      await tester.pumpAndSettle();
      expect(c.quick, ['p2']);
    });

    testWidgets('빈 화면 [바로 시작] 실패는 그 아래 오류, [새 worktree로…]는 그 프로젝트의 새 세션 창', (tester) async {
      final c = await pumpApp(tester);
      c.createError = const NotConnectedException();
      await tapProject(tester, 'p2');
      expect(find.text(ko.projectHomeEmpty), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('home-quick-start')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('new-agent-menu-claude')));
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

  // M6.0: "전체 세션" 보드의 프로젝트별 묶음은 상태 묶음으로 바뀌었다 (board_test.dart).
  testWidgets('미분류 범위는 미분류 세션만', (tester) async {
    final c = await pumpApp(tester, sessions: [session('uuuu1111', project: null), session('aaaa1111')]);
    c.setFilter(const UnclassifiedFilter());
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('card-uuuu1111')), findsOneWidget);
    expect(find.byKey(const ValueKey('card-aaaa1111')), findsNothing);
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
