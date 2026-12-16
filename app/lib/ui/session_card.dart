// 세션 카드와 목록 줄. 카드·줄 빈 곳을 누르면 크게 보기.
// 안쪽 버튼([허용] [거부…] [×])은 자기 동작만 하고 카드를 열지 않는다. 권한 응답은 버튼을 눌렀을 때만.
// 서버가 요청 마감·모델·토큰을 주지 않으므로 남은 시간 막대와 모델 메타는 그리지 않는다.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/status_groups.dart';
import '../theme/tokens.dart';
import 'agent_logo.dart';
import 'approval_inbox.dart' show ApprovalPopupHost;
import 'common.dart';
import 'context_chip.dart';
import 'live_session.dart';
import 'permission_actions.dart';
import 'wait_time.dart';

/// 마지막 지시(`last_prompt`)의 앞부분 한 줄 (DESIGN.md 2026-12-01). 같은 폴더 세션은 이름
/// ("폴더 · id 8자")만으로 구별하기 어려워 카드 부제·탭에 쓴다. 공백을 한 칸으로 줄이고 [max]자를 넘으면 말줄임.
/// 비었으면 null.
String? promptSnippet(String? prompt, {int max = 80}) {
  if (prompt == null) return null;
  // 붙여 넣은 긴 지시 전체에 정규식을 돌리지 않는다: 앞부분만 보면 충분하다(빌드마다 불린다).
  // 앞 공백·줄바꿈은 건너뛰고 본다(앞이 빈 줄뿐인 긴 지시도 내용이 보이게).
  final start = prompt.indexOf(_nonSpace);
  if (start < 0) return null;
  final cut = prompt.length - start > _snippetScan
      ? prompt.substring(start, start + _snippetScan)
      : prompt.substring(start);
  final one = cut.replaceAll(_spaces, ' ').trim();
  if (one.isEmpty) return null;
  final chars = one.characters;
  if (chars.length <= max) return start + cut.length < prompt.length ? '$one…' : one;
  return '${chars.take(max).toString()}…';
}

/// 보드·사이드바에 보일 마지막 답 한 줄. 쉬거나 끝난 세션만 (DESIGN.md 2026-12-16).
String? shownReply(Session s) {
  if (s.status != Status.idle && s.status != Status.ended) return null;
  final r = s.lastReply?.trim();
  return r == null || r.isEmpty ? null : r;
}

final _spaces = RegExp(r'\s+');
final _nonSpace = RegExp(r'\S');
const _snippetScan = 4096;

/// 대기·작업 중 카드. 완료 묶음은 [SessionRow].
class SessionCard extends StatelessWidget {
  const SessionCard({
    super.key,
    required this.session,
    required this.projectName,
    required this.onOpen,
    required this.answering,
    required this.onAnswer,
    required this.dismissing,
    required this.onDismiss,
    this.now,
    this.live,
  });
  final Session session;

  /// null이면 미분류
  final String? projectName;
  final VoidCallback onOpen;
  final bool answering;
  final AnswerCallback onAnswer;
  final bool dismissing;
  final VoidCallback onDismiss;

  /// 경과 시간 기준 (테스트에서 바꿔 끼운다).
  final DateTime? now;

  /// 있으면 활동 줄과 아래 시간 줄은 활동 글자만 바뀐 갱신에 카드 전체 없이 다시 그린다 (DESIGN.md M6.7).
  final BoardController? live;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = session;
    final waiting = s.status.isWaiting;
    final pending = s.pending;

