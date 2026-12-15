import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../notify/notify_prefs.dart';
import '../state/board_controller.dart';
import '../state/inbox.dart';
import '../theme/tokens.dart';
import 'agent_logo.dart';
import 'common.dart';
import 'permission_actions.dart';

Future<void> showApprovalInbox(BuildContext context, BoardController controller) => showDialog<void>(
  context: context,
  builder: (context) {
    final p = context.pal;
    return Align(
      alignment: Alignment.centerRight,
      child: Material(
        key: const ValueKey('approval-inbox'),
        color: p.panel,
        child: SizedBox(
          width: 380,
          child: ListenableBuilder(
            listenable: controller,
            builder: (context, _) {
              final sessions = inboxSessions(controller.board.sessions);
              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(L.approvalTitle, style: F.title(size: 17, weight: 650, color: p.fg)),
                        ),
                        Text(L.inboxWaiting(sessions.length), style: F.text(size: 13, color: p.hot)),
                        PwIconButton(icon: Icons.close, tooltip: L.panelClose, onPressed: () => Navigator.pop(context)),
                      ],
                    ),
                  ),
                  if (controller.actionError case final error?) Text(error, style: F.text(size: 13, color: p.hot)),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      children: [
                        if (sessions.isEmpty)
                          Center(
                            child: Text(L.approvalEmpty, style: F.text(size: 13, color: p.muted)),
                          ),
                        for (final s in sessions)
                          _RequestCard(
                            key: ValueKey((s.key, s.answerableRequestId)),
                            controller: controller,
                            session: s,
                            onClose: () => Navigator.pop(context),
                          ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  },
);

class _RequestCard extends StatelessWidget {
  const _RequestCard({
    required super.key,
    required this.controller,
    required this.session,
    required this.onClose,
    this.onDefer,
  });
  final VoidCallback? onDefer;
  final BoardController controller;
  final Session session;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = session;
    final team = s.team == null ? null : controller.teams.team(s.team!)?.name;
    final subtitle = [
      controller.board.projectName(s.projectId) ?? L.projectsUnclassified,
      ?team,
      agentName(s.agent),
    ].join(' · ');
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.surface,
        border: Border.all(color: p.line),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              AgentLogo(s.agent, size: 16),
              const SizedBox(width: 8),
              Expanded(
                child: Text(s.name, style: F.title(size: 14, weight: 650, color: p.fg)),
              ),
              PwIconButton(
                icon: Icons.open_in_new,
                tooltip: L.jiraSessionOpen,
                onPressed: () {
                  onClose();
                  controller.openSession(s);
                },
              ),
            ],
          ),
          Text(subtitle, style: F.text(size: 12, color: p.muted)),
          const SizedBox(height: 10),
          if (s.pending is PermissionPending)
            PermissionBlock(
              onDefer: onDefer,
              session: s,
              busy: controller.isAnswering(s) || controller.status != ConnectionStatus.open,
              onAnswer: (decision, message) => controller.answerPermission(s, decision, message: message),
            )
          else ...[
            Text(L.status(s.status), style: F.text(size: 13, color: p.hot)),
            AnswerHint(owned: s.isOwned),
          ],
        ],
      ),
    );
  }
}

/// 처음 연결한 목록은 건너뛰고 새 요청만 알린다. 응답과 만료는 보드 상태를 따른다.
class ApprovalPopupHost extends StatefulWidget {
  const ApprovalPopupHost({super.key, required this.controller, required this.child});
  final BoardController controller;
  final Widget child;

  static bool handles(BuildContext context, String? id) =>
      id != null && (context.dependOnInheritedWidgetOfExactType<_PopupRequests>()?.ids.contains(id) ?? false);

  @override
  State<ApprovalPopupHost> createState() => _ApprovalPopupHostState();
}

