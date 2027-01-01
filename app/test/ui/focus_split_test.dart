import 'dart:async' show unawaited;
// 크게 보기 분할: 칸마다 탭 줄 (orca 방식). 앱 단축키는 탭 Ctrl+숫자뿐이다(8장 2026-12-09).

import 'dart:convert';

import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart' show PointerDeviceKind, kMiddleMouseButton, kSecondaryButton;
import 'package:flutter/services.dart' show LogicalKeyboardKey, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/launch_types.dart';
import 'package:pitwall_app/api/restore_types.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/split_layout.dart' show DropEdge, SplitBranch;
import 'package:pitwall_app/ui/board_view.dart' show TopBar;
import 'package:pitwall_app/ui/focus_screen.dart';
import 'package:pitwall_app/ui/terminal_keep.dart' show TerminalKeep;
import 'package:pitwall_app/ui/terminal_pane.dart';
import 'package:xterm2/xterm.dart' show TerminalView;

import '../widget_test.dart' show FakeController, answerable, projects, pumpApp, session;
import 'terminal_typing.dart';

Session owned(String id, {String? project = 'p1', Status status = Status.working}) =>
    session(id, tag: id, project: project, status: status);

/// 보드에서 카드(끝난 세션은 목록 줄)를 이름으로 눌러 크게 보기를 연다. 이름은 기본 브랜치 `feat/<id>`.
Future<void> open(WidgetTester tester, String id, {String? name}) async {
  await tester.tap(find.text(name ?? 'feat/$id').first);
  await tester.pump();
  await tester.pump();
}

Finder get panes => find.byType(SplitPaneView);

List<SplitPaneView> paneWidgets(WidgetTester tester) => tester.widgetList<SplitPaneView>(panes).toList();

Finder tabOf(String key) => find.byKey(ValueKey('focus-tab-$key'));

/// 칸 뒤에 붙여 둔 것까지 포함한 그 tag의 터미널 칸.
Finder warmPane(String tag) =>
    find.byWidgetPredicate((w) => w is TerminalPane && w.tag == tag, skipOffstage: false);

/// 크게 보기 탭 (× 버튼 말고 탭 자체).
Finder get anyTab => find.byWidgetPredicate((w) {
  final k = w.key;
  return k is ValueKey<String> && k.value.startsWith('focus-tab-') && !k.value.startsWith('focus-tab-close-');
});

/// 탭을 오른쪽 클릭해 메뉴를 연다.
Future<void> tabMenu(WidgetTester tester, [Finder? tab]) async {
  // 탭이 많으면 칸 탭 줄이 가로로 넘친다. 보이게 굴린 뒤 누른다.
  await tester.ensureVisible(tab ?? anyTab.first);
  await tester.pump();
  await tester.tap(tab ?? anyTab.first, buttons: kSecondaryButton);
  await tester.pump();
  await tester.pump();
}

/// 메뉴 항목 동작은 메뉴가 닫힌 다음 프레임에 불린다.
Future<void> menuTap(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await tester.pump();
  await tester.pump();
  // 메뉴가 사라지는 동안은 그 자리를 덮는다.
  await tester.pump(const Duration(milliseconds: 300));
}

/// 탭 메뉴 "분할로 옮기기"를 펼친다.
Future<void> openMoveToSplit(WidgetTester tester, String key) async {
  await tabMenu(tester, tabOf(key));
  await tester.tap(find.text(ko.moveToSplit));
  await tester.pump();
  await tester.pump();
}

/// 탭 메뉴 "분할로 옮기기" → [dir] (ko.splitRight 등).
Future<void> moveToSplit(WidgetTester tester, String key, String dir) async {
  await openMoveToSplit(tester, key);
  await menuTap(tester, dir);
}

MenuItemButton menuItem(WidgetTester tester, String label) =>
    tester.widget<MenuItemButton>(find.ancestor(of: find.text(label), matching: find.byType(MenuItemButton)));

/// 칸 [paneIndex]의 탭 key들 (화면 순서).
List<String> tabsIn(WidgetTester tester, int paneIndex) => [for (final s in paneWidgets(tester)[paneIndex].tabs) s.key];

List<Map<String, Object?>> connectFakeSocket(FakeController c) {
  final sent = <Map<String, Object?>>[];
  c.pty.connected((msg) {
    sent.add(msg);
    return true;
  });
  return sent;
}

List<String> inputs(List<Map<String, Object?>> sent, String tag) => [
  for (final m in sent)
    if (m['type'] == 'pty.input' && m['session_id'] == tag) m['data'] as String,
];

/// 팝업 단축키 Alt(macOS는 Option)+숫자. 포커스는 옮기지 않는다.
Future<void> altKey(WidgetTester tester, LogicalKeyboardKey key, {bool repeat = false}) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  if (repeat) {
    await tester.sendKeyRepeatEvent(key);
    await tester.sendKeyUpEvent(key);
  } else {
    await tester.sendKeyEvent(key);
  }
  await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
}

void windows() {
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
}

