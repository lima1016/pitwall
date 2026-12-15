part of 'diag_controls.dart';

class DiagDashboard extends StatefulWidget {
  const DiagDashboard({super.key});
  @override
  State<DiagDashboard> createState() => _DiagDashboardState();
}

class _DiagDashboardState extends State<DiagDashboard> {
  Timer? timer;
  bool details = false;
  @override
  void initState() {
    super.initState();
    diag.addListener(_sync);
    _sync();
  }

  void _sync() {
    timer?.cancel();
    if (diag.active) {
      timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    }
    setState(() {});
  }

  @override
  void dispose() {
    diag.removeListener(_sync);
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = diag.current;
    final t = s?.timeline;
    final rows = t?.recent.toList() ?? <List<int>>[];
    final mode = diag.traceTerminal
        ? L.diagReplay
        : diag.detailed
        ? L.diagDetail
        : L.diagDaily;
    Widget small(String text) => Text(text, style: F.code(size: 12, color: p.muted));
    Widget graph(String title, int i, String unit) {
      final values = [for (final r in rows) r[i]];
      final value = values.lastOrNull ?? -1;
      return SizedBox(
        width: 128,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            small(title),
            Text(value < 0 ? L.diagUnknown : '$value$unit', style: F.title(size: 16, weight: 590, color: p.fg)),
            const SizedBox(height: 4),
            CustomPaint(size: const Size(124, 30), painter: _Trend(values, p.brand, p.line, unit == '%')),
          ],
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.panel,
        border: Border.all(color: p.lineSoft),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (s == null) ...[
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final detailed in [false, true])
                  PwButton(
                    label: detailed ? L.diagDetailRate : L.diagDailyRate,
                    kind: !diag.traceTerminal && diag.detailed == detailed ? ButtonKind.primary : ButtonKind.secondary,
                    onPressed: () {
                      diag.detailed = detailed;
                      diag.traceTerminal = false;
                      setState(() {});
                    },
                  ),
              ],
            ),
            const SizedBox(height: 8),
            small(diagFilesEnabled ? (diag.traceTerminal ? L.diagReplayHelp : L.diagModeHelp) : L.diagSessionHelp),
            small(L.diagShortcut),
          ] else if (t != null) ...[
            Text(
              '$mode  ·  ${stamp(diag.elapsed.inMilliseconds).split('.').first}',
              style: F.title(size: 14, weight: 590, color: p.fg),
            ),
            const SizedBox(height: 10),
            _SessionHistory(t),
            const SizedBox(height: 8),
            PwButton(
              key: const ValueKey('diag-details'),
              label: L.diagDetails,
              kind: ButtonKind.secondary,
              icon: details ? Icons.expand_less : Icons.expand_more,
              onPressed: () => setState(() => details = !details),
            ),
            if (details) ...[
              if (rows.isEmpty)
                small(L.diagWaiting)
              else ...[
                Wrap(
                  spacing: 14,
                  runSpacing: 12,
                  children: [
                    graph(L.diagAppCpu, 2, '%'),
                    graph(L.diagAppMem, 5, ' MB'),
                    graph(L.diagGpu, 8, '%'),
                    graph(L.diagServerCpu, 3, '%'),
                    graph(L.diagTreeCpu, 4, '%'),
                    graph(L.diagTreeMem, 25, ' MB'),
                  ],
                ),
                const SizedBox(height: 8),
                small(L.diagUnits),
                for (final e in t.sessions.entries.where((e) => e.value[6] == rows.last.first).take(8))
                  small(
                    '${switch (e.value[0]) {
                      1 => 'Codex',
                      2 => 'Claude',
                      _ => 'Process',
                    }} #${e.key}   CPU ${(100 * e.value[1] / e.value[2]).toStringAsFixed(1)}%   ${e.value[3] < 0 ? '—' : '${e.value[3]} MB'}',
                  ),
              ],
              const SizedBox(height: 10),
              small(L.diagSlow(s.slowFrames, s.frames, s.stalls, t.inputMax)),
              small(L.diagInput(s.diverged, s.sizeMismatch, s.reconnects)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final k in [
                    Incident.manual,
                    Incident.ime,
                    Incident.screen,
                    Incident.input,
                    Incident.stall,
                    Incident.cpu,
                    Incident.session,
                  ])
                    PwButton(
                      label: k == Incident.manual ? L.diagMark : k.label,
                      kind: ButtonKind.secondary,
                      onPressed: () => setState(() => _markIssue(k)),
                    ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            small(L.diagMarkHint(t.marks.length + t.expiredMarks)),
            for (final e in ([...t.events, ...t.marks]..sort((a, b) => b.at.compareTo(a.at))).take(6))
              Text(
                '${stamp(e.at)}   ${e is Mark ? '● ' : ''}${e.kind.label} ${e.value > 0 ? e.value : ''}',
                style: F.code(size: 12, color: e is Mark ? p.brand : p.fg),
              ),
          ],
        ],
      ),
    );
  }
}

