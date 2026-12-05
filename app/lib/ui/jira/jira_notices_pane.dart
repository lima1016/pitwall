// 큰 화면 가운데의 알림 (spec §5.6, 목업 C). 오늘 / 어제 / 이전으로 묶고, 전체·할당·멘션으로 거른다.
// 보이기만 해서는 읽음이 아니다: 누른 알림, 줄의 [읽음], [모두 읽음]만 읽음이 된다.
// [모두 지우기]는 지금 거르기로 보이는 알림을 한 번에 숨긴다(줄의 [숨기기]와 같다).
// 목록 조각([JiraNoticeFeed])은 데이터와 콜백만 받는다. 작업 공간 틀이 바뀌어도 그대로 쓴다.

import 'package:material_ui/material_ui.dart';

import '../../api/jira_types.dart';
import '../../i18n/strings.dart';
import '../../state/jira_notices.dart';
import '../../state/jira_workspace.dart';
import '../../theme/tokens.dart';
import '../common.dart';
import '../dialog_kit.dart' show PwPressable;
import '../jira_view.dart' show jiraBlue;
import 'jira_common.dart';

enum JiraNoticeFilter { all, assigned, mentioned }

enum JiraDay { today, yesterday, earlier }

/// 알림 시각의 로컬 날짜로 묶는다. 시각이 없으면 이전.
JiraDay jiraDayOf(DateTime? at, DateTime now) {
  if (at == null) return JiraDay.earlier;
  final t = at.toLocal();
  final d = DateTime(t.year, t.month, t.day);
  final today = DateTime(now.year, now.month, now.day);
  if (!d.isBefore(today)) return JiraDay.today;
  if (d == today.subtract(const Duration(days: 1))) return JiraDay.yesterday;
  return JiraDay.earlier;
}

/// 거른 뒤 날짜 묶음 순서로 편 목록 (묶음 제목 + 알림).
List<Object> jiraNoticeItems(List<JiraNotice> notices, JiraNoticeFilter filter, DateTime now) {
  final kept = [
    for (final n in notices)
      if (switch (filter) {
        JiraNoticeFilter.all => true,
        JiraNoticeFilter.assigned => n.kind == JiraNoticeKind.assigned,
        JiraNoticeFilter.mentioned => n.kind == JiraNoticeKind.mentioned,
      })
        n,
  ];
  final out = <Object>[];
  for (final day in JiraDay.values) {
    final group = [
      for (final n in kept)
        if (jiraDayOf(n.at, now) == day) n,
    ];
    if (group.isEmpty) continue;
    out
      ..add(day)
      ..addAll(group);
  }
  return out;
}

class JiraNoticesPane extends StatefulWidget {
  const JiraNoticesPane({super.key, required this.jira, required this.ws});
  final JiraNotices jira;
  final JiraWorkspaceController ws;

  @override
  State<JiraNoticesPane> createState() => _JiraNoticesPaneState();
}

class _JiraNoticesPaneState extends State<JiraNoticesPane> {
  JiraNoticeFilter _filter = JiraNoticeFilter.all;

  @override
  void dispose() {
    widget.jira.looked();
    super.dispose();
  }

