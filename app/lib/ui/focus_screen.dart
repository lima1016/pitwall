// 크게 보기 본문: 같은 프로젝트 탭 줄, 제자리 분할 (DESIGN.md 8.1 "크게 보기 이동", "분할 화면").
//
// 한 칸일 때는 보통 크게 보기와 같고, 탭 오른쪽 클릭 메뉴나 탭 끌기로 그 자리에서 칸이 나뉜다(화면 전환 없음).
// 칸 위젯은 GlobalKey로 옮겨 붙여 터미널이 끊기지 않는다. 활성 칸 세션이 컨트롤러의 "지금 세션"이다.
// 칸 배치(SplitLayout)는 BoardController.split에 있다. 대시보드로 가서 이 화면이 사라져도 배치는 남는다.
// 칸 [닫기]는 칸만 닫고 세션은 건드리지 않는다. 권한 응답은 칸 안 버튼을 눌렀을 때만 보낸다.
// 앱 자체 단축키는 두지 않는다. 키는 모두 Claude Code(터미널)로 간다 (13장 2026-12-01).

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart' show GestureDisposition, GestureMultiDragStartCallback, MultiDragGestureRecognizer, MultiDragPointerState;
import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/split_layout.dart';
import '../theme/tokens.dart';
import 'board_view.dart' show FocusView;
import 'common.dart';
import 'context_chip.dart';
import 'dashboard.dart' show ResumeChip;
import 'dialog_kit.dart' show InlineError;
import 'focus_footer.dart';
import 'new_session_dialog.dart';
import 'right_panel.dart';
import 'session_card.dart' show promptSnippet;
import 'stop_confirm.dart';

/// owned 세션은 첫 hook에서 `session.removed`와 `session.upserted`가 따로 온다 (DESIGN.md 4.5).
/// 이만큼 기다려도 같은 tag가 다시 오지 않으면 지워진 것으로 본다.
const ownedSwapGrace = Duration(milliseconds: 1500);

/// 칸 최소 크기 (논리 픽셀). 터미널이 읽을 수 없을 만큼 작아지지 않게 한다.
const paneMinWidth = 240.0;
const paneMinHeight = 140.0;

const _dividerSize = 8.0;

class FocusScreen extends StatefulWidget {
  const FocusScreen({super.key, required this.controller, required this.session});
  final BoardController controller;

  /// 지금 세션 (`controller.focused`).
  final Session session;

  @override
  State<FocusScreen> createState() => _FocusScreenState();
}

class _FocusScreenState extends State<FocusScreen> {
  /// 칸 배치는 컨트롤러가 갖는다 (화면 이동 상태와 하나, DESIGN.md 8.1). 이 화면은 듣기만 한다.
  SplitLayout? _bound;
  final _paneKeys = <int, GlobalKey>{};

  /// 칸 세션의 마지막 모습. owned 세션의 id 교체 틈에 대신 보여 준다.
  final _lastSeen = <String, Session>{};
  final _graceTimers = <String, Timer>{};
  final _focusSink = FocusNode(debugLabel: 'focus-sink');

  /// 마지막으로 본 활성 칸과 그 세션. 바뀌면 키 포커스를 다시 맞춘다.
  (int, String?)? _lastActive;
  bool _syncing = false;

  BoardController get c => widget.controller;

  /// 이 화면은 크게 보기(`focused != null`) 중에만 있고, 그동안 컨트롤러에는 늘 배치가 있다.
  SplitLayout get _layout => c.split!;

  @override
  void initState() {
    super.initState();
    final s = widget.session;
    _lastSeen[s.key] = s;
    for (final id in _layout.paneIds) {
      final key = _layout.keyOf(id);
      final seen = key == null ? null : c.board.byKey(key);
      if (seen != null) _lastSeen[key!] = seen;
    }
    _bind();
    _lastActive = _activeNow();
    // 활동 글자만 바뀐 갱신은 세션을 지우거나 칸을 바꾸지 않는다: content만 듣는다 (DESIGN.md M6.7).
    c.content.addListener(_sync);
  }

