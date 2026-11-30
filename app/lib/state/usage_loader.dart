// 대시보드가 프로젝트마다 `GET /api/projects/:id/usage`를 불러 모은다 (DESIGN.md 8.1 "M5.4 대시보드").
// 웹 `useUsages`와 같은 규칙: 집계 API는 없고, id 목록이 바뀌거나 reload하면 다시 부르며, 늦게 온 옛 응답은 버린다.

import 'package:flutter/foundation.dart';

import '../api/client.dart';
import '../api/usage.dart';
import '../i18n/strings.dart';

sealed class UsageLoad {
  const UsageLoad();
}

class UsageLoading extends UsageLoad {
  const UsageLoading();
}

class UsageLoaded extends UsageLoad {
  const UsageLoaded(this.usage);
  final ProjectUsage usage;
}

/// `message`는 서버 오류 문구나 상태 코드, 아니면 고정 문구. 예외 문자열을 그대로 담지 않는다.
class UsageFailed extends UsageLoad {
  const UsageFailed(this.message);
  final String message;
}

typedef UsageFetcher = Future<ProjectUsage> Function(String projectId);

class UsageLoader extends ChangeNotifier {
  UsageLoader(this._fetch);

  final UsageFetcher _fetch;
  int _generation = 0;
  List<String> _ids = const [];
  Map<String, UsageLoad> _data = {};
  bool _disposed = false;

  /// 아직 응답이 없는 프로젝트는 불러오는 중이다.
  UsageLoad of(String projectId) => _data[projectId] ?? const UsageLoading();

  Map<String, UsageLoad> get all => Map.unmodifiable(_data);

  /// 프로젝트 id 목록이 지난번과 같으면 아무것도 하지 않는다 (이름·세션 수만 바뀐 경우).
  void load(List<String> ids) {
    if (_generation > 0 && listEquals(ids, _ids)) return;
    _start(List.unmodifiable(ids));
  }

  /// [새로고침]: 같은 목록을 다시 부른다.
  void reload() => _start(_ids);

  void _start(List<String> ids) {
    final gen = ++_generation;
    _ids = ids;
    _data = {};
    if (!_disposed) notifyListeners();
    for (final id in ids) {
      _fetch(id).then(
        (u) => _put(gen, id, UsageLoaded(u)),
        onError: (Object e) => _put(gen, id, UsageFailed(describe(e))),
      );
    }
  }

  void _put(int gen, String id, UsageLoad value) {
    if (gen != _generation || _disposed) return;
    _data = {..._data, id: value};
    notifyListeners();
  }

  /// 화면에 보일 실패 이유. 토큰이 섞일 여지가 없도록 예외 문자열은 쓰지 않는다.
  static String describe(Object e) => switch (e) {
    ApiException() => e.toString(),
    StateError() => L.notConnected,
    _ => L.reasonUnreachable,
  };

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }
}
