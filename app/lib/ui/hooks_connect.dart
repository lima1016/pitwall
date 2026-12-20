// Claude Code hook 연결 (#40).
// 보드 위 카드 → 미리 보기 대화상자 → [추가]를 눌러야만 쓴다. 설정 창 일반 칸의 "Claude Code" 묶음도 여기 있다.

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../api/agent.dart';
import '../api/hooks_types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../theme/tokens.dart';
import '../update/version.dart';
import 'setup.dart';
import 'common.dart';
import 'codex_trust.dart';
import 'dialog_kit.dart' show InlineError;

/// 앱을 켜고 처음 hook이 없거나 낡았다고 알게 되면 연결 창(미리 보기)을 바로 한 번 연다.
/// 창을 닫으면 이번 실행 동안은 다시 열지 않는다(카드·사이드바 줄로 언제든 다시 연다).
/// 쓰기는 창의 [추가]를 눌러야만 한다.
class HooksAutoPrompt extends StatefulWidget {
  const HooksAutoPrompt({super.key, required this.controller, required this.child});
  final BoardController controller;
  final Widget child;

  @override
  State<HooksAutoPrompt> createState() => _HooksAutoPromptState();
}

class _HooksAutoPromptState extends State<HooksAutoPrompt> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_check);
    _check();
  }

  @override
  void didUpdateWidget(HooksAutoPrompt old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_check);
      widget.controller.addListener(_check);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_check);
    super.dispose();
  }

  void _check() {
    if (!mounted || !widget.controller.takeHooksPrompt()) return;
    // 빌드 중에 알림이 올 수 있어 다음 프레임에 연다.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.controller.firstRun) {
        showDialog<void>(
          context: context,
          builder: (_) => FirstRunTools(controller: widget.controller),
        );
      } else {
        showHooksConnectDialog(context, widget.controller);
      }
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class FirstRunTools extends StatelessWidget {
  const FirstRunTools({super.key, required this.controller});
  final BoardController controller;

  Widget tool(BuildContext context, Agent agent) {
    final status = controller.hooksFor(agent);
    final label = switch (status?.state) {
      HookState.installed => status!.needsTrust ? L.codexTrustPending : L.hooksStateInstalled,
      HookState.missing => L.hooksStateMissing,
      HookState.outdated => L.hooksStateOutdated,
      HookState.unavailable => L.hooksStateUnavailable,
      null => L.hooksStateUnknown,
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xff393d49)),
        color: const Color(0xff24272f),
      ),
      child: Row(
        children: [
          SvgPicture.asset('assets/agents/${agent.wire}.svg', width: 26, height: 26),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  agent == Agent.codex ? 'Codex' : 'Claude Code',
                  style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.bold),
                ),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    color: status?.needsTrust == true ? setupOrange : const Color(0xffbfc4d0),
                  ),
                ),
              ],
            ),
          ),
          if (status?.state.needsConnect == true)
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white,
                side: const BorderSide(color: Color(0xff686f81)),
              ),
              onPressed: controller.status == ConnectionStatus.open
                  ? () => showHooksConnectDialog(context, controller, agent: agent)
                  : null,
              child: Text(L.hooksConnect),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Dialog(
    clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    insetPadding: const EdgeInsets.all(16),
    child: SizedBox(
      width: 840,
      height: 500,
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final connected = Agent.values.any((a) => controller.hooksFor(a)?.state == HookState.installed);
          return SetupFrame(
            title: L.setupTools,
            version: 'v$appVersion',
            actions: [
              SetupAction(
                connected ? L.setupBoard : L.setupLater,
                () => Navigator.of(context).pop(),
                primary: connected,
              ),
            ],
            children: [
              for (final agent in Agent.values) tool(context, agent),
              if (controller.hooksFor(Agent.codex)?.needsTrust == true)
                Material(
                  color: context.pal.surface,
                  child: CodexTrustStatus(controller: controller),
                ),
              const SizedBox(height: 8),
              Text(L.setupNote, style: const TextStyle(fontSize: 13)),
            ],
          );
        },
      ),
    ),
  );
}

