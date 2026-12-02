// 보드("전체 세션"·프로젝트 보드) 오른쪽 worktree 패널 (DESIGN.md 13장 2026-12-01 M6.9 피드백).
// 크게 보기의 오른쪽 패널(right_panel.dart)을 세션 없이 쓴다: [worktree] 탭만, 탭 자리에 제목.
// 사이드바에서 프로젝트를 골랐으면 그 프로젝트만, 아니면 모든 프로젝트를 묶어 보인다 (M6.1 "모든 프로젝트 보기").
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
  BoardController get c => widget.controller;

  /// 사이드바에서 고른 프로젝트. 없으면(전체 세션·미분류·대기 필터) 모든 프로젝트.
  ProjectSummary? _project() {
    final filter = c.filter;
    if (filter is! ProjectFilter) return null;
    for (final pr in c.board.projects) {
      if (pr.id == filter.projectId) return pr;
    }
    return null;
  }

  void _setPanel(bool open) {
    c.setRightPanel(open);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    if (c.board.projects.isEmpty) return widget.child;
    final pr = _project();
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= rightPanelAutoMin;
        final opened = c.rightPanel ?? wide;
        final panel = RightPanel(
          key: const ValueKey('board-right-panel'),
          controller: c,
          projectId: pr?.id,
          allProjects: pr == null,
          session: null,
          onCollapse: () => _setPanel(false),
          showCollapse: wide,
          header: _Title(project: pr),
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

/// 패널 머리 제목: "worktree", 프로젝트 하나면 "worktree · 〈프로젝트〉".
class _Title extends StatelessWidget {
  const _Title({required this.project});
  final ProjectSummary? project;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final pr = project;
    return Row(
      key: const ValueKey('right-panel-title'),
      children: [
        Text(L.gitWorktrees, style: F.text(size: 12, color: p.muted)),
        if (pr != null) ...[
          Text(' · ', style: F.text(size: 12, color: p.faint)),
          Flexible(
            child: Text(
              pr.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: F.text(size: 12.5, weight: 590, color: p.fg),
            ),
          ),
        ],
      ],
    );
  }
}
