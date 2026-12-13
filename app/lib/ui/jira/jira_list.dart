// 가운데: 머리 줄 한 줄(제목·개수 | 검색 · [필터] · {} · ↻, JQL이면 입력칸), 켠 것 칩 줄, 이슈 표, 아래 줄
// (spec §5.3, 2026-12-03 "3줄씩 있으니까 별로" → 한 줄).
// 표는 보이는 줄만 그린다(ListView.builder). 스크롤 끝에서 다음 페이지, 500개에서 멈춘다.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/jira_types.dart';
import '../../i18n/strings.dart';
import '../../state/jira_query.dart';
import '../../state/jira_workspace.dart';
import '../../theme/tokens.dart';
import '../common.dart';
import '../dialog_kit.dart';
import '../jira_view.dart' show jiraBlue;
import 'jira_common.dart';
import 'jira_filters.dart';
import 'jira_nav.dart' show saveViewDialog;
import 'jira_session_chip.dart';

String jiraNavTitle(JiraNav nav) => switch (nav) {
  JiraNavNotices() => L.jiraNavNotices,
  JiraNavMyWork() => L.jiraNavMyWork,
  JiraNavTeam() => L.jiraNavTeam,
  JiraNavMine(mine: JiraMine.assigned) => L.jiraMineAssigned,
  JiraNavMine(mine: JiraMine.reported) => L.jiraMineReported,
  JiraNavMine(mine: JiraMine.mentioned) => L.jiraMineMentioned,
  JiraNavMine(mine: JiraMine.watching) => L.jiraMineWatching,
  JiraNavFilter(:final filter) => filter.name,
  JiraNavView(:final view) => view.name,
};

class JiraListPane extends StatelessWidget {
  const JiraListPane({super.key, required this.ws, this.newChanges = false, this.onOpenAccounts, this.onBack});
  final JiraWorkspaceController ws;

  /// [표로 보기]로 열었으면 그 전 화면으로 돌아간다.
  final VoidCallback? onBack;

  /// 목록을 연 뒤 새 알림이 왔다 (자동 새로고침 대신 표시만).
  final bool newChanges;
  final VoidCallback? onOpenAccounts;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return JiraPaneLayout(
      divider: true,
      head: Padding(
        padding: jiraHeadPadding,
        child: _Head(ws: ws, newChanges: newChanges, onBack: onBack),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: _Body(ws: ws, onOpenAccounts: onOpenAccounts)),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: p.line))),
            child: Text(_footer(), maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 11.5, color: p.faint)),
          ),
        ],
      ),
    );
  }

  String _footer() {
    final shown = ws.rows.length;
    if (ws.capped) return '${L.jiraFooterMore(shown)} · ${L.jiraNarrow}';
    final total = ws.total;
    if (total != null && total >= shown) return L.jiraFooterTotal(shown, total);
    if (ws.hasMore) return L.jiraFooterMore(shown);
    return L.jiraFooterShown(shown);
  }
}

