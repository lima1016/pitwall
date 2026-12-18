// 가운데 영역: 화면마다 다른 머리줄, 세션 카드 그리드, 크게 보기, 팀 채널, 대시보드, Jira 화면(가운데 | 상세), 서버 없음 화면.

import 'dart:math' as math;

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../api/launch_types.dart';
import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/board_state.dart';
import '../state/jira_screen.dart';
import '../state/jira_team.dart' show JiraEasyStore;
import '../state/status_groups.dart';
import '../theme/tokens.dart';
import 'board_worktrees.dart';
import 'diff_review.dart';
import 'common.dart';
import 'context_menu.dart' show ContextMenuRegion;
import 'dialog_kit.dart' show showConfirm;
import 'dashboard.dart';
import 'jira/jira_common.dart' show jiraBranchFor, jiraFirstPrompt;
import 'jira/jira_session_chip.dart' show JiraSessionSource;
import 'jira_view.dart';
import 'new_session_dialog.dart' show pwMenuItemStyle, pwMenuStyle, showNewSessionDialog;
import 'session_rename_dialog.dart' show askSessionName;
import 'stop_confirm.dart' show confirmStopSession;
import 'focus_screen.dart';
import 'hooks_connect.dart';
import 'live_session.dart';
import 'permission_actions.dart';
import 'approval_inbox.dart';
import 'project_home.dart';
import 'race_standings.dart' show RaceHeading;
import 'session_card.dart';
import 'team_channel.dart' show TeamChannelScreen;
import 'terminal_keep.dart' show TerminalKeep;
import 'terminal_pane.dart';
import 'top_bar.dart' show WindowTopRow, openNewSession;

bool _live(BoardController c) => c.status == ConnectionStatus.open || c.status == ConnectionStatus.reconnecting;

/// Jira 화면이 열려 있다: 연결됐고, 화면이 Jira이고, Jira 계정이 있다. 셸이 이때만 [JiraScreen]을 둔다.
bool jiraOpen(BoardController c) => _live(c) && c.view == AppView.jira && c.jira.hasJira;

/// 프로젝트 빈 화면의 프로젝트. 그 사이 등록 해제됐으면 null (보드를 보인다).
ProjectSummary? homeProjectOf(BoardController c) {
  final id = c.projectHome;
  if (id == null) return null;
  for (final pr in c.board.projects) {
    if (pr.id == id) return pr;
  }
  return null;
}

/// 가운데 화면의 머리 줄(보드·대시보드 머리 줄, 크게 보기·분할의 위 칸 탭 줄, Jira 머리 줄)이 창 맨 위 줄을 겸한다:
/// 셸은 창 버튼 줄을 따로 두지 않는다 (2026-12-05 "맨 위 줄 하나"). [MainArea]가 화면을 고르는 조건과 같다.
/// 프로젝트 빈 화면도 이름·[+] 줄이 겸한다. 연결 전은 창 버튼 줄을 그대로 둔다.
bool mainOwnsTopRow(BoardController c) => _live(c);

/// Jira 화면을 열 때 셸이 만든다 ([JiraScreenScope]). 닫으면 버린다.
JiraScreen newJiraScreen(BoardController c) => JiraScreen(
  jira: c.jira,
  api: c.jiraWorkspaceApi,
  store: c.jiraViews,
  easyStore: switch (c.jiraViews) {
    final JiraEasyStore s => s,
    _ => null,
  },
);

class MainArea extends StatelessWidget {
  const MainArea({super.key, required this.controller, this.jira});
  final BoardController controller;

  /// Jira 화면 상태. Jira 화면이 열려 있을 때만 있다 ([jiraOpen]). 왼쪽 메뉴는 사이드바가 같은 상태로 그린다.
  final JiraScreen? jira;

  /// 테스트용: 디버그 빌드에서 [build]가 불린 횟수 (렉 개선 2026-12-08: 사이드바만 바뀌면 다시 빌드하지 않는다).
  @visibleForTesting
  static int debugBuilds = 0;