  @override
  void didUpdateWidget(FocusScreen old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.content.removeListener(_sync);
      widget.controller.content.addListener(_sync);
      _bind();
    }
  }

  @override
  void dispose() {
    c.content.removeListener(_sync);
    _bound?.removeListener(_relayout);
    for (final t in _graceTimers.values) {
      t.cancel();
    }
    _focusSink.dispose();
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

  (int, String?) _activeNow() => (_layout.activeId, _layout.keyOf(_layout.activeId));

  void _relayout() {
    if (!mounted) return;
    _prune();
    setState(() {});
    // 활성 칸이 바뀌었으면(누름, 고름, 탭, 알림, 칸 닫기) 키를 그 칸에 맞춘다.
    final now = _activeNow();
    if (now != _lastActive) {
      _lastActive = now;
      _sinkFocusUnlessTerminal();
    }
  }

  // ---- 컨트롤러와 맞추기 ----

  void _sync() {
    if (_syncing || !mounted) return;
    _syncing = true;
    try {
      final swapped = _bind();
      _syncNow();
      // 배치가 바뀌면 새 배치는 아직 알린 적이 없다: 칸 정리·키 포커스를 여기서 맞춘다 (분할은 프로젝트마다).
      if (swapped && c.split != null) _relayout();
    } finally {
      _syncing = false;
    }
  }

  /// 닫힌 칸의 GlobalKey와 칸에 없는 세션의 마지막 모습을 버린다. 칸은 컨트롤러 쪽(지우기·탭 닫기)에서도
  /// 닫히므로 이 화면의 [_closePane]만으로는 다 지워지지 않는다 (오래 켜 두어도 쌓이지 않게, DESIGN.md M6.7).
  void _prune() {
    final layout = c.split;
    if (layout == null) return;
    final ids = layout.paneIds.toSet();
    _paneKeys.removeWhere((id, _) => !ids.contains(id));
    final keys = {for (final id in ids) ?layout.keyOf(id)};
    _lastSeen.removeWhere((key, _) => !keys.contains(key));
  }

  void _syncNow() {
    final layout = c.split;
    if (layout == null) return; // 크게 보기를 닫았다. 이 화면이 곧 사라진다.
    _prune();
    final board = c.board;
    if (c.focused == null) {
      // 지금 세션(observed)이 목록에서 사라졌다. 분할 중이면 그 칸만 닫고 남은 칸으로, 한 칸이면 보드로.
      final key = c.focusKey;
      if (key != null && board.byKey(key) == null) _closeKey(key);
      return;
    }
    for (final id in layout.paneIds) {
      final key = _layout.keyOf(id);
      if (key == null) continue;
      final s = board.byKey(key);
      if (s != null) {
        _lastSeen[key] = s;
        _graceTimers.remove(key)?.cancel();
        continue;
      }
      final seen = _lastSeen[key];
      if (seen != null && seen.isOwned && !c.isDismissing(seen)) {
        _graceTimers[key] ??= Timer(ownedSwapGrace, () {
          _graceTimers.remove(key);
          if (mounted && c.board.byKey(key) == null) _closeKey(key);
        });
      } else {
        _closeKey(key);
      }
    }
  }

  /// 칸에 보여 줄 세션. owned는 id 교체 틈에 마지막 모습을 쓴다.
  Session? _sessionOf(String key) {
    final f = c.focused;
    if (f != null && f.key == key) return f;
    final s = c.board.byKey(key);
    if (s != null) return s;
    final seen = _lastSeen[key];
    return seen != null && seen.isOwned && _graceTimers.containsKey(key) ? seen : null;
  }

  /// 지워진 세션의 칸을 닫는다. 한 칸뿐이면 보드로 돌아간다.
  void _closeKey(String key) {
    _graceTimers.remove(key)?.cancel();
    final id = _layout.paneOf(key);
    if (id != null) _closePane(id);
  }

  /// 칸 [닫기], 지워진 세션. 남은 칸으로 지금 세션을 옮기는 규칙은 컨트롤러 한 곳에 있다.
  void _closePane(int id) {
    final key = _layout.keyOf(id);
    _paneKeys.remove(id);
    c.closePane(id, sessionOf: _sessionOf);
    if (key != null) _lastSeen.remove(key);
  }

  /// 활성 칸에 입력을 받는 터미널이 없으면(고르기, observed, 끝남, 끊김) 포커스를 터미널 밖으로 옮긴다.
  /// 그래야 키가 활성이 아닌 칸 터미널로 가지 않는다. 터미널이 있으면 그 칸 터미널이 스스로 잡는다.
  void _sinkFocusUnlessTerminal() {
    final key = _layout.keyOf(_layout.activeId);
    final s = key == null ? null : _sessionOf(key);
    final liveTerminal = s != null && s.isOwned && !s.status.isFinished && c.status == ConnectionStatus.open;
    if (!liveTerminal) _focusSink.requestFocus();
  }

  // ---- 사용자 동작 ----

  /// 탭, 답한 뒤 칩: 그 세션을 보여 준다 (카드·알림과 같은 `openSession` 규칙).
  void _select(Session s) => c.openSession(s);

  void _activate(int id) {
    if (_layout.activeId == id) return;
    final key = _layout.keyOf(id);
    final s = key == null ? null : _sessionOf(key);
    if (s != null) {
      c.openInPane(id, s);
    } else {
      _layout.activate(id); // 고르기 칸: 지금 세션은 그대로.
    }
  }

  void _pick(int id, Session s) {
    _lastSeen[s.key] = s;
    c.openInPane(id, s);
  }

  void _split(Axis axis) => _layout.split(axis);

  // ---- 화면 ----

  @override
  Widget build(BuildContext context) {
    final split = _layout.isSplit;
    final current = widget.session;
    final open = {
      for (final id in _layout.paneIds) ?_layout.keyOf(id),
    };
    final main = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _FocusTabs(
            sessions: c.focusTabs(current),
            controller: c,
            current: current.key,
            open: open,
            canSplit: _layout.canSplit,
            onSelect: _select,
            onClose: (s) => closeFocusTab(context, c, s),
            onSplit: _split,
            onNew: switch (_projectOf(current)) {
              final pr? => () => c.quickStart(pr),
              null => null,
            },
            starting: current.projectId != null && c.isQuickStarting(current.projectId!),
            unseen: c.isUnseenDone,
            afterAnswer: switch (c.afterAnswer) {
              (:final session, :final next) => ResumeChip(
                key: const ValueKey('after-answer-chip'),
                name: session.name,
                label: next ? L.afterAnswerNext(session.name) : L.afterAnswerBack(session.name),
                icon: next ? Icons.arrow_forward : Icons.arrow_back,
                onTap: () => _select(session),
              ),
              null => null,
            },
          ),
          Expanded(
            child: Padding(
              padding: EdgeInsets.all(split ? S.s2 : 0),
              child: _node(_layout.root, open),
            ),
          ),
          // 아래 세션 정보 줄 (DESIGN.md 8.1 "M6.0 UI 개편" 크게 보기). 분할 중이면 활성 칸 세션.
          FocusFooter(session: current, controller: c),
        ],
      );
    return Focus(
      focusNode: _focusSink,
      autofocus: true,
      // 오른쪽 worktree 패널 (DESIGN.md 8.1 "분할 화면" 2026-12-01 오른쪽 패널).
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
          if (opened && wide) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [Expanded(child: main), panel],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Stack(
                  children: [
                    Positioned.fill(child: main),
                    // 좁은 창에서 펴면 칸 위에 겹친다 (칸 크기를 줄이지 않는다).
                    // 그림자는 쓰지 않는다(8.1 테마 토큰). 겹친 층은 왼쪽 lineStrong 선으로 나눈다.
                    if (opened)
                      Positioned(
                        top: 0,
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

  ProjectSummary? _projectOf(Session s) {
    final id = s.projectId;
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

  Widget _node(SplitNode n, Set<String> open) => switch (n) {
    SplitLeaf(:final id) => _pane(id, open),
    SplitBranch() => _branch(n, open),
  };

  Widget _branch(SplitBranch b, Set<String> open) => LayoutBuilder(
    builder: (context, box) {
      final horizontal = b.axis == Axis.horizontal;
      final total = (horizontal ? box.maxWidth : box.maxHeight) - _dividerSize;
      final min = horizontal ? paneMinWidth : paneMinHeight;
      final first = total * clampRatio(b.ratio, total, min);
      return Flex(
        direction: b.axis,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(width: horizontal ? first : null, height: horizontal ? null : first, child: _node(b.first, open)),
          SplitDivider(
            axis: b.axis,
            onDrag: (delta) => _layout.setRatio(b, clampRatio(clampRatio(b.ratio, total, min) + delta / total, total, min)),
          ),
          Expanded(child: _node(b.second, open)),
        ],
      );
    },
  );

  Widget _pane(int id, Set<String> open) {
    final key = _layout.keyOf(id);
    final projectId = _layout.projectOf(id);
    return _PaneDropTarget(
      paneId: id,
      canSplit: _layout.canSplit,
      sessionKey: key,
      onDrop: (s, edge) => c.dropTab(id, s, edge),
      child: _paneView(id, key, projectId, open),
    );
  }

  Widget _paneView(int id, String? key, String? projectId, Set<String> open) {
    return SplitPaneView(
      key: _paneKeys.putIfAbsent(id, GlobalKey.new),
      controller: c,
      paneId: id,
      sessionKey: key,
      session: key == null ? null : _sessionOf(key),
      active: id == _layout.activeId,
      split: _layout.isSplit,
      candidates: key == null ? [for (final s in c.board.sessions) if (s.projectId == projectId) s] : const [],
      projectId: projectId,
      open: open,
      onActivate: () => _activate(id),
      onClose: () => _closePane(id),
      onPick: (s) => _pick(id, s),
    );
  }
}

/// 크게 보기 탭 줄: 같은 프로젝트 세션 탭과 끝의 [+]. 프로젝트 라벨은 두지 않는다(사이드바와 겹친다).
/// 나누기는 탭 오른쪽 클릭 메뉴에 있다 (DESIGN.md 8.1, 13장 2026-12-01).
class _FocusTabs extends StatelessWidget {
  const _FocusTabs({
    required this.sessions,
    this.controller,
    required this.current,
    required this.open,
    required this.canSplit,
    required this.onSelect,
    required this.onClose,
    required this.onSplit,
    required this.onNew,
    required this.starting,
    this.afterAnswer,
    this.unseen = _never,
  });
  final List<Session> sessions;
  final BoardController? controller;

  /// 끝났는데 아직 열어 보지 않은 세션 (탭 이름 뒤 점).
  final bool Function(Session s) unseen;
  static bool _never(Session _) => false;
  final String current;
  final Set<String> open;
  final bool canSplit;
  final ValueChanged<Session> onSelect;
  final ValueChanged<Session> onClose;
  final ValueChanged<Axis> onSplit;

  /// 탭 끝 [+]. 시작할 프로젝트가 없으면(미분류) null.
  final VoidCallback? onNew;

  /// 그 프로젝트를 보내는 중이면 [+]를 잠깐 끈다.
  final bool starting;

  /// 권한에 답한 뒤 "다음 대기 / 이전 세션" 칩. 탭 줄 오른쪽 끝.
  final Widget? afterAnswer;

  /// 탭을 끌어 칸에 놓으면 나누기·바꾸기 (DESIGN.md 8.1 "탭 끌어다 나누기"). 탭 위젯은 그대로 감싸기만 한다.
  /// 피드백 왼쪽 위가 포인터라서, 놓는 칸이 `details.offset`을 포인터 위치로 쓴다.
  Widget _draggable(Session s, Widget tab) => _SlopDraggable<Session>(
    data: s,
    dragAnchorStrategy: pointerDragAnchorStrategy,
    feedback: _DragChip(name: s.name),
    childWhenDragging: Opacity(opacity: 0.4, child: tab),
    child: tab,
  );

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      height: 41,
      padding: const EdgeInsets.symmetric(horizontal: S.s3),
      decoration: BoxDecoration(
        color: p.panel,
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final s in sessions)
                    Padding(
                      padding: const EdgeInsets.only(right: S.s1),
                      child: _draggable(
                        s,
                        _Tab(
                          session: s,
                          controller: controller,
                          unseen: unseen(s),
                          current: s.key == current,
                          open: open.contains(s.key),
                          canSplit: canSplit,
                          onTap: () => onSelect(s),
                          onClose: () => onClose(s),
                          onSplit: onSplit,
                        ),
                      ),
                    ),
                  // [+]: 지금 프로젝트에서 새 worktree로 바로 시작 (사이드바 [▶]와 같은 결). 미분류면 없다.
                  if (onNew case final start?)
                    PwIconButton(
                      key: const ValueKey('focus-tab-new'),
                      icon: Icons.add,
                      tooltip: L.focusNewTab,
                      onPressed: starting ? null : start,
                    ),
                ],
              ),
            ),
          ),
          if (afterAnswer case final chip?) ...[
            const SizedBox(width: S.s2),
            Flexible(flex: 0, child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 260), child: chip)),
          ],
        ],
      ),
    );
  }
}

