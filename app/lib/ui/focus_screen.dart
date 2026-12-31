// 크게 보기 본문: 칸마다 탭 줄이 있는 제자리 분할 (orca 방식).
//
// 화면 전체 탭 줄은 없다. 칸마다 탭 줄(그 칸 세션들 + [+])이 있고 본문은 그 칸 활성 탭의 터미널이다.
// 탭을 칸 가장자리로 끌거나 탭 메뉴 "분할로 옮기기"로 나누고, 다른 칸 탭 줄·가운데로 끌면 옮긴다. 빈 칸은 닫힌다.
// 칸 위젯은 GlobalKey로 옮겨 붙여 터미널이 끊기지 않는다. 활성 칸의 활성 탭이 컨트롤러의 "지금 세션"이다.
// 칸 배치(SplitLayout)는 BoardController가 프로젝트마다 갖고 저장한다. 이 화면은 그리기만 한다.
// 권한 응답은 칸 안 버튼을 눌렀을 때만 보낸다.
// 앱 자체 단축키는 두지 않는다. 키는 모두 Claude Code(터미널)로 간다 (13장 2026-12-01).

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show GestureBinding, PointerScrollEvent, PointerSignalEvent;
import 'package:flutter/rendering.dart' show RenderAbstractViewport;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api/launch_types.dart';
import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/split_layout.dart';
import '../theme/tokens.dart';
import 'board_view.dart' show FocusView;
import 'common.dart';
import 'context_menu.dart';
import 'dashboard.dart' show ResumeChip;
import 'focus_footer.dart';
import 'new_session_dialog.dart' show pwMenuItemStyle, pwMenuStyle, showNewSessionDialog;
import 'right_panel.dart';
import 'agent_logo.dart';
import 'session_card.dart' show promptSnippet;
import 'session_rename_dialog.dart';
import 'slop_draggable.dart';
import 'terminal_keep.dart' show TerminalKeep;
import 'stop_confirm.dart' show confirmTabStop;
import 'terminal_pane.dart' show TerminalFontScope, TerminalSlack, TerminalSlackScope, tabShortcutDigit;
import 'title_bar.dart' show WindowDragArea;
import 'top_bar.dart' show WindowStripScope, WindowStripTrailing;
import 'starting_tab.dart';

/// 칸 최소 크기 (논리 픽셀). 터미널이 읽을 수 없을 만큼 작아지지 않게 한다. 나눌 수 있는지도 이것으로 정한다.
const paneMinWidth = 240.0;
const paneMinHeight = 140.0;

/// 칸 사이 선 굵기. 잡는 곳은 양쪽 칸 위로 [_dividerGrip]씩 더 넓다.
const _dividerSize = 1.0;
const _dividerGrip = 4.0;

/// 칸 탭 줄 높이.
const _tabsHeight = 36.0;

/// 비활성 칸에 덧칠하는 바탕색 알파 (orca `split-group-dim`의 불투명도 0.95와 같은 모양).
const _inactiveDim = 0.05;

class FocusScreen extends StatefulWidget {
  const FocusScreen({super.key, required this.controller, required this.session});
  final BoardController controller;

  /// 지금 세션 (`controller.focused`).
  final Session session;

  @override
  State<FocusScreen> createState() => _FocusScreenState();
}

class _FocusScreenState extends State<FocusScreen> {
  /// 칸 배치는 컨트롤러가 갖는다. 이 화면은 듣기만 한다.
  SplitLayout? _bound;
  final _paneKeys = <int, GlobalKey>{};
  final _focusSink = FocusNode(debugLabel: 'focus-sink');

  /// 터미널을 줄 높이로 나누고 남는 자투리. 아래 정보 줄이 이만큼 높아진다(터미널 안에 빈 띠가 남지 않게).
  /// 한 칸과 나눈 화면은 칸 높이가 다르다: 바뀌면 새로 잰다. 앞 배치의 값을 쓰면 첫 프레임에 한 줄이 줄었다 돌아온다.
  var _slack = TerminalSlack();
  bool? _slackSplit;

  void _renewSlack() {
    final split = _layout.isSplit;
    if (_slackSplit == split) return;
    if (_slackSplit != null) {
      final old = _slack;
      _slack = TerminalSlack();
      // 이번 빌드에서 정보 줄이 새 값으로 옮겨 듣는다.
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
    _slackSplit = split;
  }

  /// 마지막으로 본 활성 칸과 그 세션. 바뀌면 키 포커스를 다시 맞춘다.
  (int, String?)? _lastActive;

  BoardController get c => widget.controller;

  /// 이 화면은 크게 보기(`focused != null`) 중에만 있고, 그동안 컨트롤러에는 늘 배치가 있다.
  SplitLayout get _layout => c.split!;

  @override
  void initState() {
    super.initState();
    _bind();
    _lastActive = _activeNow();
    // 활동 글자만 바뀐 갱신은 칸을 바꾸지 않는다: content만 듣는다 (DESIGN.md M6.7).
    c.content.addListener(_sync);
    HardwareKeyboard.instance.addHandler(_onTabKey);
  }

  @override
  void didUpdateWidget(FocusScreen old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.content.removeListener(_sync);
      widget.controller.content.addListener(_sync);
    }
    _bind();
  }

  @override
  void dispose() {
    c.content.removeListener(_sync);
    HardwareKeyboard.instance.removeHandler(_onTabKey);
    _bound?.removeListener(_relayout);
    _focusSink.dispose();
    _slack.dispose();
    super.dispose();
  }

  /// 컨트롤러의 배치를 듣는다. 다른 배치로 바뀌었으면(다른 프로젝트 세션을 열었다) true.
  bool _bind() {
    final layout = c.split;
    if (identical(layout, _bound)) return false;
    _bound?.removeListener(_relayout);
    _bound = layout?..addListener(_relayout);
    return true;
  }

  /// Ctrl+1~8은 활성 칸 n번째 탭, Ctrl+9는 마지막 탭. macOS는 Cmd도 지원한다 (DESIGN.md 8장).
  /// 포커스가 터미널에 있어도 받도록 [HardwareKeyboard]에서 받는다. 창·메뉴가 위에 있으면 두지 않는다.
  bool _onTabKey(KeyEvent e) {
    if (e is! KeyDownEvent) return false;
    final n = tabShortcutDigit(e);
    if (n == 0 || !mounted || c.split == null || !(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    c.openTabAt(n);
    return true;
  }

  (int, String?) _activeNow() => (_layout.activeId, _layout.activeKey);

  void _sync() {
    if (!mounted || c.split == null) return;
    if (_bind()) _relayout();
  }

  void _relayout() {
    if (!mounted || c.split == null) return;
    // 닫힌 칸의 GlobalKey를 버린다 (오래 켜 두어도 쌓이지 않게, DESIGN.md M6.7).
    final ids = _layout.paneIds.toSet();
    _paneKeys.removeWhere((id, _) => !ids.contains(id));
    setState(() {});
    // 활성 칸이나 그 탭이 바뀌었으면 키를 그 칸에 맞춘다.
    final now = _activeNow();
    if (now != _lastActive) {
      _lastActive = now;
      _sinkFocusUnlessTerminal();
    }
  }

  /// 활성 칸에 입력을 받는 터미널이 없으면(끝남, 끊김) 포커스를 터미널 밖으로 옮긴다.
  /// 그래야 키가 활성이 아닌 칸 터미널로 가지 않는다. 터미널이 있으면 그 칸 터미널이 스스로 잡는다.
  void _sinkFocusUnlessTerminal() {
    final key = _layout.activeKey;
    final s = key == null ? null : c.tabSession(key);
    final liveTerminal = s != null && s.isOwned && !s.status.isFinished && c.status == ConnectionStatus.open;
    if (!liveTerminal) _focusSink.requestFocus();
  }

  // ---- 화면 ----

  @override
  Widget build(BuildContext context) {
    _renewSlack();
    final current = widget.session;
    // 한 칸이면 탭 줄이 창 맨 위 줄을 겸한다(빈 곳을 끌면 창 이동, 창 버튼도 이 줄). 셸은 창 버튼 줄을 두지 않는다
    // (board_view `mainOwnsTopRow`, 2026-12-05). 창 버튼은 오른쪽 패널이 펴져 있으면 패널 위, 아니면 탭 줄 끝.
    final scope = WindowStripScope.maybeOf(context);
    final topRow = scope != null && !_layout.isSplit;
    // 나눈 화면은 오른쪽 위 칸 탭 줄이 창 줄을 겸한다(창 버튼 줄 따로 없음, 2026-12-05).
    final splitRow = scope != null && _layout.isSplit;
    _windowRow = scope;
    Widget? trailing() => WindowStripTrailing.of(scope, height: _tabsHeight - 1, builder: (_, t) => t);
    Widget main(Widget? tabsTrailing) {
      _tabsTrailing = topRow || splitRow ? tabsTrailing : null;
      // 위아래로 나누면 칸마다 높이가 달라 자투리를 한 줄이 다 받을 수 없다: 정보 줄은 기본 높이.
      final slack = !_hasRows(_layout.root);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: slack ? TerminalSlackScope(slack: _slack, child: _root()) : _root()),
          // 아래 세션 정보 줄. 활성 칸의 활성 탭 세션.
          Padding(
            padding: EdgeInsets.only(right: _bodyInset),
            child: ValueListenableBuilder<double>(
              valueListenable: _slack,
              builder: (_, extra, _) => FocusFooter(session: current, controller: c, extraHeight: slack ? extra : 0),
            ),
          ),
        ],
      );
    }

