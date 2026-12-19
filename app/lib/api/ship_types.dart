// 내보내기 API 타입 (DESIGN.md M6.2-2). 파싱 원칙은 diff_types.dart와 같다: 못 읽는 항목은 건너뛴다.

T? _as<T>(Object? v) => v is T ? v : null;

/// 진행 중인 git 작업. 이 동안은 커밋하지 않고 세션에 맡긴다.
enum ShipOperation { merge, rebase, cherryPick, revert }

/// `GET /api/projects/:id/ship`.
class ShipState {
  const ShipState({
    this.branch,
    this.remote,
    this.pushed = false,
    this.ahead = 0,
    this.behind = 0,
    this.operation,
    this.conflicts = const [],
    this.github = false,
    this.gitlab = false,
    this.changed = const [],
    this.commits = const [],
    this.subject,
  });

  /// detached면 null.
  final String? branch;

  /// 올릴 원격. 없으면 푸시할 수 없다.
  final String? remote;
  final bool pushed;
  final int ahead;
  final int behind;
  final ShipOperation? operation;
  final List<String> conflicts;

  /// `origin`이 github.com: PR을 만들 수 있다.
  final bool github;

  /// `origin`이 연결된 GitLab: MR을 만들 수 있다.
  final bool gitlab;

  bool get canPr => github || gitlab;

  /// 커밋 안 된 변경(지움·옛 이름 포함).
  final List<String> changed;

  /// 올릴 커밋, 새 것부터.
  final List<ShipCommit> commits;

  /// HEAD 커밋 제목(PR 제목 기본값).
  final String? subject;

  static ShipState parse(Object? json) {
    final m = _as<Map>(json);
    List<String> strings(Object? v) => [
      for (final s in _as<List>(v) ?? const [])
        if (s is String && s.isNotEmpty) s,
    ];
    return ShipState(
      branch: _as<String>(m?['branch']),
      remote: _as<String>(m?['remote']),
      pushed: _as<bool>(m?['pushed']) ?? false,
      ahead: _as<int>(m?['ahead']) ?? 0,
      behind: _as<int>(m?['behind']) ?? 0,
      operation: switch (m?['operation']) {
        'merge' => ShipOperation.merge,
        'rebase' => ShipOperation.rebase,
        'cherry_pick' => ShipOperation.cherryPick,
        'revert' => ShipOperation.revert,
        _ => null,
      },
      conflicts: strings(m?['conflicts']),
      github: _as<bool>(m?['github']) ?? false,
      gitlab: _as<bool>(m?['gitlab']) ?? false,
      changed: strings(m?['changed']),
      commits: [
        for (final c in _as<List>(m?['commits']) ?? const []) ?ShipCommit.parse(c),
      ],
      subject: _as<String>(m?['subject']),
    );
  }
}

class ShipCommit {
  const ShipCommit({required this.shortHash, required this.subject});
  final String shortHash;
  final String subject;

  static ShipCommit? parse(Object? json) {
    final m = _as<Map>(json);
    final h = _as<String>(m?['short_hash']);
    if (h == null || h.isEmpty) return null;
    return ShipCommit(shortHash: h, subject: _as<String>(m?['subject']) ?? '');
  }
}
