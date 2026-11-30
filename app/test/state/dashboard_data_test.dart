// 대시보드 숫자: 웹 Dashboard.tsx / format.ts / session.ts countByGroup과 같은 결과인지 (DESIGN.md 9장 M5.4).

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/api/usage.dart';
import 'package:pitwall_app/state/dashboard_data.dart';

Session s(String id, Status status) => Session(
  id: id,
  projectId: 'p1',
  workspace: r'C:\git\app',
  branch: null,
  origin: const ObservedOrigin(),
  status: status,
  currentActivity: null,
  lastPrompt: null,
  pending: null,
  stale: false,
  startedAt: null,
  updatedAt: null,
);

ModelUsage m(String model, {double cost = 0, int i = 0, int o = 0, int t = 0, int cr = 0, int cw = 0}) => ModelUsage(
  model: model,
  inputTokens: i,
  outputTokens: o,
  thinkingTokens: t,
  cacheReadTokens: cr,
  cacheCreationTokens: cw,
  costUsd: cost,
);

void main() {
  group('형식 (웹 format.ts)', () {
    test('formatUsd: 소수 2자리, 천단위', () {
      expect(formatUsd(0), r'$0.00');
      expect(formatUsd(1234.5), r'$1,234.50');
      expect(formatUsd(1234567.891), r'$1,234,567.89');
      expect(formatUsd(0.005), r'$0.01');
      expect(formatUsd(999.999), r'$1,000.00');
      expect(formatUsd(12), r'$12.00');
      expect(formatUsd(double.nan), r'$0.00');
    });

    test('formatTokens: 천단위', () {
      expect(formatTokens(0), '0');
      expect(formatTokens(999), '999');
      expect(formatTokens(1000), '1,000');
      expect(formatTokens(1234567), '1,234,567');
    });
  });

  test('countByGroup: 입력 대기·작업 중·완료 (웹 규칙)', () {
    final c = countByGroup([
      s('a', Status.needsPermission),
      s('b', Status.needsInput),
      s('c', Status.working),
      s('d', Status.starting),
      s('e', Status.idle),
      s('f', Status.ended),
      s('g', Status.failed),
      s('h', Status.stopped),
      s('i', Status.unknown),
    ]);
    expect((c.waiting, c.working, c.done), (2, 2, 2));
    expect(c.total, 6);
  });

  test('TokenTotals: 종류별 합계, thinking은 넣지 않는다', () {
    final t = TokenTotals.of([m('a', i: 1, o: 2, t: 100, cr: 3, cw: 4), m('b', i: 10, o: 20, cr: 30, cw: 40)]);
    expect((t.input, t.output, t.cacheRead, t.cacheWrite), (11, 22, 33, 44));
    expect(t.all, 110);
  });

  test('mergeModels: 프로젝트를 가로질러 같은 이름을 합친다', () {
    final merged = mergeModels([
      m('opus', cost: 1, i: 1, o: 1, t: 50),
      m('haiku', cost: 5, i: 100),
      m('opus', cost: 2, cr: 10, cw: 3),
    ]);
    expect(merged.map((x) => x.model), ['opus', 'haiku']);
    expect(merged[0].cost, 3);
    expect(merged[0].tokens, 15); // thinking 제외
    expect(merged[1].tokens, 100);
  });
}
