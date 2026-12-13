import 'package:material_ui/material_ui.dart';

import '../api/agent.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../theme/tokens.dart';
import 'common.dart';

class CodexReviewSettings extends StatefulWidget {
  const CodexReviewSettings({super.key, required this.controller});
  final BoardController controller;
  @override
  State<CodexReviewSettings> createState() => _CodexReviewSettingsState();
}

class _CodexReviewSettingsState extends State<CodexReviewSettings> {
  String? project;
  String label(CodexReview mode) => switch (mode) {
    CodexReview.codex => L.codexReviewCli,
    CodexReview.user => L.codexReviewUser,
    CodexReview.autoReview => L.codexReviewAuto,
  };
  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final p = context.pal;
    final projects = c.board.projects;
    final selected = projects.where((item) => item.id == project).firstOrNull;
    final id = selected?.id;
    final base = c.reviewFor('');
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(L.codexReviewTitle, style: F.text(size: 14, weight: 620, color: p.fg)),
          const SizedBox(height: 6),
          Text(L.codexReviewHint, style: F.text(size: 12, color: p.muted)),
          if (projects.isNotEmpty) ...[
            const SizedBox(height: 10),
            MenuAnchor(
              menuChildren: [
                MenuItemButton(onPressed: () => setState(() => project = null), child: Text(L.codexReviewDefault)),
                for (final item in projects)
                  MenuItemButton(
                    key: ValueKey('codex-project-${item.id}'),
                    onPressed: () => setState(() => project = item.id),
                    child: Tooltip(
                      message: item.path,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 250),
                        child: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                    ),
                  ),
              ],
              builder: (context, menu, _) => InkWell(
                key: const ValueKey('codex-scope'),
                onTap: () {
                  if (menu.isOpen) {
                    menu.close();
                  } else {
                    menu.open();
                  }
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Text(L.codexReviewScope, style: F.text(size: 12, color: p.muted)),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Text(
                          selected?.name ?? L.codexReviewDefault,
                          style: F.text(size: 13, weight: 590, color: p.fg),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Icon(Icons.expand_more, size: 16, color: p.muted),
                    ],
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 8),
          Segmented<CodexReview?>(
            keyPrefix: 'codex-review',
            semanticPrefix: L.codexReviewTitle,
            wrap: true,
            value: id == null ? base : c.reviewOverride(id),
            onChanged: (mode) {
              c.setReview(id, mode);
              setState(() {});
            },
            options: [
              if (id != null) SegmentOption(null, '${L.codexReviewInherit} · ${label(base)}', id: 'inherit'),
              for (final mode in CodexReview.values) SegmentOption(mode, label(mode), id: mode.wire),
            ],
          ),
        ],
      ),
    );
  }
}
