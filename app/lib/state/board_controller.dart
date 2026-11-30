// 서버 연결과 화면 상태 (DESIGN.md 9장 M5.1, 13장: 상태 관리는 ChangeNotifier 하나).
//
// 연결 순서: runtime.json 읽기 → /ws 연결 → REST로 프로젝트·세션 목록을 받아 통째로 바꾸기
// → 그 사이 /ws로 온 이벤트를 위에 적용 → 이후 이벤트는 바로 적용.
// 한 번 붙은 뒤 끊기면 백오프로 계속 다시 붙는다(매번 runtime.json을 다시 읽는다).
// 처음부터 서버가 없으면 "서버가 실행 중이 아닙니다" 상태로 멈추고 [다시 시도]를 기다린다.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../api/client.dart';
import '../api/runtime.dart';
import '../api/types.dart';
import 'board_state.dart';

enum ConnectionStatus { connecting, open, reconnecting, serverDown }

enum DownReason { noRuntime, badRuntime, unreachable, unauthorized }

typedef RuntimeLoader = RuntimeResult Function();

/// 웹 `defaultBackoff`와 같다: 0.5초부터 두 배씩, 최대 10초.
Duration defaultBackoff(int attempt) =>
    Duration(milliseconds: math.min(10000, 500 * math.pow(2, math.min(attempt, 10)).toInt()));

class BoardController extends ChangeNotifier {
  BoardController({RuntimeLoader? loadRuntime, Duration Function(int attempt)? backoff, this.ensureServer})
    : _loadRuntime = loadRuntime ?? readRuntime,
      _backoff = backoff ?? defaultBackoff;

  /// 연결 전에 서버를 준비한다(없으면 띄운다, DESIGN.md 9장 M5.1+). 준비되면 true.
  /// [start]와 [retry]마다 부른다. 없으면 바로 연결한다.
  final Future<bool> Function()? ensureServer;

  final RuntimeLoader _loadRuntime;
  final Duration Function(int) _backoff;

  final board = BoardState();

  ConnectionStatus _status = ConnectionStatus.connecting;
  ConnectionStatus get status => _status;

  DownReason? _downReason;

  /// 마지막 연결 실패 이유 (serverDown이거나 다시 연결 중일 때).
  DownReason? get downReason => _downReason;

  /// 마지막 실패의 예외 종류 이름. 메시지는 담지 않는다 (토큰이 섞일 여지를 없앤다).
  String? lastError;

  BoardFilter _filter = const AllFilter();
  BoardFilter get filter => _filter;

  String? _focusKey;
  Session? _lastFocused;

  // 연결 상태
  int _generation = 0;
  int _attempt = 0;
  bool _everOpen = false;
  bool _disposed = false;
  Timer? _timer;
  PitwallApi? _api;
  WebSocket? _socket;
  StreamSubscription<Object?>? _sub;
  bool _refreshingProjects = false;
  final Set<String> _askedProjectIds = {};

  // ---- 화면 상태 ----

  void setFilter(BoardFilter f) {
    _filter = f;
    _focusKey = null;
    _notify();
  }

  void openSession(Session s) {
    _focusKey = s.key;
    _lastFocused = s;
    _notify();
  }

  void closeSession() {
    _focusKey = null;
    _lastFocused = null;
    _notify();
  }

  /// 크게 보기 중인 세션. owned 세션은 id가 바뀌는 틈(removed → upserted)에 잠깐 목록에 없으므로
  /// 마지막으로 본 세션을 대신 보여 준다 (web `useFocusedSession`과 같은 이유).
  Session? get focused {
    final key = _focusKey;
    if (key == null) return null;
    final s = board.byKey(key);
    if (s != null) {
      _lastFocused = s;
      return s;
    }
    final last = _lastFocused;
    return last != null && last.isOwned ? last : null;
  }

  // ---- 연결 ----

  void start() {
    _everOpen = false;
    _attempt = 0;
    final ensure = ensureServer;
    if (ensure == null) {
      unawaited(_connect());
      return;
    }
    _timer?.cancel();
    _teardown();
    final gen = ++_generation;
    _setStatus(ConnectionStatus.connecting);
    unawaited(
      ensure().then((ok) {
        if (gen != _generation || _disposed) return;
        if (ok) {
          unawaited(_connect());
        } else {
          _downReason = DownReason.noRuntime;
          _setStatus(ConnectionStatus.serverDown);
        }
      }, onError: (Object _) {}),
    );
  }

  /// [다시 시도] 버튼.
  void retry() => start();