  @override
  Widget build(BuildContext context) {
    assert(() {
      debugBuilds++;
      return true;
    }());
    final focused = controller.focused;
    final live = _live(controller);
    // 탭이 닫힌 숨은 터미널은 뗀다(탭 목록이 바뀌면 이 빌드가 돈다).
    TerminalKeep.of(controller.pty)
      ..isOpen = controller.tagHasTab
      ..retain(controller.tagHasTab);
    final jira = this.jira;
    // 크게 보기는 머리줄 없이 탭 줄부터 (DESIGN.md 13장 2026-12-01). 돌아가기는 사이드바 "전체 세션".
    final Widget? leading;
    final Widget body;
    if (!live) {
      leading = const SizedBox.shrink();
      body = controller.status == ConnectionStatus.serverDown
          ? ServerDownView(
              reason: controller.downReason,
              onRetry: controller.retry,
              showHint: controller.ensureServer == null,
            )
          : const Center(child: _Spinner());
    } else if (jira != null && jiraOpen(controller)) {
      // Jira 작업 공간 (DESIGN.md M6.5-J1·J2·J3). 대시보드와 같이 크게 보기보다 우선한다. 왼쪽 메뉴는 사이드바 자리.
      // 머리줄 없음: Jira 가운데 머리 줄이 창 맨 위 줄을 겸한다 (2026-12-05).
      leading = null;
      body = JiraView(
        key: const ValueKey('jira-view'),
        screen: jira,
        sessions: JiraSessionSource(
          changes: controller,
          sessions: () => controller.board.sessions,
          open: controller.openSession,
        ),
        onStartWorktree: (d) => showNewSessionDialog(
          context,
          controller,
          initialBranch: jiraBranchFor(d.row.key, d.row.summary),
          initialPrompt: jiraFirstPrompt(d),
          initialLocation: LaunchLocation.newWorktree,
        ),
      );
    } else if (controller.view == AppView.dashboard) {
      // 대시보드가 크게 보기보다 우선한다.
      leading = null;
      body = Dashboard(key: const ValueKey('dashboard'), controller: controller);
    } else if (controller.teamChannel case final t?) {
      // 팀 채널: 가운데 전체 (DESIGN.md 4.9). 채널 머리줄이 창 맨 위 줄을 겸한다. 오른쪽 패널 없음.
      leading = null;
      body = TeamChannelScreen(key: ValueKey('team-channel-$t'), controller: controller, teamId: t);
    } else if (focused != null) {
      leading = null;
      body = FocusScreen(controller: controller, session: focused);
    } else if (homeProjectOf(controller) case final pr?) {
      // 살아 있는 세션이 없는 프로젝트: 터미널 자리에 빈 화면. 이름·[+] 줄이 창 맨 위 줄을 겸한다.
      leading = null;
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          WindowTopRow(
            child: ProjectHomeHeader(project: pr, controller: controller),
          ),
          Expanded(
            child: ProjectHome(key: ValueKey('home-${pr.id}'), controller: controller, project: pr),
          ),
        ],
      );
    } else {
      // 머리 줄(제목·요약·필터·보기 전환)이 창 맨 위 줄을 겸하고 창 폭 끝까지 간다 (2026-12-05 "맨 위 줄 하나").
      leading = null;
      // hook이 없거나 경로가 낡았으면 보드(빈 상태 포함) 위에 연결 카드.
      // 오른쪽에 worktree 패널 (13장 2026-12-01: worktree는 대시보드가 아니라 "전체 세션" 보드에서 본다). 머리 줄 아래부터.
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          WindowTopRow(child: BoardHead(controller: controller)),
          Expanded(
            child: BoardWithWorktrees(
              controller: controller,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  HooksConnectCard(controller: controller),
                  Expanded(child: BoardGrid(controller: controller)),
                ],
              ),
            ),
          ),
        ],
      );
    }
    final error = controller.actionError;
    // hook이 없으면 처음 한 번 연결 창을 바로 연다.
    return HooksAutoPrompt(
      controller: controller,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (leading != null) TopBar(leading: leading),
          Expanded(
            child: ErrorBannerHost(
              message: error,
              onClose: controller.clearActionError,
              child: ApprovalPopupHost(controller: controller, child: body),
            ),
          ),
        ],
      ),
    );
  }
}

/// 가운데 영역 머리줄 (크게 보기·대시보드·프로젝트 빈 화면). 화면마다 내용이 다르다.
class TopBar extends StatelessWidget {
  const TopBar({super.key, required this.leading});
  final Widget leading;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      height: S.topbarH,
      padding: const EdgeInsets.symmetric(horizontal: S.s3),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: Row(children: [Expanded(child: leading)]),
    );
  }
}

class _Spinner extends StatelessWidget {
  const _Spinner();

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        RunSpinner(size: 20, color: p.accent),
        const SizedBox(height: S.s3),
        Text(L.connConnecting, style: F.text(size: 13, color: p.muted)),
      ],
    );
  }
}

class ServerDownView extends StatelessWidget {
  const ServerDownView({super.key, required this.reason, required this.onRetry, this.showHint = true});
  final DownReason? reason;
  final VoidCallback onRetry;

  /// "터미널에서 실행" 안내. 앱이 서버를 스스로 띄울 수 있으면([다시 시도]가 띄운다) 보이지 않는다.
  final bool showHint;

  @override
  Widget build(BuildContext context) {
    final detail = switch (reason) {
      DownReason.noRuntime => L.reasonNoRuntime,
      DownReason.badRuntime => L.reasonBadRuntime,
      DownReason.unreachable => L.reasonUnreachable,
      DownReason.unauthorized => L.reasonUnauthorized,
      null => null,
    };
    return EmptyState(
      icon: Icons.power_settings_new,
      title: L.serverDownTitle,
      lines: [?detail, if (showHint) L.serverDownHint],
      action: PwButton(label: L.retry, icon: Icons.refresh, onPressed: onRetry),
    );
  }
}

