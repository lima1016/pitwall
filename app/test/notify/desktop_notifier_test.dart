// 보드 변화 → 창 제목, 알림, 깜빡임, 알림 클릭 → 크게 보기.
// 가짜 창(FakeShell)과 네트워크 없는 컨트롤러로 본다.

import 'package:pitwall_app/state/split_layout.dart' show DropEdge;
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/runtime.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/notify/desktop_notifier.dart';
import 'package:pitwall_app/notify/desktop_shell.dart';
import 'package:pitwall_app/notify/notify_rules.dart';
import 'package:pitwall_app/state/board_state.dart';
import 'package:pitwall_app/state/board_controller.dart';

class FakeShell implements DesktopShell {
  bool foreground = false;
  final titles = <String>[];
  final toasts = <ToastSpec>[];
  int fronts = 0;
  void Function(String? key)? onClick;

  @override
  Future<bool> isForeground() async => foreground;
  @override
  Future<void> setTitle(String title) async => titles.add(title);
  @override
  Future<void> bringToFront() async => fronts++;
  @override
  Future<void> notify(ToastSpec toast) async => toasts.add(toast);
  @override
  void setClickHandler(void Function(String? key) handler) => onClick = handler;

  final menus = <(String, String, bool)>[];
  void Function()? onMute;
  @override
  Future<void> setTrayMenu({required String mute, required String quit, required bool muted}) async =>
      menus.add((mute, quit, muted));
  @override
  void setMuteHandler(void Function() handler) => onMute = handler;
}

/// 플랫폼 호출이 모두 실패하는 창 (창이 닫히는 중, 플러그인 오류).
class FailingShell extends FakeShell {
  @override
  Future<bool> isForeground() async => throw StateError('platform');
  @override
  Future<void> setTitle(String title) async => throw StateError('platform');
  @override
  Future<void> bringToFront() async => throw StateError('platform');
  @override
  Future<void> notify(ToastSpec toast) async => throw StateError('platform');
}

/// 쓰기 동작이 불리면 센다. 알림 경로에서는 0이어야 한다.
class CountingController extends BoardController {
  CountingController() : super(loadRuntime: () => const RuntimeMissing());
  int writes = 0;

  @override
  Future<void> answerPermission(Session s, Decision decision, {String? message}) async => writes++;
  @override
  Future<bool> stopSession(Session s) async {
    writes++;
    return true;
  }
  @override
  Future<void> dismissSession(Session s) async => writes++;
}

Session s(String id, {Status status = Status.working, String? project = 'p1', String? tag}) => Session(
  id: id,
  projectId: project,
  workspace: r'C:\git\app',
  branch: null,
  origin: OwnedOrigin(tag ?? id),
  status: status,
  currentActivity: null,
  lastPrompt: 'prompt',
  pending: status == Status.needsPermission
      ? const PermissionPending(requestId: 'r1', toolName: 'Bash', summary: 'Bash: rm -rf x')
      : null,
  startedAt: null,
  updatedAt: null,
);

const projects = [ProjectSummary(id: 'p1', name: 'app', path: r'C:\git\app', sessionCount: 0, waitingCount: 0)];

