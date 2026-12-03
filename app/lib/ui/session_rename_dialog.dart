// 탭 이름 바꾸기 창 (DESIGN.md 8.1 "탭 이름 바꾸기"). 비우고 저장하면 자동 이름으로 돌아간다.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'dialog_kit.dart';

/// 서버와 같은 글자 수 상한 (`pitwall-core` `NAME_MAX_CHARS`).
const sessionNameMaxChars = 40;

/// 새 이름을 묻는다. 취소면 null, 저장이면 `(이름)` — 이름이 null이면 자동 이름으로.
Future<(String?,)?> askSessionName(BuildContext context, Session s) =>
    showDialog<(String?,)>(context: context, builder: (_) => _SessionRenameDialog(session: s));

class _SessionRenameDialog extends StatefulWidget {
  const _SessionRenameDialog({required this.session});
  final Session session;

  @override
  State<_SessionRenameDialog> createState() => _SessionRenameDialogState();
}

class _SessionRenameDialogState extends State<_SessionRenameDialog> {
  late final _text = TextEditingController(text: widget.session.customName ?? '');
  bool _tooLong = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _text.text.trim();
    if (name.characters.length > sessionNameMaxChars) {
      setState(() => _tooLong = true);
      return;
    }
    Navigator.of(context).pop((name.isEmpty ? null : name,));
  }

  @override
  Widget build(BuildContext context) => PwDialog(
    title: L.tabRename,
    width: 400,
    actions: [
      PwButton(label: L.permCancel, kind: ButtonKind.secondary, onPressed: () => Navigator.of(context).pop()),
      PwButton(key: const ValueKey('session-rename-save'), label: L.tabRenameSave, onPressed: _submit),
    ],
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PwTextField(
          key: const ValueKey('session-rename-field'),
          controller: _text,
          hint: widget.session.autoName,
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
