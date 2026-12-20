// 앱 대시보드 (DESIGN.md 9장 M6.9 "대시보드 개편").
// 머리 줄(창 맨 위 줄: 제목 · 돌아가기 칩 · [새로고침]) → 앱 자원과 정리 용량 타일 → [디스크] 패널.
// 토큰·비용은 앱에서 보여 주지 않고 사용량 API도 부르지 않는다 (서버 API는 그대로).

import 'package:material_ui/material_ui.dart';

import '../api/usage_limits.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/dashboard_resources.dart';
import '../settings/app_settings.dart' show PerformanceMode;
import '../state/maintenance_loader.dart';
import '../state/usage_loader.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'dashboard_maintenance.dart';
import 'dashboard_usage.dart';
import 'race_standings.dart';
import 'terminal_pane.dart' show TerminalFontScope;
import 'top_bar.dart' show WindowTopRow;

/// 목업 `.dash`/`.panel`/`.tile` 간격: 좌우 28, 패널·타일 사이 16, 패널 본문 18, 제목 줄 12×16.
const _padX = 28.0;
const _gap = 16.0;
const _pad = 18.0;

/// "← 〈세션 이름〉(으)로 돌아가기". accent 반투명 pill, 이름이 길면 말줄임.
/// [label]·[icon]을 주면 같은 모양으로 다른 문구 (크게 보기의 답한 뒤 칩).
class ResumeChip extends StatefulWidget {
  const ResumeChip({
    super.key = const ValueKey('resume-chip'),
    required this.name,
    required this.onTap,
    this.label,
    this.icon = Icons.arrow_back,
  });
  final String name;
  final VoidCallback onTap;
  final String? label;
  final IconData icon;

  @override
  State<ResumeChip> createState() => _ResumeChipState();
}

