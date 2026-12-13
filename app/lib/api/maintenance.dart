// M6.9 관리 패널 API 타입 (DESIGN.md 9장 M6.9 "API", 6.1).
// 디스크 재기·정리, pitwall 상태. 파싱은 관대하게: 모르는 항목은 버리고 빠진 숫자는 0.

enum DiskItemId {
  claudeCache('claude_cache'),
  codexCache('codex_cache'),
  claudeCheckpoints('claude_checkpoints'),
  claudeTranscripts('claude_transcripts'),
  codexTranscripts('codex_transcripts'),
  temp('temp'),
  pitwallBackups('pitwall_backups');

  const DiskItemId(this.wire);

  /// 서버 값.
  final String wire;

  /// 체크포인트·대화 기록: 기간을 `history_days`(1/3/5/7)로 따로 센다.
  bool get usesHistory => this == claudeCheckpoints || this == claudeTranscripts || this == codexTranscripts;

  /// 모르는 값이면 null.
  static DiskItemId? parse(Object? v) {
    for (final id in values) {
      if (id.wire == v) return id;
    }
    return null;
  }
}

int _int(Object? v) => v is int ? v : 0;

/// 한 기간의 지울 수 있는 양 (`items[].by_days` 한 줄).
class PeriodCount {
  const PeriodCount({
    required this.days,
    required this.removableBytes,
    required this.removableFiles,
    required this.protectedFiles,
  });

  final int days;
  final int removableBytes;
  final int removableFiles;
  final int protectedFiles;

  static PeriodCount? parse(Object? json) {
    if (json is! Map || json['days'] is! int) return null;
    return PeriodCount(
      days: json['days'] as int,
      removableBytes: _int(json['removable_bytes']),
      removableFiles: _int(json['removable_files']),
      protectedFiles: _int(json['protected_files']),
    );
  }
}

/// 디스크 항목 한 줄.
class DiskItem {
  const DiskItem({
    required this.id,
    required this.root,
    required this.totalBytes,
    required this.totalFiles,
    required this.removableBytes,
    required this.removableFiles,
    required this.protectedFiles,
    this.byDays = const {},
    this.approximate = false,
  });

  final DiskItemId id;

  /// 서버가 상한(파일 수·깊이)에 걸려 세다 멈췄다. 크기·수는 그보다 크다.
  final bool approximate;

  /// 그 항목의 폴더. 없으면 null(크기는 0).
  final String? root;
  final int totalBytes;
  final int totalFiles;
  final int removableBytes;
  final int removableFiles;

  /// 세션 보호·기간 때문에 남기는 파일 수 (체크포인트·대화 기록만).
  final int protectedFiles;

  /// 기간(일)별 셈. 서버가 한 번 재서 1/3/5일을 모두 보낸다. 옛 서버면 비어 있다.
  final Map<int, PeriodCount> byDays;

  /// `days` 기간의 값으로 바꾼 줄. 그 기간 셈이 없으면 null.
  DiskItem? forDays(int days) {
    final p = byDays[days];
    if (p == null) return null;
    return DiskItem(
      id: id,
      root: root,
      totalBytes: totalBytes,
      totalFiles: totalFiles,
      removableBytes: p.removableBytes,
      removableFiles: p.removableFiles,
      protectedFiles: p.protectedFiles,
      byDays: byDays,
      approximate: approximate,
    );
  }

  static DiskItem? parse(Object? json) {
    if (json is! Map) return null;
    final id = DiskItemId.parse(json['id']);
    if (id == null) return null;
    final root = json['root'];
    final periods = json['by_days'];
    return DiskItem(
      id: id,
      root: root is String ? root : null,
      totalBytes: _int(json['total_bytes']),
      totalFiles: _int(json['total_files']),
      removableBytes: _int(json['removable_bytes']),
      removableFiles: _int(json['removable_files']),
      protectedFiles: _int(json['protected_files']),
      approximate: json['approximate'] == true,
      byDays: {
        if (periods is List)
          for (final p in periods.map(PeriodCount.parse).whereType<PeriodCount>()) p.days: p,
      },
    );
  }
}

/// `GET /api/maintenance/disk`.
class DiskScan {
  const DiskScan({required this.days, required this.items, this.historyDays = defaultHistoryDays});
  final int days;

  /// 체크포인트·대화 기록 줄의 기간.
  final int historyDays;
  final List<DiskItem> items;

  static const defaultHistoryDays = 7;

  /// 다시 재지 않고 `days`(체크포인트·대화 기록은 [historyDays]) 기간으로 바꾼 결과.
  /// 그 기간 셈이 없는 줄이 하나라도 있으면 null(서버에 다시 묻는다).
  DiskScan? forDays(int days, {int? historyDays}) {
    final history = historyDays ?? this.historyDays;
    final next = <DiskItem>[];
    for (final item in items) {
      final changed = item.forDays(item.id.usesHistory ? history : days);
      if (changed == null) return null;
      next.add(changed);
    }
    return DiskScan(days: days, historyDays: history, items: next);
  }

  static DiskScan parse(Object? json) {
    if (json is! Map) return const DiskScan(days: 1, items: []);
    final items = json['items'];
    return DiskScan(
      days: json['days'] is int ? json['days'] as int : 1,
      historyDays: json['history_days'] is int ? json['history_days'] as int : defaultHistoryDays,
      items: items is List ? items.map(DiskItem.parse).whereType<DiskItem>().toList() : const [],
    );
  }
}

/// `POST /api/maintenance/disk/clean`.
class CleanReport {
  const CleanReport({
    required this.removedFiles,
    required this.removedBytes,
    required this.skippedInUse,
    required this.skippedProtected,
  });

  final int removedFiles;
  final int removedBytes;

  /// 사용 중이거나 권한이 없어 못 지운 파일 수.
  final int skippedInUse;
  final int skippedProtected;

  static CleanReport parse(Object? json) {
    final m = json is Map ? json : const {};
    return CleanReport(
      removedFiles: _int(m['removed_files']),
      removedBytes: _int(m['removed_bytes']),
      skippedInUse: _int(m['skipped_in_use']),
      skippedProtected: _int(m['skipped_protected']),
    );
  }
}

/// `GET /api/status`. 서버 메모리는 여기에 없다(앱이 runner 채널로 잰다).
class ServerStatus {
  const ServerStatus({
    required this.pid,
    required this.uptimeSecs,
    required this.sessionsLive,
    required this.sessionsEnded,
    required this.ptysLive,
    required this.ptysExited,
    required this.ringBytes,
  });

  final int pid;
  final int uptimeSecs;
  final int sessionsLive;
  final int sessionsEnded;
  final int ptysLive;
  final int ptysExited;
  final int ringBytes;

  static ServerStatus parse(Object? json) {
    final m = json is Map ? json : const {};
    return ServerStatus(
      pid: _int(m['pid']),
      uptimeSecs: _int(m['uptime_secs']),
      sessionsLive: _int(m['sessions_live']),
      sessionsEnded: _int(m['sessions_ended']),
      ptysLive: _int(m['ptys_live']),
      ptysExited: _int(m['ptys_exited']),
      ringBytes: _int(m['ring_bytes']),
    );
  }
}
