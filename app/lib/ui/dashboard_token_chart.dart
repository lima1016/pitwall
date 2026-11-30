// 토큰 쌓은 막대 목록과 색 범례 (DESIGN.md 8.1 "M5.4 대시보드" → "가독성 개편 + 프로젝트별 토큰").
// 한 줄 = 이름 | 입력·출력·캐시 읽기·캐시 쓰기를 쌓은 가로 막대 + 끝에 축약 총 토큰 | 비용(보조).
// 프로젝트별 토큰과 모델별 사용량이 같은 위젯을 써서 색·열 폭이 맞는다. 패키지 없이 CustomPainter로 그린다.
// M6.0: 줄 사이 가로선 대신 막대 칸에 25% 간격 세로 눈금선 (목업 `.chart`).

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../state/dashboard_data.dart';
import '../state/dashboard_tokens.dart';
import '../theme/tokens.dart';
import 'charts.dart' show tabular;

const _grow = Duration(milliseconds: 300);

/// 토큰 종류 순서와 색. 두 테마 모두 같은 토큰 이름을 쓴다.
List<(String, Color)> tokenKinds(Palette p) => [
  (L.tokenInput, p.series1),
  (L.tokenOutput, p.series2),
  (L.tokenCacheRead, p.series4),
  (L.tokenCacheWrite, p.series3),
];

List<int> _values(TokenTotals t) => [t.input, t.output, t.cacheRead, t.cacheWrite];

/// 네 종류와 합계의 정확한 값 (툴팁·Semantics).
String exactBreakdown(TokenTotals t, {String sep = '\n'}) {
  final kinds = [L.tokenInput, L.tokenOutput, L.tokenCacheRead, L.tokenCacheWrite];
  final v = _values(t);
  return [
    '${L.tokenTotal} ${formatTokens(t.all)}',
    for (var i = 0; i < 4; i++) '${kinds[i]} ${formatTokens(v[i])}',
  ].join(sep);
}

/// 작은 색 점.
class Swatch extends StatelessWidget {
  const Swatch(this.color, {super.key});
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2)),
  );
}

/// 색 범례 하나: 색 점 + 종류 (+ 전체 합계 축약, 마우스를 올리면 정확한 값).
class TokenLegend extends StatelessWidget {
  const TokenLegend({super.key, this.totals});
  final TokenTotals? totals;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final t = totals;
    final values = t == null ? null : _values(t);
    final kinds = tokenKinds(p);
    return Wrap(
      spacing: S.s4,
      runSpacing: S.s2,
      children: [
        for (var i = 0; i < kinds.length; i++)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Swatch(kinds[i].$2),
              const SizedBox(width: 6),
              Text(kinds[i].$1, style: F.text(size: 12, color: p.muted)),
              if (values != null) ...[
                const SizedBox(width: 6),
                Tooltip(
                  message: L.dashExactTokens(formatTokens(values[i])),
                  waitDuration: const Duration(milliseconds: 300),
                  child: Text(
                    formatCompact(values[i]),
                    style: tabular(F.text(size: 12, weight: 590, color: p.fg2)),
                  ),
                ),
              ],
            ],
          ),
      ],
    );
  }
}

/// 쌓은 막대 목록. 순서는 호출하는 쪽이 정한다. 막대 길이는 가장 큰 총 토큰 기준.
class TokenStackList extends StatelessWidget {
  const TokenStackList({super.key, required this.rows});
  final List<TokenRow> rows;

  static const rowHeight = 36.0;
  static const barHeight = 10.0;

  /// 막대 끝 축약 총 토큰 자리, 오른쪽 끝 비용 열.
  static const valueWidth = 64.0;
  static const costWidth = 80.0;

  /// 이름 칸 폭. 두 막대 패널이 같은 규칙이라 세로로 줄이 맞는다.
  static double labelWidthFor(double width) => (width * 0.28).clamp(96.0, 200.0);

  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty) return const SizedBox.shrink();
    final max = maxTotal(rows);
    return LayoutBuilder(
      builder: (context, box) {
        final labelWidth = labelWidthFor(box.maxWidth);
        return Column(
          children: [
            for (final r in rows) _TokenStackRow(row: r, max: max, labelWidth: labelWidth),
          ],
        );
      },
    );
  }
}

