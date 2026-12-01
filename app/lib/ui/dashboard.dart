// 사용량·비용 대시보드 (DESIGN.md 8장 "사용량/비용 대시보드"·"모니터링 보드 레이아웃", 8.1 "M5.4 대시보드").
// 웹 web/src/components/Dashboard.tsx를 옮겼다. 상단 바의 [보드 | 대시보드] 전환과 돌아가기 칩도 여기 둔다.
// 본문은 앱만 토큰 중심으로 다시 짰고 (8.1 "가독성 개편 + 프로젝트별 토큰"), M6.0에서 목업 `#dash` 모양으로 맞췄다:
// 머리줄 → 스탯 타일 4개 → [모델별 | 프로젝트별] 패널 → 프로젝트 상세 패널 (8.1 "M6.0 UI 개편" 대시보드).

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/dashboard_data.dart';
import '../state/dashboard_tokens.dart';
import '../state/usage_loader.dart';
import '../theme/tokens.dart';
import 'charts.dart';
import 'common.dart';
import 'dashboard_projects.dart';
import 'dashboard_token_chart.dart';

/// 목업 `.dash`/`.panel`/`.tile` 간격: 좌우 28, 패널·타일 사이 16, 패널 본문 18, 제목 줄 12×16.
const _padX = 28.0;
const _gap = 16.0;
const _pad = 18.0;

/// 이 폭 이상이면 모델별·프로젝트별 패널을 나란히 (목업 `.charts` 1.4fr 1fr).
const _sideBySide = 880.0;

// ---------------------------------------------------------------------------
// 상단 바
// ---------------------------------------------------------------------------

// [보드] [대시보드] 전환은 M6.0부터 상단 바 탭이다 (top_bar.dart).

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
                  L.viewDashboard,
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
                    ? DecoratedBox(position: DecorationPosition.foreground, decoration: focusRing(context, R.pill), child: chip)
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

class _DashboardState extends State<Dashboard> {
  late final UsageLoader _loader = UsageLoader(widget.controller.fetchUsage);

  List<String> get _ids => [for (final p in widget.controller.board.projects) p.id];

  @override
  void initState() {
    super.initState();
    _loader.load(_ids, epoch: widget.controller.connectionEpoch);
  }

