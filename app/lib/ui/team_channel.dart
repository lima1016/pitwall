// 가운데 팀 채널 (DESIGN.md 4.9): 사이드바에서 팀을 고르면 가운데 전체가 이 화면이다(board_view.dart).
// 머리줄(창 맨 위 줄을 겸한다, 팀원 알약), 메시지 줄([TeamMessageRow]), 피드 맨 아래 승인 카드·하는 일,
// 팀원 상태 패널과 수신자 선택 입력칸. 터미널이 필요한 질문은 채널 위에서 직접 답한다.
// 이 화면만 TeamState 전체 알림을 듣는다.
// `team.paused`는 앱 알림 한 번([TeamPausedListener], 팀 이름만, 본문 없음). 일반 메시지는 알리지 않는다.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api/client.dart' show ApiException;
import '../api/team_types.dart';
import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/notices.dart';
import 'terminal_pane.dart';
import '../state/team_state.dart';
import '../theme/tokens.dart';
import 'agent_logo.dart';
import 'approval_inbox.dart' show ApprovalPopupHost;
import 'common.dart';
import 'dialog_kit.dart' show InlineError, PwDialog, PwPressable;
import 'live_session.dart';
import 'new_session_dialog.dart' show showNewSessionDialog;
import 'permission_actions.dart' show ExpandableCode, PermissionActions;
import 'team_ask_card.dart';
import 'team_composer.dart';
import 'team_face.dart';
import 'team_mark.dart';
import 'team_message_row.dart';
import 'team_plan_card.dart';
import 'team_task_panel.dart';
import 'top_bar.dart' show WindowTopRow;

import '../state/team_templates.dart';
import '../settings/app_settings.dart';

part 'team_tools.dart';

/// 보내기 실패 한 줄.
String teamSendErrorText(BoardController c, Object e) => switch (e is ApiException ? e.serverMessage : null) {
  'invalid_text' => L.teamSendInvalid,
  'not_in_team' => L.teamNotIn,
  'team_paused' => L.teamPaused,
  _ => L.teamSendFailed(c.errorText(e)),
};

/// 계획·질문 카드 버튼 실패 한 줄.
String teamCardErrorText(BoardController c, Object e) => switch (e is ApiException ? e.serverMessage : null) {
  'team_paused' => L.teamPaused,
  'no_plan' => L.teamNoPlan,
  'invalid_text' => L.teamSendInvalid,
  _ => L.teamFailed(c.errorText(e)),
};

class TeamChannelScreen extends StatefulWidget {
  const TeamChannelScreen({super.key, required this.controller, required this.teamId});
  final BoardController controller;
  final String teamId;

  @override
  State<TeamChannelScreen> createState() => _TeamChannelScreenState();
}

class _TeamChannelScreenState extends State<TeamChannelScreen> {
  bool _sending = false;
  bool _search = false;
  bool _hidePanel = false;
  String _query = '';
  String? _error;
  bool _planBusy = false;
  final _answering = <int>{};

  /// 계획 카드에서 고치는 중인 것. 카드가 메시지 자리와 고정 자리를 오가도 남는다.
  final _planDrafts = <String, TeamPlanDraft>{};

  BoardController get c => widget.controller;
  TeamState get teams => c.teams;

  @override
  void initState() {
    super.initState();
    teams.addListener(_changed);
    c.content.addListener(_changed);
    _open();
  }

