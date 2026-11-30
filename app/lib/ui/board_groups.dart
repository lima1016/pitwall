// "전체 세션" 보드를 프로젝트별로 묶어 그린다 (DESIGN.md 8.1 "사이드바 트리와 프로젝트 = 터미널").
// 등록된 프로젝트 순서로 머리글 + 카드 그리드, 미분류(모르는 프로젝트 id 포함)는 맨 뒤.
// 머리글 이름을 누르면 그 프로젝트 터미널(`openProject`). 카드는 보드와 같은 위젯을 받아 쓴다.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/board_state.dart';
import '../state/project_nav.dart';
import '../theme/tokens.dart';
import 'dialog_kit.dart' show PwPressable;

class GroupedBoard extends StatelessWidget {
  const GroupedBoard({super.key, required this.controller, required this.card, this.minCard = 300, this.gap = S.s3});
  final BoardController controller;

  /// 카드 하나 (보드 그리드와 같은 `SessionCard`).
  final Widget Function(Session s) card;
  final double minCard;
  final double gap;

  @override
  Widget build(BuildContext context) {
    final board = controller.board;
    final groups = groupByProject(board.sessions, board.projects);
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth - S.s4 * 2;
        final cols = ((width + gap) / (minCard + gap)).floor().clamp(1, 6);
        final cardWidth = (width - gap * (cols - 1)) / cols;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(S.s4, S.s3, S.s4, S.s4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < groups.length; i++) ...[
                if (i > 0) const SizedBox(height: S.s4),
                _GroupHeader(
                  key: ValueKey('board-group-${groups[i].project?.id ?? 'unclassified'}'),
                  project: groups[i].project,
                  counts: board.counts(_filterOf(groups[i].project)),
                  onOpen: switch (groups[i].project) {
                    final pr? => () => controller.openProject(pr.id),
                    null => null,
                  },
                ),
                const SizedBox(height: S.s2 + 2),
                Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (final s in groups[i].sessions)
                      SizedBox(key: ValueKey('card-${s.key}'), width: cardWidth, child: card(s)),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  /// 머리글 개수. 미분류 묶음은 모르는 프로젝트 id도 담지만 개수는 미분류 범위로 센다(사이드바 "미분류"와 같다).
  static BoardFilter _filterOf(ProjectSummary? p) => p == null ? const UnclassifiedFilter() : ProjectFilter(p.id);
}

class _GroupHeader extends StatelessWidget {
  const _GroupHeader({super.key, required this.project, required this.counts, required this.onOpen});
  final ProjectSummary? project;
  final Counts counts;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final pr = project;
    final name = pr?.name ?? L.projectsUnclassified;
    final title = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(pr == null ? Icons.inbox_outlined : Icons.folder_outlined, size: 15, color: p.muted),
        const SizedBox(width: S.s2),
        Flexible(
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: F.text(size: 13, weight: 590, color: p.fg),
          ),
        ),
        if (onOpen != null) ...[
          const SizedBox(width: S.s1 + 2),
          Icon(Icons.arrow_forward_rounded, size: 13, color: p.faint),
        ],
      ],
    );
    return Container(
      padding: const EdgeInsets.only(bottom: S.s2),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.lineSoft))),
      child: Row(
        children: [
          Flexible(
            child: onOpen == null
                ? Padding(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4), child: title)
                : Tooltip(
                    message: L.boardGroupOpen(name),
                    waitDuration: const Duration(milliseconds: 500),
                    child: PwPressable(
                      key: ValueKey('board-group-open-${pr!.id}'),
                      onPressed: onOpen,
                      semanticLabel: L.boardGroupOpen(name),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                      child: title,
                    ),
                  ),
          ),
          const SizedBox(width: S.s2),
          Container(
            constraints: const BoxConstraints(minWidth: 20),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(R.pill), border: Border.all(color: p.line)),
            child: Text(
              '${counts.live}',
              textAlign: TextAlign.center,
              style: F.text(size: 11, weight: 510, color: p.muted),
            ),
          ),
          if (counts.waiting > 0) ...[
            const SizedBox(width: S.s2),
            Text(L.waitingCount(counts.waiting), style: F.text(size: 12, weight: 590, color: p.hot)),
          ],
        ],
      ),
    );
  }
}
