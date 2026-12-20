// 마지막에 고른 에이전트 저장 (`app_settings.json` `last_agent`, DESIGN.md 4.8).

import '../api/agent.dart';
import '../api/launch_types.dart';

abstract interface class AgentStore {
  /// 없거나 모르는 값이면 Claude Code.
  Agent loadLastAgent();

  /// Claude Code면 키를 뺀다.
  Future<void> saveLastAgent(Agent agent);

  /// 새 세션 창의 마지막 위치 (`last_location`). 없거나 모르는 값이면 메인 폴더.
  LaunchLocation loadLastLocation();

  /// 메인 폴더면 키를 뺀다.
  Future<void> saveLastLocation(LaunchLocation location);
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
