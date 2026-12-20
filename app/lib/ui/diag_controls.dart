// 진단 기록 화면 조각: 숨은 열기(설정 버전 10번), 기록 중 알약([끝내기]), 요약 창([복사]), 박자 끄기·켜기,
// 터미널 출력 기록 켜기·끄기와 저장([폴더 열기], DESIGN.md 7장 10).
// 개발자용이라 요약 본문은 번역하지 않는다 (lib/diag/diag_recorder.dart).

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api/types.dart' show Status;
import '../api/runtime.dart' show RuntimeOk, readRuntimeFile, runtimeFile;
import '../diag/diag_recorder.dart';
import '../i18n/strings.dart';
import '../notify/desktop_shell.dart' show ChannelDesktopShell;
import '../theme/tokens.dart';
import '../update/version.dart';
import '../diag/report.dart';
import '../state/board_controller.dart';
import 'beat.dart';
import 'common.dart';
import 'dialog_kit.dart';

part 'diag_dashboard.dart';

/// 설정 버전 글자 누름을 센다. 누름 사이가 [gap]을 넘으면 처음부터.
class DiagUnlock {
  DiagUnlock({this.taps = 10, this.gap = const Duration(seconds: 1)});
  final int taps;
  final Duration gap;
  int _count = 0;
  DateTime? _last;

  /// 열렸다. 앱이 켜져 있는 동안만 기억한다(저장하지 않음).
  bool unlocked = false;

  /// 이번 누름으로 [taps]번이 찼으면 true.
  bool tap(DateTime now) {
    final last = _last;
    if (last == null || now.difference(last) > gap) _count = 0;
    _last = now;
    _count++;
    if (_count >= taps) unlocked = true;
    return _count >= taps;
  }
}

/// 설정 [개발자] 탭을 여는 누름 수. 앱 전체에서 하나.
final diagUnlock = DiagUnlock();
ValueNotifier<int> get _markCount => diag.markCount;

void _markIssue([Incident type = Incident.manual]) {
  final timeline = diag.current?.timeline;
  if (timeline == null) return;
  diag.mark(type);
  _markCount.value = timeline.marks.length + timeline.expiredMarks;
}

/// 기록을 시작한다. 요약 첫 줄의 환경도 여기서 잰다.
void startDiag(BuildContext context, [BoardController? controller]) {
  if (diag.active) return;
  _markCount.value = 0;
  final view = View.of(context);
  diag.refreshRate = () => view.display.refreshRate;
  final focus = FocusManager.instance;
  KeyEventResult shortcut(KeyEvent event) {
    final keys = HardwareKeyboard.instance;
    if (event.logicalKey != LogicalKeyboardKey.f12 || !keys.isControlPressed || !keys.isAltPressed) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) {
      _markIssue();
    }
    return KeyEventResult.handled;
  }

  focus.addEarlyKeyEventHandler(shortcut);
  void clean() {
    if (diag.active) return;
    focus.removeEarlyKeyEventHandler(shortcut);
    diag.removeListener(clean);
    diag.procSample = null;
    diag.refreshRate = null;
  }

  diag.addListener(clean);
  // 서버 pid는 시작할 때 한 번 읽는다(5초마다 UI 스레드에서 파일을 읽지 않게). 없으면 0: 시스템·앱 값만.
  final rt = readRuntimeFile(runtimeFile(Platform.environment));
  var pid = controller?.connectedPid ?? (rt is RuntimeOk ? rt.info.pid ?? 0 : 0);
  Map<String, int>? previous;
  var asking = false;
  Future<void> counters(DiagSummary? recording) async {
    final api = controller?.api;
    if (asking || api == null || recording == null) return;
    asking = true;
    final owner = pid;
    try {
      final values = await api.diagCounters();
      if (!identical(recording, diag.current) || owner != pid) return;
      final prev = previous;
      previous = values;
      if (prev == null || values.keys.any((k) => values[k]! < (prev[k] ?? 0))) return;
      final totals = recording.timeline.server;
      for (final e in values.entries) {
        final delta = e.value - (prev[e.key] ?? e.value);
        totals[e.key] = (totals[e.key] ?? 0) + delta;
        if (delta > 0 && e.key == 'dropped') diag.note(Incident.queue, delta);
        if (delta > 0 && (e.key == 'failed' || e.key == 'write_errors')) diag.note(Incident.session, delta);
      }
    } catch (_) {
      // 구버전 서버에서도 앱 기록은 계속한다.
    } finally {
      asking = false;
    }
  }

  diag.procSample = () {
    final next = controller?.connectedPid;
    if (next != null && pid != next) {
      pid = next;
      previous = null;
      diag.serverChanged();
      unawaited(_runnerDiag('diagRingStart', {'pid': pid}));
    }
    unawaited(counters(diag.current));
    return _procSample(pid);
  };
  diag.procWindow = _procWindow;
  diag.start(
    DiagEnv(
      appVersion: appVersion,
      os: osLabel(Platform.operatingSystemVersion),
      locale: Platform.localeName,
      dpr: MediaQuery.devicePixelRatioOf(context),
    ),
  );
  if (controller != null) {
    for (final session in controller.board.sessions) {
      diag.current?.timeline.sessionChange(0, session, initial: true);
    }
  }
  unawaited(_runnerDiag('diagMessagesStart'));
  unawaited(_runnerDiag('diagRingStart', {'pid': pid}));
}

