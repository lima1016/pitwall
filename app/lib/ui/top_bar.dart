// 상단 바 구성 (DESIGN.md 8.1 "M6.0 UI 개편" 상단 바 구성).
// 로고 · 사이드바 접기 · [대시보드] 버튼 · 여백 · 세션 수 칩(대기·작업·완료) · 업데이트 알약(M6.6) · 설정 · 창 버튼.
// 찾기 자리는 없다(13장). 앱 자체 단축키는 두지 않는다(13장 2026-12-01, 키는 모두 Claude Code로).
// 빈 곳은 창 끌기 영역이다(TitleBar). 상단 바에 [+ 새 세션] 버튼은 없다(사이드바·빈 보드 버튼, 13장 2026-12-01).
// 세션 수 칩은 사용자가 누를 때만 동작하고, 권한 응답은 하지 않는다.

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../notify/desktop_shell.dart';
import '../state/board_controller.dart';
import '../state/dashboard_data.dart';
import '../state/inbox.dart';
import '../theme/tokens.dart';
import '../update/update_controller.dart';
import 'add_project_dialog.dart';
import 'jira_view.dart';
import 'new_session_dialog.dart';
import 'title_bar.dart';
import 'update_dialog.dart';

/// 빈 보드의 [+ 새 세션]이 쓴다. 프로젝트가 하나도 없으면 프로젝트 추가 창.
Future<void> openNewSession(BuildContext context, BoardController controller) =>
    controller.board.projects.isEmpty ? showAddProjectDialog(context, controller) : showNewSessionDialog(context, controller);

bool _live(BoardController c) => c.status == ConnectionStatus.open || c.status == ConnectionStatus.reconnecting;

/// 상단 바 배치 (DESIGN.md 8.1 "M6.0 UI 개편" 상단 바 배치, 2026-12-01 찾기 자리 없앰).
/// 왼쪽 = 로고 바로 뒤 사이드바 접기 버튼 · [대시보드] 버튼, 오른쪽 = 세션 수 칩·업데이트·설정(+ 창 버튼).
/// 사이 빈 곳은 창 끌기 영역이다. 두 묶음이 다 안 들어가면 버튼은 아이콘만, 칩은 점과 수만이 된다.
class AppTopBar extends StatelessWidget {
  const AppTopBar({
    super.key,
    required this.controller,
    this.chrome,
    this.onOpenSettings,
    this.update,
    this.sidebarCollapsed = false,
    this.onToggleSidebar,
  });
  final BoardController controller;
  final WindowChrome? chrome;

  /// 앱 안 업데이트 (DESIGN.md M6.6). 새 버전이 있으면 설정 왼쪽에 알약. 없으면(테스트) 알약이 없다.
  final UpdateController? update;

  /// 설정(⚙). 없으면 버튼을 그리지 않는다.
  final VoidCallback? onOpenSettings;

  /// 사이드바가 접혀 있다 (버튼 아이콘·툴팁).
  final bool sidebarCollapsed;

  /// 사이드바 접기/펴기. 없으면(테스트) 버튼을 그리지 않는다.
  final VoidCallback? onToggleSidebar;

  /// 이보다 좁으면 로고 칸은 마크만.
  static const compactBelow = 800.0;

