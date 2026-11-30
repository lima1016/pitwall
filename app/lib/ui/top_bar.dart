// 상단 바 구성 (DESIGN.md 8.1 "M6.0 UI 개편" 상단 바 구성).
// 로고 · [보드] [대시보드] 탭 · 찾기 자리(동작 없음, M6.4 뒤) · 여백 · [+ 새 세션](N) · 대기 인박스 · 설정 · 창 버튼.
// 빈 곳은 창 끌기 영역이다(TitleBar). 새 세션·인박스는 사용자가 누를 때만 동작하고, 권한 응답은 하지 않는다.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../notify/desktop_shell.dart';
import '../state/board_controller.dart';
import '../state/inbox.dart';
import '../theme/tokens.dart';
import 'add_project_dialog.dart';
import 'focus_screen.dart' show isTypingFocus;
import 'new_session_dialog.dart';
import 'title_bar.dart';

/// [+ 새 세션]과 `N`이 같이 쓴다. 프로젝트가 하나도 없으면 프로젝트 추가 창.
Future<void> openNewSession(BuildContext context, BoardController controller) =>
    controller.board.projects.isEmpty ? showAddProjectDialog(context, controller) : showNewSessionDialog(context, controller);

bool _live(BoardController c) => c.status == ConnectionStatus.open || c.status == ConnectionStatus.reconnecting;

class AppTopBar extends StatelessWidget {
  const AppTopBar({super.key, required this.controller, this.chrome, this.onOpenSettings});
  final BoardController controller;
  final WindowChrome? chrome;

  /// 설정(⚙). 없으면 버튼을 그리지 않는다.
  final VoidCallback? onOpenSettings;

  /// 이보다 좁으면 찾기 자리를 숨긴다.
  static const searchBelow = 1000.0;

  /// 이보다 좁으면 로고는 마크만, [+ 새 세션]·탭은 아이콘만.
  static const compactBelow = 800.0;

  /// 찾기 자리 최대 폭 (목업 300px).
  static const searchMax = 300.0;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final compact = width < compactBelow;
    final live = _live(controller);
    final inbox = inboxSessions(controller.board.sessions);
    return TitleBar(
      chrome: chrome,
      compactBrand: compact,
      children: [
        if (live) _ViewTabs(controller: controller, compact: compact),
        // 찾기 자리는 최대 폭만 쓰고, 남는 빈 폭은 모두 오른쪽 묶음 앞으로 간다(넓은 창에서 창 버튼이 끝에 붙게).
        if (width >= searchBelow)
          const Expanded(child: Align(alignment: Alignment.centerLeft, child: _SearchSlot()))
        else
          const Spacer(),
        _NewSessionButton(
          compact: compact,
          onPressed: live ? () => openNewSession(context, controller) : null,
        ),
        const SizedBox(width: 6),
        _InboxButton(
          count: inbox.length,
          onPressed: inbox.isEmpty ? null : () => controller.openSession(inbox.first),
        ),
        if (onOpenSettings != null)
          TopBarIconButton(
            key: const ValueKey('topbar-settings'),
            icon: Icons.settings_outlined,
            tooltip: L.settingsTitle,
            onPressed: onOpenSettings,
          ),
      ],
    );
  }
}

/// `N`(수식키 없이)으로 새 세션 창. 포커스가 입력칸·터미널에 있거나, 대화상자가 떠 있거나(지금 경로가 아님),
/// 연결되지 않았으면 양보한다. 포커스를 가져가지 않도록(크게 보기 단축키의 autofocus를 막지 않게)
/// 포커스 트리 대신 `HardwareKeyboard` 처리기로 듣는다.
class NewSessionShortcut extends StatefulWidget {
  const NewSessionShortcut({super.key, required this.controller, required this.child});
  final BoardController controller;
  final Widget child;

  static bool isNewSessionKey(KeyEvent e, HardwareKeyboard kb) {
    if (e is! KeyDownEvent) return false;
    if (kb.isAltPressed || kb.isControlPressed || kb.isShiftPressed || kb.isMetaPressed) return false;
    final ch = e.character;
    // 두벌식에서 n 자리 글자 ㅜ(U+315C). 키 비교값이라 사전에 두지 않는다.
    final code = ch != null && ch.length == 1 ? ch.codeUnitAt(0) : null;
    return ch == 'n' || code == 0x315C || e.logicalKey == LogicalKeyboardKey.keyN;
  }

  @override
  State<NewSessionShortcut> createState() => _NewSessionShortcutState();
}

class _NewSessionShortcutState extends State<NewSessionShortcut> {
  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  bool _onKey(KeyEvent e) {
    if (!mounted || !NewSessionShortcut.isNewSessionKey(e, HardwareKeyboard.instance)) return false;
    if (isTypingFocus(FocusManager.instance.primaryFocus) || !_live(widget.controller)) return false;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    openNewSession(context, widget.controller);
    return true;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _ViewTabs extends StatelessWidget {
  const _ViewTabs({required this.controller, required this.compact});
  final BoardController controller;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    Widget tab(AppView v, String label, IconData icon) => _Tab(
      key: ValueKey('view-${v.name}'),
      label: label,
      icon: icon,
      compact: compact,
      selected: controller.view == v,
      onTap: () => controller.setView(v),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        tab(AppView.board, L.viewBoard, Icons.space_dashboard_outlined),
        const SizedBox(width: 2),
        tab(AppView.dashboard, L.viewDashboard, Icons.bar_chart_rounded),
      ],
    );
  }
}

