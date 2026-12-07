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

  /// 상태 조건(범주·이름)이 [o]와 같다.
  bool sameStatus(JiraChips o) => _same(categories, o.categories) && _same(statuses, o.statuses);

  static bool _same<T>(Set<T> a, Set<T> b) => a.length == b.length && a.containsAll(b);

  /// 상태 조건만 [o]의 것으로 바꾼다.
  JiraChips withStatusOf(JiraChips o) => copyWith(categories: o.categories, statuses: o.statuses);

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
  const JiraBase(this.jql, {this.startChips = JiraChips.none, this.peopleField = 'assignee'});

  /// `ORDER BY`가 붙어 있을 수 있다 (즐겨찾기 필터·저장한 보기).
  final String jql;

  /// 이 목록을 고르면 켜지는 칩. 내 이슈 목록은 할 일·진행 중 (완료는 사용자가 체크하면 보인다).
  final JiraChips startChips;

  static const _open = JiraChips(categories: {JiraStatusCategory.todo, JiraStatusCategory.inProgress});

  /// 사람 칩이 거르는 필드: 내 담당 목록은 보고자, 그 밖은 담당자.
  final String peopleField;

  static const assigned = JiraBase('assignee = currentUser()', startChips: _open, peopleField: 'reporter');
  static const reported = JiraBase('reporter = currentUser()', startChips: _open);
  static const watching = JiraBase('watcher = currentUser()', startChips: _open);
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

// ---- 빠른 보기 칩·멈춤 조건 (M6.5-J3, spec 2026-12-02-jira-easy §4·§5) ----

/// 빠른 보기 칩. 켠 칩의 JQL 조각이 목록 JQL에 AND로 붙는다. 순서는 화면 순서이자 JQL 순서.
enum JiraQuick {
  overdue('duedate < now() AND statusCategory != Done'),
  stale('statusCategory = "In Progress" AND updated < -14d'),
  sprint('sprint in openSprints()'),

  /// 멈춤 조건은 사이트마다 다르다 ([stalledClause]).
  stalled(null),
  unassigned('assignee is EMPTY'),
  recent('issuekey in issueHistory()');

  const JiraQuick(this._clause);
  final String? _clause;

  /// 이 칩의 JQL 조각. 멈춘 이슈 칩은 [stalled]를 쓰고, 없으면 null(칩을 쓸 수 없다).
  String? clause({String? stalled}) => this == JiraQuick.stalled ? stalled : _clause;
}

final _flagField = RegExp(r'^customfield_(\d+)$');
final _numericId = RegExp(r'^\d+$');

/// 멈춤 조건: 플래그 필드(`customfield_N` → `cf[N] is not EMPTY`) OR 고른 상태(`status in (id, …)`).
/// 둘 다 없으면 null. 둘이면 다른 조건과 AND로 묶일 수 있게 괄호로 싼다. 숫자가 아닌 id는 버린다.
String? stalledClause(String? flagFieldId, Iterable<String> statusIds) {
  final flag = _flagField.firstMatch(flagFieldId ?? '')?.group(1);
  final ids = [
    for (final id in statusIds)
      if (_numericId.hasMatch(id)) id,
  ];
  final parts = [
    if (flag != null) 'cf[$flag] is not EMPTY',
    if (ids.isNotEmpty) 'status in (${ids.join(', ')})',
  ];
  return switch (parts) {
    [] => null,
    [final one] => one,
    _ => '(${parts.join(' OR ')})',
  };
}

/// 켠 빠른 보기 칩을 [jql]에 AND로 붙인다. 정렬은 맨 뒤에 그대로 둔다.
String withQuick(String jql, Set<JiraQuick> quick, {String? stalled}) {
  final frags = [
    for (final q in JiraQuick.values)
      if (quick.contains(q)) ?q.clause(stalled: stalled),
  ];
  if (frags.isEmpty) return jql;
  final m = RegExp(r'(^|\s+)ORDER\s+BY\s+.*$', caseSensitive: false, dotAll: true).firstMatch(jql);
  final order = m?.group(0)?.trim();
  final core = (m == null ? jql : jql.substring(0, m.start)).trim();
  final parts = [if (core.isNotEmpty) _wrap(core), ...frags];
  return [parts.join(' AND '), ?order].join(' ');
}

/// 에픽 하나와 그 에픽에 든 줄 번호 (받은 페이지 안).
class JiraEpicGroup {
  const JiraEpicGroup(this.epic, this.rows);

  /// null이면 "에픽 없음".
  final JiraParent? epic;
  final List<int> rows;
}

/// 받은 줄을 에픽(`parent`)으로 묶는다 (J3, spec 2026-12-02-jira-easy §4). 요청 없음.
/// 에픽은 처음 나온 순서, 줄은 받은 순서. 에픽 없는 줄은 맨 뒤 한 묶음.
List<JiraEpicGroup> groupByEpic(List<JiraIssueRow> rows) {
  final byKey = <String, (JiraParent, List<int>)>{};
  final none = <int>[];
  for (var i = 0; i < rows.length; i++) {
    final p = rows[i].parent;
    if (p == null) {
      none.add(i);
    } else {
      (byKey[p.key] ??= (p, <int>[])).$2.add(i);
    }
  }
  return [
    for (final (p, idx) in byKey.values) JiraEpicGroup(p, idx),
    if (none.isNotEmpty) JiraEpicGroup(null, none),
  ];
}

/// 팀 현황 숫자 칸 → 목록 조건 (J3). 멈춤은 사이트의 멈춤 조건([stalled]). 쓸 수 없는 칸은 null.
String? teamTileCondition(String id, {String? stalled}) => switch (id) {
  'stalled' => stalled,
  'overdue' => JiraQuick.overdue.clause(),
  'unassigned' => 'assignee is EMPTY AND statusCategory != Done',
  'stale' => JiraQuick.stale.clause(),
  _ => null,
};

/// 팀원 → 목록 조건. id는 따옴표로 싸고 이스케이프한다.
String teamPersonCondition(String userId) => 'assignee = ${jqlString(userId)}';

/// 범위 JQL에 조건을 AND로 붙인다 (팀 현황 → 목록). 범위는 괄호로 싼다. 조건이 없으면 범위 그대로.
String andJql(String scope, String? condition) {
  final c = condition?.trim() ?? '';
  if (c.isEmpty) return scope;
  return '($scope) AND $c';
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
