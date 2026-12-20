// 서버 자동 실행·종료 (DESIGN.md 7.2, 9장 M5.1+).
// 가짜 HttpServer(health, sessions, stop)와 가짜 프로세스로 시작 판정·대기·종료 분기를 확인한다.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/server/locate.dart';
import 'package:pitwall_app/server/process_ops.dart';
import 'package:pitwall_app/server/supervisor.dart';

const token = 'tok-0123456789abcdef';
const exe = r'C:\apps\pitwall\pitwall.exe';

class FakeServer {
  late HttpServer _server;
  int get port => _server.port;
  int healthPid = 4242;
  List<Object?> sessions = [];
  final stopped = <String>[];
  int sessionCalls = 0;

  /// null이면 `/api/shutdown`을 모르는 옛 서버(404). 있으면 202로 받고 부른다(프로세스가 끝나는 흉내).
  void Function()? onShutdown;
  int shutdowns = 0;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> _handle(HttpRequest r) async {
    if (r.headers.value(HttpHeaders.authorizationHeader) != 'Bearer $token') {
      r.response.statusCode = HttpStatus.unauthorized;
      return r.response.close();
    }
    final seg = r.uri.pathSegments;
    if (r.method == 'GET' && r.uri.path == '/api/health') {
      r.response.write(jsonEncode({'pid': healthPid, 'version': '0.1.0'}));
    } else if (r.method == 'GET' && r.uri.path == '/api/sessions') {
      sessionCalls++;
      r.response.write(jsonEncode(sessions));
    } else if (r.method == 'POST' && r.uri.path == '/api/shutdown' && onShutdown != null) {
      shutdowns++;
      r.response.statusCode = HttpStatus.accepted;
      await r.response.close();
      onShutdown!();
      return;
    } else if (r.method == 'POST' && seg.length == 4 && seg[0] == 'api' && seg[3] == 'stop') {
      stopped.add(seg[2]);
      r.response.statusCode = HttpStatus.noContent;
    } else {
      r.response.statusCode = HttpStatus.notFound;
    }
    await r.response.close();
  }

  Future<void> stop() => _server.close(force: true);
}

class FakeOps implements ProcessOps {
  FakeOps({this.pid = 4242});
  final int pid;
  final started = <(String, List<String>, String)>[];
  final killed = <int>[];

  /// 실행되면 부르는 콜백 (가짜 서버가 runtime.json을 쓰는 흉내).
  void Function()? onStart;

  /// pid → 이미지 이름. 없으면 그 프로세스가 없다.
  final images = <int, String>{};

  @override
  Future<int> startDetached(String exe, List<String> args, {required String workingDirectory}) async {
    started.add((exe, args, workingDirectory));
    images[pid] = serverExeName;
    onStart?.call();
    return pid;
  }

  @override
  Future<String?> imageName(int pid) async => images[pid];

  @override
  Future<int?> processMemory(int pid) async => null;

  @override
  bool kill(int pid) {
    killed.add(pid);
    images.remove(pid);
    return true;
  }
}

Map<String, Object?> sessionJson(String id, String status, {String? tag}) => {
  'id': id,
  'project_id': 'p1',
  'workspace': r'C:\git\app',
  'origin': {'kind': 'owned', 'tag': tag ?? id},
  'status': status,
};

