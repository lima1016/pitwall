// Jira "내 할 일" 세 칸 상태 (M6.5-J3, spec 2026-12-02-jira-easy §3).
// Jira 화면과 함께 만들고 버린다. 타이머 없음: 화면이 열릴 때와 ↻·끝까지 내릴 때만 묻는다.
// 지금 하는 중·다음 할 일은 JQL 한 번씩, 나를 기다림은 앱이 이미 가진 알림(요청 0번) + 멈춘 이슈 JQL(조건이 있을 때만).

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../api/jira_types.dart';
import 'jira_notices.dart';

enum JiraMyWorkColumn { inProgress, waiting, next }

/// 한 칸의 JQL 결과.
class JiraMyWorkList {
  List<JiraIssueRow> rows = const [];
  String? nextToken;

  /// Server만 준다.
  int? total;
  bool loading = false;
  bool loadingMore = false;
  JiraError? error;

  bool get hasMore => nextToken != null;

  /// 칸 머리 숫자: Server는 total, Cloud는 받은 개수.
  int get count => total ?? rows.length;

  /// 숫자 뒤에 "+"를 붙인다 (Cloud에서 더 있을 때).
  bool get more => total == null && hasMore;

  void _reset() {
    rows = const [];
    nextToken = null;
    total = null;
    loadingMore = false;
    error = null;
  }
}

/// 나를 기다림 한 줄: 알림, 멈춘 이슈 줄, 또는 둘 다 (같은 이슈).
class JiraWaitingItem {
  const JiraWaitingItem({required this.key, this.notice, this.row, this.at});
  final String key;

  /// 그 이슈의 가장 최근 할당·멘션 알림.
  final JiraNotice? notice;

  /// 내 담당 멈춘 이슈 줄.
  final JiraIssueRow? row;

  /// 알림 시각과 이슈 업데이트 중 늦은 것 (정렬 기준).
  final DateTime? at;

  String get summary => row?.summary ?? notice?.summary ?? '';
}

class JiraMyWorkController extends ChangeNotifier {
  JiraMyWorkController({required this.api, required this.siteId, this.notices, this.stalled}) {
    notices?.addListener(_onNotices);
  }

  final JiraWorkspaceApi api;
  final String siteId;

  /// 앱이 가진 Jira 알림. 바뀌면 나를 기다림을 다시 합친다(요청 0번).
  final JiraNotices? notices;

  /// 멈춤 조건 (`stalledClause`). null이면 멈춘 이슈를 묻지 않는다. 바꾼 뒤 [load]로 다시 받는다.
  String? stalled;

  static const pageSize = 20;

  bool _disposed = false;
  bool get disposed => _disposed;

  final _lists = {for (final c in JiraMyWorkColumn.values) c: JiraMyWorkList()};
  final _gens = {for (final c in JiraMyWorkColumn.values) c: 0};

  /// 스프린트 없는 사이트라 다음 할 일에서 `openSprints()`를 뺐다 (칸 설명이 "내 담당 · 할 일"로 바뀐다).
  bool nextWithoutSprint = false;

  JiraMyWorkList column(JiraMyWorkColumn c) => _lists[c]!;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _onNotices() => _notify();

