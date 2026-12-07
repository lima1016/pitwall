// 목록 머리 줄의 [필터] 창(저장한 필터 + 빠른 보기 + 조건 + 지금 조건 저장), 켠 것 칩 줄, 검색칸
// (spec §5.3, 2026-12-03 한 줄 머리 줄, 2026-12-04 저장한 필터를 왼쪽 메뉴에서 이 창으로).
// 조건마다 검색칸 + 체크 목록. 바꾸면 컨트롤러가 300ms 뒤 한 번 검색한다.

import 'dart:async';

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
import 'jira_list.dart' show jiraNavTitle;

String categoryLabel(JiraStatusCategory c) => switch (c) {
  JiraStatusCategory.todo => L.jiraCatTodo,
  JiraStatusCategory.inProgress => L.jiraCatProgress,
  JiraStatusCategory.done => L.jiraCatDone,
};

String updatedLabel(JiraUpdated u) => switch (u) {
  JiraUpdated.any => L.jiraUpdatedAny,
  JiraUpdated.today => L.jiraUpdatedToday,
  JiraUpdated.week => L.jiraUpdatedWeek,
  JiraUpdated.month => L.jiraUpdatedMonth,
};

String quickLabel(JiraQuick q) => switch (q) {
  JiraQuick.overdue => L.jiraQuickOverdue,
  JiraQuick.stale => L.jiraQuickStale,
  JiraQuick.sprint => L.jiraQuickSprint,
  JiraQuick.stalled => L.jiraQuickStalled,
  JiraQuick.unassigned => L.jiraQuickUnassigned,
  JiraQuick.recent => L.jiraQuickRecent,
};

/// 빠른 보기 칩 (J3, spec 2026-12-02-jira-easy §4). [필터] 창 안에 있다. 켜고 끄며, 켠 칩의 JQL이 목록 JQL에 AND로 붙는다.
/// 개수는 보이지 않는다(칩마다 요청이 생긴다). 멈춤 조건이 없으면 [멈춘 이슈]는 흐리고 누를 수 없다.
class JiraQuickChips extends StatelessWidget {
  const JiraQuickChips({super.key, required this.ws});
  final JiraWorkspaceController ws;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final stalled = ws.stalled;
    Widget pill({required bool on, IconData? icon, required String label}) => Container(
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: on ? jiraBlue.withValues(alpha: 0.14) : p.surface2,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: on ? jiraBlue : p.lineStrong),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[Icon(icon, size: 12, color: on ? jiraBlue : p.faint), const SizedBox(width: 4)],
          if (on && icon == null) ...[const Icon(Icons.check, size: 12, color: jiraBlue), const SizedBox(width: 4)],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: F.text(size: 12, weight: on ? 590 : 400, color: on ? p.fg : p.fg2),
            ),
          ),
        ],
      ),
    );
    Widget toggle(Key key, bool on, VoidCallback onTap, Widget child) => Semantics(
      button: true,
      toggled: on,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(key: key, onTap: onTap, child: child),
      ),
    );
    Widget chip(JiraQuick q) {
      final on = ws.quick.contains(q);
      final enabled = q.clause(stalled: stalled) != null;
      final box = pill(on: on, label: quickLabel(q));
      if (!enabled) {
        return Tooltip(
          key: ValueKey('jira-quick-${q.name}'),
          message: L.jiraQuickStalledOff,
          child: Opacity(opacity: 0.45, child: box),
        );
      }
      return toggle(
        ValueKey('jira-quick-${q.name}'),
        on,
        () => ws.setQuick(on ? ({...ws.quick}..remove(q)) : {...ws.quick, q}),
        box,
      );
    }

    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final q in JiraQuick.values) chip(q),
        if (ws.canGroupByEpic)
          toggle(
            const ValueKey('jira-quick-epic'),
            ws.epicGroups,
            () => ws.setEpicGroups(!ws.epicGroups),
            pill(on: ws.epicGroups, icon: Icons.account_tree_outlined, label: L.jiraEpicGroup),
          ),
      ],
    );
  }
}

/// 조건 하나 (프로젝트·상태·유형·우선순위·사람·업데이트). [value]가 null이면 꺼져 있다.
class JiraCond {
  const JiraCond({
    required this.id,
    required this.label,
    required this.value,
    required this.clear,
    required this.popup,
    this.isDefault = false,
  });
  final String id;
  final String label;
  final String? value;

