import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/usage_limits.dart';

void main() {
  test('Claude 칸: 5시간·주간·지출 한도', () {
    final u = UsageLimits.parse({
      'claude': {
        'five_hour': {'used_percentage': 72.5, 'resets_at': 1800000000},
        'seven_day': {'used_percentage': 41, 'resets_at': 1800100000},
        'spend_limit': {
          'used_percentage': 120,
          'resets_at': 1800200000,
          'used_usd': 360,
          'limit_usd': 300,
          'period': 'monthly',
        },
      },
      'codex': null,
    });
    final w = u.claude!.windows;
    expect(w.map((x) => x.windowMins), [300, 10080, null]);
    expect(w[0].percent, 72.5);
    expect(w[0].resetsAt, DateTime.fromMillisecondsSinceEpoch(1800000000 * 1000));
    expect(w[2].isSpend, isTrue);
    expect(w[2].percent, 120);
    expect((w[2].usedUsd, w[2].limitUsd, w[2].period), (360.0, 300.0, 'monthly'));
    expect(u.codex, isNull);
  });

  test('Codex 창: 길이와 초기화 시각은 없을 수 있다', () {
    final u = UsageLimits.parse({
      'claude': null,
      'codex': {
        'windows': [
          {'used_percent': 18, 'window_mins': 300, 'resets_at': 1800000000},
          {'used_percent': 63},
        ],
      },
    });
    final w = u.codex!.windows;
    expect(w.length, 2);
    expect(w[1].windowMins, isNull);
    expect(w[1].resetsAt, isNull);
    expect(w[1].isSpend, isFalse);
  });

  test('틀린 칸은 버리고, 남는 칸이 없으면 null', () {
    final u = UsageLimits.parse({
      'claude': {
        'five_hour': {'used_percentage': -1},
        'seven_day': 'x',
      },
      'codex': {
        'windows': [
          {'used_percent': 'x'},
        ],
      },
    });
    expect(u.isEmpty, isTrue);
    expect(UsageLimits.parse('nope').isEmpty, isTrue);
    expect(UsageLimits.parse({}).isEmpty, isTrue);
  });
}
