// M6.9 관리 패널 API 타입 (DESIGN.md 9장 M6.9 "API", 6.1).
// 디스크 재기·정리, pitwall 상태. 파싱은 관대하게: 모르는 항목은 버리고 빠진 숫자는 0.

enum DiskItemId {
  claudeCache('claude_cache'),
  claudeCheckpoints('claude_checkpoints'),
  claudeTranscripts('claude_transcripts'),
  temp('temp'),
  pitwallBackups('pitwall_backups');

  const DiskItemId(this.wire);

  /// 서버 값.
  final String wire;

  /// 모르는 값이면 null.
  static DiskItemId? parse(Object? v) {
    for (final id in values) {
      if (id.wire == v) return id;
    }
    return null;
  }
}

int _int(Object? v) => v is int ? v : 0;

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
  });

  final DiskItemId id;

  /// 그 항목의 폴더. 없으면 null(크기는 0).
  final String? root;
  final int totalBytes;
  final int totalFiles;
  final int removableBytes;
  final int removableFiles;

  /// 세션 보호·기간 때문에 남기는 파일 수 (체크포인트·대화 기록만).
  final int protectedFiles;

  static DiskItem? parse(Object? json) {
    if (json is! Map) return null;
    final id = DiskItemId.parse(json['id']);
    if (id == null) return null;
    final root = json['root'];
    return DiskItem(
      id: id,
      root: root is String ? root : null,
      totalBytes: _int(json['total_bytes']),
      totalFiles: _int(json['total_files']),
      removableBytes: _int(json['removable_bytes']),
      removableFiles: _int(json['removable_files']),
      protectedFiles: _int(json['protected_files']),
    );
  }
}

/// `GET /api/maintenance/disk`.
class DiskScan {
  const DiskScan({required this.days, required this.items});
  final int days;
  final List<DiskItem> items;

  static DiskScan parse(Object? json) {
    if (json is! Map) return const DiskScan(days: 1, items: []);
    final items = json['items'];
    return DiskScan(
      days: json['days'] is int ? json['days'] as int : 1,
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
