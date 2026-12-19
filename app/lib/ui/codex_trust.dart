import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api/agent.dart';
import '../api/types.dart' show ProjectSummary;
import '../api/hooks_types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'dialog_kit.dart' show InlineError;
import 'system_open.dart';

/// Codex에 등록된 훅의 승인은 데스크톱 설정 또는 CLI에서 사용자가 직접 한다.
class CodexTrust extends StatefulWidget {
  const CodexTrust({
    super.key,
    required this.controller,
    this.openSettings = openCodexSettings,
  });

  final BoardController controller;
  final Future<void> Function() openSettings;

  @override
  State<CodexTrust> createState() => _CodexTrustState();
}

class _CodexTrustState extends State<CodexTrust> with WidgetsBindingObserver {
  Timer? _timer;
  bool _opening = false;
  bool _failed = false;

  // 창이 앞에 있을 때만 3초마다 묻는다. 최소화하거나 포커스를 잃으면 멈추고, 돌아오면 바로 한 번 묻는다
  // (승인은 보통 Codex 창이나 다른 터미널에서 하므로 돌아오는 순간 반영된다).
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == null || state == AppLifecycleState.resumed) _start();
  }

  void _start() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _check());
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _check();
      _start();
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  void _check() {
    if (ModalRoute.of(context)?.isCurrent == false ||
        !TickerMode.valuesOf(context).enabled) {
      return;
    }
    unawaited(widget.controller.refreshCodexTrust());
  }

  Future<void> _open() async {
    if (_opening) return;
    setState(() {
      _opening = true;
      _failed = false;
    });
    try {
      await widget.openSettings();
    } on Object {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          L.codexTrustLine,
          key: const ValueKey('codex-hooks-trust'),
          style: F.text(size: 12, color: p.fg2, height: 1.5),
        ),
        const SizedBox(height: S.s2),
        Wrap(
          spacing: S.s2,
          runSpacing: S.s2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            PwButton(
              key: const ValueKey('open-codex-settings'),
              label: L.codexOpenSettings,
              icon: Icons.open_in_new,
              onPressed: _opening ? null : _open,
            ),
            const CommandChip('/hooks'),
          ],
        ),
        if (_failed) ...[
          const SizedBox(height: S.s2),
          InlineError(L.codexOpenFailed),
        ],
      ],
    );
  }
}

/// 등록 직후와 팀 생성 창에서도 승인 완료를 즉시 반영한다.
class CodexTrustStatus extends StatelessWidget {
  const CodexTrustStatus({
    super.key,
    required this.controller,
    this.showConnected = false,
  });

  final BoardController controller;
  final bool showConnected;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final status = controller.hooksFor(Agent.codex);
      if (status?.state == HookState.installed && status!.needsTrust) {
        return CodexTrust(controller: controller);
      }
      if (!showConnected || status?.state != HookState.installed) {
        return const SizedBox.shrink();
      }
      return Text(
        L.hooksStateInstalled,
        style: F.text(size: 13, color: context.pal.ok),
      );
    },
  );
}

class CodexReadiness extends StatefulWidget {
  const CodexReadiness({super.key, required this.controller, this.onChange});
  final BoardController controller;
  final ValueChanged<bool>? onChange;

  @override
  State<CodexReadiness> createState() => _CodexReadinessState();
}

class _CodexReadinessState extends State<CodexReadiness> {
  String? _status;

  @override
  void initState() {
    super.initState();
    scheduleMicrotask(() {
      if (mounted) _check();
    });
  }

  Future<void> _check() async {
    if (_status != null) {
      setState(() => _status = null);
      widget.onChange?.call(false);
    }
    final state = await widget.controller.checkCodex();
    if (!mounted) return;
    setState(() => _status = state);
    widget.onChange?.call(state == 'ready');
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final state = _status;
    final c = widget.controller;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                state == null
                    ? L.accChecking
                    : widget.controller.codexStatusText(state),
                style: F.text(size: 12, color: state == 'ready' ? p.ok : p.hot),
              ),
            ),
            TextButton(
              onPressed: state == null
                  ? null
                  : () {
                      unawaited(widget.controller.refreshHooks());
                      _check();
                    },
              child: Text(L.codexRecheck),
            ),
          ],
        ),
        if (state == 'login') const CommandChip('codex login'),
        if (state == 'ready' ||
            state == 'login' ||
            state == 'trust' ||
            state == 'hooks') ...[
          Text(L.codexSetupHint, style: F.text(size: 12, color: p.muted)),
          if (c.board.projects.isNotEmpty)
            PopupMenuButton<ProjectSummary>(
              tooltip: L.codexStartSetup,
              itemBuilder: (_) => [
                for (final project in c.board.projects)
                  PopupMenuItem(
                    value: project,
                    child: Text(
                      project.path,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onSelected: (project) {
                if (!mounted) return;
                Navigator.of(context).pop();
                unawaited(c.quickStart(project, agent: Agent.codex));
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  L.codexStartSetup,
                  style: F.text(size: 13, color: p.accent),
                ),
              ),
            ),
        ],
      ],
    );
  }
}
