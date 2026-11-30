// 가운데 영역: 상단 바(테마 전환), 세션 카드 그리드, 크게 보기, 서버 없음 화면.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/board_state.dart';
import '../state/status_groups.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'dashboard.dart';
import 'focus_screen.dart';
import 'permission_actions.dart';
import 'project_home.dart';
import 'session_card.dart';
import 'stop_confirm.dart';
import 'terminal_pane.dart';
import 'top_bar.dart' show openNewSession;

class MainArea extends StatelessWidget {
  const MainArea({super.key, required this.controller});
  final BoardController controller;

  /// 프로젝트 빈 화면의 프로젝트. 그 사이 등록 해제됐으면 null (보드를 보인다).
  ProjectSummary? _homeProject() {
    final id = controller.projectHome;
    if (id == null) return null;
    for (final pr in controller.board.projects) {
      if (pr.id == id) return pr;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final focused = controller.focused;
    final live = controller.status == ConnectionStatus.open || controller.status == ConnectionStatus.reconnecting;
    final Widget leading;
    final Widget body;
    if (!live) {
      leading = const SizedBox.shrink();
      body = controller.status == ConnectionStatus.serverDown
          ? ServerDownView(reason: controller.downReason, onRetry: controller.retry)
          : const Center(child: _Spinner());
    } else if (controller.view == AppView.dashboard) {
      // 대시보드가 크게 보기보다 우선한다 (DESIGN.md 8.1 "M5.4 대시보드").
      leading = DashboardLeading(controller: controller);
      body = Dashboard(key: const ValueKey('dashboard'), controller: controller);
    } else if (focused != null) {
      leading = _FocusHeader(controller: controller, session: focused);
      body = FocusScreen(controller: controller, session: focused);
    } else if (_homeProject() case final pr?) {
      // 살아 있는 세션이 없는 프로젝트: 터미널 자리에 빈 화면 (DESIGN.md 8.1 "사이드바 트리와 프로젝트 = 터미널").
      leading = ProjectHomeHeader(project: pr);
      body = ProjectHome(key: ValueKey('home-${pr.id}'), controller: controller, project: pr);
    } else {
      leading = _BoardHeader(controller: controller);
      body = BoardGrid(controller: controller);
    }
    final error = controller.actionError;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 테마·언어 전환과 펫 버튼은 설정 창으로 옮겼다 (DESIGN.md 8.1 "M6.0 UI 개편").
        TopBar(leading: leading),
        if (error != null) ErrorBanner(message: error, onClose: controller.clearActionError),
        Expanded(child: body),
      ],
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
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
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
        SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: p.accent)),
        const SizedBox(height: S.s3),
        Text(L.connConnecting, style: F.text(size: 13, color: p.muted)),
      ],
    );
  }
}

class ServerDownView extends StatelessWidget {
  const ServerDownView({super.key, required this.reason, required this.onRetry});
  final DownReason? reason;
  final VoidCallback onRetry;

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
      lines: [?detail, L.serverDownHint],
      action: PwButton(label: L.retry, icon: Icons.refresh, onPressed: onRetry),
    );
  }
}

class _BoardHeader extends StatelessWidget {
  const _BoardHeader({required this.controller});
  final BoardController controller;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final counts = controller.board.counts(controller.filter);
    return Row(
      children: [
        const SizedBox(width: S.s2),
        // 좁은 창에서는 상단 바 오른쪽(보기·테마 전환)에 자리를 내주고 말줄임한다.
        Flexible(
          child: Text(
            L.boardTitle,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: F.text(size: 14, weight: 590, color: p.fg),
          ),
        ),
        const SizedBox(width: S.s3),
        if (counts.waiting > 0)
          Flexible(
            child: Text(
              L.waitingCount(counts.waiting),
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: F.text(size: 12, weight: 590, color: p.hot),
            ),
          ),
      ],
    );
  }
}

/// 보드 (DESIGN.md 8.1 "M6.0 UI 개편" 보드): 머리줄(제목·요약·필터·보기 전환) + 상태 묶음
/// (나를 기다림 / 작업 중 / 완료). 카드 보기에서는 대기·작업 중이 카드, 완료가 목록 줄. 목록 보기는 모두 줄.
class BoardGrid extends StatelessWidget {
  const BoardGrid({super.key, required this.controller});
  final BoardController controller;

