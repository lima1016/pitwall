// Jira 화면 (DESIGN.md M6.5-J1). 상단 바 [◆ Jira]로 열고, 1단계는 알림 목록만.
// 같은 목록을 크게 보기 오른쪽 패널 [Jira] 탭에도 좁게 쓴다. 목록이 보이면 모두 읽음.

import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../api/jira_types.dart';
import '../i18n/strings.dart';
import '../state/jira_notices.dart';
import '../theme/tokens.dart';

/// Jira 브랜드 파랑 (아이콘·키 글자).
const jiraBlue = Color(0xFF2684FF);

/// 브라우저로 연다. http(s) 주소만. 테스트는 바꿔 끼운다.
Future<void> Function(String url) openInBrowser = _systemOpen;

Future<void> _systemOpen(String url) async {
  final u = Uri.tryParse(url);
  if (u == null || !(u.isScheme('https') || u.isScheme('http'))) return;
  if (!Platform.isWindows) return;
  await Process.start('rundll32', ['url.dll,FileProtocolHandler', u.toString()], mode: ProcessStartMode.detached);
}

/// 가운데 Jira 화면.
class JiraView extends StatelessWidget {
  const JiraView({super.key, required this.jira});
  final JiraNotices jira;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      color: p.bg,
      padding: const EdgeInsets.fromLTRB(S.s4, S.s3, S.s4, S.s3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.diamond, size: 16, color: jiraBlue),
              const SizedBox(width: S.s2),
              Text(L.jiraNotices, style: F.text(size: 15, weight: 590, color: p.fg)),
              const Spacer(),
              _SiteStatus(jira: jira),
            ],
          ),
          const SizedBox(height: S.s3),
          Expanded(child: JiraNoticeList(jira: jira)),
        ],
      ),
    );
  }
}

class _SiteStatus extends StatelessWidget {
  const _SiteStatus({required this.jira});
  final JiraNotices jira;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: jira,
    builder: (context, _) {
      final p = context.pal;
      final failing = jira.sites.where((s) => s.state == JiraSiteState.failing).toList();
      if (failing.isNotEmpty) {
        return Text(
          L.jiraFailing(failing.first.error ?? ''),
          key: const ValueKey('jira-failing'),
          style: F.text(size: 12, color: p.bad),
        );
      }
      final next = jira.sites.map((s) => s.nextCheckAt).nonNulls.fold<DateTime?>(
        null,
        (a, b) => a == null || b.isBefore(a) ? b : a,
      );
      if (next == null) return const SizedBox.shrink();
      final t = next.toLocal();
      final hm = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
      return Text(L.jiraNextCheck(hm), style: F.text(size: 12, color: p.muted));
    },
  );
}

/// 알림 목록. 화면에 그려지면(안 읽은 게 있으면) 모두 읽음 처리한다.
class JiraNoticeList extends StatefulWidget {
  const JiraNoticeList({super.key, required this.jira, this.dense = false});
  final JiraNotices jira;

  /// 오른쪽 패널처럼 좁은 곳.
  final bool dense;

  @override
  State<JiraNoticeList> createState() => _JiraNoticeListState();
}

class _JiraNoticeListState extends State<JiraNoticeList> {
  /// 이번에 보이기 시작할 때 안 읽음이던 키 (읽음 처리 뒤에도 파란 줄을 잠깐 남긴다).
  Set<String> _fresh = {};

  @override
  void initState() {
    super.initState();
    widget.jira.addListener(_onChange);
    _markSoon();
  }

  @override
  void dispose() {
    widget.jira.removeListener(_onChange);
    super.dispose();
  }

  void _onChange() {
    if (!mounted) return;
    setState(() {});
    _markSoon();
  }

  void _markSoon() {
    final j = widget.jira;
    if (j.unread == 0) return;
    _fresh = {..._fresh, ...j.notices.take(j.unread).map((n) => n.key)};
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.jira.markRead();
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final list = widget.jira.notices;
    if (list.isEmpty) {
      return Center(
        child: Text(L.jiraNoNotices, style: F.text(size: 13, color: p.muted)),
      );
    }
    return ListView.builder(
      itemCount: list.length,
      itemBuilder: (context, i) => _NoticeRow(notice: list[i], fresh: _fresh.contains(list[i].key), dense: widget.dense),
    );
  }
}

class _NoticeRow extends StatelessWidget {
  const _NoticeRow({required this.notice, required this.fresh, required this.dense});
  final JiraNotice notice;
  final bool fresh;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final what = switch (notice.kind) {
      JiraNoticeKind.assigned => L.jiraAssignedBy(notice.actor),
      JiraNoticeKind.mentioned => L.jiraMentionedBy(notice.actor),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: p.surface2,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          key: ValueKey('jira-notice-${notice.key}'),
          borderRadius: BorderRadius.circular(8),
          onTap: () => openInBrowser(notice.url),
          child: Container(
            padding: EdgeInsets.all(dense ? 8 : 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border(left: BorderSide(color: fresh ? jiraBlue : const Color(0x00000000), width: 3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(notice.issueKey, style: F.code(size: 12, color: jiraBlue)),
                    const SizedBox(width: S.s2),
                    Expanded(
                      child: Text(
                        notice.summary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: F.text(size: 13, color: p.fg),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(what, style: F.text(size: 12, color: p.muted)),
                if (notice.excerpt case final ex? when !dense)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(ex, maxLines: 2, overflow: TextOverflow.ellipsis, style: F.text(size: 12, color: p.fg2)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 빨간 숫자 배지 (0이면 안 그린다).
class UnreadBadge extends StatelessWidget {
  const UnreadBadge({super.key, required this.count});
  final int count;

  @override
  Widget build(BuildContext context) {
    if (count <= 0) return const SizedBox.shrink();
    return Container(
      key: const ValueKey('jira-badge'),
      constraints: const BoxConstraints(minWidth: 16),
      height: 16,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      alignment: Alignment.center,
      decoration: BoxDecoration(color: context.pal.bad, borderRadius: BorderRadius.circular(8)),
      child: Text(
        count > 99 ? '99+' : '$count',
        style: F.text(size: 10, weight: 700, color: const Color(0xFFFFFFFF)),
      ),
    );
  }
}
