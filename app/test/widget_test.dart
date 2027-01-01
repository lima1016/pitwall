import 'dart:convert';
import 'dart:typed_data' show Uint8List;
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/diff_types.dart';
import 'package:pitwall_app/api/file_types.dart';
import 'package:pitwall_app/api/hooks_types.dart';
import 'package:pitwall_app/api/launch_types.dart';
import 'package:pitwall_app/api/project_types.dart' show CleanableReport, GitSummary, WorktreeRemoved;
import 'package:pitwall_app/api/pr_types.dart' show PrChip;
import 'package:pitwall_app/api/restore_types.dart' show HistoryEntry, Resumable;
import 'package:pitwall_app/api/ship_types.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/main.dart';
import 'package:pitwall_app/pet/pet_controller.dart' show PetController;
import 'package:pitwall_app/server/supervisor.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/update/release_notes.dart' show WhatsNew;
import 'package:pitwall_app/update/update_controller.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/board_state.dart';
import 'package:pitwall_app/state/sidebar_tree.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/board_view.dart' show ServerDownView;
import 'package:pitwall_app/ui/common.dart' show PwButton;
import 'package:pitwall_app/ui/project_panels.dart';
import 'package:pitwall_app/ui/sidebar.dart';
import 'package:pitwall_app/ui/terminal_keep.dart' show TerminalKeep;
import 'package:xterm2/xterm.dart' show TerminalView;
import 'ui/terminal_typing.dart';

/// 네트워크 없이 상태만 바꿔 끼우는 컨트롤러. 쓰기 동작은 세기만 한다.
class FakeController extends BoardController {
  // 연결 창 자동 열기는 끈다(대부분의 테스트는 카드를 직접 누른다). 그 동작은 hooks_connect_test가 켜서 본다.
  FakeController() : super(loadRuntime: () => const RuntimeMissing()) {
    hooksPromptEnabled = false;
  }
  int retries = 0;

  /// 있으면 새 세션 요청을 대신 받는다.
  Future<({Session session, int includeSkipped})> Function(CreateSessionRequest req)? onRequestSession;

  @override
  Future<({Session session, int includeSkipped})> requestSession(CreateSessionRequest req) =>
      onRequestSession?.call(req) ?? super.requestSession(req);

  Future<void> Function()? onTrustCheck;

  @override
  Future<void> refreshCodexTrust() async => onTrustCheck?.call();
  final answers = <(String, Decision, String?)>[];
  final stops = <String>[];
  final dismissals = <String>[];

  @override
  void retry() => retries++;

  @override
  Future<void> answerPermission(Session s, Decision decision, {String? message}) async =>
      answers.add((s.key, decision, message));

  /// false면 중지가 실패한 것처럼 오류를 남긴다.
  bool stopOk = true;

  @override
  Future<bool> stopSession(Session s) async {
    stops.add(s.key);
    if (!stopOk) actionError = 'stop failed';
    return stopOk;
  }

  @override
  Future<void> dismissSession(Session s) async => dismissals.add(s.key);

  /// 탭 이름 바꾸기 요청 (세션 key, 이름 또는 null).
  final renames = <(String, String?)>[];

  @override
  Future<bool> renameSession(Session s, String? name) async {
    renames.add((s.key, name));
    return true;
  }

  /// 끝난 owned 세션 [이어서]를 누른 세션 id.
  final resumes = <String>[];

  @override
  Future<void> resumeEnded(Session s) async => resumes.add(s.id);

  /// 있으면 git 요약을 서버 대신 준다. 없으면 빈 요약(보드의 worktree 패널이 화면을 띄우자마자 읽는다).
  Future<GitSummary> Function(String projectId)? onGit;
  final gitCalls = <String>[];

  @override
  Future<GitSummary> fetchGit(String projectId) {
    gitCalls.add(projectId);
    final f = onGit;
    return f == null
        ? Future.value(const GitSummary(branch: null, worktrees: [], changedFiles: 0, recentCommits: []))
        : f(projectId);
  }

  /// 있으면 파일 목록·내용을 서버 대신 준다 (오른쪽 패널 파일 탭). 없으면 연결 없음으로 실패한다.
  Future<FileListing> Function(String projectId, String root)? onFiles;
  Future<FileContent> Function(String root, String path)? onFileContent;
  final fileCalls = <(String, String)>[];
  final contentCalls = <String>[];

  @override
  Future<FileListing> fetchFiles(String projectId, String root) {
    fileCalls.add((projectId, root));
    final f = onFiles;
    return f == null ? super.fetchFiles(projectId, root) : f(projectId, root);
  }

  @override
  Future<FileContent> fetchFileContent(String projectId, String root, String path) {
    contentCalls.add(path);
    final f = onFileContent;
    return f == null ? super.fetchFileContent(projectId, root, path) : f(root, path);
  }

  /// 있으면 diff 목록·파일 diff를 서버 대신 준다(M6.2). 없으면 연결 없음으로 실패한다(옛 [바뀐 것만]으로 돌아간다).
  Future<DiffList> Function(String root, String? base)? onDiff;
  Future<FileDiff> Function(String root, String path, String? base)? onFileDiff;
  final diffCalls = <(String, String?)>[];
  final fileDiffCalls = <({String path, String? oldPath, String? base})>[];