  @override
  void didUpdateWidget(Dashboard old) {
    super.didUpdateWidget(old);
    // 프로젝트 목록이 바뀌었거나 다시 연결됐으면 다음 프레임에 다시 부른다 (빌드 중에 알리지 않는다).
    // 끊긴 동안(reconnecting)은 부르지 않는다: 다시 열리면 번호가 바뀌어 그때 부른다.
    final c = widget.controller;
    if (c.status != ConnectionStatus.open) return;
    final ids = _ids;
    final epoch = c.connectionEpoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loader.load(ids, epoch: epoch);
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
    final permission = sessions.where((s) => s.status == Status.needsPermission).length;
    final input = sessions.where((s) => s.status == Status.needsInput).length;
    final projectRows = projectTokenRows(projects, loads);
    final modelRows = modelTokenStackRows(mergeModels(allModels));

    // 프로젝트별 토큰: 범례(전체 합계 포함) + 쌓은 막대. 비용 열이 있어 머리줄에 참고값 안내.
    final projectPanel = DashPanel(
      key: const ValueKey('project-token-chart'),
      title: L.dashProjectTokens,
      trailing: const CostNote(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TokenLegend(key: const ValueKey('token-legend'), totals: tokens),
          const SizedBox(height: S.s3),
          TokenStackList(rows: projectRows),
        ],
      ),
    );
    final modelPanel = modelRows.isEmpty
        ? null
        : DashPanel(
            key: const ValueKey('model-usage-panel'),
            title: L.dashModelUsage,
            trailing: const CostNote(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const TokenLegend(),
                const SizedBox(height: S.s3),
                TokenStackList(key: const ValueKey('model-token-chart'), rows: modelRows),
              ],
            ),
          );

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(_padX, 18, _padX, 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _DashHead(projects: projects.length, onRefresh: _loader.reload),
          const SizedBox(height: 14),
          // 스탯 타일 4개 (목업 `.tiles`). 값은 이미 있는 데이터로만 만든다.
          _Grid(
            minWidth: 170,
            equalHeight: true,
            children: [
              StatTile(
                valueKey: 'summary-sessions',
                label: L.dashSessionsTile,
                value: '${sessions.length}',
                sub: _sub(p, '${L.countWorking} ${all.working} · ${L.countDone} ${all.done}'),
              ),
              StatTile(
                valueKey: 'summary-tokens',
                label: L.dashTokensTile,
                value: formatCompact(tokens.all),
                tooltip: L.dashExactTokens(formatTokens(tokens.all)),
                sub: _sub(
                  p,
                  '${L.tokenInput} ${formatCompact(tokens.input)} · ${L.tokenOutput} ${formatCompact(tokens.output)}',
                ),
              ),
              StatTile(
                valueKey: 'summary-waiting',
                label: L.groupWaiting,
                value: '${all.waiting}',
                hot: all.waiting > 0,
                sub: _sub(
                  p,
                  '${L.status(Status.needsPermission)} $permission · ${L.status(Status.needsInput)} $input',
                ),
              ),
              StatTile(
                valueKey: 'dashboard-total',
                label: L.dashApiCost,
                value: formatUsd(totalCost),
                sub: Tooltip(
                  message: L.costNoteTip,
                  waitDuration: const Duration(milliseconds: 300),
                  child: Row(
                    children: [
                      Flexible(child: _sub(p, L.dashCostSub)),
                      const SizedBox(width: 4),
                      Icon(Icons.info_outline, size: 12, color: p.faint),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (anyFailed) ...[
            const SizedBox(height: S.s3),
            Row(
              children: [
                Icon(Icons.info_outline, size: 13, color: p.muted),
                const SizedBox(width: S.s2),
                Expanded(child: Text(L.dashPartial, style: F.text(size: 12, color: p.muted))),
              ],
            ),
          ],
          const SizedBox(height: _gap),
          if (projects.isEmpty)
            DashPanel(
              child: _Empty(icon: Icons.folder_open_outlined, title: L.dashEmptyTitle, hint: L.dashEmpty),
            )
          else ...[
            // 목업 `.charts`: 넓으면 [모델별 1.4 | 프로젝트별 1], 좁으면 핵심인 프로젝트별이 위.
            LayoutBuilder(
              builder: (context, box) {
                if (modelPanel == null) return projectPanel;
                if (box.maxWidth >= _sideBySide) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 14, child: modelPanel),
                      const SizedBox(width: _gap),
                      Expanded(flex: 10, child: projectPanel),
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [projectPanel, const SizedBox(height: _gap), modelPanel],
                );
              },
            ),
            const SizedBox(height: _gap),
            DashPanel(
              key: const ValueKey('project-details'),
              title: L.dashProjectDetails,
              padding: S.s2,
              child: ProjectDetailList(rows: projectRows, projects: projects, sessions: sessions, loads: loads),
            ),
          ],
        ],
      ),
    );
  }

  /// 타일 부제 (목업 `.tile .d`).
  static Widget _sub(Palette p, String text) => Text(
    text,
    maxLines: 2,
    overflow: TextOverflow.ellipsis,
    style: tabular(F.text(size: 11.5, color: p.faint)),
  );
}

