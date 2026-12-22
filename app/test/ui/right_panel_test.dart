// 크게 보기 오른쪽 worktree 패널.

import 'dart:async';
import 'dart:typed_data' show Uint8List;
import 'dart:io' show Platform;

import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/client.dart' show ApiException;
import 'package:pitwall_app/api/diff_types.dart';
import 'package:pitwall_app/api/file_types.dart';
import 'package:pitwall_app/api/launch_types.dart';
import 'package:pitwall_app/api/project_types.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart' show RightPanelTab;
import 'package:pitwall_app/state/board_state.dart' show ProjectFilter;
import 'package:pitwall_app/theme/tokens.dart' show Palette, PaletteContext;
import 'package:pitwall_app/ui/common.dart' show HoverSurface, PwButton, RunSpinner;
import 'package:pitwall_app/ui/focus_screen.dart' show SplitPaneView;
import 'package:pitwall_app/ui/right_panel.dart' show openInExplorer;

import '../widget_test.dart' show FakeController, pumpApp, session;
import 'focus_split_test.dart' show connectFakeSocket, inputs, open, owned, windows;
import 'language_test.dart' show expectClean;

/// git은 `/`로, 세션 workspace는 `\`로 준다. 경로 비교 키로 맞아야 한다.
GitSummary summary({List<Worktree>? trees}) => GitSummary(
  branch: 'main',
  worktrees:
      trees ??
      const [
        Worktree(path: 'C:/git/app-login', branch: 'feat/login'),
        Worktree(path: 'C:/git/app', branch: 'main'),
        Worktree(path: 'C:/git/bare.git', bare: true),
        Worktree(path: 'C:/git/app-api', branch: 'feat/api'),
        Worktree(path: 'C:/git/app-x', head: 'abc1234def0', detached: true),
      ],
  changedFiles: 0,
  recentCommits: const [],
);

/// pitwall이 띄운(owned) 세션을 worktree에서. 메인 폴더 카드는 없으므로 세션 줄은 worktree 카드에서 본다.
Session ownedIn(String id, String workspace) => session(id, tag: id, workspace: workspace);

/// 뒤로 한 칸(Shift+Tab).
Future<void> shiftTab(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.tab);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.pump();
}

Finder get panel => find.byKey(const ValueKey('right-panel'));
Finder get rail => find.byKey(const ValueKey('right-panel-rail'));

/// 오른쪽 줄의 화살표: 접혀 있으면 [<](펴기), 겹쳐 펴져 있으면 [>](접기).
void expectRailArrow(WidgetTester tester, IconData icon) {
  expect(find.descendant(of: rail, matching: find.byIcon(icon)), findsOneWidget);
}
Finder card(String path) => find.byKey(ValueKey('wt-${pathKey(path)}'));

/// worktree 카드의 머리 줄(이름·버튼). 줄 끝 버튼은 여기에 올렸을 때만 보인다.
Finder head(String path) => find.byKey(ValueKey('wt-head-${pathKey(path)}'));
Finder startIn(String path) => find.byKey(ValueKey('wt-start-${pathKey(path)}'));

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

Future<FakeController> pumpWithGit(
  WidgetTester tester, {
  required List<Session> sessions,
  GitSummary? git,
  Size size = const Size(1400, 900),
  ThemeController? theme,
  RightPanelTab tab = RightPanelTab.worktrees,
  List<String> files = const ['README.md', 'src/main.rs', 'src/ui/view.dart', 'docs/my notes.md'],
  bool truncated = false,
  List<String>? changed,
  bool keepBoardGit = false,
}) async {
  final c = await pumpApp(
    tester,
    sessions: sessions,
    size: size,
    theme: theme,
    setup: (c) {
      c.onGit = (_) async => git ?? summary();
      c.onFiles = (_, root) async => FileListing(root: root, files: files, truncated: truncated, changed: changed);
      c.setRightPanelTab(tab);
    },
  );
  // 보드의 worktree 패널이 띄우자마자 읽은 것은 지운다(크게 보기 패널만 세는 테스트). 보드 패널 테스트는 남긴다.
  await settle(tester);
  if (!keepBoardGit) c.gitCalls.clear();
  return c;
}

Finder row(String path) => find.byKey(ValueKey('file-$path'));

TestGesture? _mouse;

/// 마우스를 그 줄 위에 올린다 (줄 끝 아이콘은 올렸을 때만 보인다). 테스트 하나에 마우스 하나를 쓴다.
Future<void> hover(WidgetTester tester, Finder f) async {
  var g = _mouse;
  if (g == null) {
    g = _mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await g.addPointer(location: Offset.zero);
    addTearDown(() async {
      await _mouse?.removePointer();
      _mouse = null;
    });
  }
  await g.moveTo(tester.getCenter(f));
  await tester.pump();
}

Finder mentionIn(Finder f) => find.descendant(of: f, matching: find.byIcon(Icons.alternate_email));

