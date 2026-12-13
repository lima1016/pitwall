// 새 팀·팀 이름 바꾸기 창 (DESIGN.md 4.9). 이름 1~40자, 서버 오류는 창 안 한 줄.

import 'package:material_ui/material_ui.dart';

import '../api/client.dart' show ApiException;
import '../api/agent.dart';
import '../api/hooks_types.dart';
import '../api/team_types.dart';
import 'new_session_dialog.dart' show AgentSegments;
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'dialog_kit.dart';

/// 서버와 같은 팀 이름 글자 수 상한.
const teamNameMaxChars = 40;

/// 팀 요청 실패를 한 줄로. 아는 서버 코드는 짧은 문구, 그 밖은 [BoardController.errorText].
/// [member]: 팀원을 넣다 난 오류라 이름은 팀원 이름이다.
String teamErrorText(BoardController c, Object e, {bool member = false}) {
  final code = e is ApiException ? e.serverMessage : null;
  return switch (code) {
    'invalid_name' => member ? L.teamMemberNameInvalid : L.teamNameInvalid,
    'duplicate_name' => member ? L.teamMemberNameDuplicate : L.teamNameDuplicate,
    'too_many' => L.teamTooMany,
    'in_other_team' => L.teamInOther,
    'not_owned' => L.teamNotOwned,
    'ended' => L.teamEnded,
    'not_in_team' => L.teamNotIn,
    _ => L.teamFailed(c.errorText(e)),
  };
}

/// [team]이 없으면 [projectId]에 새 팀을 만들고, 있으면 그 팀 이름을 바꾼다. 성공하면 닫힌다.
Future<void> showTeamNameDialog(
  BuildContext context,
  BoardController controller, {
  required String projectId,
  Team? team,
}) => showDialog<void>(
  context: context,
  builder: (_) => _TeamNameDialog(controller: controller, projectId: projectId, team: team),
);

class _TeamNameDialog extends StatefulWidget {
  const _TeamNameDialog({required this.controller, required this.projectId, this.team});
  final BoardController controller;
  final String projectId;
  final Team? team;

  @override
  State<_TeamNameDialog> createState() => _TeamNameDialogState();
}

class _TeamNameDialogState extends State<_TeamNameDialog> {
  late final _text = TextEditingController(text: widget.team?.name ?? '');
  String? _error;
  bool _busy = false;
  Agent _agent = Agent.claude;
  bool get _missing => widget.controller.hooksFor(Agent.codex)?.state == HookState.unavailable;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final name = _text.text.trim();
    final len = name.characters.length;
    if (len < 1 || len > teamNameMaxChars) {
      setState(() => _error = L.teamNameInvalid);
      return;
    }
    final team = widget.team;
    if (team != null && team.name == name) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (team == null) {
        final made = await widget.controller.createTeam(widget.projectId, name, agent: _agent);
        widget.controller.openTeamChannel(made.id);
      } else {
        await widget.controller.renameTeam(team.id, name);
      }
      if (mounted) Navigator.of(context).pop();
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = teamErrorText(widget.controller, e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PwDialog(
    title: widget.team == null ? L.teamNew : L.tabRename,
    width: 400,
    actions: [
      PwButton(label: L.permCancel, kind: ButtonKind.secondary, onPressed: () => Navigator.of(context).pop()),
      PwButton(
        key: const ValueKey('team-name-save'),
        label: widget.team == null ? L.teamCreate : L.tabRenameSave,
        onPressed: _busy ? null : _submit,
      ),
    ],
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PwTextField(
          key: const ValueKey('team-name-field'),
          controller: _text,
          hint: L.teamName,
          autofocus: true,
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
          onSubmitted: (_) => _submit(),
        ),
        if (widget.team == null) ...[
          const SizedBox(height: S.s3),
          FieldLabel(L.newAgent),
          AgentSegments(
            value: _agent,
            codexMissing: _missing,
            onChanged: (value) {
              if (_busy) return;
              setState(() {
                _error = value == Agent.codex && _missing ? L.newCodexMissing : null;
                if (_error == null) _agent = value;
              });
            },
          ),
          const SizedBox(height: S.s1),
          Text(L.teamAgentHint, style: F.text(size: 12, color: context.pal.muted)),
          if (_agent == Agent.codex && widget.controller.hooksFor(Agent.codex)?.state.needsConnect == true)
            Text(L.teamCodexHooks, style: F.text(size: 12, color: context.pal.hot)),
          if (_agent == Agent.codex && widget.controller.hooksFor(Agent.codex)?.needsTrust == true)
            Text(L.codexTrustLine, style: F.text(size: 12, color: context.pal.hot)),
        ],
        if (_error case final e?) ...[const SizedBox(height: S.s2), InlineError(e)],
      ],
    ),
  );
}
