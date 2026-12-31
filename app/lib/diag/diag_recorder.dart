// 진단 기록: 회사 PC처럼 여기서 재현되지 않는 터미널 문제를 숫자로만 잡는다.
// 메모리에만 세고 파일에 쓰지 않는다. 글자·출력 내용·경로·이름은 담지 않는다.
// 예외: [DiagRecorder.traceTerminal]을 켜고 기록하면 포커스된 터미널 출력도 [TerminalTrace]에 모은다(DESIGN.md 7장 10).
// 기록 중이 아니면 훅은 바로 돌아간다.
// 멈춤(250ms 타이머가 100ms 넘게 늦음)마다 그 창 안에서 UI 스레드가 한 일([DiagWork])의 시간·횟수·바이트와
// 창 사건([DiagEvent]), 메모리 변화를 붙여 남긴다. 무엇을 하다 멈췄는지 회사 PC에서 묻지 않고 알기 위해서다.

import 'dart:async';
import 'dart:io' show Platform, ProcessInfo;
import 'dart:ui' show KeyData, PointerDataPacket;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;

import '../api/pty_control.dart';
import '../ui/frame_cost.dart';
import 'isolate_beat.dart';
import 'keyboard_layout.dart';
import 'terminal_trace.dart';
import 'timeline.dart';
export 'timeline.dart';

/// 요약 첫 줄의 환경.
class DiagEnv {
  const DiagEnv({required this.appVersion, required this.os, required this.locale, required this.dpr});
  final String appVersion;
  final String os;
  final String locale;
  final double dpr;
}

/// Windows 11도 레지스트리 이름은 "Windows 10"이라 빌드 번호(22000 이상)로 고쳐 적는다.
String osLabel(String version) {
  final build = int.tryParse(RegExp(r'\(Build (\d+)\)').firstMatch(version)?.group(1) ?? '');
  if (build == null || build < 22000) return version;
  return version.replaceFirst('Windows 10', 'Windows 11');
}

/// 멈춤 동안 UI 스레드가 한 일. 잰 곳에서 [DiagRecorder.work]로 알린다.
enum DiagWork {
  /// 프레임 하나(build·layout·paint).
  frame,

  /// 서버 `/ws` 메시지 하나 처리(JSON 풀기와 그 처리. 바로 넘긴 터미널 쓰기도 들어 있다).
  ws,

  /// 터미널에 출력 쓰기(xterm이 글자를 푸는 일).
  term,

  /// 서버 REST 응답 JSON 풀기.
  http,

  /// 설정 파일처럼 UI 스레드에서 바로 읽는 파일.
  io,

  /// 마우스·키 이벤트와 IME 값 처리(프레임 밖에서 도는 입력).
  input,

  /// Windows 런너 호출(알림·트레이·창). 런너가 UI와 같은 스레드에서 처리하므로 답이 올 때까지가 멈춘 몫이다.
  native;

  String get label => name;
}

/// 프레임을 그리게 만든 것. 앞 프레임 뒤로 알린 것을 다음 프레임에 붙인다.
/// Windows Flutter는 프레임마다 창 전체를 다시 그리므로, 그리기가 무거운 PC에서는 프레임 수를 줄여야 한다.
enum DiagCause {
  /// 움직이는 펫 한 장.
  pet,

  /// 불러오는 중·작업 중 고리 한 단계, 파노라마 작업 별 반짝임 한 단계(같은 `BeatClock`).
  spinner,

  /// "N초 전" 같은 시간 표시(1초마다).
  clock,

  /// 보이는 터미널에 출력을 씀.
  term,

  /// 보드 상태가 바뀌어 다시 빌드(서버 이벤트·REST 응답).
  board,

  /// 마우스·키 입력(호버 포함).
  input,

  /// IME 조합·확정 값이 바뀜(엔진이 키 이벤트와 따로 보낸다).
  ime,
}

/// Windows 메시지 번호 → 이름(진단 요약에 쓰는 것만). 나머지는 16진수.
const _winMessages = {
  0x0005: 'WM_SIZE',
  0x0006: 'WM_ACTIVATE',
  0x000F: 'WM_PAINT',
  0x001A: 'WM_SETTINGCHANGE',
  0x001C: 'WM_ACTIVATEAPP',
  0x003D: 'WM_GETOBJECT',
  0x004A: 'WM_COPYDATA',
  0x0051: 'WM_INPUTLANGCHANGE',
  0x007E: 'WM_DISPLAYCHANGE',
  0x0086: 'WM_NCACTIVATE',
  0x00A1: 'WM_NCLBUTTONDOWN',
  0x010D: 'WM_IME_STARTCOMPOSITION',
  0x010E: 'WM_IME_ENDCOMPOSITION',
  0x010F: 'WM_IME_COMPOSITION',
  0x0100: 'WM_KEYDOWN',
  0x0102: 'WM_CHAR',
  0x0112: 'WM_SYSCOMMAND',
  0x0113: 'WM_TIMER',
  0x0200: 'WM_MOUSEMOVE',
  0x0201: 'WM_LBUTTONDOWN',
  0x0216: 'WM_MOVING',
  0x0218: 'WM_POWERBROADCAST',
  0x0219: 'WM_DEVICECHANGE',
  0x0231: 'WM_ENTERSIZEMOVE',
  0x0281: 'WM_IME_SETCONTEXT',
  0x0282: 'WM_IME_NOTIFY',
  0x02E0: 'WM_DPICHANGED',
  0x0400: 'WM_USER',
};

/// 런너가 잰, 100ms 넘게 걸린 Windows 메시지 하나.
class DiagWinMessage {
  const DiagWinMessage({
    required this.atMs,
    required this.ms,
    required this.msg,
    required this.window,
    required this.sent,
  });
  final int atMs;
  final int ms;
  final int msg;

  /// 앱 창(true)인지 엔진 작업 창(false, Dart 일·GC)인지.
  final bool window;

  /// 다른 곳이 보낸 메시지(SendMessage: IME·접근성·다른 프로그램)인지.
  final bool sent;

  String toText(String Function(int ms) at) {
    final name = _winMessages[msg] ?? '0x${msg.toRadixString(16)}';
    return '${ms}ms $name ${window ? 'win' : 'task'}${sent ? ' sent' : ''} @${at(atMs)}';
  }
}

/// 멈춤 창 안에서 센 사건(횟수만).
enum DiagEvent {
  /// 위 줄을 끌어 창 옮기기·위 가장자리 크기 바꾸기 시작(Windows가 그동안 메시지 루프를 잡는다).
  drag,

  /// 창 크기·배율 바뀜.
  resize,

  /// 포커스·보임 바뀜.
  lifecycle,

  /// 터미널을 지우고 다시 받음(세션 바꾸기·다시 연결).
  reset,

  /// 서버 연결이 다시 열려 보던 터미널을 모두 다시 받음.
  reconnect;

  String get label => this == lifecycle ? 'focus' : name;
}

/// 멈춤 하나. [atMs]는 기록 시작부터 멈춘 창이 시작된 때.
class DiagStall {
  DiagStall._(this.atMs, this.lagMs, this.us, this.count, this.bytes, this.events, this.memDeltaMb);
  final int atMs;
  final int lagMs;
  final List<int> us;
  final List<int> count;
  final List<int> bytes;
  final List<int> events;
  final int? memDeltaMb;

  /// 이 멈춤과 겹친 보조 isolate 박자의 가장 긴 지연(ms). 기록을 끝낼 때 채운다.
  int isoMs = 0;

  /// 이 멈춤 구간의 CPU·폴트(런너가 100ms마다 쌓은 값). 런너가 없거나 아직 못 쟀으면 null.
  DiagStallCpu? cpu;

  int get otherMs {
    final measured = us.fold<int>(0, (a, b) => a + b) ~/ 1000;
    return lagMs > measured ? lagMs - measured : 0;
  }

  String toText() {
    String two(int n) => n.toString().padLeft(2, '0');
    final at = Duration(milliseconds: atMs);
    final parts = ['stall ${lagMs}ms @${two(at.inMinutes)}:${two(at.inSeconds % 60)}'];
    for (final k in DiagWork.values) {
      final n = count[k.index];
      if (n == 0) continue;
      final b = bytes[k.index];
      parts.add('${k.label} ${us[k.index] ~/ 1000}ms${b > 0 ? ' ($n, ${_size(b)})' : ''}');
    }
    for (final e in DiagEvent.values) {
      final n = events[e.index];
      if (n > 0) parts.add('${e.label} $n');
    }
    if (isoMs > 0) parts.add('iso ${isoMs}ms');
    parts.add('other ${otherMs}ms');
    final mem = memDeltaMb;
    if (mem != null && mem != 0) parts.add('mem ${mem > 0 ? '+' : ''}${mem}MB');
    final c = cpu;
    if (c != null) {
      parts
        ..add('cpu sys ${c.sys}% app ${c.appMs}ms srv ${c.serverMs}ms')
        ..add('faults ${c.faults}');
    }
    return parts.join(' · ');
  }

  static String _size(int b) {
    if (b < 1024) return '${b}B';
    if (b < 1024 * 1024) return '${b ~/ 1024}KB';
    return '${(b / (1024 * 1024)).toStringAsFixed(1)}MB';
  }
}

