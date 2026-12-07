// M5.3 사이드바: [프로젝트 추가] 창, 프로젝트 줄 상태 점, [▶] 바로 시작, [⋯] 메뉴, 등록 해제 확인, 새 세션 창.

import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/launch_types.dart';
import 'package:pitwall_app/api/project_types.dart' show GitSummary;
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/board_state.dart';
import 'package:pitwall_app/state/project_dots.dart';
import 'package:pitwall_app/state/sidebar_tree.dart';
import 'package:pitwall_app/theme/project_color.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/add_project_dialog.dart';
import 'package:pitwall_app/ui/dialog_kit.dart' show PwTextField;
import 'package:pitwall_app/ui/folder_picker.dart';
import 'package:pitwall_app/ui/sidebar.dart';

/// 네트워크 없이 쓰기 동작을 기록하는 컨트롤러.
class FakeController extends BoardController {
  FakeController() : super(loadRuntime: () => const RuntimeMissing());

  /// 준비 명령 저장 요청. 있으면 [onSetup]의 결과(오류 문구, 성공이면 null)를 준다.
  final setups = <(String, String)>[];
  String? Function(String command)? onSetup;

  @override
  Future<String?> setProjectSetup(String projectId, String command) async {
    setups.add((projectId, command));
    return onSetup?.call(command);
  }

  List<DiscoverCandidate> found = const [
    DiscoverCandidate(path: r'C:\git\api', name: 'api'),
    DiscoverCandidate(path: r'C:\git\docs', name: 'docs'),
    DiscoverCandidate(path: r'c:/GIT/app', name: 'app'), // 이미 등록된 p1 (구분자·대소문자만 다름)
  ];
  Object? discoverError;
  Object? addError;
  Object? createError;
  List<WorktreeEntry> trees = const [
    WorktreeEntry(path: 'C:/git/app-login', branch: 'feat/login', detached: false, bare: false),
  ];

  final added = <String>[];
  final removed = <String>[];
  final quick = <String>[];
  final pastConversation = <String>[];
  final created = <CreateSessionRequest>[];

  @override
  Future<List<DiscoverCandidate>> discover() async {
    if (discoverError != null) throw discoverError!;
    return found;
  }

  @override
  Future<void> addProject(String path) async {
    if (addError != null) throw addError!;
    added.add(path);
  }

  @override
  Future<void> removeProject(ProjectSummary p) async => removed.add(p.id);

  @override
  Future<void> quickStart(ProjectSummary p) async => quick.add(p.id);

  @override
  Future<void> openPastConversation(ProjectSummary p) async => pastConversation.add(p.id);

  @override
  Future<Session> createSession(CreateSessionRequest req, {int? intoPane}) async {
    if (createError != null) throw createError!;
    created.add(req);
    return session('tag-new', tag: 'tag-new', status: Status.starting);
  }

  @override
  Future<List<WorktreeEntry>> worktrees(ProjectSummary p) async => trees;

  /// 서버가 준 마지막 fetch 시각 (새 세션 창 기준 칸 아래 줄).
  DateTime? lastFetch;

  @override
  Future<GitSummary> fetchGit(String projectId) async => GitSummary(
    branch: 'main',
    defaultBase: 'origin/main',
    lastFetch: lastFetch,
    worktrees: const [],
    changedFiles: 0,
    recentCommits: const [],
  );
}

Session session(String id, {String? project = 'p1', Status status = Status.working, String? tag}) => Session(
  id: id,
  projectId: project,
  workspace: r'C:\git\app',
  branch: null,
  origin: tag == null ? const ObservedOrigin() : OwnedOrigin(tag),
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
];

final fixedNow = DateTime(2026, 11, 30, 9, 5, 7);

Future<FakeController> pumpSidebar(
  WidgetTester tester, {
  List<Session> sessions = const [],
  void Function(String projectId)? onOpenPanels,
  Palette palette = Palette.dark,
  FakeController Function()? make,
  SidebarTree? tree,
  List<ProjectSummary> projectList = projects,
}) async {
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final c = make?.call() ?? FakeController();
  addTearDown(c.dispose);
  c.board.replace(projectList, sessions);
  c.debugSet(status: ConnectionStatus.open);
  await tester.pumpWidget(
    MaterialApp(
      theme: themeFor(palette),
      home: Scaffold(
        body: ListenableBuilder(
          listenable: c,
          builder: (context, _) => Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Sidebar(controller: c, onOpenPanels: onOpenPanels, now: () => fixedNow, tree: tree),
              const Expanded(child: SizedBox()),
            ],
          ),
        ),
      ),
    ),
  );
  return c;
}

Finder row(String id) => find.byKey(ValueKey('project-$id'));

/// p1 줄의 이름 글자. 세션 줄도 폴더 이름 `app`이라 프로젝트 줄 안에서 찾는다.
Finder get projectName => find.descendant(of: row('p1'), matching: find.text('app'));

double opacityOf(WidgetTester tester, String id) =>
    tester.widget<AnimatedOpacity>(find.byKey(ValueKey('actions-$id'))).opacity;

