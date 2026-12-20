// 새 세션 창 (DESIGN.md 4.6, M5.3).
// 기존 worktree는 경로 입력 대신 GET /api/projects/:id/git 목록에서 고른다(없거나 실패하면 직접 입력).

import 'dart:async';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../api/hooks_types.dart';
import '../api/launch_types.dart';
import '../api/team_types.dart' show teamFaces;
import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/launch_form.dart';
import '../state/notices.dart';
import '../theme/tokens.dart';
import 'agent_logo.dart';
import 'common.dart';
import 'dialog_kit.dart';
import 'team_face.dart';
import 'team_sidebar.dart' show canJoinTeam;

/// 그 프로젝트를 고른 새 세션 창. 만들면 컨트롤러가 새 세션의 크게 보기를 연다.
/// [intoPane]: 분할 새 칸에서 열었으면 그 칸 id. 만든 세션이 그 칸에 열린다.
Future<void> showNewSessionDialog(
  BuildContext context,
  BoardController controller, {
  String? projectId,
  int? intoPane,
  String? initialBranch,
  String? initialPrompt,
  LaunchLocation? initialLocation,
  String? team,
}) => showDialog<void>(
  context: context,
  builder: (_) => NewSessionDialog(
    controller: controller,
    projectId: projectId,
    intoPane: intoPane,
    initialBranch: initialBranch,
    initialPrompt: initialPrompt,
    // 팀원은 리더 폴더(메인 폴더)에서 시작한다. 일반 세션의 마지막 위치를 따르지 않는다.
    initialLocation: initialLocation ?? (team == null ? controller.lastLocation : LaunchLocation.mainFolder),
    team: team,
  ),
);

class NewSessionDialog extends StatefulWidget {
  const NewSessionDialog({
    super.key,
    required this.controller,
    this.projectId,
    this.intoPane,
    this.initialBranch,
    this.initialPrompt,
    this.initialLocation = LaunchLocation.mainFolder,
    this.team,
  });
  final BoardController controller;

  /// 팀 [+ 팀원]: 띄운 세션을 이 팀에 넣는다(DESIGN.md 4.9). 제목에 `· 팀 이름`, 프로젝트는 팀 것으로 고정.
  final String? team;
  final String? projectId;
  final int? intoPane;

  /// Jira [worktree에서 시작]이 미리 채우는 브랜치(`issue-<KEY>-<slug>`)와 첫 지시 (M6.5-J2). 사용자가 고칠 수 있다.
  final String? initialBranch;
  final String? initialPrompt;

  /// 처음 고른 위치. 기본은 메인 폴더(새 worktree는 체크아웃 시간·디스크가 든다, DESIGN.md 2장).
  final LaunchLocation initialLocation;

  @override
  State<NewSessionDialog> createState() => _NewSessionDialogState();
}

/// worktree 목록 불러오기 상태 (프로젝트마다 한 번).
sealed class _Trees {
  const _Trees();
}

class _TreesLoading extends _Trees {
  const _TreesLoading();
}

class _TreesOk extends _Trees {
  const _TreesOk(this.list);
  final List<WorktreeEntry> list;
}

class _TreesFailed extends _Trees {
  const _TreesFailed(this.message);
  final String message;
}

class _NewSessionDialogState extends State<NewSessionDialog> {
  late String _projectId;
  late LaunchLocation _location = widget.initialLocation;

  /// 실행될 명령 미리보기. 처음엔 접어 둔다.
  bool _preview = false;
  // 팀원은 팀을 만들 때 정한 에이전트를 따른다. 일반 세션의 최근 선택과는 무관하다.
  late Agent _agent = widget.team == null
      ? (_codexMissing ? Agent.claude : widget.controller.lastAgent)
      : widget.controller.teams.team(widget.team!)?.agent ?? Agent.claude;

  /// Codex 칸을 눌렀는데 Codex가 없다: 한 줄 안내.
  bool _codexMissingShown = false;

  /// 서버가 Codex 없음(`unavailable`)이라고 알려 줬다. 모르면 고를 수 있게 둔다.
  bool get _codexMissing => widget.controller.hooksFor(Agent.codex)?.state == HookState.unavailable;
  late final TextEditingController _branch;
  final _base = TextEditingController();
  final _worktreeText = TextEditingController();
  late final _prompt = TextEditingController(text: widget.initialPrompt ?? '');
  String? _pickedWorktree;

