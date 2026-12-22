// 서버 API 타입은 app/lib/api/ 한 곳에 모은다 (CLAUDE.md 구조 규칙).
// 모양은 예전 웹 types.ts와 같다(웹은 2026-12-02 지움). Rust 정의: crates/pitwall-core/src/session/*.rs, project.rs, events.rs
//
// 파싱 원칙: 모르는 필드·상태값·종류가 와도 크래시하지 않는다. 필드가 빠지면 기본값,
// 아예 못 읽는 항목(id 없음 등)은 그 항목만 건너뛴다 (DESIGN.md 9장 M5.1).

import 'dart:convert';

import 'agent.dart';
import 'jira_types.dart';
import 'team_types.dart';
import 'turn_types.dart';

export 'agent.dart';
export 'turn_types.dart';

T? _as<T>(Object? v) => v is T ? v : null;

enum Status {
  starting('starting'),
  working('working'),
  needsPermission('needs_permission'),
  needsInput('needs_input'),
  idle('idle'),
  ended('ended'),
  failed('failed'),
  stopped('stopped'),

  /// 서버가 이 앱이 모르는 값을 보냈다.
  unknown('unknown');

  const Status(this.wire);
  final String wire;

  static Status parse(Object? v) {
    for (final s in values) {
      if (s != unknown && s.wire == v) return s;
    }
    return unknown;
  }

  bool get isWaiting => this == needsPermission || this == needsInput;
  bool get isFinished => this == ended || this == failed || this == stopped;
}

/// 보드의 세션은 pitwall이 PTY로 띄운 owned 세션뿐이다 (DESIGN.md 2장).
/// owned 세션의 id는 첫 hook에서 바뀌므로 화면은 tag로 식별한다 (DESIGN.md 4.5). 모르는 값은 [UnknownOrigin].
sealed class Origin {
  const Origin();

  static Origin parse(Object? v) {
    final m = _as<Map>(v);
    switch (m?['kind']) {
      case 'owned':
        final tag = _as<String>(m!['tag']);
        if (tag != null && tag.isNotEmpty) return OwnedOrigin(tag);
    }
    return const UnknownOrigin();
  }
}

class OwnedOrigin extends Origin {
  const OwnedOrigin(this.tag);
  final String tag;
}

class UnknownOrigin extends Origin {
  const UnknownOrigin();
}

/// 세션이 사용자에게 요청한 것. 모르는 종류는 null로 본다.
sealed class PendingRequest {
  const PendingRequest();

  static PendingRequest? parse(Object? v) {
    final m = _as<Map>(v);
    switch (m?['kind']) {
      case 'permission':
        return PermissionPending(
          requestId: _as<String>(m!['request_id']),
          toolName: _as<String>(m['tool_name']) ?? '',
          summary: _as<String>(m['summary']) ?? '',
        );
      case 'input':
        return InputPending(_as<String>(m!['message']) ?? '');
    }
    return null;
  }
}

/// `requestId`가 null이면 보드에서 답할 수 없다 (DESIGN.md 4.4, 5.1).
class PermissionPending extends PendingRequest {
  const PermissionPending({required this.requestId, required this.toolName, required this.summary});
  final String? requestId;
  final String toolName;
  final String summary;
}

class InputPending extends PendingRequest {
  const InputPending(this.message);
  final String message;
}

class Session {
  const Session({
    required this.id,
    required this.projectId,
    required this.workspace,
    required this.branch,
    required this.origin,
    required this.status,
    required this.currentActivity,
    required this.lastPrompt,
    required this.pending,
    required this.startedAt,
    required this.updatedAt,
    this.statusSince,
    this.lastReply,
    this.turn,
    this.contextPercent,
    this.customName,
    this.group,
    this.team,
    this.agent = Agent.claude,
    this.exitCode,
    this.conversationEnded = false,
  });

  final String id;

  /// 이 세션을 돌리는 에이전트 (서버 `agent`). 옛 서버면 Claude Code.
  final Agent agent;