/// 멈춘 구간의 CPU·폴트를 런너 링에서 꺼낸다(proc_sample.h `Window`).
Future<List<int>?> _procWindow(int fromMs, int toMs) async {
  final v = await _runnerDiag('diagWindow', [fromMs, toMs]);
  if (v is! List || !v.every((e) => e is int)) return null;
  return v.cast<int>();
}

/// 진단 CPU·메모리 표본을 런너에 묻는다(proc_sample.h). [serverPid]가 0이면 서버·세션 값은 0.
/// 측정은 별도 스레드에서 한다. 결과 대기 시간은 UI 지연으로 세지 않는다.
Future<List<int>?> _procSample(int serverPid) async {
  final pid = serverPid;
  final recording = diag.current;
  var v = await _runnerDiag('diagSample', {'pid': pid});
  for (var i = 0; v == false && i < 40; i++) {
    await Future<void>.delayed(Duration(milliseconds: i < 4 ? 25 : 100));
    if (!identical(recording, diag.current)) return null;
    v = await _runnerDiag('diagSampleReady');
  }
  if (v is! List || !v.every((e) => e is int)) return null;
  return v.cast<int>();
}

/// 런너의 진단 호출(msg_watch.h, proc_sample.h). 런너가 없거나(테스트·macOS) 실패하면 null.
Future<Object?> _runnerDiag(String method, [Object? args]) async {
  try {
    // 답이 없어도 요약은 띄운다.
    return await const MethodChannel(ChannelDesktopShell.channelName)
        .invokeMethod<Object?>(method, args)
        .timeout(const Duration(seconds: 2), onTimeout: () => null);
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}

/// 기록 중 위 줄 알약: ● 경과 분 · [문제 표시] · [끝내기]. 분 또는 표시 횟수가 바뀌면 갱신한다
/// (초마다 그리면 창 전체를 다시 그려 기록이 재는 값을 바꾼다).
class DiagPill extends StatefulWidget {
  const DiagPill({super.key, this.stopKey = const ValueKey('diag-stop'), this.showMark = true});

  /// [끝내기] 버튼 키. 설정 탭과 위 줄에 같이 있을 수 있어 따로 둔다.
  final Key stopKey;
  final bool showMark;

  @override
  State<DiagPill> createState() => _DiagPillState();
}

class _DiagPillState extends State<DiagPill> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _next();
  }

  /// 다음 분이 바뀔 때 한 번 다시 그린다.
  void _next() {
    final us = diag.elapsed.inMicroseconds % Duration.microsecondsPerMinute;
    _tick = Timer(Duration(microseconds: Duration.microsecondsPerMinute - us + 50000), () {
      if (!mounted) return;
      diag.cause(DiagCause.clock);
      setState(() {});
      _next();
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _stop() async {
    // 끝내면 이 알약은 사라진다. 저장을 기다린 뒤에도 요약을 띄울 수 있게 창 쪽 context를 잡아 둔다.
    final host = Navigator.of(context, rootNavigator: true).context;
    final s = diag.stop();
    if (s == null) return;
    unawaited(_runnerDiag('diagRingStop'));
    DiagRecorder.attachWinMessages(s, await _runnerDiag('diagMessagesStop'));
    await saveTerminalTrace(s);
    if (host.mounted) unawaited(showDiagSummary(host, s));
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final e = diag.elapsed;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: p.bad, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        ValueListenableBuilder<int>(
          valueListenable: _markCount,
          builder: (context, n, _) =>
              Text('${e.inMinutes}m${n == 0 ? '' : ' · #$n'}', style: F.code(size: 12, color: p.muted)),
        ),
        const SizedBox(width: 8),
        if (widget.showMark) ...[
          if (MediaQuery.sizeOf(context).width < 900)
            PwIconButton(
              key: const ValueKey('diag-mark'),
              icon: Icons.flag_outlined,
              tooltip: L.diagMark,
              onPressed: _markIssue,
            )
          else
            PwButton(key: const ValueKey('diag-mark'), label: L.diagMark, onPressed: _markIssue),
          const SizedBox(width: 6),
        ],
        PwButton(key: widget.stopKey, label: L.diagStop, kind: ButtonKind.secondary, onPressed: _stop),
      ],
    );
  }
}

Future<void> showDiagSummary(BuildContext context, DiagSummary summary) {
  final text = summary.toText();
  return showDialog<void>(
    context: context,
    builder: (context) => PwDialog(
      title: L.diagSummaryTitle,
      width: 620,
      onClose: () => Navigator.of(context).pop(),
      actions: [
        if (summary.tracePath != null)
          PwButton(
            key: const ValueKey('diag-delete'),
            label: L.diagDelete,
            kind: ButtonKind.secondary,
            onPressed: () async {
              if (!await showConfirm(
                context,
                title: L.diagDelete,
                body: L.diagDeletePrompt,
                confirmLabel: L.diagDelete,
                danger: true,
              )) {
                return;
              }
              final deleted = await deleteTerminalTrace(summary);
              if (!context.mounted) return;
              if (deleted) {
                Navigator.of(context).pop();
              } else {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(L.diagDeleteFailed)));
              }
            },
          ),
        if (summary.tracePath case final path?)
          PwButton(
            key: const ValueKey('diag-open-folder'),
            label: L.diagOpenFolder,
            kind: ButtonKind.secondary,
            onPressed: () => unawaited(
              Platform.isMacOS
                  ? Process.start('/usr/bin/open', ['-R', '--', path])
                  : Process.start('explorer.exe', ['/select,$path']),
            ),
          ),
        PwButton(
          key: const ValueKey('diag-copy'),
          label: L.diagCopy,
          onPressed: () => Clipboard.setData(ClipboardData(text: text)),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SessionHistory(summary.timeline, expanded: true),
          const SizedBox(height: 12),
          ReportActions(summary: summary),
          const SizedBox(height: 12),
          SelectableText(text, style: F.code(size: 12, color: context.pal.fg)),
        ],
      ),
    ),
  );
}

