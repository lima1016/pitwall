// 사용량·비용 대시보드 (DESIGN.md 8장 "사용량/비용 대시보드"·"모니터링 보드 레이아웃", 8.1 "M5.4 대시보드").
// 웹 web/src/components/Dashboard.tsx를 옮겼다. 상단 바의 [보드 | 대시보드] 전환과 돌아가기 칩도 여기 둔다.
// 본문은 앱만 토큰 중심으로 다시 짰다 (8.1 "가독성 개편 + 프로젝트별 토큰"): 요약 → 프로젝트별 토큰 → 모델별 → 프로젝트 상세.

import 'package:material_ui/material_ui.dart';

import '../i18n/ko.dart';
import '../state/board_controller.dart';
import '../state/dashboard_data.dart';
import '../state/dashboard_tokens.dart';
import '../state/usage_loader.dart';
import '../theme/tokens.dart';
import 'charts.dart';
import 'common.dart';
import 'dashboard_projects.dart';
import 'dashboard_token_chart.dart';

/// 대시보드 안 패딩·간격. 다른 화면의 8px 밀도 규칙 대신 넉넉하게 둔다 (DESIGN.md 8장).
const _pad = 20.0;
const _gap = S.s3;

// ---------------------------------------------------------------------------
// 상단 바
// ---------------------------------------------------------------------------

/// 상단 바의 [보드] [대시보드] 세그먼트 컨트롤. 테마 전환과 같은 모양이다.
class ViewSwitcher extends StatelessWidget {
  const ViewSwitcher({super.key, required this.controller});
  final BoardController controller;

  /// 창이 이보다 좁으면 라벨을 빼고 아이콘만 보인다(이름은 툴팁과 Semantics). 상단 바가 넘치지 않게 한다.
  static const compactBelow = 1100.0;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final compact = MediaQuery.sizeOf(context).width < compactBelow;
    Widget option(AppView v, String label, IconData icon) {
      final selected = controller.view == v;
      final pill = AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10, vertical: 4),
        decoration: BoxDecoration(
          color: selected ? p.surface : const Color(0x00000000),
          borderRadius: BorderRadius.circular(R.pill),
          border: Border.all(color: selected ? p.line : const Color(0x00000000)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: selected ? p.accent : p.muted),
            if (!compact) ...[
              const SizedBox(width: S.s1),
              Text(label, style: F.text(size: 12, weight: selected ? 590 : 400, color: selected ? p.fg : p.muted)),
            ],
          ],
        ),
      );
      return Semantics(
        button: true,
        selected: selected,
        label: '${Ko.viewLabel}: $label',
        excludeSemantics: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            key: ValueKey('view-${v.name}'),
            onTap: () => controller.setView(v),
            child: compact ? Tooltip(message: label, child: pill) : pill,
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: p.fillHover,
        borderRadius: BorderRadius.circular(R.pill),
        border: Border.all(color: p.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          option(AppView.board, Ko.viewBoard, Icons.view_column_outlined),
          option(AppView.dashboard, Ko.viewDashboard, Icons.space_dashboard_outlined),
        ],
      ),
    );
  }
}

