// 진단 기록 화면 조각: 숨은 열기(설정 버전 10번), 기록 중 알약([끝내기]), 요약 창([복사]), 박자 끄기·켜기.
// 개발자용이라 요약 본문은 번역하지 않는다 (lib/diag/diag_recorder.dart).

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../diag/diag_recorder.dart';
import '../i18n/strings.dart';
import '../theme/tokens.dart';
import '../update/version.dart';
import 'beat.dart';
import 'common.dart';
import 'dialog_kit.dart';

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

/// 기록을 시작한다. 요약 첫 줄의 환경도 여기서 잰다.
void startDiag(BuildContext context) {
  diag.start(
    DiagEnv(
      appVersion: appVersion,
      os: Platform.operatingSystemVersion,
      locale: Platform.localeName,
      dpr: MediaQuery.devicePixelRatioOf(context),
    ),
  );
}

/// 기록 중 위 줄 알약: ● 경과 시간 · [끝내기].
class DiagPill extends StatefulWidget {
  const DiagPill({super.key, this.stopKey = const ValueKey('diag-stop')});

  /// [끝내기] 버튼 키. 설정 탭과 위 줄에 같이 있을 수 있어 따로 둔다.
  final Key stopKey;

  @override
  State<DiagPill> createState() => _DiagPillState();
}

class _DiagPillState extends State<DiagPill> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  void _stop() {
    final s = diag.stop();
    if (s != null) unawaited(showDiagSummary(context, s));
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final e = diag.elapsed;
    String two(int n) => n.toString().padLeft(2, '0');
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 7, height: 7, decoration: BoxDecoration(color: p.bad, shape: BoxShape.circle)),
        const SizedBox(width: 6),
        Text('${two(e.inMinutes)}:${two(e.inSeconds % 60)}', style: F.code(size: 12, color: p.muted)),
        const SizedBox(width: 8),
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
        PwButton(
          key: const ValueKey('diag-copy'),
          label: L.diagCopy,
          onPressed: () => Clipboard.setData(ClipboardData(text: text)),
        ),
      ],
      child: SelectableText(text, style: F.code(size: 12, color: context.pal.fg)),
    ),
  );
}

/// 설정 [개발자] 탭의 진단 기록 버튼: 기록 중이 아니면 [시작], 기록 중이면 경과 시간과 [끝내기].
class DiagSettingsControl extends StatelessWidget {
  const DiagSettingsControl({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: diag,
    builder: (context, _) => diag.active
        ? const DiagPill(stopKey: ValueKey('settings-diag-stop'))
        : PwButton(
            key: const ValueKey('diag-start'),
            label: L.diagStart,
            kind: ButtonKind.secondary,
            onPressed: () => startDiag(context),
          ),
  );
}

/// 설정 [개발자] 탭: 펫·로딩 고리·"N초"가 같이 듣는 박자를 끄고 켠다. 같은 작업을 켜고·끄고 기록해 비교한다.
class BeatSwitch extends StatefulWidget {
  const BeatSwitch({super.key});

  @override
  State<BeatSwitch> createState() => _BeatSwitchState();
}

class _BeatSwitchState extends State<BeatSwitch> {
  @override
  Widget build(BuildContext context) => PwButton(
    key: const ValueKey('diag-beat'),
    label: Beat.off ? L.diagBeatStart : L.diagBeatStop,
    kind: ButtonKind.secondary,
    onPressed: () => setState(() => Beat.off = !Beat.off),
  );
}
