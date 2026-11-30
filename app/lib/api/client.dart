// REST + WebSocket 클라이언트 (DESIGN.md 6장, 7.1).
// - 항상 127.0.0.1에만 접속한다. Host는 dart:io가 URI에서 `127.0.0.1:<port>`로 만든다.
// - Origin은 붙이지 않는다 (서버는 Origin 없는 비브라우저 클라이언트를 토큰만으로 검사한다).
// - 토큰은 REST와 /ws 모두 `Authorization: Bearer`. 하위 프로토콜에 싣지 않는다.

import 'dart:convert';
import 'dart:io';

import 'runtime.dart';
import 'types.dart';
import 'usage.dart';

const loopbackHost = '127.0.0.1';

/// HTTP 오류. 서버 오류 본문 `{ error }`의 문구만 담는다 (예: git 오류). 토큰은 담기지 않는다.
class ApiException implements Exception {
  const ApiException(this.statusCode, [this.serverMessage]);
  final int statusCode;
  final String? serverMessage;

  bool get isAuth => statusCode == HttpStatus.unauthorized || statusCode == HttpStatus.forbidden;

  @override
  String toString() => serverMessage ?? 'HTTP $statusCode';
}

class PitwallApi {
  PitwallApi(this._runtime) : _http = HttpClient()..connectionTimeout = const Duration(seconds: 3);

  final RuntimeInfo _runtime;
  final HttpClient _http;

  int get port => _runtime.port;

  String get _bearer => 'Bearer ${_runtime.token}';

  Uri _uri(String path) => Uri(scheme: 'http', host: loopbackHost, port: _runtime.port, path: path);

  Future<Object?> _getJson(String path) async {
    final req = await _http.getUrl(_uri(path));
    req.headers.set(HttpHeaders.authorizationHeader, _bearer);
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final res = await req.close().timeout(const Duration(seconds: 10));
    final body = await res.transform(utf8.decoder).join();
    if (res.statusCode != HttpStatus.ok) throw ApiException(res.statusCode);
    try {
      return jsonDecode(body);
    } on FormatException {
      return null;
    }
  }

  Future<List<ProjectSummary>> projects() async => parseProjects(await _getJson('/api/projects'));

  Future<List<Session>> sessions() async => parseSessions(await _getJson('/api/sessions'));

  /// 프로젝트(루트 + worktree)의 토큰 사용량과 비용 (DESIGN.md 6.1). 없는 프로젝트 404.
  Future<ProjectUsage> usage(String projectId) async =>
      ProjectUsage.fromJson(await _getJson('/api/projects/${_seg(projectId)}/usage'));

  /// 본문 없는 성공(204 등)을 기대하는 쓰기 요청. 실패면 [ApiException].
  Future<void> _write(String method, String path, [Map<String, Object?>? body]) async {
    final req = await _http.openUrl(method, _uri(path));
    req.headers.set(HttpHeaders.authorizationHeader, _bearer);
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
    }
    final res = await req.close().timeout(const Duration(seconds: 15));
    final text = await res.transform(utf8.decoder).join();
    if (res.statusCode >= 200 && res.statusCode < 300) return;
    String? message;
    try {
      final json = jsonDecode(text);
      if (json is Map && json['error'] is String) message = json['error'] as String;
    } on FormatException {
      // 본문이 JSON이 아니면 상태 코드만 쓴다.
    }
    throw ApiException(res.statusCode, message);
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

  /// owned 세션 중지. observed는 400.
  Future<void> stopSession(String id) => _write('POST', '/api/sessions/${_seg(id)}/stop');

  /// 끝난 세션을 보드에서 지운다. 204 뒤 서버가 `session.removed`를 보낸다. 살아 있으면 400.
  Future<void> dismissSession(String id) => _write('DELETE', '/api/sessions/${_seg(id)}');

  /// `/ws` 연결. 거절(401/403)이면 [WebSocketException], 서버가 없으면 [SocketException].
  Future<WebSocket> openSocket() => WebSocket.connect(
    Uri(scheme: 'ws', host: loopbackHost, port: _runtime.port, path: '/ws').toString(),
    headers: {HttpHeaders.authorizationHeader: _bearer},
    customClient: _http,
  ).timeout(const Duration(seconds: 10));

  void close() => _http.close(force: true);

  /// `GET /api/health` (DESIGN.md 6.1, 7.2). 본문이 틀리면 [FormatException].
  Future<ServerHealth> health() async {
    final json = await _getJson('/api/health');
    final pid = json is Map ? json['pid'] : null;
    final version = json is Map ? json['version'] : null;
    if (pid is! int) throw const FormatException('health');
    return ServerHealth(pid: pid, version: version is String ? version : '');
  }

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
