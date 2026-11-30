// "프로젝트 상세" 패널: 프로젝트마다 접힌 줄, 누르면 토큰 네 종류의 정확한 값과 모든 모델 표
// (DESIGN.md 8.1 "M5.4 대시보드" → "가독성 개편 + 프로젝트별 토큰").

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../api/usage.dart';
import '../i18n/ko.dart';
import '../state/dashboard_data.dart';
import '../state/dashboard_tokens.dart';
import '../state/usage_loader.dart';
import '../theme/tokens.dart';
import 'charts.dart' show tabular;
import 'common.dart';
import 'dashboard_token_chart.dart';

/// 프로젝트 상세 목록. 순서는 `rows`(프로젝트별 토큰과 같은 순서)를 따른다.
class ProjectDetailList extends StatelessWidget {
  const ProjectDetailList({
    super.key,
    required this.rows,
    required this.projects,
    required this.sessions,
    required this.loads,
  });
  final List<TokenRow> rows;
  final List<ProjectSummary> projects;
  final List<Session> sessions;
  final Map<String, UsageLoad> loads;

  @override
  Widget build(BuildContext context) {
    final byId = {for (final p in projects) p.id: p};
    final p = context.pal;
    final items = [
      for (final r in rows)
        if (byId[r.key] case final project?)
          ProjectDetailRow(
            key: ValueKey('project-panel-${project.id}'),
            project: project,
            row: r,
            counts: countByGroup(sessions.where((s) => s.projectId == project.id)),
            load: loads[project.id] ?? const UsageLoading(),
          ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) Divider(height: 1, thickness: 1, color: p.lineSoft),
          items[i],
        ],
      ],
    );
  }
}

class ProjectDetailRow extends StatefulWidget {
  const ProjectDetailRow({
    super.key,
    required this.project,
    required this.row,
    required this.counts,
    required this.load,
  });
  final ProjectSummary project;
  final TokenRow row;
  final GroupCounts counts;
  final UsageLoad load;

  @override
  State<ProjectDetailRow> createState() => _ProjectDetailRowState();
}

class _ProjectDetailRowState extends State<ProjectDetailRow> {
  bool _open = false;