/// 테스트마다 마우스 하나만 쓴다 (같은 장치를 두 번 추가하면 MouseTracker가 assert한다).
TestGesture? _mouse;

Future<TestGesture> hover(WidgetTester tester, Finder f) async {
  var g = _mouse;
  if (g == null) {
    g = _mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(() async {
      await _mouse?.removePointer();
      _mouse = null;
    });
    await g.addPointer(location: Offset.zero);
  }
  await g.moveTo(tester.getCenter(f));
  await tester.pumpAndSettle();
  return g;
}

Future<void> openMenu(WidgetTester tester, String id) async {
  await hover(tester, row(id));
  await tester.tap(find.byKey(ValueKey('more-$id')));
  await tester.pumpAndSettle();
}

void main() {
  // 2026-12-02 사이드바 개편 B안.
  group('사이드바 B안', () {
    testWidgets('인박스는 프로젝트 목록 아래', (tester) async {
      await pumpSidebar(
        tester,
        sessions: [
          session('w1', status: Status.needsPermission),
          session('u1', project: null, status: Status.idle),
        ],
      );
      final inbox = tester.getTopLeft(find.byKey(const ValueKey('inbox-count')));
      expect(inbox.dy, greaterThan(tester.getTopLeft(row('p2')).dy));
      expect(inbox.dy, greaterThan(tester.getTopLeft(row('unclassified')).dy));
    });

    testWidgets('프로젝트 줄마다 색 아이콘(첫 글자)', (tester) async {
      await pumpSidebar(tester);
      for (final pr in projects) {
        final avatar = find.byKey(ValueKey('avatar-${pr.id}'));
        expect(avatar, findsOneWidget);
        expect(find.descendant(of: avatar, matching: find.text(projectInitial(pr.name))), findsOneWidget);
      }
    });



    testWidgets('첫 프로젝트를 뺀 프로젝트 위에 구분선', (tester) async {
      await pumpSidebar(tester);
      expect(find.byKey(const ValueKey('project-divider-p1')), findsNothing);
      final divider = find.byKey(const ValueKey('project-divider-p2'));
      expect(divider, findsOneWidget);
      expect(tester.getTopLeft(divider).dy, lessThan(tester.getTopLeft(row('p2')).dy));
    });

    testWidgets('저장된 순서대로 그린다', (tester) async {
      final tree = SidebarTree(SettingsStore(null));
      addTearDown(tree.dispose);
      tree.moveProject(['p1', 'p2'], 'p2', 0);
      await pumpSidebar(tester, tree: tree);
      expect(tester.getTopLeft(row('p2')).dy, lessThan(tester.getTopLeft(row('p1')).dy));
      expect(find.byKey(const ValueKey('project-divider-p2')), findsNothing);
      expect(find.byKey(const ValueKey('project-divider-p1')), findsOneWidget);
    });

    double y(WidgetTester tester, String id) => tester.getTopLeft(row(id)).dy;

    // 2026-12-04 사용자 결정: 프로젝트 줄 오른쪽 클릭 = [⋯]와 같은 메뉴, "위로/아래로 이동"은 없앴다(끌기만).
    testWidgets('프로젝트 줄 오른쪽 클릭은 [⋯]와 같은 메뉴를 열고, 위로/아래로 이동 항목은 없다', (tester) async {
      await pumpSidebar(tester);
      final right = await tester.createGesture(kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
      await right.down(tester.getCenter(row('p1')));
      await right.up();
      await right.removePointer();
      await tester.pumpAndSettle();
      expect(find.text(ko.projectsRemove), findsOneWidget);
      expect(find.text(ko.groupNew), findsOneWidget);
      expect(find.text('위로 이동'), findsNothing);
      expect(find.text('아래로 이동'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await openMenu(tester, 'p1');
      expect(find.text(ko.projectsRemove), findsOneWidget);
      expect(find.text('아래로 이동'), findsNothing);
    });

    testWidgets('[⋯] 준비 명령: 지금 값이 채워진 창, 저장하면 보내고 닫힌다. 실패하면 창에 오류 한 줄', (tester) async {
      final c = await pumpSidebar(
        tester,
        projectList: [
          const ProjectSummary(id: 'p1', name: 'app', path: 'C:/git/app', sessionCount: 0, waitingCount: 0, setup: 'npm ci'),
          projects[1],
        ],
      );
      await openMenu(tester, 'p1');
      await tester.tap(find.text(ko.setupMenu));
      await tester.pumpAndSettle();
      final field = find.byKey(const ValueKey('setup-field'));
      expect(tester.widget<EditableText>(find.descendant(of: field, matching: find.byType(EditableText))).controller.text, 'npm ci');

      c.onSetup = (_) => 'HTTP 400';
      await tester.enterText(field, 'pnpm i');
      await tester.tap(find.byKey(const ValueKey('setup-save')));
      await tester.pumpAndSettle();
      expect(find.textContaining('HTTP 400'), findsOneWidget);
      expect(field, findsOneWidget, reason: '실패하면 창이 남는다');

      c.onSetup = null;
      await tester.tap(find.byKey(const ValueKey('setup-save')));
      await tester.pumpAndSettle();
      expect(c.setups, [('p1', 'pnpm i'), ('p1', 'pnpm i')]);
      expect(field, findsNothing);
    });

    /// 포인터로 [from]을 잡아 [to]까지 작은 걸음으로 옮긴다. [midway]는 놓기 전에 부른다.
    Future<void> dragTo(WidgetTester tester, Finder from, Offset to, {Future<void> Function()? midway}) async {
      final start = tester.getCenter(from);
      final g = await tester.startGesture(start, kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 50));
      for (var i = 1; i <= 10; i++) {
        await g.moveTo(Offset.lerp(start, to, i / 10)!);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await midway?.call();
      await g.up();
      await tester.pumpAndSettle();
    }

    List<Session> manySessions() => [for (var i = 0; i < 6; i++) session('s$i')];

    testWidgets('목록이 화면보다 길면 아래 가장자리로 끌 때 사이드바가 스크롤되어 끝까지 옮길 수 있다', (tester) async {
      final many = [
        for (var i = 0; i < 30; i++)
          ProjectSummary(id: 'q$i', name: 'proj$i', path: 'C:/git/proj$i', sessionCount: 0, waitingCount: 0),
      ];
      final tree = SidebarTree(SettingsStore(null));
      addTearDown(tree.dispose);
      await pumpSidebar(tester, tree: tree, projectList: many);
      tester.view.physicalSize = const Size(1200, 500);
      await tester.pumpAndSettle();
      final bottom = tester.getBottomLeft(find.byType(Sidebar)).dy - 40;
      await dragTo(
        tester,
        find.text('proj0'),
        Offset(tester.getCenter(find.text('proj0')).dx, bottom),
        midway: () async {
          for (var i = 0; i < 120; i++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
        },
      );
      final order = tree.ordered([for (final p in many) p.id], (s) => s);
      expect(order.indexOf('q0'), greaterThan(20));
    });

    // 2026-12-02 사용자 요청 "줄 전체는 안돼?": 손잡이 없이 줄 아무 데나 잡고 끈다.
    testWidgets('프로젝트 줄 아무 데나 잡고 다른 프로젝트 아래 절반에 놓으면 그 뒤로 옮겨 저장된다. 손잡이는 없다', (tester) async {
      final tree = SidebarTree(SettingsStore(null));
      addTearDown(tree.dispose);
      final c = await pumpSidebar(tester, tree: tree);
      expect(find.byKey(const ValueKey('drag-p1')), findsNothing);
      await dragTo(tester, projectName, tester.getBottomLeft(row('p2')) + const Offset(60, -4));
      expect(y(tester, 'p2'), lessThan(y(tester, 'p1')));
      expect(tree.ordered(['p1', 'p2'], (s) => s), ['p2', 'p1']);
      // 끌기는 클릭이 아니다: 프로젝트를 열지 않는다.
      expect(c.projectHome, isNull);
    });

    testWidgets('줄을 그냥 클릭하면 끌기 없이 프로젝트가 열린다', (tester) async {
      final tree = SidebarTree(SettingsStore(null));
      addTearDown(tree.dispose);
      final c = await pumpSidebar(tester, tree: tree);
      await tester.tap(find.text('web'));
      await tester.pumpAndSettle();
      expect(c.projectHome, 'p2');
      expect(tree.ordered(['p1', 'p2'], (s) => s), ['p1', 'p2']);
    });

    // 2026-12-04 사용자 결정 ("세션 많은 프로젝트 밑에 프로젝트 올릴때 여전히 이상해"): 끄는 동안 아무것도 접거나
    // 옮기지 않고, 놓일 자리에 선만 보인다. 놓을 곳을 가리키기만 하면 된다.
    testWidgets('펼쳐진 긴 프로젝트 아래 줄을 그 프로젝트 줄 위에 놓으면 그 앞으로. 끄는 동안 접히지도 움직이지도 않는다', (tester) async {
      final tree = SidebarTree(SettingsStore(null));
      addTearDown(tree.dispose);
      tree.expand('p1');
      await pumpSidebar(tester, tree: tree, sessions: manySessions());
      final p1 = y(tester, 'p1');
      final p2 = y(tester, 'p2');
      await dragTo(
        tester,
        find.text('web'),
        tester.getTopLeft(row('p1')) + const Offset(60, 4),
        midway: () async {
          expect(find.byKey(const ValueKey('tree-session-s0')), findsOneWidget, reason: '접지 않는다');
          expect(y(tester, 'p1'), p1, reason: '위 프로젝트는 제자리');
          expect(y(tester, 'p2'), p2, reason: '잡은 줄도 제자리(흐리게)');
          final lines = tester
              .widgetList<DecoratedBox>(find.ancestor(of: row('p1'), matching: find.byType(DecoratedBox)))
              .map((d) => d.decoration)
              .whereType<BoxDecoration>()
              .map((d) => d.border)
              .whereType<Border>()
              .where((b) => b.top.width == 2);
          expect(lines, hasLength(1), reason: 'p1 위에 놓일 자리 선');
          expect(find.text('web'), findsNWidgets(2), reason: '마우스를 따라오는 이름표');
        },
      );
      expect(tree.ordered(['p1', 'p2'], (s) => s), ['p2', 'p1']);
      expect(tree.isExpanded('p1'), isTrue);
    });

    testWidgets('펼쳐진 긴 프로젝트는 한 줄만 내려 아래 프로젝트의 아래 절반에 놓으면 그 뒤로', (tester) async {
      final tree = SidebarTree(SettingsStore(null));
      addTearDown(tree.dispose);
      tree.expand('p1');
      await pumpSidebar(tester, tree: tree, sessions: manySessions());
      await dragTo(tester, projectName, tester.getBottomLeft(row('p2')) + const Offset(60, -4));
      expect(tree.ordered(['p1', 'p2'], (s) => s), ['p2', 'p1']);
    });

    // 2026-12-02 사용자 피드백 "왜 색깔이 바뀌고 왜 위에 구분선도 같이 움직여?": 구분선은 제자리, 줄 바탕색도 그대로.
    testWidgets('끄는 동안 구분선은 제자리, 줄 바탕색도 바뀌지 않는다', (tester) async {
      await pumpSidebar(tester);
      final divider = find.byKey(const ValueKey('project-divider-p2'));
      final dividerY = tester.getTopLeft(divider).dy;
      await dragTo(
        tester,
        find.text('web'),
        tester.getTopLeft(row('p1')) + const Offset(60, 4),
        midway: () async {
          expect(tester.getTopLeft(divider).dy, dividerY, reason: '구분선은 제자리');
          final painted = tester
              .widgetList<DecoratedBox>(find.ancestor(of: row('p2'), matching: find.byType(DecoratedBox)))
              .map((d) => (d.decoration as BoxDecoration?)?.color)
              .where((c) => c == Palette.dark.surface);
          expect(painted, isEmpty, reason: '끄는 줄에 바탕색을 깔지 않는다');
        },
      );
    });

    testWidgets('자기 자리 위에서 놓으면 순서는 그대로, 펼침도 그대로', (tester) async {
      final tree = SidebarTree(SettingsStore(null));
      addTearDown(tree.dispose);
      tree.expand('p1');
      await pumpSidebar(tester, tree: tree, sessions: manySessions());
      await dragTo(tester, projectName, tester.getCenter(projectName) + const Offset(0, 30));
      expect(tree.ordered(['p1', 'p2'], (s) => s), ['p1', 'p2']);
      expect(find.byKey(const ValueKey('tree-session-s0')), findsOneWidget);
    });
  });

  group('사이드바 목록', () {
    // M6.0: "프로젝트" 섹션 제목 옆 [+] 아이콘.
    testWidgets('[프로젝트 추가]는 "전체 세션" 위', (tester) async {
      await pumpSidebar(tester);
      final add = tester.getTopLeft(find.byTooltip(ko.projectsAdd));
      final all = tester.getTopLeft(find.text(ko.projectsAll));
      expect(add.dy, lessThan(all.dy));
    });

    // 2026-12-07: 프로젝트 줄의 상태 점·대기 배지를 없앴다. 개수는 툴팁에만.
    testWidgets('프로젝트 줄에는 상태 점·대기 배지가 없고 툴팁에 종류별 개수. 미분류 줄은 그대로', (tester) async {
      final list = [
        session('a1', status: Status.working),
        session('a2', status: Status.working),
        session('a3', status: Status.needsPermission),
        session('a4', status: Status.ended),
        session('a5', status: Status.stopped),
        session('a6', status: Status.failed),
        session('u1', project: null, status: Status.idle),
      ];
      await pumpSidebar(tester, sessions: list);
      expect(find.byWidgetPredicate((w) => '${w.key}'.contains("'dot-") || '${w.key}'.contains("'waiting-")), findsNothing);
      expect(find.byKey(const ValueKey('project-unclassified')), findsOneWidget);
      final title = dotsTitle(projectDots(list.where((s) => s.projectId == 'p1')))!;
      expect(find.byTooltip(title), findsOneWidget);
      expect(title, contains(ko.projectsDone));
    });

    // 2026-11-30 의미 바뀜 (DESIGN.md 13장): 프로젝트 클릭 = 거르기 → 그 프로젝트 터미널(없으면 빈 화면).
    testWidgets('프로젝트 이름을 누르면 그 프로젝트를 연다 (요청 없음)', (tester) async {
      final c = await pumpSidebar(tester, sessions: [session('a1', project: 'p1')]);
      await tester.tap(find.text('web'));
      await tester.pump();
      expect(c.projectHome, 'p2', reason: '살아 있는 세션이 없으면 빈 화면');
      expect(c.focused, isNull);
      await tester.tap(find.text('app'));
      await tester.pump();
      expect(c.focused?.key, 'a1', reason: '세션이 있으면 바로 그 터미널');
      expect([...c.quick, ...c.removed, ...c.added], isEmpty);
      expect(c.created, isEmpty);
    });
  });

  group('[▶] [⋯]', () {
    testWidgets('기본은 숨김, 마우스를 올리면 보인다. [▶]는 창 없이 바로 시작 1건', (tester) async {
      final c = await pumpSidebar(tester);
      expect(opacityOf(tester, 'p1'), 0);
      await hover(tester, row('p1'));
      expect(opacityOf(tester, 'p1'), 1);
      expect(opacityOf(tester, 'p2'), 0);
      await tester.tap(find.byKey(const ValueKey('quick-p1')));
      await tester.pumpAndSettle();
      expect(c.quick, ['p1']);
      expect(find.text(ko.newTitle), findsNothing, reason: '바로 시작은 창을 띄우지 않는다');
      expect(c.filter, const AllFilter(), reason: '[▶]는 거르기를 바꾸지 않는다');
    });

    testWidgets('키보드 포커스가 줄 안에 오면 보인다', (tester) async {
      await pumpSidebar(tester);
      // 버튼 안 아이콘의 가장 가까운 Focus = [▶] 버튼 자신의 포커스.
      final icon = find.descendant(of: find.byKey(const ValueKey('quick-p1')), matching: find.byType(Icon));
      final focus = Focus.of(tester.element(icon));
      focus.requestFocus();
      await tester.pumpAndSettle();
      expect(opacityOf(tester, 'p1'), 1);
    });

    // 메뉴가 닫히면 포커스가 [⋯]로 돌아온다. 마우스로 쓴 포커스는 줄을 켜 두지 않는다.
    testWidgets('마우스로 [⋯] 메뉴를 열고 닫은 뒤 다른 줄에 올리면 앞 줄은 꺼진다', (tester) async {
      await pumpSidebar(tester);
      await openMenu(tester, 'p1');
      await hover(tester, find.text(ko.projectsNewSessionMenu)); // 메뉴 위로 옮겨도 메뉴가 열려 있으면 켜져 있다
      expect(opacityOf(tester, 'p1'), 1);
      await tester.tapAt(tester.getTopLeft(find.byType(Sidebar)) + const Offset(100, 600)); // 바깥을 눌러 닫는다
      await tester.pumpAndSettle();
      await hover(tester, row('p2'));
      expect(opacityOf(tester, 'p1'), 0);
      expect(opacityOf(tester, 'p2'), 1);
    });

    testWidgets('[⋯] "이전 대화 열기": 대화 고르기로 1건 시작', (tester) async {
      final c = await pumpSidebar(tester);
      await openMenu(tester, 'p1');
      await tester.tap(find.text(ko.projectsPastConversationMenu));
      await tester.pumpAndSettle();
      expect(c.pastConversation, ['p1']);
      expect(c.quick, isEmpty);
    });

    testWidgets('보내는 중인 프로젝트의 [▶]는 막힌다', (tester) async {
      final gate = Completer<void>();
      final slow = await pumpSidebar(tester, make: () => _SlowQuick(gate)) as _SlowQuick;
      await hover(tester, row('p1'));
      await tester.tap(find.byKey(const ValueKey('quick-p1')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('quick-p1')));
      await tester.pump();
      expect(slow.calls, 1);
      gate.complete();
      await tester.pumpAndSettle();
    });

    testWidgets('바로 시작 오류는 목록 스크롤과 상관없이 사이드바 위에 고정된다', (tester) async {
      final c = await pumpSidebar(tester);
      c.sidebarError = ko.quickStartFailed('app', 'not a git repository');
      c.debugSet();
      await tester.pump();
      final text = find.text(ko.quickStartFailed('app', 'not a git repository'));
      expect(text, findsOneWidget);
      // 목록이 길거나 펫이 아래를 가려도 보이게: 스크롤 목록 안이 아니고 목록보다 위.
      expect(find.descendant(of: find.byType(CustomScrollView), matching: text), findsNothing);
      expect(tester.getBottomLeft(text).dy, lessThanOrEqualTo(tester.getTopLeft(find.byType(CustomScrollView)).dy));
      await tester.tap(find.byTooltip(ko.errorClose));
      await tester.pump();
      expect(c.sidebarError, isNull);
      expect(text, findsNothing);
    });

    testWidgets('[⋯] 메뉴: onOpenPanels가 없으면 "메모리/Git 보기"를 숨긴다', (tester) async {
      await pumpSidebar(tester);
      await openMenu(tester, 'p1');
      expect(find.text(ko.projectsNewSessionMenu), findsOneWidget);
      expect(find.text(ko.projectsRemove), findsOneWidget);
      expect(find.text(ko.projectsOpenPanelMenu), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text(ko.projectsRemove), findsNothing, reason: 'Esc로 닫힌다');
    });

    testWidgets('[⋯] 메뉴: onOpenPanels가 있으면 항목이 보이고 그 프로젝트 id로 부른다', (tester) async {
      final opened = <String>[];
      final c = await pumpSidebar(tester, onOpenPanels: opened.add);
      await openMenu(tester, 'p2');
      await tester.tap(find.text(ko.projectsOpenPanelMenu));
      await tester.pumpAndSettle();
      expect(opened, ['p2']);
      expect(c.filter, const AllFilter(), reason: '패널 열기는 거르기와 별개');
    });

    testWidgets('등록 해제는 확인 창에서 [등록 해제]를 눌러야 1건, [취소]면 0건', (tester) async {
      final c = await pumpSidebar(tester);
      await openMenu(tester, 'p2');
      await tester.tap(find.text(ko.projectsRemove));
      await tester.pumpAndSettle();
      expect(find.text(ko.projectsRemoveConfirm('web')), findsOneWidget);
      await tester.tap(find.text(ko.permCancel));
      await tester.pumpAndSettle();
      expect(c.removed, isEmpty);

      await openMenu(tester, 'p2');
      await tester.tap(find.text(ko.projectsRemove));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm-ok')));
      await tester.pumpAndSettle();
      expect(c.removed, ['p2']);
    });
  });

  group('프로젝트 추가 창', () {
    testWidgets('후보 목록(등록된 것 제외), 검색으로 거르고, 누르면 그 경로로 1건 추가 후 닫힌다', (tester) async {
      final c = await pumpSidebar(tester);
      await tester.tap(find.byTooltip(ko.projectsAdd));
      await tester.pumpAndSettle();
      expect(find.text(ko.addTitle), findsWidgets);
      expect(find.text(r'C:\git\api'), findsOneWidget);
      expect(find.text(r'C:\git\docs'), findsOneWidget);
      expect(find.text('c:/GIT/app'), findsNothing, reason: '이미 등록된 p1');

      await tester.enterText(find.byKey(const ValueKey('add-search')), 'DOC');
      await tester.pump();
      expect(find.text(r'C:\git\api'), findsNothing);
      await tester.tap(find.text(r'C:\git\docs'));
      await tester.pumpAndSettle();
      expect(c.added, [r'C:\git\docs']);
      expect(find.byKey(const ValueKey('add-search')), findsNothing, reason: '추가하면 닫힌다');
    });

    testWidgets('검색 결과가 없으면 안내, 후보가 없으면 빈 상태', (tester) async {
      final c = await pumpSidebar(tester);
      await tester.tap(find.byTooltip(ko.projectsAdd));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('add-search')), 'zzz');
      await tester.pump();
      expect(find.text(ko.addNoMatchTitle), findsOneWidget);
      await tester.tap(find.byTooltip(ko.addClose));
      await tester.pumpAndSettle();

      c.found = const [];
      await tester.tap(find.byTooltip(ko.projectsAdd));
      await tester.pumpAndSettle();
      expect(find.text(ko.addEmptyTitle), findsOneWidget);
    });

    // 폴더 선택 창 (DESIGN.md M5.3 → 2026-12-01). 실제 Win32 창 대신 가짜를 끼운다.
    late List<String?> picks;
    late int pickCalls;
    Object? pickError;
    setUp(() {
      picks = [];
      pickCalls = 0;
      pickError = null;
      AddProjectDialog.pickFolder = () async {
        pickCalls++;
        if (pickError != null) throw pickError!;
        return picks.isEmpty ? null : picks.removeAt(0);
      };
    });
    tearDown(() => AddProjectDialog.pickFolder = pickFolderWin32);

    testWidgets('직접 입력칸은 없고 [폴더 선택…]이 있다', (tester) async {
      await pumpSidebar(tester);
      await tester.tap(find.byTooltip(ko.projectsAdd));
      await tester.pumpAndSettle();
      expect(find.text(ko.addPickFolder), findsOneWidget);
      expect(find.byKey(const ValueKey('add-manual')), findsNothing);
    });

    testWidgets('[폴더 선택…]: 고른 폴더를 바로 등록하고 닫힌다', (tester) async {
      final c = await pumpSidebar(tester);
      picks = [r'D:\work\clients\y'];
      await tester.tap(find.byTooltip(ko.projectsAdd));
      await tester.pumpAndSettle();
      await tester.tap(find.text(ko.addPickFolder));
      await tester.pumpAndSettle();
      expect(pickCalls, 1);
      expect(c.added, [r'D:\work\clients\y']);
      expect(find.byKey(const ValueKey('add-search')), findsNothing, reason: '추가하면 닫힌다');
    });

    testWidgets('[폴더 선택…]을 취소하면 아무것도 하지 않고 창이 남는다', (tester) async {
      final c = await pumpSidebar(tester);
      await tester.tap(find.byTooltip(ko.projectsAdd));
      await tester.pumpAndSettle();
      await tester.tap(find.text(ko.addPickFolder));
      await tester.pumpAndSettle();
      expect(pickCalls, 1);
      expect(c.added, isEmpty);
      expect(find.byKey(const ValueKey('add-search')), findsOneWidget);
    });

    testWidgets('탐색 실패는 오류, 폴더 선택은 계속 쓸 수 있다. 추가 실패는 창 안에 서버 오류', (tester) async {
      final c = await pumpSidebar(tester);
      c.discoverError = const ApiException(500, 'scan failed');
      c.addError = const ApiException(409, 'already registered');
      picks = [r'D:\work\x', r'D:\work\x'];
      await tester.tap(find.byTooltip(ko.projectsAdd));
      await tester.pumpAndSettle();
      expect(find.text(ko.addDiscoverFailed('scan failed')), findsOneWidget);

      await tester.tap(find.text(ko.addPickFolder));
      await tester.pumpAndSettle();
      expect(find.text(ko.addFailed('already registered')), findsOneWidget);
      expect(find.byKey(const ValueKey('add-search')), findsOneWidget, reason: '실패하면 창이 남는다');

      c.addError = null;
      await tester.tap(find.text(ko.addPickFolder));
      await tester.pumpAndSettle();
      expect(c.added, [r'D:\work\x']);
    });

    testWidgets('폴더 선택 창을 열 수 없으면 안내와 함께 직접 입력칸을 펼친다', (tester) async {
      final c = await pumpSidebar(tester);
      pickError = StateError('no dialog');
      await tester.tap(find.byTooltip(ko.projectsAdd));
      await tester.pumpAndSettle();
      await tester.tap(find.text(ko.addPickFolder));
      await tester.pumpAndSettle();
      expect(find.text(ko.addPickerUnavailable), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('add-manual')), r'  D:\work\z  ');
      await tester.tap(find.text(ko.projectsAddSubmit));
      await tester.pumpAndSettle();
      expect(c.added, [r'D:\work\z']);
    });

    testWidgets('Esc로 닫힌다', (tester) async {
      await pumpSidebar(tester);
      await tester.tap(find.byTooltip(ko.projectsAdd));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('add-search')), findsNothing);
    });
  });

  group('새 세션 창', () {
    Future<FakeController> openNew(
      WidgetTester tester, {
      String id = 'p2',
      Palette palette = Palette.dark,
      DateTime? lastFetch,
    }) async {
      final c = await pumpSidebar(tester, palette: palette, make: () => FakeController()..lastFetch = lastFetch);
      await openMenu(tester, id);
      await tester.tap(find.text(ko.projectsNewSessionMenu));
      await tester.pumpAndSettle();
      expect(find.text(ko.newTitle), findsOneWidget);
      return c;
    }

    EditableText field(WidgetTester tester, String key) => tester.widget<EditableText>(
      find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(EditableText)),
    );

    testWidgets('그 프로젝트가 골라져 있고, 새 worktree 브랜치는 빈 칸(적으면 그 이름)', (tester) async {
      final c = await openNew(tester);
      expect(find.byKey(const ValueKey('new-project-p2')), findsOneWidget);
      expect(field(tester, 'new-branch').controller.text, isEmpty);
      expect(find.textContaining('worktree add'), findsOneWidget, reason: '명령 미리보기');

      await tester.enterText(find.byKey(const ValueKey('new-branch')), 'feat/login');
      await tester.enterText(find.byKey(const ValueKey('new-prompt')), '  테스트 고쳐줘 ');
      await tester.tap(find.text(ko.newSubmit));
      await tester.pumpAndSettle();
      expect(c.created, [
        const CreateSessionRequest(
          projectId: 'p2',
          location: LaunchLocation.newWorktree,
          branch: 'feat/login',
          prompt: '테스트 고쳐줘',
        ),
      ]);
      expect(find.text(ko.newTitle), findsNothing, reason: '만들면 닫힌다');
    });

    testWidgets('브랜치 칸은 처음에 비어 있고 "자동". 공백은 안 된다', (tester) async {
      final c = await openNew(tester);
      expect(tester.widget<PwTextField>(find.byKey(const ValueKey('new-branch'))).hint, ko.newBranchPlaceholder);
      // 기준 칸 안내 글자는 서버의 기본 기준.
      expect(tester.widget<PwTextField>(find.byKey(const ValueKey('new-base'))).hint, 'origin/main');
      await tester.enterText(find.byKey(const ValueKey('new-branch')), 'a b');
      await tester.tap(find.text(ko.newSubmit));
      await tester.pumpAndSettle();
      expect(find.text(ko.newBranchSpaces), findsOneWidget);
      expect(c.created, isEmpty);
    });

    testWidgets('브랜치·기준을 비우면 둘 다 보내지 않는다(서버가 정한다). 기준을 적으면 보낸다', (tester) async {
      final c = await openNew(tester, id: 'p2');
      await tester.tap(find.text(ko.newSubmit));
      await tester.pumpAndSettle();
      expect(c.created, [const CreateSessionRequest(projectId: 'p2', location: LaunchLocation.newWorktree)]);
    });

    testWidgets('마지막 fetch가 하루 넘게 지났으면 기준 칸 아래 흐린 한 줄, 최근이거나 모르면 없다', (tester) async {
      final now = DateTime.now();
      await openNew(tester, lastFetch: now.subtract(const Duration(days: 3, minutes: 1)));
      final line = find.byKey(const ValueKey('new-last-fetch'));
      expect(line, findsOneWidget);
      expect(find.text(ko.newLastFetch(ko.ago(const Duration(days: 3)))), findsOneWidget);
    });

    testWidgets('마지막 fetch가 최근이거나 기록이 없으면 줄이 없다', (tester) async {
      await openNew(tester, lastFetch: DateTime.now().subtract(const Duration(hours: 2)));
      expect(find.byKey(const ValueKey('new-last-fetch')), findsNothing);
    });

    testWidgets('준비 명령이 있으면 새 worktree일 때 기준 칸 아래 그 명령 한 줄', (tester) async {
      await pumpSidebar(
        tester,
        projectList: [
          projects[0],
          const ProjectSummary(id: 'p2', name: 'web', path: r'C:\git\web', sessionCount: 0, waitingCount: 0, setup: 'npm ci'),
        ],
      );
      await openMenu(tester, 'p2');
      await tester.tap(find.text(ko.projectsNewSessionMenu));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('new-setup')), findsOneWidget);
      expect(find.text(ko.newSetup('npm ci')), findsOneWidget);
    });

    testWidgets('준비 명령이 없으면 그 줄도 없다', (tester) async {
      await openNew(tester);
      expect(find.byKey(const ValueKey('new-setup')), findsNothing);
    });

    testWidgets('마지막 fetch 기록이 없으면(한 번도 fetch 안 한 clone) 줄이 없다', (tester) async {
      await openNew(tester);
      expect(find.byKey(const ValueKey('new-last-fetch')), findsNothing);
    });

    testWidgets('기준을 적으면 보낸다', (tester) async {
      final d = await openNew(tester, id: 'p2');
      await tester.enterText(find.byKey(const ValueKey('new-base')), ' develop ');
      await tester.tap(find.text(ko.newSubmit));
      await tester.pumpAndSettle();
      expect(d.created, [const CreateSessionRequest(projectId: 'p2', location: LaunchLocation.newWorktree, base: 'develop')]);
    });

    testWidgets('기존 worktree: 목록에서 골라 보낸다', (tester) async {
      final c = await openNew(tester, id: 'p1');
      await tester.tap(find.text(ko.newLocExisting));
      await tester.pumpAndSettle();
      await tester.tap(find.text(ko.newSubmit));
      await tester.pumpAndSettle();
      expect(find.text(ko.newWorktreeRequired), findsOneWidget);
      await tester.tap(find.text('C:/git/app-login'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(ko.newSubmit));
      await tester.pumpAndSettle();
      expect(c.created, [
        const CreateSessionRequest(
          projectId: 'p1',
          location: LaunchLocation.existingWorktree,
          worktree: 'C:/git/app-login',
        ),
      ]);
    });

    testWidgets('기존 worktree가 없으면 안내와 경로 직접 입력', (tester) async {
      final c = await pumpSidebar(tester);
      c.trees = const [];
      await openMenu(tester, 'p1');
      await tester.tap(find.text(ko.projectsNewSessionMenu));
      await tester.pumpAndSettle();
      await tester.tap(find.text(ko.newLocExisting));
      await tester.pumpAndSettle();
      expect(find.text(ko.newNoWorktrees), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('new-worktree')), 'C:/w/x');
      await tester.tap(find.text(ko.newSubmit));
      await tester.pumpAndSettle();
      expect(c.created.single.worktree, 'C:/w/x');
    });

    testWidgets('메인 폴더: 주의 문구, 브랜치 없이 보낸다. 새 worktree로 돌아와도 비운 브랜치는 그대로', (tester) async {
      final c = await openNew(tester);
      await tester.enterText(find.byKey(const ValueKey('new-branch')), 'x');
      await tester.tap(find.text(ko.newLocMain));
      await tester.pumpAndSettle();
      expect(find.text(ko.newMainWarning), findsOneWidget);
      await tester.tap(find.text(ko.newLocNew));
      await tester.pumpAndSettle();
      expect(field(tester, 'new-branch').controller.text, 'x', reason: '적어 둔 이름은 남는다');
      await tester.tap(find.text(ko.newLocMain));
      await tester.pumpAndSettle();
      await tester.tap(find.text(ko.newSubmit));
      await tester.pumpAndSettle();
      expect(c.created, [const CreateSessionRequest(projectId: 'p2', location: LaunchLocation.mainFolder)]);
    });

    testWidgets('서버 오류는 창 안에 보이고 창은 남는다. [취소]는 아무것도 보내지 않는다', (tester) async {
      final c = await openNew(tester);
      c.createError = const ApiException(400, 'invalid reference');
      await tester.tap(find.text(ko.newSubmit));
      await tester.pumpAndSettle();
      expect(find.text(ko.newFailed('invalid reference')), findsOneWidget);
      expect(find.text(ko.newTitle), findsOneWidget);
      c.createError = null;
      c.created.clear();
      await tester.tap(find.text(ko.newCancel));
      await tester.pumpAndSettle();
      expect(find.text(ko.newTitle), findsNothing);
      expect(c.created, isEmpty);
    });

    testWidgets('라이트 테마, 좁은 창에서도 넘치지 않는다', (tester) async {
      await openNew(tester, palette: Palette.light);
      tester.view.physicalSize = const Size(700, 520);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text(ko.newLocExisting));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}

class _SlowQuick extends FakeController {
  _SlowQuick(this.gate);
  final Completer<void> gate;
  int calls = 0;
  final _busy = <String>{};

  @override
  bool isQuickStarting(String projectId) => _busy.contains(projectId);

  @override
  Future<void> quickStart(ProjectSummary p) async {
    calls++; // 화면이 막았는지 보려고 중복 검사 전에 센다.
    if (_busy.contains(p.id)) return;
    _busy.add(p.id);
    debugSet();
    await gate.future;
    _busy.remove(p.id);
    debugSet();
  }
}