/// 보: 머리줄(제목·요약·필터·보기 전환) + 상태 묶음
/// (나를 기다림 / 작업 중 / 완료). 카드 보기에서는 대기·작업 중이 카드, 완료가 목록 줄. 목록 보기는 모두 줄.
class BoardGrid extends StatelessWidget {
  const BoardGrid({super.key, required this.controller});
  final BoardController controller;

  static const _minCard = 330.0;
  static const _gap = 12.0;
  static const _padX = 28.0;

  /// 카드 오른쪽 클릭 메뉴: 사이드바 세션 메뉴와 같다. 새 그룹 만들기는 사이드바 트리에서만 한다.
  List<Widget> _cardMenu(BuildContext context, Session s) {
    final groups = [
      for (final pr in controller.board.projects)
        if (pr.id == s.projectId) ...pr.groups,
    ];
    final current = groups.any((g) => g.id == s.group) ? s.group : null;
    Widget group(String label, String? id, {IconData? icon}) => MenuItemButton(
      style: pwMenuItemStyle(context),
      leadingIcon: Icon(current == id ? Icons.check : icon, size: 15),
      onPressed: current == id ? null : () => controller.moveToGroup(s, id),
      child: Text(label),
    );
    return [
      if (groups.isNotEmpty)
        SubmenuButton(
          style: pwMenuItemStyle(context),
          menuStyle: pwMenuStyle(context, minWidth: 160),
          leadingIcon: const Icon(Icons.folder_outlined, size: 15),
          menuChildren: [
            for (final g in groups) group(g.name, g.id),
            if (current != null) group(L.groupOut, null, icon: Icons.folder_off_outlined),
          ],
          child: Text(L.groupMoveTo),
        ),
      MenuItemButton(
        style: pwMenuItemStyle(context),
        leadingIcon: const Icon(Icons.edit_outlined, size: 15),
        onPressed: () async {
          final picked = await askSessionName(context, s);
          if (picked != null) await controller.renameSession(s, picked.$1);
        },
        child: Text(L.tabRename),
      ),
      MenuItemButton(
        style: pwMenuItemStyle(context),
        leadingIcon: const Icon(Icons.copy_outlined, size: 15),
        onPressed: () => Clipboard.setData(ClipboardData(text: s.workspace)),
        child: Text(L.tabCopyPath),
      ),
      if (s.canStop && !controller.isStopping(s)) ...[
        const Divider(height: 9),
        MenuItemButton(
          style: pwMenuItemStyle(context, danger: true),
          leadingIcon: const Icon(Icons.stop_circle_outlined, size: 15),
          onPressed: () => confirmStopSession(context, controller, s),
          child: Text(L.sessionStop),
        ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final board = controller.board;
    final filter = controller.filter;
    final list = board.filtered(filter);
    final friends = p.look == Look.sketchbook && (TerminalFontScope.maybeOf(context)?.showArt ?? true);
    if (list.isEmpty) {
      // 범위 전체가 비었으면 [+ 새 세션], 필터로 비었으면 제목·설명만 (8.1 "M6.0 UI 개편" 빈 상태).
      // hook 설치는 명령 칩 대신 위 연결 카드가 맡는다(#40).
      final all = filter is AllFilter;
      final action = all
          ? PwButton(
              key: const ValueKey('empty-new-session'),
              label: L.newSession,
              icon: Icons.add,
              onPressed: () => openNewSession(context, controller),
            )
          : null;
      if (action != null && friends) {
        return Align(
          alignment: const Alignment(0, .55),
          child: Tooltip(message: L.boardEmpty, child: action),
        );
      }
      return EmptyState(
        icon: all ? Icons.terminal : Icons.filter_alt_outlined,
        title: all ? L.boardEmptyTitle : L.boardEmptyFilteredTitle,
        lines: [all ? L.boardEmpty : L.boardEmptyFiltered],
        action: action,
      );
    }
    final groups = splitByStatus(list);
    final only = controller.boardGroup;
    final listMode = controller.boardList;
    final now = DateTime.now();

    Widget card(Session s) => ContextMenuRegion(
      key: ValueKey('card-menu-${s.key}'),
      menuChildren: _cardMenu(context, s),
      child: SessionCard(
        key: ValueKey('card-${s.key}'),
      session: s,
      projectName: board.projectName(s.projectId),
      onOpen: () => controller.openSession(s),
      answering: controller.isAnswering(s),
      onAnswer: (d, m) => controller.answerPermission(s, d, message: m),
      dismissing: controller.isDismissing(s),
      onDismiss: () => controller.dismissSession(s),
      now: now,
      live: controller,
      ),
    );

    Widget rows(List<Session> sessions) => Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: p.cardFill,
        borderRadius: BorderRadius.circular(p.look.scenery ? R.lg : 10),
        border: Border.all(color: p.line),
      ),
      child: Column(
        children: [
          for (var i = 0; i < sessions.length; i++)
            SessionRow(
              key: ValueKey('row-${sessions[i].key}'),
              first: i == 0,
              session: sessions[i],
              projectName: board.projectName(sessions[i].projectId),
              onOpen: () => controller.openSession(sessions[i]),
              dismissing: controller.isDismissing(sessions[i]),
              onDismiss: () => controller.dismissSession(sessions[i]),
              now: now,
              live: controller,
              unseen: controller.isUnseenDone(sessions[i]),
              onAdopt: controller.canAdopt(sessions[i]) ? () => controller.adoptSession(sessions[i]) : null,
              adopting: controller.isAdopting(sessions[i].id),
              onResume: controller.canResumeEnded(sessions[i]) ? () => controller.resumeEnded(sessions[i]) : null,
              resuming: controller.isResuming(sessions[i].id),
            ),
        ],
      ),
    );

    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth - _padX * 2;
        final cols = ((width + _gap) / (_minCard + _gap)).floor().clamp(1, p.look.scenery ? 2 : 6);
        final cardWidth = ((width - _gap * (cols - 1)) / cols).floorToDouble();
        // 그랑프리는 응답이 필요한 세션을 프로젝트와 관계없이 한 묶음으로 올린다.
        // 보이는 줄만 만든다(#199): 머리줄·프로젝트 머리줄·카드 한 줄·완료 목록을 각각 한 항목으로 두고 ListView가 필요한 것만 짓는다.
        // 제목 줄은 화면 맨 위 줄([BoardHead])에 있다. 본문은 상태 탭부터.
        final items = <Widget Function()>[
          () => Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: _BoardStatusTabs(
              key: const ValueKey('board-status-tabs'),
              controller: controller,
              list: list,
              counts: {for (final g in StatusGroup.values) g: groups[g]!.length},
              total: list.length,
            ),
          ),
        ];
        void section(Widget header, List<Session> sessions) {
          final active = [
            for (final s in sessions)
              if (statusGroupOf(s.status) != StatusGroup.done) s,
          ];
          final done = [
            for (final s in sessions)
              if (statusGroupOf(s.status) == StatusGroup.done) s,
          ];
          items.add(() => Padding(padding: const EdgeInsets.only(bottom: 10), child: header));
          if (listMode) {
            items.add(() => rows(sessions));
          } else {
            // 카드는 줄마다 한 항목. 한 줄의 높이는 그 줄에서 가장 큰 카드(전의 Wrap과 같다).
            for (var i = 0; i < active.length; i += cols) {
              final line = active.sublist(i, math.min(i + cols, active.length));
              final last = i + cols >= active.length;
              items.add(
                () => Padding(
                  padding: EdgeInsets.only(bottom: last && done.isEmpty ? 0 : _gap),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var j = 0; j < line.length; j++) ...[
                        if (j > 0) const SizedBox(width: _gap),
                        SizedBox(width: cardWidth, child: card(line[j])),
                      ],
                    ],
                  ),
                ),
              );
            }
            if (done.isNotEmpty) items.add(() => rows(done));
          }
          items.add(() => const SizedBox(height: 22));
        }

        if (p.look.scenery) {
          Widget heading(StatusGroup group) {
            final (title, icon, color) = switch (group) {
              StatusGroup.waiting => (L.inboxTitle, Icons.notifications_none, p.hot),
              StatusGroup.working => (L.groupWorking, Icons.spa_outlined, p.run),
              StatusGroup.ready => (L.groupReady, Icons.grass_rounded, p.ready),
              StatusGroup.done => (L.groupDone, Icons.eco_outlined, p.ok),
            };
            return Align(
              alignment: Alignment.centerLeft,
              child: DecoratedBox(
                decoration: BoxDecoration(color: p.bg.withValues(alpha: .91), borderRadius: BorderRadius.circular(R.md)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 6),
                  child: Row(
                    key: ValueKey('forest-group-${group.name}'),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 18, color: color),
                      const SizedBox(width: 8),
                      Text(title, style: F.title(size: 16, weight: 600, color: p.fg)),
                      const SizedBox(width: 8),
                      Text('${groups[group]!.length}', style: F.code(size: 13, color: color)),
                    ],
                  ),
                ),
              ),
            );
          }

          bool visible(StatusGroup g) => (only == null || only == g) && groups[g]!.isNotEmpty;
          if (visible(StatusGroup.waiting)) {
            section(heading(StatusGroup.waiting), groups[StatusGroup.waiting]!);
          }
          final rest = [for (final g in StatusGroup.values) if (g != StatusGroup.waiting && visible(g)) g];
          Widget column(StatusGroup g) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [heading(g), const SizedBox(height: 10), rows(groups[g]!)],
          );
          if (!listMode && rest.length == 2 && width >= 800) {
            items.add(() => Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [Expanded(child: column(rest.first)), const SizedBox(width: 16), Expanded(child: column(rest.last))],
            ));
          } else {
            for (final g in rest) {
              items.add(() => Padding(padding: const EdgeInsets.only(bottom: 18), child: column(g)));
            }
          }
        } else if (p.racing) {
          for (final group in StatusGroup.values) {
            final sessions = groups[group]!;
            if (sessions.isEmpty || (only != null && only != group)) continue;
            final (title, color) = switch (group) {
              StatusGroup.waiting => (L.inboxTitle, p.hot),
              StatusGroup.working => (L.groupWorking, p.run),
              StatusGroup.ready => (L.groupReady, p.ready),
              StatusGroup.done => (L.groupDone, p.ok),
            };
            section(
              Align(
                alignment: Alignment.centerLeft,
                child: DecoratedBox(
                  decoration: BoxDecoration(color: p.panelFill, borderRadius: BorderRadius.circular(R.xs)),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(6, 3, 10, 3),
                    child: RaceHeading('$title   ${sessions.length}', key: ValueKey('race-group-${group.name}'), color: color),
                  ),
                ),
              ),
              sessions,
            );
          }
        } else {
          final projects = groupByProject(only == null ? list : groups[only]!, [
            for (final pr in board.projects) pr.id,
          ]);
          for (final pg in projects) {
            section(
              _ProjectHeader(
                key: ValueKey('board-project-${pg.projectId ?? '-'}'),
                name: board.projectName(pg.projectId) ?? L.projectsUnclassified,
                sessions: pg.sessions,
              ),
              pg.sessions,
            );
          }
        }
        return ListView.builder(
          padding: const EdgeInsets.fromLTRB(_padX, 18, _padX, 28),
          itemCount: items.length,
          itemBuilder: (context, i) => items[i](),
        );
      },
    );
  }
}