  static const _minCard = 330.0;
  static const _gap = 12.0;
  static const _padX = 28.0;

  String _title() => switch (controller.filter) {
    AllFilter() => L.boardAllTitle,
    UnclassifiedFilter() => L.projectsUnclassified,
    ProjectFilter(:final projectId) => controller.board.projectName(projectId) ?? L.boardAllTitle,
  };

  String _groupName(StatusGroup g) => switch (g) {
    StatusGroup.waiting => L.groupWaiting,
    StatusGroup.working => L.groupWorking,
    StatusGroup.done => L.groupDone,
  };

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final board = controller.board;
    final filter = controller.filter;
    final list = board.filtered(filter);
    if (list.isEmpty) {
      // 범위 전체가 비었으면 hook 설치 명령과 [+ 새 세션], 필터로 비었으면 제목·설명만 (8.1 "M6.0 UI 개편" 빈 상태).
      final all = filter is AllFilter;
      return EmptyState(
        icon: all ? Icons.terminal : Icons.filter_alt_outlined,
        title: all ? L.boardEmptyTitle : L.boardEmptyFilteredTitle,
        lines: [all ? L.boardEmpty : L.boardEmptyFiltered],
        command: all ? 'pitwall init' : null,
        action: all
            ? PwButton(
                key: const ValueKey('empty-new-session'),
                label: L.newSession,
                icon: Icons.add,
                onPressed: () => openNewSession(context, controller),
              )
            : null,
      );
    }
    final groups = splitByStatus(list);
    final only = controller.boardGroup;
    final listMode = controller.boardList;
    final now = DateTime.now();

    Widget card(Session s) => SessionCard(
      key: ValueKey('card-${s.key}'),
      session: s,
      projectName: board.projectName(s.projectId),
      onOpen: () => controller.openSession(s),
      answering: controller.isAnswering(s),
      onAnswer: (d, m) => controller.answerPermission(s, d, message: m),
      dismissing: controller.isDismissing(s),
      onDismiss: () => controller.dismissSession(s),
      now: now,
    );

    Widget rows(List<Session> sessions) => Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(10),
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
            ),
        ],
      ),
    );

    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth - _padX * 2;
        final cols = ((width + _gap) / (_minCard + _gap)).floor().clamp(1, 6);
        final cardWidth = ((width - _gap * (cols - 1)) / cols).floorToDouble();
        final shown = [
          for (final g in StatusGroup.values)
            if ((only == null || only == g) && groups[g]!.isNotEmpty) g,
        ];
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(_padX, 18, _padX, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _BoardHead(
                controller: controller,
                title: _title(),
                summary: L.boardSummary(list.length, groups[StatusGroup.waiting]!.length),
                counts: {for (final g in StatusGroup.values) g: groups[g]!.length},
                total: list.length,
                maxWidth: width,
              ),
              const SizedBox(height: 14),
              for (final g in shown) ...[
                _GroupHeader(key: ValueKey('board-group-${g.name}'), group: g, name: _groupName(g), count: groups[g]!.length),
                const SizedBox(height: 10),
                if (listMode || g == StatusGroup.done)
                  rows(groups[g]!)
                else
                  // 대기 카드의 4px 고리(바깥 여백)만큼 간격을 줄여 줄이 맞게 한다.
                  Wrap(
                    spacing: _gap,
                    runSpacing: _gap,
                    children: [
                      for (final s in groups[g]!)
                        SizedBox(width: cardWidth, child: card(s)),
                    ],
                  ),
                const SizedBox(height: 22),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// 보드 머리줄: 제목(범위 이름), 요약, 상태 필터와 카드/목록 전환. 좁으면 세그먼트가 아래 줄로 내려간다.
class _BoardHead extends StatelessWidget {
  const _BoardHead({
    required this.controller,
    required this.title,
    required this.summary,
    required this.counts,
    required this.total,
    required this.maxWidth,
  });
  final BoardController controller;
  final String title;
  final String summary;
  final Map<StatusGroup, int> counts;
  final int total;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget fit(Widget w) => ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: w),
    );
    final filter = Segmented<StatusGroup?>(
      keyPrefix: 'board-filter',
      value: controller.boardGroup,
      onChanged: controller.setBoardGroup,
      options: [
        SegmentOption(null, L.filterAll, id: 'all', count: total),
        SegmentOption(StatusGroup.waiting, L.filterWaiting, id: 'waiting', count: counts[StatusGroup.waiting]),
        SegmentOption(StatusGroup.working, L.groupWorking, id: 'working', count: counts[StatusGroup.working]),
        SegmentOption(StatusGroup.done, L.groupDone, id: 'done', count: counts[StatusGroup.done]),
      ],
    );
    final view = Segmented<bool>(
      keyPrefix: 'board-view',
      value: controller.boardList,
      onChanged: controller.setBoardList,
      options: [
        SegmentOption(false, L.viewCards, id: 'cards', icon: Icons.grid_view_rounded, iconOnly: true),
        SegmentOption(true, L.viewList, id: 'list', icon: Icons.view_list_rounded, iconOnly: true),
      ],
    );
    return Wrap(
      spacing: 12,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        fit(
          Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                title,
                key: const ValueKey('board-title'),
                style: F.text(size: 17, weight: 590, color: p.fg).copyWith(letterSpacing: -0.25),
              ),
              const SizedBox(width: 12),
              Text(summary, style: F.text(size: 12.5, color: p.muted)),
            ],
          ),
        ),
        fit(Row(mainAxisSize: MainAxisSize.min, children: [filter, const SizedBox(width: 8), view])),
      ],
    );
  }
}

