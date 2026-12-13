// 창 틀 (DESIGN.md 8장 "상단 바 없음", 2026-12-05 상단 바 없앰, 목업 안 B).
// - 사이드바 머리([SidebarHeader]): 로고 · 설정 · 사이드바 접기. 세션 수 줄([SidebarSessionCounts])은 사이드바 맨 아래.
// - 접힌 띠([SidebarRail]): 펴기 · 세로 칩(수만) · 맨 아래 설정.
// - 창 버튼 줄([WindowStrip]): 가운데 영역 위 32px, 진단 기록 알약 · 창 버튼. 업데이트는 알림 말풍선과 ⚙의 점(#273).
// 화면 전환([대시보드]·[◆ Jira])은 사이드바 화면 메뉴에 있다(M6.5-J3). 찾기 자리·[+ 새 세션]·앱 단축키는 없다(13장).
// 빈 곳은 창 끌기 영역이다(WindowDragArea). 세션 수 칩은 사용자가 누를 때만 동작하고, 권한 응답은 하지 않는다.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../diag/diag_recorder.dart';
import '../i18n/strings.dart';
import '../notify/desktop_shell.dart';
import '../state/board_controller.dart';
import '../state/dashboard_data.dart';
import '../state/inbox.dart';
import '../theme/tokens.dart';
import '../update/update_controller.dart';
import 'add_project_dialog.dart';
import 'approval_inbox.dart';
import 'common.dart' show PwIconButton, StatusGlyph;
import 'diag_controls.dart';
import 'new_session_dialog.dart';
import 'title_bar.dart';
import 'update_dialog.dart';

/// 빈 보드의 [+ 새 세션]이 쓴다. 프로젝트가 하나도 없으면 프로젝트 추가 창.
Future<void> openNewSession(BuildContext context, BoardController controller) =>
    controller.board.projects.isEmpty ? showAddProjectDialog(context, controller) : showNewSessionDialog(context, controller);

bool _live(BoardController c) => c.status == ConnectionStatus.open || c.status == ConnectionStatus.reconnecting;

/// 펼친 사이드바 맨 위: 로고 줄(로고 · 설정 · 접기).
class SidebarHeader extends StatelessWidget {
  const SidebarHeader({super.key, required this.controller, this.chrome, this.onOpenSettings, this.onCollapse});
  final BoardController controller;
  final WindowChrome? chrome;

  /// 설정(⚙). 없으면 버튼을 그리지 않는다.
  final VoidCallback? onOpenSettings;

  /// 사이드바 접기. 없으면(테스트) 버튼을 그리지 않는다.
  final VoidCallback? onCollapse;

