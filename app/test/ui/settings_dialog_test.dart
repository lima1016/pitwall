// 설정 창 (DESIGN.md 8.1 "M6.0 UI 개편" 설정 창): 일반(테마·언어), 알림(읽기 전용), 서버, 연결된 계정(자리만).
// 상단 바의 테마·언어 전환은 여기로 옮겨 왔다. 펫 설정은 사이드바 아래쪽 빠른 패널에 있다(#30, test/pet/pet_quick_test.dart).

import 'dart:io';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/i18n/en.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/main.dart';
import 'package:pitwall_app/pet/pet_controller.dart';
import 'package:pitwall_app/pet/pet_menu.dart';
import 'package:pitwall_app/pet/pet_settings.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/settings_dialog.dart';

import '../pet/fakes.dart' show FakeBoard;
import '../pet/pet_widget_test.dart' show MemoryStore;
import '../widget_test.dart' show FakeController, FakeSupervisor, paletteOf, projects, pumpApp;
import 'language_test.dart' show expectClean, hangulTexts;

void main() {
  late Directory dir;
  late File config;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('pitwall_settings_');
    config = File('${dir.path}${Platform.pathSeparator}config.toml');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  // 켜진 펫은 계속 움직여 pumpAndSettle이 끝나지 않으므로 정해진 시간만 흘린다.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> openSettings(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('topbar-settings')));
    await settle(tester);
  }

  Future<void> section(WidgetTester tester, SettingsSection s) async {
    await tester.tap(find.byKey(ValueKey('settings-nav-${s.name}')));
    await settle(tester);
  }

  testWidgets('⚙를 누르면 설정 창: 왼쪽 목록 4개, 처음은 일반. Esc로 닫힌다', (tester) async {
    await pumpApp(tester);
    expect(find.byType(SettingsDialog), findsNothing);
    await openSettings(tester);
    expect(find.byType(SettingsDialog), findsOneWidget);
    for (final label in [ko.settingsGeneral, ko.settingsNotify, ko.settingsServer, ko.settingsAccounts]) {
      expect(find.descendant(of: find.byKey(const ValueKey('settings-nav')), matching: find.text(label)), findsOneWidget);
    }
    expect(find.text(ko.themeLabel), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsDialog), findsNothing);
  });

  testWidgets('칸마다 제목 아래 설명, 줄은 제목 있는 묶음 카드로 나뉜다', (tester) async {
    await pumpApp(tester);
    await openSettings(tester);
    expect(find.text(ko.settingsGeneralDesc), findsOneWidget);
    // 테스트 셸에는 업데이트 컨트롤러가 없어 업데이트 묶음은 없다.
    for (final g in ['appearance', 'claude']) {
      expect(find.byKey(ValueKey('settings-group-$g')), findsOneWidget, reason: g);
    }
    Finder inGroup(String g, Finder f) => find.descendant(of: find.byKey(ValueKey('settings-group-$g')), matching: f);
    expect(inGroup('appearance', find.text(ko.themeLabel)), findsOneWidget);
    expect(inGroup('claude', find.byKey(const ValueKey('settings-claude'))), findsOneWidget);
    await section(tester, SettingsSection.notify);
    expect(find.text(ko.settingsNotifyDesc), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-group-notify')), findsOneWidget);
    await section(tester, SettingsSection.server);
    expect(find.text(ko.settingsServerDesc), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-group-server')), findsOneWidget);
  });

  testWidgets('고른 칸은 brand 막대로 표시된다', (tester) async {
    await pumpApp(tester);
    await openSettings(tester);
    expect(find.byKey(const ValueKey('settings-nav-mark-general')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-nav-mark-server')), findsNothing);
    await section(tester, SettingsSection.server);
    expect(find.byKey(const ValueKey('settings-nav-mark-general')), findsNothing);
    expect(find.byKey(const ValueKey('settings-nav-mark-server')), findsOneWidget);
  });

  testWidgets('상단 바에는 테마·언어 전환과 펫 버튼이 없다', (tester) async {
    await pumpApp(tester);
    expect(find.text(ko.themeLight), findsNothing);
    expect(find.byKey(const ValueKey('language-en')), findsNothing);
    expect(find.byKey(const ValueKey('pet-menu')), findsNothing);
  });

  testWidgets('일반: 테마 [시스템] [라이트] [다크]를 누르면 바로 바뀐다', (tester) async {
    final theme = ThemeController(SettingsStore(null));
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await pumpApp(tester, theme: theme);
    await openSettings(tester);
    expect(paletteOf(tester), same(Palette.dark));
    await tester.tap(find.byKey(const ValueKey('theme-light')));
    await tester.pumpAndSettle();
    expect(theme.choice, ThemeChoice.light);
    expect(paletteOf(tester), same(Palette.light));
    await tester.tap(find.byKey(const ValueKey('theme-dark')));
    await tester.pumpAndSettle();
    expect(paletteOf(tester), same(Palette.dark));
    await tester.tap(find.byKey(const ValueKey('theme-system')));
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(paletteOf(tester), same(Palette.light));
  });

  testWidgets('일반: 언어를 바꾸면 열린 설정 창과 앱 전체가 바로 영어', (tester) async {
    final file = File('${dir.path}${Platform.pathSeparator}app_settings.json');
    final lang = LanguageController(SettingsStore(file), systemLocale: () => const Locale('ko'));
    await pumpApp(tester, language: lang);
    await openSettings(tester);
    await tester.tap(find.byKey(const ValueKey('language-en')));
    await tester.pump();
    expect(lang.choice, LanguageChoice.en);
    expect(find.text(en.settingsGeneral), findsWidgets);
    expect(find.text(en.projectsAll), findsOneWidget);
    expect(hangulTexts(tester), ['한국어'], reason: '언어 이름 말고는 한글이 남지 않는다');
  });

  testWidgets('언어 컨트롤러가 없으면(테스트 셸) 언어 줄이 없다', (tester) async {
    await pumpApp(tester);
    await openSettings(tester);
    expect(find.text(ko.languageLabel), findsNothing);
  });

  testWidgets('펫 칸이 없다: 펫 컨트롤러가 있어도 설정 창에 펫 항목·설정 UI가 없다 (#30)', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = FakeController();
    addTearDown(c.dispose);
    c.board.replace(projects, const []);
    c.debugSet(status: ConnectionStatus.open);
    final board = FakeBoard();
    final pet = PetController(board: board, store: MemoryStore(const PetSettings(enabled: true)));
    addTearDown(() {
      pet.dispose();
      board.dispose();
    });
    await tester.pumpWidget(PitwallApp(controller: c, theme: ThemeController(SettingsStore(null)), pet: pet));
    await openSettings(tester);
    expect(find.byKey(const ValueKey('settings-nav-pet')), findsNothing);
    expect(SettingsSection.values.map((s) => s.name), isNot(contains('pet')));
    for (final s in SettingsSection.values) {
      await section(tester, s);
      expect(find.descendant(of: find.byType(SettingsDialog), matching: find.byType(PetSettingsPane)), findsNothing);
    }
  });

  testWidgets('알림: config.toml 값을 켬·끔으로 보여 주기만 한다(바꾸는 버튼 없음)', (tester) async {
    config.writeAsStringSync('[notifications]\nneeds_permission = false\ndone = true\n');
    await pumpApp(tester);
    final context = tester.element(find.byKey(const ValueKey('topbar-settings')));
    showSettingsDialog(context, controller: FakeController(), theme: ThemeController(SettingsStore(null)), notifyFile: config);
    await tester.pumpAndSettle();
    await section(tester, SettingsSection.notify);
    String valueOf(String key) =>
        tester.widget<Text>(find.descendant(of: find.byKey(ValueKey('notify-$key')), matching: find.byType(Text)).last).data!;
    expect(valueOf('needs_permission'), ko.settingsOff);
    expect(valueOf('needs_input'), ko.settingsOn, reason: '없으면 기본값');
    expect(valueOf('done'), ko.settingsOn);
    expect(find.text(ko.settingsNotifyHint), findsOneWidget);
    expect(find.text(config.path), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
  });

  testWidgets('서버: 연결 안 됨이면 주소·버전 대신 안내, 앱이 띄운 서버인지', (tester) async {
    final sup = FakeSupervisor();
    addTearDown(sup.dispose);
    await pumpApp(tester);
    final context = tester.element(find.byKey(const ValueKey('topbar-settings')));
    showSettingsDialog(context, controller: FakeController(), theme: ThemeController(SettingsStore(null)), supervisor: sup);
    await tester.pumpAndSettle();
    await section(tester, SettingsSection.server);
    expect(find.text(ko.settingsServerAddress), findsOneWidget);
    expect(find.text(ko.settingsNotConnected), findsOneWidget);
    expect(find.text(ko.settingsServerOwned), findsOneWidget);
    expect(find.text(ko.settingsNo), findsOneWidget);
  });

  testWidgets('연결된 계정: GitHub 자리만, [연결]은 막혀 있고 "곧 지원"', (tester) async {
    await pumpApp(tester);
    await openSettings(tester);
    await section(tester, SettingsSection.accounts);
    expect(find.text(ko.settingsGithub), findsOneWidget);
    expect(find.text(ko.settingsGithubHint), findsOneWidget);
    expect(find.byTooltip(ko.soon), findsWidgets);
    await tester.tap(find.text(ko.settingsConnect), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsDialog), findsOneWidget, reason: '아무 일도 없다');
  });

  group('넘치지 않는다', () {
    for (final lang in AppLanguage.values) {
      for (final light in [false, true]) {
        for (final size in const [Size(1400, 900), Size(640, 480)]) {
          testWidgets('${lang.name} ${light ? 'light' : 'dark'} ${size.width.toInt()}', (tester) async {
            setLanguage(lang);
            final t = ThemeController(SettingsStore(null));
            await t.setChoice(light ? ThemeChoice.light : ThemeChoice.dark);
            final file = File('${dir.path}${Platform.pathSeparator}app_settings.json');
            final lc = LanguageController(SettingsStore(file), systemLocale: () => Locale(lang.name));
            final board = FakeBoard();
            final pet = PetController(board: board, store: MemoryStore(const PetSettings(enabled: true)));
            addTearDown(() {
              pet.dispose();
              board.dispose();
            });
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.reset);
            final c = FakeController();
            addTearDown(c.dispose);
            c.board.replace(projects, const []);
            c.debugSet(status: ConnectionStatus.open);
            await tester.pumpWidget(PitwallApp(controller: c, theme: t, language: lc, pet: pet));
            await openSettings(tester);
            for (final s in SettingsSection.values) {
              await section(tester, s);
              expectClean(tester, reason: s.name);
            }
            if (lang == AppLanguage.en) expect(hangulTexts(tester), isEmpty);
          });
        }
      }
    }
  });
}
