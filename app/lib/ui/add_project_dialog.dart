// 프로젝트 추가 창 (DESIGN.md 8장 "프로젝트 추가 창", 8.1 M5.3. 웹 AddProjectDialog와 같은 동작).
// 열 때 GET /api/discover 후보를 받아 검색해서 고르면 바로 등록한다. 경로 직접 입력은 아래에 접어 둔다.

import 'package:material_ui/material_ui.dart';

import '../api/launch_types.dart';
import '../i18n/ko.dart';
import '../state/board_controller.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'dialog_kit.dart';

Future<void> showAddProjectDialog(BuildContext context, BoardController controller) =>
    showDialog<void>(context: context, builder: (_) => AddProjectDialog(controller: controller));

class AddProjectDialog extends StatefulWidget {
  const AddProjectDialog({super.key, required this.controller});
  final BoardController controller;

  @override
  State<AddProjectDialog> createState() => _AddProjectDialogState();
}

class _AddProjectDialogState extends State<AddProjectDialog> {
  final _query = TextEditingController();
  final _manual = TextEditingController();
  List<DiscoverCandidate>? _found;
  String? _discoverError;
  String? _error;
  bool _adding = false;
  bool _manualOpen = false;

  @override
  void initState() {
    super.initState();
    widget.controller.discover().then(
      (list) {
        if (!mounted) return;
        // 서버가 등록된 것을 빼고 주지만, 그 사이 등록된 것도 있을 수 있어 한 번 더 뺀다.
        final known = {for (final p in widget.controller.board.projects) pathKey(p.path)};
        setState(() => _found = list.where((c) => !known.contains(pathKey(c.path))).toList());
      },
      onError: (Object e) {
        if (mounted) setState(() => _discoverError = widget.controller.errorText(e));
      },
    );
  }

  @override
  void dispose() {
    _query.dispose();
    _manual.dispose();
    super.dispose();
  }

  List<DiscoverCandidate> get _shown {
    final found = _found ?? const [];
    final q = _query.text.trim().toLowerCase();
    if (q.isEmpty) return found;
    return found.where((c) => c.name.toLowerCase().contains(q) || c.path.toLowerCase().contains(q)).toList();
  }

  Future<void> _add(String path) async {
    if (_adding || path.isEmpty) return;
    setState(() {
      _adding = true;
      _error = null;
    });
    try {
      await widget.controller.addProject(path);
      if (mounted) Navigator.of(context).pop();
    } on Object catch (e) {
      if (mounted) setState(() => _error = Ko.addFailed(widget.controller.errorText(e)));
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final found = _found;
    final shown = _shown;

    Widget status;
    if (_discoverError != null) {
      status = Padding(
        padding: const EdgeInsets.symmetric(vertical: S.s3),
        child: InlineError(Ko.addDiscoverFailed(_discoverError!)),
      );
    } else if (found == null) {
      status = Padding(
        padding: const EdgeInsets.symmetric(vertical: S.s4),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 1.5, color: p.muted)),
            const SizedBox(width: S.s2),
            Text(Ko.addSearching, style: F.text(size: 13, color: p.muted)),
          ],
        ),
      );
    } else if (found.isEmpty) {
      status = _Empty(title: Ko.addEmptyTitle, body: Ko.addEmpty);
    } else if (shown.isEmpty) {
      status = _Empty(title: Ko.addNoMatchTitle, body: Ko.addNoMatch);
    } else {
      status = ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 300),
        child: ListView.separated(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: S.s1),
          itemCount: shown.length,
          separatorBuilder: (_, _) => const SizedBox(height: 2),
          itemBuilder: (_, i) => _CandidateRow(
            candidate: shown[i],
            onPressed: _adding ? null : () => _add(shown[i].path),
          ),
        ),
      );
    }

    return PwDialog(
      title: Ko.addTitle,
      onClose: () => Navigator.of(context).pop(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PwTextField(
            key: const ValueKey('add-search'),
            controller: _query,
            autofocus: true,
            hint: Ko.addSearchPlaceholder,
            prefixIcon: Icons.search,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) {
              // 결과가 하나뿐이면 Enter로 바로 고른다.
              if (_shown.length == 1) _add(_shown.single.path);
            },
          ),
          const SizedBox(height: S.s2),
          status,
          if (_error != null) ...[const SizedBox(height: S.s2), InlineError(_error!)],
          const SizedBox(height: S.s2),
          Divider(height: 1, color: p.lineSoft),
          const SizedBox(height: S.s2),
          PwPressable(
            onPressed: () => setState(() => _manualOpen = !_manualOpen),
            padding: const EdgeInsets.symmetric(horizontal: S.s1, vertical: S.s1 + 2),
            child: Row(
              children: [
                AnimatedRotation(
                  turns: _manualOpen ? 0.25 : 0,
                  duration: const Duration(milliseconds: 120),
                  child: Icon(Icons.chevron_right, size: 16, color: p.muted),
                ),
                const SizedBox(width: S.s1),
                Text(Ko.addManual, style: F.text(size: 13, weight: 510, color: p.fg2)),
              ],
            ),
          ),
          if (_manualOpen) ...[
            const SizedBox(height: S.s2),
            Row(
              children: [
                Expanded(
                  child: PwTextField(
                    key: const ValueKey('add-manual'),
                    controller: _manual,
                    autofocus: true,
                    mono: true,
                    hint: Ko.projectsAddPlaceholder,
                    onSubmitted: (v) => _add(v.trim()),
                  ),
                ),
                const SizedBox(width: S.s2),
                PwButton(
                  label: Ko.projectsAddSubmit,
                  onPressed: _adding ? null : () => _add(_manual.text.trim()),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _CandidateRow extends StatelessWidget {
  const _CandidateRow({required this.candidate, required this.onPressed});
  final DiscoverCandidate candidate;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return PwPressable(
      onPressed: onPressed,
      semanticLabel: '${candidate.name} ${candidate.path}',
      padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: S.s2 - 1),
      child: Row(
        children: [
          Icon(Icons.folder_outlined, size: 15, color: p.muted),
          const SizedBox(width: S.s2),
          Text(candidate.name, style: F.text(size: 13, weight: 510, color: p.fg)),
          const SizedBox(width: S.s2),
          Expanded(
            child: Text(
              candidate.path,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: F.code(size: 12, color: p.muted),
            ),
          ),
        ],
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.title, required this.body});
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: S.s3),
      child: Column(
        children: [
          Icon(Icons.folder_off_outlined, size: 32, color: p.faint),
          const SizedBox(height: S.s2),
          Text(title, textAlign: TextAlign.center, style: F.text(size: 14, weight: 590, color: p.fg)),
          const SizedBox(height: S.s1),
          Text(body, textAlign: TextAlign.center, style: F.text(size: 12, color: p.muted, height: 1.5)),
        ],
      ),
    );
  }
}
