// 세션 카드 (DESIGN.md 8장 가운데, 8.1). 카드 빈 곳을 누르면 크게 보기.
// 안쪽 버튼([허용] [거부] [×])은 자기 동작만 하고 카드를 열지 않는다.

import 'package:material_ui/material_ui.dart';

import '../api/types.dart';
import '../i18n/ko.dart';
import '../theme/tokens.dart';
import 'common.dart';
import 'permission_actions.dart';

class SessionCard extends StatelessWidget {
  const SessionCard({
    super.key,
    required this.session,
    required this.projectName,
    required this.onOpen,
    required this.answering,
    required this.onAnswer,
    required this.dismissing,
    required this.onDismiss,
  });
  final Session session;

  /// null이면 미분류
  final String? projectName;
  final VoidCallback onOpen;
  final bool answering;
  final AnswerCallback onAnswer;
  final bool dismissing;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = session;
    final waiting = s.status.isWaiting;
    return HoverSurface(
      onTap: onOpen,
      borderColor: waiting ? p.hot.withValues(alpha: 0.35) : p.line,
      padding: const EdgeInsets.all(S.s3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(weight: 590, color: p.fg)),
              ),
              const SizedBox(width: S.s2),
              StatusBadge(s.status),
              if (s.status.isFinished) ...[
                const SizedBox(width: S.s1),
                PwIconButton(icon: Icons.close, tooltip: Ko.sessionDismiss, onPressed: dismissing ? null : onDismiss),
              ],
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
                  style: F.text(size: 12, color: p.muted),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: S.s1 + 2),
                child: Text('·', style: F.text(size: 12, color: p.faint)),
              ),
              Icon(Icons.call_split, size: 13, color: p.faint),
              const SizedBox(width: S.s1),
              Flexible(
                child: Text(
                  s.branch ?? Ko.cardNoBranch,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: s.branch == null ? F.text(size: 12, color: p.faint) : F.code(size: 12, color: p.muted),
                ),
              ),
            ],
          ),
          if (s.stale) ...[
            const SizedBox(height: S.s2),
            Row(
              children: [
                Icon(Icons.schedule, size: 13, color: p.muted),
                const SizedBox(width: S.s1),
                Text(Ko.cardStale, style: F.text(size: 12, color: p.muted)),
              ],
            ),
          ],
          if (s.pending is PermissionPending) ...[
            const SizedBox(height: S.s3),
            PermissionBlock(session: s, busy: answering, onAnswer: onAnswer),
          ],
          if (s.pending case InputPending(:final message)) ...[
            const SizedBox(height: S.s3),
            if (message.isNotEmpty) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: S.s2, vertical: S.s1 + 2),
                decoration: BoxDecoration(color: p.hotBg, borderRadius: BorderRadius.circular(R.sm)),
                child: Text(message, maxLines: 3, overflow: TextOverflow.ellipsis, style: F.text(size: 13, color: p.fg)),
              ),
              const SizedBox(height: S.s2),
            ],
            AnswerHint(owned: s.isOwned),
          ],
          if (s.currentActivity != null) ..._field(p, Ko.cardActivity, s.currentActivity!, mono: true),
          if (s.lastPrompt != null) ..._field(p, Ko.cardLastPrompt, s.lastPrompt!, maxLines: 2),
        ],
      ),
    );
  }

  List<Widget> _field(Palette p, String label, String value, {bool mono = false, int maxLines = 1}) => [
    const SizedBox(height: S.s3),
    Label(label),
    const SizedBox(height: S.s1),
    Text(
      value,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      style: mono ? F.code(color: p.fg2) : F.text(size: 13, color: p.fg2, height: 1.45),
    ),
  ];
}
