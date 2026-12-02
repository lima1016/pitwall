// 세션 크게 보기 오른쪽 [Jira] 탭 (spec §5.8, 목업 D): 이 세션의 이슈 카드 + 안 읽은 알림 3 + 내 담당 진행 중 5.
// 탭이 펼쳐질 때(이 위젯이 만들어질 때)와 세션 브랜치가 바뀔 때 한 번씩만 받는다. 주기적으로 묻지 않는다.
// 데이터는 API·알림·브랜치만 받는다(BoardController에 기대지 않는다). 누르면 [onOpen]으로 큰 화면을 연다.

import 'package:material_ui/material_ui.dart';

import '../../api/jira_types.dart';
import '../../i18n/strings.dart';
import '../../state/jira_notices.dart';
import '../../theme/tokens.dart';
import '../dialog_kit.dart' show PwPressable;
import '../jira_view.dart' show jiraBlue;
import 'jira_common.dart';

/// 세션 브랜치 `issue-<KEY>-…`의 이슈 키. 맞지 않으면 null.
String? issueKeyFromBranch(String? branch) =>
    branch == null ? null : RegExp(r'^issue-([A-Z][A-Z0-9_]*-[0-9]+)').firstMatch(branch)?.group(1);

/// "내 담당 · 진행 중" JQL.
const jiraMyInProgressJql = 'assignee = currentUser() AND statusCategory = "In Progress" ORDER BY updated DESC';

class JiraSessionTab extends StatefulWidget {
  const JiraSessionTab({super.key, required this.api, required this.jira, required this.branch, required this.onOpen});
  final JiraWorkspaceApi? api;
  final JiraNotices jira;
  final String? branch;

  /// 큰 화면을 그 이슈(또는 목록)로 연다.
  final ValueChanged<JiraOpenRequest> onOpen;

  @override
  State<JiraSessionTab> createState() => _JiraSessionTabState();
}

class _JiraSessionTabState extends State<JiraSessionTab> {
  JiraSite? _site;
  JiraIssueDetail? _issue;
  List<JiraIssueRow> _mine = const [];
  bool _loading = false;
  bool _failed = false;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(JiraSessionTab old) {
    super.didUpdateWidget(old);
    if (old.branch != widget.branch || old.api != widget.api) _load();
  }

  Future<void> _load() async {
    final api = widget.api;
    final gen = ++_gen;
    final key = issueKeyFromBranch(widget.branch);
    setState(() {
      _loading = true;
      _failed = false;
      _issue = null;
    });
    if (api == null) {
      setState(() => _loading = false);
      return;
    }
    try {
      final sites = await api.jiraSites();
      if (!mounted || gen != _gen) return;
      var site = sites.firstOrNull;
      if (key != null && sites.length > 1) {
        // 사이트가 여럿이면 값 목록(서버 캐시)의 프로젝트 키로 찾는다. 못 찾으면 첫 사이트.
        final project = key.substring(0, key.lastIndexOf('-'));
        for (final s in sites) {
          final f = await api.jiraFields(s.siteId);
          if (f.projects.any((p) => p.key == project)) {
            site = s;
            break;
          }
        }
      }
      if (!mounted || gen != _gen || site == null) {
        if (mounted && gen == _gen) setState(() => _loading = false);
        return;
      }
      final s = site;
      final results = await Future.wait<Object?>([
        if (key != null) api.jiraIssue(s.siteId, key).then<Object?>((d) => d, onError: (Object _) => null) else Future.value(),
        api.jiraSearch(s.siteId, jiraMyInProgressJql, max: 5).then<Object?>((p) => p, onError: (Object _) => null),
      ]);
      if (!mounted || gen != _gen) return;
      setState(() {
        _site = s;
        _issue = results[0] as JiraIssueDetail?;
        final page = results[1] as JiraSearchPage?;
        _mine = page?.issues.take(5).toList() ?? const [];
        _failed = page == null;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _failed = true;
        _loading = false;
      });
    }
  }

