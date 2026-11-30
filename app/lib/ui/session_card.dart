// 세션 카드 (DESIGN.md 8장 가운데, 8.1 M5.1). 읽기 전용: 버튼 없이 상태만 보여 준다.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/ko.dart';
import '../theme/tokens.dart';
import 'common.dart';

class SessionCard extends StatelessWidget {
  const SessionCard({super.key, required this.session, required this.projectName, required this.onOpen});
  final Session session;

  /// null이면 미분류
  final String? projectName;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final s = session;
    final waiting = s.status.isWaiting;
    return HoverSurface(
      onTap: onOpen,
      borderColor: waiting ? C.hot.withValues(alpha: 0.35) : C.line,
      padding: const EdgeInsets.all(S.s3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  s.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(weight: 590),
                ),
              ),
              const SizedBox(width: S.s2),
              StatusBadge(s.status),
            ],
          ),
          const SizedBox(height: S.s1 + 2),
          Row(
            children: [
              Flexible(
                child: Text(
                  projectName ?? Ko.projectsUnclassified,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: F.text(size: 12, color: C.muted),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: S.s1 + 2),
                child: Text('·', style: F.text(size: 12, color: C.faint)),
              ),
              Icon(Icons.call_split, size: 13, color: C.faint),
              const SizedBox(width: S.s1),
              Flexible(
                child: Text(
                  s.branch ?? Ko.cardNoBranch,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: s.branch == null ? F.text(size: 12, color: C.faint) : F.code(size: 12, color: C.muted),
                ),
              ),
            ],
          ),
          if (s.stale) ...[
            const SizedBox(height: S.s2),
            Row(
              children: [
                Icon(Icons.schedule, size: 13, color: C.faint),
                const SizedBox(width: S.s1),
                Text(Ko.cardStale, style: F.text(size: 12, color: C.faint)),
              ],
            ),
          ],
          ..._pending(s.pending),
          if (s.currentActivity != null) ..._field(Ko.cardActivity, s.currentActivity!, mono: true),
          if (s.lastPrompt != null) ..._field(Ko.cardLastPrompt, s.lastPrompt!, maxLines: 2),
        ],
      ),
    );
  }

  List<Widget> _pending(PendingRequest? p) => switch (p) {
    PermissionPending(:final summary) => [
      const SizedBox(height: S.s3),
      Label(Ko.cardPermission),
      const SizedBox(height: S.s1),
      Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: S.s1 + 2),
        decoration: BoxDecoration(color: C.hotBg, borderRadius: BorderRadius.circular(R.sm)),
        child: Text(summary, maxLines: 3, overflow: TextOverflow.ellipsis, style: F.code(color: C.fg)),
      ),
    ],
    InputPending(:final message) when message.isNotEmpty => [
      const SizedBox(height: S.s3),
      Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: S.s1 + 2),
        decoration: BoxDecoration(color: C.hotBg, borderRadius: BorderRadius.circular(R.sm)),
        child: Text(message, maxLines: 3, overflow: TextOverflow.ellipsis, style: F.text(size: 13)),
      ),
    ],
    _ => const [],
  };

  List<Widget> _field(String label, String value, {bool mono = false, int maxLines = 1}) => [
    const SizedBox(height: S.s3),
    Label(label),
    const SizedBox(height: S.s1),
    Text(
      value,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      style: mono ? F.code() : F.text(size: 13, color: C.fg2, height: 1.45),
    ),
  ];
}
