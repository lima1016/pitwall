// 펫 말풍선을 쓰지 않을 때(펫이 없거나 꺼짐, 대기 말풍선 끔) 권한 요청 자리: 사이드바 아래 펫 아이콘 위,
// 접힌 띠면 띠 옆. 알림 말풍선(NoticeDock)과 같은 자리이고 그 아래에 쌓인다.

import 'package:material_ui/material_ui.dart';

import '../pet/pet_controller.dart' show PetApproval;
import '../pet/pet_overlay.dart' show PetApprovalView;
import 'notice_bubble.dart' show BubbleTail;

/// 승인 팝업(approval_inbox.dart)이 채운 요청을 셸의 [ApprovalDock]에 넘긴다.
class ApprovalDockHost extends StatefulWidget {
  const ApprovalDockHost({super.key, required this.child});
  final Widget child;

  static ApprovalDockHostState? maybeOf(BuildContext context) =>
      context.findAncestorStateOfType<ApprovalDockHostState>();

  @override
  State<ApprovalDockHost> createState() => ApprovalDockHostState();
}

class ApprovalDockHostState extends State<ApprovalDockHost> {
  final _approval = ValueNotifier<PetApproval?>(null);

  void show(PetApproval value) {
    if (mounted) _approval.value = value;
  }

  /// [owner]가 채운 요청만 지운다.
  void release(Object owner) {
    if (mounted && _approval.value?.owner == owner) _approval.value = null;
  }

  @override
  void dispose() {
    _approval.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class ApprovalDock extends StatelessWidget {
  const ApprovalDock({super.key, this.tailInset});

  /// 말풍선 왼쪽 끝에서 펫 아이콘 가운데까지. 접힌 띠면 null(꼬리 없음).
  final double? tailInset;

  @override
  Widget build(BuildContext context) {
    final host = ApprovalDockHost.maybeOf(context);
    if (host == null) return const SizedBox.shrink();
    return ValueListenableBuilder(
      valueListenable: host._approval,
      builder: (context, approval, _) {
        if (approval == null) return const SizedBox.shrink();
        final inset = tailInset;
        return Padding(
          padding: const EdgeInsets.only(top: 6),
          child: LayoutBuilder(
            builder: (context, box) => PetApprovalView(
              key: const ValueKey('approval-popup'),
              approval: approval,
              tail: inset == null ? null : BubbleTail(left: true, inset: inset),
              maxHeight: (box.maxHeight - BubbleTail.height).clamp(0, double.infinity),
            ),
          ),
        );
      },
    );
  }
}
