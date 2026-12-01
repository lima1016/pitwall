// Jira 알림 API 타입 (DESIGN.md M6.5-J1, 6.1 `/api/jira/*`, 6.2 `jira.notice`·`jira.unread`).

enum JiraNoticeKind {
  assigned,
  mentioned;

  static JiraNoticeKind? parse(Object? v) => switch (v) {
    'assigned' => JiraNoticeKind.assigned,
    'mentioned' => JiraNoticeKind.mentioned,
    _ => null,
  };
}

class JiraNotice {
  const JiraNotice({
    required this.siteId,
    required this.kind,
    required this.issueKey,
    required this.summary,
    required this.actor,
    required this.url,
    required this.key,
    this.excerpt,
    this.site,
  });

  final String siteId;

  /// Jira 사이트가 여럿일 때 사이트 이름. 하나면 null.
  final String? site;
  final JiraNoticeKind kind;
  final String issueKey;
  final String summary;
  final String actor;

  /// 멘션 댓글 앞부분. 로그에 남기지 않는다.
  final String? excerpt;
  final String url;

  /// 본 것 기록 키 (같은 알림인지 가를 때).
  final String key;

  static JiraNotice? parse(Object? json) {
    if (json is! Map) return null;
    String? s(String k) => json[k] is String ? json[k] as String : null;
    final kind = JiraNoticeKind.parse(json['kind']);
    final site = s('site_id'), issue = s('issue_key'), url = s('url'), key = s('key');
    if (kind == null || site == null || issue == null || url == null || key == null) return null;
    return JiraNotice(
      siteId: site,
      kind: kind,
      issueKey: issue,
      summary: s('summary') ?? '',
      actor: s('actor') ?? '',
      excerpt: s('excerpt'),
      site: s('site'),
      url: url,
      key: key,
    );
  }

  @override
  String toString() => 'JiraNotice($issueKey, ${kind.name})';
}

enum JiraSiteState {
  ok,
  failing,
  waiting;

  static JiraSiteState parse(Object? v) => switch (v) {
    'failing' => JiraSiteState.failing,
    'waiting' => JiraSiteState.waiting,
    _ => JiraSiteState.ok,
  };
}

class JiraSiteStatus {
  const JiraSiteStatus({required this.siteId, required this.state, this.error, this.nextCheckAt});

  static List<JiraSiteStatus> parseList(Object? json) => [
    for (final s in (json is List ? json : const []))
      if (s is Map && s['site_id'] is String)
        JiraSiteStatus(
          siteId: s['site_id'] as String,
          state: JiraSiteState.parse(s['state']),
          error: s['error'] is String ? s['error'] as String : null,
          nextCheckAt: s['next_check_at'] is String ? DateTime.tryParse(s['next_check_at'] as String) : null,
        ),
  ];
  final String siteId;
  final JiraSiteState state;

  /// 연결된 계정과 같은 오류 코드 (`unauthorized` 등).
  final String? error;
  final DateTime? nextCheckAt;
}

/// `GET /api/jira/notices`.
class JiraOverview {
  const JiraOverview({required this.notices, required this.unread, required this.sites, this.seq = 0});
  final List<JiraNotice> notices;
  final int unread;
  final List<JiraSiteStatus> sites;

  /// 서버가 이번 실행에서 받은 알림 번호. 읽음 요청에 돌려준다.
  final int seq;

  static JiraOverview? parse(Object? json) {
    if (json is! Map) return null;
    final notices = (json['notices'] is List ? json['notices'] as List : const [])
        .map(JiraNotice.parse)
        .whereType<JiraNotice>()
        .toList();
    return JiraOverview(
      notices: notices,
      unread: json['unread'] is int ? json['unread'] as int : 0,
      sites: JiraSiteStatus.parseList(json['sites']),
      seq: json['seq'] is int ? json['seq'] as int : 0,
    );
  }
}

/// `GET|PUT /api/jira/notify-settings`.
class JiraNotifySettings {
  const JiraNotifySettings({required this.enabled, required this.intervalMinutes});
  final bool enabled;

  /// 1, 5, 15 중 하나.
  final int intervalMinutes;

  static const intervals = [1, 5, 15];
  static const defaults = JiraNotifySettings(enabled: true, intervalMinutes: 5);

  static JiraNotifySettings? parse(Object? json) {
    if (json is! Map || json['enabled'] is! bool || json['interval_minutes'] is! int) return null;
    return JiraNotifySettings(enabled: json['enabled'] as bool, intervalMinutes: json['interval_minutes'] as int);
  }

  Map<String, Object?> toJson() => {'enabled': enabled, 'interval_minutes': intervalMinutes};

  @override
  bool operator ==(Object other) =>
      other is JiraNotifySettings && other.enabled == enabled && other.intervalMinutes == intervalMinutes;

  @override
  int get hashCode => Object.hash(enabled, intervalMinutes);
}

/// Jira 알림 호출. [PitwallApi]가 구현하고, 테스트는 가짜를 쓴다.
abstract interface class JiraApi {
  Future<JiraOverview> jiraNotices();
  /// [seq]번 알림까지 읽음. 그 뒤에 온 알림은 남는다.
  Future<void> jiraMarkRead(int seq);
  Future<JiraNotifySettings> jiraSettings();
  Future<JiraNotifySettings> putJiraSettings(JiraNotifySettings s);

  /// Jira 계정이 하나라도 연결돼 있는지 (`GET /api/accounts`).
  Future<bool> hasJiraAccount();
}