  // 팀원 추가 칸. 역할을 고르면 이름·맡을 일이 채워지고, 사용자가 고친 칸은 다시 덮지 않는다.
  final _memberName = TextEditingController();
  final _duty = TextEditingController();
  (String, String) _filled = ('', '');

  /// 고른 역할 (null = 직접 쓰기).
  int? _role;
  int _face = 0;
  String? _error;
  final _trees = <String, _Trees>{};

  /// 프로젝트별 기본 기준 (`GET /api/projects/:id/git`의 `default_base`). 기준 칸 안내 글자.
  final _defaultBases = <String, String?>{};

  /// 프로젝트별 마지막 fetch 시각 (`last_fetch`). 오래됐으면 기준 칸 아래 한 줄.
  final _lastFetch = <String, DateTime?>{};

  /// 이보다 오래 fetch하지 않았으면 알린다.
  static const _staleFetch = Duration(days: 1);

  List<ProjectSummary> get _projects => widget.controller.board.projects;

  ProjectSummary? get _project {
    for (final p in _projects) {
      if (p.id == _projectId) return p;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    final list = _projects;
    _projectId = list.any((p) => p.id == widget.projectId) ? widget.projectId! : (list.isEmpty ? '' : list.first.id);
    // 비워 두면 서버가 서킷 이름을 짓는다 (DESIGN.md 4.6). Jira는 이름을 미리 채운다.
    _branch = TextEditingController(text: widget.initialBranch ?? '');
    _loadBase();
    if (widget.team case final team?) {
      final used = {...?widget.controller.teams.team(team)?.profiles.values.map((p) => p.face)};
      for (var i = teamFaces - 1; i >= 0; i--) {
        if (!used.contains(i)) _face = i;
      }
      final free = L.teamRoles.indexWhere((r) => !_memberNames.contains(r.$1));
      _fillRole(free < 0 ? null : free);
    }
  }

  Set<String> get _memberNames => {for (final s in widget.controller.teams.members(widget.team!)) s.name};

  void _fillRole(int? role) {
    _role = role;
    var (name, duty) = role == null ? ('', '') : L.teamRoles[role];
    final taken = _memberNames;
    if (taken.contains(name)) {
      var n = 2;
      while (taken.contains('$name$n')) {
        n++;
      }
      name = '$name$n';
    }
    if (_memberName.text.isEmpty || _memberName.text == _filled.$1) _memberName.text = name;
    if (_duty.text.isEmpty || _duty.text == _filled.$2) _duty.text = duty;
    _filled = (name, duty);
  }

  /// 서버 `MemberSpec::checked`와 같은 검사. 이름을 비우면 서버가 짓는다.
  String? _memberProblem() {
    final name = _memberName.text.trim();
    if (name.runes.length > 40 || name.contains(',') || name == 'all') return L.teamMemberNameInvalid;
    if (_memberNames.contains(name)) return L.teamMemberNameDuplicate;
    if (_duty.text.trim().runes.length > 500) return L.teamMemberDutyTooLong;
    return null;
  }

  @override
  void dispose() {
    _memberName.dispose();
    _duty.dispose();
    _branch.dispose();
    _base.dispose();
    _worktreeText.dispose();
    _prompt.dispose();
    super.dispose();
  }

  _Trees? get _treesNow => _trees[_projectId];

  /// 기존 worktree에서 실제로 보낼 경로: 목록이 있으면 고른 것, 없으면 직접 입력.
  String get _worktreeValue => switch (_treesNow) {
    _TreesOk(:final list) when list.isNotEmpty => _pickedWorktree ?? '',
    _ => _worktreeText.text,
  };

  LaunchForm get _form => LaunchForm(
    projectId: _projectId,
    location: _location,
    branch: _branch.text,
    base: _base.text,
    worktree: _worktreeValue,
    prompt: _prompt.text,
    agent: _agent,
  );

  void _changed() => setState(() => _error = null);

  void _loadBase() {
    final id = _projectId;
    if (id.isEmpty || _defaultBases.containsKey(id)) return;
    _defaultBases[id] = null;
    widget.controller.fetchGit(id).then(
      (g) {
        if (mounted) {
          setState(() {
            _defaultBases[id] = g.defaultBase;
            _lastFetch[id] = g.lastFetch;
          });
        }
      },
      onError: (Object _) {},
    );
  }

  /// 기본 기준이 원격(`origin/…`)이고 마지막 fetch가 [_staleFetch]보다 오래면 그 경과 시간.
  Duration? _staleFetchAge() {
    final at = _lastFetch[_projectId];
    final base = _defaultBases[_projectId];
    if (at == null || base == null || !base.startsWith('origin/')) return null;
    final age = DateTime.now().difference(at);
    return age >= _staleFetch ? age : null;
  }

  void _loadTrees() {
    final p = _project;
    if (p == null || _trees.containsKey(p.id)) return;
    _trees[p.id] = const _TreesLoading();
    widget.controller.worktrees(p).then(
      (list) {
        if (mounted) setState(() => _trees[p.id] = _TreesOk(list));
      },
      onError: (Object e) {
        if (mounted) setState(() => _trees[p.id] = _TreesFailed(widget.controller.errorText(e)));
      },
    );
  }

  void _chooseAgent(Agent a) {
    setState(() {
      _codexMissingShown = a == Agent.codex && _codexMissing;
      if (!_codexMissingShown) _agent = a;
      _error = null;
    });
  }

  void _chooseLocation(LaunchLocation loc) {
    setState(() {
      _location = loc;
      _error = null;
    });
    if (loc == LaunchLocation.existingWorktree) _loadTrees();
  }

  void _chooseProject(String id) {
    setState(() {
      _projectId = id;
      _pickedWorktree = null;
      _error = null;
    });
    _loadBase();
    if (_location == LaunchLocation.existingWorktree) _loadTrees();
  }

  /// 응답을 기다리지 않고 창을 닫는다: 시작하는 동안에도 다음 세션을 만들 수 있게.
  /// 만들어지면 컨트롤러가 크게 보기를 열고, 실패는 사이드바 오류로 보인다.
  void _submit() {
    final project = _project;
    if (project == null) return;
    final form = _form;
    final problem = validateLaunch(form) ?? (widget.team == null ? null : _memberProblem());
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    final team = widget.team;
    String? orNull(String s) => s.trim().isEmpty ? null : s.trim();
    final member = team == null
        ? null
        : TeamMemberSpec(name: orNull(_memberName.text), duty: orNull(_duty.text), face: _face);
    final notices = NoticeScope.read(context);
    unawaited(
      widget.controller.startInBackground(
        project,
        toRequest(form, team: team, member: member),
        intoPane: widget.intoPane,
        // 201인데 팀에 못 넣었다(띄운 뒤 넣기 실패): 세션은 그대로, 알림 한 줄.
        onCreated: team == null
            ? null
            : (s) {
                if (s.team != team) {
                  notices?.show(AppNotice(id: 'team-error', title: L.teamJoinFailed, tone: NoticeTone.bad));
                }
              },
      ),
    );
    if (team == null) widget.controller.rememberLocation(form.location);
    // 팀원은 터미널 대신 채널에서 맞는다.
    if (team != null) widget.controller.openTeamChannel(team);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final project = _project;
    const gap = SizedBox(height: S.s3);

    final team = widget.team == null
        ? null
        : widget.controller.teams.team(widget.team!);
    final available = [
      if (team != null)
        for (final s in widget.controller.board.sessions)
          if (canJoinTeam(team, s)) s,
    ];
    final body = project == null
        ? Text(L.newNoProjects, style: F.text(size: 13, color: p.muted))
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (team != null && available.isNotEmpty) ...[
                MenuAnchor(
                  style: pwMenuStyle(context, minWidth: 260),
                  menuChildren: [
                    for (final s in available)
                      MenuItemButton(
                        key: ValueKey('team-existing-${s.key}'),
                        leadingIcon: AgentLogo(s.agent),
                        onPressed: () async {
                          final controller = widget.controller;
                          final notices = NoticeScope.read(context);
                          Navigator.of(context).pop();
                          try {
                            await controller.addTeamMember(team.id, s);
                            controller.openTeamChannel(team.id);
                          } on Object {
                            notices?.show(
                              AppNotice(
                                id: 'team-error',
                                title: L.teamJoinFailed,
                                tone: NoticeTone.bad,
                              ),
                            );
                          }
                        },
                        child: Text('${s.name} · ${agentName(s.agent)}'),
                      ),
                  ],
                  builder: (context, menu, _) => PwButton(
                    key: const ValueKey('team-existing'),
                    label: L.teamExisting,
                    kind: ButtonKind.secondary,
                    onPressed: menu.open,
                  ),
                ),
                gap,
              ],
              if (widget.team != null) ...[
                Row(children: [
                  AgentLogo(_agent),
                  const SizedBox(width: S.s2),
                  Text(agentName(_agent), style: F.text(size: 13, color: p.muted)),
                ]),
                gap,
              ] else ...[
                FieldLabel(L.newAgent),
                AgentSegments(value: _agent, codexMissing: _codexMissing, onChanged: _chooseAgent),
                if (_codexMissingShown) ...[
                  const SizedBox(height: S.s1),
                  Text(L.newCodexMissing, key: const ValueKey('new-codex-missing'), style: F.text(size: 11.5, color: p.muted)),
                ],
                gap,
                FieldLabel(L.newProject),
                _ProjectPicker(projects: _projects, selected: project, onSelect: _chooseProject),
                gap,
              ],
              if (widget.team != null) ...[
                FieldLabel(L.teamMemberRole),
                Wrap(
                  spacing: S.s1 + 2,
                  runSpacing: S.s1 + 2,
                  children: [
                    for (final (i, label) in <(int?, String)>[
                      for (final (i, r) in L.teamRoles.indexed) (i, r.$1),
                      (null, L.teamRoleCustom),
                    ])
                      PwPressable(
                        key: ValueKey('team-role-${i ?? 'custom'}'),
                        selected: _role == i,
                        color: _role == i ? p.accent.withValues(alpha: 0.18) : Colors.transparent,
                        borderColor: _role == i ? p.accent : p.line,
                        radius: 14,
                        padding: const EdgeInsets.symmetric(horizontal: S.s3 - 4, vertical: S.s1 + 2),
                        onPressed: () => setState(() {
                          _fillRole(i);
                          _error = null;
                        }),
                        child: Text(label, style: F.text(size: 12.5, color: p.fg)),
                      ),
                  ],
                ),
                gap,
                FieldLabel(L.teamMemberName),
                PwTextField(
                  key: const ValueKey('team-member-name'),
                  controller: _memberName,
                  onChanged: (_) => _changed(),
                  onSubmitted: (_) => _submit(),
                ),
                gap,
                FieldLabel(L.teamMemberDuty),
                PwTextField(
                  key: const ValueKey('team-member-duty'),
                  controller: _duty,
                  minLines: 2,
                  maxLines: 5,
                  onChanged: (_) => _changed(),
                ),
                gap,
                FieldLabel(L.teamMemberFace),
                TeamFacePicker(value: _face, onChanged: (f) => setState(() => _face = f)),
                gap,
              ],
              FieldLabel(L.newLocation),
              LocationSegments(value: _location, onChanged: _chooseLocation),
              gap,
              ..._locationFields(context),
              // 팀원에게 할 말은 채널에서 보낸다.
              if (widget.team == null) ...[
                FieldLabel(L.newPrompt),
                // 여러 줄 칸이라 Enter는 줄바꿈, Ctrl+Enter(macOS ⌘+Enter)가 [시작]. 대화창 안에서만 듣는다.
                CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.enter, control: true): _submit,
                    const SingleActivator(LogicalKeyboardKey.enter, meta: true): _submit,
                  },
                  child: PwTextField(
                    key: const ValueKey('new-prompt'),
                    controller: _prompt,
                    hint: L.newPromptPlaceholder,
                    autofocus: _location == LaunchLocation.mainFolder,
                    minLines: 3,
                    maxLines: 6,
                    onChanged: (_) => _changed(),
                  ),
                ),
                gap,
                PwPressable(
                  key: const ValueKey('new-preview-toggle'),
                  onPressed: () => setState(() => _preview = !_preview),
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(_preview ? Icons.expand_more : Icons.chevron_right, size: 16, color: p.muted),
                      const SizedBox(width: S.s1),
                      Text(L.newPreview, style: F.text(size: 12, color: p.muted)),
                    ],
                  ),
                ),
                if (_preview) ...[
                  const SizedBox(height: S.s1),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: S.s3 - 4, vertical: S.s2 + 2),
                    decoration: BoxDecoration(
                      color: p.bg,
                      borderRadius: BorderRadius.circular(R.sm),
                      border: Border.all(color: p.lineSoft),
                    ),
                    child: SelectableText(
                      commandPreview(project.path, _form),
                      style: F.code(size: 12, color: p.fg2).copyWith(height: 1.6),
                    ),
                  ),
                ],
              ],
              if (_error != null) ...[const SizedBox(height: S.s3 - 4), InlineError(_error!)],
            ],
          );

    final teamName = team?.name;
    return PwDialog(
      title: teamName == null ? L.newTitle : '${L.teamMemberTitle} · $teamName',
      width: 560,
      onClose: () => Navigator.of(context).pop(),
      closeTooltip: L.newCancel,
      actions: [
        PwButton(label: L.newCancel, kind: ButtonKind.secondary, onPressed: () => Navigator.of(context).pop()),
        PwButton(
          label: widget.team == null ? L.newSubmit : L.teamMemberAdd,
          icon: widget.team == null ? Icons.play_arrow_rounded : Icons.add_rounded,
          onPressed: project == null ? null : _submit,
        ),
      ],
      child: body,
    );
  }

  List<Widget> _locationFields(BuildContext context) {
    final p = context.pal;
    const gap = SizedBox(height: S.s3);
    switch (_location) {
      case LaunchLocation.newWorktree:
        return [
          FieldLabel(L.newBranch),
          PwTextField(
            key: const ValueKey('new-branch'),
            controller: _branch,
            mono: true,
            autofocus: true,
            hint: L.newBranchPlaceholder,
            onChanged: (_) => _changed(),
            onSubmitted: (_) => _submit(),
          ),
          gap,
          FieldLabel(L.newBase),
          PwTextField(
            key: const ValueKey('new-base'),
            controller: _base,
            mono: true,
            hint: _defaultBases[_projectId] ?? L.newBaseDefault,
            onChanged: (_) => _changed(),
            onSubmitted: (_) => _submit(),
          ),
          // 원격 기준인데 오래 fetch하지 않았으면 흐린 한 줄 (pitwall은 fetch하지 않는다).
          if (_staleFetchAge() case final age?) ...[
            const SizedBox(height: S.s1),
            Text(
              L.newLastFetch(L.ago(age)),
              key: const ValueKey('new-last-fetch'),
              style: F.text(size: 11, color: p.muted),
            ),
          ],
          gap,
        ];
      case LaunchLocation.mainFolder:
        return [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: S.s3 - 4, vertical: S.s2),
            decoration: BoxDecoration(
              color: p.hotBg,
              borderRadius: BorderRadius.circular(R.sm),
              border: Border.all(color: p.hot.withValues(alpha: 0.3)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(Icons.warning_amber_rounded, size: 15, color: p.hot),
                ),
                const SizedBox(width: S.s2),
                Expanded(child: Text(L.newMainWarning, style: F.text(size: 12, color: p.hot, height: 1.45))),
              ],
            ),
          ),
          gap,
        ];
      case LaunchLocation.existingWorktree:
        final trees = _treesNow;
        final manual = [
          PwTextField(
            key: const ValueKey('new-worktree'),
            controller: _worktreeText,
            mono: true,
            hint: L.newWorktreePlaceholder,
            onChanged: (_) => _changed(),
            onSubmitted: (_) => _submit(),
          ),
          const SizedBox(height: S.s1 + 2),
          Text(L.newWorktreeHint, style: F.text(size: 11, color: p.muted)),
        ];
        return [
          FieldLabel(L.newWorktree),
          ...switch (trees) {
            null || _TreesLoading() => [
              Padding(
                padding: const EdgeInsets.symmetric(vertical: S.s2),
                child: Row(
                  children: [
                    RunSpinner(size: 12, color: p.muted),
                    const SizedBox(width: S.s2),
                    Text(L.newWorktreesLoading, style: F.text(size: 12, color: p.muted)),
                  ],
                ),
              ),
            ],
            _TreesOk(:final list) when list.isNotEmpty => [
              WorktreeList(
                list: list,
                selected: _pickedWorktree,
                onSelect: (path) => setState(() {
                  _pickedWorktree = path;
                  _error = null;
                }),
              ),
            ],
            _TreesOk() => [
              Text(L.newNoWorktrees, style: F.text(size: 12, color: p.muted, height: 1.45)),
              const SizedBox(height: S.s2),
              ...manual,
            ],
            _TreesFailed(:final message) => [
              InlineError(L.newWorktreesFailed(message)),
              const SizedBox(height: S.s2),
              ...manual,
            ],
          },
          gap,
        ];
    }
  }
}

