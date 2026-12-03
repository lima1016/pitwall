// 창 아래 한 줄 알림 (DESIGN.md M6.1).
// - 세션이 끝날 때 worktree 정리 안내: "〈브랜치〉 worktree 정리 가능 [지우기]".
// - 빌드 결과 메인으로 복사: "〈파일〉 → 메인 〈폴더〉" (실패면 오류 한 줄).

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../state/board_controller.dart';

class CleanupOfferListener extends StatefulWidget {
  const CleanupOfferListener({super.key, required this.controller, required this.child});

  final BoardController controller;
  final Widget child;

  static const duration = Duration(seconds: 10);

  /// 빌드 결과 복사 알림이 보이는 시간.
  static const noticeDuration = Duration(seconds: 6);

  @override
  State<CleanupOfferListener> createState() => _CleanupOfferListenerState();
}

class _CleanupOfferListenerState extends State<CleanupOfferListener> {
  /// 이미 띄운 안내. 같은 안내를 두 번 띄우지 않는다.
  CleanupOffer? _shown;

  /// 이미 띄운 빌드 결과 복사 알림.
  ArtifactNotice? _notice;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChange);
  }

  @override
  void didUpdateWidget(CleanupOfferListener old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_onChange);
      widget.controller.addListener(_onChange);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChange);
    super.dispose();
  }

  void _onChange() {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    final c = widget.controller;
    final notice = c.artifactNotice;
    if (notice != null && !identical(notice, _notice)) {
      _notice = notice;
      messenger.showSnackBar(
        SnackBar(
          key: const ValueKey('artifact-notice'),
          content: Text(notice.message),
          duration: CleanupOfferListener.noticeDuration,
        ),
      );
    }
    final offer = c.cleanupOffer;
    if (offer == null || identical(offer, _shown)) return;
    _shown = offer;
    messenger
        .showSnackBar(
          SnackBar(
            key: const ValueKey('cleanup-offer'),
            content: Text(L.cleanupOfferText(offer.label)),
            duration: CleanupOfferListener.duration,
            // 버튼이 있는 스낵바도 시간이 지나면 사라지게 한다(안 누르면 묻지 않은 것으로 본다).
            persist: false,
            action: SnackBarAction(
              label: L.cleanupOfferAction,
              onPressed: () async {
                final r = await c.acceptCleanup(offer);
                if (!messenger.mounted) return; // 기다리는 사이 앱 화면이 닫혔다.
                messenger.showSnackBar(SnackBar(content: Text(r.message), duration: const Duration(seconds: 6)));
              },
            ),
          ),
        )
        .closed
        .then((_) => c.dismissCleanupOffer(offer));
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
