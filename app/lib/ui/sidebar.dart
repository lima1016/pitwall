// 왼쪽 사이드바 (DESIGN.md 8장, 8.1 M5.3): 워드마크, [프로젝트 추가], 전체 세션·프로젝트·미분류 줄, 연결 상태.
// 프로젝트 줄: 꺾쇠 + 이름 + 상태 점(종류별 하나) + 살아 있는 수·대기 배지. 호버/포커스 때 [▶] 바로 시작과 [⋯] 메뉴.
// 트리 (8.1 "사이드바 트리와 프로젝트 = 터미널"): 프로젝트 줄을 누르면 펼쳐지고 그 프로젝트 터미널이 열린다
// (`openProject`). 펼친 프로젝트 아래 세션 줄을 누르면 그 세션 터미널. "전체 세션"·"미분류"는 보드 거르기.
// 쓰기 동작은 모두 사용자가 누른 버튼에서만 부른다.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/ko.dart';
import '../settings/app_settings.dart';
import '../state/board_controller.dart';
import '../state/board_state.dart';
import '../state/project_dots.dart';
import '../state/project_nav.dart';
import '../state/sidebar_tree.dart';
import '../theme/tokens.dart';
import 'add_project_dialog.dart';
import 'common.dart';
import 'dialog_kit.dart';
import 'new_session_dialog.dart';
import 'sidebar_tree.dart';

class Sidebar extends StatefulWidget {
  const Sidebar({super.key, required this.controller, this.onOpenPanels, this.now, this.tree});
  final BoardController controller;

  /// [⋯] 메뉴의 "메모리/Git 보기". null이면 항목을 숨긴다 (패널은 따로 만들어 병합 때 잇는다).
  final void Function(String projectId)? onOpenPanels;

  /// 새 worktree 브랜치 기본값의 시각. 테스트에서 바꿔 끼운다.
  final DateTime Function()? now;

  /// 트리 펼침 상태. null이면 저장하지 않는 자체 상태를 쓴다 (테스트).
  final SidebarTree? tree;

  static const width = 248.0;

  @override
  State<Sidebar> createState() => _SidebarState();
}

class _SidebarState extends State<Sidebar> {
  SidebarTree? _own;
  SidebarTree get _tree => widget.tree ?? (_own ??= SidebarTree(SettingsStore(null)));

  @override
  void dispose() {
    _own?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: _tree, builder: (context, _) => _build(context));

  BoardController get controller => widget.controller;

  Future<void> _confirmRemove(BuildContext context, ProjectSummary pr) async {
    final ok = await showConfirm(
      context,
      title: Ko.projectsRemove,
      body: Ko.projectsRemoveConfirm(pr.name),
      confirmLabel: Ko.projectsRemove,
      danger: true,
    );
    if (ok) await controller.removeProject(pr);
  }

