// Jira 화면 (DESIGN.md M6.5-J1·J2). 상단 바 [◆ Jira]로 연다. 2단계는 세 칸 작업 공간
// (왼쪽 jira/jira_nav.dart, 가운데 jira/jira_list.dart·jira_notices_pane.dart, 오른쪽 jira/jira_detail.dart).

import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../api/jira_types.dart';
import '../i18n/strings.dart';
import '../state/jira_my_work.dart';
import '../state/jira_notices.dart';
import '../state/jira_query.dart' show andJql, teamPersonCondition, teamTileCondition;
import '../state/jira_team.dart';
import '../state/jira_workspace.dart';
import '../theme/tokens.dart';
import 'jira/jira_common.dart';
import 'jira/jira_detail.dart';
import 'jira/jira_list.dart';
import 'jira/jira_my_work.dart';
import 'jira/jira_nav.dart';
import 'jira/jira_notices_pane.dart';
import 'jira/jira_session_chip.dart';
import 'jira/jira_team.dart';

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
    this.easyStore,
    this.sessions,
    this.onStartWorktree,
    this.onOpenAccounts,
    this.debounce = const Duration(milliseconds: 300),
  });
  final JiraNotices jira;
  final JiraWorkspaceApi? api;
  final JiraViewsStore? store;

  /// 팀 보드·"멈춤으로 볼 상태" (J3). 없으면(테스트) 저장하지 않는다.
  final JiraEasyStore? easyStore;

  /// pitwall 세션 목록 (세션 칩, J3). 없으면 칩을 그리지 않는다.
  final JiraSessionSource? sessions;
  final void Function(JiraIssueDetail detail)? onStartWorktree;
  final VoidCallback? onOpenAccounts;
  final Duration debounce;

  @override
  State<JiraView> createState() => _JiraViewState();
}

class _JiraViewState extends State<JiraView> {
  JiraWorkspaceController? _ws;

  /// 내 할 일 (J3). 사이트마다 만들고, 사이트를 바꾸거나 화면을 닫으면 버린다.
  JiraMyWorkController? _myWork;

  /// 팀 현황 (J3). 사이트마다 만든다.
  JiraTeamController? _team;

  /// 오른쪽에 요약을 보이는 팀원 (팀 현황에서 눌렀을 때).
  JiraTeamPerson? _person;

  /// [표로 보기]로 연 목록과 그 전에 보던 곳 ([돌아가기]).
  JiraNav? _openedList;
  JiraNav? _backTo;