/// 프로젝트 고르기: 입력칸 모양의 버튼 + 메뉴.
class _ProjectPicker extends StatelessWidget {
  const _ProjectPicker({required this.projects, required this.selected, required this.onSelect});
  final List<ProjectSummary> projects;
  final ProjectSummary selected;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget line(ProjectSummary pr, {bool trailing = false}) => Row(
      key: trailing ? ValueKey('new-project-${pr.id}') : null,
      children: [
        Icon(Icons.folder_outlined, size: 15, color: p.muted),
        const SizedBox(width: S.s2),
        Text(pr.name, style: F.text(size: 13, weight: 510, color: p.fg)),
        const SizedBox(width: S.s2),
        // 펼침 아이콘이 있으면 경로가 남는 자리를 다 가져 아이콘을 오른쪽 끝에 민다(Flexible 옆 Spacer는 자리를 반씩 나눴다).
        if (trailing) Expanded(child: _path(pr, p)) else Flexible(child: _path(pr, p)),
        if (trailing) ...[const SizedBox(width: S.s2), Icon(Icons.unfold_more, size: 15, color: p.muted)],
      ],
    );

    return LayoutBuilder(
      builder: (context, box) => MenuAnchor(
        style: pwMenuStyle(context, minWidth: box.maxWidth),
        alignmentOffset: const Offset(0, 4),
        menuChildren: [
          for (final pr in projects)
            MenuItemButton(
              style: pwMenuItemStyle(context),
              onPressed: () => onSelect(pr.id),
              leadingIcon: Icon(Icons.check, size: 14, color: pr.id == selected.id ? p.accent : const Color(0x00000000)),
              child: ConstrainedBox(constraints: BoxConstraints(maxWidth: box.maxWidth - 64), child: line(pr)),
            ),
        ],
        builder: (context, menu, _) => PwPressable(
          onPressed: projects.length < 2 ? null : () => menu.isOpen ? menu.close() : menu.open(),
          color: p.bg,
          borderColor: p.line,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          child: line(selected, trailing: true),
        ),
      ),
    );
  }
}