class _ResumeChipState extends State<ResumeChip> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final label = widget.label ?? L.resume(widget.name);
    final fg = _hover ? p.accentHover : p.accent;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: PwFocusable(
          onActivate: widget.onTap,
          builder: (context, focused) => GestureDetector(
            onTap: widget.onTap,
            child: LayoutBuilder(
              builder: (context, box) {
                // 아주 좁으면 아이콘만 보이고 문구는 툴팁으로.
                final iconOnly = box.maxWidth < 96;
                final chip = AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  constraints: const BoxConstraints(maxWidth: 320),
                  padding: EdgeInsets.symmetric(horizontal: iconOnly ? 8 : 12, vertical: 4),
                  decoration: BoxDecoration(
                    color: p.accent.withValues(alpha: _hover ? 0.2 : 0.12),
                    borderRadius: BorderRadius.circular(R.pill),
                    border: Border.all(color: p.accent.withValues(alpha: 0.35)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(widget.icon, size: 13, color: fg),
                      if (!iconOnly) ...[
                        const SizedBox(width: S.s1 + 2),
                        Flexible(
                          child: Text(
                            label,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                            style: F.text(size: 12, weight: 510, color: fg),
                          ),
                        ),
                      ],
                    ],
                  ),
                );
                final ringed = focused
                    ? DecoratedBox(
                        position: DecorationPosition.foreground,
                        decoration: focusRing(context, R.pill),
                        child: chip,
                      )
                    : chip;
                return Align(
                  alignment: Alignment.centerLeft,
                  widthFactor: 1,
                  child: iconOnly ? Tooltip(message: label, child: ringed) : ringed,
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 대시보드 본문
// ---------------------------------------------------------------------------

class Dashboard extends StatefulWidget {
  const Dashboard({super.key, required this.controller});
  final BoardController controller;

  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> with WidgetsBindingObserver {
  late final _resources = DashboardResources(readMemory: _loader.sampleMemory);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resources.interval = Duration(
      seconds: switch (TerminalFontScope.maybeOf(context)?.performance) {
        PerformanceMode.eco => 10,
        PerformanceMode.smooth => 3,
        _ => 5,
      },
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      _resources.hide();
    }
  }

  void _refresh({bool force = false}) {
    _loader.refresh(force: force);
    _usage.refresh(force: force);
    final state = WidgetsBinding.instance.lifecycleState;
    if (state != AppLifecycleState.hidden && state != AppLifecycleState.paused && state != AppLifecycleState.detached) {
      _resources.measure();
    }
  }

  late final MaintenanceLoader _loader = MaintenanceLoader(widget.controller.maintenanceBackend());
  late final UsageLoader _usage = UsageLoader(
    ({refresh = false}) async => await widget.controller.api?.usageLimits(refresh: refresh) ?? UsageLimits.empty,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _epoch = widget.controller.connectionEpoch;
    _refresh();
  }

  /// 마지막으로 잰 연결 번호. 다시 연결되면 바뀐다.
  int _epoch = 0;

  @override
  void didUpdateWidget(Dashboard old) {
    super.didUpdateWidget(old);
    // 다시 연결됐으면 다음 프레임에 다시 잰다(끊긴 동안 실패한 결과가 남지 않게). 끊긴 동안은 부르지 않는다.
    final c = widget.controller;
    if (c.status != ConnectionStatus.open || c.connectionEpoch == _epoch) return;
    _epoch = c.connectionEpoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refresh();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _resources.dispose();
    _loader.dispose();
    _usage.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: _loader, builder: (context, _) => _body(context));

  Widget _body(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 머리 줄은 창 맨 위 줄을 겸한다(제목은 여기 한 번, 2026-12-05).
        // 열 때는 서버 캐시(45초), [새로고침]만 서버가 다시 잰다. 재거나 정리하는 중에는 끈다(서버가 409로 거절한다).
        WindowTopRow(
          child: _DashHead(
            controller: widget.controller,
            onRefresh: _loader.measuring ? null : () => _refresh(force: true),
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(_padX, 18, _padX, 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (context.pal.racing) ...[
                  RaceHeading(L.raceSystem),
                  const SizedBox(height: 12),
                ],
                RepaintBoundary(
                  child: ListenableBuilder(
                    listenable: _resources,
                    builder: (context, _) => MaintenanceTiles(loader: _loader, resources: _resources),
                  ),
                ),
                const SizedBox(height: _gap),
                DiskPanel(loader: _loader),
                ListenableBuilder(
                  listenable: _usage,
                  builder: (context, _) => _usage.value.isEmpty
                      ? const SizedBox.shrink()
                      : Padding(
                          padding: const EdgeInsets.only(top: _gap),
                          child: UsagePanel(limits: _usage.value),
                        ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 대시보드 머리 줄: 제목, 크게 보던 세션이 있으면 돌아가기 칩, 오른쪽 [새로고침].
class _DashHead extends StatelessWidget {
  const _DashHead({required this.controller, required this.onRefresh});
  final BoardController controller;
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final focused = controller.focused;
    return Row(
      key: const ValueKey('dash-head'),
      children: [
        const SizedBox(width: 14),
        // 제목 쪽이 남는 폭을 다 차지한다: [새로고침]은 창 버튼 바로 왼쪽.
        Expanded(
          child: Row(
            children: [
              // 제목은 누를 수 없다: 끌기·두 번 누르기가 아래 창 끌기 층으로 간다.
              Flexible(
                child: IgnorePointer(
                  child: Text(
                    L.dashManageTitle,
                    key: const ValueKey('dash-title'),
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: F.text(size: 14, weight: 650, color: p.fg),
                  ),
                ),
              ),
              if (focused != null) ...[
                const SizedBox(width: S.s3),
                Flexible(
                  flex: 4,
                  child: ResumeChip(name: focused.name, onTap: () => controller.setView(AppView.board)),
                ),
              ],
            ],
          ),
        ),
        PwIconButton(
          key: const ValueKey('dash-remeasure'),
          icon: Icons.refresh,
          tooltip: L.dashRemeasure,
          onPressed: onRefresh,
        ),
        const SizedBox(width: 8),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 조각들
// ---------------------------------------------------------------------------

/// 창 폭에 맞춰 열 수를 정하는 같은 폭 격자. 한 줄의 칸 높이를 맞추므로(IntrinsicHeight)
/// 안에 LayoutBuilder가 없는 칸(스탯 타일)에만 쓴다.
class DashGrid extends StatelessWidget {
  const DashGrid({super.key, required this.children, required this.minWidth});
  final List<Widget> children;
  final double minWidth;
  static const gap = _gap;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final cols = ((box.maxWidth + gap) / (minWidth + gap)).floor().clamp(1, children.length);
        final width = (box.maxWidth - gap * (cols - 1)) / cols;
        final rows = <Widget>[];
        for (var i = 0; i < children.length; i += cols) {
          final chunk = children.sublist(i, (i + cols).clamp(0, children.length));
          if (rows.isNotEmpty) rows.add(const SizedBox(height: gap));
          final row = Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var j = 0; j < chunk.length; j++) ...[
                if (j > 0) const SizedBox(width: gap),
                SizedBox(width: width, child: chunk[j]),
              ],
            ],
          );
          rows.add(IntrinsicHeight(child: row));
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
      },
    );
  }
}

/// 목업 `.panel`: 표면 + 1px 테두리(반경 10), 제목 줄(`.ph`: 12×16, 12.5px 600, 아래 구분선, 오른쪽 안내) + 본문(18).
class DashPanel extends StatelessWidget {
  const DashPanel({super.key, required this.title, this.trailing, required this.child});
  final String title;
  final Widget? trailing;
  final Widget child;

  static const radius = 10.0;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      decoration: BoxDecoration(
        color: p.cardFill,
        borderRadius: BorderRadius.circular(p.look.scenery ? R.lg : radius),
        border: Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: p.line)),
            ),
            // 오른쪽 끝에 기간 고르기 같은 조작 (목업 `.ph` space-between). 좁아서 안 들어가면 다음 줄로.
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: S.s2,
              runSpacing: S.s2,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 12.5, weight: 590, color: p.fg2),
                ),
                ?trailing,
              ],
            ),
          ),
          Padding(padding: const EdgeInsets.all(_pad), child: child),
        ],
      ),
    );
  }
}

