// 리더 팀 작업 패널 (DESIGN.md 4.9): 팀 채널 오른쪽 250px. 머리 "작업 n/m", 진행 표시, 작업 칸 목록.
// 칸을 누르면 담당 팀원 터미널을 잠깐 연다(빠진 팀원이면 누를 수 없다). 시작 전엔 한 줄만.
// 테마 컨셉: 기본은 점과 초록 선, 그랑프리는 S1..Sn 기울인 섹터 막대
// + 다 끝나면 체커기 + 번호판, 낙서장은 손그림 도장(✓ ★ ? !)과 연필 물결 점선, 숲은 징검돌(끝난 돌엔 새싹)과 오솔길 점선,
// 파노라마는 별과 가는 선(하는 중인 별만 반짝임) + 반투명 칸.
// 움직이는 것은 파노라마 반짝임과 기본 테마 답 기다림 고리([RunSpinner])뿐이다. 둘 다 공용 박자([Beat])에 맞춰 끊어
// 그리고, 애니메이션 줄이기·가려진 경로·숨은 창이면 멈춘다. 그 밖은 값이 바뀔 때만 다시 그린다.

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../api/team_types.dart';
import '../i18n/strings.dart';
import '../theme/tokens.dart';
import 'beat.dart';
import 'common.dart' show RunSpinner;
import 'team_face.dart';
import 'team_plan_card.dart' show TaskNumber;

/// 패널 폭.
const teamTaskPanelWidth = 250.0;

/// 진행 표시 모양.
enum _Kind { basic, grandPrix, sketchbook, forest, panorama }

_Kind _kindOf(Palette p) {
  if (p.panorama != null) return _Kind.panorama;
  if (p.look == Look.grandPrix) return _Kind.grandPrix;
  if (p.look == Look.sketchbook) return _Kind.sketchbook;
  if (p.look == Look.forest) return _Kind.forest;
  return _Kind.basic;
}

bool _waiting(TaskStatus s) => s == TaskStatus.pending || s == TaskStatus.ready;

/// 팔레트에서 섞은 색: 끝남(그랑프리·파노라마는 run, 그 밖은 ok), 옅은 바탕, 칸 바탕.
class _Tone {
  _Tone(this.p, this.kind)
    : add = kind == _Kind.grandPrix || kind == _Kind.panorama ? p.run : p.ok,
      fillH = p.fg.withValues(alpha: p.brightness == Brightness.dark ? .07 : .04);
  final Palette p;
  final _Kind kind;
  final Color add;
  final Color fillH;

  Color get okBg => add.withValues(alpha: .14);
  Color get runBg => p.accent.withValues(alpha: .14);
  Color get badBg => p.bad.withValues(alpha: .12);
  Color get readyBg => p.ready.withValues(alpha: .13);

  /// 진행 표시 글자 색.
  Color label(TaskStatus s) => switch (s) {
    TaskStatus.done => p.fg2,
    TaskStatus.running => p.fg,
    TaskStatus.failed => p.bad,
    TaskStatus.asking => p.ready,
    _ => p.faint,
  };

  double weight(TaskStatus s) => s == TaskStatus.running || s == TaskStatus.failed ? 600 : 400;
}

class TeamTaskPanel extends StatelessWidget {
  const TeamTaskPanel({super.key, required this.plan, required this.faceOf, required this.onOpen});

  /// 팀의 계획. 없거나 제안 중이면 시작 전.
  final TeamPlan? plan;

  /// 담당 팀원 이름의 그림 번호.
  final int Function(String name) faceOf;

