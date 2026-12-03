// 왼쪽 사이드바 (DESIGN.md 8장, 8.1 M5.3): 맨 위 화면 메뉴 [세션 · 대시보드 · Jira](M6.5-J3), [프로젝트 추가],
// 전체 세션·프로젝트·미분류 줄, 연결 상태. Jira 화면에서는 화면 메뉴 아래가 Jira 메뉴다(사이드바 하나).
// 프로젝트 줄: 꺾쇠 + 이름 + 상태 점(종류별 하나) + 살아 있는 수·대기 배지. 호버/포커스 때 [▶] 바로 시작과 [⋯] 메뉴.
// 트리 (8.1 "사이드바 트리와 프로젝트 = 터미널"): 프로젝트 줄을 누르면 펼쳐지고 그 프로젝트 터미널이 열린다
// (`openProject`). 펼친 프로젝트 아래 세션 줄을 누르면 그 세션 터미널. "전체 세션"·"미분류"는 보드 거르기.
// 쓰기 동작은 모두 사용자가 누른 버튼에서만 부른다.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api/hooks_types.dart';
import '../api/types.dart';
import '../i18n/strings.dart';
import '../pet/pet_quick.dart';
import '../settings/app_settings.dart';
import '../state/board_controller.dart';
import '../state/board_state.dart';
import '../state/inbox.dart';
import '../state/jira_screen.dart';
import '../state/project_dots.dart';
import '../state/project_nav.dart';
import '../state/session_groups.dart';
import '../state/sidebar_tree.dart';
import '../theme/project_color.dart';
import '../theme/tokens.dart';
import 'add_project_dialog.dart';
import 'common.dart';
import 'dialog_kit.dart';
import 'context_menu.dart';
import 'hooks_connect.dart' show showHooksConnectDialog;
import 'jira/jira_common.dart' show JiraMark;
import 'jira_view.dart' show JiraScreenNav, UnreadBadge;
import 'new_session_dialog.dart';
import 'sidebar_resume.dart';
import 'sidebar_tree.dart';
import 'slop_draggable.dart';

class Sidebar extends StatefulWidget {
  const Sidebar({super.key, required this.controller, this.onOpenPanels, this.now, this.tree, this.jira});
  final BoardController controller;

  /// Jira 화면 상태. 있으면(Jira 화면) 프로젝트 목록 대신 화면 메뉴 아래 Jira 메뉴를 그린다
  /// (DESIGN.md 8.1 "사이드바" 화면 메뉴, M6.5-J3 사이드바 하나).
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
  // 프로젝트 끌기 (DESIGN.md 8.1 "사이드바 개편" 순서 바꾸기). 끄는 동안 모든 프로젝트를 접어 줄만 보이게 해서
  // 세션이 많은 프로젝트도 한 줄 높이만큼만 움직이면 자리가 바뀐다. 놓으면 펼침은 그대로 돌아온다.
  final _scroll = ScrollController();
  final _listKey = GlobalKey();
  _ProjectDrag? _drag;
  Timer? _edgeTimer;

  /// 가장자리 자동 스크롤: 목록 위·아래 이 거리 안이면 프레임마다 [_edgeStep]px씩 굴린다.
  static const _edgeZone = 32.0;
  static const _edgeStep = 8.0;

  void _dragStart(List<String> ids, String id, double rowHeight) {
    final from = ids.indexOf(id);
    if (from < 0) return;
    // 줄 사이 간격 = 줄 높이 + 구분선(1px + 위아래 4px).
    setState(() => _drag = _ProjectDrag(ids: ids, id: id, from: from, extent: rowHeight + 9));
  }

  void _dragUpdate(DragUpdateDetails d) {
    final drag = _drag;
    if (drag == null) return;
    drag.pointerY = d.globalPosition.dy;
    setState(() => drag.moveBy(d.delta.dy));
    _edgeTimer ??= Timer.periodic(const Duration(milliseconds: 16), (_) => _edgeScroll());
  }

