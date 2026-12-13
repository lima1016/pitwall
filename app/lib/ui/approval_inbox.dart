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
  const _RequestCard({required super.key, required this.controller, required this.session, required this.onClose});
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

  @override
  State<ApprovalPopupHost> createState() => _ApprovalPopupHostState();
}

class _ApprovalPopupHostState extends State<ApprovalPopupHost> {
  Set<String>? _seen;
  String? _shown;

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final requests = {for (final s in c.board.sessions) ?s.answerableRequestId: s};
    final previous = _seen;
    _seen = requests.keys.toSet();
    bool visible(Session s) => s.key == c.focused?.key || (c.teamChannel != null && s.team == c.teamChannel);
    final shown = requests[_shown];
    if (shown == null || visible(shown)) _shown = null;
    if (previous != null && _shown == null) {
      for (final entry in requests.entries) {
        if (!previous.contains(entry.key) && !visible(entry.value)) {
          if (readNotifyPrefsFromEnvironment().needsPermission) {
            _shown = entry.key;
          }
          break;
        }
      }
    }
    void dismiss() => setState(() => _shown = null);
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (requests[_shown] case final s?)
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
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Column(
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
                                child: Text(L.approvalTitle),
                              ),
                            ),
                            PwIconButton(icon: Icons.close, tooltip: L.panelClose, onPressed: dismiss),
                          ],
                        ),
                        _RequestCard(key: ValueKey(_shown), controller: c, session: s, onClose: dismiss),
                      ],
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