class _Head extends StatelessWidget {
  const _Head({required this.ws, required this.newChanges, this.onBack});
  final JiraWorkspaceController ws;
  final bool newChanges;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final lead = [
      if (onBack != null) ...[
        PwIconButton(key: const ValueKey('jira-list-back'), icon: Icons.arrow_back, tooltip: L.jiraBack, onPressed: onBack),
        const SizedBox(width: 4),
      ],
    ];
    final title = Text(
      jiraNavTitle(ws.nav),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: jiraHeadTitleStyle(context),
    );
    final trail = [
      if (ws.searchable) ...[_JqlToggle(ws: ws), const SizedBox(width: 2)],
      PwIconButton(
        key: const ValueKey('jira-refresh'),
        icon: Icons.refresh,
        tooltip: L.jiraRefresh,
        onPressed: ws.loading ? null : () => ws.refresh(),
      ),
    ];
    if (ws.searchable && ws.jqlMode) {
      final save = PwIconButton(
        key: const ValueKey('jira-jql-save'),
        icon: Icons.star_border,
        tooltip: L.jiraSaveViewTitle,
        onPressed: ws.jqlText.trim().isEmpty ? null : () => saveViewDialog(context, ws),
      );
      return _JqlRow(ws: ws, lead: [...lead, title], trail: [save, ...trail]);
    }
    final count = ws.total ?? (ws.hasMore ? null : ws.rows.length);
    final sub = [
      if (count != null) L.jiraOpenCount(count),
      if (ws.refreshedAt != null && !ws.loading) L.jiraJustRefreshed,
    ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        LayoutBuilder(
          builder: (context, box) {
            if (ws.searchable && box.maxWidth < 420) {
              return Column(
                children: [
                  JiraHeadLine(
                    children: [
                      ...lead,
                      Expanded(child: title),
                      ...trail,
                    ],
                  ),
                  JiraHeadLine(
                    children: [
                      Expanded(child: JiraSearchField(ws: ws)),
                      const SizedBox(width: 6),
                      JiraFilterButton(ws: ws),
                    ],
                  ),
                ],
              );
            }
            return JiraHeadLine(
              children: [
                ...lead,
                Expanded(
                  child: Row(
                    children: [
                      Flexible(flex: 3, child: title),
                      const SizedBox(width: 8),
                      Flexible(
                        flex: 2,
                        child: Text(
                          newChanges ? L.jiraNewChanges : sub,
                          key: const ValueKey('jira-list-sub'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: F.text(size: 12, color: newChanges ? jiraBlue : p.muted),
                        ),
                      ),
                    ],
                  ),
                ),
                if (ws.searchable) ...[
                  const SizedBox(width: 8),
                  SizedBox(
                    width: (box.maxWidth * 0.3).clamp(90.0, 240.0),
                    child: JiraSearchField(ws: ws),
                  ),
                  const SizedBox(width: 6),
                  JiraFilterButton(ws: ws),
                  const SizedBox(width: 4),
                ],
                ...trail,
              ],
            );
          },
        ),
        if (ws.searchable) JiraActiveChips(ws: ws),
      ],
    );
  }
}

/// `{}`: 기본 ↔ JQL. JQL이면 강조. 손으로 고친 JQL을 버릴 때는 묻는다.
class _JqlToggle extends StatelessWidget {
  const _JqlToggle({required this.ws});
  final JiraWorkspaceController ws;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final on = ws.jqlMode;
    return Tooltip(
      key: const ValueKey('jira-jql-toggle'),
      message: L.jiraJqlToggle,
      child: Semantics(
        button: true,
        toggled: on,
        label: L.jiraJqlToggle,
        child: HoverSurface(
          onTap: () async {
            if (on && ws.jqlEdited) {
              final ok = await showConfirm(
                context,
                title: L.jiraDropJqlTitle,
                body: L.jiraDropJqlBody,
                confirmLabel: L.jiraDropJqlOk,
              );
              if (!ok) return;
            }
            ws.setJqlMode(!on);
          },
          color: on ? jiraBlue.withValues(alpha: 0.14) : const Color(0x00000000),
          noBorder: true,
          radius: R.sm,
          padding: const EdgeInsets.all(4),
          child: Icon(Icons.data_object, size: 15, color: on ? jiraBlue : p.muted),
        ),
      ),
    );
  }
}

/// JQL 모드의 머리 줄: 제목 | JQL 입력칸 | {} ↻. 오류는 그 아래 한 줄.
class _JqlRow extends StatefulWidget {
  const _JqlRow({required this.ws, required this.lead, required this.trail});
  final JiraWorkspaceController ws;
  final List<Widget> lead;
  final List<Widget> trail;

  @override
  State<_JqlRow> createState() => _JqlRowState();
}

class _JqlRowState extends State<_JqlRow> {
  late final _text = TextEditingController(text: widget.ws.jqlText);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    if (_text.text.length > maxJql) return;
    widget.ws.submitJql(_text.text);
  }

  @override
  Widget build(BuildContext context) {
    final err = widget.ws.listError;
    final tooLong = _text.text.length > maxJql;
    final lead = widget.lead;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        JiraHeadLine(
          children: [
            ...lead.take(lead.length - 1),
            ConstrainedBox(constraints: const BoxConstraints(maxWidth: 160), child: lead.last),
            const SizedBox(width: 10),
            Expanded(
              child: PwTextField(
                key: const ValueKey('jira-jql'),
                controller: _text,
                mono: true,
                hint: L.jiraJqlHint,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _submit(),
              ),
            ),
            const SizedBox(width: 6),
            ...widget.trail,
          ],
        ),
        if (tooLong)
          Padding(padding: const EdgeInsets.only(top: 6), child: InlineError(L.jiraJqlTooLong))
        else if (err != null && err.kind == JiraErrorKind.jql)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: InlineError(err.message ?? L.jiraJqlInvalid, key: const ValueKey('jira-jql-error')),
          ),
      ],
    );
  }
}