/// 대시보드 머리줄 (목업 `#dash .head`): 제목 + "전체 기간 · 프로젝트 N개" + [새로고침].
/// 목업의 기간 세그먼트(오늘/7일/30일)는 없다: 사용량 API가 기간을 거르지 않는다 (8.1 "M6.0 UI 개편" 대시보드).
class _DashHead extends StatelessWidget {
  const _DashHead({required this.projects, required this.onRefresh});
  final int projects;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      key: const ValueKey('dash-head'),
      children: [
        Expanded(
          child: Wrap(
            spacing: 12,
            runSpacing: 2,
            crossAxisAlignment: WrapCrossAlignment.end,
            children: [
              Text(
                L.dashTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: F.text(size: 17, weight: 590, color: p.fg).copyWith(letterSpacing: -0.25),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 1),
                child: Text(
                  L.dashRange(projects),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 12.5, color: p.muted),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: S.s2),
        PwButton(label: L.dashRefresh, icon: Icons.refresh, kind: ButtonKind.secondary, onPressed: onRefresh),
      ],
    );
  }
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
      message: L.costNoteTip,
      waitDuration: const Duration(milliseconds: 300),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.info_outline, size: 12, color: p.faint),
          const SizedBox(width: 4),
          // 좁은 패널에서는 줄을 바꾼다.
          Flexible(child: Text(L.costNote, style: F.text(size: 11.5, weight: 500, color: p.faint))),
        ],
      ),
    );
  }
}

/// 목업 `.panel`: 표면 + 1px 테두리(반경 10), 제목 줄(`.ph`: 12×16, 12.5px 600, 아래 구분선, 오른쪽 안내) + 본문(18).
class DashPanel extends StatelessWidget {
  const DashPanel({super.key, this.title, this.trailing, required this.child, this.padding = _pad});
  final String? title;
  final Widget? trailing;
  final Widget child;
  final double padding;

  static const radius = 10.0;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
              // 안내는 오른쪽 끝 (목업 `.ph` space-between). 둘 다 길면 반씩 나눠 말줄임·줄바꿈.
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: Text(
                      title!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: F.text(size: 12.5, weight: 590, color: p.fg2),
                    ),
                  ),
                  if (trailing != null) ...[const SizedBox(width: S.s2), Flexible(child: trailing!)],
                ],
              ),
            ),
          Padding(padding: EdgeInsets.all(padding), child: child),
        ],
      ),
    );
  }
}

/// 목업 `.tile`: 라벨(12px) → 큰 숫자(30px) → 부제(11.5px). 축약했으면 정확한 값은 툴팁.
/// 나를 기다리는 세션이 있으면 hot.
class StatTile extends StatelessWidget {
  const StatTile({
    super.key,
    required this.value,
    required this.label,
    required this.valueKey,
    this.sub,
    this.hot = false,
    this.tooltip,
  });
  final String value;
  final String label;
  final String valueKey;
  final Widget? sub;
  final bool hot;
  final String? tooltip;

  static const valueSize = 30.0;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget number = KeyedSubtree(
      key: ValueKey(valueKey),
      child: Text(
        value,
        maxLines: 1,
        style: tabular(
          F.text(size: valueSize, weight: 650, color: hot ? p.hot : p.fg, height: 1.2),
        ).copyWith(letterSpacing: -0.6),
      ),
    );
    if (tooltip != null) {
      number = Tooltip(message: tooltip, waitDuration: const Duration(milliseconds: 300), child: number);
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      decoration: BoxDecoration(
        color: hot ? Color.alphaBlend(p.hotBg, p.surface) : p.surface,
        borderRadius: BorderRadius.circular(DashPanel.radius),
        border: Border.all(color: hot ? p.hotLine : p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12, color: p.muted)),
          const SizedBox(height: 6),
          // 아주 좁은 칸에서도 넘치지 않게 칸에 맞게 줄인다.
          FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: number),
          if (sub != null) ...[const SizedBox(height: 2), sub!],
        ],
      ),
    );
  }
}

/// 패널 안의 빈 상태 (스크롤 안에 들어가므로 가운데 정렬·스크롤 없는 공용 본문을 쓴다).
class _Empty extends StatelessWidget {
  const _Empty({required this.icon, required this.title, required this.hint});
  final IconData icon;
  final String title;
  final String hint;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: S.s2),
    child: EmptyStateBody(icon: icon, title: title, lines: [hint]),
  );
}
