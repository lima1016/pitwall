import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/usage_limits.dart';
import 'package:pitwall_app/state/usage_loader.dart';

UsageLimits _codex(double p) => UsageLimits(codex: AgentLimits([LimitWindow(percent: p)]));

void main() {
  test('force만 서버에 다시 읽기를 부탁한다', () async {
    final asked = <bool>[];
    final l = UsageLoader(({refresh = false}) async {
      asked.add(refresh);
      return _codex(1);
    });
    await l.refresh();
    await l.refresh(force: true);
    expect(asked, [false, true]);
    expect(l.value.codex!.windows.single.percent, 1);
  });

  test('실패하면 빈 값(패널을 숨긴다)', () async {
    var fail = false;
    final l = UsageLoader(({refresh = false}) async => fail ? throw StateError('x') : _codex(5));
    await l.refresh();
    expect(l.value.isEmpty, isFalse);
    fail = true;
    await l.refresh();
    expect(l.value.isEmpty, isTrue);
  });

  test('늦게 온 옛 응답은 버린다', () async {
    final slow = Completer<UsageLimits>();
    var n = 0;
    final l = UsageLoader(({refresh = false}) => ++n == 1 ? slow.future : Future.value(_codex(9)));
    final first = l.refresh();
    await l.refresh();
    slow.complete(_codex(1));
    await first;
    expect(l.value.codex!.windows.single.percent, 9);
  });
}
