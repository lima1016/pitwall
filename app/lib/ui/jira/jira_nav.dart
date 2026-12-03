// Jira 작업 공간 왼쪽 (spec §5.2, 목업 A): 사이트, 알림, 내 이슈(담당·등록·멘션·지켜보기), 즐겨찾기 필터, 저장한 필터.
// J3부터 앱 사이드바 자리에 들어간다 (spec 2026-12-02-jira-easy §2.6, ui/jira_view.dart `JiraScreenNav`).

import 'package:material_ui/material_ui.dart';

import '../../i18n/strings.dart';
import '../../state/jira_notices.dart';
import '../../state/jira_query.dart';
import '../../state/jira_team.dart';
import '../../state/jira_workspace.dart';
import '../../theme/tokens.dart';
import '../common.dart';
import '../dialog_kit.dart';
import '../jira_view.dart' show jiraBlue;
import 'jira_common.dart';
import 'jira_team.dart' show teamBoardName;

/// 사이드바 자리에 들어간다 (spec jira-easy §2.6 "사이드바 하나"). 맨 위에 [header](화면 메뉴)를 같이 스크롤한다.
class JiraNavPane extends StatelessWidget {
  const JiraNavPane({
    super.key,
    required this.ws,
    required this.notices,
    this.header = const [],
    this.team,
    this.onTeam,
    this.onPickBoards,
  });
  final JiraWorkspaceController ws;
  final JiraNotices notices;

  /// 목록 맨 위 (사이드바 화면 메뉴).
  final List<Widget> header;

  /// 목록 여백 (사이드바 목록과 같다).
  static const padding = EdgeInsets.fromLTRB(8, 10, 8, 10);

  /// 팀 현황 (J3). 없으면 "팀" 묶음이 없다.
  final JiraTeamController? team;

  /// 팀 보드를 고른다 (그 보드를 센다).
  final ValueChanged<int>? onTeam;

  /// [＋ 보드]: 보드 고르기 창.
  final VoidCallback? onPickBoards;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final c = ws.counts;
    Widget mine(JiraMine m, IconData icon, String label, int? count) => _NavItem(
      id: 'mine-${m.name}',
      icon: icon,
      label: label,
      count: count,
      on: ws.nav == JiraNavMine(m),
      onTap: () => ws.selectNav(JiraNavMine(m)),
    );
    return Container(
      color: p.panel,
      child: ListView(
        padding: padding,
        children: [
          ...header,
          _SitePicker(ws: ws),
          const SizedBox(height: 8),
          _NavItem(
            id: 'mywork',
            icon: Icons.person_outline,
            label: L.jiraNavMyWork,
            on: ws.nav is JiraNavMyWork,
            onTap: () => ws.selectNav(const JiraNavMyWork()),
          ),
          ListenableBuilder(
            listenable: notices,
            builder: (context, _) => _NavItem(
              id: 'notices',
              icon: Icons.notifications_none,
              label: L.jiraNavNotices,
              count: notices.unread > 0 ? notices.unread : null,
              dot: notices.unread > 0,
              on: ws.nav is JiraNavNotices,
              onTap: () => ws.selectNav(const JiraNavNotices()),
            ),
          ),
          JiraSection(L.jiraMyIssues),
          mine(JiraMine.assigned, Icons.radio_button_checked, L.jiraMineAssigned, c.assigned),
          mine(JiraMine.reported, Icons.edit_outlined, L.jiraMineReported, c.reported),
          mine(
            JiraMine.mentioned,
            Icons.alternate_email,
            L.jiraMineMentioned,
            ws.nav == const JiraNavMine(JiraMine.mentioned) && !ws.loading ? ws.rows.length : null,
          ),
          mine(JiraMine.watching, Icons.visibility_outlined, L.jiraMineWatching, c.watching),
          if (team case final t?)
            ListenableBuilder(
              listenable: t,
              builder: (context, _) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  JiraSection(L.jiraNavTeam),
                  for (final id in t.selectedBoards)
                    _NavItem(
                      id: 'team-$id',
                      icon: Icons.groups_outlined,
                      label: teamBoardName(t, id),
                      on: ws.nav == JiraNavTeam(id),
                      onTap: () => onTeam?.call(id),
                      trailing: PwIconButton(
                        key: ValueKey('jira-team-remove-$id'),
                        icon: Icons.close,
                        tooltip: L.jiraTeamRemove,
                        onPressed: () => t.removeBoard(id),
                      ),
                    ),
                  _NavItem(
                    id: 'team-pick',
                    icon: Icons.add,
                    label: L.jiraTeamPick,
                    faint: true,
                    onTap: () => onPickBoards?.call(),
                  ),
                ],
              ),
            ),
          if (ws.filters.isNotEmpty) ...[
            JiraSection(L.jiraFavFilters),
            for (final f in ws.filters)
              _NavItem(
                id: 'filter-${f.id}',
                icon: Icons.star,
                iconColor: p.hot,
                label: f.name,
                on: ws.nav == JiraNavFilter(f),
                onTap: () => ws.selectNav(JiraNavFilter(f)),
              ),
          ],
          JiraSection(L.jiraSavedViews),
          for (final v in ws.siteViews)
            _NavItem(
              id: 'view-${v.name}',
              icon: Icons.filter_alt_outlined,
              label: v.name,
              on: ws.nav == JiraNavView(v),
              onTap: () => ws.selectNav(JiraNavView(v)),
              trailing: _ViewMenu(ws: ws, view: v),
            ),
          if (ws.searchable)
            _NavItem(
              id: 'save-view',
              label: L.jiraSaveView,
              faint: true,
              onTap: () => saveViewDialog(context, ws),
            ),
        ],
      ),
    );
  }
}

