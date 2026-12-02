// Jira 알림·작업 공간 API 타입 (DESIGN.md M6.5-J1·J2, 6.1 `/api/jira/*`, 6.2 `jira.notice`·`jira.unread`).
// 모든 키는 snake_case. 선택 필드는 값이 없으면 키가 빠진다.

import 'dart:async';

import 'client.dart' show ApiException;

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
    this.at,
    this.status,
    this.read,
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

  /// Jira의 할당·댓글 시각 (J2). 옛 서버면 null.
  final DateTime? at;

  /// 확인할 때의 이슈 상태 (J2).
  final JiraStatus? status;

  /// 읽었는지 (J2 `GET /api/jira/notices`). 새로 온 `jira.notice`와 옛 서버는 null.
  final bool? read;

  /// 멘션 알림이면 그 댓글 id (`mentioned:<id>`). 상세에서 그 댓글을 강조한다.
  String? get commentId =>
      kind == JiraNoticeKind.mentioned && key.startsWith('mentioned:') ? key.substring('mentioned:'.length) : null;

  JiraNotice copyWith({bool? read}) => JiraNotice(
    siteId: siteId,
    kind: kind,
    issueKey: issueKey,
    summary: summary,
    actor: actor,
    url: url,
    key: key,
    excerpt: excerpt,
    site: site,
    at: at,
    status: status,
    read: read ?? this.read,
  );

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
      at: _time(json['at']),
      status: JiraStatus.parse(json['status']),
      read: json['read'] is bool ? json['read'] as bool : null,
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

  /// 그 알림만 읽음 (J2, `{ keys }`).
  Future<void> jiraReadNotices(List<String> keys);

  /// 이번 서버 실행 동안 목록에서 뺀다. 읽음도 같이 (J2).
  Future<void> jiraHideNotices(List<String> keys);
  Future<JiraNotifySettings> jiraSettings();
  Future<JiraNotifySettings> putJiraSettings(JiraNotifySettings s);

  /// Jira 계정이 하나라도 연결돼 있는지 (`GET /api/accounts`).
  Future<bool> hasJiraAccount();
}

// ---- 작업 공간 (DESIGN.md M6.5-J2, spec 2026-12-02 §5.7) ----

DateTime? _time(Object? v) => v is String ? DateTime.tryParse(v) : null;

String? _str(Map json, String k) => json[k] is String ? json[k] as String : null;

List<T> _list<T>(Object? json, T? Function(Object?) parse) => [
  for (final e in (json is List ? json : const [])) ?parse(e),
];

/// 상태 범주. 서버가 Jira 범주 키를 `todo|in_progress|done`으로 바꿔 준다. 모르면 할 일.
enum JiraStatusCategory {
  todo('todo'),
  inProgress('in_progress'),
  done('done');

  const JiraStatusCategory(this.wire);
  final String wire;

  static JiraStatusCategory parse(Object? v) => switch (v) {
    'in_progress' => inProgress,
    'done' => done,
    _ => todo,
  };
}

class JiraStatus {
  const JiraStatus({required this.name, required this.category});
  final String name;
  final JiraStatusCategory category;

  static JiraStatus? parse(Object? json) {
    if (json is! Map || json['name'] is! String) return null;
    return JiraStatus(name: json['name'] as String, category: JiraStatusCategory.parse(json['category']));
  }
}

/// 사람. `id`는 Cloud accountId, Server 사용자 이름.
class JiraUser {
  const JiraUser({required this.id, required this.name});
  final String id;
  final String name;

  /// 아바타 대신 그리는 이니셜 (첫 글자).
  String get initial => name.isEmpty ? '?' : String.fromCharCode(name.runes.first).toUpperCase();

  static JiraUser? parse(Object? json) {
    if (json is! Map || json['id'] is! String) return null;
    return JiraUser(id: json['id'] as String, name: _str(json, 'name') ?? json['id'] as String);
  }

  static List<JiraUser> parseList(Object? json) => _list(json, parse);

  @override
  bool operator ==(Object other) => other is JiraUser && other.id == id && other.name == name;

