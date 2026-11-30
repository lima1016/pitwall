// 크게 보기 본문: 같은 프로젝트 탭 줄, Alt+←/→·j/k 이동, 제자리 분할 (DESIGN.md 8.1 "크게 보기 이동", "분할 화면").
//
// 한 칸일 때는 보통 크게 보기와 같고, [Split]을 누르면 그 자리에서 칸이 나뉜다(화면 전환 없음).
// 칸 위젯은 GlobalKey로 옮겨 붙여 터미널이 끊기지 않는다. 활성 칸 세션이 컨트롤러의 "지금 세션"이다.
// 칸 [닫기]는 칸만 닫고 세션은 건드리지 않는다. 권한 응답은 칸 안 버튼을 눌렀을 때만 보낸다.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart' show TerminalView;

import '../api/types.dart';
import '../i18n/ko.dart';
import '../state/board_controller.dart';
import '../state/focus_nav.dart';
import '../state/split_layout.dart';
import '../theme/tokens.dart';
import 'board_view.dart' show FocusView;
import 'common.dart';
import 'stop_confirm.dart';

/// owned 세션은 첫 hook에서 `session.removed`와 `session.upserted`가 따로 온다 (DESIGN.md 4.5).
/// 이만큼 기다려도 같은 tag가 다시 오지 않으면 지워진 것으로 본다.
const ownedSwapGrace = Duration(milliseconds: 1500);

/// 칸 최소 크기 (논리 픽셀). 터미널이 읽을 수 없을 만큼 작아지지 않게 한다.
const paneMinWidth = 240.0;
const paneMinHeight = 140.0;

const _dividerSize = 8.0;

enum FocusShortcut { tabNext, tabPrev, next, prev }

/// 웹 `shortcutFor`와 같은 키 규칙. Alt+→/←는 Ctrl/Shift/Meta 없이, j/k(두벌식 ㅓ/ㅏ)는 수식키 없이.
/// 키 반복(KeyRepeatEvent)과 키 뗌은 무시한다.
FocusShortcut? focusShortcutFor(KeyEvent e, HardwareKeyboard kb) {
  if (e is! KeyDownEvent) return null;
  final alt = kb.isAltPressed, ctrl = kb.isControlPressed, shift = kb.isShiftPressed, meta = kb.isMetaPressed;
  if (alt && !ctrl && !shift && !meta) {
    if (e.logicalKey == LogicalKeyboardKey.arrowRight) return FocusShortcut.tabNext;
    if (e.logicalKey == LogicalKeyboardKey.arrowLeft) return FocusShortcut.tabPrev;
    return null;
  }
  if (alt || ctrl || shift || meta) return null;
  final ch = e.character;
  if (ch == 'j' || ch == 'ㅓ' || e.logicalKey == LogicalKeyboardKey.keyJ) return FocusShortcut.next;
  if (ch == 'k' || ch == 'ㅏ' || e.logicalKey == LogicalKeyboardKey.keyK) return FocusShortcut.prev;
  return null;
}

/// 포커스가 텍스트 입력칸이나 터미널에 있으면 단축키를 양보한다 (웹 `isTypingTarget`, xterm textarea 포함).
bool isTypingFocus(FocusNode? node) {
  final ctx = node?.context;
  if (ctx == null) return false;
  return ctx.widget is EditableText ||
      ctx.findAncestorWidgetOfExactType<EditableText>() != null ||
      ctx.findAncestorWidgetOfExactType<TerminalView>() != null;
}

class FocusScreen extends StatefulWidget {
  const FocusScreen({super.key, required this.controller, required this.session});
  final BoardController controller;

  /// 지금 세션 (`controller.focused`).
  final Session session;

  @override
  State<FocusScreen> createState() => _FocusScreenState();
}

class _FocusScreenState extends State<FocusScreen> {
  late final SplitLayout _layout;
  final _paneKeys = <int, GlobalKey>{};

  /// 칸 세션의 마지막 모습. owned 세션의 id 교체 틈에 대신 보여 준다.
  final _lastSeen = <String, Session>{};
  final _graceTimers = <String, Timer>{};
  final _keys = FocusNode(debugLabel: 'focus-shortcuts');

