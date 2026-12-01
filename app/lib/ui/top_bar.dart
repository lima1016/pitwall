// 상단 바 구성 (DESIGN.md 8.1 "M6.0 UI 개편" 상단 바 구성).
// 로고 · 사이드바 접기 · [보드] [대시보드] 탭 · 여백 · 대기 인박스 · 업데이트 알약(M6.6) · 설정 · 창 버튼.
// 찾기 자리는 없다(13장). Ctrl+K 빠른 이동은 단축키로만 연다(NewSessionShortcut, 8.1 "빠른 이동").
// 빈 곳은 창 끌기 영역이다(TitleBar). 상단 바에 [+ 새 세션] 버튼은 없다(단축키 N만, 13장 2026-12-01).
// 새 세션 단축키·인박스는 사용자가 누를 때만 동작하고, 권한 응답은 하지 않는다.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../notify/desktop_shell.dart';
import '../state/board_controller.dart';
import '../state/inbox.dart';
import '../theme/tokens.dart';
import '../update/update_controller.dart';
import 'add_project_dialog.dart';
import 'common.dart' show SegmentOption, Segmented;
import 'focus_screen.dart' show isTypingFocus;
import 'new_session_dialog.dart';
import 'quick_switcher.dart';
import 'title_bar.dart';
import 'update_dialog.dart';

/// `N`과 빈 보드의 [+ 새 세션]이 같이 쓴다. 프로젝트가 하나도 없으면 프로젝트 추가 창.
Future<void> openNewSession(BuildContext context, BoardController controller) =>
    controller.board.projects.isEmpty ? showAddProjectDialog(context, controller) : showNewSessionDialog(context, controller);

bool _live(BoardController c) => c.status == ConnectionStatus.open || c.status == ConnectionStatus.reconnecting;