class _ApprovalPopupHostState extends State<ApprovalPopupHost> {
  Set<String>? _seen;
  final _queue = <String>{};
  final _dismissed = <String>{};
  Timer? _typing;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_trackTyping);
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_trackTyping);
    _typing?.cancel();
    super.dispose();
  }

  // 입력 내용은 저장하지 않는다. 연속 입력 중 튀어나온 팝업이 숫자를 응답으로 받지 않게 한다.
  KeyEventResult _trackTyping(KeyEvent event) {
    if (event is KeyUpEvent || event.synthesized) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed || keyboard.isAltPressed || keyboard.isMetaPressed) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final digit =
        key == LogicalKeyboardKey.digit1 ||
        key == LogicalKeyboardKey.digit2 ||
        key == LogicalKeyboardKey.numpad1 ||
        key == LogicalKeyboardKey.numpad2;
    if (!digit && key.keyLabel.length != 1 && key != LogicalKeyboardKey.backspace) return KeyEventResult.ignored;
    final focus = FocusManager.instance.primaryFocus?.context;
    final answering =
        digit &&
        !keyboard.isShiftPressed &&
        _queue.isNotEmpty &&
        focus?.findAncestorWidgetOfExactType<PermissionActions>()?.onDefer != null &&
        focus?.findAncestorWidgetOfExactType<EditableText>() == null;
    if (answering && _typing == null) return KeyEventResult.ignored;
    _typing?.cancel();
    _typing = Timer(const Duration(seconds: 2), () => _typing = null);
    return answering ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final requests = {for (final s in c.board.sessions) ?s.answerableRequestId: s};
    final previous = _seen;
    _seen = requests.keys.toSet();
    final split = c.split;
    final panes = split != null && split.isSplit ? split.visibleKeys : const <String>[];
    bool inline(Session s) =>
        (panes.isEmpty && s.key == c.focused?.key) || (c.teamChannel != null && s.team == c.teamChannel);

    _dismissed.retainAll(requests.keys);
    _queue.removeWhere((id) => requests[id] == null || inline(requests[id]!));
    // 칸에 이미 떠 있던 요청도 분할하면 한곳에 모은다. 새 요청은 기존 순서를 유지하며 뒤에 붙인다.
    bool? enabled;
    for (final MapEntry(key: id, value: s) in requests.entries) {
      if (_queue.contains(id) || _dismissed.contains(id) || inline(s)) continue;
      if (panes.contains(s.key) || (previous != null && !previous.contains(id))) {
        if (enabled ??= readNotifyPrefsFromEnvironment().needsPermission) _queue.add(id);
      }
    }
    final shown = _queue.firstOrNull;
    void dismiss() => setState(() {
      if (shown != null) {
        _queue.remove(shown);
        _dismissed.add(shown);
      }
    });
    void defer() {
      if (_queue.length < 2) return dismiss();
      setState(() {
        _queue.remove(shown);
        _queue.add(shown!);
      });
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        _PopupRequests(ids: {..._queue, ..._dismissed}, child: widget.child),
        if (requests[shown] case final s?)
          Align(
            alignment: Alignment.bottomRight,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Material(
                key: const ValueKey('approval-popup'),
                elevation: 10,
                color: context.pal.panel,
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: 350,
                  child: SingleChildScrollView(
                    key: ValueKey(shown),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: ApprovalFocus(
                      autofocus: _typing == null &&
                          FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>() == null,
                      onActivate: () {
                        _typing?.cancel();
                        _typing = null;
                      },
                      builder: (active) => Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: TextButton(
                                  onPressed: () {
                                    dismiss();
                                    showApprovalInbox(context, c);
                                  },
                                  child: Text(_queue.length > 1 ? L.inboxWaiting(_queue.length) : L.approvalTitle),
                                ),
                              ),
                              TextButton(
                                onPressed: c.isAnswering(s) ? null : defer,
                                child: Text(active ? 'Esc  ${L.noticeLater}' : L.noticeLater),
                              ),
                              PwIconButton(icon: Icons.close, tooltip: L.panelClose, onPressed: dismiss),
                            ],
                          ),
                          _RequestCard(key: ValueKey(shown), onDefer: defer, controller: c, session: s, onClose: dismiss),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _PopupRequests extends InheritedWidget {
  const _PopupRequests({required this.ids, required super.child});
  final Set<String> ids;

  @override
  bool updateShouldNotify(_PopupRequests oldWidget) =>
      ids.length != oldWidget.ids.length || !ids.containsAll(oldWidget.ids);
}