  /// 마지막으로 맞춰 둔 컨트롤러의 지금 세션. 바뀌면 바깥(탭, 사이드바, 단축키)에서 고른 것이다.
  String? _lastFocusKey;
  bool _syncing = false;

  BoardController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    final s = widget.session;
    _layout = SplitLayout(s.key, projectId: s.projectId)..addListener(_relayout);
    _lastFocusKey = s.key;
    _lastSeen[s.key] = s;
    c.addListener(_sync);
  }

  @override
  void didUpdateWidget(FocusScreen old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_sync);
      widget.controller.addListener(_sync);
    }
  }

  @override
  void dispose() {
    c.removeListener(_sync);
    for (final t in _graceTimers.values) {
      t.cancel();
    }
    _layout.dispose();
    _keys.dispose();
    super.dispose();
  }

  void _relayout() {
    if (mounted) setState(() {});
  }

  // ---- 컨트롤러와 맞추기 ----

  void _sync() {
    if (_syncing || !mounted) return;
    _syncing = true;
    try {
      _syncNow();
    } finally {
      _syncing = false;
    }
  }

  void _syncNow() {
    final board = c.board;
    final focused = c.focused;
    final last = _lastFocusKey;
    if (focused == null) {
      // 분할 중 활성 칸 세션이 지워졌거나(다른 곳에서, 또는 이 앱의 지우기가 크게 보기를 닫음) 사용자가 [← 전체 보기]를 눌렀다.
      // 앞의 둘이면 그 칸만 닫고 남은 칸으로 이어 간다. 뒤면 보드로 간다(이 화면이 사라진다).
      if (last != null && _layout.isSplit && _layout.paneOf(last) != null) {
        final s = board.byKey(last) ?? _lastSeen[last];
        if (board.byKey(last) == null || (s != null && c.isDismissing(s))) _closeKey(last);
      }
      return;
    }
    if (focused.key != last) {
      _lastFocusKey = focused.key;
      _layout.show(focused.key);
    }
    for (final id in _layout.paneIds) {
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
    if (id == null) return;
    if (!_layout.isSplit) {
      _lastFocusKey = null;
      c.closeSession();
      return;
    }
    _closePane(id);
  }

  void _closePane(int id) {
    final key = _layout.keyOf(id);
    _layout.close(id);
    _paneKeys.remove(id);
    if (key != null) _lastSeen.remove(key);
    _focusActivePane();
  }

  /// 컨트롤러의 지금 세션을 활성 칸 세션으로 맞춘다. 활성 칸이 고르기면 세션이 있는 다른 칸, 하나도 없으면 보드로.
  void _focusActivePane() {
    String? key = _layout.keyOf(_layout.activeId);
    if (key == null || _sessionOf(key) == null) {
      key = null;
      for (final id in _layout.paneIds) {
        final k = _layout.keyOf(id);
        if (k != null && _sessionOf(k) != null) {
          key = k;
          break;
        }
      }
    }
    if (key == null) {
      _lastFocusKey = null;
      c.closeSession();
      return;
    }
    _open(_sessionOf(key)!);
    _keysFocusUnlessTerminal();
  }

  void _open(Session s) {
    _lastFocusKey = s.key;
    if (c.focused?.key != s.key) c.openSession(s);
  }

  /// 활성 칸에 입력을 받는 터미널이 없으면(고르기, observed, 끝남, 끊김) 포커스를 터미널 밖으로 옮긴다.
  /// 그래야 키가 활성이 아닌 칸 터미널로 가지 않는다. 터미널이 있으면 그 칸 터미널이 스스로 잡는다.
  void _keysFocusUnlessTerminal() {
    final key = _layout.keyOf(_layout.activeId);
    final s = key == null ? null : _sessionOf(key);
    final liveTerminal = s != null && s.isOwned && !s.status.isFinished && c.status == ConnectionStatus.open;
    if (!liveTerminal) _keys.requestFocus();
  }

  // ---- 사용자 동작 ----

  /// 탭, 단축키: 그 세션을 보여 준다.
  void _select(Session s) {
    _layout.show(s.key);
    _open(s);
    _keysFocusUnlessTerminal();
  }

  void _activate(int id) {
    if (_layout.activeId == id) return;
    _layout.activate(id);
    final key = _layout.keyOf(id);
    final s = key == null ? null : _sessionOf(key);
    if (s != null) _open(s);
    _keysFocusUnlessTerminal();
  }

  void _pick(int id, Session s) {
    _layout.assign(id, s.key);
    _layout.activate(id);
    _lastSeen[s.key] = s;
    _open(s);
    _keysFocusUnlessTerminal();
  }

  void _split(Axis axis) {
    if (_layout.split(axis) != null) _keys.requestFocus();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    // 분할 중에는 끈다: 대상이 어느 칸인지 헷갈려 실수로 옮기는 일을 막는다 (웹과 같다).
    if (_layout.isSplit) return KeyEventResult.ignored;
    final sc = focusShortcutFor(e, HardwareKeyboard.instance);
    if (sc == null || isTypingFocus(FocusManager.instance.primaryFocus)) return KeyEventResult.ignored;
    final cur = c.focused;
    if (cur == null) return KeyEventResult.ignored;
    final list = c.board.sessions;
    final (keys, dir) = switch (sc) {
      FocusShortcut.tabNext => ([for (final s in sameProject(list, cur)) s.key], 1),
      FocusShortcut.tabPrev => ([for (final s in sameProject(list, cur)) s.key], -1),
      FocusShortcut.next => (waitingKeys(list), 1),
      FocusShortcut.prev => (waitingKeys(list), -1),
    };
    final next = c.board.byKey(nextKey(keys, cur.key, dir));
    if (next != null && next.key != cur.key) _select(next);
    return KeyEventResult.handled;
  }

  // ---- 화면 ----

  @override
  Widget build(BuildContext context) {
    final split = _layout.isSplit;
    final current = widget.session;
    final open = {
      for (final id in _layout.paneIds) ?_layout.keyOf(id),
    };
    return Focus(
      focusNode: _keys,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _FocusTabs(
            projectName: c.board.projectName(current.projectId) ?? Ko.projectsUnclassified,
            sessions: sameProject(c.board.sessions, current),
            current: current.key,
            open: open,
            canSplit: _layout.canSplit,
            onSelect: _select,
            onSplit: _split,
          ),
          Expanded(
            child: Padding(
              padding: EdgeInsets.all(split ? S.s2 : 0),
              child: _node(_layout.root, open),
            ),
          ),
        ],
      ),
    );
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
    return SplitPaneView(
      key: _paneKeys.putIfAbsent(id, GlobalKey.new),
      controller: c,
      paneId: id,
      sessionKey: key,
      session: key == null ? null : _sessionOf(key),
      active: id == _layout.activeId,
      split: _layout.isSplit,
      candidates: key == null ? [for (final s in c.board.sessions) if (s.projectId == projectId) s] : const [],
      open: open,
      onActivate: () => _activate(id),
      onClose: () => _closePane(id),
      onPick: (s) => _pick(id, s),
    );
  }
}

