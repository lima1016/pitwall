import 'dart:collection';

import '../api/types.dart' show Agent, Session, Status;

import '../i18n/strings.dart';

enum InputStage { key, ime, paste }

enum CaptureMode { daily, detail, replay }

enum Incident {
  manual,
  ime,
  screen,
  input,
  missing,
  stall,
  render,
  cpu,
  memory,
  session,
  reconnect,
  reset,
  duplicate,
  diverged,
  dropped,
  jump,
  mismatch,
  framework,
  asyncError,
  api,
  slowApi,
  restart,
  gap,
  queue,
  focus,
  resize,
  launch,
  exit,
  output,
  bounce;

  String get label => switch (this) {
    Incident.manual => L.diagEventManual,
    Incident.ime => L.diagEventIme,
    Incident.screen => L.diagEventScreen,
    Incident.input => L.diagEventInput,
    Incident.missing => L.diagEventMissing,
    Incident.stall => L.diagEventStall,
    Incident.render => L.diagEventRender,
    Incident.cpu => L.diagEventCpu,
    Incident.memory => L.diagEventMemory,
    Incident.session => L.diagEventSession,
    Incident.reconnect => L.diagEventReconnect,
    Incident.reset => L.diagEventReset,
    Incident.duplicate => L.diagEventDuplicate,
    Incident.diverged => L.diagEventDiverged,
    Incident.dropped => L.diagEventDropped,
    Incident.jump => L.diagEventJump,
    Incident.mismatch => L.diagEventMismatch,
    Incident.bounce => L.diagEventBounce,
    Incident.framework => L.diagEventFramework,
    Incident.asyncError => L.diagEventAsyncError,
    Incident.api => L.diagEventApi,
    Incident.slowApi => L.diagEventSlowApi,
    Incident.restart => L.diagEventRestart,
    Incident.gap => L.diagEventGap,
    Incident.queue => L.diagEventQueue,
    Incident.focus => L.diagEventFocus,
    Incident.resize => L.diagEventResize,
    Incident.launch => L.diagEventLaunch,
    Incident.exit => L.diagEventExit,
    Incident.output => L.diagEventOutput,
  };
}

class Moment {
  Moment(this.at, this.kind, this.value);
  final int at;
  final Incident kind;
  final int value;
  List<Object> toJson() => [at, kind.label, value];
}

class Mark extends Moment {
  Mark(int at, Incident kind, this.before) : super(at, kind, 0);
  final List<List<int>> before;
  final context = <Moment>[];
  Map<String, Object> report() => {'ms': at, 'kind': kind.label, 'samples': before, 'events': context};
}

// 원본 이벤트나 경로를 받지 않는다. 시간은 기록 시작 기준 밀리초.
class SessionMoment {
  const SessionMoment(this.at, this.number, this.agent, this.status, this.code, this.signal);
  final int at, number;
  final Agent agent;
  final Status status;
  final int? code;
  final bool signal;

  String get label => [
    '${agent == Agent.codex ? 'Codex' : 'Claude'} #$number',
    if (signal) L.diagConversation,
    if (status == Status.stopped) L.diagStopRequested else if (code == -1) L.diagWaitFailed else L.status(status),
    if (code != null && code! >= 0) '${L.diagExitCode} $code',
  ].join(' · ');
}

class Timeline {
  final sessionEvents = Queue<SessionMoment>();
  final _tabs = <int, SessionMoment>{};
  int _next = 0;

  // 실제 탭 키는 저장하지 않는다. 기록마다 순번을 새로 붙인다.
  void sessionChange(int at, Session s, {bool initial = false}) {
    if (!s.isOwned) return;
    final key = Object.hash(this, s.key);
    final prev = _tabs[key];
    if (prev == null && initial && s.status.isFinished) return;
    if (prev != null && prev.status == s.status && prev.code == s.exitCode && prev.signal == s.conversationEnded) {
      return;
    }
    final e = SessionMoment(at, prev?.number ?? ++_next, s.agent, s.status, s.exitCode, s.conversationEnded);
    _tabs.remove(key);
    _tabs[key] = e;
    if (_tabs.length > 256) _tabs.remove(_tabs.keys.first);
    sessionEvents.add(e);
    if (sessionEvents.length > 100) sessionEvents.removeFirst();
    if (s.status == Status.failed && prev?.status != Status.failed) {
      mark(at, Incident.session);
    }
  }

  final events = Queue<Moment>();
  final marks = Queue<Mark>();
  final counts = <String, int>{};
  final _last = <Incident, Moment>{};
  final recent = Queue<List<int>>();
  final samples = Queue<List<int>>();
  final sessions = <int, List<int>>{};
  final server = <String, int>{};
  final api = <String, List<int>>{};
  int omitted = 0, expiredMarks = 0;
  int inputMax = 0, responses = 0, longInputs = 0;
  // 각 단계의 건수, 총 소요 시간, 최고 시간(마이크로초).
  final stageTimes = <String, List<int>>{};

