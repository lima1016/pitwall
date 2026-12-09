// 팀 채널 메시지 한 줄 (DESIGN.md 4.8): 보낸 사람 점·이름·시각, `답`/`팀원에게` 표시, 본문(@멘션 강조, 마크다운 없음),
// 답은 4줄 접기, 팀원별 전달 줄.

import 'package:material_ui/material_ui.dart';

import '../api/team_types.dart';
import '../i18n/strings.dart';
import '../state/team_mentions.dart';
import '../theme/tokens.dart';

const _foldLines = 4;

/// 전달 줄: `inje 전달됨 · okayama 대기` (키 순서, 모르는 상태는 뺀다, 없으면 빈 문자열).
String deliveryLine(Map<String, DeliveryState> deliveries, String Function(String id) nameOf) => [
  for (final e in deliveries.entries)
    if (e.value != DeliveryState.unknown) L.teamDeliveryOf(nameOf(e.key), e.value),
].join(' · ');

class TeamMessageRow extends StatefulWidget {
  const TeamMessageRow({
    super.key,
    required this.message,
    required this.fromLabel,
    required this.toNames,
    required this.memberNames,
    required this.nameOf,
  });
  final TeamMessage message;
  final String fromLabel;

  /// 팀원이 보낸 메시지의 받는 사람 이름 (본문 앞에 `@이름`으로 강조). 사용자 메시지는 빈 목록.
  final List<String> toNames;

  /// 본문에서 강조할 `@이름` 후보.
  final List<String> memberNames;
  final String Function(String id) nameOf;

  @override
  State<TeamMessageRow> createState() => _TeamMessageRowState();
}

class _TeamMessageRowState extends State<TeamMessageRow> {
  bool _expanded = false;

  String _time(DateTime? at) {
    if (at == null) return '';
    final t = at.toLocal();
    return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final m = widget.message;
    final label = widget.fromLabel;
    final dot = m.fromUser ? p.ok : p.accent;
    final body = F.text(size: 12.5, color: p.fg, height: 1.45);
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
    final delivery = deliveryLine(m.deliveries, widget.nameOf);
    final toMember = !m.fromUser && m.from != null && !m.isReply && m.kind == TeamMessageKind.message;

    Widget tag(String t) => Padding(
      padding: const EdgeInsets.only(left: S.s2),
      child: Text(t, style: F.text(size: 10.5, weight: 600, color: p.muted)),
    );

    Widget content() => LayoutBuilder(
      builder: (context, box) {
        var over = false;
        if (m.isReply) {
          final tp = TextPainter(text: span, textDirection: Directionality.of(context), maxLines: _foldLines)
            ..layout(maxWidth: box.maxWidth);
          over = tp.didExceedMaxLines;
          tp.dispose();
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (plain)
              SelectableText(text, style: body, maxLines: over && !_expanded ? _foldLines : null)
            else
              SelectableText.rich(span, maxLines: over && !_expanded ? _foldLines : null),
            if (over)
              GestureDetector(
                key: ValueKey('team-expand-${m.id}'),
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _expanded = !_expanded),
                child: Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    _expanded ? L.teamCollapse : L.teamExpand,
                    style: F.text(size: 11, weight: 600, color: p.accent),
                  ),
                ),
              ),
          ],
        );
      },
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: S.s1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 16,
                height: 16,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
                child: Text(
                  label.isEmpty ? '' : String.fromCharCode(label.runes.first),
                  style: F.text(size: 9, weight: 700, color: p.bg).copyWith(height: 1),
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 11.5, weight: 600, color: p.fg),
                ),
              ),
              if (_time(m.at).isNotEmpty) tag(_time(m.at)),
              if (m.isReply) tag(L.teamReplyTag),
              if (toMember) tag(L.teamToMember),
            ],
          ),
          const SizedBox(height: 2),
          Padding(
            padding: const EdgeInsets.only(left: 22),
            child: m.isReply
                ? Container(
                    padding: const EdgeInsets.only(left: S.s2),
                    decoration: BoxDecoration(
                      border: Border(left: BorderSide(color: p.lineStrong, width: 2)),
                    ),
                    child: content(),
                  )
                : content(),
          ),
          if (delivery.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 22, top: 2),
              child: Text(delivery, style: F.text(size: 10.5, color: p.faint)),
            ),
        ],
      ),
    );
  }
}