  @override
  int get hashCode => Object.hash(id, name);
}

/// 우선순위·유형처럼 id와 이름만 있는 값.
class JiraNamed {
  const JiraNamed({required this.id, required this.name});
  final String id;
  final String name;

  static JiraNamed? parse(Object? json) {
    if (json is! Map || json['name'] is! String) return null;
    return JiraNamed(id: _str(json, 'id') ?? '', name: json['name'] as String);
  }

  static List<JiraNamed> parseList(Object? json) => _list(json, parse);
}

/// 이슈 표 한 줄.
class JiraIssueRow {
  const JiraIssueRow({
    required this.key,
    required this.summary,
    required this.status,
    this.priority,
    this.issueType,
    this.assignee,
    this.reporter,
    this.updated,
    this.due,
    this.parent,
  });
  final String key;
  final String summary;
  final JiraStatus status;
  final JiraNamed? priority;
  final JiraNamed? issueType;
  final JiraUser? assignee;
  final JiraUser? reporter;
  final DateTime? updated;

  /// 기한 (로컬 날짜).
  final DateTime? due;

  /// 상위(에픽) 이슈 (J3 에픽별 묶기). Cloud만, Server/DC는 null.
  final JiraParent? parent;

  /// 오늘보다 앞선 기한이면 지났다. 완료된 것은 지나지 않는다.
  bool overdue(DateTime now) {
    final d = due;
    if (d == null || status.category == JiraStatusCategory.done) return false;
    return d.isBefore(DateTime(now.year, now.month, now.day));
  }

  static DateTime? _date(Object? v) {
    if (v is! String) return null;
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(v);
    if (m == null) return null;
    return DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  }

  static JiraIssueRow? parse(Object? json) {
    if (json is! Map || json['key'] is! String) return null;
    return JiraIssueRow(
      key: json['key'] as String,
      summary: _str(json, 'summary') ?? '',
      status: JiraStatus.parse(json['status']) ?? const JiraStatus(name: '', category: JiraStatusCategory.todo),
      priority: JiraNamed.parse(json['priority']),
      issueType: JiraNamed.parse(json['issue_type']),
      assignee: JiraUser.parse(json['assignee']),
      reporter: JiraUser.parse(json['reporter']),
      updated: _time(json['updated']),
      due: _date(json['due']),
      parent: JiraParent.parse(json['parent']),
    );
  }

  /// 줄 배열, 또는 `{ issues: [...] }` (`/mentions`).
  static List<JiraIssueRow> parseList(Object? json) => _list(json is Map ? json['issues'] : json, parse);
}

/// `POST /api/jira/:site/search` 응답. `nextPageToken`이 없으면 마지막 페이지, Cloud는 `total`이 없다.
class JiraSearchPage {
  const JiraSearchPage({required this.issues, this.nextPageToken, this.total});
  final List<JiraIssueRow> issues;
  final String? nextPageToken;
  final int? total;

  static JiraSearchPage parse(Object? json) {
    final m = json is Map ? json : const {};
    return JiraSearchPage(
      issues: JiraIssueRow.parseList(m['issues']),
      nextPageToken: _str(m, 'next_page_token'),
      total: m['total'] is int ? m['total'] as int : null,
    );
  }
}

class JiraComment {
  const JiraComment({required this.id, required this.author, required this.text, this.created, this.mentionsMe = false});
  final String id;
  final JiraUser author;
  final DateTime? created;

  /// 서버가 HTML에서 바꾼 일반 글자. 로그에 남기지 않는다.
  final String text;
  final bool mentionsMe;

  static JiraComment? parse(Object? json) {
    if (json is! Map || json['id'] is! String) return null;
    return JiraComment(
      id: json['id'] as String,
      author: JiraUser.parse(json['author']) ?? const JiraUser(id: '', name: '?'),
      created: _time(json['created']),
      text: _str(json, 'text') ?? '',
      mentionsMe: json['mentions_me'] == true,
    );
  }

  @override
  String toString() => 'JiraComment($id)';
}

/// 상위(에픽) 이슈. Cloud `parent`. Server는 없다(줄을 숨긴다).
class JiraParent {
  const JiraParent({required this.key, required this.summary});
  final String key;
  final String summary;

