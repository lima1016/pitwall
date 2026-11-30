// 대시보드 숫자 계산과 형식. 웹 web/src/components/Dashboard.tsx, format.ts, session.ts `countByGroup`과
// 같은 결과를 낸다 (DESIGN.md 8장 "사용량/비용 대시보드", 9장 M5.4 완료 기준 "웹과 같은 숫자").
// 위젯을 모르는 순수 함수라 테스트가 쉽다.

import '../api/types.dart';
import '../api/usage.dart';

String _group(String digits) {
  final out = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) out.write(',');
    out.write(digits[i]);
  }
  return out.toString();
}

/// 비용: 소수 2자리 USD, 천단위 구분 (예: `$1,234.50`). NaN·무한대는 0.
String formatUsd(double value) {
  final v = value.isFinite ? value : 0.0;
  final fixed = v.abs().toStringAsFixed(2);
  final dot = fixed.indexOf('.');
  final sign = v < 0 && fixed != '0.00' ? '-' : '';
  return '\$$sign${_group(fixed.substring(0, dot))}${fixed.substring(dot)}';
}

/// 토큰 수: 천단위 구분 (예: `1,234,567`).
String formatTokens(int value) => value < 0 ? '-${_group('${-value}')}' : _group('$value');

/// 상단 바·대시보드의 세션 분류 (웹 `countByGroup`). 실패·중지는 어디에도 세지 않는다.
class GroupCounts {
  const GroupCounts({required this.waiting, required this.working, required this.done});
  final int waiting;
  final int working;
  final int done;
  int get total => waiting + working + done;
}

GroupCounts countByGroup(Iterable<Session> list) {
  var waiting = 0, working = 0, done = 0;
  for (final s in list) {
    switch (s.status) {
      case Status.needsPermission || Status.needsInput:
        waiting++;
      case Status.working || Status.starting:
        working++;
      case Status.idle || Status.ended:
        done++;
      default:
    }
  }
  return GroupCounts(waiting: waiting, working: working, done: done);
}

/// 토큰 종류별 합계. thinking은 넣지 않는다.
class TokenTotals {
  const TokenTotals({required this.input, required this.output, required this.cacheRead, required this.cacheWrite});
  final int input;
  final int output;
  final int cacheRead;
  final int cacheWrite;
  int get all => input + output + cacheRead + cacheWrite;

  factory TokenTotals.of(Iterable<ModelUsage> models) {
    var i = 0, o = 0, r = 0, w = 0;
    for (final m in models) {
      i += m.inputTokens;
      o += m.outputTokens;
      r += m.cacheReadTokens;
      w += m.cacheCreationTokens;
    }
    return TokenTotals(input: i, output: o, cacheRead: r, cacheWrite: w);
  }
}

/// 같은 이름의 모델을 프로젝트를 가로질러 합친 값. `tokens`는 입력+출력+캐시 읽기+캐시 쓰기.
class MergedModel {
  MergedModel(this.model);
  final String model;
  double cost = 0;
  int tokens = 0;
  int input = 0, output = 0, cacheRead = 0, cacheWrite = 0;

  /// 종류별 합계 (프로젝트별 토큰과 같은 쌓은 막대용).
  TokenTotals get totals => TokenTotals(input: input, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite);
}

/// 처음 나온 순서를 지킨다 (정렬은 막대 목록을 만들 때 한다).
List<MergedModel> mergeModels(Iterable<ModelUsage> models) {
  final byName = <String, MergedModel>{};
  for (final m in models) {
    final cur = byName.putIfAbsent(m.model, () => MergedModel(m.model));
    cur.cost += m.costUsd;
    cur.tokens += m.inputTokens + m.outputTokens + m.cacheReadTokens + m.cacheCreationTokens;
    cur.input += m.inputTokens;
    cur.output += m.outputTokens;
    cur.cacheRead += m.cacheReadTokens;
    cur.cacheWrite += m.cacheCreationTokens;
  }
  return byName.values.toList();
}

