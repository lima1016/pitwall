// 마지막에 고른 에이전트 저장 (`app_settings.json` `last_agent`, DESIGN.md 4.8).

import '../api/agent.dart';

abstract interface class AgentStore {
  /// 없거나 모르는 값이면 Claude Code.
  Agent loadLastAgent();

  /// Claude Code면 키를 뺀다.
  Future<void> saveLastAgent(Agent agent);
}

abstract interface class CodexReviewStore {
  Map<String, CodexReview> loadReviews();
  Future<void> saveReviews(Map<String, CodexReview> reviews);
}

/// 새 Claude 세션의 권한 모드 (`app_settings.json` `claude_permission`, DESIGN.md 4.5).
abstract interface class ClaudePermissionStore {
  Map<String, ClaudePermission> loadPermissions();
  Future<void> savePermissions(Map<String, ClaudePermission> modes);
}