  void _openIssue(String key) => widget.onOpen(JiraOpenRequest(siteId: _site?.siteId, issueKey: key));

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final key = issueKeyFromBranch(widget.branch);
    return ListView(
      key: const ValueKey('jira-session-tab'),
      padding: const EdgeInsets.all(10),
      children: [
        if (key != null) ...[
          _Tag(L.jiraThisIssue),
          _IssueCard(issueKey: key, detail: _issue, loading: _loading, onTap: () => _openIssue(key)),
        ],
        ListenableBuilder(
          listenable: widget.jira,
          builder: (context, _) {
            final unread = widget.jira.notices.where(widget.jira.isUnread).take(3).toList();
            if (unread.isEmpty) return const SizedBox.shrink();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Tag(L.jiraUnreadN(widget.jira.unread)),
                for (final n in unread)
                  _Mini(
                    id: 'notice-${n.key}',
                    issueKey: n.issueKey,
                    title: n.summary,
                    sub: [
                      n.kind == JiraNoticeKind.mentioned ? L.jiraMentionedBy(n.actor) : L.jiraAssignedBy(n.actor),
                      if (n.at != null) jiraAgo(n.at),
                    ].join(' · '),
                    unread: true,
                    onTap: () {
                      widget.jira.markOne(n.key);
                      widget.onOpen(JiraOpenRequest(siteId: n.siteId, issueKey: n.issueKey, commentId: n.commentId, notices: true));
                    },
                  ),
              ],
            );
          },
        ),
        _Tag(L.jiraMyInProgress),
        if (_loading && _mine.isEmpty)
          const Padding(
            padding: EdgeInsets.all(8),
            child: Center(child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))),
          )
        else if (_failed)
          Padding(
            padding: const EdgeInsets.all(6),
            child: Text(L.jiraNoSite, style: F.text(size: 12, color: p.faint)),
          )
        else if (_mine.isEmpty)
          Padding(
            padding: const EdgeInsets.all(6),
            child: Text(L.jiraEmpty, style: F.text(size: 12, color: p.faint)),
          )
        else
          for (final r in _mine)
            _Mini(id: 'mine-${r.key}', issueKey: r.key, title: r.summary, status: r.status, onTap: () => _openIssue(r.key)),
        const SizedBox(height: 4),
        PwPressable(
          key: const ValueKey('jira-see-all'),
          onPressed: () => widget.onOpen(JiraOpenRequest(siteId: _site?.siteId)),
          semanticLabel: L.jiraSeeAll,
          radius: 6,
          padding: const EdgeInsets.all(6),
          child: Center(child: Text(L.jiraSeeAll, style: F.text(size: 12, color: jiraBlue))),
        ),
      ],
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 10, 2, 5),
    child: Text(
      text.toUpperCase(),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: F.text(size: 10.5, color: context.pal.faint).copyWith(letterSpacing: 0.4),
    ),
  );
}

class _IssueCard extends StatelessWidget {
  const _IssueCard({required this.issueKey, required this.detail, required this.loading, required this.onTap});
  final String issueKey;
  final JiraIssueDetail? detail;
  final bool loading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final d = detail;
    final now = DateTime.now();
    final due = d?.row.due;
    final days = due?.difference(DateTime(now.year, now.month, now.day)).inDays;
    final last = d?.comments.lastOrNull;
    return PwPressable(
      key: const ValueKey('jira-session-issue'),
      onPressed: onTap,
      semanticLabel: issueKey,
      color: jiraBlue.withValues(alpha: 0.10),
      borderColor: jiraBlue,
      radius: 8,
      padding: const EdgeInsets.all(9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(issueKey, style: F.code(size: 11.5, color: jiraBlue)),
              const SizedBox(width: 6),
              if (d != null) Flexible(child: JiraStatusPill(status: d.row.status)) else const Spacer(),
              if (d != null) const Spacer(),
              if (days != null)
                Text(
                  days >= 0 ? 'D-$days' : 'D+${-days}',
                  style: F.text(size: 11, color: days <= 3 ? p.bad : p.muted),
                ),
            ],
          ),
          const SizedBox(height: 4),
          if (d != null) ...[
            Text(d.row.summary, maxLines: 2, overflow: TextOverflow.ellipsis, style: F.text(size: 12, color: p.fg)),
            if (last != null) ...[
              const SizedBox(height: 4),
              Text(
                L.jiraCommentsLine(d.commentTotal, last.author.name, jiraAgo(last.created)),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: F.text(size: 11.5, color: p.muted),
              ),
            ],
          ] else if (loading)
            const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.5))
          else
            Text(L.jiraErrNotFound, style: F.text(size: 11.5, color: p.faint)),
        ],
      ),
    );
  }
}

class _Mini extends StatelessWidget {
  const _Mini({required this.id, required this.issueKey, required this.title, required this.onTap, this.sub, this.status, this.unread = false});
  final String id;
  final String issueKey;
  final String title;
  final String? sub;
  final JiraStatus? status;
  final bool unread;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: PwPressable(
        key: ValueKey('jira-mini-$id'),
        onPressed: onTap,
        semanticLabel: '$issueKey $title',
        color: p.surface2,
        radius: 7,
        child: Container(
          padding: const EdgeInsets.fromLTRB(8, 7, 8, 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(7),
            border: Border(left: BorderSide(color: unread ? jiraBlue : const Color(0x00000000), width: 3)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(issueKey, style: F.code(size: 11, color: jiraBlue)),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12, color: p.fg)),
                  ),
                  if (status case final st?) ...[
                    const SizedBox(width: 6),
                    ConstrainedBox(constraints: const BoxConstraints(maxWidth: 90), child: JiraStatusPill(status: st)),
                  ],
                ],
              ),
              if (sub case final s? when s.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(s, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 11.5, color: p.muted)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