  /// 두 묶음 사이 최소 간격.
  static const gap = 8.0;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final live = _live(controller);
    final inbox = inboxSessions(controller.board.sessions);
    final counts = countByGroup(controller.board.sessions);
    final settings = onOpenSettings;
    final toggle = onToggleSidebar;
    final u = update;
    final pill = u != null && u.canInstall ? _UpdatePillModel.of(context, u, controller) : null;
    return TitleBar(
      chrome: chrome,
      compactBrand: width < compactBelow,
      children: [
        if (toggle != null) ...[
          TopBarIconButton(
            key: const ValueKey('topbar-sidebar'),
            icon: sidebarCollapsed ? Icons.menu : Icons.menu_open,
            tooltip: sidebarCollapsed ? L.sidebarExpand : L.sidebarCollapse,
            onPressed: toggle,
          ),
          const SizedBox(width: 4),
        ],
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) {
              final compact = TopBarFit.of(
                width: box.maxWidth,
                left: live ? _dashboardWidth(context) + (controller.jira.hasJira ? 6 + _jiraWidth(context) : 0) : 0,
                right: _rightWidth(
                  context,
                  settings: settings != null,
                  counts: live ? counts : null,
                  update: pill?.label,
                ),
              ).compact;
              return Row(
                children: [
                  if (live) _DashboardButton(controller: controller, compact: compact),
                  if (live && controller.jira.hasJira) ...[
                    const SizedBox(width: 6),
                    _JiraButton(controller: controller, compact: compact),
                  ],
                  // 빈 곳: hit test 대상이 아니라 아래 창 끌기 층으로 간다.
                  const Spacer(),
                  Row(
                    key: const ValueKey('topbar-right'),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // 세션 수 칩 (M6.9에서 대시보드 타일을 옮김). 연결된 동안 0이어도 보인다.
                      // 준비 칩만 1 이상일 때 보인다(잠깐 머무는 상태라 칸을 늘 차지하지 않게, 2026-12-02).
                      if (live) ...[
                        _InboxPill(
                          count: inbox.length,
                          compact: compact,
                          onPressed: inbox.isEmpty ? null : () => controller.openSession(inbox.first),
                        ),
                        const SizedBox(width: 6),
                        _CountChip(
                          key: const ValueKey('topbar-working'),
                          label: L.chipWorking(counts.working),
                          count: counts.working,
                          dot: context.pal.run,
                          compact: compact,
                        ),
                        if (counts.ready > 0) ...[
                          const SizedBox(width: 6),
                          _CountChip(
                            key: const ValueKey('topbar-ready'),
                            label: L.chipReady(counts.ready),
                            count: counts.ready,
                            dot: context.pal.ready,
                            compact: compact,
                          ),
                        ],
                        const SizedBox(width: 6),
                        _CountChip(
                          key: const ValueKey('topbar-done'),
                          label: L.chipDone(counts.done),
                          count: counts.done,
                          dot: context.pal.ok,
                          compact: compact,
                        ),
                      ],
                      if (pill != null) ...[
                        if (live) const SizedBox(width: 6),
                        _UpdatePill(label: pill.label, tooltip: pill.tooltip, compact: compact, onPressed: pill.onPressed),
                      ],
                      const SizedBox(width: 4),
                      if (settings != null)
                        TopBarIconButton(
                          key: const ValueKey('topbar-settings'),
                          icon: Icons.settings_outlined,
                          tooltip: L.settingsTitle,
                          onPressed: settings,
                        ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  static double _text(BuildContext context, String s, TextStyle style) {
    final tp = TextPainter(
      text: TextSpan(text: s, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final w = tp.width;
    tp.dispose();
    return w;
  }

  /// 글자가 다 보이는 [대시보드] 버튼 폭(좌우 10 + 테두리 2 + 아이콘 14 + 6 + 글자). 조금 넉넉하게 잡는다.
  static double _dashboardWidth(BuildContext context) =>
      _DashboardButton.chrome + _text(context, L.viewDashboard, _DashboardButton.style) + 2;

  /// 글자가 다 보이는 [◆ Jira] 버튼 폭(대시보드 버튼 + 배지 자리).
  static double _jiraWidth(BuildContext context) =>
      _DashboardButton.chrome + _text(context, L.viewJira, _DashboardButton.style) + 30;

  /// 글자가 다 보이는 오른쪽 묶음 폭: (칩 셋, 준비가 있으면 넷) (6 업데이트 알약) 4 [설정]. 간격은 넉넉하게 잡는다.
  static double _rightWidth(BuildContext context, {required bool settings, GroupCounts? counts, String? update}) {
    final chips = counts == null
        ? 0.0
        : 6 * 3 +
              _InboxPill.chrome * 3 +
              _text(context, L.inboxWaiting(counts.waiting), _InboxPill.style) +
              _text(context, L.chipWorking(counts.working), _InboxPill.style) +
              _text(context, L.chipDone(counts.done), _InboxPill.style) +
              (counts.ready > 0 ? 6 + _InboxPill.chrome + _text(context, L.chipReady(counts.ready), _InboxPill.style) : 0);
    final upd = update == null ? 0.0 : 6 + _UpdatePill.chrome + _text(context, update, _UpdatePill.style);
    return chips + upd + 4 + (settings ? TopBarIconButton.size : 0) + 2;
  }
}

/// 상단 바에 무엇을 얼마나 그릴지 (순수 계산). [width]는 사이드바 버튼 뒤부터 창 버튼 앞까지 폭이다.
class TopBarFit {
  const TopBarFit({required this.compact});

  /// 세그먼트·알약을 아이콘(수)만.
  final bool compact;

  /// [left]·[right]는 글자가 다 보일 때 두 묶음의 폭.
  factory TopBarFit.of({required double width, required double left, required double right}) =>
      TopBarFit(compact: width < left + right + AppTopBar.gap);
}

/// [대시보드] 버튼 하나 (2026-12-01 [보드] 칸을 없앰). 대시보드를 보는 동안 눌린 모양이고, 다시 누르면 보드.
/// 보드로는 사이드바 "전체 세션"·프로젝트로도 돌아간다. 키는 `view-dashboard`.
class _DashboardButton extends StatefulWidget {
  const _DashboardButton({required this.controller, required this.compact});
  final BoardController controller;
  final bool compact;

  static final style = F.text(size: 12, weight: 550);

  /// 글자 말고 차지하는 폭: 좌우 여백 20 + 테두리 2 + 아이콘 14 + 간격 6.
  static const chrome = 42.0;

  @override
  State<_DashboardButton> createState() => _DashboardButtonState();
}

class _DashboardButtonState extends State<_DashboardButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final c = widget.controller;
    final on = c.view == AppView.dashboard;
    final fg = on || _hover ? p.fg : p.muted;
    final button = Container(
      height: 26,
      padding: EdgeInsets.symmetric(horizontal: widget.compact ? 7 : 10),
      decoration: BoxDecoration(
        color: on ? p.surface : (_hover ? p.fillHover : const Color(0x00000000)),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: on ? p.line : const Color(0x00000000)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.bar_chart_rounded, size: 14, color: fg),
          if (!widget.compact) ...[
            const SizedBox(width: 6),
            Text(L.viewDashboard, maxLines: 1, style: _DashboardButton.style.copyWith(color: fg)),
          ],
        ],
      ),
    );
    return Tooltip(
      message: L.viewDashboard,
      child: Semantics(
        button: true,
        toggled: on,
        label: L.viewDashboard,
        excludeSemantics: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            key: const ValueKey('view-dashboard'),
            behavior: HitTestBehavior.opaque,
            onTap: () => c.setView(on ? AppView.board : AppView.dashboard),
            child: button,
          ),
        ),
      ),
    );
  }
}

/// [◆ Jira] 버튼 (DESIGN.md M6.5-J1). [대시보드]와 같은 토글: 누르면 Jira 화면, 다시 누르면 보드.
/// 안 읽은 알림 수를 빨간 배지로 단다. Jira 계정이 있을 때만 그린다. 키는 `view-jira`.
class _JiraButton extends StatefulWidget {
  const _JiraButton({required this.controller, required this.compact});
  final BoardController controller;
  final bool compact;

  @override
  State<_JiraButton> createState() => _JiraButtonState();
}

class _JiraButtonState extends State<_JiraButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final c = widget.controller;
    final on = c.view == AppView.jira;
    final fg = on || _hover ? p.fg : p.muted;
    return ListenableBuilder(
      listenable: c.jira,
      builder: (context, _) => Tooltip(
        message: L.viewJira,
        child: Semantics(
          button: true,
          toggled: on,
          label: L.viewJira,
          excludeSemantics: true,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _hover = true),
            onExit: (_) => setState(() => _hover = false),
            child: GestureDetector(
              key: const ValueKey('view-jira'),
              behavior: HitTestBehavior.opaque,
              onTap: () => c.setView(on ? AppView.board : AppView.jira),
              child: Container(
                height: 26,
                padding: EdgeInsets.symmetric(horizontal: widget.compact ? 7 : 10),
                decoration: BoxDecoration(
                  color: on ? p.surface : (_hover ? p.fillHover : const Color(0x00000000)),
                  borderRadius: BorderRadius.circular(7),
                  border: Border.all(color: on ? p.line : const Color(0x00000000)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.diamond, size: 14, color: jiraBlue),
                    if (!widget.compact) ...[
                      const SizedBox(width: 6),
                      Text(L.viewJira, maxLines: 1, style: _DashboardButton.style.copyWith(color: fg)),
                    ],
                    if (c.jira.unread > 0) ...[const SizedBox(width: 6), UnreadBadge(count: c.jira.unread)],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 작업 중·완료 수 칩 (표시만). 좁으면 점과 수만.
class _CountChip extends StatelessWidget {
  const _CountChip({super.key, required this.label, required this.count, required this.dot, required this.compact});
  final String label;
  final int count;
  final Color dot;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Semantics(
      label: label,
      excludeSemantics: true,
      child: Container(
        height: 26,
        padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10),
        decoration: BoxDecoration(
          color: p.fill,
          borderRadius: BorderRadius.circular(R.pill),
          border: Border.all(color: p.line),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 6,
              height: 6,
              child: DecoratedBox(decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
            ),
            const SizedBox(width: 6),
            Text(compact ? '$count' : label, maxLines: 1, style: _InboxPill.style.copyWith(color: p.fg2)),
          ],
        ),
      ),
    );
  }
}

/// 대기 칩: 점 + "대기 N" (좁으면 점과 "N"). 연결된 동안 늘 보인다. N>0이면 `hot` 색이고 누르면
/// 인박스 맨 위 세션 크게 보기. 0에서 생길 때 한 번만 짧게 커졌다 돌아온다("애니메이션 줄이기"면 생략).
class _InboxPill extends StatefulWidget {
  const _InboxPill({required this.count, required this.compact, required this.onPressed});
  final int count;
  final bool compact;
  final VoidCallback? onPressed;

  static final style = F.text(size: 12, weight: 590);

  /// 글자 말고 차지하는 폭: 좌우 여백 10 + 점 6 + 간격 6 + 테두리 2.
  static const chrome = 34.0;

  @override
  State<_InboxPill> createState() => _InboxPillState();
}

class _InboxPillState extends State<_InboxPill> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 520));
  late final Animation<double> _scale = TweenSequence<double>([
    TweenSequenceItem(tween: Tween(begin: 1.0, end: 1.14).chain(CurveTween(curve: Curves.easeOut)), weight: 40),
    TweenSequenceItem(tween: Tween(begin: 1.14, end: 1.0).chain(CurveTween(curve: Curves.easeInOut)), weight: 60),
  ]).animate(_c);
  bool _started = false;
  bool _hover = false;

  bool get _reduceMotion => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (widget.count > 0 && !_reduceMotion) _c.forward();
  }