    final children = <Widget>[
      Row(
        children: [
          if (p.racing && live != null) _NumberPlate(s, live!),
          // 2026-12-02: 대기가 아니면 상태 글자 대신 제목 앞 상태 표시.
          if (!waiting && !p.racing) ...[
            CardMark(s.status, key: ValueKey('card-mark-${s.key}')),
            const SizedBox(width: S.s2),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 마지막 지시는 카드에 늘 보이지 않고 툴팁에만 둔다 (DESIGN.md 2026-12-01 사용자 요청).
                Row(
                  children: [
                    AgentLogo(s.agent, key: ValueKey('agent-logo-${s.key}')),
                    const SizedBox(width: S.s1 + 2),
                    Flexible(
                      child: _withPromptTip(
                        s,
                        Text(
                          s.name,
                          key: ValueKey('card-name-${s.key}'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: F.title(size: 13.5, weight: 590, color: p.fg),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: S.s2),
          if (!p.racing) ContextChip(session: s, controller: live, barWidth: 48),
          if (waiting)
            Flexible(
              child: WaitTime(
                key: ValueKey('card-wait-${s.key}'),
                session: s,
                clock: now == null ? null : () => now!,
                style: F.text(size: 11.5, color: p.muted),
              ),
            ),
          if (waiting && !p.racing) ...[const SizedBox(width: S.s1 + 2), Flexible(child: StatusPill(s.status))],
          if (s.canDismiss) ...[
            const SizedBox(width: S.s1),
            PwIconButton(icon: Icons.close, tooltip: L.sessionDismiss, onPressed: dismissing ? null : onDismiss),
          ],
        ],
      ),
      // 이름이 브랜치면 브랜치 줄은 겹치므로 뺀다.
      if (p.racing)
        Row(
          children: [
            StatusPill(s.status),
            const SizedBox(width: 8),
            Expanded(
              child: SessionMeta(projectName: projectName, branch: s.branch == s.name ? null : s.branch, stale: s.stale),
            ),
            ContextChip(session: s, controller: live, barWidth: 28),
          ],
        )
      else if (projectName == null || s.stale || (s.branch != null && s.branch != s.name))
        SessionMeta(
          projectName: projectName,
          showProject: projectName == null,
          branch: s.branch == s.name ? null : s.branch,
          stale: s.stale,
        ),
      if (pending is PermissionPending && s.status == Status.needsPermission)
        _AskBox(session: s, pending: pending, answering: answering, onAnswer: onAnswer)
      else if (pending case InputPending(:final message)) ...[
        if (message.isNotEmpty)
          Text(
            '“$message”',
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: F.text(size: 12.5, color: p.fg2, height: 1.45),
          ),
        AnswerHint(owned: s.isOwned),
      ],
    ];

    return _CardSurface(
      hot: waiting,
      question: s.status == Status.needsInput,
      onTap: onOpen,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < children.length; i++) ...[if (i > 0) const SizedBox(height: 10), children[i]],
          // 작업 내용만 바뀌면 이 줄만 다시 그린다.
          if (!waiting)
            LiveSession(
              session: s,
              controller: live,
              builder: (context, s) => _CardTail(session: s, now: now),
            ),
        ],
      ),
    );
  }
}

class _NumberPlate extends StatelessWidget {
  const _NumberPlate(this.session, this.controller);
  final Session session;
  final BoardController controller;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final n = controller.board.raceNumber(session);
    return Padding(
      padding: const EdgeInsets.only(left: 3, right: 10),
      child: Transform(
        transform: Matrix4.skewX(-.19),
        alignment: Alignment.center,
        child: Container(
          key: ValueKey('race-number-${session.key}'),
          color: p.status(session.status),
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          child: Text(n.toString().padLeft(2, '0'), style: F.text(size: 14, weight: 750, color: p.bg)),
        ),
      ),
    );
  }
}

/// 작업 중에는 경과 시간, 나머지는 마지막 갱신 시각을 표시한다.
String? _timeLabel(Session s, DateTime now) {
  if (s.status == Status.working && s.startedAt != null) return L.elapsedFor(now.difference(s.startedAt!));
  return s.updatedAt == null ? null : L.ago(now.difference(s.updatedAt!));
}

class _CardTail extends StatelessWidget {
  const _CardTail({required this.session, required this.now});
  final Session session;
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = session;
    final now = this.now ?? DateTime.now();
    final foot = _timeLabel(s, now);
    final reply = shownReply(s);
    final activity = s.status == Status.working ? promptSnippet(s.currentActivity, max: 160) : reply;
    if (foot == null && activity == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.only(top: 10),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: p.line)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  activity ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 12, color: reply != null ? p.muted : p.fg2),
                ),
              ),
              if (foot != null) ...[const SizedBox(width: 8), Text(foot, style: F.text(size: 11.5, color: p.muted))],
            ],
          ),
        ),
      ],
    );
  }
}