  static JiraParent? parse(Object? json) =>
      json is Map && json['key'] is String ? JiraParent(key: json['key'] as String, summary: _str(json, 'summary') ?? '') : null;
}

/// `GET /api/jira/:site/issues/:key`. 줄 필드가 평평하게 펼쳐져 온다.
class JiraIssueDetail {
  const JiraIssueDetail({
    required this.row,
    required this.description,
    required this.comments,
    required this.commentTotal,
    this.parent,
  });
  final JiraIssueRow row;
  final JiraParent? parent;
  final String description;

  /// 오래된 순, 최대 20.
  final List<JiraComment> comments;
  final int commentTotal;

  static JiraIssueDetail? parse(Object? json) {
    final row = JiraIssueRow.parse(json);
    if (row == null || json is! Map) return null;
    final comments = _list(json['comments'], JiraComment.parse);
    return JiraIssueDetail(
      row: row,
      parent: row.parent,
      description: _str(json, 'description') ?? '',
      comments: comments,
      commentTotal: json['comment_total'] is int ? json['comment_total'] as int : comments.length,
    );
  }
}

class JiraTransition {
  const JiraTransition({required this.id, required this.name, required this.to});
  final String id;
  final String name;
  final JiraStatus to;

  static JiraTransition? parse(Object? json) {
    if (json is! Map || json['id'] is! String) return null;
    return JiraTransition(
      id: json['id'] as String,
      name: _str(json, 'name') ?? '',
      to: JiraStatus.parse(json['to']) ?? const JiraStatus(name: '', category: JiraStatusCategory.todo),
    );
  }

  static List<JiraTransition> parseList(Object? json) => _list(json, parse);
}

class JiraProject {
  const JiraProject({required this.key, required this.name});
  final String key;
  final String name;
}

class JiraStatusValue {
  const JiraStatusValue({required this.id, required this.name, required this.category});
  final String id;
  final String name;
  final JiraStatusCategory category;
}

/// `GET /api/jira/:site/fields`. 칩 드롭다운의 값 목록 (서버가 30분 캐시).
class JiraFields {
  const JiraFields({this.projects = const [], this.statuses = const [], this.issueTypes = const [], this.priorities = const []});
  final List<JiraProject> projects;
  final List<JiraStatusValue> statuses;
  final List<JiraNamed> issueTypes;
  final List<JiraNamed> priorities;

  static const empty = JiraFields();

  static JiraFields parse(Object? json) {
    final m = json is Map ? json : const {};
    return JiraFields(
      projects: _list(m['projects'], (e) => e is Map && e['key'] is String
          ? JiraProject(key: e['key'] as String, name: _str(e, 'name') ?? e['key'] as String)
          : null),
      statuses: _list(m['statuses'], (e) => e is Map && e['name'] is String
          ? JiraStatusValue(id: _str(e, 'id') ?? '', name: e['name'] as String, category: JiraStatusCategory.parse(e['category']))
          : null),
      issueTypes: JiraNamed.parseList(m['issue_types']),
      priorities: JiraNamed.parseList(m['priorities']),
    );
  }
}

/// Jira 즐겨찾기 필터.
class JiraFilter {
  const JiraFilter({required this.id, required this.name, required this.jql});
  final String id;
  final String name;
  final String jql;

  static List<JiraFilter> parseList(Object? json) => _list(json, (e) => e is Map && e['id'] is String && e['jql'] is String
      ? JiraFilter(id: e['id'] as String, name: _str(e, 'name') ?? '', jql: e['jql'] as String)
      : null);
}

/// "내 이슈" 개수. 모르는 것은 null(숫자를 숨긴다). Cloud는 지금 모두 null.
class JiraCounts {
  const JiraCounts({this.assigned, this.reported, this.watching});
  final int? assigned;
  final int? reported;
  final int? watching;

  static JiraCounts parse(Object? json) {
    int? n(String k) => json is Map && json[k] is int ? json[k] as int : null;
    return JiraCounts(assigned: n('assigned'), reported: n('reported'), watching: n('watching'));
  }
}

