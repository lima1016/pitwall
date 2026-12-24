// REST + WebSocket 클라이언트 (DESIGN.md 6장, 7.1).
// - 항상 127.0.0.1에만 접속한다. Host는 dart:io가 URI에서 `127.0.0.1:<port>`로 만든다.
// - Origin은 붙이지 않는다 (서버는 Origin 없는 비브라우저 클라이언트를 토큰만으로 검사한다).
// - 토큰은 REST와 /ws 모두 `Authorization: Bearer`. 하위 프로토콜에 싣지 않는다.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder, Uint8List;

import '../diag/diag_recorder.dart';
import 'accounts_types.dart';
import 'diff_types.dart';
import 'ship_types.dart';
import 'file_types.dart';
import 'hooks_types.dart';
import 'jira_types.dart';
import 'launch_types.dart';
import 'maintenance.dart';
import 'pr_types.dart';
import 'project_types.dart';
import 'restore_types.dart';
import 'runtime.dart';
import 'team_types.dart';
import 'types.dart';

const loopbackHost = '127.0.0.1';

/// loopback 클라이언트의 프록시 선택. 환경 변수(HTTP_PROXY 등)를 무시하고 항상 직접 붙는다.
/// 기본값(`findProxyFromEnvironment`)이면 토큰이 실린 요청이 프록시로 샐 수 있다 (DESIGN.md 7.1).
String loopbackFindProxy(Uri _) => 'DIRECT';

/// 127.0.0.1 전용 [HttpClient]. REST와 `/ws`가 같이 쓴다.
HttpClient loopbackHttpClient(int port) => HttpClient()
  ..connectionTimeout = const Duration(seconds: 3)
  ..findProxy = loopbackFindProxy
  ..connectionFactory = (uri, proxyHost, proxyPort) {
    if (uri.host != loopbackHost || uri.port != port || proxyHost != null || proxyPort != null) {
      throw const HttpException('loopback_only');
    }
    return Socket.startConnect(InternetAddress.loopbackIPv4, port);
  };

/// HTTP 오류. 서버 오류 본문 `{ error }`의 문구만 담는다 (예: git 오류). 토큰은 담기지 않는다.
class ApiException implements Exception {
  const ApiException(this.statusCode, [this.serverMessage, this.body]);
  final int statusCode;
  final String? serverMessage;

  /// 오류 응답 JSON 전체 (예: 합치기 충돌의 `conflicts`). 없으면 null.
  final Object? body;

  bool get isAuth => statusCode == HttpStatus.unauthorized || statusCode == HttpStatus.forbidden;

  @override
  String toString() => serverMessage ?? 'HTTP $statusCode';
}

/// worktree 정리 응답이 "그 프로젝트의 worktree가 아님"(400): 다른 곳에서 이미 지웠다.
bool isWorktreeGone(Object e) =>
    e is ApiException && e.statusCode == 400 && e.serverMessage == 'not a worktree of this project';

/// worktree 정리 응답이 "잠긴 worktree"(409 `locked`): 다른 도구(예: Claude Code 하위 에이전트) 것이다.
bool isWorktreeLocked(Object e) => e is ApiException && e.statusCode == 409 && e.serverMessage == 'locked';

/// worktree 정리 응답이 "git이 무시하는 파일 있음"(409 `ignored`)이면 그 경로들, 아니면 null.
List<String>? ignoredFiles(Object e) => _conflictPaths(e, 'ignored');

/// worktree 정리 응답이 "링크·정션 있음"(409 `links`)이면 그 경로들, 아니면 null.
List<String>? linkPaths(Object e) => _conflictPaths(e, 'links');

/// worktree 정리 409의 커밋 안 된 변경(`git status --porcelain` 줄). 아니면 null.
List<String>? changedLines(Object e) => _conflictPaths(e, 'changes');

List<String>? _conflictPaths(Object e, String key) {
  if (e is! ApiException || e.statusCode != 409) return null;
  final body = e.body;
  final list = body is Map ? body[key] : null;
  if (list is! List) return null;
  final files = [
    for (final f in list)
      if (f is String && f.isNotEmpty) f,
  ];
  return files.isEmpty ? null : files;
}

/// `/ws` ping 간격. 서버(tungstenite)는 ping에 pong을 자동으로 답한다.
const wsPingInterval = Duration(seconds: 15);

class PitwallApi implements AccountsApi, JiraApi, JiraWorkspaceApi {
  PitwallApi(this._runtime) : _http = loopbackHttpClient(_runtime.port);

  final RuntimeInfo _runtime;
  final HttpClient _http;

  int get port => _runtime.port;

  String get _bearer => 'Bearer ${_runtime.token}';

  // 로컬 서버는 3xx를 쓰지 않는다. 헤더와 본문에 같은 시간 예산을 적용한다.
  Future<(int, String)> _receive(HttpClientRequest req, Duration timeout) async {
    final (status, bytes) = await _receiveBytes(req, timeout);
    return (status, utf8.decode(bytes));
  }

  Future<(int, Uint8List)> _receiveBytes(HttpClientRequest req, Duration timeout) async {
    final clock = Stopwatch()..start();
    final res = await req.close().timeout(timeout, onTimeout: () {
      req.abort();
      throw TimeoutException('response_timeout');
    });
    final limit = res.statusCode >= 300 ? 1024 * 1024 : 32 * 1024 * 1024;
    final chunks = StreamIterator(res);
    final body = BytesBuilder(copy: false);
    try {
      while (true) {
        final left = timeout - clock.elapsed;
        if (left <= Duration.zero) throw TimeoutException('body_timeout');
        if (!await chunks.moveNext().timeout(left)) break;
        if (body.length + chunks.current.length > limit) throw const HttpException('response_too_large');
        body.add(chunks.current);
      }
    } finally {
      unawaited(chunks.cancel());
    }
    return (res.statusCode, body.takeBytes());
  }

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri(scheme: 'http', host: loopbackHost, port: _runtime.port, path: path, queryParameters: query);

