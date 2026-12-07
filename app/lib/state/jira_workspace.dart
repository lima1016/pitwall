// Jira 작업 공간 상태 (DESIGN.md M6.5-J2, spec 2026-12-02 §5).
// Jira 화면과 함께 만들고 버린다. BoardController에 넣지 않는다 (§5.9).
// 요청은 화면이 열릴 때와 사용자가 고르거나 누를 때만. 타이머는 칩 입력 뒤 디바운스 하나뿐이다.
// 쓰기(상태 바꾸기·댓글)는 누를 때 한 번만 보내고 다시 보내지 않는다.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../api/jira_types.dart';
import 'jira_query.dart';

/// "내 이슈" 목록.
enum JiraMine { assigned, reported, mentioned, watching }

/// 왼쪽에서 고른 곳.
sealed class JiraNav {
  const JiraNav();
}

class JiraNavNotices extends JiraNav {
  const JiraNavNotices();

  @override
  bool operator ==(Object other) => other is JiraNavNotices;

  @override
  int get hashCode => 1;
}

/// 내 할 일 세 칸 (J3, 화면을 열 때 기본). 목록은 [JiraMyWorkController]가 받는다.
class JiraNavMyWork extends JiraNav {
  const JiraNavMyWork();

  @override
  bool operator ==(Object other) => other is JiraNavMyWork;

  @override
  int get hashCode => 2;
}

/// 팀 현황 (J3). 숫자는 [JiraTeamController]가 받는다.
class JiraNavTeam extends JiraNav {
  const JiraNavTeam(this.boardId);
  final int boardId;

  @override
  bool operator ==(Object other) => other is JiraNavTeam && other.boardId == boardId;

  @override
  int get hashCode => Object.hash(3, boardId);
}

class JiraNavMine extends JiraNav {
  const JiraNavMine(this.mine);
  final JiraMine mine;

  @override
  bool operator ==(Object other) => other is JiraNavMine && other.mine == mine;

  @override
  int get hashCode => mine.hashCode;
}

class JiraNavFilter extends JiraNav {
  const JiraNavFilter(this.filter);
  final JiraFilter filter;

  @override
  bool operator ==(Object other) => other is JiraNavFilter && other.filter.id == filter.id;

  @override
  int get hashCode => filter.id.hashCode;
}

class JiraNavView extends JiraNav {
  const JiraNavView(this.view);
  final JiraSavedView view;

  @override
  bool operator ==(Object other) => other is JiraNavView && other.view == view;

  @override
  int get hashCode => view.hashCode;
}

/// 저장한 보기를 읽고 쓰는 곳 (`app_settings.json` `jira_views`).
abstract interface class JiraViewsStore {
  List<JiraSavedView> loadJiraViews();
  Future<void> saveJiraViews(List<JiraSavedView> views);

  /// 상세 칸 폭 (`jira_detail_width`). 없거나 범위 밖이면 null.
  double? loadJiraDetailWidth();
  Future<void> saveJiraDetailWidth(double width);
}

enum JiraCommentState { idle, sending, unknownResult, error }

class JiraWorkspaceController extends ChangeNotifier {
  JiraWorkspaceController({
    required this.api,
    this.store,
    this.debounce = const Duration(milliseconds: 300),
    this.stalledStatuses,
  }) : views = store?.loadJiraViews() ?? const [],
       detailWidth = store?.loadJiraDetailWidth();

  final JiraWorkspaceApi api;
  final JiraViewsStore? store;
  final Duration debounce;

  /// 사이트의 "멈춤으로 볼 상태" (`app_settings.json` `jira_stalled_statuses`). 부를 때마다 읽는다.
  final List<String> Function(String siteId)? stalledStatuses;

  /// 상세 칸 폭 범위 (2026-12-05 사용자 요청: 끌어서 조절).
  static const detailMin = 290.0, detailMax = 720.0;

  /// 사용자가 끌어 정한 상세 칸 폭. null이면 기본(창 폭에 따라 290/340).
  double? detailWidth;

  /// 끄는 동안. 저장은 [saveDetailWidth]에서 한 번.
  void setDetailWidth(double w) {
    final v = w.clamp(detailMin, detailMax).toDouble();
    if (v == detailWidth) return;
    detailWidth = v;
    _notify();
  }

