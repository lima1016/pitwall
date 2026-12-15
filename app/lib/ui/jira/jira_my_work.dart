// 내 할 일 (M6.5-J3, spec 2026-12-02-jira-easy §3, 목업 ①): 진행 중 / 확인 필요 / 할 일.
// 넓으면 세 칸이 나란히(칸마다 따로 스크롤), 760px보다 좁으면 위에 탭 세 개. 카드를 누르면 오른쪽에 J2 상세.

import 'package:material_ui/material_ui.dart';

import '../../api/jira_types.dart';
import '../../i18n/strings.dart';
import '../../state/jira_my_work.dart';
import '../../state/jira_workspace.dart';
import '../../theme/tokens.dart';
import '../common.dart';
import '../dialog_kit.dart';
import 'jira_common.dart';
import 'jira_session_chip.dart';

/// 세 칸이 나란히 들어가는 가장 좁은 너비.
const myWorkColumnsMinWidth = 760.0;

String myWorkTitle(JiraMyWorkColumn c) => switch (c) {
  JiraMyWorkColumn.inProgress => L.jiraMwInProgress,
  JiraMyWorkColumn.waiting => L.jiraMwWaiting,
  JiraMyWorkColumn.next => L.jiraMwNext,
};

class JiraMyWorkPane extends StatefulWidget {
  const JiraMyWorkPane({super.key, required this.ws, required this.mw, this.onOpenTable, this.onStart, this.onRefresh});
  final JiraWorkspaceController ws;
  final JiraMyWorkController mw;

  /// [↻]. 없으면 세 칸을 그대로 다시 받는다. Jira 화면은 설정의 멈춤 상태를 다시 읽고 받는다.
  final VoidCallback? onRefresh;

  /// [표로 보기]: 그 칸의 제목과 JQL로 J2 목록을 연다.
  final void Function(String title, String jql)? onOpenTable;

  /// 세션이 없는 카드의 [시작] (J2 [worktree에서 시작]과 같다).
  final void Function(String key)? onStart;

  @override
  State<JiraMyWorkPane> createState() => _JiraMyWorkPaneState();
}

class _JiraMyWorkPaneState extends State<JiraMyWorkPane> {
  var _tab = JiraMyWorkColumn.inProgress;

  JiraMyWorkController get mw => widget.mw;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: mw,
    builder: (context, _) {
      final p = context.pal;
      final loading = JiraMyWorkColumn.values.any((c) => mw.column(c).loading);
      return JiraPaneLayout(
        head: Padding(
          padding: jiraHeadPadding,
          child: JiraHeadLine(
            children: [
              // 제목·설명을 한 칸에 묶는다. 따로 Flexible·Expanded면 폭을 반씩 나눠 ↻가 가운데로 간다.
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        L.jiraNavMyWork,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: jiraHeadTitleStyle(context),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        L.jiraMwDoneHidden,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: F.text(size: 12, color: p.muted),
                      ),
                    ),
                  ],
                ),
              ),
              PwIconButton(
                key: const ValueKey('jira-mywork-refresh'),
                icon: Icons.refresh,
                tooltip: L.jiraRefresh,
                onPressed: loading ? null : (widget.onRefresh ?? mw.refresh),
              ),
            ],
          ),
        ),
        body: LayoutBuilder(
          builder: (context, box) {
            if (box.maxWidth >= myWorkColumnsMinWidth) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final c in JiraMyWorkColumn.values) ...[
                      if (c != JiraMyWorkColumn.inProgress) const SizedBox(width: 10),
                      Expanded(child: _column(c)),
                    ],
                  ],
                ),
              );
            }
            return Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      for (final c in JiraMyWorkColumn.values)
                        Expanded(
                          child: _Tab(
                            id: c.name,
                            label: myWorkTitle(c),
                            count: _countText(c),
                            on: _tab == c,
                            onTap: () => setState(() => _tab = c),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Expanded(child: _column(_tab, header: false)),
                ],
              ),
            );
          },
        ),
      );
    },
  );

  String _countText(JiraMyWorkColumn c) {
    if (c == JiraMyWorkColumn.waiting) return '${mw.waitingCount}${mw.waitingMore ? '+' : ''}';
    final l = mw.column(c);
    return '${l.count}${l.more ? '+' : ''}';
  }

  Widget _column(JiraMyWorkColumn c, {bool header = true}) {
    final why = switch (c) {
      JiraMyWorkColumn.inProgress => L.jiraMwInProgressWhy,
      JiraMyWorkColumn.waiting => L.jiraMwWaitingWhy,
      JiraMyWorkColumn.next => mw.nextWithoutSprint ? L.jiraMwNextNoSprint : L.jiraMwNextWhy,
    };
    final jql = mw.jqlFor(c);
    final open = widget.onOpenTable;
    final List<_CardData> items = c == JiraMyWorkColumn.waiting
        ? [for (final w in mw.waiting) _CardData.waiting(w)]
        : [for (final r in mw.column(c).rows) _CardData.row(r)];
    return _Column(
      key: ValueKey('jira-mywork-${c.name}'),
      id: c.name,
      title: myWorkTitle(c),
      count: _countText(c),
      why: why,
      header: header,
      list: mw.column(c),
      items: items,
      selectedKey: widget.ws.selectedKey,
      onOpenTable: jql == null || open == null ? null : () => open(myWorkTitle(c), jql),
      onLoadMore: () => mw.loadMore(c),
      onRetry: () => mw.refresh(),
      onTapCard: (key) => widget.ws.select(key),
      onStart: widget.onStart,
    );
  }
}

