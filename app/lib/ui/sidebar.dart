// 왼쪽 사이드바 맨 위 화면 메뉴 [세션 · 대시보드 · Jira](M6.5-J3), [프로젝트 추가],
// 전체 세션·프로젝트·미분류 줄, 연결 상태. Jira 화면에서는 화면 메뉴 아래가 Jira 메뉴다(사이드바 하나).
// 프로젝트 줄: 꺾쇠 + 이름 + 상태 점(종류별 하나) + 살아 있는 수·대기 배지. 호버/포커스 때 [⋯] 메뉴(새 세션은 탭 줄 [+], 2026-12-08).
// 트리 (8.1 "사이드바 트리와 프로젝트 = 터미널"): 프로젝트 줄을 누르면 펼쳐지고 그 프로젝트 터미널이 열린다
// (`openProject`). 펼친 프로젝트 아래 세션 줄을 누르면 그 세션 터미널. "전체 세션"·"미분류"는 보드 거르기.
// 쓰기 동작은 모두 사용자가 누른 버튼에서만 부른다.

import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../api/hooks_types.dart';
import '../api/launch_types.dart' show pathKey;
import '../api/team_types.dart' show Team;
import '../api/types.dart';
import '../i18n/strings.dart';
import '../pet/pet_quick.dart';
import '../settings/app_settings.dart';
import '../state/board_controller.dart';
import '../state/board_state.dart';
import '../state/inbox.dart';
import '../state/jira_screen.dart';
import '../state/notices.dart';
import '../state/project_dots.dart';
import '../state/project_nav.dart';
import '../state/session_groups.dart';
import '../state/sidebar_tree.dart';
import '../theme/project_color.dart';
import '../theme/tokens.dart';
import 'sketchbook.dart';
import '../update/update_controller.dart';
import 'add_project_dialog.dart';
import 'common.dart';
import 'dialog_kit.dart';
import 'context_menu.dart';
import 'hooks_connect.dart' show showHooksConnectDialog;
import 'jira/jira_common.dart' show JiraMark;
import 'jira_view.dart' show JiraScreenNav, UnreadBadge;
import 'live_session.dart';
import 'new_session_dialog.dart';
import 'new_team_dialog.dart';
import 'session_rename_dialog.dart';
import 'sidebar_tree.dart';
import 'slop_draggable.dart';
import 'stop_confirm.dart';
import 'team_sidebar.dart';
import 'top_bar.dart' show SettingsButton, SidebarSessionCounts;

class Sidebar extends StatefulWidget {
  const Sidebar({
    super.key,
    required this.controller,
    this.onOpenPanels,
    this.showArt = true,
    this.onNavigate,
    this.now,
    this.tree,
    this.jira,
    this.header,
    this.onOpenSettings,
    this.update,
  });
  final BoardController controller;
  final bool showArt;
  final VoidCallback? onNavigate;

  /// 업데이트를 기다리면 아래 줄 ⚙에 점 (#273 U2).
  final UpdateController? update;

  /// 아래 줄 펫 버튼 오른쪽 설정 버튼(2026-12-05, 맨 위 로고 옆에서 옮김). null이면 숨긴다.
  final VoidCallback? onOpenSettings;

  /// 맨 위 머리(로고·설정·접기·세션 수 칩, DESIGN.md 8장 "상단 바 없음"). 없으면(테스트) 그리지 않는다.
  final Widget? header;

  /// Jira 화면 상태. 있으면(Jira 화면) 프로젝트 목록 대신 화면 메뉴 아래 Jira 메뉴를 그린다
  /// (DESIGN.md M6.5-J3 사이드바 하나).
  final JiraScreen? jira;

  /// [⋯] 메뉴의 "메모리/Git 보기". null이면 항목을 숨긴다 (패널은 따로 만들어 병합 때 잇는다).
  final void Function(String projectId)? onOpenPanels;

  /// 지금 시각(경과 시간 표시). 테스트에서 바꿔 끼운다.
  final DateTime Function()? now;

  /// 트리 펼침 상태. null이면 저장하지 않는 자체 상태를 쓴다 (테스트).
  final SidebarTree? tree;

  static const width = 248.0;

  @override
  State<Sidebar> createState() => _SidebarState();
}

class _SidebarState extends State<Sidebar> {
  // 프로젝트 끌기 (DESIGN.md 2026-12-04). 끄는 동안 아무것도 접거나 옮기지 않는다:
  // 잡은 줄은 제자리에서 흐려지고, 이름표가 마우스를 따라오며, 놓일 자리에 가로선이 보인다.
  final _scroll = ScrollController();
  final _listKey = GlobalKey();

  /// 프로젝트 묶음(줄 + 펼친 세션)마다 하나. 놓일 자리를 포인터 위치로 고를 때 쓴다.
  final _blockKeys = <String, GlobalKey>{};
  ({List<String> ids, String id, int from})? _drag;

  /// 놓일 자리: [_drag]의 `ids`에서 이 번째 묶음 앞(길이와 같으면 맨 끝). 제자리면 null.
  int? _slot;
  double? _pointerY;
  Timer? _edgeTimer;

  /// 가장자리 자동 스크롤: 목록 위·아래 이 거리 안이면 프레임마다 [_edgeStep]px씩 굴린다.
  static const _edgeZone = 32.0;
  static const _edgeStep = 8.0;

  void _dragStart(List<String> ids, String id) {
    final from = ids.indexOf(id);
    if (from < 0) return;
    setState(() {
      _drag = (ids: ids, id: id, from: from);
      _slot = null;
    });
  }

  /// 포인터 움직임은 사이드바 전체의 [Listener]로 받는다. 잡은 줄이 스크롤되어 사라져도(목록이 지운다) 끌기가
  /// 이어지게 하려는 것이다(그 줄의 `Draggable` 콜백은 그때 멈춘다).
  void _pointerMove(PointerMoveEvent e) {
    if (_drag == null) return;
    _pointerY = e.position.dy;
    _updateSlot();
    _edgeTimer ??= Timer.periodic(const Duration(milliseconds: 16), (_) => _edgeScroll());
  }