class _TokenStackRow extends StatelessWidget {
  const _TokenStackRow({required this.row, required this.max, required this.labelWidth});
  final TokenRow row;
  final int max;
  final double labelWidth;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final t = row.tokens;
    final cost = row.cost;
    // 줄 사이 선 대신 막대 칸에 25% 간격 눈금선(목업 `.chart`). 줄이 붙어 있어 세로로 이어진다.
    final body = SizedBox(
      key: ValueKey('token-row-${row.key}'),
      height: TokenStackList.rowHeight,
      child: Row(
        children: [
          SizedBox(
            width: labelWidth,
            child: Text(
              row.label,
              key: const ValueKey('bar-label'),
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: F.text(size: 13, weight: 510, color: row.status == RowStatus.ok ? p.fg : p.muted),
            ),
          ),
          const SizedBox(width: S.s3),
          Expanded(
            child: CustomPaint(
              key: const ValueKey('bar-grid'),
              painter: _GridPainter(color: p.lineSoft, reserve: TokenStackList.valueWidth + S.s2),
              child: switch (row.status) {
                RowStatus.ok => _bar(p, t!),
                RowStatus.noData => _quiet(p, L.dashNoData, row.reason == null ? null : L.dashFailed(row.reason!)),
                RowStatus.loading => _quiet(p, L.dashLoading, null),
              },
            ),
          ),
          SizedBox(
            width: TokenStackList.costWidth,
            child: cost == null
                ? null
                : Text(
                    formatUsd(cost),
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    softWrap: false,
                    style: tabular(F.text(size: 12, color: p.muted)),
                  ),
          ),
        ],
      ),
    );
    if (t == null) {
      return Semantics(label: '${row.label}: ${_statusText(row.status)}', excludeSemantics: true, child: body);
    }
    final costLine = cost == null ? '' : '\n${L.dashCostShort} ${formatUsd(cost)} ${L.costNote}';
    return Semantics(
      label: '${row.label}: ${exactBreakdown(t, sep: ', ')}',
      excludeSemantics: true,
      child: Tooltip(
        message: '${row.label}\n${exactBreakdown(t)}$costLine',
        waitDuration: const Duration(milliseconds: 300),
        child: body,
      ),
    );
  }

  static String _statusText(RowStatus s) => s == RowStatus.loading ? L.dashLoading : L.dashNoData;

  Widget _quiet(Palette p, String text, String? tip) {
    final label = Text(text, maxLines: 1, softWrap: false, style: F.text(size: 12, color: p.muted));
    return Align(
      alignment: Alignment.centerLeft,
      child: tip == null ? label : Tooltip(message: tip, child: label),
    );
  }

  Widget _bar(Palette p, TokenTotals t) {
    final fraction = max > 0 ? t.all / max : 0.0;
    final colors = [for (final k in tokenKinds(p)) k.$2];
    return LayoutBuilder(
      builder: (context, box) {
        final plot = math.max(0.0, box.maxWidth - TokenStackList.valueWidth - S.s2);
        return TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: _grow,
          curve: Curves.easeOutCubic,
          builder: (context, k, _) {
            final width = t.all > 0 ? math.max(2.0, plot * fraction * k) : 0.0;
            return Row(
              children: [
                CustomPaint(
                  size: Size(width, TokenStackList.barHeight),
                  painter: _StackPainter(values: _values(t), colors: colors, gap: p.surface),
                ),
                const SizedBox(width: S.s2),
                Flexible(
                  child: Text(
                    formatCompact(t.all),
                    key: const ValueKey('bar-value'),
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.clip,
                    style: tabular(F.text(size: 12, weight: 590, color: p.fg2)),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

/// 막대 칸의 25%·50%·75%·100% 세로 눈금선. 오른쪽 [reserve]는 막대 끝 숫자 자리라 비운다.
class _GridPainter extends CustomPainter {
  const _GridPainter({required this.color, required this.reserve});
  final Color color;
  final double reserve;

  @override
  void paint(Canvas canvas, Size size) {
    final plot = size.width - reserve;
    if (plot <= 0) return;
    final paint = Paint()..color = color;
    for (var i = 1; i <= 4; i++) {
      final x = (plot * i / 4).roundToDouble();
      canvas.drawRect(Rect.fromLTWH(x - 0.5, 0, 1, size.height), paint);
    }
  }

  @override
  bool shouldRepaint(_GridPainter old) => old.color != color || old.reserve != reserve;
}

class _StackPainter extends CustomPainter {
  _StackPainter({required this.values, required this.colors, required this.gap});
  final List<int> values;
  final List<Color> colors;

  /// 칸 사이 틈 색 (패널 바탕).
  final Color gap;

  @override
  void paint(Canvas canvas, Size size) {
    final total = values.fold(0, (s, v) => s + math.max(0, v));
    if (total <= 0 || size.width <= 0) return;
    final whole = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(3));
    canvas.save();
    canvas.clipRRect(whole);
    var x = 0.0;
    for (var i = 0; i < values.length; i++) {
      final v = math.max(0, values[i]);
      if (v == 0) continue;
      final w = v / total * size.width;
      canvas.drawRect(Rect.fromLTWH(x, 0, w, size.height), Paint()..color = colors[i]);
      x += w;
      // 칸 사이 1px 틈. 아주 좁은 칸은 틈에 가려지지 않게 건너뛴다.
      if (x < size.width - 0.5 && w > 3) {
        canvas.drawRect(Rect.fromLTWH(x - 0.5, 0, 1, size.height), Paint()..color = gap);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_StackPainter old) =>
      !_same(old.values, values) || !_same(old.colors, colors) || old.gap != gap;

  static bool _same<T>(List<T> a, List<T> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
