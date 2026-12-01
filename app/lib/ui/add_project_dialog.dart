// 프로젝트 추가 창 (DESIGN.md 8장 "프로젝트 추가 창", 8.1 M5.3. 웹 AddProjectDialog와 같은 동작).
// 열 때 GET /api/discover 후보를 받아 검색해서 고르면 바로 등록한다. 목록에 없는 폴더는 아래 [폴더 선택…]이
// Windows 폴더 선택 창을 연다(2026-12-01). 그 창을 열 수 없을 때만 경로 직접 입력칸을 펼친다.

import 'package:material_ui/material_ui.dart';

import '../api/launch_types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'dialog_kit.dart';
import 'folder_picker.dart';

Future<void> showAddProjectDialog(BuildContext context, BoardController controller) =>
    showDialog<void>(context: context, builder: (_) => AddProjectDialog(controller: controller));

class AddProjectDialog extends StatefulWidget {
  const AddProjectDialog({super.key, required this.controller});
  final BoardController controller;

  /// 폴더 선택 창. 테스트는 가짜로 바꿔 끼운다(실제 창을 띄우지 않게).
  @visibleForTesting
  static PickFolder pickFolder = pickFolderWin32;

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
  bool _picking = false;

  /// 폴더 선택 창을 열 수 없었다: 직접 입력칸을 보인다.
  bool _manualOpen = false;

  Future<void> _pickFolder() async {
    if (_adding || _picking) return;
    setState(() => _picking = true);
    String? path;
    try {
      path = await AddProjectDialog.pickFolder();
    } on Object {
      if (mounted) setState(() => _manualOpen = true);
      return;
    } finally {
      if (mounted) setState(() => _picking = false);
    }
    if (path != null && path.trim().isNotEmpty) await _add(path.trim());
  }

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
      if (mounted) setState(() => _error = L.addFailed(widget.controller.errorText(e)));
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
        child: InlineError(L.addDiscoverFailed(_discoverError!)),
      );
    } else if (found == null) {
      status = Padding(
        padding: const EdgeInsets.symmetric(vertical: S.s4),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 1.5, color: p.muted)),
            const SizedBox(width: S.s2),
            Text(L.addSearching, style: F.text(size: 13, color: p.muted)),
          ],
        ),
      );
    } else if (found.isEmpty) {
      status = _Empty(title: L.addEmptyTitle, body: L.addEmpty);
    } else if (shown.isEmpty) {
      status = _Empty(title: L.addNoMatchTitle, body: L.addNoMatch);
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
      title: L.addTitle,
      onClose: () => Navigator.of(context).pop(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PwTextField(
            key: const ValueKey('add-search'),
            controller: _query,
            autofocus: true,
            hint: L.addSearchPlaceholder,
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
          Align(
            alignment: Alignment.centerLeft,
            child: PwButton(
              key: const ValueKey('add-pick-folder'),
              label: L.addPickFolder,
              icon: Icons.folder_open_outlined,
              kind: ButtonKind.secondary,
              onPressed: _adding || _picking ? null : _pickFolder,
            ),
          ),
          if (_manualOpen) ...[
            const SizedBox(height: S.s2),
            Text(L.addPickerUnavailable, style: F.text(size: 12, color: p.muted)),
            const SizedBox(height: S.s2),
            Row(
              children: [
                Expanded(
                  child: PwTextField(
                    key: const ValueKey('add-manual'),
                    controller: _manual,
                    autofocus: true,
                    mono: true,
                    hint: L.projectsAddPlaceholder,
                    onSubmitted: (v) => _add(v.trim()),
                  ),
                ),
                const SizedBox(width: S.s2),
                PwButton(
                  label: L.projectsAddSubmit,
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
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: S.s3),
    child: EmptyStateBody(icon: Icons.folder_off_outlined, title: title, lines: [body]),
  );
}
