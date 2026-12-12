// 사이드바 팀 (DESIGN.md 4.9): 프로젝트 안, 그룹과 같은 높이의 ◆ 팀 줄(누르면 가운데에 채널) + 그 아래 팀원 줄 + [+ 팀원].
// 줄 모양은 그룹 줄(`SidebarGroupHeader`)·세션 줄(`SidebarSessionRow`)을 그대로 쓴다. 동작은 사이드바가 잇는다.
// 사이드바 세션을 팀 위에 놓으면 넣는다. observed·끝난 세션은 거부 표시만 하고 놓이지 않는다.

import 'package:material_ui/material_ui.dart';

import '../api/team_types.dart';
import '../api/types.dart';
import '../i18n/strings.dart';
import '../theme/tokens.dart';
import 'dialog_kit.dart' show PwPressable;
import 'jira_view.dart' show UnreadBadge;
import 'new_session_dialog.dart' show pwMenuItemStyle;
import 'sidebar_tree.dart';

/// 팀에 넣을 수 있는 세션: 같은 프로젝트, 어느 팀에도 없고, pitwall이 띄웠고 살아 있는 Claude Code.
bool canJoinTeam(Team team, Session s) =>
    s.projectId == team.projectId &&
    s.team == null &&
    s.isOwned &&
    s.agent == Agent.claude &&
    !s.status.isFinished;

/// 팀 하나: 팀 줄, 펼쳤으면 팀원 줄들과 [+ 팀원]. 묶음 전체가 세션을 놓는 자리다.
class SidebarTeam extends StatelessWidget {
  const SidebarTeam({
    super.key,
    required this.team,
    required this.members,
    required this.unread,
    required this.expanded,
    required this.guideColor,
    required this.onToggle,
    required this.onOpen,
    this.selected = false,
    required this.onAddMember,
    required this.onRename,
    required this.onDelete,
    required this.onDropSession,
    required this.memberRow,
  });
  final Team team;
  final List<Session> members;
  final int unread;
  final bool expanded;
  final Color guideColor;
  final VoidCallback onToggle;

  /// 팀 줄 누르기: 가운데에 팀 채널을 연다. 화살표만 [onToggle].
  final VoidCallback onOpen;

  /// 지금 가운데에 이 팀 채널이 보인다.
  final bool selected;
  final VoidCallback onAddMember;
  final VoidCallback onRename;
  final VoidCallback onDelete;
  final void Function(Session s) onDropSession;

  /// 팀원 한 줄 (사이드바의 세션 줄, 한 단계 들인 것).
  final Widget Function(Session s) memberRow;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final header = SidebarGroupHeader(
      key: ValueKey('team-head-${team.id}'),
      label: team.name,
      live: 0,
      guideColor: guideColor,
      expanded: expanded,
      onToggle: onToggle,
      onOpen: onOpen,
      selected: selected,
      icon: SizedBox(
        width: 14,
        child: Text(
          '◆',
          textAlign: TextAlign.center,
          style: F.text(size: 11, color: p.muted).copyWith(height: 1),
        ),
      ),
      trailing: unread > 0
          ? KeyedSubtree(
              key: ValueKey('team-unread-${team.id}'),
              child: UnreadBadge(count: unread),
            )
          : null,
      menu: [
        MenuItemButton(
          style: pwMenuItemStyle(context),
          leadingIcon: const Icon(Icons.edit_outlined, size: 15),
          onPressed: onRename,
          child: Text(L.tabRename),
        ),
        MenuItemButton(
          style: pwMenuItemStyle(context, danger: true),
          leadingIcon: const Icon(Icons.delete_outline, size: 15),
          onPressed: onDelete,
          child: Text(L.teamDelete),
        ),
      ],
    );
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        if (expanded) ...[
          for (final s in members) memberRow(s),
          TeamAddMemberRow(key: ValueKey('team-add-${team.id}'), guideColor: guideColor, onPressed: onAddMember),
        ],
      ],
    );
    return DragTarget<SidebarSessionDrag>(
      onWillAcceptWithDetails: (d) => canJoinTeam(team, d.data.session),
      onAcceptWithDetails: (d) => onDropSession(d.data.session),
      builder: (context, candidates, rejected) {
        final accept = candidates.isNotEmpty;
        // 거부: 같은 프로젝트인데 넣을 수 없는 세션(observed·끝남). 이미 이 팀인 세션은 아무 표시 없다.
        final refused = rejected.any(
          (r) => r is SidebarSessionDrag && r.session.projectId == team.projectId && r.session.team != team.id,
        );
        // 위젯 구조는 늘 같게 둔다(바뀌면 끌기가 끊긴다). 거부 테두리는 Stack 뒤에 얹는다.
        return Stack(
          children: [
            DecoratedBox(
              position: DecorationPosition.background,
              decoration: BoxDecoration(
                color: accept ? p.accent.withValues(alpha: 0.10) : null,
                borderRadius: BorderRadius.circular(R.sm),
              ),
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: accept
                    ? BoxDecoration(
                        borderRadius: BorderRadius.circular(R.sm),
                        border: Border.all(color: p.accent),
                      )
                    : const BoxDecoration(),
                child: column,
              ),
            ),
            if (refused)
              Positioned.fill(
                child: IgnorePointer(
                  child: Container(
                    key: ValueKey('team-drop-refused-${team.id}'),
                    decoration: BoxDecoration(
                      color: p.bad.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(R.sm),
                      border: Border.all(color: p.bad.withValues(alpha: 0.6)),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// 펼친 팀 맨 아래 흐린 [+ 팀원] 줄. 세션 줄과 같은 높이·들임.
class TeamAddMemberRow extends StatelessWidget {
  const TeamAddMemberRow({super.key, required this.guideColor, required this.onPressed});
  final Color guideColor;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.only(bottom: 1),
      child: SidebarGuide(
        color: guideColor,
        inset: groupInset,
        child: PwPressable(
          onPressed: onPressed,
          semanticLabel: L.teamAddMember,
          padding: const EdgeInsets.fromLTRB(S.s2, 5, 6, 5),
          child: Row(
            children: [
              SizedBox(width: 12, height: 12, child: Icon(Icons.add, size: 12, color: p.faint)),
              const SizedBox(width: S.s2 - 1),
              Expanded(
                child: Text(
                  L.teamAddMember,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 12.5, color: p.faint),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