  @override
  void didUpdateWidget(_InboxPill old) {
    super.didUpdateWidget(old);
    // 수가 바뀌는 것만으로는 다시 강조하지 않는다. 없다가 생길 때만.
    if (old.count == 0 && widget.count > 0 && !_reduceMotion) _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final hot = widget.count > 0;
    final tip = hot ? L.inboxOpenTip(widget.count) : L.inboxWaiting(0);
    final pill = Container(
      height: 26,
      padding: EdgeInsets.symmetric(horizontal: widget.compact ? 8 : 10),
      decoration: BoxDecoration(
        color: !hot ? p.fill : (_hover ? p.hotLine : p.hotBg),
        borderRadius: BorderRadius.circular(R.pill),
        border: Border.all(color: hot ? p.hotLine : p.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 6,
            height: 6,
            child: DecoratedBox(
              decoration: BoxDecoration(color: hot ? p.hot : p.faint, shape: BoxShape.circle),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            widget.compact ? '${widget.count}' : L.inboxWaiting(widget.count),
            maxLines: 1,
            style: _InboxPill.style.copyWith(color: hot ? p.hot : p.fg2),
          ),
        ],
      ),
    );
    return Tooltip(
      message: tip,
      child: Semantics(
        button: hot,
        label: tip,
        excludeSemantics: true,
        child: MouseRegion(
          cursor: hot ? SystemMouseCursors.click : MouseCursor.defer,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            key: const ValueKey('topbar-inbox'),
            behavior: HitTestBehavior.opaque,
            onTap: widget.onPressed,
            child: ScaleTransition(scale: _scale, child: pill),
          ),
        ),
      ),
    );
  }
}

