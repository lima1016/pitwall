// pitwall 데스크톱 앱 (DESIGN.md 9장 M5). 서버 REST/WebSocket API의 클라이언트.
// M5.1+: 서버가 없으면 띄우고, 창을 닫을 때 정리한다. M5.2: 터미널, 권한 버튼, 라이트 테마.

import 'dart:async';
import 'dart:io' show Platform, exit;
import 'dart:ui' show AppExitType;

import 'package:flutter/services.dart' show ServicesBinding;
import 'package:material_ui/material_ui.dart';

import 'diag/diag_recorder.dart';
import 'i18n/strings.dart';
import 'notify/desktop_notifier.dart';
import 'notify/desktop_shell.dart';
import 'pet/pet_controller.dart';
import 'pet/pet_overlay.dart';
import 'pet/pet_settings.dart';
import 'server/supervisor.dart';
import 'settings/app_settings.dart';
import 'settings/error_log.dart';
import 'state/board_controller.dart';
import 'state/jira_screen.dart' show JiraScreen;
import 'state/notices.dart';
import 'state/sidebar_tree.dart';
import 'theme/day_phase.dart';
import 'theme/palettes.dart';
import 'theme/tokens.dart';
import 'ui/terminal_faint.dart';
import 'ui/theme_art.dart';
import 'ui/approval_dock.dart';
import 'ui/beat.dart';
import 'ui/board_view.dart';
import 'ui/terminal_keep.dart';
import 'ui/terminal_pane.dart' show TerminalFontScope;
import 'ui/cleanup_offer.dart';
import 'ui/diag_controls.dart' show deleteStaleTerminalTrace;
import 'ui/team_channel.dart' show TeamPausedListener;
import 'ui/file_drop.dart';
import 'ui/jira_view.dart' show JiraScreenScope;
import 'ui/language_switcher.dart';
import 'ui/notice_bubble.dart';
import 'ui/project_panels.dart';
import 'ui/server_launch.dart';
import 'ui/sidebar.dart';
import 'ui/frame_cost.dart';
import 'ui/settings_dialog.dart';
import 'ui/setup.dart';
import 'ui/top_bar.dart';
import 'ui/update_dialog.dart';
import 'ui/whats_new.dart';
import 'update/release_notes.dart';
import 'update/update_controller.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (args.isNotEmpty && args.first == '--setup') {
    if (args.length != 3) exit(1);
    setLanguage(Platform.localeName.startsWith('ko') ? AppLanguage.ko : AppLanguage.en);
    runApp(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(brightness: Brightness.dark, fontFamily: F.sans),
        home: SetupPage(
          path: args[1],
          version: args[2],
          onExit: exit,
          allowDesktop: Platform.environment['PITWALL_NO_DESKTOP'] != '1',
        ),
      ),
    );
    return;
  }
  // 그리기가 무거운 PC를 알아 두고 펫 장 수를 줄인다(lib/ui/frame_cost.dart).
  FrameCost.start();
  // 잡은 오류를 %APPDATA%\pitwall\logs\app.log에 남긴다 (DESIGN.md M6.7). 기존 처리도 그대로 한다.
  ErrorLog(errorLogFile(Platform.environment)).install();
  final settings = SettingsStore.forEnvironment();
  // 설정 파일이 아직 없으면 새로 설치한 첫 실행이다(새 기능 카드를 띄우지 않는다). 다른 것이 쓰기 전에 본다.
  final firstRun = !(settings.file?.existsSync() ?? false);
  // 화면 언어를 가장 먼저 정한다. 아래 컨트롤러들이 만드는 문구도 이 언어를 쓴다.
  final language = LanguageController(settings);
  final supervisor = ServerSupervisor(settings: settings);
  final controller = BoardController(ensureServer: supervisor.ensure)
    ..firstRun = firstRun
    ..jiraViews = settings
    ..splitStore = settings
    ..agentStore = settings
    ..viewPrefs = settings
    ..reviewStore = settings
    ..permissionStore = settings
    ..start();
  diag.liveTerminals = () => controller.pty.liveViews;
  diag.terminalBuffers = FaintTerminal.liveBuffers;
  // 24시간 지난 터미널 출력 기록은 지운다(DESIGN.md 7장 10).
  unawaited(deleteStaleTerminalTrace());
  // 붙었던 서버가 죽으면 다시 띄운다 (DESIGN.md 7.2). 다시 붙으면 [이어서 하기]가 끊긴 세션을 보인다.
  supervisor.superviseConnection(
    changes: controller,
    up: () => controller.status == ConnectionStatus.open,
    down: () => controller.status == ConnectionStatus.serverDown,
    restart: controller.retry,
  );
  final theme = ThemeController(settings);
  // 사이드바 트리 펼침 상태는 같은 설정 파일에 저장한다.
  final tree = SidebarTree(settings);
  // 지워진 프로젝트의 펼침·순서는 디스크에서도 뺀다. 붙어 있을 때, 목록이 바뀔 때(새 리스트)만 본다.
  // 같은 연결에서 빠진 id만 지운다(다른 서버에 붙었을 때 그 서버에 없는 id를 지우지 않게).
  List<Object>? seenProjects;
  controller.addListener(() {
    final projects = controller.board.projects;
    if (controller.status != ConnectionStatus.open || identical(projects, seenProjects)) return;
    seenProjects = projects;
    tree.seeProjects(controller.connectionEpoch, {for (final p in projects) p.id});
  });
  // 펫. 설정은 같은 app_settings.json의 `pet`.
  final pet = PetController(board: controller, store: PetSettingsStore.shared(settings));
  // 커스텀 제목 표시줄의 창 명령.
  // 창에 파일을 끌어다 놓으면 놓은 자리의 터미널 칸에 경로를 넣는다 (DESIGN.md M6.6 "파일 끌어다 놓기").
  final chrome = WindowChrome()..onFilesDropped = (paths, at) => terminalDropTargets.dropPhysical(paths, at);
  // 앱 안 업데이트 (DESIGN.md M6.6, M6.8). 지난 업데이트 결과를 읽고 작업 폴더는 기다리지 않고 지우며,
  // 자동 확인이 켜져 있으면 시작 5초 뒤 한 번 GitHub에 묻는다. 설치 직전에는 쓰던 서버를 끈다.
  final update = UpdateController(store: settings, stopServer: () => supervisor.stopForUpdate())
    ..recover()
    ..scheduleAutoCheck();
  // 업데이트 뒤 처음 켤 때 한 번 보일 새 기능 (DESIGN.md M6.6 "새 기능"). 앱에 넣은 파일만 읽는다.
  final whatsNew = WhatsNew(notes: await loadReleaseNotes(), store: settings, firstRun: firstRun);
  runApp(
    PitwallApp(
      controller: controller,
      theme: theme,
      supervisor: supervisor,
      tree: tree,
      pet: pet,
      language: language,
      chrome: chrome,
      update: update,
      settings: settings,
      whatsNew: whatsNew,
    ),
  );
  unawaited(chrome.init());
  // Windows 알림·작업 표시줄 깜빡임·창 제목 배지. runApp 뒤라 채널을 쓸 수 있다.
  DesktopNotifier(controller: controller, shell: ChannelDesktopShell()).start();
}

