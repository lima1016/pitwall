// 크게 보기 이동(같은 프로젝트 탭, Alt+←/→, j/k)과 제자리 분할 (DESIGN.md 8.1).

import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart' show PointerDeviceKind, kMiddleMouseButton, kSecondaryButton;
import 'package:flutter/services.dart' show LogicalKeyboardKey, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/launch_types.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/board_state.dart';
import 'package:pitwall_app/state/split_layout.dart' show SplitBranch;
import 'package:pitwall_app/ui/board_view.dart' show TopBar;
import 'package:pitwall_app/ui/focus_screen.dart';
import 'package:pitwall_app/ui/new_session_dialog.dart';
import 'package:pitwall_app/ui/terminal_pane.dart';
import 'package:xterm2/xterm.dart' show TerminalView;

import '../widget_test.dart' show FakeController, answerable, pumpApp, session;
import 'terminal_typing.dart';

Session owned(String id, {String? project = 'p1', Status status = Status.working}) =>
    session(id, tag: id, project: project, status: status);

/// 보드에서 카드를 눌러 크게 보기를 연다.
Future<void> open(WidgetTester tester, String id) async {
  await tester.tap(find.text('app · ${id.substring(0, 8)}').first);
  await tester.pump();
  await tester.pump();
}

Future<void> altArrow(WidgetTester tester, LogicalKeyboardKey arrow) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyEvent(arrow);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  await tester.pump();
  await tester.pump();
}

Finder get panes => find.byType(SplitPaneView);

List<SplitPaneView> paneWidgets(WidgetTester tester) => tester.widgetList<SplitPaneView>(panes).toList();

/// 크게 보기 탭 (× 버튼 말고 탭 자체).
Finder get anyTab => find.byWidgetPredicate((w) {
  final k = w.key;
  return k is ValueKey<String> && k.value.startsWith('focus-tab-') && !k.value.startsWith('focus-tab-close-');
});

/// 탭을 오른쪽 클릭해 메뉴를 연다 (2026-12-01: 나누기는 탭 메뉴에 있다).
Future<void> tabMenu(WidgetTester tester, [Finder? tab]) async {
  await tester.tap(tab ?? anyTab.first, buttons: kSecondaryButton);
  await tester.pump();
  await tester.pump();
}

/// 메뉴 항목 동작은 메뉴가 닫힌 다음 프레임에 불린다.
Future<void> menuTap(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await tester.pump();
  await tester.pump();
}

Future<void> splitRight(WidgetTester tester) async {
  await tabMenu(tester);
  await menuTap(tester, ko.splitRight);
}

Future<void> splitDown(WidgetTester tester) async {
  await tabMenu(tester);
  await menuTap(tester, ko.splitDown);
}

/// 크게 보기 단축키: Ctrl(+Shift)+\.
Future<void> splitKey(WidgetTester tester, {bool down = false}) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (down) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.backslash, platform: 'windows');
  if (down) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
  await tester.pump();
}

/// 고르기 칸에서 세션을 고른다.
Future<void> pick(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(ValueKey('pick-$key')));
  await tester.pump();
  await tester.pump();
}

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

void windows() {
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
}