/// 지금 범위에 끝난 세션이 있으면 [끝난 세션 지우기] (확인 후 하나씩 기존 DELETE). [compact]면 아이콘만(툴팁).
Widget? _clearFinished(BuildContext context, BoardController controller, List<Session> scope, {bool compact = false}) {
  final finished = [
    for (final s in scope)
      if (s.status.isFinished) s,
  ];
  if (finished.isEmpty) return null;
  final p = context.pal;
  return HoverSurface(
    key: const ValueKey('clear-finished'),
    color: const Color(0x00000000),
    hoverColor: p.fillHover,
    noBorder: true,
    radius: R.sm,
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    onTap: () async {
      final ok = await showConfirm(
        context,
        title: L.clearFinishedTitle,
        body: L.clearFinishedBody(finished.length),
        confirmLabel: L.clearFinished,
        danger: true,
      );
      if (ok) await controller.dismissFinished(finished);
    },
    child: compact
        ? Tooltip(message: L.clearFinished, child: Icon(Icons.delete_sweep_outlined, size: 16, color: p.muted))
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.delete_sweep_outlined, size: 14, color: p.muted),
              const SizedBox(width: 4),
              Text(L.clearFinished, style: F.text(size: 12, weight: 510, color: p.muted)),
            ],
          ),
  );
}