  /// 포인터가 목록 위·아래 가장자리에 있으면 사이드바를 굴리고, 굴린 만큼 끄는 줄도 같이 옮긴다.
  void _edgeScroll() {
    final drag = _drag;
    final box = _listKey.currentContext?.findRenderObject() as RenderBox?;
    final y = drag?.pointerY;
    if (drag == null || box == null || y == null || !_scroll.hasClients) return;
    final top = box.localToGlobal(Offset.zero).dy;
    final bottom = top + box.size.height;
    final dir = y < top + _edgeZone ? -1.0 : (y > bottom - _edgeZone ? 1.0 : 0.0);
    if (dir == 0) return;
    final pos = _scroll.position;
    final next = (pos.pixels + dir * _edgeStep).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    final moved = next - pos.pixels;
    if (moved == 0) return;
    _scroll.jumpTo(next);
    setState(() => drag.moveBy(moved));
  }

  void _dragEnd(SidebarTree tree) {
    final drag = _drag;
    _edgeTimer?.cancel();
    _edgeTimer = null;
    if (drag == null) return;
    setState(() => _drag = null);
    if (drag.to != drag.from) tree.moveProject(drag.ids, drag.id, drag.to);
  }

  SidebarTree? _own;

  /// "끝난 N개"를 펼친 프로젝트 id. 저장하지 않는다(기본은 접힘).
  final _endedOpen = <String>{};
  SidebarTree get _tree => widget.tree ?? (_own ??= SidebarTree(SettingsStore(null)));

  // 인박스 경과 시간은 줄마다 `AgoText`가 자기 경계에 맞춰 스스로 다시 그린다.
  // 사이드바 전체를 1초마다 다시 빌드하지 않는다 (DESIGN.md M6.7).

  /// "이어서 하기"를 편 프로젝트 (M6.3). 저장하지 않는다.
  final _resumeOpen = <String>{};

  /// 접은 세션 그룹 `프로젝트 id/그룹 id` (DESIGN.md 8.1 "세션 그룹"). 저장하지 않는다(기본 펼침).
  final _groupClosed = <String>{};

  /// 줄 안 입력칸으로 이름을 받는 중인 그룹 (DESIGN.md 8.1 "세션 그룹" 만들기·이름 바꾸기). [groupId]가 null이면
  /// 새 그룹(그룹들 맨 아래 입력칸 줄), [move]는 만든 뒤 넣을 세션. 저장하지 않는다.
  ({String projectId, String? groupId, Session? move})? _editing;