/// 사이드바 [⋯] "메모리/Git 보기"가 부른다.
/// 프로젝트 이름 클릭(그 프로젝트 터미널 열기)과는 별개다. 그 사이 등록 해제된 프로젝트면 아무것도 하지 않는다.
void openProjectPanels(BuildContext context, BoardController controller, String projectId) {
  for (final pr in controller.board.projects) {
    if (pr.id == projectId) {
      unawaited(showProjectPanels(context, controller, pr));
      return;
    }
  }
}

/// 모양·글꼴 묶음을 바꾼다. 모서리([R])·제목 글꼴([F.title])은 빌드할 때 [Look.current]를 읽으므로,
/// 바뀌면 다음 프레임에 화면 전체를 다시 빌드한다(테마를 바꿀 때만, 드물다). 상태는 그대로 남는다.
void applyLook(Look look) {
  if (identical(Look.current, look)) return;
  Look.current = look;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    void mark(Element e) {
      e.markNeedsBuild();
      e.visitChildren(mark);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(mark);
  });
}

/// 팔레트 하나로 Material 테마를 만든다. 위젯은 `context.pal`로 같은 값을 읽는다.
ThemeData themeFor(Palette p) {
  final base = ThemeData(brightness: p.brightness, useMaterial3: true);
  return base.copyWith(
    extensions: [p],
    scaffoldBackgroundColor: p.bg,
    canvasColor: p.bg,
    colorScheme: base.colorScheme.copyWith(primary: p.brand, surface: p.panel, onSurface: p.fg, error: p.bad),
    textTheme: base.textTheme.apply(
      fontFamily: p.look.family ?? F.sans,
      fontFamilyFallback: p.look.family == null ? F.sansFallback : const [F.sans, ...F.sansFallback],
      bodyColor: p.fg,
      displayColor: p.fg,
    ),
    iconTheme: IconThemeData(color: p.muted),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: p.surfaceHover,
        borderRadius: BorderRadius.circular(R.sm),
        border: Border.all(color: p.line),
      ),
      textStyle: F.text(size: 12, color: p.fg2),
    ),
    textSelectionTheme: TextSelectionThemeData(selectionColor: p.ring, cursorColor: p.accent),
    dialogTheme: DialogThemeData(backgroundColor: p.surface),
  );
}