/// 묶음 머리줄 (목업 `.ghead`): 상태 점, 이름, 개수, 오른쪽 끝까지 구분선.
class _GroupHeader extends StatelessWidget {
  const _GroupHeader({super.key, required this.group, required this.name, required this.count});
  final StatusGroup group;
  final String name;
  final int count;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final color = switch (group) {
      StatusGroup.waiting => p.hot,
      StatusGroup.working => p.run,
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
          child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12.5, weight: 590, color: p.fg2)),
        ),
        const SizedBox(width: 8),
        Text('$count', style: F.text(size: 12.5, weight: 500, color: p.faint)),
        const SizedBox(width: 6),
        Expanded(child: Container(height: 1, color: p.line)),
      ],
    );
  }
}

class _FocusHeader extends StatelessWidget {
  const _FocusHeader({required this.controller, required this.session});
  final BoardController controller;
  final Session session;

  static const _narrowBelow = 420.0;

  Future<void> _confirmStop(BuildContext context) => confirmStopSession(context, controller, session);

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = session;
    final stopping = controller.isStopping(s);
    return LayoutBuilder(
      builder: (context, box) {
        // 아주 좁으면 상태 배지를 빼고 중지 버튼은 아이콘만 (이름은 툴팁).
        final narrow = box.maxWidth < _narrowBelow;
        final stopLabel = stopping ? L.sessionStopping : L.sessionStop;
        final onStop = stopping ? null : () => _confirmStop(context);
        return Row(
          children: [
            // 돌아가기 라벨과 세션 이름은 자리가 모자라면 함께 말줄임한다 (영어 라벨이 더 길 수 있다).
            Expanded(
              child: Row(
                children: [
                  if (narrow)
                    Tooltip(
                      message: L.detailBack,
                      child: HoverSurface(
                        onTap: controller.closeSession,
                        radius: R.sm,
                        padding: const EdgeInsets.all(S.s1 + 2),
                        child: Icon(Icons.arrow_back, size: 14, color: p.fg2),
                      ),
                    )
                  else
                    Flexible(
                      child: HoverSurface(
                        onTap: controller.closeSession,
                        radius: R.sm,
                        padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: S.s1 + 2),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.arrow_back, size: 14, color: p.fg2),
                            const SizedBox(width: S.s1 + 2),
                            Flexible(
                              child: Text(
                                L.detailBack,
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.ellipsis,
                                style: F.text(size: 13, color: p.fg2),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(width: S.s3),
                  Flexible(
                    flex: 2,
                    child: Text(
                      s.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: F.text(weight: 590, color: p.fg),
                    ),
                  ),
                  if (!narrow) ...[
                    const SizedBox(width: S.s2),
                    Flexible(child: StatusBadge(s.status, shrink: true)),
                  ],
                ],
              ),
            ),
            if (s.canStop) ...[
              const SizedBox(width: S.s2),
              if (narrow)
                PwIconButton(icon: Icons.stop_circle_outlined, tooltip: stopLabel, onPressed: onStop)
              else
                PwButton(label: stopLabel, icon: Icons.stop_circle_outlined, kind: ButtonKind.danger, onPressed: onStop),
            ],
          ],
        );
      },
    );
  }
}

/// 크게 보기 (DESIGN.md 8.1 "M5.2 크게 보기").
class FocusView extends StatelessWidget {
  const FocusView({
    super.key,
    required this.controller,
    required this.session,
    this.autofocus = true,
    this.compact = false,
    this.showPermission = true,
  });
  final BoardController controller;
  final Session session;

