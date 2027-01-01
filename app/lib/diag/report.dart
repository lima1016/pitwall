import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'diag_recorder.dart';
import '../i18n/strings.dart';

String stamp(int ms) {
  final d = Duration(milliseconds: ms);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(d.inHours)}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}.${d.inMilliseconds.remainder(1000).toString().padLeft(3, '0')}';
}

String _version(DiagSummary s) =>
    RegExp(r'^\d+\.\d+\.\d+([+-][0-9.]+)?$').hasMatch(s.env.appVersion) ? s.env.appVersion : '-';

Map<String, Object> baseline(DiagSummary s) => {
  'version': _version(s),
  'seconds': s.elapsed.inSeconds,
  'mode': s.mode.index,
  'cores': s.cores,
  'cpu': s.totalTicks == 0 ? -1 : s.avgApp,
  'memory': s.memMaxMb ?? -1,
  'slow': s.frames == 0 ? -1 : 100 * s.slowFrames / s.frames,
  'echo': s.echoMs.isEmpty ? -1 : ([...s.echoMs]..sort())[((s.echoMs.length - 1) * .95).round()],
  'stall': s.maxStallMs ?? -1,
};

String compare(DiagSummary s, Map<String, dynamic> prev) {
  final now = baseline(s);
  if (prev['version'] is! String || !RegExp(r'^[0-9.+-]{1,32}$').hasMatch(prev['version'])) return '';
  final lines = <String>[];
  for (final e in {
    'cpu': L.diagCpuDelta,
    'memory': L.diagMemoryDelta,
    'slow': L.diagFrameDelta,
    'echo': L.diagEchoDelta,
    'stall': L.diagStallDelta,
  }.entries) {
    final a = prev[e.key], b = now[e.key] as num;
    if (a is! num || !a.isFinite || a < 0 || b < 0) continue;
    lines.add(
      '${e.value}  ${a.toStringAsFixed(1)} → ${b.toStringAsFixed(1)}  (${b > a ? '+' : ''}${(b - a).toStringAsFixed(1)})',
    );
  }
  if (lines.isEmpty) return '';
  return [L.diagPrevious(prev['version'] as String, now['version']!), ...lines].join('\n');
}

String incidentSummary(DiagSummary s) {
  final t = s.timeline;
  return [
    L.diagSessionSummary(
      stamp(s.elapsed.inMilliseconds),
      t.marks.length,
      t.counts.values.fold<int>(0, (a, b) => a + b),
    ),
    if (t.counts.isNotEmpty)
      t.counts.entries.map((e) => '${Incident.values.byName(e.key).label} ${e.value}').join(' · '),
    L.diagEchoSummary(t.responses, t.inputMax, t.longInputs, t.frameAfterOutputMax),
    if (s.totalTicks > 0) L.diagAvgCpu(s.avgApp.toStringAsFixed(2)),
    if (t.samples.isEmpty || !t.samples.any((r) => r[8] >= 0)) L.diagNoGpu,
    if (t.omitted + t.expiredMarks > 0) L.diagOmitted(t.omitted, t.expiredMarks),
    for (final m in t.marks) L.diagMarker(stamp(m.at), m.kind.label, m.before.length),
    if (t.counts.containsKey(Incident.stall.name)) L.diagStallHint,
    if (t.counts.containsKey(Incident.mismatch.name) || t.counts.containsKey(Incident.bounce.name)) L.diagResizeHint,
    if (t.longInputs > 0) L.diagEchoHint,
  ].join('\n');
}

