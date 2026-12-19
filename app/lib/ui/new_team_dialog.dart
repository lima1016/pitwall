// 새 팀·팀 이름 바꾸기 창 (DESIGN.md 4.9). 이름 1~40자, 서버 오류는 창 안 한 줄.

import 'package:material_ui/material_ui.dart';

import '../api/client.dart' show ApiException;
import '../api/agent.dart';
import '../api/launch_types.dart';
import '../state/team_templates.dart';
import '../settings/app_settings.dart';
import '../api/hooks_types.dart';
import '../api/team_types.dart';
import 'new_session_dialog.dart' show AgentSegments, LocationSegments, WorktreeList;
import 'team_face.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'codex_trust.dart';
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
  bool _ready = false;
  bool get _blocked => widget.team == null && _agent == Agent.codex && !_ready;
  final _store = SettingsStore.forEnvironment();
  late final _saved = TeamTemplate.load(_store);
  TeamTemplate? _template;
  bool _separate = false;
  Team? _created;
  int _done = 0;
  Agent _agent = Agent.claude;

  // 리더 두기 (Claude 팀만). 팀을 만든 뒤 이 위치에 리더 세션을 띄운다.
  bool _leader = false;
  bool _leaderDone = false;
  late final _leaderName = TextEditingController(text: L.teamLeaderName);
  int _leaderFace = 0;
  LaunchLocation _leaderLocation = LaunchLocation.mainFolder;
  String? _leaderTree;
  List<WorktreeEntry>? _trees;
  bool get _missing => widget.controller.hooksFor(Agent.codex)?.state == HookState.unavailable;

  @override
  void dispose() {
    _text.dispose();
    _leaderName.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || _blocked) return;
    if (widget.team == null && _agent == Agent.codex && _missing) {
      setState(() => _error = L.newCodexMissing);
      return;
    }
    final name = _text.text.trim();
    final len = name.characters.length;
    if (len < 1 || len > teamNameMaxChars) {
      setState(() => _error = L.teamNameInvalid);
      return;
    }
    final leaderName = _leaderName.text.trim();
    if (_leader && !_leaderDone && (leaderName.characters.length > teamNameMaxChars || leaderName.contains(',') || leaderName == 'all')) {
      setState(() => _error = L.teamMemberNameInvalid);
      return;
    }
    if (_leader && !_leaderDone && _leaderLocation == LaunchLocation.existingWorktree && (_leaderTree ?? '').isEmpty) {
      setState(() => _error = L.newWorktreeRequired);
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
        final made = _created ??= await widget.controller.createTeam(widget.projectId, name, agent: _agent);
        if (_leader && !_leaderDone && _agent == Agent.claude) {
          await widget.controller.createSession(
            CreateSessionRequest(
              projectId: widget.projectId,
              team: made.id,
              agent: made.agent,
              location: _leaderLocation,
              worktree: _leaderLocation == LaunchLocation.existingWorktree ? _leaderTree : null,
              member: TeamMemberSpec(name: leaderName.isEmpty ? null : leaderName, face: _leaderFace, leader: true),
            ),
          );
          _leaderDone = true;
        }
        final members = _template?.members ?? const <TeamMemberSpec>[];
        while (_done < members.length) {
          if (!mounted) return;
          await widget.controller.createSession(
            CreateSessionRequest(
              projectId: widget.projectId,
              team: made.id,
              agent: made.agent,
              location: _separate ? LaunchLocation.newWorktree : LaunchLocation.mainFolder,
              member: members[_done],
            ),
          );
          _done++;
          if (mounted) setState(() {});
        }
        if (mounted) widget.controller.openTeamChannel(made.id);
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
        onPressed: _busy || _blocked ? null : _submit,
      ),
    ],
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.team == null && _saved.isNotEmpty) ...[
          DropdownButton<TeamTemplate>(
            isExpanded: true,
            value: _template,
            hint: Text(L.teamRestoreTemplate),
            items: [
              for (final t in _saved)
                DropdownMenuItem(value: t, child: Text('${t.name} · ${t.agent.wire} · ${t.members.length}')),
            ],
            onChanged: _busy || _created != null
                ? null
                : (t) => setState(() {
                    _template = t;
                    _text.text = t!.name;
                    if (_agent != t.agent) _ready = false;
                    _agent = t.agent;
                    if (_agent != Agent.claude) _leader = false;
                    _error = null;
                  }),
          ),
          if (_template case final saved?) ...[
            Text(saved.members.map((m) => m.name).join(', '), maxLines: 3, overflow: TextOverflow.ellipsis),
            Text(L.teamRestoreInfo),
            if (_busy || _created != null) Text('$_done / ${saved.members.length}'),
            CheckboxListTile(
              value: _separate,
              title: Text(L.teamSeparate),
              onChanged: _busy || _created != null ? null : (v) => setState(() => _separate = v!),
            ),
            TextButton(
              onPressed: _busy || _created != null
                  ? null
                  : () async {
                      await _store.writeTemplate(saved.name, null);
                      if (mounted) {
                        setState(() {
                          _saved.remove(saved);
                          _template = null;
                        });
                      }
                    },
              child: Text(L.teamTemplateDelete),
            ),
          ],
        ],
        if (_created == null)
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
        if (widget.team == null && _template == null) ...[
          const SizedBox(height: S.s3),
          FieldLabel(L.newAgent),
          AgentSegments(
            value: _agent,
            codexMissing: _missing,
            onChanged: (value) {
              if (_busy) return;
              setState(() {
                _error = value == Agent.codex && _missing ? L.newCodexMissing : null;
                if (_error == null && _agent != value) {
                  _ready = false;
                  _agent = value;
                  _leader = false;
                }
              });
            },
          ),
          const SizedBox(height: S.s1),
          Text(L.teamAgentHint, style: F.text(size: 12, color: context.pal.muted)),
        ],
        if (widget.team == null && _agent == Agent.claude) ..._leaderFields(),
        if (widget.team == null) ...[
          if (_agent == Agent.codex) ...[
            CodexReadiness(
              controller: widget.controller,
              onChange: (ready) {
                if (mounted && ready != _ready) setState(() => _ready = ready);
              },
            ),
            CodexTrustStatus(controller: widget.controller),
          ],
        ],
        if (_error case final e?) ...[const SizedBox(height: S.s2), InlineError(e)],
      ],
    ),
  );

  void _loadTrees() {
    if (_trees != null) return;
    final project = widget.controller.board.projects.where((p) => p.id == widget.projectId).firstOrNull;
    if (project == null) return;
    widget.controller.worktrees(project).then(
      (list) {
        if (mounted) setState(() => _trees = list);
      },
      onError: (Object _) {
        if (mounted) setState(() => _trees = const []);
      },
    );
  }

  List<Widget> _leaderFields() {
    final locked = _busy || _leaderDone;
    return [
      const SizedBox(height: S.s3),
      Row(
        children: [
          Expanded(child: Text(L.teamLeaderSwitch)),
          SettingsSwitch(
            key: const ValueKey('team-leader-switch'),
            label: L.teamLeaderSwitch,
            on: _leader,
            change: locked ? null : (v) => setState(() => _leader = v),
          ),
        ],
      ),
      if (_leader) ...[
        const SizedBox(height: S.s2),
        PwTextField(
          key: const ValueKey('team-leader-name'),
          controller: _leaderName,
          hint: L.teamMemberName,
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
        ),
        const SizedBox(height: S.s2),
        FieldLabel(L.teamMemberFace),
        TeamFacePicker(value: _leaderFace, onChanged: (f) => setState(() => _leaderFace = f)),
        const SizedBox(height: S.s2),
        FieldLabel(L.newLocation),
        LocationSegments(
          value: _leaderLocation,
          onChanged: (loc) {
            if (locked) return;
            setState(() {
              _leaderLocation = loc;
              _error = null;
            });
            if (loc == LaunchLocation.existingWorktree) _loadTrees();
          },
        ),
        if (_leaderLocation == LaunchLocation.existingWorktree && (_trees?.isNotEmpty ?? false)) ...[
          const SizedBox(height: S.s2),
          WorktreeList(
            list: _trees!,
            selected: _leaderTree,
            onSelect: (path) => setState(() {
              _leaderTree = path;
              _error = null;
            }),
          ),
        ],
      ],
    ];
  }
}