/// [＋ 필터 저장]: 이름을 묻고 저장한다 (설정 키는 그대로 `jira_views`).
Future<void> saveViewDialog(BuildContext context, JiraWorkspaceController ws, {JiraSavedView? rename}) =>
    showDialog<void>(context: context, builder: (_) => _ViewNameDialog(ws: ws, rename: rename));

class _ViewNameDialog extends StatefulWidget {
  const _ViewNameDialog({required this.ws, this.rename});
  final JiraWorkspaceController ws;
  final JiraSavedView? rename;

  @override
  State<_ViewNameDialog> createState() => _ViewNameDialogState();
}

class _ViewNameDialogState extends State<_ViewNameDialog> {
  late final _text = TextEditingController(text: widget.rename?.name ?? '');
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    final ws = widget.ws, rename = widget.rename;
    if (rename != null) {
      ws.renameView(rename, _text.text);
      Navigator.of(context).pop();
      return;
    }
    if (ws.views.length >= JiraSavedView.max) {
      setState(() => _error = L.jiraViewsFull);
      return;
    }
    if (ws.saveView(_text.text)) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => PwDialog(
    title: widget.rename == null ? L.jiraSaveViewTitle : L.jiraRename,
    width: 380,
    onClose: () => Navigator.of(context).pop(),
    actions: [
      PwButton(label: L.permCancel, kind: ButtonKind.secondary, onPressed: () => Navigator.of(context).pop()),
      PwButton(key: const ValueKey('jira-view-save'), label: L.jiraSave, onPressed: _submit),
    ],
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        FieldLabel(L.jiraViewName),
        PwTextField(key: const ValueKey('jira-view-name'), controller: _text, autofocus: true, onSubmitted: (_) => _submit()),
        if (_error case final e?) ...[const SizedBox(height: 8), InlineError(e)],
      ],
    ),
  );
}

class _ViewMenu extends StatelessWidget {
  const _ViewMenu({required this.ws, required this.view});
  final JiraWorkspaceController ws;
  final JiraSavedView view;

  @override
  Widget build(BuildContext context) => Builder(
    builder: (anchor) => PwIconButton(
      key: ValueKey('jira-view-menu-${view.name}'),
      icon: Icons.more_horiz,
      tooltip: L.jiraViewMenu,
      onPressed: () => showJiraPopup<void>(
        anchor,
        width: 160,
        builder: (ctx) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            JiraPopupRow(
              key: const ValueKey('jira-view-rename'),
              label: L.jiraRename,
              onTap: () {
                Navigator.of(ctx).pop();
                saveViewDialog(context, ws, rename: view);
              },
            ),
            JiraPopupRow(
              key: const ValueKey('jira-view-delete'),
              label: L.jiraDelete,
              onTap: () {
                Navigator.of(ctx).pop();
                ws.deleteView(view);
              },
            ),
          ],
        ),
      ),
    ),
  );
}

class _SitePicker extends StatelessWidget {
  const _SitePicker({required this.ws});
  final JiraWorkspaceController ws;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final site = ws.site;
    final many = ws.sites.length > 1;
    final box = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(R.sm), border: Border.all(color: p.line)),
      child: Row(
        children: [
          const JiraMark(size: 13),
          const SizedBox(width: 6),
          Expanded(
            child: Text(site?.title ?? '…', maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 12.5, color: p.fg)),
          ),
          if (many) Icon(Icons.expand_more, size: 14, color: p.faint),
        ],
      ),
    );
    if (!many) return box;
    return Builder(
      builder: (anchor) => MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          key: const ValueKey('jira-site-picker'),
          onTap: () => showJiraPopup<void>(
            anchor,
            width: 200,
            builder: (ctx) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final s in ws.sites)
                  JiraPopupRow(
                    label: s.title,
                    checked: s.siteId == site?.siteId,
                    onTap: () {
                      Navigator.of(ctx).pop();
                      ws.setSite(s.siteId);
                    },
                  ),
              ],
            ),
          ),
          child: box,
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.id,
    required this.label,
    required this.onTap,
    this.on = false,
    this.count,
    this.icon,
    this.iconColor,
    this.dot = false,
    this.faint = false,
    this.trailing,
  });
  final String id;
  final String label;
  final VoidCallback onTap;
  final bool on;
  final int? count;
  final IconData? icon;
  final Color? iconColor;
  final bool dot;
  final bool faint;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.only(bottom: 1),
      child: PwPressable(
        key: ValueKey('jira-nav-$id'),
        onPressed: onTap,
        selected: on,
        semanticLabel: label,
        color: on ? jiraBlue.withValues(alpha: 0.14) : const Color(0x00000000),
        radius: R.sm,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        child: Row(
          children: [
            if (icon != null) ...[Icon(icon, size: 13, color: iconColor ?? p.muted), const SizedBox(width: 7)],
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: F.text(size: 12.5, color: faint ? p.faint : (on ? p.fg : p.fg2)),
              ),
            ),
            if (dot) ...[
              Container(width: 7, height: 7, decoration: const BoxDecoration(color: jiraBlue, shape: BoxShape.circle)),
              const SizedBox(width: 6),
            ],
            if (count != null) Text('$count', style: F.text(size: 11.5, color: p.faint)),
            ?trailing,
          ],
        ),
      ),
    );
  }
}