/// hook이 없거나 경로가 낡았을 때 보드 위에 보이는 카드. 상태를 모르면 그리지 않는다.
/// Claude Code가 괜찮으면 Codex가 낡았을 때(연결했던 hook 실행 파일이 없어짐 등) Codex 카드를 보인다.
/// Codex를 연결한 적이 없으면(missing) 띄우지 않는다.
class HooksConnectCard extends StatelessWidget {
  const HooksConnectCard({super.key, required this.controller});
  final BoardController controller;

  @override
  Widget build(BuildContext context) {
    final claude = controller.hooks?.state;
    final codex = claude != null && claude.needsConnect
        ? false
        : controller.hooksFor(Agent.codex)?.state == HookState.outdated;
    final state = codex ? HookState.outdated : claude;
    if (state == null || !state.needsConnect) return const SizedBox.shrink();
    final p = context.pal;
    final outdated = state == HookState.outdated;
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 16, 28, 0),
      child: Container(
        key: ValueKey(codex ? 'codex-hooks-connect-card' : 'hooks-connect-card'),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: p.lineStrong),
        ),
        child: LayoutBuilder(
          builder: (context, box) {
            final text = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  codex ? L.codexCardTitleOutdated : (outdated ? L.hooksCardTitleOutdated : L.hooksCardTitle),
                  style: F.text(size: 13.5, weight: 590, color: p.fg),
                ),
                const SizedBox(height: 3),
                Text(
                  codex
                      ? L.hooksCardOutdated
                      : (outdated ? '${L.hooksCardOutdated} ${L.hooksCardBody}' : L.hooksCardBody),
                  style: F.text(size: 12, color: p.muted, height: 1.45),
                ),
              ],
            );
            final button = PwButton(
              key: ValueKey(codex ? 'codex-hooks-connect' : 'hooks-connect'),
              label: L.hooksConnect,
              icon: Icons.power_outlined,
              onPressed: () => showHooksConnectDialog(context, controller, agent: codex ? Agent.codex : Agent.claude),
            );
            final icon = Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: p.surface2,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: p.line),
              ),
              child: Icon(Icons.power_outlined, size: 17, color: p.fg2),
            );
            // 좁으면 버튼이 설명 아래로 내려간다.
            if (box.maxWidth < 520) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      icon,
                      const SizedBox(width: 12),
                      Expanded(child: text),
                    ],
                  ),
                  const SizedBox(height: 10),
                  button,
                ],
              );
            }
            return Row(
              children: [
                icon,
                const SizedBox(width: 12),
                Expanded(child: text),
                const SizedBox(width: 16),
                button,
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 미리 보기 대화상자. 여는 것만으로는 쓰지 않는다. [추가]를 눌러야 설치 요청 1건.
/// [agent]가 Codex면 Codex `hooks.json` (DESIGN.md 4.8).
Future<void> showHooksConnectDialog(BuildContext context, BoardController controller, {Agent agent = Agent.claude}) =>
    showDialog<void>(
      context: context,
      builder: (_) => HooksPreviewDialog(controller: controller, agent: agent),
    );

class HooksPreviewDialog extends StatefulWidget {
  const HooksPreviewDialog({super.key, required this.controller, this.agent = Agent.claude});
  final BoardController controller;
  final Agent agent;

  @override
  State<HooksPreviewDialog> createState() => _HooksPreviewDialogState();
}

class _HooksPreviewDialogState extends State<HooksPreviewDialog> {
  late final Future<HookPreview> _preview = widget.controller.previewHooks(agent: widget.agent);

  bool get _codex => widget.agent == Agent.codex;

  String _failed(Object e) {
    final m = widget.controller.errorText(e);
    return _codex ? L.codexFailed(m) : L.hooksFailed(m);
  }

  bool _busy = false;
  String? _error;
  HookApplied? _done;

  Future<void> _install() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final done = await widget.controller.installHooks(agent: widget.agent);
      if (mounted) setState(() => _done = done);
    } on Object catch (e) {
      if (mounted) setState(() => _error = _failed(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final screen = MediaQuery.sizeOf(context);
    return AlertDialog(
      backgroundColor: p.surface,
      surfaceTintColor: const Color(0x00000000),
      insetPadding: const EdgeInsets.all(16),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(R.lg),
        side: BorderSide(color: p.line),
      ),
      title: Text(
        _codex ? L.codexPreviewTitle : L.hooksPreviewTitle,
        style: F.title(size: 15, weight: 590, color: p.fg),
      ),
      content: SizedBox(
        width: (screen.width - 120).clamp(240.0, 520.0),
        child: FutureBuilder<HookPreview>(
          future: _preview,
          builder: (context, snap) {
            if (snap.hasError) {
              return InlineError(_failed(snap.error!));
            }
            final pv = snap.data;
            if (pv == null) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: S.s3),
                child: Text(L.dashLoading, style: F.text(size: 13, color: p.muted)),
              );
            }
            return SingleChildScrollView(child: _body(context, pv));
          },
        ),
      ),
      actions: _actions(),
    );
  }

  List<Widget> _actions() {
    if (_done != null) {
      return [
        PwButton(
          key: const ValueKey('hooks-close'),
          label: L.windowClose,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ];
    }
    return [
      PwButton(label: L.permCancel, kind: ButtonKind.secondary, onPressed: () => Navigator.of(context).pop()),
      FutureBuilder<HookPreview>(
        future: _preview,
        builder: (context, snap) {
          final ready = snap.data != null && snap.data!.changes.isNotEmpty && !_busy;
          return PwButton(key: const ValueKey('hooks-add'), label: L.hooksConnect, onPressed: ready ? _install : null);
        },
      ),
    ];
  }

  Widget _body(BuildContext context, HookPreview pv) {
    final p = context.pal;
    final done = _done;
    Widget mono(String s, {Color? color}) => Tooltip(
      message: s,
      child: Text(
        s,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: F.code(size: 11.5, color: color ?? p.fg2),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(L.hooksPreviewFile, style: F.text(size: 12, weight: 590, color: p.fg2)),
        const SizedBox(height: 4),
        mono(pv.settingsPath),
        const SizedBox(height: S.s3),
        if (done != null) ...[
          Text(
            _codex ? L.codexDone : L.hooksDone,
            key: const ValueKey('hooks-done'),
            style: F.text(size: 13, color: p.fg, height: 1.5),
          ),
          if (_codex) ...[
            const SizedBox(height: S.s2),
            CodexTrustStatus(controller: widget.controller, showConnected: true),
          ],
          if (done.backupPath case final b?) ...[
            const SizedBox(height: S.s2),
            mono(L.hooksBackupAt(b), color: p.muted),
          ],
        ] else if (pv.changes.isEmpty)
          Text(L.hooksNoChanges, style: F.text(size: 13, color: p.fg2))
        else ...[
          Text(L.hooksPreviewChanges, style: F.text(size: 12, weight: 590, color: p.fg2)),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: p.surface2,
              borderRadius: BorderRadius.circular(R.sm),
              border: Border.all(color: p.line),
            ),
            child: Column(
              children: [
                for (final c in pv.changes)
                  Padding(
                    key: ValueKey('hooks-change-${c.event}'),
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 130,
                          child: Text(
                            c.event,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: F.code(size: 11.5, color: p.fg),
                          ),
                        ),
                        Text(
                          c.update ? L.hooksUpdatePath : L.hooksAdd,
                          style: F.text(size: 11, weight: 590, color: c.update ? p.hot : p.ok),
                        ),
                        const SizedBox(width: S.s2),
                        Expanded(child: mono(c.command, color: p.muted)),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: S.s3),
          Text(
            pv.backup ? (_codex ? L.codexBackupNote : L.hooksBackupNote) : L.hooksNewFile,
            style: F.text(size: 12, color: p.muted, height: 1.45),
          ),
        ],
        if (_error case final err?) ...[const SizedBox(height: S.s2), InlineError(err)],
      ],
    );
  }
}