class _Trend extends CustomPainter {
  _Trend(this.values, this.color, this.line, this.percent);
  final List<int> values;
  final Color color, line;
  final bool percent;
  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..color = line
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, size.height), Offset(size.width, size.height), pen);
    var max = percent ? 100 : 1;
    for (final n in values) {
      if (n > max) max = n;
    }
    pen
      ..color = color
      ..strokeWidth = 2;
    Offset? previous;
    for (int i = 0; i < values.length; i++) {
      if (values[i] < 0) {
        previous = null;
        continue;
      }
      final pt = Offset(
        size.width * i / (values.length > 1 ? values.length - 1 : 1),
        size.height * (1 - values[i] / max),
      );
      if (previous != null) canvas.drawLine(previous, pt, pen);
      canvas.drawCircle(pt, 1.5, pen);
      previous = pt;
    }
  }

  @override
  bool shouldRepaint(_Trend old) => true;
}

class _SessionHistory extends StatelessWidget {
  const _SessionHistory(this.timeline, {this.expanded = false});
  final Timeline timeline;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final events = timeline.sessionEvents.toList().reversed;
    if (events.isEmpty) {
      return Text(L.diagSessionHelp, style: F.text(size: 12, color: p.muted));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final e in events.take(expanded ? 100 : 6))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Text(
              '${stamp(e.at)}   ${e.label}',
              style: F.code(size: 12, color: e.status == Status.failed ? p.bad : p.fg),
            ),
          ),
      ],
    );
  }
}

class ReportActions extends StatefulWidget {
  const ReportActions({super.key, required this.summary});
  final DiagSummary summary;
  @override
  State<ReportActions> createState() => _ReportActionsState();
}

class _ReportActionsState extends State<ReportActions> {
  final dir = traceFile()?.parent;
  String comparison = '', message = '';
  File? saved;
  bool busy = false;
  @override
  void initState() {
    super.initState();
    if (dir != null) {
      previousReport(dir!, widget.summary).then((v) {
        if (mounted) setState(() => comparison = v);
      });
    }
  }

  Future<void> export() async {
    setState(() => busy = true);
    try {
      saved = await saveReport(dir!, widget.summary);
      message = L.diagSaved(saved!.path);
    } catch (_) {
      message = L.diagSaveFail;
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SelectableText(incidentSummary(widget.summary), style: F.code(size: 12, color: p.fg)),
        if (comparison.isNotEmpty) SelectableText(comparison, style: F.code(size: 12, color: p.brand)),
        const SizedBox(height: 8),
        Text(L.diagNotice, style: F.code(size: 12, color: p.muted)),
        const SizedBox(height: 6),
        PwButton(
          key: const ValueKey('diag-export'),
          label: busy
              ? L.diagSaving
              : saved == null
              ? L.diagExport
              : L.diagOpen,
          kind: ButtonKind.secondary,
          onPressed: busy || dir == null
              ? null
              : () async {
                  if (saved == null) {
                    await export();
                    return;
                  }
                  try {
                    await Process.start(
                      Platform.isWindows
                          ? 'explorer.exe'
                          : Platform.isMacOS
                          ? '/usr/bin/open'
                          : 'xdg-open',
                      [dir!.path],
                    );
                  } on ProcessException {
                    if (mounted) {
                      setState(() => message = L.diagOpenFail(dir!.path));
                    }
                  }
                },
        ),
        if (message.isNotEmpty) SelectableText(message, style: F.code(size: 12, color: p.muted)),
      ],
    );
  }
}
