import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../notify/notify_prefs.dart';
import '../pet/pet_controller.dart' show PetApproval, PetController;
import '../pet/pet_overlay.dart' show PetScope;
import '../state/board_controller.dart';
import '../state/inbox.dart';
import '../theme/tokens.dart';
import 'agent_logo.dart';
import 'common.dart';
import 'permission_actions.dart';
import 'terminal_pane.dart' show TerminalPane;
import 'wait_time.dart';

Future<void> showApprovalInbox(BuildContext context, BoardController controller) => showDialog<void>(
  context: context,
  builder: (context) => Align(
    alignment: Alignment.centerRight,
    child: Material(
      key: const ValueKey('approval-inbox'),
      color: context.pal.panel,
      child: SizedBox(width: 380, child: _ApprovalInbox(controller: controller)),
    ),
  ),
);

/// 승인함 목록. 답할 수 있는 요청이 둘 이상이면 [N개 모두 허용]: 두 번 눌러야 보내고,
/// 처음 누를 때 보이던 요청만 허용한다(DESIGN.md 7장 9). 단축키는 없다.
class _ApprovalInbox extends StatefulWidget {
  const _ApprovalInbox({required this.controller});
  final BoardController controller;

  @override
  State<_ApprovalInbox> createState() => _ApprovalInboxState();
}

class _ApprovalInboxState extends State<_ApprovalInbox> {
  /// 확인 상태일 때 처음 누를 때 보이던 요청 id. null이면 확인 전.
  Set<String>? _picked;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final controller = widget.controller;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final sessions = inboxSessions(controller.board.sessions);
        final answerable = [
          for (final s in sessions)
            if (s.pending is PermissionPending && s.answerableRequestId != null && !controller.isAnswering(s)) s,
        ];
        final picked = _picked;
        final live = picked == null ? const <Session>[] : [for (final s in answerable) if (picked.contains(s.answerableRequestId)) s];
        if (picked != null && live.isEmpty) _picked = null;
        final confirming = _picked != null;
        final busy = controller.status != ConnectionStatus.open;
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
            if (confirming || answerable.length > 1)
              Padding(
                key: const ValueKey('approval-allow-all'),
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: confirming
                          ? PwButton(
                              label: L.approvalAllowAllConfirm(live.length),
                              icon: Icons.done_all,
                              onPressed: busy
                                  ? null
                                  : () {
                                      setState(() => _picked = null);
                                      for (final s in live) {
                                        controller.answerPermission(s, Decision.allow);
                                      }
                                    },
                            )
                          : PwButton(
                              label: L.approvalAllowAll(answerable.length),
                              icon: Icons.done_all,
                              kind: ButtonKind.secondary,
                              onPressed: busy
                                  ? null
                                  : () => setState(
                                      () => _picked = {for (final s in answerable) s.answerableRequestId!},
                                    ),
                            ),
                    ),
                    if (confirming) ...[
                      const SizedBox(width: S.s2),
                      PwButton(
                        label: L.permCancel,
                        kind: ButtonKind.secondary,
                        onPressed: () => setState(() => _picked = null),
                      ),
                    ],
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
                      fresh: confirming && s.answerableRequestId != null && !_picked!.contains(s.answerableRequestId),
                      onClose: () => Navigator.pop(context),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _RequestCard extends StatelessWidget {
  const _RequestCard({
    required super.key,
    required this.controller,
    required this.session,
    required this.onClose,
    this.fresh = false,
  });

  /// 일괄 허용 확인 중에 들어와 거기서 빠진 요청.
  final bool fresh;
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
        border: Border.all(color: fresh ? p.hot.withValues(alpha: 0.45) : p.line),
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
              WaitTime(key: ValueKey('approval-wait-${s.key}'), session: s, style: F.text(size: 12, color: p.muted)),
              if (fresh) ...[
                const SizedBox(width: 8),
                Text(L.approvalNew, style: F.text(size: 12, weight: 590, color: p.hot)),
              ],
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
            const AnswerHint(),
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

  // 미룬 요청도 터미널에 다시 뜨지 않게 한다. 승인함에서는 계속 답할 수 있다.
  static bool handles(BuildContext context, String? id, {bool split = false}) {
    if (id == null) return false;
    final popup = context.dependOnInheritedWidgetOfExactType<_PopupRequests>();
    return popup != null && (split || popup.toPet) && popup.ids.contains(id);
  }

  @override
  State<ApprovalPopupHost> createState() => _ApprovalPopupHostState();
}

class _ApprovalPopupHostState extends State<ApprovalPopupHost> {
  Set<String>? _seen;
  final _queue = <String>{};
  final _dismissed = <String>{};
  Timer? _typing;
  PetController? _pet;

