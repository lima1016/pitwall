// M5.3 사이드바: [프로젝트 추가] 창, 프로젝트 줄 상태 점, [▶] 바로 시작, [⋯] 메뉴, 등록 해제 확인, 새 세션 창.

import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/launch_types.dart';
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
import 'package:pitwall_app/ui/folder_picker.dart';
import 'package:pitwall_app/ui/sidebar.dart';

/// 네트워크 없이 쓰기 동작을 기록하는 컨트롤러.
class FakeController extends BoardController {
  FakeController() : super(loadRuntime: () => const RuntimeMissing());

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
  final quickMain = <String>[];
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
  Future<void> quickStartMain(ProjectSummary p) async => quickMain.add(p.id);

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
  // 2026-12-02 사이드바 개편 B안 (DESIGN.md 8.1 "사이드바 개편").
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

    testWidgets('대기가 있으면 대기 수 배지, 없으면 배지 없음', (tester) async {
      await pumpSidebar(
        tester,
        sessions: [
          session('w1', status: Status.needsPermission),
          session('w2', status: Status.needsInput),
          session('x1', project: 'p2', status: Status.working),
        ],
      );
      expect(find.descendant(of: find.byKey(const ValueKey('waiting-p1')), matching: find.text('2')), findsOneWidget);
      expect(find.byKey(const ValueKey('dot-p1-needsInput')), findsNothing);
      expect(find.byKey(const ValueKey('waiting-p2')), findsNothing);
      expect(find.byKey(const ValueKey('dot-p2-working')), findsOneWidget);
    });