class _Tab extends StatefulWidget {
  const _Tab({
    super.key,
    required this.label,
    required this.icon,
    required this.compact,
    required this.selected,
    required this.onTap,
  });
  final String label;
  final IconData icon;
  final bool compact;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_Tab> createState() => _TabState();
}

class _TabState extends State<_Tab> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final on = widget.selected;
    final fg = on ? p.fg : (_hover ? p.fg2 : p.muted);
    final pill = Container(
      height: 28,
      padding: EdgeInsets.symmetric(horizontal: widget.compact ? 8 : 10),
      decoration: BoxDecoration(
        color: on || _hover ? p.fillHover : const Color(0x00000000),
        borderRadius: BorderRadius.circular(R.sm),
        border: Border.all(color: on ? p.line : const Color(0x00000000)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(widget.icon, size: 14, color: fg),
          if (!widget.compact) ...[
            const SizedBox(width: 7),
            Text(widget.label, style: F.text(size: 13, weight: 510, color: fg)),
          ],
        ],
      ),
    );
    return Semantics(
      button: true,
      selected: on,
      label: '${L.viewLabel}: ${widget.label}',
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: widget.compact ? Tooltip(message: widget.label, child: pill) : pill,
        ),
      ),
    );
  }
}

/// `Ctrl K` 찾기 자리. 동작은 M6.4 뒤라 누르면 아무 일도 없다(툴팁 "곧 지원"). 단축키도 묶지 않는다.
class _SearchSlot extends StatelessWidget {
  const _SearchSlot();

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.only(left: 14),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: AppTopBar.searchMax),
        child: Tooltip(
          message: L.soon,
          child: Container(
            key: const ValueKey('topbar-search'),
            height: 28,
            padding: const EdgeInsets.fromLTRB(10, 0, 8, 0),
            decoration: BoxDecoration(
              color: p.fillHover,
              borderRadius: BorderRadius.circular(7),
              border: Border.all(color: p.line),
            ),
            child: Row(
              children: [
                Icon(Icons.search, size: 14, color: p.faint),
                const SizedBox(width: S.s2),
                Expanded(
                  child: Text(
                    L.searchPlaceholder,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: F.text(size: 13, color: p.faint),
                  ),
                ),
                const SizedBox(width: S.s2),
                const Kbd('Ctrl K'),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 단축키 칩 (목업 `.kbd`).
class Kbd extends StatelessWidget {
  const Kbd(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: p.kbd,
        borderRadius: BorderRadius.circular(R.xs),
        border: Border.all(color: p.line),
      ),
      child: Text(text, style: F.code(size: 10.5, color: p.muted)),
    );
  }
}

class _NewSessionButton extends StatefulWidget {
  const _NewSessionButton({required this.compact, required this.onPressed});
  final bool compact;
  final VoidCallback? onPressed;

  @override
  State<_NewSessionButton> createState() => _NewSessionButtonState();
}

class _NewSessionButtonState extends State<_NewSessionButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final enabled = widget.onPressed != null;
    final button = Container(
      height: 28,
      padding: EdgeInsets.symmetric(horizontal: widget.compact ? 7 : 11),
      decoration: BoxDecoration(
        color: _hover && enabled ? p.accentHover : p.brand,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.add, size: 15, color: p.onBrand),
          if (!widget.compact) ...[
            const SizedBox(width: 6),
            Text(L.newSession, style: F.text(size: 13, weight: 590, color: p.onBrand)),
          ],
        ],
      ),
    );
    return Tooltip(
      message: L.newSessionTip,
      waitDuration: const Duration(milliseconds: 500),
      child: Semantics(
        button: true,
        enabled: enabled,
        label: L.newSession,
        excludeSemantics: true,
        child: MouseRegion(
          cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            key: const ValueKey('topbar-new-session'),
            behavior: HitTestBehavior.opaque,
            onTap: widget.onPressed,
            child: Opacity(opacity: enabled ? 1 : 0.5, child: button),
          ),
        ),
      ),
    );
  }
}

class _InboxButton extends StatelessWidget {
  const _InboxButton({required this.count, required this.onPressed});
  final int count;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return TopBarIconButton(
      key: const ValueKey('topbar-inbox'),
      icon: Icons.inbox_outlined,
      tooltip: count == 0 ? L.inboxEmpty : L.inboxOpenTip(count),
      onPressed: onPressed,
      dimWhenDisabled: false,
      badge: count == 0
          ? null
          : Container(
              key: const ValueKey('topbar-inbox-badge'),
              constraints: const BoxConstraints(minWidth: 15),
              height: 15,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: p.hot,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: p.panel, width: 2),
              ),
              child: Text(
                count > 99 ? '99+' : '$count',
                style: F.text(size: 9.5, weight: 700, color: const Color(0xFF111111)),
              ),
            ),
    );
  }
}

/// 상단 바 30px 아이콘 버튼 (목업 `.icon-btn`). 배지는 오른쪽 위에 얹는다.
class TopBarIconButton extends StatefulWidget {
  const TopBarIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.badge,
    this.dimWhenDisabled = true,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final Widget? badge;
  final bool dimWhenDisabled;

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
              opacity: enabled || !widget.dimWhenDisabled ? 1 : 0.5,
              child: SizedBox(
                width: 30,
                height: 30,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned.fill(
                      child: Container(
                        decoration: BoxDecoration(
                          color: hot ? p.fillHover : const Color(0x00000000),
                          borderRadius: BorderRadius.circular(7),
                        ),
                        alignment: Alignment.center,
                        child: Icon(widget.icon, size: 16, color: hot ? p.fg : p.muted),
                      ),
                    ),
                    if (widget.badge != null) Positioned(top: 1, right: -2, child: widget.badge!),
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
