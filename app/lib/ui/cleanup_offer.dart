// 세션 알림 (DESIGN.md M6.1). 앱 알림 목록(#273)에 넣고, 말풍선으로 보인다(펫 위 또는 사이드바 아래).
// - 세션이 끝날 때 worktree 정리 안내: "〈브랜치〉 worktree 정리 가능 [지우기] [나중에]". 누르거나 닫을 때까지 남는다.
// - 빌드 결과 메인으로 복사: "〈파일〉 → 메인 〈폴더〉" (실패면 오류 한 줄). 잠깐 보이고 사라진다.

import 'package:material_ui/material_ui.dart';

import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/notices.dart';

class CleanupOfferListener extends StatefulWidget {
  const CleanupOfferListener({super.key, required this.controller, required this.child});

  final BoardController controller;
  final Widget child;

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
    final notices = NoticeScope.read(context);
    if (notices == null) return;
    final c = widget.controller;
    final notice = c.artifactNotice;
    if (notice != null && !identical(notice, _notice)) {
      _notice = notice;
      notices.show(
        AppNotice(id: 'artifact', title: notice.message, tone: notice.failed ? NoticeTone.bad : NoticeTone.ok),
      );
    }
    final offer = c.cleanupOffer;
    if (offer == null || identical(offer, _shown)) return;
    _shown = offer;
    notices.show(
      AppNotice(
        id: 'cleanup-offer',
        title: L.cleanupOfferText(offer.label),
        tone: NoticeTone.ok,
        actions: [
          NoticeAction(L.cleanupOfferAction, id: 'accept', primary: true, () async {
            final r = await c.acceptCleanup(offer);
            notices.show(
              AppNotice(id: 'cleanup-result', title: r.message, tone: r.done ? NoticeTone.ok : NoticeTone.bad),
            );
          }),
          NoticeAction(L.noticeLater, id: 'later', () {}),
        ],
        // 어떻게 닫혀도(지우기·나중에·✕) 이 안내는 끝난다. 지우기를 안 눌렀으면 묻지 않은 것으로 본다.
        onClosed: () => c.dismissCleanupOffer(offer),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