  @override
  Future<DiffList> fetchDiff(String projectId, String root, {String? base}) {
    diffCalls.add((root, base));
    final f = onDiff;
    return f == null ? super.fetchDiff(projectId, root, base: base) : f(root, base);
  }

  @override
  Future<FileDiff> fetchFileDiff(String projectId, String root, String path, {String? base, String? oldPath}) {
    fileDiffCalls.add((path: path, oldPath: oldPath, base: base));
    final f = onFileDiff;
    return f == null
        ? super.fetchFileDiff(projectId, root, path, base: base, oldPath: oldPath)
        : f(root, path, base);
  }

  /// 있으면 내보내기(M6.2-2)를 서버 대신 한다. [onShip]이 없으면 상태 읽기가 실패해 묶음·카드가 없다.
  Future<ShipState> Function(String root)? onShip;
  final shipCommits = <(String root, List<String> paths, String message)>[];
  final shipPushes = <String>[];
  final shipPrs = <({String base, String title, bool draft})>[];
  Object? shipCommitError;
  Object? shipPushError;
  PrChip? pr;
  final handOffs = <(String key, String text)>[];

  @override
  Future<ShipState> fetchShip(String projectId, String root) {
    final f = onShip;
    return f == null ? super.fetchShip(projectId, root) : f(root);
  }

  @override
  Future<void> shipCommit(String projectId, String root, List<String> paths, String message) async {
    shipCommits.add((root, paths, message));
    if (shipCommitError case final e?) throw e;
  }

  @override
  Future<void> shipPush(String projectId, String root) async {
    shipPushes.add(root);
    if (shipPushError case final e?) throw e;
  }

  @override
  Future<String?> shipPr(String projectId, String root, {required String base, required String title, bool draft = false}) async {
    shipPrs.add((base: base, title: title, draft: draft));
    return 'https://github.com/o/r/pull/1';
  }

  @override
  Future<PrChip?> fetchPr(String sessionId, {bool refresh = false}) async => pr;

  @override
  Future<bool> sendToSession(Session s, String root, String message) async {
    handOffs.add((s.key, message));
    return true;
  }

  /// 있으면 그림 원본을 서버 대신 준다.
  Future<Uint8List> Function(String path)? onFileRaw;
  final rawCalls = <String>[];

  @override
  Future<Uint8List> fetchFileRaw(String projectId, String root, String path) {
    rawCalls.add(path);
    final f = onFileRaw;
    return f == null ? super.fetchFileRaw(projectId, root, path) : f(path);
  }

  /// 세션 기록(M6.3-2): (프로젝트, 폴더) 요청을 기록한다. 없으면 빈 목록.
  final historyCalls = <(String?, String?)>[];
  Future<List<HistoryEntry>> Function(String? projectId, String? path)? onHistory;

  @override
  Future<List<HistoryEntry>> fetchHistory({String? projectId, String? path}) {
    historyCalls.add((projectId, path));
    final f = onHistory;
    return f == null ? Future.value(const []) : f(projectId, path);
  }

  /// 기록에서 [이어서]: 누른 세션 id. 있으면 이 함수의 결과(오류 문구 또는 null)를 준다.
  final historyResumed = <String>[];
  Future<String?> Function(HistoryEntry e)? onResumeHistory;

  @override
  Future<String?> resumeFromHistory(HistoryEntry e) {
    historyResumed.add(e.sessionId);
    final f = onResumeHistory;
    return f == null ? Future.value(null) : f(e);
  }

  /// 끊긴 세션 [이어서] (M6.3): 누른 세션 id. 있으면 이 함수의 결과(오류 문구 또는 null)를 준다.
  final resumed = <String>[];
  Future<String?> Function(Resumable r)? onResume;

  @override
  Future<String?> resumeSession(Resumable r) {
    resumed.add(r.sessionId);
    final f = onResume;
    return f == null ? Future.value(null) : f(r);
  }

  /// 끊긴 세션 [지우기]: 누른 세션 id. 목록에서 뺀다.
  final forgotten = <String>[];

  @override
  Future<String?> forgetResumable(Resumable r) async {
    forgotten.add(r.sessionId);
    debugSetResumable([
      for (final x in resumable)
        if (x.sessionId != r.sessionId) x,
    ]);
    return null;
  }

  /// 정리 가능 worktree 경로(M6.1 "정리 가능 표시"). 없으면 빈 목록.
  Future<List<String>> Function(String projectId)? onCleanable;

  /// 정리 못 하는 이유까지 줄 때. 있으면 [onCleanable]보다 먼저 본다.
  Future<CleanableReport> Function(String projectId)? onCleanableReport;

  @override
  Future<CleanableReport> fetchCleanable(String projectId) async {
    if (onCleanableReport case final r?) return r(projectId);
    final f = onCleanable;
    return CleanableReport(paths: f == null ? const [] : await f(projectId));
  }

  /// worktree 정리(M6.1): 요청을 기록하고, 있으면 이 함수의 결과(던지면 실패)를 준다.
  final worktreeOps = <(String, String)>[];

  /// 정리 요청을 보낸 프로젝트 (모든 프로젝트 보기의 [모두 정리]).
  final removeProjects = <String>[];
  Future<WorktreeRemoved> Function(String path)? onRemove;