  /// 처음 받은 이어서 할 세션 목록이면 그 프로젝트와 "이어서 하기"를 한 번 펼친다. 빌드 뒤에 바꾼다.
  void _consumeResumeAutoExpand(SidebarTree tree) {
    final ids = controller.takeResumeAutoExpand();
    if (ids.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _resumeOpen.addAll(ids));
      for (final id in ids) {
        tree.expand(id);
      }
    });
  }

  DateTime _now() => (widget.now ?? DateTime.now)();

  @override
  void dispose() {
    _edgeTimer?.cancel();
    _scroll.dispose();
    _own?.dispose();
    super.dispose();
  }

  // Tab 순서는 위젯 순서(위에서 아래)로 한다. 읽기 순서 정책은 줄 안에 꺾쇠·[▶]·[⋯]가 겹친 프로젝트 줄에서
  // 같은 줄을 오가며 빠져나오지 못했다 (DESIGN.md 8.1 "키보드 접근성").
  @override
  Widget build(BuildContext context) => FocusTraversalGroup(
    policy: WidgetOrderTraversalPolicy(),
    child: ListenableBuilder(listenable: _tree, builder: (context, _) => _build(context)),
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
      return _frame(context, const [], body: JiraScreenNav(screen: jira, header: [_ViewMenu(controller: controller)]));
    }
    final board = controller.board;
    final filter = controller.filter;
    final error = controller.sidebarError;
    final tree = _tree;
    // 크게 보기·빈 화면이 아닐 때만 범위 줄(전체·미분류·거른 프로젝트)을 강조한다.
    final focusKey = controller.focusKey;
    final scoped = focusKey == null;
    final layout = controller.split;
    final openKeys = layout == null ? const <String>{} : {...layout.visibleKeys};
    final inbox = inboxSessions(board.sessions);
    final now = _now();
    _consumeResumeAutoExpand(tree);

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

    final saved = tree.ordered(board.projects, (pr) => pr.id);
    final ids = [for (final pr in saved) pr.id];
    // 끄는 중이면 끄는 프로젝트를 지금 자리(to)에 둔 순서로 그린다.
    final drag = _drag;
    final ordered = drag == null || !ids.contains(drag.id)
        ? saved
        : ([...saved]
            ..remove(saved[ids.indexOf(drag.id)])
            ..insert(drag.to, saved[ids.indexOf(drag.id)]));

    // 프로젝트 묶음 (DESIGN.md 8.1 "사이드바 개편"): 첫 묶음이 아니면 위에 구분선, 세션 안내선은 프로젝트 색.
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
      // 끄는 줄은 놓일 자리(to)에서 포인터를 따라 남은 만큼 옮겨 그린다. 구분선은 자리(slot)에 붙어 제자리에 있고,
      // 바탕색도 바꾸지 않는다 (2026-12-02 사용자 피드백). 위젯 구조는 끌기 전후로 같게 둔다(바뀌면 끌기 제스처가 끊긴다).
      final dragging = drag != null && drag.id == pr.id;
      return KeyedSubtree(
        key: ValueKey('tree-${pr.id}'),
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
            Transform.translate(offset: Offset(0, dragging ? drag.residual : 0), child: body),
          ],
        ),
      );
    }

    return _frame(context, [
      SliverList.list(
        children: [
          _ViewMenu(controller: controller),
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
      // 프로젝트들. 끌어서 순서 바꾸기는 각 줄의 세로 끌기(_dragStart/_dragUpdate/_dragEnd).
      SliverList.list(children: [for (var i = 0; i < ordered.length; i++) project(ordered[i], index: i)]),
      SliverList.list(
        children: [
          if (board.hasUnclassified)
            item('unclassified', L.projectsUnclassified, const UnclassifiedFilter(), icon: Icons.inbox_outlined),
          if (error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(S.s2, S.s2, 0, 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: InlineError(error)),
                  PwIconButton(icon: Icons.close, tooltip: L.errorClose, onPressed: controller.clearSidebarError),
                ],
              ),
            ),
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
                onTap: () => controller.openSession(s),
              ),
          ],
        ],
      ),
    ]);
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
    final focusedProject = scoped ? null : controller.focused?.projectId;
    final tint = projectColor(p, pr.id);
    final guide = tint.withValues(alpha: 0.45);
    final f = ProjectFilter(pr.id);
    final counts = board.counts(f);
    final dots = projectDots(board.sessions.where(f.matches));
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
      dots: [
        for (final d in dots)
          if (!(d.kind.status?.isWaiting ?? false)) d,
      ],
      waitingBadge: true,
      waitingLabel: [
        for (final d in dots)
          if (d.kind.status?.isWaiting ?? false) '${d.kind.label}: ${d.count}',
      ].join(', '),
      onDragStart: (h) => _dragStart(ids, pr.id, h),
      onDragUpdate: _dragUpdate,
      onDragEnd: () => _dragEnd(tree),
      tooltip: dotsTitle(dots),
      onTap: () {
        tree.expand(pr.id);
        controller.openProject(pr.id);
      },
      quickStarting: controller.isQuickStarting(pr.id),
      onQuickStart: () => controller.quickStart(pr),
      menu: [
        if (open != null) _MenuEntry(L.projectsOpenPanelMenu, Icons.article_outlined, () => open(pr.id)),
        _MenuEntry(
          L.projectsNewSessionMenu,
          Icons.call_split,
          () => showNewSessionDialog(context, controller, projectId: pr.id),
        ),
        // 한 번 누르기 시작은 새 worktree다. 메인 폴더에서 바로 시작은 여기로 옮겼다 (2026-12-01).
        _MenuEntry(L.projectsMainFolderMenu, Icons.folder_outlined, () => controller.quickStartMain(pr)),
        _MenuEntry(L.projectsPastConversationMenu, Icons.history, () => controller.openPastConversation(pr)),
        _MenuEntry(L.groupNew, Icons.create_new_folder_outlined, () => _startNewGroup(pr, tree)),
        _MenuEntry(L.projectsRemove, Icons.link_off, () => _confirmRemove(context, pr), danger: true),
      ],
    );
    // 그룹에 든 세션을 프로젝트 줄에 놓으면 그룹에서 뺀다 (DESIGN.md 8.1 "세션 그룹" 옮기기). 끌기 제스처가 끊기지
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
        child: projectRow,
      ),
    );
    // 끄는 동안은 모든 프로젝트를 줄만 (세션 줄은 놓으면 그대로 돌아온다).
    if (!expanded || _drag != null) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [row]);
    final list = projectSessions(board.sessions, pr.id);
    // 이어서 할 세션 (M6.3): 세션 줄들 아래 "이어서 하기 N", 펴면 그 줄들.
    final resumable = controller.resumableFor(pr.id);
    final resumeOpen = _resumeOpen.contains(pr.id);
    final resume = [
      if (resumable.isNotEmpty)
        ResumeGroupHeader(
          key: ValueKey('resume-head-${pr.id}'),
          count: resumable.length,
          open: resumeOpen,
          guideColor: guide,
          onToggle: () => setState(() => resumeOpen ? _resumeOpen.remove(pr.id) : _resumeOpen.add(pr.id)),
        ),
      if (resumeOpen)
        for (final r in resumable)
          ResumeRow(
            key: ValueKey('resume-${r.sessionId}'),
            item: r,
            now: now,
            busy: controller.isResuming(r.sessionId),
            onResume: () => controller.resumeSession(r),
            onForget: () => controller.forgetResumable(r),
            guideColor: guide,
          ),
    ];
    final editing = _editing?.projectId == pr.id ? _editing : null;
    // 세션이 없으면 줄만 (M6.0: "세션 없음 · ▶ 시작" 줄은 없앴다. 줄의 [▶]로 시작한다).
    if (list.isEmpty && resume.isEmpty && pr.groups.isEmpty && editing == null) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [row]);
    }
    // 끝난 세션은 "끝난 N개" 줄 하나로 접는다(펼치면 보인다). 지금 보거나 칸에 열린 끝난 세션은 접혀도 보인다.
    final finished = [
      for (final s in list)
        if (s.status.isFinished) s,
    ];
    final showFinished = _endedOpen.contains(pr.id);
    Widget sessionRow(Session s, {double inset = 0}) => _GroupableSessionRow(
      key: ValueKey('tree-session-${s.key}'),
      project: pr,
      session: s,
      onMove: (g) => controller.moveToGroup(s, g),
      onNewGroup: () => _startNewGroup(pr, tree, move: s),
      child: SidebarSessionRow(
        session: s,
        selected: s.key == focusKey,
        open: openKeys.contains(s.key),
        unseen: controller.isUnseenDone(s),
        tint: tint,
        inset: inset,
        onTap: () => controller.openSession(s),
      ),
    );
    bool visible(Session s) =>
        !s.status.isFinished || showFinished || s.key == focusKey || openKeys.contains(s.key);
    // 세션 그룹 (DESIGN.md 8.1 "세션 그룹" 모양 v2): 그룹 없는 세션이 맨 위(제목 줄 없이), 그다음 그룹 폴더들.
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row,
        ...rows,
        ?newGroup,
        if (finished.isNotEmpty)
          SidebarEndedToggle(
            key: ValueKey('tree-ended-${pr.id}'),
            count: finished.length,
            expanded: showFinished,
            guideColor: guide,
            onPressed: () => setState(() => showFinished ? _endedOpen.remove(pr.id) : _endedOpen.add(pr.id)),
          ),
        ...resume,
        const SizedBox(height: S.s1),
      ],
    );
  }

  /// 새 그룹 입력칸 줄을 연다. [move]가 있으면 만든 뒤 그 세션을 넣는다. 그룹이 보이게 프로젝트를 편다.
  void _startNewGroup(ProjectSummary pr, SidebarTree tree, {Session? move}) {
    tree.expand(pr.id);
    setState(() => _editing = (projectId: pr.id, groupId: null, move: move));
  }

  /// 사이드바 틀: 스크롤되는 목록(sliver들, [body]가 있으면 그것) + 아래쪽 연결 상태 줄.
  Widget _frame(BuildContext context, List<Widget> slivers, {Widget? body}) {
    final p = context.pal;
    return Container(
      width: Sidebar.width,
      decoration: BoxDecoration(
        color: p.panel,
        border: Border(right: BorderSide(color: p.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 로고는 상단 바(제목 표시줄)로 옮겼다 (DESIGN.md 8.1 "M6.0 UI 개편").
          Expanded(
            child: body ?? CustomScrollView(
              key: _listKey,
              controller: _scroll,
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(S.s2, 10, S.s2, 10),
                  sliver: SliverMainAxisGroup(slivers: slivers),
                ),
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
            // hook 미연결 줄(2026-12-01)이 붙으면 그만큼만 높아진다. 평소에는 예전과 같은 23px.
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 23),
              child: Row(
                children: [
                  Expanded(
                    child: ConnectionIndicator(
                      status: controller.status,
                      port: controller.api?.port,
                      hooks: controller.hooks?.state,
                      onConnectHooks: () => showHooksConnectDialog(context, controller),
                    ),
                  ),
                  // 패널은 사이드바 오른쪽 바깥에 띄운다. 사이드바 아래의 펫을 가리지 않게.
                  const PetQuickButton(besideX: Sidebar.width),
                ],
              ),
            ),
          ),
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

/// 사이드바 맨 위 화면 메뉴 (DESIGN.md 8.1 "사이드바" 화면 메뉴, spec 2026-12-02-jira-easy §2.6): [세션 · 대시보드 · Jira].
/// 지금 화면을 강조하고 누르면 `setView`. 연결된 동안만 보이고, Jira 줄은 Jira 계정이 있을 때만(안 읽은 알림 수 배지).
/// 아래에 구분선. 키는 `view-sessions`·`view-dashboard`·`view-jira`.
class _ViewMenu extends StatelessWidget {
  const _ViewMenu({required this.controller});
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
      onTap: () => c.setView(v),
      trailing: trailing,
    );
    Widget glyph(IconData icon, AppView v) => Icon(icon, size: 15, color: c.view == v ? p.accent : p.faint);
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
            color: selected ? Color.alphaBlend(p.fillHover, p.panel) : const Color(0x00000000),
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
                    style: F.text(size: 13, weight: selected ? 590 : 400, color: selected ? p.fg : p.fg2),
                  ),
                ),
                if (trailing case final t?) ...[const SizedBox(width: 6), t],
              ],
            ),
          ),
          if (selected)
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
                    child: Icon(permission ? Icons.shield_outlined : Icons.chat_bubble_outline, size: 14, color: p.hot),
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
    this.dots = const [],
    this.tooltip,
    this.onQuickStart,
    this.quickStarting = false,
    this.menu,
    this.waitingBadge = false,
    this.waitingLabel = '',
    this.onDragStart,
    this.onDragUpdate,
    this.onDragEnd,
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

  /// 대기 세션이 있으면 줄 오른쪽에 대기 수 배지 (개별 프로젝트 줄, DESIGN.md 8.1 "사이드바 개편").
  final bool waitingBadge;

  /// 대기 배지의 접근성 라벨 (종류별 "승인 대기: N, 입력 대기: N"). 숫자만 읽히지 않게.
  final String waitingLabel;

  /// 있으면 줄 아무 데나 잡고 세로로 끌어 순서를 바꾼다. 인자는 이 줄의 높이.
  final ValueChanged<double>? onDragStart;
  final GestureDragUpdateCallback? onDragUpdate;
  final VoidCallback? onDragEnd;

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
          widget.leading ??
              Icon(widget.icon ?? Icons.folder_outlined, size: 15, color: widget.selected ? p.accent : p.faint),
          const SizedBox(width: S.s2),
          Expanded(
            child: Text(
              widget.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: F.text(
                size: widget.waitingBadge ? 13.5 : 13,
                weight: widget.selected || widget.emphasized ? 590 : 400,
                color: widget.selected || widget.emphasized ? p.fg : p.fg2,
              ),
            ),
          ),
          // M6.0: 상태 점만 (개수 숫자·살아 있는 수 배지·대기 배지 없음, 개수는 툴팁과 접근성 라벨).
          // "전체 세션"·"미분류"는 점 대신 살아 있는 수를 흐리게, 0이면 그리지 않는다.
          AnimatedOpacity(
            key: ValueKey('dots-${widget.id}'),
            opacity: active ? 0 : 1,
            duration: const Duration(milliseconds: 120),
            child: widget.dots.isNotEmpty || (widget.waitingBadge && widget.waiting > 0)
                ? Padding(
                    padding: const EdgeInsets.only(right: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.dots.isNotEmpty) _Dots(projectId: widget.id, dots: widget.dots),
                        if (widget.waitingBadge && widget.waiting > 0) ...[
                          if (widget.dots.isNotEmpty) const SizedBox(width: 6),
                          Semantics(
                            key: ValueKey('waiting-${widget.id}'),
                            label: widget.waitingLabel,
                            excludeSemantics: true,
                            child: _WaitingBadge(count: widget.waiting),
                          ),
                        ],
                      ],
                    ),
                  )
                : widget.menu == null && widget.live > 0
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

    // 오른쪽 클릭 = [⋯]와 같은 메뉴를 누른 자리에 (DESIGN.md 8.1 "세션 그룹" 오른쪽 클릭 메뉴).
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
                  _RowIconButton(
                    key: ValueKey('quick-${widget.id}'),
                    icon: Icons.play_arrow_rounded,
                    tooltip: L.projectsQuickStart(widget.name),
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

    final row = Padding(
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
    // 줄 아무 데나 잡고 위아래로 움직이면 끌기 (2026-12-02 "줄 전체는 안돼?"). 그냥 클릭은 지금처럼 연다:
    // 세로로 일정 거리(slop)를 움직여야 끌기가 이기고, 그 전에 떼면 클릭이 이긴다.
    final start = widget.onDragStart;
    if (start == null) return row;
    return GestureDetector(
      onVerticalDragStart: (_) => start(context.size?.height ?? 36),
      onVerticalDragUpdate: widget.onDragUpdate,
      onVerticalDragEnd: (_) => widget.onDragEnd?.call(),
      onVerticalDragCancel: widget.onDragEnd,
      child: row,
    );
  }
}

