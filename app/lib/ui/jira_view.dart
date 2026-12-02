// Jira 화면 (DESIGN.md M6.5-J1·J2). 상단 바 [◆ Jira]로 연다. 2단계는 세 칸 작업 공간
// (왼쪽 jira/jira_nav.dart, 가운데 jira/jira_list.dart·jira_notices_pane.dart, 오른쪽 jira/jira_detail.dart).

import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../api/jira_types.dart';
import '../i18n/strings.dart';
import '../state/jira_notices.dart';
import '../state/jira_workspace.dart';
import '../theme/tokens.dart';
import 'jira/jira_detail.dart';
import 'jira/jira_list.dart';
import 'jira/jira_nav.dart';
import 'jira/jira_notices_pane.dart';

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

/// 가운데 Jira 화면 (M6.5-J2 작업 공간). 왼쪽 / 가운데 / 오른쪽 세 칸.
/// [JiraWorkspaceController]를 화면과 함께 만들고 버린다 (spec §5.9). 서버에 붙어 있지 않으면 알림 목록만.
class JiraView extends StatefulWidget {
  const JiraView({
    super.key,
    required this.jira,
    required this.api,
    this.store,
    this.onStartWorktree,
    this.onOpenAccounts,
    this.debounce = const Duration(milliseconds: 300),
  });
  final JiraNotices jira;
  final JiraWorkspaceApi? api;
  final JiraViewsStore? store;
  final void Function(JiraIssueDetail detail)? onStartWorktree;
  final VoidCallback? onOpenAccounts;
  final Duration debounce;

  @override
  State<JiraView> createState() => _JiraViewState();
}

class _JiraViewState extends State<JiraView> {
  JiraWorkspaceController? _ws;

  /// 목록을 받은 뒤 새 알림이 왔다 ("새 변경 있음").
  bool _newChanges = false;
  String? _topNotice;
  bool _wasLoading = false;

  @override
  void initState() {
    super.initState();
    final api = widget.api;
    _topNotice = widget.jira.notices.firstOrNull?.key;
    widget.jira.addListener(_onJira);
    if (api == null) return;
    final ws = JiraWorkspaceController(api: api, store: widget.store, debounce: widget.debounce)..addListener(_onWs);
    _ws = ws;
    final req = widget.jira.takeOpenRequest();
    ws.open(
      siteId: req?.siteId,
      hasUnread: widget.jira.unread > 0,
      nav: req == null ? null : (req.notices ? const JiraNavNotices() : const JiraNavMine(JiraMine.assigned)),
      issueKey: req?.issueKey,
      commentId: req?.commentId,
    );
  }

  @override
  void dispose() {
    widget.jira.removeListener(_onJira);
    _ws?.dispose();
    super.dispose();
  }

  void _onWs() {
    final ws = _ws!;
    // 목록을 새로 받기 시작하면 "새 변경 있음"을 지운다.
    if (ws.loading && !_wasLoading && _newChanges) setState(() => _newChanges = false);
    _wasLoading = ws.loading;
  }

  void _onJira() {
    final ws = _ws;
    final top = widget.jira.notices.firstOrNull?.key;
    if (top != _topNotice) {
      _topNotice = top;
      if (ws != null && ws.nav is! JiraNavNotices && top != null) setState(() => _newChanges = true);
    }
    // 이미 열려 있을 때 들어온 열기 요청 (Windows 알림·오른쪽 탭).
    if (ws != null && widget.jira.openRequest != null) {
      final req = widget.jira.takeOpenRequest()!;
      if (req.siteId != null) ws.setSite(req.siteId!);
      ws.selectNav(req.notices ? const JiraNavNotices() : const JiraNavMine(JiraMine.assigned));
      if (req.issueKey != null) ws.select(req.issueKey!, commentId: req.commentId);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ws = _ws;
    if (ws == null) return _NoticesOnly(jira: widget.jira);
    final p = context.pal;
    return ListenableBuilder(
      listenable: ws,
      builder: (context, _) {
        if (ws.site == null) {
          return Container(
            color: p.bg,
            alignment: Alignment.center,
            child: ws.loadingSites
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : Text(L.jiraNoSite, style: F.text(size: 13, color: p.muted)),
          );
        }
        return LayoutBuilder(
          builder: (context, box) {
            final narrow = box.maxWidth < 1000;
            return Container(
              color: p.bg,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: narrow ? 180 : 220,
                    child: DecoratedBox(
                      decoration: BoxDecoration(border: Border(right: BorderSide(color: p.line))),
                      child: JiraNavPane(ws: ws, notices: widget.jira),
                    ),
                  ),
                  Expanded(
                    child: ws.nav is JiraNavNotices
                        ? JiraNoticesPane(jira: widget.jira, ws: ws)
                        : JiraListPane(ws: ws, newChanges: _newChanges, onOpenAccounts: widget.onOpenAccounts),
                  ),
                  SizedBox(
                    width: narrow ? 290 : 340,
                    child: JiraDetailPane(ws: ws, onStartWorktree: widget.onStartWorktree),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

/// 서버에 붙어 있지 않을 때: 알림 목록만.
class _NoticesOnly extends StatelessWidget {
  const _NoticesOnly({required this.jira});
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
