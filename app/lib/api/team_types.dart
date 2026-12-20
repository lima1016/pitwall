// 팀 API 타입 (DESIGN.md 4.9, 6.1 "팀", 6.2 `team.*`). Rust 정의: crates/pitwall-core/src/team/{book,log}.rs
// 파싱 원칙은 types.dart와 같다: 모르는 필드·상태값에 크래시하지 않고, 못 읽는 항목만 건너뛴다.

import 'package:flutter/foundation.dart' show listEquals, mapEquals;

import 'agent.dart';

T? _as<T>(Object? v) => v is T ? v : null;

/// 테마별 팀원 그림 수 (서버 `FACES`와 같다).
const teamFaces = 12;

/// 팀원 소개: 그림 번호와 맡은 일.
class TeamProfile {
  const TeamProfile({required this.face, this.duty, this.spawned = false});
  final int face;
  final String? duty;

  /// 팀에서 띄운 세션이라 팀을 지우면 같이 끝난다.
  final bool spawned;

  @override
  bool operator ==(Object other) =>
      other is TeamProfile && other.face == face && other.duty == duty && other.spawned == spawned;

  @override
  int get hashCode => Object.hash(face, duty, spawned);
}

/// 작업 상태. 모르는 값은 [pending].
enum TaskStatus {
  pending('pending'),
  ready('ready'),
  running('running'),
  asking('asking'),
  done('done'),
  failed('failed');

  const TaskStatus(this.wire);
  final String wire;

  static TaskStatus parse(Object? v) {
    for (final s in values) {
      if (s.wire == v) return s;
    }
    return pending;
  }
}

/// 계획의 작업 하나.
class TeamTask {
  const TeamTask({
    required this.id,
    required this.title,
    required this.spec,
    required this.assignee,
    this.deps = const [],
    this.status = TaskStatus.pending,
    this.result,
  });
  final int id;
  final String title;
  final String spec;

  /// 팀원 이름.
  final String assignee;
  final List<int> deps;
  final TaskStatus status;
  final String? result;