  Widget _build(BuildContext context) {
    final p = context.pal;
    final board = controller.board;
    final filter = controller.filter;
    final error = controller.sidebarError;
    final tree = _tree;
    // 크게 보기·빈 화면이 아닐 때만 범위 줄(전체·미분류·거른 프로젝트)을 강조한다.
    final focusKey = controller.focusKey;
    final scoped = focusKey == null;
    final focusedProject = scoped ? null : controller.focused?.projectId;
    final layout = controller.split;
    final openKeys = layout == null ? const <String>{} : {...layout.paneIds.map(layout.keyOf).nonNulls};

    Widget item(String key, String name, BoardFilter f, {IconData? icon}) {
      final counts = board.counts(f);
      return _ProjectRow(
        key: ValueKey('project-$key'),
        id: key,
        name: name,
        icon: icon,
        live: counts.live,
        waiting: counts.waiting,
        selected: scoped && filter == f,
        onTap: () => controller.setFilter(f),
      );
    }

    Widget project(ProjectSummary pr) {
      final f = ProjectFilter(pr.id);
      final counts = board.counts(f);
      final dots = projectDots(board.sessions.where(f.matches));
      final open = widget.onOpenPanels;
      final expanded = tree.isExpanded(pr.id);
      final selected = scoped && filter == f;
      final row = _ProjectRow(
        key: ValueKey('project-${pr.id}'),
        id: pr.id,
        name: pr.name,
        live: counts.live,
        waiting: counts.waiting,
        selected: selected,
        emphasized: focusedProject == pr.id,
        leading: TreeChevron(
          key: ValueKey('tree-chevron-${pr.id}'),
          expanded: expanded,
          active: selected || focusedProject == pr.id,
          label: expanded ? Ko.navCollapse(pr.name) : Ko.navExpand(pr.name),
          onPressed: () => tree.toggle(pr.id),
        ),
        dots: dots,
        tooltip: dotsTitle(dots),
        onTap: () {
          tree.expand(pr.id);
          controller.openProject(pr.id);
        },
        quickStarting: controller.isQuickStarting(pr.id),
        onQuickStart: () => controller.quickStart(pr),
        menu: [
          if (open != null) _MenuEntry(Ko.projectsOpenPanelMenu, Icons.article_outlined, () => open(pr.id)),
          _MenuEntry(
            Ko.projectsNewSessionMenu,
            Icons.call_split,
            () => showNewSessionDialog(context, controller, projectId: pr.id, now: widget.now),
          ),
          _MenuEntry(Ko.projectsRemove, Icons.link_off, () => _confirmRemove(context, pr), danger: true),
        ],
      );
      if (!expanded) return row;
      final list = projectSessions(board.sessions, pr.id);
      return Column(
        key: ValueKey('tree-${pr.id}'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          row,
          if (list.isEmpty)
            SidebarEmptyRow(
              key: ValueKey('tree-empty-${pr.id}'),
              projectId: pr.id,
              projectName: pr.name,
              onStart: controller.isQuickStarting(pr.id) ? null : () => controller.quickStart(pr),
            ),
          for (final s in list)
            SidebarSessionRow(
              key: ValueKey('tree-session-${s.key}'),
              session: s,
              selected: s.key == focusKey,
              open: openKeys.contains(s.key),
              onTap: () => controller.openSession(s),
            ),
          const SizedBox(height: S.s1),
        ],
      );
    }

    return Container(
      width: Sidebar.width,
      decoration: BoxDecoration(
        color: p.panel,
        border: Border(right: BorderSide(color: p.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            height: S.topbarH,
            padding: const EdgeInsets.symmetric(horizontal: S.s3),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
            child: const Row(children: [_Wordmark()]),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(S.s2),
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(S.s2, S.s2, S.s2, S.s2),
                  child: Label(Ko.projectsTitle, upper: true),
                ),
                _AddProjectButton(onPressed: () => showAddProjectDialog(context, controller)),
                const SizedBox(height: S.s1 + 2),
                item('all', Ko.projectsAll, const AllFilter(), icon: Icons.grid_view_rounded),
                for (final pr in board.projects) project(pr),
                if (board.hasUnclassified)
                  item('unclassified', Ko.projectsUnclassified, const UnclassifiedFilter(), icon: Icons.inbox_outlined),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(S.s2, S.s2, 0, 0),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: InlineError(error)),
                        PwIconButton(icon: Icons.close, tooltip: Ko.errorClose, onPressed: controller.clearSidebarError),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.all(S.s3),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: p.line))),
            child: ConnectionIndicator(status: controller.status),
          ),
        ],
      ),
    );
  }
}

class _Wordmark extends StatelessWidget {
  const _Wordmark();

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      children: [
        // 기하학적 워드마크: 보라 사각 안의 두 줄(트랙 + 피트 레인)
        Container(
          width: 20,
          height: 20,
          decoration: BoxDecoration(color: p.brand, borderRadius: BorderRadius.circular(R.sm - 1)),
          padding: const EdgeInsets.all(5),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(height: 2, width: 10, color: p.onBrand),
              Container(height: 2, width: 6, color: p.onBrand.withValues(alpha: 0.7)),
            ],
          ),
        ),
        const SizedBox(width: S.s2),
        Text(Ko.appName, style: F.text(size: 15, weight: 590, color: p.fg)),
      ],
    );
  }
}

/// [+ 프로젝트 추가]: 옅은 테두리의 고스트 버튼.
class _AddProjectButton extends StatelessWidget {
  const _AddProjectButton({required this.onPressed});
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return PwPressable(
      onPressed: onPressed,
      semanticLabel: Ko.projectsAdd,
      borderColor: p.line,
      padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: 6),
      child: Row(
        children: [
          Icon(Icons.add, size: 15, color: p.muted),
          const SizedBox(width: S.s2),
          Text(Ko.projectsAdd, style: F.text(size: 13, weight: 510, color: p.fg2)),
        ],
      ),
    );
  }
}

class _MenuEntry {
  const _MenuEntry(this.label, this.icon, this.onSelected, {this.danger = false});
  final String label;
  final IconData icon;
  final VoidCallback onSelected;
  final bool danger;
}

