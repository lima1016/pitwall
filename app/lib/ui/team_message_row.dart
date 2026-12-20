// 팀 채널의 말 한 줄 (DESIGN.md 4.9): 왼쪽 그림, 이름·시각, 본문(@멘션 강조, 마크다운 없음), 긴 답은 6줄 접기,
// 받은 팀원 그림 + `받음`.

import 'package:material_ui/material_ui.dart';

import '../api/team_types.dart';
import '../i18n/strings.dart';
import '../state/team_mentions.dart';
import '../theme/tokens.dart';
import 'team_face.dart';
import 'team_plan_card.dart' show TaskNumber;

/// 답은 5줄 안으로 쓰라고 안내한다. 조금 넘는 것까지는 접지 않는다.
const _foldLines = 6;

/// 넓은 화면에서 글줄이 끝없이 길어지지 않게.
const _maxBody = 760.0;

/// 같은 사람이 이 시간 안에 이어 쓴 말은 그림·이름 없이 붙인다.
const _groupGap = Duration(minutes: 5);

/// 이름 없이 한 줄로 보이는 메시지: 들어옴, 권한 처리, 작업 배정·보고.
bool isTeamLine(TeamMessage m) => switch (m.kind) {
  TeamMessageKind.join || TeamMessageKind.leave || TeamMessageKind.permission || TeamMessageKind.task => true,
  _ => false,
};

/// [m]을 바로 앞 말 [prev]에 붙여 보일지.
bool continuesSpeaker(TeamMessage? prev, TeamMessage m) {
  if (prev == null || isTeamLine(prev) || prev.from != m.from || prev.fromName != m.fromName) {
    return false;
  }
  final (a, b) = (prev.at, m.at);
  return a == null || b == null || b.difference(a) < _groupGap;
}

/// 한 사람의 말: 왼쪽 그림, 이름·시각, 그 아래 [child]. [head]가 아니면 앞 말에 붙은 줄이라 [child]만.
class TeamSpeaker extends StatelessWidget {
  const TeamSpeaker({
    super.key,
    required this.avatar,
    required this.name,
    required this.child,
    this.at,
    this.head = true,
    this.onAvatarTap,
  });
  final Widget avatar;
  final String name;
  final DateTime? at;
  final bool head;
  final VoidCallback? onAvatarTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final time = at;
    Widget face = avatar;
    if (onAvatarTap case final tap?) {
      face = MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(key: const ValueKey('team-avatar'), onTap: tap, child: face),
      );
    }
    return Padding(
      padding: EdgeInsets.only(top: head ? S.s3 : S.s2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 38, child: head ? face : null),
          const SizedBox(width: S.s3 - 4),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (head)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: F.text(size: 13.5, weight: 650, color: p.fg),
                          ),
                        ),
                        if (time != null)
                          Padding(
                            padding: const EdgeInsets.only(left: S.s2),
                            child: Text(L.teamClock(time.toLocal()), style: F.text(size: 11.5, color: p.muted)),
                          ),
                      ],
                    ),
                  ),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: _maxBody),
                  child: child,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 가운데 한 줄: `프론트 님이 들어왔습니다`.
/// 들어옴·나감 줄의 종류.
enum TeamMemberEvent { joined, removed, ended }

