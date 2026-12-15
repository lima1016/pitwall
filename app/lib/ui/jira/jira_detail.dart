// 오른쪽 상세 (spec §5.4·§5.5, 목업 A·C): 유형·키, 제목, [worktree에서 시작], [브라우저로 열기],
// 속성(상태 알약 → 전환 메뉴), 설명, 댓글(오래된 순), 댓글 쓰기. 브라우저는 버튼으로만 연다.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../api/jira_types.dart';
import '../../i18n/strings.dart';
import '../../state/jira_workspace.dart';
import '../../theme/tokens.dart';
import '../common.dart';
import '../jira_view.dart' show openInBrowser;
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
    // 상세를 그리면 닫기는 머리 줄에 있다. 아니면(안내·불러오는 중·오류) 오른쪽 위에 띄운다.
    var closeInHead = false;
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
            ? const RunSpinner(size: 18)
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
      closeInHead = true;
      final url = site?.browseUrl(d.row.key) ?? '';
      final shown = d.comments.length;
      final older = d.commentTotal - shown;
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 머리 줄은 스크롤하지 않는다. 닫기는 불러오는 중에 뜨는 닫기와 같은 자리(위·오른쪽 6).
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 6, 0),
            child: Row(
              children: [
                JiraTypeSquare(type: d.row.issueType),
                const SizedBox(width: 6),
                Text(d.row.key, style: F.code(size: 11.5, color: p.jiraAccent)),
                const SizedBox(width: 6),
                // 남는 폭은 종류 글자가 다 가진다. Flexible + Spacer면 폭을 반씩 나눠 아이콘이 가운데로 밀린다.
                Expanded(
                  child: Text(
                    d.row.issueType?.name ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: F.text(size: 11.5, color: p.faint),
                  ),
                ),
                PwIconButton(
                  key: const ValueKey('jira-open-browser'),
                  icon: Icons.open_in_new,
                  tooltip: L.jiraOpenBrowser,
                  onPressed: url.isEmpty ? null : () => openInBrowser(url),
                ),
                PwIconButton(
                  key: const ValueKey('jira-detail-close'),
                  icon: Icons.close,
                  tooltip: L.addClose,
                  onPressed: ws.closeDetail,
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              key: const ValueKey('jira-detail'),
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
              children: [
                SelectableText(d.row.summary, style: F.text(size: 15, weight: 620, color: p.fg, height: 1.35)),
                const SizedBox(height: 10),
                JiraSessionBanner(issueKey: d.row.key),
                _StatusRow(ws: ws, detail: d, url: url, onStartWorktree: onStartWorktree),
                const SizedBox(height: 14),
                _Props(ws: ws, detail: d),
                const SizedBox(height: 14),
                Container(height: 1, color: p.line),
                const SizedBox(height: 14),
                if (d.description.trim().isNotEmpty) ...[
                  JiraDescription(text: d.description),
                  if (d.description.length >= 4000)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(onPressed: () => openInBrowser(url), child: Text(L.jiraMoreInBrowser)),
                    ),
                  const SizedBox(height: 16),
                ],
                _CommentsHead(total: d.commentTotal),
                const SizedBox(height: 8),
                if (older > 0)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: InkWell(
                      onTap: () => openInBrowser(url),
                      child: Text(L.jiraOlderComments(older), style: F.text(size: 12, color: p.jiraAccent)),
                    ),
                  ),
                if (d.comments.isEmpty)
                  Text(L.jiraNoComments, style: F.text(size: 12, color: p.faint))
                else
                  _CommentTimeline(
                    comments: d.comments,
                    highlighted: (c) => c.mentionsMe || c.id == ws.highlightCommentId,
                  ),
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
      child: closeInHead
          ? body
          : Stack(
              children: [
                Positioned.fill(child: body),
                Positioned(
                  top: 6,
                  right: 6,
                  child: PwIconButton(
                    key: const ValueKey('jira-detail-close'),
                    icon: Icons.close,
                    tooltip: L.addClose,
                    onPressed: ws.closeDetail,
                  ),
                ),
              ],
            ),
    );
  }
}