/// 세션 시작 하나. 시간은 요청을 보낸 때부터 ms, 모르면 null.
/// 응답이 늦으면 서버(worktree·spawn), 첫 출력이 늦으면 claude 프로세스가 뜨는 것, 첫 hook이 늦으면 claude가
/// 설정·MCP·플러그인을 읽는 것이다.
class DiagLaunch {
  DiagLaunch._(this.atMs, this.atOnce);
  final int atMs;

  /// 이 세션을 포함해 동시에 시작 요청 중이던 수.
  final int atOnce;
  int? respMs, outMs, hookMs;
  bool failed = false;

  String toText(String Function(int ms) at) {
    String ms(int? v) => v == null ? '-' : '${v}ms';
    if (failed) return 'launch @${at(atMs)} · failed ${ms(respMs)} · at once $atOnce';
    return 'launch @${at(atMs)} · resp ${ms(respMs)} · out ${ms(outMs)} · hook ${ms(hookMs)} · at once $atOnce';
  }
}

/// 세션 탭 전환 하나: 전환(누름)부터 그 프레임을 다 그릴 때까지(vsync 대기 포함)와 그중 터미널 몫.
/// 터미널은 전환마다 그리는 객체를 새로 만든다(숨겨 둔 탭도 글자 버퍼만 이어 쓴다). 나머지는 위젯 빌드·다른 칸.
class DiagSwitch {
  DiagSwitch._(this.atMs, this._startUs);
  final int atMs;
  final int _startUs;
  int frameUs = 0, layoutUs = 0, paintUs = 0;

  /// 터미널을 어떻게 얻었는지: `warm`(칸 뒤에 붙여 둔 그리기 객체째), `kept`(숨겨 둔 터미널만), `new`.
  /// null이면 터미널이 없는 전환(팀 채널 등).
  String? how;
  int cols = 0, rows = 0;

  /// 보이는 화면의 ASCII 밖 글자 수(한글 등). 글자 모양 캐시가 빈 채로 그리는 양.
  int wide = 0;

  String toText(String Function(int ms) at) {
    int ms(int us) => (us / 1000).round();
    final head = 'switch ${ms(frameUs)}ms @${at(atMs)}';
    final k = how;
    if (k == null) return '$head · no terminal';
    final other = frameUs - layoutUs - paintUs;
    return '$head · term layout ${ms(layoutUs)}ms paint ${ms(paintUs)}ms · other ${ms(other < 0 ? 0 : other)}ms'
        ' · $k ${cols}x$rows · wide $wide';
  }
}

/// 멈춤 한 구간을 덮는 두 링 표본 사이 값([DiagRecorder.procWindow]). 5초 평균은 짧은 멈춤을 묻어 버린다:
/// 8코어에서 앱이 300ms 동안 코어 하나를 다 써도 5초 평균으로는 1%가 안 된다.
/// 앱 CPU가 멈춘 시간만큼 높으면 앱이 일했다(GC 등), 낮고 폴트가 많으면 메모리를 다시 읽었다, 둘 다 낮고
/// 시스템이 바쁘면 다른 프로그램 탓이다.
class DiagStallCpu {
  DiagStallCpu(List<int> v) : ms = v[0], total = v[1], busy = v[2], app = v[3], server = v[4], faults = v[5];
  static const length = 6;

  /// 구간 길이(ms). CPU는 100ns.
  final int ms, total, busy, app, server, faults;

  int get sys => DiagProc._pct(busy, total);
  int get appMs => app ~/ 10000;
  int get serverMs => server ~/ 10000;
}

/// 런너가 잰 누적값 한 번 ([DiagRecorder.procSample]).
/// CPU는 100ns 단위: 시스템 idle·kernel(idle 포함)·user, 앱, 서버. [treeCpu]는 서버 아래 프로세스(claude·hook·git)의
/// 지난 표본 뒤 증가분(끝난 프로세스의 몫은 빠진다). 메모리는 바이트, 폴트는 앱의 누적 페이지 폴트 수.
class _ProcRaw {
  _ProcRaw(List<int> v, this.atMs)
    : idle = v[0],
      kernel = v[1],
      user = v[2],
      app = v[3],
      privateBytes = v[4],
      wsBytes = v[5],
      faults = v[6],
      server = v[7],
      treeCpu = v[8],
      claude = v[9];

  static const length = 11;
  final int atMs, idle, kernel, user, app, privateBytes, wsBytes, faults, server, treeCpu, claude;
}

/// 표본 사이 한 구간: CPU는 PC 전체(모든 코어) 대비 %, 메모리는 구간 끝 MB.
/// 시스템이 바쁜데 앱·서버·세션이 한가하면 다른 프로그램이 CPU를 쓴 것이다.
/// working set만 줄고 private는 그대로면 Windows가 메모리를 회수한 것이고, 그 뒤 폴트가 몰린다.
class DiagProc {
  const DiagProc({
    required this.atMs,
    required this.ms,
    required this.total,
    required this.busy,
    required this.appCpu,
    required this.serverCpu,
    required this.treeCpu,
    required this.claude,
    required this.privateMb,
    required this.wsMb,
    required this.faults,
  });

  final int atMs;

  /// 구간 길이(ms).
  final int ms;

  /// CPU 시간(100ns): 전체·바쁨·앱·서버·세션.
  final int total, busy, appCpu, serverCpu, treeCpu;
  final int claude;
  final int privateMb, wsMb;

  /// 구간 동안 앱의 페이지 폴트 수.
  final int faults;

  static int _pct(int part, int total) => total <= 0 ? 0 : (part * 100 / total).round().clamp(0, 100);
  int get sys => _pct(busy, total);
  int get app => _pct(appCpu, total);
  int get server => _pct(serverCpu, total);
  int get sessions => _pct(treeCpu, total);
  double get faultsPerSec => ms <= 0 ? 0 : faults * 1000 / ms;
}

String _perSec(double n) {
  if (n < 1000) return '${n.round()}/s';
  final k = n / 1000;
  return '${k >= 10 ? k.round() : k.toStringAsFixed(1)}k/s';
}

/// 멈춘 창 하나에 쌓는 값.
class _Window {
  final us = List.filled(DiagWork.values.length, 0);
  final count = List.filled(DiagWork.values.length, 0);
  final bytes = List.filled(DiagWork.values.length, 0);
  final events = List.filled(DiagEvent.values.length, 0);
  int? rssMb;

  void clear(int? rss) {
    us.fillRange(0, us.length, 0);
    count.fillRange(0, count.length, 0);
    bytes.fillRange(0, bytes.length, 0);
    events.fillRange(0, events.length, 0);
    rssMb = rss;
  }
}

/// 앱 창 사건을 본다(포커스·보임, 크기·배율).
class _WindowWatch with WidgetsBindingObserver {
  _WindowWatch(this.on);
  final void Function(DiagEvent) on;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => on(DiagEvent.lifecycle);

  @override
  void didChangeMetrics() => on(DiagEvent.resize);
}

/// [끝내기] 때 보여 줄 숫자 묶음.
class DiagSummary {
  final timeline = Timeline();
  CaptureMode mode = CaptureMode.daily;
  double refreshHz = 0;
  int cpuTicks = 0, totalTicks = 0;
  double get avgApp => totalTicks == 0 ? 0 : 100 * cpuTicks / totalTicks;
  DiagSummary._(this.env);
  final DiagEnv env;
  Duration elapsed = Duration.zero;
  int commits = 0;
  int chars = 0;
  int doubleSend = 0;
  int diverged = 0;
  int bsPty = 0;
  int bsIme = 0;
  int rowJump = 0;

  /// 기록 중 시작한 세션. 오래 켜 두어도 [keepLaunches]개까지만.
  final launches = <DiagLaunch>[];
  static const keepLaunches = 20;

  /// 탭 전환마다 프레임 끝까지 ms(최근 [keepSwitchMs]개)와 가장 느린 [keepSwitches]개.
  final switchMs = <int>[];
  final slowSwitches = <DiagSwitch>[];
  int switchCount = 0;
  static const keepSwitchMs = 1000;
  static const keepSwitches = 8;

  List<String> _switchLines(String Function(int ms) at) {
    if (switchCount == 0) return const [];
    final l = [...switchMs]..sort();
    return [
      'switch $switchCount · p50 ${l[((l.length - 1) * .5).round()]}ms · max ${l.last}ms',
      for (final w in slowSwitches) w.toText(at),
    ];
  }

  /// 세션이 끝나거나 실패한 때와 종료 코드(최근 것부터 [keepEnded]개, 앱 진단 화면과 같은 글).
  static const keepEnded = 10;
  List<String> _endedLines(String Function(int ms) at) => [
    for (final e in timeline.sessionEvents.where((e) => e.status.isFinished).toList().reversed.take(keepEnded))
      'session @${at(e.at)} · ${e.label}',
  ];

  /// 줄 튐 가운데 조합 중 PTY 출력이 온 뒤 튄 것, 가장 많이 튄 줄 수.
  int rowJumpAfterOut = 0;
  int rowJumpRowsMax = 0;
  int cursorHidden = 0;
  int sizeMismatch = 0;