void main() {
  late Directory dir;
  late File rtFile;
  late FakeServer server;
  late FakeOps ops;

  void writeRuntime({required int port, String tok = token, int pid = 4242}) =>
      rtFile.writeAsStringSync(jsonEncode({'port': port, 'token': tok, 'pid': pid}));

  Future<int> deadPort() async {
    final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final p = s.port;
    await s.close();
    return p;
  }

  ServerSupervisor make({
    LocateResult? locate,
    Duration startTimeout = const Duration(seconds: 5),
    Duration stopTimeout = const Duration(seconds: 5),
  }) => ServerSupervisor(
    loadRuntime: () => readRuntimeFile(rtFile),
    locate: () => locate ?? const ExeFound(exe, ExeSource.besideApp),
    ops: ops,
    startTimeout: startTimeout,
    stopTimeout: stopTimeout,
    pollEvery: const Duration(milliseconds: 20),
    aliveCheckEvery: const Duration(milliseconds: 40),
  );

  /// 실행되면 잠시 뒤 가짜 서버 주소로 runtime.json을 쓴다.
  void serverWritesRuntimeOnStart({Duration after = const Duration(milliseconds: 60)}) {
    ops.onStart = () => Timer(after, () => writeRuntime(port: server.port, pid: ops.pid));
  }

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('pitwall_sup_');
    rtFile = File('${dir.path}${Platform.pathSeparator}runtime.json');
    server = FakeServer();
    await server.start();
    ops = FakeOps();
  });

  tearDown(() async {
    await server.stop();
    dir.deleteSync(recursive: true);
  });

  group('죽은 runtime.json 판정 (probeServer)', () {
    test('살아 있음: 200이고 pid가 같다', () async {
      final h = await probeServer(RuntimeInfo(port: server.port, token: token, pid: 4242));
      expect(h?.pid, 4242);
    });

    test('접속 거부', () async {
      expect(await probeServer(RuntimeInfo(port: await deadPort(), token: token, pid: 4242)), isNull);
    });

    test('401 (다른 서버의 토큰)', () async {
      expect(await probeServer(RuntimeInfo(port: server.port, token: 'stale', pid: 4242)), isNull);
    });

    test('pid가 다르다 (포트를 다른 서버가 쓰고 있다)', () async {
      expect(await probeServer(RuntimeInfo(port: server.port, token: token, pid: 1)), isNull);
    });

    test('응답 없는 서버는 타임아웃', () async {
      final silent = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      silent.listen((_) {}); // 받기만 하고 답하지 않는다
      final sw = Stopwatch()..start();
      final h = await probeServer(
        RuntimeInfo(port: silent.port, token: token, pid: 4242),
        timeout: const Duration(milliseconds: 200),
      );
      expect(h, isNull);
      expect(sw.elapsed, lessThan(const Duration(seconds: 3)));
      await silent.close();
    });
  });

  group('시작', () {
    test('살아 있는 서버가 있으면 띄우지 않고 붙는다 (앱 소유 아님)', () async {
      writeRuntime(port: server.port);
      final s = make();
      expect(await s.ensure(), isTrue);
      expect(s.phase, LaunchPhase.ready);
      expect(s.ownsServer, isFalse);
      expect(ops.started, isEmpty);
    });

    test('runtime.json이 없으면 serve --no-open을 띄우고 새 pid의 runtime.json을 기다린다', () async {
      serverWritesRuntimeOnStart();
      final s = make();
      final phases = <LaunchPhase>[];
      s.addListener(() => phases.add(s.phase));
      expect(await s.ensure(), isTrue);
      final (startedExe, args, cwd) = ops.started.single;
      expect(startedExe, exe);
      expect(args, ['serve', '--no-open']);
      expect(cwd, r'C:\apps\pitwall');
      expect(phases, contains(LaunchPhase.starting));
      expect(s.phase, LaunchPhase.ready);
      expect(s.ownsServer, isTrue);
      expect(s.ownedPid, 4242);
    });

    test('죽은 runtime.json(접속 거부)은 지우지 않고 무시한 채 새 서버를 띄운다', () async {
      writeRuntime(port: await deadPort(), pid: 999);
      serverWritesRuntimeOnStart();
      final s = make();
      expect(await s.ensure(), isTrue);
      expect(ops.started, hasLength(1));
      expect(s.ownsServer, isTrue);
    });

    test('남은 파일이 옛 pid를 가리키는 동안은 기다린다 (새 pid가 써질 때까지)', () async {
      // 같은 포트에 서버가 있지만 runtime.json은 옛 pid(999)라 죽은 파일로 본다.
      writeRuntime(port: server.port, pid: 999);
      serverWritesRuntimeOnStart(after: const Duration(milliseconds: 150));
      final s = make();
      expect(await s.ensure(), isTrue);
      expect(ops.started, hasLength(1));
      expect(s.ownedPid, 4242);
    });

    test('토큰이 틀린 runtime.json(401)도 죽은 파일', () async {
      writeRuntime(port: server.port, tok: 'stale-token');
      serverWritesRuntimeOnStart();
      final s = make();
      expect(await s.ensure(), isTrue);
      expect(ops.started, hasLength(1));
    });

    test('시간 안에 준비되지 않으면 timeout으로 실패하고, 띄운 프로세스는 확인 후 끈다', () async {
      final s = make(startTimeout: const Duration(milliseconds: 300));
      final sw = Stopwatch()..start();
      expect(await s.ensure(), isFalse);
      expect(sw.elapsed, lessThan(const Duration(seconds: 3)));
      expect(s.phase, LaunchPhase.failed);
      expect(s.failure, LaunchFailure.timeout);
      expect(ops.killed, [4242]);
      expect(s.ownsServer, isFalse);
    });

    test('프로세스가 먼저 사라지면 기다리지 않고 exited로 실패', () async {
      ops.onStart = () => ops.images.clear();
      final s = make(startTimeout: const Duration(seconds: 10));
      final sw = Stopwatch()..start();
      expect(await s.ensure(), isFalse);
      expect(sw.elapsed, lessThan(const Duration(seconds: 3)));
      expect(s.failure, LaunchFailure.exited);
      expect(ops.killed, isEmpty);
    });

    test('실행 파일을 못 찾으면 띄우지 않고 본 위치를 알려 준다', () async {
      final s = make(locate: const ExeNotFound([r'C:\app\pitwall.exe', 'PATH']));
      expect(await s.ensure(), isFalse);
      expect(s.phase, LaunchPhase.notFound);
      expect(s.searched, [r'C:\app\pitwall.exe', 'PATH']);
      expect(ops.started, isEmpty);
    });

    test('동시에 두 번 불러도 한 번만 띄운다', () async {
      serverWritesRuntimeOnStart();
      final s = make();
      final r = await Future.wait([s.ensure(), s.ensure()]);
      expect(r, [true, true]);
      expect(ops.started, hasLength(1));
    });
  });

  group('종료', () {
    Future<ServerSupervisor> owned() async {
      serverWritesRuntimeOnStart(after: Duration.zero);
      final s = make();
      expect(await s.ensure(), isTrue);
      expect(s.ownsServer, isTrue);
      return s;
    }

    Future<ExitChoice> Function(int) asker(List<int> asked, ExitChoice answer) => (n) async {
      asked.add(n);
      return answer;
    };

    test('세션이 없으면 끄기 요청으로 끄고, 기다리는 동안은 띄운 서버로 보지 않는다(다시 띄우지 않게)', () async {
      final s = await owned();
      bool? ownedWhileStopping;
      server.onShutdown = () => Timer(const Duration(milliseconds: 80), () {
        ownedWhileStopping = s.ownsServer;
        ops.images.remove(4242);
      });
      expect(await s.handleExit(asker([], ExitChoice.stopAll)), isTrue);
      expect(server.shutdowns, 1);
      expect(ownedWhileStopping, isFalse);
      expect(ops.killed, isEmpty);
      expect(s.ownsServer, isFalse);
    });

    test('앱이 띄우지 않은 서버: 묻지 않고 종료, 서버는 그대로', () async {
      writeRuntime(port: server.port);
      final s = make();
      await s.ensure();
      server.sessions = [sessionJson('a', 'working', tag: 'a')];
      final asked = <int>[];
      expect(await s.handleExit(asker(asked, ExitChoice.stopAll)), isTrue);
      expect(asked, isEmpty);
      expect(ops.killed, isEmpty);
      expect(server.stopped, isEmpty);
      expect(server.sessionCalls, 0);
    });

    test('서버를 못 띄웠을 때도 그냥 종료', () async {
      final s = make(locate: const ExeNotFound(['PATH']));
      await s.ensure();
      expect(await s.handleExit(asker([], ExitChoice.stopAll)), isTrue);
      expect(ops.killed, isEmpty);
    });

    test('앱이 띄웠고 살아 있는 owned 세션 0개: 묻지 않고 서버를 끈다', () async {
      final s = await owned();
      server.sessions = [
        sessionJson('done', 'ended', tag: 'done'),
        sessionJson('stop', 'stopped', tag: 'stop'),
      ];
      final asked = <int>[];
      expect(await s.handleExit(asker(asked, ExitChoice.cancel)), isTrue);
      expect(asked, isEmpty);
      expect(ops.killed, [4242]);
      expect(server.stopped, isEmpty);
    });

    group('앱이 띄웠고 살아 있는 owned 세션이 있다', () {
      setUp(() {
        server.sessions = [
          sessionJson('s1', 'working', tag: 's1'),
          sessionJson('claude-2', 'idle', tag: 't2'),
          sessionJson('s3', 'mystery_state', tag: 's3'), // 모르는 상태도 살아 있다고 본다
          sessionJson('old', 'failed', tag: 'old'),
        ];
      });

      test('[백그라운드에 두고 닫기]: 서버와 세션을 그대로 두고 종료', () async {
        final s = await owned();
        final asked = <int>[];
        expect(await s.handleExit(asker(asked, ExitChoice.keepServer)), isTrue);
        expect(asked, [3]);
        expect(ops.killed, isEmpty);
        expect(server.stopped, isEmpty);
      });

      test('[취소]: 닫지 않는다', () async {
        final s = await owned();
        expect(await s.handleExit(asker([], ExitChoice.cancel)), isFalse);
        expect(ops.killed, isEmpty);
        expect(server.stopped, isEmpty);
        expect(s.ownsServer, isTrue);
      });

      test('[세션까지 모두 종료]: 살아 있는 세션마다 stop을 보낸 뒤 서버를 끈다', () async {
        final s = await owned();
        expect(await s.handleExit(asker([], ExitChoice.stopAll)), isTrue);
        expect(server.stopped, unorderedEquals(['s1', 'claude-2', 's3']));
        expect(ops.killed, [4242]);
      });
    });

    test('세션 목록을 못 받으면 0개로 보지 않는다: 묻지도 끄지도 않고 종료', () async {
      final s = await owned();
      await server.stop();
      final asked = <int>[];
      expect(await s.handleExit(asker(asked, ExitChoice.stopAll)), isTrue);
      expect(asked, isEmpty);
      expect(ops.killed, isEmpty);
      await server.start(); // tearDown용
    });

    group('설정 [세션까지 모두 종료] (stopAll)', () {
      test('살아 있는 세션마다 stop을 보내고 서버를 끈 뒤 stopped', () async {
        final s = await owned();
        server.sessions = [sessionJson('s1', 'working', tag: 's1'), sessionJson('old', 'failed', tag: 'old')];
        expect(await s.stopAll(), StopAllResult.stopped);
        expect(server.stopped, ['s1']);
        expect(ops.killed, [4242]);
      });

      test('끄는 중에 다시 부르면 같은 작업을 기다린다(두 번 돌지 않는다)', () async {
        final s = await owned();
        server.sessions = [sessionJson('s1', 'working', tag: 's1'), sessionJson('s2', 'idle', tag: 's2')];
        final results = await Future.wait([s.stopAll(), s.stopAll()]);
        expect(results, [StopAllResult.stopped, StopAllResult.stopped]);
        expect(server.stopped, ['s1', 's2']);
        expect(ops.killed, [4242]);
        expect(server.sessionCalls, 1);
      });

      test('서버가 이미 꺼졌으면 noServer(세션 목록 실패와 구분한다)', () async {
        final s = await owned();
        server.sessions = [];
        expect(await s.stopAll(), StopAllResult.stopped);
        expect(await s.stopAll(), StopAllResult.noServer);
        expect(ops.killed, [4242]);
      });

      test('세션 목록을 못 받으면 아무것도 끄지 않고 listFailed', () async {
        final s = await owned();
        await server.stop();
        expect(await s.stopAll(), StopAllResult.listFailed);
        expect(ops.killed, isEmpty);
        await server.start(); // tearDown용
      });

      test('앱이 띄우지 않은 서버는 건드리지 않고 noServer', () async {
        writeRuntime(port: server.port);
        final s = make();
        await s.ensure();
        server.sessions = [sessionJson('a', 'working', tag: 'a')];
        expect(await s.stopAll(), StopAllResult.noServer);
        expect(server.stopped, isEmpty);
        expect(ops.killed, isEmpty);
      });
    });

    test('pid의 이미지가 pitwall.exe가 아니면 끄지 않는다', () async {
      final s = await owned();
      ops.images[4242] = 'notepad.exe';
      expect(await s.handleExit(asker([], ExitChoice.cancel)), isTrue);
      expect(ops.killed, isEmpty);
    });

    test('health pid가 띄운 pid와 다르면(서버가 바뀌었다) 끄지 않는다', () async {
      final s = await owned();
      server.healthPid = 5555;
      expect(await s.handleExit(asker([], ExitChoice.cancel)), isTrue);
      expect(ops.killed, isEmpty);
    });
  });

  group('stopForUpdate', () {
    test('처음부터 서버가 없으면 업데이트할 수 있다', () async {
      expect(await make().stopForUpdate(), isTrue);
      expect(ops.killed,isEmpty);
    });

    test('앱이 띄우지 않은 서버도 health pid와 이미지가 맞으면 끈다', () async {
      writeRuntime(port: server.port);
      ops.images[4242] = serverExeName;
      expect(await make().stopForUpdate(), isTrue);
      expect(ops.killed, [4242]);
    });

    test('이미지가 pitwall.exe가 아니거나 pid가 다르면 끄지 않는다', () async {
      writeRuntime(port: server.port);
      ops.images[4242] = 'notepad.exe';
      expect(await make().stopForUpdate(), isFalse);
      ops.images[4242] = serverExeName;
      server.healthPid = 5555;
      expect(await make().stopForUpdate(), isFalse);
      expect(ops.killed, isEmpty);
    });

    test('띄운 서버가 죽고 다른 서버가 떴으면 runtime.json의 그 서버를 끈다', () async {
      serverWritesRuntimeOnStart();
      final s = make();
      expect(await s.ensure(), isTrue);
      expect(s.ownsServer, isTrue);
      ops.images.remove(4242);
      server.healthPid = 5555;
      writeRuntime(port: server.port, pid: 5555);
      ops.images[5555] = serverExeName;
      expect(await s.stopForUpdate(), isTrue);
      expect(ops.killed, [5555]);
    });

    test('서버가 끄기 요청을 받아 스스로 끝나면 강제로 끄지 않는다', () async {
      writeRuntime(port: server.port);
      ops.images[4242] = serverExeName;
      server.onShutdown = () => Timer(const Duration(milliseconds: 80), () => ops.images.remove(4242));
      expect(await make().stopForUpdate(), isTrue);
      expect(server.shutdowns, 1);
      expect(ops.killed, isEmpty);
    });

    test('끄기 요청을 받고도 시간 안에 끝나지 않으면 강제로 끈다', () async {
      writeRuntime(port: server.port);
      ops.images[4242] = serverExeName;
      server.onShutdown = () {};
      final sw = Stopwatch()..start();
      expect(await make(stopTimeout: const Duration(milliseconds: 200)).stopForUpdate(), isTrue);
      expect(sw.elapsed, greaterThanOrEqualTo(const Duration(milliseconds: 200)));
      expect(server.shutdowns, 1);
      expect(ops.killed, [4242]);
    });

    test('기다리는 사이 pid가 다른 프로그램에 쓰이면 끄지 않는다', () async {
      writeRuntime(port: server.port);
      ops.images[4242] = serverExeName;
      server.onShutdown = () => ops.images[4242] = 'notepad.exe';
      expect(await make(stopTimeout: const Duration(milliseconds: 200)).stopForUpdate(), isTrue);
      expect(ops.killed, isEmpty);
    });

    test('서버가 없으면 아무것도 하지 않는다', () async {
      writeRuntime(port: await deadPort());
      expect(await make().stopForUpdate(), isFalse);
      expect(ops.killed, isEmpty);
    });
  });

  group('붙었던 서버가 죽으면 다시 띄운다 (superviseConnection)', () {
    /// 보드 연결 상태 흉내: open → down.
    late ValueNotifier<String> conn;
    late List<DateTime> restarts;
    late DateTime clock;

    ServerSupervisor watch({List<Duration>? delays, bool owns = true}) {
      final s = _OwningSupervisor(
        owns: owns,
        loadRuntime: () => readRuntimeFile(rtFile),
        locate: () => const ExeFound(exe, ExeSource.besideApp),
        ops: ops,
        restartDelays: delays ?? const [Duration(milliseconds: 5), Duration(milliseconds: 5), Duration(milliseconds: 5)],
        restartWindow: const Duration(minutes: 5),
        now: () => clock,
      );
      s.superviseConnection(
        changes: conn,
        up: () => conn.value == 'open',
        down: () => conn.value == 'down',
        restart: () {
          restarts.add(clock);
          conn.value = 'connecting';
        },
      );
      return s;
    }

    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 40));

    setUp(() {
      conn = ValueNotifier('connecting');
      restarts = [];
      clock = DateTime(2026, 12, 5, 12);
    });

    test('한 번도 붙지 않았으면 다시 띄우지 않는다 (처음 실패는 화면이 알린다)', () async {
      final s = watch();
      conn.value = 'down';
      await settle();
      expect(restarts, isEmpty);
      expect(s.restarting, isFalse);
    });

    test('붙은 뒤 죽으면 잠시 뒤 다시 띄우고, 그동안 restarting', () async {
      final s = watch();
      conn.value = 'open';
      conn.value = 'down';
      expect(s.restarting, isTrue);
      expect(restarts, isEmpty);
      await settle();
      expect(restarts, hasLength(1));
      conn.value = 'open';
      expect(s.restarting, isFalse);
    });

    test('다시 띄우기가 실패하면 다음 간격으로 또 하고, 짧은 시간에 3번을 넘으면 멈춘다', () async {
      final s = watch();
      conn.value = 'open';
      for (var i = 0; i < 4; i++) {
        conn.value = 'down';
        await settle();
      }
      expect(restarts, hasLength(3));
      expect(s.restarting, isFalse);
    });

    test('시간이 지나면 예전 시도는 세지 않는다', () async {
      watch();
      for (var i = 0; i < 3; i++) {
        conn.value = 'open';
        conn.value = 'down';
        await settle();
      }
      expect(restarts, hasLength(3));
      clock = clock.add(const Duration(minutes: 6));
      conn.value = 'open';
      conn.value = 'down';
      await settle();
      expect(restarts, hasLength(4));
    });

    test('앱이 띄우지 않은 서버(터미널)가 죽으면 다시 띄우지 않는다', () async {
      final s = watch(owns: false);
      conn.value = 'open';
      conn.value = 'down';
      await settle();
      expect(restarts, isEmpty);
      expect(s.restarting, isFalse);
    });

    test('dispose하면 보던 연결에서 리스너를 뗀다', () {
      final changes = _CountingListenable();
      final s = ServerSupervisor(loadRuntime: () => readRuntimeFile(rtFile), ops: ops);
      s.superviseConnection(changes: changes, up: () => false, down: () => false, restart: () {});
      expect(changes.listeners, 1);
      s.dispose();
      expect(changes.listeners, 0);
    });

    test('띄운 서버가 죽은 사이 다른 서버가 떴으면 거기 붙되 앱 소유가 아니다: 그 서버가 죽어도 다시 띄우지 않는다', () async {
      serverWritesRuntimeOnStart();
      final s = ServerSupervisor(
        loadRuntime: () => readRuntimeFile(rtFile),
        locate: () => const ExeFound(exe, ExeSource.besideApp),
        ops: ops,
        pollEvery: const Duration(milliseconds: 20),
        aliveCheckEvery: const Duration(milliseconds: 40),
        restartDelays: const [Duration(milliseconds: 5), Duration(milliseconds: 5), Duration(milliseconds: 5)],
      );
      addTearDown(s.dispose);
      expect(await s.ensure(), isTrue);
      expect(s.ownsServer, isTrue);
      var restarts = 0;
      s.superviseConnection(
        changes: conn,
        up: () => conn.value == 'open',
        down: () => conn.value == 'down',
        restart: () {
          restarts++;
          unawaited(s.ensure().then((_) => conn.value = 'open'));
        },
      );
      conn.value = 'open';
      // 앱이 띄운 서버(4242)가 죽고, 기다리는 사이 다른 서버(5555)가 runtime.json을 쓴다.
      ops.images.remove(4242);
      server.healthPid = 5555;
      writeRuntime(port: server.port, pid: 5555);
      conn.value = 'down';
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(restarts, 1);
      expect(ops.started, hasLength(1), reason: '살아 있는 다른 서버에 붙고 새로 띄우지 않는다');
      expect(conn.value, 'open');
      expect(s.ownsServer, isFalse);
      conn.value = 'down';
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(restarts, 1, reason: '남의 서버는 다시 띄우지 않는다');
    });

    test('간격은 1초, 2초, 5초 순서', () {
      expect(ServerSupervisor.defaultRestartDelays, const [
        Duration(seconds: 1),
        Duration(seconds: 2),
        Duration(seconds: 5),
      ]);
    });
  });
}

/// 앱이 띄운 서버인지만 바꿔 끼운다.
class _OwningSupervisor extends ServerSupervisor {
  _OwningSupervisor({
    required this.owns,
    super.loadRuntime,
    super.locate,
    super.ops,
    super.restartDelays,
    super.restartWindow,
    super.now,
  });
  final bool owns;

  @override
  bool get ownsServer => owns;
}

/// 리스너 수만 센다.
class _CountingListenable implements Listenable {
  int listeners = 0;

  @override
  void addListener(VoidCallback listener) => listeners++;

  @override
  void removeListener(VoidCallback listener) => listeners--;
}