/// 크게 보기 탭 줄: 프로젝트 라벨, 같은 프로젝트 세션 탭, 오른쪽 끝에 나누기 버튼.
class _FocusTabs extends StatelessWidget {
  const _FocusTabs({
    required this.projectName,
    required this.sessions,
    required this.current,
    required this.open,
    required this.canSplit,
    required this.onSelect,
    required this.onSplit,
  });
  final String projectName;
  final List<Session> sessions;
  final String current;
  final Set<String> open;
  final bool canSplit;
  final ValueChanged<Session> onSelect;
  final ValueChanged<Axis> onSplit;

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
          Semantics(
            label: Ko.focusTabs,
            child: ConstrainedBox(
              key: const ValueKey('focus-project-label'),
              constraints: const BoxConstraints(maxWidth: 180),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.folder_outlined, size: 14, color: p.muted),
                  const SizedBox(width: S.s1 + 2),
                  Flexible(
                    child: Text(
                      projectName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: F.text(size: 12, weight: 590, color: p.fg2),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: S.s3),
          Container(width: 1, height: 16, color: p.line),
          const SizedBox(width: S.s2),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final s in sessions)
                    Padding(
                      padding: const EdgeInsets.only(right: S.s1),
                      child: _Tab(
                        session: s,
                        current: s.key == current,
                        open: open.contains(s.key),
                        onTap: () => onSelect(s),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: S.s2),
          PwIconButton(
            icon: Icons.vertical_split_outlined,
            tooltip: canSplit ? Ko.splitRight : Ko.splitMax,
            onPressed: canSplit ? () => onSplit(Axis.horizontal) : null,
          ),
          const SizedBox(width: 2),
          PwIconButton(
            icon: Icons.horizontal_split_outlined,
            tooltip: canSplit ? Ko.splitDown : Ko.splitMax,
            onPressed: canSplit ? () => onSplit(Axis.vertical) : null,
          ),
        ],
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({required this.session, required this.current, required this.open, required this.onTap});
  final Session session;
  final bool current;

  /// 분할 칸 어딘가에 열려 있다.
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = session;
    final color = p.status(s.status);
    final waiting = s.status.isWaiting;
    return Tooltip(
      message: '${Ko.status(s.status)} · ${Ko.focusTabHint}',
      waitDuration: const Duration(milliseconds: 600),
      child: Semantics(
        button: true,
        selected: current,
        label: '${s.name}, ${Ko.status(s.status)}',
        excludeSemantics: true,
        child: HoverSurface(
          key: ValueKey('focus-tab-${s.key}'),
          onTap: onTap,
          radius: R.sm,
          color: current ? p.surface : const Color(0x00000000),
          borderColor: current ? p.line : const Color(0x00000000),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(width: 6, height: 6, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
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
              // 대기 상태는 색만으로 구분하지 않게 라벨도 붙인다.
              if (waiting) ...[
                const SizedBox(width: S.s1 + 2),
                Text(Ko.status(s.status), style: F.text(size: 11, weight: 590, color: p.hot)),
              ],
            ],
          ),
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
      body = FocusView(controller: controller, session: s, autofocus: active, compact: split);
    } else if (sessionKey == null) {
      body = _PanePicker(candidates: candidates, open: open, onPick: onPick);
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
                Ko.panePickTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: F.text(size: 12.5, weight: 590, color: active ? p.fg : p.fg2),
              ),
            ),
          ] else ...[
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
            StatusBadge(s.status),
            const Spacer(),
            if (s.canStop)
              PwIconButton(
                icon: Icons.stop_circle_outlined,
                tooltip: stopping ? Ko.sessionStopping : Ko.sessionStop,
                onPressed: stopping ? null : () => confirmStopSession(context, controller, s),
              ),
          ],
          const SizedBox(width: 2),
          PwIconButton(icon: Icons.close, tooltip: Ko.paneClose, onPressed: onClose),
        ],
      ),
    );
  }
}