  /// 서버에 알린 크기가 잠깐 바뀌었다 돌아온 횟수와 마지막 것([DiagRecorder.sizeSent]).
  int sizeBounces = 0;
  (int, String)? lastBounce;
  final keyboards = <String>[];
  int displays = 0;
  int dprChanges = 0;
  String? term;
  int resizes = 0;
  int shrinks = 0;
  int shrinkChars = 0;
  int attach = 0;
  int detach = 0;
  int dropped = 0;
  int updates = 0;
  int composingMid = 0;
  int composingMulti = 0;
  int caretNotEnd = 0;
  int atEdge = 0;
  final echoMs = <int>[];
  int clears = 0;
  int clearsComposing = 0;
  int syncs = 0;
  int syncsComposing = 0;
  int terminalResets = 0;

  /// 서버 연결이 다시 열린 횟수(보던 터미널이 있을 때만). [terminalResets] 중 이 때문인 것을 가른다.
  int reconnects = 0;

  /// 창이 오래 숨어 터미널을 모두 뗀 횟수. 그때 화면 지우기는 [terminalResets]에 넣지 않는다.
  int hiddenDetaches = 0;
  int stalls = 0;
  int backgroundStalls = 0, backgroundMaxMs = 0;
  int syncMarkers = 0;
  int? maxStallMs;
  int frames = 0;
  int slowFrames = 0;
  int maxFrameMs = 0;

  /// GPU 쪽 그리기(raster) 시간 합. 사양이 낮은 PC에서 작업 중 고리 같은 상시 그리기가 얼마나 무거운지 본다.
  int rasterUs = 0;
  int maxRasterUs = 0;

  /// UI 스레드(build·layout·paint) 시간 합. raster가 아니라 이쪽이 길면 GPU가 아니라 앱 일이 무겁다.
  int buildUs = 0;
  int maxBuildUs = 0;

  /// 펫·로딩 고리·"N초"가 같이 듣는 박자([Beat])가 뛴 수. 듣는 쪽이 다시 그리면 창 전체를 한 번 그린다.
  int beats = 0;

  /// 그리기가 무거운 PC로 보고 펫 장 수를 줄인 동안 그린 프레임 수([FrameCost]).
  int heavyFrames = 0;
  int? memStartMb;
  int? memMaxMb;
  int? memEndMb;
  int memMaxAtMs = 0;

  /// 메모리가 마지막으로 남긴 값보다 100MB 넘게 오를 때마다 (때 ms, MB, 붙어 있던 터미널 수).
  final memRise = <(int, int, int?)>[];

  /// 터미널 줄 버퍼 추정치가 가장 컸던 때(바이트, 터미널 수, ms).
  int termBufferMaxBytes = 0, termBufferMaxCount = 0, termBufferMaxAtMs = 0;

  /// raster가 100ms 넘은 프레임 (raster ms, 때 ms). 긴 순으로 [_keepSpikes]개.
  final rasterSpikes = <(int, int)>[];

  /// 프레임을 그리게 만든 것별 프레임 수([DiagCause] 순서)와, 알린 것이 없던 프레임 수.
  final causeFrames = List.filled(DiagCause.values.length, 0);
  int noCauseFrames = 0;

  /// 앱 창의 가장 큰 물리 픽셀 크기. 프레임마다 창 전체를 다시 그리므로 그리기 비용이 이 넓이에 비례한다.
  int windowW = 0;
  int windowH = 0;

  /// 기록 동안 받은 양 전부([DiagWork] 순서): 횟수와 바이트. 많을수록 GC가 치울 것도 많다.
  final totalCount = List.filled(DiagWork.values.length, 0);
  final totalBytes = List.filled(DiagWork.values.length, 0);

  /// 런너가 잰 100ms 넘은 Windows 메시지 수와 긴 것 몇 개. 런너가 없으면(테스트·macOS) null.
  /// 창 끌기·크기 조절 중(Windows가 메시지 루프를 잡는 동안) 느렸던 것은 [winDrag]로 따로 센다.
  int? winSlow;
  int winDrag = 0;
  List<DiagWinMessage> winMessages = const [];

  /// 100ms 넘은 멈춤 전부에서 종류별로 잰 일의 합(µs)과 못 잰 몫(ms).
  final stallWorkUs = List.filled(DiagWork.values.length, 0);
  int stallOtherMs = 0;

  /// 보조 isolate 박자의 가장 긴 지연과 100ms 넘은 횟수. 박자를 돌리지 않았으면 null.
  int? isoMaxMs;
  int isoOver = 0;

  // 상세 구간이 순환해도 전체 평균과 최고치는 보존한다.
  int _intervals = 0, _busyCount = 0, _ms = 0, _faults = 0;
  DiagProc? _latest, _topFaults;
  final _sums = <String, int>{}, _peaks = <String, (int, int)>{};
  void _addInterval(DiagProc p) {
    _latest = p;
    _intervals++;
    totalTicks += p.total;
    cpuTicks += p.appCpu;
    _ms += p.ms;
    _faults += p.faults;
    if (p.sys > 80) _busyCount++;
    if (_topFaults == null || p.faultsPerSec > _topFaults!.faultsPerSec) _topFaults = p;
    void add(String key, int ticks, int pct) {
      _sums[key] = (_sums[key] ?? 0) + ticks;
      if (pct > (_peaks[key]?.$1 ?? -1)) _peaks[key] = (pct, p.atMs);
    }

    add('sys', p.busy, p.sys);
    add('app', p.appCpu, p.app);
    add('server', p.serverCpu, p.server);
    add('sessions', p.treeCpu, p.sessions);
  }

  _ProcRaw? _procFirst;
  int claudeMax = 0;
  int cores = 0;
  int? privateMaxMb, wsMinMb;
  int privateMaxAtMs = 0, wsMinAtMs = 0;

  void _addRaw(_ProcRaw r) {
    _procFirst ??= r;
    if (r.claude > claudeMax) claudeMax = r.claude;
    final priv = (r.privateBytes / (1024 * 1024)).round();
    final ws = (r.wsBytes / (1024 * 1024)).round();
    if (privateMaxMb == null || priv > privateMaxMb!) {
      privateMaxMb = priv;
      privateMaxAtMs = r.atMs;
    }
    if (wsMinMb == null || ws < wsMinMb!) {
      wsMinMb = ws;
      wsMinAtMs = r.atMs;
    }
  }

  /// 가장 긴 멈춤 [keepStalls]개, 긴 순서.
  final stallLog = <DiagStall>[];
  static const keepStalls = 10;

  /// 터미널 출력 기록([DiagRecorder.traceTerminal]을 켰을 때). 파일 저장은 화면 쪽이 하고 결과를 [traceNote]에 적는다.
  TerminalTrace? trace;
  String? traceNote;

  /// 저장한 파일 경로. 저장하지 못했으면 null.
  String? tracePath;

  void addStall(DiagStall st) {
    for (final k in DiagWork.values) {
      stallWorkUs[k.index] += st.us[k.index];
    }
    stallOtherMs += st.otherMs;
    stallLog
      ..add(st)
      ..sort((a, b) => b.lagMs.compareTo(a.lagMs));
    if (stallLog.length > keepStalls) stallLog.removeLast();
  }

  String toText() {
    String two(int n) => n.toString().padLeft(2, '0');
    final t = '${two(elapsed.inMinutes)}:${two(elapsed.inSeconds % 60)}';
    final max = frames == 0 ? '-' : '${maxFrameMs}ms';
    String at(int ms) {
      final d = Duration(milliseconds: ms);
      return '${two(d.inMinutes)}:${two(d.inSeconds % 60)}';
    }

    final rise = [for (final (ms, mb, terms) in memRise) '$mb@${at(ms)}${terms == null ? '' : ' (terms $terms)'}'];
    final mem = memStartMb == null
        ? '-'
        : '$memStartMb→$memMaxMb@${at(memMaxAtMs)}→${memEndMb}MB${rise.isEmpty ? '' : ' · rise ${rise.join(' · ')}'}';
    final spikes = [for (final (ms, atMs) in rasterSpikes) '$ms@${at(atMs)}'];
    final kb = keyboards.isEmpty ? '-' : keyboards.join('/');
    final stall = maxStallMs == null ? '-' : '${maxStallMs}ms';
    return [
      'pitwall diag ${env.appVersion} · ${env.os} · dpr ${env.dpr} · ${env.locale} · $t',
      'keyboard $kb · displays $displays · dpr-changes $dprChanges · term ${term ?? '-'} · resizes $resizes',
      'ime commits $commits · chars $chars · double-send $doubleSend · diverged $diverged',
      'ime shrink $shrinks ($shrinkChars chars) · attach $attach · detach $detach · dropped $dropped',
      'ime updates $updates · composing-mid $composingMid · composing-multi $composingMulti · caret-not-end $caretNotEnd',
      'backspace pty $bsPty · ime $bsIme',
      'composing row-jump $rowJump${rowJump > 0 ? ' (after output $rowJumpAfterOut, rows max $rowJumpRowsMax)' : ''}'
          ' · cursor-hidden $cursorHidden · at-edge $atEdge',
      'echo ${_echo()} (n ${echoMs.length})',
      'output clear $clears (composing $clearsComposing) · sync $syncs (composing $syncsComposing) · terminal-reset $terminalResets (reconnect $reconnects)'
          '${hiddenDetaches == 0 ? '' : ' · hidden-detach $hiddenDetaches'}',
      'size-mismatch $sizeMismatch · bounce $sizeBounces${lastBounce == null ? '' : ' (${lastBounce!.$2} @${at(lastBounce!.$1)})'}',
      'frames $frames · slow(${refreshHz > 0 ? '${refreshHz.round()}Hz' : '>16ms'}) $slowFrames · max $max · stall max $stall (>100ms $stalls)'
          '${backgroundStalls == 0 ? '' : ' · background $backgroundStalls (max ${backgroundMaxMs}ms)'}',
      'memory $mem'
          '${termBufferMaxBytes == 0 ? '' : ' · term buffers max ${DiagStall._size(termBufferMaxBytes)}@${at(termBufferMaxAtMs)} (terms $termBufferMaxCount)'}',
      'raster ${_raster()} · build ${_build()} · fps ${_fps()} · beats $beats · heavy ${_heavy()}'
          '${spikes.isEmpty ? '' : ' · spikes ${spikes.join(' ')}'}',
      'stall work ${_stallWork()}',
      for (final st in stallLog) st.toText(),
      'draw ${_causes()} · window ${windowW}x$windowH',
      'traffic ws ${totalCount[DiagWork.ws.index]} (${DiagStall._size(totalBytes[DiagWork.ws.index])})'
          ' · term ${DiagStall._size(totalBytes[DiagWork.term.index])}'
          ' · http ${totalCount[DiagWork.http.index]} (${DiagStall._size(totalBytes[DiagWork.http.index])})',
      if (timeline.wsTypes.isNotEmpty) 'ws types ${timeline.wsTypesText(DiagStall._size)}',
      if (winSlow case final n?)
        'win32 slow $n${winDrag > 0 ? ' (drag $winDrag)' : ''}${[for (final m in winMessages) ' · ${m.toText(at)}'].join()}',
      ..._procLines(at),
      for (final l in launches) l.toText(at),
      ..._switchLines(at),
      ..._endedLines(at),
      ?traceNote,
    ].join('\n');
  }

