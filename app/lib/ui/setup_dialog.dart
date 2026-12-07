// 새 worktree 준비 명령 창 (DESIGN.md 4.5). 프로젝트 [⋯] 메뉴에서 연다.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'dialog_kit.dart';

/// 지금 값이 채워진 한 줄 입력. 비우고 저장하면 지운다. 실패하면 창에 오류 한 줄.
Future<void> showSetupDialog(BuildContext context, BoardController controller, ProjectSummary pr) =>
    showDialog<void>(context: context, builder: (_) => _SetupDialog(controller: controller, project: pr));

class _SetupDialog extends StatefulWidget {
  const _SetupDialog({required this.controller, required this.project});
  final BoardController controller;
  final ProjectSummary project;

  @override
  State<_SetupDialog> createState() => _SetupDialogState();
}

class _SetupDialogState extends State<_SetupDialog> {
  late final _text = TextEditingController(text: widget.project.setup ?? '');
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await widget.controller.setProjectSetup(widget.project.id, _text.text);
    if (!mounted) return;
    if (err == null) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _busy = false;
      _error = err;
    });
  }

  @override
  Widget build(BuildContext context) => PwDialog(
    title: L.setupTitle,
    width: 480,
    onClose: () => Navigator.of(context).pop(),
    actions: [
      PwButton(label: L.permCancel, kind: ButtonKind.secondary, onPressed: () => Navigator.of(context).pop()),
      PwButton(key: const ValueKey('setup-save'), label: L.memorySave, onPressed: _busy ? null : _save),
    ],
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FieldLabel(widget.project.name),
        PwTextField(
          key: const ValueKey('setup-field'),
          controller: _text,
          mono: true,
          autofocus: true,
          hint: 'npm ci',
          onSubmitted: (_) => _save(),
        ),
        if (_error != null) ...[const SizedBox(height: S.s3), InlineError(_error!)],
      ],
    ),
  );
}