/// 끄는 중인 프로젝트 하나. [dy]는 끌기 시작부터 움직인 거리(자동 스크롤 포함), [to]는 지금 놓일 자리.
class _ProjectDrag {
  _ProjectDrag({required this.ids, required this.id, required this.from, required this.extent}) : to = from;
  final List<String> ids;
  final String id;
  final int from;

  /// 줄 하나가 차지하는 세로 간격 (접힌 상태).
  final double extent;
  int to;
  double dy = 0;
  double? pointerY;

  void moveBy(double delta) {
    dy += delta;
    to = (from + (dy / extent).round()).clamp(0, ids.length - 1);
  }

  /// 놓일 자리에서 포인터까지 남은 거리. 끄는 줄을 이만큼 옮겨 그려 포인터를 따라오게 한다.
  double get residual => dy - (to - from) * extent;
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

/// 대기 수 배지: 옅은 `hotBg` 바탕에 `hot` 글자 (목업 A의 옅은 색).
class _WaitingBadge extends StatelessWidget {
  const _WaitingBadge({required this.count});
  final int count;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      constraints: const BoxConstraints(minWidth: 18),
      height: 18,
      padding: const EdgeInsets.symmetric(horizontal: 5),
      alignment: Alignment.center,
      decoration: BoxDecoration(color: p.hotBg, borderRadius: BorderRadius.circular(R.pill)),
      child: Text(
        '$count',
        style: F
            .text(size: 10.5, weight: 590, color: p.hot)
            .copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
      ),
    );
  }
}

