// 오른쪽 패널 [팀] 탭 (DESIGN.md 4.8): 팀 대화. 크게 보는 세션이 팀원일 때만 보인다(right_panel.dart).
// 메시지 줄(보낸 사람 → 받는 사람, 본문 그대로, 전달 요약), 멈춤 점선 줄 + [이어가기], 받는 사람 고르기 + 입력칸.
// 이 탭만 TeamState 전체 알림을 듣는다. 접힌 띠([TeamRailIcon])는 `sidebarChanges`만 듣는다.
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
import '../state/team_state.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'dialog_kit.dart' show InlineError, PwPressable;
import 'jira_view.dart' show UnreadBadge;
import 'new_session_dialog.dart' show pwMenuItemStyle, pwMenuStyle;

/// 본문 한도 (서버와 같다, UTF-8 바이트).
const teamTextMaxBytes = 8192;

/// 보내기 실패 한 줄.
String teamSendErrorText(BoardController c, Object e) => switch (e is ApiException ? e.serverMessage : null) {
  'invalid_text' => L.teamSendInvalid,
  'not_in_team' => L.teamNotIn,
  'team_paused' => L.teamPaused,
  _ => L.teamSendFailed(c.errorText(e)),
};

/// 전달 요약: `전달 3 · 대기 1 · 보류 1` (0인 조각은 뺀다). 받는 세션이 없으면 빈 문자열.
String deliverySummary(Map<String, DeliveryState> deliveries) {
  var delivered = 0, queued = 0, held = 0, dropped = 0;
  for (final d in deliveries.values) {
    switch (d) {
      case DeliveryState.delivered:
        delivered++;
      case DeliveryState.queued:
        queued++;
      case DeliveryState.held:
        held++;
      case DeliveryState.dropped:
        dropped++;
      case DeliveryState.unknown:
    }
  }
  return [
    if (delivered > 0) L.teamDelivered(delivered),
    if (queued > 0) L.teamQueued(queued),
    if (held > 0) L.teamHeld(held),
    if (dropped > 0) L.teamDropped(dropped),
  ].join(' · ');
}

class TeamChatTab extends StatefulWidget {
  const TeamChatTab({super.key, required this.controller, required this.teamId});
  final BoardController controller;
  final String teamId;

  @override
  State<TeamChatTab> createState() => _TeamChatTabState();
}

class _TeamChatTabState extends State<TeamChatTab> {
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
  void didUpdateWidget(TeamChatTab old) {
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

  /// 기억한 받는 사람 중 아직 팀원인 것. 없으면 null(전체).
  List<String>? _target(List<Session> members) {
    final ids = {for (final s in members) s.id};
    final kept = [
      for (final id in teams.lastTarget(widget.teamId) ?? const <String>[])
        if (ids.contains(id)) id,
    ];
    return kept.isEmpty ? null : kept;
  }

  void _toggle(String id, List<Session> members) {
    final now = {...?_target(members)};
    if (!now.remove(id)) now.add(id);
    final all = now.isEmpty || now.length == members.length;
    teams.setLastTarget(
      widget.teamId,
      all
          ? null
          : [
              for (final s in members)
                if (now.contains(s.id)) s.id,
            ],
    );
    setState(() {});
  }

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
      await c.sendTeamMessage(team, _target(_members), sent.trim());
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

  String _from(TeamMessage m) => m.fromUser ? L.teamMe : (m.fromName ?? _nameOf(m.from!));

  /// 받는 사람: 보낸 이를 뺀 팀원 모두면 "전체", 아니면 이름들.
  String _to(TeamMessage m, List<Session> members) {
    if (m.to.isEmpty) return L.teamAll;
    final others = {
      for (final s in members)
        if (s.id != m.from) s.id,
    };
    final to = m.to.toSet();
    if (others.isNotEmpty && to.length == others.length && to.containsAll(others)) return L.teamAll;
    return m.to.map(_nameOf).join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final members = _members;
    final messages = teams.messages(widget.teamId);
    final paused = teams.paused(widget.teamId);
    final extra = paused ? 1 : 0;
    return Column(
      key: const ValueKey('team-chat'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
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
              return _MessageRow(
                key: ValueKey('team-msg-${m.id}'),
                message: m,
                head: '${_from(m)} → ${_to(m, members)}',
              );
            },
          ),
        ),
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
              Align(
                alignment: Alignment.centerLeft,
                child: _TargetPicker(
                  members: members,
                  target: _target(members),
                  onAll: () {
                    teams.setLastTarget(widget.teamId, null);
                    setState(() {});
                  },
                  onToggle: (id) => _toggle(id, members),
                ),
              ),
              const SizedBox(height: 6),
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

/// 메시지 한 줄: 보낸 사람 → 받는 사람, 본문(고를 수 있음, 줄바꿈 그대로, 마크다운 없음), 전달 요약.
/// 세션끼리는 강조색(보라), 사용자는 ok(초록).
class _MessageRow extends StatelessWidget {
  const _MessageRow({super.key, required this.message, required this.head});
  final TeamMessage message;
  final String head;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final user = message.fromUser;
    final summary = deliverySummary(message.deliveries);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: S.s1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            head,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: F.text(size: 11, weight: 600, color: user ? p.ok : p.accent),
          ),
          const SizedBox(height: 2),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: 6),
            decoration: BoxDecoration(color: user ? p.okBg : p.runBg, borderRadius: BorderRadius.circular(R.sm)),
            child: SelectableText(message.text, style: F.text(size: 12.5, color: p.fg, height: 1.45)),
          ),
          if (summary.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(summary, style: F.text(size: 10.5, color: p.faint)),
            ),
        ],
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

