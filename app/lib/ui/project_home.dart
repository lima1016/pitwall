// 프로젝트 빈 화:
// 살아 있는 세션이 없는 프로젝트를 누르면 터미널 자리에 보인다. [바로 시작] [새 worktree로…].
// 둘 다 사용자가 눌렀을 때만 보내고, 만든 세션은 `createSession` → `openSession`으로 터미널이 바로 열린다.

import 'package:material_ui/material_ui.dart';

import '../api/launch_types.dart' show LaunchLocation;
import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../theme/tokens.dart';
import 'agent_logo.dart';
import 'common.dart';
import 'dialog_kit.dart' show InlineError;
import 'focus_screen.dart' show NewTabMenuButton;
import 'new_session_dialog.dart';
import 'starting_tab.dart';

/// 상단 바 왼쪽: 프로젝트 이름.
/// 빈 프로젝트 머리 줄: 이름, 그리고 칸 탭 줄처럼 [+](메인 폴더에서 바로 시작)·[v].
class ProjectHomeHeader extends StatelessWidget {
  const ProjectHomeHeader({super.key, required this.project, required this.controller});
  final ProjectSummary project;
  final BoardController controller;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      children: [
        const SizedBox(width: S.s2),
        Icon(Icons.folder_outlined, size: 15, color: p.muted),
        const SizedBox(width: S.s2),
        Flexible(
          child: Text(
            project.name,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: F.title(size: 14, weight: 590, color: p.fg),
          ),
        ),
        const SizedBox(width: S.s2),
        for (final (i, agent) in controller.startingIn(project.id).indexed)
          StartingTab(agent, key: ValueKey('home-starting-$i')),
        AgentMenu(
          onStart: (agent) => controller.quickStart(project, agent: agent),
          builder: (context, toggle) => PwIconButton(
            key: const ValueKey('home-tab-new'),
            icon: Icons.add,
            tooltip: L.focusNewTab,
            onPressed: toggle,
          ),
        ),
        NewTabMenuButton(
          buttonKey: const ValueKey('home-tab-new-menu'),
          menu: (
            worktree: () => showNewSessionDialog(
              context,
              controller,
              projectId: project.id,
              initialLocation: LaunchLocation.newWorktree,
            ),
            past: () => controller.openPastConversation(project),
          ),
        ),
      ],
    );
  }
}

class ProjectHome extends StatefulWidget {
  const ProjectHome({super.key, required this.controller, required this.project});
  final BoardController controller;
  final ProjectSummary project;

  @override
  State<ProjectHome> createState() => _ProjectHomeState();
}

class _ProjectHomeState extends State<ProjectHome> {
  String? _error;

  @override
  void didUpdateWidget(ProjectHome old) {
    super.didUpdateWidget(old);
    if (old.project.id != widget.project.id) _error = null;
  }

  /// [바로 시작]: 탭 줄 [+]와 같은 요청(메인 폴더, 첫 지시 없음). 누를 때만 보낸다.
  Future<void> _quickStart(Agent agent) async {
    setState(() => _error = null);
    widget.controller.rememberAgent(agent);
    try {
      await widget.controller.createSession(widget.controller.quickRequest(widget.project.id, agent: agent));
    } on Object catch (e) {
      if (mounted) setState(() => _error = L.newFailed(widget.controller.errorText(e)));
    }
  }

  void _newWorktree() {
    setState(() => _error = null);
    showNewSessionDialog(context, widget.controller, projectId: widget.project.id);
  }

  @override
  Widget build(BuildContext context) {
    final pr = widget.project;
    final finished = widget.controller.board.sessions.where((s) => s.projectId == pr.id && s.status.isFinished).length;
    // 같은 빈 상태 위: 프로젝트 이름, 경로(mono), 안내, 시작 버튼.
    return EmptyState(
      key: const ValueKey('project-home'),
      icon: Icons.terminal_rounded,
      title: pr.name,
      caption: pr.path,
      lines: [finished > 0 ? L.projectHomeFinished(finished) : L.projectHomeEmpty, L.projectHomeHint],
      action: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
              Wrap(
                alignment: WrapAlignment.center,
                spacing: S.s2,
                runSpacing: S.s2,
                children: [
                  Tooltip(
                    message: L.projectHomeQuickStartTip,
                    waitDuration: const Duration(milliseconds: 600),
                    child: AgentMenu(
                      onStart: _quickStart,
                      builder: (context, toggle) => PwButton(
                        key: const ValueKey('home-quick-start'),
                        label: L.projectHomeQuickStart,
                        icon: Icons.play_arrow_rounded,
                        onPressed: toggle,
                      ),
                    ),
                  ),
                  Tooltip(
                    message: L.projectHomeNewWorktreeTip,
                    waitDuration: const Duration(milliseconds: 600),
                    child: PwButton(
                      key: const ValueKey('home-new-worktree'),
                      label: L.paneNewWorktree,
                      icon: Icons.call_split,
                      kind: ButtonKind.secondary,
                      onPressed: _newWorktree,
                    ),
                  ),
                ],
              ),
              if (_error case final err?) ...[const SizedBox(height: S.s3), InlineError(err)],
        ],
      ),
    );
  }
}