/// 상태 종류별 점 하나씩 (M6.0: 숫자 없음). 대기 점은 옅은 hot 고리. 개수는 접근성 라벨(과 줄 툴팁)에 남는다.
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
          if (i > 0) const SizedBox(width: 4),
          Semantics(
            key: ValueKey('dot-$projectId-${dots[i].kind.name}'),
            label: '${dots[i].kind.label}: ${dots[i].count}',
            excludeSemantics: true,
            child: Container(
              width: 6,
              height: 6,
              margin: const EdgeInsets.symmetric(horizontal: 1),
              decoration: BoxDecoration(
                color: dots[i].kind == DotKind.done ? p.ok : p.status(dots[i].kind.status!),
                shape: BoxShape.circle,
                boxShadow: dots[i].kind.status?.isWaiting ?? false
                    ? [BoxShadow(color: p.hotBg, spreadRadius: 3)]
                    : null,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// 연결 상태 점 + 라벨 한 줄. 실시간이고 포트를 알면 "실시간 · `127.0.0.1:포트`".
/// 색만으로 구분하지 않도록 라벨을 같이 쓴다. 연결됐는데 hook이 없거나 낡았으면([hooks]) 아래에
/// "hook 미연결 · 연결하기" 한 줄(누르면 [onConnectHooks], 보드 연결 카드와 같은 미리 보기 흐름).
class ConnectionIndicator extends StatelessWidget {
  const ConnectionIndicator({super.key, required this.status, this.port, this.hooks, this.onConnectHooks});
  final ConnectionStatus status;
  final int? port;
  final HookState? hooks;
  final VoidCallback? onConnectHooks;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final (color, label) = switch (status) {
      ConnectionStatus.connecting => (p.muted, L.connConnecting),
      ConnectionStatus.open => (p.ok, port == null ? L.connOpen : L.connLive('127.0.0.1:$port')),
      ConnectionStatus.reconnecting => (p.hot, L.connReconnecting),
      ConnectionStatus.serverDown => (p.bad, L.connDown),
    };
    final line = Row(
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            boxShadow: status == ConnectionStatus.open ? [BoxShadow(color: p.okBg, spreadRadius: 3)] : null,
          ),
        ),
        const SizedBox(width: 7),
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: F.text(size: 11.5, color: p.muted),
          ),
        ),
      ],
    );
    final h = hooks;
    final connect = onConnectHooks;
    if (status != ConnectionStatus.open || h == null || !h.needsConnect || connect == null) return line;
    final text = h == HookState.outdated ? L.hooksSidebarOutdated : L.hooksSidebarMissing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        line,
        const SizedBox(height: 4),
        Tooltip(
          message: L.hooksCardBody,
          waitDuration: const Duration(milliseconds: 600),
          child: Semantics(
            button: true,
            label: '$text · ${L.hooksConnect}',
            excludeSemantics: true,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: PwFocusable(
                onActivate: connect,
                builder: (context, focused) => GestureDetector(
                  key: const ValueKey('sidebar-hooks-connect'),
                  behavior: HitTestBehavior.opaque,
                  onTap: connect,
                  child: Container(
                    foregroundDecoration: focused ? focusRing(context, R.xs) : null,
                    child: Row(
                      children: [
                        Icon(Icons.power_off_outlined, size: 12, color: p.hot),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: '$text · ',
                                  style: F.text(size: 11.5, color: p.hot),
                                ),
                                TextSpan(
                                  text: L.hooksConnect,
                                  style: F.text(size: 11.5, weight: 590, color: p.accent),
                                ),
                              ],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 트리 세션 줄에 세션 그룹 동작을 붙인다 (DESIGN.md 8.1 "세션 그룹"): 오른쪽 클릭 → "그룹으로 옮기기",
/// 그룹이 있는 프로젝트면 끌어서 그룹 줄에 놓기. 왼쪽 클릭은 그대로 그 세션 열기.
class _GroupableSessionRow extends StatelessWidget {
  const _GroupableSessionRow({
    super.key,
    required this.project,
    required this.session,
    required this.onMove,
    required this.onNewGroup,
    required this.child,
  });
  final ProjectSummary project;
  final Session session;
  final void Function(String? group) onMove;
  final VoidCallback onNewGroup;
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
    if (groups.isNotEmpty) {
      row = SlopDraggable<SidebarSessionDrag>(
        data: SidebarSessionDrag(s),
        dragAnchorStrategy: pointerDragAnchorStrategy,
        feedback: dragChip(context, s.branch ?? s.name),
        childWhenDragging: Opacity(opacity: 0.4, child: row),
        child: row,
      );
    }
    return ContextMenuRegion(
      menuChildren: [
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
      ],
      child: row,
    );
  }
}
