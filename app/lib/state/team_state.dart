// 팀 상태 (DESIGN.md 4.9). 모두 메모리만이다: 팀 목록은 `/ws` 스냅샷·이벤트, 메시지는 팀 화면을 처음 열 때
// 한 번 읽고 `team.message`로 이어 붙인다. 멤버는 보드 세션의 `team`에서 바로 나온다(저장하지 않는다).

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../api/team_types.dart';
import '../api/types.dart';
import 'board_state.dart';

/// 팀당 보관할 메시지 수 (서버와 같다).
const maxTeamMessages = 300;

typedef FetchTeamMessages = Future<List<TeamMessage>> Function(String teamId);

class TeamState extends ChangeNotifier {
  TeamState({required this.board, this.fetchMessages, DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  /// 이번 연결의 스냅샷을 받기 시작한 때. 그 전에 쓴 메시지는 전달 상태만 바뀌어 온 것이라 안 읽은 수에 세지 않는다.
  DateTime? _since;

  /// 팀마다 고른 받는 사람. null 값 = 자동(멘션)을 골랐다. 고른 적이 없으면 [hasTarget]이 false다.
  final _targets = <String, String?>{};
  String? target(String id) => _targets[id];
  bool hasTarget(String id) => _targets.containsKey(id);

  /// 입력칸의 받는 사람: 고른 값, 고른 적이 없으면 리더(팀원에 있을 때만), 아니면 자동(null).
  String? composerTarget(String id) {
    if (_targets.containsKey(id)) return _targets[id];
    final leader = team(id)?.leader;
    return leader != null && members(id).any((s) => s.key == leader) ? leader : null;
  }
  void setTarget(String id, String? value) => _targets[id] = value;

  /// 메시지를 서버에서 다시 읽는다 (이미 답한 질문 등, 화면이 놓친 변경).
  Future<void> reloadMessages(String teamId) {
    if (_loading.containsKey(teamId)) return _loading[teamId]!;
    _loaded.remove(teamId);
    return loadMessages(teamId);
  }

  final _drafts = <String, String>{};

  String draft(String teamId) => _drafts[teamId] ?? '';

  void setDraft(String teamId, String text) => text.isEmpty ? _drafts.remove(teamId) : _drafts[teamId] = text;

  final BoardState board;

  /// 팀 메시지를 읽는다 (`GET /api/teams/:id/messages`). 없으면 [loadMessages]는 아무것도 안 한다.
  final FetchTeamMessages? fetchMessages;

  final _teams = <String, Team>{};

  /// 팀마다 한 번이라도 본 팀원 그림 (tag와 그때 이름 둘 다로). 빠진 팀원의 지난 메시지·나감 줄이 원래 그림을 쓴다.
  /// 메모리만, 팀이 지워지면 함께 버린다.
  final _pastFaces = <String, Map<String, int>>{};
  final _messages = <String, List<TeamMessage>>{};
  final _unread = <String, int>{};
  // 읽는 중에 이벤트로 받은 메시지 (읽은 값보다 새것이라 이긴다).
  final _during = <String, Map<int, TeamMessage>>{};
  final _failed = <String>{};
  bool loadFailed(String id) => _failed.contains(id);
  bool _disposed = false;
  final _loaded = <String>{};
  final _loading = <String, Future<void>>{};

  /// 스냅샷 중에 모은 팀 (끝에서 통째로 바꾼다). 스냅샷 밖이면 null.
  Map<String, Team>? _snapshot;
  String? _openTeam;

  final _sidebar = _Signal();

  /// 사이드바가 듣는 알림: 팀 목록·이름·멈춤·안 읽은 수가 바뀔 때만 울린다. 메시지 내용·전달 상태만 바뀐 것에는
  /// 울리지 않는다(그것은 [notifyListeners], 팀 화면이 듣는다).
  Listenable get sidebarChanges => _sidebar;

  final _paused = StreamController<String>.broadcast();

  /// `team.paused`로 막 멈춘 팀 id (이미 멈춘 팀·스냅샷의 멈춤은 보내지 않는다). 앱 알림 한 번에 쓴다.
  Stream<String> get pausedNow => _paused.stream;

  void _changed({bool sidebar = true}) {
    if (sidebar) _sidebar.ping();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _sidebar.dispose();
    _paused.close();
    super.dispose();
  }

  /// 그 프로젝트의 팀 (서버가 알려 준 순서: 만든 순).
  List<Team> teams(String projectId) => [
    for (final t in _teams.values)
      if (t.projectId == projectId) t,
  ];

  Team? team(String teamId) => _teams[teamId];

  bool paused(String teamId) => _teams[teamId]?.paused ?? false;

  /// 팀원: 보드 세션 중 `team == teamId` (보드 순서). 끝난 세션은 서버가 `team`을 지워 빠진다.
  /// 보드가 바뀔 때는 보드를 듣는다(이 객체는 알리지 않는다).
  List<Session> members(String teamId) => [
    for (final s in board.sessions)
      if (s.team == teamId) s,
  ];

  /// 팀 메시지 (오래된 것부터, 최대 [maxTeamMessages]).
  List<TeamMessage> messages(String teamId) => _messages[teamId] ?? const [];

  int unread(String teamId) => _unread[teamId] ?? 0;

  /// 일하는 중인 팀원: 받은(delivered) 메시지가 있고, 그 뒤로 자기 reply가 아직 없는 working 세션 (보드 순서).
  List<Session> working(String teamId) {
    final list = messages(teamId);
    return [
      for (final s in members(teamId))
        if (s.status == Status.working && _awaitingReply(list, s.id)) s,
    ];
  }

  static bool _awaitingReply(List<TeamMessage> list, String id) {
    for (var i = list.length - 1; i >= 0; i--) {
      final m = list[i];
      if (m.isReply && m.from == id) return false;
      if (m.kind == TeamMessageKind.message && m.deliveries[id] == DeliveryState.delivered) return true;
    }
    return false;
  }

  String? get openTeam => _openTeam;

  /// 지금 화면에 열려 있는 팀 (없으면 null). 열린 팀의 새 메시지는 안 읽은 수에 안 세고, 열 때 읽음 처리한다.
  void setOpenTeam(String? teamId) {
    if (_openTeam == teamId) return;
    _openTeam = teamId;
    if (teamId != null) markRead(teamId);
  }

  void markRead(String teamId) {
    if (_unread.remove(teamId) != null) _changed();
  }

  /// 팀 메시지를 처음 열 때(다시 연결한 뒤에도) 읽는다. 서버 값이 이기고, 읽는 동안 이벤트로 받은 것만 그 위에 덮는다.
  /// 실패하면 다시 읽을 수 있도록 알린다.
  Future<void> loadMessages(String teamId) {
    final fetch = fetchMessages;
    if (fetch == null || _loaded.contains(teamId)) return Future.value();
    return _loading[teamId] ??= _load(teamId, fetch);
  }

  Future<void> _load(String teamId, FetchTeamMessages fetch) async {
    var gotInvalidated = false;
    final during = _during[teamId] = {};
    final List<TeamMessage> got;
    try {
      got = await Future.sync(() => fetch(teamId));
    } catch (_) {
      if (!_disposed && identical(_during[teamId], during)) {
        _failed.add(teamId);
        _changed(sidebar: false);
      }
      return;
    } finally {
      if (identical(_during[teamId], during)) {
        _during.remove(teamId);
        _loading.remove(teamId);
      } else {
        gotInvalidated = true;
      }
    }
    if (_disposed || gotInvalidated) return;
    _failed.remove(teamId);
    // 읽는 사이 팀이 지워졌다.
    if (!_teams.containsKey(teamId)) return;
    final byId = {for (final m in _messages[teamId] ?? const <TeamMessage>[]) m.id: m};
    for (final m in got) {
      byId[m.id] = m;
    }
    byId.addAll(during);
    final list = byId.values.toList()..sort((a, b) => a.id.compareTo(b.id));
    _messages[teamId] = list.length > maxTeamMessages ? list.sublist(list.length - maxTeamMessages) : list;
    _loaded.add(teamId);
    _changed(sidebar: false);
  }

  /// `/ws` 스냅샷(`board.snapshot_begin`~`end`) 사이의 `team.upserted`는 모았다가 끝에서 목록을 통째로 바꾼다.
  void beginSnapshot() {
    _snapshot = {};
    _since = _now();
  }

  void endSnapshot() {
    final got = _snapshot;
    _snapshot = null;
    // 끊긴 사이 놓친 메시지가 있을 수 있다: 열린 팀은 바로, 나머지는 다음에 열 때 다시 읽는다.
    _loaded.clear();
    _loading.clear();
    _during.clear();
    if (got != null) {
      final gone = _teams.keys.where((id) => !got.containsKey(id)).toList();
      _teams
        ..clear()
        ..addAll(got);
      for (final id in gone) {
        _forget(id);
      }
    }
    _changed();
    if (_openTeam case final open? when _teams.containsKey(open)) loadMessages(open);
  }

  /// 팀 이벤트 하나를 적용한다. 팀 이벤트가 아니면 무시한다.
  void apply(BoardEvent e) {
    switch (e) {
      case TeamUpserted(:final team):
        _rememberFaces(team);
        final snap = _snapshot;
        if (snap != null) {
          snap[team.id] = team;
          return;
        }
        if (_teams[team.id] == team) return;
        _teams[team.id] = team;
        _changed();
      case TeamRemoved(:final teamId):
        final snap = _snapshot;
        snap?.remove(teamId);
        final had = _teams.remove(teamId) != null;
        _forget(teamId);
        if (had) _changed();
      case TeamPausedEvent(:final teamId):
        final t = _teams[teamId];
        if (t == null || t.paused) return;
        _teams[teamId] = t.withPaused(true);
        _changed();
        _paused.add(teamId);
      case TeamMessageEvent(:final message):
        _onMessage(message);
      default:
    }
  }

  void _onMessage(TeamMessage m) {
    _during[m.teamId]?[m.id] = m;
    final list = _messages.putIfAbsent(m.teamId, () => []);
    final at = list.indexWhere((x) => x.id == m.id);
    var counted = false;
    if (at >= 0) {
      list[at] = m; // 전달 상태가 바뀐 메시지
    } else {
      list.add(m);
      if (list.length > maxTeamMessages) list.removeRange(0, list.length - maxTeamMessages);
      final since = _since;
      final old = since != null && (m.at?.isBefore(since) ?? false);
      if (!old && !m.fromUser && m.kind != TeamMessageKind.join && m.kind != TeamMessageKind.leave && m.teamId != _openTeam) {
        _unread[m.teamId] = unread(m.teamId) + 1;
        counted = true;
      }
    }
    _changed(sidebar: counted);
  }

  void _rememberFaces(Team team) {
    final faces = _pastFaces.putIfAbsent(team.id, () => {});
    for (final MapEntry(key: tag, value: p) in team.profiles.entries) {
      faces[tag] = p.face;
      if (board.byKey(tag)?.name case final name?) faces[name] = p.face;
    }
  }

  /// 팀에서 빠져 프로필이 없는 팀원의 마지막 그림. [keyOrName]은 tag 또는 이름.
  int? pastFace(String teamId, String keyOrName) => _pastFaces[teamId]?[keyOrName];

  void _forget(String teamId) {
    _pastFaces.remove(teamId);
    _messages.remove(teamId);
    _unread.remove(teamId);
    _targets.remove(teamId);
    _drafts.remove(teamId);
    _during.remove(teamId);
    _failed.remove(teamId);
    _loading.remove(teamId);
    _loaded.remove(teamId);
    if (_openTeam == teamId) _openTeam = null;
  }
}

/// 값 없이 울리기만 하는 알림.
class _Signal extends ChangeNotifier {
  void ping() => notifyListeners();
}