  /// 끌기를 마쳤을 때 저장한다. 실패해도 이번 실행은 그 폭.
  void saveDetailWidth() {
    final w = detailWidth;
    if (w != null) unawaited(store?.saveJiraDetailWidth(w).catchError((Object _) {}));
  }

  /// 화면을 열 때 기본으로 고르는 곳.
  static const defaultNav = JiraNavMyWork();

  static const pageSize = 50;

  /// 한 목록에서 이어 받는 최대 줄 수. 그 뒤로는 "필터를 좁혀 주세요".
  static const maxRows = 500;

  /// 댓글 길이 상한.
  static const maxComment = 8000;

  bool _disposed = false;
  bool get disposed => _disposed;
  Timer? _timer;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // ---- 사이트와 값 목록 ----

  List<JiraSite> sites = const [];
  JiraSite? site;
  bool loadingSites = false;
  JiraError? siteError;
  JiraCounts counts = const JiraCounts();
  List<JiraFilter> filters = const [];
  JiraFields fields = JiraFields.empty;

  /// 플래그 필드 id (J3). 없거나 모르면 null.
  String? flaggedField;

  /// 멈춤 조건 (spec 2026-12-02-jira-easy §5). 플래그 필드도 고른 상태도 없으면 null.
  String? get stalled {
    final s = site;
    if (s == null) return null;
    return stalledClause(flaggedField, stalledStatuses?.call(s.siteId) ?? const []);
  }

  // ---- 목록 ----

  JiraNav nav = const JiraNavNotices();
  JiraChips chips = JiraChips.none;

  /// 켠 빠른 보기 칩 (J3).
  Set<JiraQuick> quick = const {};

  /// 에픽별 묶기 (J3). 받은 페이지 안에서만 묶는다 (요청 없음).
  bool epicGroups = false;
  bool jqlMode = false;

  /// JQL 모드에서 쓴 글.
  String jqlText = '';
  List<JiraIssueRow> rows = const [];
  String? _nextToken;
  int? total;
  bool loading = false;
  bool loadingMore = false;
  JiraError? listError;
  DateTime? refreshedAt;
  int _listGen = 0;

  // ---- 상세 ----

  String? selectedKey;

  /// 알림에서 온 멘션 댓글 id (강조).
  String? highlightCommentId;
  JiraIssueDetail? detail;
  bool detailLoading = false;
  JiraError? detailError;
  int _detailGen = 0;
  /// 고른 이슈가 바뀔 때만 오른다. 상태·댓글·담당자 쓰기는 이것으로 늦은 응답을 가린다
  /// (같은 이슈를 다시 받는 [reloadDetail]로는 버리지 않는다).
  int _selectGen = 0;
  List<JiraTransition>? transitions;
  bool transitionsLoading = false;
  bool transitioning = false;
  JiraError? transitionError;
  JiraCommentState commentState = JiraCommentState.idle;
  JiraError? commentError;

  /// 담당자를 바꾸는 중 (J3). 그동안 담당자 칸을 잠근다.
  bool assigning = false;
  JiraError? assignError;

  // ---- 저장한 보기 ----

  List<JiraSavedView> views;

  List<JiraSavedView> get siteViews => [
    for (final v in views)
      if (v.siteId == site?.siteId) v,
  ];

  /// 다음 페이지가 있고 상한 아래다.
  bool get hasMore => _nextToken != null && rows.length < maxRows;

  /// 상한에 닿아 더 받지 않는다.
  bool get capped => _nextToken != null && rows.length >= maxRows;

  /// 칩과 검색을 쓸 수 있는 목록 ("나를 멘션"·알림은 아니다).
  bool get searchable => _listNav(nav) && nav != const JiraNavMine(JiraMine.mentioned);

  /// 가운데에 J2 목록을 받는 곳 (알림·내 할 일·팀은 아니다).
  static bool _listNav(JiraNav n) => n is! JiraNavNotices && n is! JiraNavMyWork && n is! JiraNavTeam;

  JiraBase get base => switch (nav) {
    JiraNavMine(mine: JiraMine.assigned) => JiraBase.assigned,
    JiraNavMine(mine: JiraMine.reported) => JiraBase.reported,
    JiraNavMine(mine: JiraMine.watching) => JiraBase.watching,
    JiraNavFilter(:final filter) => JiraBase(filter.jql),
    JiraNavView(:final view) => JiraBase(view.jql),
    _ => const JiraBase(''),
  };