  /// null이면 미분류
  final String? projectId;
  final String workspace;
  final String? branch;
  final Origin origin;
  final Status status;
  final int? exitCode;
  final bool conversationEnded;
  final String? currentActivity;
  final String? lastPrompt;
  final PendingRequest? pending;
  final DateTime? startedAt;
  final DateTime? updatedAt;

  /// 지금 [status]가 된 시각 (서버 `status_since`). 옛 서버면 null.
  final DateTime? statusSince;

  /// 마지막 차례 답의 첫 줄 (서버 `last_reply`, 120자). 알림에는 쓰지 않는다 (DESIGN.md 2026-12-16).
  final String? lastReply;

  /// 이번 차례 요약 (서버 `turn`, DESIGN.md 4.10). 쉬거나 끝났고 테스트·고친 파일이 있을 때만.
  final TurnSummary? turn;

  /// 컨텍스트 창 사용률 0~100. owned 세션의 statusLine에서만 온다. 모르면 null.
  final int? contextPercent;

  /// 사용자가 붙인 이름(서버 `name`, 탭 이름 바꾸기). 없으면 null이고 [name]은 자동 이름이다.
  final String? customName;

  /// 세션 그룹 id (서버 `group`). 없으면 "그룹 없음".
  final String? group;

  /// 속한 팀 id (서버 `team`, DESIGN.md 4.9). 없으면 null.
  final String? team;

  /// id가 없으면 null (이 항목만 건너뛴다).
  static Session? fromJson(Object? json) {
    final m = _as<Map>(json);
    final id = _as<String>(m?['id']);
    if (m == null || id == null || id.isEmpty) return null;
    final custom = _as<String>(m['name'])?.trim();
    return Session(
      id: id,
      projectId: _as<String>(m['project_id']),
      workspace: _as<String>(m['workspace']) ?? '',
      branch: _as<String>(m['branch']),
      origin: Origin.parse(m['origin']),
      status: Status.parse(m['status']),
      exitCode: switch (m['exit_code']) {
        final int code when code >= -1 && code <= 0xffffffff => code,
        _ => null,
      },
      conversationEnded: m['conversation_ended'] == true,
      currentActivity: _as<String>(m['current_activity']),
      lastPrompt: _as<String>(m['last_prompt']),
      pending: PendingRequest.parse(m['pending']),
      startedAt: _date(m['started_at']),
      updatedAt: _date(m['updated_at']),
      statusSince: _date(m['status_since']),
      lastReply: _nonEmpty(_as<String>(m['last_reply'])),
      turn: TurnSummary.parse(m['turn']),
      contextPercent: _as<int>(m['context_percent']),
      customName: custom == null || custom.isEmpty ? null : custom,
      group: _nonEmpty(_as<String>(m['group'])),
      team: _nonEmpty(_as<String>(m['team'])),
      agent: Agent.parse(m['agent']),
    );
  }

  /// 화면에서 세션을 가리키는 값. owned는 tag, 나머지는 id (web `sessionKey`).
  String get key => switch (origin) {
    OwnedOrigin(:final tag) => tag,
    _ => id,
  };

  bool get isOwned => origin is OwnedOrigin;

  /// 보드에서 답할 수 있는 권한 요청 id. `needs_permission`이고 `request_id`가 있을 때만 (web `answerableRequestId`).
  String? get answerableRequestId => switch ((status, pending)) {
    (Status.needsPermission, PermissionPending(:final requestId)) => requestId,
    _ => null,
  };

  /// 중지 버튼: pitwall이 띄웠고 아직 끝나지 않은 세션만 (web `canStop`).
  bool get canStop => isOwned && !status.isFinished;

  /// 보드에서 지울 수 있는 세션: 끝난 세션만. 서버 `DELETE /api/sessions/:id` 규칙과 같다 (DESIGN.md 6.1).
  bool get canDismiss => status.isFinished;