/// 연결된 Jira 사이트 (`GET /api/jira/sites`).
class JiraSite {
  const JiraSite({required this.siteId, required this.cloud, required this.baseUrl, this.label, this.me});
  final String siteId;
  final String? label;
  final bool cloud;
  final String baseUrl;
  final JiraUser? me;

  /// 화면에 보이는 이름: label, 없으면 호스트.
  String get title => label ?? (Uri.tryParse(baseUrl)?.host ?? baseUrl);

  /// 브라우저로 여는 이슈 주소.
  String browseUrl(String key) => '${baseUrl.replaceAll(RegExp(r'/+$'), '')}/browse/$key';

  static List<JiraSite> parseList(Object? json) => _list(json, (e) => e is Map && e['site_id'] is String
      ? JiraSite(
          siteId: e['site_id'] as String,
          label: _str(e, 'label'),
          cloud: e['kind'] == 'cloud',
          baseUrl: _str(e, 'base_url') ?? '',
          me: JiraUser.parse(e['me']),
        )
      : null);
}

/// 댓글 본문 조각. 서버가 사이트 종류에 맞는 wiki 멘션 표기로 만든다.
sealed class JiraCommentPart {
  const JiraCommentPart();
  const factory JiraCommentPart.text(String text) = JiraTextPart;
  const factory JiraCommentPart.mention(JiraUser user) = JiraMentionPart;

  Map<String, Object?> toJson();
}

class JiraTextPart extends JiraCommentPart {
  const JiraTextPart(this.text);
  final String text;

  @override
  Map<String, Object?> toJson() => {'text': text};
}

class JiraMentionPart extends JiraCommentPart {
  const JiraMentionPart(this.user);
  final JiraUser user;

  @override
  Map<String, Object?> toJson() => {
    'mention': {'id': user.id, 'name': user.name},
  };
}

enum JiraErrorKind { jql, needsScreen, unknownResult, unauthorized, notFound, badRequest, tooMany, noActiveSprint, other }

/// 작업 공간 요청 오류. 서버 `{ error, message? }`에서 만든다. `message`는 JQL 오류 문구만.
class JiraError {
  const JiraError(this.kind, [this.message]);
  final JiraErrorKind kind;

  /// JQL 오류면 Jira 문구, 그 밖이면 서버 오류 코드.
  final String? message;

  static JiraError of(Object e) {
    if (e is TimeoutException) return const JiraError(JiraErrorKind.unknownResult);
    if (e is! ApiException) return const JiraError(JiraErrorKind.other);
    final body = e.body;
    return switch (e.serverMessage) {
      'jql' => JiraError(JiraErrorKind.jql, body is Map && body['message'] is String ? body['message'] as String : null),
      'needs_screen' => const JiraError(JiraErrorKind.needsScreen),
      'unknown_result' => const JiraError(JiraErrorKind.unknownResult),
      'not_found' => const JiraError(JiraErrorKind.notFound),
      'bad_request' => const JiraError(JiraErrorKind.badRequest),
      'too_many' => const JiraError(JiraErrorKind.tooMany),
      'no_active_sprint' => const JiraError(JiraErrorKind.noActiveSprint),
      _ when e.isAuth => const JiraError(JiraErrorKind.unauthorized),
      final code => JiraError(JiraErrorKind.other, code ?? 'HTTP ${e.statusCode}'),
    };
  }

  @override
  bool operator ==(Object other) => other is JiraError && other.kind == kind && other.message == message;

  @override
  int get hashCode => Object.hash(kind, message);

  @override
  String toString() => 'JiraError(${kind.name})';
}