/// 상태 알약(누르면 전환 메뉴) … [worktree에서 시작]. 전환 오류는 바로 아래.
class _StatusRow extends StatelessWidget {
  const _StatusRow({required this.ws, required this.detail, required this.url, required this.onStartWorktree});
  final JiraWorkspaceController ws;
  final JiraIssueDetail detail;
  final String url;
  final void Function(JiraIssueDetail detail)? onStartWorktree;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final err = ws.transitionError;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 한 줄에 안 들어가면 [worktree에서 시작]이 다음 줄로 내려간다.
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 6,
          children: [
            Builder(
              builder: (anchor) => JiraStatusPill(
                key: const ValueKey('jira-status-pill'),
                status: detail.row.status,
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
            if (onStartWorktree case final start?)
              PwButton(
                key: const ValueKey('jira-start-worktree'),
                icon: Icons.call_split,
                label: L.jiraStartWorktree,
                onPressed: () => start(detail),
              ),
          ],
        ),
        if (err != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              children: [
                Text(jiraErrorText(err), key: const ValueKey('jira-transition-error'), style: F.text(size: 11.5, color: p.bad)),
                if (err.kind == JiraErrorKind.needsScreen)
                  InkWell(
                    onTap: () => openInBrowser(url),
                    child: Text(L.jiraOpenBrowser, style: F.text(size: 11.5, color: p.jiraAccent)),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// 속성: 테두리 없는 2열. 칸마다 작은 회색 라벨 위, 값 아래. 값이 없는 칸은 빼고 앞으로 당긴다. 에픽은 한 줄 전체.
class _Props extends StatelessWidget {
  const _Props({required this.ws, required this.detail});
  final JiraWorkspaceController ws;
  final JiraIssueDetail detail;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final r = detail.row;
    final now = DateTime.now();
    Widget cell(String k, Widget v, {Key? key}) => Column(
      key: key,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(k, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 10.5, color: p.faint)),
        const SizedBox(height: 1),
        v,
      ],
    );
    Widget value(String s, {Color? color}) =>
        Text(s, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12.5, color: color ?? p.fg));
    final cells = <Widget>[
      cell(L.jiraPropAssignee, _AssigneeField(ws: ws, user: r.assignee)),
      if (r.reporter case final u?) cell(L.jiraPropReporter, value(u.name), key: const ValueKey('jira-prop-reporter')),
      if (r.priority != null)
        cell(L.jiraPropPriority, JiraPriority(priority: r.priority, withName: true), key: const ValueKey('jira-prop-priority')),
      if (r.due case final due?)
        cell(
          L.jiraPropDue,
          value(
            L.jiraDue(due, due.difference(DateTime(now.year, now.month, now.day)).inDays),
            color: r.overdue(now) ? p.bad : null,
          ),
          key: const ValueKey('jira-prop-due'),
        ),
    ];
    final epic = detail.parent;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < cells.length; i += 2) ...[
          if (i > 0) const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: cells[i]),
              const SizedBox(width: 14),
              Expanded(child: i + 1 < cells.length ? cells[i + 1] : const SizedBox.shrink()),
            ],
          ),
        ],
        if (epic != null) ...[
          const SizedBox(height: 10),
          cell(
            L.jiraPropEpic,
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: epic.key, style: F.code(size: 11.5, color: p.jiraAccent)),
                  TextSpan(text: ' ${epic.summary}', style: F.text(size: 12.5, color: p.fg)),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            key: const ValueKey('jira-prop-epic'),
          ),
        ],
        if (ws.assignError case final e?)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              switch (e.kind) {
                JiraErrorKind.unauthorized => L.jiraAssignNoPerm,
                JiraErrorKind.unknownResult => L.jiraAssignUnknown,
                _ => jiraErrorText(e),
              },
              key: const ValueKey('jira-assign-error'),
              style: F.text(size: 11.5, color: p.bad),
            ),
          ),
      ],
    );
  }
}

