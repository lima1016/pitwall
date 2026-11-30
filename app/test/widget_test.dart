import 'dart:ui' show AppExitResponse;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/main.dart';
import 'package:pitwall_app/server/supervisor.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/sidebar.dart';
import 'package:xterm/xterm.dart' show TerminalView;

/// 네트워크 없이 상태만 바꿔 끼우는 컨트롤러. 쓰기 동작은 세기만 한다.
class FakeController extends BoardController {
  FakeController() : super(loadRuntime: () => const RuntimeMissing());
  int retries = 0;
  final answers = <(String, Decision, String?)>[];
  final stops = <String>[];
  final dismissals = <String>[];

  @override
  void retry() => retries++;

  @override
  Future<void> answerPermission(Session s, Decision decision, {String? message}) async =>
      answers.add((s.key, decision, message));

  @override
  Future<void> stopSession(Session s) async => stops.add(s.key);

  @override
  Future<void> dismissSession(Session s) async => dismissals.add(s.key);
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

const answerable = PermissionPending(requestId: 'r1', toolName: 'Bash', summary: 'Bash: rm -rf x');

Future<FakeController> pumpApp(
  WidgetTester tester, {
  ConnectionStatus status = ConnectionStatus.open,
  DownReason? reason,
  List<Session> sessions = const [],
  ThemeController? theme,
  ServerSupervisor? supervisor,
}) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final c = FakeController();
  addTearDown(c.dispose);
  c.board.replace(projects, sessions);
  c.debugSet(status: status, reason: reason);
  await tester.pumpWidget(
    PitwallApp(controller: c, theme: theme ?? ThemeController(SettingsStore(null)), supervisor: supervisor),
  );
  return c;
}

/// 단계만 바꿔 끼우는 supervisor. 창 X는 ask에 살아 있는 세션 수를 넘기고 고른 값을 기록한다.
class FakeSupervisor extends ServerSupervisor {
  LaunchPhase fakePhase = LaunchPhase.starting;
  final choices = <ExitChoice>[];

  @override
  LaunchPhase get phase => fakePhase;

  void set(LaunchPhase p) {
    fakePhase = p;
    notifyListeners();
  }

  @override
  Future<bool> handleExit(Future<ExitChoice> Function(int liveOwned) ask) async {
    final c = await ask(1);
    choices.add(c);
    return c != ExitChoice.cancel;
  }
}