/// 작업 공간 호출 (spec §5.7). [PitwallApi]가 구현하고, 테스트는 가짜를 쓴다.
/// 쓰기(전환·댓글)는 사용자가 누를 때 한 번만 부르고 다시 보내지 않는다.
abstract interface class JiraWorkspaceApi {
  Future<List<JiraSite>> jiraSites();
  Future<JiraFields> jiraFields(String site, {bool refresh = false});
  Future<List<JiraFilter>> jiraFilters(String site);
  Future<JiraCounts> jiraCounts(String site);
  Future<JiraSearchPage> jiraSearch(String site, String jql, {String? pageToken, int? max});
  Future<List<JiraIssueRow>> jiraMentions(String site);
  Future<JiraIssueDetail> jiraIssue(String site, String key);
  Future<List<JiraTransition>> jiraTransitions(String site, String key);
  Future<void> jiraTransition(String site, String key, String transitionId);

  /// 새 댓글 id.
  Future<String> jiraComment(String site, String key, List<JiraCommentPart> parts);
  Future<List<JiraUser>> jiraUsers(String site, String issue, String q);

  // ---- J3 (spec 2026-12-02-jira-easy §7·§8) ----

  /// 보드 목록 (최대 50, 서버 30분 캐시).
  Future<List<JiraBoard>> jiraBoards(String site);

  /// 플래그 필드 id (`customfield_10021`). 없으면 null.
  Future<String?> jiraFlaggedField(String site);

  /// 보드 하나의 팀 현황. [stalledStatuses]는 "멈춤으로 볼 상태" id.
  /// 500개가 넘으면 `too_many`, 진행 중 스프린트가 없으면 `no_active_sprint`.
  Future<JiraTeam> jiraTeam(String site, int boardId, {List<String> stalledStatuses = const []});

  /// 담당자 후보 (최대 10).
  Future<List<JiraUser>> jiraAssignable(String site, String key, String q);

  /// 담당자를 바꾼다. 누를 때 한 번만 부르고 다시 보내지 않는다.
  Future<void> jiraAssign(String site, String key, String userId);
}

// ---- 팀 현황·보드 (J3, spec 2026-12-02-jira-easy §7·§9) ----

/// `GET /api/jira/:site/boards`의 보드 하나.
class JiraBoard {
  const JiraBoard({required this.id, required this.name, required this.type, this.projectKey});
  final int id;
  final String name;

  /// `scrum`, `kanban`, 그 밖 Jira가 준 값.
  final String type;
  final String? projectKey;

  bool get scrum => type == 'scrum';

  static JiraBoard? parse(Object? json) {
    if (json is! Map || json['id'] is! int) return null;
    return JiraBoard(
      id: json['id'] as int,
      name: _str(json, 'name') ?? '',
      type: _str(json, 'type') ?? '',
      projectKey: _str(json, 'project_key'),
    );
  }

  /// `{ boards: [...] }` 또는 배열.
  static List<JiraBoard> parseList(Object? json) => _list(json is Map ? json['boards'] : json, parse);
}

enum JiraTeamScopeKind { sprint, boardFilter }

/// 팀 현황 범위: 스크럼은 진행 중 스프린트, 칸반은 보드 필터(열린 이슈 + 최근 2주 완료).
class JiraTeamScope {
  const JiraTeamScope({required this.kind, required this.name, this.start, this.end, this.jql = ''});
  final JiraTeamScopeKind kind;
  final String name;
  final DateTime? start;
  final DateTime? end;

  /// 범위 JQL (숫자 칸·팀원에서 목록을 열 때 조건을 붙인다). 예전 서버면 빈 글자.
  final String jql;

  static JiraTeamScope? parse(Object? json) {
    if (json is! Map) return null;
    final kind = switch (json['kind']) {
      'sprint' => JiraTeamScopeKind.sprint,
      'board_filter' => JiraTeamScopeKind.boardFilter,
      _ => null,
    };
    if (kind == null) return null;
    return JiraTeamScope(
      kind: kind,
      name: _str(json, 'name') ?? '',
      start: _time(json['start']),
      end: _time(json['end']),
      jql: _str(json, 'jql') ?? '',
    );
  }
}

int _int(Object? json, String k) => json is Map && json[k] is int ? json[k] as int : 0;

/// 범위 전체 숫자. 멈춤·기한 지남·담당자 없음은 완료를 뺀 것.
class JiraTeamCounts {
  const JiraTeamCounts({
    this.todo = 0,
    this.inProgress = 0,
    this.done = 0,
    this.stalled = 0,
    this.overdue = 0,
    this.unassigned = 0,
    this.stale = 0,
  });
  final int todo;
  final int inProgress;
  final int done;
  final int stalled;
  final int overdue;
  final int unassigned;
  final int stale;