void main() {
  for (final choice in [ThemeChoice.light, ThemeChoice.dark]) {
    testWidgets('그랑프리 ${choice.name}에서 보드 오른쪽 패널 끝까지 바탕과 구분선을 유지한다', (tester) async {
      final theme = ThemeController(SettingsStore(null));
      await theme.setPalette(PaletteChoice.grandPrix);
      await theme.setChoice(choice);
      await pumpApp(tester, size: const Size(1400, 900), theme: theme, sessions: [session('work1111')]);
      await tester.pumpAndSettle();
      final p = tester.element(panel).pal;
      final box = tester.widget<Container>(panel).decoration! as BoxDecoration;
      expect(box.color, p.panelFill);
      expect(box.border, Border(left: BorderSide(color: p.line)));
      expect(tester.getBottomRight(panel).dy, 900);
    });
  }

  group('worktree 패널', () {
    testWidgets('숨은 탭은 TickerMode가 꺼져 있다 (안 보이는 탭의 고리·타이머가 창을 다시 그리지 않게)', (tester) async {
      await pumpWithGit(tester, sessions: [session('obsa1111')]);
      await open(tester, 'obsa1111');
      await settle(tester);
      bool ticking(int i) => tester.widget<TickerMode>(find.byKey(ValueKey('rp-tab-ticker-$i'), skipOffstage: false)).enabled;
      expect([ticking(0), ticking(1)], [false, true], reason: '파일 · worktree(보임)');
    });

    testWidgets('넓은 창: 크게 보기를 열면 패널이 열려 있다. 메인 폴더 맨 위, bare 빼고 브랜치 순. 세션은 그 경로 카드에', (tester) async {
      final c = await pumpWithGit(tester, sessions: [
        session('obsa1111'),
        session('obsb2222', workspace: r'C:\git\app-login\'),
        session('webc3333', project: 'p2', workspace: r'C:\git\web'),
      ]);
      await open(tester, 'obsa1111');
      await settle(tester);
      expect(panel, findsOneWidget);
      expect(rail, findsNothing);
      expect(c.gitCalls, ['p1']);

      final ys = [for (final p in ['C:/git/app-api', 'C:/git/app-login', 'C:/git/app-x']) tester.getTopLeft(card(p)).dy];
      expect(ys, orderedEquals([...ys]..sort()), reason: 'feat/api → feat/login → detached');
      expect(card('C:/git/bare.git'), findsNothing);
      // 메인 폴더 줄이 맨 위에 있고 메인 폴더 세션이 거기 붙는다 (2026-12-05).
      expect(find.descendant(of: card(r'C:\git\app'), matching: find.byKey(const ValueKey('wt-session-obsa1111'))), findsOneWidget);
      expect(tester.getTopLeft(card('C:/git/app')).dy, lessThan(ys.first));
      expect(find.descendant(of: card('C:/git/app-x'), matching: find.textContaining(ko.gitDetached)), findsOneWidget);

      expect(find.descendant(of: card('C:/git/app-login'), matching: find.byKey(const ValueKey('wt-session-obsb2222'))), findsOneWidget);
      expect(find.byKey(const ValueKey('wt-session-webc3333')), findsNothing, reason: '다른 프로젝트');
    });

    testWidgets('지금 세션의 worktree가 맨 위 지금 칸, 나머지는 작업 중, 정리 가능은 맨 아래', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111', workspace: r'C:\git\app-login')]);
      c.onCleanable = (_) async => ['C:/git/app-api'];
      await tester.tap(find.textContaining('obsa1111').first); // 이름이 작업 폴더를 따른다
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('right-panel-refresh')));
      await settle(tester);
      final now = find.byKey(const ValueKey('wt-now'));
      final active = find.byKey(const ValueKey('wt-sec-active'));
      final cleanable = find.byKey(const ValueKey('wt-sec-cleanable'));
      expect(find.descendant(of: now, matching: card('C:/git/app-login')), findsOneWidget);
      double y(Finder f) => tester.getTopLeft(f).dy;
      expect(y(now), lessThan(y(active)));
      expect(y(active), lessThan(y(card('C:/git/app-x'))));
      expect(y(card('C:/git/app-x')), lessThan(y(cleanable)));
      expect(y(cleanable), lessThan(y(card('C:/git/app-api'))));
      expect(find.descendant(of: active, matching: find.text('1')), findsOneWidget, reason: 'app-x 하나');
      // [모두 정리]는 목록 맨 위: worktree가 많아도 내려가지 않는다 (2026-12-07).
      final all = find.byKey(const ValueKey('wt-cleanup-all'));
      expect(find.descendant(of: cleanable, matching: all), findsNothing);
      expect(y(all), lessThan(y(now)));
    });

    testWidgets('지금 세션이 메인 폴더면 메인 폴더 줄이 지금 칸, 다른 줄은 그대로', (tester) async {
      await pumpWithGit(tester, sessions: [session('obsa1111')]);
      await open(tester, 'obsa1111');
      await settle(tester);
      expect(find.descendant(of: find.byKey(const ValueKey('wt-now')), matching: card('C:/git/app')), findsOneWidget);
      expect(card('C:/git/app'), findsOneWidget, reason: '지금 칸에만 한 번');
      for (final p in ['C:/git/app-api', 'C:/git/app-login', 'C:/git/app-x']) {
        expect(card(p), findsOneWidget);
      }
    });

    testWidgets('지금 칸의 worktree가 정리 가능이어도 지금 칸에만 한 번', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111', workspace: 'C:/git/app-api')]);
      c.onCleanable = (_) async => ['C:/git/app-api'];
      await tester.tap(find.textContaining('obsa1111').first); // 이름이 작업 폴더를 따른다
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('right-panel-refresh')));
      await settle(tester);
      expect(card('C:/git/app-api'), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('wt-now')), matching: card('C:/git/app-api')), findsOneWidget);
      // 남는 정리 가능이 없어도 머리줄과 [모두 정리]는 그대로(흐리게): 버튼이 나왔다 사라졌다 하지 않는다.
      expect(find.byKey(const ValueKey('wt-sec-cleanable')), findsOneWidget);
      expect(find.byKey(const ValueKey('wt-cleanup-all')), findsOneWidget);
    });

    testWidgets('정리 가능이 0개면 [모두 정리]는 흐리게 남고, 눌러도 아무것도 안 하며 툴팁에 이유', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
      await open(tester, 'obsa1111');
      await settle(tester);
      final button = find.byKey(const ValueKey('wt-cleanup-all'));
      expect(button, findsOneWidget);
      expect(
        find.ancestor(of: button, matching: find.byWidgetPredicate((w) => w is Tooltip && w.message == ko.rpNothingToClean)),
        findsOneWidget,
      );
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('confirm-ok')), findsNothing, reason: '확인 창이 뜨지 않는다');
      expect(c.worktreeOps, isEmpty);
    });


    testWidgets('줄에는 경로 글자·배지가 없고 경로는 이름 툴팁', (tester) async {
      await pumpWithGit(tester, sessions: [session('obsa1111')]);
      await open(tester, 'obsa1111');
      await settle(tester);
      expect(find.descendant(of: card('C:/git/app-api'), matching: find.text('C:/git/app-api')), findsNothing);
      expect(
        find.descendant(of: card('C:/git/app-api'), matching: find.byWidgetPredicate((w) => w is Tooltip && w.message == 'C:/git/app-api')),
        findsOneWidget,
      );
    });

    testWidgets('보관됨: worktree 없는 안 합친 브랜치가 맨 아래 묶음에, [되살리기]를 누르면 되살리고 다시 읽는다', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
      c.onCleanableReport = (_) async => const CleanableReport(archived: ['feat/wip']);
      await open(tester, 'obsa1111');
      await settle(tester);
      final section = find.byKey(const ValueKey('wt-sec-archived'));
      expect(section, findsOneWidget);
      final row = find.byKey(const ValueKey('wt-archived-feat/wip'));
      expect(tester.getTopLeft(find.byKey(const ValueKey('wt-sec-cleanable'))).dy, lessThan(tester.getTopLeft(section).dy));
      expect(tester.getTopLeft(section).dy, lessThan(tester.getTopLeft(row).dy));
      final calls = c.gitCalls.length;
      await hover(tester, row);
      await tester.tap(find.byKey(const ValueKey('wt-restore-feat/wip')));
      await settle(tester);
      expect(c.restores, [('p1', 'feat/wip')]);
      expect(c.gitCalls.length, greaterThan(calls), reason: '되살린 뒤 다시 읽는다');
    });

    testWidgets('보관됨 되살리기가 실패하면 말풍선에 오류', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
      c.onCleanableReport = (_) async => const CleanableReport(archived: ['wip']);
      c.onRestore = (_) async => throw const ApiException(409, "'C:/git/app-wip' already exists.");
      await open(tester, 'obsa1111');
      await settle(tester);
      await hover(tester, find.byKey(const ValueKey('wt-archived-wip')));
      await tester.tap(find.byKey(const ValueKey('wt-restore-wip')));
      await settle(tester);
      expect(find.byKey(const ValueKey('notice-worktree-op')), findsOneWidget); // 펫 말풍선
      expect(find.textContaining('already exists'), findsOneWidget);
    });

    testWidgets('되살렸지만 .worktreeinclude 항목을 못 옮겼으면 말풍선에 함께', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
      c.onCleanableReport = (_) async => const CleanableReport(archived: ['wip']);
      c.restoreSkipped = 2;
      await open(tester, 'obsa1111');
      await settle(tester);
      await hover(tester, find.byKey(const ValueKey('wt-archived-wip')));
      await tester.tap(find.byKey(const ValueKey('wt-restore-wip')));
      await settle(tester);
      expect(find.textContaining(ko.includeSkipped(2)), findsOneWidget);
    });

    testWidgets('보관됨이 없으면 묶음도 없다', (tester) async {
      await pumpWithGit(tester, sessions: [session('obsa1111')]);
      await open(tester, 'obsa1111');
      await settle(tester);
      expect(find.byKey(const ValueKey('wt-sec-archived')), findsNothing);
    });

    testWidgets('정리 못 하는 worktree는 이름 툴팁 둘째 줄에 이유, 정리 가능·이유 없는 줄은 경로만', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
      c.onCleanableReport = (_) async => const CleanableReport(
        paths: ['C:/git/app-api'],
        blocked: [(r'C:\git\app-x', CleanBlock.notMerged)],
      );
      await open(tester, 'obsa1111');
      await settle(tester);
      Finder tip(String path, String message) => find.descendant(
        of: card(path),
        matching: find.byWidgetPredicate((w) => w is Tooltip && w.message == message),
      );
      expect(tip('C:/git/app-x', 'C:/git/app-x\n${ko.rpBlocked(CleanBlock.notMerged)}'), findsOneWidget);
      expect(tip('C:/git/app-api', 'C:/git/app-api'), findsOneWidget);
      expect(tip('C:/git/app-login', 'C:/git/app-login'), findsOneWidget);
      expect(find.text(ko.rpBlocked(CleanBlock.notMerged)), findsNothing, reason: '줄에는 글자를 더하지 않는다');
    });

    testWidgets('줄 아이콘은 마우스를 올렸을 때만. 세션이 없으면 그 자리에 "세션 없음"', (tester) async {
      await pumpWithGit(tester, sessions: [session('obsa1111')]);
      await open(tester, 'obsa1111');
      await settle(tester);
      final noSession = find.descendant(of: card('C:/git/app-api'), matching: find.text(ko.rpNoSession));
      expect(startIn('C:/git/app-api'), findsNothing);
      expect(noSession, findsOneWidget);
      await hover(tester, card('C:/git/app-api'));
      expect(startIn('C:/git/app-api'), findsOneWidget);
      expect(find.byKey(ValueKey('wt-cleanup-${pathKey('C:/git/app-api')}')), findsOneWidget);
      expect(noSession, findsNothing);
      expect(startIn('C:/git/app-login'), findsNothing, reason: '다른 줄은 그대로 숨김');
    });

    testWidgets('마우스를 올려도 줄 높이가 같다 (아래 줄이 밀리지 않는다)', (tester) async {
      await pumpWithGit(tester, sessions: [session('obsa1111')]);
      await open(tester, 'obsa1111');
      await settle(tester);
      final before = tester.getSize(head('C:/git/app-api')).height;
      final below = tester.getTopLeft(head('C:/git/app-login')).dy;
      await hover(tester, card('C:/git/app-api'));
      expect(startIn('C:/git/app-api'), findsOneWidget);
      expect(tester.getSize(head('C:/git/app-api')).height, before);
      expect(tester.getTopLeft(head('C:/git/app-login')).dy, below);
    });

    testWidgets('키보드: 줄 안에 포커스가 있으면 아이콘이 보인다', (tester) async {
      await pumpWithGit(tester, sessions: [session('obsa1111')]);
      await open(tester, 'obsa1111');
      await settle(tester);
      // 터미널은 Tab을 Claude에 보낸다. 터미널 밖에서 시작해 뒤에서부터(Shift+Tab) 오른쪽 패널로 간다.
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      for (var i = 0; i < 60 && startIn('C:/git/app-api').evaluate().isEmpty; i++) {
        await shiftTab(tester);
      }
      expect(startIn('C:/git/app-api'), findsOneWidget);
    });

    testWidgets('키보드: 줄에서 아이콘으로 넘어가면 줄 테두리는 사라진다', (tester) async {
      await pumpWithGit(tester, sessions: [session('obsa1111')]);
      await open(tester, 'obsa1111');
      await settle(tester);
      bool ring(String p) => tester.widget<Container>(find.byKey(ValueKey('wt-row-${pathKey(p)}'))).foregroundDecoration != null;
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      for (var i = 0; i < 60 && !ring('C:/git/app-api'); i++) {
        await shiftTab(tester);
      }
      expect(ring('C:/git/app-api'), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final ctx = FocusManager.instance.primaryFocus!.context!;
      expect(find.descendant(of: card('C:/git/app-api'), matching: find.byElementPredicate((e) => e == ctx)), findsOneWidget,
          reason: '포커스는 아직 그 줄의 아이콘');
      expect(ring('C:/git/app-api'), isFalse, reason: '테두리는 아이콘에만');
    });

    for (final choice in [ThemeChoice.light, ThemeChoice.dark]) {
      testWidgets('지금 칸의 선택한 세션 줄은 바탕 없이 왼쪽 강조색 막대 ${choice.name}', (tester) async {
        final theme = ThemeController(SettingsStore(null));
        await theme.setChoice(choice);
        await pumpWithGit(tester, theme: theme, sessions: [
          session('obsa1111', workspace: 'C:/git/app-api'),
          session('obsb2222', workspace: 'C:/git/app-api'),
        ]);
        await open(tester, 'obsb2222');
        await settle(tester);
        final p = choice == ThemeChoice.light ? Palette.light : Palette.dark;
        HoverSurface surf(String id) =>
            tester.widget<HoverSurface>(find.descendant(of: find.byKey(ValueKey('wt-session-$id')), matching: find.byType(HoverSurface)).first);
        expect(surf('obsb2222').color!.a, 0, reason: '고른 줄도 바탕은 없다');
        final mark = find.byKey(const ValueKey('wt-session-mark'));
        expect(find.descendant(of: find.byKey(const ValueKey('wt-session-obsb2222')), matching: mark), findsOneWidget);
        expect(find.descendant(of: find.byKey(const ValueKey('wt-session-obsa1111')), matching: mark), findsNothing);
        final bar = tester.widget<Container>(find.descendant(of: mark, matching: find.byType(Container)));
        expect((bar.decoration! as BoxDecoration).color, p.accent);
      });
    }

    testWidgets('세션 이름이 길면 상태 글자 바로 앞까지 쓰고, 상태 글자는 줄 오른쪽에 붙는다', (tester) async {
      final long = 'feat/${'a-very-long-session-name-' * 4}';
      await pumpWithGit(tester, sessions: [
        session('obsa1111', workspace: 'C:/git/app-api', branch: long),
      ]);
      await open(tester, 'obsa1111', name: long);
      await settle(tester);
      final row = find.byKey(const ValueKey('wt-session-obsa1111'));
      final status = tester.getRect(find.descendant(of: row, matching: find.text(ko.status(Status.working))));
      final name = tester.getRect(find.descendant(of: row, matching: find.textContaining('a-very-long')));
      expect(status.left - name.right, lessThan(12), reason: '이름과 상태 사이에 빈 자리가 없다');
      expect(tester.getRect(row).right - status.right, lessThan(40), reason: '상태는 오른쪽 끝([중지] 자리 앞)');
    });

    testWidgets('줄이 지금 칸으로 옮겨 가도 같은 줄(상태)을 쓴다', (tester) async {
      await pumpWithGit(tester, sessions: [session('obsa1111'), session('obsb2222', workspace: 'C:/git/app-api')]);
      await open(tester, 'obsa1111');
      await settle(tester);
      Finder rowOf(String p) =>
          find.descendant(of: card(p), matching: find.byWidgetPredicate((w) => w.runtimeType.toString() == '_WorktreeRow'), matchRoot: true);
      final before = tester.state(rowOf('C:/git/app-api'));
      await tester.tap(find.byKey(const ValueKey('wt-session-obsb2222')));
      await settle(tester);
      expect(find.descendant(of: find.byKey(const ValueKey('wt-now')), matching: card('C:/git/app-api')), findsOneWidget);
      expect(identical(tester.state(rowOf('C:/git/app-api')), before), isTrue, reason: '포커스·마우스 올림 상태가 남는다');
    });

    testWidgets('정리 중이면 마우스를 떼도 도는 표시가 보인다', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
      final done = Completer<WorktreeRemoved>();
      c.onRemove = (_) => done.future;
      await open(tester, 'obsa1111');
      await settle(tester);
      await hover(tester, card('C:/git/app-api'));
      await tester.tap(find.byKey(ValueKey('wt-cleanup-${pathKey('C:/git/app-api')}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm-ok')));
      await tester.pump();
      await hover(tester, find.byKey(const ValueKey('right-panel-refresh')));
      expect(find.descendant(of: card('C:/git/app-api'), matching: find.byType(RunSpinner)), findsOneWidget);
      done.complete(const WorktreeRemoved(branch: 'feat/api', branchDeleted: true));
      await tester.pumpAndSettle();
    });

    testWidgets('메인 폴더뿐이면 메인 폴더 줄과 안내 한 줄', (tester) async {
      await pumpWithGit(
        tester,
        sessions: [session('obsa1111')],
        git: summary(trees: const [Worktree(path: 'C:/git/app', branch: 'main')]),
      );
      await open(tester, 'obsa1111');
      await settle(tester);
      expect(card('C:/git/app'), findsOneWidget);
      expect(find.text(ko.rpNoWorktrees), findsOneWidget);
      expect(tester.getTopLeft(card('C:/git/app')).dy, lessThan(tester.getTopLeft(find.text(ko.rpNoWorktrees)).dy));
    });

    testWidgets('메인 폴더 줄: 메인 배지·폴더 아이콘, [정리]는 없다. 묶음 밖 맨 위', (tester) async {
      await pumpWithGit(tester, sessions: [session('obsa1111', workspace: 'C:/git/app-login')]);
      await tester.tap(find.textContaining('obsa1111').first);
      await settle(tester);
      final main = card('C:/git/app');
      expect(find.descendant(of: main, matching: find.text(ko.mainBadge)), findsOneWidget);
      expect(find.descendant(of: main, matching: find.byIcon(Icons.folder_outlined)), findsOneWidget);
      expect(find.descendant(of: card('C:/git/app-api'), matching: find.text(ko.mainBadge)), findsNothing);
      await hover(tester, main);
      expect(find.byKey(ValueKey('wt-cleanup-${pathKey('C:/git/app')}')), findsNothing);
      final active = find.byKey(const ValueKey('wt-sec-active'));
      expect(tester.getTopLeft(main).dy, lessThan(tester.getTopLeft(active).dy));
      expect(find.descendant(of: active, matching: find.text('2')), findsOneWidget, reason: '메인 폴더는 작업 중 수에 없다');
    });

    testWidgets('메인 폴더 줄 [여기서 세션 시작]은 main_folder 요청 1건', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111', workspace: 'C:/git/app-x')]);
      c.onCreate = (req) => session('new00000');
      await tester.tap(find.textContaining('obsa1111').first);
      await settle(tester);
      await hover(tester, card('C:/git/app'));
      await tester.tap(startIn('C:/git/app'));
      await settle(tester);
      expect(c.creates.map((e) => e.$1), [const CreateSessionRequest(projectId: 'p1', location: LaunchLocation.mainFolder)]);
    });

    testWidgets('카드의 세션을 누르면 그 세션 크게 보기', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111'), session('obsb2222', workspace: r'C:\git\app-login')]);
      await open(tester, 'obsa1111');
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('wt-session-obsb2222')));
      await settle(tester);
      expect(c.focused?.key, 'obsb2222');
    });

    testWidgets('[여기서 세션 시작]: 끝나지 않은 세션이 있는 카드에는 없다. 끝난 세션만 있으면 있다', (tester) async {
      await pumpWithGit(tester, sessions: [
        session('obsa1111'),
        session('obsb2222', workspace: 'C:/git/app-login', status: Status.ended),
      ]);
      await open(tester, 'obsa1111');
      await settle(tester);
      expect(startIn(r'C:\git\app'), findsNothing, reason: '메인 폴더에 도는 세션이 있다');
      await hover(tester, head('C:/git/app-login'));
      expect(startIn('C:/git/app-login'), findsOneWidget, reason: '끝난 세션뿐');
      await hover(tester, card('C:/git/app-api'));
      expect(startIn('C:/git/app-api'), findsOneWidget, reason: '세션 없음');
    });

    testWidgets('[여기서 세션 시작]: existing_worktree(그 경로). 첫 지시 없음', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111', workspace: 'C:/git/app-x')]);
      var n = 0;
      c.onCreate = (req) => session('new${n++}0000', workspace: req.worktree ?? r'C:\git\app');
      await tester.tap(find.textContaining('obsa1111').first);
      await settle(tester);
      await hover(tester, card('C:/git/app-login'));
      await tester.tap(startIn('C:/git/app-login'));
      await settle(tester);
      expect(c.creates.map((e) => e.$1), [
        const CreateSessionRequest(projectId: 'p1', location: LaunchLocation.existingWorktree, worktree: 'C:/git/app-login'),
      ]);
    });

    testWidgets('세션 줄 [중지]: 살아 있는 세션에만. 확인창 [중지]를 눌러야만 stop(취소면 0건)', (tester) async {
      windows();
      final c = await pumpWithGit(tester, sessions: [
        session('obsa1111'),
        ownedIn('tagb2222', 'C:/git/app-api'),
        session('obsc3333', tag: 'obsc3333', status: Status.ended, workspace: 'C:/git/app-api'),
      ]);
      connectFakeSocket(c);
      await open(tester, 'obsa1111');
      await settle(tester);
      Finder stopOf(String id) => find.byKey(ValueKey('wt-stop-$id'));
      expect(find.byKey(const ValueKey('wt-session-obsc3333')), findsOneWidget);
      expect(stopOf('obsc3333'), findsNothing, reason: '이미 끝남');
      expect(find.descendant(of: card('C:/git/app-api'), matching: stopOf('tagb2222')), findsOneWidget);

      await tester.tap(stopOf('tagb2222'));
      await tester.pumpAndSettle();
      expect(find.text(ko.stopConfirm('feat/tagb2222')), findsOneWidget);
      await tester.tap(find.text(ko.permCancel));
      await tester.pumpAndSettle();
      expect(c.stops, isEmpty);
      expect(c.focused?.key, 'obsa1111', reason: '[중지]는 세션 줄 누르기(크게 보기)와 따로');

      await tester.tap(stopOf('tagb2222'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(ko.stopConfirmButton));
      await tester.pumpAndSettle();
      expect(c.stops, ['tagb2222']);
      expect(c.answers, isEmpty);
    });

    testWidgets('정렬: 정리 아이콘은 브랜치 이름 길이와 상관없이 카드 오른쪽 끝. 세션 상태 글자는 [중지] 유무와 상관없이 같은 자리', (tester) async {
      final c = await pumpWithGit(
        tester,
        sessions: [
          session('obsa1111'),
          session('obsd4444', workspace: 'C:/git/app-a', status: Status.ended),
          ownedIn('tagb2222', 'C:/git/app-a'),
        ],
        git: summary(trees: const [
          Worktree(path: 'C:/git/app', branch: 'main'),
          Worktree(path: 'C:/git/app-a', branch: 'a'),
          Worktree(path: 'C:/git/app-b', branch: 'b'),
          Worktree(path: 'C:/git/app-long', branch: 'feat/a-much-longer-branch-name'),
        ]),
      );
      connectFakeSocket(c);
      await open(tester, 'obsa1111');
      await settle(tester);
      double right(String key) => tester.getRect(find.byKey(ValueKey(key))).right;
      // 정리 아이콘은 끝나지 않은 세션이 없는 카드에만 있다(app-a에는 없다).
      final short = pathKey('C:/git/app-b'), long = pathKey('C:/git/app-long');
      await hover(tester, head('C:/git/app-b'));
      final shortRight = right('wt-cleanup-$short');
      await hover(tester, head('C:/git/app-long'));
      expect(shortRight, right('wt-cleanup-$long'));
      final cardRight = tester.getRect(card('C:/git/app-b')).right;
      expect(cardRight - shortRight, lessThan(16), reason: '줄 오른쪽 끝에 붙는다');

      // 같은 카드(app-a)의 끝난 줄(중지 없음)과 살아 있는 줄(중지 있음)의 상태 글자 오른쪽 끝이 같다.
      double statusRight(String id, Status st) => tester
          .getRect(find.descendant(of: find.byKey(ValueKey('wt-session-$id')), matching: find.text(ko.status(st))))
          .right;
      expect(find.byKey(const ValueKey('wt-stop-tagb2222')), findsOneWidget);
      expect(find.byKey(const ValueKey('wt-stop-obsd4444')), findsNothing);
      expect(statusRight('obsd4444', Status.ended), statusRight('tagb2222', Status.working));
    });

    group('worktree 줄 오른쪽 클릭 메뉴', () {
      Finder item(String text) => find.widgetWithText(MenuItemButton, text);
      Future<void> rightClickRow(WidgetTester tester, String path, {IconData icon = Icons.call_split}) async {
        await tester.tap(find.descendant(of: card(path), matching: find.byIcon(icon)).first, buttons: kSecondaryButton);
        await tester.pumpAndSettle();
      }

      testWidgets('시작·경로 복사·탐색기·정리. 끝나지 않은 세션이 있으면 시작은 꺼짐, detached는 정리 꺼짐', (tester) async {
        await pumpWithGit(tester, sessions: [session('obsa1111'), session('obsb2222', workspace: 'C:/git/app-login')]);
        await open(tester, 'obsa1111');
        await settle(tester);
        await rightClickRow(tester, 'C:/git/app-login');
        for (final t in [ko.rpStartHere, ko.tabCopyPath, ko.rpOpenExplorer, ko.rpCleanup]) {
          expect(item(t), findsOneWidget, reason: t);
        }
        expect(tester.widget<MenuItemButton>(item(ko.rpStartHere)).onPressed, isNull);
        expect(tester.widget<MenuItemButton>(item(ko.rpCleanup)).onPressed, isNotNull);
        await tester.tapAt(Offset.zero);
        await tester.pumpAndSettle();
        await rightClickRow(tester, 'C:/git/app-x', icon: Icons.commit);
        expect(tester.widget<MenuItemButton>(item(ko.rpCleanup)).onPressed, isNull);
        expect(tester.widget<MenuItemButton>(item(ko.rpStartHere)).onPressed, isNotNull);
      });

      testWidgets('[탐색기에서 열기]는 그 경로로 한 번. 실패하면 오류 한 줄', (tester) async {
        final opened = <String>[];
        final old = openInExplorer;
        addTearDown(() => openInExplorer = old);
        openInExplorer = (p) async => opened.add(p);
        await pumpWithGit(tester, sessions: [session('obsa1111')]);
        await open(tester, 'obsa1111');
        await settle(tester);
        await rightClickRow(tester, 'C:/git/app-api');
        await tester.tap(item(ko.rpOpenExplorer));
        await tester.pumpAndSettle();
        expect(opened, [Platform.isWindows ? r'C:\git\app-api' : 'C:/git/app-api'], reason: 'explorer.exe는 / 경로를 받지 못한다: 역슬래시로 바꿔 넘긴다');

        openInExplorer = (_) => Future.error(Exception('boom'));
        await rightClickRow(tester, 'C:/git/app-api');
        await tester.tap(item(ko.rpOpenExplorer));
        await tester.pumpAndSettle();
        expect(find.textContaining(ko.rpExplorerFailed('')), findsOneWidget);
      });

      testWidgets('정리 중에는 [▶]도 메뉴 [여기서 세션 시작]도 없다/꺼짐', (tester) async {
        final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
        final done = Completer<WorktreeRemoved>();
        c.onRemove = (_) => done.future;
        await open(tester, 'obsa1111');
        await settle(tester);
        await hover(tester, card('C:/git/app-api'));
        await tester.tap(find.byKey(ValueKey('wt-cleanup-${pathKey('C:/git/app-api')}')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pump();
        await hover(tester, card('C:/git/app-api'));
        expect(startIn('C:/git/app-api'), findsNothing, reason: '지워지고 있는 폴더에 세션을 띄우지 않는다');
        expect(find.byKey(ValueKey('wt-cleanup-${pathKey('C:/git/app-api')}')), findsNothing, reason: '아이콘 대신 도는 표시');
        await rightClickRow(tester, 'C:/git/app-api');
        expect(tester.widget<MenuItemButton>(item(ko.rpStartHere)).onPressed, isNull);
        await tester.tapAt(Offset.zero);
        done.complete(const WorktreeRemoved(branch: 'feat/api', branchDeleted: true));
        await tester.pumpAndSettle();
      });

      testWidgets('메뉴 [정리]는 아이콘과 같은 확인 창을 거친다', (tester) async {
        final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
        await open(tester, 'obsa1111');
        await settle(tester);
        await rightClickRow(tester, 'C:/git/app-api');
        await tester.tap(item(ko.rpCleanup));
        await tester.pumpAndSettle();
        expect(find.text(ko.rpCleanupConfirm('C:/git/app-api')), findsOneWidget);
        await tester.tap(find.text(ko.permCancel));
        await tester.pumpAndSettle();
        expect(c.worktreeOps, isEmpty);
      });

      testWidgets('메뉴 [여기서 세션 시작]은 existing_worktree 한 번', (tester) async {
        final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
        c.onCreate = (req) => session('new00000', workspace: req.worktree ?? r'C:\git\app');
        await open(tester, 'obsa1111');
        await settle(tester);
        await rightClickRow(tester, 'C:/git/app-api');
        await tester.tap(item(ko.rpStartHere));
        await settle(tester);
        expect(c.creates.map((e) => e.$1), [
          const CreateSessionRequest(projectId: 'p1', location: LaunchLocation.existingWorktree, worktree: 'C:/git/app-api'),
        ]);
      });
    });

    group('세션 줄 오른쪽 클릭 메뉴', () {
      Finder row(String id) => find.byKey(ValueKey('wt-session-$id'));
      Future<void> rightClick(WidgetTester tester, String id) async {
        await tester.tap(row(id), buttons: kSecondaryButton);
        await tester.pumpAndSettle();
      }

      Finder item(String text) => find.widgetWithText(MenuItemButton, text);

      testWidgets('열기·경로 복사·세션 삭제가 있다. [열기]는 크게 보기', (tester) async {
        final c = await pumpWithGit(tester, sessions: [session('obsa1111'), ownedIn('tagb2222', 'C:/git/app-api')]);
        connectFakeSocket(c);
        await open(tester, 'obsa1111');
        await settle(tester);
        await rightClick(tester, 'tagb2222');
        expect(item(ko.rpSessionOpen), findsOneWidget);
        expect(item(ko.tabCopyPath), findsOneWidget);
        expect(item(ko.rpSessionDelete), findsOneWidget);
        expect(c.focused?.key, 'obsa1111', reason: '오른쪽 클릭만으로는 열지 않는다');
        await tester.tap(item(ko.rpSessionOpen));
        await tester.pumpAndSettle();
        expect(c.focused?.key, 'tagb2222');
      });

      testWidgets('[세션 삭제] owned 살아 있음: 중지 확인창을 거친다. 취소면 0건, 확인이면 stop 1건', (tester) async {
        windows();
        final c = await pumpWithGit(tester, sessions: [session('obsa1111'), ownedIn('tagb2222', 'C:/git/app-api')]);
        connectFakeSocket(c);
        await open(tester, 'obsa1111');
        await settle(tester);
        await rightClick(tester, 'tagb2222');
        await tester.tap(item(ko.rpSessionDelete));
        await tester.pumpAndSettle();
        expect(find.text(ko.stopConfirm('feat/tagb2222')), findsOneWidget);
        await tester.tap(find.text(ko.permCancel));
        await tester.pumpAndSettle();
        expect(c.stops, isEmpty);

        await rightClick(tester, 'tagb2222');
        await tester.tap(item(ko.rpSessionDelete));
        await tester.pumpAndSettle();
        await tester.tap(find.text(ko.stopConfirmButton));
        await tester.pumpAndSettle();
        expect(c.stops, ['tagb2222']);
        expect(c.answers, isEmpty);
      });

      testWidgets('[세션 삭제] 끝난 세션: 바로 보드에서 지운다', (tester) async {
        final c = await pumpWithGit(tester, sessions: [
          session('obsa1111'),
          session('obsc3333', tag: 'obsc3333', status: Status.ended, workspace: 'C:/git/app-api'),
        ]);
        connectFakeSocket(c);
        await open(tester, 'obsa1111');
        await settle(tester);
        await rightClick(tester, 'obsc3333');
        await tester.tap(item(ko.rpSessionDelete));
        await tester.pumpAndSettle();
        expect(c.dismissals, ['obsc3333']);
        expect(c.stops, isEmpty);
      });

    });

    group('정리 (M6.1, 합치기는 2026-12-02에 없앰)', () {
      Finder mergeOf(String path) => find.byKey(ValueKey('wt-merge-${pathKey(path)}'));
      Finder cleanupOf(String path) => find.byKey(ValueKey('wt-cleanup-${pathKey(path)}'));
      final message = find.byKey(const ValueKey('notice-worktree-op')); // 펫 말풍선 (2026-12-07)

      testWidgets('끝나지 않은 세션이 있는 worktree에는 [정리]가 없고, 세션 줄에 올려도 머리 줄은 반응하지 않는다', (tester) async {
        await pumpWithGit(tester, sessions: [session('obsa1111', workspace: 'C:/git/app-api')]);
        await open(tester, 'obsa1111');
        await settle(tester);
        await hover(tester, head('C:/git/app-api'));
        expect(cleanupOf('C:/git/app-api'), findsNothing, reason: '살아 있는 세션: 휴지통 없음');
        await hover(tester, find.byKey(const ValueKey('wt-session-obsa1111')));
        expect(startIn('C:/git/app-api'), findsNothing);
        expect(cleanupOf('C:/git/app-api'), findsNothing);
      });

      testWidgets('[정리]는 브랜치 worktree 카드에만 있다. [합치기]는 어디에도 없다', (tester) async {
        await pumpWithGit(tester, sessions: [session('obsa1111')]);
        await open(tester, 'obsa1111');
        await settle(tester);
        await hover(tester, card('C:/git/app-login'));
        expect(mergeOf('C:/git/app-login'), findsNothing);
        expect(cleanupOf('C:/git/app-login'), findsOneWidget);
        expect(mergeOf(r'C:\gitpp'), findsNothing);
        expect(cleanupOf(r'C:\gitpp'), findsNothing);
        await hover(tester, card('C:/git/app-x'));
        expect(mergeOf('C:/git/app-x'), findsNothing);
        expect(cleanupOf('C:/git/app-x'), findsNothing);
      });

      testWidgets('[정리]: 확인 창에서 눌러야 1건. 안 합쳐진 브랜치는 남겼다고 알린다. 막히면 서버 문구', (tester) async {
        final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
        c.onRemove = (path) async => const WorktreeRemoved(branch: 'feat/api', branchDeleted: false);
        await open(tester, 'obsa1111');
        await settle(tester);
        await hover(tester, card('C:/git/app-api'));
        await tester.tap(cleanupOf('C:/git/app-api'));
        await tester.pumpAndSettle();
        expect(find.text(ko.rpCleanupConfirm('C:/git/app-api')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pumpAndSettle();
        expect(c.worktreeOps, [('remove', 'C:/git/app-api')]);
        expect(find.text(ko.rpCleanedKeptBranch('feat/api')), findsOneWidget);

        c.onRemove = (path) => Future.error(const ApiException(409, 'a session is still running'));
        await hover(tester, card('C:/git/app-login'));
        await tester.tap(cleanupOf('C:/git/app-login'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pumpAndSettle();
        expect(message, findsOneWidget);
        expect(find.textContaining('a session is still running'), findsOneWidget);
      });

      testWidgets('[정리]: git이 무시하는 파일이 있으면(409 ignored) 한 번 더 묻고, 누르면 ignored_ok로 다시 보낸다', (tester) async {
        final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
        var calls = 0;
        c.onRemove = (path) => calls++ == 0
            ? Future.error(const ApiException(409, 'ignored', {'error': 'ignored', 'ignored': ['.env', 'secrets/']}))
            : Future.value(const WorktreeRemoved(branch: 'feat/api', branchDeleted: true));
        await open(tester, 'obsa1111');
        await settle(tester);
        await hover(tester, card('C:/git/app-api'));
        await tester.tap(cleanupOf('C:/git/app-api'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pumpAndSettle();
        expect(find.text(ko.rpCleanupIgnored(['.env', 'secrets/'])), findsOneWidget);
        expect(c.worktreeOps, [('remove', 'C:/git/app-api')]);
        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pumpAndSettle();
        expect(c.worktreeOps, [('remove', 'C:/git/app-api'), ('remove-ignored-ok', 'C:/git/app-api')]);
        expect(find.text(ko.rpCleaned('feat/api')), findsOneWidget);
      });

      testWidgets('[정리]: 합쳐진 브랜치는 폴더와 브랜치를 지운다고 알린다', (tester) async {
        final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
        c.onCleanable = (_) async => ['C:/git/app-api'];
        await open(tester, 'obsa1111');
        await settle(tester);
        await hover(tester, card('C:/git/app-api'));
        await tester.tap(cleanupOf('C:/git/app-api'));
        await tester.pumpAndSettle();
        expect(find.text(ko.rpCleanupConfirmMerged('C:/git/app-api', 'feat/api')), findsOneWidget);
        expect(find.byKey(const ValueKey('confirm-check')), findsNothing);
      });

      testWidgets('[정리]: 안 합친 브랜치는 [브랜치도 지우기]가 꺼진 채로 열리고, 체크하면 delete_branch로 보낸다', (tester) async {
        final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
        c.onCleanableReport = (_) async => const CleanableReport(
          blocked: [('C:/git/app-api', CleanBlock.notMerged), ('C:/git/app-login', CleanBlock.notMerged)],
          unmerged: {'C:/git/app-api': 3},
        );
        c.onRemove = (_) async => const WorktreeRemoved(branch: 'feat/api', branchDeleted: true);
        await open(tester, 'obsa1111');
        await settle(tester);
        await hover(tester, card('C:/git/app-api'));
        await tester.tap(cleanupOf('C:/git/app-api'));
        await tester.pumpAndSettle();
        expect(find.text(ko.rpCleanupConfirmFolder('C:/git/app-api')), findsOneWidget);
        expect(find.text(ko.rpDeleteBranchToo('feat/api')), findsOneWidget);
        expect(find.text(ko.rpUnmergedLost(3)), findsOneWidget);
        await tester.tap(find.text(ko.rpDeleteBranchToo('feat/api')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pumpAndSettle();
        expect(c.worktreeOps, [('remove-delete-branch', 'C:/git/app-api')]);
        expect(find.text(ko.rpCleaned('feat/api')), findsOneWidget);

        // 체크하지 않으면 브랜치는 남긴다. 수를 모르면 수 없이 알린다.
        await hover(tester, card('C:/git/app-login'));
        await tester.tap(cleanupOf('C:/git/app-login'));
        await tester.pumpAndSettle();
        expect(find.text(ko.rpUnmergedLost(null)), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pumpAndSettle();
        expect(c.worktreeOps.last, ('remove', 'C:/git/app-login'));
      });

      testWidgets('[정리]: 커밋 안 된 변경(409 changes)이면 [강제로 지우기]를 묻고, 누르면 force로 다시 보낸다', (tester) async {
        final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
        var calls = 0;
        c.onRemove = (path) => calls++ == 0
            ? Future.error(const ApiException(409, 'changes', {'error': 'changes', 'changes': [' M src/a.rs', '?? n.txt']}))
            : Future.value(const WorktreeRemoved(branch: 'feat/api', branchDeleted: true));
        await open(tester, 'obsa1111');
        await settle(tester);
        await hover(tester, card('C:/git/app-api'));
        await tester.tap(cleanupOf('C:/git/app-api'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pumpAndSettle();
        expect(find.text(ko.rpCleanupChanges([' M src/a.rs', '?? n.txt'])), findsOneWidget);
        expect(find.text(ko.rpForceDelete), findsWidgets);
        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pumpAndSettle();
        expect(c.worktreeOps, [('remove', 'C:/git/app-api'), ('remove-force', 'C:/git/app-api')]);
        expect(find.text(ko.rpCleaned('feat/api')), findsOneWidget);
      });

      testWidgets('[정리]: 다른 곳에서 이미 지운 worktree(400 not a worktree)면 오류 없이 다시 읽는다', (tester) async {
        final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
        c.onRemove = (_) => Future.error(const ApiException(400, 'not a worktree of this project'));
        await open(tester, 'obsa1111');
        await settle(tester);
        await hover(tester, card('C:/git/app-api'));
        await tester.tap(cleanupOf('C:/git/app-api'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pumpAndSettle();
        expect(c.worktreeOps, [('remove', 'C:/git/app-api')]);
        expect(message, findsNothing);
      });

      testWidgets('[정리]가 끝나면 다시 읽기를 기다리지 않고 그 줄이 바로 빠진다', (tester) async {
        final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
        c.onRemove = (path) async => const WorktreeRemoved(branch: 'feat/api', branchDeleted: true);
        await open(tester, 'obsa1111');
        await settle(tester);
        final reload = Completer<GitSummary>();
        c.onGit = (_) => reload.future; // 다시 읽기가 오래 걸린다.
        await hover(tester, card('C:/git/app-api'));
        await tester.tap(cleanupOf('C:/git/app-api'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pump();
        await tester.pump();
        expect(card('C:/git/app-api'), findsNothing);
        expect(card('C:/git/app-login'), findsOneWidget);
        reload.complete(summary());
        await tester.pumpAndSettle();
      });

      testWidgets('[정리]: 링크·정션이 있으면(409 links) 묻고, 누르면 links_ok로, 그다음 무시된 파일도 물어 둘 다 보낸다', (tester) async {
        final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
        var calls = 0;
        c.onRemove = (path) => switch (calls++) {
          0 => Future.error(const ApiException(409, 'links', {'error': 'links', 'links': ['node_modules']})),
          1 => Future.error(const ApiException(409, 'ignored', {'error': 'ignored', 'ignored': ['.env']})),
          _ => Future.value(const WorktreeRemoved(branch: 'feat/api', branchDeleted: true)),
        };
        await open(tester, 'obsa1111');
        await settle(tester);
        await hover(tester, card('C:/git/app-api'));
        await tester.tap(cleanupOf('C:/git/app-api'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pumpAndSettle();
        expect(find.text(ko.rpCleanupLinks(['node_modules'])), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pumpAndSettle();
        expect(find.text(ko.rpCleanupIgnored(['.env'])), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pumpAndSettle();
        expect(c.worktreeOps, [
          ('remove', 'C:/git/app-api'),
          ('remove-links-ok', 'C:/git/app-api'),
          ('remove-ignored-ok-links-ok', 'C:/git/app-api'),
        ]);
        expect(find.text(ko.rpCleaned('feat/api')), findsOneWidget);
      });

      testWidgets('[정리]: 링크 확인에서 취소하면 다시 보내지 않고 줄은 남는다', (tester) async {
        final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
        c.onRemove = (path) => Future.error(const ApiException(409, 'links', {'error': 'links', 'links': ['node_modules']}));
        await open(tester, 'obsa1111');
        await settle(tester);
        await hover(tester, card('C:/git/app-api'));
        await tester.tap(cleanupOf('C:/git/app-api'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pumpAndSettle();
        await tester.tap(find.text(ko.permCancel));
        await tester.pumpAndSettle();
        expect(c.worktreeOps, [('remove', 'C:/git/app-api')]);
        expect(card('C:/git/app-api'), findsOneWidget);
      });

      testWidgets('[정리]: 무시된 파일 확인 창에서 취소하면 줄은 남는다', (tester) async {
        final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
        c.onRemove = (path) => Future.error(const ApiException(409, 'ignored', {'error': 'ignored', 'ignored': ['.env']}));
        await open(tester, 'obsa1111');
        await settle(tester);
        await hover(tester, card('C:/git/app-api'));
        await tester.tap(cleanupOf('C:/git/app-api'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pumpAndSettle();
        await tester.tap(find.text(ko.permCancel));
        await tester.pumpAndSettle();
        expect(card('C:/git/app-api'), findsOneWidget);
      });
    });

    group('정리 가능 표시 (M6.1, 2026-12-02)', () {
      final section = find.byKey(const ValueKey('wt-sec-cleanable'));
      final all = find.byKey(const ValueKey('wt-cleanup-all'));
      final message = find.byKey(const ValueKey('notice-worktree-op')); // 펫 말풍선 (2026-12-07)

      testWidgets('정리 가능이 없어도 정리 가능 묶음 머리줄(0)과 [모두 정리]는 남는다', (tester) async {
        await pumpWithGit(tester, sessions: [session('obsa1111')]);
        await open(tester, 'obsa1111');
        await settle(tester);
        expect(section, findsOneWidget);
        expect(find.descendant(of: section, matching: find.text('0')), findsOneWidget);
        expect(all, findsOneWidget);
      });

      testWidgets('서버가 준 경로의 줄만 정리 가능 묶음에. 경로 표기가 달라도 맞춘다', (tester) async {
        final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
        c.onCleanable = (_) async => [r'C:\git\app-api'];
        await open(tester, 'obsa1111');
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('right-panel-refresh')));
        await settle(tester);
        double y(Finder f) => tester.getTopLeft(f).dy;
        expect(y(card('C:/git/app-api')), greaterThan(y(section)));
        expect(y(card('C:/git/app-login')), lessThan(y(section)));
        expect(find.descendant(of: section, matching: find.text('1')), findsOneWidget);
        expect(all, findsOneWidget);
      });

      testWidgets('[모두 정리] 중 도는 표시는 지우는 줄에만. 다른 줄의 정리는 꺼짐', (tester) async {
        final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
        c.onCleanable = (_) async => ['C:/git/app-api'];
        final done = Completer<WorktreeRemoved>();
        c.onRemove = (_) => done.future;
        await open(tester, 'obsa1111');
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('right-panel-refresh')));
        await settle(tester);
        await tester.tap(all);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pump();
        Finder spin(String p) => find.descendant(of: card(p), matching: find.byType(RunSpinner));
        expect(spin('C:/git/app-api'), findsOneWidget);
        expect(spin('C:/git/app-login'), findsNothing);
        expect(spin('C:/git/app-x'), findsNothing);
        await hover(tester, card('C:/git/app-login'));
        expect(find.byKey(ValueKey('wt-cleanup-${pathKey('C:/git/app-login')}')), findsNothing, reason: '모두 정리 중에는 다른 정리를 하지 않는다');
        done.complete(const WorktreeRemoved(branch: 'feat/api', branchDeleted: true));
        await tester.pumpAndSettle();
      });

      testWidgets('[모두 정리]: 확인 창에서 눌러야 경로마다 차례로 1건씩. 실패가 있으면 개수와 첫 오류', (tester) async {
        final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
        c.onCleanable = (_) async => ['C:/git/app-api', 'C:/git/app-login'];
        c.onRemove = (path) => path.endsWith('login')
            ? Future.error(const ApiException(409, 'has uncommitted changes'))
            : Future.value(const WorktreeRemoved(branch: 'feat/api', branchDeleted: true));
        await open(tester, 'obsa1111');
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('right-panel-refresh')));
        await settle(tester);

        await tester.tap(all);
        await tester.pumpAndSettle();
        expect(find.textContaining(ko.rpCleanupAllConfirm(2)), findsOneWidget);
        expect(find.textContaining('C:/git/app-login'), findsWidgets, reason: '확인 창에 경로');
        await tester.tap(find.text(ko.permCancel));
        await tester.pumpAndSettle();
        expect(c.worktreeOps, isEmpty, reason: '취소하면 아무것도 보내지 않는다');

        final before = tester.getTopLeft(all).dy;
        await tester.tap(all);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pumpAndSettle();
        expect(c.worktreeOps, [('remove', 'C:/git/app-api'), ('remove', 'C:/git/app-login')]);
        expect(message, findsOneWidget);
        // 결과는 말풍선이라 목록 위에 줄이 끼지 않는다: 버튼이 제자리.
        expect(tester.getTopLeft(all).dy, before);
        expect(find.textContaining(ko.rpCleanedSome(1, 1, '')), findsOneWidget);
        expect(find.textContaining('has uncommitted changes'), findsOneWidget);
      });

      testWidgets('[모두 정리]: 그사이 잠긴 worktree(409 locked)는 git 출력 없이 짧은 문구로', (tester) async {
        final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
        c.onCleanable = (_) async => ['C:/git/app-api'];
        c.onRemove = (_) => Future.error(const ApiException(409, 'locked', {'error': 'locked'}));
        await open(tester, 'obsa1111');
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('right-panel-refresh')));
        await settle(tester);

        await tester.tap(all);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pumpAndSettle();
        expect(find.text(ko.rpCleanedSome(0, 1, ko.worktreeLocked)), findsOneWidget);
      });

      testWidgets('[모두 정리]: 그사이 이미 지워진 worktree(400 not a worktree)는 실패로 세지 않는다', (tester) async {
        final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
        c.onCleanable = (_) async => ['C:/git/app-api', 'C:/git/app-login'];
        c.onRemove = (path) => path.endsWith('login')
            ? Future.error(const ApiException(400, 'not a worktree of this project'))
            : Future.value(const WorktreeRemoved(branch: 'feat/api', branchDeleted: true));
        await open(tester, 'obsa1111');
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('right-panel-refresh')));
        await settle(tester);
        await tester.tap(all);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('confirm-ok')));
        await tester.pumpAndSettle();
        expect(c.worktreeOps, [('remove', 'C:/git/app-api'), ('remove', 'C:/git/app-login')]);
        expect(find.text(ko.rpCleanedAll(2)), findsOneWidget);
      });
    });

    testWidgets('[+]는 머리줄에 있고 [worktree] 탭에서만. 누르면 그 프로젝트 새 세션 창', (tester) async {
      await pumpWithGit(tester, sessions: [session('obsa1111')]);
      await open(tester, 'obsa1111');
      await settle(tester);
      final plus = find.byKey(const ValueKey('right-panel-new-worktree'));
      final refresh = find.byKey(const ValueKey('right-panel-refresh'));
      expect((tester.getCenter(plus).dy - tester.getCenter(refresh).dy).abs(), lessThan(2), reason: '머리줄 같은 줄');
      expect(tester.getCenter(plus).dx, lessThan(tester.getCenter(refresh).dx), reason: '[새로고침] 앞');
      expect(find.byType(PwButton), findsNothing, reason: '목록 위 [새 worktree…] 버튼은 없다');
      await tester.tap(plus);
      await settle(tester);
      expect(find.text(ko.newTitle), findsOneWidget);
      expect(find.byKey(const ValueKey('new-branch')), findsOneWidget, reason: '[+]는 새 worktree로 연다');
    });

    testWidgets('[파일] 탭에서는 [+]가 없다', (tester) async {
      await pumpWithGit(tester, sessions: [session('obsa1111')], tab: RightPanelTab.files);
      await open(tester, 'obsa1111');
      await settle(tester);
      expect(find.byKey(const ValueKey('right-panel-new-worktree')), findsNothing);
    });

    testWidgets('[접기]면 얇은 줄만 남고, 줄을 누르면 다시 편다. 칸이 그만큼 넓어진다', (tester) async {
      await pumpWithGit(tester, sessions: [session('obsa1111')]);
      await open(tester, 'obsa1111');
      await settle(tester);
      final narrow = tester.getSize(find.byType(SplitPaneView)).width;
      await tester.tap(find.byKey(const ValueKey('right-panel-close')));
      await settle(tester);
      expect(panel, findsNothing);
      expect(rail, findsOneWidget);
      expect(tester.getSize(find.byType(SplitPaneView)).width, greaterThan(narrow));
      await tester.tap(rail);
      await settle(tester);
      expect(panel, findsOneWidget);
    });

    testWidgets('접은 상태는 크게 보기를 다녀와도 남는다', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
      await open(tester, 'obsa1111');
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('right-panel-close')));
      await settle(tester);
      c.closeSession();
      await settle(tester);
      await open(tester, 'obsa1111');
      await settle(tester);
      expect(rail, findsOneWidget);
    });

    testWidgets('좁은 창: 처음엔 접혀 있고, 펴면 칸 위에 겹쳐 뜬다(칸 크기 그대로)', (tester) async {
      await pumpWithGit(tester, sessions: [session('obsa1111')], size: const Size(1000, 700));
      await open(tester, 'obsa1111');
      await settle(tester);
      expect(rail, findsOneWidget);
      expect(panel, findsNothing);
      final w = tester.getSize(find.byType(SplitPaneView)).width;
      await tester.tap(rail);
      await settle(tester);
      expect(panel, findsOneWidget);
      expect(tester.getSize(find.byType(SplitPaneView)).width, w);
      expect(tester.takeException(), isNull);
      // 접기 버튼은 하나: 겹쳐 뜬 패널 머리줄의 [>]는 숨기고, 오른쪽 줄의 화살표가 [>](접기)로 바뀐다.
      expect(find.byKey(const ValueKey('right-panel-close')), findsNothing);
      expectRailArrow(tester, Icons.chevron_right);
      await tester.tap(rail);
      await settle(tester);
      expect(panel, findsNothing);
      expectRailArrow(tester, Icons.chevron_left);
      expect(tester.getSize(find.byType(SplitPaneView)).width, w, reason: '줄은 그대로라 칸 폭도 그대로');
    });

    testWidgets('미분류 세션은 안내 한 줄. git을 부르지 않는다', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111', project: null)]);
      await tester.tap(find.textContaining('obsa1111').first);
      await settle(tester);
      expect(find.text(ko.rpUnclassified), findsOneWidget);
      expect(c.gitCalls, isEmpty);
    });

    testWidgets('git 아닌 프로젝트는 오류 대신 "git 저장소 아님" 한 줄', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
      c.onGit = (_) async => throw const ApiException(422, 'not_git');
      await open(tester, 'obsa1111');
      await settle(tester);
      expect(find.text(ko.rpNotGit), findsOneWidget);
      expect(find.textContaining('not_git'), findsNothing);
    });

    testWidgets('읽기 실패는 오류 한 줄, [새로고침]으로 다시 읽는다', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
      var fail = true;
      c.onGit = (_) async => fail ? throw const ApiException(422, 'not a git repository') : summary();
      await open(tester, 'obsa1111');
      await settle(tester);
      expect(find.text(ko.rpLoadFailed('not a git repository')), findsOneWidget);
      fail = false;
      await tester.tap(find.byKey(const ValueKey('right-panel-refresh')));
      await settle(tester);
      expect(card('C:/git/app-api'), findsOneWidget);
      expect(c.gitCalls, ['p1', 'p1']);
    });

    testWidgets('그 프로젝트 세션들의 작업 폴더 모음이 바뀌면 다시 읽는다. 상태만 바뀌면 다시 읽지 않는다', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')]);
      await open(tester, 'obsa1111');
      await settle(tester);
      expect(c.gitCalls, hasLength(1));
      c.board.apply(SessionUpserted(session('obsa1111', status: Status.needsInput, pending: const InputPending('?'))));
      c.debugSet();
      await settle(tester);
      expect(c.gitCalls, hasLength(1));
      c.board.apply(SessionUpserted(session('obsn9999', workspace: r'C:\git\app-new')));
      c.debugSet();
      await settle(tester);
      expect(c.gitCalls, hasLength(1), reason: '세션이 몰려 생길 때 git을 몰아 부르지 않게 잠깐 모은다');
      await tester.pump(const Duration(milliseconds: 1500));
      await settle(tester);
      expect(c.gitCalls, hasLength(2));
    });

    for (final lang in AppLanguage.values) {
      for (final light in [false, true]) {
        testWidgets('넘치지 않는다 ${lang.name} ${light ? 'light' : 'dark'}', (tester) async {
          setLanguage(lang);
          addTearDown(() => setLanguage(AppLanguage.ko));
          final t = ThemeController(SettingsStore(null));
          await t.setChoice(light ? ThemeChoice.light : ThemeChoice.dark);
          final long = 'feat/${'very-long-branch-name-' * 6}';
          await pumpWithGit(
            tester,
            theme: t,
            sessions: [session('obsa1111'), session('obsb2222', workspace: 'C:/git/${'deep/' * 20}wt')],
            git: summary(trees: [
              const Worktree(path: 'C:/git/app', branch: 'main'),
              Worktree(path: 'C:/git/${'deep/' * 20}wt', branch: long),
              const Worktree(path: 'C:/git/app-x', head: 'abc1234def0', detached: true),
            ]),
          );
          await open(tester, 'obsa1111');
          await settle(tester);
          expect(panel, findsOneWidget);
          await hover(tester, card('C:/git/app-x'));
          expect(find.byKey(ValueKey('wt-start-${pathKey('C:/git/app-x')}')), findsOneWidget, reason: '세션이 없는 app-x만');
          await hover(tester, card('C:/git/${'deep/' * 20}wt'));
          expect(find.byKey(ValueKey('wt-start-${pathKey('C:/git/${'deep/' * 20}wt')}')), findsNothing);
          expectClean(tester);
        });
      }
    }
  });

  group('파일 탭', () {
    testWidgets('[파일] 탭: 지금 세션 workspace로 목록을 읽고 git은 부르지 않는다. 폴더 먼저, 처음엔 접힘', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')], tab: RightPanelTab.files);
      await open(tester, 'obsa1111');
      await settle(tester);
      expect(c.fileCalls, [('p1', r'C:\git\app')]);
      expect(c.gitCalls, isEmpty);
      final ys = [for (final p in ['docs', 'src', 'README.md']) tester.getTopLeft(row(p)).dy];
      expect(ys, orderedEquals([...ys]..sort()));
      expect(row('src/main.rs'), findsNothing);
      await tester.tap(row('src'));
      await settle(tester);
      expect(row('src/main.rs'), findsOneWidget);
      expect(row('src/ui'), findsOneWidget);
      expect(row('src/ui/view.dart'), findsNothing);
      await tester.tap(row('src'));
      await settle(tester);
      expect(row('src/main.rs'), findsNothing);
    });

    testWidgets('처음 탭은 [파일]이다', (tester) async {
      final c = await pumpApp(tester, sessions: [session('obsa1111')]);
      expect(c.rightPanelTab, RightPanelTab.files);
    });

    testWidgets('탭을 바꾸면 그 탭만 읽고, 고른 탭은 컨트롤러에 남는다. [새로고침]은 지금 탭을 다시 읽는다', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')], tab: RightPanelTab.files);
      await open(tester, 'obsa1111');
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('right-panel-tab-worktrees')));
      await settle(tester);
      expect(c.rightPanelTab, RightPanelTab.worktrees);
      expect(c.gitCalls, ['p1']);
      expect(card('C:/git/app-api'), findsOneWidget);
      // 탭에 worktree 수를 붙이지 않는다(메인 폴더만 있으면 0이라 헷갈림, 2026-12-19).
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('right-panel-tab-worktrees')),
          matching: find.byWidgetPredicate((w) => w is Text && RegExp(r'^\d+$').hasMatch(w.data ?? '')),
        ),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('right-panel-tab-files')));
      await settle(tester);
      expect(c.fileCalls, hasLength(1), reason: '같은 root는 다시 읽지 않는다');
      await tester.tap(find.byKey(const ValueKey('right-panel-refresh')));
      await settle(tester);
      expect(c.fileCalls, hasLength(2));
      expect(c.gitCalls, ['p1']);
    });

    testWidgets('[@ 세션에 넣기]: owned working 세션 터미널에 `@경로 `만 보낸다(Enter 없음)', (tester) async {
      windows();
      final c = await pumpWithGit(tester, sessions: [owned('taga1111')], tab: RightPanelTab.files);
      final sent = connectFakeSocket(c);
      await open(tester, 'taga1111');
      await settle(tester);
      await hover(tester, row('README.md'));
      await tester.tap(mentionIn(row('README.md')));
      await settle(tester);
      expect(inputs(sent, 'taga1111'), ['@README.md ']);
    });

    testWidgets('응답을 기다리는 중·공백 경로는 비활성이라 눌러도 보내지 않는다. 끝난 세션에는 버튼이 없다', (tester) async {
      windows();
      final c = await pumpWithGit(
        tester,
        sessions: [owned('taga1111', status: Status.needsPermission), owned('tagb2222', status: Status.ended)],
        tab: RightPanelTab.files,
      );
      final sent = connectFakeSocket(c);
      await open(tester, 'taga1111');
      await settle(tester);
      await hover(tester, row('README.md'));
      expect(mentionIn(row('README.md')), findsOneWidget);
      await tester.tap(mentionIn(row('README.md')), warnIfMissed: false);
      await settle(tester);
      expect(inputs(sent, 'taga1111'), isEmpty);

      c.board.apply(SessionUpserted(owned('taga1111', status: Status.idle)));
      c.debugSet();
      await settle(tester);
      await tester.tap(row('docs'));
      await settle(tester);
      await hover(tester, row('docs/my notes.md'));
      await tester.tap(mentionIn(row('docs/my notes.md')), warnIfMissed: false);
      await settle(tester);
      expect(inputs(sent, 'taga1111'), isEmpty);

      c.openSession(c.board.byKey('tagb2222')!);
      await settle(tester);
      await hover(tester, row('README.md'));
      expect(mentionIn(row('README.md')), findsNothing);
      expect(find.descendant(of: row('README.md'), matching: find.byIcon(Icons.copy_rounded)), findsOneWidget);
    });

    testWidgets('파일을 누르면 시트에 줄 번호와 내용. 바이너리는 안내, 오류는 [다시 시도]', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')], tab: RightPanelTab.files);
      var fail = true;
      c.onFileContent = (_, path) async => switch (path) {
        'README.md' => const FileContent(path: 'README.md', content: '# hello\nline two\n'),
        'src/main.rs' when fail => throw const ApiException(400, 'file is ignored by git'),
        _ => const FileContent(path: 'x', skipped: 'binary'),
      };
      await open(tester, 'obsa1111');
      await settle(tester);
      await tester.tap(row('README.md'));
      await tester.pumpAndSettle();
      final sheet = find.byKey(const ValueKey('file-sheet'));
      expect(sheet, findsOneWidget);
      // 마크다운은 처음에 [보기], [원문]을 누르면 줄 번호와 원문.
      expect(find.byKey(const ValueKey('file-sheet-markdown')), findsOneWidget);
      expect(find.descendant(of: sheet, matching: find.text('hello')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('file-sheet-view-source')));
      await tester.pumpAndSettle();
      expect(find.descendant(of: sheet, matching: find.text('# hello')), findsOneWidget);
      expect(find.descendant(of: sheet, matching: find.text('line two')), findsOneWidget);
      expect(find.descendant(of: sheet, matching: find.text('2')), findsOneWidget);
      expect(find.descendant(of: sheet, matching: find.text('3')), findsNothing, reason: '끝 빈 줄은 줄로 치지 않는다');
      await tester.tap(find.byKey(const ValueKey('file-sheet-close')));
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);

      await tester.tap(row('src'));
      await settle(tester);
      await tester.tap(row('src/main.rs'));
      await tester.pumpAndSettle();
      expect(find.text(ko.fileLoadFailed('file is ignored by git')), findsOneWidget);
      fail = false;
      await tester.tap(find.byKey(const ValueKey('file-sheet-retry')));
      await tester.pumpAndSettle();
      expect(find.text(ko.fileSkippedBinary), findsOneWidget);
      expect(c.contentCalls, ['README.md', 'src/main.rs', 'src/main.rs']);
    });

    testWidgets('바뀐 파일은 점, 그 폴더는 흐린 점. [바뀐 것만]은 바뀐 파일만 평평하게, 검색도 그 안에서', (tester) async {
      await pumpWithGit(
        tester,
        sessions: [session('obsa1111')],
        tab: RightPanelTab.files,
        changed: ['README.md', 'src/ui/view.dart'],
      );
      await open(tester, 'obsa1111');
      await settle(tester);
      Finder dot(String path) => find.descendant(of: row(path), matching: find.byKey(const ValueKey('file-changed')));
      expect([for (final p in ['README.md', 'src', 'docs']) dot(p).evaluate().length], [1, 1, 0]);
      final toggle = find.byKey(const ValueKey('files-changed-only'));
      expect(find.descendant(of: toggle, matching: find.text('2')), findsOneWidget);

      await tester.tap(toggle);
      await settle(tester);
      expect(row('src/ui/view.dart'), findsOneWidget);
      expect(row('README.md'), findsOneWidget);
      expect(row('src'), findsNothing, reason: '폴더 없이 평평하게');
      expect(row('docs/my notes.md'), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('files-search')), 'readme');
      await settle(tester);
      expect(row('README.md'), findsOneWidget);
      expect(row('src/ui/view.dart'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('files-search-clear')));
      await tester.tap(toggle);
      await settle(tester);
      expect(row('src'), findsOneWidget);
      expect(row('src/ui/view.dart'), findsNothing, reason: '트리로 돌아온다');
    });

    group('diff 리뷰 목록 (M6.2)', () {
      DiffList diffList({String? base = 'origin/develop'}) => DiffList(
        root: r'C:\git\app',
        base: base,
        auto: true,
        candidates: const ['origin/develop', 'origin/main'],
        files: const [
          DiffEntry(path: 'src/a.rs', status: 'modified', added: 48, removed: 3),
          DiffEntry(path: 'committed.rs', status: 'added', added: 20),
        ],
      );

      Future<FakeController> pumpDiff(WidgetTester tester, {Status status = Status.working}) async {
        final c = await pumpWithGit(
          tester,
          sessions: [session('obsa1111', status: status)],
          tab: RightPanelTab.files,
          changed: const [],
        );
        c.onDiff = (root, base) async => diffList(base: base ?? 'origin/develop');
        await open(tester, 'obsa1111');
        await settle(tester);
        return c;
      }

      Finder diffRow(String path) => find.byKey(ValueKey('diff-file-$path'));
      final toggle = find.byKey(const ValueKey('files-changed-only'));

      testWidgets('커밋한 변경만 있어도 [바뀐 것만]이 보이고, 켜면 기준 대비 파일과 +N −M, 비교 기준', (tester) async {
        await pumpDiff(tester);
        expect(find.descendant(of: toggle, matching: find.text('2')), findsOneWidget);
        await tester.tap(toggle);
        await settle(tester);
        expect(diffRow('src/a.rs'), findsOneWidget);
        expect(diffRow('committed.rs'), findsOneWidget);
        expect(find.descendant(of: diffRow('src/a.rs'), matching: find.text('+48')), findsOneWidget);
        expect(find.descendant(of: diffRow('src/a.rs'), matching: find.text('−3')), findsOneWidget);
        expect(find.text(ko.diffVsBase('origin/develop')), findsOneWidget);
        expectClean(tester);
      });

      testWidgets('비교 기준 글자를 누르면 후보 메뉴, 고르면 그 기준으로 다시 읽는다', (tester) async {
        final c = await pumpDiff(tester);
        await tester.tap(toggle);
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('diff-base')));
        await settle(tester);
        await tester.tap(find.text('origin/main').last);
        await settle(tester);
        expect(c.diffCalls.last.$2, 'origin/main');
        expect(c.review.baseOverride(r'C:\git\app'), 'origin/main');
      });

      testWidgets('고른 기준에서 바뀐 파일이 0개여도 기준 메뉴로 돌아갈 수 있다', (tester) async {
        final c = await pumpDiff(tester);
        await tester.tap(toggle);
        await settle(tester);
        c.onDiff = (root, base) async => base == 'HEAD'
            ? const DiffList(root: r'C:\git\app', auto: false, candidates: ['origin/develop'], files: [])
            : diffList(base: base ?? 'origin/develop');
        await tester.tap(find.byKey(const ValueKey('diff-base')));
        await settle(tester);
        await tester.tap(find.text(ko.diffUncommitted).last);
        await settle(tester);
        expect(toggle, findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('diff-base')));
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('diff-base-auto')));
        await settle(tester);
        expect(c.review.baseOverride(r'C:\git\app'), isNull);
        expect(diffRow('src/a.rs'), findsOneWidget);
      });

      testWidgets('세션이 일을 마치면 diff 목록을 다시 읽는다', (tester) async {
        final c = await pumpDiff(tester);
        final before = c.diffCalls.length;
        c.debugApplyLive(SessionUpserted(session('obsa1111', status: Status.idle)));
        await settle(tester);
        expect(c.diffCalls.length, before + 1);
      });

      testWidgets('diff를 못 읽으면 한 줄로 알리고, 다시 읽으면 지운다. 옛 서버(404)는 알리지 않는다', (tester) async {
        final c = await pumpDiff(tester);
        final line = find.text(ko.diffLoadFailed);
        Future<void> finish() async {
          c.debugApplyLive(SessionUpserted(session('obsa1111', status: Status.working)));
          await settle(tester);
          c.debugApplyLive(SessionUpserted(session('obsa1111', status: Status.idle)));
          await settle(tester);
        }

        expect(line, findsNothing);
        c.onDiff = (root, base) async => throw TimeoutException('response_timeout');
        await finish();
        expect(line, findsOneWidget);
        c.onDiff = (root, base) async => diffList(base: 'origin/develop');
        await finish();
        expect(line, findsNothing);
        c.onDiff = (root, base) async => throw const ApiException(404, null);
        await finish();
        expect(line, findsNothing);
        expectClean(tester);
      });

      testWidgets('파일을 누르면 그 세션의 리뷰 화면을 연다', (tester) async {
        final c = await pumpDiff(tester);
        await tester.tap(toggle);
        await settle(tester);
        await tester.tap(diffRow('src/a.rs'));
        await settle(tester);
        expect(c.reviewOf('obsa1111')?.path, 'src/a.rs');
        expect(c.reviewOf('obsa1111')?.root, r'C:\git\app');
      });
    });

    testWidgets('옛 서버(changed 없음)·바뀐 파일 없음이면 점도 [바뀐 것만]도 없다', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')], tab: RightPanelTab.files);
      await open(tester, 'obsa1111');
      await settle(tester);
      expect(find.byKey(const ValueKey('files-changed-only')), findsNothing);
      expect(find.byKey(const ValueKey('file-changed')), findsNothing);
      c.onFiles = (_, root) async => FileListing(root: root, files: const ['a.txt'], changed: const []);
      await tester.tap(find.byKey(const ValueKey('right-panel-refresh')));
      await settle(tester);
      expect(row('a.txt'), findsOneWidget);
      expect(find.byKey(const ValueKey('files-changed-only')), findsNothing);
    });

    testWidgets('그림은 원본을 받아 보여 주고 머리에 크기. 413은 안내, 그림은 내용 API를 부르지 않는다', (tester) async {
      final c = await pumpWithGit(
        tester,
        sessions: [session('obsa1111')],
        tab: RightPanelTab.files,
        files: const ['logo.png', 'huge.png'],
      );
      final png = Uint8List(24)
        ..setAll(0, const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        ..setAll(16, const [0, 0, 0x01, 0x40, 0, 0, 0, 0xF0]);
      c.onFileRaw = (path) async => path == 'huge.png' ? throw const ApiException(413, 'file is too large') : png;
      await open(tester, 'obsa1111');
      await settle(tester);
      await tester.tap(row('logo.png'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('file-sheet-image')), findsOneWidget);
      final head = tester.widget<Text>(find.byKey(const ValueKey('file-sheet-path')));
      expect(head.textSpan!.toPlainText(), 'logo.png  ·  320×240 · 24 B');
      await tester.tap(find.byKey(const ValueKey('file-sheet-close')));
      await tester.pumpAndSettle();

      await tester.tap(row('huge.png'));
      await tester.pumpAndSettle();
      expect(find.text(ko.fileImageTooLarge), findsOneWidget);
      expect(c.rawCalls, ['logo.png', 'huge.png']);
      expect(c.contentCalls, isEmpty);
    });

    testWidgets('파일 이름 검색: 받은 목록을 거르고(서버 다시 안 부름), 결과를 누르면 시트. 지우면 트리로', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')], tab: RightPanelTab.files);
      c.onFileContent = (_, path) async => FileContent(path: path, content: 'x');
      await open(tester, 'obsa1111');
      await settle(tester);
      await tester.enterText(find.byKey(const ValueKey('files-search')), 'VIEW');
      await settle(tester);
      expect(find.byKey(const ValueKey('files-search-results')), findsOneWidget);
      expect(row('src/ui/view.dart'), findsOneWidget, reason: '접힌 폴더 안 파일도 찾는다');
      expect(row('README.md'), findsNothing);
      expect(c.fileCalls, hasLength(1));
      await tester.tap(row('src/ui/view.dart'));
      await tester.pumpAndSettle();
      expect(c.contentCalls, ['src/ui/view.dart']);
      await tester.tap(find.byKey(const ValueKey('file-sheet-close')));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const ValueKey('files-search')), 'zzz');
      await settle(tester);
      expect(find.text(ko.filesNoMatch), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('files-search-clear')));
      await settle(tester);
      expect(row('README.md'), findsOneWidget);
      expect(row('src/ui/view.dart'), findsNothing, reason: '트리로 돌아가면 다시 접혀 있다');
    });

    testWidgets('목록이 많으면 잘림 안내. root가 이 프로젝트 worktree가 아니면(400) 안내 한 줄', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('obsa1111')], tab: RightPanelTab.files, truncated: true);
      await open(tester, 'obsa1111');
      await settle(tester);
      expect(find.byKey(const ValueKey('files-truncated')), findsOneWidget);
      c.onFiles = (_, _) async => throw const ApiException(400, 'root is not a worktree of this project');
      await tester.tap(find.byKey(const ValueKey('right-panel-refresh')));
      await settle(tester);
      expect(find.text(ko.filesNotWorktree), findsOneWidget);
    });

    for (final lang in AppLanguage.values) {
      testWidgets('넘치지 않는다 ${lang.name}', (tester) async {
        setLanguage(lang);
        addTearDown(() => setLanguage(AppLanguage.ko));
        final long = '${'very-long-folder-name-' * 4}/${'deep/' * 12}file-with-a-very-long-name.dart';
        await pumpWithGit(
          tester,
          sessions: [session('obsa1111', branch: 'feat/${'very-long-branch-' * 6}')],
          tab: RightPanelTab.files,
          files: [long, 'a-file-with-a-rather-long-name-${'x' * 40}.txt'],
          changed: ['a-file-with-a-rather-long-name-${'x' * 40}.txt'],
          truncated: true,
        );
        await open(tester, 'obsa1111', name: 'feat/${'very-long-branch-' * 6}');
        await settle(tester);
        await hover(tester, find.byKey(ValueKey('file-a-file-with-a-rather-long-name-${'x' * 40}.txt')));
        expectClean(tester);
      });
    }
  });


  // M6.9 피드백 (DESIGN.md 13장 2026-12-01): worktree는 대시보드가 아니라 "전체 세션" 보드의 오른쪽 패널에서 본다.
  group('보드의 worktree 패널', () {
    // 2026-12-02 (M6.1 "모든 프로젝트 보기"): 전체 세션이면 프로젝트 고르기 없이 모든 프로젝트를 묶어 보인다.
    GitSummary trees(List<Worktree> ws) =>
        GitSummary(branch: 'main', worktrees: ws, changedFiles: 0, recentCommits: const []);
    final appTrees = trees(const [
      Worktree(path: 'C:/git/app', branch: 'main'),
      Worktree(path: 'C:/git/app-login', branch: 'feat/login'),
    ]);
    final webTrees = trees(const [
      Worktree(path: 'C:/git/web', branch: 'main'),
      Worktree(path: 'C:/git/web-x', branch: 'feat/x'),
    ]);
    Finder group(String id) => find.byKey(ValueKey('wt-group-$id'));

    /// 프로젝트마다 다른 worktree를 주고 [새로고침]으로 다시 읽는다.
    Future<void> perProject(WidgetTester tester, FakeController c, {GitSummary? web}) async {
      c.onGit = (id) async => id == 'p1' ? appTrees : (web ?? webTrees);
      await tester.tap(find.byKey(const ValueKey('right-panel-refresh')));
      await settle(tester);
    }

    testWidgets('전체 세션: 프로젝트 고르기 없이 모든 프로젝트의 worktree를 프로젝트별로 보인다', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('a1')], keepBoardGit: true);
      expect(c.focused, isNull);
      expect(panel, findsOneWidget);
      expect(find.byKey(const ValueKey('right-panel-tab-files-option')), findsNothing, reason: '세션이 없어 [파일] 탭은 없다');
      expect(find.byKey(const ValueKey('right-panel-project')), findsNothing, reason: '프로젝트 고르기는 없다');
      expect(c.gitCalls.toSet(), {'p1', 'p2'});
      await perProject(tester, c);
      expect(group('p1'), findsOneWidget);
      expect(group('p2'), findsOneWidget);
      expect(card('C:/git/app-login'), findsOneWidget);
      expect(card('C:/git/web-x'), findsOneWidget);
      expect(card('C:/git/app'), findsOneWidget, reason: '세션(a1)이 있는 메인 폴더는 보인다');
      expect(card('C:/git/web'), findsNothing, reason: '세션 없는 메인 폴더는 없다');
    });

    testWidgets('작업 폴더가 바뀐 프로젝트만 1.5초 모았다가 다시 읽고, 나머지는 읽은 것을 그대로 둔다', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('a1'), session('b1', project: 'p2')], keepBoardGit: true);
      await perProject(tester, c);
      expect(card('C:/git/app-login'), findsOneWidget);
      c.gitCalls.clear();
      for (final (i, id) in ['n1', 'n2', 'n3'].indexed) {
        c.board.apply(SessionUpserted(session(id, project: 'p2', workspace: 'C:/git/web-$i')));
        c.debugSet();
        await tester.pump(const Duration(milliseconds: 500));
      }
      expect(c.gitCalls, isEmpty, reason: '바뀌는 동안은 기다린다');
      await tester.pump(const Duration(milliseconds: 1500));
      await settle(tester);
      expect(c.gitCalls, ['p2']);
      expect(card('C:/git/app-login'), findsOneWidget, reason: 'p1은 읽은 것을 그대로 보인다');
      expect(card('C:/git/web-x'), findsOneWidget);

      c.gitCalls.clear();
      await tester.tap(find.byKey(const ValueKey('right-panel-refresh')));
      await settle(tester);
      expect(c.gitCalls.toSet(), {'p1', 'p2'}, reason: '[새로고침]은 모두 다시 읽는다');
    });

    testWidgets('모든 프로젝트: 지금 칸 없음, 묶음 안에서 정리 가능이 맨 아래, 윗줄에 합계와 [모두 정리]', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('a1')], keepBoardGit: true);
      c.onGit = (id) async => id == 'p1'
          ? trees(const [
              Worktree(path: 'C:/git/app', branch: 'main'),
              Worktree(path: 'C:/git/app-a', branch: 'a'),
              Worktree(path: 'C:/git/app-b', branch: 'b'),
            ])
          : webTrees;
      c.onCleanable = (id) async => id == 'p1' ? ['C:/git/app-a'] : <String>[];
      await tester.tap(find.byKey(const ValueKey('right-panel-refresh')));
      await settle(tester);
      expect(find.byKey(const ValueKey('wt-now')), findsNothing);
      expect(find.byKey(const ValueKey('wt-sec-active')), findsNothing, reason: '하위 묶음 머리줄은 없다');
      expect(tester.getTopLeft(card('C:/git/app-b')).dy, lessThan(tester.getTopLeft(card('C:/git/app-a')).dy));
      expect(find.text(ko.rpCleanableCount(1)), findsOneWidget);
      expect(find.byKey(const ValueKey('wt-cleanup-all')), findsOneWidget);
      expect(find.byKey(const ValueKey('right-panel-new-worktree')), findsOneWidget, reason: '보드에서도 [+]');
    });

    testWidgets('모든 프로젝트: 정리 가능이 0개여도 윗줄 합계와 [모두 정리]가 남는다', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('a1')]);
      await perProject(tester, c);
      expect(find.text(ko.rpCleanableCount(0)), findsOneWidget);
      expect(find.byKey(const ValueKey('wt-cleanup-all')), findsOneWidget);
    });

    testWidgets('메인 폴더 말고 worktree가 없는 프로젝트는 묶음이 없다', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('a1')]);
      await perProject(tester, c, web: trees(const [Worktree(path: 'C:/git/web', branch: 'main')]));
      expect(group('p1'), findsOneWidget);
      expect(group('p2'), findsNothing);
      expect(find.byKey(const ValueKey('wt-empty')), findsNothing);
    });

    testWidgets('묶음 머리줄을 누르면 접고 다시 누르면 편다', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('a1')]);
      await perProject(tester, c);
      await tester.tap(group('p1'));
      await settle(tester);
      expect(card('C:/git/app-login'), findsNothing);
      expect(card('C:/git/web-x'), findsOneWidget);
      await tester.tap(group('p1'));
      await settle(tester);
      expect(card('C:/git/app-login'), findsOneWidget);
    });

    testWidgets('[모두 정리]는 모든 프로젝트 합계이고 프로젝트·경로마다 차례로 부른다', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('a1')]);
      c.onCleanable = (id) async => id == 'p1' ? ['C:/git/app-login'] : ['C:/git/web-x'];
      c.onRemove = (_) async => const WorktreeRemoved(branch: 'b', branchDeleted: true);
      await perProject(tester, c);
      expect(find.text(ko.rpCleanableCount(2)), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('wt-cleanup-all')));
      await tester.pumpAndSettle();
      expect(find.textContaining(ko.rpCleanupAllConfirm(2)), findsOneWidget);
      expect(find.textContaining('C:/git/web-x'), findsWidgets, reason: '확인 창에 경로');
      await tester.tap(find.byKey(const ValueKey('confirm-ok')));
      await tester.pumpAndSettle();
      expect(c.worktreeOps, [('remove', 'C:/git/app-login'), ('remove', 'C:/git/web-x')]);
      expect(c.removeProjects, ['p1', 'p2']);
      expect(find.textContaining(ko.rpCleanedAll(2)), findsOneWidget);
    });

    testWidgets('사이드바에서 프로젝트를 고르면 그 프로젝트만 보인다', (tester) async {
      final c = await pumpWithGit(tester, sessions: [session('a1'), session('b1', project: 'p2')], keepBoardGit: true);
      c.setFilter(const ProjectFilter('p2'));
      await settle(tester);
      await perProject(tester, c);
      expect(c.gitCalls.last, 'p2');
      expect(card('C:/git/web-x'), findsOneWidget);
      expect(card('C:/git/app-login'), findsNothing);
      expect(group('p2'), findsNothing, reason: '프로젝트 하나면 묶음 머리줄 없이 예전 모양');
    });

    testWidgets('접으면 줄만 남고, 줄을 누르면 다시 편다', (tester) async {
      await pumpWithGit(tester, sessions: [session('a1')]);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('right-panel-close')));
      await settle(tester);
      expect(panel, findsNothing);
      expect(rail, findsOneWidget);
      await tester.tap(rail);
      await settle(tester);
      expect(panel, findsOneWidget);
    });

    testWidgets('좁은 창(820)은 처음에 접혀 있고 넘치지 않는다', (tester) async {
      await pumpWithGit(tester, sessions: [session('a1')], size: const Size(820, 640));
      await settle(tester);
      expect(panel, findsNothing);
      expect(rail, findsOneWidget);
      await tester.tap(rail);
      await settle(tester);
      expect(panel, findsOneWidget);
      expectClean(tester);
      expect(find.byKey(const ValueKey('right-panel-close')), findsNothing, reason: '접기 버튼은 줄 하나');
      expectRailArrow(tester, Icons.chevron_right);
    });
  });
}