class _Body extends StatefulWidget {
  const _Body({required this.ws, this.onOpenAccounts});
  final JiraWorkspaceController ws;
  final VoidCallback? onOpenAccounts;

  @override
  State<_Body> createState() => _BodyState();
}

class _BodyState extends State<_Body> {
  final _scroll = ScrollController();
  final _focus = FocusNode(debugLabel: 'jira-table');
  int _cursor = -1;

  /// ↑/↓로 옮긴 뒤 이만큼 멈추면 그 줄 상세를 받는다. 꾹 누를 때 줄마다 Jira 요청이 나가지 않게.
  static const openDelay = Duration(milliseconds: 200);
  static const _rowExtent = 34.0;
  Timer? _openTimer;
  JiraNav? _nav;

  JiraWorkspaceController get ws => widget.ws;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _nav = ws.nav;
    ws.addListener(_onWs);
    // 왼쪽 메뉴에서 목록을 고르면 바로 ↑/↓를 쓸 수 있게 목록이 키를 받는다 (메뉴에는 방향키가 없다).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void didUpdateWidget(_Body old) {
    super.didUpdateWidget(old);
    if (old.ws != ws) {
      old.ws.removeListener(_onWs);
      ws.addListener(_onWs);
    }
  }

  @override
  void dispose() {
    ws.removeListener(_onWs);
    _openTimer?.cancel();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// 다른 목록을 고르면 커서를 지우고 목록이 키를 받는다.
  void _onWs() {
    if (identical(ws.nav, _nav)) return;
    _nav = ws.nav;
    _openTimer?.cancel();
    _cursor = -1;
    _focus.requestFocus();
  }

  /// 화면에 그리는 차례: 에픽별 묶기면 머리줄(에픽, 줄 번호 -1)과 그 줄들, 아니면 줄 번호만.
  List<(JiraEpicGroup?, int)> _entries() => [
    if (ws.epicGroups)
      for (final g in groupByEpic(ws.rows)) ...[(g, -1), for (final i in g.rows) (null, i)]
    else
      for (var i = 0; i < ws.rows.length; i++) (null, i),
  ];

  void _onScroll() {
    if (_scroll.position.extentAfter < 200 && ws.hasMore && !ws.loadingMore) ws.loadMore();
  }

  void _open(int i) {
    if (i < 0 || i >= ws.rows.length) return;
    _openTimer?.cancel();
    setState(() => _cursor = i);
    ws.select(ws.rows[i].key);
  }

  /// 화면 차례로 [step]만큼 옮기고, 보이게 굴린 뒤 멈추면 연다.
  void _move(int step) {
    final entries = _entries();
    final order = [
      for (var n = 0; n < entries.length; n++)
        if (entries[n].$2 >= 0) n,
    ];
    if (order.isEmpty) return;
    final cur = _cursor >= 0 ? _cursor : ws.rows.indexWhere((r) => r.key == ws.selectedKey);
    final at = order.indexWhere((n) => entries[n].$2 == cur);
    final next = at < 0 ? (step > 0 ? 0 : order.length - 1) : (at + step).clamp(0, order.length - 1);
    final n = order[next];
    final i = entries[n].$2;
    if (i == cur) return;
    setState(() => _cursor = i);
    _reveal(n);
    _openTimer?.cancel();
    _openTimer = Timer(openDelay, () {
      if (mounted && _cursor == i && i < ws.rows.length && ws.rows[i].key != ws.selectedKey) _open(i);
    });
  }

  /// 표의 [n]번째 칸이 보이게 굴린다 (줄 높이가 고정이라 계산으로).
  void _reveal(int n) {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    final top = n * _rowExtent, bottom = top + _rowExtent;
    if (top < pos.pixels) {
      _scroll.jumpTo(top);
    } else if (bottom > pos.pixels + pos.viewportDimension) {
      _scroll.jumpTo((bottom - pos.viewportDimension).clamp(pos.minScrollExtent, pos.maxScrollExtent));
    }
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (ws.rows.isEmpty) return KeyEventResult.ignored;
    final cur = _cursor >= 0 ? _cursor : ws.rows.indexWhere((r) => r.key == ws.selectedKey);
    if (e.logicalKey == LogicalKeyboardKey.arrowDown) {
      _move(1);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.arrowUp) {
      _move(-1);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.enter && cur >= 0) {
      _open(cur);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // 불러오는 중에도 키를 받을 자리가 있게 화면 전체를 감싼다 (메뉴를 고르자마자 목록에 포커스).
  @override
  Widget build(BuildContext context) => Focus(focusNode: _focus, onKeyEvent: _key, child: _content(context));

  Widget _content(BuildContext context) {
    final p = context.pal;
    if (ws.loading && ws.rows.isEmpty) {
      return const Center(child: RunSpinner(size: 18));
    }
    final err = ws.listError;
    if (err != null && ws.rows.isEmpty && !(ws.jqlMode && err.kind == JiraErrorKind.jql)) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(S.s4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(jiraErrorText(err), textAlign: TextAlign.center, style: F.text(size: 13, color: p.bad)),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                children: [
                  PwButton(
                    key: const ValueKey('jira-retry'),
                    label: L.jiraRetry,
                    kind: ButtonKind.secondary,
                    onPressed: () => ws.refresh(),
                  ),
                  if (err.kind == JiraErrorKind.unauthorized && widget.onOpenAccounts != null)
                    PwButton(label: L.jiraOpenAccounts, kind: ButtonKind.secondary, onPressed: widget.onOpenAccounts),
                ],
              ),
            ],
          ),
        ),
      );
    }
    if (ws.rows.isEmpty) {
      return Center(child: Text(L.jiraEmpty, style: F.text(size: 13, color: p.muted)));
    }
    return LayoutBuilder(
      builder: (context, box) {
        final cols = _Cols.forWidth(
          box.maxWidth,
          peopleIsReporter: ws.base.peopleField == 'reporter',
          sessions: JiraSessionScope.of(context) != null,
        );
        // 에픽별 묶기: 머리줄(에픽)과 줄 번호를 차례로. 끄면 줄 번호만.
        final entries = _entries();
        final extra = ws.loadingMore || ws.capped ? 1 : 0;
        return Column(
            children: [
              _HeaderRow(cols: cols),
              Expanded(
                child: ListView.builder(
                  key: const ValueKey('jira-table'),
                  controller: _scroll,
                  itemCount: entries.length + extra,
                  itemExtent: _rowExtent,
                  itemBuilder: (context, n) {
                    if (n >= entries.length) {
                      return Center(
                        child: ws.capped
                            ? Text(L.jiraNarrow, style: F.text(size: 12, color: p.faint))
                            : const RunSpinner(size: 14),
                      );
                    }
                    final (group, i) = entries[n];
                    if (group != null) return _EpicHeader(group: group);
                    final r = ws.rows[i];
                    return _Row(
                      row: r,
                      cols: cols,
                      selected: r.key == ws.selectedKey,
                      cursor: i == _cursor,
                      onTap: () {
                        _focus.requestFocus();
                        _open(i);
                      },
                    );
                  },
                ),
              ),
            ],
        );
      },
    );
  }
}