/// 제목 앞 상태 표시: 상태 아이콘([StatusGlyph], 움직이지 않음). 이름은 툴팁과 접근성 이름으로.
class CardMark extends StatelessWidget {
  const CardMark(this.status, {super.key});
  final Status status;

  @override
  Widget build(BuildContext context) {
    final mark = StatusGlyph(status, size: 11);
    return Tooltip(
      message: L.status(status),
      waitDuration: const Duration(milliseconds: 500),
      child: Semantics(
        label: L.status(status),
        child: SizedBox(width: 11, height: 11, child: Center(child: mark)),
      ),
    );
  }
}

/// 카드 바탕 (목업 `.card`, 대기면 `.card.hot`: hotLine 테두리 + 4px hotBg 고리). 그림자 대신 선으로 층을 나눈다.
class _CardSurface extends StatefulWidget {
  const _CardSurface({required this.hot, required this.question, required this.onTap, required this.child});
  final bool question;
  final bool hot;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_CardSurface> createState() => _CardSurfaceState();
}

class _CardSurfaceState extends State<_CardSurface> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final border = widget.question && (p.racing || p.look.scenery || p.petTheme)
        ? p.question.withValues(alpha: .45)
        : widget.hot
        ? p.hotLine
        : (_hover ? p.lineStrong : p.line);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      // 키보드로도 연다 (Tab, Enter/Space). 안쪽 버튼은 따로 포커스를 받는다.
      child: PwFocusable(
        onActivate: widget.onTap,
        builder: (context, focused) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            // 내용이 늘어나면 명령 전체 보기와 거부 사유 입력에 맞춰 함께 늘어난다.
            constraints: BoxConstraints(minHeight: widget.hot ? 156 : 86),
            margin: widget.hot ? const EdgeInsets.all(4) : EdgeInsets.zero,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: p.petTheme
                  ? p.surface.withValues(alpha: .94)
                  : p.racing && _hover ? p.surfaceHover : p.surface,
              borderRadius: BorderRadius.circular(p.racing ? R.sm : 10),
              border: Border.all(color: border),
              boxShadow: widget.hot
                  ? [BoxShadow(color: widget.question ? p.questionBg : p.hotBg, spreadRadius: 4)]
                  : null,
            ),
            foregroundDecoration: focused ? focusRing(context, 10) : null,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// 상태 pill (목업 `.pill`): 대기는 hot(방패/말풍선), 작업 중은 run(도는 고리 `RunSpinner`),
/// 준비됨(`starting`)은 ready 점, 그 밖은 상태 색 점.
class StatusPill extends StatelessWidget {
  const StatusPill(this.status, {super.key});
  final Status status;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final group = statusGroupOf(status);
    final (fg, bg) = switch (group) {
      StatusGroup.waiting => status == Status.needsInput ? (p.question, p.questionBg) : (p.hot, p.hotBg),
      StatusGroup.working => (p.run, p.runBg),
      StatusGroup.ready => (p.ready, p.readyBg),
      StatusGroup.done => (p.status(status), p.fillHover),
    };
    final Widget icon = StatusGlyph(status, size: 11);
    return Container(
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: 7),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          icon,
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              L.status(status),
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: F.text(size: 11, weight: 590, color: fg),
            ),
          ),
        ],
      ),
    );
  }
}

/// 메타 줄: 폴더 + 프로젝트, 가지 + 브랜치(있을 때만), stale 안내. 모델은 서버가 주지 않는다.
class SessionMeta extends StatelessWidget {
  const SessionMeta({
    super.key,
    required this.projectName,
    required this.branch,
    this.showProject = true,
    this.stale = false,
  });
  final String? projectName;
  final String? branch;
  final bool stale;
  final bool showProject;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget item(IconData icon, String text, {bool mono = false}) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 12, color: p.faint),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: mono ? F.code(size: 11, color: p.muted) : F.text(size: 11.5, color: p.muted),
          ),
        ),
      ],
    );
    return Wrap(
      spacing: 12,
      runSpacing: 4,
      children: [
        if (showProject) item(Icons.folder_outlined, projectName ?? L.projectsUnclassified),
        if (branch case final b?) item(Icons.call_split, b, mono: true),
        if (stale) item(Icons.schedule, L.cardStale),
      ],
    );
  }
}

