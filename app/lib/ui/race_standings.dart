import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/board_state.dart';
import '../state/status_groups.dart';
import '../theme/tokens.dart';
import 'agent_logo.dart';
import 'common.dart';
import 'dialog_kit.dart';

class RaceHeading extends StatelessWidget {
  const RaceHeading(this.title, {super.key, this.color});
  final Color? color;
  final String title;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < 2; i++)
          Transform(
            transform: Matrix4.skewX(-.32),
            alignment: Alignment.center,
            child: Container(width: 4, height: 13, color: color ?? p.brand, margin: const EdgeInsets.only(left: 3)),
          ),
        const SizedBox(width: 9),
        Flexible(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: F.title(size: 15, weight: 650, color: p.fg),
          ),
        ),
      ],
    );
  }
}

/// 전체 보드를 복사해 정렬한다. 갱신 시각을 모르는 세션은 같은 묶음의 맨 뒤로 보낸다.
List<Session> raceOrder(BoardState board, {required bool byNumber}) {
  return board.sessions.toList()..sort((a, b) {
    if (!byNumber) {
      final group = statusGroupOf(a.status).index.compareTo(statusGroupOf(b.status).index);
      if (group != 0) return group;
      final x = a.updatedAt, y = b.updatedAt;
      if (x != null && y != null) {
        final time = x.compareTo(y);
        if (time != 0) return time;
      } else if (x != y) {
        return x == null ? 1 : -1;
      }
    }
    return board.raceNumber(a).compareTo(board.raceNumber(b));
  });
}

class RaceStandings extends StatefulWidget {
  const RaceStandings({super.key, required this.controller});
  final BoardController controller;

  @override
  State<RaceStandings> createState() => _RaceStandingsState();
}