Palette paletteOf(WidgetTester tester) => Theme.of(tester.element(find.byType(Sidebar))).extension<Palette>()!;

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
        session('abcdef1234', status: Status.idle, activity: 'Bash: cargo test', prompt: '테스트 돌려줘'),
      ],
    );
    expect(find.text('app · abcdef12'), findsOneWidget);
    expect(find.text('feat/x'), findsOneWidget);
    expect(find.text(Ko.status(Status.idle)), findsOneWidget);
    expect(find.text('Bash: cargo test'), findsOneWidget);
    expect(find.text('테스트 돌려줘'), findsOneWidget);
  });

  testWidgets('답할 수 있는 권한 요청: 카드에 [허용] [거부]. 누르기 전엔 0건, 누르면 정확히 1건', (tester) async {
    final c = await pumpApp(tester, sessions: [session('abcdef1234', status: Status.needsPermission, pending: answerable)]);
    expect(find.text('Bash: rm -rf x'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(c.answers, isEmpty);
    await tester.tap(find.text(Ko.permAllow));
    await tester.pump();
    expect(c.answers, [('abcdef1234', Decision.allow, null)]);
    expect(find.text(Ko.detailBack), findsNothing, reason: '카드 안 버튼은 크게 보기를 열지 않는다');
  });

  testWidgets('답할 수 없는 권한 요청: 버튼 없이 안내 (observed는 IDE, owned는 터미널)', (tester) async {
    const gone = PermissionPending(requestId: null, toolName: 'Bash', summary: 'Bash: ls');
    await pumpApp(
      tester,
      sessions: [
        session('obs11111', status: Status.needsPermission, pending: gone),
        session('own11111', status: Status.needsPermission, pending: gone, tag: 'own11111'),
      ],
    );
    expect(find.text(Ko.permAllow), findsNothing);
    expect(find.text(Ko.answerInIde), findsOneWidget);
    expect(find.text(Ko.answerInTerminal), findsOneWidget);
  });

  testWidgets('끝난 세션 카드에만 [×]. 누르면 지우기 1건', (tester) async {
    final c = await pumpApp(tester, sessions: [session('done1111', status: Status.ended), session('live1111')]);
    expect(find.byTooltip(Ko.sessionDismiss), findsOneWidget);
    await tester.tap(find.byTooltip(Ko.sessionDismiss));
    await tester.pump();
    expect(c.dismissals, ['done1111']);
  });

  testWidgets('브랜치 없음, 미분류, 모르는 상태, stale', (tester) async {
    await pumpApp(
      tester,
      sessions: [session('zzzz9999', project: null, branch: null, status: Status.unknown, stale: true)],
    );
    expect(find.text(Ko.cardNoBranch), findsOneWidget);
    expect(find.text(Ko.status(Status.unknown)), findsOneWidget);
    expect(find.text(Ko.cardStale), findsOneWidget);
    expect(find.text(Ko.projectsUnclassified), findsNWidgets(2));
  });

  testWidgets('사이드바: 연결 상태, 프로젝트, 누르면 거른다', (tester) async {
    await pumpApp(
      tester,
      sessions: [session('aaaa1111'), session('bbbb2222', project: 'p2', workspace: r'C:\git\web')],
    );
    expect(find.text(Ko.connOpen), findsOneWidget);
    expect(find.text(Ko.projectsAll), findsOneWidget);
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
          session('s${i}abcdefgh', branch: long, activity: long, prompt: long,
              status: Status.values[i % Status.values.length],
              pending: i.isEven ? answerable : const InputPending('질문이 아주 길게 이어집니다 질문이 아주 길게 이어집니다')),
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

  group('크게 보기', () {
    testWidgets('owned 세션: 터미널. id가 바뀌어도 유지, [전체 보기]로 돌아온다', (tester) async {
      final c = await pumpApp(tester, sessions: [session('tag-1', tag: 'tag-1')]);
      await tester.tap(find.text('app · tag-1'));
      await tester.pump();
      expect(find.byType(TerminalView), findsOneWidget);
      expect(find.text(Ko.sessionStop), findsOneWidget);

      c.board.apply(const SessionRemoved('tag-1'));
      c.debugSet();
      await tester.pump();
      expect(find.byType(TerminalView), findsOneWidget, reason: '틈에 화면이 닫히지 않는다');
      c.board.apply(SessionUpserted(session('claude-12345', tag: 'tag-1', status: Status.idle)));
      c.debugSet();
      await tester.pump();
      expect(find.text('app · claude-1'), findsOneWidget);

      await tester.tap(find.text(Ko.detailBack));
      await tester.pump();
      expect(find.byType(TerminalView), findsNothing);
    });

    testWidgets('끝난 owned 세션: 읽기 전용 안내, 중지 버튼 없음', (tester) async {
      await pumpApp(tester, sessions: [session('tag-2', tag: 'tag-2', status: Status.stopped)]);
      await tester.tap(find.text('app · tag-2'));
      await tester.pump();
      expect(find.text(Ko.focusFinished), findsOneWidget);
      expect(find.byType(TerminalView), findsOneWidget);
      expect(find.text(Ko.sessionStop), findsNothing);
    });

    testWidgets('observed 세션: IDE 안내, 현재 활동, 마지막 지시, 입력 대기 메시지. 터미널 없음', (tester) async {
      await pumpApp(tester, sessions: [
        session('obs22222', status: Status.needsInput, activity: 'Read: a.rs', prompt: '고쳐줘',
            pending: const InputPending('어느 파일인가요?')),
      ]);
      await tester.tap(find.text('app · obs22222'));
      await tester.pump();
      expect(find.byType(TerminalView), findsNothing);
      expect(find.text(Ko.focusObserved), findsOneWidget);
      expect(find.text(Ko.answerInIde), findsOneWidget);
      expect(find.text('Read: a.rs'), findsOneWidget);
      expect(find.text('고쳐줘'), findsOneWidget);
      expect(find.text('어느 파일인가요?'), findsOneWidget);
    });

    testWidgets('권한 요청: 크게 보기에도 [허용] [거부]. [거부] → 사유 → 보내기 1건', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obs33333', status: Status.needsPermission, pending: answerable)]);
      await tester.tap(find.text('app · obs33333'));
      await tester.pump();
      expect(c.answers, isEmpty);
      await tester.tap(find.text(Ko.permDeny));
      await tester.pump();
      await tester.enterText(find.byType(TextField), '안 돼요');
      await tester.tap(find.text(Ko.permDenySubmit));
      await tester.pump();
      expect(c.answers, [('obs33333', Decision.deny, '안 돼요')]);
    });

    testWidgets('[세션 중지]는 확인창에서 [중지]를 눌러야 1건, [취소]면 0건', (tester) async {
      final c = await pumpApp(tester, sessions: [session('tag-3', tag: 'tag-3')]);
      await tester.tap(find.text('app · tag-3'));
      await tester.pump();
      await tester.tap(find.text(Ko.sessionStop));
      await tester.pumpAndSettle();
      expect(find.text(Ko.stopConfirm('app · tag-3')), findsOneWidget);
      await tester.tap(find.text(Ko.permCancel));
      await tester.pumpAndSettle();
      expect(c.stops, isEmpty);
      await tester.tap(find.text(Ko.sessionStop));
      await tester.pumpAndSettle();
      await tester.tap(find.text(Ko.stopConfirmButton));
      await tester.pumpAndSettle();
      expect(c.stops, ['tag-3']);
    });
  });

  group('테마', () {
    testWidgets('[라이트] [다크] [시스템] 전환', (tester) async {
      final theme = ThemeController(SettingsStore(null));
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await pumpApp(tester, sessions: [session('aaaa1111')], theme: theme);
      expect(paletteOf(tester), same(Palette.dark), reason: '기본은 시스템(다크)');

      await tester.tap(find.text(Ko.themeLight));
      await tester.pumpAndSettle();
      expect(theme.choice, ThemeChoice.light);
      expect(paletteOf(tester), same(Palette.light));

      await tester.tap(find.text(Ko.themeDark));
      await tester.pumpAndSettle();
      expect(paletteOf(tester), same(Palette.dark));

      await tester.tap(find.text(Ko.themeSystem));
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await tester.pumpAndSettle();
      expect(paletteOf(tester), same(Palette.light));
    });

    testWidgets('라이트에서도 넘치지 않고 크게 보기 터미널이 그려진다', (tester) async {
      final theme = ThemeController(SettingsStore(null));
      await theme.setChoice(ThemeChoice.light);
      await pumpApp(tester, sessions: [session('tag-9', tag: 'tag-9', status: Status.needsPermission, pending: answerable)], theme: theme);
      expect(paletteOf(tester), same(Palette.light));
      await tester.tap(find.text('app · tag-9'));
      await tester.pump();
      expect(find.byType(TerminalView), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('서버 자동 실행과 함께 (M5.1+ × M5.2)', () {
    testWidgets('시작 중에도 사이드바, 준비되면 크게 보기·권한 버튼. 창 X는 테마 색 대화상자, 기본은 서버 남겨 두기', (tester) async {
      final sup = FakeSupervisor();
      addTearDown(sup.dispose);
      final theme = ThemeController(SettingsStore(null));
      await theme.setChoice(ThemeChoice.light);
      final owned = session('tag-9', tag: 'tag-9', status: Status.needsPermission, pending: answerable);
      final c = await pumpApp(tester, sessions: [owned], theme: theme, supervisor: sup);

      expect(find.text(Ko.serverStarting), findsOneWidget);
      expect(find.byType(Sidebar), findsOneWidget);
      expect(find.text('app · tag-9'), findsNothing);

      sup.set(LaunchPhase.ready);
      await tester.pump();
      await tester.tap(find.text('app · tag-9'));
      await tester.pump();
      expect(find.byType(TerminalView), findsOneWidget);
      expect(find.text(Ko.permAllow), findsWidgets);

      final pending = tester.binding.handleRequestAppExit();
      await tester.pumpAndSettle();
      expect(find.text(Ko.exitTitle(1)), findsOneWidget);
      final dialog = tester.widget<AlertDialog>(find.byType(AlertDialog));
      expect(dialog.backgroundColor, Palette.light.surface);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(await pending, AppExitResponse.exit);
      expect(sup.choices, [ExitChoice.keepServer]);
      expect(c.stops, isEmpty, reason: '기본 선택은 세션을 건드리지 않는다');
      expect(c.answers, isEmpty, reason: '권한 응답은 버튼을 눌렀을 때만');
    });
  });
}