  /// 포인터가 어느 묶음의 위 절반이면 그 앞, 아래 절반이면 그 뒤. 자기 앞·뒤는 제자리(null).
  void _updateSlot() {
    final drag = _drag;
    final y = _pointerY;
    if (drag == null || y == null) return;
    var slot = drag.ids.length;
    for (var i = 0; i < drag.ids.length; i++) {
      final box = _blockKeys[drag.ids[i]]?.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) continue;
      if (y < box.localToGlobal(Offset.zero).dy + box.size.height / 2) {
        slot = i;
        break;
      }
    }
    final next = slot == drag.from || slot == drag.from + 1 ? null : slot;
    if (next != _slot) setState(() => _slot = next);
  }

  /// 포인터가 목록 위·아래 가장자리에 있으면 사이드바를 굴리고, 굴린 뒤 놓일 자리를 다시 고른다.
  void _edgeScroll() {
    final box = _listKey.currentContext?.findRenderObject() as RenderBox?;
    final y = _pointerY;
    if (_drag == null || box == null || y == null || !_scroll.hasClients) return;
    final top = box.localToGlobal(Offset.zero).dy;
    final bottom = top + box.size.height;
    final dir = y < top + _edgeZone ? -1.0 : (y > bottom - _edgeZone ? 1.0 : 0.0);
    if (dir == 0) return;
    final pos = _scroll.position;
    final next = (pos.pixels + dir * _edgeStep).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if (next == pos.pixels) return;
    _scroll.jumpTo(next);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _updateSlot();
    });
  }

  void _dragEnd() {
    final tree = _tree;
    final drag = _drag;
    final slot = _slot;
    _edgeTimer?.cancel();
    _edgeTimer = null;
    _pointerY = null;
    if (drag == null) return;
    setState(() {
      _drag = null;
      _slot = null;
    });
    if (slot != null) tree.moveProject(drag.ids, drag.id, slot > drag.from ? slot - 1 : slot);
  }

  SidebarTree? _own;

  /// "끝난 N개"를 펼친 프로젝트 id. 저장하지 않는다(기본은 접힘).
  final _endedOpen = <String>{};
  SidebarTree get _tree => widget.tree ?? (_own ??= SidebarTree(SettingsStore(null)));

  // 인박스 경과 시간은 줄마다 `AgoText`가 자기 경계에 맞춰 스스로 다시 그린다.
  // 사이드바 전체를 1초마다 다시 빌드하지 않는다 (DESIGN.md M6.7).

  /// 접은 세션 그룹 `프로젝트 id/그룹 id`. 저장하지 않는다(기본 펼침).
  final _groupClosed = <String>{};

  /// 접은 팀 id. 저장하지 않는다(기본 펼침).
  final _teamClosed = <String>{};

  /// 줄 안 입력칸으로 이름을 받는 중인 그룹. [groupId]가 null이면
  /// 새 그룹(그룹들 맨 아래 입력칸 줄), [move]는 만든 뒤 넣을 세션. 저장하지 않는다.
  ({String projectId, String? groupId, Session? move})? _editing;

  DateTime _now() => (widget.now ?? DateTime.now)();

  @override
  void dispose() {
    _edgeTimer?.cancel();
    _scroll.dispose();
    _own?.dispose();
    super.dispose();
  }

  // Tab 순서는 위젯 순서(위에서 아래)로 한다. 읽기 순서 정책은 줄 안에 꺾쇠·[⋯]가 겹친 프로젝트 줄에서
  // 같은 줄을 오가며 빠져나오지 못했다.
  @override
  Widget build(BuildContext context) => FocusTraversalGroup(
    policy: WidgetOrderTraversalPolicy(),
    child: Listener(
      onPointerMove: _pointerMove,
      onPointerUp: (_) => _dragEnd(),
      onPointerCancel: (_) => _dragEnd(),
      // 팀 이벤트는 사이드바만 다시 그린다(가운데·터미널은 듣지 않는다).
      child: ListenableBuilder(
        listenable: Listenable.merge([_tree, controller.teams.sidebarChanges]),
        builder: (context, _) => _build(context),
      ),
    ),
  );

  BoardController get controller => widget.controller;

  Future<void> _confirmRemove(BuildContext context, ProjectSummary pr) async {
    final ok = await showConfirm(
      context,
      title: L.projectsRemove,
      body: L.projectsRemoveConfirm(pr.name),
      confirmLabel: L.projectsRemove,
      danger: true,
    );
    if (ok) await controller.removeProject(pr);
  }

  Widget _build(BuildContext context) {
    final p = context.pal;
    // Jira 화면: 화면 메뉴 아래 Jira 메뉴 (사이드바 옆에 칸이 하나 더 생기지 않는다).
    final jira = widget.jira;
    if (jira != null && jira.ws != null) {
      return _frame(
        context,
        const [],
        body: JiraScreenNav(
          screen: jira,
          header: [_ViewMenu(controller: controller, onNavigate: widget.onNavigate)],
        ),
      );
    }
    final board = controller.board;
    final filter = controller.filter;
    final error = controller.sidebarError;
    final tree = _tree;
    // 세션 보드에서 개별 세션이나 팀을 열지 않았을 때만 범위 줄(전체·미분류·거른 프로젝트)을 강조한다.
    final onBoard = controller.view == AppView.board;
    final focusKey = onBoard ? controller.focusKey : null;
    final scoped = onBoard && focusKey == null && controller.teamChannel == null;
    final layout = controller.split;
    final openKeys = layout == null ? const <String>{} : {...layout.visibleKeys};
    final inbox = inboxSessions(board.sessions);
    final now = _now();

    Widget item(String key, String name, BoardFilter f, {IconData? icon}) {
      final counts = board.counts(f);
      return _ProjectRow(
        key: ValueKey('project-$key'),
        id: key,
        name: name,
        icon: icon,
        live: counts.live + counts.finished,
        waiting: counts.waiting,
        selected: scoped && filter == f,
        onTap: () {
          controller.setFilter(f);
          widget.onNavigate?.call();
        },
      );
    }

    final saved = tree.ordered(board.projects, (pr) => pr.id);
    final ids = [for (final pr in saved) pr.id];
    final ordered = saved;
    _blockKeys.removeWhere((id, _) => !ids.contains(id));
    final slot = _drag == null ? null : _slot;

    // 프로젝트 묶: 첫 묶음이 아니면 위에 구분선, 세션 안내선은 프로젝트 색.
    Widget project(ProjectSummary pr, {required int index}) {
      final first = index == 0;
      final body = _projectBody(
        context,
        pr,
        tree,
        scoped: scoped,
        focusKey: focusKey,
        openKeys: openKeys,
        now: now,
        ids: ids,
        index: index,
      );
      // 놓일 자리 선: 그 묶음 위(맨 끝이면 마지막 묶음 아래)에 2px accent. 줄 높이를 바꾸지 않게 위에 그린다.
      // 위젯 구조는 끌기 전후로 같게 둔다(바뀌면 끌기 제스처가 끊긴다).
      final line = BorderSide(color: p.navigation, width: 2);
      final mark = slot == index
          ? Border(top: line)
          : (slot == ordered.length && index == ordered.length - 1 ? Border(bottom: line) : null);
      return KeyedSubtree(
        key: ValueKey('tree-${pr.id}'),
        child: DecoratedBox(
          key: _blockKeys.putIfAbsent(pr.id, GlobalKey.new),
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(border: mark),
          child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!first)
              Container(
                key: ValueKey('project-divider-${pr.id}'),
                height: 1,
                margin: const EdgeInsets.fromLTRB(S.s2, 4, S.s2, 4),
                color: p.lineSoft,
              ),
              body,
            ],
          ),
        ),
      );
    }

    return _frame(context, [
      SliverList.list(
        children: [
          _ViewMenu(controller: controller, onNavigate: widget.onNavigate),
          _SectionHeader(
            first: true,
            title: L.projectsTitle,
            trailing: _RowIconButton(
              key: const ValueKey('add-project'),
              icon: Icons.add,
              tooltip: L.projectsAdd,
              color: p.muted,
              size: 22,
              onPressed: () => showAddProjectDialog(context, controller),
            ),
          ),
          item('all', L.projectsAll, const AllFilter(), icon: Icons.space_dashboard_outlined),
        ],
      ),
      // 프로젝트들. 끌어서 순서 바꾸기는 각 줄의 끌기(_dragStart, 사이드바 Listener의 _pointerMove/_dragEnd).
      SliverList.list(children: [for (var i = 0; i < ordered.length; i++) project(ordered[i], index: i)]),
      SliverList.list(
        children: [
          if (board.hasUnclassified)
            item('unclassified', L.projectsUnclassified, const UnclassifiedFilter(), icon: Icons.inbox_outlined),
          // "나를 기다리는 세션" 인박스: 2026-12-02부터 프로젝트 목록 아래 (8.1 "사이드바 개편"). 대기가 없으면 섹션째 없다.
          if (inbox.isNotEmpty) ...[
            _SectionHeader(
              title: L.inboxTitle,
              trailing: Text(
                '${inbox.length}',
                key: const ValueKey('inbox-count'),
                style: F.text(size: 11, weight: 590, color: p.hot),
              ),
            ),
            for (final s in inbox)
              InboxItem(
                key: ValueKey('inbox-${s.key}'),
                session: s,
                projectName: board.projectName(s.projectId) ?? L.projectsUnclassified,
                clock: _now,
                onTap: () {
                  controller.openSession(s);
                  widget.onNavigate?.call();
                },
              ),
          ],
        ],
      ),
    ], top: error == null ? null : _SidebarError(error: error, onClose: controller.clearSidebarError));
  }

  /// 프로젝트 줄 + 펼쳤으면 그 세션 줄들.
  Widget _projectBody(
    BuildContext context,
    ProjectSummary pr,
    SidebarTree tree, {
    required bool scoped,
    required String? focusKey,
    required Set<String> openKeys,
    required DateTime now,
    required List<String> ids,
    required int index,
  }) {
    final p = context.pal;
    final board = controller.board;
    final filter = controller.filter;
    final focusedProject = focusKey == null ? null : controller.focused?.projectId;
    final tint = projectColor(p, pr.id);
    final guide = tint.withValues(alpha: 0.45);
    final f = ProjectFilter(pr.id);
    final counts = board.counts(f);
    final dots = projectDots(board.sessionsOf(pr.id));
    final open = widget.onOpenPanels;
    final expanded = tree.isExpanded(pr.id);
    final selected = scoped && filter == f;
    final projectRow = _ProjectRow(
      key: ValueKey('project-${pr.id}'),
      id: pr.id,
      name: pr.name,
      live: counts.live,
      waiting: counts.waiting,
      selected: selected,
      emphasized: focusedProject == pr.id,
      leading: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TreeChevron(
            key: ValueKey('tree-chevron-${pr.id}'),
            expanded: expanded,
            active: selected || focusedProject == pr.id,
            label: expanded ? L.navCollapse(pr.name) : L.navExpand(pr.name),
            onPressed: () => tree.toggle(pr.id),
          ),
          const SizedBox(width: 4),
          ProjectAvatar(key: ValueKey('avatar-${pr.id}'), projectId: pr.id, name: pr.name),
        ],
      ),
      // 대기는 점 대신 줄 오른쪽 배지로 (8.1 "사이드바 개편").
      // 상태 점·대기 배지는 두지 않는다: 왼쪽 아래 합계 줄과 세션 줄이 같은 것을 보인다. 개수는 툴팁에.
      tooltip: dotsTitle(dots),
      onTap: () {
        tree.expand(pr.id);
        controller.openProject(pr.id);
        widget.onNavigate?.call();
      },
      menu: [
        if (open != null) _MenuEntry(L.projectsOpenPanelMenu, Icons.article_outlined, () => open(pr.id)),
        _MenuEntry(
          L.projectsNewSessionMenu,
          Icons.call_split,
          () => showNewSessionDialog(context, controller, projectId: pr.id),
        ),
        _MenuEntry(L.projectsPastConversationMenu, Icons.history, () => controller.openPastConversation(pr)),
        _MenuEntry(L.groupNew, Icons.create_new_folder_outlined, () => _startNewGroup(pr, tree)),
        _MenuEntry(L.teamNew, Icons.diamond_outlined, () {
          tree.expand(pr.id);
          showTeamNameDialog(context, controller, projectId: pr.id);
        }),
        _MenuEntry(L.projectsRemove, Icons.link_off, () => _confirmRemove(context, pr), danger: true),
      ],
    );
    // 그룹에 든 세션을 프로젝트 줄에 놓으면 그룹에서 뺀다. 끌기 제스처가 끊기지
    // 않게 늘 감싼다.
    final row = DragTarget<SidebarSessionDrag>(
      onWillAcceptWithDetails: (d) => d.data.session.projectId == pr.id && d.data.session.group != null,
      onAcceptWithDetails: (d) => controller.moveToGroup(d.data.session, null),
      builder: (context, candidates, _) => DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: candidates.isEmpty
            ? const BoxDecoration()
            : BoxDecoration(
                borderRadius: BorderRadius.circular(R.sm),
                border: Border.all(color: context.pal.accent),
              ),
        child: SlopDraggable<_ProjectDragData>(
          data: _ProjectDragData(pr.id),
          dragAnchorStrategy: pointerDragAnchorStrategy,
          feedback: dragChip(context, pr.name),
          childWhenDragging: Opacity(opacity: 0.4, child: projectRow),
          onDragStarted: () => _dragStart(ids, pr.id),
          child: projectRow,
        ),
      ),
    );
    if (!expanded) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [row]);
    // 팀원은 팀 아래에만 보인다(그룹·그룹 없음 묶음에는 빠진다).
    final teams = controller.teams.teams(pr.id);
    final teamIds = {for (final t in teams) t.id};
    final list = [
      for (final s in projectSessions(board.sessions, pr.id))
        if (!teamIds.contains(s.team)) s,
    ];
    final editing = _editing?.projectId == pr.id ? _editing : null;
    // 세션이 없으면 줄만 (M6.0: "세션 없음 · ▶ 시작" 줄은 없앴다. 탭 줄 [+]·프로젝트 빈 화면으로 시작한다).
    if (list.isEmpty && pr.groups.isEmpty && teams.isEmpty && editing == null) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [row]);
    }
    // 끝난 세션은 "끝난 N개" 줄 하나로 접는다(펼치면 보인다). 지금 보거나 칸에 열린 끝난 세션은 접혀도 보인다.
    final finished = [
      for (final s in list)
        if (s.status.isFinished) s,
    ];
    final showFinished = _endedOpen.contains(pr.id);
    // 그룹이나 팀이 있으면 세션 줄을 끌어 넣는다. 팀원 줄은 끌지 않는다(팀에서 빼기는 메뉴).
    final draggable = pr.groups.isNotEmpty || teams.isNotEmpty;
    Widget sessionRow(Session s, {double inset = 0, Team? team}) => _GroupableSessionRow(
      key: ValueKey('tree-session-${s.key}'),
      project: pr,
      session: s,
      draggable: draggable && team == null,
      onLeaveTeam: team == null ? null : () => _teamCall(context, () => controller.removeTeamMember(team.id, s)),
      onMove: (g) => controller.moveToGroup(s, g),
      onNewGroup: () => _startNewGroup(pr, tree, move: s),
      onRename: () async {
        final picked = await askSessionName(context, s);
        if (picked != null) await controller.renameSession(s, picked.$1);
      },
      onStop: s.canStop && !controller.isStopping(s) ? () => confirmStopSession(context, controller, s) : null,
      child: team == null
          ? SidebarSessionRow(
              number: p.racing ? board.raceNumber(s) : null,
              session: s,
              selected: s.key == focusKey,
              open: openKeys.contains(s.key),
              unseen: controller.isUnseenDone(s),
              tint: tint,
              inset: inset,
              mainFolder: pathKey(s.workspace) == pathKey(pr.path),
              worktree: !_inFolder(s.workspace, pr.path),
              onTap: () {
                controller.openSession(s);
                widget.onNavigate?.call();
              },
            )
          // 팀원 줄은 활동 글자를 보인다. 사이드바는 활동만 바뀐 것에 다시 그려지지 않으므로 이 줄만 [LiveSession]으로.
          : LiveSession(
              session: s,
              controller: controller,
              builder: (context, cur) {
                return SidebarSessionRow(
                  number: p.racing ? board.raceNumber(cur) : null,
                  session: cur,
                  selected: cur.key == focusKey,
                  open: openKeys.contains(cur.key),
                  unseen: controller.isUnseenDone(cur),
                  tint: tint,
                  inset: inset,
                  mainFolder: pathKey(cur.workspace) == pathKey(pr.path),
                  worktree: !_inFolder(cur.workspace, pr.path),
                  activity: cur.currentActivity,
                  // 팀원 터미널은 잠깐 연다: [← 채널]로 돌아간다.
                  onTap: () {
                    controller.peekMember(cur);
                    widget.onNavigate?.call();
                  },
                );
              },
            ),
    );
    bool visible(Session s) =>
        !s.status.isFinished || showFinished || s.key == focusKey || openKeys.contains(s.key);
    // 세션 그: 그룹 없는 세션이 맨 위(제목 줄 없이), 그다음 그룹 폴더들.
    // 그룹이 없으면 예전 모양.
    final sections = groupSessions(list, pr.groups);
    final order = [for (final g in pr.groups) g.id];
    void dropGroup(String target, String moved, {required bool after}) {
      final from = order.indexOf(moved);
      var to = order.indexOf(target) + (after ? 1 : 0);
      if (from < 0 || to < 0) return;
      if (from < to) to--;
      if (to != from) controller.moveGroup(pr.id, moved, to);
    }

    Widget folder(GroupSection sec) {
      final g = sec.group!;
      final key = '${pr.id}/${g.id}';
      final open = !_groupClosed.contains(key);
      final renaming = editing?.groupId == g.id;
      return SidebarDropZone(
        key: ValueKey('tree-group-${pr.id}-${g.id}'),
        projectId: pr.id,
        groupId: g.id,
        onDropSession: (s) => controller.moveToGroup(s, g.id),
        onDropGroup: (moved, {required after}) => dropGroup(g.id, moved, after: after),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SidebarGroupHeader(
              key: ValueKey('group-head-${pr.id}-${g.id}'),
              label: g.name,
              live: sec.sessions.where((s) => !s.status.isFinished).length,
              guideColor: guide,
              expanded: open,
              onToggle: () => setState(() => open ? _groupClosed.add(key) : _groupClosed.remove(key)),
              drag: SidebarGroupDrag(pr.id, g.id),
              editing: renaming,
              onSubmitName: (name) {
                setState(() => _editing = null);
                if (name != g.name) controller.renameGroup(pr.id, g.id, name);
              },
              onCancelEdit: () => setState(() => _editing = null),
              menu: [
                MenuItemButton(
                  style: pwMenuItemStyle(context),
                  leadingIcon: const Icon(Icons.edit_outlined, size: 15),
                  onPressed: () => setState(() => _editing = (projectId: pr.id, groupId: g.id, move: null)),
                  child: Text(L.tabRename),
                ),
                MenuItemButton(
                  style: pwMenuItemStyle(context),
                  leadingIcon: const Icon(Icons.folder_off_outlined, size: 15),
                  onPressed: () => controller.deleteGroup(pr.id, g.id),
                  child: Text(L.groupUngroup),
                ),
              ],
            ),
            if (open)
              for (final s in sec.sessions)
                if (visible(s)) sessionRow(s, inset: groupInset),
          ],
        ),
      );
    }

    final rows = sections.isEmpty
        ? [
            for (final s in list)
              if (visible(s)) sessionRow(s),
          ]
        : [
            for (final sec in sections)
              if (sec.group == null)
                SidebarDropZone(
                  key: ValueKey('tree-loose-${pr.id}'),
                  projectId: pr.id,
                  groupId: null,
                  onDropSession: (s) => controller.moveToGroup(s, null),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final s in sec.sessions)
                        if (visible(s)) sessionRow(s),
                    ],
                  ),
                )
              else
                folder(sec),
          ];
    final newGroup = editing != null && editing.groupId == null
        ? SidebarGroupHeader(
            key: ValueKey('group-new-${pr.id}'),
            label: '',
            live: 0,
            guideColor: guide,
            expanded: false,
            editing: true,
            onSubmitName: (name) {
              setState(() => _editing = null);
              controller.createGroup(pr.id, name, move: editing.move);
            },
            onCancelEdit: () => setState(() => _editing = null),
          )
        : null;
    final teamRows = [
      for (final t in teams)
        SidebarTeam(
          key: ValueKey('tree-team-${t.id}'),
          team: t,
          members: controller.teams.members(t.id),
          unread: controller.teams.unread(t.id),
          expanded: !_teamClosed.contains(t.id),
          guideColor: guide,
          onToggle: () => setState(() => _teamClosed.contains(t.id) ? _teamClosed.remove(t.id) : _teamClosed.add(t.id)),
          onOpen: () {
            controller.openTeamChannel(t.id);
            widget.onNavigate?.call();
          },
          selected: controller.teamChannel == t.id && controller.view == AppView.board,
          onAddMember: () => _addMember(context, pr, t),
          onRename: () => showTeamNameDialog(context, controller, projectId: pr.id, team: t),
          onDelete: () => _confirmDeleteTeam(context, t),
          onDropSession: (s) => _teamCall(context, () => controller.addTeamMember(t.id, s)),
          memberRow: (s) => sessionRow(s, inset: groupInset, team: t),
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row,
        ...rows,
        ?newGroup,
        ...teamRows,
        if (finished.isNotEmpty)
          SidebarEndedToggle(
            key: ValueKey('tree-ended-${pr.id}'),
            count: finished.length,
            expanded: showFinished,
            guideColor: guide,
            onPressed: () => setState(() => showFinished ? _endedOpen.remove(pr.id) : _endedOpen.add(pr.id)),
          ),
        const SizedBox(height: S.s1),
      ],
    );
  }

  /// 팀 요청 하나. 실패하면 알림 한 줄(글자만, 잠시 뒤 닫힌다).
  Future<void> _teamCall(BuildContext context, Future<void> Function() call) async {
    final notices = NoticeScope.read(context);
    try {
      await call();
    } on Object catch (e) {
      notices?.show(AppNotice(id: 'team-error', title: teamErrorText(controller, e, member: true), tone: NoticeTone.bad));
    }
  }

  /// [+ 팀원]: 새 세션 창을 그 팀으로 연다(위치 고르기는 그대로).
  void _addMember(BuildContext context, ProjectSummary pr, Team t) =>
      showNewSessionDialog(context, controller, projectId: pr.id, team: t.id);

  Future<void> _confirmDeleteTeam(BuildContext context, Team t) async {
    final ok = await showConfirm(
      context,
      title: L.teamDelete,
      body: L.teamDeleteConfirm(t.name, [
        for (final s in controller.teams.members(t.id))
          if (controller.teams.team(t.id)?.profiles[s.key]?.spawned ?? false) s.name,
      ]),
      confirmLabel: L.teamDelete,
      danger: true,
    );
    if (ok && context.mounted) await _teamCall(context, () => controller.deleteTeam(t.id));
  }

  /// 새 그룹 입력칸 줄을 연다. [move]가 있으면 만든 뒤 그 세션을 넣는다. 그룹이 보이게 프로젝트를 편다.
  void _startNewGroup(ProjectSummary pr, SidebarTree tree, {Session? move}) {
    tree.expand(pr.id);
    setState(() => _editing = (projectId: pr.id, groupId: null, move: move));
  }

  /// 사이드바 틀: 스크롤되는 목록(sliver들, [body]가 있으면 그것) + 아래쪽 연결 상태 줄.
  /// [top]: 스크롤 목록 위에 고정하는 줄 (사이드바 오류). 목록이 길거나 펫이 아래를 가려도 보인다.
  Widget _frame(BuildContext context, List<Widget> slivers, {Widget? body, Widget? top}) {
    final p = context.pal;
    final menu = SliverPadding(
      padding: const EdgeInsets.fromLTRB(S.s2, 10, S.s2, 10),
      sliver: SliverMainAxisGroup(slivers: slivers),
    );
    final frame = Container(
      width: Sidebar.width,
      decoration: BoxDecoration(
        color: p.petTheme ? null : p.sidebarFill,
        border: p.petTheme ? null : Border(right: BorderSide(color: p.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 상단 바가 없다: 로고는 사이드바 머리, 세션 수 줄은 맨 아래에 있다 (2026-12-05).
          ?widget.header,
          ?top,
          Expanded(
            child: body ?? CustomScrollView(
              key: _listKey,
              controller: _scroll,
              slivers: [
                menu,
                if (widget.showArt && p.look == Look.sketchbook)
                  SketchbookMargin(dark: p.brightness == Brightness.dark),
              ],
            ),
          ),
          // 아래쪽: 연결 상태 한 줄 + 오른쪽 끝 펫 버튼(빠른 패널, #30). 펫은 이 줄 위에 배경 없이 얹힌다(펫 오버레이).
          // 버튼(23px)이 들어와도 줄 높이가 예전과 같게 위아래 여백을 줄였다.
          Container(
            padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: p.line)),
            ),
            // 한 줄(23px): 연결돼 있으면 세션 수(대기·작업·준비·완료, 2026-12-05 머리에서 맨 아래로), 아니면 연결 상태.
            // hook 미연결은 같은 줄 끝 아이콘이라 높이가 늘지 않는다.
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 23),
              child: Row(
                children: [
                  Expanded(
                    child: ConnectionIndicator(
                      status: controller.status,
                      hooks: controller.hooks?.state,
                      onConnectHooks: () => showHooksConnectDialog(context, controller),
                      open: SidebarSessionCounts(controller: controller),
                    ),
                  ),
                  // 패널은 사이드바 오른쪽 바깥에 띄운다. 사이드바 아래의 펫을 가리지 않게.
                  const PetQuickButton(besideX: Sidebar.width),
                  if (widget.onOpenSettings case final open?) SettingsButton(update: widget.update, onPressed: open),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    return Stack(
      children: [
        if (p.petTheme) Positioned.fill(child: ColoredBox(color: p.panel)),
        if (p.petTheme && widget.showArt)
          const Positioned(
            right: 12,
            bottom: 50,
            child: IgnorePointer(child: ExcludeSemantics(child: _PawTrail(key: ValueKey('sidebar-paw-trail')))),
          ),
        frame,
      ],
    );
  }
}

/// 글자 뒤로 지나가는 발자국은 위로 갈수록 옅어진다. 스크롤과 무관하게 아래에 고정한다.
class _PawTrail extends StatelessWidget {
  const _PawTrail({super.key});

  @override
  Widget build(BuildContext context) {
    final ink = context.pal.brand;
    Widget paw(double x, double y, double turn, double size, double alpha) => Positioned(
      left: x,
      bottom: y,
      child: Transform.rotate(
        angle: turn,
        child: Icon(Icons.pets, size: size, color: ink.withValues(alpha: alpha)),
      ),
    );
    return SizedBox(
      width: 152,
      height: 196,
      child: Stack(
        children: [
          paw(4, 5, .57, 29, .18),
          paw(48, 19, .94, 27, .16),
          paw(62, 58, .41, 26, .14),
          paw(104, 78, .74, 24, .12),
          paw(97, 120, -.14, 22, .09),
          paw(120, 157, .14, 20, .06),
        ],
      ),
    );
  }
}

/// 사이드바 섹션 제목 (목업 `.sec`): 11px 흐린 글자, 오른쪽에 개수나 [+].
class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.trailing, this.first = false});
  final String title;
  final Widget? trailing;
  final bool first;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: EdgeInsets.fromLTRB(S.s2, first ? 4 : 14, 4, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: F.text(size: 11, weight: 590, color: p.muted).copyWith(letterSpacing: 0.44),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// 사이드바 맨 위 화면 메뉴 (spec 2026-12-02-jira-easy §2.6): [세션 · 대시보드 · Jira].
/// 지금 화면을 강조하고 누르면 `setView`. 연결된 동안만 보이고, Jira 줄은 Jira 계정이 있을 때만(안 읽은 알림 수 배지).
/// 아래에 구분선. 키는 `view-sessions`·`view-dashboard`·`view-jira`.
class _ViewMenu extends StatelessWidget {
  const _ViewMenu({required this.controller, this.onNavigate});
  final VoidCallback? onNavigate;
  final BoardController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final live = c.status == ConnectionStatus.open || c.status == ConnectionStatus.reconnecting;
    if (!live) return const SizedBox.shrink();
    final p = context.pal;
    Widget row(AppView v, String id, String label, Widget icon, {Widget? trailing}) => _ViewRow(
      id: id,
      label: label,
      icon: icon,
      selected: c.view == v,
      onTap: () {
        c.setView(v);
        onNavigate?.call();
      },
      trailing: trailing,
    );
    Widget glyph(IconData icon, AppView v) => Icon(icon, size: 15, color: c.view == v ? p.navigation : p.faint);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row(AppView.board, 'sessions', L.viewSessions, glyph(Icons.terminal_rounded, AppView.board)),
        row(AppView.dashboard, 'dashboard', L.viewDashboard, glyph(Icons.bar_chart_rounded, AppView.dashboard)),
        if (c.jira.hasJira)
          ListenableBuilder(
            listenable: c.jira,
            builder: (context, _) => row(
              AppView.jira,
              'jira',
              L.viewJira,
              const JiraMark(size: 15),
              trailing: UnreadBadge(count: c.jira.unread),
            ),
          ),
        Container(height: 1, margin: const EdgeInsets.fromLTRB(S.s2, 6, S.s2, 4), color: p.lineSoft),
      ],
    );
  }
}