  /// 칩과 빠른 보기 칩이 만든 JQL.
  String get builtJql => withQuick(buildJql(base, chips), quick, stalled: stalled);

  /// 지금 검색에 쓰는 JQL.
  String get currentJql => jqlMode ? jqlText : builtJql;

  /// JQL 모드에서 칩이 만든 것과 다르게 고쳤다 (기본으로 돌아갈 때 확인을 받는다).
  bool get jqlEdited => jqlMode && jqlText.trim() != builtJql.trim();

  /// 화면을 열 때. 사이트·값 목록·필터·개수를 한 번 받고 처음 목록을 연다.
  /// [issueKey]가 있으면 그 이슈 상세를 연다 (Windows 알림·오른쪽 탭에서 들어올 때).
  Future<void> open({String? siteId, JiraNav? nav, bool hasUnread = false, String? issueKey, String? commentId}) async {
    loadingSites = true;
    _notify();
    try {
      sites = await api.jiraSites();
      siteError = null;
    } catch (e) {
      siteError = JiraError.of(e);
    }
    if (_disposed) return;
    loadingSites = false;
    site = sites.where((s) => s.siteId == siteId).firstOrNull ?? sites.firstOrNull;
    if (site == null) {
      _notify();
      return;
    }
    unawaited(_loadSiteData());
    selectNav(nav ?? (hasUnread ? const JiraNavNotices() : defaultNav));
    if (issueKey != null) unawaited(select(issueKey, commentId: commentId));
  }

  int _sitesGen = 0;

  /// 계정을 더하거나 지웠을 때 사이트 목록을 다시 받는다. 보던 사이트가 남아 있으면 그대로, 지워졌으면 남은 첫 사이트로
  /// ([setSite]와 같이 비운다), 하나도 없으면 사이트 없음. 실패하면 그대로 둔다.
  Future<void> reloadSites() async {
    final gen = ++_sitesGen;
    final List<JiraSite> next;
    try {
      next = await api.jiraSites();
    } catch (_) {
      return;
    }
    if (_disposed || gen != _sitesGen) return;
    sites = next;
    siteError = null;
    final cur = site;
    final kept = cur == null ? null : next.where((s) => s.siteId == cur.siteId).firstOrNull;
    if (kept != null) {
      site = kept;
      _notify();
      return;
    }
    final first = next.firstOrNull;
    if (first == null) {
      site = null;
      _clearSite();
      _timer?.cancel();
      _listGen++;
      _resetList();
      loading = false;
      _notify();
      return;
    }
    site = first;
    _clearSite();
    unawaited(_loadSiteData());
    selectNav(cur != null && nav is JiraNavNotices ? nav : defaultNav);
  }

  void _clearSite() {
    counts = const JiraCounts();
    filters = const [];
    fields = JiraFields.empty;
    flaggedField = null;
    _clearDetail();
  }

  /// 사이트를 바꾼다. 목록·상세는 버리고 그 사이트 값 목록을 받는다.
  void setSite(String siteId) {
    final next = sites.where((s) => s.siteId == siteId).firstOrNull;
    if (next == null || next.siteId == site?.siteId) return;
    site = next;
    _clearSite();
    unawaited(_loadSiteData());
    selectNav(nav is JiraNavNotices ? nav : defaultNav);
  }

  Future<void> _loadSiteData() async {
    final s = site;
    if (s == null) return;
    await Future.wait([
      _guard(() => api.jiraFields(s.siteId), (v) => fields = v, s),
      _guard(() => api.jiraFilters(s.siteId), (v) => filters = v, s),
      _guard(() => api.jiraFlaggedField(s.siteId), (v) => flaggedField = v, s),
      _loadCounts(),
    ]);
  }

  Future<void> _loadCounts() async {
    final s = site;
    if (s == null) return;
    await _guard(() => api.jiraCounts(s.siteId), (v) => counts = v, s);
  }