/// 담당자 칸 (J3, spec 2026-12-02-jira-easy §8). 누르면 사람 고르기, 고르면 확인 없이 한 번 보낸다.
/// 보내는 동안 잠그고 진행 표시.
class _AssigneeField extends StatelessWidget {
  const _AssigneeField({required this.ws, required this.user});
  final JiraWorkspaceController ws;
  final JiraUser? user;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final busy = ws.assigning;
    final value = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            user?.name ?? L.jiraUnassigned,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: F.text(size: 12.5, color: user == null ? p.faint : p.fg),
          ),
        ),
        const SizedBox(width: 3),
        if (busy)
          const RunSpinner(key: ValueKey('jira-assign-busy'), size: 10)
        else
          Icon(Icons.arrow_drop_down, size: 15, color: p.faint),
      ],
    );
    return Builder(
      builder: (anchor) => Tooltip(
        message: L.jiraAssignChange,
        child: MouseRegion(
          cursor: busy ? SystemMouseCursors.basic : SystemMouseCursors.click,
          child: GestureDetector(
            key: const ValueKey('jira-assignee'),
            behavior: HitTestBehavior.opaque,
            onTap: busy
                ? null
                : () async {
                    final picked = await showJiraPopup<JiraUser>(anchor, width: 240, builder: (_) => JiraAssigneePicker(ws: ws));
                    if (picked != null) await ws.assign(picked);
                  },
            child: value,
          ),
        ),
      ),
    );
  }
}

/// 담당자 고르기 창: 검색칸 + 최대 10명. 열 때 빈 글자로 한 번 묻고, 칠 때마다 300ms 뒤 한 번. 늦은 응답은 버린다.
class JiraAssigneePicker extends StatefulWidget {
  const JiraAssigneePicker({super.key, required this.ws, this.debounce = const Duration(milliseconds: 300)});
  final JiraWorkspaceController ws;
  final Duration debounce;

  @override
  State<JiraAssigneePicker> createState() => _JiraAssigneePickerState();
}

class _JiraAssigneePickerState extends State<JiraAssigneePicker> {
  Timer? _timer;
  List<JiraUser> _found = const [];
  bool _loading = true;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    _search('', first: true);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _changed(String q) {
    _timer?.cancel();
    _timer = Timer(widget.debounce, () => _search(q));
  }