/// 대시보드일 때 상단 바 왼쪽: 제목과, 크게 보던 세션이 있으면 돌아가기 칩.
class DashboardLeading extends StatelessWidget {
  const DashboardLeading({super.key, required this.controller});
  final BoardController controller;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final focused = controller.focused;
    return LayoutBuilder(
      builder: (context, box) {
        // 좁으면 제목을 빼고 칩에 자리를 준다 (보기 전환 토글이 이미 "대시보드"를 보여 준다).
        final showTitle = focused == null || box.maxWidth >= 280;
        return Row(
          children: [
            const SizedBox(width: S.s2),
            if (showTitle)
              Flexible(
                child: Text(
                  Ko.viewDashboard,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 14, weight: 590, color: p.fg),
                ),
              ),
            if (focused != null) ...[
              if (showTitle) const SizedBox(width: S.s3),
              Flexible(
                flex: 4,
                child: ResumeChip(name: focused.name, onTap: () => controller.setView(AppView.board)),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// "← 〈세션 이름〉(으)로 돌아가기". accent 반투명 pill, 이름이 길면 말줄임.
class ResumeChip extends StatefulWidget {
  const ResumeChip({super.key = const ValueKey('resume-chip'), required this.name, required this.onTap});
  final String name;
  final VoidCallback onTap;

  @override
  State<ResumeChip> createState() => _ResumeChipState();
}

class _ResumeChipState extends State<ResumeChip> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final label = Ko.resume(widget.name);
    final fg = _hover ? p.accentHover : p.accent;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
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
                    Icon(Icons.arrow_back, size: 13, color: fg),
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
              return Align(
                alignment: Alignment.centerLeft,
                widthFactor: 1,
                child: iconOnly ? Tooltip(message: label, child: chip) : chip,
              );
            },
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

class _DashboardState extends State<Dashboard> {
  late final UsageLoader _loader = UsageLoader(widget.controller.fetchUsage);

  List<String> get _ids => [for (final p in widget.controller.board.projects) p.id];

  @override
  void initState() {
    super.initState();
    _loader.load(_ids);
  }

  @override
  void didUpdateWidget(Dashboard old) {
    super.didUpdateWidget(old);
    // 프로젝트 목록이 바뀌었으면 다음 프레임에 다시 부른다 (빌드 중에 알리지 않는다).
    final ids = _ids;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loader.load(ids);
    });
  }

  @override
  void dispose() {
    _loader.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: _loader, builder: (context, _) => _body(context));

  Widget _body(BuildContext context) {
    final p = context.pal;
    final board = widget.controller.board;
    final projects = board.projects;
    final sessions = board.sessions;
    final loads = {for (final pr in projects) pr.id: _loader.of(pr.id)};
    final loaded = [
      for (final l in loads.values)
        if (l case UsageLoaded(:final usage)) usage,
    ];
    final totalCost = loaded.fold(0.0, (s, u) => s + u.totalCostUsd);
    final allModels = [for (final u in loaded) ...u.byModel];
    final tokens = TokenTotals.of(allModels);
    final anyFailed = loads.values.any((l) => l is UsageFailed);
    final all = countByGroup(sessions);
    final projectRows = projectTokenRows(projects, loads);
    final modelRows = modelTokenStackRows(mergeModels(allModels));

    return SingleChildScrollView(
      padding: const EdgeInsets.all(S.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 제목 줄
          Row(
            children: [
              Expanded(child: Text(Ko.dashTitle, style: F.text(size: 18, weight: 590, color: p.fg))),
              PwButton(label: Ko.dashRefresh, icon: Icons.refresh, kind: ButtonKind.secondary, onPressed: _loader.reload),
            ],
          ),
          const SizedBox(height: _pad),
          // 요약 줄: 총 토큰이 먼저, 비용은 맨 끝의 보조 정보.
          _Grid(
            minWidth: 150,
            equalHeight: true,
            children: [
              StatTile(
                valueKey: 'summary-tokens',
                value: formatCompact(tokens.all),
                tooltip: Ko.dashExactTokens(formatTokens(tokens.all)),
                label: _statLabel(p, Ko.dashTotalTokenTile),
              ),
              StatTile(
                valueKey: 'summary-waiting',
                value: '${all.waiting}',
                label: _statLabel(p, Ko.countWaiting),
                hot: all.waiting > 0,
              ),
              StatTile(valueKey: 'summary-working', value: '${all.working}', label: _statLabel(p, Ko.countWorking)),
              StatTile(valueKey: 'summary-done', value: '${all.done}', label: _statLabel(p, Ko.countDone)),
              StatTile(
                valueKey: 'dashboard-total',
                value: formatUsd(totalCost),
                muted: true,
                label: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: S.s2,
                  runSpacing: 2,
                  children: [_statLabel(p, Ko.dashTotalCost), const CostNote()],
                ),
              ),
            ],
          ),
          if (anyFailed) ...[
            const SizedBox(height: S.s3 - 4),
            Row(
              children: [
                Icon(Icons.info_outline, size: 13, color: p.muted),
                const SizedBox(width: S.s2),
                Expanded(child: Text(Ko.dashPartial, style: F.text(size: 12, color: p.muted))),
              ],
            ),
          ],
          const SizedBox(height: _gap),
          if (projects.isEmpty)
            DashPanel(
              child: _Empty(icon: Icons.folder_open_outlined, title: Ko.dashEmptyTitle, hint: Ko.dashEmpty),
            )
          else ...[
            // 핵심 패널: 어느 프로젝트가 토큰을 얼마나 썼나.
            DashPanel(
              key: const ValueKey('project-token-chart'),
              title: const PanelTitle(Ko.dashProjectTokens, costNote: true),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TokenLegend(key: const ValueKey('token-legend'), totals: tokens),
                  const SizedBox(height: S.s3 - 4),
                  TokenStackList(rows: projectRows),
                ],
              ),
            ),
            if (modelRows.isNotEmpty) ...[
              const SizedBox(height: _gap),
              DashPanel(
                key: const ValueKey('model-usage-panel'),
                title: const PanelTitle(Ko.dashModelUsage, costNote: true),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const TokenLegend(),
                    const SizedBox(height: S.s3 - 4),
                    TokenStackList(key: const ValueKey('model-token-chart'), rows: modelRows),
                  ],
                ),
              ),
            ],
            const SizedBox(height: _gap),
            DashPanel(
              key: const ValueKey('project-details'),
              title: const PanelTitle(Ko.dashProjectDetails),
              padding: S.s2,
              child: ProjectDetailList(rows: projectRows, projects: projects, sessions: sessions, loads: loads),
            ),
          ],
        ],
      ),
    );
  }

  Widget _statLabel(Palette p, String text) => Text(text, style: F.text(size: 12, weight: 510, color: p.muted));
}

// ---------------------------------------------------------------------------
// 조각들
// ---------------------------------------------------------------------------

