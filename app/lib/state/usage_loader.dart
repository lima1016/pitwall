// 대시보드 사용 한도 (DESIGN.md 6.1 `GET /api/usage-limits`).
// 타이머가 없다. 대시보드를 열 때와 [새로고침]에서만 읽는다. 실패하면 이전 값을 지우고 패널을 숨긴다.
// 늦게 온 옛 응답은 버린다.

import 'package:flutter/foundation.dart';

import '../api/usage_limits.dart';

typedef UsageFetch = Future<UsageLimits> Function({bool refresh});

class UsageLoader extends ChangeNotifier {
  UsageLoader(this._fetch);

  final UsageFetch _fetch;
  int _gen = 0;
  bool _disposed = false;

  /// 아직 못 읽었거나 실패하면 빈 값.
  UsageLimits value = UsageLimits.empty;

  Future<void> refresh({bool force = false}) async {
    final gen = ++_gen;
    UsageLimits next;
    try {
      next = await _fetch(refresh: force);
    } catch (_) {
      next = UsageLimits.empty;
    }
    if (_disposed || gen != _gen) return;
    value = next;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