  /// 담당 팀원 터미널을 여는 일. 그 이름의 팀원이 없으면 null(칸을 누를 수 없다).
  final VoidCallback? Function(String assignee) onOpen;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final kind = _kindOf(p);
    final tone = _Tone(p, kind);
    final plan = this.plan;
    final tasks = plan != null && plan.started ? plan.tasks : const <TeamTask>[];
    final done = tasks.where((t) => t.status == TaskStatus.done).length;
    final faint = F.text(size: 12, color: p.faint);
    final head = Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 2),
      child: Row(
        children: [
          Expanded(
            child: Text(L.teamTasks, maxLines: 1, overflow: TextOverflow.ellipsis, style: faint),
          ),
          if (tasks.isNotEmpty)
            Text(
              '$done/${tasks.length}',
              style: kind == _Kind.grandPrix
                  ? F.text(size: 12, weight: 600, color: p.fg2).copyWith(fontStyle: FontStyle.italic)
                  : faint,
            ),
        ],
      ),
    );
    return Container(
      key: const ValueKey('team-task-panel'),
      decoration: BoxDecoration(
        // 숲은 풍경이 비치는 반투명, 그 밖은 오른쪽 패널 바탕.
        color: p.panelFill ?? p.panel.withValues(alpha: .74),
        border: Border(left: BorderSide(color: p.line)),
      ),
      child: tasks.isEmpty
          ? Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  head,
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 30),
                    child: Text(L.teamTasksEmpty, textAlign: TextAlign.center, style: faint),
                  ),
                ],
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(10),
              children: [
                head,
                Container(
                  padding: const EdgeInsets.fromLTRB(4, 6, 4, 12),
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: p.line)),
                  ),
                  child: kind == _Kind.grandPrix ? _Sectors(tasks: tasks, tone: tone) : _Rail(tasks: tasks, tone: tone),
                ),
                for (final (i, t) in tasks.indexed) ...[
                  if (i > 0) SizedBox(height: kind == _Kind.sketchbook ? 8 : 6),
                  _TaskCell(task: t, tone: tone, face: faceOf(t.assignee), onTap: onOpen(t.assignee)),
                ],
              ],
            ),
    );
  }
}

/// 팀원 목록의 리더 표시. 그랑프리는 기울인 글씨, 숲은 알약, 낙서장은 살짝 기운 도장.
class TeamLeaderBadge extends StatelessWidget {
  const TeamLeaderBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final kind = _kindOf(p);
    final style = F.text(size: 10.5, weight: kind == _Kind.grandPrix ? 600 : 400, color: p.brand, height: 1.4);
    Widget badge = Container(
      key: const ValueKey('team-leader-badge'),
      margin: const EdgeInsets.only(left: 4),
      padding: const EdgeInsets.symmetric(horizontal: 5),
      decoration: BoxDecoration(
        border: Border.all(color: p.lineStrong),
        borderRadius: BorderRadius.circular(switch (kind) {
          _Kind.grandPrix => 2,
          _Kind.forest => R.pill,
          _ => 10,
        }),
      ),
      child: Text(
        L.teamLeaderName,
        style: kind == _Kind.grandPrix ? style.copyWith(fontStyle: FontStyle.italic) : style,
      ),
    );
    if (kind == _Kind.sketchbook) badge = Transform.rotate(angle: -3 * math.pi / 180, child: badge);
    return badge;
  }
}

// 진행 표시

/// 그랑프리: 작업마다 섹터(S1..Sn, 기울인 막대), 끝에 체커기.
class _Sectors extends StatelessWidget {
  const _Sectors({required this.tasks, required this.tone});
  final List<TeamTask> tasks;
  final _Tone tone;

  @override
  Widget build(BuildContext context) {
    final p = tone.p;
    return Row(
      key: const ValueKey('team-task-progress-grandPrix'),
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (final (i, t) in tasks.indexed)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(right: 3),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: 'S${i + 1}',
                          style: F.text(size: 11, weight: 650, color: p.faint.withValues(alpha: .7)),
                        ),
                        TextSpan(text: ' ${t.assignee}'),
                      ],
                    ),
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.clip,
                    style: F
                        .text(size: 11, weight: tone.weight(t.status), color: tone.label(t.status))
                        .copyWith(fontStyle: FontStyle.italic),
                  ),
                  const SizedBox(height: 3),
                  _SkewBar(height: 6, status: t.status, tone: tone, empty: p.line),
                ],
              ),
            ),
          ),
        CheckeredFlag(win: tasks.every((t) => t.status == TaskStatus.done)),
      ],
    );
  }
}

/// 그랑프리 섹터·작업 칸 표시: 왼쪽으로 기운 막대. 답 기다림은 끊긴 줄무늬.
class _SkewBar extends StatelessWidget {
  const _SkewBar({required this.height, required this.status, required this.tone, required this.empty, this.width});
  final double height;
  final double? width;
  final TaskStatus status;
  final _Tone tone;
  final Color empty;

  @override
  Widget build(BuildContext context) {
    final p = tone.p;
    final color = switch (status) {
      TaskStatus.done => p.run,
      TaskStatus.running => p.accent,
      TaskStatus.failed => p.bad,
      TaskStatus.asking => p.ready,
      _ => empty,
    };
    return Transform(
      alignment: Alignment.center,
      transform: Matrix4.skewX(-20 * math.pi / 180),
      child: SizedBox(
        width: width ?? double.infinity,
        height: height,
        child: CustomPaint(
          painter: _BarPainter(color: color, stripes: status == TaskStatus.asking),
        ),
      ),
    );
  }
}