  void stage(String name, int us) {
    final a = stageTimes.putIfAbsent(name, () => [0, 0, 0]);
    a[0]++;
    a[1] += us;
    if (us > a[2]) a[2] = us;
  }

  int _base = 0, _growthAt = 0;
  int frameAfterOutputMax = 0;
  static const header =
      'ms,system_pct,app_pct,server_pct,children_pct,private_mb,working_set_mb,faults,gpu_pct,dedicated_mb,shared_mb,available_mb,server_mb,handles,threads,read_mb,write_mb,codex,frames,slow_frames,ime,output_bytes,terminals,build_max_us,raster_max_us,child_mb,refresh_hz';
  void add(int at, Incident kind, [int value = 0]) {
    counts.update(kind.name, (v) => v + 1, ifAbsent: () => 1);
    final prev = _last[kind];
    if (prev != null && at - prev.at < 1000 && value <= prev.value) return;
    final m = Moment(at, kind, value);
    _last[kind] = m;
    events.add(m);
    for (final mark in marks) {
      if (at >= mark.at && at - mark.at <= 15000 && mark.context.length < 512) {
        mark.context.add(m);
      }
    }
    if (events.length > 2048) {
      events.removeFirst();
      omitted++;
    }
  }

  void mark(int at, Incident kind) {
    if (marks.length >= 64) {
      marks.removeFirst();
      expiredMarks++;
    }
    final mark = Mark(at, kind, [
      for (final r in recent)
        if (at - r.first <= 30000) r,
    ]);
    mark.context.addAll(events.where((e) => at - e.at <= 30000).take(384));
    marks.add(mark);
  }

  void sample(List<int> row) {
    final at = row.first;
    samples.add(row);
    if (samples.length > 10000) {
      samples.removeFirst();
      omitted++;
    }
    recent.add(row);
    while (recent.length > 64 || at - recent.first.first > 30000) {
      recent.removeFirst();
    }
    for (final m in marks.toList().reversed) {
      if (at - m.at > 15000) break;
      if (m.before.length < 96) m.before.add(row);
    }
    if (row[2] >= 80) add(at, Incident.cpu, row[2]);
    if (_base == 0 || row[5] < _base) {
      _base = row[5];
      _growthAt = at;
    }
    if (at - _growthAt >= 300000 && row[5] - _base >= 100) {
      add(at, Incident.memory, row[5] - _base);
      _base = row[5];
      _growthAt = at;
    }
  }

  /// `/ws` 텍스트 메시지 종류별 [개수, 바이트]. 종류는 서버가 정한 `type` 값만(소문자·점·밑줄 40자까지).
  final wsTypes = <String, List<int>>{};

  void wsMessage(String data) {
    final m = _wsType.matchAsPrefix(data) ?? _wsTypeAnywhere.firstMatch(data);
    final type = m == null ? 'other' : m.group(1)!;
    final a = wsTypes.putIfAbsent(wsTypes.length >= 40 && !wsTypes.containsKey(type) ? 'other' : type, () => [0, 0]);
    a[0]++;
    a[1] += data.length;
  }

  static final _wsType = RegExp(r'\{"type":"([a-z_.]{1,40})"');
  static final _wsTypeAnywhere = RegExp(r'"type":"([a-z_.]{1,40})"');

  /// 바이트가 큰 순으로 6개까지.
  String wsTypesText(String Function(int bytes) size) {
    final list = wsTypes.entries.toList()..sort((a, b) => b.value[1].compareTo(a.value[1]));
    return [for (final e in list.take(6)) '${e.key} ${e.value[0]} (${size(e.value[1])})'].join(' · ');
  }

  void request(int at, String path, int ms, bool failed) {
    // 실제 URL과 식별자는 허용 목록 밖으로 넘기지 않는다.
    final top = const {
      'sessions',
      'projects',
      'status',
      'history',
      'accounts',
      'teams',
      'hooks',
      'jira',
      'maintenance',
      'diag',
    }.firstWhere((v) => path == '/api/$v' || path.startsWith('/api/$v/'), orElse: () => 'other');
    // `/api/<묶음>/<이름>` 또는 `/api/<묶음>/<id>/<이름>`의 이름이 허용 목록에 있을 때만 붙인다.
    final parts = path.split('/');
    final sub = const {
      'git',
      'diff',
      'ship',
      'files',
      'worktrees',
      'memory',
      'groups',
      'teams',
      'pr',
      'permission',
      'stop',
      'resumable',
    }.where((v) => parts.length > 3 && (parts[3] == v || (parts.length > 4 && parts[4] == v))).firstOrNull;
    final group = sub == null || top == 'other' ? top : '$top/$sub';
    final a = api.putIfAbsent(group, () => [0, 0, 0, 0]);
    a[0]++;
    a[1] += ms;
    if (ms > a[2]) a[2] = ms;
    if (failed) {
      a[3]++;
      add(at, Incident.api, ms);
    } else if (ms >= 1000) {
      add(at, Incident.slowApi, ms);
    }
  }
}
