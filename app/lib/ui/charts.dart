// 패키지 없이 CustomPainter로 그리는 막대 차트 두 가지 (DESIGN.md 8.1 "M5.4 대시보드", 13장).
// 웹 web/src/components/charts.tsx와 같은 모양: 가로 막대 목록(격자선 + 막대 끝 값)과 가로 스택 막대.
// 처음 그릴 때 짧게 늘어나고, 값은 항상 텍스트·Semantics로도 보인다(색만으로 구분하지 않는다).

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../state/dashboard_data.dart';
import '../theme/tokens.dart';

/// NaN, 음수, 무한대는 0으로 본다.
double _safe(double v) => v.isFinite && v > 0 ? v : 0;

const _grow = Duration(milliseconds: 300);

/// 고정폭 숫자: 값이 바뀌어도 자리가 흔들리지 않는다.
TextStyle tabular(TextStyle s) => s.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);

/// 스택 막대 한 칸.
class Segment {
  const Segment({required this.key, required this.label, required this.value, required this.color});
  final String key;
  final String label;
  final double value;
  final Color color;
}

/// 가로 스택 막대 하나. 합이 0이면 빈 트랙만 그린다.
class StackedBar extends StatelessWidget {
  const StackedBar({super.key, required this.segments, required this.semanticLabel, this.height = 12});
  final List<Segment> segments;
  final String semanticLabel;
  final double height;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Semantics(
      label: semanticLabel,
      image: true,
      excludeSemantics: true,
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: _grow,
        curve: Curves.easeOutCubic,
        builder: (context, t, _) => CustomPaint(
          size: Size(double.infinity, height),
          painter: _StackPainter(segments: segments, t: t, track: p.lineSoft, gap: p.surface),
        ),
      ),
    );
  }
}

class _StackPainter extends CustomPainter {
  _StackPainter({required this.segments, required this.t, required this.track, required this.gap});
  final List<Segment> segments;
  final double t;
  final Color track;

  /// 칸 사이 틈 색 (패널 바탕).
  final Color gap;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Radius.circular(size.height / 2);
    final whole = RRect.fromRectAndRadius(Offset.zero & size, r);
    canvas.drawRRect(whole, Paint()..color = track);
    final total = segments.fold(0.0, (s, e) => s + _safe(e.value));
    if (total <= 0) return;
    canvas.save();
    canvas.clipRRect(whole);
    final drawn = size.width * t;
    var x = 0.0;
    final shown = segments.where((s) => _safe(s.value) > 0).toList();
    for (var i = 0; i < shown.length; i++) {
      final w = _safe(shown[i].value) / total * drawn;
      canvas.drawRect(Rect.fromLTWH(x, 0, w, size.height), Paint()..color = shown[i].color);
      x += w;
      // 칸 사이에 2px 틈을 칠해 경계를 보인다.
      if (i < shown.length - 1 && w > 0) {
        canvas.drawRect(Rect.fromLTWH(x - 1, 0, 2, size.height), Paint()..color = gap);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_StackPainter old) =>
      old.t != t || old.segments != segments || old.track != track || old.gap != gap;
}

/// 가로 막대 그래프: 이름 + 막대(배경 격자선) + 막대 끝의 값. 가장 큰 값이 가장 긴 막대다.
/// 순서는 호출하는 쪽이 정한다. 값이 모두 0이면 막대 없이 숫자만 둔다.
class BarList extends StatelessWidget {
  const BarList({super.key, required this.rows});
  final List<BarRow> rows;

  static const rowHeight = 36.0;
  static const barHeight = 14.0;

  /// 막대 끝 값 글자를 위해 비워 두는 오른쪽 폭.
  static const valueReserve = 104.0;

  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty) return const SizedBox.shrink();
    final p = context.pal;
    final max = rows.map((r) => _safe(r.value)).fold(0.0, math.max);
    return LayoutBuilder(
      builder: (context, box) {
        final labelWidth = (box.maxWidth * 0.3).clamp(88.0, 200.0);
        return Column(
          children: [
            for (var i = 0; i < rows.length; i++)
              _barRow(p, rows[i], max > 0 ? _safe(rows[i].value) / max : 0, labelWidth, last: i == rows.length - 1),
          ],
        );
      },
    );
  }

  Widget _barRow(Palette p, BarRow r, double fraction, double labelWidth, {required bool last}) {
    return Semantics(
      label: '${r.label}: ${r.valueLabel}',
      excludeSemantics: true,
      child: Container(
        height: rowHeight,
        decoration: BoxDecoration(
          border: last ? null : Border(bottom: BorderSide(color: p.lineSoft)),
        ),
        child: Row(
          children: [
            SizedBox(
              width: labelWidth,
              child: Tooltip(
                message: r.label,
                waitDuration: const Duration(milliseconds: 400),
                child: Text(
                  r.label,
                  key: const ValueKey('bar-label'),
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 13, color: p.fg2),
                ),
              ),
            ),
            const SizedBox(width: S.s3),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  final plot = math.max(0.0, box.maxWidth - valueReserve);
                  return TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: fraction),
                    duration: _grow,
                    curve: Curves.easeOutCubic,
                    builder: (context, f, _) => Stack(
                      children: [
                        Positioned.fill(
                          child: CustomPaint(
                            painter: _BarPainter(
                              fraction: f,
                              plotWidth: plot,
                              barHeight: barHeight,
                              bar: p.accent,
                              grid: p.lineSoft,
                              axis: p.line,
                            ),
                          ),
                        ),
                        Positioned(
                          left: plot * f + S.s2,
                          top: 0,
                          bottom: 0,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              r.valueLabel,
                              maxLines: 1,
                              softWrap: false,
                              style: tabular(F.text(size: 12, weight: 510, color: p.fg2)),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BarPainter extends CustomPainter {
  _BarPainter({
    required this.fraction,
    required this.plotWidth,
    required this.barHeight,
    required this.bar,
    required this.grid,
    required this.axis,
  });
  final double fraction;
  final double plotWidth;
  final double barHeight;
  final Color bar;
  final Color grid;
  final Color axis;

  @override
  void paint(Canvas canvas, Size size) {
    // 배경 격자선: 25% 간격 세로선. 0선은 조금 진하게.
    for (final at in const [0.0, 0.25, 0.5, 0.75, 1.0]) {
      final x = (plotWidth * at).roundToDouble() + 0.5;
      canvas.drawLine(
        Offset(x, 0),
        Offset(x, size.height),
        Paint()
          ..color = at == 0 ? axis : grid
          ..strokeWidth = 1,
      );
    }
    if (fraction <= 0) return;
    // 값이 아주 작아도 보이게 최소 2px.
    final w = math.max(2.0, plotWidth * fraction);
    final top = (size.height - barHeight) / 2;
    canvas.drawRRect(
      RRect.fromRectAndCorners(
        Rect.fromLTWH(0, top, w, barHeight),
        topRight: const Radius.circular(3),
        bottomRight: const Radius.circular(3),
      ),
      Paint()..color = bar,
    );
  }

  @override
  bool shouldRepaint(_BarPainter old) =>
      old.fraction != fraction ||
      old.plotWidth != plotWidth ||
      old.bar != bar ||
      old.grid != grid ||
      old.axis != axis;
}