  /// CPU 한 줄, 메모리 한 줄. 표본 구간이 없으면 없다.
  List<String> _procLines(String Function(int ms) at) {
    final first = _procFirst;
    final last = _latest;
    if (last == null || first == null) return const [];
    String part(String key) {
      final (pct, time) = _peaks[key]!;
      return '$key avg ${DiagProc._pct(_sums[key]!, totalTicks)}% · max $pct%@${at(time)}';
    }

    int mb(int b) => (b / (1024 * 1024)).round();
    final ms = _ms, faults = _faults, topFaults = _topFaults!;
    return [
      'cpu cores $cores · ${part('sys')} · busy(>80%) $_busyCount/$_intervals · ${part('app')}'
          ' · ${part('server')} · ${part('sessions')} (claude max $claudeMax)',
      'mem private ${mb(first.privateBytes)}→$privateMaxMb@${at(privateMaxAtMs)}→${last.privateMb}MB'
          ' · ws ${mb(first.wsBytes)}→$wsMinMb@${at(wsMinAtMs)}→${last.wsMb}MB'
          ' · faults avg ${_perSec(ms <= 0 ? 0 : faults * 1000 / ms)} · max ${_perSec(topFaults.faultsPerSec)}@${at(topFaults.atMs)}',
    ];
  }

  String _stallWork() {
    if (stalls == 0) return '-';
    return [
      for (final k in DiagWork.values) '${k.label} ${stallWorkUs[k.index] ~/ 1000}ms',
      'other ${stallOtherMs}ms',
      if (isoMaxMs != null) 'iso max ${isoMaxMs}ms (>100ms $isoOver)',
    ].join(' · ');
  }

  String _causes() =>
      [for (final c in DiagCause.values) '${c.name} ${causeFrames[c.index]}', 'none $noCauseFrames'].join(' · ');

  String _heavy() => frames == 0 ? '-' : '${heavyFrames * 100 ~/ frames}%';
  String _raster() => _avgMax(rasterUs, maxRasterUs);
  String _build() => _avgMax(buildUs, maxBuildUs);

  String _avgMax(int sumUs, int maxUs) {
    if (frames == 0) return '-';
    String ms(int us) => (us / 1000).toStringAsFixed(1);
    return 'avg ${ms(sumUs ~/ frames)}ms · max ${ms(maxUs)}ms';
  }

  /// 기록한 동안의 평균 초당 프레임. 가만히 둔 창이면 상시 그리기(고리·펫) 박자가 보인다.
  String _fps() => elapsed.inMilliseconds <= 0 ? '-' : (frames * 1000 / elapsed.inMilliseconds).toStringAsFixed(1);

  String _echo() {
    if (echoMs.isEmpty) return '-';
    final l = [...echoMs]..sort();
    int at(double q) => l[((l.length - 1) * q).round()];
    return 'p50 ${at(0.5)}ms · p95 ${at(0.95)}ms';
  }
}

class DiagRecorder extends ChangeNotifier {
  DiagRecorder({
    DateTime Function()? clock,
    void Function(TimingsCallback)? addTimings,
    void Function(TimingsCallback)? removeTimings,
    int Function()? rss,
    bool Function()? windowActive,
    String Function()? keyboard,
    int Function()? displays,
    double Function()? viewDpr,
    (int, int) Function()? viewSize,
    VoidCallback Function(void Function(int us) onFrame)? hookFrames,
    VoidCallback Function(void Function(DiagEvent) on)? watchWindow,
    VoidCallback Function(void Function(int us) onInput)? hookInput,
    VoidCallback Function(void Function(int epochMs, int lagMs) onLag)? isolateBeat,
    int Function()? cores,
    void Function(VoidCallback)? afterFrame,
    this.memoryEvery = const Duration(seconds: 5),
  }) : _afterFrame = afterFrame ?? ((f) => SchedulerBinding.instance.addPostFrameCallback((_) => f())),
       _cores = cores ?? (() => Platform.numberOfProcessors),
       _hookFrames = hookFrames ?? _hookDispatcherFrames,
       _hookInput = hookInput ?? _hookDispatcherInput,
       _isolateBeat = isolateBeat ?? startIsolateBeat,
       _watchWindow = watchWindow ?? _watchBinding,
       _clock = clock ?? DateTime.now,
       _keyboard = keyboard ?? keyboardLayout,
       _displays = displays ?? (() => PlatformDispatcher.instance.displays.length),
       _viewDpr = viewDpr ?? (() => PlatformDispatcher.instance.views.firstOrNull?.devicePixelRatio ?? 0),
       _viewSize = viewSize ?? _firstViewSize,
       _addTimings = addTimings ?? ((c) => SchedulerBinding.instance.addTimingsCallback(c)),
       _removeTimings = removeTimings ?? ((c) => SchedulerBinding.instance.removeTimingsCallback(c)),
       _windowActive = windowActive ?? (() => WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed),
       _rss = rss ?? (() => ProcessInfo.currentRss);

  final DateTime Function() _clock;
  final void Function(VoidCallback) _afterFrame;
  final void Function(TimingsCallback) _addTimings;
  final void Function(TimingsCallback) _removeTimings;
  final bool Function() _windowActive;
  final int Function() _rss;

  /// 논리 코어 수. CPU %는 PC 전체 대비라, 코어 하나를 다 쓰면 100/코어 수 %다.
  final int Function() _cores;
  final String Function() _keyboard;
  final int Function() _displays;
  final double Function() _viewDpr;
  final (int, int) Function() _viewSize;

  static (int, int) _firstViewSize() {
    final s = PlatformDispatcher.instance.views.firstOrNull?.physicalSize;
    return s == null ? (0, 0) : (s.width.round(), s.height.round());
  }

  /// 앞 프레임 뒤로 알린 것([DiagCause] 비트).
  int _causes = 0;
  final Duration memoryEvery;

  /// 지금 화면이나 숨은 탭으로 붙어 있는 터미널 수. 메모리가 오를 때 함께 남긴다(앱이 연결한다).
  int Function()? liveTerminals;

  /// 살아 있는 터미널 수와 줄 버퍼 추정 바이트(앱이 연결한다). 표본마다 가장 큰 값을 남긴다.
  (int, int) Function()? terminalBuffers;

  /// 런너에 CPU·메모리 누적값을 묻는다([_ProcRaw] 순서). 없거나 null을 주면 재지 않는다(앱이 연결한다).
  Future<List<int>?> Function()? procSample;
  _ProcRaw? _procPrev;
  bool _procAsking = false;

  /// 런너에 [from, to](epoch ms) 구간의 CPU·폴트를 묻는다([DiagStallCpu] 순서). 앱이 연결한다.
  Future<List<int>?> Function(int fromMs, int toMs)? procWindow;
  int _windowAsking = 0;

  /// 멈춤이 몰려도 런너 호출은 이만큼까지만 겹친다.
  static const _windowMaxAsking = 4;
  final VoidCallback Function(void Function(int us) onFrame) _hookFrames;
  final VoidCallback Function(void Function(DiagEvent) on) _watchWindow;
  final VoidCallback Function(void Function(int us) onInput) _hookInput;
  final VoidCallback Function(void Function(int epochMs, int lagMs) onLag) _isolateBeat;
  VoidCallback? _unhookInput;
  VoidCallback? _stopIsolateBeat;

