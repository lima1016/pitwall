// M6.9 대시보드 상태 (DESIGN.md 9장 M6.9): 디스크와 pitwall 상태(메모리·터미널).
// 타이머가 없다. 대시보드를 열 때와 [새로고침]·정리 뒤에만 잰다. 기간은 받아 둔 기간별 셈으로 바꾼다.
// 늦게 온 옛 응답은 버린다.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../api/client.dart';
import '../api/maintenance.dart';
import '../i18n/strings.dart';
import '../server/process_ops.dart';
import 'board_controller.dart';

sealed class Load<T> {
  const Load();
}

class Loading<T> extends Load<T> {
  const Loading();
}

class Loaded<T> extends Load<T> {
  const Loaded(this.value);
  final T value;
}

/// `message`는 서버 오류 문구나 고정 문구. 예외 문자열을 그대로 담지 않는다(토큰이 섞일 여지를 없앤다).
class Failed<T> extends Load<T> {
  const Failed(this.message);
  final String message;
}

/// 패널이 쓰는 서버·OS 호출. 테스트는 가짜로 바꿔 끼운다.
abstract class MaintenanceBackend {
  /// [refresh]면 서버 캐시(45초)를 건너뛰고 다시 잰다.
  Future<DiskScan> diskScan(int days, {int historyDays = DiskScan.defaultHistoryDays, bool refresh = false});
  Future<CleanReport> cleanDisk(Set<DiskItemId> ids, int days, {int historyDays = DiskScan.defaultHistoryDays});
  Future<ServerStatus> status();

  /// 서버 프로세스 메모리(바이트). 못 재면 null.
  Future<int?> serverMemory(int pid);

  /// 앱 자신의 메모리(바이트).
  int appMemory();
}

/// 보드 컨트롤러의 연결과 런너 채널을 쓰는 실제 구현. 연결이 없으면 [StateError].
class ControllerMaintenance implements MaintenanceBackend {
  ControllerMaintenance(this._controller, [this._ops = const SystemProcessOps()]);
  final BoardController _controller;
  final ProcessOps _ops;

  PitwallApi get _api => _controller.api ?? (throw StateError('not connected'));

  @override
  Future<DiskScan> diskScan(int days, {int historyDays = DiskScan.defaultHistoryDays, bool refresh = false}) async =>
      _api.diskScan(days, historyDays: historyDays, refresh: refresh);

  @override
  Future<CleanReport> cleanDisk(Set<DiskItemId> ids, int days, {int historyDays = DiskScan.defaultHistoryDays}) async =>
      _api.cleanDisk(ids, days, historyDays: historyDays);

  @override
  Future<ServerStatus> status() async => _api.serverStatus();

  @override
  Future<int?> serverMemory(int pid) => _ops.processMemory(pid);

  @override
  int appMemory() => ProcessInfo.currentRss;
}

/// 기본으로 체크하는 디스크 항목. 체크포인트·대화 기록은 사용자가 직접 고른다.
const defaultChecked = {DiskItemId.claudeCache, DiskItemId.temp, DiskItemId.pitwallBackups};

class MaintenanceLoader extends ChangeNotifier {
  MaintenanceLoader(this._backend);

  final MaintenanceBackend _backend;
  bool _disposed = false;
  int _diskGen = 0;
  int _restGen = 0;

  int days = 1;

  /// 체크포인트·대화 기록 줄의 기간 (1/3/5/7). 저장하지 않는다([days]와 같다).
  int historyDays = DiskScan.defaultHistoryDays;

  /// 그 줄이 쓰는 기간.
  int periodOf(DiskItemId id) => id.usesHistory ? historyDays : days;
  Load<DiskScan> disk = const Loading();
  Load<ServerStatus> status = const Loading();
  int? serverMemory;
  int appMemory = 0;

  /// 실시간 갱신은 이미 아는 서버 PID만 사용한다. 디스크·상태 API를 다시 호출하지 않는다.
  Future<(int, int?)> sampleMemory() async {
    final state = status;
    final pid = state is Loaded<ServerStatus> ? state.value.pid : 0;
    return (_backend.appMemory(), pid > 0 ? await _backend.serverMemory(pid) : null);
  }

  Set<DiskItemId> _checked = {...defaultChecked};
  Set<DiskItemId> get checked => Set.unmodifiable(_checked);

  bool cleaning = false;
  CleanReport? lastClean;
  String? cleanError;

  /// 마지막 정리에서 고른 항목. 줄마다 "비움"·"못 지움"을 붙일 때 쓴다.
  Set<DiskItemId> cleanedIds = const {};