/// 화면 메뉴 한 줄: 아이콘, 이름, (배지). 고른 줄은 프로젝트 줄과 같은 바탕·왼쪽 강조선.
class _ViewRow extends StatelessWidget {
  const _ViewRow({
    required this.id,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
    this.trailing,
  });
  final String id;
  final String label;
  final Widget icon;
  final bool selected;
  final VoidCallback onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Stack(
        children: [
          PwPressable(
            key: ValueKey('view-$id'),
            onPressed: onTap,
            selected: selected,
            semanticLabel: label,
            color: selected
                ? Color.alphaBlend(
                    p.petTheme
                        ? p.navigation.withValues(alpha: .11)
                        : p.racing
                        ? p.brand.withValues(alpha: .12)
                        : p.sidebarSelection,
                    p.panel,
                  )
                : const Color(0x00000000),
            padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: S.s1 + 3),
            child: Row(
              children: [
                icon,
                const SizedBox(width: S.s2),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: F.text(
                      size: 13,
                      weight: selected ? 590 : 400,
                      color: selected ? (p.petTheme ? p.navigation : p.fg) : p.fg2,
                    ),
                  ),
                ),
                if (trailing case final t?) ...[const SizedBox(width: 6), t],
                if (selected && p.petTheme) Icon(Icons.pets, size: 13, color: p.navigation),
              ],
            ),
          ),
          if (selected && !p.petTheme)
            Positioned(
              left: 0,
              top: 6,
              bottom: 6,
              child: Container(
                width: 2,
                decoration: BoxDecoration(color: p.navigation, borderRadius: BorderRadius.circular(1)),
              ),
            ),
        ],
      ),
    );
  }
}