  void _toggle() => setState(() => _open = !_open);

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: _open,
          excludeSemantics: true,
          label: _semanticLabel(),
          onTap: _toggle,
          child: HoverSurface(
            key: ValueKey('project-toggle-${widget.project.id}'),
            noBorder: true,
            radius: R.sm,
            color: const Color(0x00000000),
            padding: const EdgeInsets.symmetric(horizontal: S.s2 + 4, vertical: 10),
            onTap: _toggle,
            child: _header(p),
          ),
        ),
        // 접혀 있으면 표를 만들지 않는다.
        if (_open)
          Padding(
            padding: const EdgeInsets.fromLTRB(36, S.s1, S.s2 + 4, S.s3),
            child: _body(p),
          ),
      ],
    );
  }

  String _semanticLabel() {
    final c = widget.counts;
    final r = widget.row;
    final tokens = r.tokens == null
        ? (r.status == RowStatus.loading ? Ko.dashLoading : Ko.dashNoData)
        : '${Ko.dashTotalTokenTile} ${formatTokens(r.total)}';
    return '${widget.project.name}, ${Ko.countWaiting} ${c.waiting}, ${Ko.countWorking} ${c.working}, '
        '${Ko.countDone} ${c.done}, $tokens';
  }

  Widget _header(Palette p) {
    final c = widget.counts;
    final r = widget.row;
    return LayoutBuilder(
      builder: (context, box) {
        final showCounts = box.maxWidth >= 480;
        return Row(
          children: [
            AnimatedRotation(
              turns: _open ? 0.25 : 0,
              duration: const Duration(milliseconds: 120),
              child: Icon(Icons.chevron_right, size: 16, color: p.muted),
            ),
            const SizedBox(width: S.s2),
            Expanded(
              child: Tooltip(
                message: widget.project.path,
                waitDuration: const Duration(milliseconds: 400),
                child: Text(
                  widget.project.name,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 13, weight: 590, color: p.fg),
                ),
              ),
            ),
            if (showCounts) ...[
              _count(p, Ko.dashShortWaiting, c.waiting, hot: c.waiting > 0),
              const SizedBox(width: S.s3),
              _count(p, Ko.dashShortWorking, c.working),
              const SizedBox(width: S.s3),
              _count(p, Ko.dashShortDone, c.done),
              const SizedBox(width: S.s4),
            ],
            SizedBox(
              width: 64,
              child: r.tokens == null
                  ? null
                  : Tooltip(
                      message: Ko.dashExactTokens(formatTokens(r.total)),
                      waitDuration: const Duration(milliseconds: 300),
                      child: Text(
                        formatCompact(r.total),
                        textAlign: TextAlign.right,
                        maxLines: 1,
                        style: tabular(F.text(size: 13, weight: 590, color: p.fg)),
                      ),
                    ),
            ),
            SizedBox(
              width: TokenStackList.costWidth,
              child: r.cost == null
                  ? null
                  : Tooltip(
                      message: Ko.costNoteTip,
                      waitDuration: const Duration(milliseconds: 300),
                      child: Text(
                        formatUsd(r.cost!),
                        textAlign: TextAlign.right,
                        maxLines: 1,
                        style: tabular(F.text(size: 12, color: p.muted)),
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }

  Widget _count(Palette p, String label, int n, {bool hot = false}) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(label, style: F.text(size: 12, color: p.muted)),
      const SizedBox(width: S.s1),
      Text('$n', style: tabular(F.text(size: 12, weight: 590, color: hot ? p.hot : p.fg2))),
    ],
  );

  Widget _body(Palette p) {
    final quiet = F.text(size: 12, color: p.muted);
    return switch (widget.load) {
      UsageLoading() => Text(Ko.dashLoading, style: quiet),
      UsageFailed(:final message) => Align(
        alignment: Alignment.centerLeft,
        child: Tooltip(message: Ko.dashFailed(message), child: Text(Ko.dashNoData, style: quiet)),
      ),
      UsageLoaded() when widget.row.tokens == null => Text(Ko.dashNoData, style: quiet),
      UsageLoaded(:final usage) => _detail(p, usage),
    };
  }

  Widget _detail(Palette p, ProjectUsage usage) {
    final t = TokenTotals.of(usage.byModel);
    final values = [t.input, t.output, t.cacheRead, t.cacheWrite];
    final kinds = tokenKinds(p);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: S.s5,
          runSpacing: S.s2,
          children: [
            for (var i = 0; i < kinds.length; i++)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Swatch(kinds[i].$2),
                      const SizedBox(width: 6),
                      Text(kinds[i].$1, style: F.text(size: 11, weight: 510, color: p.muted)),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(formatTokens(values[i]), style: tabular(F.text(size: 14, weight: 590, color: p.fg))),
                ],
              ),
          ],
        ),
        const SizedBox(height: S.s3),
        ModelTable(models: usage.byModel),
      ],
    );
  }
}

/// 모든 모델의 토큰 종류별 사용량과 비용 표. 좁으면 가로로 스크롤한다.
class ModelTable extends StatelessWidget {
  const ModelTable({super.key = const ValueKey('model-detail-table'), required this.models});
  final List<ModelUsage> models;

  static const _minWidth = 560.0;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final head = F.text(size: 11, weight: 510, color: p.muted);
    final numStyle = tabular(F.text(size: 12, color: p.fg2));
    Widget cell(Widget child, {bool right = true}) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: 7),
      child: Align(alignment: right ? Alignment.centerRight : Alignment.centerLeft, child: child),
    );
    Widget n(String v) => cell(Text(v, maxLines: 1, softWrap: false, style: numStyle));

    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth < _minWidth ? _minWidth : box.maxWidth;
        final table = SizedBox(
          width: width,
          child: Table(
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
                    cell(Text(formatUsd(m.costUsd), maxLines: 1, style: tabular(F.text(size: 12, color: p.muted)))),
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
