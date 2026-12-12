// 기본 에이전트 저장 (`app_settings.json` `default_agent`, DESIGN.md 4.8).

import '../api/agent.dart';

abstract interface class DefaultAgentStore {
  /// 없거나 모르는 값이면 Claude Code.
  Agent loadDefaultAgent();

  /// Claude Code(기본)면 키를 뺀다.
  Future<void> saveDefaultAgent(Agent agent);
}