/// 폭에 맞춰 보일 칸. 좁으면 세션 → 사람 → 우선 → 업데이트 순으로 뺀다.
class _Cols {
  const _Cols({
    required this.person,
    required this.priority,
    required this.updated,
    required this.personLabel,
    this.session = false,
    this.compact = false,
  });
  final bool person;
  final bool priority;
  final bool updated;
  final String personLabel;

  /// "pitwall 세션" 칸 (J3). 세션 목록이 있고 넓을 때만.
  final bool session;

  /// 아주 좁은 곳 (가운데가 300px 아래): 키·상태 칸을 줄인다.
  final bool compact;

  double get keyW => compact ? 78 : key;
  double get statusW => compact ? 64 : status;

  static const key = 100.0, status = 90.0, pri = 40.0, personW = 116.0, upd = 80.0, sessionW = 150.0;

  static _Cols forWidth(double w, {required bool peopleIsReporter, bool sessions = false}) => _Cols(
    compact: w < 300,
    session: sessions && w >= 720,
    person: w >= 560,
    priority: w >= 440,
    updated: w >= 360,
    personLabel: peopleIsReporter ? L.jiraChipReporter : L.jiraChipAssignee,
  );
}

/// 에픽별 묶기의 머리줄: "에픽 · 제목 (KEY)  N" 또는 "에픽 없음".
class _EpicHeader extends StatelessWidget {
  const _EpicHeader({required this.group});
  final JiraEpicGroup group;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final e = group.epic;
    return Container(
      key: ValueKey('jira-epic-${e?.key ?? 'none'}'),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(color: p.surface2, border: Border(bottom: BorderSide(color: p.line))),
      child: Row(
        children: [
          Icon(Icons.account_tree_outlined, size: 13, color: e == null ? p.faint : const Color(0xFF904EE2)),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              e == null ? L.jiraNoEpic : '${e.summary} (${e.key})',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: F.text(size: 12, weight: 590, color: e == null ? p.muted : p.fg2),
            ),
          ),
          const SizedBox(width: 8),
          Text('${group.rows.length}', style: F.text(size: 11.5, color: p.faint)),
        ],
      ),
    );
  }
}