    return Focus(
      focusNode: _focusSink,
      autofocus: true,
      // 오른쪽 worktree 패널.
      child: LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth >= rightPanelAutoMin;
          final opened = _panelOpen(wide);
          final panel = RightPanel(
            controller: c,
            projectId: current.projectId,
            session: current,
            onCollapse: () => _setPanel(false),
            showCollapse: wide,
          );
          final rail = RightPanelRail(opened: opened, onExpand: () => _setPanel(!opened));
          // 칸들은 _root의 LayoutBuilder 안에서 나중에 만들어진다: 아래 값은 이번 빌드 끝까지 그대로 둔다.
          _bodyInset = 0;
          if (opened && wide) {
            final p = context.pal;
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: main(null)),
                if (scope != null)
                  SizedBox(
                    width: rightPanelWidth,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          key: const ValueKey('focus-window-row'),
                          height: _tabsHeight,
                          decoration: BoxDecoration(
                            color: p.panel,
                            border: Border(bottom: BorderSide(color: p.line)),
                          ),
                          child: WindowDragArea(
                            chrome: scope.chrome,
                            child: Row(children: [const Spacer(), ?trailing()]),
                          ),
                        ),
                        Expanded(child: panel),
                      ],
                    ),
                  )
                else
                  panel,
              ],
            );
          }
          if (topRow) {
            // 탭 줄(창 버튼 포함)은 창 끝까지, 좁은 띠는 그 아래부터. 본문은 띠만큼 오른쪽을 비운다.
            _bodyInset = rightRailWidth;
            final body = main(trailing());
            return Stack(
              children: [
                Positioned.fill(child: body),
                if (opened)
                  Positioned(
                    top: _tabsHeight,
                    bottom: 0,
                    right: rightRailWidth,
                    child: DecoratedBox(
                      key: const ValueKey('right-panel-overlay'),
                      position: DecorationPosition.foreground,
                      decoration: BoxDecoration(border: Border(left: BorderSide(color: context.pal.lineStrong))),
                      child: panel,
                    ),
                  ),
                Positioned(top: _tabsHeight, bottom: 0, right: 0, width: rightRailWidth, child: rail),
              ],
            );
          }
          final body = main(splitRow ? trailing() : null);
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Stack(
                  children: [
                    Positioned.fill(child: body),
                    // 좁은 창에서 펴면 칸 위에 겹친다 (칸 크기를 줄이지 않는다).
                    // 그림자는 쓰지 않는다(8.1 테마 토큰). 겹친 층은 왼쪽 lineStrong 선으로 나눈다.
                    if (opened)
                      Positioned(
                        // 나눈 화면은 오른쪽 위 칸 탭 줄(창 버튼)을 가리지 않게 그 아래부터.
                        top: splitRow ? _tabsHeight : 0,
                        bottom: 0,
                        right: 0,
                        child: DecoratedBox(
                          key: const ValueKey('right-panel-overlay'),
                          position: DecorationPosition.foreground,
                          decoration: BoxDecoration(
                            border: Border(left: BorderSide(color: context.pal.lineStrong)),
                          ),
                          child: panel,
                        ),
                      ),
                  ],
                ),
              ),
              rail,
            ],
          );
        },
      ),
    );
  }

  /// 크게 보기 한 칸의 창 줄. [build]가 정하고 칸 탭 줄이 읽는다.
  WindowStripScope? _windowRow;
  Widget? _tabsTrailing;

  /// 탭 줄 아래 본문·아래 줄의 오른쪽 여백 (좁은 띠가 그 위에 겹칠 때).
  double _bodyInset = 0;

  ProjectSummary? _projectOf(String? id) {
    if (id == null) return null;
    for (final pr in c.board.projects) {
      if (pr.id == id) return pr;
    }
    return null;
  }

  /// 사용자가 바꾸기 전에는 자동: 넓으면 열림.
  bool _panelOpen(bool wide) => c.rightPanel ?? wide;

  void _setPanel(bool open) {
    c.setRightPanel(open);
    setState(() {});
  }

  /// 배치 전체. 창이 배치의 최소 크기보다 작으면(큰 화면에서 만든 배치를 작은 창에서 복원 등)
  /// 최소 크기로 그리고 가로·세로 스크롤로 본다. 칸이 최소보다 작아지거나 음수 크기가 나오지 않는다.
  Widget _root() => LayoutBuilder(
    builder: (context, box) {
      final tree = _node(_layout.root);
      final need = _minOf(_layout.root);
      if (box.maxWidth >= need.width && box.maxHeight >= need.height) return tree;
      return SingleChildScrollView(
        key: const ValueKey('split-overflow'),
        scrollDirection: Axis.horizontal,
        child: SingleChildScrollView(
          child: SizedBox(
            width: math.max(box.maxWidth, need.width),
            height: math.max(box.maxHeight, need.height),
            child: tree,
          ),
        ),
      );
    },
  );

  /// 노드의 최소 크기: 칸은 폭 [paneMinWidth], 높이 [paneMinHeight] + 탭 줄. 묶음은 그 방향으로 더하고 경계선을 넣는다.
  static Size _minOf(SplitNode n) => switch (n) {
    SplitLeaf() => const Size(paneMinWidth, paneMinHeight + _tabsHeight),
    SplitBranch(:final axis, :final first, :final second) => _joinMin(axis, _minOf(first), _minOf(second)),
  };

  static Size _joinMin(Axis axis, Size a, Size b) => axis == Axis.horizontal
      ? Size(a.width + b.width + _dividerSize, math.max(a.height, b.height))
      : Size(math.max(a.width, b.width), a.height + b.height + _dividerSize);

  /// 위아래로 나눈 곳이 있는가.
  static bool _hasRows(SplitNode n) => switch (n) {
    SplitLeaf() => false,
    SplitBranch(:final axis, :final first, :final second) =>
      axis == Axis.vertical || _hasRows(first) || _hasRows(second),
  };

  Widget _node(SplitNode n) => switch (n) {
    SplitLeaf(:final id) => _pane(id),
    SplitBranch() => _branch(n),
  };

  Widget _branch(SplitBranch b) => LayoutBuilder(
    builder: (context, box) {
      final horizontal = b.axis == Axis.horizontal;
      final total = math.max(0.0, (horizontal ? box.maxWidth : box.maxHeight) - _dividerSize);
      // 양쪽 최소는 그 안의 칸 수만큼(위아래 칸은 탭 줄 포함). 경계선을 끌어도 그 아래로 줄지 않는다.
      final a = _minOf(b.first), z = _minOf(b.second);
      final minFirst = horizontal ? a.width : a.height, minSecond = horizontal ? z.width : z.height;
      double clamp(double r) => clampSplit(r, total, minFirst, minSecond);
      final first = total * clamp(b.ratio);
      // 선은 1px, 잡는 곳은 양쪽 칸 위로 겹쳐 더 넓게.
      final grip = SplitDivider(
        axis: b.axis,
        onDrag: (delta) => total <= 0 ? null : _layout.setRatio(b, clamp(clamp(b.ratio) + delta / total)),
      );
      return Stack(
        children: [
          Flex(
            direction: b.axis,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: horizontal ? first : null, height: horizontal ? null : first, child: _node(b.first)),
              const SizedBox(width: _dividerSize, height: _dividerSize),
              Expanded(child: _node(b.second)),
            ],
          ),
          if (horizontal)
            Positioned(left: first - _dividerGrip, top: 0, bottom: 0, child: grip)
          else
            Positioned(top: first - _dividerGrip, left: 0, right: 0, child: grip),
        ],
      );
    },
  );

  Widget _pane(int id) {
    final layout = _layout;
    final key = layout.activeTabOf(id);
    final tab = key == null ? null : c.tabSession(key);
    final project = _projectOf(layout.projectId);
    final active = id == layout.activeId;
    // 창 버튼은 한 칸이면 그 칸, 나눈 화면이면 오른쪽 위 칸. 끌기(창 이동·두 번 눌러 최대화)는 맨 위에 닿는 칸 모두.
    final owns = !layout.isSplit || id == layout.topRightPane;
    final top = !layout.isSplit || layout.topPanes.contains(id);
    return SplitPaneView(
      key: _paneKeys.putIfAbsent(id, GlobalKey.new),
      controller: c,
      paneId: id,
      tabs: [
        for (final k in layout.tabsOf(id)) ?c.tabSession(k),
      ],
      starting: c.startingIn(layout.projectId, paneId: id),
      sessionKey: key,
      session: tab,
      active: active,
      split: layout.isSplit,
      done: layout.isSplit && tab != null && c.isUnseenDone(tab),
      windowRow: top ? _windowRow : null,
      tabsTrailing: owns ? _tabsTrailing : null,
      bodyInset: _bodyInset,
      isNoOpDrop: (s, edge) => layout.isNoOpDrop(s.key, id, edge),
      onActivate: () => c.activatePane(id),
      onSelect: c.openSession,
      onClose: (s) => closeFocusTab(context, c, s),
      onSplit: (s, edge) => c.dropTab(id, s, edge),
      onDropEdge: (s, edge) => c.dropTab(id, s, edge),
      onDropTab: (s, index) => c.moveTab(s, id, index: index),
      onNew: project == null ? null : (agent) => c.quickStartInPane(project, id, agent: agent),
      newMenu: project == null
          ? null
          : (
              worktree: () => showNewSessionDialog(
                context,
                c,
                projectId: project.id,
                intoPane: id,
                initialLocation: LaunchLocation.newWorktree,
              ),
              past: () => c.openPastConversation(project, intoPane: id),
            ),
      // 잠깐 연 팀원이면 [← 채널]이 먼저 (DESIGN.md 4.9). 탭 줄 안 같은 자리: 터미널 크기는 그대로.
      afterAnswer: !active
          ? null
          : switch (c.channelBack) {
              final teamId? => ResumeChip(
                key: const ValueKey('channel-back-chip'),
                name: c.teams.team(teamId)?.name ?? '',
                label: L.teamBackToChannel,
                icon: Icons.arrow_back,
                onTap: () => c.openTeamChannel(teamId),
              ),
              null => _afterAnswerChip(c),
            },
    );
  }

  Widget? _afterAnswerChip(BoardController c) => switch (c.afterAnswer) {
    (:final session, :final next) => ResumeChip(
      key: const ValueKey('after-answer-chip'),
      name: session.name,
      label: next ? L.afterAnswerNext(session.name) : L.afterAnswerBack(session.name),
      icon: next ? Icons.arrow_forward : Icons.arrow_back,
      onTap: () => c.openSession(session),
    ),
    null => null,
  };
}