  /// 보조 박자가 늦은 때(기록 시작부터 ms)와 늦은 ms. 오래 켜 두어도 [_keepIsoLags]개까지만.
  final _isoLags = <(int, int)>[];
  int _isoMaxMs = 0;
  int _isoOver = 0;
  static const _keepIsoLags = 5000;
  VoidCallback? _unhookFrames;
  VoidCallback? _unwatchWindow;
  final _win = _Window();
  Timer? _memTimer;
  Timer? _stallTimer;
  DateTime? _lastTick;
  double? _dpr;
  final _waitingContent = <Object, DateTime>{};
  final _pending = <Object, DateTime>{};
  final _warned = <Object>{};

  /// 기다리는 보냄이 답이 없을 수 있는 키(백스페이스·방향키·Tab…)인 칸. 빈 프롬프트에서는 화면에 아무것도 오지 않는다.
  final _silent = <Object>{};

  /// 답이 없을 수 있는 키에 이보다 늦게 온 출력은 그 키의 답이 아닌 것으로 본다(다른 출력이 우연히 온 것).
  static const _silentAnswer = Duration(milliseconds: 150);
  final _stages = <Object, Map<InputStage, int>>{};
  /// [pane]의 입력이 [stage]에 닿았다. 그 시각(us)을 돌려준다(기록 중이 아니면 -1).
  int inputStage(Object pane, InputStage stage) {
    if (_s == null) return -1;
    if (_stages.length >= 128 && !_stages.containsKey(pane)) _stages.remove(_stages.keys.first);
    final at = elapsed.inMicroseconds;
    _stages.putIfAbsent(pane, () => {})[stage] = at;
    return at;
  }

  /// [inputStage]가 [at]에 남긴 단계가 아직 보내지지 않았으면 지운다. 아무것도 보내지 않는 키(한/영, Shift)의
  /// 시각이 다음 입력의 대기 시간에 붙지 않게.
  void dropInputStage(Object pane, InputStage stage, int at) {
    final stages = _stages[pane];
    if (stages == null || stages[stage] != at) return;
    stages.remove(stage);
    if (stages.isEmpty) _stages.remove(pane);
  }

  /// 재고 있는 탭 전환. 그 프레임이 끝나면 null.
  DiagSwitch? get switching => _switch;
  DiagSwitch? _switch;

  /// 세션 탭 전환(크게 보기의 지금 세션이 바뀜). 다음 프레임 끝에서 닫는다.
  void switchBegin() {
    final s = _s;
    if (s == null) return;
    final w = _switch = DiagSwitch._(elapsed.inMilliseconds, elapsed.inMicroseconds);
    _afterFrame(() => _switchDone(w));
  }

  /// 전환한 칸의 터미널: 어떻게 얻었는지([DiagSwitch.how]), 크기, 보이는 넓은 글자 수.
  void switchTerminal({required String how, required int cols, required int rows, required int wide}) {
    final w = _switch;
    if (w == null) return;
    w
      ..how = how
      ..cols = cols
      ..rows = rows
      ..wide = wide;
  }

  /// 전환 프레임에서 터미널 레이아웃·그리기에 쓴 시간.
  void switchWork({int layoutUs = 0, int paintUs = 0}) {
    final w = _switch;
    if (w == null) return;
    w.layoutUs += layoutUs;
    w.paintUs += paintUs;
  }

  void _switchDone(DiagSwitch w) {
    if (identical(_switch, w)) _switch = null;
    final s = _s;
    if (s == null) return;
    w.frameUs = elapsed.inMicroseconds - w._startUs;
    s.switchCount++;
    if (s.switchMs.length >= DiagSummary.keepSwitchMs) s.switchMs.removeAt(0);
    s.switchMs.add((w.frameUs / 1000).round());
    s.slowSwitches
      ..add(w)
      ..sort((a, b) => b.frameUs.compareTo(a.frameUs));
    if (s.slowSwitches.length > DiagSummary.keepSwitches) s.slowSwitches.removeLast();
  }

  final markCount = ValueNotifier<int>(0);
  DiagSummary? get current => _s;
  bool detailed = false;
  int _build = 0, _raster = 0;
  double Function()? refreshRate;
  void mark([Incident type = Incident.manual]) => _s?.timeline.mark(elapsed.inMilliseconds, type);
  void note(Incident type, [int value = 0]) => _s?.timeline.add(elapsed.inMilliseconds, type, value);
  void _expireInputs(DateTime now) {
    for (final entry in _pending.entries) {
      final d = now.difference(entry.value).inMilliseconds;
      if (d >= 2000 && !_silent.contains(entry.key) && _warned.add(entry.key)) note(Incident.missing, d);
    }
  }

  DateTime? _startedAt;
  DiagSummary? _s;
  // 중복 여부만 비교하고 입력 원문은 보관하지 않는다.
  int? _lastKey;
  DateTime? _lastKeyAt;
  int? _composingRow;

  /// 세션 시작: 응답을 기다리는 것(토큰 → 기록), 응답 받은 tag → 기록(첫 hook까지), 응답 전에 온 첫 출력.
  final _launchOpen = <int, DiagLaunch>{};
  final _launchByTag = <int, DiagLaunch>{};
  final _launchEarlyOut = <int, int>{};
  int _launchNext = 0;
  static const _launchKeepTags = 32;
  bool _composingJumped = false;
  bool _composingOut = false;

  static const _doubleSendWindow = Duration(milliseconds: 300);
  static const _slowFrame = Duration(milliseconds: 16);
  static const _stallEvery = Duration(milliseconds: 250);
  static const _stallOver = 100;

  static const _echoKeep = 5000;

  bool get active => _s != null;

  /// 다음 기록부터 포커스된 터미널 출력도 남길지(개발자 칸 [터미널 출력]). 앱이 켜져 있는 동안만 기억한다.
  bool get traceTerminal => _traceTerminal;
  bool _traceTerminal = false;
  set traceTerminal(bool on) {
    if (_traceTerminal == on) return;
    _traceTerminal = on;
    notifyListeners();
  }

  /// 기록 중인 터미널 출력. 꺼져 있거나 기록 중이 아니면 null.
  TerminalTrace? get trace => _trace;
  TerminalTrace? _trace;

  Duration get elapsed {
    final at = _startedAt;
    return at == null ? Duration.zero : _clock().difference(at);
  }

  void start(DiagEnv env) {
    if (active) return;
    _startedAt = _clock();
    _s = DiagSummary._(env);
    _sizeRuns.clear();
    if (_traceTerminal) {
      _trace = TerminalTrace(
        header: {'app': env.appVersion, 'os': env.os, 'locale': env.locale, 'dpr': env.dpr},
        clock: _clock,
      );
    }
    _lastKey = null;
    _lastKeyAt = null;
    _composingRow = null;
    _launchOpen.clear();
    _launchByTag.clear();
    _launchEarlyOut.clear();
    _composingJumped = false;
    _composingOut = false;
    _waitingContent.clear();
    _pending.clear();
    _silent.clear();
    _stages.clear();
    _warned.clear();
    _build = 0;
    _raster = 0;
    _s!.mode = _traceTerminal
        ? CaptureMode.replay
        : detailed
        ? CaptureMode.detail
        : CaptureMode.daily;
    _dpr = null;
    _procPrev = null;
    _procAsking = false;
    _s!.displays = _displays();
    _s!.cores = _cores();
    _addTimings(_onTimings);
    _sample();
    _memTimer = Timer.periodic(detailed || _traceTerminal ? const Duration(seconds: 1) : memoryEvery, (_) => _sample());
    _lastTick = _clock();
    _win.clear(_rssMb());
    _stallTimer = Timer.periodic(_stallEvery, (_) => _tick());
    _causes = 0;
    _unhookFrames = _hookFrames(_frameDone);
    _unwatchWindow = _watchWindow(event);
    _unhookInput = _hookInput((us) {
      cause(DiagCause.input);
      work(DiagWork.input, us);
    });
    _isoLags.clear();
    _isoMaxMs = 0;
    _isoOver = 0;
    final startEpoch = _startedAt!.millisecondsSinceEpoch;
    _stopIsolateBeat = _isolateBeat((epochMs, lag) {
      if (_s == null) return;
      if (lag > _isoMaxMs) _isoMaxMs = lag;
      if (lag > _stallOver) _isoOver++;
      if (_isoLags.length < _keepIsoLags) _isoLags.add((epochMs - startEpoch, lag));
    });
    notifyListeners();
  }

  /// 엔진이 부르는 프레임 시작·끝을 감싸 그 사이 시간을 잰다. 기록을 끝내면 원래대로 돌린다.
  static VoidCallback _hookDispatcherFrames(void Function(int us) onFrame) {
    final pd = PlatformDispatcher.instance;
    final begin = pd.onBeginFrame;
    final draw = pd.onDrawFrame;
    if (begin == null || draw == null) return () {};
    final sw = Stopwatch();
    void wrappedBegin(Duration t) {
      sw
        ..reset()
        ..start();
      begin(t);
    }

    void wrappedDraw() {
      draw();
      onFrame(sw.elapsedMicroseconds);
    }

    pd
      ..onBeginFrame = wrappedBegin
      ..onDrawFrame = wrappedDraw;
    return () {
      if (pd.onBeginFrame == wrappedBegin) pd.onBeginFrame = begin;
      if (pd.onDrawFrame == wrappedDraw) pd.onDrawFrame = draw;
    };
  }