/// 이만큼 움직여야 탭 끌기가 시작된다. `Draggable` 기본(마우스 1px)이면 살짝 흔들린 클릭이 끌기로 바뀌어
/// 탭 전환·×가 먹지 않는다. 탭 인식(`kTouchSlop` 18px)보다 작아 끌기를 먼저 알아챈다.
const _tabDragSlop = 6.0;

/// [_tabDragSlop]만큼 움직여야 시작하는 [Draggable].
class _SlopDraggable<T extends Object> extends Draggable<T> {
  const _SlopDraggable({
    required super.child,
    required super.feedback,
    super.data,
    super.childWhenDragging,
    super.dragAnchorStrategy,
  });

  @override
  MultiDragGestureRecognizer createRecognizer(GestureMultiDragStartCallback onStart) =>
      _SlopDragRecognizer(allowedButtonsFilter: allowedButtonsFilter)..onStart = onStart;
}

class _SlopDragRecognizer extends MultiDragGestureRecognizer {
  _SlopDragRecognizer({super.allowedButtonsFilter}) : super(debugOwner: null);

  @override
  MultiDragPointerState createNewPointerState(PointerDownEvent event) =>
      _SlopPointerState(event.position, event.kind, gestureSettings);

  @override
  String get debugDescription => 'tab drag';
}

