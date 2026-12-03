// 세션이 끝날 때 worktree 정리 안내 (DESIGN.md M6.1 "세션이 끝날 때 정리 안내").
// 컨트롤러가 안내를 만들면 창 아래 스낵바 한 줄 "〈브랜치〉 worktree 정리 가능 [지우기]"를 띄운다.

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../state/board_controller.dart';

class CleanupOfferListener extends StatefulWidget {
  const CleanupOfferListener({super.key, required this.controller, required this.child});

  final BoardController controller;
  final Widget child;

  static const duration = Duration(seconds: 10);

  @override
  State<CleanupOfferListener> createState() => _CleanupOfferListenerState();
}

class _CleanupOfferListenerState extends State<CleanupOfferListener> {
  /// 이미 띄운 안내. 같은 안내를 두 번 띄우지 않는다.
  CleanupOffer? _shown;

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
    final offer = widget.controller.cleanupOffer;
    if (offer == null || identical(offer, _shown) || !mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    _shown = offer;
    final c = widget.controller;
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