  Future<void> _search(String q, {bool first = false}) async {
    final gen = ++_gen;
    if (!first) setState(() => _loading = true);
    final list = await widget.ws.searchAssignable(q);
    if (!mounted || gen != _gen) return;
    setState(() {
      _found = list;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 5),
          child: SizedBox(
            height: 28,
            child: TextField(
              key: const ValueKey('jira-assign-search'),
              autofocus: true,
              onChanged: _changed,
              style: F.text(size: 12, color: p.fg),
              cursorColor: p.accent,
              decoration: InputDecoration(
                isDense: true,
                hintText: L.jiraAssignSearch,
                hintStyle: F.text(size: 12, color: p.faint),
                prefixIcon: Icon(Icons.search, size: 14, color: p.faint),
                prefixIconConstraints: const BoxConstraints(minWidth: 26),
                contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(5), borderSide: BorderSide(color: p.line)),
                focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(5), borderSide: BorderSide(color: p.accent)),
              ),
            ),
          ),
        ),
        if (_loading && _found.isEmpty)
          const Padding(
            padding: EdgeInsets.all(8),
            child: Center(child: RunSpinner(size: 14)),
          )
        else if (_found.isEmpty)
          Padding(
            padding: const EdgeInsets.all(6),
            child: Text(L.jiraAssignNone, style: F.text(size: 12, color: p.faint)),
          )
        else
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final u in _found)
                  JiraPopupRow(
                    key: ValueKey('jira-assign-${u.id}'),
                    label: u.name,
                    leading: Container(
                      width: 18,
                      height: 18,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(color: p.surface2, shape: BoxShape.circle, border: Border.all(color: p.line)),
                      child: Text(u.initial, style: F.text(size: 10, color: p.fg2)),
                    ),
                    onTap: () => Navigator.of(context).pop(u),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// 설명: 표면색 둥근 상자. `## `로 시작하는 줄은 굵은 제목, `• `·`- `로 시작하는 줄은 글머리 줄, 빈 줄은 틈.
class JiraDescription extends StatelessWidget {
  const JiraDescription({super.key, required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final body = F.text(size: 12.5, color: p.fg2, height: 1.6);
    final children = <Widget>[];
    var gap = false;
    for (final raw in text.trim().split('\n')) {
      final line = raw.trimRight();
      if (line.trim().isEmpty) {
        gap = true;
        continue;
      }
      if (children.isNotEmpty && gap) children.add(const SizedBox(height: 6));
      gap = false;
      if (line.startsWith('## ')) {
        children.add(Text(line.substring(3), style: F.text(size: 12.5, weight: 650, color: p.fg, height: 1.6)));
      } else if (line.startsWith('• ') || line.startsWith('- ')) {
        children.add(
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: 14, child: Text('•', style: body)),
              Expanded(child: Text(line.substring(2), style: body)),
            ],
          ),
        );
      } else {
        children.add(Text(line, style: body));
      }
    }
    return Container(
      key: const ValueKey('jira-description'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: p.line),
      ),
      child: SelectionArea(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
      ),
    );
  }
}

/// "댓글 N": 글은 muted, 수는 faint.
class _CommentsHead extends StatelessWidget {
  const _CommentsHead({required this.total});
  final int total;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final full = L.jiraComments(total);
    final n = '$total';
    final label = full.endsWith(n) ? full.substring(0, full.length - n.length).trimRight() : full;
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: label, style: F.text(size: 11.5, weight: 600, color: p.muted)),
          if (label != full) TextSpan(text: ' $n', style: F.text(size: 11.5, weight: 500, color: p.faint)),
        ],
      ),
    );
  }
}

/// 댓글 시간선: 왼쪽 세로 선 하나, 댓글마다 선 위의 작은 점. 나를 부른(강조한) 댓글은 파란 점 + 옅은 파란 바탕.
class _CommentTimeline extends StatelessWidget {
  const _CommentTimeline({required this.comments, required this.highlighted});
  final List<JiraComment> comments;
  final bool Function(JiraComment c) highlighted;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Stack(
      children: [
        Positioned(left: 3, top: 7, bottom: 7, child: Container(width: 1, color: p.line)),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [for (final c in comments) _CommentItem(comment: c, highlight: highlighted(c))],
        ),
      ],
    );
  }
}

class _CommentItem extends StatelessWidget {
  const _CommentItem({required this.comment, required this.highlight});
  final JiraComment comment;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final text = SelectableText(comment.text, style: F.text(size: 12, color: p.fg, height: 1.5));
    return Padding(
      key: ValueKey('jira-comment-${comment.id}${highlight ? '-hl' : ''}'),
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: highlight ? p.jiraAccent : p.surface,
                border: Border.all(color: highlight ? p.jiraAccent : p.faint),
              ),
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: comment.author.name, style: F.text(size: 11.5, weight: 600, color: p.fg)),
                      if (comment.created != null) TextSpan(text: ' · ${jiraAgo(comment.created)}'),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 11.5, color: p.faint),
                ),
                const SizedBox(height: 2),
                if (highlight)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                    decoration: BoxDecoration(
                      color: p.jiraAccent.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: text,
                  )
                else
                  text,
              ],
            ),
          ),
        ],
      ),
    );
  }
}