  /// 목록의 시작 값 그대로다 (내 목록의 상태 할 일·진행 중). 필터 창에는 보이고 배지·둘째 줄·저장에는 세지 않는다.
  final bool isDefault;

  /// 시작 값과 달라서 배지·둘째 줄에 센다.
  bool get changed => value != null && !isDefault;
  final VoidCallback clear;
  final WidgetBuilder popup;
}

/// 조건 여섯 개. 고르는 창은 조건마다 검색칸 + 체크 목록이다.
List<JiraCond> jiraConditions(JiraWorkspaceController ws) {
  final c = ws.chips;
  final fields = ws.fields;
  String names(Iterable<String> v) => v.join(', ');
  final statusValue = [...c.categories.map(categoryLabel), ...c.statuses];
  return [
    JiraCond(
      id: 'project',
      label: L.jiraChipProject,
      value: c.projects.isEmpty ? null : names(c.projects),
      clear: () => ws.setChips(ws.chips.copyWith(projects: {})),
      popup: (ctx) => _CheckList(
        options: [for (final p in fields.projects) (p.key, '${p.key} · ${p.name}')],
        selected: () => ws.chips.projects,
        onToggle: (k) => ws.setChips(ws.chips.copyWith(projects: _toggle(ws.chips.projects, k))),
      ),
    ),
    JiraCond(
      id: 'status',
      label: L.jiraChipStatus,
      value: statusValue.isEmpty ? null : names(statusValue),
      isDefault: c.sameStatus(ws.base.startChips),
      clear: () => ws.setChips(ws.chips.withStatusOf(ws.base.startChips)),
      popup: (ctx) => _CheckList(
        groups: [
          (
            L.jiraCategory,
            [for (final cat in JiraStatusCategory.values) ('cat:${cat.wire}', categoryLabel(cat))],
          ),
          (L.jiraStatuses, [for (final s in fields.statuses) (s.name, s.name)]),
        ],
        selected: () => {
          for (final cat in ws.chips.categories) 'cat:${cat.wire}',
          ...ws.chips.statuses,
        },
        onToggle: (k) {
          final ch = ws.chips;
          if (k.startsWith('cat:')) {
            final cat = JiraStatusCategory.parse(k.substring(4));
            final next = {...ch.categories};
            next.contains(cat) ? next.remove(cat) : next.add(cat);
            ws.setChips(ch.copyWith(categories: next));
          } else {
            ws.setChips(ch.copyWith(statuses: _toggle(ch.statuses, k)));
          }
        },
      ),
    ),
    JiraCond(
      id: 'type',
      label: L.jiraChipType,
      value: c.issueTypes.isEmpty ? null : names(c.issueTypes),
      clear: () => ws.setChips(ws.chips.copyWith(issueTypes: {})),
      popup: (ctx) => _CheckList(
        options: [for (final t in fields.issueTypes) (t.name, t.name)],
        selected: () => ws.chips.issueTypes,
        onToggle: (k) => ws.setChips(ws.chips.copyWith(issueTypes: _toggle(ws.chips.issueTypes, k))),
      ),
    ),
    JiraCond(
      id: 'priority',
      label: L.jiraChipPriority,
      value: c.priorities.isEmpty ? null : names(c.priorities),
      clear: () => ws.setChips(ws.chips.copyWith(priorities: {})),
      popup: (ctx) => _CheckList(
        options: [for (final t in fields.priorities) (t.name, t.name)],
        selected: () => ws.chips.priorities,
        onToggle: (k) => ws.setChips(ws.chips.copyWith(priorities: _toggle(ws.chips.priorities, k))),
      ),
    ),
    JiraCond(
      id: 'people',
      label: ws.base.peopleField == 'reporter' ? L.jiraChipReporter : L.jiraChipAssignee,
      value: c.people.isEmpty
          ? null
          : names(c.people.map((id) => id == JiraChips.meId ? L.jiraMe : (ws.personNames[id] ?? id))),
      clear: () => ws.setChips(ws.chips.copyWith(people: {})),
      popup: (ctx) => _PeopleList(ws: ws),
    ),
    JiraCond(
      id: 'updated',
      label: L.jiraChipUpdated,
      value: c.updated == JiraUpdated.any ? null : updatedLabel(c.updated),
      clear: () => ws.setChips(ws.chips.copyWith(updated: JiraUpdated.any)),
      popup: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final u in JiraUpdated.values)
            JiraPopupRow(
              key: ValueKey('jira-updated-${u.name}'),
              label: updatedLabel(u),
              checked: ws.chips.updated == u,
              onTap: () {
                ws.setChips(ws.chips.copyWith(updated: u));
                Navigator.of(ctx).pop();
              },
            ),
        ],
      ),
    ),
  ];
}

