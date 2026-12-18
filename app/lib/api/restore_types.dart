// M6.3 세션 복원이 쓰는 API 타입.
// 파싱 원칙은 types.dart와 같다: 모르는 값에 크래시하지 않고, 못 읽는 항목만 건너뛴다.

import 'agent.dart';
import 'launch_types.dart' show lastSegment;

T? _as<T>(Object? v) => v is T ? v : null;

DateTime? _date(Object? v) => v is String ? DateTime.tryParse(v)?.toUtc() : null;

/// `GET /api/sessions/resumable` 항목: 서버가 켜지기 전에 끝나지 않은 owned 세션.
class Resumable {
  const Resumable({
    required this.sessionId,
    required this.projectId,
    required this.workspace,
    required this.location,
    required this.lastStatus,
    this.branch,
    this.startedAt,
    this.lastAt,
    this.name,
    this.agent = Agent.claude,
    this.tag,
  });

  /// 끊긴 owned 세션의 tag (분할 배치의 탭 key). 옛 서버면 null.
  final String? tag;

  /// 이 세션을 띄운 에이전트. 서버가 안 보내면 Claude.
  final Agent agent;

  /// Claude `session_id` (이어서 하기·지우기의 키).
  final String sessionId;
  final String projectId;

  /// 작업 폴더 절대 경로.
  final String workspace;

  /// `main_folder` 또는 `worktree`. 모르는 값도 그대로 둔다.
  final String location;
  final String lastStatus;
  final String? branch;
  final DateTime? startedAt;
  final DateTime? lastAt;

  /// 사용자가 붙인 세션 이름(탭 이름 바꾸기). 없으면 null.
  final String? name;

  /// 줄에 보일 이름: 붙인 이름, 없으면 브랜치, 그것도 없으면 작업 폴더 이름.
  String get label => name ?? branch ?? lastSegment(workspace);

  static Resumable? fromJson(Object? json) {
    final m = _as<Map>(json);
    final id = _as<String>(m?['session_id']);
    final project = _as<String>(m?['project_id']);
    if (m == null || id == null || id.isEmpty || project == null || project.isEmpty) return null;
    final branch = _as<String>(m['branch']);
    final name = _as<String>(m['name'])?.trim();
    final tag = _as<String>(m['tag']);
    return Resumable(
      sessionId: id,
      projectId: project,
      workspace: _as<String>(m['workspace']) ?? '',
      location: _as<String>(m['location']) ?? '',
      lastStatus: _as<String>(m['last_status']) ?? '',
      branch: branch == null || branch.isEmpty ? null : branch,
      startedAt: _date(m['started_at']),
      lastAt: _date(m['last_at']),
      name: name == null || name.isEmpty ? null : name,
      agent: Agent.parse(m['agent']),
      tag: tag == null || tag.isEmpty ? null : tag,
    );
  }
}

List<Resumable> parseResumable(Object? json) =>
    (_as<List>(json) ?? const []).map(Resumable.fromJson).whereType<Resumable>().toList();

/// `GET /api/history` 항목 (DESIGN.md M6.3-2): pitwall 밖에서 시작한 것까지 Claude 대화 기록.
class HistoryEntry {
  const HistoryEntry({
    required this.sessionId,
    required this.projectId,
    required this.cwd,
    required this.firstPrompt,
    required this.resumable,
    this.branch,
    this.title,
    this.lastAt,
    this.agent = Agent.claude,
  });

  /// 대화한 에이전트. 서버가 안 보내면 Claude.
  final Agent agent;

  final String sessionId;
  final String projectId;

  /// 대화를 시작한 폴더 절대 경로.
  final String cwd;
  final String firstPrompt;

  /// `cwd`가 프로젝트 루트나 worktree와 같아 pitwall 안에서 이어서 열 수 있다.
  final bool resumable;
  final String? branch;

  /// Claude가 붙인 제목. 없으면 null.
  final String? title;
  final DateTime? lastAt;

  /// 줄에 보일 이름: 제목, 없으면 첫 프롬프트.
  String get label => title ?? firstPrompt;

  /// 터미널에서 이어서 여는 명령 (그 폴더에서 실행).
  String get resumeCommand => resumeCommandFor(agent, sessionId);

  static HistoryEntry? fromJson(Object? json) {
    final m = _as<Map>(json);
    final id = _as<String>(m?['session_id']);
    final project = _as<String>(m?['project_id']);
    final prompt = _as<String>(m?['first_prompt']);
    if (m == null || id == null || id.isEmpty || project == null || prompt == null) return null;
    final branch = _as<String>(m['branch']);
    final title = _as<String>(m['title'])?.trim();
    return HistoryEntry(
      sessionId: id,
      projectId: project,
      cwd: _as<String>(m['cwd']) ?? '',
      firstPrompt: prompt,
      resumable: m['resumable'] == true,
      branch: branch == null || branch.isEmpty ? null : branch,
      title: title == null || title.isEmpty ? null : title,
      lastAt: _date(m['last_at']),
      agent: Agent.parse(m['agent']),
    );
  }
}

/// 터미널에서 그 대화를 이어서 여는 명령.
String resumeCommandFor(Agent agent, String sessionId) => switch (agent) {
  Agent.claude => 'claude --resume $sessionId',
  Agent.codex => 'codex resume $sessionId',
};

List<HistoryEntry> parseHistory(Object? json) =>
    (_as<List>(json) ?? const []).map(HistoryEntry.fromJson).whereType<HistoryEntry>().toList();
