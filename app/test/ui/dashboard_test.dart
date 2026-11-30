// M5.4 대시보드 위젯: 보드/대시보드 전환, 웹과 같은 숫자, 비용 안내, 자세히 보기, 돌아가기 칩,
// 다크·라이트·좁은 창에서 넘침 없음 (DESIGN.md 8.1 "M5.4 대시보드").

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/api/usage.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/main.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/board_state.dart';

/// 네트워크 없이 사용량을 돌려주는 컨트롤러. 쓰기 동작은 없다.
class DashController extends BoardController {
  DashController() : super(loadRuntime: () => const RuntimeMissing());

  /// 프로젝트 id → 결과. 없으면 끝나지 않는 요청(불러오는 중).
  final results = <String, FutureOr<ProjectUsage> Function()>{};
  final fetched = <String>[];

  @override
  Future<ProjectUsage> fetchUsage(String projectId) {
    fetched.add(projectId);
    final r = results[projectId];
    if (r == null) return Completer<ProjectUsage>().future;
    return Future(r);
  }
}

Session session(String id, {String? project = 'p1', Status status = Status.working, String? tag}) => Session(
  id: id,
  projectId: project,
  workspace: r'C:\git\app',
  branch: 'feat/x',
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

ModelUsage model(String name, double cost, {int i = 0, int o = 0, int cr = 0, int cw = 0}) => ModelUsage(
  model: name,
  inputTokens: i,
  outputTokens: o,
  thinkingTokens: 999,
  cacheReadTokens: cr,
  cacheCreationTokens: cw,
  costUsd: cost,
);

final appUsage = ProjectUsage(
  totalCostUsd: 12.5,
  byModel: [
    model('claude-opus-4', 10.25, i: 1000, o: 2000, cr: 30000, cw: 400),
    model('claude-sonnet-4', 1.5, i: 10, o: 20),
    model('claude-haiku-4', 0.5, i: 1),
    model('claude-x', 0.25, i: 1),
  ],
  sessions: const [],
);
final webUsage = ProjectUsage(
  totalCostUsd: 3,
  byModel: [model('claude-sonnet-4', 3, i: 5, o: 5)],
  sessions: const [],
);

Future<DashController> pump(
  WidgetTester tester, {
  List<Session> sessions = const [],
  ConnectionStatus status = ConnectionStatus.open,
  ThemeChoice theme = ThemeChoice.dark,
  Size size = const Size(1400, 900),
  void Function(DashController c)? setup,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final c = DashController();
  addTearDown(c.dispose);
  c.board.replace(projects, sessions);
  c.debugSet(status: status);
  setup?.call(c);
  final t = ThemeController(SettingsStore(null));
  await t.setChoice(theme);
  await tester.pumpWidget(PitwallApp(controller: c, theme: t));
  return c;
}

Future<void> openDashboard(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('view-dashboard')));
  await tester.pumpAndSettle();
}

final liveSessions = [
  session('s1', status: Status.needsPermission),
  session('s2', status: Status.working),
  session('s3', status: Status.starting, project: 'p2'),
  session('s4', status: Status.idle),
  session('s5', status: Status.failed),
];

void standard(DashController c) {
  c.results['p1'] = () => appUsage;
  c.results['p2'] = () => webUsage;
}