class _BarPainter extends CustomPainter {
  const _BarPainter({required this.color, required this.stripes});
  final Color color;
  final bool stripes;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    if (!stripes) {
      canvas.drawRRect(RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(1)), paint);
      return;
    }
    final on = size.height <= 6 ? 4.0 : 6.0;
    final off = size.height <= 6 ? 3.0 : 4.0;
    for (var x = 0.0; x < size.width; x += on + off) {
      canvas.drawRect(Rect.fromLTWH(x, 0, math.min(on, size.width - x), size.height), paint);
    }
  }

  @override
  bool shouldRepaint(_BarPainter old) => old.color != color || old.stripes != stripes;
}

/// 그랑프리 결승 체커기. 다 끝났을 때만 진하게.
class CheckeredFlag extends StatelessWidget {
  const CheckeredFlag({super.key, required this.win});
  final bool win;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Transform(
      alignment: Alignment.center,
      transform: Matrix4.skewX(-20 * math.pi / 180),
      child: CustomPaint(
        size: const Size(22, 16),
        painter: _FlagPainter(
          square: p.fg.withValues(alpha: win ? 1 : .25),
          border: p.lineStrong.withValues(alpha: win ? p.lineStrong.a : p.lineStrong.a * .25),
        ),
      ),
    );
  }
}

class _FlagPainter extends CustomPainter {
  const _FlagPainter({required this.square, required this.border});
  final Color square, border;

  @override
  void paint(Canvas canvas, Size size) {
    const cell = 4.0;
    final fill = Paint()..color = square;
    for (var y = 0; y * cell < size.height; y++) {
      for (var x = 0; x * cell < size.width; x++) {
        if ((x + y).isEven) {
          canvas.drawRect(
            Rect.fromLTWH(
              x * cell,
              y * cell,
              math.min(cell, size.width - x * cell),
              math.min(cell, size.height - y * cell),
            ),
            fill,
          );
        }
      }
    }
    canvas.drawRect(
      (Offset.zero & size).deflate(.5),
      Paint()
        ..color = border
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(_FlagPainter old) => old.square != square || old.border != border;
}

/// 기본·낙서장·숲·파노라마: 작업 표시를 잇는 길. 작업마다 같은 폭의 칸, 칸 가운데에 표시와 번호.
class _Rail extends StatelessWidget {
  const _Rail({required this.tasks, required this.tone});
  final List<TeamTask> tasks;
  final _Tone tone;

  @override
  Widget build(BuildContext context) {
    final kind = tone.kind;
    final last = tasks.length - 1;
    return Row(
      key: ValueKey('team-task-progress-${kind.name}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, t) in tasks.indexed)
          Expanded(
            child: CustomPaint(
              painter: _LinkPainter(
                kind: kind,
                y: _railMarkHeight(kind) / 2 + (kind == _Kind.forest ? 6 : 0),
                gap: _railGap(kind, t.id),
                left: i == 0 ? null : tasks[i - 1].status == TaskStatus.done,
                right: i == last ? null : t.status == TaskStatus.done,
                line: tone.p.lineStrong,
                faint: tone.p.faint,
                done: kind == _Kind.panorama ? tone.p.accent : tone.add,
              ),
              child: _RailNode(task: t, tone: tone),
            ),
          ),
      ],
    );
  }
}

/// 진행 표시 한 칸의 표시 자리 높이.
double _railMarkHeight(_Kind kind) => switch (kind) {
  _Kind.sketchbook => 28,
  _Kind.forest => 26,
  _ => 18,
};

/// 표시 가운데에서 길이 시작하는 거리. 기본은 점 옆 번호까지 비운다.
double _railGap(_Kind kind, int id) => switch (kind) {
  _Kind.basic => (15 + 4 + 7.0 * '$id'.length) / 2 + 4,
  _Kind.sketchbook => 16,
  _Kind.forest => 17,
  _ => 12,
};

class _RailNode extends StatelessWidget {
  const _RailNode({required this.task, required this.tone});
  final TeamTask task;
  final _Tone tone;

  @override
  Widget build(BuildContext context) {
    final kind = tone.kind;
    final s = task.status;
    final number = Text(
      '${task.id}',
      maxLines: 1,
      softWrap: false,
      style: F.text(size: kind == _Kind.basic ? 11.5 : 12, weight: tone.weight(s), color: tone.label(s)),
    );
    final mark = _Mark(status: s, tone: tone, cell: false);
    if (kind == _Kind.basic) {
      return SizedBox(
        height: _railMarkHeight(kind),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(mainAxisSize: MainAxisSize.min, children: [mark, const SizedBox(width: 4), number]),
          ),
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: _railMarkHeight(kind),
          child: Center(
            child: FittedBox(fit: BoxFit.scaleDown, child: mark),
          ),
        ),
        const SizedBox(height: 2),
        FittedBox(fit: BoxFit.scaleDown, child: number),
      ],
    );
  }
}

