// 세션을 돌리는 에이전트 (서버 `agent`, DESIGN.md 4.8).

enum Agent {
  claude('claude'),
  codex('codex');

  const Agent(this.wire);
  final String wire;

  /// 없거나 모르는 값이면 Claude Code (옛 서버는 보내지 않는다).
  static Agent parse(Object? v) => v == 'codex' ? codex : claude;
}
