// 사용량·비용 대시보드 (DESIGN.md 8장 "사용량/비용 대시보드"·"모니터링 보드 레이아웃", 8.1 "M5.4 대시보드").
// 웹 web/src/components/Dashboard.tsx를 옮겼다. 상단 바의 [보드 | 대시보드] 전환과 돌아가기 칩도 여기 둔다.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../api/usage.dart';
import '../i18n/ko.dart';
import '../state/board_controller.dart';
import '../state/dashboard_data.dart';
import '../state/usage_loader.dart';
import '../theme/tokens.dart';
import 'charts.dart';
import 'common.dart';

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
    final total = loaded.fold(0.0, (s, u) => s + u.totalCostUsd);
    final allModels = [for (final u in loaded) ...u.byModel];
    final tokens = TokenTotals.of(allModels);
    final anyFailed = loads.values.any((l) => l is UsageFailed);
    final all = countByGroup(sessions);
    final costRows = projectCostRows(projects, loads);
    final merged = mergeModels(allModels);

    final stateSegments = [
      Segment(key: 'waiting', label: Ko.countWaiting, value: all.waiting.toDouble(), color: p.hot),
      Segment(key: 'working', label: Ko.countWorking, value: all.working.toDouble(), color: p.accent),
      Segment(key: 'done', label: Ko.countDone, value: all.done.toDouble(), color: p.ok),
    ];

    return SingleChildScrollView(
      padding: const EdgeInsets.all(S.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 제목 줄
          Row(
            children: [
              Expanded(child: Text(Ko.dashTitle, style: F.text(size: 20, weight: 590, color: p.fg))),
              PwButton(label: Ko.dashRefresh, icon: Icons.refresh, kind: ButtonKind.secondary, onPressed: _loader.reload),
            ],
          ),
          const SizedBox(height: S.s4),
          // 스탯 타일: 총 비용 · 상태별 수
          _Grid(
            minWidth: 180,
            equalHeight: true,
            children: [
              StatTile(
                valueKey: 'dashboard-total',
                value: formatUsd(total),
                label: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: S.s2,
                  runSpacing: 2,
                  children: [_statLabel(p, Ko.dashTotalCost), const CostNote()],
                ),
              ),
              StatTile(
                valueKey: 'summary-waiting',
                value: '${all.waiting}',
                label: _statLabel(p, Ko.countWaiting),
                hot: all.waiting > 0,
              ),
              StatTile(valueKey: 'summary-working', value: '${all.working}', label: _statLabel(p, Ko.countWorking)),
              StatTile(valueKey: 'summary-done', value: '${all.done}', label: _statLabel(p, Ko.countDone)),
            ],
          ),
          const SizedBox(height: S.s4),
          _SectionLabel(Ko.dashTotalTokens),
          const SizedBox(height: S.s2 + 2),
          _Grid(
            minWidth: 180,
            equalHeight: true,
            children: [
              StatTile(valueKey: 'tokens-input', value: formatTokens(tokens.input), label: _statLabel(p, Ko.tokenInput)),
              StatTile(
                valueKey: 'tokens-output',
                value: formatTokens(tokens.output),
                label: _statLabel(p, Ko.tokenOutput),
              ),
              StatTile(
                valueKey: 'tokens-cache-read',
                value: formatTokens(tokens.cacheRead),
                label: _statLabel(p, Ko.tokenCacheRead),
              ),
              StatTile(
                valueKey: 'tokens-cache-write',
                value: formatTokens(tokens.cacheWrite),
                label: _statLabel(p, Ko.tokenCacheWrite),
              ),
            ],
          ),
          if (all.total > 0) ...[
            const SizedBox(height: _gap),
            DashPanel(
              title: const PanelTitle(Ko.dashStatusChart),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  StackedBar(
                    segments: stateSegments,
                    semanticLabel:
                        '${Ko.dashStatusChart}: ${stateSegments.map((s) => '${s.label} ${s.value.toInt()}').join(', ')}',
                  ),
                  const SizedBox(height: S.s3),
                  _Legend(items: [for (final s in stateSegments) (s.color, s.label, '${s.value.toInt()}')]),
                ],
              ),
            ),
          ],
          if (anyFailed) ...[
            const SizedBox(height: _gap),
            Row(
              children: [
                Icon(Icons.info_outline, size: 14, color: p.hot),
                const SizedBox(width: S.s2),
                Expanded(child: Text(Ko.dashPartial, style: F.text(size: 13, color: p.muted))),
              ],
            ),
          ],
          if (merged.isNotEmpty) ...[
            const SizedBox(height: _gap),
            _ModelOverview(key: const ValueKey('model-usage-panel'), merged: merged),
          ],
          if (costRows.isNotEmpty) ...[
            const SizedBox(height: _gap),
            DashPanel(
              key: const ValueKey('project-cost-chart'),
              title: const PanelTitle(Ko.dashByProject, costNote: true),
              child: BarList(rows: costRows),
            ),
          ],
          const SizedBox(height: S.s4),
          _SectionLabel(Ko.dashProjects),
          const SizedBox(height: S.s2 + 2),
          if (projects.isEmpty)
            DashPanel(
              child: _Empty(icon: Icons.folder_open_outlined, title: Ko.dashEmptyTitle, hint: Ko.dashEmpty),
            )
          else
            _Grid(
              minWidth: 360,
              gap: 20,
              children: [
                for (final pr in projects)
                  ProjectPanel(
                    key: ValueKey('project-panel-${pr.id}'),
                    project: pr,
                    counts: countByGroup(sessions.where((s) => s.projectId == pr.id)),
                    load: loads[pr.id] ?? const UsageLoading(),
                  ),
              ],
            ),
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
  const _Grid({required this.children, required this.minWidth, this.gap = _gap, this.equalHeight = false});
  final List<Widget> children;
  final double minWidth;
  final double gap;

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
          if (rows.isNotEmpty) rows.add(SizedBox(height: gap));
          final row = Row(
            crossAxisAlignment: equalHeight ? CrossAxisAlignment.stretch : CrossAxisAlignment.start,
            children: [
              for (var j = 0; j < chunk.length; j++) ...[
                if (j > 0) SizedBox(width: gap),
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

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) =>
      Text(text, style: F.text(size: 12, weight: 590, color: context.pal.muted).copyWith(letterSpacing: 0.3));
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
          Text(Ko.costNote, style: F.text(size: 11, color: p.muted)),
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

/// 패널 제목: 작은 대문자 라벨. 비용 패널이면 안내를 붙인다.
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

/// 큰 숫자 하나 + 아래 작은 라벨. 입력 대기가 있으면 hot.
class StatTile extends StatelessWidget {
  const StatTile({super.key, required this.value, required this.label, required this.valueKey, this.hot = false});
  final String value;
  final Widget label;
  final String valueKey;
  final bool hot;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.all(_pad),
      decoration: BoxDecoration(
        color: hot ? Color.alphaBlend(p.hotBg, p.surface) : p.surface,
        borderRadius: BorderRadius.circular(R.md),
        border: Border.all(color: hot ? p.hot.withValues(alpha: 0.4) : p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 긴 숫자(큰 비용)는 줄이지 않고 칸에 맞게 작게 그린다.
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: KeyedSubtree(
              key: ValueKey(valueKey),
              child: Text(
                value,
                maxLines: 1,
                style: tabular(
                  F.text(size: 34, weight: 590, color: hot ? p.hot : p.fg, height: 1.1),
                ).copyWith(letterSpacing: -0.8),
              ),
            ),
          ),
          const SizedBox(height: S.s2),
          label,
        ],
      ),
    );
  }
}