/// 인박스 한 줄: 종류 아이콘(권한 = 방패, 입력 = 말풍선), 제목, "종류 · 프로젝트", 경과 시간.
/// 권한 요약·메시지는 넣지 않는다. 누르면 크게 보기(응답은 하지 않는다).
class InboxItem extends StatefulWidget {
  const InboxItem({
    super.key,
    required this.session,
    required this.projectName,
    required this.clock,
    required this.onTap,
  });
  final Session session;
  final String projectName;

  /// 경과 시간의 기준 시각. 테스트에서 바꿔 끼운다.
  final DateTime Function() clock;
  final VoidCallback onTap;

  @override
  State<InboxItem> createState() => _InboxItemState();
}

class _InboxItemState extends State<InboxItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = widget.session;
    final permission = s.status == Status.needsPermission;
    final at = s.updatedAt;
    final sub = '${L.status(s.status)} · ${widget.projectName}';
    return Semantics(
      button: true,
      label: '${s.name}, $sub',
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: PwFocusable(
          onActivate: widget.onTap,
          builder: (context, focused) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: Container(
              margin: const EdgeInsets.only(bottom: 1),
              padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: 7),
              decoration: BoxDecoration(
                color: _hover ? p.fillHover : const Color(0x00000000),
                borderRadius: BorderRadius.circular(7),
              ),
              foregroundDecoration: focused ? focusRing(context, 7) : null,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Icon(permission ? Icons.gpp_maybe_outlined : Icons.question_answer_outlined, size: 14, color: permission ? p.hot : p.question),
                  ),
                  const SizedBox(width: S.s2),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: F.text(size: 12.5, weight: 550, color: p.fg),
                        ),
                        Text(
                          sub,
                          key: ValueKey('inbox-sub-${s.key}'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: F.text(size: 11.5, color: p.muted),
                        ),
                      ],
                    ),
                  ),
                  if (at != null) ...[
                    const SizedBox(width: S.s2),
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: AgoText(
                        at: at,
                        clock: widget.clock,
                        style: F
                            .text(size: 11, color: p.faint)
                            .copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                      ),
                    ),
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
    this.tooltip,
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
  final String? tooltip;

  /// 있으면 호버/포커스 때 [⋯]를 보인다 (개별 프로젝트 줄만).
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
    final rowBg = Color.alphaBlend(
      widget.selected ? (p.petTheme ? p.navigation.withValues(alpha: .11) : p.sidebarSelection) : p.fillHover,
      p.panel,
    );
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
          widget.leading ??
              Icon(widget.icon ?? Icons.folder_outlined, size: 15, color: widget.selected ? p.navigation : p.faint),
          const SizedBox(width: S.s2),
          Expanded(
            child: Text(
              widget.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: F.text(
                size: widget.menu != null ? 13.5 : 13,
                weight: widget.selected || widget.emphasized ? 590 : 400,
                color: widget.selected || widget.emphasized ? p.fg : p.fg2,
              ),
            ),
          ),
          // 프로젝트 줄은 오른쪽에 아무것도 없다(개수는 툴팁과 접근성 라벨, 2026-12-07).
          // "전체 세션"·"미분류"는 살아 있는 수를 흐리게, 0이면 그리지 않는다.
          AnimatedOpacity(
            key: ValueKey('dots-${widget.id}'),
            opacity: active ? 0 : 1,
            duration: const Duration(milliseconds: 120),
            child: widget.menu == null && widget.live > 0
                ? Text(
                    '${widget.live}',
                    style: F
                        .text(size: 11.5, color: p.faint)
                        .copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                  )
                : const SizedBox.shrink(),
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
              decoration: BoxDecoration(color: p.navigation, borderRadius: BorderRadius.circular(1)),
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

    // 오른쪽 클릭 = [⋯]와 같은 메뉴를 누른 자리에.
    final menuItems = [
      for (final m in widget.menu!)
        MenuItemButton(
          style: pwMenuItemStyle(context, danger: m.danger),
          leadingIcon: Icon(m.icon, size: 15),
          onPressed: m.onSelected,
          child: Text(m.label),
        ),
    ];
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
                gradient: LinearGradient(colors: [rowBg.withValues(alpha: 0), rowBg, rowBg], stops: const [0, 0.25, 1]),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  MenuAnchor(
                    controller: _menu,
                    style: pwMenuStyle(context),
                    alignmentOffset: const Offset(-160, 4),
                    onOpen: () => setState(() => _menuOpen = true),
                    onClose: () => setState(() => _menuOpen = false),
                    menuChildren: menuItems,
                    builder: (context, menu, _) => _RowIconButton(
                      key: ValueKey('more-${widget.id}'),
                      icon: Icons.more_horiz,
                      tooltip: L.projectsMore(widget.name),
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
        // 마우스가 떠나면 포커스로 켜 둔 것도 끈다. 메뉴가 닫히며 [⋯]로 돌아온 포커스가
        // 줄을 계속 켜 두면 다른 줄에 올렸을 때 두 줄이 같이 켜져 보인다 (웹 :focus-visible과 같은 뜻).
        // 키보드로 옮긴 포커스는 다음 포커스 변화 때 다시 켜진다.
        onExit: (_) => setState(() {
          _hover = false;
          _focusWithin = false;
        }),
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onFocusChange: (f) => setState(() => _focusWithin = f),
          child: ContextMenuRegion(
            menuChildren: menuItems,
            onOpen: () => setState(() => _menuOpen = true),
            onClose: () => setState(() => _menuOpen = false),
            child: Stack(children: [main, actions]),
          ),
        ),
      ),
    );
  }
}