/// 팀원 들어옴·나감 한 줄 (가운데). 나간 팀원은 그림을 흐리게, 글에 줄을 긋는다.
/// 앞 표시는 테마마다: 기본 점, 그랑프리 섹터 막대, 낙서장 도장, 숲 새싹·잎, 파노라마 별.
class TeamMemberLine extends StatelessWidget {
  const TeamMemberLine({super.key, required this.name, required this.face, this.event = TeamMemberEvent.joined});
  final String name;
  final int face;
  final TeamMemberEvent event;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final gone = event != TeamMemberEvent.joined;
    final text = switch (event) {
      TeamMemberEvent.joined => L.teamJoined(name),
      TeamMemberEvent.removed => L.teamLeft(name),
      TeamMemberEvent.ended => L.teamMemberEnded(name),
    };
    Widget avatar = TeamFace(face, size: 18);
    if (gone) {
      avatar = Opacity(
        opacity: .55,
        child: ColorFiltered(
          colorFilter: const ColorFilter.matrix([
            .33, .33, .33, 0, 0, //
            .33, .33, .33, 0, 0, //
            .33, .33, .33, 0, 0, //
            0, 0, 0, 1, 0,
          ]),
          child: avatar,
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: S.s3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _MemberMark(gone: gone, ended: event == TeamMemberEvent.ended),
          const SizedBox(width: 6),
          avatar,
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: F
                  .text(size: 12, color: gone ? p.faint : p.muted)
                  .copyWith(decoration: gone ? TextDecoration.lineThrough : null),
            ),
          ),
        ],
      ),
    );
  }
}

class _MemberMark extends StatelessWidget {
  const _MemberMark({required this.gone, required this.ended});
  final bool gone;
  final bool ended;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final color = gone ? p.faint : p.ok;
    if (p.racing) {
      // 섹터 막대 셋: 들어오면 첫 칸 초록, 나가면 마지막 칸 빨강.
      Widget bar(Color c) => Container(
        width: 9,
        height: 3,
        margin: const EdgeInsets.only(right: 2),
        decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(1)),
      );
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [bar(gone ? p.faint : p.ok), bar(p.faint), bar(gone ? p.bad : p.faint)],
      );
    }
    if (p.look == Look.sketchbook && gone) {
      return Transform.rotate(
        angle: -.14,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 5),
          decoration: BoxDecoration(
            border: Border.all(color: p.bad, width: 1.3),
            borderRadius: BorderRadius.circular(R.pill),
          ),
          child: Text(ended ? L.teamStampEnded : L.teamStampLeft, style: F.text(size: 10.5, color: p.bad, height: 1.5)),
        ),
      );
    }
    if (p.look == Look.forest) {
      return Icon(gone ? Icons.eco_outlined : Icons.spa_outlined, size: 13, color: color);
    }
    if (p.panorama != null) {
      return Icon(gone ? Icons.star_border_rounded : Icons.star_rounded, size: 12, color: color);
    }
    return Container(
      width: 5,
      height: 5,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

/// 권한 처리·작업 줄: 작은 그림, (작업 번호), 첫 줄만. 권한 줄은 서버가 도구 입력을 빼고 보내지만
/// 혹시 여러 줄이 와도 첫 줄만 보인다.
class TeamLineRow extends StatelessWidget {
  const TeamLineRow({super.key, required this.message, required this.avatar});
  final TeamMessage message;
  final Widget avatar;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final m = message;
    final cut = m.text.indexOf('\n');
    final line = cut < 0 ? m.text : m.text.substring(0, cut);
    final text = Text(line, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12.5, color: p.muted));
    return Padding(
      padding: const EdgeInsets.only(top: S.s2),
      child: Row(
        children: [
          SizedBox(width: 38, child: Align(alignment: Alignment.centerRight, child: avatar)),
          const SizedBox(width: S.s3 - 4),
          if (m.task case final id? when m.kind == TeamMessageKind.task) ...[TaskNumber(id), const SizedBox(width: 6)],
          Flexible(
            child: m.kind == TeamMessageKind.task ? Tooltip(message: line, child: text) : text,
          ),
        ],
      ),
    );
  }
}

class TeamMessageRow extends StatefulWidget {
  const TeamMessageRow({
    super.key,
    required this.message,
    this.source,
    required this.fromLabel,
    required this.avatar,
    required this.toNames,
    required this.memberNames,
    required this.nameOf,
    required this.faceOf,
    this.head = true,
    this.onAvatarTap,
  });
  final TeamMessage message;
  final String? source;
  final String fromLabel;
  final Widget avatar;
  final bool head;
  final VoidCallback? onAvatarTap;

  /// 팀원이 보낸 메시지의 받는 사람 이름 (본문 앞에 `@이름`으로 강조). 사용자 메시지는 빈 목록.
  final List<String> toNames;

