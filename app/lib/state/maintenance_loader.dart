// M6.9 대시보드 관리 패널 상태 (DESIGN.md 9장 M6.9): 디스크, worktree, pitwall 상태.
// 타이머가 없다. 대시보드를 열 때와 [다시 재기]·기간 바꾸기·정리 뒤에만 잰다. 늦게 온 옛 응답은 버린다.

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
  Future<DiskScan> diskScan(int days);
  Future<CleanReport> cleanDisk(Set<DiskItemId> ids, int days);
  Future<List<ProjectWorktrees>> worktrees();
  Future<ServerStatus> status();

  /// M6.1 `POST /api/projects/:id/worktrees/remove`. 거절은 [ApiException].
  Future<void> removeWorktree(String projectId, String path);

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
  Future<DiskScan> diskScan(int days) async => _api.diskScan(days);

  @override
  Future<CleanReport> cleanDisk(Set<DiskItemId> ids, int days) async => _api.cleanDisk(ids, days);

  @override
  Future<List<ProjectWorktrees>> worktrees() async => _api.maintenanceWorktrees();

  @override
  Future<ServerStatus> status() async => _api.serverStatus();

  @override
  Future<void> removeWorktree(String projectId, String path) async {
    await _controller.removeWorktree(projectId, path);
  }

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

  int days = 7;
  Load<DiskScan> disk = const Loading();
  Load<List<ProjectWorktrees>> worktrees = const Loading();
  Load<ServerStatus> status = const Loading();
  int? serverMemory;
  int appMemory = 0;

  Set<DiskItemId> _checked = {...defaultChecked};
  Set<DiskItemId> get checked => Set.unmodifiable(_checked);

  bool cleaning = false;
  CleanReport? lastClean;
  String? cleanError;

  final _removing = <String>{};
  final _worktreeErrors = <String, String>{};

  bool isRemoving(String path) => _removing.contains(path);
  String? worktreeError(String path) => _worktreeErrors[path];

  /// 세 패널을 다시 잰다 ([다시 재기], 대시보드 열 때).
  Future<void> refresh() => Future.wait([_scan(), _loadRest()]);

  /// 기간을 바꾸고 디스크만 다시 잰다.
  Future<void> setDays(int value) {
    if (value == days) return Future.value();
    days = value;
    lastClean = null;
    return _scan();
  }

  void toggle(DiskItemId id, bool on) {
    _checked = on ? {..._checked, id} : ({..._checked}..remove(id));
    _notify();
  }

  Iterable<DiskItem> get _selectedItems => switch (disk) {
    Loaded(:final value) => value.items.where((i) => _checked.contains(i.id)),
    _ => const [],
  };

  int get selectedFiles => _selectedItems.fold(0, (s, i) => s + i.removableFiles);
  int get selectedBytes => _selectedItems.fold(0, (s, i) => s + i.removableBytes);

  /// 고른 항목을 정리하고 다시 잰다. 확인 창은 부르는 쪽(화면)이 띄운다.
  Future<void> clean() async {
    if (cleaning || _checked.isEmpty) return;
    cleaning = true;
    cleanError = null;
    lastClean = null;
    _notify();
    try {
      lastClean = await _backend.cleanDisk({..._checked}, days);
    } catch (e) {
      cleanError = describe(e);
    }
    cleaning = false;
    _notify();
    await _scan();
  }

  /// worktree 정리 (M6.1 규칙). 실패하면 그 줄에 이유를 남긴다. 성공하면 목록을 다시 읽는다.
  Future<void> removeWorktree(String projectId, String path) async {
    if (!_removing.add(path)) return;
    _worktreeErrors.remove(path);
    _notify();
    try {
      await _backend.removeWorktree(projectId, path);
    } catch (e) {
      _worktreeErrors[path] = describe(e);
    }
    _removing.remove(path);
    _notify();
    if (!_worktreeErrors.containsKey(path)) await _loadRest();
  }

  Future<void> _scan() async {
    final gen = ++_diskGen;
    disk = const Loading();
    _notify();
    Load<DiskScan> next;
    try {
      next = Loaded(await _backend.diskScan(days));
    } catch (e) {
      next = Failed(describe(e));
    }
    if (gen != _diskGen || _disposed) return;
    disk = next;
    _notify();
  }

  Future<void> _loadRest() async {
    final gen = ++_restGen;
    worktrees = const Loading();
    status = const Loading();
    appMemory = _backend.appMemory();
    _notify();
    Load<List<ProjectWorktrees>> wt;
    Load<ServerStatus> st;
    int? mem;
    try {
      wt = Loaded(await _backend.worktrees());
    } catch (e) {
      wt = Failed(describe(e));
    }
    try {
      final s = await _backend.status();
      st = Loaded(s);
      mem = s.pid > 0 ? await _backend.serverMemory(s.pid) : null;
    } catch (e) {
      st = Failed(describe(e));
    }
    if (gen != _restGen || _disposed) return;
    worktrees = wt;
    status = st;
    serverMemory = mem;
    _notify();
  }

  /// 화면에 보일 실패 이유. 예외 문자열은 쓰지 않는다.
  static String describe(Object e) => switch (e) {
    ApiException() => e.toString(),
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
