// [세션 중지] 확인창. 크게 보기 칸 머리줄·탭 닫기, 오른쪽 패널 worktree 카드가 같이 쓴다 (DESIGN.md 8장 "중지하면 카드도 사라진다").
// [중지]를 눌렀을 때만 stop을 보낸다. 사용자 확인 없이 세션을 죽이는 경로는 없다.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../theme/tokens.dart';
import 'common.dart';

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
      title: Text(L.sessionStop, style: F.text(size: 15, weight: 590, color: p.fg)),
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