// 내보내기 허용 목록. 화면 요약에는 원본 파일 경로가 있어 그대로 쓰지 않는다.
Uint8List encodeReport(DiagSummary s, [String comparison = '']) {
  final t = s.timeline;
  final zip = Archive();
  void add(String name, String text) => zip.addFile(ArchiveFile.string(name, text));
  void json(String name, Object value) => add(name, jsonEncode(value));
  add('summary.md', '# pitwall ${_version(s)}\n\n${incidentSummary(s)}\n\n$comparison\n\n${L.diagReportHint}');
  json('environment.json', {
    ...baseline(s),
    'displays': s.displays,
    'dpr': s.env.dpr,
    'width': s.windowW,
    'height': s.windowH,
    'hz': s.refreshHz,
    'dprChanges': s.dprChanges,
  });
  add('performance.csv', [Timeline.header, for (final r in t.samples) r.join(',')].join('\n'));
  add(
    'frames.csv',
    [
      'ms,frames_total,slow_total,build_peak_us,raster_peak_us',
      for (final r in t.samples) [r[0], r[18], r[19], r[23], r[24]].join(','),
    ].join('\n'),
  );
  json('terminal.json', {
    'commits': s.commits,
    'syncMarkers': s.syncMarkers,
    'double': s.doubleSend,
    'lost': s.dropped,
    'diverged': s.diverged,
    'jumps': s.rowJump,
    'afterOutput': s.rowJumpAfterOut,
    'resizes': s.resizes,
    'mismatch': s.sizeMismatch,
    'bounce': s.sizeBounces,
    'clears': s.clears,
    'resets': s.terminalResets,
    'reconnects': s.reconnects,
    'stageCountTotalMaxUs': t.stageTimes,
    'firstOutputMsRecent': s.echoMs,
    'long': t.longInputs,
    'postFrameMaxMs': t.frameAfterOutputMax,
    'imeBackspace': s.bsIme,
    'ptyBackspace': s.bsPty,
    'cursorHidden': s.cursorHidden,
  });
  json('sessions.json', [
    for (final e in t.sessions.entries)
      {
        'group': e.key,
        'agent': switch (e.value[0]) {
          1 => 'codex',
          2 => 'claude',
          _ => 'other',
        },
        'avgPct': e.value[2] > 0 ? 100 * e.value[1] / e.value[2] : -1,
        'latestMb': e.value[3],
        'peakMb': e.value[4],
        'peakPct': e.value[5],
        'lastMs': e.value[6],
        'samples': e.value[7],
      },
  ]);
  json('incidents.json', {
    'columns': Timeline.header,
    'eventsMsKindValue': t.events.toList(),
    'marks': t.marks.map((m) => m.report()).toList(),
    'counts': t.counts,
    'frameCauses': {for (final c in DiagCause.values) c.name: s.causeFrames[c.index]},
    'windowsSlow': s.winSlow,
    'windowsMessages': [for (final m in s.winMessages) m.toText(stamp)],
    'windowDrag': s.winDrag,
    'isolateMaxMs': s.isoMaxMs,
    'backgroundStalls': s.backgroundStalls,
    'backgroundStallMaxMs': s.backgroundMaxMs,
    'stalls': s.stallLog.map((st) => st.toText()).toList(),
    'spikes': [
      for (final (ms, at) in s.rasterSpikes) [at, ms],
    ],
    'launches': [for (final l in s.launches) l.toText(stamp)],
    'switchesCountMsRecent': [s.switchCount, s.switchMs],
    'slowSwitches': [for (final w in s.slowSwitches) w.toText(stamp)],
    'sessionEvents': [for (final e in t.sessionEvents) '@${stamp(e.at)} · ${e.label}'],
  });
  json('errors.json', {
    'flutter': t.counts[Incident.framework.name] ?? 0,
    'async': t.counts[Incident.asyncError.name] ?? 0,
    'api': t.counts[Incident.api.name] ?? 0,
  });
  json('network.json', {
    'counters': t.server,
    'apiCountTotalMaxMsFailed': t.api,
    'wsTypesCountBytes': t.wsTypes,
    'wsBytes': s.totalBytes[DiagWork.ws.index],
    'wsMessages': s.totalCount[DiagWork.ws.index],
  });
  return ZipEncoder().encodeBytes(zip);
}

Future<String> previousReport(Directory dir, DiagSummary s) async {
  try {
    final f = File('${dir.path}/baseline.json');
    if (await f.length() > 4096) return '';
    return compare(s, jsonDecode(await f.readAsString()) as Map<String, dynamic>);
  } catch (_) {
    return '';
  }
}

Future<File> saveReport(Directory dir, DiagSummary s) async {
  await dir.create(recursive: true);
  final comparison = await previousReport(dir, s);
  final language = currentLanguage;
  final bytes = await Isolate.run(() {
    setLanguage(language);
    return encodeReport(s, comparison);
  });
  final file = File('${dir.path}/report-${DateTime.now().microsecondsSinceEpoch}.zip');
  await file.create(exclusive: true);
  await file.writeAsBytes(bytes, flush: true);
  final temp = File('${file.path}.tmp');
  await temp.create(exclusive: true);
  await temp.writeAsString(jsonEncode(baseline(s)), flush: true);
  await temp.rename('${dir.path}/baseline.json');
  return file;
}
