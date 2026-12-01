// 상단 바 구성 (DESIGN.md 8.1 "M6.0 UI 개편" 상단 바 구성).
// 로고 · [보드] [대시보드] 탭 · 찾기 자리(동작 없음, M6.4 뒤) · 여백 · [+ 새 세션](N) · 대기 인박스 · 업데이트 알약(M6.6) · 설정 · 창 버튼.
// 빈 곳은 창 끌기 영역이다(TitleBar). 새 세션·인박스는 사용자가 누를 때만 동작하고, 권한 응답은 하지 않는다.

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
import 'sidebar.dart' show Sidebar;
import 'title_bar.dart';
import 'update_dialog.dart';

/// [+ 새 세션]과 `N`이 같이 쓴다. 프로젝트가 하나도 없으면 프로젝트 추가 창.
Future<void> openNewSession(BuildContext context, BoardController controller) =>
    controller.board.projects.isEmpty ? showAddProjectDialog(context, controller) : showNewSessionDialog(context, controller);

bool _live(BoardController c) => c.status == ConnectionStatus.open || c.status == ConnectionStatus.reconnecting;

/// 상단 바 배치 (DESIGN.md 8.1 "M6.0 UI 개편" 상단 바 배치). VS Code 명령 센터처럼
/// 왼쪽 = 보기 세그먼트, 가운데 = 찾기 자리(창 전체 폭의 가운데), 오른쪽 = [+ 새 세션]·인박스·설정(+ 창 버튼).
/// 좁아지면 ① 찾기 자리가 360→180px로 줄고 ② 그래도 안 되면 돋보기로 접히고
/// ③ 그래도 안 되면 세그먼트·[+ 새 세션]이 아이콘만이 된다. 어느 폭에서도 넘치지 않는다.
class AppTopBar extends StatelessWidget {
  const AppTopBar({super.key, required this.controller, this.chrome, this.onOpenSettings, this.update});
  final BoardController controller;
  final WindowChrome? chrome;

  /// 앱 안 업데이트 (DESIGN.md M6.6). 새 버전이 있으면 설정 왼쪽에 알약. 없으면(테스트) 알약이 없다.
  final UpdateController? update;

  /// 설정(⚙). 없으면 버튼을 그리지 않는다.
  final VoidCallback? onOpenSettings;

  /// 이보다 좁으면 로고 칸은 마크만.
  static const compactBelow = 800.0;

  /// 찾기 자리 폭 범위. 최소 폭도 안 남으면 돋보기 버튼으로 접힌다.
  static const searchMax = 360.0;
  static const searchMin = 180.0;

