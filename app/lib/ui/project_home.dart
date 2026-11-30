// 프로젝트 빈 화면 (DESIGN.md 8.1 "사이드바 트리와 프로젝트 = 터미널"):
// 살아 있는 세션이 없는 프로젝트를 누르면 터미널 자리에 보인다. [바로 시작] [새 worktree로…].
// 둘 다 사용자가 눌렀을 때만 보내고, 만든 세션은 `createSession` → `openSession`으로 터미널이 바로 열린다.

import 'package:material_ui/material_ui.dart';

import '../api/launch_types.dart';
import '../api/types.dart';
import '../i18n/ko.dart';
import '../state/board_controller.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'dialog_kit.dart' show InlineError;
import 'new_session_dialog.dart';

/// 상단 바 왼쪽: 프로젝트 이름.
class ProjectHomeHeader extends StatelessWidget {
  const ProjectHomeHeader({super.key, required this.project});
  final ProjectSummary project;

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
            style: F.text(size: 14, weight: 590, color: p.fg),
          ),
        ),
      ],
    );
  }
}

class ProjectHome extends StatefulWidget {
  const ProjectHome({super.key, required this.controller, required this.project, this.now});
  final BoardController controller;
  final ProjectSummary project;

  /// 새 worktree 브랜치 기본값의 시각 (새 세션 창). 테스트에서 바꿔 끼운다.
  final DateTime Function()? now;

  @override
  State<ProjectHome> createState() => _ProjectHomeState();
}

class _ProjectHomeState extends State<ProjectHome> {
  bool _starting = false;
  String? _error;

  @override
  void didUpdateWidget(ProjectHome old) {
    super.didUpdateWidget(old);
    if (old.project.id != widget.project.id) _error = null;
  }

  /// [바로 시작]: 사이드바 [▶]와 같은 요청(메인 폴더, 첫 지시 없음). 누를 때만 보낸다.
  Future<void> _quickStart() async {
    if (_starting) return;
    setState(() {
      _starting = true;
      _error = null;
    });
    try {
      await widget.controller.createSession(
        CreateSessionRequest(projectId: widget.project.id, location: LaunchLocation.mainFolder),
      );
    } on Object catch (e) {
      if (mounted) setState(() => _error = Ko.newFailed(widget.controller.errorText(e)));
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  void _newWorktree() {
    setState(() => _error = null);
    showNewSessionDialog(context, widget.controller, projectId: widget.project.id, now: widget.now);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final pr = widget.project;
    final finished = widget.controller.board.sessions.where((s) => s.projectId == pr.id && s.status.isFinished).length;
    return Center(
      key: const ValueKey('project-home'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(S.s4),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 터미널 자리라는 것을 보이는 작은 창 모양.
              Container(
                width: 64,
                height: 48,
                decoration: BoxDecoration(
                  color: p.surface,
                  borderRadius: BorderRadius.circular(R.md),
                  border: Border.all(color: p.line),
                ),
                child: Icon(Icons.terminal_rounded, size: 24, color: p.faint),
              ),
              const SizedBox(height: S.s3),
              Text(
                pr.name,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: F.text(size: 16, weight: 590, color: p.fg),
              ),
              const SizedBox(height: S.s1),
              Text(
                pr.path,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: F.code(size: 11.5, color: p.muted),
              ),
              const SizedBox(height: S.s3),
              Text(
                finished > 0 ? Ko.projectHomeFinished(finished) : Ko.projectHomeEmpty,
                textAlign: TextAlign.center,
                style: F.text(size: 13, color: p.fg2, height: 1.5),
              ),
              const SizedBox(height: S.s1),
              Text(
                Ko.projectHomeHint,
                textAlign: TextAlign.center,
                style: F.text(size: 12.5, color: p.muted, height: 1.5),
              ),
              const SizedBox(height: S.s4),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: S.s2,
                runSpacing: S.s2,
                children: [
                  Tooltip(
                    message: Ko.projectHomeQuickStartTip,
                    waitDuration: const Duration(milliseconds: 600),
                    child: PwButton(
                      key: const ValueKey('home-quick-start'),
                      label: _starting ? Ko.newSubmitting : Ko.projectHomeQuickStart,
                      icon: Icons.play_arrow_rounded,
                      onPressed: _starting ? null : _quickStart,
                    ),
                  ),
                  Tooltip(
                    message: Ko.projectHomeNewWorktreeTip,
                    waitDuration: const Duration(milliseconds: 600),
                    child: PwButton(
                      key: const ValueKey('home-new-worktree'),
                      label: Ko.paneNewWorktree,
                      icon: Icons.call_split,
                      kind: ButtonKind.secondary,
                      onPressed: _starting ? null : _newWorktree,
                    ),
                  ),
                ],
              ),
              if (_error case final err?) ...[const SizedBox(height: S.s3), InlineError(err)],
            ],
          ),
        ),
      ),
    );
  }
}