/// 사이드바에서 끄는 프로젝트. 놓일 자리는 사이드바가 포인터로 고른다.
class _ProjectDragData {
  const _ProjectDragData(this.id);
  final String id;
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
    this.size = 24,
  });
  final IconData icon;
  final String tooltip;
  final Color color;
  final VoidCallback? onPressed;
  final bool pressed;
  final double size;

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
          child: SizedBox(
            width: size,
            height: size,
            child: Icon(icon, size: size < 24 ? 14 : 16, color: color),
          ),
        ),
      ),
    );
  }
}


/// 사이드바 아래 한 줄. 연결돼 있으면 [open](없으면 빈 줄),
/// 연결 중·끊김·서버 없음이면 점 + 문구(색만으로 구분하지 않게).
/// 연결됐는데 hook이 없거나 낡았으면([hooks]) 같은 줄 오른쪽 끝에 작은 아이콘(누르면 [onConnectHooks],
/// 보드 연결 카드와 같은 미리 보기 흐름).
class ConnectionIndicator extends StatelessWidget {
  const ConnectionIndicator({super.key, required this.status, this.hooks, this.onConnectHooks, this.open});
  final ConnectionStatus status;

  /// 연결돼 있을 때 상태 글자 대신 보일 것(세션 수 줄). 없으면 빈칸.
  final Widget? open;