  /// 세 묶음 사이 최소 간격.
  static const gap = 8.0;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final brandWidth = width < compactBelow ? TitleBar.compactBrandWidth : Sidebar.width;
    final live = _live(controller);
    final inbox = inboxSessions(controller.board.sessions);
    final settings = onOpenSettings;
    final u = update;
    final newVersion = u != null && u.canInstall ? u.available : null;
    return TitleBar(
      chrome: chrome,
      compactBrand: width < compactBelow,
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) {
              final fit = TopBarFit.of(
                width: box.maxWidth,
                left: live ? _segmentWidth(context) : 0,
                right: _rightWidth(
                  context,
                  settings: settings != null,
                  waiting: inbox.length,
                  update: newVersion == null ? null : L.updatePill(newVersion.tag),
                ),
              );
              final right = Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _NewSessionButton(
                    compact: fit.compact,
                    onPressed: live ? () => openNewSession(context, controller) : null,
                  ),
                  // 기다리는 세션이 없으면 그리지 않는다. 생길 때마다 새 State라 강조가 한 번 돈다.
                  if (inbox.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    _InboxPill(
                      count: inbox.length,
                      compact: fit.compact,
                      onPressed: () => controller.openSession(inbox.first),
                    ),
                  ],
                  if (newVersion != null) ...[
                    const SizedBox(width: 6),
                    _UpdatePill(
                      label: L.updatePill(newVersion.tag),
                      compact: fit.compact,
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
              );
              return CustomMultiChildLayout(
                delegate: _TopBarLayout(
                  searchWidth: fit.searchWidth,
                  // 창 전체 폭의 가운데를 이 영역의 좌표로 옮긴다(영역은 로고 칸 바로 뒤에서 시작한다).
                  center: width / 2 - brandWidth,
                ),
                children: [
                  if (live) LayoutId(id: _Slot.left, child: _ViewSegment(controller: controller, compact: fit.compact)),
                  LayoutId(
                    id: _Slot.search,
                    child: fit.searchWidth == null
                        ? TopBarIconButton(
                            key: const ValueKey('topbar-search-icon'),
                            icon: Icons.search,
                            tooltip: L.searchIconTip,
                            // 찾기 자리와 같은 동작: 아직 없다(M6.4 뒤).
                            onPressed: () {},
                          )
                        : const _SearchSlot(),
                  ),
                  LayoutId(id: _Slot.right, child: right),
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

  /// 글자가 다 보이는 오른쪽 묶음 폭: [+ 새 세션] (6 인박스 알약) (6 업데이트 알약) 4 [설정].
  static double _rightWidth(BuildContext context, {required bool settings, required int waiting, String? update}) {
    final newSession = 43 + _text(context, L.newSession, F.text(size: 13, weight: 590));
    final pill = waiting == 0 ? 0.0 : 6 + _InboxPill.chrome + _text(context, L.inboxWaiting(waiting), _InboxPill.style);
    final upd = update == null ? 0.0 : 6 + _UpdatePill.chrome + _text(context, update, _UpdatePill.style);
    return newSession + pill + upd + 4 + (settings ? TopBarIconButton.size : 0) + 2;
  }
}

/// 상단 바에 무엇을 얼마나 그릴지 (순수 계산). [width]는 로고 칸과 창 버튼 사이 폭이다.
class TopBarFit {
  const TopBarFit({required this.compact, required this.searchWidth});

  /// 세그먼트·[+ 새 세션]을 아이콘만.
  final bool compact;

  /// 찾기 자리 폭. null이면 돋보기 버튼으로 접힌다.
  final double? searchWidth;

  /// [left]·[right]는 글자가 다 보일 때 두 묶음의 폭.
  factory TopBarFit.of({required double width, required double left, required double right}) {
    final free = width - left - right - 2 * AppTopBar.gap;
    if (free >= AppTopBar.searchMin) {
      return TopBarFit(compact: false, searchWidth: free < AppTopBar.searchMax ? free : AppTopBar.searchMax);
    }
    if (free >= TopBarIconButton.size) return const TopBarFit(compact: false, searchWidth: null);
    return const TopBarFit(compact: true, searchWidth: null);
  }
}

enum _Slot { left, search, right }

/// 왼쪽 묶음은 왼쪽 끝, 오른쪽 묶음은 오른쪽 끝. 찾기 자리는 [center]에 두되 양쪽 묶음과 겹치면
/// 그 사이 남는 공간의 가운데로. 빈 곳은 hit test 대상이 아니라 창 끌기로 간다.
class _TopBarLayout extends MultiChildLayoutDelegate {
  _TopBarLayout({required this.searchWidth, required this.center});
  final double? searchWidth;
  final double center;

  @override
  void performLayout(Size size) {
    final loose = BoxConstraints.loose(size);
    double middle(Size s) => (size.height - s.height) / 2;
    var leftEnd = 0.0;
    if (hasChild(_Slot.left)) {
      final l = layoutChild(_Slot.left, loose);
      positionChild(_Slot.left, Offset(0, middle(l)));
      leftEnd = l.width;
    }
    final r = layoutChild(_Slot.right, loose);
    positionChild(_Slot.right, Offset(size.width - r.width, middle(r)));
    final a = leftEnd + AppTopBar.gap;
    final b = size.width - r.width - AppTopBar.gap;
    final free = b - a < 0 ? 0.0 : b - a;
    final want = searchWidth;
    final s = want == null
        ? layoutChild(_Slot.search, loose)
        : layoutChild(_Slot.search, BoxConstraints.tightFor(width: want < free ? want : free));
    var x = center - s.width / 2;
    if (x < a || x + s.width > b) x = a + (free - s.width) / 2;
    positionChild(_Slot.search, Offset(x, middle(s)));
  }

  @override
  bool shouldRelayout(_TopBarLayout old) => old.searchWidth != searchWidth || old.center != center;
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

/// `Ctrl K` 찾기 자리. 동작은 M6.4 뒤라 누르면 아무 일도 없다(툴팁 "곧 지원"). 단축키도 묶지 않는다.
/// 폭은 상단 바 배치가 정한다(180~360). 안의 문구는 말줄임, `Ctrl K` 칩은 끝까지 보인다.
class _SearchSlot extends StatelessWidget {
  const _SearchSlot();

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Tooltip(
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