/// 설정 [개발자] 탭의 진단 기록 버튼: 기록 중이 아니면 [시작], 기록 중이면 경과 시간과 [끝내기].
class DiagSettingsControl extends StatelessWidget {
  const DiagSettingsControl({super.key, this.controller});
  final BoardController? controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: diag,
    builder: (context, _) => diag.active
        ? const DiagPill(stopKey: ValueKey('settings-diag-stop'), showMark: false)
        : PwButton(
            key: const ValueKey('diag-start'),
            label: L.diagStart,
            kind: ButtonKind.secondary,
            onPressed: () => startDiag(context, controller),
          ),
  );
}

class BeatSwitch extends StatefulWidget {
  const BeatSwitch({super.key});

  @override
  State<BeatSwitch> createState() => _BeatSwitchState();
}

class _BeatSwitchState extends State<BeatSwitch> {
  @override
  Widget build(BuildContext context) => SettingsSwitch(
    key: const ValueKey('diag-beat'),
    label: L.diagBeat,
    on: !Beat.off,
    change: (value) => setState(() => Beat.off = !value),
  );
}

/// 세션 시작 단계별 시간을 서버 로그에 남기는지. 서버에 묻고 바꾼다(서버 메모리만).
/// 서버에 못 닿으면 버튼이 눌리지 않는다.
class LaunchTimingSwitch extends StatefulWidget {
  const LaunchTimingSwitch({super.key, required this.load, required this.set});

  final Future<bool> Function()? load;
  final Future<bool> Function(bool on)? set;

  @override
  State<LaunchTimingSwitch> createState() => _LaunchTimingSwitchState();
}