  /// 실패하면 조용히 그대로 둔다. 사이트가 바뀌었거나 화면이 닫혔으면 버린다.
  Future<void> _guard<T>(Future<T> Function() call, void Function(T) apply, JiraSite s) async {
    try {
      final v = await call();
      if (_disposed || site?.siteId != s.siteId) return;
      apply(v);
      _notify();
    } catch (_) {
      // 값 목록·개수는 없어도 화면이 돈다.
    }
  }

  /// 왼쪽에서 고른다. 칩은 그 목록의 시작 칩으로, JQL은 비우고 바로 목록을 받는다(디바운스 없음).
  void selectNav(JiraNav next) {
    // 다른 목록으로 가면 상세를 닫는다(새 목록에 없는 이슈가 남지 않게). 같은 것을 다시 누르면 둔다.
    if (next != nav) _clearDetail();
    nav = next;
    chips = base.startChips;
    quick = const {};
    epicGroups = false;
    jqlMode = false;
    jqlText = '';
    _timer?.cancel();
    _resetList();
    if (!_listNav(next)) {
      _listGen++;
      _notify();
      return;
    }
    unawaited(_search());
  }

  void _resetList() {
    rows = const [];
    _nextToken = null;
    total = null;
    listError = null;
    loadingMore = false;
  }

  /// 칩·검색을 바꾼다. 300ms 뒤 한 번 검색한다.
  void setChips(JiraChips next) {
    chips = next;
    _notify();
    _schedule();
  }

  /// [에픽별 묶기]를 보인다: Cloud이거나, 받은 줄 중 하나라도 에픽이 있다 (Server/DC는 보통 없다).
  bool get canGroupByEpic => (site?.cloud ?? false) || rows.any((r) => r.parent != null);

  /// [에픽별 묶기]를 켜고 끈다. 다시 묻지 않는다.
  void setEpicGroups(bool on) {
    if (on == epicGroups) return;
    epicGroups = on;
    _notify();
  }

  /// 빠른 보기 칩을 켜고 끈다. 300ms 뒤 한 번 검색한다.
  void setQuick(Set<JiraQuick> next) {
    quick = Set.unmodifiable(next);
    _notify();
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(debounce, () {
      _timer = null;
      if (!_disposed) unawaited(_search());
    });
  }

  /// [기본 | JQL] 전환. JQL로 가면 칩이 만든 JQL을 보인다. 확인은 화면이 받는다([jqlEdited]).
  void setJqlMode(bool on) {
    if (on == jqlMode) return;
    jqlMode = on;
    if (on) {
      jqlText = builtJql;
      _notify();
    } else {
      jqlText = '';
      _timer?.cancel();
      unawaited(_search());
    }
  }

  /// JQL 모드에서 Enter.
  void submitJql(String text) {
    jqlText = text;
    _timer?.cancel();
    unawaited(_search());
  }

  /// [↻]: 개수와 지금 목록을 다시 받는다.
  Future<void> refresh() async {
    unawaited(_loadCounts());
    if (!_listNav(nav)) return;
    await _search();
  }

  Future<void> _search() async {
    final s = site;
    if (s == null) return;
    final gen = ++_listGen;
    _resetList();
    loading = true;
    _notify();
    if (nav == const JiraNavMine(JiraMine.mentioned)) {
      try {
        final list = await api.jiraMentions(s.siteId);
        if (_stale(gen)) return;
        rows = list;
        total = list.length;
      } catch (e) {
        if (_stale(gen)) return;
        listError = JiraError.of(e);
      }
      _done();
      return;
    }
    final jql = currentJql.trim();
    if (jql.length > maxJql) {
      listError = const JiraError(JiraErrorKind.jql);
      _done();
      return;
    }
    try {
      final page = await api.jiraSearch(s.siteId, jql, max: pageSize);
      if (_stale(gen)) return;
      rows = page.issues;
      _nextToken = page.nextPageToken;
      total = page.total;
    } catch (e) {
      if (_stale(gen)) return;
      listError = JiraError.of(e);
    }
    _done();
  }

  bool _stale(int gen) => _disposed || gen != _listGen;

  void _done() {
    loading = false;
    refreshedAt = DateTime.now();
    _notify();
  }

