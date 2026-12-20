// 서버 자동 실행·종료 (DESIGN.md 7.2, 9장 M5.1+).
//
// 시작: runtime.json → health. 살아 있으면 그 서버를 쓴다(앱 소유 아님). 없거나 죽었으면
// 실행 파일을 찾아 `serve --no-open`을 detached로 띄우고, 새 pid의 runtime.json과 health를 기다린다.
// 죽은 runtime.json은 지우지 않는다(서버 소유, 새 서버가 덮어쓴다).
//
// 종료: 이번 실행에서 띄운 서버만 끈다. 살아 있는 owned 세션이 0개로 확인될 때만 묻지 않고 끄고,
// 있으면 사용자에게 묻는다. 끄기 전에 health pid와 이미지 이름(pitwall.exe)을 확인한다.
// 먼저 `POST /api/shutdown`으로 서버가 세션의 창 없는 손자(MCP·dev 서버)까지 정리하게 하고,
// [stopTimeout] 안에 끝나지 않거나 옛 서버(404)면 강제로 끈다.
// 사용자 확인 없이 세션을 죽이는 경로는 없다.
//
// 앱이 띄운 서버가 붙은 뒤 죽으면([superviseConnection]) 1·2·5초 뒤 다시 띄운다. 앱이 띄우지 않은 서버(터미널)는 그대로 둔다.
// 5분 안에 3번을 넘으면 멈춘다(죽고 뜨기 반복 방지).

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../api/client.dart';
import '../api/runtime.dart';
import '../api/types.dart';
import '../settings/app_settings.dart';
import 'locate.dart';
import 'process_ops.dart';

enum LaunchPhase { idle, checking, starting, ready, notFound, failed }

enum LaunchFailure {
  /// 실행 파일을 실행하지 못했다.
  spawn,

  /// 준비되기 전에 프로세스가 사라졌다.
  exited,

  /// 시간 안에 준비되지 않았다.
  timeout,
}

enum ExitChoice { keepServer, stopAll, cancel }

/// 설정 [세션까지 모두 종료]의 결과.
enum StopAllResult { stopped, noServer, listFailed }

typedef HealthProbe = Future<ServerHealth?> Function(RuntimeInfo info);

/// 이 프로세스 환경에서 찾는다. `server_exe`는 테마와 같은 설정 파일([settings])에서 읽는다.
LocateResult defaultLocate(SettingsStore settings) {
  final env = Platform.environment;
  return locateServerExe(
    appExe: Platform.resolvedExecutable,
    settingsExe: settings.loadServerExe(),
    pathEnv: env['PATH'] ?? env['Path'],
  );
}