/// 비동기 전달(isForeground 기다리기)이 끝날 때까지 흘려 보낸다.
Future<void> settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late CountingController c;
  late FakeShell shell;
  late DesktopNotifier notifier;
  var prefs = NotifyPrefs.defaults;
  var prefsReads = 0;

  setUp(() {
    c = CountingController();
    shell = FakeShell();
    prefs = NotifyPrefs.defaults;
    prefsReads = 0;
    notifier = DesktopNotifier(
      controller: c,
      shell: shell,
      loadPrefs: () {
        prefsReads++;
        return prefs;
      },
      settleDelay: Duration.zero,
      cooldown: Duration.zero,
    );
  });
  tearDown(() {
    notifier.dispose();
    c.dispose();
  });

  Future<void> upsert(Session session) async {
    c.board.apply(SessionUpserted(session));
    c.debugSet();
    await settle();
  }

  test('트레이 [알림 끄기]: 메뉴 글자·체크를 보내고, 켜져 있는 동안 알림·깜빡임이 없다. 제목은 그대로 (#271)', () async {
    notifier.start();
    await settle();
    expect(shell.menus, [(L.trayMute, L.trayQuit, false)]);

    shell.onMute!();
    await settle();
    expect(notifier.muted, isTrue);
    expect(shell.menus.last, (L.trayMute, L.trayQuit, true));
    c.board.replace(projects, [s('aaaa1111')]);
    await upsert(s('aaaa1111', status: Status.needsPermission));
    expect(shell.toasts, isEmpty);
    expect(shell.titles.last, windowTitle(1));
    expect(shell.menus.length, 2, reason: '달라지지 않으면 다시 보내지 않는다');

    shell.onMute!();
    await settle();
    expect(shell.menus.last, (L.trayMute, L.trayQuit, false));
    await upsert(s('bbbb2222', status: Status.needsPermission));
    expect(shell.toasts.length, 1);
  });

  test('창이 뒤에 있을 때 권한 요청: 알림 1건, 제목에 대기 수. 같은 요청 갱신은 다시 알리지 않는다', () async {
    c.board.replace(projects, [s('aaaa1111')]);
    notifier.start();
    await settle();
    expect(shell.titles, ['pitwall']);

    await upsert(s('aaaa1111', status: Status.needsPermission));
    expect(shell.toasts.single.key, 'aaaa1111');
    expect(shell.toasts.single.title, 'app');
    expect(shell.titles.last, 'pitwall (1)');

    await upsert(s('aaaa1111', status: Status.needsPermission));
    c.board.replace(projects, [s('aaaa1111', status: Status.needsPermission)]); // 재연결 스냅샷
    c.debugSet();
    await settle();
    expect(shell.toasts, hasLength(1));

    await upsert(s('aaaa1111'));
    expect(shell.titles.last, 'pitwall');
    await upsert(s('aaaa1111', status: Status.needsPermission));
    expect(shell.toasts, hasLength(2), reason: '상태가 다시 바뀌면 다시 알린다');
    expect(c.writes, 0, reason: '알림 경로는 권한 응답·중지를 부르지 않는다');
  });

  test('창 상태 확인 중 한 세션의 알림이 바뀌면 최신 상태만 보낸다', () async {
    notifier.start();
    for (final status in [Status.needsInput, Status.needsPermission, Status.working, Status.needsPermission]) {
      c.board.apply(SessionUpserted(s('aaaa1111', status: status)));
      c.debugSet();
    }
    await settle();
    expect(shell.toasts.single.body, L.notifyPermission);
  });

  test('상태가 1초 안에 다시 바뀌면 알리지 않는다. 1초 동안 그대로면 알린다 (herdr)', () async {
    final slow = DesktopNotifier(controller: c, shell: shell, settleDelay: const Duration(milliseconds: 40));
    addTearDown(slow.dispose);
    c.board.replace(projects, [s('aaaa1111')]);
    slow.start();
    await settle();

    await upsert(s('aaaa1111', status: Status.idle));
    await upsert(s('aaaa1111'));
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(shell.toasts, isEmpty, reason: '잠깐 쉬었다 다시 작업하면 헛알림이 없다');

    await upsert(s('aaaa1111', status: Status.idle));
    expect(shell.toasts, isEmpty, reason: '기다리는 중');
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(shell.toasts.single.body, L.notifyDone);
  });

  testWidgets('1초 기다린 뒤의 화면으로 판단한다: 그 사이 연 세션은 알리지 않고, 떠난 세션은 알린다', (tester) async {
    shell.foreground = true;
    final slow = DesktopNotifier(controller: c, shell: shell, cooldown: Duration.zero);
    addTearDown(slow.dispose);
    c.board.replace(projects, [s('mine1111'), s('aaaa1111')]);
    c.openSession(c.board.byKey('mine1111')!);
    slow.start();

    c.board.apply(SessionUpserted(s('aaaa1111', status: Status.idle)));
    c.debugSet();
    await tester.pump(const Duration(milliseconds: 300));
    c.openSession(c.board.byKey('aaaa1111')!);
    await tester.pump(const Duration(seconds: 1));
    expect(shell.toasts, isEmpty, reason: '기다리는 사이 연 세션');

    c.board.apply(SessionUpserted(s('aaaa1111', status: Status.needsInput)));
    c.debugSet();
    await tester.pump(const Duration(milliseconds: 300));
    c.openSession(c.board.byKey('mine1111')!);
    await tester.pump(const Duration(seconds: 1));
    expect(shell.toasts.single.key, 'aaaa1111', reason: '기다리는 사이 떠난 세션');
  });

  test('같은 세션의 같은 종류 알림은 5초 안에 한 번만. 다른 종류·다른 세션은 막지 않는다 (orca)', () async {
    var now = DateTime(2026, 12, 20, 9);
    final cooled = DesktopNotifier(controller: c, shell: shell, settleDelay: Duration.zero, now: () => now);
    addTearDown(cooled.dispose);
    c.board.replace(projects, [s('aaaa1111'), s('bbbb2222')]);
    cooled.start();
    await settle();

    await upsert(s('aaaa1111', status: Status.idle));
    await upsert(s('aaaa1111'));
    await upsert(s('aaaa1111', status: Status.idle));
    expect(shell.toasts, hasLength(1), reason: '5초 안 같은 세션 완료');

    await upsert(s('aaaa1111', status: Status.needsInput));
    await upsert(s('bbbb2222', status: Status.idle));
    expect(shell.toasts, hasLength(3), reason: '입력 대기와 다른 세션 완료는 따로');

    now = now.add(const Duration(seconds: 5));
    await upsert(s('aaaa1111'));
    await upsert(s('aaaa1111', status: Status.idle));
    expect(shell.toasts, hasLength(4), reason: '5초가 지나면 다시 알린다');
  });

  test('창 상태를 기다리다 음소거하면 전송을 중단한다', () async {
    notifier.start();
    c.board.apply(SessionUpserted(s('aaaa1111', status: Status.needsInput)));
    c.debugSet();
    shell.onMute!();
    await settle();
    expect(shell.toasts, isEmpty);
  });

  test('제목은 대기 수가 바뀔 때만 다시 쓴다', () async {
    notifier.start();
    await settle();
    await upsert(s('a1'));
    await upsert(s('a2'));
    expect(shell.titles, ['pitwall']);
    await upsert(s('a1', status: Status.needsInput));
    await upsert(s('a2', status: Status.needsPermission));
    expect(shell.titles, ['pitwall', 'pitwall (1)', 'pitwall (2)']);
  });

  test('창이 앞에 있고 보드(전체)를 보고 있으면 알리지도 깜빡이지도 않는다', () async {
    shell.foreground = true;
    notifier.start();
    await upsert(s('aaaa1111', status: Status.needsInput));
    expect(shell.toasts, isEmpty);
    expect(shell.titles.last, 'pitwall (1)');
  });

  test('창이 앞에 있어도 다른 세션 크게 보기면 알린다 (깜빡이지는 않는다)', () async {
    shell.foreground = true;
    c.board.replace(projects, [s('mine1111'), s('aaaa1111')]);
    c.openSession(c.board.byKey('mine1111')!);
    notifier.start();
    await upsert(s('aaaa1111', status: Status.needsInput));
    expect(shell.toasts.single.key, 'aaaa1111');

    await upsert(s('mine1111', status: Status.needsInput));
    expect(shell.toasts, hasLength(1), reason: '보고 있는 세션은 알리지 않는다');
  });

  test('분할 중 다른 칸에 열린 세션은 보이므로 알리지 않는다. 칸에 없는 세션은 알린다', () async {
    shell.foreground = true;
    c.board.replace(projects, [s('mine1111'), s('side2222'), s('aaaa1111')]);
    c.openSession(c.board.byKey('mine1111')!);
    c.dropTab(c.split!.activeId, c.board.byKey('side2222')!, DropEdge.right);
    c.openSession(c.board.byKey('mine1111')!); // 활성은 다시 mine 칸
    notifier.start();
    await upsert(s('side2222', status: Status.needsInput));
    expect(shell.toasts, isEmpty, reason: '활성이 아닌 칸이라도 화면에 보인다');
    await upsert(s('aaaa1111', status: Status.needsInput));
    expect(shell.toasts.single.key, 'aaaa1111');
  });

  test('앞에 있는 앱의 권한 팝업과 윈도우 알림이 겹치지 않는다', () async {
    shell.foreground = true;
    c.setFilter(const ProjectFilter('p2'));
    notifier.start();
    await upsert(s('aaaa1111', status: Status.needsPermission));
    expect(shell.toasts, isEmpty);
    shell.foreground = false;
    await upsert(s('bbbb2222', status: Status.needsPermission));
    expect(shell.toasts.single.key, 'bbbb2222');
  });

  test('다른 프로젝트로 걸러 보고 있으면 알린다', () async {
    shell.foreground = true;
    c.setFilter(const ProjectFilter('p2'));
    notifier.start();
    await upsert(s('aaaa1111', status: Status.needsInput));
    expect(shell.toasts, hasLength(1));
  });

  test('설정에서 끈 종류는 알리지 않는다. 설정은 알릴 일이 생길 때마다 다시 읽는다', () async {
    prefs = const NotifyPrefs(needsPermission: true, needsInput: false, done: false);
    notifier.start();
    await upsert(s('a1'));
    expect(prefsReads, 0, reason: '알릴 일이 없으면 읽지 않는다');
    await upsert(s('a1', status: Status.needsInput));
    expect(shell.toasts, isEmpty);
    expect(prefsReads, 1);

    prefs = const NotifyPrefs(needsPermission: true, needsInput: true, done: true);
    await upsert(s('a1', status: Status.idle));
    expect(shell.toasts.single.key, 'a1');
  });

  test('설정을 읽다 예외가 나면 기본값으로 알린다', () async {
    notifier.dispose();
    notifier = DesktopNotifier(
      controller: c,
      shell: shell,
      loadPrefs: () => throw StateError('broken'),
      settleDelay: Duration.zero,
    );
    notifier.start();
    await upsert(s('a1', status: Status.needsPermission));
    expect(shell.toasts, hasLength(1));
  });

  test('알림 클릭: 창을 앞으로 + 그 세션 크게 보기 (owned는 tag로)', () async {
    c.board.replace(projects, [s('claude-1', tag: 'tag-1', status: Status.needsInput)]);
    notifier.start();
    shell.onClick!('tag-1');
    await settle();
    expect(shell.fronts, 1);
    expect(c.focused?.key, 'tag-1');
    expect(c.writes, 0);
  });

  test('대시보드를 보고 있으면 크게 보던 세션이라도 알린다', () async {
    shell.foreground = true;
    c.board.replace(projects, [s('mine1111')]);
    c.openSession(c.board.byKey('mine1111')!);
    c.setView(AppView.dashboard);
    notifier.start();
    await upsert(s('mine1111', status: Status.needsInput));
    expect(shell.toasts.single.key, 'mine1111', reason: '대시보드에서는 세션이 화면에 없다');
  });

  test('Jira 화면을 보고 있으면 크게 보던 세션·보드 세션이라도 알린다', () async {
    shell.foreground = true;
    c.jira.hasJira = true;
    c.board.replace(projects, [s('mine1111'), s('board111')]);
    c.openSession(c.board.byKey('mine1111')!);
    c.setView(AppView.jira);
    notifier.start();
    await upsert(s('mine1111', status: Status.needsInput));
    expect(shell.toasts.map((t) => t.key), ['mine1111'], reason: 'Jira 화면에서는 세션이 화면에 없다');
    c.closeSession();
    await upsert(s('board111', status: Status.needsInput));
    expect(shell.toasts.map((t) => t.key), ['mine1111', 'board111']);
  });

  test('Jira 계정이 없으면 Jira 화면 대신 보드가 보이므로 보이는 세션은 알리지 않는다', () async {
    shell.foreground = true;
    c.board.replace(projects, [s('mine1111')]);
    c.openSession(c.board.byKey('mine1111')!);
    c.setView(AppView.jira);
    notifier.start();
    await upsert(s('mine1111', status: Status.needsInput));
    expect(shell.toasts, isEmpty);
  });

  test('대시보드에서 알림 클릭: 보드로 돌아가 그 세션 크게 보기. 돌아가기 칩과 같은 focusKey/view를 쓴다', () async {
    c.board.replace(projects, [s('old11111'), s('claude-1', tag: 'tag-1', status: Status.needsInput)]);
    c.openSession(c.board.byKey('old11111')!);
    c.setView(AppView.dashboard);
    expect(c.focused?.key, 'old11111', reason: '돌아가기 칩이 가리키는 세션');
    notifier.start();
    shell.onClick!('tag-1');
    await settle();
    expect(c.view, AppView.board);
    expect(c.focused?.key, 'tag-1');
    c.setView(AppView.dashboard);
    expect(c.focused?.key, 'tag-1', reason: '칩은 따로 기억하지 않고 마지막으로 연 세션을 가리킨다');
    expect(c.writes, 0);
  });

  test('묶음 알림(key 없음)이나 없어진 세션 클릭: 창만 앞으로', () async {
    c.board.replace(projects, [s('a1')]);
    notifier.start();
    shell.onClick!(null);
    shell.onClick!('gone');
    await settle();
    expect(shell.fronts, 2);
    expect(c.focused, isNull);
  });

  test('dispose 뒤에는 보드가 바뀌어도 아무것도 하지 않는다', () async {
    notifier.start();
    await settle();
    notifier.dispose();
    await upsert(s('a1', status: Status.needsPermission));
    expect(shell.toasts, isEmpty);
    expect(shell.titles, ['pitwall']);
  });

  test('플랫폼 호출이 실패해도 잡지 않은 오류로 새지 않고, 다음 변화도 처리한다', () async {
    final failing = FailingShell();
    final n = DesktopNotifier(controller: c, shell: failing, loadPrefs: () => prefs);
    addTearDown(n.dispose);
    c.board.replace(projects, [s('a1')]);
    n.start();
    await settle();
    await upsert(s('a1', status: Status.needsPermission));
    failing.onClick!('a1');
    await settle();
    expect(c.focused?.key, 'a1', reason: '창을 앞으로 못 가져와도 크게 보기는 연다');
    expect(c.writes, 0);
  });
}