  /// 지금 팝업(또는 펫 말풍선)에 보이는 요청. Alt+숫자가 여기에 답한다.
  (String, Session)? _shown;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_trackTyping);
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_trackTyping);
    _typing?.cancel();
    final pet = _pet;
    if (pet != null) WidgetsBinding.instance.addPostFrameCallback((_) => pet.releaseApproval(this));
    super.dispose();
  }

  // 입력 내용은 저장하지 않는다. 연속 입력 중 튀어나온 팝업이 숫자를 응답으로 받지 않게 한다.
  KeyEventResult _trackTyping(KeyEvent event) {
    if (event is KeyUpEvent || event.synthesized) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    final alt = _altAnswer(event, keyboard);
    if (alt != null) return alt;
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

  /// Alt(macOS Option)+1 허용, +2 거부, +3 나중에. 포커스(터미널 입력)는 그대로 둔다.
  /// 팝업이 없으면 null: 키는 원래대로 터미널로 간다. 키 반복은 먹기만 한다(다음 요청을 승인하지 않게).
  /// 창·메뉴가 팝업을 덮고 있으면 답하지 않는다(보이지 않는 요청을 허용하지 않게).
  KeyEventResult? _altAnswer(KeyEvent event, HardwareKeyboard keyboard) {
    final shown = _shown;
    if (shown == null || !keyboard.isAltPressed) return null;
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return null;
    if (keyboard.isControlPressed || keyboard.isShiftPressed || keyboard.isMetaPressed) return null;
    final n = switch (event.logicalKey) {
      LogicalKeyboardKey.digit1 || LogicalKeyboardKey.numpad1 => 1,
      LogicalKeyboardKey.digit2 || LogicalKeyboardKey.numpad2 => 2,
      LogicalKeyboardKey.digit3 || LogicalKeyboardKey.numpad3 => 3,
      _ => 0,
    };
    if (n == 0) return null;
    if (event is! KeyDownEvent) return KeyEventResult.handled;
    final c = widget.controller;
    final (id, s) = shown;
    if (c.isAnswering(s)) return KeyEventResult.handled;
    if (n == 3) {
      _defer(id);
    } else if (s.pending is PermissionPending && c.status == ConnectionStatus.open) {
      c.noteAnswered(s);
      c.answerPermission(s, n == 1 ? Decision.allow : Decision.deny);
    }
    return KeyEventResult.handled;
  }

  /// 터미널이나 입력칸에서 치는 중이면 팝업이 포커스를 가져가지 않는다.
  static bool _inputFocused() {
    final focus = FocusManager.instance.primaryFocus?.context;
    return focus?.findAncestorWidgetOfExactType<EditableText>() != null ||
        focus?.findAncestorWidgetOfExactType<TerminalPane>() != null;
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final requests = {for (final s in c.board.sessions) ?s.answerableRequestId: s};
    final previous = _seen;
    _seen = requests.keys.toSet();
    final split = c.split;
    final panes = split != null && split.isSplit ? split.visibleKeys : const <String>[];
    final pet = PetScope.maybeOf(context);
    final toPet = pet != null && pet.hostsApproval;
    bool visibleInline(Session s) =>
        (panes.isEmpty && s.key == c.focused?.key) || (c.teamChannel != null && s.team == c.teamChannel);

    _dismissed.retainAll(requests.keys);
    _queue.removeWhere((id) => requests[id] == null || (!toPet && visibleInline(requests[id]!)));
    // 이미 대기하던 요청도 해당 세션이나 팀을 열면 펫에서 답할 수 있게 한다.
    bool? enabled;
    for (final MapEntry(key: id, value: s) in requests.entries) {
      if (_queue.contains(id) || _dismissed.contains(id)) continue;
      final visible = visibleInline(s);
      if (visible && !toPet) continue;
      if (visible || panes.contains(s.key) || (previous != null && !previous.contains(id))) {
        if (enabled ??= readNotifyPrefsFromEnvironment().needsPermission) _queue.add(id);
      }
    }
    final shown = _queue.firstOrNull;
    final s = requests[shown];
    _shown = s != null && shown != null ? (shown, s) : null;
    // 지금 포커스를 여기서 본다: 펫 말풍선이 그릴 때는 바뀌는 중인 옛 칸을 볼 수 있다.
    final autofocus = _typing == null && !_inputFocused();
    // 펫과 대기 말풍선을 켰으면 펫 말풍선에 그린다(빌드 중에는 다른 위젯을 바꾸지 않게 다음 프레임에 넘긴다).
    if (pet != _pet) {
      final old = _pet;
      if (old != null) WidgetsBinding.instance.addPostFrameCallback((_) => old.releaseApproval(this));
      _pet = pet;
    }
    if (pet != null) {
      final value = toPet && s != null && shown != null
          ? PetApproval(owner: this, id: shown, builder: (context) => _body(context, s, shown, autofocus))
          : null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        value == null ? pet.releaseApproval(this) : pet.approval.value = value;
      });
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        _PopupRequests(
          ids: {..._queue, ..._dismissed},
          toPet: toPet,
          child: widget.child,
        ),
        // 펫이 없으면 오른쪽 위: 오른쪽 아래는 OS 알림 자리다.
        if (!toPet && s != null && shown != null)
          Align(
            alignment: Alignment.topRight,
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
                    padding: const EdgeInsets.fromLTRB(14, 8, 8, 10),
                    child: _body(context, s, shown, autofocus),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  void _dismiss(String id) {
    if (!mounted) return;
    setState(() {
      _queue.remove(id);
      _dismissed.add(id);
    });
  }

  /// 맨 뒤로 보낸다. 하나뿐이면 닫는다.
  void _defer(String id) {
    if (!mounted) return;
    if (_queue.length < 2) return _dismiss(id);
    setState(() {
      _queue.remove(id);
      _queue.add(id);
    });
  }

  /// 팝업과 펫 말풍선이 같이 쓰는 내용: 세션, 요청 요약과 [허용] [거부], 다음·승인함.
  Widget _body(BuildContext context, Session s, String id, bool autofocus) {
    final c = widget.controller;
    final p = context.pal;
    final count = _queue.length;
    final team = s.team == null ? null : c.teams.team(s.team!)?.name;
    final subtitle = [
      c.board.projectName(s.projectId) ?? L.projectsUnclassified,
      ?team,
      agentName(s.agent),
    ].join(' · ');
    return ApprovalFocus(
      autofocus: autofocus,
      onActivate: () {
        _typing?.cancel();
        _typing = null;
      },
      builder: (active) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              AgentLogo(s.agent, size: 16),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  s.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.title(size: 14, weight: 650, color: p.fg),
                ),
              ),
              if (count > 1)
                Text(
                  '1/$count',
                  style: F.text(size: 12, weight: 590, color: p.hot).copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              PwIconButton(
                icon: Icons.open_in_new,
                tooltip: L.jiraSessionOpen,
                onPressed: () {
                  if (_pet?.hostsApproval != true) _dismiss(id);
                  c.openSession(s);
                },
              ),
              PwIconButton(icon: Icons.close, tooltip: L.panelClose, onPressed: () => _dismiss(id)),
            ],
          ),
          Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12, color: p.muted)),
          const SizedBox(height: 8),
          if (s.pending is PermissionPending)
            PermissionBlock(
              onDefer: () => _defer(id),
              session: s,
              busy: c.isAnswering(s) || c.status != ConnectionStatus.open,
              onAnswer: (decision, message) {
                c.noteAnswered(s);
                c.answerPermission(s, decision, message: message);
              },
            )
          else ...[
            Text(L.status(s.status), style: F.text(size: 13, color: p.hot)),
            const AnswerHint(),
          ],
          Row(
            children: [
              if (count >= 4)
                TextButton(
                  onPressed: () {
                    _dismiss(id);
                    showApprovalInbox(context, c);
                  },
                  child: Text(L.approvalMore(count - 1)),
                ),
              const Spacer(),
              TextButton(
                onPressed: c.isAnswering(s) ? null : () => _defer(id),
                child: Text(
                  '${active ? 'Esc  ' : '${approvalKey(3)}  '}${count > 1 ? L.noticeNext : L.noticeLater}',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PopupRequests extends InheritedWidget {
  const _PopupRequests({required this.ids, required this.toPet, required super.child});
  final Set<String> ids;
  final bool toPet;

  @override
  bool updateShouldNotify(_PopupRequests oldWidget) =>
      toPet != oldWidget.toPet || ids.length != oldWidget.ids.length || !ids.containsAll(oldWidget.ids);
}