  /// 보관됨 되살리기: 요청을 기록하고, 있으면 이 함수의 결과(던지면 실패)를 준다.
  final restores = <(String, String)>[];
  Future<void> Function(String branch)? onRestore;

  /// 되살린 뒤 `.worktreeinclude`에서 복사하지 못했다고 돌려줄 수.
  int restoreSkipped = 0;

  @override
  Future<int> restoreWorktree(String projectId, String branch) async {
    restores.add((projectId, branch));
    if (onRestore case final f?) await f(branch);
    return restoreSkipped;
  }

  @override
  Future<WorktreeRemoved> removeWorktree(
    String projectId,
    String path, {
    bool ignoredOk = false,
    bool linksOk = false,
    bool force = false,
    bool deleteBranch = false,
  }) {
    worktreeOps.add(
      (
        [
          'remove',
          if (ignoredOk) 'ignored-ok',
          if (linksOk) 'links-ok',
          if (force) 'force',
          if (deleteBranch) 'delete-branch',
        ].join('-'),
        path,
      ),
    );
    removeProjects.add(projectId);
    final f = onRemove;
    return f == null
        ? super.removeWorktree(
            projectId,
            path,
            ignoredOk: ignoredOk,
            linksOk: linksOk,
            force: force,
            deleteBranch: deleteBranch,
          )
        : f(path);
  }

  /// 있으면 새 세션 요청을 서버 대신 받는다: 요청과 칸을 기록하고, 돌려준 세션을 실제 컨트롤러처럼 연다.
  /// null을 돌려주면(또는 던지면) 실패.
  Session? Function(CreateSessionRequest req)? onCreate;
  final creates = <(CreateSessionRequest, int?)>[];

  @override
  Future<Session> createSession(CreateSessionRequest req, {int? intoPane}) async {
    final make = onCreate;
    if (make == null) return super.createSession(req, intoPane: intoPane);
    creates.add((req, intoPane));
    final s = make(req);
    if (s == null) throw const NotConnectedException();
    board.apply(SessionUpserted(s));
    intoPane == null ? openSession(s) : openInPane(intoPane, s);
    return s;
  }

  /// hook 연결(#40): 미리 보기는 이 값을 주고, 설치·해제는 기록만 하고 상태를 바꾼다.
  HookPreview? hookPreview;
  final hookWrites = <String>[];

  @override
  Future<HookPreview> previewHooks({Agent agent = Agent.claude}) async =>
      hookPreview ?? (throw const NotConnectedException());

  @override
  Future<HookApplied> installHooks({Agent agent = Agent.claude}) => _fakeHooks('install', HookState.installed, agent);

  @override
  Future<HookApplied> uninstallHooks({Agent agent = Agent.claude}) => _fakeHooks('uninstall', HookState.missing, agent);

  Future<HookApplied> _fakeHooks(String what, HookState next, Agent agent) async {
    hookWrites.add(agent == Agent.claude ? what : '$what-${agent.wire}');
    final status = HookStatus(state: next, settingsPath: hooksFor(agent)?.settingsPath ?? 'settings.json');
    debugSetHooks(status, agent: agent);
    return HookApplied(status: status, changed: true, backupPath: 'settings.json.pitwall-backup-1');
  }
}

/// [session]의 브랜치 기본값 표시. 세션마다 다른 브랜치 `feat/<id>`가 되어 이름(= 브랜치)으로 찾을 수 있다.
const defaultBranch = '\u0000';

