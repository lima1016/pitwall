// 사용 한도 API 타입 (DESIGN.md 4.5 "사용 한도", 4.8, 6.1 `GET /api/usage-limits`).
// 파싱은 관대하게: 틀린 칸은 버리고, 남는 칸이 없으면 null.

/// 사용률과 초기화 시각이 있는 칸 하나.
class LimitWindow {
  const LimitWindow({required this.percent, this.resetsAt, this.windowMins, this.period, this.usedUsd, this.limitUsd});

  /// 0~100. 지출 한도는 넘으면 100보다 클 수 있다.
  final double percent;
  final DateTime? resetsAt;

  /// Codex 창 길이(분). 300이면 5시간, 10080이면 주간.
  final int? windowMins;

  /// 지출 한도 기간: `daily`·`weekly`·`monthly`.
  final String? period;
  final double? usedUsd;
  final double? limitUsd;

  bool get isSpend => period != null || usedUsd != null || limitUsd != null;
}

/// 한 에이전트의 칸들. 비어 있으면 만들지 않는다.
class AgentLimits {
  const AgentLimits(this.windows);
  final List<LimitWindow> windows;
}

class UsageLimits {
  const UsageLimits({this.claude, this.codex});
  final AgentLimits? claude;
  final AgentLimits? codex;

  bool get isEmpty => claude == null && codex == null;

  static const empty = UsageLimits();

  static UsageLimits parse(Object? json) {
    if (json is! Map) return empty;
    return UsageLimits(claude: _claude(json['claude']), codex: _codex(json['codex']));
  }
}

double? _num(Object? v) => v is num && v.isFinite && v >= 0 ? v.toDouble() : null;

DateTime? _epoch(Object? v) => v is int && v > 0 ? DateTime.fromMillisecondsSinceEpoch(v * 1000) : null;

AgentLimits? _agent(List<LimitWindow> windows) => windows.isEmpty ? null : AgentLimits(windows);

LimitWindow? _window(Object? v, {int? mins}) {
  if (v is! Map) return null;
  final percent = _num(v['used_percentage']);
  if (percent == null) return null;
  return LimitWindow(percent: percent, resetsAt: _epoch(v['resets_at']), windowMins: mins);
}

AgentLimits? _claude(Object? v) {
  if (v is! Map) return null;
  final spend = v['spend_limit'];
  final period = spend is Map ? spend['period'] : null;
  return _agent([
    ?_window(v['five_hour'], mins: 300),
    ?_window(v['seven_day'], mins: 10080),
    if (spend is Map && _num(spend['used_percentage']) != null)
      LimitWindow(
        percent: _num(spend['used_percentage'])!,
        resetsAt: _epoch(spend['resets_at']),
        period: period is String ? period : 'spend',
        usedUsd: _num(spend['used_usd']),
        limitUsd: _num(spend['limit_usd']),
      ),
  ]);
}

AgentLimits? _codex(Object? v) {
  if (v is! Map || v['windows'] is! List) return null;
  return _agent([
    for (final w in v['windows'] as List)
      if (w is Map && _num(w['used_percent']) != null)
        LimitWindow(
          percent: _num(w['used_percent'])!,
          resetsAt: _epoch(w['resets_at']),
          windowMins: w['window_mins'] is int ? w['window_mins'] as int : null,
        ),
  ]);
}