/// 받는 사람: `받는 사람: 전체 (N명)` + 펼침 화살표. 메뉴는 전체 한 줄 + 팀원마다 체크(여럿 고를 수 있다).
class _TargetPicker extends StatelessWidget {
  const _TargetPicker({required this.members, required this.target, required this.onAll, required this.onToggle});
  final List<Session> members;
  final List<String>? target;
  final VoidCallback onAll;
  final ValueChanged<String> onToggle;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final t = target;
    final label = t == null
        ? L.teamAllCount(members.length)
        : [
            for (final s in members)
              if (t.contains(s.id)) s.name,
          ].join(', ');
    Widget check(bool on) => Icon(Icons.check, size: 14, color: on ? p.accent : const Color(0x00000000));
    return MenuAnchor(
      style: pwMenuStyle(context, minWidth: 180),
      alignmentOffset: const Offset(0, 4),
      menuChildren: [
        MenuItemButton(
          key: const ValueKey('team-chat-target-all'),
          style: pwMenuItemStyle(context),
          leadingIcon: check(t == null),
          onPressed: onAll,
          child: Text(L.teamAllCount(members.length)),
        ),
        for (final s in members)
          MenuItemButton(
            key: ValueKey('team-chat-target-${s.id}'),
            style: pwMenuItemStyle(context),
            closeOnActivate: false,
            leadingIcon: check(t?.contains(s.id) ?? false),
            onPressed: () => onToggle(s.id),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 220),
              child: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
      ],
      builder: (context, menu, _) => PwPressable(
        key: const ValueKey('team-chat-target'),
        onPressed: () => menu.isOpen ? menu.close() : menu.open(),
        color: p.surface,
        radius: R.pill,
        padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 230),
              child: Text(
                L.teamTargetLabel(label),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: F.text(size: 11, color: p.fg2),
              ),
            ),
            Icon(Icons.arrow_drop_down, size: 14, color: p.muted),
          ],
        ),
      ),
    );
  }
}

/// 접힌 띠의 팀 표시: ◆ + 안 읽은 수 배지. `sidebarChanges`만 듣는다(메시지 내용·전달 상태에는 다시 그리지 않는다).
class TeamRailIcon extends StatelessWidget {
  const TeamRailIcon({super.key, required this.teams, required this.teamId});
  final TeamState teams;
  final String teamId;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return ListenableBuilder(
      listenable: teams.sidebarChanges,
      builder: (context, _) {
        final n = teams.unread(teamId);
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('◆', style: F.text(size: 11, color: p.muted).copyWith(height: 1)),
            if (n > 0) ...[
              const SizedBox(height: 3),
              KeyedSubtree(
                key: const ValueKey('rail-team-unread'),
                child: UnreadBadge(count: n),
              ),
            ],
          ],
        );
      },
    );
  }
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