  void _open(JiraNotice n) {
    final j = widget.jira, ws = widget.ws;
    j.markOne(n.key);
    if (ws.site?.siteId != n.siteId) ws.setSite(n.siteId);
    ws.select(n.issueKey, commentId: n.commentId);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return ListenableBuilder(
      listenable: widget.jira,
      builder: (context, _) {
        final j = widget.jira;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
              // 좁은 창에서는 거르기·[모두 읽음]이 다음 줄로 내려간다.
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(L.jiraNavNotices, style: F.text(size: 15, weight: 620, color: p.fg)),
                      const SizedBox(width: 8),
                      Flexible(child: _NextCheck(jira: j)),
                    ],
                  ),
                  // 아주 좁으면(1024 창 + 사이드바) 줄이지 않고 살짝 작게 그린다.
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Segmented<JiraNoticeFilter>(
                      value: _filter,
                      keyPrefix: 'jira-notice-filter',
                      options: [
                        SegmentOption(JiraNoticeFilter.all, L.jiraNoticeAll, id: 'all'),
                        SegmentOption(JiraNoticeFilter.assigned, L.jiraNoticeAssigned, id: 'assigned'),
                        SegmentOption(JiraNoticeFilter.mentioned, L.jiraNoticeMentioned, id: 'mentioned'),
                      ],
                      onChanged: (f) => setState(() => _filter = f),
                    ),
                  ),
                  PwButton(
                    key: const ValueKey('jira-read-all'),
                    kind: ButtonKind.secondary,
                    label: L.jiraReadAll,
                    onPressed: j.unread > 0 ? j.markRead : null,
                  ),
                  Builder(
                    builder: (context) {
                      final shown = [
                        for (final n in jiraNoticeItems(j.notices, _filter, DateTime.now()).whereType<JiraNotice>()) n.key,
                      ];
                      return PwButton(
                        key: const ValueKey('jira-clear-all'),
                        kind: ButtonKind.secondary,
                        label: L.jiraClearAll,
                        onPressed: shown.isEmpty ? null : () => j.hideAll(shown),
                      );
                    },
                  ),
                ],
              ),
            ),
            Expanded(
              child: JiraNoticeFeed(
                notices: j.notices,
                filter: _filter,
                isUnread: j.isUnread,
                isNew: j.isNew,
                selectedKey: widget.ws.selectedKey,
                onOpen: _open,
                onRead: (n) => j.markOne(n.key),
                onHide: (n) => j.hide(n.key),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _NextCheck extends StatelessWidget {
  const _NextCheck({required this.jira});
  final JiraNotices jira;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final failing = jira.sites.where((s) => s.state == JiraSiteState.failing).firstOrNull;
    if (failing != null) {
      return Text(L.jiraFailing(failing.error ?? ''), maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12, color: p.bad));
    }
    final next = jira.sites.map((s) => s.nextCheckAt).nonNulls.fold<DateTime?>(null, (a, b) => a == null || b.isBefore(a) ? b : a);
    if (next == null) return const SizedBox.shrink();
    final t = next.toLocal();
    final hm = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    return Text(L.jiraNextCheck(hm), maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12, color: p.muted));
  }
}

/// 알림 목록 (날짜 묶음 + 줄). 보이는 줄만 그린다.
class JiraNoticeFeed extends StatelessWidget {
  const JiraNoticeFeed({
    super.key,
    required this.notices,
    required this.isUnread,
    required this.onOpen,
    required this.onRead,
    required this.onHide,
    this.isNew,
    this.filter = JiraNoticeFilter.all,
    this.selectedKey,
    this.now,
  });
  final List<JiraNotice> notices;
  final JiraNoticeFilter filter;
  final bool Function(JiraNotice) isUnread;

  /// 파란 줄을 붙일 새 알림. 없으면 안 읽은 것 모두.
  final bool Function(JiraNotice)? isNew;
  final String? selectedKey;
  final ValueChanged<JiraNotice> onOpen;
  final ValueChanged<JiraNotice> onRead;
  final ValueChanged<JiraNotice> onHide;
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final items = jiraNoticeItems(notices, filter, now ?? DateTime.now());
    if (items.isEmpty) {
      return Center(child: Text(L.jiraNoNotices, style: F.text(size: 13, color: p.muted)));
    }
    return ListView.builder(
      key: const ValueKey('jira-notice-feed'),
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final it = items[i];
        if (it is JiraDay) {
          return Padding(
            key: ValueKey('jira-day-${it.name}'),
            padding: const EdgeInsets.fromLTRB(2, 10, 2, 6),
            child: Text(switch (it) {
              JiraDay.today => L.jiraToday,
              JiraDay.yesterday => L.jiraYesterday,
              JiraDay.earlier => L.jiraEarlier,
            }, style: F.text(size: 11, color: p.faint)),
          );
        }
        final n = it as JiraNotice;
        return JiraNoticeRow(
          notice: n,
          unread: isUnread(n),
          fresh: (isNew ?? isUnread)(n),
          selected: n.issueKey == selectedKey,
          onOpen: () => onOpen(n),
          onRead: () => onRead(n),
          onHide: () => onHide(n),
        );
      },
    );
  }
}