  /// 본문에서 강조할 `@이름` 후보.
  final List<String> memberNames;
  final String Function(String id) nameOf;
  final int Function(String id) faceOf;

  @override
  State<TeamMessageRow> createState() => _TeamMessageRowState();
}

class _TeamMessageRowState extends State<TeamMessageRow> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final m = widget.message;
    final body = F.text(size: 13.5, color: p.fg, height: 1.5);
    final mention = body.copyWith(color: p.accent, fontWeight: FontWeight.w600);
    final prefix = widget.toNames.map((n) => '@$n').join(' ');
    final text = m.text;
    final spans = <InlineSpan>[if (prefix.isNotEmpty) TextSpan(text: '$prefix ', style: mention)];
    var at = 0;
    for (final s in mentionSpans(text, widget.memberNames)) {
      if (s.start > at) spans.add(TextSpan(text: text.substring(at, s.start)));
      spans.add(TextSpan(text: text.substring(s.start, s.end), style: mention));
      at = s.end;
    }
    if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
    final plain = spans.length == 1 && spans.first.style == null;
    final span = TextSpan(style: body, children: spans);

    final content = LayoutBuilder(
      builder: (context, box) {
        var over = false;
        if (m.isReply) {
          final tp = TextPainter(text: span, textDirection: Directionality.of(context), maxLines: _foldLines)
            ..layout(maxWidth: box.maxWidth);
          over = tp.didExceedMaxLines;
          tp.dispose();
        }
        final lines = over && !_expanded ? _foldLines : null;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (plain)
              SelectableText(text, style: body, maxLines: lines)
            else
              SelectableText.rich(span, maxLines: lines),
            if (over)
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  key: ValueKey('team-expand-${m.id}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => _expanded = !_expanded),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text(
                      _expanded ? L.teamCollapse : L.teamExpand,
                      style: F.text(size: 12, weight: 600, color: p.accent),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );

    return TeamSpeaker(
      avatar: widget.avatar,
      name: widget.fromLabel,
      at: m.at,
      head: widget.head,
      onAvatarTap: widget.onAvatarTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (m.replyTo case final id?)
            Tooltip(
              message: widget.source ?? '#$id',
              child: Text(
                '↳ ${L.teamSource} #$id  ${widget.source ?? ""}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: F.text(size: 11.5, color: context.pal.muted),
              ),
            ),
          if (m.isReply) Text(L.routeNote, style: F.text(size: 11, color: context.pal.muted)),
          if (m.fromUser && m.to.isEmpty) Text(L.routeNote, style: F.text(size: 11, color: context.pal.muted)),
          content,
          _Receipts(message: m, nameOf: widget.nameOf, faceOf: widget.faceOf),
        ],
      ),
    );
  }
}

/// 전달 상태마다 그 팀원들의 작은 그림 + `받음`·`대기`… 이름은 올려 두면 보인다.
class _Receipts extends StatelessWidget {
  const _Receipts({required this.message, required this.nameOf, required this.faceOf});
  final TeamMessage message;
  final String Function(String id) nameOf;
  final int Function(String id) faceOf;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final by = <DeliveryState, List<String>>{};
    for (final e in message.deliveries.entries) {
      if (e.value != DeliveryState.unknown) (by[e.value] ??= []).add(e.key);
    }
    if (by.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: S.s1),
      child: Wrap(
        spacing: S.s3 - 4,
        runSpacing: S.s1,
        children: [
          for (final e in by.entries)
            Tooltip(
              message: e.value.map(nameOf).join(', '),
              child: Row(
                key: ValueKey('team-receipt-${message.id}-${e.key.wire}'),
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (e.value.length > 4) Text("+${e.value.length - 4} ", style: F.text(size: 11, color: p.muted)),
                  for (final id in e.value.take(4))
                    Padding(padding: const EdgeInsets.only(right: 3), child: TeamFace(faceOf(id), size: 18)),
                  Text(L.teamDelivery(e.key), style: F.text(size: 11.5, color: p.muted)),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