/// 범례: 색 점 + 라벨 + 값.
class _Legend extends StatelessWidget {
  const _Legend({required this.items});
  final List<(Color, String, String)> items;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Wrap(
      spacing: S.s4,
      runSpacing: S.s2,
      children: [
        for (final (color, label, value) in items)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _Swatch(color),
              const SizedBox(width: S.s2),
              Text(label, style: F.text(size: 12, color: p.muted)),
              const SizedBox(width: S.s1 + 2),
              Text(value, style: tabular(F.text(size: 12, weight: 590, color: p.fg))),
            ],
          ),
      ],
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch(this.color);
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2)),
  );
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

/// "모델별 사용량": 전 프로젝트 합산 모델별 비용·토큰 막대. 넓으면 나란히.
class _ModelOverview extends StatelessWidget {
  const _ModelOverview({super.key, required this.merged});
  final List<MergedModel> merged;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget block(Key key, String title, Widget note, List<BarRow> rows) => Column(
      key: key,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: S.s2,
          runSpacing: 2,
          children: [Text(title, style: F.text(size: 13, weight: 590, color: p.fg2)), note],
        ),
        const SizedBox(height: S.s3),
        BarList(rows: rows),
      ],
    );
    final cost = block(const ValueKey('model-cost-chart'), Ko.dashModelCostChart, const CostNote(), modelCostRows(merged));
    final tokens = block(
      const ValueKey('model-token-chart'),
      Ko.dashModelTokenChart,
      Text(Ko.dashModelTokenHint, style: F.text(size: 11, color: p.muted)),
      modelTokenRows(merged),
    );
    return DashPanel(
      title: const PanelTitle(Ko.dashModelUsage),
      child: LayoutBuilder(
        builder: (context, box) => box.maxWidth >= 760
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: cost),
                  const SizedBox(width: S.s5),
                  Expanded(child: tokens),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [cost, const SizedBox(height: S.s4), tokens],
              ),
      ),
    );
  }
}