class _ProjectRow extends StatefulWidget {
  const _ProjectRow({
    super.key,
    required this.id,
    required this.name,
    required this.live,
    required this.waiting,
    required this.selected,
    required this.onTap,
    this.icon,
    this.leading,
    this.emphasized = false,
    this.dots = const [],
    this.tooltip,
    this.onQuickStart,
    this.quickStarting = false,
    this.menu,
  });

  final String id;
  final String name;
  final IconData? icon;

  /// 있으면 아이콘 대신 맨 앞에 둔다 (프로젝트 줄의 트리 꺾쇠).
  final Widget? leading;

  /// 지금 세션이 이 프로젝트에 있다: 배경 없이 이름만 진하게.
  final bool emphasized;
  final int live;
  final int waiting;
  final bool selected;
  final VoidCallback onTap;
  final List<StatusDot> dots;
  final String? tooltip;

  /// 있으면 호버/포커스 때 [▶]와 [⋯]를 보인다 (개별 프로젝트 줄만).
  final VoidCallback? onQuickStart;
  final bool quickStarting;
  final List<_MenuEntry>? menu;

  @override
  State<_ProjectRow> createState() => _ProjectRowState();
}

class _ProjectRowState extends State<_ProjectRow> {
  bool _hover = false;
  bool _focusWithin = false;
  bool _menuOpen = false;
  final _menu = MenuController();

  bool get _active => _hover || _focusWithin || _menuOpen;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final hasActions = widget.menu != null;
    final active = hasActions && _active;
    final rowBg = Color.alphaBlend(p.fillHover, p.panel);
    final bg = widget.selected || _hover ? rowBg : const Color(0x00000000);