  /// 스크롤 끝에서 다음 페이지. 상한(500)에 닿으면 받지 않는다.
  Future<void> loadMore() async {
    final s = site, token = _nextToken;
    if (s == null || token == null || loading || loadingMore || !hasMore) return;
    final gen = _listGen;
    loadingMore = true;
    _notify();
    try {
      final page = await api.jiraSearch(s.siteId, currentJql.trim(), pageToken: token, max: pageSize);
      if (_stale(gen)) return;
      rows = [...rows, ...page.issues].take(maxRows).toList();
      _nextToken = page.nextPageToken;
      total = page.total ?? total;
    } catch (e) {
      if (_stale(gen)) return;
      listError = JiraError.of(e);
    }
    loadingMore = false;
    _notify();
  }

  // ---- 상세 ----

  void _clearDetail() {
    _detailGen++;
    _selectGen++;
    selectedKey = null;
    highlightCommentId = null;
    detail = null;
    detailError = null;
    detailLoading = false;
    transitions = null;
    transitionsLoading = false;
    transitioning = false;
    transitionError = null;
    commentState = JiraCommentState.idle;
    commentError = null;
    assigning = false;
    assignError = null;
  }

  /// 상세 칸의 닫기. 고른 이슈를 비워 칸을 닫는다(진행 중인 응답은 버린다).
  void closeDetail() {
    if (selectedKey == null) return;
    _clearDetail();
    _notify();
  }

  /// 줄·알림을 누르면 오른쪽 상세를 연다.
  Future<void> select(String key, {String? commentId}) async {
    if (!issueKeyPattern.hasMatch(key)) return;
    _clearDetail();
    selectedKey = key;
    highlightCommentId = commentId;
    await reloadDetail();
  }

  /// 상세를 다시 받는다. 목록의 그 줄도 새 값으로 바꾼다.
  Future<void> reloadDetail() async {
    final s = site, key = selectedKey;
    if (s == null || key == null) return;
    final gen = ++_detailGen;
    detailLoading = true;
    _notify();
    try {
      final d = await api.jiraIssue(s.siteId, key);
      if (_disposed || gen != _detailGen) return;
      detail = d;
      detailError = null;
      rows = [for (final r in rows) r.key == key ? d.row : r];
    } catch (e) {
      if (_disposed || gen != _detailGen) return;
      detailError = JiraError.of(e);
    }
    detailLoading = false;
    _notify();
  }

  /// 상태 알약을 누르면 가능한 전환을 받는다.
  Future<void> loadTransitions() async {
    final s = site, key = selectedKey;
    if (s == null || key == null || transitionsLoading) return;
    final gen = _selectGen;
    transitionsLoading = true;
    transitionError = null;
    _notify();
    try {
      final list = await api.jiraTransitions(s.siteId, key);
      if (_disposed || gen != _selectGen) return;
      transitions = list;
    } catch (e) {
      if (_disposed || gen != _selectGen) return;
      transitionError = JiraError.of(e);
    }
    transitionsLoading = false;
    _notify();
  }

  /// 전환을 한 번 보낸다. 확인 대화상자 없음. 끝나면(결과를 몰라도) 상세를 다시 받는다.
  Future<void> transition(JiraTransition t) async {
    final s = site, key = selectedKey;
    if (s == null || key == null || transitioning) return;
    final gen = _selectGen;
    transitioning = true;
    transitionError = null;
    transitions = null;
    _notify();
    try {
      await api.jiraTransition(s.siteId, key, t.id);
    } catch (e) {
      if (_disposed || gen != _selectGen) return;
      transitionError = JiraError.of(e);
    }
    if (_disposed || gen != _selectGen) return;
    transitioning = false;
    _notify();
    if (transitionError?.kind != JiraErrorKind.needsScreen) await reloadDetail();
  }

  /// 댓글을 한 번 보낸다. 성공이면 true(입력칸을 비운다). 결과를 모르면 다시 보내지 않고 목록만 다시 받는다.
  Future<bool> sendComment(List<JiraCommentPart> parts) async {
    final s = site, key = selectedKey;
    if (s == null || key == null || commentState == JiraCommentState.sending) return false;
    final gen = _selectGen;
    commentState = JiraCommentState.sending;
    commentError = null;
    _notify();
    try {
      await api.jiraComment(s.siteId, key, parts);
    } catch (e) {
      if (_disposed || gen != _selectGen) return false;
      final err = JiraError.of(e);
      commentError = err;
      commentState = err.kind == JiraErrorKind.unknownResult ? JiraCommentState.unknownResult : JiraCommentState.error;
      _notify();
      if (err.kind == JiraErrorKind.unknownResult) await reloadDetail();
      return false;
    }
    if (_disposed || gen != _selectGen) return true;
    commentState = JiraCommentState.idle;
    _notify();
    await reloadDetail();
    return true;
  }

