// 오른쪽 상세 (spec §5.4·§5.5, 목업 A·C): 유형·키, 제목, [worktree에서 시작], [브라우저로 열기],
// 속성(상태 알약 → 전환 메뉴), 설명, 댓글(오래된 순), 댓글 쓰기. 브라우저는 버튼으로만 연다.

import 'package:material_ui/material_ui.dart';

import '../../api/jira_types.dart';
import '../../i18n/strings.dart';
import '../../state/jira_workspace.dart';
import '../../theme/tokens.dart';
import '../common.dart';
import '../jira_view.dart' show jiraBlue, openInBrowser;
import 'jira_comment_box.dart';
import 'jira_common.dart';
import 'jira_session_chip.dart';

class JiraDetailPane extends StatelessWidget {
  const JiraDetailPane({super.key, required this.ws, this.onStartWorktree});
  final JiraWorkspaceController ws;

  /// [worktree에서 시작]. 없으면(테스트) 버튼이 없다.
  final void Function(JiraIssueDetail detail)? onStartWorktree;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final d = ws.detail;
    final site = ws.site;
    Widget body;
    if (ws.selectedKey == null) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(S.s4),
          child: Text(L.jiraSelectIssue, textAlign: TextAlign.center, style: F.text(size: 12.5, color: p.faint)),
        ),
      );
    } else if (d == null) {
      final err = ws.detailError;
      body = Center(
        child: err == null
            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(jiraErrorText(err), textAlign: TextAlign.center, style: F.text(size: 12.5, color: p.bad)),
                  const SizedBox(height: 8),
                  PwButton(label: L.jiraRetry, kind: ButtonKind.secondary, onPressed: ws.reloadDetail),
                ],
              ),
      );
    } else {
      final url = site?.browseUrl(d.row.key) ?? '';
      final shown = d.comments.length;
      final older = d.commentTotal - shown;
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ListView(
              key: const ValueKey('jira-detail'),
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
              children: [
                Row(
                  children: [
                    JiraTypeSquare(type: d.row.issueType),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        [d.row.key, ?d.row.issueType?.name].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: F.code(size: 11.5, color: jiraBlue),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                SelectableText(d.row.summary, style: F.text(size: 15, weight: 620, color: p.fg, height: 1.35)),
                const SizedBox(height: 10),
                JiraSessionBanner(issueKey: d.row.key),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (onStartWorktree != null)
                      PwButton(
                        key: const ValueKey('jira-start-worktree'),
                        icon: Icons.call_split,
                        label: L.jiraStartWorktree,
                        onPressed: () => onStartWorktree!(d),
                      ),
                    PwButton(
                      key: const ValueKey('jira-open-browser'),
                      kind: ButtonKind.secondary,
                      label: L.jiraOpenBrowser,
                      icon: Icons.open_in_new,
                      onPressed: url.isEmpty ? null : () => openInBrowser(url),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                _Props(ws: ws, detail: d, url: url),
                if (d.description.trim().isNotEmpty) ...[
                  const SizedBox(height: 4),
                  SelectableText(d.description, style: F.text(size: 12.5, color: p.fg2, height: 1.55)),
                  if (d.description.length >= 4000)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(onPressed: () => openInBrowser(url), child: Text(L.jiraMoreInBrowser)),
                    ),
                ],
                const SizedBox(height: 14),
                Text(L.jiraComments(d.commentTotal), style: F.text(size: 11, color: p.faint)),
                const SizedBox(height: 6),
                if (older > 0)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: InkWell(
                      onTap: () => openInBrowser(url),
                      child: Text(L.jiraOlderComments(older), style: F.text(size: 12, color: jiraBlue)),
                    ),
                  ),
                if (d.comments.isEmpty) Text(L.jiraNoComments, style: F.text(size: 12, color: p.faint)),
                for (final c in d.comments)
                  _CommentCard(comment: c, highlight: c.mentionsMe || c.id == ws.highlightCommentId),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: p.line))),
            child: JiraCommentBox(key: ValueKey('jira-comment-box-${d.row.key}'), ws: ws),
          ),
        ],
      );
    }
    return Container(
      decoration: BoxDecoration(color: p.panel, border: Border(left: BorderSide(color: p.line))),
      child: body,
    );
  }
}