/// 새 칸: 같은 프로젝트 세션 고르기. 이미 다른 칸에 열린 세션은 막는다.
class _PanePicker extends StatelessWidget {
  const _PanePicker({required this.candidates, required this.open, required this.onPick});
  final List<Session> candidates;
  final Set<String> open;
  final ValueChanged<Session> onPick;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(S.s3),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(Ko.panePickHint, style: F.text(size: 12, color: p.muted)),
              const SizedBox(height: S.s2),
              if (candidates.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: S.s3),
                  child: Text(Ko.panePickEmpty, style: F.text(size: 13, color: p.fg2)),
                ),
              for (final s in candidates)
                Padding(
                  padding: const EdgeInsets.only(bottom: S.s1 + 2),
                  child: _PickRow(session: s, open: open.contains(s.key), onPick: () => onPick(s)),
                ),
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
                      s.branch ?? Ko.cardNoBranch,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: s.branch != null ? F.code(size: 11, color: p.muted) : F.text(size: 11, color: p.muted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: S.s2),
              StatusBadge(s.status),
              const SizedBox(width: S.s2),
              if (open)
                Text(Ko.paneAlreadyOpen, style: F.text(size: 11, color: p.muted))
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
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: horizontal ? (hot ? 2 : 3) : (hot ? double.infinity : 28),
              height: horizontal ? (hot ? double.infinity : 28) : (hot ? 2 : 3),
              decoration: BoxDecoration(
                color: hot ? p.accent : p.line,
                borderRadius: BorderRadius.circular(R.pill),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