/// [필터] 배지 수: 켠 빠른 보기 + 시작 값과 다른 조건.
int jiraActiveCount(JiraWorkspaceController ws) =>
    ws.quick.length + jiraConditions(ws).where((c) => c.changed).length;

void _openCond(BuildContext anchor, JiraCond c) => showJiraPopup<void>(anchor, builder: c.popup, width: 230);

/// 머리 줄의 [필터 (n)]. 누르면 빠른 보기 + 조건 창.
class JiraFilterButton extends StatelessWidget {
  const JiraFilterButton({super.key, required this.ws});
  final JiraWorkspaceController ws;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final n = jiraActiveCount(ws);
    return Builder(
      builder: (anchor) => Semantics(
        button: true,
        label: L.jiraFilter,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            key: const ValueKey('jira-filter'),
            onTap: () => showJiraPopup<void>(
              anchor,
              width: 320,
              builder: (ctx) => ListenableBuilder(listenable: ws, builder: (ctx, _) => _FilterPanel(ws: ws)),
            ),
            child: Container(
              height: 26,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                color: n > 0 ? jiraBlue.withValues(alpha: 0.14) : p.surface2,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: n > 0 ? jiraBlue : p.lineStrong),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.filter_list, size: 13, color: n > 0 ? jiraBlue : p.muted),
                  const SizedBox(width: 4),
                  Text(L.jiraFilter, style: F.text(size: 12, color: n > 0 ? p.fg : p.fg2)),
                  if (n > 0) ...[
                    const SizedBox(width: 5),
                    Container(
                      key: const ValueKey('jira-filter-count'),
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      decoration: BoxDecoration(color: jiraBlue, borderRadius: BorderRadius.circular(8)),
                      child: Text('$n', style: F.text(size: 10.5, weight: 700, color: const Color(0xFFFFFFFF))),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 저장할 때 미리 채우는 이름: 목록 이름 · 켠 빠른 보기 · 시작 값과 다른 조건(이름: 값).
String jiraViewDefaultName(JiraWorkspaceController ws) => [
  jiraNavTitle(ws.nav),
  for (final q in JiraQuick.values)
    if (ws.quick.contains(q)) quickLabel(q),
  for (final c in jiraConditions(ws))
    if (c.changed) '${c.label}: ${c.value}',
].join(' · ');

/// [필터] 창 (2026-12-04): 맨 위 저장한 필터, 빠른 보기, 조건, 맨 아래 [＋ 지금 조건 저장].
/// 저장·이름 바꾸기는 창 안 한 줄 입력칸에서 한다(한 번에 하나).
class _FilterPanel extends StatefulWidget {
  const _FilterPanel({required this.ws});
  final JiraWorkspaceController ws;

  @override
  State<_FilterPanel> createState() => _FilterPanelState();
}

class _FilterPanelState extends State<_FilterPanel> {
  final _name = TextEditingController();

  /// 이름을 받는 중: 새로 저장(null 아님, 값 없음)이면 [_naming], 이름 바꾸기면 [_renaming].
  bool _naming = false;
  JiraSavedView? _renaming;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  JiraWorkspaceController get ws => widget.ws;

  bool get _canSave => jiraActiveCount(ws) > 0 && ws.views.length < JiraSavedView.max;

  void _startSave() {
    if (!_canSave) return;
    setState(() {
      _renaming = null;
      _naming = true;
      _name.text = jiraViewDefaultName(ws);
      _name.selection = TextSelection(baseOffset: 0, extentOffset: _name.text.length);
    });
  }

  void _startRename(JiraSavedView v) => setState(() {
    _naming = false;
    _renaming = v;
    _name.text = v.name;
    _name.selection = TextSelection(baseOffset: 0, extentOffset: _name.text.length);
  });

  void _cancel() => setState(() {
    _naming = false;
    _renaming = null;
  });

  void _submit() {
    final r = _renaming;
    if (r != null) {
      ws.renameView(r, _name.text);
      _cancel();
    } else if (ws.saveView(_name.text)) {
      _cancel();
    }
  }

  Widget _nameField() => Padding(
    padding: const EdgeInsets.fromLTRB(6, 2, 6, 6),
    child: Row(
      children: [
        Expanded(
          child: PwTextField(key: const ValueKey('jira-view-name'), controller: _name, autofocus: true, onSubmitted: (_) => _submit()),
        ),
        const SizedBox(width: 6),
        PwButton(key: const ValueKey('jira-view-cancel'), label: L.permCancel, kind: ButtonKind.secondary, onPressed: _cancel),
        const SizedBox(width: 4),
        PwButton(key: const ValueKey('jira-view-save'), label: L.jiraSave, onPressed: _submit),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final views = ws.siteViews;
    final full = ws.views.length >= JiraSavedView.max;
    // 위는 스크롤, 맨 아래 [＋ 지금 조건 저장]은 늘 보인다.
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                JiraPopupGroup(L.jiraSavedViews),
                if (views.isEmpty)
                  Padding(
                    key: const ValueKey('jira-saved-empty'),
                    padding: const EdgeInsets.fromLTRB(6, 2, 6, 6),
                    child: Text(L.jiraSavedEmpty, style: F.text(size: 12, color: p.faint)),
                  ),
                for (final v in views)
                  if (_renaming == v)
                    _nameField()
                  else
                    JiraPopupRow(
                      key: ValueKey('jira-saved-${v.name}'),
                      label: v.name,
                      leading: Icon(
                        ws.nav == JiraNavView(v) ? Icons.star : Icons.star_border,
                        size: 13,
                        color: ws.nav == JiraNavView(v) ? jiraBlue : p.faint,
                      ),
                      trailing: _ViewMenu(view: v, onRename: () => _startRename(v), onDelete: () => ws.deleteView(v)),
                      onTap: () {
                        Navigator.of(context).pop();
                        ws.selectNav(JiraNavView(v));
                      },
                    ),
                Divider(height: 9, color: p.line),
                JiraPopupGroup(L.jiraQuickViews),
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 4, 6, 6),
                  child: JiraQuickChips(ws: ws),
                ),
                JiraPopupGroup(L.jiraConditions),
                for (final c in jiraConditions(ws)) _CondRow(cond: c),
              ],
            ),
          ),
        ),
        Divider(height: 9, color: p.line),
        if (_naming)
          _nameField()
        else
          // 눌리지 않을 때도 탭을 먹는다(창 밖 탭으로 보고 창이 닫히지 않게).
          MouseRegion(
            cursor: _canSave ? SystemMouseCursors.click : SystemMouseCursors.basic,
            child: GestureDetector(
              key: const ValueKey('jira-view-save-start'),
              behavior: HitTestBehavior.opaque,
              onTap: _startSave,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                child: Text(full ? L.jiraViewsFull : L.jiraSaveView, style: F.text(size: 12.5, weight: 510, color: _canSave ? jiraBlue : p.faint)),
              ),
            ),
          ),
      ],
    );
  }
}

