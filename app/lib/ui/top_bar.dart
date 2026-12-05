// 창 틀 (DESIGN.md 8장 "상단 바 없음", 2026-12-05 상단 바 없앰, 목업 안 B).
// - 사이드바 머리([SidebarHeader]): 로고 · 설정 · 사이드바 접기. 세션 수 줄([SidebarSessionCounts])은 사이드바 맨 아래.
// - 접힌 띠([SidebarRail]): 펴기 · 세로 칩(수만) · 맨 아래 설정.
// - 창 버튼 줄([WindowStrip]): 가운데 영역 위 32px, 업데이트 알약(M6.6) · 창 버튼.
// 화면 전환([대시보드]·[◆ Jira])은 사이드바 화면 메뉴에 있다(M6.5-J3). 찾기 자리·[+ 새 세션]·앱 단축키는 없다(13장).
// 빈 곳은 창 끌기 영역이다(WindowDragArea). 세션 수 칩은 사용자가 누를 때만 동작하고, 권한 응답은 하지 않는다.

import 'package:material_ui/material_ui.dart';

import '../diag/diag_recorder.dart';
import '../i18n/strings.dart';
import '../notify/desktop_shell.dart';
import '../state/board_controller.dart';
import '../state/dashboard_data.dart';
import '../state/inbox.dart';
import '../theme/tokens.dart';
import '../update/update_controller.dart';
import 'add_project_dialog.dart';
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
                          const BrandMark(size: 18),
                          const SizedBox(width: 8),
                          Text(
                            L.appName,
                            maxLines: 1,
                            style: F.text(size: 13.5, weight: 590, color: p.fg).copyWith(letterSpacing: -0.13),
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

/// 펼친 사이드바 맨 아래 세션 수 줄(대기·작업·준비·완료). 한 줄 글자 줄(2026-12-05 사용자 결정, 시안 D),
/// 라벨은 늘 보인다(8장 "색만으로 구분하지 않는다"). 연결되지 않았으면 그리지 않는다.
class SidebarSessionCounts extends StatelessWidget {
  const SidebarSessionCounts({super.key, required this.controller});
  final BoardController controller;

  @override
  Widget build(BuildContext context) {
    if (!_live(controller)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: _SessionChips(
        key: const ValueKey('topbar-right'),
        controller: controller,
        counts: countByGroup(controller.board.sessions),
        compact: false,
      ),
    );
  }
}

/// 접힌 사이드바 자리의 좁은 띠: 펴기, 세로로 놓은 세션 수 칩(수만), 맨 아래 설정.
class SidebarRail extends StatelessWidget {
  const SidebarRail({super.key, required this.controller, this.chrome, this.onOpenSettings, this.onExpand});
  final BoardController controller;
  final WindowChrome? chrome;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onExpand;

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
        color: p.panel,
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
                child: TopBarIconButton(
                  key: const ValueKey('topbar-settings'),
                  icon: Icons.settings_outlined,
                  tooltip: L.settingsTitle,
                  onPressed: settings,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 창 버튼 줄에 들어가는 것(창, 업데이트). 셸이 가운데 영역 위에 두고, 크게 보기 한 칸은 탭 줄 끝에 직접 그린다.
class WindowStripScope extends InheritedWidget {
  const WindowStripScope({super.key, required this.controller, this.chrome, this.update, required super.child});
  final BoardController controller;
  final WindowChrome? chrome;
  final UpdateController? update;

  static WindowStripScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<WindowStripScope>();

  @override
  bool updateShouldNotify(WindowStripScope old) =>
      controller != old.controller || chrome != old.chrome || update != old.update;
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
        color: p.panel,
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

/// 가운데 영역 위 줄: 업데이트 알약 · 창 버튼. 둘 다 없으면(테스트 셸) 줄이 없다.
class WindowStrip extends StatelessWidget {
  const WindowStrip({super.key, required this.controller, this.chrome, this.update});
  final BoardController controller;
  final WindowChrome? chrome;

  /// 앱 안 업데이트 (DESIGN.md M6.6). 새 버전이 있으면 창 버튼 왼쪽에 알약.
  final UpdateController? update;

  @override
  Widget build(BuildContext context) => WindowStripTrailing(
    controller: controller,
    chrome: chrome,
    update: update,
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

/// 창 버튼 줄 오른쪽 묶음: 진단 기록 알약 · 업데이트 알약 · 창 버튼. 보일 것이 없으면 [builder]를 부르지 않는다.
class WindowStripTrailing extends StatelessWidget {
  const WindowStripTrailing({
    super.key,
    required this.controller,
    this.chrome,
    this.update,
    this.height = WindowStripMetrics.height,
    required this.builder,
  });
  final BoardController controller;
  final WindowChrome? chrome;
  final UpdateController? update;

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
          update: scope.update,
          height: height,
          builder: builder,
        );

  @override
  Widget build(BuildContext context) {
    final chrome = this.chrome;
    final u = update;
    return ListenableBuilder(
      listenable: Listenable.merge([diag, ?u]),
      builder: (context, _) {
        final pill = u != null && u.canInstall ? _UpdatePillModel.of(context, u, controller) : null;
        final recording = diag.active;
        if (chrome == null && pill == null && !recording) return const SizedBox.shrink();
        return builder(
          context,
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (recording) ...[const DiagPill(), const SizedBox(width: 10)],
              if (pill != null) ...[
                _UpdatePill(label: pill.label, tooltip: pill.tooltip, compact: false, onPressed: pill.onPressed),
                const SizedBox(width: 6),
              ],
              if (chrome != null) WindowButtons(chrome: chrome, height: height),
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
        compact: compact,
        line: line,
        onPressed: inbox.isEmpty ? null : () => controller.openSession(inbox.first),
      ),
      if (vertical) gap,
      _CountChip(
        key: const ValueKey('topbar-working'),
        label: L.chipWorking(counts.working),
        count: counts.working,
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

/// 작업 중·완료 수 (표시만). 가로 줄이면 알약 없이 글자, 좁으면 점과 수만.
class _CountChip extends StatelessWidget {
  const _CountChip({
    super.key,
    required this.label,
    required this.count,
    required this.dot,
    required this.compact,
    this.line = false,
  });
  final String label;
  final int count;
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
            SizedBox(
              width: 6,
              height: 6,
              child: DecoratedBox(decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
            ),
            const SizedBox(width: 6),
            Text(compact ? '$count' : label, maxLines: 1, style: _InboxPill.style.copyWith(color: p.fg2)),
          ],
        ),
      ),
    );
  }
}

/// 대기 칩: 점 + "대기 N" (좁으면 점과 "N"). 연결된 동안 늘 보인다. N>0이면 `hot` 색이고 누르면
/// 인박스 맨 위 세션 크게 보기. 0에서 생길 때 한 번만 짧게 커졌다 돌아온다("애니메이션 줄이기"면 생략).
class _InboxPill extends StatefulWidget {
  const _InboxPill({required this.count, required this.compact, required this.onPressed, this.line = false});
  final int count;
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
            SizedBox(
              width: 6,
              height: 6,
              child: DecoratedBox(
                decoration: BoxDecoration(color: hot ? p.hot : p.faint, shape: BoxShape.circle),
              ),
            ),
            const SizedBox(width: 6),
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

/// 새 버전 알림 알약 (DESIGN.md M6.6 "화면"): `brand` 바탕. 누르면 업데이트 확인창. 좁으면 아이콘만.
/// 업데이트 알약 내: 새 버전 있음 = 내려받기, 준비 중 = 진행(눌러도 아무것도
/// 안 함), 준비됨 = [다시 시작해서 업데이트](적용 확인창). 그 밖에는 알약이 없다.
class _UpdatePillModel {
  const _UpdatePillModel(this.label, this.tooltip, this.onPressed);
  final String label;
  final String tooltip;
  final VoidCallback? onPressed;

  static _UpdatePillModel? of(BuildContext context, UpdateController u, BoardController controller) {
    if (u.staged != null) return _UpdatePillModel(L.updateApply, L.updateApplyTip, () => confirmApply(context, u, controller));
    if (u.phase == UpdatePhase.preparing) {
      final p = u.progress;
      return _UpdatePillModel(p == null ? L.updatePreparing : L.updateDownloading((p * 100).round()), L.updatePillTip, null);
    }
    final v = u.available;
    if (v != null) return _UpdatePillModel(L.updatePill(v.tag), L.updatePillTip, () => startUpdate(context, u));
    return null;
  }
}

class _UpdatePill extends StatefulWidget {
  const _UpdatePill({required this.label, required this.tooltip, required this.compact, required this.onPressed});
  final String label;
  final String tooltip;
  final bool compact;

  /// null이면 내려받는 중이라 눌러도 아무것도 하지 않는다.
  final VoidCallback? onPressed;

  static final style = F.text(size: 12, weight: 590);

  @override
  State<_UpdatePill> createState() => _UpdatePillState();
}

class _UpdatePillState extends State<_UpdatePill> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final enabled = widget.onPressed != null;
    return Tooltip(
      message: widget.tooltip,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: widget.label,
        child: MouseRegion(
          cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            key: const ValueKey('topbar-update'),
            onTap: widget.onPressed,
            child: Container(
              height: 26,
              padding: EdgeInsets.symmetric(horizontal: widget.compact ? 7 : 10),
              decoration: BoxDecoration(
                color: _hover && enabled ? p.accentHover : p.brand,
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
