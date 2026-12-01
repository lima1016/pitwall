// 보드("전체 세션"·프로젝트 보드) 오른쪽 worktree 패널 (DESIGN.md 13장 2026-12-01 M6.9 피드백).
// 크게 보기의 오른쪽 패널(right_panel.dart)을 세션 없이 쓴다: [worktree] 탭만, 탭 자리에 프로젝트 고르기.
// 펴고 접은 상태는 크게 보기와 같은 `BoardController.rightPanel`을 쓴다(넓으면 처음에 펴짐).

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/board_state.dart';
import '../theme/tokens.dart';
import 'right_panel.dart';

class BoardWithWorktrees extends StatefulWidget {
  const BoardWithWorktrees({super.key, required this.controller, required this.child});
  final BoardController controller;

  /// 보드 본문.
  final Widget child;

  @override
  State<BoardWithWorktrees> createState() => _BoardWithWorktreesState();
}

class _BoardWithWorktreesState extends State<BoardWithWorktrees> {
  /// 사용자가 패널에서 고른 프로젝트. 사이드바 필터가 바뀌면 그 프로젝트를 따른다.
  String? _picked;
  BoardFilter? _filterSeen;

  BoardController get c => widget.controller;

  /// 보일 프로젝트: 고른 것 → 사이드바 프로젝트 필터 → 첫 프로젝트.
  ProjectSummary? _project() {
    final projects = c.board.projects;
    if (projects.isEmpty) return null;
    final filter = c.filter;
    if (filter != _filterSeen) {
      _filterSeen = filter;
      if (filter is ProjectFilter) _picked = filter.projectId;
    }
    for (final pr in projects) {
      if (pr.id == _picked) return pr;
    }
    return projects.first;
  }

  void _setPanel(bool open) {
    c.setRightPanel(open);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final pr = _project();
    if (pr == null) return widget.child;
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= rightPanelAutoMin;
        final opened = c.rightPanel ?? wide;
        final panel = RightPanel(
          key: const ValueKey('board-right-panel'),
          controller: c,
          projectId: pr.id,
          session: null,
          onCollapse: () => _setPanel(false),
          showCollapse: wide,
          header: _ProjectPicker(
            projects: c.board.projects,
            current: pr,
            onPick: (id) => setState(() => _picked = id),
          ),
        );
        if (opened && wide) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [Expanded(child: widget.child), panel],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(child: widget.child),
                  // 좁은 창에서 펴면 보드 위에 겹친다.
                  if (opened)
                    Positioned(
                      top: 0,
                      bottom: 0,
                      right: 0,
                      child: DecoratedBox(
                        decoration: const BoxDecoration(
                          boxShadow: [BoxShadow(color: Color(0x40000000), blurRadius: 16)],
                        ),
                        child: panel,
                      ),
                    ),
                ],
              ),
            ),
            RightPanelRail(opened: opened, onExpand: () => _setPanel(!opened)),
          ],
        );
      },
    );
  }
}

/// 패널 머리의 프로젝트 고르기: "worktree · 〈프로젝트〉 ▾". 누르면 등록된 프로젝트 목록.
class _ProjectPicker extends StatelessWidget {
  const _ProjectPicker({required this.projects, required this.current, required this.onPick});
  final List<ProjectSummary> projects;
  final ProjectSummary current;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Align(
      alignment: Alignment.centerLeft,
      child: PopupMenuButton<String>(
        key: const ValueKey('right-panel-project'),
        tooltip: L.rpPickProject,
        onSelected: onPick,
        position: PopupMenuPosition.under,
        itemBuilder: (context) => [
          for (final pr in projects)
            PopupMenuItem<String>(
              value: pr.id,
              child: Text(pr.name, style: F.text(size: 13, weight: pr.id == current.id ? 590 : 400, color: p.fg)),
            ),
        ],
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(L.gitWorktrees, style: F.text(size: 12, color: p.muted)),
              Text(' · ', style: F.text(size: 12, color: p.faint)),
              Flexible(
                child: Text(
                  current.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 12.5, weight: 590, color: p.fg),
                ),
              ),
              Icon(Icons.arrow_drop_down, size: 18, color: p.muted),
            ],
          ),
        ),
      ),
    );
  }
}
