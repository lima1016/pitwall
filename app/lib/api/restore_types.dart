// M6.3 세션 복원이 쓰는 API 타입 (DESIGN.md 6.1 "세션 복원 API 세부").
// 파싱 원칙은 types.dart와 같다: 모르는 값에 크래시하지 않고, 못 읽는 항목만 건너뛴다.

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
  });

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
    );
  }
}

List<Resumable> parseResumable(Object? json) =>
    (_as<List>(json) ?? const []).map(Resumable.fromJson).whereType<Resumable>().toList();