/// 저장한 필터 줄의 ⋯: 이름 바꾸기 · 삭제.
class _ViewMenu extends StatelessWidget {
  const _ViewMenu({required this.view, required this.onRename, required this.onDelete});
  final JiraSavedView view;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) => Builder(
    builder: (anchor) => PwIconButton(
      key: ValueKey('jira-view-menu-${view.name}'),
      icon: Icons.more_horiz,
      tooltip: L.jiraViewMenu,
      onPressed: () => showJiraPopup<void>(
        anchor,
        width: 150,
        builder: (ctx) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            JiraPopupRow(
              key: const ValueKey('jira-view-rename'),
              label: L.jiraRename,
              onTap: () {
                Navigator.of(ctx).pop();
                onRename();
              },
            ),
            JiraPopupRow(
              key: const ValueKey('jira-view-delete'),
              label: L.jiraDelete,
              onTap: () {
                Navigator.of(ctx).pop();
                onDelete();
              },
            ),
          ],
        ),
      ),
    ),
  );
}

/// 창 안 조건 한 줄: 이름 | 고른 값(없으면 전체) ›. 누르면 그 조건을 고르는 창.
class _CondRow extends StatelessWidget {
  const _CondRow({required this.cond});
  final JiraCond cond;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final v = cond.value;
    return Builder(
      builder: (anchor) => InkWell(
        key: ValueKey('jira-chip-${cond.id}'),
        onTap: () => _openCond(anchor, cond),
        borderRadius: BorderRadius.circular(5),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: Row(
            children: [
              Text(cond.label, style: F.text(size: 12.5, color: p.fg2)),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  v ?? L.jiraCondAny,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: F.text(size: 12, weight: v == null ? 400 : 600, color: v == null ? p.faint : jiraBlue),
                ),
              ),
              Icon(Icons.chevron_right, size: 14, color: p.faint),
            ],
          ),
        ),
      ),
    );
  }
}