  Future<void> _connect() async {
    _timer?.cancel();
    _teardown();
    if (_disposed) return;
    final gen = ++_generation;
    _setStatus(_everOpen ? ConnectionStatus.reconnecting : ConnectionStatus.connecting);

    final RuntimeInfo info;
    switch (_loadRuntime()) {
      case RuntimeOk(info: final i):
        info = i;
      case RuntimeMissing():
        return _failed(gen, DownReason.noRuntime, null);
      case RuntimeInvalid():
        return _failed(gen, DownReason.badRuntime, null);
    }

    final api = PitwallApi(info);
    _api = api;
    final WebSocket ws;
    try {
      ws = await api.openSocket();
    } on WebSocketException catch (e) {
      // 서버에 닿았지만 업그레이드를 거절했다 (토큰·Host·Origin 검사).
      return _failed(gen, DownReason.unauthorized, e);
    } catch (e) {
      return _failed(gen, DownReason.unreachable, e);
    }
    if (gen != _generation || _disposed) {
      unawaited(ws.close());
      return;
    }
    _socket = ws;

    final early = <BoardEvent>[];
    var synced = false;
    _sub = ws.listen(
      (data) {
        if (data is! String) return;
        final e = BoardEvent.parse(data);
        if (e == null) return;
        if (synced) {
          _applyLive(e);
        } else {
          early.add(e);
        }
      },
      onDone: () => _onClosed(gen),
      onError: (Object _) => _onClosed(gen),
      cancelOnError: true,
    );

    final List<ProjectSummary> projects;
    final List<Session> sessions;
    try {
      (projects, sessions) = await (api.projects(), api.sessions()).wait;
    } on ParallelWaitError<(List<ProjectSummary>?, List<Session>?), (AsyncError?, AsyncError?)> catch (e) {
      final err = e.errors.$1?.error ?? e.errors.$2?.error;
      final auth = err is ApiException && err.isAuth;
      return _failed(gen, auth ? DownReason.unauthorized : DownReason.unreachable, err);
    }
    if (gen != _generation || _disposed) return;

    _askedProjectIds.clear();
    board.replace(projects, sessions);
    for (final e in early) {
      board.apply(e);
    }
    synced = true;
    _everOpen = true;
    _attempt = 0;
    _downReason = null;
    lastError = null;
    _status = ConnectionStatus.open;
    _notify();
    _maybeRefreshProjects();
  }

  void _applyLive(BoardEvent e) {
    final changed = board.apply(e);
    _maybeRefreshProjects();
    if (changed) _notify();
  }

  /// 모르는 project_id가 보이면 프로젝트 목록을 다시 받는다. 같은 id로는 한 번만 묻는다.
  void _maybeRefreshProjects() {
    final api = _api;
    if (api == null || _refreshingProjects) return;
    final unknown = board.unknownProjectIds.difference(_askedProjectIds);
    if (unknown.isEmpty) return;
    _askedProjectIds.addAll(unknown);
    _refreshingProjects = true;
    final gen = _generation;
    api
        .projects()
        .then((list) {
          if (gen != _generation || _disposed) return;
          board.setProjects(list);
          _notify();
        }, onError: (Object _) {})
        .whenComplete(() => _refreshingProjects = false);
  }

  void _onClosed(int gen) {
    if (gen != _generation || _disposed) return;
    _scheduleReconnect();
  }

  void _failed(int gen, DownReason reason, Object? error) {
    if (gen != _generation || _disposed) return;
    _downReason = reason;
    lastError = error?.runtimeType.toString();
    if (_everOpen) {
      _scheduleReconnect();
    } else {
      _teardown();
      _setStatus(ConnectionStatus.serverDown);
    }
  }

  void _scheduleReconnect() {
    _generation++; // 진행 중이던 시도의 결과는 버린다.
    _teardown();
    _setStatus(ConnectionStatus.reconnecting);
    _timer?.cancel();
    _timer = Timer(_backoff(_attempt++), () => unawaited(_connect()));
  }

  void _teardown() {
    unawaited(_sub?.cancel());
    _sub = null;
    unawaited(_socket?.close());
    _socket = null;
    _api?.close();
    _api = null;
    _refreshingProjects = false;
  }

  void _setStatus(ConnectionStatus s) {
    _status = s;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// 위젯 테스트용: 네트워크 없이 상태를 바꾸고 화면을 갱신한다.
  @visibleForTesting
  void debugSet({ConnectionStatus? status, DownReason? reason}) {
    if (status != null) _status = status;
    if (reason != null) _downReason = reason;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _timer?.cancel();
    _teardown();
    super.dispose();
  }
}