/// 칸 왼쪽 절반은 앞 작업, 오른쪽 절반은 이 작업이 끝났는지로 칠한다.
class _LinkPainter extends CustomPainter {
  const _LinkPainter({
    required this.kind,
    required this.y,
    required this.gap,
    required this.left,
    required this.right,
    required this.line,
    required this.faint,
    required this.done,
  });
  final _Kind kind;
  final double y, gap;

  /// 그 쪽 길이 끝났는지. null이면 그 쪽에 길이 없다.
  final bool? left, right;
  final Color line, faint, done;

  @override
  void paint(Canvas canvas, Size size) {
    final mid = size.width / 2;
    if (left case final d?) _segment(canvas, 0, mid - gap, d);
    if (right case final d?) _segment(canvas, mid + gap, size.width, d);
  }

  void _segment(Canvas canvas, double from, double to, bool finished) {
    if (to - from < 2) return;
    switch (kind) {
      case _Kind.sketchbook:
        // 연필 물결 점선 (16px 한 물결, 3·2.4 점선).
        final path = Path()..moveTo(from, y);
        for (var x = from; x < to; x += 8) {
          final end = math.min(x + 8, to);
          final up = ((x - from) ~/ 8).isEven;
          path.quadraticBezierTo((x + end) / 2, y + (up ? -4 : 4), end, y);
        }
        _dashed(
          canvas,
          path,
          Paint()
            ..color = faint.withValues(alpha: finished ? 1 : .7)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4
            ..strokeCap = StrokeCap.round,
          3,
          2.4,
        );
      case _Kind.forest:
        // 오솔길: 7px마다 작은 점.
        final paint = Paint()..color = finished ? done.withValues(alpha: .8) : line;
        for (var x = from + 3.5; x < to; x += 7) {
          canvas.drawCircle(Offset(x, y), 1.3, paint);
        }
      case _Kind.panorama:
        canvas.drawLine(
          Offset(from, y),
          Offset(to, y),
          Paint()
            ..color = finished ? done.withValues(alpha: .55) : line
            ..strokeWidth = 1,
        );
      case _Kind.basic || _Kind.grandPrix:
        canvas.drawLine(
          Offset(from, y),
          Offset(to, y),
          Paint()
            ..color = finished ? done.withValues(alpha: .6) : line
            ..strokeWidth = 1.5,
        );
    }
  }

  @override
  bool shouldRepaint(_LinkPainter old) =>
      old.kind != kind ||
      old.y != y ||
      old.gap != gap ||
      old.left != left ||
      old.right != right ||
      old.line != line ||
      old.faint != faint ||
      old.done != done;
}

void _dashed(Canvas canvas, Path path, Paint paint, double on, double off) {
  for (final metric in path.computeMetrics()) {
    for (var d = 0.0; d < metric.length; d += on + off) {
      canvas.drawPath(metric.extractPath(d, math.min(d + on, metric.length)), paint);
    }
  }
}

// 작업 표시

/// 작업 하나의 상태 표시. [cell]이면 작업 칸 안 (그랑프리는 막대, 낙서장은 조금 작은 도장).
class _Mark extends StatelessWidget {
  const _Mark({required this.status, required this.tone, required this.cell});
  final TaskStatus status;
  final _Tone tone;
  final bool cell;

