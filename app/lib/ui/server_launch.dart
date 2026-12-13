// 서버 자동 실행 화면과 종료 확인 (DESIGN.md 9장 M5.1+, 7.2).
// - LaunchGate: 서버가 준비될 때까지(죽은 서버를 다시 띄우는 동안도) 가운데 영역에 "서버 시작 중…"이나 실패 안내를 보인다.
// - ExitGuard: 창 X를 AppLifecycleListener.onExitRequested로 가로채 ServerSupervisor.handleExit에 맡긴다.
// - ExitDialog: 살아 있는 owned 세션이 있을 때 묻는다. 기본(처음 포커스, Enter)은 서버를 남겨 두기.

import 'dart:ui' show AppExitResponse;

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../server/supervisor.dart';
import '../theme/tokens.dart';
import 'common.dart';

class LaunchGate extends StatelessWidget {
  const LaunchGate({super.key, required this.supervisor, required this.onRetry, required this.child});
  final ServerSupervisor supervisor;
  final VoidCallback onRetry;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: supervisor,
    builder: (context, _) => supervisor.restarting ? _Progress(L.serverRestarting) : switch (supervisor.phase) {
      LaunchPhase.ready => child,
      LaunchPhase.idle || LaunchPhase.checking => _Progress(L.serverChecking),
      LaunchPhase.starting => _Progress(L.serverStarting),
      LaunchPhase.notFound => EmptyState(
        icon: Icons.search_off,
        title: L.exeNotFoundTitle,
        lines: [L.exeNotFoundHint, '${L.exeSearched}: ${supervisor.searched.join(', ')}'],
        action: PwButton(label: L.retry, icon: Icons.refresh, onPressed: onRetry),
      ),
      LaunchPhase.failed => EmptyState(
        icon: Icons.error_outline,
        title: L.startFailedTitle,
        lines: [
          switch (supervisor.failure) {
            LaunchFailure.timeout => L.startFailedTimeout,
            LaunchFailure.exited => L.startFailedExited,
            LaunchFailure.spawn || null => L.startFailedSpawn,
          },
        ],
        action: PwButton(label: L.retry, icon: Icons.refresh, onPressed: onRetry),
      ),
    },
  );
}

class _Progress extends StatelessWidget {
  const _Progress(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          RunSpinner(color: p.accent, size: 20),
          const SizedBox(height: S.s3),
          Text(label, style: F.text(size: 13, color: p.muted)),
        ],
      ),
    );
  }
}

/// 창 닫기 요청을 가로챈다. [child]는 Navigator 아래에 있어야 대화상자를 띄울 수 있다.
class ExitGuard extends StatefulWidget {
  const ExitGuard({super.key, required this.supervisor, required this.child, this.confirm = true});
  final bool confirm;
  final ServerSupervisor supervisor;
  final Widget child;

  @override
  State<ExitGuard> createState() => _ExitGuardState();
}

class _ExitGuardState extends State<ExitGuard> {
  late final AppLifecycleListener _listener = AppLifecycleListener(onExitRequested: _onExitRequested);
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _listener; // 지금 등록한다.
  }

  Future<AppExitResponse> _onExitRequested() async {
    if (_busy) return AppExitResponse.cancel; // 처리 중에 X를 또 눌렀다.
    _busy = true;
    try {
      final close = await widget.supervisor.handleExit(
        (n) => mounted && widget.confirm ? showExitDialog(context, n) : Future.value(ExitChoice.keepServer),
      );
      return close ? AppExitResponse.exit : AppExitResponse.cancel;
    } catch (_) {
      // 무엇이 잘못돼도 서버·세션을 건드리지 않고 닫는다.
      return AppExitResponse.exit;
    } finally {
      _busy = false;
    }
  }

  @override
  void dispose() {
    _listener.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 대화상자를 띄워 선택을 받는다. Esc나 바깥 클릭은 [ExitChoice.cancel].
Future<ExitChoice> showExitDialog(BuildContext context, int count) async =>
    await showDialog<ExitChoice>(context: context, builder: (_) => ExitDialog(count: count)) ?? ExitChoice.cancel;

class ExitDialog extends StatelessWidget {
  const ExitDialog({super.key, required this.count});
  final int count;

  static const keepKey = ValueKey('exit-keep');
  static const stopAllKey = ValueKey('exit-stop-all');
  static const cancelKey = ValueKey('exit-cancel');

  @override
  Widget build(BuildContext context) {
    void pick(ExitChoice c) => Navigator.of(context).pop(c);
    final p = context.pal;
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(R.sm));
    return AlertDialog(
      backgroundColor: p.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(R.lg),
        side: BorderSide(color: p.line),
      ),
      title: Text(L.exitTitle(count), style: F.title(size: 16, weight: 590, color: p.fg)),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Text(L.exitBody, style: F.text(size: 13, color: p.fg2, height: 1.5)),
      ),
      actions: [
        TextButton(
          key: cancelKey,
          onPressed: () => pick(ExitChoice.cancel),
          style: TextButton.styleFrom(foregroundColor: p.fg2, shape: shape),
          child: Text(L.exitCancel, style: F.text(size: 13, color: p.fg2)),
        ),
        TextButton(
          key: stopAllKey,
          onPressed: () => pick(ExitChoice.stopAll),
          style: TextButton.styleFrom(foregroundColor: p.bad, shape: shape),
          child: Text(L.exitStopAll, style: F.text(size: 13, weight: 510, color: p.bad)),
        ),
        // 기본 동작: 처음 포커스를 받아 Enter로 눌린다. 실수로 눌러도 세션이 살아남는다.
        FilledButton(
          key: keepKey,
          autofocus: true,
          onPressed: () => pick(ExitChoice.keepServer),
          style: FilledButton.styleFrom(backgroundColor: p.brand, foregroundColor: p.onBrand, shape: shape),
          child: Text(L.exitKeep, style: F.text(size: 13, weight: 510, color: p.onBrand)),
        ),
      ],
    );
  }
}