/// 상단 바 배치 (DESIGN.md 8.1 "M6.0 UI 개편" 상단 바 배치, 2026-12-01 찾기 자리 없앰).
/// 왼쪽 = 로고 바로 뒤 사이드바 접기 버튼 · 보기 세그먼트, 오른쪽 = 인박스·업데이트·설정(+ 창 버튼).
/// 사이 빈 곳은 창 끌기 영역이다. 두 묶음이 다 안 들어가면 세그먼트·알약이 아이콘(수)만이 된다.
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
    final settings = onOpenSettings;
    final toggle = onToggleSidebar;
    final u = update;
    final newVersion = u != null && u.canInstall ? u.available : null;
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
                left: live ? _segmentWidth(context) : 0,
                right: _rightWidth(
                  context,
                  settings: settings != null,
                  waiting: inbox.length,
                  update: newVersion == null ? null : L.updatePill(newVersion.tag),
                ),
              ).compact;
              return Row(
                children: [
                  if (live) _ViewSegment(controller: controller, compact: compact),
                  // 빈 곳: hit test 대상이 아니라 아래 창 끌기 층으로 간다.
                  const Spacer(),
                  Row(
                    key: const ValueKey('topbar-right'),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // 기다리는 세션이 없으면 그리지 않는다. 생길 때마다 새 State라 강조가 한 번 돈다.
                      if (inbox.isNotEmpty) ...[
                        _InboxPill(
                          count: inbox.length,
                          compact: compact,
                          onPressed: () => controller.openSession(inbox.first),
                        ),
                      ],
                      if (newVersion != null) ...[
                        if (inbox.isNotEmpty) const SizedBox(width: 6),
                        _UpdatePill(
                          label: L.updatePill(newVersion.tag),
                          compact: compact,
                          onPressed: () => confirmUpdate(context, u!, controller),
                        ),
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

  /// 글자가 다 보이는 보기 세그먼트 폭(`Segmented`와 같은 치수: 바깥 여백 2 + 테두리 1,
  /// 칸마다 좌우 10 + 테두리 1, 아이콘 14 + 6 + 글자). 조금 넉넉하게 잡는다.
  static double _segmentWidth(BuildContext context) {
    final style = F.text(size: 12, weight: 550);
    double cell(String label) => 22 + 14 + 6 + _text(context, label, style);
    return 6 + cell(L.viewBoard) + cell(L.viewDashboard) + 2;
  }

  /// 글자가 다 보이는 오른쪽 묶음 폭: (인박스 알약) (6 업데이트 알약) 4 [설정]. 간격은 넉넉하게 잡는다.
  static double _rightWidth(BuildContext context, {required bool settings, required int waiting, String? update}) {
    final pill = waiting == 0 ? 0.0 : 6 + _InboxPill.chrome + _text(context, L.inboxWaiting(waiting), _InboxPill.style);
    final upd = update == null ? 0.0 : 6 + _UpdatePill.chrome + _text(context, update, _UpdatePill.style);
    return pill + upd + 4 + (settings ? TopBarIconButton.size : 0) + 2;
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

  /// `N` 새 세션, `Ctrl+K` 빠른 이동 (DESIGN.md 8.1 "빠른 이동"). 둘 다 포커스가 터미널·입력칸이면 양보한다:
  /// 터미널의 `Ctrl+K`는 Claude Code의 "줄 끝까지 지우기"라 가로채지 않는다.
  bool _onKey(KeyEvent e) {
    if (!mounted) return false;
    final kb = HardwareKeyboard.instance;
    final quick = isQuickSwitchKey(e, kb);
    if (!quick && !NewSessionShortcut.isNewSessionKey(e, kb)) return false;
    if (isTypingFocus(FocusManager.instance.primaryFocus) || !_live(widget.controller)) return false;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    quick ? showQuickSwitcher(context, widget.controller) : openNewSession(context, widget.controller);
    return true;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// [보드] [대시보드] 세그먼트 하나 (목업 `.seg`). 크게 보기도 [보드]가 켜진 것으로 본다.
/// 키는 `view-board`/`view-dashboard`.
class _ViewSegment extends StatelessWidget {
  const _ViewSegment({required this.controller, required this.compact});
  final BoardController controller;
  final bool compact;

  @override
  Widget build(BuildContext context) => Segmented<AppView>(
    value: controller.view,
    keyPrefix: 'view',
    semanticPrefix: L.viewLabel,
    onChanged: controller.setView,
    options: [
      SegmentOption(AppView.board, L.viewBoard, id: 'board', icon: Icons.space_dashboard_outlined, iconOnly: compact),
      SegmentOption(AppView.dashboard, L.viewDashboard, id: 'dashboard', icon: Icons.bar_chart_rounded, iconOnly: compact),
    ],
  );
}

/// 대기 인박스 알약: 점 + "대기 N" (좁으면 "N"만). 기다리는 세션이 있을 때만 그린다.
/// 누르면 인박스 맨 위 세션 크게 보기. 새로 생길 때 한 번만 짧게 커졌다 돌아온다("애니메이션 줄이기"면 생략).
class _InboxPill extends StatefulWidget {
  const _InboxPill({required this.count, required this.compact, required this.onPressed});
  final int count;
  final bool compact;
  final VoidCallback onPressed;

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

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (!(MediaQuery.maybeDisableAnimationsOf(context) ?? false)) _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final tip = L.inboxOpenTip(widget.count);
    final pill = Container(
      height: 26,
      padding: EdgeInsets.symmetric(horizontal: widget.compact ? 8 : 10),
      decoration: BoxDecoration(
        color: _hover ? p.hotLine : p.hotBg,
        borderRadius: BorderRadius.circular(R.pill),
        border: Border.all(color: p.hotLine),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!widget.compact) ...[
            SizedBox(
              width: 6,
              height: 6,
              child: DecoratedBox(
                decoration: BoxDecoration(color: p.hot, shape: BoxShape.circle),
              ),
            ),
            const SizedBox(width: 6),
          ],
          Text(
            widget.compact ? '${widget.count}' : L.inboxWaiting(widget.count),
            maxLines: 1,
            style: _InboxPill.style.copyWith(color: p.hot),
          ),
        ],
      ),
    );
    return Tooltip(
      message: tip,
      child: Semantics(
        button: true,
        label: tip,
        excludeSemantics: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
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
class _UpdatePill extends StatefulWidget {
  const _UpdatePill({required this.label, required this.compact, required this.onPressed});
  final String label;
  final bool compact;
  final VoidCallback onPressed;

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
    return Tooltip(
      message: L.updatePillTip,
      child: Semantics(
        button: true,
        label: widget.label,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            key: const ValueKey('topbar-update'),
            onTap: widget.onPressed,
            child: Container(
              height: 26,
              padding: EdgeInsets.symmetric(horizontal: widget.compact ? 7 : 10),
              decoration: BoxDecoration(
                color: _hover ? p.accentHover : p.brand,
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