    testWidgets('대기 배지는 종류별 개수를 접근성 라벨로 읽힌다', (tester) async {
      await pumpSidebar(
        tester,
        sessions: [
          session('w1', status: Status.needsPermission),
          session('w2', status: Status.needsInput),
          session('w3', status: Status.needsInput),
        ],
      );
      final label = tester.widget<Semantics>(find.byKey(const ValueKey('waiting-p1'))).properties.label!;
      expect(label, contains('${ko.status(Status.needsPermission)}: 1'));
      expect(label, contains('${ko.status(Status.needsInput)}: 2'));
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

    testWidgets('[⋯] 위로/아래로 이동: 끝에서는 그 항목이 없고, 누르면 순서가 바뀌어 저장된다', (tester) async {
      final tree = SidebarTree(SettingsStore(null));
      addTearDown(tree.dispose);
      await pumpSidebar(tester, tree: tree);
      await openMenu(tester, 'p1');
      expect(find.text(ko.projectsMoveUp), findsNothing);
      expect(find.text(ko.projectsMoveDown), findsOneWidget);
      await tester.tap(find.text(ko.projectsMoveDown));
      await tester.pumpAndSettle();
      expect(y(tester, 'p2'), lessThan(y(tester, 'p1')));
      expect(tree.ordered(['p1', 'p2'], (s) => s), ['p2', 'p1']);

      await openMenu(tester, 'p1');
      expect(find.text(ko.projectsMoveDown), findsNothing);
      await tester.tap(find.text(ko.projectsMoveUp));
      await tester.pumpAndSettle();
      expect(y(tester, 'p1'), lessThan(y(tester, 'p2')));
    });

    testWidgets('프로젝트가 하나면 이동 항목이 없다', (tester) async {
      await pumpSidebar(tester, projectList: [projects.first]);
      await openMenu(tester, 'p1');
      expect(find.text(ko.projectsMoveUp), findsNothing);
      expect(find.text(ko.projectsMoveDown), findsNothing);
    });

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
      final start = tester.getCenter(find.text('proj0'));
      final drag = await tester.startGesture(start);
      await tester.pump(const Duration(milliseconds: 50));
      final bottom = tester.getBottomLeft(find.byType(Sidebar)).dy - 40;
      final dy = bottom - start.dy;
      for (var i = 0; i < 10; i++) {
        await drag.moveBy(Offset(0, dy / 10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      for (var i = 0; i < 120; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await drag.up();
      await tester.pumpAndSettle();
      final order = tree.ordered([for (final p in many) p.id], (s) => s);
      expect(order.indexOf('q0'), greaterThan(20));
    });

    // 2026-12-02 사용자 요청 "줄 전체는 안돼?": 손잡이 없이 줄 아무 데나 잡고 끈다.
    testWidgets('프로젝트 줄 아무 데나 잡고 위아래로 끌면 순서가 바뀌어 저장된다. 손잡이는 없다', (tester) async {
      final tree = SidebarTree(SettingsStore(null));
      addTearDown(tree.dispose);
      final c = await pumpSidebar(tester, tree: tree);
      expect(find.byKey(const ValueKey('drag-p1')), findsNothing);
      final drag = await tester.startGesture(tester.getCenter(find.text('app')));
      await tester.pump(const Duration(milliseconds: 50));
      for (var i = 0; i < 10; i++) {
        await drag.moveBy(const Offset(0, 10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await drag.up();
      await tester.pumpAndSettle();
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

    // 2026-12-02 사용자 요청: 세션이 많아 길어진 프로젝트도 한 줄 높이만큼만 끌면 자리가 바뀌게,
    // 끄는 동안 모든 프로젝트를 접어 줄만 보이고, 놓으면 펼침을 되돌린다.
    List<Session> manySessions() => [for (var i = 0; i < 6; i++) session('s$i')];

    Future<void> dragBy(WidgetTester tester, Finder from, double dy, {Future<void> Function()? midway}) async {
      final drag = await tester.startGesture(tester.getCenter(from));
      await tester.pump(const Duration(milliseconds: 50));
      for (var i = 0; i < 10; i++) {
        await drag.moveBy(Offset(0, dy / 10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await midway?.call();
      await drag.up();
      await tester.pumpAndSettle();
    }

    testWidgets('펼쳐 세션이 많은 프로젝트도 한 줄 높이만큼 끌면 아래로 옮겨진다. 끄는 동안은 접히고 놓으면 다시 펼쳐진다', (tester) async {
      final tree = SidebarTree(SettingsStore(null));
      addTearDown(tree.dispose);
      tree.expand('p1');
      await pumpSidebar(tester, tree: tree, sessions: manySessions());
      expect(find.byKey(const ValueKey('tree-session-s0')), findsOneWidget);
      final step = y(tester, 'p2') - y(tester, 'p1');
      final rowStep = tester.getSize(row('p1')).height + 12;
      expect(step, greaterThan(rowStep * 3), reason: '펼친 p1은 여러 줄 높이');
      await dragBy(
        tester,
        find.text('app'),
        rowStep * 1.2,
        midway: () async {
          expect(find.byKey(const ValueKey('tree-session-s0')), findsNothing, reason: '끄는 동안은 접힌다');
        },
      );
      expect(tree.ordered(['p1', 'p2'], (s) => s), ['p2', 'p1']);
      expect(tree.isExpanded('p1'), isTrue);
      expect(find.byKey(const ValueKey('tree-session-s0')), findsOneWidget);
    });

    // 2026-12-04 사용자 피드백 "잡은 프로젝트가 마우스에서 벗어나서 저 위로 올라가버리더라": 끄는 동안 위 프로젝트가
    // 접혀도 잡은 줄은 포인터 아래에 그대로 있고, 접힌 줄들이 그 위로 붙는다.
    testWidgets('펼쳐진 긴 프로젝트 아래 줄을 잡으면 위가 접혀도 줄이 포인터에서 벗어나지 않는다', (tester) async {
      final tree = SidebarTree(SettingsStore(null));
      addTearDown(tree.dispose);
      tree.expand('p1');
      await pumpSidebar(tester, tree: tree, sessions: manySessions());
      final before = y(tester, 'p2');
      final rowStep = tester.getSize(row('p2')).height + 12;
      final drag = await tester.startGesture(tester.getCenter(find.text('web')), kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 50));
      for (var i = 0; i < 4; i++) {
        await drag.moveBy(const Offset(0, -4));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(find.byKey(const ValueKey('tree-session-s0')), findsNothing, reason: '끄는 동안은 접힌다');
      expect(y(tester, 'p2'), closeTo(before - 16, 6), reason: '줄은 포인터를 따라 16px쯤만 올라간다(끌기 시작 전 여유만큼 덜)');
      expect(y(tester, 'p1'), closeTo(y(tester, 'p2') - rowStep, rowStep / 2), reason: '접힌 p1이 바로 위에 붙는다');
      await drag.moveBy(Offset(0, -rowStep * 1.2));
      await tester.pump(const Duration(milliseconds: 16));
      await drag.up();
      await tester.pumpAndSettle();
      expect(tree.ordered(['p1', 'p2'], (s) => s), ['p2', 'p1']);
    });

    testWidgets('아래 프로젝트를 펼쳐진 긴 프로젝트 위로 한 줄 높이만큼 끌어 올릴 수 있다', (tester) async {
      final tree = SidebarTree(SettingsStore(null));
      addTearDown(tree.dispose);
      tree.expand('p1');
      await pumpSidebar(tester, tree: tree, sessions: manySessions());
      final rowStep = tester.getSize(row('p2')).height + 12;
      await dragBy(tester, find.text('web'), -rowStep * 1.2);
      expect(tree.ordered(['p1', 'p2'], (s) => s), ['p2', 'p1']);
    });

    // 2026-12-02 사용자 피드백 "왜 색깔이 바뀌고 왜 위에 구분선도 같이 움직여?": 줄만 따라오고 구분선은 제자리, 바탕색은 그대로.
    testWidgets('끄는 동안 줄만 포인터를 따라오고 그 위 구분선은 제자리, 줄 바탕색도 바뀌지 않는다', (tester) async {
      await pumpSidebar(tester);
      final divider = find.byKey(const ValueKey('project-divider-p2'));
      final dividerY = tester.getTopLeft(divider).dy;
      final rowY = y(tester, 'p2');
      final drag = await tester.startGesture(tester.getCenter(find.text('web')), kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 50));
      for (var i = 0; i < 4; i++) {
        await drag.moveBy(const Offset(0, -4));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(y(tester, 'p2'), lessThan(rowY - 4), reason: '줄은 따라온다');
      expect(tester.getTopLeft(divider).dy, dividerY, reason: '구분선은 제자리');
      final painted = tester
          .widgetList<DecoratedBox>(find.ancestor(of: row('p2'), matching: find.byType(DecoratedBox)))
          .map((d) => (d.decoration as BoxDecoration?)?.color)
          .where((c) => c == Palette.dark.surface);
      expect(painted, isEmpty, reason: '끄는 줄에 바탕색을 깔지 않는다');
      await drag.up();
      await tester.pumpAndSettle();
    });

    testWidgets('조금만 끌다 놓으면 순서는 그대로, 펼침도 그대로', (tester) async {
      final tree = SidebarTree(SettingsStore(null));
      addTearDown(tree.dispose);
      tree.expand('p1');
      await pumpSidebar(tester, tree: tree, sessions: manySessions());
      await dragBy(tester, find.text('app'), 8);
      expect(tree.ordered(['p1', 'p2'], (s) => s), ['p1', 'p2']);
      expect(find.byKey(const ValueKey('tree-session-s0')), findsOneWidget);
    });
  });

  group('사이드바 목록', () {
    // M6.0: "프로젝트" 섹션 제목 옆 [+] 아이콘 (DESIGN.md 8.1 "M6.0 UI 개편").
    testWidgets('[프로젝트 추가]는 "전체 세션" 위', (tester) async {
      await pumpSidebar(tester);
      final add = tester.getTopLeft(find.byTooltip(ko.projectsAdd));
      final all = tester.getTopLeft(find.text(ko.projectsAll));
      expect(add.dy, lessThan(all.dy));
    });

    // M6.0: 점 옆 숫자는 없애고 개수는 접근성 라벨·툴팁에만 둔다.
    testWidgets('프로젝트 줄: 상태 종류별 점(개수는 라벨에), 끝난 세션은 완료/실패, 툴팁은 전체 개수. 전체·미분류 줄에는 점 없음', (tester) async {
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
      expect(find.byKey(const ValueKey('dot-p1-working')), findsOneWidget);
      // 2026-12-02 B안: 대기는 점 대신 대기 수 배지.
      expect(find.byKey(const ValueKey('dot-p1-needsPermission')), findsNothing);
      expect(find.descendant(of: find.byKey(const ValueKey('waiting-p1')), matching: find.text('1')), findsOneWidget);
      expect(find.byKey(const ValueKey('dot-p1-done')), findsOneWidget);
      expect(find.byKey(const ValueKey('dot-p1-failed')), findsOneWidget);
      expect(find.byKey(const ValueKey('dot-p1-idle')), findsNothing);
      String label(String key) => tester.widget<Semantics>(find.byKey(ValueKey(key))).properties.label!;
      expect(label('dot-p1-working'), '${ko.status(Status.working)}: 2');
      expect(label('dot-p1-done'), '${ko.projectsDone}: 2');
      expect(find.descendant(of: find.byKey(const ValueKey('dot-p1-working')), matching: find.text('2')), findsNothing);
      expect(find.byKey(const ValueKey('dot-p2-working')), findsNothing);
      expect(find.byWidgetPredicate((w) => w is KeyedSubtree && '${w.key}'.contains('dot-all')), findsNothing);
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

    testWidgets('[⋯] "메인 폴더에서 시작": 메인 폴더 바로 시작 1건. [▶]는 새 worktree 쪽이다', (tester) async {
      final c = await pumpSidebar(tester);
      await openMenu(tester, 'p1');
      await tester.tap(find.text(ko.projectsMainFolderMenu));
      await tester.pumpAndSettle();
      expect(c.quickMain, ['p1']);
      expect(c.quick, isEmpty);
    });

    testWidgets('[⋯] "이전 대화 열기": 대화 고르기로 1건 시작', (tester) async {
      final c = await pumpSidebar(tester);
      await openMenu(tester, 'p1');
      await tester.tap(find.text(ko.projectsPastConversationMenu));
      await tester.pumpAndSettle();
      expect(c.pastConversation, ['p1']);
      expect(c.quickMain, isEmpty);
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

    testWidgets('바로 시작 오류는 프로젝트 목록 아래에 보인다', (tester) async {
      final c = await pumpSidebar(tester);
      c.sidebarError = ko.quickStartFailed('app', 'not a git repository');
      c.debugSet();
      await tester.pump();
      expect(find.text(ko.quickStartFailed('app', 'not a git repository')), findsOneWidget);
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

    // 폴더 선택 창 (DESIGN.md 8.1 M5.3 → 2026-12-01). 실제 Win32 창 대신 가짜를 끼운다.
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
    Future<FakeController> openNew(WidgetTester tester, {String id = 'p2', Palette palette = Palette.dark}) async {
      final c = await pumpSidebar(tester, palette: palette);
      await openMenu(tester, id);
      await tester.tap(find.text(ko.projectsNewSessionMenu));
      await tester.pumpAndSettle();
      expect(find.text(ko.newTitle), findsOneWidget);
      return c;
    }

    EditableText field(WidgetTester tester, String key) => tester.widget<EditableText>(
      find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(EditableText)),
    );

    testWidgets('그 프로젝트가 골라져 있고, 새 worktree 브랜치 기본값은 session-YYYYMMDD-HHMMSS(수정 가능)', (tester) async {
      final c = await openNew(tester);
      expect(find.byKey(const ValueKey('new-project-p2')), findsOneWidget);
      expect(field(tester, 'new-branch').controller.text, 'session-20261130-090507');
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

    testWidgets('브랜치를 비우면 보내지 않고 안내. 공백도 안 된다', (tester) async {
      final c = await openNew(tester);
      await tester.enterText(find.byKey(const ValueKey('new-branch')), '');
      await tester.tap(find.text(ko.newSubmit));
      await tester.pumpAndSettle();
      expect(find.text(ko.newBranchRequired), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('new-branch')), 'a b');
      await tester.tap(find.text(ko.newSubmit));
      await tester.pumpAndSettle();
      expect(find.text(ko.newBranchSpaces), findsOneWidget);
      expect(c.created, isEmpty);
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

    testWidgets('메인 폴더: 주의 문구, 브랜치 없이 보낸다. 새 worktree로 돌아오면 비운 브랜치를 다시 채운다', (tester) async {
      final c = await openNew(tester);
      await tester.enterText(find.byKey(const ValueKey('new-branch')), '');
      await tester.tap(find.text(ko.newLocMain));
      await tester.pumpAndSettle();
      expect(find.text(ko.newMainWarning), findsOneWidget);
      await tester.tap(find.text(ko.newLocNew));
      await tester.pumpAndSettle();
      expect(field(tester, 'new-branch').controller.text, 'session-20261130-090507');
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