/// 권한 요청 상자 (목업 `.ask`): 명령 코드 블록 + [허용] [거부…] 또는 어디서 답할지 안내.
class _AskBox extends StatelessWidget {
  const _AskBox({required this.session, required this.pending, required this.answering, required this.onAnswer});
  final Session session;
  final PermissionPending pending;
  final bool answering;
  final AnswerCallback onAnswer;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final requestId = session.answerableRequestId;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: p.surface2,
        borderRadius: BorderRadius.circular(R.md),
        border: Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CommandBlock(pending.summary.isEmpty ? pending.toolName : pending.summary),
          if (!ApprovalPopupHost.handles(context, requestId)) ...[
            const SizedBox(height: S.s2),
            if (requestId != null)
              // 요청이 바뀌면 사유 입력 상태를 새로 시작한다.
              PermissionActions(key: ValueKey(requestId), busy: answering, onAnswer: onAnswer)
            else
              AnswerHint(owned: session.isOwned),
          ],
        ],
      ),
    );
  }
}

/// 명령 코드 블록 (`termBg`, mono). 한 줄 말줄임 + 넘치면 [전체 보기].
class CommandBlock extends StatelessWidget {
  const CommandBlock(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final style = F.code(size: 12, color: p.fg);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
      decoration: BoxDecoration(
        color: p.termBg,
        borderRadius: BorderRadius.circular(R.sm),
        border: Border.all(color: p.line),
      ),
      child: ExpandableCode(text: text, style: style),
    );
  }
}

/// 목록 줄 (목업 `.lrow`, 높이 40): 상태 아이콘, 제목, "프로젝트 · 브랜치", 상태 글자, 경과. 끝난 세션은 [×].
class SessionRow extends StatefulWidget {
  const SessionRow({
    super.key,
    required this.session,
    required this.projectName,
    required this.onOpen,
    required this.dismissing,
    required this.onDismiss,
    this.first = false,
    this.now,
    this.live,
    this.unseen = false,
    this.onAdopt,
    this.adopting = false,
    this.onResume,
    this.resuming = false,
  });
  final Session session;
  final String? projectName;
  final VoidCallback onOpen;
  final bool dismissing;
  final VoidCallback onDismiss;
  final bool first;

  /// 있으면 끝난 observed 세션 줄에 [pitwall로 가져오기] (DESIGN.md 6.1 adopt).
  final VoidCallback? onAdopt;
  final bool adopting;

  /// 있으면 끝난 owned 세션 줄에 [이어서].
  final VoidCallback? onResume;
  final bool resuming;

  /// 끝났는데 아직 열어 보지 않았다: 이름 뒤에 점.
  final bool unseen;
  final DateTime? now;

  /// 있으면 시간 글자는 활동 글자만 바뀐 갱신에 줄 전체 없이 다시 그린다 (DESIGN.md M6.7).
  final BoardController? live;

  @override
  State<SessionRow> createState() => _SessionRowState();
}

