// 가운데 팀 채널 (DESIGN.md 4.8): 사이드바에서 팀을 고르면 가운데 전체가 이 화면이다(board_view.dart).
// 머리줄(창 맨 위 줄을 겸한다, 팀원 점), 메시지 줄([TeamMessageRow]),
// 멈춤 점선 줄 + [이어가기], 입력칸(받는 사람은 본문의 @멘션). 팀원 터미널은 띄우지 않는다(잠깐 열기는 [BoardController.peekMember]).
// 이 화면만 TeamState 전체 알림을 듣는다.
// `team.paused`는 앱 알림 한 번([TeamPausedListener], 팀 이름만, 본문 없음). 일반 메시지는 알리지 않는다.

import 'dart:async';
import 'dart:convert' show utf8;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api/client.dart' show ApiException;
import '../api/team_types.dart';
import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/notices.dart';
import '../state/team_mentions.dart';
import '../state/team_state.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'dialog_kit.dart' show InlineError;
import 'permission_actions.dart' show ExpandableCode, PermissionActions;
import 'team_message_row.dart';
import 'top_bar.dart' show WindowTopRow;

/// 본문 한도 (서버와 같다, UTF-8 바이트).
const teamTextMaxBytes = 8192;

/// 보내기 실패 한 줄.
String teamSendErrorText(BoardController c, Object e) => switch (e is ApiException ? e.serverMessage : null) {
  'invalid_text' => L.teamSendInvalid,
  'not_in_team' => L.teamNotIn,
  'team_paused' => L.teamPaused,
  _ => L.teamSendFailed(c.errorText(e)),
};

class TeamChannelScreen extends StatefulWidget {
  const TeamChannelScreen({super.key, required this.controller, required this.teamId});
  final BoardController controller;
  final String teamId;

  @override
  State<TeamChannelScreen> createState() => _TeamChannelScreenState();
}