/// 프로젝트 패널: 제목 줄(이름, 비용) + 상태 미니 타일 → 토큰 미니 타일 → 모델별 막대와 표 → 자세히 보기.
class ProjectPanel extends StatefulWidget {
  const ProjectPanel({super.key, required this.project, required this.counts, required this.load});
  final ProjectSummary project;
  final GroupCounts counts;
  final UsageLoad load;

  @override
  State<ProjectPanel> createState() => _ProjectPanelState();
}

class _ProjectPanelState extends State<ProjectPanel> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final load = widget.load;
    final c = widget.counts;
    return DashPanel(
      title: Tooltip(
        message: widget.project.path,
        waitDuration: const Duration(milliseconds: 400),
        child: Text(
          widget.project.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: F.text(size: 14, weight: 590, color: p.fg),
        ),
      ),
      trailing: load is UsageLoaded
          ? Tooltip(
              message: Ko.costNoteTip,
              waitDuration: const Duration(milliseconds: 300),
              child: Text(
                formatUsd(load.usage.totalCostUsd),
                style: tabular(F.text(size: 15, weight: 590, color: p.fg)),
              ),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: _MiniTile(label: Ko.countWaiting, value: '${c.waiting}', hot: c.waiting > 0)),
              const SizedBox(width: S.s2),
              Expanded(child: _MiniTile(label: Ko.countWorking, value: '${c.working}')),
              const SizedBox(width: S.s2),
              Expanded(child: _MiniTile(label: Ko.countDone, value: '${c.done}')),
            ],
          ),
          const SizedBox(height: S.s3),
          switch (load) {
            UsageLoading() => Text(Ko.dashLoading, style: F.text(size: 13, color: p.muted)),
            UsageFailed(:final message) => Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(Icons.error_outline, size: 14, color: p.bad),
                ),
                const SizedBox(width: S.s2),
                Expanded(child: Text(Ko.dashFailed(message), style: F.text(size: 13, color: p.bad))),
              ],
            ),
            UsageLoaded(:final usage) => _detail(p, usage),
          },
        ],
      ),
    );
  }

  Widget _detail(Palette p, ProjectUsage usage) {
    if (usage.byModel.isEmpty) {
      return _Empty(icon: Icons.bar_chart, title: Ko.dashNoUsage, hint: Ko.dashNoUsageHint);
    }
    final t = TokenTotals.of(usage.byModel);
    final b = modelBreakdown(usage.byModel);
    final colors = [p.series1, p.series2, p.series3];
    final segments = [
      for (var i = 0; i < b.top.length; i++)
        Segment(key: b.top[i].model, label: b.top[i].model, value: b.top[i].costUsd, color: colors[i]),
      if (b.rest > 0) Segment(key: '\u0000other', label: Ko.dashOtherModels, value: b.otherCost, color: p.series4),
    ];
    final segTotal = segments.fold(0.0, (s, e) => s + e.value);
    String pct(double v) => segTotal > 0 ? '${(v / segTotal * 100).round()}%' : '0%';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Grid(
          minWidth: 96,
          gap: S.s2,
          children: [
            _MiniTile(label: Ko.tokenInput, value: formatTokens(t.input)),
            _MiniTile(label: Ko.tokenOutput, value: formatTokens(t.output)),
            _MiniTile(label: Ko.tokenCacheRead, value: formatTokens(t.cacheRead)),
            _MiniTile(label: Ko.tokenCacheWrite, value: formatTokens(t.cacheWrite)),
          ],
        ),
        const SizedBox(height: S.s3),
        Divider(height: 1, thickness: 1, color: p.lineSoft),
        const SizedBox(height: S.s3),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: S.s2,
          runSpacing: 2,
          children: [Text(Ko.dashModels, style: F.text(size: 12, weight: 590, color: p.fg2)), const CostNote()],
        ),
        const SizedBox(height: S.s3),
        if (segTotal > 0) ...[
          StackedBar(
            segments: segments,
            height: 10,
            semanticLabel:
                '${Ko.dashModels}: ${segments.map((s) => '${s.label} ${formatUsd(s.value)} (${pct(s.value)})').join(', ')}',
          ),
          const SizedBox(height: S.s3),
        ],
        for (var i = 0; i < b.top.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: S.s1 + 2),
            child: Row(
              children: [
                _Swatch(colors[i]),
                const SizedBox(width: S.s2),
                Expanded(
                  child: Tooltip(
                    message: b.top[i].model,
                    waitDuration: const Duration(milliseconds: 400),
                    child: Text(
                      b.top[i].model,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: F.code(size: 12, color: p.fg2),
                    ),
                  ),
                ),
                const SizedBox(width: S.s2),
                Text(formatUsd(b.top[i].costUsd), style: tabular(F.text(size: 13, weight: 510, color: p.fg))),
              ],
            ),
          ),
        if (b.rest > 0)
          Padding(
            padding: const EdgeInsets.only(bottom: S.s1 + 2),
            child: Row(
              children: [
                _Swatch(p.series4),
                const SizedBox(width: S.s2),
                Text(Ko.dashMoreModels(b.rest), style: F.text(size: 12, color: p.muted)),
              ],
            ),
          ),
        const SizedBox(height: S.s2),
        Align(
          alignment: Alignment.centerLeft,
          child: Semantics(
            expanded: _open,
            child: PwButton(
              label: Ko.dashModelDetails,
              icon: _open ? Icons.expand_less : Icons.expand_more,
              kind: ButtonKind.secondary,
              onPressed: () => setState(() => _open = !_open),
            ),
          ),
        ),
        // 접혀 있으면 표를 만들지 않는다.
        if (_open) ...[const SizedBox(height: S.s3), _ModelTable(models: usage.byModel)],
      ],
    );
  }
}