class _RaceStandingsState extends State<RaceStandings> {
  bool byNumber = false;
  Status? filter;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final board = widget.controller.board;
    final order = raceOrder(board, byNumber: byNumber);
    final counts = <Status, int>{};
    for (final s in order) {
      counts[s.status] = (counts[s.status] ?? 0) + 1;
    }
    final active = counts.containsKey(filter) ? filter : null;
    final rows = active == null ? order : order.where((s) => s.status == active).toList();
    final decoration = BoxDecoration(
      color: p.panel,
      borderRadius: BorderRadius.circular(R.md),
      border: Border.all(color: p.line),
    );
    Widget table() => Container(
      decoration: decoration,
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth >= 530;
          final age = box.maxWidth >= 365;
          final compact = box.maxWidth < 285;
          final label = F.text(size: 11.5, color: p.muted);
          Widget line({
            required Widget rank,
            required Widget name,
            required Widget agent,
            required Widget status,
            required Widget time,
          }) => Row(
            children: [
              SizedBox(
                width: compact ? 30 : 48,
                child: Center(child: rank),
              ),
              Expanded(child: name),
              if (wide) SizedBox(width: 103, child: agent),
              SizedBox(width: compact ? 30 : 96, child: status),
              if (age)
                SizedBox(
                  width: 84,
                  child: Align(alignment: Alignment.centerRight, child: time),
                ),
              const SizedBox(width: 12),
            ],
          );
          return Column(
            children: [
              SizedBox(
                height: 36,
                child: line(
                  rank: Text(L.raceRank, style: label),
                  name: Text(L.raceSession, style: label),
                  agent: Text(L.raceAgent, style: label),
                  status: Text(compact ? '' : L.raceStatus, style: label),
                  time: Text(L.raceUpdated, style: label),
                ),
              ),
              if (rows.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text(L.boardEmptyTitle, style: F.text(color: p.muted)),
                ),
              if (rows.isNotEmpty)
                SizedBox(
                  height: rows.length.clamp(1, 7) * 66.0,
                  child: ListView.builder(
                    key: ValueKey((active, byNumber)),
                    primary: false,
                    itemExtent: 66,
                    itemCount: rows.length,
                    itemBuilder: (context, i) {
                      final s = rows[i];
                      final color = p.status(s.status);
                      final number = board.raceNumber(s).toString().padLeft(2, '0');
                      final project = board.projectName(s.projectId) ?? L.projectsUnclassified;
                      final meta = ['#$number', project, if (s.branch != s.name) ?s.branch].join('  /  ');
                      return PwPressable(
                        key: ValueKey('race-${s.key}'),
                        semanticLabel: '${i + 1}, ${s.name}, ${L.status(s.status)}',
                        onPressed: () => widget.controller.openSession(s),
                        padding: EdgeInsets.zero,
                        radius: 0,
                        color: p.panel,
                        child: Container(
                          decoration: BoxDecoration(
                            border: Border(top: BorderSide(color: p.line)),
                          ),
                          child: line(
                            rank: FittedBox(
                              child: Text(
                                '${i + 1}',
                                style: F.text(size: 21, weight: 750, color: p.fg).copyWith(fontStyle: FontStyle.italic),
                              ),
                            ),
                            name: Container(
                              padding: const EdgeInsets.only(left: 10, right: 6),
                              decoration: BoxDecoration(
                                border: Border(left: BorderSide(color: color, width: 4)),
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    s.name,
                                    style: F.title(size: 14, weight: 600, color: p.fg),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    meta,
                                    style: F.code(size: 11, color: p.muted),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                            agent: Row(
                              children: [
                                AgentLogo(s.agent),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(agentName(s.agent), style: label, overflow: TextOverflow.ellipsis),
                                ),
                              ],
                            ),
                            status: Row(
                              children: [
                                StatusGlyph(s.status),
                                if (!compact) ...[
                                  const SizedBox(width: 5),
                                  Flexible(
                                    child: Text(
                                      L.status(s.status),
                                      style: F.text(size: 12, color: color),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            time: s.updatedAt == null
                                ? Text('–', style: label)
                                : AgoText(
                                    at: s.updatedAt!,
                                    style: F.text(size: 13, weight: 590, color: color),
                                  ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          );
        },
      ),
    );
    final overview = Container(
      decoration: decoration,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RaceHeading(L.raceOverview),
          const SizedBox(height: 12),
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 280),
              child: AspectRatio(
                aspectRatio: 320 / 210,
                child: CustomPaint(
                  painter: _Circuit(p),
                  child: Center(
                    child: Text(
                      'pitwall',
                      style: F.text(size: 18, weight: 750, color: p.fg).copyWith(fontStyle: FontStyle.italic),
                    ),
                  ),
                ),
              ),
            ),
          ),
          for (final status in [
            Status.needsPermission,
            Status.needsInput,
            Status.working,
            Status.starting,
            Status.idle,
            Status.ended,
            Status.failed,
            Status.stopped,
            Status.unknown,
          ])
            if (counts.containsKey(status) || status.isWaiting || status == Status.working)
              PwPressable(
                key: ValueKey('race-filter-${status.name}'),
                onPressed: counts.containsKey(status)
                    ? () => setState(() => filter = active == status ? null : status)
                    : null,
                selected: active == status,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 9),
                color: active == status ? p.fillHover : p.panel,
                child: Row(
                  children: [
                    Container(width: 16, height: 5, color: p.status(status)),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        L.status(status),
                        style: F.text(size: 13, color: p.fg),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (active == status) Icon(Icons.close, size: 14, color: p.muted),
                    Text(
                      (counts[status] ?? 0).toString().padLeft(2, '0'),
                      style: F.code(size: 14, color: p.status(status)),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          runSpacing: 8,
          children: [
            RaceHeading('${L.raceTitle}   ${rows.length}'),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Segmented<bool>(
                value: byNumber,
                keyPrefix: 'race-sort',
                onChanged: (v) => setState(() => byNumber = v),
                options: [
                  SegmentOption(false, L.racePriority, id: 'priority'),
                  SegmentOption(true, L.raceNumber, id: 'number'),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, box) => box.maxWidth >= 780
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: table()),
                    const SizedBox(width: 16),
                    SizedBox(width: box.maxWidth * .29, child: overview),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [table(), const SizedBox(height: 12), overview],
                ),
        ),
      ],
    );
  }
}

class _Circuit extends CustomPainter {
  _Circuit(this.p);
  final Palette p;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 320);
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..color = p.lineSoft;
    for (double x = 0; x < 320; x += 20) {
      canvas.drawLine(Offset(x, 0), Offset(x, 210), pen);
    }
    for (double y = 0; y < 210; y += 20) {
      canvas.drawLine(Offset(0, y), Offset(320, y), pen);
    }
    pen.strokeWidth = 8;
    canvas.drawPath(
      Path()
        ..moveTo(52, 165)
        ..lineTo(26, 107)
        ..quadraticBezierTo(19, 92, 32, 84)
        ..lineTo(130, 25),
      pen..color = p.hot,
    );
    canvas.drawPath(
      Path()
        ..moveTo(130, 25)
        ..quadraticBezierTo(149, 15, 154, 34)
        ..lineTo(162, 63)
        ..quadraticBezierTo(165, 74, 180, 71)
        ..lineTo(242, 47),
      pen..color = p.question,
    );
    canvas.drawPath(
      Path()
        ..moveTo(242, 47)
        ..quadraticBezierTo(260, 39, 268, 56)
        ..lineTo(295, 120)
        ..quadraticBezierTo(300, 136, 285, 142)
        ..lineTo(230, 162)
        ..quadraticBezierTo(217, 165, 212, 149)
        ..lineTo(201, 123)
        ..quadraticBezierTo(196, 110, 182, 116)
        ..lineTo(146, 132),
      pen..color = p.run,
    );
    canvas.drawPath(
      Path()
        ..moveTo(146, 132)
        ..quadraticBezierTo(133, 139, 134, 155)
        ..lineTo(135, 171)
        ..quadraticBezierTo(136, 188, 115, 188)
        ..lineTo(77, 188)
        ..quadraticBezierTo(62, 188, 52, 165),
      pen..color = p.ok,
    );
    canvas.drawPath(
      Path()
        ..moveTo(64, 166)
        ..lineTo(42, 176)
        ..moveTo(65, 169)
        ..lineTo(43, 179),
      pen
        ..color = p.fg
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_Circuit old) => p != old.p;
}
