// 토큰 중심 대시보드의 계산: 축약 표기와 프로젝트별·모델별 쌓은 막대 행
// (DESIGN.md 8.1 "M5.4 대시보드" → "가독성 개편 + 프로젝트별 토큰"). 위젯을 모르는 순수 함수다.

import '../api/types.dart';
import 'dashboard_data.dart';
import 'usage_loader.dart';

/// 큰 수를 짧게: `999`, `1.2K`, `34.5K`, `346K`, `1.2M`, `123M`, `1.2B`.
/// 100 미만 단위까지 소수 한 자리, `.0`은 뺀다. 반올림해 1000이 되면 다음 단위로 올린다.
String formatCompact(int value) {
  if (value < 0) return '-${formatCompact(-value)}';
  if (value < 1000) return '$value';
  const units = ['K', 'M', 'B', 'T'];
  var scaled = value / 1000;
  var unit = 0;
  while (true) {
    final text = _short(scaled);
    // 반올림 결과가 1000이면 (예: 999,500 → "1000K") 다음 단위로.
    if (double.parse(text) >= 1000 && unit < units.length - 1) {
      scaled /= 1000;
      unit++;
      continue;
    }
    return '$text${units[unit]}';
  }
}

String _short(double v) {
  final s = v < 100 ? v.toStringAsFixed(1) : v.toStringAsFixed(0);
  return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
}

/// 행 상태: 값이 있음, 데이터 없음(빈 사용량·실패), 아직 불러오는 중.
enum RowStatus { ok, noData, loading }

/// 쌓은 막대 한 줄 (프로젝트 또는 모델).
class TokenRow {
  const TokenRow({
    required this.key,
    required this.label,
    this.status = RowStatus.ok,
    this.tokens,
    this.cost,
    this.reason,
  });
  final String key;
  final String label;
  final RowStatus status;

  /// `ok`일 때만 있다.
  final TokenTotals? tokens;

  /// API 환산 비용 (보조 정보). `ok`일 때만 있다.
  final double? cost;

  /// 실패한 프로젝트의 이유 (툴팁에만 쓴다).
  final String? reason;

  int get total => tokens?.all ?? 0;
}

/// 값이 큰 순. 같으면 원래 순서 (`List.sort`는 안정 정렬이 아니다).
List<TokenRow> _byTotalDesc(List<TokenRow> rows) {
  final indexed = [for (var i = 0; i < rows.length; i++) (i, rows[i])];
  indexed.sort((a, b) {
    final c = b.$2.total.compareTo(a.$2.total);
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  return [for (final e in indexed) e.$2];
}

/// 프로젝트별 토큰: 값이 있는 프로젝트는 총 토큰 큰 순, 그 뒤에 데이터 없음(빈 결과·실패), 맨 끝에 불러오는 중.
/// 각 묶음 안에서는 프로젝트 목록 순서.
List<TokenRow> projectTokenRows(List<ProjectSummary> projects, Map<String, UsageLoad> loads) {
  final ok = <TokenRow>[], none = <TokenRow>[], loading = <TokenRow>[];
  for (final p in projects) {
    switch (loads[p.id]) {
      case UsageLoaded(:final usage):
        final t = TokenTotals.of(usage.byModel);
        if (t.all > 0) {
          ok.add(TokenRow(key: p.id, label: p.name, tokens: t, cost: usage.totalCostUsd));
        } else {
          none.add(TokenRow(key: p.id, label: p.name, status: RowStatus.noData));
        }
      case UsageFailed(:final message):
        none.add(TokenRow(key: p.id, label: p.name, status: RowStatus.noData, reason: message));
      case UsageLoading() || null:
        loading.add(TokenRow(key: p.id, label: p.name, status: RowStatus.loading));
    }
  }
  return [..._byTotalDesc(ok), ...none, ...loading];
}

/// 모델별 토큰: 프로젝트를 가로질러 합친 모델마다 한 줄, 총 토큰 큰 순.
List<TokenRow> modelTokenStackRows(List<MergedModel> merged) => _byTotalDesc([
  for (final m in merged) TokenRow(key: m.model, label: m.model, tokens: m.totals, cost: m.cost),
]);

/// 막대 길이의 기준 (가장 많이 쓴 줄의 총 토큰).
int maxTotal(List<TokenRow> rows) => rows.fold(0, (s, r) => r.total > s ? r.total : s);