class _HeaderRow extends StatelessWidget {
  const _HeaderRow({required this.cols});
  final _Cols cols;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget h(String t, [double? w]) {
      final text = Text(t, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 11.5, weight: 500, color: p.faint));
      return w == null ? Expanded(child: text) : SizedBox(width: w, child: text);
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
      child: Row(
        children: [
          h(L.jiraColKey, cols.keyW),
          h(L.jiraColSummary),
          h(L.jiraColStatus, cols.statusW),
          if (cols.priority) h(L.jiraColPriority, _Cols.pri),
          if (cols.person) h(cols.personLabel, _Cols.personW),
          if (cols.session) h(L.jiraColSession, _Cols.sessionW),
          if (cols.updated) h(L.jiraColUpdated, _Cols.upd),
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.row, required this.cols, required this.selected, required this.cursor, required this.onTap});
  final JiraIssueRow row;
  final _Cols cols;
  final bool selected;
  final bool cursor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final overdue = row.overdue(DateTime.now());
    final person = cols.personLabel == L.jiraChipReporter ? row.reporter : row.assignee;
    return PwPressable(
      key: ValueKey('jira-row-${row.key}'),
      onPressed: onTap,
      selected: selected,
      semanticLabel: '${row.key} ${row.summary}',
      color: selected ? (p.racing ? p.accent : jiraBlue).withValues(alpha: 0.14) : const Color(0x00000000),
      borderColor: cursor && !selected ? p.lineStrong : null,
      radius: 0,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Container(
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: p.line),
            left: p.racing && selected ? BorderSide(color: p.brand, width: 3) : BorderSide.none,
          ),
        ),
        child: Row(
          children: [
            SizedBox(
              width: cols.keyW,
              child: Row(
                children: [
                  JiraTypeSquare(type: row.issueType),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      row.key,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: F.code(size: 11.5, color: p.racing ? p.ready : jiraBlue),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Text(row.summary, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12.5, color: p.fg)),
              ),
            ),
            SizedBox(
              width: cols.statusW,
              child: Align(alignment: Alignment.centerLeft, child: JiraStatusPill(status: row.status)),
            ),
            if (cols.priority) SizedBox(width: _Cols.pri, child: JiraPriority(priority: row.priority)),
            if (cols.person) SizedBox(width: _Cols.personW, child: JiraPerson(user: person)),
            if (cols.session)
              SizedBox(
                width: _Cols.sessionW,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: JiraSessionChip(
                      issueKey: row.key,
                      none: Text('—', style: F.text(size: 12, color: p.faint)),
                    ),
                  ),
                ),
              ),
            if (cols.updated)
              SizedBox(
                width: _Cols.upd,
                child: Text(
                  overdue ? L.jiraOverdue : jiraAgo(row.updated),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 12, color: overdue ? p.bad : p.muted),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
