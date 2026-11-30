import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/main.dart';
import 'package:pitwall_app/state/board_controller.dart';

/// 네트워크 없이 상태만 바꿔 끼우는 컨트롤러. 다시 시도 횟수를 센다.
class FakeController extends BoardController {
  FakeController() : super(loadRuntime: () => const RuntimeMissing());
  int retries = 0;

  @override
  void retry() => retries++;
}

Session session(
  String id, {
  String? project = 'p1',
  Status status = Status.working,
  String? branch = 'feat/x',
  String? activity,
  String? prompt,
  PendingRequest? pending,
  String? tag,
  bool stale = false,
  String workspace = r'C:\git\app',
}) => Session(
  id: id,
  projectId: project,
  workspace: workspace,
  branch: branch,
  origin: tag == null ? const ObservedOrigin() : OwnedOrigin(tag),
  status: status,
  currentActivity: activity,
  lastPrompt: prompt,
  pending: pending,
  stale: stale,
  startedAt: null,
  updatedAt: null,
);

const projects = [
  ProjectSummary(id: 'p1', name: 'app', path: r'C:\git\app', sessionCount: 0, waitingCount: 0),
  ProjectSummary(id: 'p2', name: 'web', path: r'C:\git\web', sessionCount: 0, waitingCount: 0),
];

Future<FakeController> pumpApp(
  WidgetTester tester, {
  ConnectionStatus status = ConnectionStatus.open,
  DownReason? reason,
  List<Session> sessions = const [],
}) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final c = FakeController();
  addTearDown(c.dispose);
  c.board.replace(projects, sessions);
  c.debugSet(status: status, reason: reason);
  await tester.pumpWidget(PitwallApp(controller: c));
  return c;
}

void main() {
  testWidgets('서버가 없으면 안내와 [다시 시도]', (tester) async {
    final c = await pumpApp(tester, status: ConnectionStatus.serverDown, reason: DownReason.noRuntime);
    expect(find.text(Ko.serverDownTitle), findsOneWidget);
    expect(find.text(Ko.reasonNoRuntime), findsOneWidget);
    await tester.tap(find.text(Ko.retry));
    expect(c.retries, 1);
  });

  testWidgets('카드: 이름, 프로젝트, 브랜치, 상태, 현재 활동, 마지막 지시', (tester) async {
    await pumpApp(
      tester,
      sessions: [
        session('abcdef1234', status: Status.needsPermission, activity: 'Bash: cargo test', prompt: '테스트 돌려줘',
            pending: const PermissionPending(requestId: 'r1', toolName: 'Bash', summary: 'Bash: rm -rf x')),
      ],
    );
    expect(find.text('app · abcdef12'), findsOneWidget);
    expect(find.text('feat/x'), findsOneWidget);
    expect(find.text(Ko.status(Status.needsPermission)), findsOneWidget);
    expect(find.text('Bash: cargo test'), findsOneWidget);
    expect(find.text('테스트 돌려줘'), findsOneWidget);
    expect(find.text('Bash: rm -rf x'), findsOneWidget);
    // 읽기 전용: 승인 버튼이 없다.
    expect(find.text('허용'), findsNothing);
    expect(find.text('거부'), findsNothing);
  });

  testWidgets('브랜치 없음, 미분류, 모르는 상태, stale', (tester) async {
    await pumpApp(
      tester,
      sessions: [session('zzzz9999', project: null, branch: null, status: Status.unknown, stale: true)],
    );
    expect(find.text(Ko.cardNoBranch), findsOneWidget);
    expect(find.text(Ko.status(Status.unknown)), findsOneWidget);
    expect(find.text(Ko.cardStale), findsOneWidget);
    // 사이드바와 카드 두 곳에 "미분류"
    expect(find.text(Ko.projectsUnclassified), findsNWidgets(2));
  });

  testWidgets('사이드바: 연결 상태, 프로젝트, 누르면 거른다', (tester) async {
    await pumpApp(
      tester,
      sessions: [session('aaaa1111'), session('bbbb2222', project: 'p2', workspace: r'C:\git\web')],
    );
    expect(find.text(Ko.connOpen), findsOneWidget);
    expect(find.text(Ko.projectsAll), findsOneWidget);
    expect(find.text('web · bbbb2222'), findsOneWidget);
    expect(find.text('app · aaaa1111'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('project-p2')));
    await tester.pump();
    expect(find.text('app · aaaa1111'), findsNothing);
    expect(find.text('web · bbbb2222'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('project-all')));
    await tester.pump();
    expect(find.text('app · aaaa1111'), findsOneWidget);
  });

  testWidgets('끊기면 보드는 남고 "다시 연결 중" 표시', (tester) async {
    await pumpApp(tester, status: ConnectionStatus.reconnecting, sessions: [session('aaaa1111')]);
    expect(find.text(Ko.connReconnecting), findsOneWidget);
    expect(find.text('app · aaaa1111'), findsOneWidget);
  });

  testWidgets('좁은 창과 긴 값에서도 넘치지 않는다', (tester) async {
    final long = 'x' * 300;
    await pumpApp(
      tester,
      sessions: [
        for (var i = 0; i < 12; i++)
          session('s${i}abcdefgh', branch: long, activity: long, prompt: long, status: Status.values[i % Status.values.length],
              pending: const InputPending('질문이 아주 길게 이어집니다 질문이 아주 길게 이어집니다 질문이 아주 길게 이어집니다')),
      ],
    );
    tester.view.physicalSize = const Size(640, 480);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('빈 보드', (tester) async {
    await pumpApp(tester);
    expect(find.text(Ko.boardEmptyTitle), findsOneWidget);
  });

  testWidgets('카드를 누르면 상세 자리표시, [전체 보기]로 돌아온다. owned는 id가 바뀌어도 유지', (tester) async {
    final c = await pumpApp(tester, sessions: [session('tag-1', tag: 'tag-1')]);
    await tester.tap(find.text('app · tag-1'));
    await tester.pump();
    expect(find.text(Ko.detailTerminalLater), findsOneWidget);

    // 첫 hook으로 id가 바뀐다: removed(옛 id) → upserted(새 id)
    c.board.apply(const SessionRemoved('tag-1'));
    c.debugSet();
    await tester.pump();
    expect(find.text(Ko.detailTerminalLater), findsOneWidget, reason: '틈에 화면이 닫히지 않는다');
    c.board.apply(SessionUpserted(session('claude-12345', tag: 'tag-1', status: Status.idle)));
    c.debugSet();
    await tester.pump();
    expect(find.text('app · claude-1'), findsOneWidget);
    expect(find.text(Ko.status(Status.idle)), findsOneWidget);

    await tester.tap(find.text(Ko.detailBack));
    await tester.pump();
    expect(find.text(Ko.detailTerminalLater), findsNothing);
    expect(find.text('app · claude-1'), findsOneWidget);
  });
}