/// 알림 한 줄: 종류 아이콘, 키, 제목, 상태, 누가 무엇을, 댓글 앞부분, 시각, 마우스를 올리면 [읽음] [숨기기].
class JiraNoticeRow extends StatefulWidget {
  const JiraNoticeRow({
    super.key,
    required this.notice,
    required this.unread,
    this.fresh,
    required this.selected,
    required this.onOpen,
    required this.onRead,
    required this.onHide,
  });
  final JiraNotice notice;
  final bool unread;

  /// 새 알림이면 왼쪽 파란 줄, 안 읽었지만 새것이 아니면 키 앞 작은 점. 없으면 [unread]와 같다.
  final bool? fresh;
  final bool selected;
  final VoidCallback onOpen;
  final VoidCallback onRead;
  final VoidCallback onHide;

  @override
  State<JiraNoticeRow> createState() => _JiraNoticeRowState();
}

class _JiraNoticeRowState extends State<JiraNoticeRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final n = widget.notice;
    final mention = n.kind == JiraNoticeKind.mentioned;
    final what = mention ? L.jiraMentionedBy(n.actor) : L.jiraAssignedBy(n.actor);
    final fresh = widget.fresh ?? widget.unread;
    final iconColor = mention ? p.hot : jiraBlue;
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        // [읽음] [숨기기]는 마우스를 올렸을 때 줄 오른쪽 아래에 겹쳐 그린다(좁은 칸에서 자리를 먹지 않게).
        child: Stack(
          children: [
            PwPressable(
          key: ValueKey('jira-notice-${n.key}'),
          onPressed: widget.onOpen,
          selected: widget.selected,
          semanticLabel: '${n.issueKey} ${n.summary}',
          color: p.surface2,
          borderColor: widget.selected ? jiraBlue : null,
          radius: 8,
          child: Container(
            key: fresh ? ValueKey('jira-notice-new-${n.key}') : null,
            padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border(left: BorderSide(color: fresh ? jiraBlue : const Color(0x00000000), width: 3)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 26,
                  height: 26,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: iconColor.withValues(alpha: 0.14), shape: BoxShape.circle),
                  child: Text(mention ? '@' : '↘', style: F.text(size: 12, weight: 700, color: iconColor)),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (widget.unread && !fresh) ...[
                            JiraUnreadDot(key: ValueKey('jira-notice-dot-${n.key}')),
                            const SizedBox(width: 6),
                          ],
                          Text(n.issueKey, style: F.code(size: 11.5, color: jiraBlue)),
                          const SizedBox(width: 8),
                          Flexible(
                            flex: 2,
                            child: Text(n.summary, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 13, color: p.fg)),
                          ),
                          if (n.status case final st?) ...[
                            const SizedBox(width: 8),
                            Flexible(child: JiraStatusPill(status: st)),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(what, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12, color: p.muted)),
                      if (n.excerpt case final ex? when ex.isNotEmpty)
                        Container(
                          margin: const EdgeInsets.only(top: 5),
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                          decoration: BoxDecoration(
                            color: p.bg,
                            borderRadius: BorderRadius.circular(6),
                            border: Border(left: BorderSide(color: p.hot, width: 2)),
                          ),
                          child: Text(ex, maxLines: 2, overflow: TextOverflow.ellipsis, style: F.text(size: 12, color: p.fg2)),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Text(jiraAgo(n.at), style: F.text(size: 11.5, color: p.faint)),
              ],
            ),
          ),
        ),
            if (_hover)
              Positioned(
                right: 8,
                bottom: 8,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.unread) ...[
                      _MiniButton(key: ValueKey('jira-notice-read-${n.key}'), label: L.jiraRead, onTap: widget.onRead),
                      const SizedBox(width: 4),
                    ],
                    _MiniButton(key: ValueKey('jira-notice-hide-${n.key}'), label: L.jiraHide, onTap: widget.onHide),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _MiniButton extends StatelessWidget {
  const _MiniButton({super.key, required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return PwPressable(
      onPressed: onTap,
      semanticLabel: label,
      color: p.surface,
      borderColor: p.lineStrong,
      radius: 5,
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      child: Text(label, style: F.text(size: 11, color: p.fg2)),
    );
  }
}