class _LaunchTimingSwitchState extends State<LaunchTimingSwitch> {
  /// 모르면(읽는 중·실패) null.
  bool? _on;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_run(widget.load));
  }

  Future<void> _run(Future<bool> Function()? call) async {
    if (call == null) return;
    setState(() => _busy = true);
    bool? on;
    try {
      on = await call();
    } catch (_) {
      on = null;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (on != null) _on = on;
    });
  }

  @override
  Widget build(BuildContext context) {
    final on = _on;
    final set = widget.set;
    return SettingsSwitch(
      key: const ValueKey('diag-launch-timing'),
      label: L.diagLaunchTiming,
      on: on,
      busy: _busy,
      reason: set == null ? L.accNoServer : null,
      change: set == null || on == null || _busy ? null : (value) => _run(() => set(value)),
    );
  }
}

/// 터미널 출력 기록 파일: `<PITWALL_HOME>/diag/terminal.jsonl` 하나. 새로 기록하면 덮어쓴다.
File? defaultTraceFile() {
  final runtime = runtimeFile(Platform.environment);
  if (runtime == null) return null;
  final sep = Platform.pathSeparator;
  return File('${runtime.parent.path}${sep}diag${sep}terminal.jsonl');
}

@visibleForTesting
File? Function() traceFile = defaultTraceFile;

/// 터미널 출력 기록을 두는 시간(DESIGN.md 7장 10).
const traceTtl = Duration(hours: 24);

/// 남은 시간 뒤 한 번 다시 보는 타이머. 테스트가 바꾼다.
@visibleForTesting
Timer Function(Duration, void Function()) traceTimer = Timer.new;
Timer? _staleTrace;

/// 마지막으로 쓴 지 24시간 지난 터미널 출력 기록은 지운다(DESIGN.md 7장 10). 실패해도 넘어간다.
/// 앱을 켤 때와 기록을 쓴 뒤 부른다. 아직 안 지났으면 남은 시간 뒤에 한 번 다시 본다(앱을 며칠 켜 둬도 지운다).
Future<void> deleteStaleTerminalTrace({DateTime? now}) async {
  _staleTrace?.cancel();
  _staleTrace = null;
  final file = traceFile();
  if (file == null) return;
  try {
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file) return;
    final left = traceTtl - (now ?? DateTime.now()).difference(stat.modified);
    if (left > Duration.zero) {
      _staleTrace?.cancel();
      _staleTrace = traceTimer(left, () => unawaited(deleteStaleTerminalTrace()));
      return;
    }
    await file.delete();
  } on FileSystemException {
    return;
  }
}

/// 이전 요약을 열어 둔 사이 같은 경로에 새 기록이 생겼으면 지우지 않는다.
Future<bool> deleteTerminalTrace(DiagSummary summary) async {
  final file = traceFile();
  final trace = summary.trace;
  if (file == null || trace == null || summary.tracePath != file.path) return false;
  try {
    if (await file.length() != trace.bytes || await file.readAsString() != trace.toJsonl()) return false;
    await file.delete();
    summary.trace = null;
    summary.tracePath = null;
    summary.traceNote = null;
    return true;
  } on FileSystemException {
    return false;
  } on FormatException {
    return false;
  }
}

/// 기록을 끝낼 때: 터미널 출력 기록이 있으면 파일에 덮어쓰고 요약에 경로·크기(또는 실패)를 적는다.
Future<void> saveTerminalTrace(DiagSummary s) async {
  final trace = s.trace;
  if (trace == null) return;
  final file = traceFile();
  if (file == null) {
    s.traceNote = 'terminal trace: no pitwall folder';
    return;
  }
  try {
    await file.parent.create(recursive: true);
    await file.writeAsString(trace.toJsonl(), flush: true);
    s.tracePath = file.path;
    final kb = (trace.bytes + 1023) ~/ 1024;
    s.traceNote = 'terminal trace: ${file.path} (${kb}KB${trace.cut ? ', cut' : ''})';
    unawaited(deleteStaleTerminalTrace());
  } on FileSystemException catch (e) {
    s.traceNote = 'terminal trace: save failed (${e.osError?.message ?? e.message})';
  }
}

/// 설정 [개발자] 탭: 다음 진단 기록에 포커스된 터미널 출력도 남길지. 기록 중에는 바꾸지 않는다.
class TraceSwitch extends StatelessWidget {
  const TraceSwitch({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: diag,
    builder: (context, _) => SettingsSwitch(
      key: const ValueKey('diag-trace'),
      label: L.diagTrace,
      on: diag.traceTerminal,
      reason: diag.active ? L.diagTraceLocked : null,
      change: diag.active ? null : (value) => diag.traceTerminal = value,
    ),
  );
}
