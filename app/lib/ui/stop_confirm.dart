// [세션 중지] 확인창. 보드 카드, 오른쪽 패널 worktree 카드, 탭 닫기(×·가운데 버튼)가 쓴다.
// [중지]를 눌렀을 때만 stop을 보낸다. 탭 닫기만 [다시 묻지 않기]로 끌 수 있다(orca, 설정 [탭 닫을 때 확인]).

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'dialog_kit.dart';

/// [중지]를 눌러 stop을 보냈으면 true(요청 실패 여부는 `controller.actionError`), 취소면 false.
Future<bool> confirmStopSession(BuildContext context, BoardController controller, Session session) async {
  final p = context.pal;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: p.surface,
      surfaceTintColor: const Color(0x00000000),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(R.lg),
        side: BorderSide(color: p.line),
      ),
      title: Text(L.sessionStop, style: F.title(size: 15, weight: 590, color: p.fg)),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Text(L.stopConfirm(session.name), style: F.text(size: 13, color: p.fg2, height: 1.5)),
      ),
      actions: [
        PwButton(label: L.permCancel, kind: ButtonKind.secondary, onPressed: () => Navigator.of(ctx).pop(false)),
        PwButton(label: L.stopConfirmButton, kind: ButtonKind.danger, onPressed: () => Navigator.of(ctx).pop(true)),
      ],
    ),
  );
  if (ok != true) return false;
  await controller.stopSession(session);
  return true;
}

/// 탭 닫기 확인. [중지]면 `(dontAsk: 체크)`, Esc·[취소]·바깥은 null.
Future<({bool dontAsk})?> confirmTabStop(BuildContext context, Session session) =>
    showDialog<({bool dontAsk})>(context: context, builder: (_) => _TabStopDialog(session.name));

class _TabStopDialog extends StatefulWidget {
  const _TabStopDialog(this.name);
  final String name;

  @override
  State<_TabStopDialog> createState() => _TabStopDialogState();
}

class _TabStopDialogState extends State<_TabStopDialog> {
  bool _dontAsk = false;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    void toggle() => setState(() => _dontAsk = !_dontAsk);
    return PwDialog(
      title: L.sessionStop,
      width: 420,
      actions: [
        PwButton(label: L.permCancel, kind: ButtonKind.secondary, onPressed: () => Navigator.of(context).pop()),
        PwButton(
          key: const ValueKey('confirm-ok'),
          label: L.stopConfirmButton,
          kind: ButtonKind.danger,
          onPressed: () => Navigator.of(context).pop((dontAsk: _dontAsk)),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(L.stopConfirm(widget.name), style: F.text(size: 13, color: p.fg2, height: 1.5)),
          const SizedBox(height: S.s2),
          GestureDetector(
            onTap: toggle,
            behavior: HitTestBehavior.opaque,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Checkbox(key: const ValueKey('stop-dont-ask'), value: _dontAsk, onChanged: (_) => toggle()),
                Text(L.dontAskAgain, style: F.text(size: 13, color: p.fg2)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