  /// 로고 줄 높이.
  static const rowHeight = 40.0;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final settings = onOpenSettings;
    final collapse = onCollapse;
    return WindowDragArea(
      chrome: chrome,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(S.s2, 0, 6, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: rowHeight,
              child: Row(
                children: [
                  // 로고는 누를 수 없다: 끌기·두 번 누르기가 아래 층으로 간다.
                  IgnorePointer(
                    child: Padding(
                      key: const ValueKey('titlebar-brand'),
                      padding: const EdgeInsets.only(left: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          BrandMark(size: p.racing ? 29 : 18),
                          const SizedBox(width: 8),
                          Text(
                            L.appName,
                            maxLines: 1,
                            style: p.racing
                                ? F.title(size: 21, weight: 750, color: p.fg).copyWith(
                                    fontStyle: FontStyle.italic, letterSpacing: -0.8,
                                  )
                                : F.title(size: 13.5, weight: 590, color: p.fg).copyWith(letterSpacing: -0.13),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const Spacer(),
                  if (settings != null)
                    TopBarIconButton(
                      key: const ValueKey('topbar-settings'),
                      icon: Icons.settings_outlined,
                      tooltip: L.settingsTitle,
                      onPressed: settings,
                    ),
                  if (collapse != null)
                    TopBarIconButton(
                      key: const ValueKey('topbar-sidebar'),
                      icon: Icons.menu_open,
                      tooltip: L.sidebarCollapse,
                      onPressed: collapse,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 펼친 사이드바 맨 아래 줄의 세션 수(대기·작업·준비·완료). 연결 상태 자리에 펫·설정과 한 줄로 들어간다. 한 줄 글자 줄(2026-12-05 사용자 결정, 시안 D),
/// 라벨은 늘 보인다(8장 "색만으로 구분하지 않는다"). 연결되지 않았으면 그리지 않는다.
class SidebarSessionCounts extends StatelessWidget {
  const SidebarSessionCounts({super.key, required this.controller});
  final BoardController controller;

  @override
  Widget build(BuildContext context) {
    if (!_live(controller)) return const SizedBox.shrink();
    // 좁으면 글자가 줄어든다(칩 줄 안 FittedBox).
    return _SessionChips(
      key: const ValueKey('topbar-right'),
      controller: controller,
      counts: countByGroup(controller.board.sessions),
      compact: false,
    );
  }
}

/// 접힌 사이드바 자리의 좁은 띠: 펴기, 세로로 놓은 세션 수 칩(수만), 맨 아래 설정.
class SidebarRail extends StatelessWidget {
  const SidebarRail({super.key, required this.controller, this.chrome, this.onOpenSettings, this.onExpand, this.update});
  final BoardController controller;
  final WindowChrome? chrome;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onExpand;

  /// 업데이트를 기다리면 ⚙에 점 (#273 U2).
  final UpdateController? update;

  static const width = 56.0;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final settings = onOpenSettings;
    final expand = onExpand;
    return Container(
      key: const ValueKey('sidebar-rail'),
      width: width,
      decoration: BoxDecoration(
        color: p.panelFill,
        border: Border(right: BorderSide(color: p.line)),
      ),
      child: WindowDragArea(
        chrome: chrome,
        child: Column(
          children: [
            SizedBox(
              height: SidebarHeader.rowHeight,
              child: Center(
                child: expand == null
                    ? const IgnorePointer(child: BrandMark(size: 18))
                    : TopBarIconButton(
                        key: const ValueKey('topbar-sidebar'),
                        icon: Icons.menu,
                        tooltip: L.sidebarExpand,
                        onPressed: expand,
                      ),
              ),
            ),
            if (_live(controller))
              _SessionChips(
                key: const ValueKey('topbar-right'),
                controller: controller,
                counts: countByGroup(controller.board.sessions),
                compact: true,
                vertical: true,
              ),
            const Spacer(),
            if (settings != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: SettingsButton(update: update, onPressed: settings, rail: true),
              ),
          ],
        ),
      ),
    );
  }
}

/// 창 버튼 줄에 들어가는 것(창, 진단 기록). 셸이 가운데 영역 위에 두고, 크게 보기 한 칸은 탭 줄 끝에 직접 그린다.
class WindowStripScope extends InheritedWidget {
  const WindowStripScope({super.key, required this.controller, this.chrome, required super.child});
  final BoardController controller;
  final WindowChrome? chrome;

  static WindowStripScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<WindowStripScope>();

  @override
  bool updateShouldNotify(WindowStripScope old) =>
      controller != old.controller || chrome != old.chrome;
}

/// 화면 맨 위 줄 높이 (보드·대시보드 머리 줄, 크게 보기 탭 줄과 같다).
const windowTopRowHeight = 36.0;

/// 화면 머리 줄이 창 맨 위 줄을 겸한다 (2026-12-05 "맨 위 줄 하나"): [child] | 창 버튼. 빈 곳을 끌면 창 이동.
/// 셸 밖(테스트)이면 창 버튼 없이 같은 높이의 줄.
class WindowTopRow extends StatelessWidget {
  const WindowTopRow({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final scope = WindowStripScope.maybeOf(context);
    final trailing = WindowStripTrailing.of(scope, height: windowTopRowHeight - 1, builder: (_, t) => t);
    // 배경은 끌기 층 바깥에 둔다: 안에 두면 색 칠한 상자가 누름을 먹어 끌기·두 번 누르기(최대화)가 안 된다.
    return Container(
      height: windowTopRowHeight,
      decoration: BoxDecoration(
        color: p.look.scenery ? p.panel.withValues(alpha: .35) : p.panel,
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: WindowDragArea(
        chrome: scope?.chrome,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: SizedBox(height: windowTopRowHeight - 1, child: child)),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

/// 가운데 영역 위 줄: 진단 기록 알약 · 창 버튼. 둘 다 없으면(테스트 셸) 줄이 없다.
class WindowStrip extends StatelessWidget {
  const WindowStrip({super.key, required this.controller, this.chrome});
  final BoardController controller;
  final WindowChrome? chrome;

  @override
  Widget build(BuildContext context) => WindowStripTrailing(
    controller: controller,
    chrome: chrome,
    builder: (context, trailing) => WindowDragArea(
      chrome: chrome,
      child: SizedBox(
        key: const ValueKey('window-strip'),
        height: WindowStripMetrics.height,
        child: Row(children: [const Spacer(), trailing]),
      ),
    ),
  );
}

/// 창 버튼 줄 오른쪽 묶음: 진단 기록 알약 · 창 버튼. 보일 것이 없으면 [builder]를 부르지 않는다.
/// 업데이트는 여기 두지 않는다(#273 U2: 머리 줄 아이콘을 밀어냈다). 알림 말풍선과 사이드바 ⚙의 점으로 알린다.
class WindowStripTrailing extends StatelessWidget {
  const WindowStripTrailing({
    super.key,
    required this.controller,
    this.chrome,
    this.height = WindowStripMetrics.height,
    required this.builder,
  });
  final BoardController controller;
  final WindowChrome? chrome;

  /// 창 버튼 높이 (줄 높이에 맞춘다).
  final double height;
  final Widget Function(BuildContext context, Widget trailing) builder;

  /// [scope]에서 만든다. 없으면 null.
  static WindowStripTrailing? of(
    WindowStripScope? scope, {
    double height = WindowStripMetrics.height,
    required Widget Function(BuildContext context, Widget trailing) builder,
  }) => scope == null
      ? null
      : WindowStripTrailing(
          controller: scope.controller,
          chrome: scope.chrome,
          height: height,
          builder: builder,
        );

  @override
  Widget build(BuildContext context) {
    final chrome = this.chrome;
    return ListenableBuilder(
      listenable: diag,
      builder: (context, _) {
        final recording = diag.active;
        if (chrome == null && !recording) return const SizedBox.shrink();
        return builder(
          context,
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (recording) ...[const DiagPill(), const SizedBox(width: 10)],
              // macOS는 기본 제목 표시줄의 신호등 버튼을 쓴다.
              if (chrome != null && !nativeTitleBar) WindowButtons(chrome: chrome, height: height),
            ],
          ),
        );
      },
    );
  }
}

/// 세션 수 묶음: 대기(누르면 인박스 맨 위 세션) · 작업 · 준비(1 이상일 때만) · 완료.
/// 가로(사이드바 머리)는 한 줄 글자 줄: 알약 없이 수에만 상태 색, 대기가 있을 때만 대기 알약.
/// 그래도 넘치면 줄을 바꾸지 않고 조금 줄인다. 세로(접힌 띠)는 칩에 수만.
class _SessionChips extends StatelessWidget {
  const _SessionChips({
    super.key,
    required this.controller,
    required this.counts,
    required this.compact,
    this.vertical = false,
  });
  final BoardController controller;
  final GroupCounts counts;
  final bool compact;
  final bool vertical;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final inbox = inboxSessions(controller.board.sessions);
    final line = !vertical && !compact;
    // 세로(접힌 띠)는 칩 사이에 간격을 두고, 가로는 Wrap 간격을 쓴다.
    const gap = SizedBox(height: 6);
    final chips = <Widget>[
      _InboxPill(
        count: inbox.length,
        // 맨 위 세션의 상태 아이콘(방패·말풍선). 없으면 방패를 흐리게.
        status: inbox.isEmpty ? Status.needsPermission : inbox.first.status,
        compact: compact,
        line: line,
        onPressed: inbox.isEmpty ? null : () => showApprovalInbox(context, controller),
      ),
      if (vertical) gap,
      _CountChip(
        key: const ValueKey('topbar-working'),
        label: L.chipWorking(counts.working),
        count: counts.working,
        status: Status.working,
        dot: p.run,
        compact: compact,
        line: line,
      ),
      // 준비 칩은 1 이상일 때만 보인다(잠깐 머무는 상태라 칸을 늘 차지하지 않게, 2026-12-02).
      if (counts.ready > 0) ...[
        if (vertical) gap,
        _CountChip(
          key: const ValueKey('topbar-ready'),
          label: L.chipReady(counts.ready),
          count: counts.ready,
          status: Status.starting,
          dot: p.ready,
          compact: compact,
          line: line,
        ),
      ],
      if (vertical) gap,
      _CountChip(
        key: const ValueKey('topbar-done'),
        label: L.chipDone(counts.done),
        count: counts.done,
        status: Status.idle,
        dot: p.ok,
        compact: compact,
        line: line,
      ),
    ];
    if (vertical) return Column(mainAxisSize: MainAxisSize.min, children: chips);
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (i, chip) in chips.indexed) ...[if (i > 0) SizedBox(width: line ? 10 : 6), chip],
        ],
      ),
    );
  }
}

/// [label] 안의 수 [n]만 [color]로 굵게. 이름은 바깥 스타일(흐린 색). 한·영 어순이 달라 수 위치를 찾는다.
TextSpan _countSpan(String label, int n, Color color) {
  final num = '$n';
  final i = label.indexOf(num);
  if (i < 0) return TextSpan(text: label);
  return TextSpan(
    children: [
      if (i > 0) TextSpan(text: label.substring(0, i)),
      TextSpan(text: num, style: TextStyle(color: color, fontWeight: FontWeight.w700)),
      if (i + num.length < label.length) TextSpan(text: label.substring(i + num.length)),
    ],
  );
}

/// 한 줄 글자 줄 높이(알약 칩과 같은 26).
const _lineHeight = 26.0;

/// 작업 중·완료 수 (표시만). 가로 줄이면 알약 없이 글자, 좁으면 상태 아이콘과 수만.
class _CountChip extends StatelessWidget {
  const _CountChip({
    super.key,
    required this.label,
    required this.count,
    required this.status,
    required this.dot,
    required this.compact,
    this.line = false,
  });
  final String label;
  final int count;

  /// 접힌 띠에서 색 점 대신 그릴 아이콘의 상태 (세션 줄 [StatusGlyph]와 같은 모양).
  final Status status;
  final Color dot;
  final bool compact;
  final bool line;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    if (line) {
      return Semantics(
        label: label,
        excludeSemantics: true,
        child: SizedBox(
          height: _lineHeight,
          child: Center(
            widthFactor: 1,
            child: Text.rich(
              _countSpan(label, count, dot),
              maxLines: 1,
              style: _InboxPill.lineStyle.copyWith(color: p.muted),
            ),
          ),
        ),
      );
    }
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
            _ChipIcon(status: status, color: dot),
            const SizedBox(width: 4),
            Text(compact ? '$count' : label, maxLines: 1, style: _InboxPill.style.copyWith(color: p.fg2)),
          ],
        ),
      ),
    );
  }
}

/// 칩 안 상태 아이콘. 색만으로는 무슨 수인지 몰라 세션 줄과 같은 모양을 쓴다(2026-12-08 사용자 요청).
class _ChipIcon extends StatelessWidget {
  const _ChipIcon({required this.status, required this.color});
  final Status status;
  final Color color;

  @override
  Widget build(BuildContext context) => Icon(StatusGlyph.iconOf(status), size: 13, color: color);
}

/// 대기 칩: 아이콘 + "대기 N" (좁으면 점과 "N"). 연결된 동안 늘 보인다. N>0이면 `hot` 색이고 누르면
/// 인박스 맨 위 세션 크게 보기. 0에서 생길 때 한 번만 짧게 커졌다 돌아온다("애니메이션 줄이기"면 생략).
class _InboxPill extends StatefulWidget {
  const _InboxPill({
    required this.count,
    required this.status,
    required this.compact,
    required this.onPressed,
    this.line = false,
  });
  final int count;

  /// 알약 안 아이콘의 상태.
  final Status status;
  final bool compact;
  final VoidCallback? onPressed;

  /// 가로 줄: 대기가 있을 때만 알약(점 없이), 없으면 다른 수처럼 글자.
  final bool line;

  static final style = F.text(size: 12, weight: 590);
  static final lineStyle = F.text(size: 12, weight: 500);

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
    final Widget pill;
    if (widget.line && !hot) {
      pill = SizedBox(
        height: _lineHeight,
        child: Center(
          widthFactor: 1,
          child: Text.rich(
            _countSpan(L.inboxWaiting(0), 0, p.fg2),
            maxLines: 1,
            style: _InboxPill.lineStyle.copyWith(color: p.muted),
          ),
        ),
      );
    } else if (widget.line) {
      pill = SizedBox(
        height: _lineHeight,
        child: Center(
          widthFactor: 1,
          // 채운 캡슐 없이 주황 글자 + 밑줄(2026-12-05 사용자 요청). 마우스를 올리면 밑줄이 굵어진다.
          child: Container(
            padding: EdgeInsets.only(top: 2, bottom: _hover ? 0 : 1),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: p.hot, width: _hover ? 2.5 : 1.5)),
            ),
            child: Text(L.inboxWaiting(widget.count), maxLines: 1, style: _InboxPill.style.copyWith(color: p.hot)),
          ),
        ),
      );
    } else {
      pill = Container(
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
            _ChipIcon(status: widget.status, color: hot ? p.hot : p.faint),
            const SizedBox(width: 4),
            Text(
              widget.compact ? '${widget.count}' : L.inboxWaiting(widget.count),
              maxLines: 1,
              style: _InboxPill.style.copyWith(color: hot ? p.hot : p.fg2),
            ),
          ],
        ),
      );
    }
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