  /// 끝난 owned 세션 (이어서 하기 목록에 들어갈 수 있다, M6.3).
  bool get isFinishedOwned => isOwned && status.isFinished;

  /// 화면에 보이는 이름: 사용자가 붙인 이름, 없으면 [autoName].
  String get name => customName ?? autoName;

  /// 자동 이름 (orca, DESIGN.md 8장): 브랜치, 없으면 workspace 마지막 조각. id는 붙이지 않는다.
  String get autoName {
    final b = branch;
    if (b != null && b.isNotEmpty) return b;
    final parts = workspace.split(RegExp(r'[\\/]')).where((p) => p.isNotEmpty);
    return parts.isEmpty ? id : parts.last;
  }
}

DateTime? _date(Object? v) => v is String ? DateTime.tryParse(v) : null;

String? _nonEmpty(String? v) => v == null || v.isEmpty ? null : v;

/// 프로젝트 안의 세션 그룹. 세션에는 [id]만 남는다.
class SessionGroup {
  const SessionGroup({required this.id, required this.name});
  final String id;
  final String name;

  /// id·이름이 없으면 null (이 항목만 건너뛴다).
  static SessionGroup? fromJson(Object? json) {
    final m = _as<Map>(json);
    final id = _nonEmpty(_as<String>(m?['id']));
    final name = _nonEmpty(_as<String>(m?['name']));
    if (id == null || name == null) return null;
    return SessionGroup(id: id, name: name);
  }

  @override
  bool operator ==(Object other) => other is SessionGroup && other.id == id && other.name == name;

  @override
  int get hashCode => Object.hash(id, name);
}

class ProjectSummary {
  const ProjectSummary({
    required this.id,
    required this.name,
    required this.path,
    required this.sessionCount,
    required this.waitingCount,
    this.groups = const [],
  });

  final String id;
  final String name;
  final String path;
  final int sessionCount;
  final int waitingCount;

  /// 세션 그룹(만든 순서). 없으면 빈 목록이고 사이드바는 예전 모양이다.
  final List<SessionGroup> groups;

  static ProjectSummary? fromJson(Object? json) {
    final m = _as<Map>(json);
    final id = _as<String>(m?['id']);
    if (m == null || id == null || id.isEmpty) return null;
    final name = _as<String>(m['name']);
    return ProjectSummary(
      id: id,
      name: name == null || name.isEmpty ? id : name,
      path: _as<String>(m['path']) ?? '',
      sessionCount: _as<int>(m['session_count']) ?? 0,
      waitingCount: _as<int>(m['waiting_count']) ?? 0,
      groups: (_as<List>(m['groups']) ?? const []).map(SessionGroup.fromJson).whereType<SessionGroup>().toList(),
    );
  }
}

/// `GET /api/projects` 본문. 목록이 아니면 빈 목록, 못 읽는 항목은 건너뛴다.
List<ProjectSummary> parseProjects(Object? json) =>
    (_as<List>(json) ?? const []).map(ProjectSummary.fromJson).whereType<ProjectSummary>().toList();

/// `GET /api/sessions` 본문.
List<Session> parseSessions(Object? json) =>
    (_as<List>(json) ?? const []).map(Session.fromJson).whereType<Session>().toList();

/// WebSocket `/ws` 서버 → 클라이언트 메시지 (DESIGN.md 6.2).
sealed class BoardEvent {
  const BoardEvent();

