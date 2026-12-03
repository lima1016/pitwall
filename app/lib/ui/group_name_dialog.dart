// 세션 그룹 이름 창 (DESIGN.md 8.1 "세션 그룹"): 새 그룹과 이름 바꾸기가 같이 쓴다.

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'dialog_kit.dart';

/// 서버와 같은 글자 수 상한 (`pitwall-core` `GROUP_NAME_MAX_CHARS`).
const groupNameMaxChars = 40;

/// 그룹 이름을 묻는다. [initial]이 있으면 이름 바꾸기. 취소했거나 비었으면 null, 아니면 앞뒤 공백을 자른 이름.
Future<String?> askGroupName(BuildContext context, {String? initial}) => showDialog<String>(
  context: context,
  builder: (_) => _GroupNameDialog(initial: initial),
);

class _GroupNameDialog extends StatefulWidget {
  const _GroupNameDialog({this.initial});
  final String? initial;

  @override
  State<_GroupNameDialog> createState() => _GroupNameDialogState();
}

class _GroupNameDialogState extends State<_GroupNameDialog> {
  late final _text = TextEditingController(text: widget.initial ?? '');
  bool _tooLong = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _text.text.trim();
    if (name.characters.length > groupNameMaxChars) {
      setState(() => _tooLong = true);
      return;
    }
    Navigator.of(context).pop(name.isEmpty ? null : name);
  }

  @override
  Widget build(BuildContext context) {
    final renaming = widget.initial != null;
    return PwDialog(
      title: renaming ? L.tabRename : L.groupNew,
      width: 400,
      actions: [
        PwButton(label: L.permCancel, kind: ButtonKind.secondary, onPressed: () => Navigator.of(context).pop()),
        PwButton(
          key: const ValueKey('group-name-save'),
          label: renaming ? L.tabRenameSave : L.groupCreate,
          onPressed: _submit,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PwTextField(
            key: const ValueKey('group-name-field'),
            controller: _text,
            autofocus: true,
            onChanged: (_) {
              if (_tooLong) setState(() => _tooLong = false);
            },
            onSubmitted: (_) => _submit(),
          ),
          if (_tooLong) ...[const SizedBox(height: S.s2), InlineError(L.tabRenameTooLong)],
        ],
      ),
    );
  }
}