  @override
  Widget build(BuildContext context) {
    final p = tone.p;
    switch (tone.kind) {
      case _Kind.grandPrix:
        return _SkewBar(height: 7, width: 18, status: status, tone: tone, empty: p.lineStrong);
      case _Kind.basic when status == TaskStatus.asking:
        return SizedBox.square(
          dimension: 15,
          child: Center(child: RunSpinner(color: p.ready)),
        );
      case _Kind.panorama:
        final moving = status == TaskStatus.running || status == TaskStatus.asking;
        Widget star(Animation<double>? clock) => CustomPaint(
          size: const Size.square(18),
          painter: _StarPainter(
            size: switch (status) {
              TaskStatus.running => 18,
              TaskStatus.failed => 16,
              TaskStatus.done || TaskStatus.asking => 14,
              _ => 8,
            },
            color: switch (status) {
              TaskStatus.running => p.fg,
              TaskStatus.done => p.accent,
              TaskStatus.failed => p.bad,
              TaskStatus.asking => p.ready,
              _ => p.faint.withValues(alpha: .45),
            },
            glow: switch (status) {
              TaskStatus.running || TaskStatus.done => p.accent,
              TaskStatus.failed => p.bad,
              _ => null,
            },
            period: status == TaskStatus.asking ? 1.2 : 2.4,
            clock: moving ? clock : null,
          ),
        );
        return moving ? TaskTwinkle(builder: star) : star(null);
      case _Kind.basic || _Kind.sketchbook || _Kind.forest:
        final box = switch (tone.kind) {
          _Kind.sketchbook => cell ? 22.0 : 24.0,
          _Kind.forest => 26.0,
          _ => 15.0,
        };
        return CustomPaint(
          size: Size.square(box),
          painter: _MarkPainter(
            kind: tone.kind,
            status: status,
            fg: p.fg,
            faint: p.faint,
            line: p.lineStrong,
            muted: p.muted,
            surface: p.surface,
            bg: p.bg,
            accent: p.accent,
            brand: p.brand,
            onBrand: p.onBrand,
            add: tone.add,
            okBg: tone.okBg,
            runBg: tone.runBg,
            bad: p.bad,
            badBg: tone.badBg,
            ready: p.ready,
          ),
        );
    }
  }
}

/// 기본 점, 낙서장 도장, 숲 징검돌.
class _MarkPainter extends CustomPainter {
  const _MarkPainter({
    required this.kind,
    required this.status,
    required this.fg,
    required this.faint,
    required this.line,
    required this.muted,
    required this.surface,
    required this.bg,
    required this.accent,
    required this.brand,
    required this.onBrand,
    required this.add,
    required this.okBg,
    required this.runBg,
    required this.bad,
    required this.badBg,
    required this.ready,
  });
  final _Kind kind;
  final TaskStatus status;
  final Color fg, faint, line, muted, surface, bg, accent, brand, onBrand, add, okBg, runBg, bad, badBg, ready;

  Paint _fill(Color c) => Paint()..color = c;
  Paint _stroke(Color c, double w) => Paint()
    ..color = c
    ..style = PaintingStyle.stroke
    ..strokeWidth = w
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;

  @override
  void paint(Canvas canvas, Size size) {
    switch (kind) {
      case _Kind.sketchbook:
        _stamp(canvas, size);
      case _Kind.forest:
        _stone(canvas, size);
      default:
        _dot(canvas, size);
    }
  }

  /// 기본: 9px 점. 하는 중·실패는 바깥 3px 테.
  void _dot(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    const r = 4.5;
    switch (status) {
      case TaskStatus.done:
        canvas.drawCircle(c, r, _fill(add));
      case TaskStatus.running:
        canvas.drawCircle(c, r + 3, _fill(runBg));
        canvas.drawCircle(c, r, _fill(accent));
      case TaskStatus.failed:
        canvas.drawCircle(c, r + 3, _fill(badBg));
        canvas.drawCircle(c, r, _fill(bad));
      default:
        canvas.drawCircle(c, r - .75, _stroke(faint, 1.5));
    }
  }

