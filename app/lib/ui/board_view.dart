// 가운데 영역: 세션 카드 그리드, 상세 자리표시, 서버 없음 화면.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/ko.dart';
import '../state/board_controller.dart';
import '../state/board_state.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'session_card.dart';

class MainArea extends StatelessWidget {
  const MainArea({super.key, required this.controller});
  final BoardController controller;

  @override
  Widget build(BuildContext context) {
    switch (controller.status) {
      case ConnectionStatus.serverDown:
        return ServerDownView(reason: controller.downReason, onRetry: controller.retry);
      case ConnectionStatus.connecting:
        return const Center(child: _Spinner());
      case ConnectionStatus.open || ConnectionStatus.reconnecting:
        final focused = controller.focused;
        if (focused != null) {
          return SessionDetail(
            session: focused,
            projectName: controller.board.projectName(focused.projectId),
            onBack: controller.closeSession,
          );
        }
        return BoardGrid(controller: controller);
    }
  }
}

class _Spinner extends StatelessWidget {
  const _Spinner();

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: C.accent)),
      const SizedBox(height: S.s3),
      Text(Ko.connConnecting, style: F.text(size: 13, color: C.muted)),
    ],
  );
}

class ServerDownView extends StatelessWidget {
  const ServerDownView({super.key, required this.reason, required this.onRetry});
  final DownReason? reason;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final detail = switch (reason) {
      DownReason.noRuntime => Ko.reasonNoRuntime,
      DownReason.badRuntime => Ko.reasonBadRuntime,
      DownReason.unreachable => Ko.reasonUnreachable,
      DownReason.unauthorized => Ko.reasonUnauthorized,
      null => null,
    };
    return EmptyState(
      icon: Icons.power_settings_new,
      title: Ko.serverDownTitle,
      lines: [?detail, Ko.serverDownHint],
      action: PrimaryButton(label: Ko.retry, icon: Icons.refresh, onPressed: onRetry),
    );
  }
}

class BoardGrid extends StatelessWidget {
  const BoardGrid({super.key, required this.controller});
  final BoardController controller;

  static const _minCard = 300.0;
  static const _gap = S.s3;

  @override
  Widget build(BuildContext context) {
    final board = controller.board;
    final filter = controller.filter;
    final list = board.filtered(filter);
    final counts = board.counts(filter);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: S.topbarH,
          padding: const EdgeInsets.symmetric(horizontal: S.s4),
          decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
          child: Row(
            children: [
              Text(Ko.boardTitle, style: F.text(size: 14, weight: 590)),
              const SizedBox(width: S.s3),
              if (counts.waiting > 0)
                Text(Ko.waitingCount(counts.waiting), style: F.text(size: 12, weight: 590, color: C.hot)),
            ],
          ),
        ),
        Expanded(
          child: list.isEmpty
              ? EmptyState(
                  icon: Icons.dashboard_outlined,
                  title: filter is AllFilter ? Ko.boardEmptyTitle : Ko.boardEmptyFilteredTitle,
                  lines: [filter is AllFilter ? Ko.boardEmpty : Ko.boardEmptyFiltered],
                )
              : LayoutBuilder(
                  builder: (context, box) {
                    final width = box.maxWidth - S.s4 * 2;
                    final cols = ((width + _gap) / (_minCard + _gap)).floor().clamp(1, 6);
                    final cardWidth = (width - _gap * (cols - 1)) / cols;
                    return SingleChildScrollView(
                      padding: const EdgeInsets.all(S.s4),
                      child: Wrap(
                        spacing: _gap,
                        runSpacing: _gap,
                        children: [
                          for (final s in list)
                            SizedBox(
                              key: ValueKey('card-${s.key}'),
                              width: cardWidth,
                              child: SessionCard(
                                session: s,
                                projectName: board.projectName(s.projectId),
                                onOpen: () => controller.openSession(s),
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

/// 카드를 눌렀을 때의 상세 자리표시. 터미널과 승인은 M5.2.
class SessionDetail extends StatelessWidget {
  const SessionDetail({super.key, required this.session, required this.projectName, required this.onBack});
  final Session session;
  final String? projectName;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final s = session;
    Widget row(String label, String value, {bool mono = false}) => Padding(
      padding: const EdgeInsets.only(bottom: S.s2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 96, child: Label(label)),
          Expanded(
            child: SelectableText(value, style: mono ? F.code(size: 12) : F.text(size: 13, color: C.fg2)),
          ),
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: S.topbarH,
          padding: const EdgeInsets.symmetric(horizontal: S.s3),
          decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: C.line))),
          child: Row(
            children: [
              HoverSurface(
                onTap: onBack,
                radius: R.sm,
                padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: S.s1 + 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.arrow_back, size: 14, color: C.fg2),
                    const SizedBox(width: S.s1 + 2),
                    Text(Ko.detailBack, style: F.text(size: 13, color: C.fg2)),
                  ],
                ),
              ),
              const SizedBox(width: S.s3),
              Flexible(
                child: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(weight: 590)),
              ),
              const SizedBox(width: S.s2),
              StatusBadge(s.status),
            ],
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(S.s4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                row(Ko.detailProject, projectName ?? Ko.projectsUnclassified),
                row(Ko.detailWorkspace, s.workspace, mono: true),
                row(Ko.detailBranch, s.branch ?? Ko.cardNoBranch, mono: s.branch != null),
                row(Ko.detailOrigin, s.isOwned ? Ko.originOwned : Ko.originObserved),
                if (s.currentActivity != null) row(Ko.cardActivity, s.currentActivity!, mono: true),
                if (s.lastPrompt != null) row(Ko.cardLastPrompt, s.lastPrompt!),
                const SizedBox(height: S.s4),
                Container(
                  height: 280,
                  decoration: BoxDecoration(
                    color: C.panel,
                    borderRadius: BorderRadius.circular(R.lg),
                    border: Border.all(color: C.line),
                  ),
                  child: const EmptyState(icon: Icons.terminal, lines: [Ko.detailTerminalLater]),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
