// 이번 차례 기록 칩 (DESIGN.md 4.10). 테두리 없는 흐린 글자: 시험관 + 테스트 결과 한 단어, 문서 + 고친 파일 수.
// 문제(실패·파일만 고치고 테스트 안 돌림)일 때만 색을 입힌다. 사이드바 세션 줄 아래와 크게 보기 아래 정보 줄에 쓴다.
// 정보 줄 칩을 누르면 그 위로 자세한 기록 창이 겹쳐 뜬다(터미널 크기는 그대로). 기록은 열 때만 묻는다.

import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../api/turn_types.dart';
import '../i18n/strings.dart';
import '../theme/tokens.dart';
import 'common.dart' show HoverSurface, RunSpinner;

typedef TurnLoader = Future<TurnLog> Function(String sessionId);

String turnTestLabel(TurnTest t) => switch (t) {
  TurnTest.pass => L.turnTestPass,
  TurnTest.fail => L.turnTestFail,
  TurnTest.ran => L.turnTestRan,
  TurnTest.none => L.turnTestNone,
};

/// 칩 글자만. 누르기는 [TurnChipButton].
class TurnChip extends StatelessWidget {
  const TurnChip({super.key, required this.summary});
  final TurnSummary summary;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final testColor = switch (summary.test) {
      TurnTest.fail => p.bad,
      TurnTest.none => p.hot,
      _ => p.faint,
    };
    final style = F.text(size: 11, color: p.faint);
    return Tooltip(
      message: L.turnChipTip(turnTestLabel(summary.test), summary.files),
      waitDuration: const Duration(milliseconds: 500),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.science_outlined, size: 12, color: testColor),
          const SizedBox(width: 3),
          Text(turnTestLabel(summary.test), style: style.copyWith(color: testColor)),
          if (summary.files > 0) ...[
            const SizedBox(width: 10),
            Icon(Icons.description_outlined, size: 12, color: p.faint),
            const SizedBox(width: 3),
            Text('${summary.files}', style: style),
          ],
        ],
      ),
    );
  }
}

/// 정보 줄의 칩. 누르면 위로 기록 창이 뜬다. Esc·바깥 누르기로 닫는다.
class TurnChipButton extends StatefulWidget {
  const TurnChipButton({super.key, required this.sessionId, required this.summary, required this.load});
  final String sessionId;
  final TurnSummary summary;
  final TurnLoader load;

  @override
  State<TurnChipButton> createState() => _TurnChipButtonState();
}

class _TurnChipButtonState extends State<TurnChipButton> {
  final _overlay = OverlayPortalController();
  final _link = LayerLink();
  final _region = Object();
  Future<TurnLog>? _log;

  void _toggle() {
    if (_overlay.isShowing) {
      _overlay.hide();
    } else {
      _log = widget.load(widget.sessionId);
      _overlay.show();
    }
    setState(() {});
  }

  void _close() {
    if (!_overlay.isShowing) return;
    _overlay.hide();
    setState(() {});
  }

  @override
  void didUpdateWidget(TurnChipButton old) {
    super.didUpdateWidget(old);
    // 다른 세션이 되었거나 요약이 바뀌면(새 차례) 열린 창은 닫는다.
    if (old.sessionId != widget.sessionId || old.summary != widget.summary) _overlay.hide();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return TapRegion(
      groupId: _region,
      child: OverlayPortal(
        controller: _overlay,
        overlayChildBuilder: (_) => CompositedTransformFollower(
          link: _link,
          targetAnchor: Alignment.topRight,
          followerAnchor: Alignment.bottomRight,
          offset: const Offset(0, -6),
          child: Align(
            alignment: Alignment.bottomRight,
            child: TapRegion(
              groupId: _region,
              onTapOutside: (_) => _close(),
              child: Focus(
                autofocus: true,
                onKeyEvent: (_, e) {
                  if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
                    _close();
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: _TurnPanel(future: _log!),
              ),
            ),
          ),
        ),
        child: CompositedTransformTarget(
          link: _link,
          child: HoverSurface(
            key: const ValueKey('turn-chip'),
            onTap: _toggle,
            noBorder: true,
            radius: R.sm,
            color: _overlay.isShowing ? p.surface : const Color(0x00000000),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            child: TurnChip(summary: widget.summary),
          ),
        ),
      ),
    );
  }
}

class _TurnPanel extends StatelessWidget {
  const _TurnPanel({required this.future});
  final Future<TurnLog> future;

  static const _filesShown = 8;
  static const _commandsShown = 5;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      key: const ValueKey('turn-panel'),
      width: 380,
      constraints: const BoxConstraints(maxHeight: 420),
      decoration: BoxDecoration(
        color: p.surface2,
        borderRadius: BorderRadius.circular(R.md),
        border: Border.all(color: p.lineStrong),
        boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 24, offset: Offset(0, 8))],
      ),
      child: FutureBuilder<TurnLog>(
        future: future,
        builder: (context, snap) {
          if (snap.hasError) return _note(p, L.turnLoadFailed);
          final log = snap.data;
          if (log == null) {
            return const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: RunSpinner(size: 12)),
            );
          }
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(L.turnTitle, style: F.text(size: 12, weight: 600, color: p.fg)),
                if (log.tests.isNotEmpty) ..._group(p, L.turnTests, [for (final r in log.tests) _run(p, r)]),
                if (log.files.isNotEmpty)
                  ..._group(p, L.turnFiles, [
                    for (final f in log.files.take(_filesShown)) _line(p, Icons.description_outlined, p.faint, f),
                    if (log.files.length > _filesShown) _more(p, log.files.length - _filesShown),
                  ]),
                if (log.denied.isNotEmpty)
                  ..._group(p, L.turnDenied, [for (final d in log.denied) _line(p, Icons.block, p.hot, d)]),
                if (log.commands.isNotEmpty)
                  ..._group(p, L.turnOther, [
                    for (final r in log.commands.take(_commandsShown)) _run(p, r),
                    if (log.commands.length > _commandsShown) _more(p, log.commands.length - _commandsShown),
                  ]),
                if (log.truncated) ...[
                  const SizedBox(height: 8),
                  Text(L.turnTruncated, style: F.text(size: 11, color: p.faint)),
                ],
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _note(Palette p, String text) => Padding(
    padding: const EdgeInsets.all(14),
    child: Text(text, style: F.text(size: 12, color: p.muted)),
  );

  List<Widget> _group(Palette p, String title, List<Widget> lines) => [
    const SizedBox(height: 10),
    Text(title, style: F.text(size: 11, weight: 600, color: p.faint)),
    const SizedBox(height: 3),
    ...lines,
  ];

  Widget _run(Palette p, TurnRun r) => switch (r.result) {
    TurnTest.pass => _line(p, Icons.check, p.ok, r.command),
    TurnTest.fail => _line(p, Icons.close, p.bad, r.command),
    _ => _line(p, Icons.chevron_right, p.faint, r.command),
  };

  Widget _more(Palette p, int n) => _line(p, Icons.more_horiz, p.faint, L.turnMore(n));

  Widget _line(Palette p, IconData icon, Color color, String text) => SizedBox(
    height: 22,
    child: Row(
      children: [
        Icon(icon, size: 13, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Tooltip(
            message: text,
            waitDuration: const Duration(milliseconds: 600),
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: F.code(size: 11, color: p.fg2),
            ),
          ),
        ),
      ],
    ),
  );
}