class _SlopPointerState extends MultiDragPointerState {
  _SlopPointerState(super.initialPosition, super.kind, super.gestureSettings);

  @override
  void checkForResolutionAfterMove() {
    if (pendingDelta!.distance > _tabDragSlop) resolve(GestureDisposition.accepted);
  }

  @override
  void accepted(GestureMultiDragStartCallback starter) => starter(initialPosition);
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

/// 놓을 자리: 칸 폭·높이의 이만큼이 가장자리다.
const _dropEdgeFraction = 0.25;

/// 칸 안 위치 → 놓을 자리. 나눌 수 없으면 늘 가운데.
DropEdge dropEdgeAt(Offset local, Size size, {required bool canSplit}) {
  if (!canSplit || size.isEmpty) return DropEdge.center;
  final fx = local.dx / size.width, fy = local.dy / size.height;
  final near = <DropEdge, double>{
    if (fx < _dropEdgeFraction) DropEdge.left: fx,
    if (fx > 1 - _dropEdgeFraction) DropEdge.right: 1 - fx,
    if (fy < _dropEdgeFraction) DropEdge.top: fy,
    if (fy > 1 - _dropEdgeFraction) DropEdge.bottom: 1 - fy,
  };
  if (near.isEmpty) return DropEdge.center;
  return near.entries.reduce((a, b) => a.value <= b.value ? a : b).key;
}

/// 칸 하나를 탭 놓기 대상으로 만든다. 끄는 동안만 놓일 자리를 반투명하게 보인다.
class _PaneDropTarget extends StatefulWidget {
  const _PaneDropTarget({
    required this.paneId,
    required this.canSplit,
    required this.sessionKey,
    required this.onDrop,
    required this.child,
  });
  final int paneId;
  final bool canSplit;