/// 좁을 때의 탭 하나.
class _Tab extends StatelessWidget {
  const _Tab({required this.id, required this.label, required this.count, required this.on, required this.onTap});
  final String id;
  final String label;
  final String count;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return PwPressable(
      key: ValueKey('jira-mywork-tab-$id'),
      onPressed: onTap,
      selected: on,
      semanticLabel: '$label $count',
      color: on ? p.jiraAccent.withValues(alpha: 0.14) : const Color(0x00000000),
      radius: R.sm,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: F.text(size: 12, weight: on ? 590 : 400, color: on ? p.fg : p.muted),
            ),
          ),
          const SizedBox(width: 4),
          Text(count, style: F.text(size: 11, color: p.faint)),
        ],
      ),
    );
  }
}

/// 카드 한 장에 그릴 것: 이슈 줄 또는 알림(나를 기다림).
class _CardData {
  const _CardData({required this.key, required this.summary, this.row, this.status, this.issueType, this.sub});

  factory _CardData.row(JiraIssueRow r) => _CardData(key: r.key, summary: r.summary, row: r, status: r.status, issueType: r.issueType);

  factory _CardData.waiting(JiraWaitingItem w) {
    final n = w.notice;
    return _CardData(
      key: w.key,
      summary: w.summary,
      row: w.row,
      status: w.row?.status ?? n?.status,
      issueType: w.row?.issueType,
      sub: n == null
          ? null
          : [
              switch (n.kind) {
                JiraNoticeKind.assigned => L.jiraAssignedBy(n.actor),
                JiraNoticeKind.mentioned => L.jiraMentionedBy(n.actor),
              },
              if (n.at != null) jiraAgo(n.at),
            ].join(' · '),
    );
  }

  final String key;
  final String summary;
  final JiraIssueRow? row;
  final JiraStatus? status;
  final JiraNamed? issueType;

  /// 알림 글 ("누가 언제 멘션"). 없으면 우선순위·기한.
  final String? sub;
}

class _Column extends StatefulWidget {
  const _Column({
    super.key,
    required this.id,
    required this.title,
    required this.count,
    required this.why,
    required this.header,
    required this.list,
    required this.items,
    required this.selectedKey,
    required this.onOpenTable,
    required this.onLoadMore,
    required this.onRetry,
    required this.onTapCard,
    required this.onStart,
  });
  final String id;
  final String title;
  final String count;
  final String why;
  final bool header;
  final JiraMyWorkList list;
  final List<_CardData> items;
  final String? selectedKey;
  final VoidCallback? onOpenTable;
  final VoidCallback onLoadMore;
  final VoidCallback onRetry;
  final ValueChanged<String> onTapCard;
  final void Function(String key)? onStart;

  @override
  State<_Column> createState() => _ColumnState();
}