  /// 정리 결과(성공·실패)를 지우고 평소 모습으로 돌린다.
  void _clearResult() {
    lastClean = null;
    cleanError = null;
    cleanedIds = const {};
  }

  /// 디스크와 상태를 다시 잰다. 대시보드를 열 때는 서버 캐시를 쓰고, [다시 재기]만 [force]로 다시 재게 한다.
  Future<void> refresh({bool force = false}) {
    // 재거나 정리하는 중에 또 부르면 서버가 409로 거절한다. 그동안은 무시한다.
    if (measuring) return Future.value();
    _clearResult();
    return Future.wait([_scan(force: force), _loadRest()]);
  }

  /// 기간을 바꾼다. 받아 둔 기간별 셈이 있으면 바로 바꾸고, 없으면(재는 중·옛 서버) 디스크만 다시 잰다.
  Future<void> setDays(int value) {
    if (value == days) return Future.value();
    days = value;
    return _switchPeriod();
  }

  /// 체크포인트·대화 기록 줄의 기간을 바꾼다. [setDays]와 같다.
  Future<void> setHistoryDays(int value) {
    if (value == historyDays) return Future.value();
    historyDays = value;
    return _switchPeriod();
  }

  Future<void> _switchPeriod() {
    _clearResult();
    final current = disk;
    final switched = current is Loaded<DiskScan> ? current.value.forDays(days, historyDays: historyDays) : null;
    if (switched == null) return _scan();
    disk = Loaded(switched);
    _notify();
    return Future.value();
  }

  void toggle(DiskItemId id, bool on) {
    _checked = on ? {..._checked, id} : ({..._checked}..remove(id));
    _clearResult();
    _notify();
  }

  Iterable<DiskItem> get _selectedItems => switch (disk) {
    Loaded(:final value) => value.items.where((i) => _checked.contains(i.id)),
    _ => const [],
  };

  int get selectedFiles => _selectedItems.fold(0, (s, i) => s + i.removableFiles);
  int get selectedBytes => _selectedItems.fold(0, (s, i) => s + i.removableBytes);

  /// 고른 줄 중 상한에 걸려 세다 멈춘 것이 있다(합계 앞에 "~").
  bool get selectedApproximate => _selectedItems.any((i) => i.approximate);

  /// 고른 항목을 정리하고 다시 잰다. 확인 창은 부르는 쪽(화면)이 띄운다.
  Future<void> clean() async {
    if (cleaning || _checked.isEmpty) return;
    cleaning = true;
    _clearResult();
    cleanedIds = {..._checked};
    _notify();
    try {
      lastClean = await _backend.cleanDisk({..._checked}, days, historyDays: historyDays);
    } catch (e) {
      cleanError = describe(e);
    }
    cleaning = false;
    _notify();
    // 정리 뒤 다시 재는 동안에는 줄을 그대로 둔다(칸 높이가 바뀌지 않게).
    await _scan(keep: true);
  }

  int _scanning = 0;

  /// 서버가 재거나 정리하는 중(정리 뒤 다시 재기 포함). [다시 재기]가 꺼진다.
  bool get measuring => _scanning > 0 || cleaning;

  Future<void> _scan({bool keep = false, bool force = false}) async {
    final gen = ++_diskGen;
    _scanning++;
    // 정리 뒤 다시 재는 동안에는 줄을 그대로 둔다. [다시 재기]를 끄도록 알리기는 한다.
    if (!(keep && disk is Loaded<DiskScan>)) disk = const Loading();
    _notify();
    Load<DiskScan> next;
    try {
      next = Loaded(await _backend.diskScan(days, historyDays: historyDays, refresh: force));
    } catch (e) {
      next = Failed(describe(e));
    } finally {
      _scanning--;
    }
    if (_disposed) return;
    if (gen != _diskGen) {
      if (_scanning == 0) _notify();
      return;
    }
    disk = next;
    _notify();
  }

  Future<void> _loadRest() async {
    final gen = ++_restGen;
    status = const Loading();
    appMemory = _backend.appMemory();
    _notify();
    Load<ServerStatus> st;
    int? mem;
    try {
      final s = await _backend.status();
      st = Loaded(s);
      mem = s.pid > 0 ? await _backend.serverMemory(s.pid) : null;
    } catch (e) {
      st = Failed(describe(e));
    }
    if (gen != _restGen || _disposed) return;
    status = st;
    serverMemory = mem;
    _notify();
  }

  /// 화면에 보일 실패 이유. 예외 문자열은 쓰지 않는다.
  static String describe(Object e) => switch (e) {
    ApiException() => e.toString(),
    TimeoutException() => L.diskTimedOut,
    StateError() => L.notConnected,
    _ => L.reasonUnreachable,
  };

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