Session session(
  String id, {
  Agent agent = Agent.claude,
  String? project = 'p1',
  Status status = Status.working,
  String? branch = defaultBranch,
  String? activity,
  String? prompt,
  String? reply,
  PendingRequest? pending,
  String? tag,
  String workspace = r'C:\git\app',
  int? context,
  String? name,
}) => Session(
  id: id,
  agent: agent,
  projectId: project,
  workspace: workspace,
  branch: branch == defaultBranch ? 'feat/$id' : branch,
  origin: OwnedOrigin(tag ?? id),
  status: status,
  currentActivity: activity,
  lastPrompt: prompt,
  lastReply: reply,
  pending: pending,
  startedAt: null,
  updatedAt: null,
  contextPercent: context,
  customName: name,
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
  LanguageController? language,
  UpdateController? update,
  SidebarTree? tree,
  WhatsNew? whatsNew,
  Size size = const Size(1400, 900),
  void Function(FakeController c)? setup,
  PetController Function(FakeController c)? pet,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  // 숨은 탭 시간(TerminalKeep.hiddenFor)은 가짜 시계로 잰다.
  TerminalKeep.now = () => tester.binding.clock.now();
  addTearDown(() => TerminalKeep.now = DateTime.now);
  final c = FakeController();
  addTearDown(c.dispose);
  c.board.replace(projects, sessions);
  c.debugSet(status: status, reason: reason);
  setup?.call(c);
  final petController = pet?.call(c);
  if (petController != null) addTearDown(petController.dispose);
  await tester.pumpWidget(
    PitwallApp(
      controller: c,
      pet: petController,
      theme: theme ?? ThemeController(SettingsStore(null)),
      supervisor: supervisor,
      language: language,
      update: update,
      tree: tree,
      whatsNew: whatsNew,
    ),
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
    expect(find.text(ko.serverDownTitle), findsOneWidget);
    expect(find.text(ko.reasonNoRuntime), findsOneWidget);
    // 앱이 서버를 띄울 수 없을 때(ensureServer 없음)만 터미널 안내를 보인다.
    expect(find.text(ko.serverDownHint), findsOneWidget);
    await tester.tap(find.text(ko.retry));
    expect(c.retries, 1);
  });

  testWidgets('앱이 서버를 띄울 수 있으면 "터미널에서 실행" 안내가 없다', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: themeFor(Palette.dark),
        home: Scaffold(body: ServerDownView(reason: DownReason.unreachable, onRetry: () {}, showHint: false)),
      ),
    );
    expect(find.text(ko.serverDownTitle), findsOneWidget);
    expect(find.text(ko.serverDownHint), findsNothing);
  });

  // M6.0 카: 마지막 지시는 카드에서 빠지고(크게 보기에 있다)
  // 현재 활동은 "도구"와 "대상"으로 나눠 보인다. 완료 묶음은 목록 줄이다(board_test).
  testWidgets('카드에 현재 작업을 보이고 프로젝트 이름과 마지막 지시는 반복하지 않는다', (tester) async {
    await pumpApp(
      tester,
      sessions: [
        session('abcdef1234', status: Status.working, activity: 'Bash: cargo test', prompt: '테스트 돌려줘'),
      ],
    );
    final card = find.byKey(const ValueKey('card-abcdef1234'));
    expect(find.descendant(of: card, matching: find.text('feat/abcdef1234')), findsOneWidget, reason: '이름이 브랜치면 브랜치 줄은 없다');
    expect(find.descendant(of: card, matching: find.text('app')), findsNothing);
    expect(find.descendant(of: card, matching: find.text(ko.status(Status.working))), findsNothing);
    expect(find.descendant(of: card, matching: find.textContaining('cargo test')), findsOneWidget);
    // 2026-12-01: 마지막 지시는 카드에 글자로 보이지 않는다(툴팁에만, session_hint_test).
    expect(find.descendant(of: card, matching: find.text('테스트 돌려줘')), findsNothing);
  });

  testWidgets('답할 수 있는 권한 요청: 카드에 [허용] [거부]. 누르기 전엔 0건, 누르면 정확히 1건', (tester) async {
    final c = await pumpApp(tester, sessions: [session('abcdef1234', status: Status.needsPermission, pending: answerable)]);
    expect(find.text('Bash: rm -rf x'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(c.answers, isEmpty);
    await tester.tap(find.text(ko.permAllow));
    await tester.pump();
    expect(c.answers, [('abcdef1234', Decision.allow, null)]);
    expect(c.focused, isNull, reason: '카드 안 버튼은 크게 보기를 열지 않는다');
  });

  testWidgets('답할 수 없는 권한 요청: 버튼 없이 터미널에서 답하라는 안내', (tester) async {
    const gone = PermissionPending(requestId: null, toolName: 'Bash', summary: 'Bash: ls');
    await pumpApp(
      tester,
      sessions: [session('own11111', status: Status.needsPermission, pending: gone, tag: 'own11111')],
    );
    expect(find.text(ko.permAllow), findsNothing);
    expect(find.text(ko.answerInTerminal), findsOneWidget);
  });

  testWidgets('끝난 세션 카드에만 [×]. 누르면 지우기 1건', (tester) async {
    final c = await pumpApp(tester, sessions: [session('done1111', status: Status.ended), session('live1111')]);
    expect(find.byTooltip(ko.sessionDismiss), findsOneWidget);
    await tester.tap(find.byTooltip(ko.sessionDismiss));
    await tester.pump();
    expect(c.dismissals, ['done1111']);
  });

  testWidgets('브랜치 없음, 미분류, 모르는 상태', (tester) async {
    await pumpApp(
      tester,
      sessions: [session('zzzz9999', project: null, branch: null, status: Status.unknown)],
    );
    // 모르는 상태는 프로세스가 끝났는지 모르므로 카드로 둔다. 브랜치가 없으면 뺀다.
    final card = find.byKey(const ValueKey('card-zzzz9999'));
    expect(find.descendant(of: card, matching: find.text(ko.projectsUnclassified)), findsOneWidget);
    expect(find.text(ko.cardNoBranch), findsNothing);
    // 사이드바 "미분류" 줄, 보드의 "미분류" 프로젝트 머리줄, 위 카드의 메타
    expect(find.text(ko.projectsUnclassified), findsNWidgets(3));
    expect(find.descendant(of: find.byKey(const ValueKey('board-project--')), matching: find.text(ko.projectsUnclassified)), findsOneWidget);
  });

  testWidgets('카드: 브랜치가 없으면 브랜치 칸을 뺀다', (tester) async {
    await pumpApp(tester, sessions: [session('yyyy8888', project: null, branch: null)]);
    final card = find.byKey(const ValueKey('card-yyyy8888'));
    expect(find.descendant(of: card, matching: find.text(ko.projectsUnclassified)), findsOneWidget);
    expect(find.text(ko.cardNoBranch), findsNothing);
  });

  // 2026-11-30 의미 바뀜 (DESIGN.md 13장): 프로젝트를 누르면 거르기 대신 그 프로젝트 터미널(크게 보기).
  testWidgets('사이드바: 연결 상태, 프로젝트, 누르면 그 프로젝트 터미널', (tester) async {
    final c = await pumpApp(
      tester,
      sessions: [session('aaaa1111'), session('bbbb2222', project: 'p2', workspace: r'C:\git\web')],
    );
    expect(find.byType(ConnectionIndicator), findsOneWidget);
    // 보드 제목도 "전체 세션"이라 사이드바 줄 안에서 찾는다.
    expect(find.descendant(of: find.byKey(const ValueKey('project-all')), matching: find.text(ko.projectsAll)), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('project-p2')));
    await tester.pump();
    expect(c.focused?.key, 'bbbb2222');
    expect(find.byKey(const ValueKey('focus-tab-bbbb2222')), findsOneWidget);
    expect(find.text('feat/aaaa1111'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('project-all')));
    await tester.pump();
    expect(find.text('feat/aaaa1111'), findsOneWidget);
    expect(find.text('feat/bbbb2222'), findsWidgets);
  });

  testWidgets('끊기면 보드는 남고 "다시 연결 중" 표시', (tester) async {
    await pumpApp(tester, status: ConnectionStatus.reconnecting, sessions: [session('aaaa1111')]);
    expect(find.text(ko.connReconnecting), findsOneWidget);
    expect(find.text('feat/aaaa1111'), findsOneWidget);
  });

  testWidgets('기본은 창 X에 묻지 않고 서버를 둔 채 닫는다 (orca·herdr)', (tester) async {
    final sup = FakeSupervisor()..set(LaunchPhase.ready);
    addTearDown(sup.dispose);
    await pumpApp(tester, supervisor: sup, sessions: [session('run1', tag: 'run1')]);
    final pending = tester.binding.handleRequestAppExit();
    await tester.pumpAndSettle();
    expect(find.text(ko.exitTitle(1)), findsNothing);
    expect(await pending, AppExitResponse.exit);
  });

  testWidgets('macOS 2배율 작은 창에서 종료를 취소하면 세션과 권한 요청이 남는다', (tester) async {
    final sup = FakeSupervisor()..set(LaunchPhase.ready);
    addTearDown(sup.dispose);
    final theme = ThemeController(SettingsStore(null));
    await theme.setConfirmExit(true);
    final c = await pumpApp(
      tester,
      theme: theme,
      supervisor: sup,
      size: const Size(1800, 1200),
      sessions: [session('mac1', tag: 'mac1', status: Status.needsPermission, pending: answerable)],
    );
    tester.view.devicePixelRatio = 2;
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('window-close')), findsNothing);
    final pending = tester.binding.handleRequestAppExit();
    await tester.pumpAndSettle();
    expect(find.text(ko.exitTitle(1)), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(await pending, AppExitResponse.cancel);
    expect(sup.choices, [ExitChoice.cancel]);
    expect(c.stops, isEmpty);
    expect(c.answers, isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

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
    expect(find.text(ko.boardEmptyTitle), findsOneWidget);
  });

  group('크게 보기', () {
    testWidgets('owned 세션: 터미널. id가 바뀌어도 유지, 사이드바 "전체 세션"으로 돌아온다', (tester) async {
      final c = await pumpApp(tester, sessions: [session('tag-1', tag: 'tag-1')]);
      await tester.tap(find.text('feat/tag-1'));
      await tester.pump();
      expect(find.byType(TerminalView), findsOneWidget);
      expect(find.byTooltip(ko.sessionStop), findsOneWidget, reason: '탭 ×가 중지를 맡는다');

      c.board.apply(const SessionRemoved('tag-1'));
      c.debugSet();
      await tester.pump();
      expect(find.byType(TerminalView), findsOneWidget, reason: '틈에 화면이 닫히지 않는다');
      c.board.apply(SessionUpserted(session('claude-12345', tag: 'tag-1', status: Status.idle)));
      c.debugSet();
      await tester.pump();
      expect(find.descendant(of: find.byKey(const ValueKey('focus-tab-tag-1')), matching: find.text('feat/claude-12345')), findsOneWidget, reason: '같은 프로젝트 탭 (위 머리줄은 없다)');

      await tester.tap(find.byKey(const ValueKey('project-all')));
      await tester.pump();
      expect(find.byType(TerminalView), findsNothing);
    });

    testWidgets('권한 팝업·안내는 겹쳐 뜨고 터미널 크기는 그대로다', (tester) async {
      final c = await pumpApp(tester, sessions: [session('tag-p', tag: 'tag-p')]);
      await tester.tap(find.text('feat/tag-p'));
      await tester.pump();
      await tester.pump(); // 줄 높이 자투리를 정보 줄이 받아 간 뒤
      final before = tester.getSize(find.byType(TerminalView));

      c.board.apply(SessionUpserted(session('tag-p', tag: 'tag-p', status: Status.needsPermission, pending: answerable)));
      c.debugSet(status: ConnectionStatus.reconnecting);
      await tester.pump();
      await tester.pump();
      expect(find.textContaining(ko.permAllow), findsOneWidget, reason: '권한 요청은 사이드바 펫 아이콘 위 팝업 한 곳');
      expect(find.text(ko.focusDisconnected), findsOneWidget);
      expect(tester.getSize(find.byType(TerminalView)), before, reason: '칸이 터미널을 줄이지 않는다');
      final card = tester.getRect(find.byKey(const ValueKey('focus-overlay')));
      final term = tester.getRect(find.byType(TerminalView));
      expect(term.contains(card.topLeft) && term.contains(card.bottomRight), isTrue, reason: '터미널 안 오른쪽 위');
      expect(card.right, greaterThan(term.center.dx));
    });

    testWidgets('세션이 입력을 버리면 터미널 위에 알린다. 화면을 새로 받으면 지운다', (tester) async {
      final c = await pumpApp(tester, sessions: [session('tag-l', tag: 'tag-l')]);
      await tester.tap(find.text('feat/tag-l'));
      await tester.pump();
      await tester.pump(); // 줄 높이 자투리를 정보 줄이 받아 간 뒤
      final before = tester.getSize(find.byType(TerminalView));
      expect(find.text(ko.focusInputLost), findsNothing);

      c.pty.handleInputFailed('tag-l');
      await tester.pump();
      expect(find.text(ko.focusInputLost), findsOneWidget);
      expect(tester.getSize(find.byType(TerminalView)), before, reason: '터미널 크기는 그대로');

      c.pty.handleOutput('tag-l', base64Encode(utf8.encode('x')), reset: true);
      await tester.pump(const Duration(milliseconds: 100)); // 출력 박자를 넘긴다
      expect(find.text(ko.focusInputLost), findsNothing);
    });

    testWidgets('대화 ID가 없는 Codex 종료 화면에서 새로 시작하거나 이전 대화를 고른다', (tester) async {
      final c = await pumpApp(tester, sessions: [
        session('cx', tag: 'cx', agent: Agent.codex, status: Status.ended),
      ]);
      c.openSession(c.board.sessions.single);
      await tester.pump();
      for (final key in ['focus-restart-cx', 'focus-pick-cx']) {
        expect(tester.widget<PwButton>(find.byKey(ValueKey(key))).onPressed, isNotNull);
      }
      expect(find.byKey(const ValueKey('focus-resume-cx')), findsNothing);
    });

    testWidgets('끝난 owned 세션: 읽기 전용 안내, 중지 버튼 없음', (tester) async {
      await pumpApp(tester, sessions: [session('tag-2', tag: 'tag-2', status: Status.stopped)]);
      await tester.tap(find.text('feat/tag-2'));
      await tester.pump();
      expect(find.text(ko.focusFinished), findsOneWidget);
      expect(find.byType(TerminalView), findsOneWidget);
      expect(find.text(ko.sessionStop), findsNothing);
      expect(find.byTooltip(ko.sessionStop), findsNothing);
      expect(find.byTooltip(ko.tabCloseDismiss), findsOneWidget);
    });

    testWidgets('끝난 owned 세션 안내에 [이어서], 끊겨 있으면 비활성. 대화가 없던 세션에는 없다', (tester) async {
      final c = await pumpApp(tester, sessions: [
        session('claude-1', tag: 'tag-1', status: Status.ended),
        session('tag-2', tag: 'tag-2', status: Status.failed),
      ]);
      final button = find.byKey(const ValueKey('focus-resume-tag-1'));
      c.openSession(c.board.sessions.firstWhere((s) => s.key == 'tag-1'));
      await tester.pump();
      expect(tester.widget<PwButton>(button).onPressed, isNotNull);
      expect(tester.takeException(), isNull);
      c.debugSet(status: ConnectionStatus.reconnecting);
      await tester.pump();
      expect(tester.widget<PwButton>(button).onPressed, isNull);
      c.openSession(c.board.sessions.firstWhere((s) => s.key == 'tag-2'));
      await tester.pump();
      expect(find.text(ko.focusFinished), findsOneWidget);
      expect(find.byKey(const ValueKey('focus-resume-tag-2')), findsNothing);
    });

    testWidgets('권한 요청: 크게 보기에도 [허용] [거부]. [거부] → 사유 → 보내기 1건', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obs33333', status: Status.needsPermission, pending: answerable)]);
      await tester.tap(find.byKey(const ValueKey('card-obs33333')));
      await tester.pump();
      await tester.pump();
      expect(c.answers, isEmpty);
      await tester.tap(find.textContaining(ko.permDeny));
      await tester.pump();
      await tester.enterText(find.byType(TextField), '안 돼요');
      await tester.tap(find.text(ko.permDenySubmit));
      await tester.pump();
      expect(c.answers, [('obs33333', Decision.deny, '안 돼요')]);
    });

    testWidgets('탭 ×(세션 중지)는 확인창에서 [중지]를 눌러야 1건 (orca처럼)', (tester) async {
      final c = await pumpApp(tester, sessions: [session('tag-3', tag: 'tag-3')]);
      await tester.tap(find.text('feat/tag-3'));
      await tester.pump();
      await tester.tap(find.byTooltip(ko.sessionStop));
      await tester.pumpAndSettle();
      expect(find.text(ko.stopConfirm('feat/tag-3')), findsOneWidget);
      expect(c.stops, isEmpty);
      await tester.tap(find.byKey(const ValueKey('confirm-ok')));
      await tester.pumpAndSettle();
      expect(c.stops, ['tag-3']);
    });

    testWidgets('탭 × 확인창을 띄운 사이 세션이 끝나면 중지하지 않고 끝난 세션처럼 닫는다', (tester) async {
      final c = await pumpApp(tester, sessions: [session('tag-3', tag: 'tag-3')]);
      await tester.tap(find.text('feat/tag-3'));
      await tester.pump();
      await tester.tap(find.byTooltip(ko.sessionStop));
      await tester.pumpAndSettle();
      c.board.apply(SessionUpserted(session('tag-3', tag: 'tag-3', status: Status.ended)));
      c.debugSet();
      await tester.tap(find.byKey(const ValueKey('confirm-ok')));
      await tester.pumpAndSettle();
      expect(c.stops, isEmpty);
      expect(c.dismissals, ['tag-3']);
    });
  });

  group('크게 보기 터미널 입력', () {
    /// 가짜 소켓: 보낸 메시지를 모은다. 컨트롤러의 PtyHub(크게 보기가 쓰는 것과 같은 인스턴스)에 붙인다.
    List<Map<String, Object?>> connectFakeSocket(FakeController c) {
      final sent = <Map<String, Object?>>[];
      c.pty.connected((msg) {
        sent.add(msg);
        return true;
      });
      return sent;
    }

    List<String> inputs(List<Map<String, Object?>> sent, String tag) => [
      for (final m in sent)
        if (m['type'] == 'pty.input' && m['session_id'] == tag) m['data'] as String,
    ];

    /// 터미널 가운데를 한 번 누른다. xterm은 더블탭을 가리려고 300ms 타이머를 거니 그만큼 흘려 보낸다.
    Future<void> tapTerminal(WidgetTester tester) async {
      await tester.tap(find.byType(TerminalView));
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<List<Map<String, Object?>>> openOwned(WidgetTester tester, {Status status = Status.starting}) async {
      // 실제 앱과 같은 데스크톱(Windows) 동작으로 본다.
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final c = await pumpApp(tester, sessions: [session('tag-in', tag: 'tag-in', status: status)]);
      final sent = connectFakeSocket(c);
      await tester.tap(find.text('feat/tag-in'));
      await tester.pump();
      await tester.pump();
      expect(find.byType(TerminalView), findsOneWidget);
      return sent;
    }

    /// 마지막 `TextInput.setClient`의 설정(JSON).
    Map<String, Object?>? lastClientConfig(WidgetTester tester) {
      final calls = tester.testTextInput.log.where((c) => c.method == 'TextInput.setClient').toList();
      if (calls.isEmpty) return null;
      return ((calls.last.arguments as List)[1] as Map).cast<String, Object?>();
    }

    testWidgets('크게 보기에 들어오면 탭하지 않아도 텍스트 입력이 붙는다. Windows 엔진이 요구하는 viewId를 담는다', (tester) async {
      await openOwned(tester);
      expect(tester.testTextInput.hasAnyClients, isTrue, reason: '탭하지 않아도 바로 칠 수 있어야 한다');
      final config = lastClientConfig(tester);
      expect(config, isNotNull);
      // Windows 엔진(text_input_plugin.cc)은 viewId가 정수가 아니면 setClient를 거절하고
      // 그 뒤 글자(WM_CHAR, IME, SendInput 유니코드)를 모두 버린다.
      expect(config!['viewId'], isA<int>());
      expect(config['viewId'], tester.view.viewId);
    });

    testWidgets('Windows에서 글자 키(h, i)를 치면 pty.input으로 나간다', (tester) async {
      final sent = await openOwned(tester);
      await tapTerminal(tester);
      await typeKey(tester, LogicalKeyboardKey.keyH, 'h');
      await typeKey(tester, LogicalKeyboardKey.keyI, 'i');
      expect(inputs(sent, 'tag-in'), ['h', 'i']);
    });

    testWidgets('터미널을 탭하고 글자를 치면 pty.input이 tag와 함께 나간다', (tester) async {
      final sent = await openOwned(tester);
      await tapTerminal(tester);
      tester.testTextInput.enterText('hi');
      await tester.pump();
      expect(inputs(sent, 'tag-in'), ['hi']);
    });

    testWidgets('하드웨어 키(Enter)도 pty.input으로 나간다', (tester) async {
      final sent = await openOwned(tester);
      await tapTerminal(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(inputs(sent, 'tag-in'), ['\r']);
    });

    testWidgets('한글 IME: 조합 중에는 보내지 않고 조합이 끝난 글자만 보낸다', (tester) async {
      final sent = await openOwned(tester);
      await tapTerminal(tester);
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(text: '하', selection: TextSelection.collapsed(offset: 1), composing: TextRange(start: 0, end: 1)),
      );
      await tester.pump();
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(text: '한', selection: TextSelection.collapsed(offset: 1), composing: TextRange(start: 0, end: 1)),
      );
      await tester.pump();
      expect(inputs(sent, 'tag-in'), isEmpty, reason: '조합 중인 글자는 PTY로 보내지 않는다');
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(text: '한', selection: TextSelection.collapsed(offset: 1)),
      );
      await tester.pump();
      expect(inputs(sent, 'tag-in'), ['한']);
    });

    testWidgets('끊긴 동안 열었다가 다시 연결되면 탭 없이 바로 입력된다', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final c = await pumpApp(tester, status: ConnectionStatus.reconnecting, sessions: [session('tag-in', tag: 'tag-in')]);
      final sent = connectFakeSocket(c);
      await tester.tap(find.text('feat/tag-in'));
      await tester.pump();
      expect(find.text(ko.focusDisconnected), findsOneWidget);
      expect(tester.testTextInput.hasAnyClients, isFalse, reason: '끊긴 동안은 입력을 받지 않는다');

      c.debugSet(status: ConnectionStatus.open);
      await tester.pump();
      await tester.pump();
      expect(tester.testTextInput.hasAnyClients, isTrue);
      tester.testTextInput.enterText('ok');
      await tester.pump();
      expect(inputs(sent, 'tag-in'), ['ok']);
    });

    testWidgets('끝난 세션은 탭하고 쳐도 보내지 않는다', (tester) async {
      final sent = await openOwned(tester, status: Status.stopped);
      await tapTerminal(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyX, platform: 'windows');
      await tester.pump();
      expect(tester.testTextInput.hasAnyClients, isFalse, reason: '끝난 세션은 텍스트 입력을 붙이지 않는다');
      expect(inputs(sent, 'tag-in'), isEmpty);
    });
  });

  group('테마', () {
    // M6.0: 테마 전환은 설정 창 "일반"에 있다.
    testWidgets('설정 창의 [라이트] [다크] [시스템] 전환', (tester) async {
      final theme = ThemeController(SettingsStore(null));
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await pumpApp(tester, sessions: [session('aaaa1111')], theme: theme);
      expect(paletteOf(tester), same(Palette.dark), reason: '기본은 시스템(다크)');

      await tester.tap(find.byKey(const ValueKey('topbar-settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-nav-appearance')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(ko.themeLight));
      await tester.pumpAndSettle();
      expect(theme.choice, ThemeChoice.light);
      expect(paletteOf(tester), same(Palette.light));

      await tester.tap(find.text(ko.themeDark));
      await tester.pumpAndSettle();
      expect(paletteOf(tester), same(Palette.dark));

      await tester.tap(find.text(ko.themeSystem));
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await tester.pumpAndSettle();
      expect(paletteOf(tester), same(Palette.light));
    });

    testWidgets('라이트에서도 넘치지 않고 크게 보기 터미널이 그려진다', (tester) async {
      final theme = ThemeController(SettingsStore(null));
      await theme.setChoice(ThemeChoice.light);
      await pumpApp(tester, sessions: [session('tag-9', tag: 'tag-9', status: Status.needsPermission, pending: answerable)], theme: theme);
      expect(paletteOf(tester), same(Palette.light));
      await tester.tap(find.byKey(const ValueKey('card-tag-9')));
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
      await theme.setConfirmExit(true);
      final owned = session('tag-9', tag: 'tag-9', status: Status.needsPermission, pending: answerable);
      final c = await pumpApp(tester, sessions: [owned], theme: theme, supervisor: sup);

      expect(find.text(ko.serverStarting), findsOneWidget);
      expect(find.byType(Sidebar), findsOneWidget);
      // 보드(카드)는 아직 없다. 사이드바 인박스에는 이름이 보인다.
      expect(find.byKey(const ValueKey('card-tag-9')), findsNothing);

      sup.set(LaunchPhase.ready);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('card-tag-9')));
      await tester.pump();
      await tester.pump();
      expect(find.byType(TerminalView), findsOneWidget);
      expect(find.textContaining(ko.permAllow), findsWidgets);

      final pending = tester.binding.handleRequestAppExit();
      await tester.pumpAndSettle();
      expect(find.text(ko.exitTitle(1)), findsOneWidget);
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

  group('사이드바 [⋯] → 메모리/Git 패널 (M5.3 × M5.5)', () {
    Future<void> openMenu(WidgetTester tester, String id) async {
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.byKey(ValueKey('project-$id'))));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('more-$id')));
      await tester.pumpAndSettle();
    }

    testWidgets('"메모리/Git 보기"는 그 프로젝트의 패널 시트를 연다. 거르기·보기 상태는 그대로', (tester) async {
      final c = await pumpApp(tester, sessions: [session('a', project: 'p1')]);
      await openMenu(tester, 'p2');
      expect(find.text(ko.projectsOpenPanelMenu), findsOneWidget, reason: '앱에서는 콜백이 연결되어 항목이 보인다');
      await tester.tap(find.text(ko.projectsOpenPanelMenu));
      await tester.pumpAndSettle();

      final sheet = tester.widget<ProjectPanelSheet>(find.byType(ProjectPanelSheet));
      expect(sheet.project.id, 'p2');
      expect(find.bySemanticsLabel(ko.panelTitle('web')), findsOneWidget);
      expect(c.filter, const AllFilter(), reason: '패널 열기는 거르기와 별개');
      expect(c.view, AppView.board);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(ProjectPanelSheet), findsNothing, reason: 'Esc로 닫힌다');
    });

    // 2026-11-30 의미 바뀜 (DESIGN.md 13장): 프로젝트 클릭은 거르기 대신 그 프로젝트를 연다. 패널은 여전히 열지 않는다.
    testWidgets('프로젝트 이름 클릭은 그 프로젝트를 열고 패널을 열지 않는다', (tester) async {
      final c = await pumpApp(tester, sessions: [session('a', project: 'p1')]);
      await tester.tap(find.text('web'));
      await tester.pumpAndSettle();
      expect(c.projectHome, 'p2');
      expect(c.filter, const ProjectFilter('p2'));
      expect(find.byType(ProjectPanelSheet), findsNothing);
    });
  });
}