/// 보드 머리 줄 (창 맨 위 줄, [WindowTopRow] 안, 2026-12-05 "맨 위 줄 하나"): 제목(범위 이름)·요약 +
/// 오른쪽 카드/목록 전환(늘 같은 자리). 좁으면 [⋯] 메뉴에 전환과 [끝난 세션 지우기]를 넣는다.
/// 넓으면 [끝난 세션 지우기]는 본문 맨 위 상태 탭 줄([_BoardStatusTabs]) 오른쪽 끝에 있다.
class BoardHead extends StatelessWidget {
  const BoardHead({super.key, required this.controller});
  final BoardController controller;

  String _title() => switch (controller.filter) {
    AllFilter() => L.boardAllTitle,
    UnclassifiedFilter() => L.projectsUnclassified,
    ProjectFilter(:final projectId) => controller.board.projectName(projectId) ?? L.boardAllTitle,
  };

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final list = controller.board.filtered(controller.filter);
    final action = list.isEmpty ? null : _clearFinished(context, controller, list);
    final view = Segmented<bool>(
      keyPrefix: 'board-view',
      value: controller.boardList,
      onChanged: controller.setBoardList,
      options: [
        SegmentOption(false, L.viewCards, id: 'cards', icon: Icons.grid_view_rounded, iconOnly: true),
        SegmentOption(true, L.viewList, id: 'list', icon: Icons.view_list_rounded, iconOnly: true),
      ],
    );
    return LayoutBuilder(
      builder: (context, box) => Row(
        key: const ValueKey('board-head'),
        children: [
          const SizedBox(width: 14),
          // 제목·요약은 누를 수 없다: 끌기·두 번 누르기가 아래 창 끌기 층으로 간다.
          Expanded(
            child: IgnorePointer(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      _title(),
                      key: const ValueKey('board-title'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: F.title(size: 14, weight: 650, color: p.fg),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (list.isNotEmpty && box.maxWidth < 315)
            MenuAnchor(
              menuChildren: [
                MenuItemButton(onPressed: () => controller.setBoardList(false), child: Text(L.viewCards)),
                MenuItemButton(onPressed: () => controller.setBoardList(true), child: Text(L.viewList)),
                ?action,
              ],
              builder: (context, menu, _) => PwIconButton(
                key: const ValueKey('board-more'),
                icon: Icons.more_horiz,
                tooltip: MaterialLocalizations.of(context).moreButtonTooltip,
                onPressed: () {
                  if (menu.isOpen) {
                    menu.close();
                  } else {
                    menu.open();
                  }
                },
              ),
            )
          else if (list.isNotEmpty) ...[const SizedBox(width: 8), view],
          const SizedBox(width: 8),
        ],
      ),
    );
  }
}

/// 보드 본문 맨 위 상태 탭(색 점 · 이름 · 수, 고른 탭은 굵게 밑줄, 0개는 흐리게). 2026-12-05 사용자 선택(시안 A).
class _BoardStatusTabs extends StatelessWidget {
  const _BoardStatusTabs({
    super.key,
    required this.controller,
    required this.list,
    required this.counts,
    required this.total,
  });
  final BoardController controller;

  /// 지금 범위의 세션. 끝난 것이 있으면 오른쪽 끝에 [끝난 세션 지우기](좁은 창은 머리줄 [⋯] 메뉴).
  final List<Session> list;
  final Map<StatusGroup, int> counts;
  final int total;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final tabs = <(StatusGroup?, String, String, int, Color?)>[
      (null, 'all', L.filterAll, total, null),
      (StatusGroup.waiting, 'waiting', L.filterWaiting, counts[StatusGroup.waiting] ?? 0, p.hot),
      (StatusGroup.working, 'working', L.groupWorking, counts[StatusGroup.working] ?? 0, p.run),
      (StatusGroup.ready, 'ready', L.groupReady, counts[StatusGroup.ready] ?? 0, p.ready),
      (StatusGroup.done, 'done', L.groupDone, counts[StatusGroup.done] ?? 0, p.ok),
    ];
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          // 탭이 한 줄에 들어가게 좁으면 아이콘만. 아주 좁으면 머리줄 [⋯] 메뉴에 있다.
          final clear =
              box.maxWidth < 315 ? null : _clearFinished(context, controller, list, compact: box.maxWidth < 620);
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Wrap(
                  spacing: box.maxWidth < 420 ? 10 : 22,
                  children: [
                    for (final (group, id, label, n, dot) in tabs)
                      _StatusTab(
                        key: ValueKey('board-filter-$id'),
                        label: label,
                        count: n,
                        dot: dot,
                        selected: controller.boardGroup == group,
                        onTap: () => controller.setBoardGroup(group),
                      ),
                  ],
                ),
              ),
              if (clear != null) ...[const SizedBox(width: 12), clear],
            ],
          );
        },
      ),
    );
  }
}