  /// 낙서장: 삐뚤빼뚤한 동그라미 도장. 끝남 ✓(왼쪽으로 기움), 하는 중 ★, 답 기다림 ?, 실패 !.
  void _stamp(Canvas canvas, Size size) {
    final s = size.width;
    final c = size.center(Offset.zero);
    final tilt = switch (status) {
      TaskStatus.done => -6.0,
      TaskStatus.running => 5.0,
      _ => 0.0,
    };
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(tilt * math.pi / 180);
    canvas.translate(-c.dx, -c.dy);
    // 손으로 그린 동그라미: 가로·세로가 조금 다르고 한쪽이 부푼다.
    final rx = s / 2 - 1, ry = s / 2 - 1.6;
    final ring = Path()
      ..moveTo(c.dx + rx, c.dy)
      ..cubicTo(c.dx + rx, c.dy + ry * .6, c.dx + rx * .55, c.dy + ry * 1.04, c.dx - rx * .05, c.dy + ry)
      ..cubicTo(c.dx - rx * .6, c.dy + ry * .98, c.dx - rx * 1.02, c.dy + ry * .5, c.dx - rx * .98, c.dy)
      ..cubicTo(c.dx - rx * .96, c.dy - ry * .62, c.dx - rx * .5, c.dy - ry * 1.06, c.dx + rx * .08, c.dy - ry)
      ..cubicTo(c.dx + rx * .62, c.dy - ry * .96, c.dx + rx * 1.03, c.dy - ry * .55, c.dx + rx, c.dy)
      ..close();
    final (fill, border) = switch (status) {
      TaskStatus.done => (okBg, fg),
      TaskStatus.running => (brand, fg),
      TaskStatus.failed => (bad, fg),
      TaskStatus.asking => (surface, ready),
      _ => (surface, faint),
    };
    canvas.drawPath(ring, _fill(fill));
    if (_waiting(status)) {
      _dashed(canvas, ring, _stroke(border, 2), 3, 2.5);
    } else {
      canvas.drawPath(ring, _stroke(border, 2));
    }
    final u = s / 24;
    switch (status) {
      case TaskStatus.done:
        final check = Path()
          ..moveTo(c.dx - 5 * u, c.dy + .5 * u)
          ..quadraticBezierTo(c.dx - 3 * u, c.dy + 2 * u, c.dx - 1.5 * u, c.dy + 4.5 * u)
          ..quadraticBezierTo(c.dx + 1.5 * u, c.dy - 1.5 * u, c.dx + 5.5 * u, c.dy - 5 * u);
        canvas.drawPath(check, _stroke(add, 2.2 * u));
      case TaskStatus.running:
        canvas.drawPath(_starPath(c, 6.5 * u, 2.7 * u, 5), _fill(onBrand));
      case TaskStatus.failed || TaskStatus.asking:
        final tp = TextPainter(
          text: TextSpan(
            text: status == TaskStatus.failed ? '!' : '?',
            style: F.text(size: 13 * u, weight: 650, color: status == TaskStatus.failed ? bg : ready, height: 1),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, c - Offset(tp.width / 2, tp.height / 2));
        tp.dispose();
      default:
        break;
    }
    canvas.restore();
  }

  /// 숲: 납작한 징검돌. 끝난 돌엔 새싹 두 잎, 하는 중·실패는 테, 답 기다림은 점선 돌.
  void _stone(Canvas canvas, Size size) {
    final stone = Rect.fromLTWH(0, size.height - 13, size.width, 13);
    switch (status) {
      case TaskStatus.done:
        canvas.drawOval(stone, _fill(muted));
        _leaf(canvas, Offset(5, stone.top - 2), mirror: false);
        _leaf(canvas, Offset(size.width - 5, stone.top - 2), mirror: true);
      case TaskStatus.running:
        canvas.drawOval(stone.inflate(3), _fill(runBg));
        canvas.drawOval(stone, _fill(accent));
      case TaskStatus.failed:
        canvas.drawOval(stone.inflate(3), _fill(badBg));
        canvas.drawOval(stone, _fill(bad));
      case TaskStatus.asking:
        _dashed(canvas, Path()..addOval(stone.deflate(1)), _stroke(ready, 2), 3, 2.5);
      default:
        canvas.drawOval(stone, _fill(line));
    }
  }

  /// 잎 하나 (목업 `border-radius:0 100% 0 100%` 8×11, -20° 기울임). [base]는 잎 밑동.
  void _leaf(Canvas canvas, Offset base, {required bool mirror}) {
    canvas.save();
    canvas.translate(base.dx, base.dy);
    if (mirror) canvas.scale(-1, 1);
    canvas.rotate(-20 * math.pi / 180);
    final leaf = Path()
      ..moveTo(0, 0)
      ..quadraticBezierTo(0, -11, 8, -11)
      ..quadraticBezierTo(8, 0, 0, 0)
      ..close();
    canvas.drawPath(leaf, _fill(add));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MarkPainter old) =>
      old.kind != kind ||
      old.status != status ||
      old.fg != fg ||
      old.faint != faint ||
      old.line != line ||
      old.muted != muted ||
      old.surface != surface ||
      old.bg != bg ||
      old.accent != accent ||
      old.brand != brand ||
      old.onBrand != onBrand ||
      old.add != add ||
      old.okBg != okBg ||
      old.runBg != runBg ||
      old.bad != bad ||
      old.badBg != badBg ||
      old.ready != ready;
}

Path _starPath(Offset c, double outer, double inner, int points) {
  final path = Path();
  for (var i = 0; i < points * 2; i++) {
    final r = i.isEven ? outer : inner;
    final a = -math.pi / 2 + i * math.pi / points;
    final o = c + Offset(math.cos(a) * r, math.sin(a) * r);
    if (i == 0) {
      path.moveTo(o.dx, o.dy);
    } else {
      path.lineTo(o.dx, o.dy);
    }
  }
  return path..close();
}

/// 파노라마 별 (네 갈래). [clock]이 있으면 그 시계에 맞춰 반짝인다(밝기 .45·크기 .85까지).
class _StarPainter extends CustomPainter {
  _StarPainter({required this.size, required this.color, required this.glow, required this.period, required this.clock})
    : super(repaint: clock);
  final double size;
  final Color color;
  final Color? glow;

