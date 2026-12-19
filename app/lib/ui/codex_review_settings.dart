import 'package:material_ui/material_ui.dart';

import '../api/agent.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../theme/tokens.dart';
import 'common.dart';

/// 새 Codex 세션의 승인 검토 방식 (DESIGN.md 4.8).
class CodexReviewSettings extends StatelessWidget {
  const CodexReviewSettings({super.key, required this.controller});
  final BoardController controller;

  @override
  Widget build(BuildContext context) => AgentModeSettings<CodexReview>(
    prefix: 'codex',
    segmentPrefix: 'codex-review',
    title: L.codexReviewTitle,
    hint: L.codexReviewHint,
    values: CodexReview.values,
    wire: (m) => m.wire,
    label: (m) => switch (m) {
      CodexReview.codex => L.codexReviewCli,
      CodexReview.user => L.codexReviewUser,
      CodexReview.autoReview => L.codexReviewAuto,
    },
    controller: controller,
    modeFor: controller.reviewFor,
    overrideFor: controller.reviewOverride,
    set: controller.setReview,
  );
}

/// 새 Claude 세션의 권한 모드 (DESIGN.md 4.5 "Claude Code 권한 모드").
class ClaudePermissionSettings extends StatelessWidget {
  const ClaudePermissionSettings({super.key, required this.controller});
  final BoardController controller;

  @override
  Widget build(BuildContext context) => AgentModeSettings<ClaudePermission>(
    prefix: 'claude',
    segmentPrefix: 'claude-permission',
    title: L.claudePermTitle,
    hint: L.claudePermHint,
    values: ClaudePermission.values,
    wire: (m) => m.wire,
    label: (m) => switch (m) {
      ClaudePermission.claude => L.claudePermCli,
      ClaudePermission.acceptEdits => L.claudePermEdits,
      ClaudePermission.auto => L.claudePermAuto,
      ClaudePermission.bypass => L.claudePermBypass,
    },
    controller: controller,
    modeFor: controller.permissionFor,
    overrideFor: controller.permissionOverride,
    set: controller.setPermission,
  );
}

/// 에이전트 실행 방식 하나를 전체 기본값과 프로젝트별로 고른다.
class AgentModeSettings<T extends Object> extends StatefulWidget {
  const AgentModeSettings({
    super.key,
    required this.prefix,
    required this.segmentPrefix,
    required this.title,
    required this.hint,
    required this.values,
    required this.wire,
    required this.label,
    required this.controller,
    required this.modeFor,
    required this.overrideFor,
    required this.set,
  });
  final String prefix;
  final String segmentPrefix;
  final String title;
  final String hint;
  final List<T> values;
  final String Function(T) wire;
  final String Function(T) label;
  final BoardController controller;

  /// 빈 id는 전체 기본값.
  final T Function(String id) modeFor;
  final T? Function(String id) overrideFor;
  final Future<void> Function(String? projectId, T? mode) set;

  @override
  State<AgentModeSettings<T>> createState() => _AgentModeSettingsState<T>();
}

class _AgentModeSettingsState<T extends Object> extends State<AgentModeSettings<T>> {
  String? project;

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final p = context.pal;
    final projects = w.controller.board.projects;
    final selected = projects.where((item) => item.id == project).firstOrNull;
    final id = selected?.id;
    final base = w.modeFor('');
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(w.title, style: F.text(size: 14, weight: 620, color: p.fg)),
          const SizedBox(height: 6),
          Text(w.hint, style: F.text(size: 12, color: p.muted)),
          if (projects.isNotEmpty) ...[
            const SizedBox(height: 10),
            MenuAnchor(
              menuChildren: [
                MenuItemButton(onPressed: () => setState(() => project = null), child: Text(L.codexReviewDefault)),
                for (final item in projects)
                  MenuItemButton(
                    key: ValueKey('${w.prefix}-project-${item.id}'),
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
                key: ValueKey('${w.prefix}-scope'),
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
          Segmented<T?>(
            keyPrefix: w.segmentPrefix,
            semanticPrefix: w.title,
            wrap: true,
            value: id == null ? base : w.overrideFor(id),
            onChanged: (mode) {
              w.set(id, mode);
              setState(() {});
            },
            options: [
              if (id != null) SegmentOption(null, '${L.codexReviewInherit} · ${w.label(base)}', id: 'inherit'),
              for (final mode in w.values) SegmentOption(mode, w.label(mode), id: w.wire(mode)),
            ],
          ),
        ],
      ),
    );
  }
}