/// 칸 탭 줄: 그 칸 세션 탭과 끝의 [+]. 탭을 끌어 다른 칸에 놓으면 옮기기·나누기, 이 줄에 놓으면 그 자리에 끼운다.
class _PaneTabs extends StatefulWidget {
  const _PaneTabs({
    required this.paneId,
    required this.sessions,
    required this.starting,
    required this.controller,
    required this.current,
    required this.paneActive,
    required this.split,
    required this.canSplitH,
    required this.canSplitV,
    required this.onSelect,
    required this.onClose,
    required this.onSplit,
    required this.onDropTab,
    required this.onNew,
    this.newMenu,
    this.afterAnswer,
    this.windowRow,
    this.trailing,
  });
  final int paneId;
  final List<Session> sessions;

  /// 이 칸에 열릴 시작 중인 세션.
  final List<Agent> starting;

  /// 창 맨 위 줄을 겸할 때 (끌면 창 이동). [SplitPaneView.windowRow].
  final WindowStripScope? windowRow;
  final Widget? trailing;
  final BoardController controller;

  /// 이 칸의 활성 탭 key.
  final String? current;

  /// 이 칸이 활성 칸이다 (활성 탭 밑줄을 강조색으로).
  final bool paneActive;
  final bool split;

  /// 이 칸을 좌우·위아래로 나눌 공간이 있다 (메뉴 항목 켬).
  final bool canSplitH;
  final bool canSplitV;
  final ValueChanged<Session> onSelect;
  final ValueChanged<Session> onClose;
  final void Function(Session s, DropEdge edge) onSplit;

  /// 탭을 이 줄의 [index] 자리에 놓았다.
  final void Function(Session s, int index) onDropTab;

  /// [+]. 시작할 프로젝트가 없으면(미분류) null.
  final ValueChanged<Agent>? onNew;

  /// [+] 옆 [v] 메뉴 ([NewTabMenu]).
  final NewTabMenu? newMenu;

  /// 권한에 답한 뒤 "다음 대기 / 이전 세션" 칩. 활성 칸 탭 줄 오른쪽 끝.
  final Widget? afterAnswer;

  @override
  State<_PaneTabs> createState() => _PaneTabsState();
}

class _PaneTabsState extends State<_PaneTabs> {
  final _tabKeys = <String, GlobalKey>{};