void main() {
  group('같은 프로젝트 탭', () {
    testWidgets('지금 세션과 같은 프로젝트 세션만. 프로젝트 이름·위 머리줄은 없다. 누르면 바뀐다', (tester) async {
      final c = await pumpApp(tester, sessions: [
        session('obsa1111'),
        session('obsb2222'),
        session('webc3333', project: 'p2', workspace: r'C:\git\web'),
      ]);
      await open(tester, 'obsa1111');
      expect(find.byKey(const ValueKey('focus-project-label')), findsNothing, reason: '사이드바와 겹친다');
      expect(find.byType(TopBar), findsNothing, reason: '터미널을 크게 쓴다 (돌아가기는 사이드바 "전체 세션")');
      expect(find.byKey(const ValueKey('focus-tab-obsa1111')), findsOneWidget);
      expect(find.byKey(const ValueKey('focus-tab-obsb2222')), findsOneWidget);
      expect(find.byKey(const ValueKey('focus-tab-webc3333')), findsNothing, reason: '다른 프로젝트는 빠진다');

      await tester.tap(find.byKey(const ValueKey('focus-tab-obsb2222')));
      await tester.pump();
      expect(c.focused?.key, 'obsb2222');
    });

    testWidgets('미분류는 미분류끼리. 시작할 프로젝트가 없으니 [+]도 없다', (tester) async {
      await pumpApp(tester, sessions: [session('una11111', project: null), session('unb22222', project: null), session('obsa1111')]);
      await open(tester, 'una11111');
      expect(find.byKey(const ValueKey('focus-tab-unb22222')), findsOneWidget);
      expect(find.byKey(const ValueKey('focus-tab-obsa1111')), findsNothing);
      expect(find.byKey(const ValueKey('focus-tab-new')), findsNothing);
    });

    testWidgets('탭 끝 [+]: 지금 프로젝트 메인 폴더로 바로 시작(첫 지시 없음, 사이드바 [▶]와 같은 결)', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111'), session('webc3333', project: 'p2', workspace: r'C:\git\web')]);
      c.onCreate = (req) => session('newx0000');
      await open(tester, 'obsa1111');
      final plus = find.byKey(const ValueKey('focus-tab-new'));
      expect(plus, findsOneWidget);
      expect(tester.getTopLeft(plus).dx, greaterThan(tester.getTopLeft(find.byKey(const ValueKey('focus-tab-obsa1111'))).dx));
      await tester.tap(plus);
      await tester.pump();
      await tester.pump();
      expect(c.creates, [(const CreateSessionRequest(projectId: 'p1', location: LaunchLocation.mainFolder), null)]);
    });
  });

  group('단축키', () {
    testWidgets('Alt+→ / Alt+←: 같은 프로젝트 다음/이전 (끝에서 돌아감)', (tester) async {
      final c = await pumpApp(tester, sessions: [
        session('obsa1111'),
        session('webx9999', project: 'p2', workspace: r'C:\git\web'),
        session('obsb2222'),
      ]);
      await open(tester, 'obsa1111');
      await altArrow(tester, LogicalKeyboardKey.arrowRight);
      expect(c.focused?.key, 'obsb2222', reason: '다른 프로젝트(webx)는 건너뛴다');
      await altArrow(tester, LogicalKeyboardKey.arrowRight);
      expect(c.focused?.key, 'obsa1111');
      await altArrow(tester, LogicalKeyboardKey.arrowLeft);
      expect(c.focused?.key, 'obsb2222');
    });

    testWidgets('j / k: 대기 세션 사이 이동 (다른 프로젝트 포함). 두벌식 ㅓ도 같다', (tester) async {
      final c = await pumpApp(tester, sessions: [
        session('obsa1111'),
        session('obsb2222', status: Status.needsInput, pending: const InputPending('?')),
        session('webc3333', project: 'p2', workspace: r'C:\git\web', status: Status.needsPermission, pending: answerable),
      ]);
      await open(tester, 'obsa1111');
      await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
      await tester.pump();
      expect(c.focused?.key, 'obsb2222');
      await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
      await tester.pump();
      expect(c.focused?.key, 'webc3333');
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.pump();
      expect(c.focused?.key, 'obsb2222');
      expect(c.answers, isEmpty, reason: '이동만 한다. 권한 응답은 보내지 않는다');
    });

    testWidgets('터미널에 포커스가 있으면 Alt+→와 j는 터미널로 간다 (세션이 바뀌지 않는다)', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111'), session('obsb2222')]);
      final sent = connectFakeSocket(c);
      await open(tester, 'taga1111');
      expect(tester.testTextInput.hasAnyClients, isTrue, reason: '터미널이 포커스를 잡는다');
      await altArrow(tester, LogicalKeyboardKey.arrowRight);
      expect(c.focused?.key, 'taga1111');
      await typeKey(tester, LogicalKeyboardKey.keyJ, 'j');
      await tester.pump();
      expect(c.focused?.key, 'taga1111');
      expect(inputs(sent, 'taga1111'), contains('j'), reason: 'j는 터미널 입력');
    });

    testWidgets('입력칸(거부 사유)에 포커스가 있으면 j를 가로채지 않는다', (tester) async {
      final c = await pumpApp(tester, sessions: [
        session('obsa1111', status: Status.needsPermission, pending: answerable),
        session('obsb2222', status: Status.needsInput, pending: const InputPending('?')),
      ]);
      await open(tester, 'obsa1111');
      await tester.tap(find.text(ko.permDeny));
      await tester.pump();
      await tester.showKeyboard(find.byType(TextField));
      await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
      await tester.pump();
      expect(c.focused?.key, 'obsa1111');
    });
  });

  group('제자리 분할', () {
    testWidgets('[오른쪽으로 나누기]: 그 자리에서 두 칸, 기존 터미널은 그대로, 새 칸은 같은 프로젝트 고르기', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [
        owned('taga1111'),
        session('obsb2222'),
        owned('tagc3333'),
        session('webd4444', project: 'p2', workspace: r'C:\git\web'),
      ]);
      connectFakeSocket(c);
      await open(tester, 'taga1111');
      expect(panes, findsOneWidget);
      final before = tester.state(find.byType(TerminalPane));

      await splitRight(tester);
      expect(panes, findsNWidgets(2));
      expect(tester.state(find.byType(TerminalPane)), same(before), reason: '기존 칸 터미널을 새로 만들지 않는다');
      expect(c.focused?.key, 'taga1111');
      final ws = paneWidgets(tester);
      expect(ws[1].active, isTrue, reason: '새 칸이 활성');
      expect(find.text(ko.panePickTitle), findsWidgets);
      expect(find.byKey(const ValueKey('pick-obsb2222')), findsOneWidget);
      expect(find.byKey(const ValueKey('pick-tagc3333')), findsOneWidget);
      expect(find.byKey(const ValueKey('pick-webd4444')), findsNothing, reason: '다른 프로젝트는 고르지 않는다');
      expect(find.text(ko.paneAlreadyOpen), findsOneWidget, reason: '이미 열린 taga는 막는다');
      expect(tester.testTextInput.hasAnyClients, isFalse, reason: '고르기 칸이 활성이면 키가 터미널로 가지 않는다');

      await pick(tester, 'tagc3333');
      expect(find.byType(TerminalView), findsNWidgets(2));
      expect(c.focused?.key, 'tagc3333', reason: '활성 칸 세션이 지금 세션');
      expect(tester.takeException(), isNull);
    });

    testWidgets('키 입력은 활성 칸 터미널로만. 다른 칸을 누르면 그 칸이 활성', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111'), owned('tagc3333')]);
      final sent = connectFakeSocket(c);
      await open(tester, 'taga1111');
      await splitRight(tester);
      await pick(tester, 'tagc3333');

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
      expect(inputs(sent, 'tagc3333'), ['h']);
    });

    testWidgets('칸 머리줄을 눌러 활성을 바꾸면 그 칸 터미널이 포커스를 잡는다', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111'), owned('tagc3333')]);
      final sent = connectFakeSocket(c);
      await open(tester, 'taga1111');
      await splitRight(tester);
      await pick(tester, 'tagc3333');
      await tester.tap(find.byKey(const ValueKey('pane-title-taga1111')));
      await tester.pump();
      await tester.pump();
      expect(paneWidgets(tester)[0].active, isTrue);
      await typeKey(tester, LogicalKeyboardKey.keyX, 'x');
      await tester.pump();
      expect(inputs(sent, 'taga1111'), ['x']);
      expect(inputs(sent, 'tagc3333'), isEmpty);
    });

    testWidgets('최대 4칸: 다 차면 메뉴의 나누기 두 항목이 막히고 이유를 한 줄로. 단축키도 아무 일 없다', (tester) async {
      await pumpApp(tester, sessions: [session('obsa1111')]);
      await open(tester, 'obsa1111');
      await splitRight(tester);
      await splitRight(tester);
      await splitDown(tester);
      expect(panes, findsNWidgets(4));

      await tabMenu(tester);
      expect(find.text(ko.splitMax), findsOneWidget);
      for (final label in [ko.splitRight, ko.splitDown]) {
        final item = tester.widget<MenuItemButton>(find.ancestor(of: find.text(label), matching: find.byType(MenuItemButton)));
        expect(item.onPressed, isNull, reason: label);
      }
      await menuTap(tester, ko.splitRight);
      expect(panes, findsNWidgets(4));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await splitKey(tester);
      expect(panes, findsNWidgets(4));
      expect(tester.takeException(), isNull);
    });

    // 2026-12-01 (DESIGN.md 13장): 탭 줄에는 아이콘을 두지 않고 나누기는 탭 오른쪽 클릭 메뉴와 단축키로.
    testWidgets('탭 줄에는 나누기 아이콘이 없다. 탭 오른쪽 클릭 메뉴: 나누기 둘(단축키 표기), 경로 복사, 그 탭 닫기', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111')]);
      connectFakeSocket(c);
      await open(tester, 'taga1111');
      expect(find.byIcon(Icons.vertical_split_outlined), findsNothing);
      expect(find.byIcon(Icons.horizontal_split_outlined), findsNothing);
      expect(find.byTooltip(ko.splitRight), findsNothing);

      await tabMenu(tester, find.byKey(const ValueKey('focus-tab-taga1111')));
      expect(find.text(ko.splitRight), findsOneWidget);
      expect(find.text(ko.splitDown), findsOneWidget);
      expect(find.text(ko.tabCopyPath), findsOneWidget);
      expect(find.text(ko.sessionStop), findsOneWidget, reason: '살아 있는 owned 탭의 닫기는 × 툴팁과 같은 "세션 중지"');
      final right = tester.widget<MenuItemButton>(find.ancestor(of: find.text(ko.splitRight), matching: find.byType(MenuItemButton)));
      expect(right.shortcut, const SingleActivator(LogicalKeyboardKey.backslash, control: true));
      final down = tester.widget<MenuItemButton>(find.ancestor(of: find.text(ko.splitDown), matching: find.byType(MenuItemButton)));
      expect(down.shortcut, const SingleActivator(LogicalKeyboardKey.backslash, control: true, shift: true));

      await menuTap(tester, ko.splitDown);
      expect(panes, findsNWidgets(2));
      expect((c.split!.root as SplitBranch).axis, Axis.vertical);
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

    testWidgets('Ctrl+\\ / Ctrl+Shift+\\: 터미널에 포커스가 있어도 나눈다. 터미널로는 아무것도 보내지 않는다', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111')]);
      final sent = connectFakeSocket(c);
      await open(tester, 'taga1111');
      expect(tester.testTextInput.hasAnyClients, isTrue, reason: '터미널이 포커스를 잡고 있다');

      await splitKey(tester);
      expect(panes, findsNWidgets(2));
      expect((c.split!.root as SplitBranch).axis, Axis.horizontal);
      expect(inputs(sent, 'taga1111'), isEmpty, reason: 'Ctrl+\\ (0x1C)를 claude로 보내지 않는다');

      await splitKey(tester, down: true);
      expect(panes, findsNWidgets(3));
      expect(tester.takeException(), isNull);
    });

    testWidgets('새 세션 창이 떠 있으면 Ctrl+\\를 양보한다 (창 안 입력칸으로 간다)', (tester) async {
      await pumpApp(tester, sessions: [session('obsa1111')]);
      await open(tester, 'obsa1111');
      await splitRight(tester);
      await tester.tap(find.byKey(const ValueKey('pane-new-worktree')).first);
      await tester.pump();
      await tester.pump();
      expect(find.text(ko.newTitle), findsOneWidget);
      await splitKey(tester);
      expect(panes, findsNWidgets(2));
    });

    testWidgets('[칸 닫기]: 바로 합쳐지고 한 칸이면 머리줄이 사라진다. 세션은 건드리지 않는다', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111'), session('obsb2222')]);
      connectFakeSocket(c);
      await open(tester, 'taga1111');
      final before = tester.state(find.byType(TerminalPane));
      await splitRight(tester);
      await pick(tester, 'obsb2222');
      expect(find.byTooltip(ko.paneClose), findsNWidgets(2));

      await tester.tap(find.byTooltip(ko.paneClose).last);
      await tester.pump();
      await tester.pump();
      expect(panes, findsOneWidget);
      expect(find.byTooltip(ko.paneClose), findsNothing);
      expect(tester.state(find.byType(TerminalPane)), same(before));
      expect(c.focused?.key, 'taga1111');
      expect(c.stops, isEmpty);
      expect(c.dismissals, isEmpty);
      expect(tester.testTextInput.hasAnyClients, isTrue, reason: '남은 칸 터미널이 다시 키를 받는다');
    });

    testWidgets('경계선 드래그로 크기 조절, 최소 폭은 지킨다', (tester) async {
      await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      await splitRight(tester);
      final w0 = tester.getSize(panes.first).width;
      await tester.drag(find.byType(SplitDivider), const Offset(120, 0));
      await tester.pump();
      expect(tester.getSize(panes.first).width, closeTo(w0 + 120, 2));
      await tester.drag(find.byType(SplitDivider), const Offset(-3000, 0));
      await tester.pump();
      expect(tester.getSize(panes.first).width, closeTo(240, 2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('경계선에 마우스를 올리면 오류 없이 칸 길이만큼 강조된다', (tester) async {
      await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      await splitRight(tester);
      final divider = find.byType(SplitDivider);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(divider));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(tester.takeException(), isNull);
      final bar = tester.getSize(find.descendant(of: divider, matching: find.byType(AnimatedContainer)));
      // 앱에서는 28 → 무한대 크기 애니메이션이 "Cannot interpolate between finite constraints and unbounded
      // constraints"로 빨간 오류 화면을 띄웠다. 목표 크기는 늘 유한해야 한다.
      final target = tester.widget<AnimatedContainer>(find.descendant(of: divider, matching: find.byType(AnimatedContainer)));
      expect(target.constraints!.maxHeight.isFinite, isTrue);
      expect(target.constraints!.maxWidth.isFinite, isTrue);
      expect(bar.height, closeTo(tester.getSize(divider).height, 1), reason: '강조되면 칸 높이 전체');
      await mouse.moveTo(Offset.zero);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('칸 안 권한 요청 [허용]: 누르기 전 0건, 누르면 그 세션으로 1건', (tester) async {
      final c = await pumpApp(tester, sessions: [
        session('obsa1111'),
        session('obsp2222', status: Status.needsPermission, pending: answerable),
      ]);
      await open(tester, 'obsa1111');
      await splitRight(tester);
      await pick(tester, 'obsp2222');
      await tester.pump(const Duration(seconds: 1));
      expect(c.answers, isEmpty, reason: '자동으로 허용하지 않는다');
      await tester.tap(find.descendant(of: panes.last, matching: find.text(ko.permAllow)));
      await tester.pump();
      expect(c.answers, [('obsp2222', Decision.allow, null)]);
    });

    testWidgets('칸 [세션 중지]는 확인창에서 [중지]를 눌러야 1건', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [session('obsa1111'), owned('tagc3333')]);
      connectFakeSocket(c);
      await open(tester, 'obsa1111');
      await splitRight(tester);
      await pick(tester, 'tagc3333');
      // 칸 머리줄의 [세션 중지](탭 ×도 같은 툴팁이라 칸 안으로 좁힌다).
      await tester.tap(find.descendant(of: panes.last, matching: find.byTooltip(ko.sessionStop)));
      await tester.pumpAndSettle();
      expect(c.stops, isEmpty);
      await tester.tap(find.text(ko.stopConfirmButton));
      await tester.pumpAndSettle();
      expect(c.stops, ['tagc3333']);
    });

    testWidgets('탭을 누르면 활성 칸을 그 세션으로, 이미 칸에 있으면 그 칸을 활성으로', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222'), session('obsc3333')]);
      await open(tester, 'obsa1111');
      await splitRight(tester);
      await tester.tap(find.byKey(const ValueKey('focus-tab-obsc3333')));
      await tester.pump();
      expect(paneWidgets(tester)[1].sessionKey, 'obsc3333');
      expect(c.focused?.key, 'obsc3333');
      await tester.tap(find.byKey(const ValueKey('focus-tab-obsa1111')));
      await tester.pump();
      expect(paneWidgets(tester)[0].active, isTrue);
      expect(paneWidgets(tester)[1].sessionKey, 'obsc3333', reason: '다른 칸은 그대로');
    });

    testWidgets('분할 중에는 Alt+→와 j를 쓰지 않는다', (tester) async {
      final c = await pumpApp(tester, sessions: [
        session('obsa1111'),
        session('obsb2222', status: Status.needsInput, pending: const InputPending('?')),
      ]);
      await open(tester, 'obsa1111');
      await splitRight(tester);
      await pick(tester, 'obsb2222');
      await tester.tap(find.byKey(const ValueKey('pane-title-obsa1111')));
      await tester.pump();
      await altArrow(tester, LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
      await tester.pump();
      expect(c.focused?.key, 'obsa1111');
      expect(paneWidgets(tester).map((p) => p.sessionKey), ['obsa1111', 'obsb2222']);
    });

    testWidgets('세션이 지워지면 그 칸만 닫힌다 (observed는 바로)', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      await splitRight(tester);
      await pick(tester, 'obsb2222');
      c.board.apply(const SessionRemoved('obsb2222'));
      c.debugSet();
      await tester.pump();
      expect(panes, findsOneWidget);
      expect(c.focused?.key, 'obsa1111');
    });

    testWidgets('활성 칸 세션이 지워지면 남은 칸으로 활성이 옮겨 가고 크게 보기는 유지', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      await splitRight(tester);
      await pick(tester, 'obsb2222');
      expect(c.focused?.key, 'obsb2222');
      c.board.apply(const SessionRemoved('obsb2222'));
      c.debugSet();
      await tester.pump();
      expect(panes, findsOneWidget);
      expect(c.focused?.key, 'obsa1111');
    });

    testWidgets('owned 세션은 id 교체 틈에 닫지 않고, 1.5초 넘게 없으면 닫는다', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [session('obsa1111'), owned('tagc3333')]);
      connectFakeSocket(c);
      await open(tester, 'obsa1111');
      await splitRight(tester);
      await pick(tester, 'tagc3333');
      final term = tester.state(find.byType(TerminalPane));

      c.board.apply(const SessionRemoved('tagc3333'));
      c.debugSet();
      await tester.pump(const Duration(milliseconds: 500));
      expect(panes, findsNWidgets(2), reason: '틈에는 닫지 않는다');
      c.board.apply(SessionUpserted(session('claude-99999', tag: 'tagc3333', status: Status.idle)));
      c.debugSet();
      await tester.pump(const Duration(seconds: 2));
      expect(panes, findsNWidgets(2));
      expect(tester.state(find.byType(TerminalPane)), same(term), reason: '같은 tag라 터미널이 이어진다');

      c.board.apply(const SessionRemoved('claude-99999'));
      c.debugSet();
      await tester.pump(const Duration(milliseconds: 1000));
      expect(panes, findsNWidgets(2));
      await tester.pump(const Duration(milliseconds: 600));
      expect(panes, findsOneWidget);
      expect(c.focused?.key, 'obsa1111');
    });

    testWidgets('사이드바 "전체 세션"으로 나가면 분할을 버리고, 다시 열면 한 칸', (tester) async {
      await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      await splitRight(tester);
      await tester.tap(find.byKey(const ValueKey('project-all')));
      await tester.pump();
      expect(panes, findsNothing);
      await open(tester, 'obsa1111');
      expect(panes, findsOneWidget);
    });

    testWidgets('대시보드에 갔다가 돌아가기 칩을 누르면 나눠 둔 칸과 터미널 그대로', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111'), session('obsb2222')]);
      final sent = connectFakeSocket(c);
      await open(tester, 'taga1111');
      await splitRight(tester);
      await pick(tester, 'obsb2222');
      await tester.tap(find.byKey(const ValueKey('pane-title-taga1111')));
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
      expect(c.focused?.key, 'taga1111');
      await typeKey(tester, LogicalKeyboardKey.keyQ, 'q');
      await tester.pump();
      expect(inputs(sent, 'taga1111'), ['q'], reason: '돌아오면 활성 칸 터미널이 다시 키를 받는다');
    });

    testWidgets('분할 중 알림 클릭(openSession): 칸에 있으면 그 칸 활성, 없으면 활성 칸을 바꾸고 분할은 유지', (tester) async {
      final c = await pumpApp(tester, sessions: [
        session('obsa1111'),
        session('obsb2222'),
        session('webc3333', project: 'p2', workspace: r'C:\git\web'),
      ]);
      await open(tester, 'obsa1111');
      await splitRight(tester);
      await pick(tester, 'obsb2222');
      c.setView(AppView.dashboard);
      await tester.pump();

      c.openSession(c.board.byKey('obsa1111')!);
      await tester.pump();
      await tester.pump();
      expect(c.view, AppView.board);
      expect(paneWidgets(tester).map((p) => p.sessionKey), ['obsa1111', 'obsb2222']);
      expect(paneWidgets(tester)[0].active, isTrue);

      c.openSession(c.board.byKey('webc3333')!);
      await tester.pump();
      await tester.pump();
      expect(paneWidgets(tester).map((p) => p.sessionKey), ['webc3333', 'obsb2222']);
      expect(c.focused?.key, 'webc3333');
      expect(find.byKey(const ValueKey('focus-tab-webc3333')), findsOneWidget, reason: '탭 줄은 지금 세션 프로젝트');
    });

    testWidgets('사이드바에서 범위를 고르면 분할을 버린다', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      await splitRight(tester);
      c.setFilter(const AllFilter());
      await tester.pump();
      expect(panes, findsNothing);
      await open(tester, 'obsb2222');
      expect(panes, findsOneWidget);
    });

    group('새 칸에서 새 세션', () {
      testWidgets('[바로 시작]: 메인 폴더 요청, 만든 세션이 그 칸에 열리고 키는 그 칸 터미널로만', (tester) async {
        windows();
        final c = await pumpApp(tester, sessions: [owned('taga1111')]);
        final sent = connectFakeSocket(c);
        c.onCreate = (req) => owned('tagn9999');
        await open(tester, 'taga1111');
        await splitRight(tester);
        final picker = paneWidgets(tester)[1].paneId;
        expect(find.text(ko.paneAlreadyOpen), findsOneWidget, reason: '고를 수 있는 세션이 없어도 새로 시작할 수 있다');

        await tester.tap(find.byKey(const ValueKey('pane-quick-start')));
        await tester.pump();
        await tester.pump();
        final (req, pane) = c.creates.single;
        expect((req.projectId, req.location, req.prompt), ('p1', LaunchLocation.mainFolder, null));
        expect(pane, picker);
        expect(paneWidgets(tester).map((p) => p.sessionKey), ['taga1111', 'tagn9999']);
        expect(paneWidgets(tester)[1].active, isTrue);
        expect(c.focused?.key, 'tagn9999');
        expect(find.byType(TerminalView), findsNWidgets(2));

        await typeKey(tester, LogicalKeyboardKey.keyZ, 'z');
        await tester.pump();
        expect(inputs(sent, 'tagn9999'), ['z']);
        expect(inputs(sent, 'taga1111'), isEmpty);
      });

      testWidgets('[새 worktree로…]: 그 프로젝트 새 세션 창(새 worktree)을 열고, 만든 세션은 그 칸에', (tester) async {
        final c = await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
        c.onCreate = (req) => session('obsn9999');
        await open(tester, 'obsa1111');
        await splitRight(tester);
        final picker = paneWidgets(tester)[1].paneId;

        await tester.tap(find.byKey(const ValueKey('pane-new-worktree')));
        await tester.pumpAndSettle();
        expect(find.byType(NewSessionDialog), findsOneWidget);
        expect(c.creates, isEmpty, reason: '창을 열기만 해서는 보내지 않는다');
        await tester.tap(find.text(ko.newSubmit));
        await tester.pumpAndSettle();
        expect(find.byType(NewSessionDialog), findsNothing);
        final (req, pane) = c.creates.single;
        expect((req.projectId, req.location), ('p1', LaunchLocation.newWorktree));
        expect(req.branch, isNotEmpty);
        expect(pane, picker);
        expect(paneWidgets(tester).map((p) => p.sessionKey), ['obsa1111', 'obsn9999']);
        expect(c.focused?.key, 'obsn9999');
      });

      testWidgets('실패하면 칸 안에 오류, 고르기는 그대로. 다시 누를 수 있다', (tester) async {
        final c = await pumpApp(tester, sessions: [session('obsa1111')]);
        c.onCreate = (req) => null;
        await open(tester, 'obsa1111');
        await splitRight(tester);
        await tester.tap(find.byKey(const ValueKey('pane-quick-start')));
        await tester.pump();
        await tester.pump();
        expect(find.text(ko.newFailed(ko.notConnected)), findsOneWidget);
        expect(paneWidgets(tester)[1].sessionKey, isNull);
        expect(c.focused?.key, 'obsa1111');
        await tester.tap(find.byKey(const ValueKey('pane-quick-start')));
        await tester.pump();
        expect(c.creates, hasLength(2));
      });

      testWidgets('미분류 세션을 나눈 칸에는 새 세션 버튼이 없다 (프로젝트가 없어 시작할 곳이 없다)', (tester) async {
        await pumpApp(tester, sessions: [session('una11111', project: null)]);
        await open(tester, 'una11111');
        await splitRight(tester);
        expect(find.byKey(const ValueKey('pane-quick-start')), findsNothing);
        expect(find.byKey(const ValueKey('pane-new-worktree')), findsNothing);
      });
    });

    testWidgets('라이트 테마, 좁은 창, 4칸에서도 넘치지 않는다', (tester) async {
      windows();
      final theme = ThemeController(SettingsStore(null));
      await theme.setChoice(ThemeChoice.light);
      final c = await pumpApp(tester, theme: theme, sessions: [
        owned('taga1111', status: Status.needsPermission),
        session('obsb2222', status: Status.needsPermission, pending: answerable),
        owned('tagc3333', status: Status.stopped),
        session('obsd4444', status: Status.needsInput, pending: InputPending('긴 질문 ' * 30)),
      ]);
      connectFakeSocket(c);
      await open(tester, 'taga1111');
      await splitRight(tester);
      await pick(tester, 'obsb2222');
      await splitDown(tester);
      await pick(tester, 'tagc3333');
      await splitDown(tester);
      await pick(tester, 'obsd4444');
      expect(panes, findsNWidgets(4));
      tester.view.physicalSize = const Size(900, 600);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(c.answers, isEmpty);
    });
  });

  group('탭 닫기 (#30)', () {
    Finder closeOf(String key) => find.byKey(ValueKey('focus-tab-close-$key'));

    Future<void> middleClick(WidgetTester tester, String key) async {
      await tester.tap(find.byKey(ValueKey('focus-tab-$key')), buttons: kMiddleMouseButton, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
    }

    testWidgets('머리줄에 [세션 중지] 버튼이 없고, 지금 탭에만 ×가 보인다. 툴팁이 종류를 말한다', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111'), session('obsb2222'), owned('tagd4444', status: Status.ended)]);
      connectFakeSocket(c);
      await open(tester, 'taga1111');
      expect(find.text(ko.sessionStop), findsNothing, reason: '머리줄 중지 버튼은 없앴다');
      expect(closeOf('taga1111'), findsOneWidget);
      expect(closeOf('obsb2222'), findsNothing, reason: '마우스를 올리지 않은 다른 탭은 ×를 숨긴다');
      expect(find.byTooltip(ko.sessionStop), findsOneWidget);

      c.openSession(c.board.byKey('obsb2222')!);
      await tester.pump();
      expect(find.byTooltip(ko.tabClose), findsOneWidget);
      c.openSession(c.board.byKey('tagd4444')!);
      await tester.pump();
      expect(find.byTooltip(ko.tabCloseDismiss), findsOneWidget);
    });

    testWidgets('마우스를 올린 탭에도 ×가 보인다', (tester) async {
      await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.byKey(const ValueKey('focus-tab-obsb2222'))));
      await tester.pump();
      expect(closeOf('obsb2222'), findsOneWidget);
    });

    testWidgets('owned 살아 있음: × → 중지 확인창. [취소]면 중지 0건·탭 그대로, [중지]면 1건 후 옆 탭으로', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [owned('taga1111'), session('obsb2222')]);
      connectFakeSocket(c);
      await open(tester, 'taga1111');
      await tester.tap(closeOf('taga1111'));
      await tester.pumpAndSettle();
      expect(find.text(ko.stopConfirm('app · taga1111')), findsOneWidget);
      expect(c.stops, isEmpty, reason: '확인 전에는 중지하지 않는다');
      await tester.tap(find.text(ko.permCancel));
      await tester.pumpAndSettle();
      expect(c.stops, isEmpty);
      expect(c.focused?.key, 'taga1111', reason: '취소하면 탭도 닫지 않는다');

      await tester.tap(closeOf('taga1111'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(ko.stopConfirmButton));
      await tester.pumpAndSettle();
      expect(c.stops, ['taga1111']);
      expect(c.focused?.key, 'obsb2222', reason: '닫은 탭이 지금 탭이면 옆 탭으로');
      expect(c.answers, isEmpty);
      expect(c.dismissals, isEmpty, reason: '지우기는 끝난 상태가 된 뒤 기존 자동 지우기가 한다');
    });

    testWidgets('가운데 버튼 = ×: owned면 같은 확인창을 거친다(확인 없이 중지 0건)', (tester) async {
      windows();
      final c = await pumpApp(tester, sessions: [session('obsa1111'), owned('tagb2222')]);
      connectFakeSocket(c);
      await open(tester, 'obsa1111');
      await middleClick(tester, 'tagb2222');
      expect(find.text(ko.stopConfirm('app · tagb2222')), findsOneWidget);
      expect(c.stops, isEmpty);
      await tester.tap(find.text(ko.permCancel));
      await tester.pumpAndSettle();
      expect(c.stops, isEmpty);
      expect(find.byKey(const ValueKey('focus-tab-tagb2222')), findsOneWidget);

      await middleClick(tester, 'tagb2222');
      await tester.tap(find.text(ko.stopConfirmButton));
      await tester.pumpAndSettle();
      expect(c.stops, ['tagb2222']);
      expect(c.focused?.key, 'obsa1111', reason: '지금 탭이 아니면 지금 세션은 그대로');
      expect(c.answers, isEmpty);
    });

    testWidgets('끝난 세션: 확인 없이 보드에서 지우고 옆 탭으로', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222', status: Status.ended)]);
      await open(tester, 'obsb2222');
      await tester.tap(closeOf('obsb2222'));
      await tester.pumpAndSettle();
      expect(find.text(ko.stopConfirmButton), findsNothing);
      expect(c.dismissals, ['obsb2222']);
      expect(c.stops, isEmpty);
      expect(c.focused?.key, 'obsa1111', reason: '오른쪽 옆이 없으면 왼쪽 옆');
    });

    testWidgets('observed 살아 있음: 탭만 닫는다(중지·지우기 0건). 다시 열면 탭이 돌아온다', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222'), session('obsc3333')]);
      await open(tester, 'obsa1111');
      await middleClick(tester, 'obsb2222');
      expect(find.byKey(const ValueKey('focus-tab-obsb2222')), findsNothing);
      expect(c.focused?.key, 'obsa1111');
      expect(c.stops, isEmpty);
      expect(c.dismissals, isEmpty);
      expect(c.board.byKey('obsb2222'), isNotNull, reason: '보드 카드는 그대로');

      await tester.tap(closeOf('obsa1111'));
      await tester.pumpAndSettle();
      expect(c.focused?.key, 'obsc3333', reason: '오른쪽 옆 탭(닫은 탭은 건너뛴다)');

      c.openSession(c.board.byKey('obsb2222')!);
      await tester.pump();
      expect(find.byKey(const ValueKey('focus-tab-obsb2222')), findsOneWidget);
      expect(c.answers, isEmpty);
    });

    testWidgets('마지막 탭을 닫으면 보드로 돌아간다', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111'), session('webb2222', project: 'p2', workspace: r'C:\git\web')]);
      await open(tester, 'obsa1111');
      await tester.tap(closeOf('obsa1111'));
      await tester.pumpAndSettle();
      expect(c.focused, isNull);
      expect(find.byKey(const ValueKey('card-obsa1111')), findsOneWidget);
    });

    testWidgets('분할 중: 칸에 열린 세션 탭을 닫으면 그 칸만 닫힌다. 칸 머리줄은 그대로', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      await splitRight(tester);
      await pick(tester, 'obsb2222');
      expect(panes, findsNWidgets(2));
      await tester.tap(closeOf('obsb2222'));
      await tester.pumpAndSettle();
      expect(panes, findsOneWidget);
      expect(c.focused?.key, 'obsa1111');
      expect(c.stops, isEmpty);
      expect(c.dismissals, isEmpty);
    });
  });

  group('탭 끌어다 나누기 (2026-12-01)', () {
    const tabB = ValueKey('focus-tab-obsb2222');

    /// b 탭을 칸 안의 (fx, fy) 비율 지점까지 끌고 놓는다. 놓기 전 자리 표시가 보였는지 돌려준다.
    Future<bool> dragTabTo(WidgetTester tester, double fx, double fy) async {
      final pane = tester.getRect(panes.first);
      final g = await tester.startGesture(tester.getCenter(find.byKey(tabB)), kind: PointerDeviceKind.mouse);
      await tester.pump();
      final to = Offset(pane.left + pane.width * fx, pane.top + pane.height * fy);
      for (var i = 1; i <= 5; i++) {
        await g.moveTo(Offset.lerp(tester.getCenter(find.byKey(tabB)), to, i / 5)!);
        await tester.pump();
      }
      final hinted = find.byKey(const ValueKey('pane-drop-hint')).evaluate().isNotEmpty;
      await g.up();
      await tester.pump();
      await tester.pump();
      return hinted;
    }

    testWidgets('칸 오른쪽 가장자리에 놓으면 오른쪽으로 나뉘고 그 세션이 새 칸', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      expect(await dragTabTo(tester, 0.95, 0.5), isTrue, reason: '끄는 동안 놓일 자리를 보인다');
      final ws = paneWidgets(tester);
      expect(ws, hasLength(2));
      expect(ws.map((w) => w.sessionKey), ['obsa1111', 'obsb2222']);
      expect(c.focused?.key, 'obsb2222');
      expect(find.byKey(const ValueKey('pane-drop-hint')), findsNothing, reason: '놓으면 표시가 사라진다');
    });

    testWidgets('가운데에 놓으면 나누지 않고 그 칸을 바꾼다', (tester) async {
      await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      await dragTabTo(tester, 0.5, 0.5);
      final ws = paneWidgets(tester);
      expect(ws, hasLength(1));
      expect(ws.single.sessionKey, 'obsb2222');
    });

    testWidgets('조금 흔들린 클릭(3px)은 끌기가 아니라 탭 전환', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      final g = await tester.startGesture(tester.getCenter(find.byKey(tabB)), kind: PointerDeviceKind.mouse);
      await tester.pump();
      await g.moveBy(const Offset(3, 1));
      await tester.pump();
      await g.up();
      await tester.pump();
      await tester.pump();
      expect(c.focused?.key, 'obsb2222');
    });

    testWidgets('그 칸에 이미 있는 세션을 그 칸 위로 끌면 놓일 자리를 보이지 않는다', (tester) async {
      await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      final pane = tester.getRect(panes.first);
      const tabA = ValueKey('focus-tab-obsa1111');
      final g = await tester.startGesture(tester.getCenter(find.byKey(tabA)), kind: PointerDeviceKind.mouse);
      await tester.pump();
      for (var i = 1; i <= 5; i++) {
        await g.moveTo(Offset.lerp(tester.getCenter(find.byKey(tabA)), Offset(pane.right - 10, pane.center.dy), i / 5)!);
        await tester.pump();
      }
      expect(find.byKey(const ValueKey('pane-drop-hint')), findsNothing);
      await g.up();
      await tester.pump();
      expect(paneWidgets(tester), hasLength(1));
    });

    testWidgets('칸 밖(탭 줄)에 놓으면 그대로', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111'), session('obsb2222')]);
      await open(tester, 'obsa1111');
      final g = await tester.startGesture(tester.getCenter(find.byKey(tabB)), kind: PointerDeviceKind.mouse);
      await tester.pump();
      await g.moveBy(const Offset(60, 0));
      await tester.pump();
      await g.up();
      await tester.pump();
      expect(paneWidgets(tester).single.sessionKey, 'obsa1111');
      expect(c.focused?.key, 'obsa1111');
    });
  });
}