void main() {
  testWidgets('상단 바 [보드 | 대시보드] 전환', (tester) async {
    final c = await pump(tester, setup: standard);
    expect(find.byKey(const ValueKey('view-board')), findsOneWidget);
    expect(find.byKey(const ValueKey('view-dashboard')), findsOneWidget);
    expect(find.text(Ko.dashTitle), findsNothing);

    await openDashboard(tester);
    expect(c.view, AppView.dashboard);
    expect(find.text(Ko.dashTitle), findsOneWidget);
    expect(c.fetched, unorderedEquals(['p1', 'p2']));

    await tester.tap(find.byKey(const ValueKey('view-board')));
    await tester.pumpAndSettle();
    expect(c.view, AppView.board);
    expect(find.text(Ko.dashTitle), findsNothing);
    expect(find.text(Ko.boardTitle), findsOneWidget);
  });

  testWidgets('연결되지 않았으면 전환 토글이 없다', (tester) async {
    await pump(tester, status: ConnectionStatus.serverDown);
    expect(find.byKey(const ValueKey('view-dashboard')), findsNothing);
  });

  testWidgets('웹과 같은 숫자: 총 비용, 상태별 수, 토큰 합계, 프로젝트별 비용', (tester) async {
    await pump(tester, sessions: liveSessions, setup: standard);
    await openDashboard(tester);

    String textOf(String key) {
      final w = tester.widget(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(Text)).first);
      return (w as Text).data ?? (w).textSpan!.toPlainText();
    }

    expect(textOf('dashboard-total'), r'$15.50');
    expect(textOf('summary-waiting'), '1');
    expect(textOf('summary-working'), '2');
    expect(textOf('summary-done'), '1');
    expect(textOf('tokens-input'), '1,017');
    expect(textOf('tokens-output'), '2,025');
    expect(textOf('tokens-cache-read'), '30,000');
    expect(textOf('tokens-cache-write'), '400');

    // 비용 옆 안내 (총 비용, 모델별 비용 그래프, 프로젝트별 비용, 프로젝트 패널 모델별 비용 ×2)
    expect(find.text(Ko.costNote), findsNWidgets(5));

    // 프로젝트별 비용: 큰 순
    final costPanel = find.byKey(const ValueKey('project-cost-chart'));
    final labels = tester
        .widgetList<Text>(find.descendant(of: costPanel, matching: find.byKey(const ValueKey('bar-label'))))
        .map((t) => t.data)
        .toList();
    expect(labels, ['app', 'web']);
    expect(find.descendant(of: costPanel, matching: find.text(r'$12.50')), findsOneWidget);
    expect(find.descendant(of: costPanel, matching: find.text(r'$3.00')), findsOneWidget);

    // 모델별 비용: 프로젝트를 가로질러 합친다 (sonnet 1.5 + 3)
    final modelCost = find.byKey(const ValueKey('model-cost-chart'));
    expect(find.descendant(of: modelCost, matching: find.text(r'$4.50')), findsOneWidget);
    // 모델별 토큰: opus = 1000+2000+30000+400 (thinking 제외)
    final modelTokens = find.byKey(const ValueKey('model-token-chart'));
    expect(find.descendant(of: modelTokens, matching: find.text('33,400')), findsOneWidget);

    // 프로젝트 패널: 상위 3개 + 외 1개, 상태 미니 타일
    final appPanel = find.byKey(const ValueKey('project-panel-p1'));
    expect(find.descendant(of: appPanel, matching: find.text(Ko.dashMoreModels(1))), findsOneWidget);
    expect(find.descendant(of: appPanel, matching: find.text('claude-x')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('불러오는 중, 실패한 프로젝트, 사용량 없음', (tester) async {
    await pump(
      tester,
      setup: (c) {
        c.results['p1'] = () => throw const ApiException(422, 'git failed');
        c.results['p2'] = () => const ProjectUsage(totalCostUsd: 0, byModel: [], sessions: []);
      },
    );
    await openDashboard(tester);
    expect(find.text(Ko.dashPartial), findsOneWidget);
    expect(find.text(Ko.dashFailed('git failed')), findsOneWidget);
    expect(find.text(Ko.dashNoUsage), findsOneWidget);
    expect(find.byKey(const ValueKey('model-usage-panel')), findsNothing);
  });

  testWidgets('응답이 오기 전에는 패널마다 불러오는 중', (tester) async {
    await pump(tester);
    await openDashboard(tester);
    expect(find.text(Ko.dashLoading), findsNWidgets(2));
  });

  testWidgets('[새로고침]은 다시 부른다', (tester) async {
    final c = await pump(tester, setup: standard);
    await openDashboard(tester);
    expect(c.fetched, hasLength(2));
    await tester.tap(find.text(Ko.dashRefresh));
    await tester.pumpAndSettle();
    expect(c.fetched, hasLength(4));
  });

  testWidgets('모델별 자세히 보기: 접혀 있으면 표가 없고, 펼치면 모든 모델', (tester) async {
    await pump(tester, setup: standard);
    await openDashboard(tester);
    final appPanel = find.byKey(const ValueKey('project-panel-p1'));
    final toggle = find.descendant(of: appPanel, matching: find.text(Ko.dashModelDetails));
    expect(find.byKey(const ValueKey('model-detail-table')), findsNothing);
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    final table = find.descendant(of: appPanel, matching: find.byKey(const ValueKey('model-detail-table')));
    expect(table, findsOneWidget);
    expect(find.descendant(of: table, matching: find.text('claude-x')), findsOneWidget);
    expect(find.descendant(of: table, matching: find.text('30,000')), findsOneWidget);
    expect(find.descendant(of: table, matching: find.text(r'$10.25')), findsOneWidget);
  });

  testWidgets('돌아가기 칩: 크게 보기 중 대시보드에 오면 보이고, 누르면 그 세션 크게 보기', (tester) async {
    final s = session('abcdef1234', status: Status.idle);
    final c = await pump(tester, sessions: [s], setup: standard);
    await openDashboard(tester);
    expect(find.byKey(const ValueKey('resume-chip')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('view-board')));
    await tester.pumpAndSettle();
    c.openSession(s);
    await tester.pumpAndSettle();
    expect(find.text(Ko.detailBack), findsOneWidget);

    await openDashboard(tester);
    expect(find.text(Ko.dashTitle), findsOneWidget);
    expect(find.text(Ko.detailBack), findsNothing);
    final chip = find.byKey(const ValueKey('resume-chip'));
    expect(chip, findsOneWidget);
    expect(find.descendant(of: chip, matching: find.text(Ko.resume(s.name))), findsOneWidget);

    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(c.view, AppView.board);
    expect(find.text(Ko.detailBack), findsOneWidget);
    expect(find.byKey(const ValueKey('resume-chip')), findsNothing);
  });

  testWidgets('범위를 고르거나 세션을 열면 보드로 돌아간다', (tester) async {
    final s = session('s1');
    final c = await pump(tester, sessions: [s], setup: standard);
    await openDashboard(tester);
    c.setFilter(const ProjectFilter('p1'));
    await tester.pumpAndSettle();
    expect(c.view, AppView.board);
    expect(find.text(Ko.dashTitle), findsNothing);

    c.setView(AppView.dashboard);
    c.openSession(s);
    await tester.pumpAndSettle();
    expect(c.view, AppView.board);
    expect(find.text(Ko.detailBack), findsOneWidget);
  });

  for (final theme in [ThemeChoice.dark, ThemeChoice.light]) {
    for (final size in [const Size(1400, 900), const Size(820, 640)]) {
      testWidgets('${theme.name} ${size.width.toInt()}px: 넘침·오류 없이 그린다', (tester) async {
        await pump(tester, sessions: liveSessions, theme: theme, size: size, setup: standard);
        await openDashboard(tester);
        final appPanel = find.byKey(const ValueKey('project-panel-p1'));
        final toggle = find.descendant(of: appPanel, matching: find.text(Ko.dashModelDetails));
        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('640px 창: 상단 바(전환 토글 아이콘만 + 긴 이름의 돌아가기 칩)가 넘치지 않는다', (tester) async {
    final s = Session(
      id: 'a' * 40,
      projectId: 'p1',
      workspace: 'C:\\git\\${'very-long-worktree-name-' * 6}',
      branch: null,
      origin: const ObservedOrigin(),
      status: Status.idle,
      currentActivity: null,
      lastPrompt: null,
      pending: null,
      stale: false,
      startedAt: null,
      updatedAt: null,
    );
    final c = await pump(tester, sessions: [s], setup: standard);
    c.openSession(s);
    await tester.pumpAndSettle();
    await openDashboard(tester);
    // 크게 보기 머리줄은 이 폭에서 이미 좁다(이번 범위 밖). 대시보드에 온 뒤 창을 줄인다.
    tester.view.physicalSize = const Size(640, 480);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('resume-chip')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('view-board')), matching: find.text(Ko.viewBoard)), findsNothing);
    expect(tester.takeException(), isNull);

    // 보드 화면도 이 폭에서 넘치지 않는다.
    c.closeSession();
    c.setView(AppView.board);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('프로젝트가 없으면 빈 상태', (tester) async {
    final c = DashController();
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    c.board.replace(const [], const []);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pumpWidget(PitwallApp(controller: c, theme: ThemeController(SettingsStore(null))));
    await openDashboard(tester);
    expect(find.text(Ko.dashEmptyTitle), findsOneWidget);
    expect(c.fetched, isEmpty);
  });
}