  /// 터미널이 스스로 포커스를 잡는다. 분할 화면에서는 활성 칸만 true.
  final bool autofocus;

  /// false면 권한 상자를 그리지 않는다(검사 패널이 보일 때, 버튼이 두 벌이 되지 않게).
  final bool showPermission;

  /// 분할 칸 안: 여백을 줄이고 터미널 키 안내를 뺀다.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = session;
    final finished = s.status.isFinished;
    final connected = controller.status == ConnectionStatus.open;

    Widget notice(IconData icon, String text, Color color) => Padding(
      padding: const EdgeInsets.only(bottom: S.s2),
      child: Row(
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: S.s2),
          Expanded(child: Text(text, style: F.text(size: 12, color: color))),
        ],
      ),
    );

    final permission = showPermission && s.pending is PermissionPending
        ? Container(
            margin: const EdgeInsets.only(bottom: S.s3),
            padding: const EdgeInsets.all(S.s3),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(R.md),
              border: Border.all(color: p.hot.withValues(alpha: 0.35)),
            ),
            child: PermissionBlock(
              session: s,
              busy: controller.isAnswering(s),
              onAnswer: (d, m) => controller.answerPermission(s, d, message: m),
            ),
          )
        : null;

    final owned = s.origin;
    if (owned is OwnedOrigin) {
      return Padding(
        padding: EdgeInsets.all(compact ? S.s2 : S.s3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ?permission,
            if (finished) notice(Icons.info_outline, L.focusFinished, p.muted),
            if (!connected) notice(Icons.wifi_off, L.focusDisconnected, p.hot),
            Expanded(
              child: Container(
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: p.terminal.background,
                  borderRadius: BorderRadius.circular(compact ? R.sm : R.md),
                  // 분할 칸은 칸 테두리가 있으니 안쪽 테두리를 겹쳐 그리지 않는다.
                  border: compact ? null : Border.all(color: p.line),
                ),
                child: TerminalPane(
                  key: ValueKey('terminal-${owned.tag}'),
                  hub: controller.pty,
                  tag: owned.tag,
                  readOnly: finished || !connected,
                  autofocus: autofocus,
                ),
              ),
            ),
            if (!compact) ...[
              const SizedBox(height: S.s1 + 2),
              Text(L.terminalKeysHint, style: F.text(size: 11, color: p.faint)),
            ],
          ],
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
            child: SelectableText(value, style: mono ? F.code(size: 12, color: p.fg2) : F.text(size: 13, color: p.fg2)),
          ),
        ],
      ),
    );

    // observed: 터미널은 IDE에 있다. 웹과 같은 안내와 지금 상태.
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
                    Expanded(child: Text(L.focusObserved, style: F.text(size: 13, color: p.fg2))),
                  ],
                ),
                const SizedBox(height: S.s1 + 2),
                Text(L.answerInIde, style: F.text(size: 13, weight: 510, color: p.hot)),
              ],
            ),
          ),
          const SizedBox(height: S.s4),
          if (s.currentActivity != null) row(L.cardActivity, s.currentActivity!, mono: true),
          if (s.lastPrompt != null) row(L.cardLastPrompt, s.lastPrompt!),
          row(L.detailProject, controller.board.projectName(s.projectId) ?? L.projectsUnclassified),
          row(L.detailWorkspace, s.workspace, mono: true),
          row(L.detailBranch, s.branch ?? L.cardNoBranch, mono: s.branch != null),
          row(L.detailOrigin, L.originObserved),
        ],
      ),
    );
  }
}
