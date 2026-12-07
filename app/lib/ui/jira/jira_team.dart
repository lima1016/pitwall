// 팀 현황 (M6.5-J3, spec 2026-12-02-jira-easy §7, 목업 ③④, PM·PL): 범위 머리, 숫자 칸, 팀원별 진행,
// 먼저 챙길 이슈, 팀원 요약(오른쪽), 보드 고르기. 숫자는 서버가 센다. 고를 때와 ↻를 누를 때만 묻는다.
// 숫자 칸·팀원 요약의 [목록으로 보기]는 범위 JQL(`scope.jql`)에 조건을 붙여 J2 목록을 연다 ([돌아가기]로 돌아온다).

import 'package:material_ui/material_ui.dart';

import '../../api/jira_types.dart';
import '../../i18n/strings.dart';
import '../../state/jira_team.dart';
import '../../theme/tokens.dart';
import '../common.dart';
import '../dialog_kit.dart';
import '../jira_view.dart' show jiraBlue;
import 'jira_common.dart';
import 'jira_filters.dart' show categoryLabel;

/// 고른 보드의 이름. 보드 목록을 아직 받지 않았으면 `#id`.
String teamBoardName(JiraTeamController team, int id) =>
    team.boards.where((b) => b.id == id).firstOrNull?.name ?? '#$id';

/// 범위 한 줄: 스프린트 이름·기간·남은 날, 또는 칸반 "열린 이슈 + 최근 2주 완료".
String teamScopeLine(JiraTeamScope s, {DateTime? now}) {
  if (s.kind == JiraTeamScopeKind.boardFilter) return [if (s.name.isNotEmpty) s.name, L.jiraTeamBoardFilter].join(' · ');
  final start = s.start, end = s.end;
  final today = now ?? DateTime.now();
  return [
    s.name,
    if (start != null && end != null) L.jiraTeamDates(start.toLocal(), end.toLocal()),
    if (end != null)
      L.jiraTeamDaysLeft(
        DateTime(end.toLocal().year, end.toLocal().month, end.toLocal().day)
            .difference(DateTime(today.year, today.month, today.day))
            .inDays,
      ),
  ].join(' · ');
}

class JiraTeamPane extends StatelessWidget {
  const JiraTeamPane({
    super.key,
    required this.team,
    required this.onPerson,
    required this.onIssue,
    this.onTile,
    this.selectedPerson,
    this.onRefresh,
  });
  final JiraTeamController team;

  /// [↻]·[다시 시도]. 없으면 그대로 다시 센다. Jira 화면은 설정의 멈춤 상태를 다시 읽고 센다.
  final VoidCallback? onRefresh;
  final ValueChanged<JiraTeamPerson> onPerson;
  final ValueChanged<String> onIssue;

  /// 숫자 칸(`stalled`·`overdue`·`unassigned`·`stale`)을 눌렀을 때. null이면 누를 수 없다.
  final void Function(String id, String label)? onTile;