  /// 그 칸의 JQL ([표로 보기]에도 쓴다). 나를 기다림은 멈춤 조건이 없으면 null.
  String? jqlFor(JiraMyWorkColumn c) => switch (c) {
    JiraMyWorkColumn.inProgress => 'assignee = currentUser() AND statusCategory = "In Progress" ORDER BY updated DESC',
    JiraMyWorkColumn.waiting => switch (stalled) {
      null || '' => null,
      final s => 'assignee = currentUser() AND statusCategory != Done AND ${s.startsWith('(') ? s : '($s)'} '
          'ORDER BY updated DESC',
    },
    JiraMyWorkColumn.next =>
      'assignee = currentUser() AND statusCategory = "To Do"${nextWithoutSprint ? '' : ' AND sprint in openSprints()'} '
          'ORDER BY priority DESC, updated DESC',
  };

  /// 한 번이라도 [load]를 불렀다.
  bool loaded = false;

  /// 세 칸을 처음부터 받는다.
  Future<void> load() {
    loaded = true;
    return Future.wait([for (final c in JiraMyWorkColumn.values) _load(c)]);
  }

  /// 멈춤 조건을 바꾼다 (플래그 필드가 늦게 오거나 설정을 바꿨을 때).
  /// 이미 받은 적이 있으면 나를 기다림 칸만 다시 받는다. 같으면 아무것도 하지 않는다.
  Future<void> setStalled(String? next) async {
    if (next == stalled) return;
    stalled = next;
    if (loaded && !_disposed) await _load(JiraMyWorkColumn.waiting);
  }

  /// [↻].
  Future<void> refresh() => load();

  Future<void> _load(JiraMyWorkColumn c) async {
    final list = column(c);
    final gen = _gens[c] = _gens[c]! + 1;
    list._reset();
    final jql = jqlFor(c);
    if (jql == null) {
      list.loading = false;
      _notify();
      return;
    }
    list.loading = true;
    _notify();
    try {
      final page = await _search(c, jql, null);
      if (_stale(c, gen)) return;
      _apply(list, page, append: false);
    } catch (e) {
      if (_stale(c, gen)) return;
      list.error = JiraError.of(e);
    }
    list.loading = false;
    _notify();
  }

  /// 다음 할 일이 `openSprints()`로 jql 오류면 스프린트 조건을 빼고 한 번만 다시 묻는다.
  Future<JiraSearchPage> _search(JiraMyWorkColumn c, String jql, String? token) async {
    try {
      return await api.jiraSearch(siteId, jql, pageToken: token, max: pageSize);
    } catch (e) {
      if (c != JiraMyWorkColumn.next || nextWithoutSprint || JiraError.of(e).kind != JiraErrorKind.jql || _disposed) {
        rethrow;
      }
      nextWithoutSprint = true;
      return api.jiraSearch(siteId, jqlFor(c)!, max: pageSize);
    }
  }

  void _apply(JiraMyWorkList list, JiraSearchPage page, {required bool append}) {
    list.rows = append ? [...list.rows, ...page.issues] : page.issues;
    list.nextToken = page.nextPageToken;
    list.total = page.total ?? (append ? list.total : null);
    list.error = null;
  }

  bool _stale(JiraMyWorkColumn c, int gen) => _disposed || gen != _gens[c];

  /// 칸을 끝까지 내리면 다음 20개. 나를 기다림은 멈춘 이슈 쪽을 더 받는다.
  Future<void> loadMore(JiraMyWorkColumn c) async {
    final list = column(c);
    final token = list.nextToken, jql = jqlFor(c);
    if (token == null || jql == null || list.loading || list.loadingMore) return;
    final gen = _gens[c]!;
    list.loadingMore = true;
    _notify();
    try {
      final page = await api.jiraSearch(siteId, jql, pageToken: token, max: pageSize);
      if (_stale(c, gen)) return;
      _apply(list, page, append: true);
    } catch (e) {
      if (_stale(c, gen)) return;
      list.error = JiraError.of(e);
    }
    list.loadingMore = false;
    _notify();
  }

  /// 나를 기다림: 이 사이트의 할당·멘션 알림(숨긴 것은 이미 목록에 없다) + 멈춘 이슈. 같은 이슈는 한 번, 최근 순.
  List<JiraWaitingItem> get waiting {
    final byKey = <String, JiraWaitingItem>{};
    for (final n in notices?.notices ?? const <JiraNotice>[]) {
      if (n.siteId != siteId) continue;
      final old = byKey[n.issueKey];
      if (old != null && !_after(n.at, old.at)) continue;
      byKey[n.issueKey] = JiraWaitingItem(key: n.issueKey, notice: n, at: n.at);
    }
    for (final r in column(JiraMyWorkColumn.waiting).rows) {
      final old = byKey[r.key];
      byKey[r.key] = JiraWaitingItem(
        key: r.key,
        notice: old?.notice,
        row: r,
        at: _after(r.updated, old?.at) ? r.updated : old?.at,
      );
    }
    final items = byKey.values.toList();
    // 시각이 없는 것은 뒤로. 같으면 넣은 순서 그대로 (sort는 안정적이지 않아 순번을 같이 본다).
    final order = {for (var i = 0; i < items.length; i++) items[i].key: i};
    items.sort((a, b) {
      final x = a.at, y = b.at;
      if (x != null && y != null && x != y) return y.compareTo(x);
      if ((x == null) != (y == null)) return x == null ? 1 : -1;
      return order[a.key]!.compareTo(order[b.key]!);
    });
    return items;
  }

  /// 나를 기다림 칸 머리 숫자. 멈춘 이슈가 더 있으면 [waitingMore] ("+").
  int get waitingCount => waiting.length;

  bool get waitingMore => column(JiraMyWorkColumn.waiting).hasMore;

  static bool _after(DateTime? a, DateTime? b) => a != null && (b == null || a.isAfter(b));

  @override
  void dispose() {
    _disposed = true;
    notices?.removeListener(_onNotices);
    super.dispose();
  }
}