class _SessionRowState extends State<SessionRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = widget.session;
    final Widget icon = StatusGlyph(s.status);
    final meta = [
      if (p.racing || widget.projectName == null) widget.projectName ?? L.projectsUnclassified,
      if (s.branch != s.name) ?s.branch,
      if (s.stale) L.cardStale,
    ].join(' · ');
    final muted = F.text(size: 12, color: p.muted);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: PwFocusable(
        onActivate: widget.onOpen,
        builder: (context, focused) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onOpen,
          child: Container(
            constraints: BoxConstraints(minHeight: p.look.scenery ? 61 : 40),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: _hover ? p.fillHover : const Color(0x00000000),
              border: widget.first ? null : Border(top: BorderSide(color: p.line)),
            ),
            foregroundDecoration: focused ? focusRing(context, R.xs) : null,
            child: LayoutBuilder(
              builder: (context, box) {
                final wide = box.maxWidth >= 520;
                final showTime = box.maxWidth >= 390 || (p.look.scenery && box.maxWidth > 350);
                final name = Row(
                  children: [
                    Flexible(
                      child: _withPromptTip(
                        s,
                        Text(
                          s.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: F.text(size: 13, color: p.fg2),
                        ),
                      ),
                    ),
                    if (widget.unseen) ...[const SizedBox(width: 6), UnseenDot(key: ValueKey('unseen-${s.key}'))],
                  ],
                );
                final detail = LiveSession(
                  session: s,
                  controller: widget.live,
                  builder: (context, live) {
                    final detail = [
                      if (meta.isNotEmpty) meta,
                      ?promptSnippet(live.currentActivity, max: 160),
                      ?shownReply(live),
                    ].join(' · ');
                    if (detail.isEmpty) return const SizedBox.shrink();
                    return Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: muted);
                  },
                );
                final compact = box.maxWidth < 230;
                return Row(
                  children: [
                    if (p.racing && widget.live != null && box.maxWidth >= 330) _NumberPlate(s, widget.live!),
                    if (!compact) ...[SizedBox(width: 18, child: icon), const SizedBox(width: 12)],
                    Expanded(
                      flex: 3,
                      child: wide
                          ? name
                          : Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                name,
                                if (compact)
                                  Text(
                                    L.status(s.status),
                                    key: ValueKey('row-status-${s.key}'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: p.look.scenery ? F.text(size: 12, color: p.status(s.status)) : muted,
                                  )
                                else
                                  detail,
                              ],
                            ),
                    ),
                    if (wide) ...[const SizedBox(width: 12), Expanded(flex: 3, child: detail)],
                    if (!compact) const SizedBox(width: 10),
                    if (!compact)
                      SizedBox(
                        width: box.maxWidth < 300 ? 64 : 94,
                        child: Text(
                          L.status(s.status),
                          key: ValueKey('row-status-${s.key}'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: p.look.scenery ? F.text(size: 12, color: p.status(s.status)) : muted,
                        ),
                      ),
                    if (showTime)
                      SizedBox(
                        width: 78,
                        child: LiveSession(
                          session: s,
                          controller: widget.live,
                          builder: (context, live) => live.status.isWaiting
                              ? Align(
                                  alignment: Alignment.centerRight,
                                  child: WaitTime(
                                    key: ValueKey('row-wait-${s.key}'),
                                    session: live,
                                    clock: widget.now == null ? null : () => widget.now!,
                                    style: muted,
                                  ),
                                )
                              : Text(
                                  _timeLabel(live, widget.now ?? DateTime.now()) ?? '',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.right,
                                  style: muted,
                                ),
                        ),
                      ),
                    SizedBox(
                      width: 62,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          if (widget.onAdopt case final adopt?) ...[
                            const SizedBox(width: 6),
                            PwIconButton(
                              key: ValueKey('adopt-${s.key}'),
                              icon: Icons.login_rounded,
                              tooltip: L.adopt,
                              onPressed: widget.adopting ? null : adopt,
                            ),
                          ],
                          if (widget.onResume case final resume?) ...[
                            const SizedBox(width: 6),
                            PwIconButton(
                              key: ValueKey('resume-${s.key}'),
                              icon: Icons.play_arrow,
                              tooltip: L.resumeAction,
                              onPressed: widget.resuming ? null : resume,
                            ),
                          ],
                          if (s.canDismiss) ...[
                            const SizedBox(width: 6),
                            PwIconButton(
                              icon: Icons.close,
                              tooltip: L.sessionDismiss,
                              onPressed: widget.dismissing ? null : widget.onDismiss,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// 이름 위에 마우스를 올리면 마지막 지시 앞부분을 툴팁으로 (없으면 그대로).
Widget _withPromptTip(Session s, Widget child) => switch (promptSnippet(s.lastPrompt, max: 200)) {
  final hint? => Tooltip(message: hint, waitDuration: const Duration(milliseconds: 500), child: child),
  null => child,
};