  /// 오른쪽에 요약을 보이는 팀원 id.
  final String? selectedPerson;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: team,
    builder: (context, _) {
      final p = context.pal;
      final id = team.boardId;
      final t = team.team;
      return JiraPaneLayout(
        divider: true,
        head: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
          child: Row(
            children: [
              const Icon(Icons.groups_outlined, size: 16, color: jiraBlue),
              const SizedBox(width: 6),
              // 제목·범위를 한 칸에 묶는다. 따로 Flexible·Expanded면 폭을 반씩 나눠 ↻가 가운데로 간다.
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        id == null ? L.jiraNavTeam : teamBoardName(team, id),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: F.text(size: 15, weight: 620, color: p.fg),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        t == null ? '' : teamScopeLine(t.scope),
                        key: const ValueKey('jira-team-scope'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: F.text(size: 12, color: p.muted),
                      ),
                    ),
                  ],
                ),
              ),
              PwIconButton(
                key: const ValueKey('jira-team-refresh'),
                icon: Icons.refresh,
                tooltip: L.jiraRefresh,
                onPressed: id == null || team.state == JiraTeamState.loading ? null : (onRefresh ?? team.refresh),
              ),
            ],
          ),
        ),
        body: _body(context, p, t),
      );
    },
  );

  Widget _body(BuildContext context, Palette p, JiraTeam? t) {
    Widget message(String key, String text, {Color? color, bool retry = false}) => Center(
      child: Padding(
        padding: const EdgeInsets.all(S.s4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(text, key: ValueKey(key), textAlign: TextAlign.center, style: F.text(size: 13, color: color ?? p.muted)),
            if (retry) ...[
              const SizedBox(height: 10),
              PwButton(label: L.jiraRetry, kind: ButtonKind.secondary, onPressed: onRefresh ?? team.refresh),
            ],
          ],
        ),
      ),
    );
    switch (team.state) {
      case JiraTeamState.idle:
        return message('jira-team-idle', L.jiraTeamIdle);
      case JiraTeamState.loading:
        return const Center(
          key: ValueKey('jira-team-loading'),
          child: RunSpinner(size: 18),
        );
      case JiraTeamState.tooMany:
        return message('jira-team-too-many', L.jiraErrTooMany, color: p.hot);
      case JiraTeamState.noActiveSprint:
        return message('jira-team-no-sprint', L.jiraErrNoActiveSprint);
      case JiraTeamState.error:
        final err = team.error;
        return message('jira-team-error', err == null ? L.jiraErrOther('') : jiraErrorText(err), color: p.bad, retry: true);
      case JiraTeamState.loaded:
        if (t == null) return const SizedBox.shrink();
        return LayoutBuilder(
          builder: (context, box) {
            final wide = box.maxWidth >= 720;
            final people = _People(team: t, selected: selectedPerson, onTap: onPerson);
            final attention = _Attention(team: t, onTap: onIssue);
            return ListView(
              key: const ValueKey('jira-team'),
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              children: [
                _Kpis(team: t, width: box.maxWidth - 28, onTile: onTile),
                const SizedBox(height: 12),
                if (wide)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 5, child: people),
                      const SizedBox(width: 12),
                      Expanded(flex: 4, child: attention),
                    ],
                  )
                else ...[
                  people,
                  const SizedBox(height: 12),
                  attention,
                ],
                const SizedBox(height: 10),
                Text(L.jiraTeamCounted(t.total), style: F.text(size: 11.5, color: p.faint)),
              ],
            );
          },
        );
    }
  }
}

/// 진행 막대 (완료 · 진행 중 · 할 일).
class _Bar extends StatelessWidget {
  const _Bar({required this.done, required this.inProgress, required this.todo, this.height = 7});
  final int done;
  final int inProgress;
  final int todo;
  final double height;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return ClipRRect(
      borderRadius: BorderRadius.circular(height / 2),
      child: Container(
        height: height,
        color: p.fill,
        child: Row(
          children: [
            if (done > 0) Expanded(flex: done, child: ColoredBox(color: p.ok)),
            if (inProgress > 0) Expanded(flex: inProgress, child: ColoredBox(color: p.ready)),
            if (todo > 0) Expanded(flex: todo, child: ColoredBox(color: p.fillHover)),
          ],
        ),
      ),
    );
  }
}

