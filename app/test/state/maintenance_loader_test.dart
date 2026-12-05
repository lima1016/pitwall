// M6.9 대시보드 관리 패널의 상태 (DESIGN.md 9장 M6.9). 타이머 없이 부를 때만 재고, 늦게 온 옛 응답은 버린다.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/maintenance.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/state/maintenance_loader.dart';

DiskItem item(DiskItemId id, {int removableFiles = 1, int removableBytes = 100, bool byDays = false}) => DiskItem(
  id: id,
  root: 'r',
  totalBytes: 1000,
  totalFiles: 10,
  removableBytes: removableBytes,
  removableFiles: removableFiles,
  protectedFiles: 0,
  byDays: {
    if (byDays)
      for (final d in id.usesHistory ? [1, 3, 5, 7] : [1, 3, 5])
        d: PeriodCount(days: d, removableBytes: 100 ~/ d, removableFiles: 6 ~/ d, protectedFiles: 0),
  },
);

class FakeBackend implements MaintenanceBackend {
  final scans = <int>[];
  final cleaned = <(Set<DiskItemId>, int)>[];
  final memoryPids = <int>[];
  Completer<DiskScan>? hold;
  Object? scanError;
  int? serverMem = 2048;

  /// 서버가 `by_days`를 보내는지 (옛 서버면 false).
  bool byDays = false;

  /// refresh=1로 부른 횟수.
  int forced = 0;

  /// 재기마다 받은 history_days.
  final historyScans = <int>[];

  @override
  Future<DiskScan> diskScan(int days, {int historyDays = 7, bool refresh = false}) {
    scans.add(days);
    historyScans.add(historyDays);
    if (refresh) forced++;
    final e = scanError;
    if (e != null) return Future.error(e);
    final h = hold;
    if (h != null) return h.future;
    return Future.value(DiskScan(days: days, items: [for (final id in DiskItemId.values) item(id, byDays: byDays)]));
  }

  Object? cleanErr;

  final cleanedHistory = <int>[];

  @override
  Future<CleanReport> cleanDisk(Set<DiskItemId> ids, int days, {int historyDays = 7}) async {
    cleaned.add((ids, days));
    cleanedHistory.add(historyDays);
    final e = cleanErr;
    if (e != null) throw e;
    return const CleanReport(removedFiles: 3, removedBytes: 300, skippedInUse: 1, skippedProtected: 0);
  }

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
  Future<int?> serverMemory(int pid) async {
    memoryPids.add(pid);
    return serverMem;
  }

  @override
  int appMemory() => 4096;
}

