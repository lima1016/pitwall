// M5.4 대시보드 위젯: 보드/대시보드 전환, 웹과 같은 합계, 비용 안내, 돌아가기 칩, 다크·라이트·좁은 창에서 넘침 없음,
// 가독성 개편(축약, 프로젝트별 토큰 막대, 데이터 없음, 프로젝트 상세 펼침) (DESIGN.md 8.1 "M5.4 대시보드"),
// M6.0 목업 모양(머리줄, 스탯 타일 4개, 패널 제목 줄, 나란한 차트 패널, 눈금선) (8.1 "M6.0 UI 개편" 대시보드).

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
import 'package:pitwall_app/ui/common.dart' show Segmented;
import 'package:pitwall_app/ui/dashboard.dart' show CostNote;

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

String textOf(WidgetTester tester, String key) {
  final w = tester.widget<Text>(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(Text)).first);
  return w.data ?? w.textSpan!.toPlainText();
}

List<String> tooltipMessages(WidgetTester tester) =>
    [for (final t in tester.widgetList<Tooltip>(find.byType(Tooltip))) t.message ?? ''];

List<String?> barLabels(WidgetTester tester, Finder within) => tester
    .widgetList<Text>(find.descendant(of: within, matching: find.byKey(const ValueKey('bar-label'))))
    .map((t) => t.data)
    .toList();

