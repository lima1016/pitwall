// 사이드바 맨 위 화면 메뉴와 Jira 화면의 사이드바 하나 (spec 2026-12-02-jira-easy §2.6·§12 2단계):
// [세션 · 대시보드 · Jira] 세 줄, 지금 화면 강조, 누르면 화면 전환, Jira 줄의 안 읽은 수 배지, 상단 바에는 버튼이 없다.
// Jira 화면에서는 사이드바 자리에 Jira 메뉴가 들어가고(칸이 하나 더 생기지 않는다), 나오면 프로젝트 목록과 함께
// 작업 공간 컨트롤러를 버린다. 라이트·다크, 한·영, 1280·900 폭에서 넘치지 않는다.

import 'dart:ui' show Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/i18n/en.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/ui/jira/jira_common.dart' show JiraMark;
import 'package:pitwall_app/ui/jira/jira_nav.dart';
import 'package:pitwall_app/ui/jira_view.dart';
import 'package:pitwall_app/ui/sidebar.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/top_bar.dart';

import '../state/jira_fake.dart';
import '../widget_test.dart' show FakeController, pumpApp, session;
import 'language_test.dart' show expectClean;

final sessionsRow = find.byKey(const ValueKey('view-sessions'));
final dashboardRow = find.byKey(const ValueKey('view-dashboard'));
final jiraRow = find.byKey(const ValueKey('view-jira'));

/// Jira 계정이 있고 작업 공간 API도 있는 앱.
Future<(FakeController, FakeWorkspaceApi)> pumpWithJira(
  WidgetTester tester, {
  int unread = 0,
  Size size = const Size(1400, 900),
  ThemeController? theme,
}) async {
  final api = FakeWorkspaceApi();
  final c = await pumpApp(
    tester,
    size: size,
    theme: theme,
    sessions: [session('work1111')],
    setup: (c) {
      c.jira.hasJira = true;
      c.jira.onUnread(unread);
      c.jiraWorkspaceApiOverride = api;
    },
  );
  await tester.pump();
  return (c, api);
}

bool selected(WidgetTester tester, Finder row) =>
    tester.getSemantics(row).flagsCollection.isSelected == Tristate.isTrue;