void main() {
  testWidgets('잠든 탭: 잠듦 아이콘, 깨우기 실패는 칸에 한 줄과 [다시 시도], 닫아도 보드에서 지우지 않는다', (tester) async {
    final a = owned('taga1111');
    final c = await pumpApp(tester, sessions: [a]);
    c.debugSet(status: ConnectionStatus.open);
    await open(tester, a.key);
    c.debugSetResumable(const [
      Resumable(
        sessionId: 'sid-z9',
        tag: 'tagz9999',
        projectId: 'p1',
        workspace: r'C:\git\app',
        location: 'main_folder',
        lastStatus: 'working',
        name: 'sleepy',
      ),
    ]);
    c.openSession(c.tabSession('tagz9999')!);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('focus-tab-asleep-tagz9999')), findsOneWidget);
    // 테스트 컨트롤러는 서버가 없어 깨우기가 실패한다.
    expect(c.wakeError('tagz9999'), isNotNull);
    expect(find.byKey(const ValueKey('sleeping-retry-tagz9999')), findsOneWidget);
    expect(find.byType(TerminalPane), findsNothing);
    expect(find.byTooltip(ko.tabClose), findsOneWidget, reason: '잠든 탭은 탭만 닫는다');
    await tester.tap(find.byKey(const ValueKey('focus-tab-close-tagz9999')));
    await tester.pump();
    expect(tabOf('tagz9999'), findsNothing);
    expect(c.dismissals, isEmpty);
  });

  testWidgets('분할 권한은 한 번에 하나씩 도착 순으로 표시하고 키 반복으로 다음 요청을 승인하지 않는다', (tester) async {
    final a = owned('taga1111');
    final b = owned('tagb2222');
    final c = await pumpApp(tester, sessions: [a, b]);
    connectFakeSocket(c);
    await open(tester, a.key);
    await moveToSplit(tester, b.key, ko.splitRight);
    Session request(Session s) => session(s.key, tag: s.key, status: Status.needsPermission,
      pending: PermissionPending(requestId: s.key, toolName: 'Read', summary: 'read-${s.key}'));
    Future<void> update(List<Session> sessions) async {
      c.board.replace(projects, sessions);
      c.debugSet(status: ConnectionStatus.open);
      await tester.pump();
      await tester.pump(); // 팝업은 다음 프레임에 바뀐다
    }
    final terminal = FocusManager.instance.primaryFocus;
    await update([request(a), b]);
    await update([request(b), request(a)]);
    final popup = find.byKey(const ValueKey('approval-popup'));
    expect(find.text(ko.permAllow), findsNothing);
    expect(find.text('Alt+1  ${ko.permAllow}'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus, terminal);
    expect(find.descendant(of: popup, matching: find.text('read-taga1111')), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.digit1);
    expect(c.answers, [(a.key, Decision.allow, null)]);
    await update([request(b), a]);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.digit1);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.digit1);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    expect(c.answers, hasLength(1));
    await altKey(tester, LogicalKeyboardKey.digit2);
    expect(c.answers.last, (b.key, Decision.deny, null));
    await update([a, b]);
    expect(popup, findsNothing);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus, terminal);
  });

  testWidgets('분할과 함께 뜬 권한 팝업은 터미널 포커스를 두고 Alt+1로 허용한다', (tester) async {
    final a = owned('taga1111');
    final b = session('tagb2222', tag: 'tagb2222', status: Status.needsPermission, pending: answerable);
    final c = await pumpApp(tester, sessions: [a, b]);
    connectFakeSocket(c);
    await open(tester, a.key);
    await moveToSplit(tester, b.key, ko.splitRight);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Alt+1  ${ko.permAllow}'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    expect(c.answers, isEmpty);
    await altKey(tester, LogicalKeyboardKey.digit1);
    expect(c.answers, [(b.key, Decision.allow, null)]);
  });

  testWidgets('창이 팝업을 덮고 있으면 Alt+숫자로 답하지 않는다', (tester) async {
    final a = owned('taga1111');
    final b = session('tagb2222', tag: 'tagb2222', status: Status.needsPermission, pending: answerable);
    final c = await pumpApp(tester, sessions: [a, b]);
    connectFakeSocket(c);
    await open(tester, a.key);
    await moveToSplit(tester, b.key, ko.splitRight);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Alt+1  ${ko.permAllow}'), findsOneWidget);
    final context = tester.element(find.byKey(const ValueKey('approval-popup')));
    unawaited(showDialog<void>(context: context, builder: (_) => const AlertDialog(content: Text('위 창'))));
    await tester.pump();
    for (final key in [LogicalKeyboardKey.digit1, LogicalKeyboardKey.digit2, LogicalKeyboardKey.digit3]) {
      await altKey(tester, key);
    }
    expect(c.answers, isEmpty);
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    await altKey(tester, LogicalKeyboardKey.digit1);
    expect(c.answers, [(b.key, Decision.allow, null)]);
  });

  testWidgets('팝업에서 터미널로 돌아가면 숫자는 권한 응답으로 쓰지 않는다', (tester) async {
    final a = owned('taga1111');
    final b = owned('tagb2222');
    final c = await pumpApp(tester, sessions: [a, b]);
    connectFakeSocket(c);
    await open(tester, a.key);
    c.board.replace(projects, [
      a,
      session(b.key, tag: b.key, status: Status.needsPermission, pending: answerable),
    ]);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byType(TerminalView).first);
    await tester.pump();
    expect(find.text('1  ${ko.permAllow}'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    expect(c.answers, isEmpty);
    expect(find.byKey(const ValueKey('approval-popup')), findsOneWidget);
  });

  testWidgets('권한 팝업 8건에서 Alt+3으로 미루고 만료된 요청은 건너뛴다', (tester) async {
    final a = owned('taga1111');
    final c = await pumpApp(tester, sessions: [a], size: const Size(960, 600));
    connectFakeSocket(c);
    await open(tester, a.key);
    final pending = [
      for (var i = 0; i < 8; i++)
        session('task000$i', status: Status.needsPermission,
          pending: PermissionPending(requestId: 'r$i', toolName: 'Read', summary: 'item$i ' * 500)),
    ];
    Future<void> update() async {
      c.board.replace(projects, [a, ...pending]);
      c.debugSet(status: ConnectionStatus.open);
      await tester.pump();
      await tester.pump(); // 팝업은 다음 프레임에 바뀐다
    }
    await update();
    final popup = find.byKey(const ValueKey('approval-popup'));
    expect(tester.getSize(popup).height, lessThan(400));
    expect(find.text(ko.inboxWaiting(8)), findsWidgets);
    await altKey(tester, LogicalKeyboardKey.digit3);
    await tester.pump();
    await tester.pump();
    expect(c.answers, isEmpty);
    expect(find.textContaining('item1 '), findsOneWidget);
    await tester.pump(const Duration(seconds: 50));
    for (final i in [1, 3]) {
      pending[i] = session('task000$i', status: Status.needsPermission,
        pending: const PermissionPending(requestId: null, toolName: 'Read', summary: 'expired'));
    }
    await update();
    for (final i in [2, 4, 5, 6, 7, 0]) {
      expect(find.textContaining('item$i '), findsOneWidget);
      await altKey(tester, LogicalKeyboardKey.digit1);
      expect(c.answers.last, ('task000$i', Decision.allow, null));
      pending[i] = session('task000$i');
      await update();
    }
    expect(c.answers, hasLength(6));
    expect(popup, findsNothing);
  });

  testWidgets('입력 중에는 팝업이 포커스를 뺏지 않고 직접 선택해야 단축키가 작동한다', (tester) async {
    final a = owned('taga1111');
    final c = await pumpApp(tester, sessions: [a]);
    connectFakeSocket(c);
    await open(tester, a.key);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    final terminal = FocusManager.instance.primaryFocus;
    c.board.replace(projects, [a, session('task0001', status: Status.needsPermission, pending: answerable)]);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pump();
    await tester.pump();
    expect(FocusManager.instance.primaryFocus, terminal);
    expect(find.text('1  ${ko.permAllow}'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    expect(c.answers, isEmpty);
    await tester.pump(const Duration(seconds: 3));
    expect(FocusManager.instance.primaryFocus, terminal);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    expect(c.answers, isEmpty);
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('approval-popup')), matching: find.text(ko.cardPermission)));
    await tester.pump();
    await tester.pump();
    expect(find.text('1  ${ko.permAllow}'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    expect(c.answers, [('task0001', Decision.allow, null)]);
    c.board.replace(projects, [a, session('task0001')]);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('approval-popup')), findsNothing);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus, terminal);
  });

  testWidgets('터미널에서 Alt+1로 답해도 포커스는 터미널에 남고 키는 터미널로 가지 않는다. 팝업이 없으면 Alt+1은 터미널로', (tester) async {
    final a = owned('taga1111');
    final c = await pumpApp(tester, sessions: [a]);
    final sent = connectFakeSocket(c);
    await open(tester, a.key);
    await altKey(tester, LogicalKeyboardKey.digit1);
    expect(inputs(sent, a.key), isNotEmpty);
    sent.clear();
    final terminal = FocusManager.instance.primaryFocus;
    c.board.replace(projects, [a, session('task0001', status: Status.needsPermission, pending: answerable)]);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pump(const Duration(seconds: 3));
    expect(FocusManager.instance.primaryFocus, terminal);
    await altKey(tester, LogicalKeyboardKey.digit1);
    expect(c.answers, [('task0001', Decision.allow, null)]);
    expect(inputs(sent, a.key), isEmpty);
    expect(FocusManager.instance.primaryFocus, terminal);
    await typeKey(tester, LogicalKeyboardKey.keyB, 'b');
    expect(inputs(sent, a.key), ['b']);
  });

  testWidgets('터미널의 Esc는 터미널로 가고, 하나 남은 팝업은 Alt+3으로 응답 없이 닫는다', (tester) async {
    final a = owned('taga1111');
    final c = await pumpApp(tester, sessions: [a]);
    final sent = connectFakeSocket(c);
    await open(tester, a.key);
    c.board.replace(projects, [a, session('task0001', status: Status.needsPermission, pending: answerable)]);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pump();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(inputs(sent, a.key), ['\x1b']);
    expect(find.byKey(const ValueKey('approval-popup')), findsOneWidget);
    expect(find.text('Alt+3  ${ko.noticeLater}'), findsOneWidget);
    await altKey(tester, LogicalKeyboardKey.digit3);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('approval-popup')), findsNothing);
    expect(inputs(sent, a.key), ['\x1b']);
    expect(c.answers, isEmpty);
  });

  testWidgets('권한 팝업의 거부 사유에 쓴 숫자는 허용이나 즉시 거부로 처리하지 않는다', (tester) async {
    final a = owned('taga1111');
    final c = await pumpApp(tester, sessions: [a]);
    connectFakeSocket(c);
    await open(tester, a.key);
    c.board.replace(projects, [a, session('task0001', status: Status.needsPermission, pending: answerable)]);
    c.debugSet(status: ConnectionStatus.open);
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('Alt+2  ${ko.permDeny}'));
    await tester.pump();
    await tester.pump();
    final field = find.descendant(of: find.byKey(const ValueKey('approval-popup')), matching: find.byType(TextField));
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    expect(c.answers, isEmpty);
    await tester.enterText(field, '12');
    await tester.tap(find.text(ko.permDenySubmit));
    expect(c.answers, [('task0001', Decision.deny, '12')]);
  });

  group('한 칸', () {
    testWidgets('지금 세션과 같은 프로젝트 세션이 그 칸 탭. 공용 탭 줄·위 머리줄은 없다. 누르면 바뀐다', (tester) async {
      final c = await pumpApp(tester, sessions: [
        session('obsa1111'),
        session('obsb2222'),
        session('webc3333', project: 'p2', workspace: r'C:\git\web'),
      ]);
      await open(tester, 'obsa1111');
      expect(find.byType(TopBar), findsNothing);
      expect(panes, findsOneWidget);
      expect(tabsIn(tester, 0), ['obsa1111', 'obsb2222'], reason: '다른 프로젝트는 빠진다');
      expect(tabOf('webc3333'), findsNothing);
      await tester.tap(tabOf('obsb2222'));
      await tester.pump();
      expect(c.focused?.key, 'obsb2222');
    });

    testWidgets('미분류는 미분류끼리. 시작할 프로젝트가 없으니 [+]도 없다', (tester) async {
      await pumpApp(tester, sessions: [session('una11111', project: null), session('unb22222', project: null), session('obsa1111')]);
      await open(tester, 'una11111');
      expect(tabsIn(tester, 0), ['una11111', 'unb22222']);
      expect(find.byKey(ValueKey('pane-new-${paneWidgets(tester)[0].paneId}')), findsNothing);
    });

    testWidgets('칸 [▾]: "새 worktree…"는 새 worktree로 고른 새 세션 창, "이전 대화 열기"는 그 칸에 대화 고르기', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111')]);
      c.onCreate = (req) => session('newx0000');
      await open(tester, 'obsa1111');
      final pane = paneWidgets(tester)[0].paneId;
      final more = find.byKey(ValueKey('pane-new-menu-$pane'));
      expect(tester.getTopLeft(more).dx, greaterThan(tester.getTopLeft(find.byKey(ValueKey('pane-new-$pane'))).dx), reason: '[+] 바로 옆');
      await tester.tap(more);
      await tester.pumpAndSettle();
      await tester.tap(find.text(ko.tabNewWorktree));
      await tester.pumpAndSettle();
      expect(find.text(ko.newTitle), findsOneWidget);
      expect(find.byKey(const ValueKey('new-branch')), findsOneWidget, reason: '새 worktree가 골라져 있다');
      expect(c.creates, isEmpty);
      await tester.tap(find.text(ko.newCancel));
      await tester.pumpAndSettle();

      await tester.tap(more);
      await tester.pumpAndSettle();
      await tester.tap(find.text(ko.projectsPastConversationMenu));
      await tester.pump();
      await tester.pump();
      expect(c.creates, [
        (const CreateSessionRequest(projectId: 'p1', location: LaunchLocation.mainFolder, resume: true), pane),
      ]);
    });

    testWidgets('칸 [+]: 에이전트를 고르면 지금 프로젝트의 메인 폴더에서 바로 시작(첫 지시 없음)', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111')]);
      c.onCreate = (req) => session('newx0000');
      await open(tester, 'obsa1111');
      final pane = paneWidgets(tester)[0].paneId;
      final plus = find.byKey(ValueKey('pane-new-$pane'));
      expect(tester.getTopLeft(plus).dx, greaterThan(tester.getTopLeft(tabOf('obsa1111')).dx));
      await tester.tap(plus);
      await tester.pumpAndSettle();
      expect(c.creates, isEmpty, reason: '[+]는 목록만 연다');
      await tester.tap(find.byKey(const ValueKey('new-agent-menu-claude')));
      await tester.pump();
      await tester.pump();
      expect(c.creates, [
        (const CreateSessionRequest(projectId: 'p1', location: LaunchLocation.mainFolder), pane),
      ]);
    });

    // 2026-12-01 (DESIGN.md 13장): 앱 자체 단축키는 없다. 키는 모두 Claude Code(터미널)로 간다.
    testWidgets('Alt+→, j, Ctrl+\\, Ctrl+Shift+E, Ctrl+Alt+J는 화면을 바꾸지 않고 터미널로 간다', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [
        owned('taga1111'),
        session('obsb2222', status: Status.needsInput, pending: const InputPending('?')),
      ]);
      final sent = connectFakeSocket(c);
      await open(tester, 'taga1111');
      expect(tester.testTextInput.hasAnyClients, isTrue, reason: '터미널이 포커스를 잡는다');
      final panel = c.rightPanel;
      Future<void> chord(List<LogicalKeyboardKey> mods, LogicalKeyboardKey key) async {
        for (final m in mods) {
          await tester.sendKeyDownEvent(m, platform: 'windows');
        }
        await tester.sendKeyEvent(key, platform: 'windows');
        for (final m in mods.reversed) {
          await tester.sendKeyUpEvent(m, platform: 'windows');
        }
        await tester.pump();
        await tester.pump();
      }

      await chord([LogicalKeyboardKey.altLeft], LogicalKeyboardKey.arrowRight);
      await typeKey(tester, LogicalKeyboardKey.keyJ, 'j');
      await chord([LogicalKeyboardKey.controlLeft], LogicalKeyboardKey.backslash);
      await chord([LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.shiftLeft], LogicalKeyboardKey.backslash);
      await chord([LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.shiftLeft], LogicalKeyboardKey.keyE);
      await chord([LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.altLeft], LogicalKeyboardKey.keyJ);
      expect(c.focused?.key, 'taga1111');
      expect(panes, findsOneWidget);
      expect(c.rightPanel, panel);
      final typed = inputs(sent, 'taga1111').join();
      expect(typed, contains('j'));
      expect(typed, contains('\x1c'));
    });

    // 2026-12-09 (DESIGN.md 8장): Claude Code 기본 키와 겹치지 않는 탭 키만 둔다.
    group('Ctrl+숫자 탭 이동', () {
      Future<void> ctrl(WidgetTester tester, LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft, platform: 'windows');
        await tester.sendKeyEvent(key, platform: 'windows');
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft, platform: 'windows');
        await tester.pump();
        await tester.pump();
      }

      testWidgets('터미널에 포커스가 있어도 Ctrl+n은 n번째 탭, Ctrl+9는 마지막 탭. 키는 터미널로 가지 않는다', (tester) async {
        windows();
        final c = await pumpApp(tester, sessions: [owned('taga1111'), owned('tagb2222'), owned('tagc3333')]);
        final sent = connectFakeSocket(c);
        await open(tester, 'taga1111');
        expect(tabsIn(tester, 0), ['taga1111', 'tagb2222', 'tagc3333']);

        await ctrl(tester, LogicalKeyboardKey.digit2);
        expect(c.focused?.key, 'tagb2222');
        await ctrl(tester, LogicalKeyboardKey.digit9);
        expect(c.focused?.key, 'tagc3333');
        await ctrl(tester, LogicalKeyboardKey.digit1);
        expect(c.focused?.key, 'taga1111');
        await ctrl(tester, LogicalKeyboardKey.digit5);
        expect(c.focused?.key, 'taga1111', reason: '없는 번호는 그대로');
        await tester.pump(const Duration(milliseconds: 400));
        for (final t in ['taga1111', 'tagb2222', 'tagc3333']) {
          expect(inputs(sent, t), isEmpty, reason: 'Ctrl+숫자는 터미널로 보내지 않는다');
        }

        await typeKey(tester, LogicalKeyboardKey.keyK, 'k');
        await tester.pump();
        expect(inputs(sent, 'taga1111'), ['k'], reason: '바꾼 탭 터미널이 키를 받는다');
      });

      testWidgets('나눈 화면에서는 활성 칸의 탭 순서', (tester) async {
        windows();
        final c = await pumpApp(tester, sessions: [owned('taga1111'), owned('tagb2222'), owned('tagc3333')]);
        await open(tester, 'taga1111');
        await moveToSplit(tester, 'tagc3333', ko.splitRight);
        await tester.tap(tabOf('taga1111'));
        await tester.pump();
        await tester.pump();
        expect(tabsIn(tester, 0), ['taga1111', 'tagb2222']);

        await ctrl(tester, LogicalKeyboardKey.digit2);
        expect(c.focused?.key, 'tagb2222');
        await ctrl(tester, LogicalKeyboardKey.digit9);
        expect(c.focused?.key, 'tagb2222', reason: '다른 칸 탭으로 넘어가지 않는다');
        expect(paneWidgets(tester)[0].active, isTrue);
      });

      testWidgets('Shift·Alt가 같이 눌리면 아무 일도 없다', (tester) async {
        windows();
        final c = await pumpApp(tester, sessions: [owned('taga1111'), owned('tagb2222')]);
        await open(tester, 'taga1111');
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft, platform: 'windows');
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft, platform: 'windows');
        await tester.sendKeyEvent(LogicalKeyboardKey.digit2, platform: 'windows');
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft, platform: 'windows');
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft, platform: 'windows');
        await tester.pump();
        expect(c.focused?.key, 'taga1111');
      });
    });
  });

  // 렉 개선 2026-12-08 (사용자 결정 "최근 탭 몇 개만 유지"): 탭을 바꿔도 터미널을 다시 그리지 않는다.
  group('숨은 탭 터미널은 붙여 둔다', () {
    int attaches(List<Map<String, Object?>> sent, String tag) =>
        sent.where((m) => m['type'] == 'pty.attach' && m['session_id'] == tag).length;

    Future<void> terminalSettings(WidgetTester tester) async {
      expect(find.byKey(const ValueKey('terminal-settings-footer')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('topbar-settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-nav-terminal')));
      await tester.pumpAndSettle();
    }

    Future<void> closeSettings(WidgetTester tester) async {
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
    }

    testWidgets('낙서장 터미널 뒤에는 네 친구가 보이고 투명도를 바꿔도 연결이 유지된다', (tester) async {
      windows();
      final theme = ThemeController(SettingsStore(null));
      await theme.setPalette(PaletteChoice.sketchbook);
      final c = await pumpApp(tester, theme: theme, sessions: [owned('taga1111')]);
      final sent = connectFakeSocket(c);
      c.openSession(c.board.byKey('taga1111')!);
      await tester.pump();
      final friends = find.byKey(const ValueKey('sketchbook-friends'));
      final terminal = find.byType(TerminalView);
      final before = tester.state(terminal);
      expect(friends, findsOneWidget);
      await terminalSettings(tester);
      final slider = find.byKey(const ValueKey('terminal-transparency'));
      await tester.ensureVisible(slider);
      await tester.tap(slider);
      await tester.pumpAndSettle();
      expect(tester.widget<TerminalView>(terminal).backgroundOpacity, .5);
      await theme.setArt(false);
      await tester.pumpAndSettle();
      expect(friends, findsNothing);
      expect(tester.widget<TerminalView>(terminal).backgroundOpacity, 1);
      expect(tester.widget<Slider>(slider).onChanged, isNull);
      expect(tester.state(terminal), same(before));
      expect(attaches(sent, 'taga1111'), 1);
    });

    testWidgets('설정에서 배경 투명도만 조절하면 터미널을 다시 연결하지 않는다', (tester) async {
      windows();
      final theme = ThemeController(SettingsStore(null));
      await theme.setPalette(PaletteChoice.forest);
      final c = await pumpApp(tester, theme: theme, sessions: [owned('taga1111')]);
      final sent = connectFakeSocket(c);
      c.openSession(c.board.byKey('taga1111')!);
      await tester.pump();
      final terminal = find.byType(TerminalView);
      final before = tester.state(terminal);
      await terminalSettings(tester);
      final slider = find.byKey(const ValueKey('terminal-transparency'));
      await tester.ensureVisible(slider);
      await tester.tap(slider);
      await tester.pumpAndSettle();
      expect(tester.widget<TerminalView>(terminal).backgroundOpacity, .5);
      expect(tester.state(terminal), same(before));
      expect(attaches(sent, 'taga1111'), 1);
    });

    testWidgets('열린 터미널에서 줄 간격을 바꿔도 연결과 화면은 유지한다', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111')]);
      final sent = connectFakeSocket(c);
      c.openSession(c.board.byKey('taga1111')!);
      await tester.pump();
      final before = tester.state(find.byType(TerminalView));
      await terminalSettings(tester);
      final wide = find.byKey(const ValueKey('spacing-wide'));
      await tester.ensureVisible(wide);
      await tester.tap(wide);
      await tester.pump();
      expect(find.byKey(const ValueKey('terminal-reset')), findsOneWidget);
      await closeSettings(tester);
      await typeKey(tester, LogicalKeyboardKey.keyJ, 'j');
      expect(inputs(sent, 'taga1111'), ['j']);
      expect(tester.widget<TerminalView>(find.byType(TerminalView)).textStyle.height, 1.5);
      expect(tester.state(find.byType(TerminalView)), same(before));
      expect(attaches(sent, 'taga1111'), 1);
    });

    testWidgets('좁은 창에서 설정을 닫아도 연결과 키 입력을 유지한다', (tester) async {
      windows();
      final c = await pumpApp(tester, size: const Size(680, 500), sessions: [owned('taga1111')]);
      final sent = connectFakeSocket(c);
      c.openSession(c.board.byKey('taga1111')!);
      await tester.pumpAndSettle();
      final view = find.byType(TerminalView);
      final before = tester.state(view);
      await typeKey(tester, LogicalKeyboardKey.keyJ, 'j');
      await terminalSettings(tester);
      expect(find.byKey(const ValueKey('terminal-preview-input')), findsNothing, reason: '터미널이 보이면 미리보기 없음');
      await closeSettings(tester);
      await typeKey(tester, LogicalKeyboardKey.keyK, 'k');
      expect(inputs(sent, 'taga1111'), ['j', 'k']);
      expect(tester.state(view), same(before));
      expect(attaches(sent, 'taga1111'), 1);
    });

    testWidgets('실제 터미널에서 입력한 뒤 설정에서 글자 크기를 바꿔도 재연결하지 않는다', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111')]);
      final sent = connectFakeSocket(c);
      c.openSession(c.board.byKey('taga1111')!);
      await tester.pumpAndSettle();
      await typeKey(tester, LogicalKeyboardKey.keyK, 'k');
      await terminalSettings(tester);
      await tester.tap(find.byKey(const ValueKey('terminal-font-up')));
      await tester.pumpAndSettle();
      expect(inputs(sent, 'taga1111'), ['k']);
      expect(attaches(sent, 'taga1111'), 1);
    });

    testWidgets('성능 모드를 낮추면 가장 최근 탭만 유지하고 열린 세션은 종료하지 않는다', (tester) async {
      windows();
      final theme = ThemeController(SettingsStore(null));
      final c = await pumpApp(tester,
        theme: theme,
        sessions: [owned('taga1111'), owned('tagb2222'), owned('tagc3333')],
      );
      final sent = connectFakeSocket(c);
      for (final id in ['taga1111', 'tagb2222', 'tagc3333']) {
        c.openSession(c.board.byKey(id)!);
        await tester.pump();
      }
      // 같은 칸의 숨은 탭은 칸 뒤에 붙여 둔다(그리기 객체째).
      expect(warmPane('taga1111'), findsOneWidget);
      expect(warmPane('tagb2222'), findsOneWidget);
      await theme.setPerformance(PerformanceMode.eco);
      await tester.pump();
      expect(warmPane('taga1111'), findsNothing);
      expect(warmPane('tagb2222'), findsOneWidget);
      expect(TerminalKeep.of(c.pty).keptTags, ['taga1111'], reason: '칸에서 뗀 탭은 터미널만 남긴다(상한 1)');
      expect(c.board.sessions.length, 3);
      await typeKey(tester, LogicalKeyboardKey.keyH, 'h');
      expect(inputs(sent, 'tagc3333'), ['h']);
      await theme.setPerformance(PerformanceMode.balanced);
      await tester.pump();
    });

    testWidgets('숨은 탭의 출력이 많아지면 구독을 놓고 다시 열 때 화면을 요청한다', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111'), owned('tagc3333')]);
      final sent = connectFakeSocket(c);
      c.openSession(c.board.byKey('taga1111')!);
      await tester.pump();
      c.openSession(c.board.byKey('tagc3333')!);
      await tester.pump();
      c.pty.handleOutput('taga1111', base64Encode(List.filled(1024 * 1024, 0)));
      await tester.pump(const Duration(milliseconds: 300));
      expect(TerminalKeep.of(c.pty).keptTags, isEmpty);
      c.openSession(c.board.byKey('taga1111')!);
      await tester.pump();
      expect(attaches(sent, 'taga1111'), 2);
    });

    testWidgets('탭을 바꿨다 돌아오면 다시 attach하지 않고, 숨은 동안 온 출력도 이어서 보인다', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111'), owned('tagc3333')]);
      final sent = connectFakeSocket(c);
      c.openSession(c.board.byKey('taga1111')!);
      await tester.pump();
      c.pty.handleOutput('taga1111', base64Encode(utf8.encode('first ')));
      await tester.pump(const Duration(milliseconds: 50));
      c.openSession(c.board.byKey('tagc3333')!);
      await tester.pump();
      expect(warmPane('taga1111'), findsOneWidget);
      c.pty.handleOutput('taga1111', base64Encode(utf8.encode('while-hidden')));
      await tester.pump(const Duration(milliseconds: 50));
      c.openSession(c.board.byKey('taga1111')!);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(attaches(sent, 'taga1111'), 1, reason: '서버가 그려 둔 화면을 다시 받지 않는다');
      final view = tester.widget<TerminalView>(find.byType(TerminalView));
      expect(view.terminal.buffer.lines[0].toString().trimRight(), 'first while-hidden');
    });

    testWidgets('탭을 닫으면 숨은 터미널을 뗀다', (tester) async {
      windows();
      final theme = ThemeController(SettingsStore(null));
      await theme.setConfirmTabStop(false);
      final c = await pumpApp(tester, theme: theme, sessions: [owned('taga1111'), owned('tagc3333')]);
      connectFakeSocket(c);
      c.openSession(c.board.byKey('taga1111')!);
      await tester.pump();
      c.openSession(c.board.byKey('tagc3333')!);
      await tester.pump();
      expect(warmPane('taga1111'), findsOneWidget);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: tester.getCenter(tabOf('taga1111')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('focus-tab-close-taga1111')));
      await tester.pump();
      await tester.pump();
      expect(warmPane('taga1111'), findsNothing);
      expect(TerminalKeep.of(c.pty).keptTags, isEmpty);
    });
  });

  group('칸마다 탭 줄 (orca 방식)', () {
    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
    testWidgets('macOS에서 다른 탭을 Control 클릭하면 탭 전환 없이 메뉴가 열린다', variant: mac, (tester) async {
      final c = await pumpApp(tester, sessions: [owned('taga1111'), owned('tagb2222')]);
      connectFakeSocket(c);
      await open(tester, 'taga1111');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft, platform: 'macos');
      await tester.tap(tabOf('tagb2222'), kind: PointerDeviceKind.mouse);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft, platform: 'macos');
      await tester.pumpAndSettle();
      expect(find.text(ko.tabCopyPath), findsOneWidget);
      expect(c.focused?.key, 'taga1111');
    });

    testWidgets('macOS에서는 Option+1로 터미널 포커스를 두고 허용한다', variant: mac, (tester) async {
      final a = owned('taga1111');
      final c = await pumpApp(tester, sessions: [a]);
      final sent = connectFakeSocket(c);
      await open(tester, a.key);
      c.board.replace(projects, [a, session('task0001', status: Status.needsPermission, pending: answerable)]);
      c.debugSet(status: ConnectionStatus.open);
      await tester.pump();
      await tester.pump();
      expect(find.text('⌥1  ${ko.permAllow}'), findsOneWidget);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft, platform: 'macos');
      await tester.sendKeyEvent(LogicalKeyboardKey.digit1, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft, platform: 'macos');
      expect(c.answers, [('task0001', Decision.allow, null)]);
      expect(inputs(sent, a.key), isEmpty);
    });

    testWidgets('macOS에서 Cmd+9와 Cmd+1은 터미널 입력 없이 마지막과 첫 탭으로 이동한다', variant: mac, (tester) async {
      final c = await pumpApp(tester, sessions: [owned('taga1111'), owned('tagb2222')]);
      final sent = connectFakeSocket(c);
      await open(tester, 'taga1111');
      for (final (key, id) in [(LogicalKeyboardKey.digit9, 'tagb2222'), (LogicalKeyboardKey.digit1, 'taga1111')]) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft, platform: 'macos');
        await tester.sendKeyEvent(key, platform: 'macos');
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft, platform: 'macos');
        await tester.pump();
        await tester.pump();
        expect(c.focused?.key, id);
      }
      expect(inputs(sent, 'taga1111'), isEmpty);
      expect(inputs(sent, 'tagb2222'), isEmpty);
    });

    testWidgets('나누면 칸마다 자기 탭 줄. 칸 머리줄·칸 닫기는 없다. 기존 터미널은 그대로', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111'), session('obsb2222'), owned('tagc3333')]);
      connectFakeSocket(c);
      await open(tester, 'taga1111');
      expect(tabsIn(tester, 0), unorderedEquals(['taga1111', 'obsb2222', 'tagc3333']), reason: '보드 순서');
      final before = tester.state(find.byType(TerminalPane));

      await moveToSplit(tester, 'tagc3333', ko.splitRight);
      expect(panes, findsNWidgets(2));
      for (final p in paneWidgets(tester)) {
        expect(find.byKey(ValueKey('pane-tabs-${p.paneId}')), findsOneWidget);
      }
      expect(tabsIn(tester, 0), unorderedEquals(['taga1111', 'obsb2222']));
      expect(tabsIn(tester, 1), ['tagc3333']);
      expect(paneWidgets(tester)[1].active, isTrue);
      expect(c.focused?.key, 'tagc3333');
      expect(find.byType(TerminalView), findsNWidgets(2));
      expect(tester.state(find.byType(TerminalPane).first), same(before), reason: '기존 칸 터미널을 새로 만들지 않는다');
      expect(tester.takeException(), isNull);
    });

    testWidgets('탭 메뉴: 분할로 옮기기(오른쪽·왼쪽·아래·위, 단축키 표기 없음), 경로 복사, 닫기. 탭 하나 칸이면 분할 항목이 없다', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111'), session('obsb2222')]);
      connectFakeSocket(c);
      await open(tester, 'taga1111');
      expect(find.byIcon(Icons.vertical_split_outlined), findsNothing, reason: '탭 줄에 나누기 아이콘은 없다');

      await openMoveToSplit(tester, 'taga1111');
      expect(find.text(ko.tabCopyPath), findsOneWidget);
      expect(find.text(ko.sessionStop), findsOneWidget);
      for (final label in [ko.splitRight, ko.splitLeft, ko.splitDown, ko.splitUp]) {
        expect(menuItem(tester, label).shortcut, isNull, reason: label);
        expect(menuItem(tester, label).onPressed, isNotNull, reason: label);
      }
      await menuTap(tester, ko.splitDown);
      expect(panes, findsNWidgets(2));
      expect((c.split!.root as SplitBranch).axis, Axis.vertical);
      expect(tabsIn(tester, 1), ['taga1111']);

      await tabMenu(tester, tabOf('obsb2222'));
      expect(find.text(ko.moveToSplit), findsNothing, reason: '탭이 하나뿐인 칸');
    });

    testWidgets('막 만든 세션도 탭이 둘이면 바로 나눌 수 있다', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111')]);
      connectFakeSocket(c);
      c.onCreate = (req) => owned('tagn9999');
      await open(tester, 'taga1111');
      await tester.tap(find.byKey(ValueKey('pane-new-${paneWidgets(tester)[0].paneId}')));
      await tester.pump();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('new-agent-menu-claude')));
      await tester.pump();
      await tester.pump();
      expect(tabsIn(tester, 0), ['taga1111', 'tagn9999']);
      await moveToSplit(tester, 'tagn9999', ko.splitRight);
      expect(paneWidgets(tester).map((p) => p.sessionKey), ['taga1111', 'tagn9999']);
    });

    testWidgets('칸 수 제한이 없다: 메뉴로 5칸', (tester) async {
      await pumpApp(tester, size: const Size(2400, 1400), sessions: [
        for (final k in ['obsa1111', 'obsb2222', 'obsc3333', 'obsd4444', 'obse5555']) session(k),
      ]);
      await open(tester, 'obsa1111');
      await moveToSplit(tester, 'obsb2222', ko.splitRight);
      await moveToSplit(tester, 'obsc3333', ko.splitDown);
      await moveToSplit(tester, 'obsd4444', ko.splitRight);
      await moveToSplit(tester, 'obse5555', ko.splitDown);
      expect(panes, findsNWidgets(5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('칸이 작아 나눌 공간이 없으면 그 방향 메뉴가 꺼진다', (tester) async {
      await pumpApp(tester, size: const Size(1100, 800), sessions: [session('obsa1111'), session('obsb2222'), session('obsc3333')]);
      await open(tester, 'obsa1111');
      await moveToSplit(tester, 'obsb2222', ko.splitRight);
      expect(tester.getSize(panes.first).width, lessThan(2 * paneMinWidth + 8), reason: '전제: 왼쪽 칸은 좌우로 못 나눈다');
      expect(tester.getSize(panes.first).height, greaterThan(2 * paneMinHeight + 8 + 40), reason: '전제: 위아래로는 된다');
      await openMoveToSplit(tester, 'obsa1111');
      expect(menuItem(tester, ko.splitRight).onPressed, isNull);
      expect(menuItem(tester, ko.splitLeft).onPressed, isNull);
      expect(menuItem(tester, ko.splitDown).onPressed, isNotNull);
    });

    for (final direction in [ko.splitLeft, ko.splitRight]) {
      testWidgets('활성 탭을 분할하면 지난 터미널 질의는 건너뛰고 새 질의에만 한 번 답한다 ($direction)', (tester) async {
        windows();
        const tag = 'taga1111';
        final c = await pumpApp(tester, sessions: [owned(tag), owned('tagb2222')]);
        final sent = connectFakeSocket(c);
        await open(tester, tag);
        const queries = '\x1b[?2004h\x1b[?2004\$p\x1b[?9001\$p\x1b]10;?\x1b\\\x1b]11;?\x1b\\';
        // 한 번에 그리는 양을 넘겨 분할한 칸이 뜬 뒤에도 보관 출력을 이어 그리게 한다.
        c.pty.handleOutput(tag, base64Encode(utf8.encode(queries + ' ' * (c.pty.sliceBytes + 1))));
        await tester.pump(const Duration(milliseconds: 300));
        expect(inputs(sent, tag), [
          '\x1b[?2004;1\$y',
          '\x1b[?9001;0\$y',
          startsWith('\x1b]10;rgb:'),
          startsWith('\x1b]11;rgb:'),
        ]);
        sent.clear();

        await moveToSplit(tester, tag, direction);
        expect(tabsIn(tester, direction == ko.splitRight ? 1 : 0), [tag]);
        expect(inputs(sent, tag), isEmpty);
        c.pty.handleOutput(tag, base64Encode(utf8.encode('\x1b[?2004\$p')));
        await tester.pump(const Duration(milliseconds: 300));
        expect(inputs(sent, tag), ['\x1b[?2004;1\$y']);
        await typeKey(tester, LogicalKeyboardKey.keyH, 'h');
        expect(inputs(sent, tag).last, 'h');
      });
    }

    testWidgets('키 입력은 활성 칸 터미널로만. 다른 칸을 누르면 그 칸이 활성', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111'), owned('tagc3333')]);
      final sent = connectFakeSocket(c);
      await open(tester, 'taga1111');
      await moveToSplit(tester, 'tagc3333', ko.splitRight);

      await typeKey(tester, LogicalKeyboardKey.keyH, 'h');
      await tester.pump();
      expect(inputs(sent, 'tagc3333'), ['h']);
      expect(inputs(sent, 'taga1111'), isEmpty);

      await tester.tap(find.byType(TerminalView).first);
      await tester.pump(const Duration(milliseconds: 400));
      expect(paneWidgets(tester)[0].active, isTrue);
      expect(c.focused?.key, 'taga1111');
      await typeKey(tester, LogicalKeyboardKey.keyI, 'i');
      await tester.pump();
      expect(inputs(sent, 'taga1111'), ['i']);
    });

    testWidgets('다른 칸 탭을 누르면 그 칸이 활성이 되고 그 칸 터미널이 키를 받는다', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111'), owned('tagc3333')]);
      final sent = connectFakeSocket(c);
      await open(tester, 'taga1111');
      await moveToSplit(tester, 'tagc3333', ko.splitRight);
      await tester.tap(tabOf('taga1111'));
      await tester.pump();
      await tester.pump();
      expect(paneWidgets(tester)[0].active, isTrue);
      expect(c.focused?.key, 'taga1111');
      await typeKey(tester, LogicalKeyboardKey.keyX, 'x');
      await tester.pump();
      expect(inputs(sent, 'taga1111'), ['x']);
      expect(inputs(sent, 'tagc3333'), isEmpty);
    });

    testWidgets('비활성 칸은 바탕색을 5% 덧칠해 살짝 흐리다(합성 레이어 없이), 활성 칸은 그대로', (tester) async {
      await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      await moveToSplit(tester, 'obsb2222', ko.splitRight);
      Color? dimOf(int i) =>
          (tester.widget<DecoratedBox>(find.descendant(of: panes.at(i), matching: find.byKey(const ValueKey('pane-dim')))).decoration
                  as BoxDecoration)
              .color;
      expect(dimOf(0)!.a, closeTo(0.05, 0.001));
      expect(dimOf(1), isNull);
      final body = find.descendant(of: panes.first, matching: find.byKey(const ValueKey('pane-body')));
      expect(find.ancestor(of: body, matching: find.byType(Opacity)), findsNothing);
    });

    testWidgets('메뉴의 [작업 위치 경로 복사]: 그 탭 세션의 작업 폴더를 클립보드에', (tester) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final c = await pumpApp(tester, sessions: [session('obsa1111')]);
      await open(tester, 'obsa1111');
      await tabMenu(tester);
      await menuTap(tester, ko.tabCopyPath);
      expect(copied, [c.board.byKey('obsa1111')!.workspace]);
    });

    testWidgets('메뉴의 [이름 바꾸기]: 붙인 이름이 탭에 보이고, 입력 창에서 바꾸거나 비워 자동 이름으로', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111', name: '로그인 고치기')]);
      // 보드 카드도 붙인 이름으로 보인다.
      await tester.tap(find.text('로그인 고치기').first);
      await tester.pump();
      await tester.pump();
      expect(find.descendant(of: tabOf('obsa1111'), matching: find.text('로그인 고치기')), findsOneWidget);

      await tabMenu(tester, tabOf('obsa1111'));
      await menuTap(tester, ko.tabRename);
      final field = find.byKey(const ValueKey('session-rename-field'));
      expect(tester.widget<EditableText>(find.descendant(of: field, matching: find.byType(EditableText))).controller.text,
          '로그인 고치기');
      expect(find.text('feat/obsa1111'), findsWidgets, reason: '자동 이름을 힌트로 보인다');
      await tester.enterText(field, '  결제 화면 ');
      await tester.tap(find.byKey(const ValueKey('session-rename-save')));
      await tester.pumpAndSettle();
      expect(c.renames, [('obsa1111', '결제 화면')]);
      expect(field, findsNothing);

      // 비우고 Enter → 자동 이름(null).
      await tabMenu(tester, tabOf('obsa1111'));
      await menuTap(tester, ko.tabRename);
      await tester.enterText(field, '');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(c.renames.last, ('obsa1111', null));

      // 취소하면 보내지 않는다.
      await tabMenu(tester, tabOf('obsa1111'));
      await menuTap(tester, ko.tabRename);
      await tester.tap(find.text(ko.permCancel));
      await tester.pumpAndSettle();
      expect(c.renames, hasLength(2));
    });

    testWidgets('경계선 드래그로 크기 조절, 최소 폭은 지킨다', (tester) async {
      await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      await moveToSplit(tester, 'obsb2222', ko.splitRight);
      final w0 = tester.getSize(panes.first).width;
      await tester.drag(find.byType(SplitDivider), const Offset(120, 0));
      await tester.pump();
      expect(tester.getSize(panes.first).width, closeTo(w0 + 120, 2));
      await tester.drag(find.byType(SplitDivider), const Offset(-3000, 0));
      await tester.pump();
      expect(tester.getSize(panes.first).width, closeTo(240, 2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('위아래 경계선 드래그: 칸은 탭 줄 + 최소 높이 아래로 줄지 않는다', (tester) async {
      await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      await moveToSplit(tester, 'obsb2222', ko.splitDown);
      await tester.drag(find.byType(SplitDivider), const Offset(0, -3000));
      await tester.pump();
      expect(tester.getSize(panes.first).height, closeTo(paneMinHeight + 36, 2));
      await tester.drag(find.byType(SplitDivider), const Offset(0, 3000));
      await tester.pump();
      expect(tester.getSize(panes.last).height, closeTo(paneMinHeight + 36, 2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('칸 많은 배치를 아주 작은 창에서 열어도 오류가 없다', (tester) async {
      final keys = ['obsa1111', 'obsb2222', 'obsc3333', 'obsd4444', 'obse5555', 'obsf6666'];
      final c = await pumpApp(tester, size: const Size(2600, 1600), sessions: [for (final k in keys) session(k)]);
      await open(tester, 'obsa1111');
      for (final (i, k) in keys.skip(1).indexed) {
        c.dropTab(c.split!.activeId, c.board.byKey(k)!, i.isEven ? DropEdge.right : DropEdge.bottom);
        await tester.pump();
      }
      expect(panes, findsNWidgets(6));
      // 칸 6개 최소(가로 3칸 × 세로 3칸 정도)보다 작은 창. 앱 전체가 깨지지 않는 크기 안에서 본다.
      for (final size in [const Size(900, 560), const Size(640, 400)]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$size');
      }
    });

    testWidgets('경계선에 마우스를 올려도 오류가 없다', (tester) async {
      await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      await moveToSplit(tester, 'obsb2222', ko.splitRight);
      final divider = find.byType(SplitDivider);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(divider));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(tester.takeException(), isNull);
      final target = tester.widget<AnimatedContainer>(find.descendant(of: divider, matching: find.byType(AnimatedContainer)));
      expect(target.constraints!.maxHeight.isFinite, isTrue);
      expect(target.constraints!.maxWidth.isFinite, isTrue);
    });

    testWidgets('분할 전부터 있던 권한 요청 [허용]: 누르기 전 0건, 누르면 그 세션으로 1건', (tester) async {
      final c = await pumpApp(tester, sessions: [
        session('obsa1111'),
        session('obsp2222', status: Status.needsPermission, pending: answerable),
      ]);
      await open(tester, 'obsa1111');
      await moveToSplit(tester, 'obsp2222', ko.splitRight);
      await tester.pump(const Duration(seconds: 1));
      expect(c.answers, isEmpty, reason: '자동으로 허용하지 않는다');
      await tester.tap(find.descendant(of: find.byKey(const ValueKey('approval-popup')), matching: find.text('Alt+1  ${ko.permAllow}')));
      await tester.pump();
      expect(c.answers, [('obsp2222', Decision.allow, null)]);
    });

    testWidgets('owned 세션은 id 교체 틈에 탭을 빼지 않고, 1.5초 넘게 없으면 뺀다', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [session('obsa1111'), owned('tagc3333')]);
      connectFakeSocket(c);
      await open(tester, 'obsa1111');
      await moveToSplit(tester, 'tagc3333', ko.splitRight);
      final paneC = find.byWidgetPredicate((w) => w is TerminalPane && w.tag == 'tagc3333');
      final term = tester.state(paneC);

      c.debugApplyLive(const SessionRemoved('tagc3333'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(panes, findsNWidgets(2), reason: '틈에는 닫지 않는다');
      c.debugApplyLive(SessionUpserted(session('claude-99999', tag: 'tagc3333', status: Status.idle)));
      await tester.pump(const Duration(seconds: 2));
      expect(panes, findsNWidgets(2));
      expect(tester.state(paneC), same(term), reason: '같은 tag라 터미널이 이어진다');

      c.debugApplyLive(const SessionRemoved('claude-99999'));
      await tester.pump(const Duration(milliseconds: 1000));
      expect(panes, findsNWidgets(2));
      await tester.pump(const Duration(milliseconds: 600));
      expect(panes, findsOneWidget);
      expect(c.focused?.key, 'obsa1111');
    });

    testWidgets('보드("전체 세션")로 나갔다 다시 열어도 나눈 배치 그대로', (tester) async {
      await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      await moveToSplit(tester, 'obsb2222', ko.splitRight);
      await tester.tap(find.byKey(const ValueKey('project-all')));
      await tester.pump();
      expect(panes, findsNothing);
      await open(tester, 'obsa1111');
      expect(panes, findsNWidgets(2));
    });

    testWidgets('대시보드에 갔다가 돌아가기 칩을 누르면 나눠 둔 칸과 터미널 그대로', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111'), session('obsb2222')]);
      final sent = connectFakeSocket(c);
      await open(tester, 'taga1111');
      await moveToSplit(tester, 'obsb2222', ko.splitRight);
      await tester.tap(tabOf('taga1111'));
      await tester.pump();
      await tester.pump();

      c.setView(AppView.dashboard);
      await tester.pump();
      expect(panes, findsNothing);
      await tester.tap(find.byKey(const ValueKey('resume-chip')));
      await tester.pump();
      await tester.pump();
      expect(paneWidgets(tester).map((p) => p.sessionKey), ['taga1111', 'obsb2222']);
      expect(paneWidgets(tester)[0].active, isTrue);
      await typeKey(tester, LogicalKeyboardKey.keyQ, 'q');
      await tester.pump();
      expect(inputs(sent, 'taga1111'), ['q'], reason: '돌아오면 활성 칸 터미널이 다시 키를 받는다');
    });

    testWidgets('알림 클릭(openSession): 칸에 있으면 그 칸 활성. 다른 프로젝트면 그 프로젝트 배치로, 돌아오면 나눈 그대로', (tester) async {
      final c = await pumpApp(tester, sessions: [
        session('obsa1111'),
        session('obsb2222'),
        session('webc3333', project: 'p2', workspace: r'C:\git\web'),
      ]);
      await open(tester, 'obsa1111');
      await moveToSplit(tester, 'obsb2222', ko.splitRight);
      c.openSession(c.board.byKey('obsa1111')!);
      await tester.pump();
      expect(paneWidgets(tester)[0].active, isTrue);

      c.openSession(c.board.byKey('webc3333')!);
      await tester.pump();
      await tester.pump();
      expect(paneWidgets(tester).map((p) => p.sessionKey), ['webc3333'], reason: '분할은 프로젝트마다');
      expect(tabOf('obsa1111'), findsNothing);

      c.openSession(c.board.byKey('obsb2222')!);
      await tester.pump();
      await tester.pump();
      expect(paneWidgets(tester).map((p) => p.sessionKey), ['obsa1111', 'obsb2222']);
      expect(paneWidgets(tester)[1].active, isTrue);
    });

    testWidgets('칸 [+]: 다른 칸이 활성이어도 그 칸에 새 세션, 키는 그 칸 터미널로', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111'), owned('tagb2222')]);
      final sent = connectFakeSocket(c);
      c.onCreate = (req) => owned('tagn9999');
      await open(tester, 'taga1111');
      await moveToSplit(tester, 'tagb2222', ko.splitRight);
      final left = paneWidgets(tester)[0].paneId;
      await tester.tap(find.byKey(ValueKey('pane-new-$left')));
      await tester.pump();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('new-agent-menu-claude')));
      await tester.pump();
      await tester.pump();
      final (req, pane) = c.creates.single;
      expect((req.projectId, req.location, req.prompt), ('p1', LaunchLocation.mainFolder, null));
      expect(pane, left);
      expect(tabsIn(tester, 0), ['taga1111', 'tagn9999']);
      expect(paneWidgets(tester)[0].active, isTrue);
      expect(c.focused?.key, 'tagn9999');
      await typeKey(tester, LogicalKeyboardKey.keyZ, 'z');
      await tester.pump();
      expect(inputs(sent, 'tagn9999'), ['z']);
    });

    testWidgets('라이트 테마, 좁은 창, 4칸에서도 넘치지 않는다', (tester) async {
      windows();
      final theme = ThemeController(SettingsStore(null));
      await theme.setChoice(ThemeChoice.light);
      final c = await pumpApp(tester, theme: theme, size: const Size(2000, 1200), sessions: [
        owned('taga1111', status: Status.needsPermission),
        session('obsb2222', status: Status.needsPermission, pending: answerable),
        owned('tagc3333', status: Status.stopped),
        session('obsd4444', status: Status.needsInput, pending: InputPending('긴 질문 ' * 30)),
      ]);
      connectFakeSocket(c);
      await open(tester, 'taga1111');
      await moveToSplit(tester, 'obsb2222', ko.splitRight);
      await moveToSplit(tester, 'tagc3333', ko.splitDown);
      await moveToSplit(tester, 'obsd4444', ko.splitDown);
      expect(panes, findsNWidgets(4));
      tester.view.physicalSize = const Size(900, 600);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(c.answers, isEmpty);
    });
  });

  group('탭 닫기', () {
    Finder closeOf(String key) => find.byKey(ValueKey('focus-tab-close-$key'));

    Future<void> middleClick(WidgetTester tester, String key) async {
      await tester.tap(tabOf(key), buttons: kMiddleMouseButton, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
    }

    testWidgets('활성 탭에만 ×가 보이고 툴팁이 종류를 말한다', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111'), owned('tagd4444', status: Status.ended)]);
      connectFakeSocket(c);
      await open(tester, 'taga1111');
      expect(closeOf('taga1111'), findsOneWidget);
      expect(closeOf('tagd4444'), findsNothing);
      expect(find.byTooltip(ko.sessionStop), findsOneWidget);
      c.openSession(c.board.byKey('tagd4444')!);
      await tester.pump();
      expect(find.byTooltip(ko.tabCloseDismiss), findsOneWidget);
    });

    testWidgets('상태·선택이 바뀌어도 탭 폭이 그대로다 (orca·herdr: 상태는 아이콘만)', (tester) async {
      windows();
      final a = owned('taga1111');
      final b = owned('tagb2222');
      final c = await pumpApp(tester, sessions: [a, b]);
      connectFakeSocket(c);
      await open(tester, b.key);
      await open(tester, a.key);
      final width = tester.getSize(tabOf(b.key)).width;
      for (final status in [Status.needsPermission, Status.needsInput, Status.idle]) {
        c.board.replace(projects, [a, owned(b.key, status: status)]);
        c.debugSet(status: ConnectionStatus.open);
        await tester.pump();
        expect(tester.getSize(tabOf(b.key)).width, width, reason: '$status');
        expect(find.descendant(of: tabOf(b.key), matching: find.text(ko.status(status))), findsNothing);
      }
      await open(tester, b.key);
      expect(tester.getSize(tabOf(b.key)).width, width, reason: '고른 탭도 같은 폭');
    });

    testWidgets('마우스를 올린 탭에도 ×가 보인다', (tester) async {
      await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(tabOf('obsb2222')));
      await tester.pump();
      expect(closeOf('obsb2222'), findsOneWidget);
    });

    Future<void> confirmStop(WidgetTester tester, {bool dontAsk = false}) async {
      expect(find.text(ko.stopConfirmButton), findsOneWidget, reason: '확인창');
      if (dontAsk) await tester.tap(find.byKey(const ValueKey('stop-dont-ask')));
      await tester.pump();
      await tester.tap(find.text(ko.stopConfirmButton));
      await tester.pumpAndSettle();
    }

    testWidgets('owned 살아 있음: × → 확인창, [중지]를 눌러야 중지 1건 (orca처럼)', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111'), session('obsb2222')]);
      connectFakeSocket(c);
      await open(tester, 'taga1111');
      await tester.tap(closeOf('taga1111'));
      await tester.pumpAndSettle();
      expect(c.stops, isEmpty, reason: '묻기 전에는 중지하지 않는다');
      await tester.tap(find.text(ko.permCancel));
      await tester.pumpAndSettle();
      expect(c.stops, isEmpty);
      expect(tabOf('taga1111'), findsOneWidget, reason: '취소하면 탭이 그대로');

      await tester.tap(closeOf('taga1111'));
      await tester.pumpAndSettle();
      await confirmStop(tester);
      expect(c.stops, ['taga1111']);
      expect(c.answers, isEmpty);
    });

    testWidgets('다시 묻지 않기: 저장하고 다음부터 확인창 없이 바로 중지', (tester) async {
      windows();
      final theme = ThemeController(SettingsStore(null));
      final c = await pumpApp(tester, theme: theme, sessions: [owned('taga1111'), owned('tagb2222')]);
      connectFakeSocket(c);
      await open(tester, 'taga1111');
      await tester.tap(closeOf('taga1111'));
      await tester.pumpAndSettle();
      await confirmStop(tester, dontAsk: true);
      expect(c.stops, ['taga1111']);
      expect(theme.confirmTabStop, isFalse);

      await open(tester, 'tagb2222');
      await tester.tap(closeOf('tagb2222'));
      await tester.pumpAndSettle();
      expect(find.text(ko.stopConfirmButton), findsNothing);
      expect(c.stops, ['taga1111', 'tagb2222']);
    });

    testWidgets('중지가 실패하면 탭은 남는다', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111'), session('obsb2222')]);
      connectFakeSocket(c);
      c.stopOk = false;
      await open(tester, 'taga1111');
      await tester.tap(closeOf('taga1111'));
      await tester.pumpAndSettle();
      await confirmStop(tester);
      expect(c.stops, ['taga1111']);
      expect(tabOf('taga1111'), findsOneWidget);
    });

    testWidgets('가운데 버튼 = ×: owned면 확인 뒤 중지', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [session('obsa1111'), owned('tagb2222')]);
      connectFakeSocket(c);
      await open(tester, 'obsa1111');
      await middleClick(tester, 'tagb2222');
      await confirmStop(tester);
      expect(c.stops, ['tagb2222']);
      expect(c.focused?.key, 'obsa1111', reason: '지금 탭이 아니면 지금 세션은 그대로');
    });

    testWidgets('끝난 세션: 확인 없이 보드에서 지운다', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222', status: Status.ended)]);
      await open(tester, 'obsb2222');
      await tester.tap(closeOf('obsb2222'));
      await tester.pumpAndSettle();
      expect(c.dismissals, ['obsb2222']);
      expect(c.stops, isEmpty);
      expect(c.focused?.key, 'obsa1111');
    });

    testWidgets('마지막 탭을 닫으면 보드로 돌아간다', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111'), session('webb2222', project: 'p2', workspace: r'C:\git\web')]);
      await open(tester, 'obsa1111');
      await tester.tap(closeOf('obsa1111'));
      await tester.pumpAndSettle();
      await confirmStop(tester);
      expect(c.focused, isNull);
      expect(find.byKey(const ValueKey('card-obsa1111')), findsOneWidget);
    });

    testWidgets('분할 중 칸의 마지막 탭을 닫으면 그 칸이 닫힌다', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      await moveToSplit(tester, 'obsb2222', ko.splitRight);
      await tester.tap(closeOf('obsb2222'));
      await tester.pumpAndSettle();
      await confirmStop(tester);
      expect(panes, findsOneWidget);
      expect(c.focused?.key, 'obsa1111');
    });
  });

  group('탭 끌어다 놓기', () {
    /// [key] 탭을 [at] 지점까지 끌고 놓는다. 놓기 전 자리 표시가 보였는지 돌려준다.
    Future<bool> dragTo(WidgetTester tester, String key, Offset Function(Rect pane) at, {int paneIndex = 0}) async {
      final pane = tester.getRect(panes.at(paneIndex));
      final from = tester.getCenter(tabOf(key));
      final g = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
      await tester.pump();
      final to = at(pane);
      for (var i = 1; i <= 5; i++) {
        await g.moveTo(Offset.lerp(from, to, i / 5)!);
        await tester.pump();
      }
      final hinted = find.byKey(const ValueKey('pane-drop-hint')).evaluate().isNotEmpty;
      await g.up();
      await tester.pump();
      await tester.pump();
      return hinted;
    }

    Offset frac(Rect r, double fx, double fy) => Offset(r.left + r.width * fx, r.top + r.height * fy);

    testWidgets('칸 오른쪽 가장자리에 놓으면 오른쪽으로 나뉘고 그 세션이 새 칸', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      expect(await dragTo(tester, 'obsb2222', (r) => frac(r, 0.95, 0.5)), isTrue);
      expect(paneWidgets(tester).map((w) => w.sessionKey), ['obsa1111', 'obsb2222']);
      expect(c.focused?.key, 'obsb2222');
      expect(find.byKey(const ValueKey('pane-drop-hint')), findsNothing);
    });

    testWidgets('다른 칸 가운데에 놓으면 그 칸 탭 줄 끝으로 옮긴다. 빈 칸은 닫힌다', (tester) async {
      await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222'), session('obsc3333')]);
      await open(tester, 'obsa1111');
      await moveToSplit(tester, 'obsc3333', ko.splitRight);
      // [a, b] | [c]. c를 왼쪽 칸 가운데로 → 오른쪽 칸이 비어 닫힌다.
      await dragTo(tester, 'obsc3333', (r) => frac(r, 0.5, 0.6));
      expect(panes, findsOneWidget);
      expect(tabsIn(tester, 0).last, 'obsc3333');
    });

    testWidgets('다른 칸 탭 줄 위에 놓으면 그 자리에 끼운다', (tester) async {
      await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222'), session('obsc3333')]);
      await open(tester, 'obsa1111');
      await moveToSplit(tester, 'obsc3333', ko.splitRight);
      final target = tester.getRect(tabOf('obsc3333'));
      await dragTo(tester, 'obsb2222', (_) => Offset(target.left + 4, target.center.dy), paneIndex: 1);
      expect(tabsIn(tester, 1), ['obsb2222', 'obsc3333']);
      expect(tabsIn(tester, 0), ['obsa1111']);
    });

    testWidgets('탭 하나뿐인 칸의 그 탭을 자기 칸 가장자리로 끌면 아무 일도 없다(표시도 없다)', (tester) async {
      await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      await moveToSplit(tester, 'obsb2222', ko.splitRight);
      expect(await dragTo(tester, 'obsb2222', (r) => frac(r, 0.95, 0.5), paneIndex: 1), isFalse);
      expect(panes, findsNWidgets(2));
    });

    testWidgets('조금 흔들린 클릭(3px)은 끌기가 아니라 탭 전환', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      final g = await tester.startGesture(tester.getCenter(tabOf('obsb2222')), kind: PointerDeviceKind.mouse);
      await tester.pump();
      await g.moveBy(const Offset(3, 1));
      await tester.pump();
      await g.up();
      await tester.pump();
      await tester.pump();
      expect(c.focused?.key, 'obsb2222');
    });
  });
}