  /// 깨진 메시지(JSON 아님, type 없음, 필수 값 없음)는 null.
  static BoardEvent? parse(String text) {
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      return null;
    }
    final m = _as<Map>(json);
    final type = _as<String>(m?['type']);
    if (m == null || type == null) return null;
    switch (type) {
      case 'session.upserted':
        final s = Session.fromJson(m['session']);
        return s == null ? null : SessionUpserted(s);
      case 'session.removed':
        final id = _as<String>(m['session_id']);
        return id == null ? null : SessionRemoved(id);
      case 'session.restarted':
        final oldTag = _as<String>(m['old_tag']);
        final newTag = _as<String>(m['new_tag']);
        return oldTag == null || newTag == null ? null : SessionRestarted(oldTag, newTag);
      case 'board.snapshot_begin':
        return const BoardSnapshotBegin();
      case 'board.snapshot_end':
        return const BoardSnapshotEnd();
      case 'pty.output':
        final id = _as<String>(m['session_id']);
        final data = _as<String>(m['data']);
        final reset = _as<bool>(m['reset']) ?? false;
        return id == null || data == null
            ? null
            : PtyOutputEvent(id, data, reset: reset, sizes: SizeMark.parseList(m['sizes']));
      case 'pty.input_failed':
        final id = _as<String>(m['session_id']);
        return id == null ? null : PtyInputFailed(id, _as<int>(m['input_id']));
      case 'pty.review_result':
        final tag = _as<String>(m['session_id']);
        final inputId = _as<int>(m['input_id']);
        final accepted = _as<bool>(m['accepted']);
        if (tag == null || inputId == null || inputId <= 0 || accepted == null) return null;
        return ReviewInputResult(tag, inputId, accepted);
      case 'memory.changed':
        final project = _as<String>(m['project_id']);
        return project == null ? null : MemoryChanged(project, _as<String>(m['path']) ?? '');      case 'jira.notice':
        final n = JiraNotice.parse(m['notice']);
        return n == null ? null : JiraNoticeEvent(n);
      case 'jira.unread':
        final c = _as<int>(m['count']);
        return c == null
            ? null
            : JiraUnreadEvent(c, seq: _as<int>(m['seq']) ?? 0, sites: JiraSiteStatus.parseList(m['sites']));
      case 'team.upserted':
        final t = Team.fromJson(m['team']);
        return t == null ? null : TeamUpserted(t);
      case 'team.removed':
        final id = _as<String>(m['team_id']);
        return id == null ? null : TeamRemoved(id);
      case 'team.message':
        final msg = TeamMessage.fromJson(m['message']);
        return msg == null ? null : TeamMessageEvent(msg);
      case 'team.paused':
        final id = _as<String>(m['team_id']);
        return id == null ? null : TeamPausedEvent(id);
    }
    // request.*, 모르는 type: 카드는 session.upserted로 갱신되므로 쓰지 않는다.
    return IgnoredEvent(type);
  }
}

/// 팀 전체 (만들기·이름·팀원·멈춤이 바뀔 때, 스냅샷 안에서도 온다).
class TeamUpserted extends BoardEvent {
  const TeamUpserted(this.team);
  final Team team;
}

class TeamRemoved extends BoardEvent {
  const TeamRemoved(this.teamId);
  final String teamId;
}

/// 새 메시지 또는 전달 상태가 바뀐 메시지 전체 (같은 id는 바꾼다).
class TeamMessageEvent extends BoardEvent {
  const TeamMessageEvent(this.message);
  final TeamMessage message;
}

/// 반복 방지로 팀이 멈췄다.
class TeamPausedEvent extends BoardEvent {
  const TeamPausedEvent(this.teamId);
  final String teamId;
}

/// Jira 알림 하나 (DESIGN.md M6.5-J1).
class JiraNoticeEvent extends BoardEvent {
  const JiraNoticeEvent(this.notice);
  final JiraNotice notice;
}

/// 안 읽은 Jira 알림 수와 사이트 상태. 서버가 확인할 때마다·읽음 처리 때 보낸다.
class JiraUnreadEvent extends BoardEvent {
  const JiraUnreadEvent(this.count, {this.seq = 0, this.sites = const []});
  final int count;
  final int seq;
  final List<JiraSiteStatus> sites;
}

/// 서버가 이 연결이 보낸 `pty.input`을 버렸다 (DESIGN.md 6.2). `sessionId`는 보낸 값 그대로(tag).
class PtyInputFailed extends BoardEvent {
  const PtyInputFailed(this.sessionId, [this.inputId]);
  final String sessionId;
  final int? inputId;
}