class ServerSupervisor extends ChangeNotifier {
  ServerSupervisor({
    SettingsStore? settings,
    RuntimeResult Function()? loadRuntime,
    HealthProbe? probe,
    LocateResult Function()? locate,
    ProcessOps? ops,
    this.startTimeout = const Duration(seconds: 15),
    this.pollEvery = const Duration(milliseconds: 200),
    this.aliveCheckEvery = const Duration(seconds: 1),
    this.sessionsTimeout = const Duration(seconds: 3),
    this.stopTimeout = const Duration(seconds: 5),
    this.restartDelays = defaultRestartDelays,
    this.restartWindow = const Duration(minutes: 5),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now,
       _loadRuntime = loadRuntime ?? readRuntime,
       _probe = probe ?? probeServer,
       _locate = locate ?? (() => defaultLocate(settings ?? SettingsStore.forEnvironment())),
       _ops = ops ?? const SystemProcessOps();

  final RuntimeResult Function() _loadRuntime;
  final HealthProbe _probe;
  final LocateResult Function() _locate;
  final ProcessOps _ops;
  final Duration startTimeout;
  final Duration pollEvery;
  final Duration aliveCheckEvery;
  final Duration sessionsTimeout;

  /// 끄기 요청 뒤 서버가 스스로 끝나기를 기다리는 시간. 지나면 강제로 끈다.
  final Duration stopTimeout;

  static const defaultRestartDelays = [Duration(seconds: 1), Duration(seconds: 2), Duration(seconds: 5)];

  /// 붙었던 서버가 죽었을 때 n번째 다시 띄우기 전 기다림. [restartWindow] 안에 이 개수를 넘으면 멈춘다.
  final List<Duration> restartDelays;
  final Duration restartWindow;
  final DateTime Function() _now;

  LaunchPhase _phase = LaunchPhase.idle;
  LaunchPhase get phase => _phase;

  LaunchFailure? _failure;
  LaunchFailure? get failure => _failure;

  List<String> _searched = const [];

  /// 실행 파일을 못 찾았을 때 본 위치(화면 안내용).
  List<String> get searched => _searched;

  int? _ownedPid;
  RuntimeInfo? _ownedRuntime;

  /// 이번 실행에서 앱이 띄운 서버 pid.
  int? get ownedPid => _ownedPid;
  bool get ownsServer => _ownedPid != null;

  Future<bool>? _inflight;
  bool _disposed = false;

  /// 쓸 수 있는 서버를 준비한다. 준비되면 true. 진행 중이면 같은 결과를 기다린다.
  Future<bool> ensure() => _inflight ??= _ensure().whenComplete(() => _inflight = null);

  Future<bool> _ensure() async {
    _failure = null;
    _set(LaunchPhase.checking);

    final initial = _loadRuntime();
    if (initial case RuntimeOk(:final info)) {
      final h = await _probe(info);
      if (h != null) {
        // 살아 있는 서버가 앱이 띄운 그 서버일 때만 앱 소유로 둔다. 띄운 서버가 죽고 다른 서버가 떴으면 남의 것이다.
        if (h.pid != _ownedPid) {
          _ownedPid = null;
          _ownedRuntime = null;
        }
        _set(LaunchPhase.ready);
        return true;
      }
    }
    // 이미 죽었다고 본 파일은 대기 중에 다시 묻지 않는다 (Windows는 닫힌 포트 접속 거부도 ~2초 걸린다).
    final stale = initial is RuntimeOk ? _key(initial.info) : null;
    // 예전에 띄운 서버는 죽었다. 새로 띄운 서버가 붙을 때만 다시 앱 소유가 된다.
    _ownedPid = null;
    _ownedRuntime = null;

    final String exe;
    switch (_locate()) {
      case ExeFound(:final path):
        exe = path;
      case ExeNotFound(:final searched):
        _searched = searched;
        _set(LaunchPhase.notFound);
        return false;
    }

    _set(LaunchPhase.starting);
    final int pid;
    try {
      pid = await _ops.startDetached(exe, const ['serve', '--no-open'], workingDirectory: dirnameOf(exe));
    } catch (_) {
      return _fail(LaunchFailure.spawn);
    }

    final sw = Stopwatch()..start();
    var lastAliveCheck = Duration.zero;
    while (sw.elapsed < startTimeout) {
      await Future<void>.delayed(pollEvery);
      if (_disposed) return false;
      final rt = _loadRuntime();
      if (rt case RuntimeOk(:final info) when _key(info) != stale) {
        final h = await _probe(info);
        if (h != null) {
          // 우리가 띄운 서버. 다른 서버가 먼저 떴다면(우리 것은 "이미 실행 중"으로 끝난다) 그 서버를 쓴다.
          if (h.pid == pid) {
            _ownedPid = pid;
            _ownedRuntime = info;
          }
          _set(LaunchPhase.ready);
          return true;
        }
      }
      if (sw.elapsed - lastAliveCheck >= aliveCheckEvery) {
        lastAliveCheck = sw.elapsed;
        if (await _ops.imageName(pid) == null) return _fail(LaunchFailure.exited);
      }
    }
    // 준비되지 않은 채 남은 프로세스: runtime.json에 이름을 올리지 못했으니 세션도 없다. 확인 후 끈다.
    if (_isServerImage(await _ops.imageName(pid))) _ops.kill(pid);
    return _fail(LaunchFailure.timeout);
  }

  /// 같은 파일 내용인지 비교하는 값. 토큰은 비교에만 쓰고 밖으로 내보내지 않는다.
  static (int, int?, String) _key(RuntimeInfo i) => (i.port, i.pid, i.token);

  bool _fail(LaunchFailure f) {
    _failure = f;
    _set(LaunchPhase.failed);
    return false;
  }

  /// 창 X. true면 앱을 닫는다. [ask]는 살아 있는 owned 세션 수를 받아 사용자 선택을 돌려준다.
  Future<bool> handleExit(Future<ExitChoice> Function(int liveOwned) ask) async {
    final info = _ownedRuntime;
    if (_ownedPid == null || info == null) return true;

    final api = PitwallApi(info);
    try {
      final List<Session> sessions;
      try {
        sessions = await api.sessions().timeout(sessionsTimeout);
      } catch (_) {
        // 0개임을 확인하지 못했다: 서버를 끄지 않고 둔다.
        return true;
      }
      // 모르는 origin도 보수적으로 센다.
      final live = sessions.where((s) => !s.status.isFinished).toList();
      if (live.isEmpty) {
        await _stopOwnedServer();
        return true;
      }
      switch (await ask(live.length)) {
        case ExitChoice.cancel:
          return false;
        case ExitChoice.keepServer:
          return true;
        case ExitChoice.stopAll:
          await _stopAll(api, live);
          return true;
      }
    } finally {
      api.close();
    }
  }

  /// 설정 [세션까지 모두 종료] (orca "Quit Completely"). 살아 있는 세션을 끄고 앱이 띄운 서버도 끈다.
  /// 앱이 띄운 서버가 없으면(이미 꺼졌다) [StopAllResult.noServer], 세션 목록을 못 받으면
  /// [StopAllResult.listFailed]. 둘 다 아무것도 끄지 않는다. 끄는 중에 다시 부르면 같은 작업을 기다린다.
  Future<StopAllResult> stopAll() => _stopping ??= _stopAllOnce().whenComplete(() => _stopping = null);

  Future<StopAllResult>? _stopping;

  Future<StopAllResult> _stopAllOnce() async {
    final info = _ownedRuntime;
    if (_ownedPid == null || info == null) return StopAllResult.noServer;
    final api = PitwallApi(info);
    try {
      final List<Session> sessions;
      try {
        sessions = await api.sessions().timeout(sessionsTimeout);
      } catch (_) {
        return StopAllResult.listFailed;
      }
      await _stopAll(api, sessions.where((s) => !s.status.isFinished));
      return StopAllResult.stopped;
    } finally {
      api.close();
    }
  }

  Future<void> _stopAll(PitwallApi api, Iterable<Session> live) async {
    for (final s in live) {
      try {
        await api.stopSession(s.id);
      } catch (_) {
        // 서버를 끄면 남은 PTY도 함께 닫힌다. 사용자가 고른 동작이다.
      }
    }
    await _stopOwnedServer();
  }

  /// 업데이트 직전 (DESIGN.md M6.8). 설치 폴더의 exe를 놓도록 지금 쓰는 서버를 끈다.
  /// 앱이 띄운 서버면 그것을, 아니면 runtime.json의 서버를 health pid와 이미지 이름(pitwall.exe)이 맞을 때만 끈다.
  /// 사용자는 확인창에서 세션이 끝난다는 것을 이미 보았다.
  Future<bool> stopForUpdate() async {
    // 띄운 서버를 끄지 못했으면(그 사이 죽었다) runtime.json의 서버로 넘어간다. 같은 확인을 거친다.
    if (_ownedPid != null && await _stopOwnedServer()) return true;
    final rt = _loadRuntime();
    if (rt is RuntimeMissing && _ownedPid == null) return true;
    if (rt is! RuntimeOk) return false;
    final h = await _probe(rt.info);
    if (h == null || h.pid != rt.info.pid) return false;
    if (!_isServerImage(await _ops.imageName(h.pid))) return false;
    return _endServer(h.pid, rt.info);
  }

  /// 띄운 서버가 맞는지 두 가지로 확인한 뒤에만 끈다. 끄면 true.
  Future<bool> _stopOwnedServer() async {
    final pid = _ownedPid;
    final info = _ownedRuntime;
    if (pid == null || info == null) return false;
    final h = await _probe(info);
    if (h == null || h.pid != pid) return false;
    if (!_isServerImage(await _ops.imageName(pid))) return false;
    // 끝나기를 기다리는 동안 연결이 끊겨도 죽은 서버로 보고 다시 띄우지 않게 먼저 놓는다.
    _ownedPid = null;
    _ownedRuntime = null;
    final ok = await _endServer(pid, info);
    if (!ok) {
      _ownedPid = pid;
      _ownedRuntime = info;
    }
    return ok;
  }

  /// 확인을 마친 서버([pid])를 끈다. 끄기 요청을 받았으면 [stopTimeout]까지 스스로 끝나기를 기다린다.
  /// 그 사이 pid가 다른 프로그램에 쓰였으면 끝난 것으로 본다. 끝났으면 true.
  Future<bool> _endServer(int pid, RuntimeInfo info) async {
    final api = PitwallApi(info);
    var asked = false;
    try {
      await api.shutdown();
      asked = true;
    } catch (_) {
      // 옛 서버(404)이거나 답이 없다: 바로 강제로 끈다.
    } finally {
      api.close();
    }
    if (asked) {
      final sw = Stopwatch()..start();
      while (sw.elapsed < stopTimeout) {
        if (!_isServerImage(await _ops.imageName(pid))) return true;
        await Future<void>.delayed(pollEvery);
      }
      if (!_isServerImage(await _ops.imageName(pid))) return true;
    }
    return _ops.kill(pid);
  }

  // ---- 붙었던 서버가 죽었을 때 ----

  bool _armed = false;
  Timer? _restartTimer;
  final _restartTimes = <DateTime>[];
  Listenable? _watched;
  VoidCallback? _watcher;

  /// 죽은 서버를 다시 띄우는 중. LaunchGate가 한 줄로 보인다.
  bool get restarting => _armed;

  /// 보드 연결을 지켜본다. 앱이 띄운 서버([ownsServer])에 [up]이었던 뒤 [down]이 되면 [restartDelays] 간격으로 [restart]를 부른다
  /// ([restart]는 [ensure]를 거쳐 서버를 띄우고 다시 붙는다). 다시 [up]이 되면 끝.
  void superviseConnection({
    required Listenable changes,
    required bool Function() up,
    required bool Function() down,
    required VoidCallback restart,
  }) {
    var seenUp = false;
    _watched = changes;
    changes.addListener(_watcher = () {
      if (_disposed) return;
      if (up()) {
        seenUp = true;
        _restartTimer?.cancel();
        _restartTimer = null;
        if (_armed) {
          _armed = false;
          notifyListeners();
        }
        return;
      }
      if (!down() || !((seenUp && ownsServer) || _armed) || _restartTimer != null) return;
      seenUp = false;
      final now = _now();
      _restartTimes.removeWhere((t) => now.difference(t) >= restartWindow);
      final n = _restartTimes.length;
      final wasArmed = _armed;
      _armed = n < restartDelays.length;
      if (_armed) {
        _restartTimer = Timer(restartDelays[n], () {
          _restartTimer = null;
          if (_disposed) return;
          _restartTimes.add(_now());
          restart();
        });
      }
      if (_armed != wasArmed) notifyListeners();
    });
  }

  static bool _isServerImage(String? name) => name != null && name.toLowerCase() == serverExeName;

  void _set(LaunchPhase p) {
    _phase = p;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _restartTimer?.cancel();
    if (_watcher case final w?) _watched?.removeListener(w);
    super.dispose();
  }
}