  /// "멈춤으로 볼 상태" (사이트 → 상태 id). 화면을 열 때와 왼쪽에서 고를 때 다시 읽는다.
  Map<String, List<String>> _stalledIds = const {};
  JiraNav? _lastNav;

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
    _readStalled();
    final ws = JiraWorkspaceController(
      api: api,
      store: widget.store,
      debounce: widget.debounce,
      stalledStatuses: (site) => _stalledIds[site] ?? const [],
    )..addListener(_onWs);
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
    _myWork?.dispose();
    _team?.dispose();
    super.dispose();
  }

  void _readStalled() => _stalledIds = widget.easyStore?.loadJiraStalledStatuses() ?? const {};

  void _onWs() {
    final ws = _ws!;
    _sync(ws);
    // 목록을 새로 받기 시작하면 "새 변경 있음"을 지운다.
    if (ws.loading && !_wasLoading && _newChanges) setState(() => _newChanges = false);
    _wasLoading = ws.loading;
  }

  /// 사이트·왼쪽 선택에 맞춰 내 할 일을 만들고 받는다. 화면이 열려 있을 때만 묻는다.
  void _sync(JiraWorkspaceController ws) {
    final site = ws.site;
    if (site == null) return;
    if (ws.nav != _lastNav) {
      _lastNav = ws.nav;
      _readStalled();
      if (ws.nav != _openedList) _openedList = _backTo = null;
      _person = null;
    }
    var mw = _myWork;
    if (mw == null || mw.siteId != site.siteId) {
      mw?.dispose();
      mw = _myWork = JiraMyWorkController(api: ws.api, siteId: site.siteId, notices: widget.jira, stalled: ws.stalled);
      _team?.dispose();
      final team = _team = JiraTeamController(api: ws.api, siteId: site.siteId, store: widget.easyStore);
      // 고른 보드의 이름 (서버 30분 캐시). 고른 보드가 없으면 [보드 고르기]를 열 때 받는다.
      if (team.selectedBoards.isNotEmpty) team.loadBoards();
    }
    if (ws.nav is JiraNavMyWork && !mw.loaded) {
      mw.stalled = ws.stalled;
      mw.load();
    } else if (mw.stalled != ws.stalled) {
      mw.setStalled(ws.stalled);
    }
  }

  /// 왼쪽 "팀"의 보드: 고를 때마다 센다 (타이머 없음).
  void _openTeam(int boardId) {
    final ws = _ws!, team = _team;
    if (team == null) return;
    ws.selectNav(JiraNavTeam(boardId));
    team.stalledStatuses = _stalledIds[team.siteId] ?? const [];
    team.load(boardId);
  }

  /// 팀 현황의 이슈 줄·팀원 요약의 이슈: 오른쪽에 상세.
  void _openIssue(String key) {
    setState(() => _person = null);
    _ws?.select(key);
  }

  /// [표로 보기]: 그 JQL로 J2 목록을 열고 [돌아가기]를 보인다.
  void _openList(String title, String jql) {
    final ws = _ws!;
    final back = ws.nav;
    final nav = JiraNavFilter(JiraFilter(id: 'pitwall:$title', name: title, jql: jql));
    ws.selectNav(nav);
    _openedList = nav;
    _backTo = back;
    setState(() {});
  }

  /// 팀 현황 숫자 칸: 범위 JQL에 그 칸의 조건을 붙여 목록을 연다. 조건이 없으면(멈춤 조건 없음) 열지 않는다.
  void _openTile(String id, String label) {
    final ws = _ws, t = _team?.team;
    if (ws == null || t == null || t.scope.jql.isEmpty) return;
    final cond = teamTileCondition(id, stalled: ws.stalled);
    if (cond == null) return;
    _openList('${t.scope.name} · $label', andJql(t.scope.jql, cond));
  }

  void _goBack() {
    final back = _backTo;
    if (back != null) _ws?.selectNav(back);
  }

  /// 카드의 [시작]: 상세를 받아 J2 [worktree에서 시작]과 같이 연다.
  Future<void> _start(String key) async {
    final ws = _ws, onStart = widget.onStartWorktree;
    if (ws == null || onStart == null) return;
    if (ws.selectedKey != key || ws.detail == null) await ws.select(key);
    final d = ws.detail;
    if (mounted && d != null && d.row.key == key) onStart(d);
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
        final view = LayoutBuilder(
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
                      child: JiraNavPane(
                        ws: ws,
                        notices: widget.jira,
                        team: _team,
                        onTeam: _openTeam,
                        onPickBoards: _team == null ? null : () => showTeamBoardPicker(context, _team!),
                      ),
                    ),
                  ),
                  Expanded(
                    child: switch (ws.nav) {
                      JiraNavNotices() => JiraNoticesPane(jira: widget.jira, ws: ws),
                      JiraNavMyWork() when _myWork != null => JiraMyWorkPane(
                        ws: ws,
                        mw: _myWork!,
                        onRefresh: () {
                          _readStalled();
                          _myWork?.stalled = ws.stalled;
                          _myWork?.refresh();
                        },
                        onOpenTable: _openList,
                        onStart: widget.onStartWorktree == null ? null : _start,
                      ),
                      JiraNavTeam() when _team != null => JiraTeamPane(
                        team: _team!,
                        selectedPerson: _person?.user.id,
                        onRefresh: () {
                          _readStalled();
                          final t = _team!;
                          t.stalledStatuses = _stalledIds[t.siteId] ?? const [];
                          t.refresh();
                        },
                        onPerson: (x) => setState(() => _person = x),
                        onIssue: _openIssue,
                        onTile: _team!.team?.scope.jql.isNotEmpty ?? false ? _openTile : null,
                      ),
                      _ => JiraListPane(
                        ws: ws,
                        newChanges: _newChanges,
                        onOpenAccounts: widget.onOpenAccounts,
                        onBack: _backTo != null && ws.nav == _openedList ? _goBack : null,
                      ),
                    },
                  ),
                  SizedBox(
                    width: narrow ? 290 : 340,
                    child: switch ((_person, _team?.team)) {
                      (final x?, final t?) when ws.nav is JiraNavTeam => JiraPersonPane(
                        key: ValueKey('jira-person-${x.user.id}'),
                        person: x,
                        team: t,
                        onIssue: _openIssue,
                        onClose: () => setState(() => _person = null),
                        onList: t.scope.jql.isEmpty || x.user.id.isEmpty
                            ? null
                            : () => _openList(x.user.name, andJql(t.scope.jql, teamPersonCondition(x.user.id))),
                      ),
                      _ => JiraDetailPane(ws: ws, onStartWorktree: widget.onStartWorktree),
                    },
                  ),
                ],
              ),
            );
          },
        );
        final src = widget.sessions;
        return src == null ? view : JiraSessionScope(source: src, child: view);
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
              const JiraMark(size: 16),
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

/// 좁은 알림 목록 (서버에 붙지 않았을 때의 Jira 화면). 보이기만 해서는 읽음이 아니다 (M6.5-J2).
/// 줄을 누르면 그 알림만 읽음으로 하고 브라우저로 연다.
class JiraNoticeList extends StatelessWidget {
  const JiraNoticeList({super.key, required this.jira, this.dense = false});
  final JiraNotices jira;

  /// 오른쪽 패널처럼 좁은 곳.
  final bool dense;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: jira,
    builder: (context, _) {
      final p = context.pal;
      final list = jira.notices;
      if (list.isEmpty) {
        return Center(
          child: Text(L.jiraNoNotices, style: F.text(size: 13, color: p.muted)),
        );
      }
      return ListView.builder(
        itemCount: list.length,
        itemBuilder: (context, i) => _NoticeRow(
          notice: list[i],
          fresh: jira.isUnread(list[i]),
          dense: dense,
          onTap: () {
            jira.markOne(list[i].key);
            openInBrowser(list[i].url);
          },
        ),
      );
    },
  );
}

class _NoticeRow extends StatelessWidget {
  const _NoticeRow({required this.notice, required this.fresh, required this.dense, required this.onTap});
  final JiraNotice notice;
  final bool fresh;
  final bool dense;
  final VoidCallback onTap;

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
          onTap: onTap,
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