/// 설정(⚙). 업데이트를 기다리면(새 버전이 있거나 받아 둠) 오른쪽 위에 점 (#273 U2: 머리 줄 알약 대신).
/// 점이 있을 때 누르면 셸이 설정 [업데이트] 칸을 연다. [rail]이면 접힌 띠의 30px 버튼, 아니면 사이드바 아래 줄 버튼.
class SettingsButton extends StatelessWidget {
  const SettingsButton({super.key, required this.onPressed, this.update, this.rail = false});
  final VoidCallback onPressed;
  final UpdateController? update;
  final bool rail;

  @override
  Widget build(BuildContext context) {
    final u = update;
    return ListenableBuilder(
      listenable: Listenable.merge([?u]),
      builder: (context, _) {
        final p = context.pal;
        final pending = updatePending(u);
        final tag = u?.staged?.version?.tag ?? u?.available?.tag;
        final tip = pending && tag != null ? '${L.settingsTitle} · ${L.updatePill(tag)}' : L.settingsTitle;
        final button = rail
            ? TopBarIconButton(
                key: const ValueKey('topbar-settings'),
                icon: Icons.settings_outlined,
                tooltip: tip,
                onPressed: onPressed,
              )
            : PwIconButton(key: const ValueKey('topbar-settings'), icon: Icons.settings_outlined, tooltip: tip, onPressed: onPressed);
        if (!pending) return button;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            button,
            Positioned(
              top: 3,
              right: 3,
              child: IgnorePointer(
                child: Container(
                  key: const ValueKey('settings-update-dot'),
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: p.brand,
                    shape: BoxShape.circle,
                    border: Border.all(color: p.panel, width: 1.5),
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