  /// 이 칸의 세션. 그 세션을 이 칸에 놓으면 아무 일도 없으므로 받지 않는다(자리 표시도 없다).
  final String? sessionKey;
  final void Function(Session s, DropEdge edge) onDrop;
  final Widget child;

  @override
  State<_PaneDropTarget> createState() => _PaneDropTargetState();
}

class _PaneDropTargetState extends State<_PaneDropTarget> {
  DropEdge? _hover;

  DropEdge? _edgeOf(Offset global) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    return dropEdgeAt(box.globalToLocal(global), box.size, canSplit: widget.canSplit);
  }

  void _set(DropEdge? e) {
    if (_hover != e) setState(() => _hover = e);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return DragTarget<Session>(
      key: ValueKey('pane-drop-${widget.paneId}'),
      onWillAcceptWithDetails: (d) => d.data.key != widget.sessionKey,
      // onMove는 받지 않는 끌기에도 불린다.
      onMove: (d) => _set(d.data.key == widget.sessionKey ? null : _edgeOf(d.offset)),
      onLeave: (_) => _set(null),
      onAcceptWithDetails: (d) {
        final edge = _edgeOf(d.offset);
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

/// 탭 닫기 (DESIGN.md 8.1 "M6.0 UI 개편" 크게 보기 "탭 닫기"). 탭 ×와 가운데 버튼이 부르는 한 곳.
/// owned 살아 있음 = 기존 중지 확인창을 거쳐야만 중지(취소하면 탭도 그대로), 끝남 = 보드에서 지우기,
/// observed = 탭만 닫기. 권한 응답은 보내지 않는다.
Future<void> closeFocusTab(BuildContext context, BoardController c, Session s) async {
  if (s.canStop) {
    if (c.isStopping(s)) return;
    if (!await confirmStopSession(context, c, s)) return;
    // stop이 실패했으면(오류 배너) 탭을 남겨 다시 시도할 수 있게 한다.
    if (c.actionError == null) c.leaveTab(s.key);
    return;
  }
  if (s.status.isFinished) {
    c.leaveTab(s.key);
    await c.dismissSession(s);
    return;
  }
  c.hideTab(s.key);
}

/// 탭 × 툴팁: 닫으면 무슨 일이 생기는지 말한다.
String _closeTip(Session s) => s.canStop ? L.sessionStop : (s.status.isFinished ? L.tabCloseDismiss : L.tabClose);

class _Tab extends StatefulWidget {
  const _Tab({
    required this.session,
    this.controller,
    this.unseen = false,
    required this.current,
    required this.open,
    required this.canSplit,
    required this.onTap,
    required this.onClose,
    required this.onSplit,
  });
  final Session session;

  /// 있으면 컨텍스트 칩이 사용률만 바뀐 갱신에도 다시 그린다.
  final BoardController? controller;
  final bool current;

  /// 끝났는데 아직 열어 보지 않았다.
  final bool unseen;

  /// 분할 칸 어딘가에 열려 있다.
  final bool open;
  final bool canSplit;
  final VoidCallback onTap;

  /// × 또는 가운데(휠) 버튼, 오른쪽 클릭 메뉴의 닫기.
  final VoidCallback onClose;
  final ValueChanged<Axis> onSplit;

  @override
  State<_Tab> createState() => _TabState();
}

class _TabState extends State<_Tab> {
  bool _hover = false;
  final _menu = MenuController();

  /// 오른쪽 클릭 메뉴: 나누기 둘 / 경로 복사 / 그 탭 닫기.
  List<Widget> _menuItems(BuildContext context) {
    final p = context.pal;
    final s = widget.session;
    final can = widget.canSplit;
    return [
      MenuItemButton(
        style: pwMenuItemStyle(context),
        leadingIcon: const Icon(Icons.vertical_split_outlined, size: 15),
        onPressed: can ? () => widget.onSplit(Axis.horizontal) : null,
        child: Text(L.splitRight),
      ),
      MenuItemButton(
        style: pwMenuItemStyle(context),
        leadingIcon: const Icon(Icons.horizontal_split_outlined, size: 15),
        onPressed: can ? () => widget.onSplit(Axis.vertical) : null,
        child: Text(L.splitDown),
      ),
      if (!can)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240),
            child: Text(L.splitMax, style: F.text(size: 11.5, color: p.muted)),
          ),
        ),
      const Divider(height: 9),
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
        child: Text(_closeTip(s)),
      ),
    ];
  }