Widget _path(ProjectSummary pr, Palette p) =>
    Text(pr.path, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.code(size: 12, color: p.muted));

/// [새 worktree] [기존 worktree] [메인 폴더] 세그먼트 (공용 `Segmented`와 같은 모양).
class LocationSegments extends StatelessWidget {
  const LocationSegments({super.key, required this.value, required this.onChanged});
  final LaunchLocation value;
  final ValueChanged<LaunchLocation> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget option(LaunchLocation loc, String label, IconData icon) {
      final selected = value == loc;
      return Expanded(
        child: PwPressable(
          onPressed: () => onChanged(loc),
          selected: selected,
          semanticLabel: '${L.newLocation}: $label',
          color: selected ? p.surface : const Color(0x00000000),
          borderColor: selected ? p.line : null,
          hoverColor: selected ? const Color(0x00000000) : p.fillHover,
          padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 14, color: selected ? p.accent : p.muted),
              const SizedBox(width: S.s1 + 2),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 12, weight: selected ? 590 : 400, color: selected ? p.fg : p.muted),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: p.fillHover,
        borderRadius: BorderRadius.circular(R.sm + 2),
        border: Border.all(color: p.line),
      ),
      child: Row(
        children: [
          option(LaunchLocation.newWorktree, L.newLocNew, Icons.call_split),
          option(LaunchLocation.existingWorktree, L.newLocExisting, Icons.account_tree_outlined),
          option(LaunchLocation.mainFolder, L.newLocMain, Icons.folder_outlined),
        ],
      ),
    );
  }
}