/// 머리 줄 아래 둘째 줄: 켠 것만 칩으로(×는 그것만 끈다) + [모두 지우기]. 아무것도 안 켰으면 줄이 없다.
class JiraActiveChips extends StatelessWidget {
  const JiraActiveChips({super.key, required this.ws});
  final JiraWorkspaceController ws;

  @override
  Widget build(BuildContext context) {
    final conds = jiraConditions(ws).where((c) => c.changed).toList();
    final quick = [
      for (final q in JiraQuick.values)
        if (ws.quick.contains(q)) q,
    ];
    if (conds.isEmpty && quick.isEmpty) return const SizedBox.shrink();
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        key: const ValueKey('jira-active-row'),
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final q in quick)
            _ActiveChip(
              id: 'quick-${q.name}',
              text: quickLabel(q),
              onClear: () => ws.setQuick({...ws.quick}..remove(q)),
            ),
          for (final c in conds)
            Builder(
              builder: (anchor) => _ActiveChip(
                id: c.id,
                text: '${c.label}: ${c.value}',
                onTap: () => _openCond(anchor, c),
                onClear: c.clear,
              ),
            ),
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              key: const ValueKey('jira-clear-all'),
              onTap: () {
                ws.setChips(ws.base.startChips.copyWith(text: ws.chips.text));
                ws.setQuick(const {});
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                child: Text(L.jiraClearAll, style: F.text(size: 12, color: p.faint)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ActiveChip extends StatelessWidget {
  const _ActiveChip({required this.id, required this.text, required this.onClear, this.onTap});
  final String id;
  final String text;
  final VoidCallback onClear;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return MouseRegion(
      cursor: onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
      child: GestureDetector(
        key: ValueKey('jira-active-$id'),
        onTap: onTap,
        child: Container(
          height: 24,
          constraints: const BoxConstraints(maxWidth: 260),
          padding: const EdgeInsets.only(left: 10, right: 6),
          decoration: BoxDecoration(color: jiraBlue.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(12)),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12, color: p.fg)),
              ),
              const SizedBox(width: 4),
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  key: ValueKey('jira-active-$id-clear'),
                  onTap: onClear,
                  child: Tooltip(message: L.jiraClearChip, child: Icon(Icons.close, size: 12, color: p.faint)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 머리 줄의 제목·키 검색칸. 바꾸면 컨트롤러가 300ms 뒤 한 번 검색한다.
class JiraSearchField extends StatefulWidget {
  const JiraSearchField({super.key, required this.ws});
  final JiraWorkspaceController ws;

  @override
  State<JiraSearchField> createState() => _JiraSearchFieldState();
}

class _JiraSearchFieldState extends State<JiraSearchField> {
  late final _text = TextEditingController(text: widget.ws.chips.text);

  @override
  void didUpdateWidget(JiraSearchField old) {
    super.didUpdateWidget(old);
    // 목록을 바꾸면 컨트롤러가 칩을 비운다. 입력칸도 따라 비운다.
    if (widget.ws.chips.text != _text.text && widget.ws.chips.text.isEmpty) _text.clear();
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final ws = widget.ws;
    return SizedBox(
      height: 26,
      child: TextField(
        key: const ValueKey('jira-search'),
        controller: _text,
        onChanged: (v) => ws.setChips(ws.chips.copyWith(text: v)),
        style: F.text(size: 12, color: p.fg),
        cursorColor: p.accent,
        decoration: InputDecoration(
          isDense: true,
          hintText: L.jiraSearchHint,
          hintStyle: F.text(size: 12, color: p.faint),
          prefixIcon: Icon(Icons.search, size: 14, color: p.faint),
          prefixIconConstraints: const BoxConstraints(minWidth: 26),
          contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(6),
            borderSide: BorderSide(color: p.lineStrong),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(6),
            borderSide: BorderSide(color: p.accent),
          ),
        ),
      ),
    );
  }
}

Set<String> _toggle(Set<String> s, String k) => s.contains(k) ? ({...s}..remove(k)) : {...s, k};

/// 검색칸 + 체크 목록. 고를 때마다 바로 칩을 바꾼다(검색은 컨트롤러가 300ms 뒤 한 번).
class _CheckList extends StatefulWidget {
  const _CheckList({this.options = const [], this.groups, required this.selected, required this.onToggle});
  final List<(String id, String label)> options;
  final List<(String title, List<(String id, String label)> options)>? groups;
  final Set<String> Function() selected;
  final ValueChanged<String> onToggle;

  @override
  State<_CheckList> createState() => _CheckListState();
}

class _CheckListState extends State<_CheckList> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final sel = widget.selected();
    final q = _q.toLowerCase();
    bool match((String, String) o) => q.isEmpty || o.$2.toLowerCase().contains(q);
    final groups = widget.groups ?? [('', widget.options)];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PopupSearch(onChanged: (v) => setState(() => _q = v)),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final g in groups) ...[
                if (g.$1.isNotEmpty) JiraPopupGroup(g.$1),
                for (final o in g.$2.where(match))
                  JiraPopupRow(
                    key: ValueKey('jira-opt-${o.$1}'),
                    label: o.$2,
                    checked: sel.contains(o.$1),
                    onTap: () => setState(() => widget.onToggle(o.$1)),
                  ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _PopupSearch extends StatelessWidget {
  const _PopupSearch({required this.onChanged});
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: SizedBox(
        height: 28,
        child: TextField(
          key: const ValueKey('jira-popup-search'),
          autofocus: true,
          onChanged: onChanged,
          style: F.text(size: 12, color: p.fg),
          cursorColor: p.accent,
          decoration: InputDecoration(
            isDense: true,
            hintText: L.jiraFilterSearch,
            hintStyle: F.text(size: 12, color: p.faint),
            prefixIcon: Icon(Icons.search, size: 14, color: p.faint),
            prefixIconConstraints: const BoxConstraints(minWidth: 26),
            contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(5), borderSide: BorderSide(color: p.line)),
            focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(5), borderSide: BorderSide(color: p.accent)),
          ),
        ),
      ),
    );
  }
}

/// 사람 칩: "나"를 맨 위에, 이어 친 글자로 사람을 찾는다(250ms 디바운스).
class _PeopleList extends StatefulWidget {
  const _PeopleList({required this.ws});
  final JiraWorkspaceController ws;