class PitwallApp extends StatelessWidget {
  const PitwallApp({
    super.key,
    required this.controller,
    required this.theme,
    this.supervisor,
    this.tree,
    this.pet,
    this.language,
    this.chrome,
    this.update,
    this.settings,
    this.whatsNew,
    this.dayClock,
  });
  final BoardController controller;

  /// 창 명령(끌기·창 버튼). 없으면(테스트) 창 버튼 줄과 끌기가 없다.
  final WindowChrome? chrome;
  final ThemeController theme;

  /// 화면 언어. 없으면(테스트) 언어 전환이 없고 지금 사전(테스트 기본 한국어)을 그대로 쓴다.
  final LanguageController? language;

  /// 사이드바 트리 펼침 상태. 없으면(테스트) 사이드바가 저장하지 않는 자체 상태를 쓴다.
  final SidebarTree? tree;

  /// 없으면(테스트) 서버 자동 실행·종료 확인을 붙이지 않는다.
  final ServerSupervisor? supervisor;

  /// 없으면(테스트) 펫 오버레이와 사이드바 아래쪽 펫 버튼(빠른 패널)이 없다.
  final PetController? pet;

  /// 앱 안 업데이트 (DESIGN.md M6.6). 없으면(테스트) 업데이트 줄과 알약이 없다.
  final UpdateController? update;

  /// 앱 설정 파일 (설정 창의 알림 켬/끔 저장). 없으면(테스트) 저장하지 않는다.
  final SettingsStore? settings;

  /// 새 기능 카드와 설정 창 기록. 없으면(테스트) 둘 다 없다.
  final WhatsNew? whatsNew;

  /// 숲 풍경의 시간대. 없으면 PC 시계를 본다.
  final DayClock? dayClock;