  Future<Object?> _getJson(String path) async {
    final req = await _http.getUrl(_uri(path));
    req.followRedirects = false;
    req.headers.set(HttpHeaders.authorizationHeader, _bearer);
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final (status, body) = await _receive(req, const Duration(seconds: 10));
    if (status != HttpStatus.ok) throw ApiException(status, _errorMessage(body));
    try {
      return _decode(body);
    } on FormatException {
      return null;
    }
  }

  Future<List<ProjectSummary>> projects() async => parseProjects(await _getJson('/api/projects'));

  Future<List<Session>> sessions() async => parseSessions(await _getJson('/api/sessions'));

  /// 본문 없는 성공(204 등)을 기대하는 쓰기 요청. 실패면 [ApiException].
  Future<void> _write(
    String method,
    String path, [
    Map<String, Object?>? body,
    Duration timeout = const Duration(seconds: 15),
  ]) => _send(method, path, body, timeout);

  /// 쓰기 요청. 성공이면 응답 JSON(없거나 깨졌으면 null), 실패면 [ApiException].
  /// 새 worktree 만들기는 git을 돌려 오래 걸릴 수 있어 [timeout]을 따로 받는다.
  Future<Object?> _send(
    String method,
    String path, [
    Map<String, Object?>? body,
    Duration timeout = const Duration(seconds: 15),
  ]) async {
    final req = await _http.openUrl(method, _uri(path));
    req.followRedirects = false;
    req.headers.set(HttpHeaders.authorizationHeader, _bearer);
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
    }
    final (status, text) = await _receive(req, timeout);
    if (status >= 200 && status < 300) {
      if (text.isEmpty) return null;
      try {
        return _decode(text);
      } on FormatException {
        return null;
      }
    }
    throw ApiException(status, _errorMessage(text), _errorBody(text));
  }

  /// 응답 JSON 풀기. 진단 기록 중이면 걸린 시간을 센다(멈춤 원인).
  static Object? _decode(String text) => diag.measure(DiagWork.http, () => jsonDecode(text), bytes: text.length);

  /// 오류 본문 `{ error }`의 문구. JSON이 아니면 null (상태 코드만 쓴다).
  static String? _errorMessage(String text) {
    try {
      final json = jsonDecode(text);
      if (json is Map && json['error'] is String) return json['error'] as String;
    } on FormatException {
      // 본문이 JSON이 아니다.
    }
    return null;
  }

  /// 오류 본문 JSON 전체(예: 내보내기의 `detail`). JSON이 아니면 null.
  static Object? _errorBody(String text) {
    try {
      return jsonDecode(text);
    } on FormatException {
      return null;
    }
  }

  static String _seg(String id) => Uri.encodeComponent(id);

  /// 보드의 [허용] / [거부]. 사용자가 누른 버튼에서만 부른다 (DESIGN.md 4.4, CLAUDE.md).
  /// `id`에는 현재 id 또는 owned tag를 쓸 수 있다. 없거나 이미 정리된 요청이면 404.
  Future<void> answerPermission(String id, String requestId, Decision decision, {String? message}) =>
      _write('POST', '/api/sessions/${_seg(id)}/permission', {
        'request_id': requestId,
        'decision': decision.wire,
        if (decision == Decision.deny && message != null && message.isNotEmpty) 'message': message,
      });

  /// 서버를 끈다(202, DESIGN.md 7.2). 이 API가 없는 옛 서버는 404.
  Future<void> shutdown() => _write('POST', '/api/shutdown', null, const Duration(seconds: 2));

  /// owned 세션 중지. 끝난 세션은 400.
  Future<void> stopSession(String id) => _write('POST', '/api/sessions/${_seg(id)}/stop');

  /// 세션 이름(탭 이름 바꾸기). null이나 빈 문자열이면 자동 이름으로. 바뀐 세션은 `session.updated`로도 온다.
  Future<void> renameSession(String id, String? name) =>
      _write('PATCH', '/api/sessions/${_seg(id)}', {'name': name});

  /// 세션을 그 프로젝트의 그룹으로 옮긴다(null이면 "그룹 없음"). 이름은 그대로.
  Future<void> setSessionGroup(String id, String? group) =>
      _write('PATCH', '/api/sessions/${_seg(id)}', {'group': group});

  /// 세션 그룹 만들기. 만든 그룹을 돌려준다(응답이 이상하면 [ApiException]).
  Future<SessionGroup> createGroup(String projectId, String name) async {
    final group = SessionGroup.fromJson(await _send('POST', '/api/projects/${_seg(projectId)}/groups', {'name': name}));
    if (group == null) throw const ApiException(500, null);
    return group;
  }

  Future<void> renameGroup(String projectId, String groupId, String name) =>
      _write('PATCH', '/api/projects/${_seg(projectId)}/groups/${_seg(groupId)}', {'name': name});

  /// 그룹을 목록의 [position] 자리(옮긴 뒤 기준, 0부터)로 옮긴다 (8.1 "세션 그룹" 그룹 순서).
  Future<void> moveGroup(String projectId, String groupId, int position) =>
      _write('PATCH', '/api/projects/${_seg(projectId)}/groups/${_seg(groupId)}', {'position': position});

  /// 그룹 풀기. 세션은 서버가 "그룹 없음"으로 돌리고 `session.upserted`로 알린다.
  Future<void> deleteGroup(String projectId, String groupId) =>
      _write('DELETE', '/api/projects/${_seg(projectId)}/groups/${_seg(groupId)}');

  /// 끝난 세션을 보드에서 지운다. 204 뒤 서버가 `session.removed`를 보낸다. 살아 있으면 400.
  Future<void> dismissSession(String id) => _write('DELETE', '/api/sessions/${_seg(id)}');

  // ---- M5.3 사이드바·새 세션. 모두 사용자가 누른 버튼에서만 부른다. ----

  /// 프로젝트 추가 후보 (홈 아래 git 저장소, 등록된 것 제외).
  Future<List<DiscoverCandidate>> discover() async => parseDiscover(await _getJson('/api/discover'));

  /// 프로젝트 등록. 응답(201 + Project)은 쓰지 않고 목록을 다시 받는다.
  Future<void> addProject(String path) => _write('POST', '/api/projects', {'path': path});

  /// 프로젝트 등록 해제. 파일은 건드리지 않는다.
  Future<void> removeProject(String id) => _write('DELETE', '/api/projects/${_seg(id)}');

  /// 새 세션 응답을 기다리는 시간. claude 첫 실행에만 58초 걸린 PC가 있다(2026-12-23 진단). 그동안 탭 자리에 "시작 중"이 보인다.
  static const launchTimeout = Duration(minutes: 3);

  /// 새 owned 세션. 응답은 201 + Session. 못 읽으면 [FormatException].
  Future<Session> createSession(CreateSessionRequest req) async => (await createSessionResult(req)).session;

  /// [createSession]과 같고, 새 worktree에 `.worktreeinclude`로 복사하지 못한 항목 수(DESIGN.md 4.6)도 준다.
  Future<({Session session, int includeSkipped})> createSessionResult(CreateSessionRequest req) async {
    final recording = diag.current;
    final json = await _send('POST', '/api/sessions', req.toJson(), launchTimeout);
    if (recording != null && identical(recording, diag.current) && json is Map) {
      for (final e in parseLaunchMs(json['launch_ms']).entries) {
        recording.timeline.stage('launch.${e.key}', e.value * 1000);
      }
    }
    final session = Session.fromJson(json) ?? (throw const FormatException('session'));
    return (session: session, includeSkipped: _includeSkipped(json));
  }

  static int _includeSkipped(Object? json) => switch (json) {
    {'include_skipped': final int n} when n > 0 => n,
    _ => 0,
  };

  // ---- 팀 (DESIGN.md 4.9, 6.1 "팀"). 모두 사용자가 누른 버튼에서만 부른다. 오류 코드는 [ApiException.serverMessage]
  // (`invalid_name`·`duplicate_name`·`too_many`·`in_other_team`·`ended`·`not_in_team`·`invalid_text`·`team_paused`, 팀으로 세션 띄우기(`createSession`의 `team`)는 400 `unknown_team`). ----

  /// 팀 만들기. 응답은 201 + Team. 못 읽으면 [FormatException].
  Future<Team> createTeam(String projectId, String name, {Agent agent = Agent.claude}) async {
    final json = await _send('POST', '/api/projects/${_seg(projectId)}/teams', {
      'name': name,
      if (agent != Agent.claude) 'agent': agent.wire,
    });
    return Team.fromJson(json) ?? (throw const FormatException('team'));
  }

  Future<Team> renameTeam(String teamId, String name) async {
    final json = await _send('PATCH', '/api/teams/${_seg(teamId)}', {'name': name});
    return Team.fromJson(json) ?? (throw const FormatException('team'));
  }

  /// 팀 지우기. 세션은 그대로.
  Future<void> deleteTeam(String teamId) => _write('DELETE', '/api/teams/${_seg(teamId)}');

  /// 기존 owned 세션(id 또는 tag)을 팀에 넣는다. 응답은 200 + Session. 못 읽으면 [FormatException].
  Future<Session> addMember(String teamId, String sessionId) async {
    final json = await _send('PUT', '/api/teams/${_seg(teamId)}/members/${_seg(sessionId)}');
    return Session.fromJson(json) ?? (throw const FormatException('session'));
  }

  Future<void> removeMember(String teamId, String sessionId) =>
      _write('DELETE', '/api/teams/${_seg(teamId)}/members/${_seg(sessionId)}');

  /// 팀 메시지 최근 300개. 팀 화면을 처음 열 때 한 번 읽는다.
  Future<List<TeamMessage>> teamMessages(String teamId) async =>
      parseTeamMessages(await _getJson('/api/teams/${_seg(teamId)}/messages'));

  Future<List<QueueEntry>> teamQueue(String id) async => parseQueue(await _getJson('/api/teams/${_seg(id)}/queue'));
  Future<void> cancelTeam(String id, QueueEntry item) =>
      _write('DELETE', '/api/teams/${_seg(id)}/queue/${item.id}/${_seg(item.session)}');
  Future<Team> setDuty(String id, String tag, String duty) async {
    final json = await _send('PATCH', '/api/teams/${_seg(id)}/members/${_seg(tag)}', {'duty': duty});
    return Team.fromJson(json) ?? (throw const FormatException('team'));
  }

  /// 팀원 그림 바꾸기.
  Future<Team> setMemberFace(String teamId, String sessionId, int face) async {
    final json = await _send('PATCH', '/api/teams/${_seg(teamId)}/members/${_seg(sessionId)}', {'face': face});
    return Team.fromJson(json) ?? (throw const FormatException('team'));
  }

  /// 계획 [시작]. 새 팀원은 서버가 뒤에서 띄운다. 응답은 Team. 오류: `no_plan`·`team_paused`.
  Future<Team> startPlan(String teamId, {ClaudePermission? permission}) async {
    final json = await _send('POST', '/api/teams/${_seg(teamId)}/plan/start', {
      if (permission != null && permission != ClaudePermission.claude) 'claude_permission': permission.wire,
    });
    return Team.fromJson(json) ?? (throw const FormatException('team'));
  }

  /// 계획 취소 (204). 오류: `no_plan`.
  Future<void> cancelPlan(String teamId) => _write('POST', '/api/teams/${_seg(teamId)}/plan/cancel');

  /// 리더·팀원의 질문(`ask`)에 답한다. 응답은 201 + TeamMessage. 오류: `already_answered`·`invalid_text`·`team_paused`.
  Future<TeamMessage> answerAsk(String teamId, int messageId, String text) async {
    final json = await _send('POST', '/api/teams/${_seg(teamId)}/asks/$messageId', {'text': text});
    return TeamMessage.fromJson(json) ?? (throw const FormatException('team message'));
  }

  /// 사용자가 팀에 보낸다. [to]는 세션(id·tag·이름) 목록, null이면 전체(`"all"`), 빈 목록이면 채널에만. 응답은 201 + TeamMessage.
  Future<TeamMessage> sendTeamMessage(String teamId, List<String>? to, String text) async {
    final json = await _send('POST', '/api/teams/${_seg(teamId)}/messages', {'to': to ?? 'all', 'text': text});
    return TeamMessage.fromJson(json) ?? (throw const FormatException('team message'));
  }

  /// 멈춘 팀 이어가기.
  Future<void> resumeTeam(String teamId) => _write('POST', '/api/teams/${_seg(teamId)}/resume');

  // ---- M6.3 세션 복원 (DESIGN.md 6.1). 목록은 연결할 때, 나머지는 사용자가 누른 버튼에서만 부른다. ----

  /// 이어서 할 수 있는 세션 목록.
  Future<List<Resumable>> resumable() async => parseResumable(await _getJson('/api/sessions/resumable'));

  /// 같은 폴더에서 `claude --resume <id>`를 owned로 띄운다. 응답은 201 + Session. 못 읽으면 [FormatException].
  Future<Session> resumeSession(String sessionId) async {
    final json = await _send('POST', '/api/sessions/resumable/${_seg(sessionId)}/resume', null, launchTimeout);
    return Session.fromJson(json) ?? (throw const FormatException('session'));
  }

  /// 목록과 `sessions.json`에서만 지운다. git·폴더는 그대로. 없으면 404.
  Future<void> forgetResumable(String sessionId) => _write('DELETE', '/api/sessions/resumable/${_seg(sessionId)}');

  /// 세션 기록 (M6.3-2). [projectId]가 없으면 등록된 모든 프로젝트, [path]가 있으면 그 worktree 안만.
  Future<List<HistoryEntry>> history({String? projectId, String? path}) async => parseHistory(
    await _json('GET', '/api/history', null, {'project_id': ?projectId, 'path': ?path}),
  );

  /// 기록의 대화를 그 폴더에서 `claude --resume <id>`로 owned로 띄운다. 201 + Session.
  Future<Session> resumeHistory(String sessionId, String cwd) async {
    final json = await _json('POST', '/api/history/${_seg(sessionId)}/resume', {'cwd': cwd}, null, launchTimeout);
    return Session.fromJson(json) ?? (throw const FormatException('session'));
  }

  /// `GET /api/projects/:id/git` 본문 그대로 (git 실패는 422 [ApiException]).
  /// 세션 브랜치의 PR·CI (M6.5-3). 없으면 null. [refresh]면 서버 1분 캐시를 건너뛴다.
  Future<PrChip?> sessionPr(String id, {bool refresh = false}) async {
    final json = await _json('GET', '/api/sessions/${_seg(id)}/pr', null, refresh ? {'refresh': '1'} : null, const Duration(seconds: 15));
    return PrChip.parse(json is Map ? json['pr'] : null);
  }

  Future<Object?> gitSummary(String projectId) => _getJson('/api/projects/${_seg(projectId)}/git');

  /// `/ws` 연결. 거절(401/403)이면 [WebSocketException], 서버가 없으면 [SocketException].
  /// [wsPingInterval]마다 ping을 보내 그 안에 pong이 없으면 끊는다(멈춘 서버를 알아채고 다시 연결한다).
  Future<WebSocket> openSocket() => WebSocket.connect(
    Uri(scheme: 'ws', host: loopbackHost, port: _runtime.port, path: '/ws').toString(),
    headers: {HttpHeaders.authorizationHeader: _bearer},
    customClient: _http,
  ).timeout(const Duration(seconds: 10)).then((ws) => ws..pingInterval = wsPingInterval);

  void close() => _http.close(force: true);

  /// `GET /api/health` (DESIGN.md 6.1, 7.2). 본문이 틀리면 [FormatException].
  Future<ServerHealth> health() async {
    final json = await _getJson('/api/health');
    final pid = json is Map ? json['pid'] : null;
    final version = json is Map ? json['version'] : null;
    if (pid is! int) throw const FormatException('health');
    return ServerHealth(pid: pid, version: version is String ? version : '');
  }

  // ---- 메모리/Git 패널 (M5.5, DESIGN.md 6.1) ----

  /// 서버 진단 카운터 중 약속한 숫자만 반환한다.
  Future<Map<String, int>> diagCounters() async {
    final data = await _json('GET', '/api/diag/counters', null, null, const Duration(seconds: 2));
    if (data is! Map) return {};
    const keys = [
      'codex', 'tagged', 'ignored', 'inputs', 'enqueue_us', 'dropped',
      'failed', 'writes', 'queue_us', 'write_us', 'write_errors',
    ];
    return {for (final key in keys) if (data[key] is int) key: data[key] as int};
  }

  /// JSON 본문을 주고받는 요청. 2xx가 아니면 서버 `{ error }` 문구를 담은 [ApiException].
  Future<Object?> _json(
    String method,
    String path, [
    Map<String, Object?>? body,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 15),
  ]) async {
    final current = diag.current;
    final watch = current == null ? null : (Stopwatch()..start());
    var failed = true;
    try {
      final req = await _http.openUrl(method, _uri(path, query));
      req.followRedirects = false;
      req.headers.set(HttpHeaders.authorizationHeader, _bearer);
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.add(utf8.encode(jsonEncode(body)));
      }
      final (status, text) = await _receive(req, timeout);
      Object? json;
      try {
        json = text.isEmpty ? null : _decode(text);
      } on FormatException {
        json = null;
      }
      if (status >= 200 && status < 300) {
        failed = false;
        return json;
      }
      throw ApiException(status, json is Map && json['error'] is String ? json['error'] as String : null, json);
    } finally {
      if (current != null && identical(current, diag.current) && path != '/api/diag/counters') {
        current.timeline.request(diag.elapsed.inMilliseconds, path, watch!.elapsedMilliseconds, failed);
      }
    }
  }

  /// 메모리 파일 목록과 내용.
  Future<MemoryListing> memory(String projectId) async =>
      MemoryListing.parse(await _json('GET', '/api/projects/${_seg(projectId)}/memory'));

  /// 메모리 파일 저장. `baseHash`는 편집을 시작한 내용의 해시, null이면 새 파일. 충돌이면 409 [ApiException].
  Future<MemorySaved> saveMemory(String projectId, {required String path, required String content, required String? baseHash}) async =>
      MemorySaved.parse(await _json('PUT', '/api/projects/${_seg(projectId)}/memory', {
        'path': path,
        'content': content,
        'base_hash': baseHash,
      }));

  /// git 요약. git 실패는 422 (오류 문구는 git stderr).
  Future<GitSummary> git(String projectId) async =>
      GitSummary.parse(await _json('GET', '/api/projects/${_seg(projectId)}/git'));

  // ---- 읽기 전용 파일 ----

  /// worktree `root`의 파일 목록. 그 프로젝트 worktree가 아니면 400, git 실패 422 [ApiException].
  Future<FileListing> files(String projectId, String root) async =>
      FileListing.parse(await _json('GET', '/api/projects/${_seg(projectId)}/files', null, {'root': root}));

  /// 파일 하나의 내용. 바이너리·1 MiB 초과는 `skipped`.
  Future<FileContent> fileContent(String projectId, String root, String path) async => FileContent.parse(
    await _json('GET', '/api/projects/${_seg(projectId)}/files/content', null, {'root': root, 'path': path}),
  );

  /// git을 여러 번 띄우는 읽기. git 하나에 1초가 드는 PC가 있고, 서버는 같은 폴더의 앞 읽기가 끝나기를 기다린다.
  static const _gitRead = Duration(seconds: 30);

  /// 기준 대비 바뀐 파일 (M6.2). [base] null = 자동, `HEAD` = 커밋 안 한 것만.
  Future<DiffList> diff(String projectId, String root, {String? base}) async => DiffList.parse(
    await _json('GET', '/api/projects/${_seg(projectId)}/diff', null, {'root': root, 'base': ?base}, _gitRead),
  );

  /// 파일 하나의 diff (M6.2).
  Future<FileDiff> fileDiff(String projectId, String root, String path, {String? base, String? oldPath}) async =>
      FileDiff.parse(
        await _json('GET', '/api/projects/${_seg(projectId)}/diff/file', null, {
          'root': root,
          'path': path,
          'base': ?base,
          'old_path': ?oldPath,
        }),
      );

  // ---- 내보내기 (M6.2-2): 사용자가 누를 때만 ----

  /// 브랜치·올릴 원격·앞섬·진행 중인 merge와 충돌·커밋 안 된 파일.
  Future<ShipState> ship(String projectId, String root) async =>
      ShipState.parse(await _json('GET', '/api/projects/${_seg(projectId)}/ship', null, {'root': root}, _gitRead));

  /// 고른 파일만 커밋. 실패 코드는 [ApiException.serverMessage](`not_changed`·`in_progress`·`failed` 등).
  /// commit hook을 기다리므로 길게 둔다.
  Future<void> shipCommit(String projectId, String root, List<String> paths, String message) =>
      _send('POST', '/api/projects/${_seg(projectId)}/ship/commit', {
        'root': root,
        'paths': paths,
        'message': message,
      }, const Duration(seconds: 130));

  Future<void> shipPush(String projectId, String root) =>
      _send('POST', '/api/projects/${_seg(projectId)}/ship/push', {'root': root}, const Duration(seconds: 130));

  /// 만든 PR 주소.
  Future<String?> shipPr(String projectId, String root, {required String base, required String title, bool draft = false}) async {
    final json = await _send('POST', '/api/projects/${_seg(projectId)}/ship/pr', {
      'root': root,
      'base': base,
      'title': title,
      'draft': draft,
    }, const Duration(seconds: 40));
    return json is Map && json['url'] is String ? json['url'] as String : null;
  }

  /// 그림 파일 원본(png·jpg·gif·webp·bmp). 다른 종류 415, 10 MiB 초과 413 [ApiException].
  Future<Uint8List> fileRaw(String projectId, String root, String path) async {
    final req = await _http.getUrl(
      _uri('/api/projects/${_seg(projectId)}/files/raw', {'root': root, 'path': path}),
    );
    req.followRedirects = false;
    req.headers.set(HttpHeaders.authorizationHeader, _bearer);
    final (status, bytes) = await _receiveBytes(req, const Duration(seconds: 15));
    if (status == HttpStatus.ok) return bytes;
    throw ApiException(status, _errorMessage(utf8.decode(bytes, allowMalformed: true)));
  }

  /// worktree를 지우고, 합쳐진 브랜치면 브랜치도 지운다 (DESIGN.md M6.1). 살아 있는 세션·변경이 있으면 409.
  /// 지워도 잃을 게 없는 worktree 경로와 나머지의 정리 못 하는 이유 (M6.1 "정리 가능 표시"). 읽기만 한다.
  Future<CleanableReport> cleanableWorktrees(String projectId) async =>
      parseCleanable(await _json('GET', '/api/projects/${_seg(projectId)}/worktrees/cleanable'));

  /// 보관된 브랜치를 worktree로 되살린다 (DESIGN.md 6장 `worktrees/restore`). 실패하면 [ApiException].
  /// 돌려주는 값은 `.worktreeinclude`에서 복사하지 못한 항목 수(DESIGN.md 4.6).
  Future<int> restoreWorktree(String projectId, String branch) async =>
      _includeSkipped(await _json('POST', '/api/projects/${_seg(projectId)}/worktrees/restore', {'branch': branch}));

  /// git이 무시하는 파일이 있으면 409([ignoredFiles]): 사용자가 확인하면 [ignoredOk]로 다시 보낸다.
  /// 링크·정션이 있으면 409([linkPaths]): 확인하면 [linksOk]로 다시 보내 링크만 지우고 정리한다.
  /// 커밋 안 된 변경이 있으면 409([changedLines]): 확인하면 [force]로 다시 보낸다.
  /// [deleteBranch]면 합치지 않은 브랜치도 지운다(기준 브랜치는 서버가 남긴다).
  Future<WorktreeRemoved> removeWorktree(
    String projectId,
    String path, {
    bool ignoredOk = false,
    bool linksOk = false,
    bool force = false,
    bool deleteBranch = false,
  }) async => WorktreeRemoved.parse(
    await _json('POST', '/api/projects/${_seg(projectId)}/worktrees/remove', {
      'path': path,
      if (ignoredOk) 'ignored_ok': true,
      if (linksOk) 'links_ok': true,
      if (force) 'force': true,
      if (deleteBranch) 'delete_branch': true,
    }),
  );

  // ---- M6.9 관리 패널 (DESIGN.md 9장 M6.9) ----
  // 대시보드를 열 때와 [새로고침]을 누를 때만 부른다. 재기·정리가 겹치면 409.
  // %TEMP%에 파일이 많으면 처음 재는 데 15초를 넘길 수 있어(디스크 캐시가 비어 있을 때) 디스크만 2분까지 기다린다.

  /// 디스크 항목 다섯 개. `days`는 1/3/5, 체크포인트·대화 기록 줄은 [historyDays] 1/3/5/7.
  /// 서버는 결과를 10분 둔다. [refresh]면(사용자가 [다시 재기]를 눌렀을 때) 다시 잰다.
  Future<DiskScan> diskScan(int days, {int historyDays = DiskScan.defaultHistoryDays, bool refresh = false}) async =>
      DiskScan.parse(
        await _json('GET', '/api/maintenance/disk', null, {
          'days': '$days',
          'history_days': '$historyDays',
          if (refresh) 'refresh': '1',
        }, _diskTimeout),
      );

  static const _diskTimeout = Duration(minutes: 2);

  /// 정리는 파일을 하나씩 지우고 `codex delete`에만 2분까지 쓴다. 회사 PC에서 110초 걸렸다(2026-12-23).
  /// 먼저 끊으면 서버는 계속 지우는데 화면은 실패로 보인다.
  static const cleanTimeout = Duration(minutes: 15);

  /// 고른 항목에서 기간이 지난 파일만 지운다.
  Future<CleanReport> cleanDisk(Set<DiskItemId> ids, int days, {int historyDays = DiskScan.defaultHistoryDays}) async =>
      CleanReport.parse(await _json('POST', '/api/maintenance/disk/clean', {
        'ids': [for (final id in ids) id.wire],
        'days': days,
        'history_days': historyDays,
      }, null, cleanTimeout));

  /// 서버 pid·가동 시간·세션·PTY 수.
  Future<ServerStatus> serverStatus() async => ServerStatus.parse(await _json('GET', '/api/status'));

  /// 세션 시작 시간 로그가 켜져 있는지 (개발자 칸).
  Future<bool> launchTimingLog() async => _on(await _json('GET', '/api/diag/launch-timing'));

  /// 세션 시작 시간 로그를 켜고 끈다. 서버를 다시 켜면 꺼진다.
  Future<bool> setLaunchTimingLog(bool on) async => _on(await _json('PUT', '/api/diag/launch-timing', {'on': on}));

  static bool _on(Object? json) => json is Map && json['on'] == true;

  Future<CodexUpdate> codexUpdate() async => CodexUpdate.parse(await _json('GET', '/api/codex/update'));

  Future<CodexUpdate> setCodexUpdate(bool enabled) async =>
      CodexUpdate.parse(await _json('PUT', '/api/codex/update', {'enabled': enabled}));

  Future<String> codexReadiness() async {
    final data = await _json('GET', '/api/codex/readiness', null, null);
    return data is Map && data['state'] is String ? data['state'] as String : 'unknown';
  }

  // ---- Claude Code hook 설치 (#40) ----

  /// 설치 상태. 깨진 설정이면 422, 경로를 모르면 503 [ApiException].
  Future<HookStatus> hooksStatus({Agent agent = Agent.claude}) async =>
      HookStatus.parse(await _json('GET', '/api/hooks/status', null, _agentQuery(agent))) ??
      (throw const FormatException('hooks status'));

  /// 설치하면 바뀔 내용. 쓰지 않는다.
  Future<HookPreview> hooksPreview({Agent agent = Agent.claude}) async =>
      HookPreview.parse(await _json('GET', '/api/hooks/preview', null, _agentQuery(agent))) ??
      (throw const FormatException('hooks preview'));

  /// 백업 후 병합해서 쓴다. 사용자가 미리 보기의 [추가]를 눌렀을 때만 부른다.
  Future<HookApplied> hooksInstall({Agent agent = Agent.claude}) async =>
      HookApplied.parse(await _json('POST', '/api/hooks/install', null, _agentQuery(agent))) ??
      (throw const FormatException('hooks install'));

  /// pitwall 항목만 지운다. 사용자가 확인한 [연결 해제]에서만 부른다.
  Future<HookApplied> hooksUninstall({Agent agent = Agent.claude}) async =>
      HookApplied.parse(await _json('POST', '/api/hooks/uninstall', null, _agentQuery(agent))) ??
      (throw const FormatException('hooks uninstall'));

  /// `/api/hooks/*`의 에이전트 쿼리. Claude Code면 붙이지 않는다(옛 서버와 같다).
  static Map<String, String>? _agentQuery(Agent agent) => agent == Agent.claude ? null : {'agent': agent.wire};

  // ---- 연결된 계정 (DESIGN.md M6.5, 7.3) ----
  // 서버는 외부 확인을 10초에 끊지만 동시 4개 제한으로 줄을 설 수 있어 넉넉히 기다린다.
  static const _slow = Duration(seconds: 45);

  @override
  Future<AccountsOverview> accounts() async =>
      AccountsOverview.parse(await _json('GET', '/api/accounts')) ?? (throw const FormatException('accounts'));

  @override
  Future<GithubStatus> checkGithub() async =>
      GithubStatus.parse(await _json('POST', '/api/accounts/github/check', null, null, _slow)) ?? (throw const FormatException('github'));

  @override
  Future<ConnectedAccount> addAccount({
    required AccountProvider provider,
    JiraKind? kind,
    required String baseUrl,
    String? email,
    required String token,
    String? label,
    bool allowInsecure = false,
  }) async =>
      ConnectedAccount.parse(
        await _json('POST', '/api/accounts', {
          'provider': provider.wire,
          'kind': kind?.wire,
          'base_url': baseUrl,
          'email': email,
          'token': token,
          'label': label,
          'allow_insecure': allowInsecure,
        }, null, _slow),
      ) ??
      (throw const FormatException('account'));

  @override
  Future<ConnectedAccount> checkAccount(String id, {bool ifStale = false}) async =>
      ConnectedAccount.parse(
        await _json('POST', '/api/accounts/${_seg(id)}/check', null, ifStale ? {'if_stale': '1'} : null, _slow),
      ) ??
      (throw const FormatException('account'));

  @override
  Future<ConnectedAccount> replaceToken(String id, String token) async =>
      ConnectedAccount.parse(await _json('PUT', '/api/accounts/${_seg(id)}/token', {'token': token}, null, _slow)) ??
      (throw const FormatException('account'));

  @override
  Future<void> removeAccount(String id) async => _json('DELETE', '/api/accounts/${_seg(id)}');

  // ---- Jira 알림 (DESIGN.md M6.5-J1) ----

  @override
  Future<JiraOverview> jiraNotices() async =>
      JiraOverview.parse(await _json('GET', '/api/jira/notices')) ?? (throw const FormatException('jira notices'));

  @override
  Future<void> jiraMarkRead(int seq) async => _json('POST', '/api/jira/notices/read', {'seq': seq});

  @override
  Future<void> jiraReadNotices(List<String> keys) async => _json('POST', '/api/jira/notices/read', {'keys': keys});

  @override
  Future<void> jiraHideNotices(List<String> keys) async => _json('POST', '/api/jira/notices/hide', {'keys': keys});

  // ---- Jira 작업 공간 (DESIGN.md M6.5-J2). Jira 화면이 열려 있고 사용자가 고를 때만 부른다. ----
  // 쓰기(전환·댓글)는 시간이 넘어도 다시 보내지 않는다. 부르는 쪽이 TimeoutException을 "결과 모름"으로 다룬다.

  static String _site(String site) => '/api/jira/${_seg(site)}';

  @override
  Future<List<JiraSite>> jiraSites() async => JiraSite.parseList(await _json('GET', '/api/jira/sites'));

  @override
  Future<JiraFields> jiraFields(String site, {bool refresh = false}) async =>
      JiraFields.parse(await _json('GET', '${_site(site)}/fields', null, refresh ? {'refresh': '1'} : null, _slow));

  @override
  Future<List<JiraFilter>> jiraFilters(String site) async =>
      JiraFilter.parseList(await _json('GET', '${_site(site)}/filters', null, null, _slow));

  @override
  Future<JiraCounts> jiraCounts(String site) async =>
      JiraCounts.parse(await _json('GET', '${_site(site)}/counts', null, null, _slow));

  @override
  Future<JiraSearchPage> jiraSearch(String site, String jql, {String? pageToken, int? max}) async => JiraSearchPage.parse(
    await _json('POST', '${_site(site)}/search', {
      'jql': jql,
      'page_token': ?pageToken,
      'max': ?max,
    }, null, _slow),
  );

  @override
  Future<List<JiraIssueRow>> jiraMentions(String site) async =>
      JiraIssueRow.parseList(await _json('GET', '${_site(site)}/mentions', null, null, _slow));

  @override
  Future<JiraIssueDetail> jiraIssue(String site, String key) async =>
      JiraIssueDetail.parse(await _json('GET', '${_site(site)}/issues/${_seg(key)}', null, null, _slow)) ??
      (throw const FormatException('jira issue'));

  @override
  Future<List<JiraTransition>> jiraTransitions(String site, String key) async =>
      JiraTransition.parseList(await _json('GET', '${_site(site)}/issues/${_seg(key)}/transitions', null, null, _slow));

  @override
  Future<void> jiraTransition(String site, String key, String transitionId) async =>
      _json('POST', '${_site(site)}/issues/${_seg(key)}/transitions', {'id': transitionId}, null, _slow);

  @override
  Future<String> jiraComment(String site, String key, List<JiraCommentPart> parts) async {
    final json = await _json('POST', '${_site(site)}/issues/${_seg(key)}/comments', {
      'parts': [for (final p in parts) p.toJson()],
    }, null, _slow);
    return json is Map && json['id'] is String ? json['id'] as String : '';
  }

  @override
  Future<List<JiraUser>> jiraUsers(String site, String issue, String q) async =>
      JiraUser.parseList(await _json('GET', '${_site(site)}/users', null, {'issue': issue, 'q': q}, _slow));

  @override
  Future<List<JiraBoard>> jiraBoards(String site) async =>
      JiraBoard.parseList(await _json('GET', '${_site(site)}/boards', null, null, _slow));

  @override
  Future<String?> jiraFlaggedField(String site) async {
    final json = await _json('GET', '${_site(site)}/flagged-field', null, null, _slow);
    return json is Map && json['id'] is String ? json['id'] as String : null;
  }

  @override
  Future<JiraTeam> jiraTeam(String site, int boardId, {List<String> stalledStatuses = const []}) async =>
      JiraTeam.parse(
        await _json('POST', '${_site(site)}/team', {'board_id': boardId, 'stalled_statuses': stalledStatuses}, null, _slow),
      ) ??
      (throw const FormatException('jira team'));

  @override
  Future<List<JiraUser>> jiraAssignable(String site, String key, String q) async =>
      JiraUser.parseList(await _json('GET', '${_site(site)}/issues/${_seg(key)}/assignable', null, {'q': q}, _slow));

  /// 쓰기: 한 번만 보낸다. 시간 초과면 서버가 `unknown_result`(504)를 준다.
  @override
  Future<void> jiraAssign(String site, String key, String userId) async =>
      _json('PUT', '${_site(site)}/issues/${_seg(key)}/assignee', {'id': userId}, null, _slow);

  @override
  Future<JiraNotifySettings> jiraSettings() async =>
      JiraNotifySettings.parse(await _json('GET', '/api/jira/notify-settings')) ??
      (throw const FormatException('jira settings'));

  @override
  Future<JiraNotifySettings> putJiraSettings(JiraNotifySettings s) async =>
      JiraNotifySettings.parse(await _json('PUT', '/api/jira/notify-settings', s.toJson())) ??
      (throw const FormatException('jira settings'));

  /// 리더가 팀원 권한 요청에 답하는가 (`GET|PUT /api/team-settings`, DESIGN.md 4.9).
  Future<bool> leaderApprovals() async => _leaderApprovals(await _json('GET', '/api/team-settings'));

  Future<bool> setLeaderApprovals(bool on) async =>
      _leaderApprovals(await _json('PUT', '/api/team-settings', {'leader_approvals': on}));

  static bool _leaderApprovals(Object? json) => switch (json) {
    {'leader_approvals': final bool on} => on,
    _ => throw const FormatException('team settings'),
  };

  @override
  Future<bool> hasJiraAccount() async =>
      (await accounts()).accounts.any((a) => a.provider == AccountProvider.jira);

  @override
  String toString() => 'PitwallApi(port: ${_runtime.port})';
}

/// `GET /api/health` 본문.
class ServerHealth {
  const ServerHealth({required this.pid, required this.version});
  final int pid;
  final String version;
}

/// `info`가 살아 있는 서버를 가리키면 health, 아니면 null (DESIGN.md 7.2).
/// 접속 거부·타임아웃·401/403·본문 깨짐·`runtime.json` pid와 다른 pid는 모두 "죽은 파일"이다.
Future<ServerHealth?> probeServer(RuntimeInfo info, {Duration timeout = const Duration(milliseconds: 1500)}) async {
  final api = PitwallApi(info);
  try {
    final h = await api.health().timeout(timeout);
    final expected = info.pid;
    if (expected != null && h.pid != expected) return null;
    return h;
  } catch (_) {
    return null;
  } finally {
    api.close();
  }
}