/// 리뷰 입력 한 건이 해당 터미널의 입력 큐에 들어갔는지 확인한다.
class ReviewInputResult extends BoardEvent {
  const ReviewInputResult(this.tag, this.inputId, this.accepted);
  final String tag;
  final int inputId;
  final bool accepted;
}

/// 서버 → 클라이언트 터미널 출력. `sessionId`는 보낼 때의 현재 id, `data`는 base64.
class PtyOutputEvent extends BoardEvent {
  const PtyOutputEvent(this.sessionId, this.data, {this.reset = false, this.sizes = const []});
  final String sessionId;
  final String data;

  /// true면 그 터미널을 지우고 [data](서버가 그려 둔 화면)부터 다시 그린다. attach 때와 서버가 출력을 놓쳤을 때 온다.
  final bool reset;

  /// 다시 그릴 출력([reset])을 그릴 크기(맨 앞 하나). 예전 서버는 크기가 바뀐 곳마다 보냈다. 실시간 출력이면 비어 있다.
  final List<SizeMark> sizes;
}

/// 다시 그릴 출력 안에서 터미널 크기가 바뀐 곳: [offset] 바이트부터는 [cols]×[rows]로 그린 출력이다
/// (DESIGN.md 6.2 `pty.output.sizes`).
class SizeMark {
  const SizeMark({required this.offset, required this.cols, required this.rows});
  final int offset;
  final int cols;
  final int rows;

  /// 이상한 값(숫자가 아님, 음수 위치, 0 이하 크기)은 건너뛴다.
  static List<SizeMark> parseList(Object? v) => [
    for (final e in _as<List>(v) ?? const [])
      if (_as<Map>(e) case final m?)
        if ((_as<int>(m['offset']), _as<int>(m['cols']), _as<int>(m['rows'])) case (final o?, final c?, final r?))
          if (o >= 0 && c > 0 && r > 0) SizeMark(offset: o, cols: c, rows: r),
  ];

  @override
  bool operator ==(Object other) =>
      other is SizeMark && other.offset == offset && other.cols == cols && other.rows == rows;

  @override
  int get hashCode => Object.hash(offset, cols, rows);

  @override
  String toString() => 'SizeMark($offset, ${cols}x$rows)';
}

/// 권한 요청 응답 (`POST /api/sessions/:id/permission`의 `decision`).
enum Decision {
  allow('allow'),
  deny('deny');

  const Decision(this.wire);
  final String wire;
}

class SessionUpserted extends BoardEvent {
  const SessionUpserted(this.session);
  final Session session;
}

/// 세션 스냅샷의 시작 (연결 직후, 밀려서 다시 맞출 때). 끝 표시까지 온 `session.upserted`가 서버의 전부다.
/// 예전 서버는 보내지 않는다 (DESIGN.md 6.2).
class BoardSnapshotBegin extends BoardEvent {
  const BoardSnapshotBegin();
}

/// 세션 스냅샷의 끝. 시작 표시 뒤 온 세션만 남기고 나머지는 지운다.
class BoardSnapshotEnd extends BoardEvent {
  const BoardSnapshotEnd();
}

class SessionRemoved extends BoardEvent {
  const SessionRemoved(this.sessionId);
  final String sessionId;
}

/// 새 버전 적용으로 owned 세션이 `--resume`으로 다시 떴다. 옛 tag의 탭·포커스가 새 tag로 옮겨 간다.
class SessionRestarted extends BoardEvent {
  const SessionRestarted(this.oldTag, this.newTag);
  final String oldTag;
  final String newTag;
}

/// 프로젝트 메모리 파일이 바뀌었다 (pitwall이 저장한 것 포함). 해시는 없다: 패널이 목록을 다시 읽어 비교한다.
class MemoryChanged extends BoardEvent {
  const MemoryChanged(this.projectId, this.path);
  final String projectId;
  final String path;
}

class IgnoredEvent extends BoardEvent {
  const IgnoredEvent(this.type);
  final String type;
}
