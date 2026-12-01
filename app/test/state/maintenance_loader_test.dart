// M6.9 대시보드 관리 패널의 상태 (DESIGN.md 9장 M6.9). 타이머 없이 부를 때만 재고, 늦게 온 옛 응답은 버린다.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/maintenance.dart';
import 'package:pitwall_app/state/maintenance_loader.dart';

DiskItem item(DiskItemId id, {int removableFiles = 1, int removableBytes = 100}) => DiskItem(
  id: id,
  root: 'r',
  totalBytes: 1000,
  totalFiles: 10,
  removableBytes: removableBytes,
  removableFiles: removableFiles,
  protectedFiles: 0,
);

class FakeBackend implements MaintenanceBackend {
  final scans = <int>[];
  final cleaned = <(Set<DiskItemId>, int)>[];
  final removed = <(String, String)>[];
  final memoryPids = <int>[];
  Completer<DiskScan>? hold;
  Object? removeError;
  int? serverMem = 2048;

  @override
  Future<DiskScan> diskScan(int days) {
    scans.add(days);
    final h = hold;
    if (h != null) return h.future;
    return Future.value(DiskScan(days: days, items: [for (final id in DiskItemId.values) item(id)]));
  }

  @override
  Future<CleanReport> cleanDisk(Set<DiskItemId> ids, int days) async {
    cleaned.add((ids, days));
    return const CleanReport(removedFiles: 3, removedBytes: 300, skippedInUse: 1, skippedProtected: 0);
  }

  @override
  Future<List<ProjectWorktrees>> worktrees() async => const [
    ProjectWorktrees(projectId: 'p1', worktrees: [
      WorktreeInfo(path: r'C:\git\app-feat', branch: 'feat', merged: true, dirty: false, liveSession: false),
    ]),
  ];

  @override
  Future<ServerStatus> status() async => const ServerStatus(
    pid: 77,
    uptimeSecs: 10,
    sessionsLive: 1,
    sessionsEnded: 0,
    ptysLive: 1,
    ptysExited: 2,
    ringBytes: 5,
  );

  @override
  Future<void> removeWorktree(String projectId, String path) async {
    removed.add((projectId, path));
    final e = removeError;
    if (e != null) throw e;
  }

  @override
  Future<int?> serverMemory(int pid) async {
    memoryPids.add(pid);
    return serverMem;
  }

  @override
  int appMemory() => 4096;
}

void main() {
  test('refresh는 세 패널을 한 번에 재고 서버 메모리는 상태의 pid로 잰다', () async {
    final b = FakeBackend();
    final l = MaintenanceLoader(b);
    await l.refresh();
    expect(b.scans, [7]);
    expect(l.disk, isA<Loaded<DiskScan>>());
    expect((l.worktrees as Loaded<List<ProjectWorktrees>>).value.single.projectId, 'p1');
    expect(b.memoryPids, [77]);
    expect(l.serverMemory, 2048);
    expect(l.appMemory, 4096);
    expect(l.checked, {DiskItemId.claudeCache, DiskItemId.temp, DiskItemId.pitwallBackups});
  });

  test('기간을 바꾸면 그 기간으로 다시 잰다', () async {
    final b = FakeBackend();
    final l = MaintenanceLoader(b);
    await l.refresh();
    await l.setDays(30);
    expect(l.days, 30);
    expect(b.scans, [7, 30]);
  });

  test('늦게 온 옛 재기 응답은 버린다', () async {
    final b = FakeBackend();
    final l = MaintenanceLoader(b);
    final old = Completer<DiskScan>();
    b.hold = old;
    final first = l.refresh();
    b.hold = null;
    await l.setDays(14);
    old.complete(const DiskScan(days: 7, items: []));
    await first;
    expect((l.disk as Loaded<DiskScan>).value.days, 14);
  });

  test('정리는 고른 항목과 기간으로 보내고 결과를 남긴 뒤 다시 잰다', () async {
    final b = FakeBackend();
    final l = MaintenanceLoader(b);
    await l.refresh();
    l.toggle(DiskItemId.temp, false);
    l.toggle(DiskItemId.claudeTranscripts, true);
    await l.clean();
    expect(b.cleaned.single.$1, {DiskItemId.claudeCache, DiskItemId.claudeTranscripts, DiskItemId.pitwallBackups});
    expect(b.cleaned.single.$2, 7);
    expect(l.lastClean?.removedFiles, 3);
    expect(b.scans.length, 2);
  });

  test('지울 양은 체크한 항목만 더한다', () async {
    final l = MaintenanceLoader(FakeBackend());
    await l.refresh();
    expect(l.selectedFiles, 3);
    expect(l.selectedBytes, 300);
  });

  test('worktree 정리 실패는 그 줄 오류로 남기고, 성공하면 목록을 다시 읽는다', () async {
    final b = FakeBackend()..removeError = const ApiException(409, 'has uncommitted changes');
    final l = MaintenanceLoader(b);
    await l.refresh();
    await l.removeWorktree('p1', r'C:\git\app-feat');
    expect(l.worktreeError(r'C:\git\app-feat'), contains('uncommitted'));
    b.removeError = null;
    await l.removeWorktree('p1', r'C:\git\app-feat');
    expect(l.worktreeError(r'C:\git\app-feat'), isNull);
    expect(b.removed.length, 2);
  });

  test('서버 메모리를 못 재면 null', () async {
    final b = FakeBackend()..serverMem = null;
    final l = MaintenanceLoader(b);
    await l.refresh();
    expect(l.serverMemory, isNull);
  });
}