  /// id가 없으면 null (이 항목만 건너뛴다).
  static TeamTask? fromJson(Object? json) {
    final m = _as<Map>(json);
    final id = _as<int>(m?['id']);
    if (m == null || id == null) return null;
    return TeamTask(
      id: id,
      title: _as<String>(m['title']) ?? '',
      spec: _as<String>(m['spec']) ?? '',
      assignee: _as<String>(m['assignee']) ?? '',
      deps: [
        for (final d in _as<List>(m['deps']) ?? const [])
          if (d is int) d,
      ],
      status: TaskStatus.parse(m['status']),
      result: _as<String>(m['result']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TeamTask &&
      other.id == id &&
      other.title == title &&
      other.spec == spec &&
      other.assignee == assignee &&
      listEquals(other.deps, deps) &&
      other.status == status &&
      other.result == result;

  @override
  int get hashCode => Object.hash(id, title, spec, assignee, Object.hashAll(deps), status, result);
}

/// 계획이 새로 띄울 팀원.
class NewMember {
  const NewMember({required this.name, this.duty, this.face});
  final String name;
  final String? duty;
  final int? face;

  static NewMember? fromJson(Object? json) {
    final m = _as<Map>(json);
    final name = _as<String>(m?['name']);
    if (m == null || name == null || name.isEmpty) return null;
    return NewMember(name: name, duty: _as<String>(m['duty']), face: _as<int>(m['face']));
  }

  @override
  bool operator ==(Object other) =>
      other is NewMember && other.name == name && other.duty == duty && other.face == face;

  @override
  int get hashCode => Object.hash(name, duty, face);
}

/// 리더가 낸 계획. [started]가 false면 제안 중(사용자 [시작] 대기).
class TeamPlan {
  const TeamPlan({this.started = false, this.tasks = const [], this.newMembers = const []});
  final bool started;
  final List<TeamTask> tasks;
  final List<NewMember> newMembers;

  static TeamPlan? fromJson(Object? json) {
    final m = _as<Map>(json);
    if (m == null) return null;
    return TeamPlan(
      started: m['state'] == 'started',
      tasks: (_as<List>(m['tasks']) ?? const []).map(TeamTask.fromJson).whereType<TeamTask>().toList(),
      newMembers: (_as<List>(m['new_members']) ?? const []).map(NewMember.fromJson).whereType<NewMember>().toList(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TeamPlan &&
      other.started == started &&
      listEquals(other.tasks, tasks) &&
      listEquals(other.newMembers, newMembers);

  @override
  int get hashCode => Object.hash(started, Object.hashAll(tasks), Object.hashAll(newMembers));
}

/// 한 프로젝트 안의 팀. 멤버는 `Session.team`으로 안다(서버 `members`(tag 목록)는 쓰지 않는다).
class Team {
  const Team({
    required this.id,
    required this.projectId,
    required this.name,
    this.agent = Agent.claude,
    this.paused = false,
    this.profiles = const {},
    this.leader,
    this.plan,
  });
  final String id;
  final String projectId;
  final String name;
  final Agent agent;

  /// 반복 방지로 멈췄다 (`resume`으로만 풀린다).
  final bool paused;

  /// 팀원 tag(= [Session.key])별 소개.
  final Map<String, TeamProfile> profiles;

  /// 리더 팀원의 tag. 없으면 null.
  final String? leader;

  /// 열린 계획. 없으면 null.
  final TeamPlan? plan;

  /// id가 없으면 null (이 항목만 건너뛴다).
  static Team? fromJson(Object? json) {
    final m = _as<Map>(json);
    final id = _as<String>(m?['id']);
    if (m == null || id == null || id.isEmpty) return null;
    return Team(
      id: id,
      projectId: _as<String>(m['project_id']) ?? '',
      name: _as<String>(m['name']) ?? '',
      agent: Agent.parse(m['agent']),
      paused: _as<bool>(m['paused']) ?? false,
      profiles: {
        for (final e in (_as<Map>(m['profiles']) ?? const {}).entries)
          if ((e.key, _as<Map>(e.value)) case (final String tag, final Map v))
            tag: TeamProfile(
              face: (_as<int>(v['face']) ?? 0).clamp(0, teamFaces - 1),
              duty: _as<String>(v['duty']),
              spawned: _as<bool>(v['spawned']) ?? false,
            ),
      },
      leader: _as<String>(m['leader']),
      plan: TeamPlan.fromJson(m['plan']),
    );
  }

  Team withPaused(bool v) => Team(
    id: id,
    projectId: projectId,
    name: name,
    agent: agent,
    paused: v,
    profiles: profiles,
    leader: leader,
    plan: plan,
  );

  @override
  bool operator ==(Object other) =>
      other is Team &&
      other.id == id &&
      other.projectId == projectId &&
      other.name == name &&
      other.agent == agent &&
      other.paused == paused &&
      mapEquals(other.profiles, profiles) &&
      other.leader == leader &&
      other.plan == plan;

  @override
  int get hashCode => Object.hash(id, projectId, name, agent, paused, profiles.length);

  @override
  String toString() => 'Team($id, $projectId, $name${paused ? ', paused' : ''})';
}

List<Team> parseTeams(Object? json) => (_as<List>(json) ?? const []).map(Team.fromJson).whereType<Team>().toList();

/// 받는 세션 하나에 대한 전달 상태. 모르는 값은 [unknown].
enum DeliveryState {
  pasted('pasted'),
  cancelled('cancelled'),
  delivered('delivered'),
  queued('queued'),
  held('held'),
  dropped('dropped'),
  unknown('');

  const DeliveryState(this.wire);
  final String wire;

  static DeliveryState parse(Object? v) {
    for (final s in values) {
      if (s != unknown && s.wire == v) return s;
    }
    return unknown;
  }
}

/// 메시지 종류. 필드가 없으면 [message], 모르는 값은 [unknown].
/// [join]은 팀원이 들어왔다는 줄이다 (본문 없음). [leave]는 빠졌다는 줄이다 (본문 `removed`|`ended`).
/// [reply]는 팀원 세션이 일을 마치고 남긴 한 줄 답이다 (`from` = 그 세션, `to` 없음).
enum TeamMessageKind {
  message('message'),
  reply('reply'),
  join('join'),
  leave('leave'),
  plan('plan'),
  ask('ask'),
  permission('permission'),
  task('task'),
  unknown('');

  const TeamMessageKind(this.wire);
  final String wire;

  static TeamMessageKind parse(Object? v) {
    if (v == null) return message;
    for (final k in values) {
      if (k != unknown && k.wire == v) return k;
    }
    return unknown;
  }
}

/// 팀 메시지. 세션 id는 보낼 때의 id다.
class TeamMessage {
  const TeamMessage({
    required this.id,
    required this.teamId,
    required this.at,
    required this.from,
    required this.fromName,
    required this.to,
    required this.text,
    required this.deliveries,
    this.replyTo,
    this.kind = TeamMessageKind.message,
    this.options = const [],
    this.task,
    this.answer,
  });
  final int? replyTo;
  final int id;
  final String teamId;
  final DateTime? at;

  /// 보낸 세션 id. null = 사용자.
  final String? from;
  final String? fromName;
  final List<String> to;
  final String text;
  final Map<String, DeliveryState> deliveries;
  final TeamMessageKind kind;

  /// `ask`의 선택지 (없으면 빈 목록).
  final List<String> options;

  /// 관련 작업 번호.
  final int? task;

  /// `ask`에 사용자가 한 답. 답하기 전엔 null.
  final String? answer;

  bool get isReply => kind == TeamMessageKind.reply;

  /// `from`이 null이어도 `from_name`이 있으면 pitwall 안내(소개 메시지)다.
  bool get fromUser => from == null && fromName == null;

  /// id·team_id가 없으면 null.
  static TeamMessage? fromJson(Object? json) {
    final m = _as<Map>(json);
    final id = _as<int>(m?['id']);
    final teamId = _as<String>(m?['team_id']);
    if (m == null || id == null || teamId == null || teamId.isEmpty) return null;
    final at = _as<String>(m['at']);
    return TeamMessage(
      id: id,
      teamId: teamId,
      at: at == null ? null : DateTime.tryParse(at),
      from: _as<String>(m['from']),
      fromName: _as<String>(m['from_name']),
      to: [
        for (final t in _as<List>(m['to']) ?? const [])
          if (t is String) t,
      ],
      text: _as<String>(m['text']) ?? '',
      deliveries: {
        for (final e in (_as<Map>(m['deliveries']) ?? const {}).entries)
          if (e.key is String) e.key as String: DeliveryState.parse(e.value),
      },
      replyTo: _as<int>(m['reply_to']),
      kind: TeamMessageKind.parse(m['kind']),
      options: [
        for (final o in _as<List>(m['options']) ?? const [])
          if (o is String) o,
      ],
      task: _as<int>(m['task']),
      answer: _as<String>(m['answer']),
    );
  }
}

List<TeamMessage> parseTeamMessages(Object? json) =>
    (_as<List>(json) ?? const []).map(TeamMessage.fromJson).whereType<TeamMessage>().toList();

typedef QueueEntry = ({int id, String session, String text, bool held});
List<QueueEntry> parseQueue(Object? json) => [
  if (json is List)
    for (final e in json)
      if (e case {
        'id': final int id,
        'session': final String session,
        'text': final String text,
        'held': final bool held,
      })
        (id: id, session: session, text: text, held: held),
];