  static JiraTeamCounts parse(Object? json) => JiraTeamCounts(
    todo: _int(json, 'todo'),
    inProgress: _int(json, 'in_progress'),
    done: _int(json, 'done'),
    stalled: _int(json, 'stalled'),
    overdue: _int(json, 'overdue'),
    unassigned: _int(json, 'unassigned'),
    stale: _int(json, 'stale'),
  );
}

/// 팀원 한 줄. [issues]는 그 사람 이슈 줄 최대 30 (팀원 요약에 쓴다, 요청 0번).
class JiraTeamPerson {
  const JiraTeamPerson({
    required this.user,
    this.todo = 0,
    this.inProgress = 0,
    this.done = 0,
    this.stalled = 0,
    this.overdue = 0,
    this.issues = const [],
  });
  final JiraUser user;
  final int todo;
  final int inProgress;
  final int done;
  final int stalled;
  final int overdue;
  final List<JiraIssueRow> issues;

  int get total => todo + inProgress + done;

  static JiraTeamPerson? parse(Object? json) {
    if (json is! Map) return null;
    final user = JiraUser.parse(json['user']);
    if (user == null) return null;
    return JiraTeamPerson(
      user: user,
      todo: _int(json, 'todo'),
      inProgress: _int(json, 'in_progress'),
      done: _int(json, 'done'),
      stalled: _int(json, 'stalled'),
      overdue: _int(json, 'overdue'),
      issues: _list(json['issues'], JiraIssueRow.parse),
    );
  }
}

/// 먼저 챙길 이유. 서버 순서: 멈춤(플래그·상태) → 기한 지남 → 담당자 없음 → 오래 안 움직임.
enum JiraAttentionReason {
  flagged('flagged'),
  stalledStatus('stalled_status'),
  overdue('overdue'),
  unassigned('unassigned'),
  stale('stale');

  const JiraAttentionReason(this.wire);
  final String wire;

  static JiraAttentionReason? parse(Object? v) => values.where((r) => r.wire == v).firstOrNull;
}

/// 먼저 챙길 이슈 한 줄. [days]는 기한이 지난 날 수·안 움직인 날 수.
class JiraAttention {
  const JiraAttention({required this.issue, required this.reason, this.days});
  final JiraIssueRow issue;
  final JiraAttentionReason reason;
  final int? days;

  /// 모르는 이유는 버린다.
  static JiraAttention? parse(Object? json) {
    if (json is! Map) return null;
    final issue = JiraIssueRow.parse(json['issue']);
    final reason = JiraAttentionReason.parse(json['reason']);
    if (issue == null || reason == null) return null;
    return JiraAttention(issue: issue, reason: reason, days: json['days'] is int ? json['days'] as int : null);
  }
}

/// `POST /api/jira/:site/team`.
class JiraTeam {
  const JiraTeam({
    required this.scope,
    required this.total,
    required this.counts,
    required this.stalledAvailable,
    this.people = const [],
    this.attention = const [],
  });
  final JiraTeamScope scope;
  final int total;
  final JiraTeamCounts counts;

  /// 멈춤 조건(플래그 필드 또는 고른 상태)이 있다. 없으면 멈춘 이슈 칸을 숨긴다.
  final bool stalledAvailable;
  final List<JiraTeamPerson> people;

  /// 최대 20.
  final List<JiraAttention> attention;

  static JiraTeam? parse(Object? json) {
    if (json is! Map) return null;
    final scope = JiraTeamScope.parse(json['scope']);
    if (scope == null) return null;
    return JiraTeam(
      scope: scope,
      total: _int(json, 'total'),
      counts: JiraTeamCounts.parse(json['counts']),
      stalledAvailable: json['stalled_available'] == true,
      people: _list(json['people'], JiraTeamPerson.parse),
      attention: _list(json['attention'], JiraAttention.parse),
    );
  }
}
