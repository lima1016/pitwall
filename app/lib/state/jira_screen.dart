// Jira 화면 하나의 상태 (DESIGN.md M6.5-J2·J3, 8.1 "사이드바" 화면 메뉴). 사이드바(Jira 메뉴)와 가운데(목록·상세)가
// 같이 본다. 앱 셸이 Jira 화면을 열 때 만들고 닫을 때 버린다 (spec 2026-12-02-jira-workspace §5.9). 타이머는 없다.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../api/jira_types.dart';
import 'jira_my_work.dart';
import 'jira_notices.dart';
import 'jira_query.dart' show andJql, teamTileCondition;
import 'jira_team.dart';
import 'jira_workspace.dart';

class JiraScreen extends ChangeNotifier {
  JiraScreen({
    required this.jira,
    required JiraWorkspaceApi? api,
    JiraViewsStore? store,
    this.easyStore,
    Duration debounce = const Duration(milliseconds: 300),
  }) {
    _topNotice = jira.notices.firstOrNull?.key;
    _accountsEpoch = jira.accountsEpoch;
    jira.addListener(_onJira);
    if (api == null) return;
    readStalled();
    final ws = JiraWorkspaceController(
      api: api,
      store: store,
      debounce: debounce,
      stalledStatuses: (site) => _stalledIds[site] ?? const [],
    )..addListener(_onWs);
    this.ws = ws;
    final req = jira.takeOpenRequest();
    ws.open(
      siteId: req?.siteId,
      hasUnread: jira.unread > 0,
      nav: req == null ? null : (req.notices ? const JiraNavNotices() : const JiraNavMine(JiraMine.assigned)),
      issueKey: req?.issueKey,
      commentId: req?.commentId,
    );
  }

  final JiraNotices jira;

  /// 팀 보드·"멈춤으로 볼 상태" (J3). 없으면(테스트) 저장하지 않는다.
  final JiraEasyStore? easyStore;

  /// 작업 공간. 서버에 붙어 있지 않으면 null(알림 목록만).
  JiraWorkspaceController? ws;

  /// 내 할 일 (J3). 사이트마다 만들고, 사이트를 바꾸거나 화면을 닫으면 버린다.
  JiraMyWorkController? myWork;

  /// 팀 현황 (J3). 사이트마다 만든다.
  JiraTeamController? team;

  /// 오른쪽에 요약을 보이는 팀원 (팀 현황에서 눌렀을 때).
  JiraTeamPerson? get person => _person;
  JiraTeamPerson? _person;

  /// [표로 보기]로 연 목록과 그 전에 보던 곳 ([돌아가기]).
  JiraNav? _openedList;
  JiraNav? _backTo;

  /// 목록에 [돌아가기]를 보인다: [표로 보기]로 연 목록을 보고 있다.
  bool get canGoBack => _backTo != null && ws?.nav == _openedList;

  /// "멈춤으로 볼 상태" (사이트 → 상태 id). 화면을 열 때와 왼쪽에서 고를 때 다시 읽는다.
  Map<String, List<String>> _stalledIds = const {};
  JiraNav? _lastNav;

  /// 목록을 받은 뒤 새 알림이 왔다 ("새 변경 있음").
  bool get newChanges => _newChanges;
  bool _newChanges = false;
  String? _topNotice;
  int _accountsEpoch = 0;
  bool _wasLoading = false;

  bool _disposed = false;

  /// 버렸다 (테스트: 화면을 닫으면 버리는지).
  @visibleForTesting
  bool get disposed => _disposed;

  @override
  void dispose() {
    _disposed = true;
    jira.removeListener(_onJira);
    ws?.dispose();
    myWork?.dispose();
    team?.dispose();
    super.dispose();
  }

  void readStalled() => _stalledIds = easyStore?.loadJiraStalledStatuses() ?? const {};

  /// 지금 사이트의 "멈춤으로 볼 상태".
  List<String> stalledFor(String siteId) => _stalledIds[siteId] ?? const [];

  void _onWs() {
    final ws = this.ws!;
    _sync(ws);
    // 목록을 새로 받기 시작하면 "새 변경 있음"을 지운다.
    if (ws.loading && !_wasLoading && _newChanges) {
      _newChanges = false;
      notifyListeners();
    }
    _wasLoading = ws.loading;
  }

  /// 사이트·왼쪽 선택에 맞춰 내 할 일을 만들고 받는다. 화면이 열려 있을 때만 묻는다.
  void _sync(JiraWorkspaceController ws) {
    final site = ws.site;
    if (site == null) {
      // 계정을 지워 사이트가 하나도 남지 않았다: 그 사이트의 내 할 일·팀을 버린다.
      if (myWork != null || team != null) {
        myWork?.dispose();
        team?.dispose();
        myWork = null;
        team = null;
        _person = null;
      }
      return;
    }
    if (ws.nav != _lastNav) {
      _lastNav = ws.nav;
      readStalled();
      if (ws.nav != _openedList) _openedList = _backTo = null;
      _person = null;
    }
    var mw = myWork;
    if (mw == null || mw.siteId != site.siteId) {
      mw?.dispose();
      mw = myWork = JiraMyWorkController(api: ws.api, siteId: site.siteId, notices: jira, stalled: ws.stalled);
      team?.dispose();
      final t = team = JiraTeamController(api: ws.api, siteId: site.siteId, store: easyStore)..addListener(_onTeam);
      // 고른 보드의 이름 (서버 30분 캐시). 고른 보드가 없으면 [보드 고르기]를 열 때 받는다.
      if (t.selectedBoards.isNotEmpty) t.loadBoards();
    }
    if (ws.nav is JiraNavMyWork && !mw.loaded) {
      mw.stalled = ws.stalled;
      mw.load();
    } else if (mw.stalled != ws.stalled) {
      mw.setStalled(ws.stalled);
    }
  }

