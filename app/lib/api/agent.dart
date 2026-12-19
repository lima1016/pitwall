// 세션을 돌리는 에이전트 (서버 `agent`, DESIGN.md 4.8).

enum Agent {
  claude('claude'),
  codex('codex');

  const Agent(this.wire);
  final String wire;

  /// 없거나 모르는 값이면 Claude Code (옛 서버는 보내지 않는다).
  static Agent parse(Object? v) => v == 'codex' ? codex : claude;
}

/// 새 Codex 세션의 승인 검토 방식. codex는 CLI 설정을 따른다.
enum CodexReview {
  codex('codex'),
  user('user'),
  autoReview('auto_review');

  const CodexReview(this.wire);
  final String wire;
  static CodexReview parse(Object? value) => values.firstWhere((v) => v.wire == value, orElse: () => codex);
}

/// 새 Claude 세션의 권한 모드(`claude_permission`, DESIGN.md 4.5). claude는 Claude 설정을 따른다.
enum ClaudePermission {
  claude('claude'),
  acceptEdits('accept_edits'),
  auto('auto'),
  bypass('bypass');

  const ClaudePermission(this.wire);
  final String wire;
  static ClaudePermission parse(Object? value) => values.firstWhere((v) => v.wire == value, orElse: () => claude);
}