/// 위 숫자 칸: 진행 막대 + 범례, 멈춘 이슈(조건이 있을 때만), 기한 지남, 담당자 없음, 오래 안 움직임.
class _Kpis extends StatelessWidget {
  const _Kpis({required this.team, required this.width, this.onTile});
  final JiraTeam team;
  final void Function(String id, String label)? onTile;
  final double width;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final c = team.counts;
    final total = c.todo + c.inProgress + c.done;
    Widget legend(Color color, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2))),
        const SizedBox(width: 4),
        Flexible(
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 11, color: p.faint)),
        ),
      ],
    );
    final progress = _Tile(
      id: 'progress',
      label: L.jiraTeamProgress,
      value: '${c.done}',
      unit: L.jiraTeamDoneOf(total),
      extra: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 8),
          _Bar(done: c.done, inProgress: c.inProgress, todo: c.todo),
          const SizedBox(height: 6),
          Wrap(
            spacing: 10,
            runSpacing: 2,
            children: [
              legend(p.ok, '${L.jiraCatDone} ${c.done}'),
              legend(p.ready, '${L.jiraCatProgress} ${c.inProgress}'),
              legend(p.fillHover, '${L.jiraCatTodo} ${c.todo}'),
            ],
          ),
        ],
      ),
    );
    final small = [
      if (team.stalledAvailable) _Tile(id: 'stalled', label: L.jiraQuickStalled, value: '${c.stalled}', color: p.bad, onTap: onTile),
      _Tile(id: 'overdue', label: L.jiraQuickOverdue, value: '${c.overdue}', color: p.hot, onTap: onTile),
      _Tile(id: 'unassigned', label: L.jiraQuickUnassigned, value: '${c.unassigned}', onTap: onTile),
      _Tile(id: 'stale', label: L.jiraQuickStale, value: '${c.stale}', onTap: onTile),
    ];
    if (width >= 720) {
      return IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(flex: 16, child: progress),
            for (final t in small) ...[const SizedBox(width: 8), Expanded(flex: 10, child: t)],
          ],
        ),
      );
    }
    final cols = width >= 360 ? 2 : 1;
    final w = (width - 8 * (cols - 1)) / cols;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        progress,
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [for (final t in small) SizedBox(width: w, child: t)],
        ),
      ],
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.id, required this.label, required this.value, this.unit, this.color, this.extra, this.onTap});
  final void Function(String id, String label)? onTap;
  final String id;
  final String label;
  final String value;
  final String? unit;
  final Color? color;
  final Widget? extra;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final tap = onTap;
    final box = Container(
      key: ValueKey('jira-kpi-$id'),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 11.5, weight: 510, color: p.faint)),
          const SizedBox(height: 2),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(value, style: F.text(size: 20, weight: 620, color: color ?? p.fg)),
              if (unit != null) ...[
                const SizedBox(width: 4),
                Flexible(
                  child: Text(unit!, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12, color: p.faint)),
                ),
              ],
            ],
          ),
          ?extra,
        ],
      ),
    );
    if (tap == null) return box;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => tap(id, label), child: box),
    );
  }
}

/// 흰 상자 + 머리줄 (목업 `.box`).
class _Box extends StatelessWidget {
  const _Box({required this.title, required this.sub, required this.children});
  final String title;
  final String sub;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
            child: Row(
              children: [
                Flexible(
                  child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12.5, weight: 620, color: p.fg)),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 11.5, color: p.faint)),
                ),
              ],
            ),
          ),
          ...children,
        ],
      ),
    );
  }
}

/// 이니셜 원.
class _Avatar extends StatelessWidget {
  const _Avatar({required this.user, this.size = 22});
  final JiraUser user;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: jiraBlue.withValues(alpha: 0.18), shape: BoxShape.circle),
      child: Text(user.initial, style: F.text(size: size * 0.46, weight: 620, color: p.fg)),
    );
  }
}

class _People extends StatelessWidget {
  const _People({required this.team, required this.selected, required this.onTap});
  final JiraTeam team;
  final String? selected;
  final ValueChanged<JiraTeamPerson> onTap;

  static const numW = 44.0;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final stalled = team.stalledAvailable;
    final most = team.people.fold<int>(0, (m, x) => x.total > m ? x.total : m);
    Widget num(int v, {bool bad = false}) => SizedBox(
      width: numW,
      child: Text(
        v == 0 ? '·' : '$v',
        textAlign: TextAlign.right,
        style: F.text(size: 12, weight: v > 0 && bad ? 620 : 400, color: v > 0 && bad ? p.bad : p.fg2),
      ),
    );
    Widget head(String t, {double? w}) {
      final text = Text(
        t,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: w == null ? TextAlign.left : TextAlign.right,
        style: F.text(size: 11, weight: 510, color: p.faint),
      );
      return w == null ? Expanded(child: text) : SizedBox(width: w, child: text);
    }

