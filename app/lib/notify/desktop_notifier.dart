// 보드 변화를 보고 창 제목, Windows 알림, 작업 표시줄 깜빡임을 맡는다.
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
  DesktopNotifier({
    required this.controller,
    required this.shell,
    NotifyPrefs Function()? loadPrefs,
    this.settleDelay = const Duration(seconds: 1),
    this.cooldown = const Duration(seconds: 5),
    DateTime Function()? now,
  }) : _loadPrefs = loadPrefs ?? readNotifyPrefsFromEnvironment,
       _now = now ?? DateTime.now;

  final BoardController controller;
  final DesktopShell shell;
  final NotifyPrefs Function() _loadPrefs;

  /// 상태가 바뀐 뒤 이만큼 그대로일 때만 알린다(herdr). 잠깐 쉬었다 다시 작업하는 헛알림을 막는다.
  final Duration settleDelay;

  /// 같은 세션·같은 종류는 이 안에 한 번만 알린다(orca).
  final Duration cooldown;
  final DateTime Function() _now;
  final _lastToast = <(String, NotifyKind), DateTime>{};

  final _tracker = NotifyTracker();
  final _pending = <String, NotifyEntry>{};
  int _lastWaiting = -1;
  bool _started = false;
  bool _disposed = false;

  void start() {
    if (_started || _disposed) return;
    _started = true;
    shell.setClickHandler(_onClick);
    shell.setMuteHandler(_toggleMute);
    controller.addListener(_onChange);
    controller.jira.onNew = (batch) => unawaited(_quiet(_deliverJira(batch)));
    _onChange();
  }

  /// 트레이 메뉴 [알림 끄기] (#271). 저장하지 않는다: 앱을 다시 켜면 풀린다.
  /// 켜져 있으면 알림·깜빡임을 내지 않는다. 창 제목의 대기 수는 그대로 둔다.
  bool get muted => _muted;
  bool _muted = false;
  (String, String, bool)? _menu;

  void _toggleMute() {
    if (_disposed) return;
    _muted = !_muted;
    if (_muted) _pending.clear();
    _syncMenu();
  }

  /// 메뉴 글자(언어)나 체크가 달라졌을 때만 런너에 보낸다.
  void _syncMenu() {
    final menu = (L.trayMute, L.trayQuit, _muted);
    if (menu == _menu) return;
    _menu = menu;
    unawaited(_quiet(shell.setTrayMenu(mute: menu.$1, quit: menu.$2, muted: menu.$3)));
  }

  void _onChange() {
    if (_disposed) return;
    _syncMenu();
    final sessions = controller.board.sessions;
    final waiting = sessions.where((s) => s.status.isWaiting).length;
    if (waiting != _lastWaiting) {
      _lastWaiting = waiting;
      unawaited(_quiet(shell.setTitle(windowTitle(waiting))));
    }
    final entered = _tracker.track(sessions);
    if (entered.isEmpty || _muted) return;
    // 화면 상태는 지금 값을 잡아 둔다 (창이 앞에 있는지는 비동기로 묻는다).
    final focusKey = controller.focused?.key;
    final layout = controller.split;
    final screen = (
      focusKey: focusKey,
      paneKeys: focusKey == null || layout == null ? const <String>{} : {...layout.visibleKeys},
      filter: controller.filter,
      // Jira 화면은 Jira 계정이 있을 때만 보드 대신 나온다(`jiraOpen`).
      sessionsHidden:
          controller.view == AppView.dashboard || (controller.view == AppView.jira && controller.jira.hasJira),
    );
    for (final entry in entered) {
      _pending[entry.session.key] = entry;
    }
    unawaited(
      _quiet(
        _deliver(entered, screen).whenComplete(() {
          for (final entry in entered) {
            if (identical(_pending[entry.session.key], entry)) _pending.remove(entry.session.key);
          }
        }),
      ),
    );
  }

  /// 플랫폼 호출(창 제목·알림·깜빡임)은 창이 닫히는 중이거나 플러그인이 실패하면 던질 수 있다.
  /// 알림 때문에 잡지 않은 오류가 나지 않게 삼킨다. 다음 보드 변화는 그대로 처리한다.
  static Future<void> _quiet(Future<void> f) => f.catchError((Object _) {});

  Future<void> _deliver(
    List<NotifyEntry> entered,
    ({String? focusKey, Set<String> paneKeys, BoardFilter filter, bool sessionsHidden}) screen,
  ) async {
    NotifyPrefs prefs;
    try {
      prefs = _loadPrefs();
    } on Object {
      prefs = NotifyPrefs.defaults;
    }
    if (!entered.any((e) => prefs.allows(e.kind))) return;
    if (settleDelay > Duration.zero) {
      await Future<void>.delayed(settleDelay);
      if (_disposed || _muted) return;
    }
    final foreground = await shell.isForeground();
    if (_disposed || _muted) return;
    final view = ScreenView(
      foreground: foreground,
      focusKey: screen.focusKey,
      paneKeys: screen.paneKeys,
      filter: screen.filter,
      sessionsHidden: screen.sessionsHidden,
    );
    // 플랫폼 응답을 기다리는 동안 상태가 바뀌면 새 요청만 남긴다.
    NotifyPlan latest() {
      final current = entered.where((entry) {
        final key = entry.session.key;
        final session = controller.board.byKey(key);
        return identical(_pending[key], entry) &&
            session != null &&
            notifyKindOf(session.status) == entry.kind &&
            !_cooling(entry);
      });
      return planNotifications(current.toList(), prefs, view);
    }

    var plan = latest();
    if (plan.flash) {
      await shell.flash();
      if (_disposed || _muted) return;
      plan = latest();
    }
    if (plan.toast case final toast?) {
      final now = _now();
      _lastToast.removeWhere((_, at) => now.difference(at) >= cooldown);
      for (final e in plan.notified) {
        _lastToast[(e.session.key, e.kind)] = now;
      }
      await shell.notify(toast);
    }
  }

  bool _cooling(NotifyEntry e) {
    final at = _lastToast[(e.session.key, e.kind)];
    return at != null && _now().difference(at) < cooldown;
  }

  /// Jira 묶음 알림 키. 누르면 Jira 알림 화면을 연다.
  static const jiraKey = 'jira';

  /// 알림 하나의 키 `jira:<site>:<issue>` (spec §4.4). 누르면 알림 화면에서 그 이슈 상세를 연다.
  static String jiraIssueKey(JiraNotice n) => 'jira:${n.siteId}:${n.issueKey}';

  /// Jira 알림 (DESIGN.md M6.5-J1). 한 번 확인에서 온 묶음이 2개 이상이면 하나로 묶는다.
  /// Jira 화면을 앞에서 보고 있으면 띄우지 않는다.
  Future<void> _deliverJira(List<JiraNotice> batch) async {
    if (_disposed || _muted || batch.isEmpty) return;
    // Jira 화면을 보고 있으면 목록이 바로 보인다.
    if (controller.view == AppView.jira && await shell.isForeground()) return;
    if (_disposed || _muted) return;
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
      controller.jira.requestOpen(
        JiraOpenRequest(siteId: site, issueKey: issue, commentId: n?.commentId, notices: true),
      );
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