/// 창 폭에 맞춰 열 수를 정하는 같은 폭 격자. 높이는 칸마다 다를 수 있고 위로 맞춘다.
class _Grid extends StatelessWidget {
  const _Grid({required this.children, required this.minWidth, this.equalHeight = false});
  final List<Widget> children;
  final double minWidth;
  static const gap = _gap;

  /// 한 줄의 칸 높이를 맞춘다. 안에 LayoutBuilder가 없는 칸(스탯 타일)에만 쓴다.
  final bool equalHeight;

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
            crossAxisAlignment: equalHeight ? CrossAxisAlignment.stretch : CrossAxisAlignment.start,
            children: [
              for (var j = 0; j < chunk.length; j++) ...[
                if (j > 0) const SizedBox(width: gap),
                SizedBox(width: width, child: chunk[j]),
              ],
            ],
          );
          rows.add(equalHeight ? IntrinsicHeight(child: row) : row);
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
      },
    );
  }
}

/// "(API 환산, 참고용)" + 정보 아이콘. 마우스를 올리면 설명. 정액제의 실제 청구액이 아니다 (DESIGN.md 8장).
class CostNote extends StatelessWidget {
  const CostNote({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Tooltip(
      message: Ko.costNoteTip,
      waitDuration: const Duration(milliseconds: 300),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.info_outline, size: 12, color: p.muted),
          const SizedBox(width: 3),
          // 좁은 타일에서는 줄을 바꾼다.
          Flexible(child: Text(Ko.costNote, style: F.text(size: 11, color: p.muted))),
        ],
      ),
    );
  }
}

/// Grafana식 패널: 제목 표시줄(작은 라벨 + 옅은 아래 테두리) + 내용. 그림자 없이 표면과 테두리로만 구분한다.
class DashPanel extends StatelessWidget {
  const DashPanel({super.key, this.title, this.trailing, required this.child, this.padding = _pad});
  final Widget? title;
  final Widget? trailing;
  final Widget child;
  final double padding;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(R.md),
        border: Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: _pad, vertical: 12),
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.lineSoft))),
              child: Row(
                children: [
                  Expanded(child: title!),
                  if (trailing != null) ...[const SizedBox(width: S.s2), trailing!],
                ],
              ),
            ),
          Padding(padding: EdgeInsets.all(padding), child: child),
        ],
      ),
    );
  }
}

/// 패널 제목: 작은 대문자 라벨. 비용 열이 있는 패널이면 안내를 붙인다.
class PanelTitle extends StatelessWidget {
  const PanelTitle(this.text, {super.key, this.costNote = false});
  final String text;
  final bool costNote;

  @override
  Widget build(BuildContext context) => Wrap(
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: S.s2,
    runSpacing: 2,
    children: [Label(text, upper: true), if (costNote) const CostNote()],
  );
}

/// 요약 숫자 하나 + 아래 라벨. 숫자는 22px로 작게, 축약했으면 정확한 값은 툴팁.
/// 입력 대기가 있으면 hot, 비용처럼 보조 정보면 muted.
class StatTile extends StatelessWidget {
  const StatTile({
    super.key,
    required this.value,
    required this.label,
    required this.valueKey,
    this.hot = false,
    this.muted = false,
    this.tooltip,
  });
  final String value;
  final Widget label;
  final String valueKey;
  final bool hot;
  final bool muted;
  final String? tooltip;

  static const valueSize = 22.0;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final color = hot ? p.hot : (muted ? p.fg2 : p.fg);
    Widget number = KeyedSubtree(
      key: ValueKey(valueKey),
      child: Text(
        value,
        maxLines: 1,
        style: tabular(F.text(size: valueSize, weight: 590, color: color, height: 1.15)).copyWith(letterSpacing: -0.3),
      ),
    );
    if (tooltip != null) {
      number = Tooltip(message: tooltip, waitDuration: const Duration(milliseconds: 300), child: number);
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: S.s3, vertical: 14),
      decoration: BoxDecoration(
        color: hot ? Color.alphaBlend(p.hotBg, p.surface) : p.surface,
        borderRadius: BorderRadius.circular(R.md),
        border: Border.all(color: hot ? p.hot.withValues(alpha: 0.4) : p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          label,
          const SizedBox(height: S.s1 + 2),
          // 아주 좁은 칸에서도 넘치지 않게 칸에 맞게 줄인다.
          FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: number),
        ],
      ),
    );
  }
}

/// 패널 안의 작은 빈 상태 (스크롤 안에 들어가므로 공용 EmptyState 대신 쓴다).
class _Empty extends StatelessWidget {
  const _Empty({required this.icon, required this.title, required this.hint});
  final IconData icon;
  final String title;
  final String hint;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: S.s2),
      child: Column(
        children: [
          Icon(icon, size: 32, color: p.faint),
          const SizedBox(height: S.s2 + 2),
          Text(title, textAlign: TextAlign.center, style: F.text(size: 13, weight: 590, color: p.fg2)),
          const SizedBox(height: S.s1),
          Text(hint, textAlign: TextAlign.center, style: F.text(size: 12, color: p.muted, height: 1.5)),
        ],
      ),
    );
  }
}
