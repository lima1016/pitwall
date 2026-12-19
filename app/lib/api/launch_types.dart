// M5.3 사이드바·새 세션이 쓰는 API 타입 (DiscoverCandidate, Location, CreateSessionRequest,
// GitSummary.worktrees). 공용 types.dart와 병합 충돌을 줄이려고 따로 둔다.
// 파싱 원칙은 types.dart와 같다: 모르는 값에 크래시하지 않고, 못 읽는 항목만 건너뛴다.

import 'agent.dart';

T? _as<T>(Object? v) => v is T ? v : null;

/// 새 세션을 만들 때 받은 단계별 시간. 이전 서버는 보내지 않는다.
Map<String, int> parseLaunchMs(Object? data) => {
  if (data is Map)
    for (final name in const ['path', 'git', 'worktree', 'spawn', 'total'])
      if (data[name] case final int ms when ms >= 0 && ms <= 0x7fffffff) name: ms,
};

/// `GET /api/discover` 항목: 프로젝트로 추가할 수 있는 git 저장소 후보.
class DiscoverCandidate {
  const DiscoverCandidate({required this.path, required this.name});
  final String path;
  final String name;

  static DiscoverCandidate? fromJson(Object? json) {
    final m = _as<Map>(json);
    final path = _as<String>(m?['path']);
    if (m == null || path == null || path.isEmpty) return null;
    final name = _as<String>(m['name']);
    return DiscoverCandidate(path: path, name: name == null || name.isEmpty ? lastSegment(path) : name);
  }
}

List<DiscoverCandidate> parseDiscover(Object? json) =>
    (_as<List>(json) ?? const []).map(DiscoverCandidate.fromJson).whereType<DiscoverCandidate>().toList();

/// 새 세션 작업 위치 (DESIGN.md 4.6).
enum LaunchLocation {
  newWorktree('new_worktree'),
  existingWorktree('existing_worktree'),
  mainFolder('main_folder');

  const LaunchLocation(this.wire);
  final String wire;
}

/// 새 팀원의 이름·맡을 일·그림 (DESIGN.md 4.9). `team`과 같이만 보낸다.
class TeamMemberSpec {
  const TeamMemberSpec({this.name, this.duty, this.face, this.leader = false});
  final String? name;
  final String? duty;
  final int? face;

  /// 이 세션을 팀 리더로 띄운다 (Claude 팀만, 한 팀에 한 명).
  final bool leader;

  Map<String, Object?> toJson() => {'name': ?name, 'duty': ?duty, 'face': ?face, if (leader) 'leader': true};

  @override
  bool operator ==(Object other) =>
      other is TeamMemberSpec && other.name == name && other.duty == duty && other.face == face && other.leader == leader;

  @override
  int get hashCode => Object.hash(name, duty, face, leader);
}

/// `POST /api/sessions` 본문. 응답은 201 + `Session`.
class CreateSessionRequest {
  const CreateSessionRequest({
    required this.projectId,
    required this.location,
    this.branch,
    this.base,
    this.worktree,
    this.prompt,
    this.resume = false,
    this.team,
    this.member,
    this.agent = Agent.claude,
    this.reviewer = CodexReview.codex,
    this.permission = ClaudePermission.claude,
  });
  final String projectId;

  /// 띄울 에이전트. Claude Code면 보내지 않는다(서버 기본, DESIGN.md 4.8).
  final Agent agent;
  final CodexReview reviewer;
  final ClaudePermission permission;

  CreateSessionRequest withModes({CodexReview? reviewer, ClaudePermission? permission}) => CreateSessionRequest(
    projectId: projectId,
    location: location,
    branch: branch,
    base: base,
    worktree: worktree,
    prompt: prompt,
    resume: resume,
    team: team,
    member: member,
    agent: agent,
    reviewer: reviewer ?? this.reviewer,
    permission: permission ?? this.permission,
  );
  final LaunchLocation location;

  /// 새 worktree 브랜치. null이면 서버가 짓는다 (DESIGN.md 4.6).
  final String? branch;

