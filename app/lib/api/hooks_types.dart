// Claude Code hook 설치 API 타입 (DESIGN.md 6.1 `/api/hooks/*`, #40).
// 서버가 경로와 명령을 정한다. 앱은 읽어서 보여 주고, 사용자가 [추가]·[연결 해제]를 눌렀을 때만 쓰기 요청을 보낸다.

enum HookState {
  installed,
  missing,
  outdated,

  /// Codex만: 이 PC에 Codex가 없다(`CODEX_HOME`·`~/.codex` 없음, DESIGN.md 4.8).
  unavailable;

  /// 서버 값. 모르는 값이면 null(화면은 "확인할 수 없음").
  static HookState? parse(Object? v) => switch (v) {
    'installed' => HookState.installed,
    'missing' => HookState.missing,
    'outdated' => HookState.outdated,
    'unavailable' => HookState.unavailable,
    _ => null,
  };

  /// 보드 위 연결 카드를 보여야 하는 상태.
  bool get needsConnect => this == HookState.missing || this == HookState.outdated;
}

/// `GET /api/hooks/status` (`?agent=codex`).
class HookStatus {
  const HookStatus({required this.state, required this.settingsPath, this.needsTrust = false, this.otherCopy = false});
  final HookState state;

  /// [HookState.unavailable]이면 빈 문자열.
  final String settingsPath;

  /// Codex만: pitwall hook이 있는데 Codex에서 아직 승인하지 않았다(`/hooks`).
  final bool needsTrust;

  /// 다른 pitwall 홈(설치본·개발 빌드)의 hook 사본으로 연결돼 있다. 연결됨으로 본다.
  final bool otherCopy;

  static HookStatus? parse(Object? json) {
    if (json is! Map) return null;
    final state = HookState.parse(json['state']);
    if (state == HookState.unavailable) return const HookStatus(state: HookState.unavailable, settingsPath: '');
    final path = json['settings_path'];
    if (state == null || path is! String) return null;
    return HookStatus(
      state: state,
      settingsPath: path,
      needsTrust: json['needs_trust'] == true,
      otherCopy: json['other_copy'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is HookStatus &&
      other.state == state &&
      other.settingsPath == settingsPath &&
      other.needsTrust == needsTrust &&
      other.otherCopy == otherCopy;

  @override
  int get hashCode => Object.hash(state, settingsPath, needsTrust, otherCopy);
}

/// 미리 보기 한 줄: 이 이벤트에 이 명령을 추가하거나(경로가 바뀌었으면) 고친다.
class HookChange {
  const HookChange({required this.event, required this.command, required this.update});
  final String event;
  final String command;

  /// true면 경로 변경, false면 추가.
  final bool update;
}

/// `GET /api/hooks/preview`.
class HookPreview {
  const HookPreview({required this.settingsPath, required this.changes, required this.backup});
  final String settingsPath;
  final List<HookChange> changes;

  /// 지금 파일이 있어 설치할 때 백업이 생긴다(없으면 새 파일).
  final bool backup;

  static HookPreview? parse(Object? json) {
    if (json is! Map) return null;
    final path = json['settings_path'];
    final list = json['changes'];
    if (path is! String || list is! List) return null;
    final changes = <HookChange>[
      for (final c in list)
        if (c is Map && c['event'] is String && c['command'] is String)
          HookChange(event: c['event'] as String, command: c['command'] as String, update: c['action'] == 'update'),
    ];
    return HookPreview(settingsPath: path, changes: changes, backup: json['backup'] == true);
  }
}

/// `POST /api/hooks/install` · `/uninstall`.
class HookApplied {
  const HookApplied({required this.status, required this.changed, this.backupPath});
  final HookStatus status;
  final bool changed;
  final String? backupPath;

  static HookApplied? parse(Object? json) {
    final status = HookStatus.parse(json);
    if (status == null || json is! Map) return null;
    final backup = json['backup_path'];
    return HookApplied(status: status, changed: json['changed'] == true, backupPath: backup is String ? backup : null);
  }
}
