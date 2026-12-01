// 업데이트 확인창 (DESIGN.md M6.6 "확인창"). 상단 바 알약과 설정 창 [업데이트]가 같이 쓴다.
// [업데이트]를 눌렀을 때만 설치 창을 띄우고 앱을 끝낸다. 업데이트는 서버를 다시 켜므로 owned 세션이 끝난다.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../theme/tokens.dart';
import '../update/update_controller.dart';
import 'common.dart';

/// 서버가 꺼지면 끝나는 세션 수: 끝나지 않은 owned 세션(모르는 origin도 센다). 종료 확인(7.2 "세션 보호")과 같은 기준.
int liveOwnedSessions(Iterable<Session> sessions) =>
    sessions.where((s) => s.origin is! ObservedOrigin && !s.status.isFinished).length;

/// 확인창을 띄우고 [업데이트]면 설치한다. 설치 창을 열지 못하면 앱에 남아 알린다.
Future<void> confirmUpdate(BuildContext context, UpdateController update, BoardController board) async {
  final v = update.available;
  if (v == null || !update.canInstall) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (_) => UpdateConfirmDialog(tag: v.tag, liveSessions: liveOwnedSessions(board.board.sessions)),
  );
  if (ok != true) return;
  await update.install();
  if (update.launchFailed) messenger?.showSnackBar(SnackBar(content: Text(L.updateLaunchFailed)));
}

class UpdateConfirmDialog extends StatelessWidget {
  const UpdateConfirmDialog({super.key, required this.tag, required this.liveSessions});
  final String tag;
  final int liveSessions;

  static const installKey = ValueKey('update-confirm-install');
  static const cancelKey = ValueKey('update-confirm-cancel');

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return AlertDialog(
      backgroundColor: p.surface,
      surfaceTintColor: const Color(0x00000000),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(R.lg),
        side: BorderSide(color: p.line),
      ),
      title: Text(L.updateConfirmTitle, style: F.text(size: 15, weight: 590, color: p.fg)),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(L.updateConfirmBody(tag), style: F.text(size: 13, color: p.fg2, height: 1.5)),
            if (liveSessions > 0) ...[
              const SizedBox(height: S.s2),
              Text(L.updateSessionsEnd(liveSessions), style: F.text(size: 13, weight: 550, color: p.bad, height: 1.5)),
            ],
          ],
        ),
      ),
      actions: [
        PwButton(
          key: cancelKey,
          label: L.permCancel,
          kind: ButtonKind.secondary,
          onPressed: () => Navigator.of(context).pop(false),
        ),
        PwButton(key: installKey, label: L.updateInstall, onPressed: () => Navigator.of(context).pop(true)),
      ],
    );
  }
}