  /// × 누르는 자리. 아이콘(14)보다 넉넉하게 잡아 작은 표적을 놓치지 않게 한다 (2026-12-01).
  static const closeSize = 22.0;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = widget.session;
    final current = widget.current;
    final open = widget.open;
    final waiting = s.status.isWaiting;
    // 다른 탭의 ×는 자리만 차지한다(올렸을 때 탭 폭이 흔들리지 않게).
    final close = current || _hover
        ? Tooltip(
            message: _closeTip(s),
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
    // 마지막 지시는 탭에 늘 보이지 않고 툴팁에만 둔다 (2026-12-01 사용자 요청, DESIGN.md 8.1 "세션 구별").
    final prompt = promptSnippet(s.lastPrompt);
    final tab = Tooltip(
      message: [s.name, ?prompt, L.status(s.status)].join('\n'),
      waitDuration: const Duration(milliseconds: 600),
      child: Semantics(
        button: true,
        selected: current,
        label: '${s.name}, ${L.status(s.status)}',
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
              // 작업 중이면 보드 카드처럼 도는 고리(공유 시계라 탭이 많아도 가볍다). 끝난 상태는 체크·오류·정지 모양
              // (색만으로 구분하지 않는다).
              if (s.status == Status.working)
                SizedBox.square(
                  key: ValueKey('focus-tab-spinner-${s.key}'),
                  dimension: 12,
                  child: Center(child: RunSpinner(color: p.run, size: 10)),
                )
              else
                StatusGlyph(s.status, size: 12),
              const SizedBox(width: S.s1 + 2),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 220),
                child: Text(
                  s.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(
                    size: 12.5,
                    weight: current ? 590 : 510,
                    color: current ? p.fg : (open ? p.fg2 : p.muted),
                  ),
                ),
              ),
              if (widget.unseen) ...[
                const SizedBox(width: S.s1 + 1),
                UnseenDot(key: ValueKey('unseen-tab-${s.key}')),
              ],
              if (s.contextPercent != null) ...[
                const SizedBox(width: S.s1 + 1),
                ContextChip(session: s, controller: widget.controller),
              ],
              // 대기 상태는 색만으로 구분하지 않게 라벨도 붙인다.
              if (waiting) ...[
                const SizedBox(width: S.s1 + 2),
                Text(L.status(s.status), style: F.text(size: 11, weight: 590, color: p.hot)),
              ],
              const SizedBox(width: S.s1),
              close,
            ],
          ),
        ),
      ),
    );
    // 가운데(휠) 버튼 = ×, 오른쪽 버튼 = 메뉴. 왼쪽 버튼 누르기는 그대로 그 세션 보기.
    return MenuAnchor(
      controller: _menu,
      style: pwMenuStyle(context),
      menuChildren: _menuItems(context),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTertiaryTapUp: (_) => widget.onClose(),
          onSecondaryTapUp: (d) => _menu.open(position: d.localPosition),
          child: tab,
        ),
      ),
    );
  }
}

/// 분할 칸 하나. 한 칸일 때는 테두리·머리줄 없이 보통 크게 보기와 같다.
/// 칸 아무 곳이나 누르면 활성. 위젯 구조는 한 칸/여러 칸에서 같게 두어 터미널 상태가 이어진다.
class SplitPaneView extends StatelessWidget {
  const SplitPaneView({
    super.key,
    required this.controller,
    required this.paneId,
    required this.sessionKey,
    required this.session,
    required this.active,
    required this.split,
    required this.candidates,
    this.projectId,
    required this.open,
    required this.onActivate,
    required this.onClose,
    required this.onPick,
  });

  final BoardController controller;
  final int paneId;

  /// null이면 고르기 칸.
  final String? sessionKey;
  final Session? session;
  final bool active;
  final bool split;