  /// 보던 보드를 메뉴에서 빼면([×]·[＋ 보드] 창) 그 화면을 남기지 않고 내 할 일로 돌아간다.
  void _onTeam() {
    final ws = this.ws, t = team;
    if (ws == null || t == null) return;
    if (ws.nav case JiraNavTeam(:final boardId) when !t.selectedBoards.contains(boardId)) {
      _person = null;
      ws.selectNav(JiraWorkspaceController.defaultNav);
    }
  }

  /// 왼쪽 "팀"의 보드: 고를 때마다 센다 (타이머 없음).
  void openTeam(int boardId) {
    final ws = this.ws, t = team;
    if (ws == null || t == null) return;
    ws.selectNav(JiraNavTeam(boardId));
    t.stalledStatuses = stalledFor(t.siteId);
    t.load(boardId);
  }

  /// 팀 현황의 팀원: 오른쪽에 요약. null이면 닫는다.
  void showPerson(JiraTeamPerson? x) {
    _person = x;
    notifyListeners();
  }

  /// 팀 현황의 이슈 줄·팀원 요약의 이슈: 오른쪽에 상세.
  void openIssue(String key) {
    _person = null;
    notifyListeners();
    ws?.select(key);
  }

  /// [표로 보기]: 그 JQL로 J2 목록을 열고 [돌아가기]를 보인다.
  void openList(String title, String jql) {
    final ws = this.ws;
    if (ws == null) return;
    final back = ws.nav;
    final nav = JiraNavFilter(JiraFilter(id: 'pitwall:$title', name: title, jql: jql));
    ws.selectNav(nav);
    _openedList = nav;
    _backTo = back;
    notifyListeners();
  }

  /// 팀 현황 숫자 칸: 범위 JQL에 그 칸의 조건을 붙여 목록을 연다. 조건이 없으면(멈춤 조건 없음) 열지 않는다.
  void openTile(String id, String label) {
    final ws = this.ws, t = team?.team;
    if (ws == null || t == null || t.scope.jql.isEmpty) return;
    final cond = teamTileCondition(id, stalled: ws.stalled);
    if (cond == null) return;
    openList('${t.scope.name} · $label', andJql(t.scope.jql, cond));
  }

  void goBack() {
    final back = _backTo;
    if (back != null) ws?.selectNav(back);
  }

  /// 내 할 일 ↻: 멈춤 조건을 다시 읽고 다시 받는다.
  void refreshMyWork() {
    readStalled();
    final mw = myWork, ws = this.ws;
    if (mw == null || ws == null) return;
    mw.stalled = ws.stalled;
    mw.refresh();
  }

  /// 팀 현황 ↻.
  void refreshTeam() {
    readStalled();
    final t = team;
    if (t == null) return;
    t.stalledStatuses = stalledFor(t.siteId);
    t.refresh();
  }

  /// 카드의 [시작]: 상세를 받아 J2 [worktree에서 시작]과 같이 연다.
  Future<void> start(String key, void Function(JiraIssueDetail detail) onStart) async {
    final ws = this.ws;
    if (ws == null) return;
    if (ws.selectedKey != key || ws.detail == null) await ws.select(key);
    final d = ws.detail;
    if (!_disposed && d != null && d.row.key == key) onStart(d);
  }

  void _onJira() {
    final ws = this.ws;
    // 설정에서 계정을 더하거나 지웠다: 사이트 목록을 다시 받는다.
    if (jira.accountsEpoch != _accountsEpoch) {
      _accountsEpoch = jira.accountsEpoch;
      if (ws != null) unawaited(ws.reloadSites());
    }
    final top = jira.notices.firstOrNull?.key;
    if (top != _topNotice) {
      _topNotice = top;
      if (ws != null && ws.nav is! JiraNavNotices && top != null) {
        _newChanges = true;
        notifyListeners();
      }
    }
    // 이미 열려 있을 때 들어온 열기 요청 (Windows 알림·오른쪽 탭).
    if (ws != null && jira.openRequest != null) {
      final req = jira.takeOpenRequest()!;
      if (req.siteId != null) ws.setSite(req.siteId!);
      ws.selectNav(req.notices ? const JiraNavNotices() : const JiraNavMine(JiraMine.assigned));
      if (req.issueKey != null) ws.select(req.issueKey!, commentId: req.commentId);
    }
  }
}