  /// 엔진이 넘기는 마우스·키 이벤트 처리를 감싸 그 시간을 잰다. 기록을 끝내면 원래대로 돌린다.
  static VoidCallback _hookDispatcherInput(void Function(int us) onInput) {
    final pd = PlatformDispatcher.instance;
    final pointer = pd.onPointerDataPacket;
    final key = pd.onKeyData;
    void wrappedPointer(PointerDataPacket p) {
      final sw = Stopwatch()..start();
      pointer?.call(p);
      onInput(sw.elapsedMicroseconds);
    }

    bool wrappedKey(KeyData d) {
      final sw = Stopwatch()..start();
      final handled = key?.call(d) ?? false;
      onInput(sw.elapsedMicroseconds);
      return handled;
    }

    if (pointer != null) pd.onPointerDataPacket = wrappedPointer;
    if (key != null) pd.onKeyData = wrappedKey;
    return () {
      if (pd.onPointerDataPacket == wrappedPointer) pd.onPointerDataPacket = pointer;
      if (pd.onKeyData == wrappedKey) pd.onKeyData = key;
    };
  }

  static VoidCallback _watchBinding(void Function(DiagEvent) on) {
    final w = _WindowWatch(on);
    WidgetsBinding.instance.addObserver(w);
    return () => WidgetsBinding.instance.removeObserver(w);
  }

  int? _rssMb() {
    final b = _rss();
    return b <= 0 ? null : (b / (1024 * 1024)).round();
  }

  /// UI 스레드가 한 일 하나를 알린다. 기록 중이 아니면 아무것도 하지 않는다.
  void work(DiagWork kind, int us, {int bytes = 0}) {
    if (_s == null) return;
    final i = kind.index;
    _win.us[i] += us;
    _win.count[i]++;
    _win.bytes[i] += bytes;
    if (kind == DiagWork.term || kind == DiagWork.ws || kind == DiagWork.input) _s!.timeline.stage(kind.name, us);
    _s!.totalCount[i]++;
    _s!.totalBytes[i] += bytes;
  }

  /// 다음 프레임을 그리게 만들 일을 했다. 기록 중이 아니면 아무것도 하지 않는다.
  void cause(DiagCause c) {
    if (_s == null) return;
    _causes |= 1 << c.index;
  }

  /// 프레임 하나를 다 그렸다(UI 스레드 몫 [us]). 앞 프레임 뒤로 알린 것에 붙인다.
  void _frameDone(int us) {
    final s = _s;
    if (s == null) return;
    work(DiagWork.frame, us);
    if (_causes == 0) {
      s.noCauseFrames++;
    } else {
      for (final c in DiagCause.values) {
        if (_causes & (1 << c.index) != 0) s.causeFrames[c.index]++;
      }
    }
    _causes = 0;
  }

  @visibleForTesting
  void debugFrameDone(int us) => _frameDone(us);

  /// 런너가 잰 느린 Windows 메시지([끝내기] 뒤 런너에서 받아 붙인다). 모양이 다르면 버린다.
  static void attachWinMessages(DiagSummary s, Object? raw) {
    if (raw is! List || raw.length < 2 || raw[0] is! int || raw[1] is! List) return;
    s.winSlow = raw[0] as int;
    if (raw.length > 2 && raw[2] is int) s.winDrag = raw[2] as int;
    s.winMessages = [
      for (final m in raw[1] as List)
        if (m is List && m.length == 5 && m.every((v) => v is int))
          DiagWinMessage(atMs: m[0] as int, ms: m[1] as int, msg: m[2] as int, window: m[3] == 1, sent: m[4] == 1),
    ];
  }

  /// [f]를 기다리고, 기록 중이면 답이 오기까지 걸린 시간을 [kind]로 알린다.
  Future<T> measureAsync<T>(DiagWork kind, Future<T> Function() f) async {
    if (_s == null) return f();
    final from = _clock();
    try {
      return await f();
    } finally {
      work(kind, _clock().difference(from).inMicroseconds);
    }
  }

  /// [f]를 부르고, 기록 중이면 걸린 시간을 [kind]로 알린다.
  T measure<T>(DiagWork kind, T Function() f, {int bytes = 0}) {
    if (_s == null) return f();
    final sw = Stopwatch()..start();
    try {
      return f();
    } finally {
      work(kind, sw.elapsedMicroseconds, bytes: bytes);
    }
  }

  void event(DiagEvent e) {
    if (_s == null) return;
    if (e == DiagEvent.resize) note(Incident.resize);
    if (e == DiagEvent.lifecycle) note(Incident.focus);
    _win.events[e.index]++;
  }

  @visibleForTesting
  void debugTick() => _tick();

  @visibleForTesting
  void debugSample() => _sample();

  /// 지금 창에 쌓인 [kind] 횟수(테스트: 잰 곳이 이어졌는지).
  @visibleForTesting
  int debugWorkCount(DiagWork kind) => _win.count[kind.index];

  @visibleForTesting
  int debugEventCount(DiagEvent e) => _win.events[e.index];

  /// 몇 초마다: 메모리, 키보드 배열, 배율, CPU·메모리 표본([proc]이면).
  void _sample({bool proc = true}) {
    final s = _s;
    if (s == null) return;
    final hz = refreshRate?.call() ?? 0;
    if (hz.isFinite && hz > 0 && hz <= 1000) s.refreshHz = hz;
    memory(_rss());
    if (proc) _askProc();
    final kb = _keyboard();
    if (kb.isNotEmpty && !s.keyboards.contains(kb)) s.keyboards.add(kb);
    final dpr = _viewDpr();
    final (w, h) = _viewSize();
    if (w * h > s.windowW * s.windowH) {
      s.windowW = w;
      s.windowH = h;
    }
    final last = _dpr;
    if (last != null && dpr != last) s.dprChanges++;
    _dpr = dpr;
  }

  /// 서버가 바뀔 때 서로 다른 프로세스의 누적값을 빼지 않는다.
  void serverChanged() {
    _procPrev = null;
    note(Incident.restart);
  }

  /// 런너에 CPU·메모리 누적값을 묻는다. 묻는 중이면 또 묻지 않는다.
  void _askProc() {
    final ask = procSample;
    if (ask == null || _procAsking) return;
    _procAsking = true;
    final s = _s;
    ask().then(
      (v) {
        if (!identical(s, _s) || s == null) return;
        _procAsking = false;
        if (v == null || v.length < _ProcRaw.length) return;
        _onProc(s, _ProcRaw(v, elapsed.inMilliseconds), v);
      },
      onError: (Object _) {
        if (identical(s, _s)) _procAsking = false;
      },
    );
  }

  void _onProc(DiagSummary s, _ProcRaw r, List<int> raw) {
    s._addRaw(r);
    final prev = _procPrev;
    _procPrev = r;
    if (prev == null) return;
    final total = (r.kernel - prev.kernel) + (r.user - prev.user);
    if (total <= 0) return;
    final p = DiagProc(
      atMs: r.atMs,
      ms: r.atMs - prev.atMs,
      total: total,
      // 서버가 다시 켜지면(pid가 바뀌면) 누적값이 줄 수 있다: 0 밑으로 내리지 않는다.
      busy: (total - (r.idle - prev.idle)).clamp(0, total),
      appCpu: (r.app - prev.app).clamp(0, total),
      serverCpu: (r.server - prev.server).clamp(0, total),
      treeCpu: r.treeCpu.clamp(0, total),
      claude: r.claude,
      privateMb: (r.privateBytes / (1024 * 1024)).round(),
      wsMb: (r.wsBytes / (1024 * 1024)).round(),
      faults: (r.faults - prev.faults).clamp(0, 1 << 40),
    );
    s._addInterval(p);
    int extra(int i) => raw.length > i ? raw[i] : -1;
    if (p.ms > (s.mode == CaptureMode.daily ? 12000 : 3000)) note(Incident.gap, p.ms);
    s.timeline.sample([
      p.atMs,
      p.sys,
      p.app,
      p.server,
      p.sessions,
      p.privateMb,
      p.wsMb,
      p.faults,
      for (int i = 11; i <= 20; i++) extra(i),
      s.frames,
      s.slowFrames,
      s.commits,
      s.totalBytes[DiagWork.term.index],
      liveTerminals?.call() ?? -1,
      _build,
      _raster,
      extra(21),
      s.refreshHz.round(),
    ]);
    _build = 0;
    _raster = 0;
    if (terminalBuffers?.call() case (final n, final bytes) when bytes > s.termBufferMaxBytes) {
      s.termBufferMaxBytes = bytes;
      s.termBufferMaxCount = n;
      s.termBufferMaxAtMs = p.atMs;
    }
    for (int i = 22; i + 3 < raw.length; i += 4) {
      final id = raw[i];
      final groups = s.timeline.sessions;
      if (groups.length >= 512 && !groups.containsKey(id)) continue;
      final g = groups.putIfAbsent(id, () => [0, 0, 0, 0, 0, 0, 0, 0]);
      g[0] = raw[i + 1];
      g[1] += raw[i + 2];
      g[2] += total;
      g[3] = raw[i + 3];
      if (g[3] > g[4]) g[4] = g[3];
      final cpu = DiagProc._pct(raw[i + 2], total);
      if (cpu > g[5]) g[5] = cpu;
      g[6] = p.atMs;
      g[7]++;
    }
  }