  /// 새 worktree 기준. null이면 서버 기본 기준.
  final String? base;
  final String? worktree;
  final String? prompt;

  /// 이전 대화 열기: id 없이 `claude --resume`(대화 고르기). DESIGN.md 6.1 "`resume: true`".
  final bool resume;

  /// 이 프로젝트의 팀 id. 있으면 서버가 띄운 세션을 그 팀에 넣는다 (DESIGN.md 4.9). 이전 대화 열기와는 같이 못 쓴다.
  final String? team;
  final TeamMemberSpec? member;

  Map<String, Object?> toJson() => {
    'project_id': projectId,
    'location': location.wire,
    'branch': ?branch,
    'base': ?base,
    'worktree': ?worktree,
    'prompt': ?prompt,
    if (resume) 'resume': true,
    'team': ?team,
    'member': ?member?.toJson(),
    if (agent != Agent.claude) 'agent': agent.wire,
    if (agent == Agent.codex && reviewer != CodexReview.codex) 'codex_reviewer': reviewer.wire,
    if (agent == Agent.claude && permission != ClaudePermission.claude) 'claude_permission': permission.wire,
  };

  @override
  bool operator ==(Object other) =>
      other is CreateSessionRequest &&
      other.projectId == projectId &&
      other.location == location &&
      other.branch == branch &&
      other.base == base &&
      other.worktree == worktree &&
      other.prompt == prompt &&
      other.resume == resume &&
      other.team == team &&
      other.member == member &&
      other.agent == agent &&
      other.reviewer == reviewer &&
      other.permission == permission;

  @override
  int get hashCode =>
      Object.hash(projectId, location, branch, base, worktree, prompt, resume, team, member, agent, reviewer, permission);

  @override
  String toString() => 'CreateSessionRequest(${toJson()})';
}

/// `GET /api/projects/:id/git`의 `worktrees` 한 줄. 새 세션 창의 "기존 worktree" 고르기에 쓴다.
class WorktreeEntry {
  const WorktreeEntry({required this.path, required this.branch, required this.detached, required this.bare});
  final String path;

  /// `refs/heads/`를 뗀 이름. detached면 null.
  final String? branch;
  final bool detached;
  final bool bare;

  static WorktreeEntry? fromJson(Object? json) {
    final m = _as<Map>(json);
    final path = _as<String>(m?['path']);
    if (m == null || path == null || path.isEmpty) return null;
    return WorktreeEntry(
      path: path,
      branch: _as<String>(m['branch']),
      detached: _as<bool>(m['detached']) ?? false,
      bare: _as<bool>(m['bare']) ?? false,
    );
  }
}

/// git 요약 본문에서 고를 수 있는 worktree만 뽑는다: 메인 폴더(`projectPath`)와 bare는 뺀다.
List<WorktreeEntry> parseLaunchWorktrees(Object? gitSummary, String projectPath) {
  final list = _as<List>(_as<Map>(gitSummary)?['worktrees']) ?? const [];
  final main = pathKey(projectPath);
  return list
      .map(WorktreeEntry.fromJson)
      .whereType<WorktreeEntry>()
      .where((w) => !w.bare && pathKey(w.path) != main)
      .toList();
}

/// 경로 비교 키: 구분자를 `/`로, 끝 구분자를 떼고, 소문자로 (Windows는 대소문자를 가리지 않는다).
String pathKey(String path) => path.replaceAll('\\', '/').replaceAll(_trailingSlashes, '').toLowerCase();

// 빌드마다 사이드바·오른쪽 패널이 세션 수만큼 부른다: 정규식을 한 번만 만든다 (렉 개선 2026-12-08).
final _trailingSlashes = RegExp(r'/+$');

/// 경로의 마지막 조각. 없으면 경로 그대로.
String lastSegment(String path) {
  final parts = path.split(RegExp(r'[\\/]')).where((p) => p.isNotEmpty);
  return parts.isEmpty ? path : parts.last;
}
