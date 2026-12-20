// 알림 판단. 창·네트워크를 모르는 순수 로직이라 단위 테스트로 고정한다.
//
// - NotifyTracker: 상태가 알릴 종류로 "바뀐" 세션만 고른다 (웹 `trackWaiting`과 같은 규칙 + 완료).
// - planNotifications: 설정과 지금 화면을 보고 알림 하나와 깜빡임 여부를 정한다.
// 문구는 세션 이름과 상태만. 프롬프트·도구 입력·권한 요약·Claude 메시지는 쓰지 않는다.

import '../api/types.dart';
import '../i18n/strings.dart';
import '../state/board_state.dart';

enum NotifyKind { permission, input, done }

/// 이 상태가 어떤 알림 종류인지. 알리지 않는 상태면 null.
/// 완료는 상단 바 "완료"와 같은 분류(`idle`, `ended`)다.
NotifyKind? notifyKindOf(Status s) => switch (s) {
  Status.needsPermission => NotifyKind.permission,
  Status.needsInput => NotifyKind.input,
  Status.idle || Status.ended => NotifyKind.done,
  _ => null,
};

/// `config.toml` `[notifications]`. 기본값은 서버 기본값과 같다.
class NotifyPrefs {
  const NotifyPrefs({required this.needsPermission, required this.needsInput, required this.done});

  static const defaults = NotifyPrefs(needsPermission: true, needsInput: true, done: true);

  final bool needsPermission;
  final bool needsInput;
  final bool done;

  bool allows(NotifyKind k) => switch (k) {
    NotifyKind.permission => needsPermission,
    NotifyKind.input => needsInput,
    NotifyKind.done => done,
  };
}

class NotifyEntry {
  const NotifyEntry(this.session, this.kind);
  final Session session;
  final NotifyKind kind;
}

/// 세션마다 마지막으로 본 알림 종류를 기억한다. owned 세션은 tag(`Session.key`)로 기억해
/// 첫 hook에서 id가 바뀌어도 다시 알리지 않는다. 목록에서 잠깐 빠져도 기억을 지우지 않는다.
class NotifyTracker {
  final Map<String, NotifyKind?> _seen = {};

  /// 이번에 알릴 종류로 바뀐 세션. 같은 종류가 다시 오면(스냅샷, 재연결, 같은 요청 갱신) 고르지 않는다.
  /// 처음 보는 세션이 이미 완료면 고르지 않는다 (앱을 켤 때 한꺼번에 알리지 않게).
  List<NotifyEntry> track(Iterable<Session> sessions) {
    final entered = <NotifyEntry>[];
    for (final s in sessions) {
      final key = s.key;
      final known = _seen.containsKey(key);
      final before = _seen[key];
      final now = notifyKindOf(s.status);
      _seen[key] = now;
      if (now == null || now == before) continue;
      if (now == NotifyKind.done && !known) continue;
      entered.add(NotifyEntry(s, now));
    }
    return entered;
  }
}

/// 지금 화면. 창이 앞에 있고 그 세션이 보이면 알리지 않는다(완료는 창이 앞에 있기만 하면 알리지 않는다).
class ScreenView {
  const ScreenView({
    required this.foreground,
    this.focusKey,
    this.paneKeys = const {},
    this.filter = const AllFilter(),
    this.sessionsHidden = false,
  });

  final bool foreground;

  /// 크게 보기 중인 세션 key. null이면 보드.
  final String? focusKey;

  /// 크게 보기 분할 칸에 열린 세션 key (`BoardController.split`). 활성 칸이 아니어도 화면에 보인다.
  final Set<String> paneKeys;

  /// 보드에서 거른 범위.
  final BoardFilter filter;

  /// 대시보드·Jira 화면을 보고 있다 (`BoardController.view`). 세션 카드도 크게 보기도 화면에 없다.
  /// 이때도 [focusKey]는 돌아가기 칩을 위해 남아 있으므로 먼저 본다.
  final bool sessionsHidden;

  bool shows(Session s) {
    if (!foreground || sessionsHidden) return false;
    final focus = focusKey;
    return focus != null ? focus == s.key || paneKeys.contains(s.key) : filter.matches(s);
  }
}

/// 띄울 알림 하나. [key]는 누르면 열 세션(묶음이면 null: 창만 앞으로).
class ToastSpec {
  const ToastSpec({required this.key, required this.title, required this.body});
  final String? key;
  final String title;
  final String body;
}

class NotifyPlan {
  const NotifyPlan({this.toast, this.flash = false});
  static const none = NotifyPlan();

  final ToastSpec? toast;

  /// 작업 표시줄 아이콘 깜빡임. 창이 앞에 없을 때만.
  final bool flash;
}

String _kindText(NotifyKind k) => switch (k) {
  NotifyKind.permission => L.notifyPermission,
  NotifyKind.input => L.notifyInput,
  NotifyKind.done => L.notifyDone,
};

/// 묶음 알림 본문에 넣는 이름 수.
const _maxNames = 3;

NotifyPlan planNotifications(List<NotifyEntry> entries, NotifyPrefs prefs, ScreenView view) {
  final allowed = entries.where((e) => prefs.allows(e.kind)).toList();
  if (allowed.isEmpty) return NotifyPlan.none;
  // 앱이 앞에 있으면 다른 칸의 요청도 승인 팝업에서 답할 수 있다.
  // 완료는 앱 안(사이드바·영수증 칩)에 보이므로 창이 앞에 있으면 OS 알림을 띄우지 않는다.
  final hidden = allowed.where((e) {
    if (view.foreground && e.kind == NotifyKind.done) return false;
    if (view.foreground && e.kind == NotifyKind.permission && e.session.answerableRequestId != null) return false;
    return !view.shows(e.session);
  }).toList();
  final ToastSpec? toast;
  if (hidden.isEmpty) {
    toast = null;
  } else if (hidden.length == 1) {
    final e = hidden.single;
    toast = ToastSpec(key: e.session.key, title: e.session.name, body: _kindText(e.kind));
  } else {
    final names = hidden.take(_maxNames).map((e) => e.session.name).join(', ');
    final rest = hidden.length - _maxNames;
    toast = ToastSpec(
      key: null,
      title: L.notifyMany(hidden.length),
      body: rest > 0 ? '$names ${L.notifyMore(rest)}' : names,
    );
  }
  return NotifyPlan(toast: toast, flash: !view.foreground);
}

/// 창 제목. 대기 세션이 있으면 `pitwall (2)`.
String windowTitle(int waiting) => waiting > 0 ? '${L.appName} ($waiting)' : L.appName;