class _Props extends StatelessWidget {
  const _Props({required this.ws, required this.detail, required this.url});
  final JiraWorkspaceController ws;
  final JiraIssueDetail detail;
  final String url;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final r = detail.row;
    final now = DateTime.now();
    Widget kv(String k, Widget v) => Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 70, child: Text(k, style: F.text(size: 12, color: p.faint))),
          Expanded(child: Align(alignment: Alignment.centerLeft, child: v)),
        ],
      ),
    );
    final err = ws.transitionError;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        kv(
          L.jiraPropStatus,
          Builder(
            builder: (anchor) => JiraStatusPill(
              key: const ValueKey('jira-status-pill'),
              status: r.status,
              busy: ws.transitioning || ws.transitionsLoading,
              onTap: () async {
                await ws.loadTransitions();
                final list = ws.transitions;
                if (list == null || !anchor.mounted) return;
                final picked = await showJiraPopup<JiraTransition>(
                  anchor,
                  width: 240,
                  builder: (ctx) => Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (list.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(6),
                          child: Text(L.jiraNoTransitions, style: F.text(size: 12, color: p.faint)),
                        ),
                      for (final t in list)
                        JiraPopupRow(
                          key: ValueKey('jira-transition-${t.id}'),
                          label: t.name,
                          trailing: JiraStatusPill(status: t.to),
                          onTap: () => Navigator.of(ctx).pop(t),
                        ),
                    ],
                  ),
                );
                if (picked != null) await ws.transition(picked);
              },
            ),
          ),
        ),
        if (err != null)
          Padding(
            padding: const EdgeInsets.only(left: 70, bottom: 6),
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              children: [
                Text(jiraErrorText(err), key: const ValueKey('jira-transition-error'), style: F.text(size: 11.5, color: p.bad)),
                if (err.kind == JiraErrorKind.needsScreen)
                  InkWell(
                    onTap: () => openInBrowser(url),
                    child: Text(L.jiraOpenBrowser, style: F.text(size: 11.5, color: jiraBlue)),
                  ),
              ],
            ),
          ),
        kv(L.jiraPropAssignee, JiraPerson(user: r.assignee)),
        kv(L.jiraPropReporter, JiraPerson(user: r.reporter)),
        if (r.priority != null) kv(L.jiraPropPriority, JiraPriority(priority: r.priority, withName: true)),
        if (detail.parent case final par?)
          kv(L.jiraPropEpic, Text('${par.key} ${par.summary}', maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12, color: p.fg2))),
        if (r.due case final due?)
          kv(
            L.jiraPropDue,
            Text(
              L.jiraDue(due, due.difference(DateTime(now.year, now.month, now.day)).inDays),
              style: F.text(size: 12, color: r.overdue(now) ? p.bad : p.fg2),
            ),
          ),
        const SizedBox(height: 8),
      ],
    );
  }
}

class _CommentCard extends StatelessWidget {
  const _CommentCard({required this.comment, required this.highlight});
  final JiraComment comment;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      key: ValueKey('jira-comment-${comment.id}${highlight ? '-hl' : ''}'),
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: p.surface2,
        borderRadius: BorderRadius.circular(7),
        border: Border(left: BorderSide(color: highlight ? jiraBlue : const Color(0x00000000), width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [comment.author.name, if (comment.created != null) jiraAgo(comment.created)].join(' · '),
            style: F.text(size: 11.5, color: p.muted),
          ),
          const SizedBox(height: 3),
          SelectableText(comment.text, style: F.text(size: 12, color: p.fg, height: 1.45)),
        ],
      ),
    );
  }
}