class _MiniTile extends StatelessWidget {
  const _MiniTile({required this.label, required this.value, this.hot = false});
  final String label;
  final String value;
  final bool hot;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: hot ? p.hotBg : p.panel,
        borderRadius: BorderRadius.circular(R.sm),
        border: Border.all(color: hot ? p.hot.withValues(alpha: 0.35) : p.lineSoft),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              style: tabular(F.text(size: 18, weight: 590, color: hot ? p.hot : p.fg)),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: F.text(size: 11, weight: 510, color: p.muted),
          ),
        ],
      ),
    );
  }
}

/// "모델별 자세히 보기" 표: 모든 모델의 토큰 종류별 사용량과 비용. 좁으면 가로로 스크롤한다.
class _ModelTable extends StatelessWidget {
  const _ModelTable({required this.models});
  final List<ModelUsage> models;

  static const _minWidth = 560.0;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final head = F.text(size: 11, weight: 510, color: p.muted);
    final numStyle = tabular(F.text(size: 12, color: p.fg2));
    Widget cell(Widget child, {bool right = true}) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: S.s2),
      child: Align(alignment: right ? Alignment.centerRight : Alignment.centerLeft, child: child),
    );
    Widget n(String v) => cell(Text(v, maxLines: 1, softWrap: false, style: numStyle));

    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth < _minWidth ? _minWidth : box.maxWidth;
        final table = SizedBox(
          width: width,
          child: Table(
            key: const ValueKey('model-detail-table'),
            columnWidths: const {0: FlexColumnWidth(2.2)},
            defaultColumnWidth: const FlexColumnWidth(1),
            defaultVerticalAlignment: TableCellVerticalAlignment.middle,
            children: [
              TableRow(
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
                children: [
                  cell(Text(Ko.dashModelCol, style: head), right: false),
                  cell(Text(Ko.tokenInput, style: head)),
                  cell(Text(Ko.tokenOutput, style: head)),
                  cell(Text(Ko.tokenCacheRead, style: head)),
                  cell(Text(Ko.tokenCacheWrite, style: head)),
                  cell(Text(Ko.dashCostCol, style: head)),
                ],
              ),
              for (final m in models)
                TableRow(
                  decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.lineSoft))),
                  children: [
                    cell(
                      Tooltip(
                        message: m.model,
                        waitDuration: const Duration(milliseconds: 400),
                        child: Text(
                          m.model,
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: F.code(size: 12, color: p.fg),
                        ),
                      ),
                      right: false,
                    ),
                    n(formatTokens(m.inputTokens)),
                    n(formatTokens(m.outputTokens)),
                    n(formatTokens(m.cacheReadTokens)),
                    n(formatTokens(m.cacheCreationTokens)),
                    cell(Text(formatUsd(m.costUsd), maxLines: 1, style: tabular(F.text(size: 12, weight: 590, color: p.fg)))),
                  ],
                ),
            ],
          ),
        );
        return box.maxWidth < _minWidth
            ? SingleChildScrollView(scrollDirection: Axis.horizontal, child: table)
            : table;
      },
    );
  }
}
