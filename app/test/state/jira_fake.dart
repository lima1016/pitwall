// 작업 공간 테스트용 가짜 서버. 요청을 세고, 검색은 미리 넣은 응답이나 보류(Completer)로 답한다.

import 'dart:async';

import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/jira_types.dart';

JiraIssueRow row(String key, {String summary = '', JiraStatusCategory cat = JiraStatusCategory.inProgress, String status = 'In Progress', DateTime? due}) =>
    JiraIssueRow(
      key: key,
      summary: summary.isEmpty ? '$key 제목' : summary,
      status: JiraStatus(name: status, category: cat),
      priority: const JiraNamed(id: '2', name: 'High'),
      issueType: const JiraNamed(id: '1', name: 'Bug'),
      assignee: const JiraUser(id: 'me', name: '나'),
      reporter: const JiraUser(id: 'kim', name: '김OO'),
      updated: DateTime.now().subtract(const Duration(minutes: 5)),
      due: due,
    );

JiraIssueDetail detailOf(String key, {List<JiraComment> comments = const []}) => JiraIssueDetail(
  row: row(key),
  description: '$key 설명',
  comments: comments,
  commentTotal: comments.length,
);

const site1 = JiraSite(siteId: 's1', label: 'acme', cloud: true, baseUrl: 'https://acme.atlassian.net', me: JiraUser(id: 'me', name: '나'));

class FakeWorkspaceApi implements JiraWorkspaceApi {
  FakeWorkspaceApi({List<JiraSite>? sites}) : sites = sites ?? [site1];

  final List<JiraSite> sites;

  /// 요청 이름 기록 (`search`, `issue:PW-1`, `comment:PW-1` …).
  final calls = <String>[];
  final searches = <(String jql, String? token)>[];

  /// 검색 응답을 만든다. 없으면 [rows] 한 페이지.
  JiraSearchPage Function(String jql, String? token)? onSearch;
  List<JiraIssueRow> rows = [row('PW-1'), row('PW-2')];

  /// 있으면 검색이 이것을 기다린다 (차례로 하나씩 쓴다).
  final pending = <Completer<JiraSearchPage>>[];
  JiraFields fields = const JiraFields(projects: [JiraProject(key: 'PW', name: 'pitwall')]);
  List<JiraFilter> filters = const [JiraFilter(id: '100', name: '리뷰 대기', jql: 'status = Review ORDER BY created DESC')];
  JiraCounts counts = const JiraCounts(assigned: 12, reported: 5);
  Map<String, JiraIssueDetail> details = {};
  List<JiraTransition> transitions = const [
    JiraTransition(id: '31', name: '완료로', to: JiraStatus(name: 'Done', category: JiraStatusCategory.done)),
  ];
  Object? transitionError;
  Object? commentError;
  Object? searchError;
  List<JiraUser> users = const [JiraUser(id: 'acc:1', name: 'Kim')];
  final commentBodies = <List<JiraCommentPart>>[];

  int count(String prefix) => calls.where((c) => c.startsWith(prefix)).length;

  @override
  Future<List<JiraSite>> jiraSites() async {
    calls.add('sites');
    return sites;
  }

  @override
  Future<JiraFields> jiraFields(String site, {bool refresh = false}) async {
    calls.add('fields');
    return fields;
  }

  @override
  Future<List<JiraFilter>> jiraFilters(String site) async {
    calls.add('filters');
    return filters;
  }

  @override
  Future<JiraCounts> jiraCounts(String site) async {
    calls.add('counts');
    return counts;
  }

  @override
  Future<JiraSearchPage> jiraSearch(String site, String jql, {String? pageToken, int? max}) async {
    calls.add('search');
    searches.add((jql, pageToken));
    if (pending.isNotEmpty) return pending.removeAt(0).future;
    if (searchError case final e?) throw e;
    return onSearch?.call(jql, pageToken) ?? JiraSearchPage(issues: rows, total: rows.length);
  }

  @override
  Future<List<JiraIssueRow>> jiraMentions(String site) async {
    calls.add('mentions');
    return [row('PW-9')];
  }

  @override
  Future<JiraIssueDetail> jiraIssue(String site, String key) async {
    calls.add('issue:$key');
    return details[key] ?? detailOf(key);
  }

  @override
  Future<List<JiraTransition>> jiraTransitions(String site, String key) async {
    calls.add('transitions:$key');
    return transitions;
  }

  @override
  Future<void> jiraTransition(String site, String key, String transitionId) async {
    calls.add('transition:$key:$transitionId');
    if (transitionError case final e?) throw e;
  }

  @override
  Future<String> jiraComment(String site, String key, List<JiraCommentPart> parts) async {
    calls.add('comment:$key');
    commentBodies.add(parts);
    if (commentError case final e?) throw e;
    return '1001';
  }

  @override
  Future<List<JiraUser>> jiraUsers(String site, String issue, String q) async {
    calls.add('users:$q');
    return users;
  }
}

const needsScreen = ApiException(422, 'needs_screen');
const unknownResult = ApiException(504, 'unknown_result');