void main() {
  testWidgets('상단 바 [보드 | 대시보드] 전환', (tester) async {
    final c = await pump(tester, setup: standard);
    expect(find.byKey(const ValueKey('view-board')), findsOneWidget);
    expect(find.byKey(const ValueKey('view-dashboard')), findsOneWidget);
    expect(find.text(ko.dashTitle), findsNothing);

    await openDashboard(tester);
    expect(c.view, AppView.dashboard);
    expect(find.text(ko.dashTitle), findsOneWidget);
    expect(c.fetched, unorderedEquals(['p1', 'p2']));

    await tester.tap(find.byKey(const ValueKey('view-board')));
    await tester.pumpAndSettle();
    expect(c.view, AppView.board);
    expect(find.text(ko.dashTitle), findsNothing);
    expect(find.text(ko.boardTitle), findsOneWidget);
  });

  testWidgets('연결되지 않았으면 전환 토글이 없다', (tester) async {
    await pump(tester, status: ConnectionStatus.serverDown);
    expect(find.byKey(const ValueKey('view-dashboard')), findsNothing);
  });

  testWidgets('웹과 같은 합계: 스탯 타일 4개(세션·토큰·나를 기다림·API 환산 비용)와 부제', (tester) async {
    await pump(tester, sessions: liveSessions, setup: standard);
    await openDashboard(tester);

    // 세션 5개: 작업 중 = working + starting, 완료 = idle + ended (failed는 어느 쪽도 아니다)
    expect(textOf(tester, 'summary-sessions'), '5');
    expect(find.text('${ko.countWorking} 2 · ${ko.countDone} 1'), findsOneWidget);
    // app 33,400 + 30 + 1 + 1, web 10 (thinking 제외). 입력 1,017 · 출력 2,025
    expect(textOf(tester, 'summary-tokens'), '33.4K');
    expect(tooltipMessages(tester), contains(ko.dashExactTokens('33,442')));
    expect(find.text('${ko.tokenInput} 1K · ${ko.tokenOutput} 2K'), findsOneWidget);
    // 나를 기다림 = 권한 요청 + 입력 대기
    expect(textOf(tester, 'summary-waiting'), '1');
    expect(
      find.text('${ko.status(Status.needsPermission)} 1 · ${ko.status(Status.needsInput)} 0'),
      findsOneWidget,
    );
    // 비용은 참고값: 타일 부제 + 설명 툴팁, 비용 열이 있는 두 패널 머리줄에 안내
    expect(textOf(tester, 'dashboard-total'), r'$15.50');
    expect(find.text(ko.dashApiCost), findsOneWidget);
    expect(find.text(ko.dashCostSub), findsOneWidget);
    expect(tooltipMessages(tester), contains(ko.costNoteTip));
    expect(find.text(ko.costNote), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('머리줄: 제목, "전체 기간 · 프로젝트 N개" 부제, [새로고침]. 기간 세그먼트는 없다(서버가 기간을 거르지 않는다)', (tester) async {
    await pump(tester, setup: standard);
    await openDashboard(tester);
    final head = find.byKey(const ValueKey('dash-head'));
    expect(find.descendant(of: head, matching: find.text(ko.dashTitle)), findsOneWidget);
    expect(find.descendant(of: head, matching: find.text(ko.dashRange(2))), findsOneWidget);
    expect(find.descendant(of: head, matching: find.text(ko.dashRefresh)), findsOneWidget);
    expect(find.descendant(of: head, matching: find.byType(Segmented<int>)), findsNothing);
    expect(tester.widget<Text>(find.text(ko.dashTitle)).style!.fontSize, 17);
  });

  testWidgets('스탯 타일: 목업처럼 큰 숫자(30px), 라벨 12px, 부제 11.5px', (tester) async {
    await pump(tester, sessions: liveSessions, setup: standard);
    await openDashboard(tester);
    for (final key in ['summary-sessions', 'summary-tokens', 'summary-waiting', 'dashboard-total']) {
      final t = tester.widget<Text>(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(Text)));
      expect(t.style!.fontSize, 30, reason: key);
    }
    expect(tester.widget<Text>(find.text(ko.dashTokensTile)).style!.fontSize, 12);
    expect(tester.widget<Text>(find.text(ko.dashCostSub)).style!.fontSize, 11.5);
  });

  testWidgets('넓으면 모델별(왼쪽, 더 넓게)과 프로젝트별(오른쪽) 패널이 나란히, 좁으면 프로젝트별이 위', (tester) async {
    await pump(tester, setup: standard);
    await openDashboard(tester);
    final model = find.byKey(const ValueKey('model-usage-panel'));
    final project = find.byKey(const ValueKey('project-token-chart'));
    expect(tester.getTopLeft(model).dy, tester.getTopLeft(project).dy);
    expect(tester.getTopLeft(model).dx, lessThan(tester.getTopLeft(project).dx));
    expect(tester.getSize(model).width, greaterThan(tester.getSize(project).width));
    // 두 패널 사이 16px
    expect(tester.getTopLeft(project).dx - tester.getTopRight(model).dx, closeTo(16, 0.01));

    tester.view.physicalSize = const Size(820, 640);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(project).dy, lessThan(tester.getTopLeft(model).dy));
    expect(tester.getTopLeft(project).dx, tester.getTopLeft(model).dx);
    expect(tester.takeException(), isNull);
  });

  testWidgets('패널: 제목 줄(12.5px) + 구분선 + 본문, 막대 칸에 25% 눈금선', (tester) async {
    await pump(tester, setup: standard);
    await openDashboard(tester);
    expect(tester.widget<Text>(find.text(ko.dashProjectTokens)).style!.fontSize, 12.5);
    final chart = find.byKey(const ValueKey('project-token-chart'));
    expect(find.descendant(of: chart, matching: find.byKey(const ValueKey('bar-grid'))), findsWidgets);
    // 참고값 안내는 제목 줄 오른쪽 끝 (패딩 16 + 테두리 1)
    final note = find.descendant(of: chart, matching: find.byType(CostNote));
    expect(tester.getRect(chart).right - tester.getRect(note).right, closeTo(17, 0.5));
  });

  testWidgets('프로젝트별 토큰: 쌓은 막대, 총 토큰 순, 끝에 축약 숫자, 범례 하나, 정확한 값 툴팁', (tester) async {
    await pump(
      tester,
      sessions: liveSessions,
      setup: (c) {
        // web이 목록에서 뒤지만 더 많이 썼다 → 먼저 나온다.
        c.results['p1'] = () => webUsage;
        c.results['p2'] = () => appUsage;
      },
    );
    await openDashboard(tester);
    final chart = find.byKey(const ValueKey('project-token-chart'));
    expect(chart, findsOneWidget);
    expect(barLabels(tester, chart), ['web', 'app']);
    final appRow = find.byKey(const ValueKey('token-row-p2'));
    expect(find.descendant(of: appRow, matching: find.byType(CustomPaint)), findsWidgets);
    expect(find.descendant(of: appRow, matching: find.text('33.4K')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('token-row-p1')), matching: find.text('10')), findsOneWidget);
    // 비용은 같은 줄 끝에 보조로
    expect(find.descendant(of: appRow, matching: find.text(r'$12.50')), findsOneWidget);

    // 범례 하나: 네 종류 + 전체 합계 축약
    final legend = find.descendant(of: chart, matching: find.byKey(const ValueKey('token-legend')));
    expect(legend, findsOneWidget);
    for (final kind in [ko.tokenInput, ko.tokenOutput, ko.tokenCacheRead, ko.tokenCacheWrite]) {
      expect(find.descendant(of: legend, matching: find.text(kind)), findsOneWidget);
    }
    expect(find.descendant(of: legend, matching: find.text('30K')), findsOneWidget);

    // 줄 툴팁에 정확한 값
    final tips = tooltipMessages(tester);
    expect(tips.any((m) => m.contains('캐시 읽기 30,000') && m.contains('합계 33,432')), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('모델별 사용량: 같은 쌓은 막대, 프로젝트를 가로질러 합친 토큰과 비용', (tester) async {
    await pump(tester, setup: standard);
    await openDashboard(tester);
    final models = find.byKey(const ValueKey('model-token-chart'));
    expect(barLabels(tester, models).first, 'claude-opus-4');
    // opus = 1000+2000+30000+400
    expect(find.descendant(of: models, matching: find.text('33.4K')), findsOneWidget);
    // sonnet 비용 1.5 + 3
    expect(find.descendant(of: models, matching: find.text(r'$4.50')), findsOneWidget);
  });

  testWidgets('못 읽거나 비어 있는 프로젝트는 조용히 "데이터 없음"', (tester) async {
    await pump(
      tester,
      setup: (c) {
        c.results['p1'] = () => throw const ApiException(422, 'git failed');
        c.results['p2'] = () => const ProjectUsage(totalCostUsd: 0, byModel: [], sessions: []);
      },
    );
    await openDashboard(tester);
    final chart = find.byKey(const ValueKey('project-token-chart'));
    expect(find.descendant(of: chart, matching: find.text(ko.dashNoData)), findsNWidgets(2));
    // 빨간 오류 문구는 화면에 없고 툴팁으로만
    expect(find.text(ko.dashFailed('git failed')), findsNothing);
    expect(tooltipMessages(tester), contains(ko.dashFailed('git failed')));
    expect(find.text(ko.dashPartial), findsOneWidget);
    expect(find.byKey(const ValueKey('model-usage-panel')), findsNothing);
    expect(textOf(tester, 'summary-tokens'), '0');

    // 상세를 펼쳐도 데이터 없음
    await tester.tap(find.byKey(const ValueKey('project-toggle-p2')));
    await tester.pumpAndSettle();
    final webPanel = find.byKey(const ValueKey('project-panel-p2'));
    expect(find.descendant(of: webPanel, matching: find.text(ko.dashNoData)), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('응답이 오기 전에는 줄마다 불러오는 중', (tester) async {
    await pump(tester);
    await openDashboard(tester);
    final chart = find.byKey(const ValueKey('project-token-chart'));
    expect(find.descendant(of: chart, matching: find.text(ko.dashLoading)), findsNWidgets(2));
  });

  testWidgets('[새로고침]은 다시 부른다', (tester) async {
    final c = await pump(tester, setup: standard);
    await openDashboard(tester);
    expect(c.fetched, hasLength(2));
    await tester.tap(find.text(ko.dashRefresh));
    await tester.pumpAndSettle();
    expect(c.fetched, hasLength(4));
  });

  testWidgets('다시 연결되면(끊긴 동안 실패했을 수 있다) 프로젝트 목록이 같아도 다시 부른다', (tester) async {
    final c = await pump(tester, setup: standard);
    await openDashboard(tester);
    expect(c.fetched, hasLength(2));
    c.debugSet(status: ConnectionStatus.reconnecting);
    await tester.pumpAndSettle();
    expect(c.fetched, hasLength(2), reason: '끊긴 동안은 부르지 않는다');
    c.debugSet(status: ConnectionStatus.open);
    await tester.pumpAndSettle();
    expect(c.fetched, hasLength(4));
    // 연결 상태가 그대로인 다른 변화에는 다시 부르지 않는다.
    c.setBoardList(true);
    await tester.pumpAndSettle();
    expect(c.fetched, hasLength(4));
  });

  testWidgets('프로젝트 상세: 접혀 있으면 표가 없고, 펼치면 정확한 토큰과 모든 모델', (tester) async {
    await pump(tester, sessions: liveSessions, setup: standard);
    await openDashboard(tester);
    final appPanel = find.byKey(const ValueKey('project-panel-p1'));
    expect(appPanel, findsOneWidget);
    // 접힌 줄: 축약 총 토큰
    expect(find.descendant(of: appPanel, matching: find.text('33.4K')), findsOneWidget);
    expect(find.byKey(const ValueKey('model-detail-table')), findsNothing);

    final toggle = find.byKey(const ValueKey('project-toggle-p1'));
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(toggle),
      matchesSemantics(
        isButton: true,
        hasExpandedState: true,
        isExpanded: true,
        hasTapAction: true,
        label: 'app, ${ko.countWaiting} 1, ${ko.countWorking} 1, ${ko.countDone} 1, ${ko.dashTotalTokenTile} 33,432',
      ),
    );
    final table = find.descendant(of: appPanel, matching: find.byKey(const ValueKey('model-detail-table')));
    expect(table, findsOneWidget);
    expect(find.descendant(of: table, matching: find.text('claude-x')), findsOneWidget);
    expect(find.descendant(of: table, matching: find.text('30,000')), findsOneWidget);
    expect(find.descendant(of: table, matching: find.text(r'$10.25')), findsOneWidget);
    // 정확한 토큰 네 종류 (프로젝트 합계)
    expect(find.descendant(of: appPanel, matching: find.text('1,012')), findsOneWidget);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('model-detail-table')), findsNothing);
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
    expect(find.byKey(ValueKey('focus-tab-${s.key}')), findsOneWidget);

    await openDashboard(tester);
    expect(find.text(ko.dashTitle), findsOneWidget);
    expect(find.byKey(ValueKey('focus-tab-${s.key}')), findsNothing);
    final chip = find.byKey(const ValueKey('resume-chip'));
    expect(chip, findsOneWidget);
    expect(find.descendant(of: chip, matching: find.text(ko.resume(s.name))), findsOneWidget);

    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(c.view, AppView.board);
    expect(find.byKey(ValueKey('focus-tab-${s.key}')), findsOneWidget);
    expect(find.byKey(const ValueKey('resume-chip')), findsNothing);
  });

  testWidgets('범위를 고르거나 세션을 열면 보드로 돌아간다', (tester) async {
    final s = session('s1');
    final c = await pump(tester, sessions: [s], setup: standard);
    await openDashboard(tester);
    c.setFilter(const ProjectFilter('p1'));
    await tester.pumpAndSettle();
    expect(c.view, AppView.board);
    expect(find.text(ko.dashTitle), findsNothing);

    c.setView(AppView.dashboard);
    c.openSession(s);
    await tester.pumpAndSettle();
    expect(c.view, AppView.board);
    expect(find.byKey(ValueKey('focus-tab-${s.key}')), findsOneWidget);
  });

  for (final theme in [ThemeChoice.dark, ThemeChoice.light]) {
    for (final size in [const Size(1400, 900), const Size(820, 640), const Size(640, 480)]) {
      testWidgets('${theme.name} ${size.width.toInt()}px: 넘침·오류 없이 그린다', (tester) async {
        await pump(tester, sessions: liveSessions, theme: theme, size: size, setup: standard);
        await openDashboard(tester);
        expect(find.byKey(const ValueKey('project-token-chart')), findsOneWidget);
        final toggle = find.byKey(const ValueKey('project-toggle-p1'));
        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('model-detail-table')), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('640px 창: 상단 바(보기 세그먼트 + 긴 이름의 돌아가기 칩)가 넘치지 않는다', (tester) async {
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
    // 세그먼트가 아이콘만이 되는지는 글자 폭으로 정한다(top_bar_test.dart). 여기서는 넘침만 본다.
    expect(find.byKey(const ValueKey('view-board')), findsOneWidget);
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
    expect(find.text(ko.dashEmptyTitle), findsOneWidget);
    expect(c.fetched, isEmpty);
  });
}
