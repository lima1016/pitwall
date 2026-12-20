// 대시보드 사용 한도 패널 (DESIGN.md 6.1 `GET /api/usage-limits`).
// Claude·Codex 칸을 테마마다 다른 게이지로 그린다: 기본 막대, 그랑프리 3섹터, 낙서장 연필 빗금,
// 숲 동물 발자국, 파노라마 별자리. 값이 하나도 없으면 패널을 그리지 않는다.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../api/usage_limits.dart';
import '../i18n/strings.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'dashboard.dart';

/// 게이지 모양. 테마의 개념을 따른다.
enum MeterStyle { bar, sectors, hatch, paws, stars }

MeterStyle meterStyleOf(Palette p) {
  if (p.panorama != null) return MeterStyle.stars;
  if (p.racing) return MeterStyle.sectors;
  if (p.look == Look.sketchbook) return MeterStyle.hatch;
  if (p.look == Look.forest) return MeterStyle.paws;
  return MeterStyle.bar;
}

/// 여유 → 주의(70%) → 위험(90%). 그랑프리·파노라마의 `ok`는 회색이라 `run`을 쓴다.
Color usageColor(Palette p, double percent) {
  if (percent >= 90) return p.bad;
  if (percent >= 70) return p.hot;
  return p.racing || p.panorama != null ? p.run : p.ok;
}

class UsagePanel extends StatelessWidget {
  const UsagePanel({super.key = const ValueKey('usage-panel'), required this.limits});
  final UsageLimits limits;

  @override
  Widget build(BuildContext context) {
    final claude = limits.claude;
    final codex = limits.codex;
    if (claude == null && codex == null) return const SizedBox.shrink();
    final p = context.pal;
    final both = claude != null && codex != null;
    final only = claude ?? codex!;
    return DashPanel(
      title: L.usagePanel,
      trailing: both ? null : Text(claude != null ? 'Claude Code' : 'Codex', style: F.text(size: 12, color: p.muted)),
      child: both
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _Group(name: 'Claude Code', limits: claude),
                ),
                const SizedBox(width: 24),
                Expanded(
                  child: _Group(name: 'Codex', limits: codex),
                ),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Windows(limits: only, columns: true),
                if (claude == null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(L.usageNoClaude, style: F.text(size: 12, color: p.muted)),
                  ),
              ],
            ),
    );
  }
}

class _Group extends StatelessWidget {
  const _Group({required this.name, required this.limits});
  final String name;
  final AgentLimits limits;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(name, style: F.text(size: 12, color: context.pal.muted)),
      const SizedBox(height: 4),
      _Windows(limits: limits, columns: false),
    ],
  );
}

/// 칸들. [columns]면 가로로 나란히(한 에이전트만 있을 때), 아니면 세로로.
class _Windows extends StatelessWidget {
  const _Windows({required this.limits, required this.columns});
  final AgentLimits limits;
  final bool columns;

  @override
  Widget build(BuildContext context) {
    final rows = [for (final w in limits.windows) UsageRow(window: w)];
    if (!columns) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, r) in rows.indexed) ...[if (i > 0) const SizedBox(width: 24), Expanded(child: r)],
      ],
    );
  }
}

/// 칸 이름. 지출 한도는 기간, 그 밖은 창 길이.
String windowLabel(LimitWindow w) => w.isSpend ? L.usagePeriod(w.period) : L.usageWindow(w.windowMins);

String _usd(double v) => v == v.roundToDouble() ? '\$${v.toInt()}' : '\$${v.toStringAsFixed(2)}';

/// 칸 아래 한 줄: 지출 금액 · 초기화 시각.
String windowSub(LimitWindow w, DateTime now) {
  final parts = <String>[
    if (w.usedUsd != null && w.limitUsd != null) '${_usd(w.usedUsd!)} / ${_usd(w.limitUsd!)}',
    if (w.resetsAt case final at?)
      L.usageResets(at, today: at.year == now.year && at.month == now.month && at.day == now.day),
  ];
  return parts.join(' · ');
}

class UsageRow extends StatelessWidget {
  const UsageRow({super.key, required this.window});
  final LimitWindow window;

  static const _labelWidth = 56.0;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final w = window;
    final color = usageColor(p, w.percent);
    final sub = windowSub(w, DateTime.now());
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: _labelWidth,
                child: Text(windowLabel(w), style: F.text(size: 12.5, color: p.fg)),
              ),
              Expanded(
                child: SizedBox(
                  height: 26,
                  child: CustomPaint(
                    key: ValueKey('usage-meter-${meterStyleOf(p).name}'),
                    painter: UsageMeterPainter(
                      percent: w.percent,
                      style: meterStyleOf(p),
                      color: color,
                      levels: (usageColor(p, 0), usageColor(p, 70), usageColor(p, 90)),
                      track: p.line,
                      dim: p.muted,
                      ink: p.fg,
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: 52,
                child: Text(
                  '${w.percent.round()}%',
                  textAlign: TextAlign.right,
                  style: tabular(F.text(size: 13, weight: 700, color: color)),
                ),
              ),
            ],
          ),
          if (sub.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: _labelWidth),
              child: Text(sub, style: tabular(F.text(size: 11.5, color: p.muted))),
            ),
        ],
      ),
    );
  }
}

/// 테마별 게이지. 100%를 넘으면 가득 찬 것으로 그린다(숫자는 그대로 보인다).
class UsageMeterPainter extends CustomPainter {
  UsageMeterPainter({
    required this.percent,
    required this.style,
    required this.color,
    required this.levels,
    required this.track,
    required this.dim,
    required this.ink,
  });

  final double percent;
  final MeterStyle style;
  final Color color;