  /// 멈춘 구간 [from, to]의 CPU·폴트를 런너에 물어 [stall]에 붙인다.
  void _askWindow(DiagSummary s, DiagStall stall, DateTime from, DateTime to) {
    final ask = procWindow;
    if (ask == null || _windowAsking >= _windowMaxAsking) return;
    _windowAsking++;
    ask(from.millisecondsSinceEpoch, to.millisecondsSinceEpoch).then(
      (v) {
        _windowAsking--;
        if (identical(s, _s) && v != null && v.length >= DiagStallCpu.length) stall.cpu = DiagStallCpu(v);
      },
      onError: (Object _) {
        _windowAsking--;
      },
    );
  }

  /// 250ms 타이머가 얼마나 늦게 깼는지: 앱이 멈칫한 시간.
  void _tick() {
    final s = _s;
    final last = _lastTick;
    final now = _clock();
    _lastTick = now;
    if (s == null || last == null) return;
    _expireInputs(now);
    final lag = now.difference(last).inMilliseconds - _stallEvery.inMilliseconds;
    final rss = _rssMb();
    if (lag > _stallOver) {
      s.stalls++;
      if (!_windowActive()) {
        s.backgroundStalls++;
        if (lag > s.backgroundMaxMs) s.backgroundMaxMs = lag;
      }
      note(Incident.stall, lag);
      final before = _win.rssMb;
      final stall = DiagStall._(
        last.difference(_startedAt!).inMilliseconds,
        lag,
        [..._win.us],
        [..._win.count],
        [..._win.bytes],
        [..._win.events],
        before == null || rss == null ? null : rss - before,
      );
      s.addStall(stall);
      _askWindow(s, stall, last, now);
    }
    if (lag > (s.maxStallMs ?? -1)) s.maxStallMs = lag < 0 ? 0 : lag;
    _win.clear(rss);
  }

  void _onTimings(List<FrameTiming> timings) {
    // build와 raster는 겹쳐 돈다. 둘 중 하나라도 16ms를 넘어야 프레임을 놓친다.
    for (final t in timings) {
      frame(
        t.buildDuration > t.rasterDuration ? t.buildDuration : t.rasterDuration,
        raster: t.rasterDuration,
        build: t.buildDuration,
        heavy: FrameCost.heavy,
      );
    }
  }

  DiagSummary? stop() {
    final s = _s;
    if (s == null) return null;
    _expireInputs(_clock());
    _waitingContent.clear();
    _pending.clear();
    _silent.clear();
    _stages.clear();
    _warned.clear();
    _removeTimings(_onTimings);
    _memTimer?.cancel();
    _memTimer = null;
    _stallTimer?.cancel();
    _stallTimer = null;
    _unhookFrames?.call();
    _unhookFrames = null;
    _unwatchWindow?.call();
    _unwatchWindow = null;
    _unhookInput?.call();
    _unhookInput = null;
    _stopIsolateBeat?.call();
    _stopIsolateBeat = null;
    s.isoMaxMs = _isoMaxMs;
    s.isoOver = _isoOver;
    // 멈춘 창 [at, at + 박자 + 지연]과 겹친 보조 박자 지연을 붙인다.
    for (final st in s.stallLog) {
      final end = st.atMs + _stallEvery.inMilliseconds + st.lagMs;
      for (final (at, lag) in _isoLags) {
        if (at <= end && at + lag >= st.atMs && lag > st.isoMs) st.isoMs = lag;
      }
    }
    _sample(proc: false);
    _launchOpen.clear();
    _launchByTag.clear();
    _launchEarlyOut.clear();
    s.elapsed = elapsed;
    s.trace = _trace;
    _trace = null;
    _lastKey = null;
    _lastKeyAt = null;
    _s = null;
    _startedAt = null;
    notifyListeners();
    return s;
  }

  /// IME가 확정해 PTY로 보낸 글자.
  void imeCommit(String fresh) {
    final s = _s;
    if (s == null) return;
    s.commits++;
    s.chars += fresh.runes.length;
    final at = _lastKeyAt;
    if (at != null && Object.hash(s, fresh) == _lastKey && _clock().difference(at) <= _doubleSendWindow) {
      s.doubleSend++;
      note(Incident.duplicate);
    }
  }

  /// 키 이벤트 경로로 PTY에 간 글자 하나.
  void keyText(String char) {
    if (_s == null) return;
    _lastKey = Object.hash(_s, char);
    _lastKeyAt = _clock();
  }

  /// 보낸 글자와 엔진 버퍼가 앞부분부터 어긋났다.
  void imeDiverged(int chars) {
    final s = _s;
    if (s == null) return;
    s.diverged++;
    note(Incident.diverged, chars);
  }

  void backspace({required bool toPty}) {
    final s = _s;
    if (s == null) return;
    toPty ? s.bsPty++ : s.bsIme++;
  }

  /// 조합 글자를 그린 프레임. 조합 하나 안에서 행이 바뀌면 줄 튐(조합 하나에 한 번).
  /// [cursorCol]이 줄 끝 두 칸 안이면 넓은 글자가 다음 줄로 넘어갈 자리다.
  void composingFrame({required bool cursorVisible, required int cursorRow, int cursorCol = 0, int cols = 0}) {
    final s = _s;
    if (s == null) return;
    if (cols > 0 && cursorCol >= cols - 2) s.atEdge++;
    final first = _composingRow;
    if (first == null) {
      _composingRow = cursorRow;
    } else if (first != cursorRow && !_composingJumped) {
      _composingJumped = true;
      s.rowJump++;
      note(Incident.jump);
      if (_composingOut) s.rowJumpAfterOut++;
      final rows = (cursorRow - first).abs();
      if (rows > s.rowJumpRowsMax) s.rowJumpRowsMax = rows;
    }
    if (!cursorVisible) s.cursorHidden++;
  }

  /// 세션 시작 요청을 보낸다. 기록 중이 아니면 -1. 끝나면 [launchEnd]에 돌려준다.
  int launchBegin() {
    final s = _s;
    if (s == null) return -1;
    if (s.launches.length >= DiagSummary.keepLaunches) s.launches.removeAt(0);
    final l = DiagLaunch._(elapsed.inMilliseconds, _launchOpen.length + 1);
    s.launches.add(l);
    _launchOpen[_launchNext] = l;
    return _launchNext++;
  }

  /// 시작 요청의 답. [tag]가 null이면 실패.
  void launchEnd(int token, String? tag) {
    final l = _launchOpen.remove(token);
    if (l == null) return;
    final now = elapsed.inMilliseconds;
    l.respMs = now - l.atMs;
    if (tag == null) {
      l.failed = true;
    } else {
      final early = _launchEarlyOut.remove(Object.hash(_s, tag));
      if (early != null) l.outMs = (early - l.atMs).clamp(0, 1 << 31);
      if (_launchByTag.length >= _launchKeepTags) _launchByTag.remove(_launchByTag.keys.first);
      _launchByTag[Object.hash(_s, tag)] = l;
    }
    if (_launchOpen.isEmpty) _launchEarlyOut.clear();
  }

  /// 시작 중인 세션이 있는지. PTY 출력마다 부르므로 이것만 먼저 본다.
  bool get launching => _s != null && (_launchOpen.isNotEmpty || _launchByTag.isNotEmpty);

  /// [tag] 터미널에 출력이 왔다. 시작 중인 세션의 첫 출력만 남긴다.
  void launchOutput(String tag) {
    final l = _launchByTag[Object.hash(_s, tag)];
    final now = elapsed.inMilliseconds;
    if (l != null) {
      l.outMs ??= now - l.atMs;
    } else if (_launchOpen.isNotEmpty && _launchEarlyOut.length < _launchKeepTags) {
      _launchEarlyOut.putIfAbsent(Object.hash(_s, tag), () => now);
    }
  }

  /// [tag] 세션의 첫 hook(세션 id가 claude id로 바뀜). 그 뒤로는 그 세션을 보지 않는다.
  void launchHook(String tag) {
    final l = _launchByTag.remove(Object.hash(_s, tag));
    if (l == null) return;
    l.hookMs = elapsed.inMilliseconds - l.atMs;
  }

  void composingEnd() {
    _composingRow = null;
    _composingJumped = false;
    _composingOut = false;
  }

  /// 화면 크기와 서버에 알린 크기가 한동안 어긋났다.
  void sizeMismatch() {
    _s?.sizeMismatch++;
    note(Incident.mismatch);
  }

  /// 이 시간 안에 이어진 크기 변경은 한 묶음으로 본다.
  static const _bounceWithin = Duration(milliseconds: 500);

  /// 칸(tag)마다 묶음의 시작 크기, 처음 옮겨 간 크기, 마지막 변경 때.
  final _sizeRuns = <String, ((int, int), (int, int), int)>{};