/// 목업 `.tile`: 라벨(12px) → 큰 숫자(30px) → 부제(11.5px).
class StatTile extends StatelessWidget {
  const StatTile({
    super.key,
    required this.value,
    required this.label,
    required this.valueKey,
    this.forestIcon,
    this.sub,
    this.good = false,
    this.highlight = false,
  });
  final String value;
  final String label;
  final String valueKey;
  final IconData? forestIcon;
  final Widget? sub;

  /// 좋은 소식(지울 수 있는 용량 등)이면 숫자를 ok 색으로.
  final bool good;

  /// 방금 바뀐 값(정리 직후 등): ok 색 테두리.
  final bool highlight;

  static const valueSize = 30.0;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final number = KeyedSubtree(
      key: ValueKey(valueKey),
      child: Text(
        value,
        maxLines: 1,
        style: tabular(F.text(size: valueSize, weight: 650, color: good ? p.ok : p.fg, height: 1.2))
            .copyWith(letterSpacing: -0.6, fontStyle: p.racing ? FontStyle.italic : null),
      ),
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      decoration: BoxDecoration(
        color: p.cardFill,
        borderRadius: BorderRadius.circular(p.look.scenery ? R.lg : DashPanel.radius),
        border: Border.all(color: highlight ? p.ok.withValues(alpha: 0.45) : p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (p.look.scenery && forestIcon != null) ...[
                Icon(forestIcon, size: 17, color: good ? p.ok : p.run),
                const SizedBox(width: 7),
              ],
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 12, color: p.muted),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // 아주 좁은 칸에서도 넘치지 않게 칸에 맞게 줄인다.
          FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: number),
          if (sub != null) ...[const SizedBox(height: 2), sub!],
        ],
      ),
    );
  }
}