/// 에이전트 고르기 (DESIGN.md 4.8). Codex가 없으면 Codex 칸을 흐리게 그린다(눌러도 바뀌지 않는다).
class AgentSegments extends StatelessWidget {
  const AgentSegments({super.key, required this.value, required this.codexMissing, required this.onChanged});
  final Agent value;
  final bool codexMissing;
  final ValueChanged<Agent> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget option(Agent a, String label) {
      final selected = value == a;
      final dim = a == Agent.codex && codexMissing;
      return Expanded(
        child: PwPressable(
          key: ValueKey('new-agent-${a.wire}'),
          onPressed: () => onChanged(a),
          selected: selected,
          semanticLabel: '${L.newAgent}: $label',
          color: selected ? p.surface : const Color(0x00000000),
          borderColor: selected ? p.line : null,
          hoverColor: selected ? const Color(0x00000000) : p.fillHover,
          padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: 6),
          child: Center(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: F.text(
                size: 12,
                weight: selected ? 590 : 400,
                color: dim ? p.muted.withValues(alpha: 0.5) : (selected ? p.fg : p.muted),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: p.fillHover,
        borderRadius: BorderRadius.circular(R.sm + 2),
        border: Border.all(color: p.line),
      ),
      child: Row(children: [option(Agent.claude, 'Claude Code'), option(Agent.codex, 'Codex')]),
    );
  }
}

/// 기존 worktree 목록. 하나를 고른다 (라디오처럼).
class WorktreeList extends StatelessWidget {
  const WorktreeList({super.key, required this.list, required this.selected, required this.onSelect});
  final List<WorktreeEntry> list;
  final String? selected;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      constraints: const BoxConstraints(maxHeight: 200),
      decoration: BoxDecoration(
        color: p.bg,
        borderRadius: BorderRadius.circular(R.sm),
        border: Border.all(color: p.line),
      ),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.all(S.s1),
        children: [
          for (final w in list)
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: PwPressable(
                onPressed: () => onSelect(w.path),
                selected: w.path == selected,
                semanticLabel: w.path,
                color: w.path == selected ? p.fillHover : const Color(0x00000000),
                padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: 6),
                child: Row(
                  children: [
                    Icon(
                      w.path == selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                      size: 15,
                      color: w.path == selected ? p.accent : p.faint,
                    ),
                    const SizedBox(width: S.s2),
                    Expanded(
                      child: Text(
                        w.path,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: F.code(size: 12, color: w.path == selected ? p.fg : p.fg2),
                      ),
                    ),
                    const SizedBox(width: S.s2),
                    Text(
                      w.branch ?? L.newDetached,
                      style: F.code(size: 11, color: w.branch == null ? p.hot : p.muted),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 사이드바 [⋯]와 프로젝트 고르기가 같이 쓰는 메뉴 모양: 표면색, 옅은 테두리, 그림자 없음.
MenuStyle pwMenuStyle(BuildContext context, {double minWidth = 200}) {
  final p = context.pal;
  return MenuStyle(
    backgroundColor: WidgetStatePropertyAll(p.surface),
    surfaceTintColor: const WidgetStatePropertyAll(Color(0x00000000)),
    elevation: const WidgetStatePropertyAll(0),
    padding: const WidgetStatePropertyAll(EdgeInsets.all(S.s1)),
    minimumSize: WidgetStatePropertyAll(Size(minWidth, 0)),
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(R.md), side: BorderSide(color: p.line)),
    ),
  );
}

ButtonStyle pwMenuItemStyle(BuildContext context, {bool danger = false}) {
  final p = context.pal;
  final fg = danger ? p.bad : p.fg2;
  return ButtonStyle(
    foregroundColor: WidgetStatePropertyAll(fg),
    iconColor: WidgetStatePropertyAll(fg),
    backgroundColor: WidgetStateProperty.resolveWith(
      (s) => s.contains(WidgetState.hovered) || s.contains(WidgetState.focused)
          ? (danger ? p.badBg : p.surfaceHover)
          : const Color(0x00000000),
    ),
    overlayColor: const WidgetStatePropertyAll(Color(0x00000000)),
    textStyle: WidgetStatePropertyAll(F.text(size: 13, weight: 510)),
    padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 10, vertical: 7)),
    minimumSize: const WidgetStatePropertyAll(Size(0, 32)),
    shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(R.sm))),
  );
}
