// 앱 대시보드 (DESIGN.md 9장 M6.9 "대시보드 개편"). 상단 바의 돌아가기 칩도 여기 둔다.
// 머리줄([새로고침]) → 큰 숫자 타일 4개(지울 수 있음·디스크·메모리·터미널) → [디스크] 패널.
// 세션 수는 상단 바, worktree는 "전체 세션" 보드의 오른쪽 패널에서 본다.
// 토큰·비용은 앱에서 보여 주지 않고 사용량 API도 부르지 않는다 (서버 API와 웹은 그대로).

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/maintenance_loader.dart';
import '../theme/tokens.dart';
import 'charts.dart';
import 'common.dart';
import 'dashboard_maintenance.dart';

/// 목업 `.dash`/`.panel`/`.tile` 간격: 좌우 28, 패널·타일 사이 16, 패널 본문 18, 제목 줄 12×16.
const _padX = 28.0;
const _gap = 16.0;
const _pad = 18.0;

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
  late final MaintenanceLoader _loader = MaintenanceLoader(widget.controller.maintenanceBackend());

  @override
  void initState() {
    super.initState();
    // 타이머 없음: 열 때 한 번, 그 뒤는 [새로고침]·기간 바꾸기·정리 뒤와 다시 연결됐을 때만 잰다 (M6.9).
    _epoch = widget.controller.connectionEpoch;
    _loader.refresh();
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
      if (mounted) _loader.refresh();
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
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(_padX, 18, _padX, 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _DashHead(onRefresh: _loader.refresh),
          const SizedBox(height: 14),
          MaintenanceTiles(loader: _loader),
          const SizedBox(height: _gap),
          DiskPanel(loader: _loader),
        ],
      ),
    );
  }
}

/// 대시보드 머리줄: 제목 + [새로고침].
class _DashHead extends StatelessWidget {
  const _DashHead({required this.onRefresh});
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      key: const ValueKey('dash-head'),
      children: [
        Expanded(
          child: Text(
            L.dashManageTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: F.text(size: 17, weight: 590, color: p.fg).copyWith(letterSpacing: -0.25),
          ),
        ),
        const SizedBox(width: S.s2),
        PwButton(
          key: const ValueKey('dash-remeasure'),
          label: L.dashRemeasure,
          icon: Icons.refresh,
          kind: ButtonKind.secondary,
          onPressed: onRefresh,
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 조각들
// ---------------------------------------------------------------------------

/// 창 폭에 맞춰 열 수를 정하는 같은 폭 격자. 높이는 칸마다 다를 수 있고 위로 맞춘다.
class DashGrid extends StatelessWidget {
  const DashGrid({super.key, required this.children, required this.minWidth, this.equalHeight = false});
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
              // 오른쪽 끝에 기간 고르기 같은 조작 (목업 `.ph` space-between). 좁아서 안 들어가면 다음 줄로.
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: S.s2,
                runSpacing: S.s2,
                children: [
                  Text(
                    title!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: F.text(size: 12.5, weight: 590, color: p.fg2),
                  ),
                  ?trailing,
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
    this.good = false,
    this.tooltip,
  });
  final String value;
  final String label;
  final String valueKey;
  final Widget? sub;
  final bool hot;

  /// 좋은 소식(지울 수 있는 용량 등)이면 숫자를 ok 색으로.
  final bool good;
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
          F.text(size: valueSize, weight: 650, color: hot ? p.hot : (good ? p.ok : p.fg), height: 1.2),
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