    return _Box(
      title: L.jiraTeamPeople,
      sub: L.jiraTeamPeopleSub,
      children: [
        if (team.people.isEmpty)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(L.jiraTeamNoPeople, style: F.text(size: 12, color: p.faint)),
          )
        else ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
            child: Row(
              children: [
                const SizedBox(width: 30),
                head(L.jiraTeamColName),
                const SizedBox(width: 8),
                head(L.jiraTeamColLoad),
                if (stalled) head(L.jiraTeamColStalled, w: numW),
                head(L.jiraQuickOverdue, w: numW),
              ],
            ),
          ),
          for (final x in team.people)
            PwPressable(
              key: ValueKey('jira-team-person-${x.user.id}'),
              onPressed: () => onTap(x),
              selected: x.user.id == selected,
              semanticLabel: x.user.name,
              color: x.user.id == selected ? jiraBlue.withValues(alpha: 0.14) : const Color(0x00000000),
              radius: 0,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  _Avatar(user: x.user),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(x.user.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12.5, color: p.fg)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FractionallySizedBox(
                        widthFactor: most == 0 ? 0 : (x.total / most).clamp(0.08, 1.0),
                        child: _Bar(done: x.done, inProgress: x.inProgress, todo: x.todo, height: 8),
                      ),
                    ),
                  ),
                  if (stalled) num(x.stalled, bad: true),
                  num(x.overdue, bad: true),
                ],
              ),
            ),
        ],
      ],
    );
  }
}

/// 먼저 챙길 이유 꼬리표의 글자와 색.
(String, Color, Color) attentionTag(BuildContext context, JiraAttention a) {
  final p = context.pal;
  final d = a.days ?? 0;
  return switch (a.reason) {
    JiraAttentionReason.flagged => (L.jiraTagFlagged, p.badBg, p.bad),
    JiraAttentionReason.stalledStatus => (L.jiraTagStalledStatus, p.badBg, p.bad),
    JiraAttentionReason.overdue => (L.jiraTagOverdue(d), p.hotBg, p.hot),
    JiraAttentionReason.unassigned => (L.jiraQuickUnassigned, jiraBlue.withValues(alpha: 0.14), jiraBlue),
    JiraAttentionReason.stale => (L.jiraTagStale(d), p.fill, p.fg2),
  };
}

class _Tag extends StatelessWidget {
  const _Tag({required this.text, required this.bg, required this.fg});
  final String text;
  final Color bg;
  final Color fg;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10)),
    child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 10.5, weight: 620, color: fg)),
  );
}

class _Attention extends StatelessWidget {
  const _Attention({required this.team, required this.onTap});
  final JiraTeam team;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return _Box(
      title: L.jiraTeamAttention,
      sub: L.jiraTeamAttentionSub,
      children: [
        if (team.attention.isEmpty)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(L.jiraTeamNoAttention, style: F.text(size: 12, color: p.faint)),
          ),
        for (final a in team.attention)
          Builder(
            builder: (context) {
              final (tag, bg, fg) = attentionTag(context, a);
              final i = a.issue;
              return PwPressable(
                key: ValueKey('jira-team-att-${i.key}'),
                onPressed: () => onTap(i.key),
                semanticLabel: '${i.key} ${i.summary}',
                radius: 0,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 110),
                      child: _Tag(text: tag, bg: bg, fg: fg),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${i.key} ${i.summary}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: F.text(size: 12.5, weight: 510, color: p.fg),
                          ),
                          Text(
                            [i.assignee?.name ?? L.jiraUnassigned, ?i.priority?.name, i.status.name].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: F.text(size: 11.5, color: p.faint),
                          ),
                        ],
                      ),
                    ),
                    Icon(Icons.arrow_forward, size: 13, color: p.faint),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }
}

