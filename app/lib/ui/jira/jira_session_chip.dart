// 이슈 ↔ pitwall 세션 칩 (M6.5-J3, spec 2026-12-02-jira-easy §6, 목업 ③).
// 앱이 이미 가진 세션 목록만 본다 (Jira·서버 요청 0번). 누르면 그 세션 크게 보기, 없으면 [시작].

import 'package:material_ui/material_ui.dart';

import '../../api/types.dart';
import '../../i18n/strings.dart';
import '../../state/jira_session_link.dart';
import '../../theme/tokens.dart';
import '../common.dart';

/// 세션 목록과 여는 법. 보드([BoardController])가 준다. 테스트는 가짜를 넣는다.
class JiraSessionSource {
  const JiraSessionSource({required this.changes, required this.sessions, required this.open});

  /// 세션 목록이 바뀌면 알린다.
  final Listenable changes;
  final List<Session> Function() sessions;

  /// 그 세션 크게 보기 (`BoardController.openSession`).
  final void Function(Session session) open;
}

/// Jira 화면 아래에 세션 목록을 내려 준다. 없으면 세션 칩이 그려지지 않는다.
class JiraSessionScope extends InheritedWidget {
  const JiraSessionScope({super.key, required this.source, required super.child});
  final JiraSessionSource source;

  static JiraSessionSource? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<JiraSessionScope>()?.source;

  @override
  bool updateShouldNotify(JiraSessionScope old) => !identical(old.source, source);
}

/// 세션 목록이 바뀔 때마다 [builder]로 그 이슈의 연결을 그린다. 세션 목록이 없으면 빈 칸.
class _LinkBuilder extends StatelessWidget {
  const _LinkBuilder({required this.issueKey, required this.builder});
  final String issueKey;
  final Widget Function(BuildContext context, JiraSessionLink? link, JiraSessionSource source) builder;

  @override
  Widget build(BuildContext context) {
    final src = JiraSessionScope.of(context);
    if (src == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: src.changes,
      builder: (context, _) => builder(context, jiraSessionLink(issueKey, src.sessions()), src),
    );
  }
}

/// 브랜치 줄임: 규칙에 맞으면 `issue-<KEY>`, 아니면 그대로.
String jiraShortBranch(String? branch) {
  final k = issueKeyOfBranch(branch);
  return k == null ? (branch ?? '') : 'issue-$k';
}

/// 상태 점 + 줄인 브랜치 + 상태 말 + "+N". 세션이 없으면 [onStart]가 있을 때 [시작], 없으면 [none].
class JiraSessionChip extends StatelessWidget {
  const JiraSessionChip({super.key, required this.issueKey, this.onStart, this.none});
  final String issueKey;
  final VoidCallback? onStart;

  /// 세션도 [시작]도 없을 때 (목록 칸의 "—").
  final Widget? none;

  @override
  Widget build(BuildContext context) => _LinkBuilder(
    issueKey: issueKey,
    builder: (context, link, src) {
      final p = context.pal;
      if (link == null) {
        if (onStart == null) return none ?? const SizedBox.shrink();
        return _SmallButton(
          key: ValueKey('jira-session-start-$issueKey'),
          icon: Icons.call_split,
          label: L.jiraSessionStart,
          onTap: onStart!,
        );
      }
      final s = link.session;
      final hot = s.status == Status.needsPermission;
      return Tooltip(
        message: '${s.branch ?? ''} · ${L.navStatus(s.status)}',
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            key: ValueKey('jira-session-$issueKey'),
            onTap: () => src.open(s),
            child: Container(
              height: 22,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                color: hot ? p.hotBg : const Color(0x00000000),
                borderRadius: BorderRadius.circular(11),
                border: Border.all(color: hot ? p.hotLine : p.line),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(width: 7, height: 7, decoration: BoxDecoration(color: p.status(s.status), shape: BoxShape.circle)),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      '${jiraShortBranch(s.branch)} · ${L.navStatus(s.status)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: F.code(size: 11, color: hot ? p.fg : p.fg2),
                    ),
                  ),
                  if (link.extra > 0) ...[
                    const SizedBox(width: 4),
                    Text('+${link.extra}', style: F.text(size: 11, weight: 590, color: p.faint)),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// 상세 맨 위 줄: 세션이 있을 때만 "pitwall 세션 <브랜치> · 상태 [세션 열기]".
class JiraSessionBanner extends StatelessWidget {
  const JiraSessionBanner({super.key, required this.issueKey});
  final String issueKey;

  @override
  Widget build(BuildContext context) => _LinkBuilder(
    issueKey: issueKey,
    builder: (context, link, src) {
      if (link == null) return const SizedBox.shrink();
      final p = context.pal;
      final s = link.session;
      final hot = s.status == Status.needsPermission;
      return Container(
        key: ValueKey('jira-session-banner-$issueKey'),
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.fromLTRB(10, 7, 8, 7),
        decoration: BoxDecoration(
          color: hot ? p.hotBg : p.surface2,
          borderRadius: BorderRadius.circular(R.md),
          border: Border.all(color: hot ? p.hotLine : p.line),
        ),
        child: Row(
          children: [
            Container(width: 7, height: 7, decoration: BoxDecoration(color: p.status(s.status), shape: BoxShape.circle)),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                [
                  '${L.jiraSessionLabel} ${s.branch ?? ''}',
                  L.navStatus(s.status),
                  if (link.extra > 0) '+${link.extra}',
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: F.text(size: 12, color: p.fg2),
              ),
            ),
            const SizedBox(width: 6),
            _SmallButton(
              key: ValueKey('jira-session-open-$issueKey'),
              icon: Icons.open_in_full,
              label: L.jiraSessionOpen,
              onTap: () => src.open(s),
            ),
          ],
        ),
      );
    },
  );
}

/// 작은 테두리 버튼 (목업 `.btn.ghost.xs`).
class _SmallButton extends StatelessWidget {
  const _SmallButton({super.key, required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return HoverSurface(
      onTap: onTap,
      color: p.surface,
      borderColor: p.lineStrong,
      radius: R.sm,
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: p.fg2),
          const SizedBox(width: 4),
          Flexible(
            child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: F.text(size: 11.5, weight: 510, color: p.fg2)),
          ),
        ],
      ),
    );
  }
}