  @override
  void didUpdateWidget(TeamChannelScreen old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.teams.removeListener(_changed);
      old.controller.content.removeListener(_changed);
      teams.addListener(_changed);
      c.content.addListener(_changed);
    }
    if (old.teamId != widget.teamId) {
      _error = null;
      _query = '';
      _search = false;
      _open();
    }
  }

  @override
  void dispose() {
    teams.removeListener(_changed);
    c.content.removeListener(_changed);
    if (teams.openTeam == widget.teamId) teams.setOpenTeam(null);
    for (final d in _planDrafts.values) {
      d.dispose();
    }
    super.dispose();
  }

  /// 보이는 동안 이 팀은 열린 팀(읽음 처리, 안 읽은 수 안 셈). 그리는 중에 알리지 않게 다음 프레임에.
  void _open() {
    final id = widget.teamId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.teamId != id) return;
      teams.setOpenTeam(id);
      teams.loadMessages(id);
    });
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  List<Session> get _members => teams.members(widget.teamId);

  Future<bool> _send(String text, List<String>? targets) async {
    setState(() {
      _sending = true;
      _error = null;
    });
    final team = widget.teamId;
    try {
      await c.sendTeamMessage(team, targets, text.trim());
      // 보내는 사이 화면을 떠났으면 입력칸이 지우지 못한다.
      if (!mounted && teams.draft(team) == text) teams.setDraft(team, '');
      return mounted && widget.teamId == team;
    } on Object catch (e) {
      if (mounted && widget.teamId == team) _error = teamSendErrorText(c, e);
      return false;
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _resume() async {
    setState(() => _error = null);
    try {
      await c.resumeTeam(widget.teamId);
    } on Object catch (e) {
      if (mounted) setState(() => _error = L.teamResumeFailed(c.errorText(e)));
    }
  }

  /// 계획 [시작]·[취소]. 실패는 입력칸 위 한 줄.
  Future<void> _plan(Future<void> Function() call) async {
    if (_planBusy) return;
    final team = widget.teamId;
    setState(() {
      _planBusy = true;
      _error = null;
    });
    try {
      await call();
    } on Object catch (e) {
      if (mounted && widget.teamId == team) _error = teamCardErrorText(c, e);
    } finally {
      if (mounted) setState(() => _planBusy = false);
    }
  }

  /// 새 Claude 세션과 같은 프로젝트 권한 모드로 시작한다(새 팀원이 그 모드로 뜬다).
  Future<void> _startPlan() {
    final team = teams.team(widget.teamId);
    final permission = team == null || team.agent != Agent.claude ? null : c.permissionFor(team.projectId);
    return _plan(() => c.startTeamPlan(widget.teamId, permission: permission));
  }

  /// 질문에 답한다. 이미 답한 질문이면 오류 없이 메시지를 다시 읽는다.
  Future<void> _answer(int messageId, String text) async {
    if (!_answering.add(messageId)) return;
    final team = widget.teamId;
    setState(() => _error = null);
    try {
      await c.answerTeamAsk(team, messageId, text);
    } on Object catch (e) {
      if (e is ApiException && e.serverMessage == 'already_answered') {
        unawaited(teams.reloadMessages(team));
      } else if (mounted && widget.teamId == team) {
        _error = teamCardErrorText(c, e);
      }
    } finally {
      _answering.remove(messageId);
      if (mounted) setState(() {});
    }
  }

  String _nameOf(String id) {
    final s = c.board.byId(id) ?? c.board.byKey(id);
    if (s != null) return s.name;
    return id.length > 8 ? id.substring(0, 8) : id;
  }

  /// 보낸 사람 표시: 사용자는 "나", pitwall 안내는 그 이름, 그 밖은 세션 이름.
  String _from(TeamMessage m) => m.fromUser ? L.teamMe : (m.fromName ?? _nameOf(m.from!));

  /// 그 세션의 그림. 빠진 팀원이나 세션 id가 바뀐 옛 메시지는 같은 이름의 팀원 것, 그것도 없으면 이름으로 정한다.
  int _faceOf(String id, [String? name]) {
    final profiles = teams.team(widget.teamId)?.profiles ?? const {};
    final s = c.board.byId(id) ?? c.board.byKey(id);
    if (profiles[s?.key] case final own?) return own.face;
    final label = name ?? _nameOf(id);
    // 빠진 팀원: 들어와 있던 때의 그림.
    final past = teams.pastFace(widget.teamId, s?.key ?? '') ?? teams.pastFace(widget.teamId, label);
    for (final m in _members) {
      if (m.name == label) return profiles[m.key]?.face ?? past ?? _hashFace(label);
    }
    return past ?? _hashFace(label);
  }

  /// [id](세션 id 또는 tag)가 이 팀의 리더인지.
  bool _isLeader(String? id) {
    final lead = teams.team(widget.teamId)?.leader;
    if (lead == null || id == null) return false;
    return (c.board.byId(id) ?? c.board.byKey(id))?.key == lead;
  }

  /// 리더 세션 이름 (카드·패널의 담당 이름과 맞춘다).
  String? get _leaderName {
    final lead = teams.team(widget.teamId)?.leader;
    return lead == null ? null : c.board.byKey(lead)?.name;
  }

  static int _hashFace(String name) => name.runes.fold(0, (a, r) => a + r) % teamFaces;

  Session? _memberById(String? id) {
    for (final s in _members) {
      if (s.id == id) return s;
    }
    return null;
  }

  void _addMember() =>
      showNewSessionDialog(context, c, projectId: teams.team(widget.teamId)?.projectId, team: widget.teamId);

  Future<void> _pickFace(Session s) async {
    final now = _faceOf(s.id);
    final face = await showDialog<int>(
      context: context,
      builder: (context) => PwDialog(
        title: s.name,
        width: 400,
        child: TeamFacePicker(value: now, onChanged: (f) => Navigator.of(context).pop(f)),
      ),
    );
    if (face == null || face == now || !mounted) return;
    try {
      await c.setMemberFace(widget.teamId, s, face);
    } on Object catch (e) {
      if (mounted) setState(() => _error = L.teamFailed(c.errorText(e)));
    }
  }

  /// 피드 맨 아래: 승인 카드, 질문, 하는 일이 그 팀원의 말처럼 보인다.
  /// 자동 포커스·자동 응답은 없다: 응답은 [PermissionActions] 버튼을 눌렀을 때만 간다.
  List<Widget> _live(Palette p, List<Session> members) {
    final working = {for (final s in teams.working(widget.teamId)) s.key};
    final rows = <Widget>[];
    for (final s in [...members.where((s) => s.pending != null), ...members.where((s) => s.pending == null)]) {
      final pending = s.pending;
      final Widget body;
      if (pending is PermissionPending && s.status == Status.needsPermission) {
        final requestId = s.answerableRequestId;
        body = Container(
          key: ValueKey('team-perm-${s.key}'),
          width: double.infinity,
          padding: const EdgeInsets.all(S.s3 - 4),
          decoration: BoxDecoration(
            color: Color.alphaBlend(p.hotBg, p.panel),
            border: Border.all(color: p.hotLine),
            borderRadius: BorderRadius.circular(R.sm),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                pending.toolName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: F.text(size: 13, weight: 600, color: p.fg),
              ),
              if (pending.summary.isNotEmpty) ...[
                const SizedBox(height: S.s1),
                // 길면 [전체 보기]로 펼쳐 전체 명령을 읽고 답한다(읽지 않고 허용하지 않게).
                ExpandableCode(
                  key: ValueKey('team-perm-summary-${s.key}'),
                  text: pending.summary,
                  collapsedLines: 3,
                  style: F.code(color: p.fg),
                ),
              ],
              if (!ApprovalPopupHost.handles(context, requestId)) ...[
                const SizedBox(height: S.s2),
                if (requestId != null)
                  PermissionActions(
                    key: ValueKey(requestId),
                    busy: c.isAnswering(s),
                    onAnswer: (d, m) => c.answerPermission(s, d, message: m),
                  )
                else
                  _TerminalButton(onPressed: () => _terminal(s)),
              ],
            ],
          ),
        );
      } else if (s.status == Status.needsPermission) {
        body = _TerminalButton(onPressed: () => _terminal(s));
      } else if (pending is InputPending || s.status == Status.needsInput) {
        body = Row(
          key: ValueKey('team-ask-${s.key}'),
          children: [
            Flexible(
              child: Text(
                pending is InputPending ? '${L.teamAsking}  ${pending.message}' : L.teamAsking,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: F.text(size: 13, color: p.hot),
              ),
            ),
            const SizedBox(width: S.s2),
            _TerminalButton(onPressed: () => _terminal(s)),
          ],
        );
      } else if (s.status == Status.starting && s.isOwned && s.id == s.key) {
        body = Row(
          key: ValueKey('team-starting-${s.key}'),
          children: [
            Expanded(child: Text(L.teamWaitingStart, style: F.text(size: 12, color: p.hot))),
            _TerminalButton(onPressed: () => _terminal(s)),
          ],
        );
      } else if (working.contains(s.key)) {
        body = LiveSession(
          session: s,
          controller: c,
          builder: (context, s) => Text(
            teamActivityText(s.currentActivity),
            key: ValueKey('team-working-${s.key}'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: F.text(size: 13, color: p.muted),
          ),
        );
      } else {
        continue;
      }
      rows.add(
        TeamSpeaker(
          key: ValueKey('team-live-${s.key}'),
          avatar: TeamFace(_faceOf(s.id), leader: _isLeader(s.key)),
          name: s.name,
          onAvatarTap: () => _pickFace(s),
          child: body,
        ),
      );
    }
    return rows;
  }

  Widget _planCard(TeamPlan plan) {
    final members = _members;
    final lead = teams.team(widget.teamId)?.leader;
    final leader = members.where((s) => s.key == lead).firstOrNull;
    return TeamPlanCard(
      plan: plan,
      draft: _planDrafts.putIfAbsent(widget.teamId, TeamPlanDraft.new),
      faceOf: (name) => _faceOf('', name),
      memberNames: [for (final s in members) s.name],
      leaderName: leader?.name,
      busy: _planBusy,
      onStart: _startPlan,
      onCancel: () => _plan(() => c.cancelTeamPlan(widget.teamId)),
      // 고친 팀원은 리더에게만 사용자 지시로 보낸다. 리더가 계획을 다시 내면 카드가 바뀐다.
      onReplan: leader == null ? null : (text) => _plan(() => c.sendTeamMessage(widget.teamId, [leader.id], text)),
    );
  }

  /// 제안 중인 계획의 메시지가 읽은 300개 밖으로 밀렸을 때: 피드 맨 아래에 리더 말로 카드를 둔다.
  Widget _pinnedPlan(Team team, TeamPlan plan) {
    final leader = team.leader == null ? null : c.board.byKey(team.leader!);
    return TeamSpeaker(
      key: const ValueKey('team-plan-pinned'),
      avatar: leader == null ? const _PitwallFace() : TeamFace(_faceOf(leader.id), leader: true),
      name: leader?.name ?? L.teamLeaderName,
      onAvatarTap: leader == null ? null : () => _pickFace(leader),
      child: _planCard(plan),
    );
  }

  Widget _message(List<TeamMessage> messages, int at, List<String> memberNames, int? latestPlan) {
    final m = messages[at];
    final from = m.from;
    if ((m.kind == TeamMessageKind.join || m.kind == TeamMessageKind.leave) && from != null) {
      return TeamMemberLine(
        key: ValueKey('team-msg-${m.id}'),
        name: _from(m),
        face: _faceOf(from, m.fromName),
        event: m.kind == TeamMessageKind.join
            ? TeamMemberEvent.joined
            : (m.text == 'removed' ? TeamMemberEvent.removed : TeamMemberEvent.ended),
      );
    }
    final member = _memberById(from);
    if (m.kind == TeamMessageKind.permission || m.kind == TeamMessageKind.task) {
      return KeyedSubtree(
        key: ValueKey('team-msg-${m.id}'),
        child: TeamLineRow(
          key: ValueKey('team-line-${m.id}'),
          message: m,
          avatar: m.fromUser
              ? const TeamFace(null, size: 18)
              : from == null
              ? const TeamMark(size: 16)
              : TeamFace(_faceOf(from, m.fromName), size: 18, leader: _isLeader(from)),
        ),
      );
    }
    if (m.kind == TeamMessageKind.plan || m.kind == TeamMessageKind.ask) {
      final plan = teams.team(widget.teamId)?.plan;
      final Widget card;
      if (m.kind == TeamMessageKind.ask) {
        card = TeamAskCard(
          message: m,
          busy: _answering.contains(m.id),
          onAnswer: (text) => _answer(m.id, text),
        );
      } else if (m.id == latestPlan && plan != null) {
        // 카드는 팀의 지금 계획을 그린다. 옛 계획 메시지는 같은 계획을 되풀이하지 않게 한 줄.
        card = _planCard(plan);
      } else {
        card = Text(
          m.text,
          key: ValueKey('team-plan-old-${m.id}'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: F.text(size: 12.5, color: context.pal.muted),
        );
      }
      return TeamSpeaker(
        key: ValueKey('team-msg-${m.id}'),
        avatar: from == null ? const _PitwallFace() : TeamFace(_faceOf(from, m.fromName), leader: _isLeader(from)),
        name: _from(m),
        at: m.at,
        head: !continuesSpeaker(at == 0 ? null : messages[at - 1], m),
        onAvatarTap: member == null ? null : () => _pickFace(member),
        child: card,
      );
    }
    return TeamMessageRow(
      key: ValueKey('team-msg-${m.id}'),
      message: m,
      source: m.replyTo == null
          ? null
          : teams.messages(widget.teamId).where((x) => x.id == m.replyTo).firstOrNull?.text,
      fromLabel: _from(m),
      avatar: m.fromUser
          ? const TeamFace(null)
          : from == null
          ? const _PitwallFace()
          : TeamFace(_faceOf(from, m.fromName), leader: _isLeader(from)),
      head: !continuesSpeaker(at == 0 ? null : messages[at - 1], m),
      onAvatarTap: member == null ? null : () => _pickFace(member),
      toNames: from != null && !m.isReply ? m.to.map(_nameOf).toList() : const [],
      memberNames: memberNames,
      nameOf: _nameOf,
      faceOf: _faceOf,
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final members = _members;
    final memberNames = [for (final s in members) s.name];
    final all = teams.messages(widget.teamId);
    final messages = _query.isEmpty
        ? all
        : all.where((m) => m.text.toLowerCase().contains(_query) || _from(m).toLowerCase().contains(_query)).toList();
    final live = _live(p, members);
    // 버튼은 마지막 계획 메시지에만. 뒤에서부터 찾는다.
    int? latestPlan;
    for (var i = all.length - 1; i >= 0; i--) {
      if (all[i].kind == TeamMessageKind.plan) {
        latestPlan = all[i].id;
        break;
      }
    }
    final asks = members.where((s) => s.status == Status.needsPermission || s.status == Status.needsInput).length;

    final paused = teams.paused(widget.teamId);
    final team = teams.team(widget.teamId);
    final proposed = team?.plan;
    final pinned = team != null && proposed != null && !proposed.started && latestPlan == null
        ? _pinnedPlan(team, proposed)
        : null;
    final leaderHere = team?.leader != null && members.any((s) => s.key == team!.leader);
    // 리더 팀은 오른쪽에 작업 패널, 팀원 목록은 머리줄 버튼 뒤.
    final leaderTeam = team?.leader != null;
    final name = team?.name ?? '';
    return LayoutBuilder(
      builder: (context, bounds) {
        final wide = bounds.maxWidth >= 760;
        final panel = wide && (leaderTeam || !_hidePanel);
        return ColoredBox(
          key: const ValueKey('team-reading-surface'),
          color: p.panel.withValues(alpha: .94),
          child: Column(
            key: const ValueKey('team-chat'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              WindowTopRow(
                // 이름은 누를 수 없다: 끌기·두 번 누르기가 아래 창 끌기 층으로 간다. 팀원만 누른다.
                child: LayoutBuilder(
                  builder: (context, box) => Row(
                    key: const ValueKey('team-channel-head'),
                    children: [
                      const SizedBox(width: 14),
                      const IgnorePointer(child: TeamMark(size: 16)),
                      if (team != null) ...[
                        const SizedBox(width: S.s2),
                        Tooltip(message: agentName(team.agent), child: AgentLogo(team.agent, size: 16)),
                      ],
                      const SizedBox(width: S.s2),
                      Expanded(
                        child: IgnorePointer(
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: F.title(size: 14, weight: 650, color: p.fg),
                          ),
                        ),
                      ),
                      const SizedBox(width: S.s2),
                      if ((leaderTeam || !panel) && box.maxWidth > 540)
                        ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: box.maxWidth * 0.32),
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                for (final s in members)
                                  _MemberPill(
                                    session: s,
                                    face: _faceOf(s.id),
                                    leader: _isLeader(s.key),
                                    onTap: () => c.peekMember(s),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      PwIconButton(
                        key: const ValueKey('team-search'),
                        icon: Icons.search,
                        tooltip: L.teamFind,
                        onPressed: () => setState(() {
                          _search = !_search;
                          _query = '';
                        }),
                      ),
                      PwIconButton(
                        key: const ValueKey('team-queue'),
                        icon: Icons.schedule,
                        tooltip: L.teamQueue,
                        onPressed: _queue,
                      ),
                      if (team != null)
                        PwIconButton(
                          icon: Icons.bookmark_add_outlined,
                          tooltip: L.teamSaveTemplate,
                          onPressed: () => _save(team, members),
                        ),
                      PwIconButton(
                        icon: Icons.people_outline,
                        tooltip: L.teamRoster,
                        onPressed: () {
                          if (wide && !leaderTeam) {
                            setState(() => _hidePanel = !_hidePanel);
                          } else {
                            _showRoster();
                          }
                        },
                      ),
                      PwIconButton(
                        key: const ValueKey('team-head-add'),
                        icon: Icons.add_rounded,
                        tooltip: L.teamAddMember,
                        onPressed: _addMember,
                      ),
                      const SizedBox(width: S.s2),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_search)
                            TextField(
                              key: const ValueKey('team-query'),
                              autofocus: true,
                              onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
                              decoration: InputDecoration(
                                prefixIcon: const Icon(Icons.search),
                                hintText: L.teamFind,
                                isDense: true,
                              ),
                            ),
                          if (_query.isNotEmpty && messages.isEmpty) Text(L.teamNoHits, textAlign: TextAlign.center),
                          if (teams.loadFailed(widget.teamId))
                            TextButton(onPressed: () => teams.loadMessages(widget.teamId), child: Text(L.teamRetry)),
                          ListenableBuilder(
                            listenable: c.activity,
                            builder: (context, _) {
                              final conflicts = _conflicts(_members);
                              if (conflicts.isEmpty) return const SizedBox.shrink();
                              return Text(
                                '${L.teamConflict} · ${conflicts.join(' / ')}',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: F.text(size: 12, color: p.hot),
                              );
                            },
                          ),
                          Expanded(
                            // 아래부터 쌓는다: 맨 아래에 있으면 새 메시지에 붙어 내려간다.
                            child: ListView.builder(
                              key: const ValueKey('team-chat-list'),
                              reverse: true,
                              padding: const EdgeInsets.fromLTRB(S.s3, 0, S.s3, S.s3),
                              itemCount: messages.length + 1,
                              // 새 메시지로 자리가 밀려도 펼쳐 둔 답이 접히지 않게.
                              findChildIndexCallback: (key) {
                                for (var i = messages.length - 1; i >= 0; i--) {
                                  if (key == ValueKey('team-msg-${messages[i].id}')) return messages.length - i;
                                }
                                return null;
                              },
                              itemBuilder: (context, i) => i == 0
                                  ? Column(
                                      crossAxisAlignment: CrossAxisAlignment.stretch,
                                      children: [
                                        ?pinned,
                                        if (members.isEmpty)
                                          Center(
                                            child: PwButton(
                                              key: const ValueKey('team-chat-add'),
                                              label: L.teamAddMember,
                                              icon: Icons.add_rounded,
                                              onPressed: _addMember,
                                            ),
                                          ),
                                      ],
                                    )
                                  : _message(messages, messages.length - i, memberNames, latestPlan),
                            ),
                          ),
                          if (asks > 1) Text('${L.teamNeeds} · $asks', style: F.text(size: 12, color: p.hot)),
                          if (live.isNotEmpty)
                            ConstrainedBox(
                              constraints: BoxConstraints(maxHeight: bounds.maxHeight * 0.34),
                              child: SingleChildScrollView(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                                child: Column(children: live),
                              ),
                            ),
                          if (paused) _PausedRow(onResume: _resume, onQueue: _queue),
                          Container(
                            padding: const EdgeInsets.all(S.s2),
                            decoration: BoxDecoration(
                              border: Border(top: BorderSide(color: p.line)),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_error case final e?) ...[InlineError(e, maxLines: 1), const SizedBox(height: 6)],
                                TeamComposer(
                                  // 리더가 팀원으로 들어오거나 빠지면 기본 받는 사람이 바뀐다.
                                  key: ValueKey('team-composer-${widget.teamId}-$leaderHere'),
                                  members: members,
                                  sending: _sending,
                                  onSend: _send,
                                  draft: teams.draft(widget.teamId),
                                  // 고른 적이 없으면 리더 팀은 리더에게 (리더가 팀원에 있을 때만).
                                  target: teams.composerTarget(widget.teamId),
                                  onTarget: (v) => teams.setTarget(widget.teamId, v),
                                  onDraft: (text) => teams.setDraft(widget.teamId, text),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (panel)
                      SizedBox(
                        width: teamTaskPanelWidth,
                        child: leaderTeam
                            ? TeamTaskPanel(
                                plan: team!.plan,
                                faceOf: (name) => _faceOf('', name),
                                leaderName: _leaderName,
                                onOpen: (name) => switch (members.where((s) => s.name == name).firstOrNull) {
                                  final s? => () => c.peekMember(s),
                                  null => null,
                                },
                              )
                            : _roster(),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _TerminalButton extends StatelessWidget {
  const _TerminalButton({required this.onPressed});
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) =>
      PwButton(label: L.teamAnswerInTerminal, icon: Icons.terminal, kind: ButtonKind.secondary, onPressed: onPressed);
}

/// 하는 일 한 줄. 서버의 `도구: 내용` 요약을 쉬운 말로 바꾼다.
String teamActivityText(String? activity) {
  final cut = activity?.indexOf(': ') ?? -1;
  final tool = cut < 0 ? activity : activity!.substring(0, cut);
  final file = cut < 0 ? '' : activity!.substring(cut + 2).split(RegExp(r'[\\/]')).last.trim();
  return switch (tool) {
    'Edit' || 'Write' || 'MultiEdit' || 'NotebookEdit' when file.isNotEmpty => L.teamEditing(file),
    'Read' when file.isNotEmpty => L.teamReading(file),
    'Bash' || 'PowerShell' => L.teamRunning,
    'Grep' || 'Glob' || 'WebSearch' => L.teamSearching,
    _ => L.teamWorkingNow,
  };
}

/// pitwall 안내(팀원 소개)의 그림.
class _PitwallFace extends StatelessWidget {
  const _PitwallFace();

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      width: 38,
      height: 38,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: p.lineSoft, shape: BoxShape.circle),
      child: const TeamMark(size: 20),
    );
  }
}

/// 머리줄 팀원: 그림 + 상태 점, 이름, 하는 중인지. 누르면 터미널을 잠깐 연다.
class _MemberPill extends StatelessWidget {
  const _MemberPill({required this.session, required this.face, required this.onTap, this.leader = false});
  final bool leader;
  final Session session;
  final int face;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final status = session.status;
    final color = switch (status) {
      Status.working => p.run,
      Status.needsPermission || Status.needsInput => p.hot,
      _ => p.faint,
    };
    return Padding(
      padding: const EdgeInsets.only(left: S.s1),
      child: PwPressable(
        key: ValueKey('team-dot-${session.key}'),
        onPressed: onTap,
        color: p.lineSoft,
        radius: 14,
        padding: const EdgeInsets.fromLTRB(3, 2, S.s2 + 2, 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                TeamFace(face, size: 22, leader: leader),
                Positioned(
                  right: -1,
                  bottom: -1,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                      border: Border.all(color: p.panel, width: 1.5),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(width: 6),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 140),
                child: Text(
                  session.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 12, weight: 600, color: p.fg),
                ),
              ),
            ),
            const SizedBox(width: 5),
            Text(switch (status) {
              Status.idle => L.teamIdle,
              _ => L.status(status),
            }, style: F.text(size: 11, color: p.muted)),
          ],
        ),
      ),
    );
  }
}

/// 멈춤: 점선 사이 `멈춤` + [이어가기].
class _PausedRow extends StatelessWidget {
  const _PausedRow({required this.onResume, required this.onQueue});
  final VoidCallback onQueue;
  final VoidCallback onResume;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget dash() => Expanded(
      child: CustomPaint(size: const Size.fromHeight(1), painter: _DashPainter(p.hotLine)),
    );
    return Padding(
      key: const ValueKey('team-chat-paused'),
      padding: const EdgeInsets.symmetric(vertical: S.s2),
      child: Row(
        children: [
          dash(),
          const SizedBox(width: S.s2),
          PwIconButton(icon: Icons.schedule, tooltip: L.teamQueue, onPressed: onQueue),
          Flexible(
            flex: 4,
            child: Text(
              L.teamPausedReason,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: F.text(size: 11.5, color: p.hot),
            ),
          ),
          const SizedBox(width: 6),
          Text(L.teamPaused, style: F.text(size: 11.5, weight: 600, color: p.hot)),
          const SizedBox(width: S.s2),
          PwButton(
            key: const ValueKey('team-chat-resume'),
            label: L.teamResume,
            kind: ButtonKind.secondary,
            onPressed: onResume,
          ),
          const SizedBox(width: S.s2),
          dash(),
        ],
      ),
    );
  }
}

class _DashPainter extends CustomPainter {
  const _DashPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    final y = size.height / 2;
    for (var x = 0.0; x < size.width; x += 7) {
      canvas.drawLine(Offset(x, y), Offset((x + 4).clamp(0, size.width), y), paint);
    }
  }

  @override
  bool shouldRepaint(_DashPainter old) => old.color != color;
}

/// `team.paused`가 오면 앱 알림 한 번 (팀 이름만). 이미 멈춘 팀에 다시 와도 TeamState가 보내지 않는다.
class TeamPausedListener extends StatefulWidget {
  const TeamPausedListener({super.key, required this.controller, required this.child});
  final BoardController controller;
  final Widget child;

  @override
  State<TeamPausedListener> createState() => _TeamPausedListenerState();
}

class _TeamPausedListenerState extends State<TeamPausedListener> {
  StreamSubscription<String>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = widget.controller.teams.pausedNow.listen(_onPaused);
  }

  @override
  void didUpdateWidget(TeamPausedListener old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      _sub?.cancel();
      _sub = widget.controller.teams.pausedNow.listen(_onPaused);
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  void _onPaused(String teamId) {
    if (!mounted) return;
    final team = widget.controller.teams.team(teamId);
    if (team == null) return;
    NoticeScope.read(context)?.show(AppNotice(id: 'team-paused-$teamId', title: L.teamPausedNotice(team.name)));
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