    Widget main = PwPressable(
      onPressed: widget.onTap,
      selected: widget.selected,
      semanticLabel: widget.name,
      color: bg,
      hoverColor: const Color(0x00000000),
      padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: S.s1 + 3),
      child: Row(
        children: [
          widget.leading ?? Icon(widget.icon ?? Icons.folder_outlined, size: 15, color: widget.selected ? p.accent : p.faint),
          const SizedBox(width: S.s2),
          Expanded(
            child: Text(
              widget.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: F.text(
                size: 13,
                weight: widget.selected || widget.emphasized ? 590 : 400,
                color: widget.selected || widget.emphasized ? p.fg : p.fg2,
              ),
            ),
          ),
          AnimatedOpacity(
            opacity: active ? 0 : 1,
            duration: const Duration(milliseconds: 120),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.dots.isNotEmpty) ...[
                  // 상태 종류가 아주 많으면(최대 7) 줄을 넘지 않게 살짝 줄인다. 보통은 그대로 크기.
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 112),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: _Dots(projectId: widget.id, dots: widget.dots),
                    ),
                  ),
                  const SizedBox(width: S.s2 - 2),
                ],
                if (widget.waiting > 0) ...[
                  Tooltip(
                    message: Ko.waitingCount(widget.waiting),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                        color: p.hotBg,
                        borderRadius: BorderRadius.circular(R.pill),
                        border: Border.all(color: p.hot.withValues(alpha: 0.4)),
                      ),
                      child: Text('${widget.waiting}', style: F.text(size: 11, weight: 590, color: p.hot)),
                    ),
                  ),
                  const SizedBox(width: S.s1),
                ],
                Container(
                  constraints: const BoxConstraints(minWidth: 20),
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(R.pill),
                    border: Border.all(color: p.line),
                  ),
                  child: Text(
                    '${widget.live}',
                    textAlign: TextAlign.center,
                    style: F.text(size: 11, weight: 510, color: p.muted),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    // 왼쪽 가장자리 강조선 (웹 `.nav-item.active`의 inset 2px).
    main = Stack(
      children: [
        main,
        if (widget.selected)
          Positioned(
            left: 0,
            top: 6,
            bottom: 6,
            child: Container(
              width: 2,
              decoration: BoxDecoration(color: p.accent, borderRadius: BorderRadius.circular(1)),
            ),
          ),
      ],
    );
    final tip = widget.tooltip;
    if (tip != null) main = Tooltip(message: tip, waitDuration: const Duration(milliseconds: 400), child: main);

    if (!hasActions) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: MouseRegion(
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: main,
        ),
      );
    }

    final actions = Positioned(
      right: 4,
      top: 0,
      bottom: 0,
      child: Center(
        child: AnimatedOpacity(
          key: ValueKey('actions-${widget.id}'),
          opacity: active ? 1 : 0,
          duration: const Duration(milliseconds: 120),
          child: IgnorePointer(
            ignoring: !active,
            child: Container(
              padding: const EdgeInsets.only(left: S.s2),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [rowBg.withValues(alpha: 0), rowBg, rowBg],
                  stops: const [0, 0.25, 1],
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _RowIconButton(
                    key: ValueKey('quick-${widget.id}'),
                    icon: Icons.play_arrow_rounded,
                    tooltip: Ko.projectsQuickStart(widget.name),
                    color: p.accent,
                    onPressed: widget.quickStarting ? null : widget.onQuickStart,
                  ),
                  const SizedBox(width: 2),
                  MenuAnchor(
                    controller: _menu,
                    style: pwMenuStyle(context),
                    alignmentOffset: const Offset(-160, 4),
                    onOpen: () => setState(() => _menuOpen = true),
                    onClose: () => setState(() => _menuOpen = false),
                    menuChildren: [
                      for (final m in widget.menu!)
                        MenuItemButton(
                          style: pwMenuItemStyle(context, danger: m.danger),
                          leadingIcon: Icon(m.icon, size: 15),
                          onPressed: m.onSelected,
                          child: Text(m.label),
                        ),
                    ],
                    builder: (context, menu, _) => _RowIconButton(
                      key: ValueKey('more-${widget.id}'),
                      icon: Icons.more_horiz,
                      tooltip: Ko.projectsMore(widget.name),
                      color: _menuOpen ? p.fg : p.muted,
                      pressed: _menuOpen,
                      onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onFocusChange: (f) => setState(() => _focusWithin = f),
          child: Stack(children: [main, actions]),
        ),
      ),
    );
  }
}

/// 줄 안의 24px 아이콘 버튼. 키보드로 닿고(Tab) Enter/Space로 누른다.
class _RowIconButton extends StatelessWidget {
  const _RowIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.color,
    required this.onPressed,
    this.pressed = false,
  });
  final IconData icon;
  final String tooltip;
  final Color color;
  final VoidCallback? onPressed;
  final bool pressed;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final hover = p.brightness == Brightness.dark ? const Color(0x1AFFFFFF) : const Color(0x14000000);
    return Tooltip(
      message: tooltip,
      child: Opacity(
        opacity: onPressed == null ? 0.45 : 1,
        child: PwPressable(
          onPressed: onPressed,
          semanticLabel: tooltip,
          color: pressed ? hover : const Color(0x00000000),
          hoverColor: hover,
          radius: R.xs,
          child: SizedBox(width: 24, height: 24, child: Icon(icon, size: 16, color: color)),
        ),
      ),
    );
  }
}

/// 상태 종류별 점 + 개수. 색만으로 구분하지 않도록 툴팁·접근성 라벨에 이름을 쓴다.
class _Dots extends StatelessWidget {
  const _Dots({required this.projectId, required this.dots});
  final String projectId;
  final List<StatusDot> dots;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < dots.length; i++) ...[
          if (i > 0) const SizedBox(width: 6),
          Semantics(
            key: ValueKey('dot-$projectId-${dots[i].kind.name}'),
            label: '${dots[i].kind.label}: ${dots[i].count}',
            excludeSemantics: true,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (dots[i].kind == DotKind.done)
                  Icon(Icons.check_circle_outline, size: 10, color: p.muted)
                else
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(color: p.status(dots[i].kind.status!), shape: BoxShape.circle),
                  ),
                const SizedBox(width: 3),
                Text(
                  '${dots[i].count}',
                  style: F.text(size: 11, weight: 590, color: p.muted).copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// 연결 상태 점 + 라벨. 색만으로 구분하지 않도록 라벨을 같이 쓴다.
class ConnectionIndicator extends StatelessWidget {
  const ConnectionIndicator({super.key, required this.status});
  final ConnectionStatus status;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final (color, label) = switch (status) {
      ConnectionStatus.connecting => (p.muted, Ko.connConnecting),
      ConnectionStatus.open => (p.ok, Ko.connOpen),
      ConnectionStatus.reconnecting => (p.hot, Ko.connReconnecting),
      ConnectionStatus.serverDown => (p.bad, Ko.connDown),
    };
    return Row(
      children: [
        Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: S.s2),
        Expanded(child: Text(label, style: F.text(size: 12, color: p.muted))),
      ],
    );
  }
}
