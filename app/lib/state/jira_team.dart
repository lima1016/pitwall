// Jira 팀 현황 상태 (M6.5-J3, spec 2026-12-02-jira-easy §7).
// Jira 화면과 함께 만들고 버린다. 타이머 없음: 보드를 고를 때와 ↻를 누를 때만 센다.
// 고른 보드(최대 5)와 "멈춤으로 볼 상태"는 사이트별로 `app_settings.json`에 둔다 (서버는 저장하지 않는다).

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../api/jira_types.dart';

/// 고른 보드와 멈춤 상태를 읽고 쓰는 곳 (`app_settings.json` `jira_team_boards`·`jira_stalled_statuses`).
abstract interface class JiraEasyStore {
  Map<String, List<int>> loadJiraTeamBoards();
  Future<void> saveJiraTeamBoards(Map<String, List<int>> boards);
  Map<String, List<String>> loadJiraStalledStatuses();
  Future<void> saveJiraStalledStatuses(Map<String, List<String>> statuses);

  /// 계정(사이트)을 지웠다: 그 사이트의 저장 값을 모두 뺀다.
  Future<void> forgetJiraSite(String siteId);
}

/// 사이트별로 고를 수 있는 보드 수.
const maxTeamBoards = 5;

enum JiraTeamState { idle, loading, loaded, tooMany, noActiveSprint, error }

class JiraTeamController extends ChangeNotifier {
  JiraTeamController({required this.api, required this.siteId, this.store})
    : selectedBoards = List.unmodifiable(store?.loadJiraTeamBoards()[siteId] ?? const <int>[]),
      stalledStatuses = List.unmodifiable(store?.loadJiraStalledStatuses()[siteId] ?? const <String>[]);

  final JiraWorkspaceApi api;
  final String siteId;
  final JiraEasyStore? store;

  bool _disposed = false;
  bool get disposed => _disposed;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // ---- 보드 ----

  List<JiraBoard> boards = const [];
  bool boardsLoading = false;
  JiraError? boardsError;

  /// 왼쪽 메뉴 "팀" 아래 보드 (고른 순서).
  List<int> selectedBoards;

  /// "멈춤으로 볼 상태" id.
  List<String> stalledStatuses;

  /// 보드 고르기를 열 때 한 번 받는다 (서버 30분 캐시).
  Future<void> loadBoards() async {
    if (boardsLoading) return;
    boardsLoading = true;
    boardsError = null;
    _notify();
    try {
      final list = await api.jiraBoards(siteId);
      if (_disposed) return;
      boards = list;
    } catch (e) {
      if (_disposed) return;
      boardsError = JiraError.of(e);
    }
    boardsLoading = false;
    _notify();
  }

  /// 보드를 메뉴에 더한다. 이미 있으면 true, 5개가 찼으면 false.
  bool addBoard(int id) {
    if (selectedBoards.contains(id)) return true;
    if (selectedBoards.length >= maxTeamBoards) return false;
    _setBoards([...selectedBoards, id]);
    return true;
  }

  void removeBoard(int id) {
    if (!selectedBoards.contains(id)) return;
    _setBoards([for (final b in selectedBoards) if (b != id) b]);
  }

  void _setBoards(List<int> next) {
    selectedBoards = List.unmodifiable(next);
    _notify();
    final s = store;
    if (s == null) return;
    final all = {...s.loadJiraTeamBoards()};
    if (next.isEmpty) {
      all.remove(siteId);
    } else {
      all[siteId] = next;
    }
    _track(s.saveJiraTeamBoards(all));
  }

  /// 설정의 "멈춤으로 볼 상태". 팀 현황은 다음에 셀 때 반영된다.
  void setStalledStatuses(List<String> ids) {
    stalledStatuses = List.unmodifiable(ids);
    _notify();
    final s = store;
    if (s == null) return;
    final all = {...s.loadJiraStalledStatuses()};
    if (ids.isEmpty) {
      all.remove(siteId);
    } else {
      all[siteId] = [...ids];
    }
    _track(s.saveJiraStalledStatuses(all));
  }

  // ---- 팀 현황 ----

  int? boardId;
  JiraTeamState state = JiraTeamState.idle;
  JiraTeam? team;
  JiraError? error;
  int _gen = 0;

  /// 보드 하나를 센다. 앞서 보낸 요청의 응답은 버린다.
  Future<void> load(int board) async {
    final gen = ++_gen;
    if (boardId != board) team = null;
    boardId = board;
    state = JiraTeamState.loading;
    error = null;
    _notify();
    try {
      final t = await api.jiraTeam(siteId, board, stalledStatuses: stalledStatuses);
      if (_stale(gen)) return;
      team = t;
      state = JiraTeamState.loaded;
    } catch (e) {
      if (_stale(gen)) return;
      final err = JiraError.of(e);
      team = null;
      error = err;
      state = switch (err.kind) {
        JiraErrorKind.tooMany => JiraTeamState.tooMany,
        JiraErrorKind.noActiveSprint => JiraTeamState.noActiveSprint,
        _ => JiraTeamState.error,
      };
    }
    _notify();
  }

  bool _stale(int gen) => _disposed || gen != _gen;

  /// [↻]: 지금 보드를 다시 센다.
  Future<void> refresh() async {
    final b = boardId;
    if (b != null) await load(b);
  }

  Future<void> _saved = Future<void>.value();

  void _track(Future<void> save) {
    _saved = save;
    unawaited(save);
  }

  /// 마지막 저장이 끝날 때 (테스트용).
  @visibleForTesting
  Future<void> get saved => _saved;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