  /// 탭 줄 가로 스크롤. 탭이 넘치면 그냥 휠로 넘기고, 고른 탭이 보이게 따라간다.
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _revealSoon();
  }

  @override
  void didUpdateWidget(_PaneTabs old) {
    super.didUpdateWidget(old);
    if (widget.starting.length > old.starting.length) {
      _revealEndSoon();
    } else if (widget.current != old.current || widget.sessions.length != old.sessions.length) {
      _revealSoon();
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// 방금 누른 시작이 보이게 탭 줄 끝으로 넘긴다.
  void _revealEndSoon() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted || !_scroll.hasClients) return;
    final end = _scroll.position.maxScrollExtent;
    if (end - _scroll.offset < 0.5) return;
    _scroll.animateTo(end, duration: const Duration(milliseconds: 150), curve: Curves.easeOut);
  });

  /// 레이아웃 뒤 고른 탭이 탭 줄에 다 보이게 가장 적게 넘긴다.
  void _revealSoon() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted || !_scroll.hasClients) return;
    final tab = _tabKeys[widget.current]?.currentContext?.findRenderObject();
    if (tab is! RenderBox || !tab.attached) return;
    final viewport = RenderAbstractViewport.maybeOf(tab);
    if (viewport == null) return;
    final pos = _scroll.position;
    final atStart = viewport.getOffsetToReveal(tab, 0).offset;
    final atEnd = viewport.getOffsetToReveal(tab, 1).offset;
    // 탭이 보이는 폭보다 넓으면 앞쪽을 보인다.
    final want = atEnd <= atStart ? pos.pixels.clamp(atEnd, atStart) : atStart;
    final to = want.clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if ((to - pos.pixels).abs() < 0.5) return;
    _scroll.animateTo(to, duration: const Duration(milliseconds: 150), curve: Curves.easeOut);
  });

  /// 그냥(세로) 휠을 가로로 넘긴다. Shift+휠(가로)은 원래대로 둔다.
  void _onWheel(PointerSignalEvent e) {
    if (e is! PointerScrollEvent || e.scrollDelta.dx != 0 || e.scrollDelta.dy == 0) return;
    if (!_scroll.hasClients || _scroll.position.maxScrollExtent <= 0) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (e) {
      final pos = _scroll.position;
      final dy = (e as PointerScrollEvent).scrollDelta.dy;
      pos.jumpTo((pos.pixels + dy).clamp(pos.minScrollExtent, pos.maxScrollExtent));
    });
  }

  /// 끄는 탭을 놓을 자리(탭 줄 안 x). 끄는 중이 아니면 null.
  double? _insertX;

  /// 포인터 위치(전역) → 끼울 자리 번호와 표시할 x. 탭 가운데보다 왼쪽이면 그 탭 앞이다.
  (int, double) _slotAt(Offset global) {
    final box = context.findRenderObject() as RenderBox;
    final x = box.globalToLocal(global).dx;
    var index = 0;
    double mark = 0;
    for (final s in widget.sessions) {
      final tab = _tabKeys[s.key]?.currentContext?.findRenderObject();
      if (tab is! RenderBox || !tab.hasSize) continue;
      final left = box.globalToLocal(tab.localToGlobal(Offset.zero)).dx;
      if (x < left + tab.size.width / 2) return (index, left);
      index++;
      mark = left + tab.size.width;
    }
    return (index, mark);
  }

  /// 이 칸의 유일한 탭을 이 줄에 놓는 것은 아무 일도 아니다.
  bool _noOp(Session s) => widget.sessions.length == 1 && widget.sessions.single.key == s.key;

  /// 탭을 끌어 칸에 놓으면 나누기·옮기기. 탭 위젯은 그대로 감싸기만 한다.
  /// 피드백 왼쪽 위가 포인터라서, 놓는 칸이 `details.offset`을 포인터 위치로 쓴다.
  Widget _draggable(Session s, Widget tab) => SlopDraggable<Session>(
    data: s,
    dragAnchorStrategy: pointerDragAnchorStrategy,
    feedback: _DragChip(name: s.name),
    childWhenDragging: Opacity(opacity: 0.4, child: tab),
    child: tab,
  );

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final keys = {for (final s in widget.sessions) s.key};
    _tabKeys.removeWhere((k, _) => !keys.contains(k));
    final canMove = widget.sessions.length > 1;
    final windowRow = widget.windowRow != null;
    return DragTarget<Session>(
      onWillAcceptWithDetails: (d) => !_noOp(d.data),
      onMove: (d) {
        if (_noOp(d.data)) return;
        final x = _slotAt(d.offset).$2;
        if (x != _insertX) setState(() => _insertX = x);
      },
      onLeave: (_) => setState(() => _insertX = null),
      onAcceptWithDetails: (d) {
        final index = _slotAt(d.offset).$1;
        setState(() => _insertX = null);
        widget.onDropTab(d.data, index);
      },
      builder: (context, _, _) => Container(
        key: ValueKey('pane-tabs-${widget.paneId}'),
        height: _tabsHeight,
        decoration: BoxDecoration(
          color: p.panel,
          border: Border(bottom: BorderSide(color: p.line)),
        ),
        // 나눈 화면의 활성 칸: 탭 줄 위 2px 강조색 선(위에 겹쳐 그려 탭 자리는 그대로). 선은 늘 두고 색만 바꾼다:
        // 붙였다 떼면 탭 줄 안이 다시 만들어져 칸을 누르며 연 [+] 메뉴가 닫힌다.
        foregroundDecoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: widget.split && widget.paneActive ? p.accent : Colors.transparent, width: 2),
          ),
        ),
        child: _windowRowWrap(
          Stack(
            children: [
              Row(
                children: [
                  // 창 줄을 겸하면 탭 뒤 빈 곳을 끌어 창을 옮긴다(스크롤 영역은 탭 폭만).
                  Flexible(
                    fit: windowRow ? FlexFit.loose : FlexFit.tight,
                    child: Listener(
                      onPointerSignal: _onWheel,
                      child: SingleChildScrollView(
                        controller: _scroll,
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (final s in widget.sessions)
                              Padding(
                                key: _tabKeys.putIfAbsent(s.key, GlobalKey.new),
                                padding: const EdgeInsets.only(right: S.s1),
                                child: _draggable(
                                  s,
                                  _Tab(
                                    session: s,
                                    controller: widget.controller,
                                    unseen: widget.controller.isUnseenDone(s),
                                    fresh: widget.controller.isUnseenNew(s),
                                    current: s.key == widget.current,
                                    accent: widget.split && widget.paneActive,
                                    canMove: canMove,
                                    canSplitH: widget.canSplitH,
                                    canSplitV: widget.canSplitV,
                                    onTap: () => widget.onSelect(s),
                                    onClose: () => widget.onClose(s),
                                    onSplit: (edge) => widget.onSplit(s, edge),
                                  ),
                                ),
                              ),
                            for (final (i, agent) in widget.starting.indexed)
                              StartingTab(agent, key: ValueKey('pane-starting-${widget.paneId}-$i')),
                            // [+]: 에이전트를 고르면 이 프로젝트의 메인 폴더에서 바로 시작하고 이 칸에 연다. 미분류면 없다.
                            if (widget.onNew case final start?)
                              AgentMenu(
                                onStart: start,
                                builder: (context, toggle) => PwIconButton(
                                  key: ValueKey('pane-new-${widget.paneId}'),
                                  icon: Icons.add,
                                  tooltip: L.focusNewTab,
                                  onPressed: toggle,
                                ),
                              ),
                            if (widget.newMenu case final m?)
                              NewTabMenuButton(
                                buttonKey: ValueKey('pane-new-menu-${widget.paneId}'),
                                menu: m,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (widget.afterAnswer case final chip?) ...[
                    const SizedBox(width: S.s2),
                    Flexible(
                      flex: 0,
                      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 260), child: chip),
                    ),
                  ],
                ],
              ),
              // 놓을 자리: 2px 세로 막대 (orca `drop-indicator`).
              if (_insertX case final x?)
                Positioned(
                  key: const ValueKey('pane-tabs-insert'),
                  left: (x - S.s3 - 1).clamp(0, double.infinity),
                  top: 6,
                  bottom: 6,
                  child: IgnorePointer(child: Container(width: 2, color: p.accent)),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 탭 줄 안쪽: 좌우 여백, 창 줄을 겸하면 끌기 영역과 끝의 창 버튼.
  Widget _windowRowWrap(Widget tabs) {
    final padded = Padding(padding: const EdgeInsets.symmetric(horizontal: S.s3), child: tabs);
    final w = widget.windowRow;
    if (w == null) return padded;
    return WindowDragArea(
      chrome: w.chrome,
      // 끌기 영역(Stack)은 아이를 위로 붙인다: 줄 높이를 꽉 채워 탭이 가운데 오게.
      child: SizedBox.expand(
        child: Row(children: [Expanded(child: padded), ?widget.trailing]),
      ),
    );
  }
}

/// 끄는 탭을 따라다니는 작은 이름표.
class _DragChip extends StatelessWidget {
  const _DragChip({required this.name});
  final String name;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Material(
      color: p.surface,
      elevation: 6,
      shadowColor: const Color(0x40000000),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(R.sm), side: BorderSide(color: p.line)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        child: Text(name, maxLines: 1, style: F.text(size: 12.5, weight: 590, color: p.fg)),
      ),
    );
  }
}

/// 놓을 자리: 칸 본문 폭·높이의 이만큼이 가장자리다.
const _dropEdgeFraction = 0.25;

/// 칸 본문 안 위치 → 놓을 자리. 좌우([allowH])·위아래([allowV])로 나눌 공간이 없으면 그쪽 가장자리는 없다.
DropEdge dropEdgeAt(Offset local, Size size, {bool allowH = true, bool allowV = true}) {
  if (size.isEmpty) return DropEdge.center;
  final fx = local.dx / size.width, fy = local.dy / size.height;
  final near = <DropEdge, double>{
    if (allowH && fx < _dropEdgeFraction) DropEdge.left: fx,
    if (allowH && fx > 1 - _dropEdgeFraction) DropEdge.right: 1 - fx,
    if (allowV && fy < _dropEdgeFraction) DropEdge.top: fy,
    if (allowV && fy > 1 - _dropEdgeFraction) DropEdge.bottom: 1 - fy,
  };
  if (near.isEmpty) return DropEdge.center;
  return near.entries.reduce((a, b) => a.value <= b.value ? a : b).key;
}

/// 칸 본문을 탭 놓기 대상으로 만든다. 끄는 동안만 놓일 자리를 반투명하게 보인다.
/// 가장자리면 그쪽으로 나누고, 가운데면 이 칸으로 옮긴다. 놓아도 그대로인 자리([isNoOpDrop])는 표시도 받기도 않는다.
class _PaneDropTarget extends StatefulWidget {
  const _PaneDropTarget({
    required this.paneId,
    required this.allowH,
    required this.allowV,
    required this.isNoOpDrop,
    required this.onDrop,
    required this.child,
  });
  final int paneId;
  final bool allowH;
  final bool allowV;
  final bool Function(Session s, DropEdge edge) isNoOpDrop;
  final void Function(Session s, DropEdge edge) onDrop;
  final Widget child;

  @override
  State<_PaneDropTarget> createState() => _PaneDropTargetState();
}

class _PaneDropTargetState extends State<_PaneDropTarget> {
  DropEdge? _hover;

  /// 포인터 위치 → 받을 자리. 받지 않으면 null.
  DropEdge? _edgeOf(Session s, Offset global) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    final edge = dropEdgeAt(box.globalToLocal(global), box.size, allowH: widget.allowH, allowV: widget.allowV);
    return widget.isNoOpDrop(s, edge) ? null : edge;
  }

  void _set(DropEdge? e) {
    if (_hover != e) setState(() => _hover = e);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return DragTarget<Session>(
      key: ValueKey('pane-drop-${widget.paneId}'),
      // onMove는 받지 않는 끌기에도 불린다.
      onMove: (d) => _set(_edgeOf(d.data, d.offset)),
      onLeave: (_) => _set(null),
      onAcceptWithDetails: (d) {
        final edge = _edgeOf(d.data, d.offset);
        _set(null);
        if (edge != null) widget.onDrop(d.data, edge);
      },
      builder: (context, _, _) {
        final hover = _hover;
        // 표시가 있든 없든 같은 Stack이라 칸(터미널)이 트리에서 옮겨지지 않는다.
        return Stack(
          fit: StackFit.passthrough,
          children: [
            widget.child,
            if (hover != null)
              Positioned.fill(
                child: IgnorePointer(
                  child: FractionallySizedBox(
                    alignment: switch (hover) {
                      DropEdge.left => Alignment.centerLeft,
                      DropEdge.right => Alignment.centerRight,
                      DropEdge.top => Alignment.topCenter,
                      DropEdge.bottom => Alignment.bottomCenter,
                      DropEdge.center => Alignment.center,
                    },
                    widthFactor: hover == DropEdge.left || hover == DropEdge.right ? 0.5 : 1,
                    heightFactor: hover == DropEdge.top || hover == DropEdge.bottom ? 0.5 : 1,
                    child: DecoratedBox(
                      key: const ValueKey('pane-drop-hint'),
                      decoration: BoxDecoration(
                        color: p.accent.withValues(alpha: 0.18),
                        border: Border.all(color: p.accent),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// 탭 닫기. 탭 ×, 가운데 버튼, 메뉴의 닫기가 부르는 한 곳.
/// owned 살아 있음 = 확인 뒤 중지(orca, [다시 묻지 않기]로 끄면 바로), 끝남 = 보드에서 지우기, 그 밖(모르는 origin) = 탭만 닫기.
/// 닫은 탭은 다시 열 때([BoardController.openSession])까지 칸에 다시 붙지 않는다. 권한 응답은 보내지 않는다.
Future<void> closeFocusTab(BuildContext context, BoardController c, Session s) async {
  // 잠든 탭: 서버에 없는 세션이다. 탭만 닫고 [기록] 탭 [끊김] 줄에는 남긴다.
  if (c.isSleeping(s.key)) return c.hideTab(s.key);
  if (s.canStop) {
    if (c.isStopping(s)) return;
    final settings = TerminalFontScope.maybeOf(context);
    if (settings == null || settings.confirmTabStop) {
      final answer = await confirmTabStop(context, s);
      if (answer == null) return;
      if (answer.dontAsk) unawaited(settings?.setConfirmTabStop(false));
      // 확인창을 띄운 사이 세션이 끝났거나 사라졌으면 지금 상태로 닫는다.
      final now = c.board.byKey(s.key);
      if (now == null || !now.canStop) return _closeEndedTab(c, now ?? s);
      if (c.isStopping(now)) return;
      // stop이 실패했으면(오류 배너, 연결 없음 포함) 탭을 남겨 다시 시도할 수 있게 한다.
      if (await c.stopSession(now)) c.hideTab(now.key);
      return;
    }
    if (await c.stopSession(s)) c.hideTab(s.key);
    return;
  }
  await _closeEndedTab(c, s);
}

/// 중지할 수 없는 탭 닫기: 끝남 = 보드에서 지우기, 그 밖 = 탭만 닫기.
Future<void> _closeEndedTab(BoardController c, Session s) async {
  c.hideTab(s.key);
  if (s.status.isFinished) await c.dismissSession(s);
}

/// 탭 × 툴팁: 닫으면 무슨 일이 생기는지 말한다.
String _closeTip(Session s) => s.canStop ? L.sessionStop : (s.status.isFinished ? L.tabCloseDismiss : L.tabClose);

class _Tab extends StatefulWidget {
  const _Tab({
    required this.session,
    this.controller,
    this.unseen = false,
    this.fresh = false,
    required this.current,
    this.accent = false,
    required this.canMove,
    required this.canSplitH,
    required this.canSplitV,
    required this.onTap,
    required this.onClose,
    required this.onSplit,
  });
  final Session session;

  /// 있으면 컨텍스트 칩이 사용률만 바뀐 갱신에도 다시 그린다.
  final BoardController? controller;

  /// 시작했지만 아직 열어 보지 않은 새 세션.
  final bool fresh;

  /// 이 칸의 활성 탭.
  final bool current;

  /// 활성 탭 밑줄을 강조색으로 (분할 중 활성 칸, orca).
  final bool accent;

  /// 끝났는데 아직 열어 보지 않았다.
  final bool unseen;

  /// 칸에 탭이 둘 이상이라 이 탭을 빼서 나눌 수 있다 (메뉴 "분할로 옮기기").
  final bool canMove;

  /// 칸을 좌우·위아래로 나눌 공간이 있다.
  final bool canSplitH;
  final bool canSplitV;
  final VoidCallback onTap;

  /// × 또는 가운데(휠) 버튼, 오른쪽 클릭 메뉴의 닫기.
  final VoidCallback onClose;
  final ValueChanged<DropEdge> onSplit;

  @override
  State<_Tab> createState() => _TabState();
}

class _TabState extends State<_Tab> {
  bool _hover = false;

  /// 이름 바꾸기 창을 띄우고 저장하면 서버에 보낸다. 화면은 `session.updated`로 바뀐다.
  Future<void> _rename(BoardController c) async {
    final picked = await askSessionName(context, widget.session);
    if (picked == null) return;
    await c.renameSession(widget.session, picked.$1);
  }

  /// 오른쪽 클릭 메뉴: 분할로 옮기기(탭이 둘 이상일 때) / 이름 바꾸기 / 경로 복사 / 그 탭 닫기. 단축키는 없다.
  List<Widget> _menuItems(BuildContext context) {
    final s = widget.session;
    final asleep = _asleep;
    Widget dir(DropEdge edge, String label, IconData icon, bool can) => MenuItemButton(
      style: pwMenuItemStyle(context),
      leadingIcon: Icon(icon, size: 15),
      onPressed: can ? () => widget.onSplit(edge) : null,
      child: Text(label),
    );
    return [
      if (widget.canMove) ...[
        SubmenuButton(
          style: pwMenuItemStyle(context),
          menuStyle: pwMenuStyle(context),
          leadingIcon: const Icon(Icons.vertical_split_outlined, size: 15),
          menuChildren: [
            if (MediaQuery.orientationOf(context) == Orientation.portrait) ...[
              dir(DropEdge.bottom, L.splitDown, Icons.arrow_downward, widget.canSplitV),
              dir(DropEdge.top, L.splitUp, Icons.arrow_upward, widget.canSplitV),
              dir(DropEdge.right, L.splitRight, Icons.arrow_forward, widget.canSplitH),
              dir(DropEdge.left, L.splitLeft, Icons.arrow_back, widget.canSplitH),
            ] else ...[
              dir(DropEdge.right, L.splitRight, Icons.arrow_forward, widget.canSplitH),
              dir(DropEdge.left, L.splitLeft, Icons.arrow_back, widget.canSplitH),
              dir(DropEdge.bottom, L.splitDown, Icons.arrow_downward, widget.canSplitV),
              dir(DropEdge.top, L.splitUp, Icons.arrow_upward, widget.canSplitV),
            ],
          ],
          child: Text(L.moveToSplit),
        ),
        const Divider(height: 9),
      ],
      if (widget.controller case final c? when !asleep)
        MenuItemButton(
          style: pwMenuItemStyle(context),
          leadingIcon: const Icon(Icons.edit_outlined, size: 15),
          onPressed: () => _rename(c),
          child: Text(L.tabRename),
        ),
      MenuItemButton(
        style: pwMenuItemStyle(context),
        leadingIcon: const Icon(Icons.copy_outlined, size: 15),
        onPressed: () => Clipboard.setData(ClipboardData(text: s.workspace)),
        child: Text(L.tabCopyPath),
      ),
      const Divider(height: 9),
      MenuItemButton(
        style: pwMenuItemStyle(context, danger: s.canStop),
        leadingIcon: Icon(s.canStop ? Icons.stop_circle_outlined : Icons.close, size: 15),
        onPressed: widget.onClose,
        child: Text(asleep ? L.tabClose : _closeTip(s)),
      ),
    ];
  }

  /// 잠든 탭(서버에 아직 없는 끊긴 세션).
  bool get _asleep => widget.controller?.isSleeping(widget.session.key) ?? false;

  /// × 누르는 자리. 아이콘(14)보다 넉넉하게 잡아 작은 표적을 놓치지 않게 한다 (2026-12-01).
  static const closeSize = 22.0;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = widget.session;
    final current = widget.current;
    final asleep = _asleep;
    final statusText = asleep ? L.tabSleeping : L.status(s.status);
    // 다른 탭의 ×는 자리만 차지한다(올렸을 때 탭 폭이 흔들리지 않게).
    final close = current || _hover
        ? Tooltip(
            message: asleep ? L.tabClose : _closeTip(s),
            child: HoverSurface(
              key: ValueKey('focus-tab-close-${s.key}'),
              onTap: widget.onClose,
              color: const Color(0x00000000),
              noBorder: true,
              radius: R.sm,
              padding: const EdgeInsets.all(4),
              child: Icon(Icons.close, size: closeSize - 8, color: p.muted),
            ),
          )
        : const SizedBox(width: closeSize, height: closeSize);
    // 마지막 지시는 탭에 늘 보이지 않고 툴팁에만 둔다 (DESIGN.md 2026-12-01 사용자 요청).
    final prompt = promptSnippet(s.lastPrompt);
    // 활성 칸의 활성 탭은 아래 2px 강조색 밑줄 (orca). 비활성 칸은 배경만.
    final underline = current && widget.accent;
    final tab = Tooltip(
      message: [s.name, ?prompt, statusText].join('\n'),
      waitDuration: const Duration(milliseconds: 600),
      child: Semantics(
        button: true,
        selected: current,
        label: '${s.name}, $statusText',
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            border: underline ? Border(bottom: BorderSide(color: p.accent, width: 2)) : null,
          ),
          child: HoverSurface(
            key: ValueKey('focus-tab-${s.key}'),
            onTap: widget.onTap,
            radius: R.sm,
            color: current ? p.surface : const Color(0x00000000),
            borderColor: current ? p.line : const Color(0x00000000),
            padding: const EdgeInsets.only(left: 10, right: 3, top: 3, bottom: 3),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 상태 아이콘(움직이지 않음, 색만으로 구분하지 않는다).
                if (asleep)
                  Icon(Icons.bedtime_outlined, key: ValueKey('focus-tab-asleep-${s.key}'), size: 12, color: p.muted)
                else
                  // 안 본 점은 상태 아이콘 위에 얹는다(orca): 생기고 사라져도 탭 폭이 그대로다.
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      StatusGlyph(key: ValueKey('focus-tab-status-${s.key}'), s.status, size: 12),
                      if (widget.unseen || widget.fresh)
                        Positioned(
                          right: -3,
                          top: -3,
                          child: UnseenDot(
                            key: ValueKey('unseen-tab-${s.key}'),
                            message: widget.unseen ? null : L.unseenNew,
                          ),
                        ),
                    ],
                  ),
                const SizedBox(width: S.s1 + 2),
                AgentLogo(s.agent, key: ValueKey('agent-logo-${s.key}'), size: 12),
                const SizedBox(width: S.s1 + 1),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 220),
                  child: Text(
                    s.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    // 굵기는 하나로: 고를 때 글자 폭이 바뀌면 옆 탭이 밀린다. 고른 탭은 배경·밑줄로 구분한다.
                    style: F.text(size: 12.5, weight: 510, color: current ? p.fg : p.muted),
                  ),
                ),
                // 상태 글자는 붙이지 않는다(모양 아이콘 + 툴팁, orca·herdr). 폭이 바뀌면 옆 탭이 밀린다.
                const SizedBox(width: S.s1),
                close,
              ],
            ),
          ),
        ),
      ),
    );
    // 가운데(휠) 버튼 = ×, 오른쪽 버튼 = 메뉴. 왼쪽 버튼 누르기는 그대로 그 세션 보기.
    return ContextMenuRegion(
      menuChildren: _menuItems(context),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTertiaryTapUp: (_) => widget.onClose(),
          child: tab,
        ),
      ),
    );
  }
}

/// 분할 칸 하나: 위에 그 칸 탭 줄, 아래에 활성 탭 세션 본문. 한 칸일 때는 테두리 없이 보통 크게 보기와 같다.
/// 칸 아무 곳이나 누르면 활성. 위젯 구조는 한 칸/여러 칸에서 같게 두어 터미널 상태가 이어진다.
class SplitPaneView extends StatelessWidget {
  const SplitPaneView({
    super.key,
    required this.controller,
    required this.paneId,
    required this.tabs,
    this.starting = const [],
    required this.sessionKey,
    required this.session,
    required this.active,
    required this.split,
    this.done = false,
    required this.isNoOpDrop,
    required this.onActivate,
    required this.onSelect,
    required this.onClose,
    required this.onSplit,
    required this.onDropEdge,
    required this.onDropTab,
    required this.onNew,
    this.newMenu,
    this.afterAnswer,
    this.windowRow,
    this.tabsTrailing,
    this.bodyInset = 0,
  });

  final BoardController controller;

  /// 탭 줄 아래 본문의 오른쪽 여백 (오른쪽 좁은 띠 자리).
  final double bodyInset;
  final int paneId;

  /// 한 칸 크게 보기: 탭 줄이 창 맨 위 줄을 겸한다(빈 곳을 끌면 창 이동). 아니면 null.
  final WindowStripScope? windowRow;

  /// 탭 줄 오른쪽 끝에 둘 창 버튼 묶음 (오른쪽 패널이 접혀 있을 때).
  final Widget? tabsTrailing;

  /// 이 칸의 탭 세션 (화면 순서).
  final List<Session> tabs;

  /// 이 칸에 열릴 시작 중인 세션.
  final List<Agent> starting;

  /// 이 칸의 활성 탭.
  final String? sessionKey;
  final Session? session;

  /// 활성 칸.
  final bool active;
  final bool split;

  /// 이 칸 세션이 끝났는데 아직 안 봤다(분할에서 다른 칸을 보던 중). 칸 테두리로 알린다.
  final bool done;
  final bool Function(Session s, DropEdge edge) isNoOpDrop;
  final VoidCallback onActivate;
  final ValueChanged<Session> onSelect;
  final ValueChanged<Session> onClose;

  /// 탭 메뉴 "분할로 옮기기".
  final void Function(Session s, DropEdge edge) onSplit;

  /// 탭을 이 칸 본문에 놓았다 (가장자리면 나누기, 가운데면 옮기기).
  final void Function(Session s, DropEdge edge) onDropEdge;

  /// 탭을 이 칸 탭 줄의 자리에 놓았다.
  final void Function(Session s, int index) onDropTab;
  final ValueChanged<Agent>? onNew;
  final NewTabMenu? newMenu;
  final Widget? afterAnswer;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = session;
    return LayoutBuilder(
      builder: (context, box) {
        // 나누면 두 칸 모두 최소 크기 이상이어야 한다. 위아래는 새 칸에도 탭 줄이 붙는다.
        final canH = box.maxWidth >= paneMinWidth * 2 + _dividerSize;
        final canV = box.maxHeight >= (paneMinHeight + _tabsHeight) * 2 + _dividerSize;
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (_) => onActivate(),
          // 나눈 칸끼리는 맞붙고 1px 선으로만 나눈다(둥근 카드·테두리 없음). 활성 칸은 탭 줄 위 선.
          child: DecoratedBox(
              // 비활성 칸은 바탕색을 살짝 덧칠한다. Opacity와 달리 칸마다 합성 레이어를 만들지 않는다.
              key: const ValueKey('pane-dim'),
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(color: split && !active ? p.bg.withValues(alpha: _inactiveDim) : null),
              child: _DoneRing(
                ringKey: ValueKey('pane-done-$paneId'),
                on: done,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _PaneTabs(
                    paneId: paneId,
                    sessions: tabs,
                    starting: starting,
                    controller: controller,
                    current: sessionKey,
                    paneActive: active,
                    split: split,
                    canSplitH: canH,
                    canSplitV: canV,
                    onSelect: onSelect,
                    onClose: onClose,
                    onSplit: onSplit,
                    onDropTab: onDropTab,
                    onNew: onNew,
                    newMenu: newMenu,
                    afterAnswer: afterAnswer,
                    windowRow: windowRow,
                    trailing: tabsTrailing,
                  ),
                  Expanded(
                    key: const ValueKey('pane-body'),
                    child: Padding(
                      padding: EdgeInsets.only(right: bodyInset),
                      child: _PaneDropTarget(
                        paneId: paneId,
                        allowH: canH,
                        allowV: canV,
                        isNoOpDrop: isNoOpDrop,
                        onDrop: onDropEdge,
                        child: _WarmTabs(
                          controller: controller,
                          tabs: tabs,
                          session: s,
                          active: active,
                          split: split,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              ),
            ),
        );
      },
    );
  }
}

/// 탭이 다른 칸으로 옮겨져도 터미널과 구독을 그대로 옮긴다.
/// 새로 구독하면 보관 출력의 질의에 다시 답하고, 이전 칸도 숨은 채로 같은 질의에 답한다.
class _WarmTabKey extends GlobalKey {
  const _WarmTabKey(this.controller, this.tag) : super.constructor();

  final BoardController controller;
  final String tag;

  @override
  bool operator ==(Object other) =>
      other is _WarmTabKey && identical(controller, other.controller) && tag == other.tag;

  @override
  int get hashCode => Object.hash(identityHashCode(controller), tag);
}

/// 붙여 둔 탭 하나의 자리. 칸([_WarmTabs])과 선반([WarmShelf])이 같은 key를 써서 그리기 객체째로 옮긴다.
Widget _warmSlot(BoardController c, String key, {required bool show, required Widget child}) => KeyedSubtree(
  key: _WarmTabKey(c, key),
  child: Offstage(
    offstage: !show,
    child: TickerMode(
      enabled: show,
      child: ExcludeFocus(excluding: !show, child: child),
    ),
  ),
);

bool _warmable(BoardController c, Session s) => s.origin is OwnedOrigin && !c.isSleeping(s.key);

/// 지금 크게 보기에 없는 최근 탭(다른 프로젝트의 탭, 대시보드로 나가 사라진 칸의 탭)을 화면 뒤에 붙여 둔다.
/// 버리면 돌아올 때 글자 모양을 모두 다시 계산해 회사 PC에서 100ms 넘게 걸렸다(2026-12-23 진단).
/// 크게 보기에 있는 탭은 칸([_WarmTabs])이 맡는다. 붙여 두는 수는 둘을 합쳐 [TerminalKeep.capacity]를 따른다.
class WarmShelf extends StatefulWidget {
  const WarmShelf({super.key, required this.controller, required this.child});
  final BoardController controller;
  final Widget child;

  @override
  State<WarmShelf> createState() => _WarmShelfState();
}

class _WarmShelfState extends State<WarmShelf> {
  final _parked = <String, Widget>{};
  TerminalKeep? _keep;

  void _listen() {
    final keep = TerminalKeep.of(widget.controller.pty);
    if (identical(keep, _keep)) return;
    _unlisten();
    _keep = keep
      ..capacityChanged.addListener(_changed)
      ..expired.addListener(_changed);
  }

  void _unlisten() {
    _keep?.capacityChanged.removeListener(_changed);
    _keep?.expired.removeListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(WarmShelf old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, widget.controller)) _parked.clear();
    _listen();
  }

  @override
  void dispose() {
    _unlisten();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller, keep = _keep!;
    final layout = widget.child is FocusScreen ? c.split : null;
    final onScreen = {...?layout?.allKeys};
    final tabs = <String, Session>{
      for (final k in keep.recentHidden({...?layout?.visibleKeys}))
        if (!onScreen.contains(k) && c.tagHasTab(k))
          if (c.tabSession(k) case final s? when _warmable(c, s)) k: s,
    };
    keep.handoff = {for (final k in _parked.keys) if (onScreen.contains(k)) k};
    _parked.removeWhere((k, _) => !tabs.containsKey(k));
    return Stack(
      fit: StackFit.expand,
      children: [
        for (final MapEntry(:key, value: s) in tabs.entries)
          _warmSlot(
            c,
            key,
            show: false,
            child: _parked[key] ??= FocusView(controller: c, session: s, autofocus: false, hidden: true),
          ),
        KeyedSubtree(key: const ValueKey('shelf-front'), child: widget.child),
      ],
    );
  }
}

/// 칸 본문: 활성 탭과, 최근에 본 탭 몇 개([TerminalKeep.capacity])의 터미널을 뒤에 붙여 둔다.
/// 탭을 바꿀 때 터미널 그리기 객체를 새로 만들면 글자 모양을 모두 다시 계산해 회사 PC에서 100ms 넘게 걸렸다
/// (2026-12-18 진단, orca와 같은 방식). 숨은 것은 그리지 않고 포커스·애니메이션도 막는다([TerminalPane.hidden]).
class _WarmTabs extends StatefulWidget {
  const _WarmTabs({
    required this.controller,
    required this.tabs,
    required this.session,
    required this.active,
    required this.split,
  });
  final BoardController controller;
  final List<Session> tabs;
  final Session? session;
  final bool active;
  final bool split;

  @override
  State<_WarmTabs> createState() => _WarmTabsState();
}

class _WarmTabsState extends State<_WarmTabs> {
  /// 이 칸에서 본 탭 key, 뒤가 최근.
  final _recent = <String>[];

  /// 숨은 탭의 위젯. 같은 인스턴스를 넘겨 칸이 다시 빌드돼도 숨은 탭은 다시 빌드하지 않는다.
  final _parked = <String, Widget>{};

  /// 붙여 둘 수([TerminalKeep.capacityChanged])와 숨은 시간이 다 된 탭([TerminalKeep.expired]).
  /// 숨은 시간은 [TerminalKeep]이 잰다: 크게 보기를 떠나 이 칸이 사라져도 이어서 잰다.
  Listenable? _keepChanged;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _listenCapacity();
  }

  @override
  void didUpdateWidget(_WarmTabs old) {
    super.didUpdateWidget(old);
    _listenCapacity();
  }

  TerminalKeep? _keep;

  void _listenCapacity() {
    final keep = TerminalKeep.of(widget.controller.pty);
    if (identical(keep, _keep)) return;
    _keepChanged?.removeListener(_capacityChanged);
    _keep = keep;
    _keepChanged = Listenable.merge([keep.capacityChanged, keep.expired])..addListener(_capacityChanged);
  }

  void _capacityChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _keepChanged?.removeListener(_capacityChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final current = widget.session;
    final byKey = {for (final t in widget.tabs) t.key: t};
    final keep = TerminalKeep.of(c.pty);
    _recent.removeWhere((k) => byKey[k] == null);
    // 다른 프로젝트나 대시보드에서 돌아왔다: 선반에 있던 이 칸의 탭을 이어서 붙여 둔다.
    _recent.insertAll(0, [
      for (final k in keep.handoff)
        if (byKey.containsKey(k) && !_recent.contains(k)) k,
    ]);
    if (current != null && _warmable(c, current)) {
      _recent
        ..remove(current.key)
        ..add(current.key);
      keep.sawTab(current.key);
    }
    final hidden = [
      for (final k in _recent)
        if (k != current?.key && _warmable(c, byKey[k]!) && !keep.isExpired(k)) k,
    ];
    final capacity = keep.capacity;
    if (hidden.length > capacity) hidden.removeRange(0, hidden.length - capacity);
    _parked.removeWhere((k, _) => !hidden.contains(k));

    final Widget visible = switch (current) {
      null => const SizedBox.expand(),
      final s when c.isSleeping(s.key) => _SleepingPane(controller: c, sessionKey: s.key),
      final s => FocusView(controller: c, session: s, autofocus: widget.active, compact: widget.split),
    };
    // 붙여 둔 탭이 없어도 늘 같은 Stack 아래에 둔다. 부모가 바뀌면 터미널이 새로 만들어진다.
    return Stack(
      fit: StackFit.expand,
      children: [
        for (final k in hidden)
          _warmSlot(
            c,
            k,
            show: false,
            child: _parked[k] ??= FocusView(
              controller: c,
              session: byKey[k]!,
              autofocus: false,
              compact: widget.split,
              hidden: true,
            ),
          ),
        if (current != null && _warmable(c, current))
          _warmSlot(c, current.key, show: true, child: visible)
        else
          KeyedSubtree(key: const ValueKey('warm-none'), child: visible),
      ],
    );
  }
}

/// 잠든 탭 칸 (DESIGN.md M6.3): 보이면 컨트롤러가 바로 깨운다. 그동안 한 줄, 실패하면 이유 한 줄과 [다시 시도].
class _SleepingPane extends StatelessWidget {
  const _SleepingPane({required this.controller, required this.sessionKey});
  final BoardController controller;
  final String sessionKey;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final error = controller.wakeError(sessionKey);
    return Center(
      key: ValueKey('sleeping-pane-$sessionKey'),
      child: Padding(
        padding: const EdgeInsets.all(S.s4),
        child: error == null
            ? Text(L.sleepingWaking, style: F.text(size: 12.5, color: p.muted))
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(error, textAlign: TextAlign.center, style: F.text(size: 12.5, color: p.bad)),
                  const SizedBox(height: S.s2),
                  PwButton(
                    key: ValueKey('sleeping-retry-$sessionKey'),
                    label: L.retry,
                    icon: Icons.refresh,
                    onPressed: () => controller.retryWake(sessionKey),
                  ),
                ],
              ),
      ),
    );
  }
}