/// 오른쪽 팀원 요약 (목업 ④). 팀 현황 응답에 든 그 사람 이슈만 쓴다 (요청 0번).
class JiraPersonPane extends StatefulWidget {
  const JiraPersonPane({
    super.key,
    required this.person,
    required this.team,
    required this.onIssue,
    required this.onClose,
    this.onList,
  });
  final JiraTeamPerson person;

  /// [목록으로 보기]. null이면 숨긴다 (범위 JQL이 없을 때).
  final VoidCallback? onList;
  final JiraTeam team;
  final ValueChanged<String> onIssue;
  final VoidCallback onClose;

  @override
  State<JiraPersonPane> createState() => _JiraPersonPaneState();
}

class _JiraPersonPaneState extends State<JiraPersonPane> {
  bool _showDone = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final x = widget.person;
    final now = DateTime.now();
    final flagged = {
      for (final a in widget.team.attention)
        if (a.reason == JiraAttentionReason.flagged || a.reason == JiraAttentionReason.stalledStatus) a.issue.key,
    };
    final open = [
      for (final i in x.issues)
        if (i.status.category != JiraStatusCategory.done) i,
    ];
    final first = [
      for (final i in open)
        if (flagged.contains(i.key) || i.overdue(now)) i,
    ];
    final firstKeys = {for (final i in first) i.key};
    List<JiraIssueRow> of(JiraStatusCategory c) => [
      for (final i in x.issues)
        if (i.status.category == c && !firstKeys.contains(i.key)) i,
    ];
    final doing = of(JiraStatusCategory.inProgress), todo = of(JiraStatusCategory.todo), done = of(JiraStatusCategory.done);

    Widget mini(String id, int v, String label, {bool bad = false}) => Expanded(
      child: Container(
        key: ValueKey('jira-person-mini-$id'),
        padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
        decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(8), border: Border.all(color: p.line)),
        child: Column(
          children: [
            Text('$v', style: F.text(size: 16, weight: 620, color: bad && v > 0 ? p.bad : p.fg)),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 10.5, color: p.faint)),
          ],
        ),
      ),
    );
    Widget section(String text) => Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 4),
      child: Text(text, style: F.text(size: 11, weight: 590, color: p.faint)),
    );
    Widget line(JiraIssueRow i) {
      final due = i.due;
      final over = i.overdue(now);
      return InkWell(
        key: ValueKey('jira-person-issue-${i.key}'),
        onTap: () => widget.onIssue(i.key),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 7),
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
          child: Row(
            children: [
              SizedBox(
                width: 70,
                child: Text(i.key, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.code(size: 11, color: jiraBlue)),
              ),
              Expanded(
                child: Text(i.summary, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12.5, color: p.fg2)),
              ),
              if (over && due != null) ...[
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    L.jiraTagOverdue(DateTime(now.year, now.month, now.day).difference(due).inDays),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: F.text(size: 11, color: p.hot),
                  ),
                ),
              ],
              const SizedBox(width: 6),
              Flexible(child: JiraStatusPill(status: i.status)),
            ],
          ),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(color: p.panel, border: Border(left: BorderSide(color: p.line))),
      child: ListView(
        key: const ValueKey('jira-person'),
        padding: const EdgeInsets.fromLTRB(14, 14, 10, 14),
        children: [
          Row(
            children: [
              _Avatar(user: x.user, size: 34),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(x.user.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 15, weight: 620, color: p.fg)),
                    Text(
                      L.jiraPersonSub(widget.team.scope.name, x.total),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: F.text(size: 12, color: p.faint),
                    ),
                  ],
                ),
              ),
              PwIconButton(key: const ValueKey('jira-person-close'), icon: Icons.close, tooltip: L.addClose, onPressed: widget.onClose),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              mini('progress', x.inProgress, categoryLabel(JiraStatusCategory.inProgress)),
              const SizedBox(width: 6),
              mini('todo', x.todo, categoryLabel(JiraStatusCategory.todo)),
              const SizedBox(width: 6),
              mini('done', x.done, categoryLabel(JiraStatusCategory.done)),
              const SizedBox(width: 6),
              mini('overdue', x.overdue, L.jiraQuickOverdue, bad: true),
            ],
          ),
          if (widget.onList case final onList?) ...[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: PwButton(key: const ValueKey('jira-person-list'), label: L.jiraPersonAsList, icon: Icons.list, kind: ButtonKind.secondary, onPressed: onList),
            ),
          ],
          if (first.isNotEmpty) ...[section(L.jiraPersonFirst), for (final i in first) line(i)],
          if (doing.isNotEmpty) ...[section(categoryLabel(JiraStatusCategory.inProgress)), for (final i in doing) line(i)],
          if (todo.isNotEmpty) ...[section(categoryLabel(JiraStatusCategory.todo)), for (final i in todo) line(i)],
          if (done.isNotEmpty) ...[
            Row(
              children: [
                Expanded(child: section(L.jiraPersonDone(done.length))),
                if (!_showDone)
                  TextButton(
                    key: const ValueKey('jira-person-show-done'),
                    onPressed: () => setState(() => _showDone = true),
                    child: Text(L.jiraShowMore, style: F.text(size: 11.5, color: jiraBlue)),
                  ),
              ],
            ),
            if (_showDone) for (final i in done) line(i),
          ],
        ],
      ),
    );
  }
}