  /// 여유·주의·위험 색. 그랑프리 섹터가 섹터마다 쓴다.
  final (Color, Color, Color) levels;
  final Color track;
  final Color dim;
  final Color ink;

  double get _f => (percent / 100).clamp(0.0, 1.0);

  /// 10칸짜리 게이지에서 켜진 칸 수(반올림).
  int get _lit => (percent / 10).round().clamp(0, 10);

  @override
  void paint(Canvas canvas, Size size) {
    switch (style) {
      case MeterStyle.bar:
        _bar(canvas, size);
      case MeterStyle.sectors:
        _sectors(canvas, size);
      case MeterStyle.hatch:
        _hatch(canvas, size);
      case MeterStyle.paws:
        _paws(canvas, size);
      case MeterStyle.stars:
        _stars(canvas, size);
    }
  }

  void _bar(Canvas canvas, Size size) {
    const h = 6.0;
    final top = (size.height - h) / 2;
    final r = const Radius.circular(h / 2);
    canvas.drawRRect(RRect.fromLTRBR(0, top, size.width, top + h, r), Paint()..color = track);
    if (_f > 0) {
      canvas.drawRRect(RRect.fromLTRBR(0, top, size.width * _f, top + h, r), Paint()..color = color);
    }
  }

  /// 그랑프리: 기운 세 섹터. 섹터마다 자기 색(여유·주의·위험)으로 채운다.
  void _sectors(Canvas canvas, Size size) {
    const h = 10.0, gap = 4.0, skew = 4.0;
    final top = (size.height - h) / 2;
    final seg = (size.width - gap * 2) / 3;
    final colors = [levels.$1, levels.$2, levels.$3];
    for (var i = 0; i < 3; i++) {
      final x = i * (seg + gap);
      Path box(double w) => Path()
        ..moveTo(x + skew, top)
        ..lineTo(x + w + skew, top)
        ..lineTo(x + w, top + h)
        ..lineTo(x, top + h)
        ..close();
      canvas.drawPath(box(seg), Paint()..color = track);
      final fill = ((percent - i * 100 / 3) / (100 / 3)).clamp(0.0, 1.0);
      if (fill > 0) canvas.drawPath(box(seg * fill), Paint()..color = colors[i]);
    }
  }

  /// 낙서장: 손으로 그린 테두리 안을 연필 빗금으로 채운다.
  void _hatch(Canvas canvas, Size size) {
    const h = 14.0;
    final top = (size.height - h) / 2;
    final w = size.width;
    final fillW = (w - 2) * _f;
    if (fillW > 0) {
      canvas.save();
      canvas.clipRect(Rect.fromLTWH(1, top + 1, fillW, h - 2));
      final pen = Paint()
        ..color = color
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round;
      for (var x = -h; x < fillW + 1; x += 5) {
        canvas.drawLine(Offset(x, top + h), Offset(x + h, top), pen);
      }
      canvas.restore();
    }
    final outline = Path()
      ..moveTo(2, top + 1)
      ..quadraticBezierTo(w / 2, top - 1, w - 2, top + 2)
      ..lineTo(w - 1, top + h)
      ..quadraticBezierTo(w / 2, top + h + 1.5, 1, top + h - 1)
      ..close();
    canvas.drawPath(
      outline,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = ink.withValues(alpha: .6),
    );
  }

  /// 숲: 오른쪽으로 걸어가는 동물 발자국 10개(위·아래 번갈아).
  void _paws(Canvas canvas, Size size) {
    final step = size.width / 10;
    final scale = math.min(step / 14, size.height / 22);
    for (var i = 0; i < 10; i++) {
      final cx = step * (i + .5);
      final cy = size.height / 2 + (i.isOdd ? 4 : -4) * scale / 1.2;
      final on = i < _lit;
      final paint = on
          ? (Paint()..color = color)
          : (Paint()
              ..color = dim.withValues(alpha: .5)
              ..style = PaintingStyle.stroke
              ..strokeWidth = .9);
      canvas.save();
      canvas.translate(cx, cy);
      canvas.rotate(math.pi / 2);
      canvas.scale(scale);
      canvas.drawOval(Rect.fromCenter(center: const Offset(0, 2.2), width: 7.2, height: 6), paint);
      for (final (x, y) in const [(-3.9, -2.6), (-1.4, -4.6), (1.4, -4.6), (3.9, -2.6)]) {
        canvas.drawOval(Rect.fromCenter(center: Offset(x, y), width: 2.6, height: 3.4), paint);
      }
      canvas.restore();
    }
  }

  /// 파노라마: 별 10개짜리 별자리. 켜진 별까지 선을 잇는다.
  void _stars(Canvas canvas, Size size) {
    const ys = [.7, .3, .6, .2, .5, .15, .55, .3, .65, .25];
    final step = size.width / 10;
    final pts = [for (var i = 0; i < 10; i++) Offset(step * (i + .5), size.height * ys[i])];
    for (var i = 1; i < 10; i++) {
      canvas.drawLine(
        pts[i - 1],
        pts[i],
        Paint()
          ..color = i < _lit ? color : track
          ..strokeWidth = 1,
      );
    }
    for (var i = 0; i < 10; i++) {
      if (i < _lit) {
        canvas.drawCircle(pts[i], 6, Paint()..color = color.withValues(alpha: .2));
        canvas.drawCircle(pts[i], 3, Paint()..color = color);
      } else {
        canvas.drawCircle(pts[i], 2, Paint()..color = dim.withValues(alpha: .5));
      }
    }
  }

  @override
  bool shouldRepaint(UsageMeterPainter old) =>
      old.percent != percent ||
      old.style != style ||
      old.color != color ||
      old.levels != levels ||
      old.track != track ||
      old.dim != dim ||
      old.ink != ink;
}
