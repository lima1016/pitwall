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