class _TeamChannelScreenState extends State<TeamChannelScreen> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  bool _sending = false;
  String? _error;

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
      _open();
    }
  }

  @override
  void dispose() {
    teams.removeListener(_changed);
    c.content.removeListener(_changed);
    if (teams.openTeam == widget.teamId) teams.setOpenTeam(null);
    _text.dispose();
    _focus.dispose();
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

  int get _bytes => utf8.encode(_text.text).length;

  bool get _canSend => !_sending && _text.text.trim().isNotEmpty && _bytes <= teamTextMaxBytes;

  Future<void> _send() async {
    if (!_canSend) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    final team = widget.teamId;
    final sent = _text.text;
    try {
      await c.sendTeamMessage(team, mentionTargets(sent, _members), sent.trim());
      // 기다리는 사이 고쳐 쓴 글은 지우지 않는다.
      if (mounted && widget.teamId == team && _text.text == sent) _text.clear();
    } on Object catch (e) {
      if (mounted) _error = teamSendErrorText(c, e);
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

  /// Enter는 보내기, Shift+Enter는 줄바꿈. 한글 조합 중인 Enter는 입력칸(IME)에 맡긴다.
  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (e.logicalKey != LogicalKeyboardKey.enter && e.logicalKey != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    if (HardwareKeyboard.instance.isShiftPressed) return KeyEventResult.ignored;
    final composing = _text.value.composing;
    if (composing.isValid && !composing.isCollapsed) return KeyEventResult.ignored;
    _send();
    return KeyEventResult.handled;
  }

  String _nameOf(String id) {
    final s = c.board.byId(id) ?? c.board.byKey(id);
    if (s != null) return s.name;
    return id.length > 8 ? id.substring(0, 8) : id;
  }

  /// 보낸 사람 표시: 사용자는 "나", pitwall 안내는 그 이름, 그 밖은 세션 이름.
  String _from(TeamMessage m) => m.fromUser ? L.teamMe : (m.fromName ?? _nameOf(m.from!));

  /// 피드 아래 고정 줄: 권한 카드, 질문 줄, 작업 중 줄. 터미널이 아니라 크기 규칙과 상관없다.
  /// 자동 포커스·자동 응답은 없다: 응답은 [PermissionActions] 버튼을 눌렀을 때만 간다.
  Widget _liveRows(Palette p, List<Session> members) {
    final rows = <Widget>[];
    for (final s in members) {
      final pending = s.pending;
      if (pending is PermissionPending && s.status == Status.needsPermission) {
        final requestId = s.answerableRequestId;
        rows.add(
          Container(
            key: ValueKey('team-perm-${s.key}'),
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: S.s1 + 2),
            decoration: BoxDecoration(color: p.hotBg, borderRadius: BorderRadius.circular(R.sm)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${s.name}: ${pending.toolName}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 12, weight: 600, color: p.fg),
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
                const SizedBox(height: S.s1 + 2),
                if (requestId != null)
                  PermissionActions(
                    key: ValueKey(requestId),
                    busy: c.isAnswering(s),
                    onAnswer: (d, m) => c.answerPermission(s, d, message: m),
                  )
                else
                  _TerminalButton(onPressed: () => c.peekMember(s)),
              ],
            ),
          ),
        );
      } else if (pending is InputPending || s.status == Status.needsInput) {
        rows.add(
          Row(
            key: ValueKey('team-ask-${s.key}'),
            children: [
              Flexible(
                child: Text(
                  '${s.name} ${L.teamAsking}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 12, color: p.hot),
                ),
              ),
              const SizedBox(width: S.s2),
              _TerminalButton(onPressed: () => c.peekMember(s)),
            ],
          ),
        );
      }
    }
    final working = teams.working(widget.teamId);
    if (working.isNotEmpty) {
      rows.add(
        Text(
          L.teamWorking(working.map((s) => s.name).join(', ')),
          key: const ValueKey('team-working'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: F.text(size: 12, color: p.run),
        ),
      );
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(S.s2 + 2, S.s1, S.s2 + 2, S.s2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [for (var i = 0; i < rows.length; i++) ...[if (i > 0) const SizedBox(height: S.s1 + 2), rows[i]]],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final members = _members;
    final memberNames = [for (final s in members) s.name];
    final messages = teams.messages(widget.teamId);
    final paused = teams.paused(widget.teamId);
    final extra = paused ? 1 : 0;
    final name = teams.team(widget.teamId)?.name ?? '';
    return Column(
      key: const ValueKey('team-chat'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        WindowTopRow(
          // 이름은 누를 수 없다: 끌기·두 번 누르기가 아래 창 끌기 층으로 간다. 점만 누른다.
          child: Row(
            key: const ValueKey('team-channel-head'),
            children: [
              const SizedBox(width: 14),
              IgnorePointer(child: Text('◆', style: F.text(size: 11, color: p.muted).copyWith(height: 1))),
              const SizedBox(width: S.s2),
              Flexible(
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
              for (final s in members) _MemberDot(session: s, onTap: () => c.peekMember(s)),
            ],
          ),
        ),
        Expanded(
          // 아래부터 쌓는다: 맨 아래에 있으면 새 메시지에 붙어 내려간다.
          child: ListView.builder(
            key: const ValueKey('team-chat-list'),
            reverse: true,
            padding: const EdgeInsets.symmetric(horizontal: S.s2 + 2, vertical: S.s2),
            itemCount: messages.length + extra,
            itemBuilder: (context, i) {
              if (paused && i == 0) return _PausedRow(onResume: _resume);
              final m = messages[messages.length - 1 - (i - extra)];
              return TeamMessageRow(
                key: ValueKey('team-msg-${m.id}'),
                message: m,
                fromLabel: _from(m),
                toNames: m.from != null && !m.isReply ? m.to.map(_nameOf).toList() : const [],
                memberNames: memberNames,
                nameOf: _nameOf,
              );
            },
          ),
        ),
        _liveRows(p, members),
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
              ListenableBuilder(
                listenable: _text,
                builder: (context, _) {
                  final bytes = _bytes;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Focus(
                        onKeyEvent: _key,
                        child: TextField(
                          key: const ValueKey('team-chat-input'),
                          controller: _text,
                          focusNode: _focus,
                          minLines: 1,
                          maxLines: 6,
                          keyboardType: TextInputType.multiline,
                          style: F.text(size: 12.5, color: p.fg),
                          cursorColor: p.accent,
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: L.teamSendHint,
                            hintStyle: F.text(size: 12.5, color: p.faint),
                            filled: true,
                            fillColor: p.bg,
                            contentPadding: const EdgeInsets.fromLTRB(10, 9, 4, 9),
                            suffixIcon: Padding(
                              padding: const EdgeInsets.only(right: 4),
                              child: PwIconButton(
                                key: const ValueKey('team-chat-send'),
                                icon: Icons.send_rounded,
                                tooltip: L.teamSend,
                                onPressed: _canSend ? _send : null,
                              ),
                            ),
                            suffixIconConstraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(R.sm),
                              borderSide: BorderSide(color: p.line),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(R.sm),
                              borderSide: BorderSide(color: p.accent),
                            ),
                          ),
                        ),
                      ),
                      if (bytes > teamTextMaxBytes)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(L.teamTooLong(bytes), style: F.text(size: 11.5, color: p.bad)),
                        ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ],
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

/// 머리줄 팀원 점: 작업 중 = run, 승인·입력 대기 = hot, 그 밖 = 흐림. 누르면 터미널을 잠깐 연다.
class _MemberDot extends StatelessWidget {
  const _MemberDot({required this.session, required this.onTap});
  final Session session;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final color = switch (session.status) {
      Status.working => p.run,
      Status.needsPermission || Status.needsInput => p.hot,
      _ => p.faint,
    };
    return Tooltip(
      message: session.name,
      child: GestureDetector(
        key: ValueKey('team-dot-${session.key}'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
        ),
      ),
    );
  }
}

/// 멈춤: 점선 사이 `멈춤` + [이어가기].
class _PausedRow extends StatelessWidget {
  const _PausedRow({required this.onResume});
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
