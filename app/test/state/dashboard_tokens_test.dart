// 대시보드 가독성 개편: 축약 표기, 프로젝트별·모델별 토큰 행 (DESIGN.md 8.1 "가독성 개편 + 프로젝트별 토큰").

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/api/usage.dart';
import 'package:pitwall_app/state/dashboard_data.dart';
import 'package:pitwall_app/state/dashboard_tokens.dart';
import 'package:pitwall_app/state/usage_loader.dart';

ModelUsage m(String model, {double cost = 0, int i = 0, int o = 0, int t = 0, int cr = 0, int cw = 0}) => ModelUsage(
  model: model,
  inputTokens: i,
  outputTokens: o,
  thinkingTokens: t,
  cacheReadTokens: cr,
  cacheCreationTokens: cw,
  costUsd: cost,
);

ProjectSummary pr(String id) =>
    ProjectSummary(id: id, name: id.toUpperCase(), path: '', sessionCount: 0, waitingCount: 0);

ProjectUsage u(List<ModelUsage> models, {double cost = 0}) =>
    ProjectUsage(totalCostUsd: cost, byModel: models, sessions: const []);

void main() {
  group('formatCompact: 축약 표기', () {
    test('1000 미만은 그대로', () {
      expect(formatCompact(0), '0');
      expect(formatCompact(7), '7');
      expect(formatCompact(999), '999');
    });

    test('K·M·B, 100 미만 단위는 소수 한 자리, .0은 뺀다', () {
      expect(formatCompact(1000), '1K');
      expect(formatCompact(1234), '1.2K');
      expect(formatCompact(34500), '34.5K');
      expect(formatCompact(345678), '346K');
      expect(formatCompact(1200000), '1.2M');
      expect(formatCompact(12345678), '12.3M');
      expect(formatCompact(123456789), '123M');
      expect(formatCompact(1234567890), '1.2B');
    });

    test('반올림으로 1000이 되면 다음 단위', () {
      expect(formatCompact(999499), '999K');
      expect(formatCompact(999500), '1M');
      expect(formatCompact(999999999), '1B');
      expect(formatCompact(99960), '100K');
    });

    test('음수', () {
      expect(formatCompact(-1500), '-1.5K');
    });
  });

  test('mergeModels는 종류별 토큰도 합친다', () {
    final merged = mergeModels([m('opus', i: 1, o: 2, t: 50, cr: 3, cw: 4), m('opus', i: 10, o: 20, cr: 30, cw: 40)]);
    final t = merged.single.totals;
    expect((t.input, t.output, t.cacheRead, t.cacheWrite), (11, 22, 33, 44));
    expect(merged.single.tokens, 110);
  });

  group('projectTokenRows', () {
    test('총 토큰 큰 순, 같으면 목록 순서. 데이터 없음·실패는 그 뒤, 불러오는 중은 맨 끝', () {
      final rows = projectTokenRows(
        [pr('a'), pr('b'), pr('c'), pr('d'), pr('e'), pr('f'), pr('g')],
        {
          'a': UsageLoaded(u([m('x', i: 10)], cost: 1)),
          'b': UsageLoaded(u([m('x', i: 100, cr: 900)], cost: 2.5)),
          'c': const UsageFailed('boom'),
          'd': UsageLoaded(u([m('x', o: 10)])),
          'e': UsageLoaded(u(const [])),
          // f: 불러오는 중
          'g': UsageLoaded(u([m('x', t: 500)])), // thinking만 있으면 0 → 데이터 없음
        },
      );
      expect(rows.map((r) => r.key), ['b', 'a', 'd', 'c', 'e', 'g', 'f']);
      expect(rows.map((r) => r.status), [
        RowStatus.ok,
        RowStatus.ok,
        RowStatus.ok,
        RowStatus.noData,
        RowStatus.noData,
        RowStatus.noData,
        RowStatus.loading,
      ]);
      expect(rows.first.label, 'B');
      expect(rows.first.total, 1000);
      expect(rows.first.cost, 2.5);
      expect(rows.first.tokens!.cacheRead, 900);
      expect(rows[3].reason, 'boom');
      expect(rows[3].tokens, isNull);
      expect(rows[3].cost, isNull);
      expect(rows.last.tokens, isNull);
    });

    test('maxTotal은 가장 큰 총 토큰', () {
      final rows = projectTokenRows([pr('a'), pr('b')], {
        'a': UsageLoaded(u([m('x', i: 3)])),
        'b': UsageLoaded(u([m('x', i: 7)])),
      });
      expect(maxTotal(rows), 7);
      expect(maxTotal(const []), 0);
    });
  });

  test('modelTokenStackRows: 모델별 종류 합계, 총 토큰 큰 순, 비용', () {
    final rows = modelTokenStackRows(
      mergeModels([m('opus', cost: 4, i: 1), m('haiku', cost: 1, cr: 50), m('opus', cost: 1, o: 2)]),
    );
    expect(rows.map((r) => r.key), ['haiku', 'opus']);
    expect(rows.last.total, 3);
    expect(rows.last.cost, 5);
    expect(rows.every((r) => r.status == RowStatus.ok), isTrue);
  });
}