/// 상태 탭 하나: (색 점) 이름 수. 고르면 굵게 + 밑줄, 0개면 흐리게.
class _StatusTab extends StatelessWidget {
  const _StatusTab({
    super.key,
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
    this.dot,
  });
  final String label;
  final int count;
  final Color? dot;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final zero = count == 0 && !selected;
    final fg = selected ? p.fg : (zero ? p.faint : p.muted);
    return Semantics(
      button: true,
      selected: selected,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.only(top: 2, bottom: 8),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: selected ? p.fg : const Color(0x00000000), width: 2)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (dot case final c?) ...[
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(color: zero ? c.withValues(alpha: 0.35) : c, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 7),
                ],
                Text(
                  label,
                  style: F.text(size: 13, weight: selected ? 600 : 400, color: fg),
                ),
                const SizedBox(width: 5),
                Text('$count', style: tabular(F.text(size: 13, weight: 500, color: selected ? p.fg2 : p.faint))),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 프로젝트 머리줄 (목업 `.ghead` 모양): 상태 점, 프로젝트 이름, 세션 수, 오른쪽 끝까지 구분선.
/// 점 색은 그 프로젝트에서 가장 급한 상태(대기 > 작업 중 > 준비됨 > 완료).
class _ProjectHeader extends StatelessWidget {
  const _ProjectHeader({super.key, required this.name, required this.sessions});
  final String name;
  final List<Session> sessions;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final count = sessions.length;
    final group = sessions.isEmpty ? StatusGroup.done : statusGroupOf(sessions.first.status);
    final color = switch (group) {
      StatusGroup.waiting => p.hot,
      StatusGroup.working => p.run,
      StatusGroup.ready => p.ready,
      StatusGroup.done => p.ok,
    };
    return Row(
      children: [
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            boxShadow: group == StatusGroup.waiting ? [BoxShadow(color: p.hotBg, spreadRadius: 3)] : null,
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          flex: 0,
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: F.title(size: 12.5, weight: 590, color: p.fg2),
          ),
        ),
        const SizedBox(width: 8),
        Text('$count', style: F.text(size: 12.5, weight: 500, color: p.faint)),
        const SizedBox(width: 6),
        Expanded(child: Container(height: 1, color: p.line)),
      ],
    );
  }
}

/// 크게 보기.
/// 세션 칸 위에 덮는 diff 리뷰(M6.2). 열리고 닫힐 때만 다시 그린다. 닫혀 있으면 아래(터미널)로 눌림이 지나간다.
class _ReviewLayer extends StatelessWidget {
  const _ReviewLayer({required this.controller, required this.session});
  final BoardController controller;
  final Session session;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: controller.reviewsChanged,
    builder: (context, _, _) => switch (controller.reviewOf(session.key)) {
      null => const SizedBox.shrink(),
      final review => DiffReview(
        key: ValueKey('review-${session.key}'),
        controller: controller,
        session: session,
        projectId: session.projectId ?? '',
        target: review,
      ),
    },
  );
}