  final HookState? hooks;
  final VoidCallback? onConnectHooks;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final Widget main = switch (status) {
      ConnectionStatus.open => open ?? const SizedBox.shrink(),
      ConnectionStatus.connecting => _StatusLine(p.muted, L.connConnecting),
      ConnectionStatus.reconnecting => _StatusLine(p.hot, L.connReconnecting),
      ConnectionStatus.serverDown => _StatusLine(p.bad, L.connDown),
    };
    final h = hooks;
    final connect = onConnectHooks;
    final showHook = status == ConnectionStatus.open && h != null && h.needsConnect && connect != null;
    return Row(
      children: [
        Expanded(child: main),
        if (showHook) _HookIcon(text: h == HookState.outdated ? L.hooksSidebarOutdated : L.hooksSidebarMissing, onTap: connect),
      ],
    );
  }
}

class _StatusLine extends StatelessWidget {
  const _StatusLine(this.color, this.label);
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      children: [
        Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 7),
        Expanded(
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 11.5, color: p.muted)),
        ),
      ],
    );
  }
}

/// hook 미연결·낡음: 아래 줄 끝의 작은 아이콘. 툴팁에 이유, 누르면 연결 미리 보기.
class _HookIcon extends StatelessWidget {
  const _HookIcon({required this.text, required this.onTap});
  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final label = '$text · ${L.hooksConnect}';
    return Tooltip(
      message: label,
      waitDuration: const Duration(milliseconds: 300),
      child: Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: PwFocusable(
            onActivate: onTap,
            builder: (context, focused) => GestureDetector(
              key: const ValueKey('sidebar-hooks-connect'),
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: Container(
                width: 22,
                height: 22,
                margin: const EdgeInsets.only(left: 4),
                alignment: Alignment.center,
                foregroundDecoration: focused ? focusRing(context, R.xs) : null,
                decoration: BoxDecoration(color: p.hotBg, borderRadius: BorderRadius.circular(6)),
                child: Icon(Icons.power_off_outlined, size: 13, color: p.hot),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 트리 세션 줄에 세션 그룹 동작을 붙인: 오른쪽 클릭 → "그룹으로 옮기기",
/// 그룹이 있는 프로젝트면 끌어서 그룹 줄에 놓기. 왼쪽 클릭은 그대로 그 세션 열기.
class _GroupableSessionRow extends StatelessWidget {
  const _GroupableSessionRow({
    super.key,
    required this.project,
    required this.session,
    required this.onMove,
    required this.onNewGroup,
    required this.onRename,
    required this.child,
    this.onStop,
    this.draggable = false,
    this.onLeaveTeam,
  });
  final ProjectSummary project;
  final Session session;

  /// 끌어서 그룹·팀에 놓을 수 있다.
  final bool draggable;

  /// 팀원 줄: 그룹으로 옮기기 대신 "팀에서 빼기".
  final VoidCallback? onLeaveTeam;
  final void Function(String? group) onMove;
  final VoidCallback onNewGroup;
  final VoidCallback onRename;

  /// 살아 있는 owned 세션에만 (확인창을 거친다).
  final VoidCallback? onStop;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final s = session;
    final groups = project.groups;
    final known = {for (final g in groups) g.id};
    final current = known.contains(s.group) ? s.group : null;
    Widget item(String label, String? group, {IconData? icon}) => MenuItemButton(
      style: pwMenuItemStyle(context),
      leadingIcon: Icon(current == group ? Icons.check : icon, size: 15),
      onPressed: current == group ? null : () => onMove(group),
      child: Text(label),
    );
    Widget row = child;
    if (draggable) {
      row = SlopDraggable<SidebarSessionDrag>(
        data: SidebarSessionDrag(s),
        dragAnchorStrategy: pointerDragAnchorStrategy,
        feedback: dragChip(context, s.name),
        childWhenDragging: Opacity(opacity: 0.4, child: row),
        child: row,
      );
    }
    return ContextMenuRegion(
      menuChildren: [
        if (onLeaveTeam case final leave?)
          MenuItemButton(
            style: pwMenuItemStyle(context),
            leadingIcon: const Icon(Icons.logout, size: 15),
            onPressed: leave,
            child: Text(L.teamLeave),
          )
        else
          SubmenuButton(
            style: pwMenuItemStyle(context),
            menuStyle: pwMenuStyle(context, minWidth: 160),
            leadingIcon: const Icon(Icons.folder_outlined, size: 15),
            menuChildren: [
              for (final g in groups) item(g.name, g.id),
              if (current != null) item(L.groupOut, null, icon: Icons.folder_off_outlined),
              if (groups.isNotEmpty) const Divider(height: 9),
              MenuItemButton(
                style: pwMenuItemStyle(context),
                leadingIcon: const Icon(Icons.create_new_folder_outlined, size: 15),
                onPressed: onNewGroup,
                child: Text(L.groupNewEllipsis),
              ),
            ],
            child: Text(L.groupMoveTo),
          ),
        // 2026-12-04 사용자 요청: 탭 메뉴와 같은 이름 바꾸기 · 경로 복사 · 중지.
        MenuItemButton(
          style: pwMenuItemStyle(context),
          leadingIcon: const Icon(Icons.edit_outlined, size: 15),
          onPressed: onRename,
          child: Text(L.tabRename),
        ),
        MenuItemButton(
          style: pwMenuItemStyle(context),
          leadingIcon: const Icon(Icons.copy_outlined, size: 15),
          onPressed: () => Clipboard.setData(ClipboardData(text: s.workspace)),
          child: Text(L.tabCopyPath),
        ),
        if (onStop case final stop?) ...[
          const Divider(height: 9),
          MenuItemButton(
            style: pwMenuItemStyle(context, danger: true),
            leadingIcon: const Icon(Icons.stop_circle_outlined, size: 15),
            onPressed: stop,
            child: Text(L.sessionStop),
          ),
        ],
      ],
      child: row,
    );
  }
}

/// 사이드바 오류 한 줄(바로 시작·이어서 하기·등록 해제 실패). 스크롤 목록 위에 고정, [×]로 닫는다.
class _SidebarError extends StatelessWidget {
  const _SidebarError({required this.error, required this.onClose});
  final String error;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('sidebar-error'),
    padding: const EdgeInsets.fromLTRB(S.s2, S.s2, 0, S.s2),
    decoration: BoxDecoration(border: Border(bottom: BorderSide(color: context.pal.line))),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: InlineError(error)),
        PwIconButton(icon: Icons.close, tooltip: L.errorClose, onPressed: onClose),
      ],
    ),
  );
}

/// [path]가 [folder]이거나 그 안인가 (대소문자·구분자 무시). 메인 폴더 안 하위 폴더 세션은 worktree가 아니다.
bool _inFolder(String path, String folder) {
  final k = pathKey(path);
  final f = pathKey(folder);
  return k == f || k.startsWith('$f/');
}