  /// 고르기 칸 목록 (같은 프로젝트 세션).
  final List<Session> candidates;

  /// 고르기 칸의 프로젝트 (새 세션을 시작할 곳). 미분류면 null.
  final String? projectId;

  /// 칸에 열린 세션 key.
  final Set<String> open;
  final VoidCallback onActivate;
  final VoidCallback onClose;
  final ValueChanged<Session> onPick;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = session;
    final Widget body;
    if (s != null) {
      body = FocusView(
        controller: controller,
        session: s,
        autofocus: active,
        compact: split,
      );
    } else if (sessionKey == null) {
      body = _PanePicker(
        controller: controller,
        paneId: paneId,
        projectId: projectId,
        candidates: candidates,
        open: open,
        onPick: onPick,
      );
    } else {
      body = const SizedBox.shrink();
    }
    final radius = BorderRadius.circular(split ? R.md : 0);
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => onActivate(),
      child: ClipRRect(
        borderRadius: radius,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: radius,
            border: split ? Border.all(color: active ? p.accent.withValues(alpha: 0.7) : p.line) : null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (split) _PaneHeader(controller: controller, session: s, active: active, onClose: onClose),
              Expanded(key: const ValueKey('pane-body'), child: body),
            ],
          ),
        ),
      ),
    );
  }
}

class _PaneHeader extends StatelessWidget {
  const _PaneHeader({required this.controller, required this.session, required this.active, required this.onClose});
  final BoardController controller;
  final Session? session;
  final bool active;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = session;
    final stopping = s != null && controller.isStopping(s);
    return Container(
      height: 34,
      padding: const EdgeInsets.only(left: S.s3, right: S.s1 + 2),
      decoration: BoxDecoration(
        color: active ? p.surface : p.panel,
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: Row(
        children: [
          if (s == null) ...[
            Icon(Icons.list_alt_outlined, size: 14, color: active ? p.accent : p.muted),
            const SizedBox(width: S.s2),
            Expanded(
              child: Text(
                L.panePickTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: F.text(size: 12.5, weight: 590, color: active ? p.fg : p.fg2),
              ),
            ),
          ] else ...[
            // 좁은 칸에서는 이름과 상태 이름을 함께 말줄임한다.
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      s.name,
                      key: ValueKey('pane-title-${s.key}'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: F.text(size: 12.5, weight: active ? 590 : 510, color: active ? p.fg : p.fg2),
                    ),
                  ),
                  const SizedBox(width: S.s2),
                  Flexible(child: StatusBadge(s.status, shrink: true)),
                ],
              ),
            ),
            if (s.canStop)
              PwIconButton(
                icon: Icons.stop_circle_outlined,
                tooltip: stopping ? L.sessionStopping : L.sessionStop,
                onPressed: stopping ? null : () => confirmStopSession(context, controller, s),
              ),
          ],
          const SizedBox(width: 2),
          PwIconButton(icon: Icons.close, tooltip: L.paneClose, onPressed: onClose),
        ],
      ),
    );
  }
}

/// 새 칸: 같은 프로젝트 세션 고르기(이미 다른 칸에 열린 세션은 막는다)와 새 세션 시작.
/// 새 세션은 사이드바와 같은 컨트롤러 기능(`createSession`, 새 세션 창)을 쓰고, 만든 세션은 이 칸에 열린다.
class _PanePicker extends StatefulWidget {
  const _PanePicker({
    required this.controller,
    required this.paneId,
    required this.projectId,
    required this.candidates,
    required this.open,
    required this.onPick,
  });
  final BoardController controller;
  final int paneId;

  /// 나눈 칸 세션의 프로젝트. 미분류(null)거나 등록 해제됐으면 새 세션을 시작할 곳이 없다.
  final String? projectId;
  final List<Session> candidates;
  final Set<String> open;
  final ValueChanged<Session> onPick;

  @override
  State<_PanePicker> createState() => _PanePickerState();
}

class _PanePickerState extends State<_PanePicker> {
  bool _starting = false;
  String? _error;

  ProjectSummary? get _project {
    for (final pr in widget.controller.board.projects) {
      if (pr.id == widget.projectId) return pr;
    }
    return null;
  }