  /// 반짝임 한 번(초).
  final double period;
  final Animation<double>? clock;

  @override
  void paint(Canvas canvas, Size box) {
    var scale = 1.0, alpha = 1.0;
    if (clock case final t?) {
      final phase = (t.value % period) / period;
      final f = .5 - .5 * math.cos(2 * math.pi * phase);
      scale = 1 - .15 * f;
      alpha = 1 - .55 * f;
    }
    final c = box.center(Offset.zero);
    // 목업 clip-path(50% 0, 61% 39%, …): 안쪽 꼭짓점은 바깥의 0.31배.
    final outer = size * scale / 2;
    final star = _starPath(c, outer, outer * .31, 4);
    if (glow case final g?) {
      canvas.drawPath(
        star,
        Paint()
          ..color = g.withValues(alpha: g.a * alpha)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, size >= 18 ? 3 : 2),
      );
    }
    canvas.drawPath(star, Paint()..color = color.withValues(alpha: color.a * alpha));
  }

  @override
  bool shouldRepaint(_StarPainter old) =>
      old.size != size || old.color != color || old.glow != glow || old.period != period || old.clock != clock;
}

/// 파노라마의 하는 중인 별. 애니메이션 줄이기·꺼진 `TickerMode`면 시계 없이(멈춘 별) 그린다.
/// 모든 별이 시계 하나를 같이 듣고, 그 시계는 공용 박자에서 초당 6번만 움직인다.
/// 창이 숨거나 최소화되면 바로, 포커스를 잃고 [RunSpinner.inactiveGrace]가 지나면 멈춘다.
class TaskTwinkle extends StatelessWidget {
  const TaskTwinkle({super.key, required this.builder});
  final Widget Function(Animation<double>? clock) builder;

  static final _clock = _TwinkleClock();

  /// 공유 시계가 박자를 듣는 중인지(테스트용).
  @visibleForTesting
  static bool get debugClockRunning => _clock.running;

  @override
  Widget build(BuildContext context) {
    final still = (MediaQuery.maybeDisableAnimationsOf(context) ?? false) || !TickerMode.valuesOf(context).enabled;
    return RepaintBoundary(child: builder(still ? null : _clock));
  }
}

/// 값은 흐른 시간(초). 12초마다 0으로 돌아간다(2.4초·1.2초 반짝임이 끊기지 않는 길이).
class _TwinkleClock extends Animation<double>
    with AnimationLazyListenerMixin, AnimationLocalListenersMixin, AnimationLocalStatusListenersMixin {
  static const _perSecond = 6;
  static const _wrap = 12 * _perSecond;

  bool _onBeat = false;
  int _step = 0;
  AppLifecycleListener? _life;
  bool _awake = true;
  Timer? _inactiveTimer;

  bool get running => _onBeat;

  @override
  double get value => _step / _perSecond;

  @override
  AnimationStatus get status => AnimationStatus.forward;

  @override
  void didStartListening() {
    _life = AppLifecycleListener(onStateChange: _setLife);
    _setLife(WidgetsBinding.instance.lifecycleState);
  }

  @override
  void didStopListening() {
    _life?.dispose();
    _life = null;
    _inactiveTimer?.cancel();
    _inactiveTimer = null;
    _awake = true;
    _stop();
    _step = 0;
  }

  void _setLife(AppLifecycleState? s) {
    if (s == AppLifecycleState.inactive) {
      _inactiveTimer ??= Timer(RunSpinner.inactiveGrace, () {
        _inactiveTimer = null;
        _awake = false;
        _stop();
      });
      return;
    }
    _inactiveTimer?.cancel();
    _inactiveTimer = null;
    _awake = s == null || s == AppLifecycleState.resumed;
    if (_awake) {
      _start();
    } else {
      _stop();
    }
  }

  void _start() {
    if (_onBeat || _life == null || !_awake) return;
    _onBeat = true;
    Beat.add(_tick);
  }

  void _tick(int beat) {
    if (beat % (Beat.perSecond ~/ _perSecond) != 0) return;
    _step = (_step + 1) % _wrap;
    notifyListeners();
  }

  void _stop() {
    if (!_onBeat) return;
    _onBeat = false;
    Beat.remove(_tick);
  }
}