  /// 칸이 서버에 크기를 알렸다. [_bounceWithin] 안에 처음 크기로 돌아오면 튐이다: Claude가 다시 그리지 않아
  /// 화면이 어긋난 채 남을 수 있다(2026-12-28 회사 PC: 입력이 대화 위에 겹침).
  void sizeSent(String tag, {required (int, int)? from, required (int, int) to}) {
    final s = _s;
    if (s == null || from == null || from == to) return;
    final now = elapsed.inMilliseconds;
    final run = _sizeRuns[tag];
    final (base, via, _) = run != null && now - run.$3 <= _bounceWithin.inMilliseconds ? run : (from, to, now);
    if (to != base) {
      _sizeRuns[tag] = (base, via, now);
      return;
    }
    _sizeRuns.remove(tag);
    s.sizeBounces++;
    s.lastBounce = (now, '${base.$1}x${base.$2} → ${via.$1}x${via.$2}');
    note(Incident.bounce);
  }

  /// 엔진 입력 버퍼가 이미 보낸 글자를 [chars]자 지웠다(앞부분부터 같은 데까지).
  void imeShrink(int chars) {
    final s = _s;
    if (s == null) return;
    s.shrinks++;
    s.shrinkChars += chars;
  }

  void imeAttach() => _s?.attach++;
  void imeDetach() => _s?.detach++;

  /// 엔진이 입력 연결을 끊었다.
  void imeDropped() {
    _s?.dropped++;
    note(Incident.dropped);
  }

  /// 엔진이 보낸 입력 버퍼 값 하나의 모양.
  void imeValue({required bool composingMid, required bool composingMulti, required bool caretNotEnd}) {
    final s = _s;
    if (s == null) return;
    s.updates++;
    if (composingMid) s.composingMid++;
    if (composingMulti) s.composingMulti++;
    if (caretNotEnd) s.caretNotEnd++;
  }

  /// PTY로 무언가 보냈다. 답이 오기 전 다음 보냄은 처음 시각을 지우지 않는다.
  /// 단 기다리던 것이 답이 없을 수 있는 키([maySilent])였으면 이번 보냄부터 다시 잰다.
  void inputSent({Object pane = 0, bool maySilent = false}) {
    if (_s == null) return;
    if (_pending.length >= 128 && !_pending.containsKey(pane)) {
      final first = _pending.keys.first;
      _warned.remove(first);
      _silent.remove(first);
      _pending.remove(first);
    }
    final stages = _stages.remove(pane);
    if (stages != null) {
      final now = elapsed.inMicroseconds;
      for (final e in stages.entries) {
        final us = now - e.value;
        if (us >= 0 && us <= 2000000) _s!.timeline.stage('${e.key.name}ToSend', us);
      }
    }
    _waitingContent.remove(pane);
    if (!_pending.containsKey(pane) || _silent.contains(pane)) {
      _pending[pane] = _clock();
      _warned.remove(pane);
      if (maySilent) {
        _silent.add(pane);
      } else {
        _silent.remove(pane);
      }
    }
  }

  /// PTY 출력 조각. 보낸 뒤 첫 출력까지 시간(echo)과 화면 지우기·동기화 시작을 센다. 내용은 남기지 않는다.
  void output(Uint8List data, {required bool composing, Object pane = 0, bool matchInput = true}) {
    final s = _s;
    if (s == null) return;
    if (matchInput) arrived(pane, data);
    _scanOutput(s, data, composing);
  }

  void arrived(Object pane, [Uint8List? bytes]) {
    final s = _s;
    if (s == null) return;
    var at = _pending.remove(pane);
    if (_silent.remove(pane) && at != null && _clock().difference(at) > _silentAnswer) at = null;
    final start = _waitingContent.remove(pane) ?? at;
    if (start != null) {
      if (bytes != null && syncMarkerOnly(bytes)) {
        if (_waitingContent.length >= 128) _waitingContent.remove(_waitingContent.keys.first);
        _waitingContent[pane] = start;
      } else {
        final us = _clock().difference(start).inMicroseconds;
        if (us >= 0) s.timeline.stage('sendToNonMarker', us);
      }
    }
    if (at != null) {
      _warned.remove(pane);
      final d = _clock().difference(at).inMilliseconds.clamp(0, 1 << 40);
      final t = s.timeline;
      t.stage('sendToFirstOutput', d * 1000);
      if (d > t.inputMax) t.inputMax = d;
      if (d >= 150) note(Incident.input, d);
      if (d >= 2000) t.longInputs++;
      if (s.echoMs.length < _echoKeep) {
        s.echoMs.add(d);
      } else {
        s.echoMs[t.responses % _echoKeep] = d;
      }
      t.responses++;
    }
  }

  void _scanOutput(DiagSummary s, Uint8List data, bool composing) {
    if (composing && _composingRow != null) _composingOut = true;
    final clears = _count(data, _clear);
    final syncs = _count(data, _syncOn);
    s.clears += clears;
    s.syncs += syncs;
    if (composing) {
      s.clearsComposing += clears;
      s.syncsComposing += syncs;
    }
  }

  static const _clear = [0x1b, 0x5b, 0x32, 0x4a]; // ESC [ 2 J
  static const _syncOn = [0x1b, 0x5b, 0x3f, 0x32, 0x30, 0x32, 0x36, 0x68]; // ESC [ ? 2 0 2 6 h

  static int _count(Uint8List data, List<int> pat) {
    var n = 0;
    outer:
    for (var i = 0; i + pat.length <= data.length; i++) {
      for (var j = 0; j < pat.length; j++) {
        if (data[i + j] != pat[j]) continue outer;
      }
      n++;
    }
    return n;
  }

  /// 공용 박자가 한 번 뛰었다.
  void beat() {
    final s = _s;
    if (s == null) return;
    s.beats++;
  }

  /// 터미널을 지우고 새로 받았다(다시 연결 등).
  void terminalReset() {
    final s = _s;
    if (s == null || _hiddenDetaching) return;
    s.terminalResets++;
    note(Incident.reset);
    event(DiagEvent.reset);
  }

  bool _hiddenDetaching = false;

  /// 창이 오래 숨어 터미널을 모두 뗀다([run]). 그 안의 화면 지우기는 멈춤 후보로 남기지 않는다.
  void hiddenDetach(void Function() run) {
    _hiddenDetaching = true;
    try {
      run();
    } finally {
      _hiddenDetaching = false;
    }
    _s?.hiddenDetaches++;
  }

  /// 서버 연결이 다시 열려 보던 터미널을 다시 받는다.
  void ptyReconnect() {
    final s = _s;
    if (s == null) return;
    s.reconnects++;
    note(Incident.reconnect);
    event(DiagEvent.reconnect);
  }

  /// 화면이 정한 터미널 크기.
  void terminalSize(int cols, int rows) {
    final s = _s;
    if (s == null) return;
    s.resizes++;
    s.term = '${cols}x$rows';
  }

  void frame(Duration total, {Duration raster = Duration.zero, Duration build = Duration.zero, bool heavy = false}) {
    final s = _s;
    if (s == null) return;
    s.frames++;
    if (heavy) s.heavyFrames++;
    s.rasterUs += raster.inMicroseconds;
    if (raster.inMicroseconds > s.maxRasterUs) s.maxRasterUs = raster.inMicroseconds;
    final rasterMs = raster.inMilliseconds;
    if (rasterMs > _spikeOver) {
      s.rasterSpikes
        ..add((rasterMs, elapsed.inMilliseconds))
        ..sort((a, b) => b.$1.compareTo(a.$1));
      if (s.rasterSpikes.length > _keepSpikes) s.rasterSpikes.removeLast();
    }
    s.buildUs += build.inMicroseconds;
    if (build.inMicroseconds > s.maxBuildUs) s.maxBuildUs = build.inMicroseconds;
    if (s.refreshHz > 0 ? total.inMicroseconds > 1000000 / s.refreshHz : total > _slowFrame) s.slowFrames++;
    if (build.inMicroseconds > _build) _build = build.inMicroseconds;
    if (raster.inMicroseconds > _raster) _raster = raster.inMicroseconds;
    if (total.inMilliseconds >= 50) note(Incident.render, total.inMilliseconds);
    final ms = total.inMilliseconds;
    if (ms > s.maxFrameMs) s.maxFrameMs = ms;
  }

  void memory(int rssBytes) {
    final s = _s;
    if (s == null || rssBytes <= 0) return; // 0 이하는 잴 수 없음
    final mb = (rssBytes / (1024 * 1024)).round();
    final atMs = elapsed.inMilliseconds;
    s.memStartMb ??= mb;
    if (s.memMaxMb == null || mb > s.memMaxMb!) {
      s.memMaxMb = mb;
      s.memMaxAtMs = atMs;
    }
    s.memEndMb = mb;
    final base = s.memRise.isEmpty ? s.memStartMb! : s.memRise.last.$2;
    if (mb - base >= _riseStepMb && s.memRise.length < _keepRises) {
      s.memRise.add((atMs, mb, liveTerminals?.call()));
    }
  }
}

const _riseStepMb = 100;
const _keepRises = 12;
const _spikeOver = 100;
const _keepSpikes = 5;

/// 앱 전체에서 하나.
final diag = DiagRecorder();