/// 끝났는데 안 본 칸의 테두리 (2026-12-12). 터미널 위에 겹쳐 그려 크기는 그대로다.
/// 움직이지 않는 2px 선이다. 끝남은 조용히 알린다(orca, 2026-12-20 숨쉬기 뺌).
class _DoneRing extends StatelessWidget {
  const _DoneRing({required this.ringKey, required this.on, required this.child});

  /// 테두리에 붙는 키. 이 위젯에 키를 바꿔 달면 칸 안(터미널)을 통째로 다시 만들어서 테두리 쪽에 단다.
  final Key ringKey;
  final bool on;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // 늘 같은 Stack: 테두리만 붙였다 뗀다(칸 안을 다시 만들지 않는다).
    return Stack(
      fit: StackFit.passthrough,
      children: [
        child,
        if (on)
          Positioned.fill(
            key: ringKey,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(color: context.pal.ready, width: 2),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 칸 사이 경계선. 보이는 선은 1px, 잡는 곳은 양쪽 칸 위로 4px씩 더. 올리거나 끄는 동안 accent 2px 선과 크기 조절 커서.
class SplitDivider extends StatefulWidget {
  const SplitDivider({super.key, required this.axis, required this.onDrag});

  /// 나란히 놓인 방향. horizontal이면 세로 경계선(좌우로 끈다).
  final Axis axis;
  final ValueChanged<double> onDrag;

  @override
  State<SplitDivider> createState() => _SplitDividerState();
}

class _SplitDividerState extends State<SplitDivider> {
  bool _hover = false;
  bool _drag = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final horizontal = widget.axis == Axis.horizontal;
    final hot = _hover || _drag;
    void start(DragStartDetails _) => setState(() => _drag = true);
    void end(DragEndDetails _) => setState(() => _drag = false);
    void cancel() => setState(() => _drag = false);
    return MouseRegion(
      cursor: horizontal ? SystemMouseCursors.resizeColumn : SystemMouseCursors.resizeRow,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: horizontal ? start : null,
        onHorizontalDragUpdate: horizontal ? (d) => widget.onDrag(d.delta.dx) : null,
        onHorizontalDragEnd: horizontal ? end : null,
        onHorizontalDragCancel: horizontal ? cancel : null,
        onVerticalDragStart: horizontal ? null : start,
        onVerticalDragUpdate: horizontal ? null : (d) => widget.onDrag(d.delta.dy),
        onVerticalDragEnd: horizontal ? null : end,
        onVerticalDragCancel: horizontal ? null : cancel,
        // 잡는 곳은 선 양쪽으로 [_dividerGrip]씩 칸 위에 겹친다. 보이는 선은 1px, 잡으면 강조색 2px.
        child: SizedBox(
          width: horizontal ? _dividerSize + 2 * _dividerGrip : null,
          height: horizontal ? null : _dividerSize + 2 * _dividerGrip,
          // 무한대로 애니메이션하면 "Cannot interpolate between finite constraints and unbounded constraints"로
          // 오류가 나서, 실제 길이(LayoutBuilder)를 쓴다.
          child: LayoutBuilder(
            builder: (context, box) {
              final full = horizontal ? box.maxHeight : box.maxWidth;
              final long = full.isFinite ? full : 0.0;
              final thick = hot ? 2.0 : _dividerSize;
              return Center(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  width: horizontal ? thick : long,
                  height: horizontal ? long : thick,
                  color: hot ? p.accent : p.line,
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 테스트용: 크게 보기 화면이 들고 있는 칸 GlobalKey 수.
@visibleForTesting
({int paneKeys}) debugFocusScreenCaches(State<FocusScreen> s) => (paneKeys: s is _FocusScreenState ? s._paneKeys.length : 0);

/// 탭 줄 [+] 옆 [v] 메뉴의 동작: 새 worktree로 고른 새 세션 창, 이전 대화 열기 (2026-12-08).
typedef NewTabMenu = ({VoidCallback worktree, VoidCallback past});

/// [+]는 메인 폴더에서 바로 시작한다. 그 밖의 시작 방법은 바로 옆 [v]에 둔다.
/// [v]: 새 worktree로·이전 대화 열기. 칸 탭 줄과 빈 프로젝트 머리 줄이 쓴다.
class NewTabMenuButton extends StatelessWidget {
  const NewTabMenuButton({super.key, required this.buttonKey, required this.menu});
  final Key buttonKey;
  final NewTabMenu menu;

  @override
  Widget build(BuildContext context) => MenuAnchor(
    style: pwMenuStyle(context),
    menuChildren: [
      MenuItemButton(
        style: pwMenuItemStyle(context),
        leadingIcon: const Icon(Icons.call_split, size: 15),
        onPressed: menu.worktree,
        child: Text(L.tabNewWorktree),
      ),
      MenuItemButton(
        style: pwMenuItemStyle(context),
        leadingIcon: const Icon(Icons.history, size: 15),
        onPressed: menu.past,
        child: Text(L.projectsPastConversationMenu),
      ),
    ],
    builder: (context, controller, _) => PwIconButton(
      key: buttonKey,
      icon: Icons.keyboard_arrow_down_rounded,
      tooltip: L.tabNewMenu,
      onPressed: () => controller.isOpen ? controller.close() : controller.open(),
    ),
  );
}