/// [보드 고르기]: 사이트 보드 목록(서버 30분 캐시)에서 왼쪽 메뉴에 둘 보드를 최대 5개 고른다. 고르면 바로 저장한다.
Future<void> showTeamBoardPicker(BuildContext context, JiraTeamController team) {
  if (team.boards.isEmpty) team.loadBoards();
  return showDialog<void>(
    context: context,
    builder: (ctx) => ListenableBuilder(
      listenable: team,
      builder: (ctx, _) {
        final p = ctx.pal;
        final full = team.selectedBoards.length >= maxTeamBoards;
        final err = team.boardsError;
        return PwDialog(
          title: L.jiraTeamPickTitle,
          width: 420,
          onClose: () => Navigator.of(ctx).pop(),
          actions: [PwButton(key: const ValueKey('jira-team-pick-done'), label: L.addClose, onPressed: () => Navigator.of(ctx).pop())],
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(L.jiraTeamPickHint(maxTeamBoards), style: F.text(size: 12, color: p.muted)),
              const SizedBox(height: 8),
              if (team.boardsLoading)
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: Center(child: RunSpinner(size: 18)),
                )
              else if (err != null) ...[
                InlineError(jiraErrorText(err)),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: PwButton(
                    key: const ValueKey('jira-team-boards-retry'),
                    label: L.jiraRetry,
                    kind: ButtonKind.secondary,
                    onPressed: team.loadBoards,
                  ),
                ),
              ]
              else if (team.boards.isEmpty)
                Text(L.jiraTeamNoBoards, style: F.text(size: 12.5, color: p.faint))
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final b in team.boards)
                        Opacity(
                          opacity: full && !team.selectedBoards.contains(b.id) ? 0.45 : 1,
                          child: JiraPopupRow(
                            key: ValueKey('jira-team-board-${b.id}'),
                            label: b.name,
                            checked: team.selectedBoards.contains(b.id),
                            trailing: Text(
                              [
                                ?b.projectKey,
                                switch (b.type) {
                                  'scrum' => L.jiraTeamScrum,
                                  'kanban' => L.jiraTeamKanban,
                                  final t => t,
                                },
                              ].join(' · '),
                              style: F.text(size: 11, color: p.faint),
                            ),
                            onTap: () => team.selectedBoards.contains(b.id) ? team.removeBoard(b.id) : team.addBoard(b.id),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    ),
  );
}
