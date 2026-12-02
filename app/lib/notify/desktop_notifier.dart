// 보드 변화를 보고 창 제목, Windows 알림, 작업 표시줄 깜빡임을 맡는다 (DESIGN.md 8.1 "알림 (앱)").
// 알림을 누르면 창을 앞으로 가져오고 그 세션 크게 보기를 연다.
// 이 경로는 화면 상태(크게 보기)만 바꾼다. 권한 응답·세션 중지 같은 쓰기 동작은 부르지 않는다.

import 'dart:async';

import '../api/jira_types.dart';
import '../i18n/strings.dart';
import '../state/board_controller.dart';
import '../state/board_state.dart';
import '../state/jira_notices.dart' show JiraOpenRequest;
import 'desktop_shell.dart';
import 'notify_prefs.dart';
import 'notify_rules.dart';

class DesktopNotifier {
  DesktopNotifier({required this.controller, required this.shell, NotifyPrefs Function()? loadPrefs})
    : _loadPrefs = loadPrefs ?? readNotifyPrefsFromEnvironment;

  final BoardController controller;
  final DesktopShell shell;
  final NotifyPrefs Function() _loadPrefs;

  final _tracker = NotifyTracker();
  int _lastWaiting = -1;
  bool _started = false;
  bool _disposed = false;

  void start() {
    if (_started || _disposed) return;
    _started = true;
    shell.setClickHandler(_onClick);
    controller.addListener(_onChange);
    controller.jira.onNew = (batch) => unawaited(_quiet(_deliverJira(batch)));
    _onChange();
  }

  void _onChange() {
    if (_disposed) return;
    final sessions = controller.board.sessions;
    final waiting = sessions.where((s) => s.status.isWaiting).length;
    if (waiting != _lastWaiting) {
      _lastWaiting = waiting;
      unawaited(_quiet(shell.setTitle(windowTitle(waiting))));
    }
    final entered = _tracker.track(sessions);
    if (entered.isEmpty) return;
    // 화면 상태는 지금 값을 잡아 둔다 (창이 앞에 있는지는 비동기로 묻는다).
    final focusKey = controller.focused?.key;
    final layout = controller.split;
    final screen = (
      focusKey: focusKey,
      paneKeys: focusKey == null || layout == null ? const <String>{} : {...layout.paneIds.map(layout.keyOf).nonNulls},
      filter: controller.filter,
      dashboard: controller.view == AppView.dashboard,
    );
    unawaited(_quiet(_deliver(entered, screen)));
  }

  /// 플랫폼 호출(창 제목·알림·깜빡임)은 창이 닫히는 중이거나 플러그인이 실패하면 던질 수 있다.
  /// 알림 때문에 잡지 않은 오류가 나지 않게 삼킨다. 다음 보드 변화는 그대로 처리한다.
  static Future<void> _quiet(Future<void> f) => f.catchError((Object _) {});

  Future<void> _deliver(
    List<NotifyEntry> entered,
    ({String? focusKey, Set<String> paneKeys, BoardFilter filter, bool dashboard}) screen,
  ) async {
    NotifyPrefs prefs;
    try {
      prefs = _loadPrefs();
    } on Object {
      prefs = NotifyPrefs.defaults;
    }
    if (!entered.any((e) => prefs.allows(e.kind))) return;
    final foreground = await shell.isForeground();
    if (_disposed) return;
    final plan = planNotifications(
      entered,
      prefs,
      ScreenView(
        foreground: foreground,
        focusKey: screen.focusKey,
        paneKeys: screen.paneKeys,
        filter: screen.filter,
        dashboard: screen.dashboard,
      ),
    );
    if (plan.flash) await shell.flash();
    final toast = plan.toast;
    if (toast != null) await shell.notify(toast);
  }

  /// Jira 묶음 알림 키. 누르면 Jira 알림 화면을 연다.
  static const jiraKey = 'jira';

  /// 알림 하나의 키 `jira:<site>:<issue>` (spec §4.4). 누르면 알림 화면에서 그 이슈 상세를 연다.
  static String jiraIssueKey(JiraNotice n) => 'jira:${n.siteId}:${n.issueKey}';

  /// Jira 알림 (DESIGN.md M6.5-J1). 한 번 확인에서 온 묶음이 2개 이상이면 하나로 묶는다.
  /// Jira 화면을 앞에서 보고 있으면 띄우지 않는다.
  Future<void> _deliverJira(List<JiraNotice> batch) async {
    if (_disposed || batch.isEmpty) return;
    // Jira 화면이나 크게 보기 오른쪽 [Jira] 탭을 보고 있으면 목록이 바로 보인다.
    final watching =
        controller.view == AppView.jira ||
        (controller.view == AppView.board &&
            controller.focused != null &&
            controller.rightPanelTab == RightPanelTab.jira);
    if (watching && await shell.isForeground()) return;
    if (_disposed) return;
    final ToastSpec toast;
    if (batch.length == 1) {
      final n = batch.first;
      final title = switch (n.kind) {
        JiraNoticeKind.assigned => L.jiraToastAssigned(n.issueKey),
        JiraNoticeKind.mentioned => L.jiraToastMentioned(n.issueKey),
      };
      toast = ToastSpec(
        key: jiraIssueKey(n),
        // 사이트가 여럿이면 어느 Jira인지 앞에 붙인다.
        title: n.site == null ? title : '[${n.site}] $title',
        body: '${n.summary} — ${n.actor}',
      );
    } else {
      toast = ToastSpec(
        key: jiraKey,
        title: L.jiraToastMany(batch.length),
        body: batch.take(3).map((n) => '${n.issueKey} ${n.summary}').join(' · '),
      );
    }
    await shell.notify(toast);
  }

  void _onClick(String? key) {
    if (_disposed) return;
    unawaited(_quiet(shell.bringToFront()));
    if (key == jiraKey || (key != null && key.startsWith('$jiraKey:'))) {
      final parts = key!.split(':');
      final site = parts.length == 3 ? parts[1] : null, issue = parts.length == 3 ? parts[2] : null;
      // 멘션이면 그 댓글을 강조한다(같은 이슈의 가장 최근 알림).
      final n = controller.jira.notices.where((x) => x.siteId == site && x.issueKey == issue).firstOrNull;
      controller.jira.requestOpen(JiraOpenRequest(siteId: site, issueKey: issue, commentId: n?.commentId, notices: true));
      controller.setView(AppView.jira);
      return;
    }
    final s = controller.board.byKey(key);
    // 사이드바·카드와 같은 `openSession`: 대시보드면 보드로 돌아가고, 대시보드의 돌아가기 칩도 이 세션을 가리킨다.
    if (s != null) controller.openSession(s);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_started) {
      controller.removeListener(_onChange);
      controller.jira.onNew = null;
    }
  }
}
