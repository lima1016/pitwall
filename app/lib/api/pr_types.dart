// 세션의 PR/MR과 CI (DESIGN.md 9장 M6.5-3 "API"). 파싱은 관대하게: 모르는 값에 크래시하지 않는다.

T? _as<T>(Object? v) => v is T ? v : null;

enum PrState { open, closed, merged }

/// `gh pr checks`의 `bucket`과 같은 분류.
enum CiBucket { pass, fail, pending, skipping, cancel }

/// 전체 CI 상태. `none`은 CI가 없는 저장소.
enum CiState { none, pending, pass, fail }

class PrInfo {
  const PrInfo({required this.number, required this.title, required this.state, required this.draft, required this.url});
  final int number;
  final String title;
  final PrState state;
  final bool draft;
  final String url;

  static PrInfo? fromJson(Object? json) {
    final m = _as<Map>(json);
    final n = _as<int>(m?['number']);
    if (m == null || n == null) return null;
    return PrInfo(
      number: n,
      title: _as<String>(m['title']) ?? '',
      state: switch (m['state']) {
        'open' => PrState.open,
        'merged' => PrState.merged,
        _ => PrState.closed,
      },
      draft: _as<bool>(m['draft']) ?? false,
      url: _as<String>(m['url']) ?? '',
    );
  }
}

class CiJob {
  const CiJob({required this.id, required this.name, required this.bucket, this.url, this.hasLog = false});
  final String id;
  final String name;
  final CiBucket bucket;
  final String? url;
  final bool hasLog;

  static CiJob? fromJson(Object? json) {
    final m = _as<Map>(json);
    final name = _as<String>(m?['name']);
    if (m == null || name == null) return null;
    return CiJob(
      id: _as<String>(m['id']) ?? '',
      name: name,
      bucket: switch (m['bucket']) {
        'pass' => CiBucket.pass,
        'fail' => CiBucket.fail,
        'skipping' => CiBucket.skipping,
        'cancel' => CiBucket.cancel,
        _ => CiBucket.pending,
      },
      url: _as<String>(m['url']),
      hasLog: _as<bool>(m['has_log']) ?? false,
    );
  }
}

class CiChecks {
  const CiChecks({required this.state, required this.jobs});
  final CiState state;
  final List<CiJob> jobs;

  static CiChecks? fromJson(Object? json) {
    final m = _as<Map>(json);
    if (m == null) return null;
    return CiChecks(
      state: switch (m['state']) {
        'pending' => CiState.pending,
        'pass' => CiState.pass,
        'fail' => CiState.fail,
        _ => CiState.none,
      },
      jobs: (_as<List>(m['jobs']) ?? const []).map(CiJob.fromJson).whereType<CiJob>().toList(),
    );
  }
}

/// GitHub 또는 GitLab.
enum Forge { github, gitlab }

/// `GET /api/sessions/:id/pr`. [forge]가 null이면 칸이 없다.
class SessionPr {
  const SessionPr({
    required this.forge,
    this.branch,
    this.base,
    this.ahead = 0,
    this.pushed = false,
    this.commits = const [],
    this.pr,
    this.checks,
  });
  final Forge? forge;
  final String? branch;
  final String? base;
  final int ahead;
  final bool pushed;

  /// 앞선 커밋 제목, 오래된 것부터.
  final List<String> commits;
  final PrInfo? pr;
  final CiChecks? checks;

  /// [PR 만들기]를 보일 때: 연결돼 있고, 기본 브랜치가 아니고, 앞선 커밋이 있고, PR이 없다.
  bool get canCreate => forge != null && pr == null && ahead > 0 && branch != null && branch != base;

  static SessionPr fromJson(Object? json) {
    final m = _as<Map>(json);
    final forge = switch (m?['forge']) {
      'github' => Forge.github,
      'gitlab' => Forge.gitlab,
      _ => null,
    };
    if (m == null || forge == null) return const SessionPr(forge: null);
    return SessionPr(
      forge: forge,
      branch: _as<String>(m['branch']),
      base: _as<String>(m['base']),
      ahead: _as<int>(m['ahead']) ?? 0,
      pushed: _as<bool>(m['pushed']) ?? false,
      commits: (_as<List>(m['commits']) ?? const []).whereType<String>().toList(),
      pr: PrInfo.fromJson(m['pr']),
      checks: CiChecks.fromJson(m['checks']),
    );
  }
}

/// 초안 창의 기본 제목·본문 (DESIGN.md M6.5-3 "초안 창"). 제목은 첫 커밋 제목,
/// 본문은 브랜치가 `issue-<숫자>-…`면 `Closes #<숫자>`(GitLab은 같은 문법) + 커밋 목록.
(String, String) draftText(SessionPr s) {
  final title = s.commits.isEmpty ? (s.branch ?? '') : s.commits.first;
  final issue = RegExp(r'^issue-(\d+)(?:-|$)').firstMatch(s.branch ?? '')?.group(1);
  final lines = [
    if (issue != null) ...['Closes #$issue', ''],
    for (final c in s.commits) '- $c',
  ];
  return (title, lines.join('\n'));
}

/// CI 실패 로그를 세션에 보낼 글 (DESIGN.md M6.5-3 "CI 실패 상자"): 지시 한 줄 + 빈 줄 + 로그. 제어 문자는 지운다.
String ciFixPrompt(String ask, String log) {
  final clean = log.replaceAll(RegExp(r'[\x00-\x08\x0b-\x1f\x7f]'), '');
  return '$ask\n\n$clean';
}
