// Jira 목록 조건 → JQL (DESIGN.md M6.5-J2, spec 2026-12-02 §5.2·§5.3).
// 기본 조건(왼쪽에서 고른 목록) + 칩 + 제목·키 검색. JQL 모드는 사용자가 쓴 글을 그대로 쓴다.

import '../api/jira_types.dart';

/// JQL 길이 상한 (서버도 400으로 막는다).
const maxJql = 4000;

/// 이슈 키 모양 (`ABC-123`). 서버 `:key` 검사와 같다.
final issueKeyPattern = RegExp(r'^[A-Z][A-Z0-9_]*-[0-9]+$');

/// 업데이트 칩. 하나만 고른다.
enum JiraUpdated {
  any(null),
  today('updated >= startOfDay()'),
  week('updated >= -7d'),
  month('updated >= -30d');

  const JiraUpdated(this.clause);
  final String? clause;
}

/// 칩·검색이 정한 조건.
class JiraChips {
  const JiraChips({
    this.projects = const {},
    this.categories = const {},
    this.statuses = const {},
    this.issueTypes = const {},
    this.priorities = const {},
    this.people = const {},
    this.updated = JiraUpdated.any,
    this.text = '',
  });

  /// 프로젝트 키.
  final Set<String> projects;
  final Set<JiraStatusCategory> categories;

  /// 상태 이름.
  final Set<String> statuses;
  final Set<String> issueTypes;
  final Set<String> priorities;

  /// 보고자(내 담당 목록) 또는 담당자(그 밖) 사람 id. [meId]는 `currentUser()`.
  final Set<String> people;
  final JiraUpdated updated;
  final String text;

  static const meId = '@me';
  static const none = JiraChips();

  bool get hasStatus => categories.isNotEmpty || statuses.isNotEmpty;

  bool get isEmpty =>
      projects.isEmpty &&
      !hasStatus &&
      issueTypes.isEmpty &&
      priorities.isEmpty &&
      people.isEmpty &&
      updated == JiraUpdated.any &&
      text.trim().isEmpty;

  JiraChips copyWith({
    Set<String>? projects,
    Set<JiraStatusCategory>? categories,
    Set<String>? statuses,
    Set<String>? issueTypes,
    Set<String>? priorities,
    Set<String>? people,
    JiraUpdated? updated,
    String? text,
  }) => JiraChips(
    projects: projects ?? this.projects,
    categories: categories ?? this.categories,
    statuses: statuses ?? this.statuses,
    issueTypes: issueTypes ?? this.issueTypes,
    priorities: priorities ?? this.priorities,
    people: people ?? this.people,
    updated: updated ?? this.updated,
    text: text ?? this.text,
  );
}

/// 왼쪽에서 고른 목록의 기본 조건.
class JiraBase {
  const JiraBase(this.jql, {this.openOnly = false, this.peopleField = 'assignee'});

  /// `ORDER BY`가 붙어 있을 수 있다 (즐겨찾기 필터·저장한 보기).
  final String jql;

  /// 상태 칩이 없을 때 `statusCategory != Done`을 붙인다 (내 이슈 목록).
  final bool openOnly;

  /// 사람 칩이 거르는 필드: 내 담당 목록은 보고자, 그 밖은 담당자.
  final String peopleField;

  static const assigned = JiraBase('assignee = currentUser()', openOnly: true, peopleField: 'reporter');
  static const reported = JiraBase('reporter = currentUser()', openOnly: true);
  static const watching = JiraBase('watcher = currentUser()', openOnly: true);
}

final _orderBy = RegExp(r'\s+ORDER\s+BY\s+.*$', caseSensitive: false, dotAll: true);

/// JQL 문자열 값: 따옴표로 감싸고 `\`·`"`를 이스케이프한다.
String jqlString(String s) => '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';

String _in(String field, Iterable<String> values) => '$field in (${values.map(jqlString).join(', ')})';

/// JQL `statusCategory` 이름.
String _categoryName(JiraStatusCategory c) => switch (c) {
  JiraStatusCategory.todo => 'To Do',
  JiraStatusCategory.inProgress => 'In Progress',
  JiraStatusCategory.done => 'Done',
};

/// 기본 조건과 칩을 AND로 묶은 JQL. 기본 조건의 정렬이 없으면 `ORDER BY updated DESC`.
String buildJql(JiraBase base, JiraChips chips) {
  final order = _orderBy.firstMatch(base.jql)?.group(0)?.trim() ?? 'ORDER BY updated DESC';
  final core = base.jql.replaceFirst(_orderBy, '').trim();
  final extra = <String>[
    if (base.openOnly && !chips.hasStatus) 'statusCategory != Done',
    if (chips.projects.isNotEmpty) _in('project', chips.projects),
    if (chips.hasStatus) _status(chips),
    if (chips.issueTypes.isNotEmpty) _in('issuetype', chips.issueTypes),
    if (chips.priorities.isNotEmpty) _in('priority', chips.priorities),
    if (chips.people.isNotEmpty)
      '${base.peopleField} in (${chips.people.map((id) => id == JiraChips.meId ? 'currentUser()' : jqlString(id)).join(', ')})',
    ?chips.updated.clause,
    if (chips.text.trim() case final t when t.isNotEmpty)
      issueKeyPattern.hasMatch(t.toUpperCase()) ? 'key = ${t.toUpperCase()}' : 'summary ~ ${jqlString(t)}',
  ];
  final parts = [
    if (core.isNotEmpty) extra.isEmpty ? core : _wrap(core),
    ...extra,
  ];
  return '${parts.join(' AND ')} $order'.trim();
}

/// `OR`이 든 필터 JQL이 칩과 섞이지 않게 괄호로 싼다. 단순한 조건은 그대로.
String _wrap(String jql) => RegExp(r'\bOR\b', caseSensitive: false).hasMatch(jql) ? '($jql)' : jql;

String _status(JiraChips c) {
  final cats = c.categories.isEmpty ? null : 'statusCategory in (${c.categories.map((x) => jqlString(_categoryName(x))).join(', ')})';
  final names = c.statuses.isEmpty ? null : _in('status', c.statuses);
  if (cats != null && names != null) return '($cats OR $names)';
  return cats ?? names!;
}

/// pitwall에 저장한 보기 (`app_settings.json` `jira_views`, 최대 30). Jira에는 쓰지 않는다.
class JiraSavedView {
  const JiraSavedView({required this.siteId, required this.name, required this.jql});
  final String siteId;
  final String name;
  final String jql;

  static const max = 30;

  Map<String, Object?> toJson() => {'site_id': siteId, 'name': name, 'jql': jql};

  static List<JiraSavedView> parseList(Object? json) => [
    for (final e in (json is List ? json : const []))
      if (e is Map && e['site_id'] is String && e['name'] is String && e['jql'] is String)
        JiraSavedView(siteId: e['site_id'] as String, name: e['name'] as String, jql: e['jql'] as String),
  ].take(max).toList();

  @override
  bool operator ==(Object other) => other is JiraSavedView && other.siteId == siteId && other.name == name && other.jql == jql;

  @override
  int get hashCode => Object.hash(siteId, name, jql);
}
