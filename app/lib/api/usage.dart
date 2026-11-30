// `GET /api/projects/:id/usage` 본문 (DESIGN.md 3.3, 6.1 "사용량 API 세부").
// 모양은 web/src/api/types.ts의 `ProjectUsage`와 같다. 파싱은 types.dart와 같은 원칙으로 관대하다:
// 모르는 필드는 무시, 숫자가 아니거나 음수·NaN·무한대면 0, 모델 이름이 없는 항목은 건너뛴다.

double _money(Object? v) => v is num && v.isFinite && v > 0 ? v.toDouble() : 0;

int _count(Object? v) => v is num && v.isFinite && v > 0 ? v.toInt() : 0;

List<Object?> _list(Object? v) => v is List ? v : const [];

class ModelUsage {
  const ModelUsage({
    required this.model,
    required this.inputTokens,
    required this.outputTokens,
    required this.thinkingTokens,
    required this.cacheReadTokens,
    required this.cacheCreationTokens,
    required this.costUsd,
  });

  final String model;
  final int inputTokens;
  final int outputTokens;

  /// 출력 토큰에 포함인지 확인되지 않아([확인 필요]) 합계에 넣지 않는다 (DESIGN.md 8장).
  final int thinkingTokens;
  final int cacheReadTokens;
  final int cacheCreationTokens;
  final double costUsd;

  static ModelUsage? fromJson(Object? json) {
    if (json is! Map) return null;
    final model = json['model'];
    if (model is! String || model.isEmpty) return null;
    return ModelUsage(
      model: model,
      inputTokens: _count(json['input_tokens']),
      outputTokens: _count(json['output_tokens']),
      thinkingTokens: _count(json['thinking_tokens']),
      cacheReadTokens: _count(json['cache_read_tokens']),
      cacheCreationTokens: _count(json['cache_creation_tokens']),
      costUsd: _money(json['cost_usd']),
    );
  }
}

class SessionUsage {
  const SessionUsage({
    required this.sessionId,
    required this.costUsd,
    required this.inputTokens,
    required this.outputTokens,
    required this.thinkingTokens,
    required this.cacheReadTokens,
    required this.cacheCreationTokens,
  });

  final String sessionId;
  final double costUsd;
  final int inputTokens;
  final int outputTokens;
  final int thinkingTokens;
  final int cacheReadTokens;
  final int cacheCreationTokens;

  static SessionUsage? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['session_id'];
    if (id is! String || id.isEmpty) return null;
    return SessionUsage(
      sessionId: id,
      costUsd: _money(json['cost_usd']),
      inputTokens: _count(json['input_tokens']),
      outputTokens: _count(json['output_tokens']),
      thinkingTokens: _count(json['thinking_tokens']),
      cacheReadTokens: _count(json['cache_read_tokens']),
      cacheCreationTokens: _count(json['cache_creation_tokens']),
    );
  }
}

/// 프로젝트(루트 + 모든 worktree)의 사용량. 트랜스크립트가 없으면 0과 빈 목록이다 (오류 아님).
/// `byModel`과 `sessions`는 서버가 비용 큰 순으로 보낸다.
class ProjectUsage {
  const ProjectUsage({required this.totalCostUsd, required this.byModel, required this.sessions});

  final double totalCostUsd;
  final List<ModelUsage> byModel;
  final List<SessionUsage> sessions;

  /// 객체가 아니면 빈 결과.
  static ProjectUsage fromJson(Object? json) {
    final m = json is Map ? json : const {};
    return ProjectUsage(
      totalCostUsd: _money(m['total_cost_usd']),
      byModel: List.unmodifiable(_list(m['by_model']).map(ModelUsage.fromJson).whereType<ModelUsage>()),
      sessions: List.unmodifiable(_list(m['sessions']).map(SessionUsage.fromJson).whereType<SessionUsage>()),
    );
  }
}
