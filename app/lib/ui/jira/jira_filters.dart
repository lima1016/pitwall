// 필터 칩과 드롭다운 (spec §5.3, 목업 B). 칩마다 검색칸 + 체크 목록. 바꾸면 컨트롤러가 300ms 뒤 한 번 검색한다.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../api/jira_types.dart';
import '../../i18n/strings.dart';
import '../../state/jira_query.dart';
import '../../state/jira_workspace.dart';
import '../../theme/tokens.dart';
import '../jira_view.dart' show jiraBlue;
import 'jira_common.dart';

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

/// 빠른 보기 칩 줄 (J3, spec 2026-12-02-jira-easy §4). 켜고 끄며, 켠 칩의 JQL이 목록 JQL에 AND로 붙는다.
/// 개수는 보이지 않는다(칩마다 요청이 생긴다). 멈춤 조건이 없으면 [멈춘 이슈]는 흐리고 누를 수 없다.
class JiraQuickBar extends StatelessWidget {
  const JiraQuickBar({super.key, required this.ws});
  final JiraWorkspaceController ws;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final stalled = ws.stalled;
    Widget chip(JiraQuick q) {
      final on = ws.quick.contains(q);
      final enabled = q.clause(stalled: stalled) != null;
      final box = Opacity(
        opacity: enabled ? 1 : 0.45,
        child: Container(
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
              if (on) ...[const Icon(Icons.check, size: 12, color: jiraBlue), const SizedBox(width: 4)],
              Flexible(
                child: Text(
                  quickLabel(q),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 12, weight: on ? 590 : 400, color: on ? p.fg : p.fg2),
                ),
              ),
            ],
          ),
        ),
      );
      if (!enabled) return Tooltip(key: ValueKey('jira-quick-${q.name}'), message: L.jiraQuickStalledOff, child: box);
      return Semantics(
        button: true,
        toggled: on,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            key: ValueKey('jira-quick-${q.name}'),
            onTap: () => ws.setQuick(on ? ({...ws.quick}..remove(q)) : {...ws.quick, q}),
            child: box,
          ),
        ),
      );
    }

    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final q in JiraQuick.values) chip(q),
        if (ws.canGroupByEpic)
          Semantics(
            button: true,
            toggled: ws.epicGroups,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                key: const ValueKey('jira-quick-epic'),
                onTap: () => ws.setEpicGroups(!ws.epicGroups),
                child: Container(
                  height: 26,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: ws.epicGroups ? jiraBlue.withValues(alpha: 0.14) : p.surface2,
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(color: ws.epicGroups ? jiraBlue : p.lineStrong),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.account_tree_outlined, size: 12, color: ws.epicGroups ? jiraBlue : p.faint),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          L.jiraEpicGroup,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: F.text(size: 12, weight: ws.epicGroups ? 590 : 400, color: ws.epicGroups ? p.fg : p.fg2),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 칩 줄. 칩이 감싸지면(Wrap) 좁은 화면에서도 넘치지 않는다.
class JiraChipsBar extends StatefulWidget {
  const JiraChipsBar({super.key, required this.ws});
  final JiraWorkspaceController ws;

  @override
  State<JiraChipsBar> createState() => _JiraChipsBarState();
}

class _JiraChipsBarState extends State<JiraChipsBar> {
  late final _text = TextEditingController(text: widget.ws.chips.text);

  @override
  void didUpdateWidget(JiraChipsBar old) {
    super.didUpdateWidget(old);
    // 목록을 바꾸면 컨트롤러가 칩을 비운다. 입력칸도 따라 비운다.
    if (widget.ws.chips.text != _text.text && widget.ws.chips.text.isEmpty) _text.clear();
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  JiraWorkspaceController get ws => widget.ws;
  JiraChips get c => ws.chips;

  String _names(Iterable<String> v) => v.join(', ');

  @override
  Widget build(BuildContext context) {
    final fields = ws.fields;
    final people = ws.base.peopleField == 'reporter' ? L.jiraChipReporter : L.jiraChipAssignee;
    final statusValue = [
      ...c.categories.map(categoryLabel),
      ...c.statuses,
    ];
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _Chip(
          id: 'project',
          label: L.jiraChipProject,
          value: c.projects.isEmpty ? null : _names(c.projects),
          onClear: () => ws.setChips(c.copyWith(projects: {})),
          popup: (ctx) => _CheckList(
            options: [for (final p in fields.projects) (p.key, '${p.key} · ${p.name}')],
            selected: () => ws.chips.projects,
            onToggle: (k) => ws.setChips(ws.chips.copyWith(projects: _toggle(ws.chips.projects, k))),
          ),
        ),
        _Chip(
          id: 'status',
          label: L.jiraChipStatus,
          value: statusValue.isEmpty ? null : statusValue.join(', '),
          onClear: () => ws.setChips(c.copyWith(categories: {}, statuses: {})),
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
        _Chip(
          id: 'type',
          label: L.jiraChipType,
          value: c.issueTypes.isEmpty ? null : _names(c.issueTypes),
          onClear: () => ws.setChips(c.copyWith(issueTypes: {})),
          popup: (ctx) => _CheckList(
            options: [for (final t in fields.issueTypes) (t.name, t.name)],
            selected: () => ws.chips.issueTypes,
            onToggle: (k) => ws.setChips(ws.chips.copyWith(issueTypes: _toggle(ws.chips.issueTypes, k))),
          ),
        ),
        _Chip(
          id: 'priority',
          label: L.jiraChipPriority,
          value: c.priorities.isEmpty ? null : _names(c.priorities),
          onClear: () => ws.setChips(c.copyWith(priorities: {})),
          popup: (ctx) => _CheckList(
            options: [for (final t in fields.priorities) (t.name, t.name)],
            selected: () => ws.chips.priorities,
            onToggle: (k) => ws.setChips(ws.chips.copyWith(priorities: _toggle(ws.chips.priorities, k))),
          ),
        ),
        _Chip(
          id: 'people',
          label: people,
          value: c.people.isEmpty
              ? null
              : _names(c.people.map((id) => id == JiraChips.meId ? L.jiraMe : (ws.personNames[id] ?? id))),
          onClear: () => ws.setChips(c.copyWith(people: {})),
          popup: (ctx) => _PeopleList(ws: ws),
        ),
        _Chip(
          id: 'updated',
          label: L.jiraChipUpdated,
          value: c.updated == JiraUpdated.any ? null : updatedLabel(c.updated),
          onClear: () => ws.setChips(c.copyWith(updated: JiraUpdated.any)),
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
        SizedBox(
          width: 180,
          height: 26,
          child: TextField(
            key: const ValueKey('jira-search'),
            controller: _text,
            onChanged: (v) => ws.setChips(ws.chips.copyWith(text: v)),
            style: F.text(size: 12, color: context.pal.fg),
            cursorColor: context.pal.accent,
            decoration: InputDecoration(
              isDense: true,
              hintText: L.jiraSearchHint,
              hintStyle: F.text(size: 12, color: context.pal.faint),
              prefixIcon: Icon(Icons.search, size: 14, color: context.pal.faint),
              prefixIconConstraints: const BoxConstraints(minWidth: 26),
              contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(6),
                borderSide: BorderSide(color: context.pal.lineStrong),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(6),
                borderSide: BorderSide(color: context.pal.accent),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

Set<String> _toggle(Set<String> s, String k) => s.contains(k) ? ({...s}..remove(k)) : {...s, k};

class _Chip extends StatelessWidget {
  const _Chip({required this.id, required this.label, required this.value, required this.onClear, required this.popup});
  final String id;
  final String label;
  final String? value;
  final VoidCallback onClear;
  final WidgetBuilder popup;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final set = value != null;
    return Builder(
      builder: (anchor) => MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          key: ValueKey('jira-chip-$id'),
          onTap: () => showJiraPopup<void>(anchor, builder: popup, width: 230),
          child: Container(
            height: 26,
            constraints: const BoxConstraints(maxWidth: 240),
            padding: const EdgeInsets.symmetric(horizontal: 9),
            decoration: BoxDecoration(
              color: set ? jiraBlue.withValues(alpha: 0.14) : p.surface2,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: set ? jiraBlue : p.lineStrong),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(set ? '$label: ' : label, style: F.text(size: 12, color: set ? p.fg : p.fg2)),
                if (set)
                  Flexible(
                    child: Text(
                      value!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: F.text(size: 12, weight: 600, color: jiraBlue),
                    ),
                  )
                else
                  Icon(Icons.expand_more, size: 14, color: p.faint),
                if (set) ...[
                  const SizedBox(width: 4),
                  GestureDetector(
                    key: ValueKey('jira-chip-$id-clear'),
                    onTap: onClear,
                    child: Tooltip(message: L.jiraClearChip, child: Icon(Icons.close, size: 12, color: p.faint)),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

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