  /// 담당자 후보 최대 수.
  static const maxAssignable = 10;

  /// 담당자 고르기 (J3, spec 2026-12-02-jira-easy §8): 지금 이슈의 담당자 후보.
  /// 빈 글자도 묻는다 (Server는 빈 검색으로 후보를 준다). 실패하면 빈 목록.
  Future<List<JiraUser>> searchAssignable(String q) async {
    final s = site, key = selectedKey;
    if (s == null || key == null) return const [];
    try {
      final list = await api.jiraAssignable(s.siteId, key, q.trim());
      return _disposed ? const [] : list.take(maxAssignable).toList();
    } catch (_) {
      return const [];
    }
  }

  /// 담당자를 한 번 바꾼다. 확인 없음, 재시도 없음, 보내는 동안 다시 부르면 무시한다.
  /// 성공이면 상세(와 목록의 그 줄)를 다시 받는다. 결과를 모르면 다시 보내지 않고 상세만 받는다.
  Future<void> assign(JiraUser user) async {
    final s = site, key = selectedKey;
    if (s == null || key == null || assigning) return;
    final gen = _selectGen;
    assigning = true;
    assignError = null;
    _notify();
    try {
      await api.jiraAssign(s.siteId, key, user.id);
    } catch (e) {
      if (_disposed || gen != _selectGen) return;
      assignError = JiraError.of(e);
    }
    if (_disposed || gen != _selectGen) return;
    assigning = false;
    _notify();
    final err = assignError;
    if (err == null || err.kind == JiraErrorKind.unknownResult) await reloadDetail();
  }

  /// 사람 칩에서 고른 사람 이름 (id → 이름). 칩 글자에 쓴다.
  final personNames = <String, String>{};

  /// `@` 사람 고르기·사람 칩. 그 이슈를 볼 수 있는 사람을 찾는다(이슈가 없으면 목록 첫 줄).
  /// 빈 글자면 요청하지 않는다. 실패하면 빈 목록.
  Future<List<JiraUser>> searchUsers(String q) async {
    final s = site, key = selectedKey ?? rows.firstOrNull?.key;
    if (s == null || key == null || q.trim().isEmpty) return const [];
    try {
      final list = await api.jiraUsers(s.siteId, key, q.trim());
      return _disposed ? const [] : list;
    } catch (_) {
      return const [];
    }
  }

  // ---- 저장한 보기 ----

  /// 지금 목록 조건을 저장한다. 30개가 찼거나 이름이 비었으면 false.
  bool saveView(String name) {
    final s = site;
    final n = name.trim();
    if (s == null || n.isEmpty || views.length >= JiraSavedView.max || currentJql.trim().isEmpty) return false;
    final v = JiraSavedView(siteId: s.siteId, name: n, jql: currentJql.trim());
    _setViews([...views, v]);
    return true;
  }

  void renameView(JiraSavedView v, String name) {
    final n = name.trim();
    if (n.isEmpty) return;
    final next = JiraSavedView(siteId: v.siteId, name: n, jql: v.jql);
    if (nav == JiraNavView(v)) nav = JiraNavView(next);
    _setViews([for (final x in views) x == v ? next : x]);
  }

  void deleteView(JiraSavedView v) {
    _setViews([for (final x in views) if (x != v) x]);
    if (nav == JiraNavView(v)) selectNav(const JiraNavMine(JiraMine.assigned));
  }

  void _setViews(List<JiraSavedView> next) {
    views = next;
    _notify();
    final save = store?.saveJiraViews(next) ?? Future<void>.value();
    _saved = save;
    unawaited(save);
  }

  Future<void> _saved = Future<void>.value();

  /// 마지막 저장이 끝날 때 (테스트용).
  @visibleForTesting
  Future<void> get saved => _saved;

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }
}