class FocusView extends StatelessWidget {
  const FocusView({
    super.key,
    required this.controller,
    required this.session,
    this.autofocus = true,
    this.compact = false,
    this.hidden = false,
  });
  final BoardController controller;
  final Session session;

  /// 칸 뒤에 붙여 둔 숨은 탭: 터미널만 (안내·권한 칸 없이). 위젯 구조는 보일 때와 같게 두어 터미널이 이어진다.
  final bool hidden;

  /// 터미널이 스스로 포커스를 잡는다. 분할 화면에서는 활성 칸만 true.
  final bool autofocus;

  /// 분할 칸 안: 여백을 줄이고 터미널 키 안내를 뺀다.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = session;
    final finished = s.status.isFinished;
    final connected = controller.status == ConnectionStatus.open;

    // 터미널 위에 겹쳐 뜨는 칸의 그림자. 터미널 글자와 떨어져 보이게.
    const shadow = [BoxShadow(color: Color(0x59000000), blurRadius: 18, offset: Offset(0, 6))];
    Widget notice(IconData icon, String text, Color color, {Widget? action}) => Container(
      margin: const EdgeInsets.only(bottom: S.s2),
      padding: const EdgeInsets.symmetric(horizontal: S.s3, vertical: S.s1 + 2),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(R.md),
        border: Border.all(color: color.withValues(alpha: 0.35)),
        boxShadow: shadow,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: color),
              const SizedBox(width: S.s2),
              Flexible(
                child: Text(text, style: F.text(size: 12, color: color)),
              ),
            ],
          ),
          if (action != null) ...[const SizedBox(height: S.s2), action],
        ],
      ),
    );

    final inPopup = hidden || ApprovalPopupHost.handles(context, s.answerableRequestId, split: compact);
    final permission = !hidden && s.pending is PermissionPending && !inPopup
        ? Container(
            margin: const EdgeInsets.only(bottom: S.s2),
            padding: const EdgeInsets.all(S.s3),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(R.md),
              border: Border.all(color: p.hot.withValues(alpha: 0.45)),
              boxShadow: shadow,
            ),
            child: PermissionBlock(
              session: s,
              busy: controller.isAnswering(s),
              onAnswer: (d, m) {
                // 답한 뒤 "다음 대기 / 이전 세션" 칩 (DESIGN.md 2026-12-01).
                controller.noteAnswered(s);
                controller.answerPermission(s, d, message: m);
              },
            ),
          )
        : null;

    final owned = s.origin;
    if (owned is OwnedOrigin) {
      // 한 칸은 카드·여백 없이 탭 줄 아래부터 오른쪽 패널 선까지 꽉 (2026-12-05). 키 안내는 아래 줄 아이콘 툴팁.
      // 분할 칸은 칸 테두리 안에 작은 여백.
      // 권한 요청·안내는 터미널 오른쪽 위에 겹쳐 띄운다. 터미널을 줄이면 Claude Code가 화면 전체를 다시 그린다(2026-12-08).
      final ready = connected && !controller.isResuming(s.id);
      final banners = hidden
          ? const <Widget>[]
          : [
        ?permission,
        if (finished)
          notice(
            Icons.info_outline,
            L.focusFinished,
            p.muted,
            action: controller.canRestartEnded(s)
                ? Wrap(
                    spacing: S.s2,
                    runSpacing: S.s1,
                    alignment: WrapAlignment.end,
                    children: [
                      PwButton(
                        key: ValueKey('focus-restart-${s.key}'),
                        label: L.focusRestart,
                        icon: Icons.add,
                        onPressed: ready ? () => controller.restartEnded(s) : null,
                      ),
                      if (controller.canResumeEnded(s))
                        PwButton(
                          key: ValueKey('focus-resume-${s.key}'),
                          label: L.resumeAction,
                          icon: Icons.play_arrow,
                          onPressed: ready ? () => controller.resumeEnded(s) : null,
                        )
                      else if (s.agent == Agent.codex)
                        PwButton(
                          key: ValueKey('focus-pick-${s.key}'),
                          label: L.projectsPastConversationMenu,
                          icon: Icons.history,
                          onPressed: ready ? () => controller.restartEnded(s, pickConversation: true) : null,
                        ),
                    ],
                  )
                : null,
          ),
        if (finished)
          if (controller.resumeError(s.id) case final err?) notice(Icons.error_outline, err, p.bad),
        if (!connected) notice(Icons.wifi_off, L.focusDisconnected, p.hot),
        if (connected && !finished && controller.pty.inputLost(owned.tag))
          notice(Icons.keyboard_outlined, L.focusInputLost, p.bad),
      ];
      final terminal = Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: p.mainFill == null ? null : p.terminal.background,
          borderRadius: compact ? BorderRadius.circular(R.sm) : null,
        ),
        // 리뷰(M6.2)가 열린 동안 터미널은 포커스를 잡지 않는다(Esc·글자가 보이지 않는 입력칸으로 가지 않게).
        child: ValueListenableBuilder<int>(
          valueListenable: controller.reviewsChanged,
          builder: (context, _, _) => TerminalPane(
            key: ValueKey('terminal-${owned.tag}'),
            hub: controller.pty,
            tag: owned.tag,
            agent: s.agent,
            readOnly: finished || !connected,
            autofocus: autofocus && controller.reviewOf(s.key) == null,
            workspace: s.workspace,
            hidden: hidden,
          ),
        ),
      );
      final inset = compact ? S.s2 : S.s3;
      return Padding(
        padding: EdgeInsets.all(compact ? S.s2 : 0),
        child: LayoutBuilder(
          builder: (context, box) => Stack(
            children: [
              Positioned.fill(child: terminal),
              // diff 리뷰(M6.2)는 터미널을 빼지 않고 위에 덮는다: 크기가 바뀌면 Claude Code가 화면 전체를 다시 그린다.
              // 숨겨 둔 칸(최근 탭)에는 띄우지 않는다: 포커스를 가져가면 안 된다.
              if (!hidden) Positioned.fill(child: _ReviewLayer(controller: controller, session: s)),
              if (banners.isNotEmpty)
                Positioned(
                  top: inset,
                  right: inset + S.s3, // 스크롤 막대를 가리지 않게
                  child: SizedBox(
                    key: const ValueKey('focus-overlay'),
                    width: (box.maxWidth - inset * 2 - S.s3).clamp(0, 380).toDouble(),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: banners,
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    Widget row(String label, String value, {bool mono = false}) => Padding(
      padding: const EdgeInsets.only(bottom: S.s2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 96, child: Label(label)),
          Expanded(
            child: SelectableText(
              value,
              style: mono ? F.code(size: 12, color: p.fg2) : F.text(size: 13, color: p.fg2),
            ),
          ),
        ],
      ),
    );

    // observed: 터미널은 IDE에 있다. IDE에서 답하라는 안내와 지금 상태. 리뷰(M6.2)를 열면 그 위에 덮는다.
    return Stack(
      children: [
        Positioned.fill(child: _observedBody(context, compact, permission, row)),
        Positioned.fill(child: _ReviewLayer(controller: controller, session: s)),
      ],
    );
  }

  Widget _observedBody(BuildContext context, bool compact, Widget? permission, Widget Function(String, String, {bool mono}) row) {
    final p = context.pal;
    final s = session;
    return SingleChildScrollView(
      padding: EdgeInsets.all(compact ? S.s3 : S.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ?permission,
          if (s.pending case InputPending(:final message) when message.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(bottom: S.s3),
              padding: const EdgeInsets.all(S.s3),
              decoration: BoxDecoration(color: p.hotBg, borderRadius: BorderRadius.circular(R.md)),
              child: SelectableText(message, style: F.text(size: 13, color: p.fg)),
            ),
          Container(
            padding: const EdgeInsets.all(S.s3),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(R.md),
              border: Border.all(color: p.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.open_in_new, size: 16, color: p.muted),
                    const SizedBox(width: S.s2),
                    Expanded(
                      child: Text(L.focusObserved, style: F.text(size: 13, color: p.fg2)),
                    ),
                  ],
                ),
                if (s.status == Status.needsInput) ...[
                  const SizedBox(height: S.s1 + 2),
                  Text(L.answerInIde, style: F.text(size: 13, weight: 510, color: p.hot)),
                ],
              ],
            ),
          ),
          // 끝난 observed 세션은 pitwall 안에서 이어서 연다 (DESIGN.md 6.1 adopt).
          if (controller.canAdopt(s)) ...[
            const SizedBox(height: S.s3),
            Align(
              alignment: Alignment.centerLeft,
              child: PwButton(
                key: ValueKey('focus-adopt-${s.key}'),
                label: L.adopt,
                icon: Icons.login_rounded,
                onPressed: controller.isAdopting(s.id) ? null : () => controller.adoptSession(s),
              ),
            ),
            if (controller.adoptError(s.id) case final err?) ...[
              const SizedBox(height: S.s2),
              Text(err, style: F.text(size: 12, color: p.bad)),
            ],
          ],
          const SizedBox(height: S.s4),
          // 활동 글자만 바뀐 갱신은 이 두 줄만 다시 그린다 (DESIGN.md M6.7).
          LiveSession(
            session: s,
            controller: controller,
            builder: (context, s) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (s.currentActivity != null) row(L.cardActivity, s.currentActivity!, mono: true),
                if (s.lastPrompt != null) row(L.cardLastPrompt, s.lastPrompt!),
              ],
            ),
          ),
          row(L.detailProject, controller.board.projectName(s.projectId) ?? L.projectsUnclassified),
          row(L.detailWorkspace, s.workspace, mono: true),
          row(L.detailBranch, s.branch ?? L.cardNoBranch, mono: s.branch != null),
          row(L.detailOrigin, L.originObserved),
        ],
      ),
    );
  }
}