void main() {
  for (final choice in [PaletteChoice.pit, PaletteChoice.pi, PaletteChoice.coni]) {
    testWidgets('${choice.name} 발자국과 강조색이 Jira에도 이어지고 배경을 끄면 발자국이 사라진다', (tester) async {
      final theme = ThemeController(SettingsStore(null));
      await theme.setPalette(choice);
      await pumpWithJira(tester, theme: theme);
      final trail = find.byKey(const ValueKey('sidebar-paw-trail'));
      for (final row in [sessionsRow, dashboardRow, jiraRow]) {
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(trail, findsOneWidget);
        expect(tester.getRect(find.byType(Sidebar)).contains(tester.getCenter(trail)), isTrue);
      }
      final mine = find.byKey(const ValueKey('jira-nav-mine-assigned'));
      await tester.tap(mine);
      await tester.pumpAndSettle();
      final accent = tester.element(mine).pal.accent;
      expect(find.descendant(of: mine, matching: find.byIcon(Icons.pets)), findsOneWidget);
      expect(tester.widget<Text>(find.text('PW-1').first).style!.color, accent);
      await tester.tap(find.byKey(const ValueKey('jira-row-PW-1')));
      await tester.pumpAndSettle();
      final detail = find.byKey(const ValueKey('jira-detail-pane'));
      final scene = find.byKey(const ValueKey('pet-scenery'));
      expect(detail, findsOneWidget);
      expect(scene, findsOneWidget);
      expect(tester.getRect(scene).right, lessThanOrEqualTo(tester.getRect(detail).left));
      await theme.setArt(false);
      await tester.pumpAndSettle();
      expect(trail, findsNothing);
      expect(find.byKey(const ValueKey('pet-scenery')), findsNothing);
      await theme.setPalette(PaletteChoice.basic);
      await theme.setArt(true);
      await tester.pumpAndSettle();
      expect(trail, findsNothing);
      expect(tester.widget<Text>(find.text('PW-1').first).style!.color, jiraBlue);
      expectClean(tester);
    });
  }

  for (final choice in [ThemeChoice.light, ThemeChoice.dark]) {
    testWidgets('그랑프리 ${choice.name}에서 사이드바 전체 높이에 반투명 바탕과 구분선을 유지한다', (tester) async {
      final theme = ThemeController(SettingsStore(null));
      await theme.setPalette(PaletteChoice.grandPrix);
      await theme.setChoice(choice);
      await pumpWithJira(tester, theme: theme);
      final sidebar = find.byType(Sidebar);
      for (final row in [sessionsRow, dashboardRow, jiraRow]) {
        await tester.tap(row);
        await tester.pumpAndSettle();
        final p = tester.element(sidebar).pal;
        final frame = find.descendant(
          of: sidebar,
          matching: find.byWidgetPredicate((w) => w is Container && w.constraints?.maxWidth == Sidebar.width),
        ).first;
        final box = tester.widget<Container>(frame).decoration! as BoxDecoration;
        expect(box.color, p.panelFill);
        expect(box.color!.a, lessThan(1));
        expect(box.border, Border(right: BorderSide(color: p.line)));
        expect(tester.getSize(frame).height, tester.getSize(sidebar).height);
      }
    });
  }


  testWidgets('대시보드에서는 전체 세션 강조가 사라지고 보드로 돌아오면 복원된다', (tester) async {
    await pumpApp(tester);
    final all = find.byKey(const ValueKey('project-all'));
    expect(selected(tester, all), isTrue);
    await tester.tap(dashboardRow);
    await tester.pumpAndSettle();
    expect(selected(tester, all), isFalse);
    await tester.tap(all);
    await tester.pumpAndSettle();
    expect(selected(tester, all), isTrue);
    expect(selected(tester, sessionsRow), isTrue);
  });

  testWidgets('연결되면 사이드바 맨 위에 세션·대시보드 두 줄. Jira 계정이 없으면 Jira 줄이 없다', (tester) async {
    await pumpApp(tester);
    expect(find.descendant(of: find.byType(Sidebar), matching: sessionsRow), findsOneWidget);
    expect(find.descendant(of: find.byType(Sidebar), matching: dashboardRow), findsOneWidget);
    expect(jiraRow, findsNothing);
    // 맨 위: 메뉴가 "프로젝트" 제목보다 위에 있다.
    expect(tester.getRect(sessionsRow).top, lessThan(tester.getRect(find.text(ko.projectsTitle)).top));
    expect(tester.getRect(sessionsRow).bottom, lessThanOrEqualTo(tester.getRect(dashboardRow).top));
  });

  testWidgets('연결되지 않았으면 메뉴가 없다 (예전 상단 바 버튼과 같은 조건)', (tester) async {
    await pumpApp(tester, status: ConnectionStatus.serverDown);
    expect(sessionsRow, findsNothing);
    expect(dashboardRow, findsNothing);
    expect(jiraRow, findsNothing);
  });

  testWidgets('Jira 계정이 있으면 Jira 줄(파란 마름모)이 있고 안 읽은 수 배지가 붙는다', (tester) async {
    final (c, _) = await pumpWithJira(tester, unread: 3);
    expect(jiraRow, findsOneWidget);
    expect(find.descendant(of: jiraRow, matching: find.byType(JiraMark)), findsOneWidget);
    expect(find.descendant(of: jiraRow, matching: find.text('3')), findsOneWidget);
    c.jira.onUnread(0);
    await tester.pump();
    expect(find.descendant(of: jiraRow, matching: find.byKey(const ValueKey('jira-badge'))), findsNothing);
  });

  testWidgets('지금 화면을 강조하고 누르면 화면이 바뀐다', (tester) async {
    final (c, _) = await pumpWithJira(tester);
    expect(selected(tester, sessionsRow), isTrue);
    expect(selected(tester, dashboardRow), isFalse);

    await tester.tap(dashboardRow);
    await tester.pumpAndSettle();
    expect(c.view, AppView.dashboard);
    expect(selected(tester, dashboardRow), isTrue);
    expect(selected(tester, sessionsRow), isFalse);

    await tester.tap(jiraRow);
    await tester.pumpAndSettle();
    expect(c.view, AppView.jira);
    expect(selected(tester, jiraRow), isTrue);

    await tester.tap(sessionsRow);
    await tester.pumpAndSettle();
    expect(c.view, AppView.board);
    expect(selected(tester, sessionsRow), isTrue);
  });

  testWidgets('사이드바 머리(로고·칩 줄)에는 [대시보드]·[◆ Jira] 버튼이 없다', (tester) async {
    await pumpWithJira(tester, unread: 2);
    final bar = find.byType(SidebarHeader);
    expect(bar, findsOneWidget);
    expect(find.descendant(of: bar, matching: dashboardRow), findsNothing);
    expect(find.descendant(of: bar, matching: jiraRow), findsNothing);
    expect(find.descendant(of: bar, matching: find.text(ko.viewDashboard)), findsNothing);
    expect(find.descendant(of: bar, matching: find.text(ko.viewJira)), findsNothing);
    expect(find.descendant(of: bar, matching: find.byIcon(Icons.diamond)), findsNothing);
  });

  testWidgets('Jira 화면: 사이드바 자리에 Jira 메뉴 하나. 프로젝트 목록과 따로 생긴 칸이 없다', (tester) async {
    await pumpWithJira(tester);
    await tester.tap(jiraRow);
    await tester.pumpAndSettle();
    expect(find.byType(Sidebar), findsOneWidget);
    expect(find.byType(JiraNavPane), findsOneWidget, reason: 'Jira 메뉴는 한 칸');
    expect(find.descendant(of: find.byType(Sidebar), matching: find.byType(JiraNavPane)), findsOneWidget);
    expect(find.descendant(of: find.byType(JiraView), matching: find.byType(JiraNavPane)), findsNothing);
    // 메뉴 세 줄은 그대로 맨 위, 그 아래 Jira 메뉴. 프로젝트 목록은 없다.
    expect(find.descendant(of: find.byType(Sidebar), matching: jiraRow), findsOneWidget);
    expect(find.byKey(const ValueKey('project-all')), findsNothing);
    expect(find.byKey(const ValueKey('add-project')), findsNothing);
    expect(find.byKey(const ValueKey('jira-nav-mywork')), findsOneWidget);
    expect(tester.getRect(jiraRow).bottom, lessThan(tester.getRect(find.byKey(const ValueKey('jira-nav-mywork'))).top));
    // 사이드바 폭은 그대로고 가운데가 바로 옆에서 시작한다.
    final side = tester.getRect(find.byType(Sidebar));
    expect(side.width, Sidebar.width);
    expect(tester.getRect(find.byType(JiraView)).left, side.right);
    expectClean(tester);
  });

  testWidgets('Jira 메뉴를 누르면 가운데가 바뀐다 (같은 작업 공간)', (tester) async {
    final (_, api) = await pumpWithJira(tester);
    await tester.tap(jiraRow);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('jira-nav-mine-assigned')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('jira-row-PW-1')), findsOneWidget);
    expect(api.count('search'), greaterThan(0));
  });

  testWidgets('Jira 화면을 나오면 프로젝트 목록이 돌아오고 작업 공간 컨트롤러를 버린다', (tester) async {
    final (c, api) = await pumpWithJira(tester);
    await tester.tap(jiraRow);
    await tester.pumpAndSettle();
    final screen = tester.widget<JiraView>(find.byType(JiraView)).screen;
    expect(screen.disposed, isFalse);

    await tester.tap(sessionsRow);
    await tester.pumpAndSettle();
    expect(c.view, AppView.board);
    expect(find.byType(JiraNavPane), findsNothing);
    expect(find.byType(JiraView), findsNothing);
    expect(find.byKey(const ValueKey('project-all')), findsOneWidget);
    expect(screen.disposed, isTrue);
    // 닫은 뒤에는 아무것도 묻지 않는다 (타이머 없음).
    final calls = api.calls.length;
    await tester.pump(const Duration(minutes: 10));
    expect(api.calls.length, calls);

    // 다시 열면 새로 만든다.
    await tester.tap(jiraRow);
    await tester.pumpAndSettle();
    final again = tester.widget<JiraView>(find.byType(JiraView)).screen;
    expect(identical(again, screen), isFalse);
    expect(again.disposed, isFalse);
  });

  group('넘치지 않는다', () {
    for (final lang in AppLanguage.values) {
      for (final light in [false, true]) {
        for (final w in const [1280.0, 900.0]) {
          testWidgets('${lang.name} ${light ? 'light' : 'dark'} ${w.toInt()}', (tester) async {
            setLanguage(lang);
            addTearDown(() => setLanguage(AppLanguage.ko));
            final t = ThemeController(SettingsStore(null));
            await t.setChoice(light ? ThemeChoice.light : ThemeChoice.dark);
            await pumpWithJira(tester, unread: 120, size: Size(w, 800), theme: t);
            final s = lang == AppLanguage.en ? en : ko;
            expect(find.descendant(of: sessionsRow, matching: find.text(s.viewSessions)), findsOneWidget);
            expect(find.descendant(of: jiraRow, matching: find.text('99+')), findsOneWidget);
            expectClean(tester);
            await tester.tap(dashboardRow);
            await tester.pumpAndSettle();
            expectClean(tester);
            await tester.tap(jiraRow);
            await tester.pumpAndSettle();
            expectClean(tester);
          });
        }
      }
    }
  });
}
