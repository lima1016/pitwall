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
  });

  final String siteId;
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
  final String siteId;
  final JiraSiteState state;

  /// 연결된 계정과 같은 오류 코드 (`unauthorized` 등).
  final String? error;
  final DateTime? nextCheckAt;
}

/// `GET /api/jira/notices`.
class JiraOverview {
  const JiraOverview({required this.notices, required this.unread, required this.sites});
  final List<JiraNotice> notices;
  final int unread;
  final List<JiraSiteStatus> sites;

  static JiraOverview? parse(Object? json) {
    if (json is! Map) return null;
    final notices = (json['notices'] is List ? json['notices'] as List : const [])
        .map(JiraNotice.parse)
        .whereType<JiraNotice>()
        .toList();
    final sites = <JiraSiteStatus>[
      for (final s in (json['sites'] is List ? json['sites'] as List : const []))
        if (s is Map && s['site_id'] is String)
          JiraSiteStatus(
            siteId: s['site_id'] as String,
            state: JiraSiteState.parse(s['state']),
            error: s['error'] is String ? s['error'] as String : null,
            nextCheckAt: s['next_check_at'] is String ? DateTime.tryParse(s['next_check_at'] as String) : null,
          ),
    ];
    return JiraOverview(notices: notices, unread: json['unread'] is int ? json['unread'] as int : 0, sites: sites);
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
  Future<void> jiraMarkRead();
  Future<JiraNotifySettings> jiraSettings();
  Future<JiraNotifySettings> putJiraSettings(JiraNotifySettings s);

  /// Jira 계정이 하나라도 연결돼 있는지 (`GET /api/accounts`).
  Future<bool> hasJiraAccount();
}