  @override
  Widget build(BuildContext context) {
    final sup = supervisor;
    final lang = language;
    final app = ListenableBuilder(
      listenable: theme,
      builder: (context, _) {
        // 뼈대(사이드바)는 `controller.shell`만 듣는다: 세션의 활동 글자만 바뀐 갱신(작업 중 hook 대부분)에는
        // 다시 빌드하지 않는다. 가운데 영역도 `controller.content`만 듣고, 활동 줄·시간 글자는 그 작은 위젯
        // (`LiveSession`)만 다시 그린다. 터미널·보드 전체가 hook마다 다시 빌드되지 않는다 (DESIGN.md M6.7).
        // 사이드바 접기(8.1 "사이드바 접기")는 `tree`가 기억한다. 없으면(테스트) 늘 펼침, 접기 버튼도 없다.
        // 대화상자는 MaterialApp 안쪽 context로 연다(사이드바 빌더의 context).
        void openSettings(BuildContext context, {SettingsSection? section, Set<String>? expand}) => showSettingsDialog(
          context,
          controller: controller,
          theme: theme,
          language: language,
          update: update,
          settings: settings,
          whatsNew: whatsNew,
          section: section,
          expandVersions: expand,
          onStopAll: sup != null && sup.ownsServer
              ? () async {
                  // 서버가 이미 꺼졌으면(noServer) 끌 세션도 없다: 평소처럼 닫는다.
                  if (await sup.stopAll() != StopAllResult.listFailed) {
                    await ServicesBinding.instance.exitApplication(AppExitType.required);
                  } else if (context.mounted) {
                    NoticeScope.read(context)?.show(
                      AppNotice(id: 'stop-all-failed', title: L.stopAllFailed, tone: NoticeTone.bad),
                    );
                  }
                }
              : null,
        );
        // ⚙에 업데이트 점이 있으면(#273 U2) 설정 [업데이트] 칸을 바로 연다.
        void openSettingsOrUpdate(BuildContext context) =>
            openSettings(context, section: updatePending(update) ? SettingsSection.update : null);
        Beat.idleAfter = Duration(seconds: theme.performance.seconds);
        final mode = theme.performance;
        controller.pty.nextOutputInterval = () => mode.outputDelay(heavy: FrameCost.heavy);
        TerminalKeep.of(controller.pty)
          ..capacity = theme.performance.keep
          ..scrollback = theme.terminalScrollback;
        final tree = this.tree;
        Widget body = ListenableBuilder(
          listenable: Listenable.merge([controller.shell, ?tree]),
          builder: (context, _) {
            chrome?.onOpenSettings = () {
              if (context.mounted && ModalRoute.isCurrentOf(context) == true) openSettings(context);
            };
            // 사이드바·가운데·창 버튼 줄·펫은 각자 RepaintBoundary 안에 둔다: 한쪽이 움직여도(펫 프레임,
            // 인박스 시간 글자) 다른 쪽 글자를 다시 칠하지 않는다 (DESIGN.md 13장 2026-12-01 "앱 성능 2차").
            // Jira 화면이 열려 있는 동안만 Jira 화면 상태를 두고 사이드바(Jira 메뉴)와 가운데에 같이 준다
            // (DESIGN.md M6.5-J3 사이드바 하나).
            return JiraScreenScope(
              api: controller.jiraWorkspaceApi,
              create: jiraOpen(controller) ? () => newJiraScreen(controller) : null,
              builder: (context, jira) {
                final main = _MainSlot(controller: controller, jira: jira);
                // 상단 바가 없다 (8장 "상단 바 없음", 2026-12-05): 사이드바가 창 높이 전체를 쓰고 맨 위에 로고,
                // 맨 아래 세션 수 줄. 접으면 좁은 띠. 창 버튼은 가운데 영역 위 줄.
                return _SidebarLayout(
                  tree: tree,
                  builder: (collapsed, toggle, overlay) {
                    final sidebar = RepaintBoundary(
                      child: collapsed
                          ? SidebarRail(
                              controller: controller,
                              chrome: chrome,
                              update: update,
                              onOpenSettings: () => openSettingsOrUpdate(context),
                              onExpand: toggle,
                            )
                          : Sidebar(
                              showArt: theme.showArt,
                              controller: controller,
                              tree: tree,
                              onNavigate: overlay ? toggle : null,
                              jira: jira,
                              onOpenPanels: (id) => openProjectPanels(context, controller, id),
                              update: update,
                              onOpenSettings: () => openSettingsOrUpdate(context),
                              header: SidebarHeader(controller: controller, chrome: chrome, onCollapse: toggle),
                            ),
                    );
                    final row = Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (overlay) const SizedBox(width: SidebarRail.width) else sidebar,
                        Expanded(
                          child: WindowStripScope(
                            controller: controller,
                            chrome: chrome,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                // 화면 머리 줄(탭 줄)이 맨 위 줄을 겸하면 이 줄을 두지 않는다 (2026-12-05 "맨 위 줄 하나").
                                ListenableBuilder(
                                  listenable: controller.content,
                                  builder: (context, _) => mainOwnsTopRow(controller)
                                      ? const SizedBox.shrink()
                                      : RepaintBoundary(
                                          child: WindowStrip(controller: controller, chrome: chrome),
                                        ),
                                ),
                                Expanded(
                                  child: sup == null
                                      ? main
                                      : LaunchGate(supervisor: sup, onRetry: controller.retry, child: main),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    );
                    // 펫이 없거나 꺼져 있으면 알림 말풍선과 권한 팝업은 사이드바 아래 펫 아이콘 위(접힌 띠면 띠 옆)에 뜬다 (#273).
                    // 펫이 켜져 있으면 펫 오버레이가 펫 머리 위에 그린다.
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        if (theme.showArt)
                          ThemeArt(
                            sidebarWidth: collapsed || overlay ? SidebarRail.width : Sidebar.width,
                            clock: dayClock,
                          ),
                        row,
                        if (overlay)
                          Positioned(
                            left: 0,
                            top: 0,
                            bottom: 0,
                            width: Sidebar.width,
                            child: TapRegion(
                              groupId: _overlaySidebar,
                              onTapOutside: (_) => toggle!(),
                              child: Material(color: context.pal.bg, elevation: 10, child: sidebar),
                            ),
                          ),
                        // 접거나 펴도 권한 팝업의 상태(적던 거부 사유)가 남게 위젯 구조를 같게 둔다.
                        Positioned(
                          left: collapsed ? SidebarRail.width + 8 : 8,
                          top: 10,
                          bottom: collapsed ? 10 : 42,
                          child: TapRegion(
                            // 겹쳐 뜬 사이드바의 바깥이 아니다: 누르는 순간 사이드바가 닫혀 버튼이 옮겨 가지 않게.
                            groupId: _overlaySidebar,
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.end,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SizedBox(
                                  width: collapsed ? null : Sidebar.width - 16,
                                  child: NoticeDock(pet: this.pet, collapsed: collapsed, width: Sidebar.width - 16),
                                ),
                                Flexible(child: ApprovalDock(tailInset: collapsed ? null : Sidebar.width - 16 - 42)),
                              ],
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                );
              },
            );
          },
        );
        body = ApprovalDockHost(child: body);
        // 펫은 셸 위 오버레이 한 곳에서만 얹는다. 펫 바깥은 hit test 대상이 아니다 (8.1 "펫 (앱)").
        final pet = this.pet;
        if (pet != null) {
          body = PetScope(
            controller: pet,
            child: Stack(
              fit: StackFit.expand,
              children: [
                body,
                PetLayer(pet: pet),
              ],
            ),
          );
        }
        final wn = whatsNew;
        if (wn != null) {
          body = WhatsNewOverlay(
            whatsNew: wn,
            onShowAll: (context, versions) =>
                openSettings(context, section: update == null ? null : SettingsSection.update, expand: versions),
            child: body,
          );
        }
        if (sup != null) body = ExitGuard(supervisor: sup, confirm: theme.confirmExit, child: body);
        final (light, dark) = palettesOf(theme.palette);
        applyLook(light.look);
        return MaterialApp(
          title: L.appName,
          debugShowCheckedModeBanner: false,
          theme: themeFor(light),
          darkTheme: themeFor(dark),
          themeMode: theme.palette.isPanorama
                ? (light.brightness == Brightness.dark ? ThemeMode.dark : ThemeMode.light)
                : theme.choice.mode,
          // 테마 전환은 즉시 바꾼다 (보간된 중간 색은 의미가 없다).
          themeAnimationDuration: Duration.zero,
          // 알림 목록은 Navigator 위에 둔다: 설정 창 같은 대화상자에서도 같은 목록에 넣는다 (#273).
          // 세션 터미널 글꼴 크기도 Navigator 위에 둔다: 설정 창에서 바꾸면 열린 터미널에 바로 보인다 (#338).
          builder: (context, child) => TerminalFontScope(
            theme: theme,
            child: NoticeHost(saveFailed: settings?.saveFailed, child: child!),
          ),
          home: Scaffold(
            body: CleanupOfferListener(
              controller: controller,
              child: TeamPausedListener(
                controller: controller,
                child: update == null
                    ? body
                    : RecoveredUpdateNotice(
                        update: update!,
                        child: UpdateAvailableNotice(update: update!, board: controller, child: body),
                      ),
              ),
            ),
          ),
        );
      },
    );
    // 언어를 바꾸면 앱 전체(대화상자 포함)를 바로 다시 그린다. 재시작은 필요 없다.
    return lang == null ? app : LanguageScope(controller: lang, child: app);
  }
}

/// 겹쳐 뜬 사이드바와 그 아래 말풍선 자리를 한 묶음으로 보는 [TapRegion] 이름.
const _overlaySidebar = 'overlay-sidebar';

/// 가운데 영역. [BoardController.content]가 울릴 때만 다시 빌드한다. 사이드바([BoardController.shell]·트리)만
/// 바뀌어 바깥 빌더가 다시 돌아도 같은 위젯을 돌려주어 터미널 칸까지 다시 빌드하지 않는다 (렉 개선 2026-12-08).
class _MainSlot extends StatefulWidget {
  const _MainSlot({required this.controller, required this.jira});
  final BoardController controller;
  final JiraScreen? jira;

  @override
  State<_MainSlot> createState() => _MainSlotState();
}

class _MainSlotState extends State<_MainSlot> {
  Widget? _child;
  late final AppLifecycleListener _life;

  void _visibility(AppLifecycleState? state) {
    widget.controller.pty
      ..setForeground(state == null || state == AppLifecycleState.resumed)
      ..setHidden(state == AppLifecycleState.hidden || state == AppLifecycleState.paused);
  }

  /// 숨은 탭 시계([TerminalKeep.hiddenFor]). 크게 보기를 떠나도 이 칸이 있는 동안 돈다.
  VoidCallback? _keepClock;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onStateChange: _visibility);
    _visibility(WidgetsBinding.instance.lifecycleState);
    _keepClock = TerminalKeep.of(widget.controller.pty).attach();
  }

  @override
  void dispose() {
    _life.dispose();
    _keepClock?.call();
    super.dispose();
  }

  @override
  void didUpdateWidget(_MainSlot old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, widget.controller)) {
      _visibility(WidgetsBinding.instance.lifecycleState);
      _keepClock?.call();
      _keepClock = TerminalKeep.of(widget.controller.pty).attach();
    }
    if (!identical(old.controller, widget.controller) || !identical(old.jira, widget.jira)) _child = null;
  }

  @override
  Widget build(BuildContext context) => _child ??= RepaintBoundary(
    child: ListenableBuilder(
      listenable: widget.controller.content,
      builder: (context, _) => MainArea(controller: widget.controller, jira: widget.jira),
    ),
  );
}

/// 좁은 창에서만 별도로 펼침을 기억한다. 창 크기 변경은 저장 설정을 건드리지 않는다.
class _SidebarLayout extends StatefulWidget {
  const _SidebarLayout({required this.tree, required this.builder});
  final SidebarTree? tree;
  final Widget Function(bool, VoidCallback?, bool) builder;

  @override
  State<_SidebarLayout> createState() => _SidebarLayoutState();
}

class _SidebarLayoutState extends State<_SidebarLayout> {
  bool expanded = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.sizeOf(context).width >= 760) expanded = false;
  }

  @override
  Widget build(BuildContext context) {
    final tree = widget.tree;
    if (tree == null || MediaQuery.sizeOf(context).width >= 760) {
      return widget.builder(tree?.collapsed ?? false, tree?.toggleCollapsed, false);
    }
    return widget.builder(!expanded, () => setState(() => expanded = !expanded), expanded);
  }
}