/// 설정 창 "에이전트" 칸의 에이전트 한 묶음: 상태 + [다시 연결] [연결 해제].
/// Codex면 승인 대기 중에 설정 열기와 CLI 명령을 보이고, Codex가 없으면 버튼을 끈다 (DESIGN.md 4.8).
class HooksSettingsSection extends StatefulWidget {
  const HooksSettingsSection({super.key, required this.controller, this.agent = Agent.claude});
  final BoardController controller;
  final Agent agent;

  @override
  State<HooksSettingsSection> createState() => _HooksSettingsSectionState();
}

class _HooksSettingsSectionState extends State<HooksSettingsSection> {
  bool _busy = false;
  String? _message;
  String? _error;

  BoardController get c => widget.controller;
  bool get _codex => widget.agent == Agent.codex;

  /// Claude Code는 예전 키 그대로, Codex는 `codex-` 접두.
  ValueKey<String> _key(String k) => ValueKey(_codex ? 'codex-$k' : k);

  Future<void> _disconnect() async {
    final p = context.pal;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: p.surface,
        surfaceTintColor: const Color(0x00000000),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(R.lg),
          side: BorderSide(color: p.line),
        ),
        title: Text(L.hooksDisconnect, style: F.title(size: 15, weight: 590, color: p.fg)),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Text(
            _codex ? L.codexDisconnectConfirm : L.hooksDisconnectConfirm,
            style: F.text(size: 13, color: p.fg2, height: 1.5),
          ),
        ),
        actions: [
          PwButton(label: L.permCancel, kind: ButtonKind.secondary, onPressed: () => Navigator.of(ctx).pop(false)),
          PwButton(
            key: _key('hooks-disconnect-confirm'),
            label: L.hooksDisconnect,
            kind: ButtonKind.danger,
            onPressed: () => Navigator.of(ctx).pop(true),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });
    try {
      await c.uninstallHooks(agent: widget.agent);
      if (mounted) setState(() => _message = _codex ? L.codexDisconnected : L.hooksDisconnected);
    } on Object catch (e) {
      final m = c.errorText(e);
      if (mounted) setState(() => _error = _codex ? L.codexFailed(m) : L.hooksFailed(m));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final p = context.pal;
        final h = c.hooksFor(widget.agent);
        final connected = c.status == ConnectionStatus.open && h?.state != HookState.unavailable;
        final pending = _codex && h?.state == HookState.installed && h!.needsTrust;
        final (label, color) = switch (h?.state) {
          HookState.installed when pending => (L.codexTrustPending, p.hot),
          HookState.installed when h!.otherCopy => (L.hooksStateOtherCopy, p.ok),
          HookState.installed => (L.hooksStateInstalled, p.ok),
          HookState.missing => (L.hooksStateMissing, p.muted),
          HookState.outdated => (L.hooksStateOutdated, p.hot),
          HookState.unavailable => (L.hooksStateUnavailable, p.muted),
          null => (L.hooksStateUnknown, p.muted),
        };
        return Container(
          key: ValueKey(_codex ? 'settings-codex' : 'settings-claude'),
          // 설정 창의 "Claude Code" 묶음 카드 안에 들어간다. 제목은 카드가 단다.
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(L.hooksSettingsHint, style: F.text(size: 12, color: p.muted)),
              const SizedBox(height: S.s2),
              Row(
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    label,
                    key: _key('hooks-state'),
                    style: F.text(size: 12.5, weight: 510, color: color),
                  ),
                  if (h != null && h.settingsPath.isNotEmpty) ...[
                    const SizedBox(width: S.s2),
                    Expanded(
                      child: Tooltip(
                        message: h.settingsPath,
                        child: Text(
                          h.settingsPath,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: F.code(size: 11.5, color: p.muted),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              if (connected && pending) ...[const SizedBox(height: S.s1), CodexTrust(controller: c)],
              const SizedBox(height: S.s2),
              Wrap(
                spacing: S.s2,
                runSpacing: S.s2,
                children: [
                  if (!pending)
                    PwButton(
                      key: _key('hooks-reconnect'),
                      label: _codex && h?.state == HookState.missing ? L.hooksConnect : L.hooksReconnect,
                      icon: Icons.power_outlined,
                      kind: ButtonKind.secondary,
                      onPressed: connected && !_busy
                          ? () => showHooksConnectDialog(context, c, agent: widget.agent)
                          : null,
                    ),
                  PwButton(
                    key: _key('hooks-disconnect'),
                    label: L.hooksDisconnect,
                    kind: ButtonKind.secondary,
                    onPressed: connected && !_busy && h != null && h.state != HookState.missing ? _disconnect : null,
                  ),
                ],
              ),
              if (_message case final m?) ...[
                const SizedBox(height: S.s2),
                Text(m, style: F.text(size: 12, color: p.muted, height: 1.45)),
              ],
              if (_error case final err?) ...[const SizedBox(height: S.s2), InlineError(err)],
            ],
          ),
        );
      },
    );
  }
}