  @override
  State<_PeopleList> createState() => _PeopleListState();
}

class _PeopleListState extends State<_PeopleList> {
  Timer? _timer;
  List<JiraUser> _found = const [];
  int _gen = 0;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _changed(String q) {
    _timer?.cancel();
    final gen = ++_gen;
    if (q.trim().isEmpty) {
      setState(() => _found = const []);
      return;
    }
    _timer = Timer(const Duration(milliseconds: 250), () async {
      final list = await widget.ws.searchUsers(q);
      if (mounted && gen == _gen) setState(() => _found = list);
    });
  }

  void _toggle(String id, String name) {
    final ws = widget.ws;
    ws.personNames[id] = name;
    setState(() => ws.setChips(ws.chips.copyWith(people: _toggleSet(ws.chips.people, id))));
  }

  Set<String> _toggleSet(Set<String> s, String k) => s.contains(k) ? ({...s}..remove(k)) : {...s, k};

  @override
  Widget build(BuildContext context) {
    final ws = widget.ws;
    final sel = ws.chips.people;
    final picked = [
      for (final id in sel)
        if (id != JiraChips.meId && !_found.any((u) => u.id == id)) JiraUser(id: id, name: ws.personNames[id] ?? id),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PopupSearch(onChanged: _changed),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            children: [
              JiraPopupRow(
                key: const ValueKey('jira-person-me'),
                label: L.jiraMe,
                checked: sel.contains(JiraChips.meId),
                onTap: () => _toggle(JiraChips.meId, L.jiraMe),
              ),
              for (final u in [...picked, ..._found])
                JiraPopupRow(
                  key: ValueKey('jira-person-${u.id}'),
                  label: u.name,
                  checked: sel.contains(u.id),
                  onTap: () => _toggle(u.id, u.name),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
