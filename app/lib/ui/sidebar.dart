// 왼쪽 사이드바 (DESIGN.md 8.1): 워드마크, 연결 상태, 프로젝트 목록(거르기만. 추가·삭제는 M5.3).

import 'package:material_ui/material_ui.dart';

import '../i18n/ko.dart';
import '../state/board_controller.dart';
import '../state/board_state.dart';
import '../theme/tokens.dart';
import 'common.dart';

class Sidebar extends StatelessWidget {
  const Sidebar({super.key, required this.controller});
  final BoardController controller;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final board = controller.board;
    final filter = controller.filter;

    Widget item(String key, String name, BoardFilter f, {IconData? icon}) {
      final counts = board.counts(f);
      return _ProjectRow(
        key: ValueKey('project-$key'),
        name: name,
        icon: icon,
        live: counts.live,
        waiting: counts.waiting,
        selected: filter == f,
        onTap: () => controller.setFilter(f),
      );
    }

    return Container(
      width: 248,
      decoration: BoxDecoration(
        color: p.panel,
        border: Border(right: BorderSide(color: p.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            height: S.topbarH,
            padding: const EdgeInsets.symmetric(horizontal: S.s3),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
            child: const Row(children: [_Wordmark()]),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(S.s2),
              children: [
                const Padding(
                  padding: EdgeInsets.all(S.s2),
                  child: Label(Ko.projectsTitle, upper: true),
                ),
                item('all', Ko.projectsAll, const AllFilter(), icon: Icons.grid_view_rounded),
                for (final pr in board.projects) item(pr.id, pr.name, ProjectFilter(pr.id)),
                if (board.hasUnclassified)
                  item('unclassified', Ko.projectsUnclassified, const UnclassifiedFilter(), icon: Icons.help_outline),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.all(S.s3),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: p.line))),
            child: ConnectionIndicator(status: controller.status),
          ),
        ],
      ),
    );
  }
}

class _Wordmark extends StatelessWidget {
  const _Wordmark();

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      children: [
        // 기하학적 워드마크: 보라 사각 안의 두 줄(트랙 + 피트 레인)
        Container(
          width: 20,
          height: 20,
          decoration: BoxDecoration(color: p.brand, borderRadius: BorderRadius.circular(R.sm - 1)),
          padding: const EdgeInsets.all(5),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(height: 2, width: 10, color: p.onBrand),
              Container(height: 2, width: 6, color: p.onBrand.withValues(alpha: 0.7)),
            ],
          ),
        ),
        const SizedBox(width: S.s2),
        Text(Ko.appName, style: F.text(size: 15, weight: 590, color: p.fg)),
      ],
    );
  }
}

class _ProjectRow extends StatelessWidget {
  const _ProjectRow({
    super.key,
    required this.name,
    required this.live,
    required this.waiting,
    required this.selected,
    required this.onTap,
    this.icon,
  });
  final String name;
  final IconData? icon;
  final int live;
  final int waiting;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: HoverSurface(
        onTap: onTap,
        color: selected ? p.fillHover : const Color(0x00000000),
        hoverColor: p.fillHover,
        noBorder: true,
        radius: R.sm,
        padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: S.s1 + 3),
        child: Row(
          children: [
            Icon(icon ?? Icons.folder_outlined, size: 15, color: selected ? p.accent : p.faint),
            const SizedBox(width: S.s2),
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: F.text(size: 13, weight: selected ? 590 : 400, color: selected ? p.fg : p.fg2),
              ),
            ),
            if (waiting > 0) ...[
              Tooltip(
                message: Ko.waitingCount(waiting),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(color: p.hotBg, borderRadius: BorderRadius.circular(R.pill)),
                  child: Text('$waiting', style: F.text(size: 11, weight: 590, color: p.hot)),
                ),
              ),
              const SizedBox(width: S.s1),
            ],
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(R.pill),
                border: Border.all(color: p.line),
              ),
              child: Text('$live', style: F.text(size: 11, weight: 510, color: p.muted)),
            ),
          ],
        ),
      ),
    );
  }
}

/// 연결 상태 점 + 라벨. 색만으로 구분하지 않도록 라벨을 같이 쓴다.
class ConnectionIndicator extends StatelessWidget {
  const ConnectionIndicator({super.key, required this.status});
  final ConnectionStatus status;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final (color, label) = switch (status) {
      ConnectionStatus.connecting => (p.muted, Ko.connConnecting),
      ConnectionStatus.open => (p.ok, Ko.connOpen),
      ConnectionStatus.reconnecting => (p.hot, Ko.connReconnecting),
      ConnectionStatus.serverDown => (p.bad, Ko.connDown),
    };
    return Row(
      children: [
        Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: S.s2),
        Expanded(child: Text(label, style: F.text(size: 12, color: p.muted))),
      ],
    );
  }
}