  /// [바로 시작]: 사이드바 [▶]와 같은 요청(새 worktree, 자동 브랜치, 첫 지시 없음). 누를 때만 보낸다.
  Future<void> _quickStart(ProjectSummary pr) async {
    if (_starting) return;
    setState(() {
      _starting = true;
      _error = null;
    });
    try {
      await widget.controller.createSession(widget.controller.quickRequest(pr.id), intoPane: widget.paneId);
    } on Object catch (e) {
      if (mounted) setState(() => _error = L.newFailed(widget.controller.errorText(e)));
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  void _newWorktree(ProjectSummary pr) {
    setState(() => _error = null);
    showNewSessionDialog(context, widget.controller, projectId: pr.id, intoPane: widget.paneId);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final pr = _project;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(S.s3),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(L.panePickHint, style: F.text(size: 12, color: p.muted)),
              const SizedBox(height: S.s2),
              if (widget.candidates.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: S.s3),
                  child: Text(L.panePickEmpty, style: F.text(size: 13, color: p.fg2)),
                ),
              for (final s in widget.candidates)
                Padding(
                  padding: const EdgeInsets.only(bottom: S.s1 + 2),
                  child: _PickRow(session: s, open: widget.open.contains(s.key), onPick: () => widget.onPick(s)),
                ),
              if (pr != null) ...[
                const SizedBox(height: S.s3),
                Container(height: 1, color: p.line),
                const SizedBox(height: S.s3),
                Text(L.paneStartTitle, style: F.text(size: 12, weight: 590, color: p.fg2)),
                const SizedBox(height: S.s2),
                // 칸이 버튼보다 좁으면 버튼을 줄여 그린다 (영어 라벨이 더 길 수 있다).
                Wrap(
                  spacing: S.s2,
                  runSpacing: S.s2,
                  children: [
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Tooltip(
                        message: L.paneQuickStartTip,
                        waitDuration: const Duration(milliseconds: 600),
                        child: PwButton(
                          key: const ValueKey('pane-quick-start'),
                          label: _starting ? L.newSubmitting : L.paneQuickStart,
                          icon: Icons.play_arrow_rounded,
                          onPressed: _starting ? null : () => _quickStart(pr),
                        ),
                      ),
                    ),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Tooltip(
                        message: L.paneNewWorktreeTip,
                        waitDuration: const Duration(milliseconds: 600),
                        child: PwButton(
                          key: const ValueKey('pane-new-worktree'),
                          label: L.paneNewWorktree,
                          icon: Icons.call_split,
                          kind: ButtonKind.secondary,
                          onPressed: _starting ? null : () => _newWorktree(pr),
                        ),
                      ),
                    ),
                  ],
                ),
                if (_error case final err?) ...[const SizedBox(height: S.s2), InlineError(err)],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _PickRow extends StatelessWidget {
  const _PickRow({required this.session, required this.open, required this.onPick});
  final Session session;
  final bool open;
  final VoidCallback onPick;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = session;
    return Semantics(
      button: true,
      enabled: !open,
      label: s.name,
      child: Opacity(
        opacity: open ? 0.55 : 1,
        child: HoverSurface(
          key: ValueKey('pick-${s.key}'),
          onTap: open ? null : onPick,
          radius: R.sm,
          padding: const EdgeInsets.symmetric(horizontal: S.s3 - 4, vertical: S.s2),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: F.text(size: 13, weight: 510, color: p.fg),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      s.branch ?? L.cardNoBranch,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: s.branch != null ? F.code(size: 11, color: p.muted) : F.text(size: 11, color: p.muted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: S.s2),
              Flexible(child: StatusBadge(s.status, shrink: true)),
              const SizedBox(width: S.s2),
              if (open)
                Flexible(
                  child: Text(
                    L.paneAlreadyOpen,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: F.text(size: 11, color: p.muted),
                  ),
                )
              else
                Icon(Icons.arrow_forward, size: 14, color: p.muted),
            ],
          ),
        ),
      ),
    );
  }
}

/// 칸 사이 경계선. 8px 잡기 영역, 가운데 짧은 손잡이. 올리거나 끄는 동안 전체 길이 accent 선과 크기 조절 커서.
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
        child: SizedBox(
          width: horizontal ? _dividerSize : null,
          height: horizontal ? null : _dividerSize,
          // 강조되면 경계선 전체 길이. 무한대로 애니메이션하면 "Cannot interpolate between finite constraints and
          // unbounded constraints"로 오류가 나서, 실제 길이(LayoutBuilder)를 쓴다.
          child: LayoutBuilder(
            builder: (context, box) {
              final full = horizontal ? box.maxHeight : box.maxWidth;
              final long = hot && full.isFinite ? full : 28.0;
              return Center(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  width: horizontal ? (hot ? 2 : 3) : long,
                  height: horizontal ? long : (hot ? 2 : 3),
                  decoration: BoxDecoration(
                    color: hot ? p.accent : p.line,
                    borderRadius: BorderRadius.circular(R.pill),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 테스트용: 크게 보기 화면이 들고 있는 칸 GlobalKey 수와 세션 마지막 모습 수.
@visibleForTesting
({int paneKeys, int lastSeen}) debugFocusScreenCaches(State<FocusScreen> s) =>
    s is _FocusScreenState ? (paneKeys: s._paneKeys.length, lastSeen: s._lastSeen.length) : (paneKeys: 0, lastSeen: 0);