/// 상단 바 30px 아이콘 버튼 (목업 `.icon-btn`).
class TopBarIconButton extends StatefulWidget {
  const TopBarIconButton({super.key, required this.icon, required this.tooltip, required this.onPressed});
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  /// 버튼 한 변.
  static const size = 30.0;

  @override
  State<TopBarIconButton> createState() => _TopBarIconButtonState();
}

class _TopBarIconButtonState extends State<TopBarIconButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final enabled = widget.onPressed != null;
    final hot = _hover && enabled;
    return Tooltip(
      message: widget.tooltip,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: widget.tooltip,
        excludeSemantics: true,
        child: MouseRegion(
          cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onPressed,
            child: Opacity(
              opacity: enabled ? 1 : 0.5,
              child: Container(
                width: TopBarIconButton.size,
                height: TopBarIconButton.size,
                decoration: BoxDecoration(
                  color: hot ? p.fillHover : const Color(0x00000000),
                  borderRadius: BorderRadius.circular(7),
                ),
                alignment: Alignment.center,
                child: Icon(widget.icon, size: 16, color: hot ? p.fg : p.muted),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 새 버전 알림 알약 (DESIGN.md M6.6 "화면"): `brand` 바탕. 누르면 업데이트 확인창. 좁으면 아이콘만.
/// 업데이트 알약 내용 (DESIGN.md M6.8 "준비와 적용 나누기"): 새 버전 있음 = 내려받기, 준비 중 = 진행(눌러도 아무것도
/// 안 함), 준비됨 = [다시 시작해서 업데이트](적용 확인창). 그 밖에는 알약이 없다.
class _UpdatePillModel {
  const _UpdatePillModel(this.label, this.tooltip, this.onPressed);
  final String label;
  final String tooltip;
  final VoidCallback? onPressed;

  static _UpdatePillModel? of(BuildContext context, UpdateController u, BoardController controller) {
    if (u.staged != null) return _UpdatePillModel(L.updateApply, L.updateApplyTip, () => confirmApply(context, u, controller));
    if (u.phase == UpdatePhase.preparing) {
      final p = u.progress;
      return _UpdatePillModel(p == null ? L.updatePreparing : L.updateDownloading((p * 100).round()), L.updatePillTip, null);
    }
    final v = u.available;
    if (v != null) return _UpdatePillModel(L.updatePill(v.tag), L.updatePillTip, () => startUpdate(context, u));
    return null;
  }
}

class _UpdatePill extends StatefulWidget {
  const _UpdatePill({required this.label, required this.tooltip, required this.compact, required this.onPressed});
  final String label;
  final String tooltip;
  final bool compact;

  /// null이면 내려받는 중이라 눌러도 아무것도 하지 않는다.
  final VoidCallback? onPressed;

  static final style = F.text(size: 12, weight: 590);

  /// 글자 말고 차지하는 폭: 좌우 여백 20 + 아이콘 13 + 간격 5.
  static const chrome = 38.0;

  @override
  State<_UpdatePill> createState() => _UpdatePillState();
}

class _UpdatePillState extends State<_UpdatePill> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final enabled = widget.onPressed != null;
    return Tooltip(
      message: widget.tooltip,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: widget.label,
        child: MouseRegion(
          cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            key: const ValueKey('topbar-update'),
            onTap: widget.onPressed,
            child: Container(
              height: 26,
              padding: EdgeInsets.symmetric(horizontal: widget.compact ? 7 : 10),
              decoration: BoxDecoration(
                color: _hover && enabled ? p.accentHover : p.brand,
                borderRadius: BorderRadius.circular(R.pill),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.system_update_alt, size: 13, color: p.onBrand),
                  if (!widget.compact) ...[
                    const SizedBox(width: 5),
                    Text(widget.label, maxLines: 1, style: _UpdatePill.style.copyWith(color: p.onBrand)),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