// 작업 칸

class _TaskCell extends StatelessWidget {
  const _TaskCell({required this.task, required this.tone, required this.face, required this.onTap});
  final TeamTask task;
  final _Tone tone;
  final int face;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = tone.p;
    final kind = tone.kind;
    final s = task.status;
    final gp = kind == _Kind.grandPrix;
    final radius = switch (kind) {
      _Kind.forest => 22.0,
      _ => R.md,
    };
    final chip = switch (s) {
      TaskStatus.done => (L.teamTaskDone, tone.add, tone.okBg),
      TaskStatus.running => (L.teamTaskRunning, p.accent, tone.runBg),
      TaskStatus.asking => (L.teamTaskAsking, p.ready, tone.readyBg),
      TaskStatus.failed => (L.teamTaskFailed, p.bad, tone.badBg),
      _ => null,
    };
    final meta = F.text(size: 11.5, color: p.faint);
    final result = task.result;
    final body = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 30,
          height: kind == _Kind.forest ? 30 : 22,
          child: Center(
            child: _Mark(status: s, tone: tone, cell: true),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TaskNumber(task.id),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        task.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: F.text(size: 12.5, color: p.fg),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  TeamFace(face, size: 16),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      task.deps.isEmpty ? task.assignee : '${task.assignee} · ← ${task.deps.join(', ')}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: meta,
                    ),
                  ),
                  if (chip case (final label, final color, final fill)) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7),
                      decoration: BoxDecoration(
                        color: fill,
                        borderRadius: BorderRadius.circular(switch (kind) {
                          _Kind.grandPrix => 2,
                          _Kind.forest => R.pill,
                          _ => 10,
                        }),
                      ),
                      child: Text(
                        label,
                        maxLines: 1,
                        style: gp
                            ? F.text(size: 11, weight: 600, color: color).copyWith(fontStyle: FontStyle.italic)
                            : F.text(size: 11, color: color),
                      ),
                    ),
                  ],
                ],
              ),
              if (result != null && result.isNotEmpty && (s == TaskStatus.done || s == TaskStatus.failed))
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Tooltip(
                    message: result,
                    child: Text(
                      result,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: F.text(size: 11.5, color: s == TaskStatus.failed ? p.bad : p.muted),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
    final glass = kind == _Kind.panorama;
    Widget cell = Container(
      padding: kind == _Kind.forest ? const EdgeInsets.symmetric(horizontal: 12, vertical: 8) : const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: glass ? p.surface.withValues(alpha: .55) : tone.fillH,
        border: glass ? Border.all(color: p.line) : null,
        borderRadius: BorderRadius.circular(radius),
      ),
      child: body,
    );
    if (kind == _Kind.sketchbook) {
      // 연필로 그은 점선 테두리.
      cell = CustomPaint(
        foregroundPainter: _DashedBorder(color: p.lineStrong, radius: radius),
        child: cell,
      );
    }
    if (_waiting(s)) cell = Opacity(opacity: .6, child: cell);
    return MouseRegion(
      cursor: onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
      child: GestureDetector(
        key: ValueKey('team-task-${task.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: cell,
      ),
    );
  }
}

class _DashedBorder extends CustomPainter {
  const _DashedBorder({required this.color, required this.radius});
  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = RRect.fromRectAndRadius((Offset.zero & size).deflate(.75), Radius.circular(radius));
    _dashed(
      canvas,
      Path()..addRRect(rect),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
      5,
      3,
    );
  }

  @override
  bool shouldRepaint(_DashedBorder old) => old.color != color || old.radius != radius;
}