void main() {
  test('refresh는 디스크와 상태를 재고 서버 메모리는 상태의 pid로 잰다', () async {
    final b = FakeBackend();
    final l = MaintenanceLoader(b);
    await l.refresh();
    expect(b.scans, [1]);
    expect(l.disk, isA<Loaded<DiskScan>>());
    expect(b.memoryPids, [77]);
    expect(l.serverMemory, 2048);
    expect(l.appMemory, 4096);
    expect(l.checked, {DiskItemId.claudeCache, DiskItemId.temp, DiskItemId.pitwallBackups});
  });

  test('열 때는 서버 캐시를 쓰고, refresh(force: true)일 때만 다시 재라고 한다', () async {
    final b = FakeBackend();
    final l = MaintenanceLoader(b);
    await l.refresh();
    expect(b.forced, 0);
    await l.refresh(force: true);
    expect(b.forced, 1);
    await l.clean();
    expect(b.forced, 1, reason: '정리 뒤에는 서버가 스스로 다시 잰다');
  });

  test('재는 중(정리 뒤 다시 재기 포함)에는 measuring이고, 그동안 다시 재기는 무시한다(서버는 409)', () async {
    final b = FakeBackend()..hold = Completer<DiskScan>();
    final l = MaintenanceLoader(b);
    final first = l.refresh();
    expect(l.measuring, isTrue);
    await l.refresh(force: true);
    expect(b.scans, [1], reason: '재는 중에는 보내지 않는다');
    b.hold!.complete(DiskScan(days: 1, items: [for (final id in DiskItemId.values) item(id)]));
    await first;
    expect(l.measuring, isFalse);
    expect(l.disk, isA<Loaded<DiskScan>>());
    await l.refresh(force: true);
    expect(b.forced, 1);
  });

  test('체크포인트·대화 기록 기간은 따로(기본 7): 바꾸면 그 줄만 바뀌고, 재기·정리에 같이 보낸다', () async {
    final b = FakeBackend()..byDays = true;
    final l = MaintenanceLoader(b);
    expect(l.historyDays, 7);
    await l.refresh();
    expect(b.historyScans, [7]);
    await l.setHistoryDays(3);
    expect(b.scans, [1], reason: '받아 둔 기간별 셈으로 바꾼다');
    final after = (l.disk as Loaded<DiskScan>).value;
    DiskItem row(DiskScan s, DiskItemId id) => s.items.firstWhere((i) => i.id == id);
    expect(row(after, DiskItemId.claudeTranscripts).removableFiles, 2);
    expect(row(after, DiskItemId.temp).removableFiles, 6, reason: '다른 줄은 1일 그대로');
    expect(l.periodOf(DiskItemId.claudeCheckpoints), 3);
    expect(l.periodOf(DiskItemId.temp), 1);
    l.toggle(DiskItemId.claudeTranscripts, true);
    await l.clean();
    expect(b.cleanedHistory, [3]);
    expect(b.historyScans.last, 3);
  });

  test('기간을 바꾸면 받아 둔 기간별 셈으로 바로 바꾸고 서버에 다시 묻지 않는다', () async {
    final b = FakeBackend()..byDays = true;
    final l = MaintenanceLoader(b);
    await l.refresh();
    await l.setDays(3);
    expect(b.scans, [1]);
    final scan = (l.disk as Loaded<DiskScan>).value;
    expect(scan.days, 3);
    expect(scan.items.first.removableFiles, 2);
    expect(l.selectedFiles, 6);
  });

  test('기간별 셈이 없으면(옛 서버) 그 기간으로 다시 잰다', () async {
    final b = FakeBackend();
    final l = MaintenanceLoader(b);
    await l.refresh();
    await l.setDays(5);
    expect(l.days, 5);
    expect(b.scans, [1, 5]);
  });

  test('늦게 온 옛 재기 응답은 버린다', () async {
    final b = FakeBackend();
    final l = MaintenanceLoader(b);
    final old = Completer<DiskScan>();
    b.hold = old;
    final first = l.refresh();
    b.hold = null;
    await l.setDays(3);
    old.complete(const DiskScan(days: 1, items: []));
    await first;
    expect((l.disk as Loaded<DiskScan>).value.days, 3);
  });

  test('정리는 고른 항목과 기간으로 보내고 결과를 남긴 뒤 다시 잰다', () async {
    final b = FakeBackend();
    final l = MaintenanceLoader(b);
    await l.refresh();
    l.toggle(DiskItemId.temp, false);
    l.toggle(DiskItemId.claudeTranscripts, true);
    await l.clean();
    expect(b.cleaned.single.$1, {DiskItemId.claudeCache, DiskItemId.claudeTranscripts, DiskItemId.pitwallBackups});
    expect(b.cleaned.single.$2, 1);
    expect(l.lastClean?.removedFiles, 3);
    expect(b.scans.length, 2);
  });

  test('정리 뒤 다시 재는 동안 줄을 그대로 둔다(불러오는 중으로 바꾸지 않음), 고른 항목을 기억한다', () async {
    final b = FakeBackend();
    final l = MaintenanceLoader(b);
    await l.refresh();
    final seen = <bool>[];
    l.addListener(() => seen.add(l.disk is Loading<DiskScan>));
    await l.clean();
    expect(seen, everyElement(isFalse));
    expect(l.cleanedIds, {DiskItemId.claudeCache, DiskItemId.temp, DiskItemId.pitwallBackups});
    expect(l.lastClean, isNotNull);
  });

  test('정리 결과는 체크·기간을 바꾸거나 새로고침하면 지워진다', () async {
    final b = FakeBackend();
    final l = MaintenanceLoader(b);
    await l.refresh();
    Future<void> again() async {
      await l.clean();
      expect(l.lastClean, isNotNull);
    }

    await again();
    l.toggle(DiskItemId.temp, false);
    expect(l.lastClean, isNull);
    expect(l.cleanedIds, isEmpty);
    await again();
    await l.setDays(3);
    expect(l.lastClean, isNull);
    expect(l.cleanedIds, isEmpty);
    await again();
    await l.refresh();
    expect(l.lastClean, isNull);
    expect(l.cleanedIds, isEmpty);
  });

  test('정리가 실패하면 이유를 남기고 고른 항목은 기억한다', () async {
    final b = FakeBackend()..cleanErr = TimeoutException('x');
    final l = MaintenanceLoader(b);
    await l.refresh();
    await l.clean();
    expect(l.cleanError, isNotNull);
    expect(l.lastClean, isNull);
    expect(l.cleanedIds, isNotEmpty);
    expect(l.cleaning, isFalse);
  });

  test('지울 양은 체크한 항목만 더한다', () async {
    final l = MaintenanceLoader(FakeBackend());
    await l.refresh();
    expect(l.selectedFiles, 3);
    expect(l.selectedBytes, 300);
  });

  test('서버 메모리를 못 재면 null', () async {
    final b = FakeBackend()..serverMem = null;
    final l = MaintenanceLoader(b);
    await l.refresh();
    expect(l.serverMemory, isNull);
  });

  test('재기가 제한 시간을 넘기면 "서버에 연결할 수 없음"이 아니라 늦어서 멈췄다고 알린다', () async {
    final b = FakeBackend()..scanError = TimeoutException('slow');
    final l = MaintenanceLoader(b);
    await l.refresh();
    expect(l.disk, isA<Failed<DiskScan>>());
    expect((l.disk as Failed<DiskScan>).message, ko.diskTimedOut);
  });
}