class _ColumnState extends State<_Column> {
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    final l = widget.list;
    if (_scroll.position.extentAfter < 120 && l.hasMore && !l.loadingMore && !l.loading) widget.onLoadMore();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final l = widget.list;
    final err = l.error;
    final start = widget.onStart;
    Widget body;
    if (l.loading && widget.items.isEmpty) {
      body = const Center(child: RunSpinner(size: 16));
    } else if (err != null && widget.items.isEmpty) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(jiraErrorText(err), textAlign: TextAlign.center, style: F.text(size: 12, color: p.bad)),
              const SizedBox(height: 8),
              PwButton(label: L.jiraRetry, kind: ButtonKind.secondary, onPressed: widget.onRetry),
            ],
          ),
        ),
      );
    } else if (widget.items.isEmpty) {
      body = Center(child: Text(L.jiraMwEmpty, style: F.text(size: 12, color: p.faint)));
    } else {
      final extra = l.hasMore || l.loadingMore ? 1 : 0;
      body = ListView.builder(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
        itemCount: widget.items.length + extra,
        itemBuilder: (context, i) {
          if (i >= widget.items.length) {
            return Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Center(
                child: l.loadingMore
                    ? const RunSpinner(size: 14)
                    : TextButton(
                        key: ValueKey('jira-mywork-more-${widget.id}'),
                        onPressed: widget.onLoadMore,
                        child: Text(L.jiraLoadMore, style: F.text(size: 12, color: p.jiraAccent)),
                      ),
              ),
            );
          }
          final d = widget.items[i];
          return _Card(
            data: d,
            selected: d.key == widget.selectedKey,
            onTap: () => widget.onTapCard(d.key),
            onStart: start == null ? null : () => start(d.key),
          );
        },
      );
    }
    return Container(
      decoration: BoxDecoration(
        color: p.petTheme ? null : p.panel,
        // 세 칸의 구분선이 캐릭터를 가로지르지 않도록 아래쪽은 풍경으로 이어진다.
        gradient: p.petTheme
            ? LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [p.panel, p.panel.withValues(alpha: .52), p.panel.withValues(alpha: 0)],
                stops: const [0, .38, .66],
              )
            : null,
        borderRadius: BorderRadius.circular(11),
        border: p.petTheme ? null : Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 6, 0),
            child: Row(
              children: [
                if (widget.header) ...[
                  Flexible(
                    child: Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: F.text(size: 13, weight: 620, color: p.fg),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(color: p.fill, borderRadius: BorderRadius.circular(9)),
                    child: Text(
                      widget.count,
                      key: ValueKey('jira-mywork-count-${widget.id}'),
                      style: F.text(size: 11, weight: 590, color: p.fg2),
                    ),
                  ),
                ],
                const Spacer(),
                if (widget.onOpenTable != null)
                  PwIconButton(
                    key: ValueKey('jira-mywork-table-${widget.id}'),
                    icon: Icons.table_rows_outlined,
                    tooltip: L.jiraOpenAsTable,
                    onPressed: widget.onOpenTable,
                  )
                else
                  const SizedBox(height: 23),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Text(widget.why, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 11.5, color: p.faint)),
          ),
          Expanded(child: body),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.data, required this.selected, required this.onTap, this.onStart});
  final _CardData data;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onStart;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final r = data.row;
    final now = DateTime.now();
    final overdue = r?.overdue(now) ?? false;
    final due = r?.due;
    final sub = data.sub ??
        [
          ?r?.priority?.name,
          if (due != null) L.jiraDue(due, due.difference(DateTime(now.year, now.month, now.day)).inDays),
        ].join(' · ');
    final status = data.status;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: PwPressable(
        key: ValueKey('jira-card-${data.key}'),
        onPressed: onTap,
        selected: selected,
        semanticLabel: '${data.key} ${data.summary}',
        color: p.surface,
        borderColor: selected ? p.jiraAccent : p.line,
        radius: 9,
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                JiraTypeSquare(type: data.issueType),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(data.key, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.code(size: 11, color: p.jiraAccent)),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Align(alignment: Alignment.centerRight, child: status == null ? null : JiraStatusPill(status: status)),
                ),
              ],
            ),
            const SizedBox(height: 3),
            Text(
              data.summary,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: F.text(size: 12.5, weight: 510, color: p.fg, height: 1.4),
            ),
            if (sub.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 11.5, color: overdue ? p.bad : p.faint)),
            ],
            const SizedBox(height: 5),
            JiraSessionChip(issueKey: data.key, onStart: onStart),
          ],
        ),
      ),
    );
  }
}
