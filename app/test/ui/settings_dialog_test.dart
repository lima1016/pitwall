// 설정 : 일반(테마·언어), 알림(읽기 전용), 서버, 연결된 계정.
// 상단 바의 테마·언어 전환은 여기로 옮겨 왔다. 펫 설정은 사이드바 아래쪽 빠른 패널에 있다(#30, test/pet/pet_quick_test.dart).

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show LogicalKeyboardKey, MethodCall, StandardMethodCodec;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/agent.dart';
import 'package:pitwall_app/i18n/en.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/main.dart';
import 'package:pitwall_app/notify/desktop_shell.dart';
import 'package:pitwall_app/notify/notify_prefs.dart' show effectiveNotifyPrefs;
import 'package:pitwall_app/pet/pet_controller.dart';
import 'package:pitwall_app/pet/pet_menu.dart';
import 'package:pitwall_app/pet/pet_settings.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/beat.dart';
import 'package:pitwall_app/ui/common.dart' show PwButton;
import 'package:pitwall_app/ui/diag_controls.dart' show diagUnlock;
import 'package:pitwall_app/ui/settings_dialog.dart';
import 'package:pitwall_app/ui/sketchbook.dart' show SketchbookArt;
import 'package:pitwall_app/ui/terminal_pane.dart' show TerminalFontScope;

import '../pet/fakes.dart' show FakeBoard;
import '../pet/pet_widget_test.dart' show MemoryStore;
import '../widget_test.dart' show FakeController, paletteOf, projects, pumpApp, session;
import 'focus_split_test.dart' show owned, connectFakeSocket;
import 'language_test.dart' show expectClean, hangulTexts;

void main() {
  testWidgets('macOS 메뉴의 설정 요청은 설정 창을 한 번만 연다', (tester) async {
    final chrome = WindowChrome();
    addTearDown(chrome.dispose);
    final c = FakeController();
    addTearDown(c.dispose);
    await tester.pumpWidget(PitwallApp(controller: c, theme: ThemeController(SettingsStore(null)), chrome: chrome));
    for (var i = 0; i < 2; i++) {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        WindowChrome.channelName,
        const StandardMethodCodec().encodeMethodCall(const MethodCall('openSettings')),
        null,
      );
      await tester.pumpAndSettle();
      expect(find.byType(SettingsDialog, skipOffstage: false), findsOneWidget);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsDialog), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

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

  testWidgets('Codex 자동 검토를 선택하고 프로젝트별로 직접 승인과 기본값 복귀를 지정한다', (tester) async {
    final c = await pumpApp(tester, size: const Size(640, 920));
    await openSettings(tester);
    await section(tester, SettingsSection.claude);
    expect(find.byKey(const ValueKey('settings-group-claude')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-group-codex')), findsOneWidget);
    await settle(tester);
    Future<void> tap(String key) async {
      final f = find.byKey(ValueKey(key));
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pumpAndSettle();
    }
    expect(c.reviewFor('p1').wire, 'auto_review');
    await tap('codex-review-user');
    expect(c.reviewFor('p1').wire, 'user');
    await tap('codex-review-auto_review');
    expect(c.reviewFor('p1').wire, 'auto_review');
    await tap('codex-scope');
    await tap('codex-project-p1');
    await tap('codex-review-user');
    expect(c.reviewFor('p1').wire, 'user');
    expect(c.reviewFor('p2').wire, 'auto_review');
    await tap('codex-review-inherit');
    expect(c.reviewFor('p1').wire, 'auto_review');

    // Claude Code 권한 모드도 같은 모양: 기본 auto, 프로젝트별로 바꾸고 기본값으로 돌린다.
    expect(c.permissionFor('p1').wire, 'auto');
    await tap('claude-permission-bypass');
    expect(c.permissionFor('p1').wire, 'bypass');
    await tap('claude-scope');
    await tap('claude-project-p1');
    await tap('claude-permission-claude');
    expect(c.permissionFor('p1').wire, 'claude');
    expect(c.permissionFor('p2').wire, 'bypass');
    await tap('claude-permission-inherit');
    expect(c.permissionFor('p1').wire, 'bypass');
  });

  testWidgets('⚙를 누르면 설정 창: 왼쪽 목록(업데이트 컨트롤러가 없으면 업데이트 칸 없음), 처음은 일반. Esc로 닫힌다', (tester) async {
    await pumpApp(tester);
    expect(find.byType(SettingsDialog), findsNothing);
    await openSettings(tester);
    expect(find.byType(SettingsDialog), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-nav-update')), findsNothing);
    for (final label in [ko.settingsGeneral, ko.settingsClaude, ko.settingsNotify, ko.appearance, ko.performance]) {
      expect(
        find.descendant(of: find.byKey(const ValueKey('settings-nav')), matching: find.text(label)),
        findsOneWidget,
      );
    }
    // 바꿀 것이 없던 서버 칸은 없다.
    expect(find.byKey(const ValueKey('settings-nav-server')), findsNothing);
    await section(tester, SettingsSection.appearance);
    expect(find.text(ko.themeLabel), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsDialog), findsNothing);
  });

  testWidgets('칸마다 제목 아래 설명, 줄은 제목 있는 묶음 카드로 나뉜다', (tester) async {
    await pumpApp(tester);
    await openSettings(tester);
    expect(find.text(ko.settingsGeneralDesc), findsOneWidget);
    Finder inGroup(String g, Finder f) => find.descendant(of: find.byKey(ValueKey('settings-group-$g')), matching: f);
    await section(tester, SettingsSection.appearance);
    expect(inGroup('appearance', find.text(ko.themeLabel)), findsOneWidget);
    // 일반에는 화면 설정만 있다. Claude Code 연결은 따로 된 칸이다.
    expect(find.byKey(const ValueKey('settings-claude')), findsNothing);
    await section(tester, SettingsSection.claude);
    expect(find.text(ko.settingsClaudeDesc), findsOneWidget);
    expect(inGroup('claude', find.byKey(const ValueKey('settings-claude'))), findsOneWidget);
    await section(tester, SettingsSection.notify);
    expect(find.text(ko.settingsNotifyDesc), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-group-notify')), findsOneWidget);
  });

  testWidgets('고른 칸은 brand 막대로 표시된다', (tester) async {
    await pumpApp(tester);
    await openSettings(tester);
    expect(find.byKey(const ValueKey('settings-nav-mark-general')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-nav-mark-notify')), findsNothing);
    await section(tester, SettingsSection.notify);
    expect(find.byKey(const ValueKey('settings-nav-mark-general')), findsNothing);
    expect(find.byKey(const ValueKey('settings-nav-mark-notify')), findsOneWidget);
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
    await section(tester, SettingsSection.appearance);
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

  testWidgets('홀수 크기 창에서 그랑프리 라이트 사진 위에 어두운 한 줄이 생기지 않는다', (tester) async {
    final theme = ThemeController(SettingsStore(null));
    await theme.setPalette(PaletteChoice.grandPrix);
    await theme.setChoice(ThemeChoice.light);
    await pumpApp(tester, theme: theme, size: const Size(1081, 801));
    await openSettings(tester);
    final art = find.byKey(const ValueKey('settings-circuit-light')).first;
    final image = tester.widget<Image>(find.descendant(of: art, matching: find.byType(Image)));
    await tester.runAsync(() => precacheImage(image.image, tester.element(art)));
    await tester.pumpAndSettle();
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.ancestor(of: art, matching: find.byType(RepaintBoundary)).last,
    );
    final top = tester.getTopLeft(art) - boundary.localToGlobal(Offset.zero);
    await tester.runAsync(() async {
      final frame = await boundary.toImage();
      try {
        final pixels = (await frame.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        final x = top.dx.floor() + 80;
        int green(int y) => pixels.getUint8(4 * (y * frame.width + x) + 1);
        final y = top.dy.floor();
        for (var row = y; row <= y + 4; row++) {
          expect((green(row) - green(y - 1)).abs(), lessThan(5), reason: '사진 위쪽 경계 $row');
        }
      } finally {
        frame.dispose();
      }
    });
  });

  testWidgets('그랑프리 라이트만 서킷 배경을 밝게 섞고 그림을 끄면 숨긴다', (tester) async {
    final theme = ThemeController(SettingsStore(null));
    await theme.setPalette(PaletteChoice.grandPrix);
    await theme.setChoice(ThemeChoice.light);
    await pumpApp(tester, theme: theme, size: const Size(1280, 900));
    await openSettings(tester);
    final art = find.byKey(const ValueKey('settings-circuit-light'));
    expect(art, findsNWidgets(2));
    BoxDecoration panel(String key) =>
        tester.widget<Container>(find.byKey(ValueKey(key))).decoration! as BoxDecoration;
    expect(panel('settings-nav').border, isNull);
    expect(panel('settings-header').border, isNull);
    final footer = find.ancestor(
      of: find.byKey(const ValueKey('settings-nav-version')),
      matching: find.byType(ColoredBox),
    ).first;
    expect(tester.widget<ColoredBox>(footer).color.a, 0);
    await section(tester, SettingsSection.appearance);
    expect(find.byKey(const ValueKey('circuit-card-fade')), findsOneWidget);
    await theme.setChoice(ThemeChoice.dark);
    await settle(tester);
    expect(art, findsNothing);
    expect(panel('settings-nav').border, isNotNull);
    expect(panel('settings-header').border, isNotNull);
    expect(find.byKey(const ValueKey('circuit-card-fade')), findsNothing);
    await theme.setChoice(ThemeChoice.light);
    await theme.setArt(false);
    await settle(tester);
    expect(art, findsNothing);
  });

  testWidgets('터미널이 보이면 미리보기 없이 조절만 보이고, 바꾼 값은 그 터미널에 바로 간다', (tester) async {
    final theme = ThemeController(SettingsStore(null));
    final session = owned('preview');
    final c = await pumpApp(tester, theme: theme, sessions: [session], size: const Size(540, 960));
    connectFakeSocket(c);
    c.openSession(session);
    await tester.pumpAndSettle();
    await openSettings(tester);
    await section(tester, SettingsSection.terminal);
    expect(find.byKey(const ValueKey('terminal-preview-input')), findsNothing);
    expect(find.text(L.terminalExample), findsNothing);
    await tester.tap(find.byKey(const ValueKey('terminal-font-up')));
    await tester.pumpAndSettle();
    expect(theme.terminalFontSize, 14);
  });

  testWidgets('터미널 설정에서 창과 메뉴를 유지하고 미리보기 입력을 세션에 보내지 않는다', (tester) async {
    final theme = ThemeController(SettingsStore(null));
    await theme.setPalette(PaletteChoice.grandPrix);
    final session = owned('preview');
    final c = await pumpApp(tester, theme: theme, sessions: [session], size: const Size(540, 960));
    final sent = connectFakeSocket(c);
    await openSettings(tester);
    final nav = find.byKey(const ValueKey('settings-nav'));
    final before = tester.getRect(nav);
    await section(tester, SettingsSection.terminal);
    expect(tester.getRect(nav), before);
    final input = find.byKey(const ValueKey('terminal-preview-input'));
    await tester.enterText(input, '한글 test 123');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('terminal-font-up')));
    await tester.tap(find.byKey(const ValueKey('spacing-wide')));
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(input);
    expect(field.controller!.text, isEmpty);
    expect(find.text('한글 test 123'), findsOneWidget);
    expect(field.style!.fontSize, 14);
    expect(field.style!.height, LineSpacing.wide.height);
    expect(sent.where((m) => m['type'] == 'pty.input'), isEmpty);
    await section(tester, SettingsSection.general);
    expect(input, findsNothing);
    await section(tester, SettingsSection.terminal);
    expect(find.text('한글 test 123'), findsOneWidget);
    await tester.enterText(input, 'clear');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(find.text('한글 test 123'), findsNothing);
    expect(find.text('flutter test'), findsNothing);
    expect(sent.where((m) => m['type'] == 'pty.input'), isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsDialog), findsNothing);
    await openSettings(tester);
    await section(tester, SettingsSection.terminal);
    expect(nav, findsOneWidget);
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
  });

  testWidgets('일반: 터미널 글꼴 [−] [+]는 1씩 바꾸고 범위 끝에서 멈춘다 (#338)', (tester) async {
    final theme = ThemeController(SettingsStore(null));
    await pumpApp(tester, theme: theme);
    expect(find.byType(TerminalFontScope), findsOneWidget, reason: '앱 전체가 이 값으로 터미널을 그린다');
    await openSettings(tester);
    await section(tester, SettingsSection.terminal);
    expect(find.byKey(const ValueKey('terminal-font-size')), findsOneWidget);
    expect(find.text('13'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('terminal-font-up')));
    await tester.pumpAndSettle();
    expect(theme.terminalFontSize, 14);
    expect(find.text('14'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('terminal-font-down')));
    await tester.tap(find.byKey(const ValueKey('terminal-font-down'))); // 다시 그리기 전에 연달아 눌러도 1씩
    await tester.pumpAndSettle();
    expect(theme.terminalFontSize, 12);

    await theme.setTerminalFontSize(terminalFontMax);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('terminal-font-up')));
    await tester.pumpAndSettle();
    expect(theme.terminalFontSize, terminalFontMax);
  });

  testWidgets('터미널: 스크롤백 줄 수를 고른다', (tester) async {
    final theme = ThemeController(SettingsStore(null));
    await pumpApp(tester, theme: theme);
    await openSettings(tester);
    await section(tester, SettingsSection.terminal);
    for (final n in terminalScrollbackChoices) {
      expect(find.byKey(ValueKey('scrollback-$n')), findsOneWidget);
    }
    await tester.ensureVisible(find.byKey(const ValueKey('scrollback-25000')));
    await tester.tap(find.byKey(const ValueKey('scrollback-25000')));
    await tester.pumpAndSettle();
    expect(theme.terminalScrollback, 25000);
  });

  testWidgets('스타일 다섯 개와 고정 색상 선택은 시스템 및 일반 밝기에서 독립적이다', (tester) async {
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final theme = ThemeController(SettingsStore(null));
    await pumpApp(tester, theme: theme);
    await openSettings(tester);
    await section(tester, SettingsSection.appearance);
    Finder key(String id) => find.byKey(ValueKey('palette-$id'));
    Future<void> pick(String id) async {
      await tester.ensureVisible(key(id));
      await tester.tap(key(id));
      await tester.pumpAndSettle();
    }
    expect(key('pet'), findsNothing);
    expect(key('aurora'), findsNothing);
    for (final id in ['forest', 'grandPrix']) {
      expect(tester.getSize(key(id)), tester.getSize(key('basic')));
    }
    expect(tester.getSize(key('sketchbook')), tester.getSize(key('panorama')));
    await pick('panorama');
    expect(paletteOf(tester), same(Palette.midnight));
    for (final (id, palette) in [('midnight', Palette.midnight), ('sunset', Palette.sunset), ('aurora', Palette.aurora)]) {
      await pick(id);
      expect(find.byKey(const ValueKey('theme-light')), findsNothing);
      for (final b in Brightness.values) {
        tester.platformDispatcher.platformBrightnessTestValue = b;
        await tester.pumpAndSettle();
        expect(paletteOf(tester), same(palette));
        expect(find.byKey(const ValueKey('panorama-scenery')), findsOneWidget);
      }
    }
    await pick('sketchbook');
    await pick('panorama');
    expect(paletteOf(tester), same(Palette.aurora));
    await pick('basic');
    expect(theme.choice, ThemeChoice.system);
    for (final b in Brightness.values) {
      tester.platformDispatcher.platformBrightnessTestValue = b;
      await tester.pumpAndSettle();
      expect(paletteOf(tester).brightness, b);
    }
  });

  testWidgets('낙서장 네 친구는 공통 배경 중앙에 고정되고 배경 그림과 함께 꺼진다', (tester) async {
    final theme = ThemeController(SettingsStore(null));
    await theme.setPalette(PaletteChoice.sketchbook);
    await pumpApp(tester, theme: theme, sessions: List.generate(24, (i) => session('friend-$i')));
    await tester.pumpAndSettle();
    final friends = find.byKey(const ValueKey('sketchbook-friends'));
    final list = find.ancestor(of: find.byKey(const ValueKey('board-project-p1')), matching: find.byType(ListView));
    final rect = tester.getRect(friends);
    final center = tester.getCenter(find.byKey(const ValueKey('sketchbook-art')));
    expect((rect.center - center).distance, lessThan(.01));
    expect(rect.width, greaterThan(320));
    expect(find.ancestor(of: friends, matching: find.byType(IgnorePointer)), findsWidgets);
    expect(find.byKey(const ValueKey('empty-new-session')), findsNothing);
    await tester.drag(list, const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(tester.getRect(friends), rect);
    await theme.setArt(false);
    await tester.pumpAndSettle();
    expect(friends, findsNothing);
  });

  testWidgets('낙서장도 다른 테마처럼 설정 창 왼쪽 목록 아래에 그림을 깔고, 배경 그림을 끄면 숨긴다', (tester) async {
    final theme = ThemeController(SettingsStore(null));
    await theme.setPalette(PaletteChoice.sketchbook);
    await pumpApp(tester, theme: theme, size: const Size(1400, 900));
    await openSettings(tester);
    final nav = find.byKey(const ValueKey('settings-nav'));
    final art = find.byKey(const ValueKey('settings-sketchbook-nav'));
    expect(find.descendant(of: nav, matching: art), findsOneWidget);
    expect(find.descendant(of: art, matching: find.byType(SketchbookArt)), findsOneWidget);
    expect(tester.getRect(art).bottom, greaterThan(tester.getRect(nav).bottom - 20), reason: '목록 아래쪽에 깐다');
    await theme.setArt(false);
    await tester.pumpAndSettle();
    expect(art, findsNothing);
  });

  testWidgets('낙서장은 밝기에 맞춰 바뀌고 배경 그림만 끌 수 있다', (tester) async {
    final theme = ThemeController(SettingsStore(null));
    await pumpApp(tester, theme: theme);
    await openSettings(tester);
    await section(tester, SettingsSection.appearance);
    await tester.tap(find.byKey(const ValueKey('palette-sketchbook')));
    await tester.pumpAndSettle();
    expect(theme.palette.wire, 'sketchbook');
    for (final mode in ['dark', 'light']) {
      await tester.tap(find.byKey(ValueKey('theme-$mode')));
      await tester.pumpAndSettle();
      expect(paletteOf(tester).brightness.name, mode);
      expect(Look.current.family, 'Gowun Dodum');
      expect(find.byKey(const ValueKey('sketchbook-art')), findsOneWidget);
      expect(find.byKey(const ValueKey('sketchbook-sidebar')), findsOneWidget);
      final preview = find.byKey(const ValueKey('settings-sketchbook-preview'));
      expect(preview, findsOneWidget);
      expect(tester.getCenter(preview).dx, greaterThan(tester.getCenter(find.byKey(const ValueKey('settings-header'))).dx));
      final friends = find.byKey(const ValueKey('sketchbook-friends'));
      expect(tester.widget<Semantics>(friends).properties.label, 'My Best Friends — Elizabeth, Daizy, Lima, Olivia');
      expect(find.byKey(const ValueKey('empty-new-session')), findsOneWidget);
    }
    await theme.setArt(false);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('sketchbook-art')), findsNothing);
    expect(find.byKey(const ValueKey('sketchbook-sidebar')), findsNothing);
    expect(find.byKey(const ValueKey('settings-sketchbook-preview')), findsNothing);
    expect(find.byKey(const ValueKey('sketchbook-friends')), findsNothing);
    expect(theme.palette.wire, 'sketchbook');
  });

  testWidgets('일반: 스타일 [숲]을 누르면 색·모양이 바로 바뀌고, [기본]으로 돌아오면 모양도 돌아온다', (tester) async {
    final theme = ThemeController(SettingsStore(null));
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await pumpApp(tester, theme: theme);
    await openSettings(tester);
    await section(tester, SettingsSection.appearance);
    await tester.tap(find.byKey(const ValueKey('palette-forest')));
    await tester.pumpAndSettle();
    expect(theme.palette, PaletteChoice.forest);
    expect(paletteOf(tester), same(Palette.forestDark));
    await tester.tap(find.byKey(const ValueKey('palette-grandPrix')));
    await tester.pumpAndSettle();
    expect(paletteOf(tester), same(Palette.grandPrixDark));
    await tester.tap(find.byKey(const ValueKey('palette-forest')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('theme-light')));
    await tester.pumpAndSettle();
    expect(paletteOf(tester), same(Palette.forestLight));
    expect(Look.current, same(Look.forest));
    await tester.tap(find.byKey(const ValueKey('palette-basic')));
    await tester.pumpAndSettle();
    expect(Look.current, same(Look.basic));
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

  testWidgets('스타일은 화면 모드 아래 세 열로 정렬한다', (tester) async {
    for (final size in const [Size(1400, 900), Size(640, 480)]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpApp(tester);
      await openSettings(tester);
      await section(tester, SettingsSection.appearance);
      final theme = tester.getRect(find.byKey(const ValueKey('theme-dark')));
      final palette = tester.getRect(find.byKey(const ValueKey('palette-grandPrix')));
      expect(palette.top, greaterThan(theme.bottom));
      expect(palette.left, greaterThan(tester.getRect(find.byKey(const ValueKey('palette-forest'))).left));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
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
    // 개발자 칸은 버전을 10번 눌러야 보인다 (diag_controls_test).
    for (final s in SettingsSection.values.where(
      (s) => s != SettingsSection.update && s != SettingsSection.developer,
    )) {
      await section(tester, s);
      expect(find.descendant(of: find.byType(SettingsDialog), matching: find.byType(PetSettingsPane)), findsNothing);
      expect(find.byKey(const ValueKey('settings-nav')), findsOneWidget);
    }
  });

  testWidgets('알림: 켬·끔을 바꿀 수 있고 앱 설정에 저장된다. 처음 값은 config.toml, 없으면 켬', (tester) async {
    config.writeAsStringSync('[notifications]\nneeds_permission = false\ndone = true\n');
    // 파일 쓰기는 app_settings_test가 본다. 여기서는 저장 호출만 기록한다 (실제 파일을 읽고 쓰면
    // Windows에서 바꿔치기와 읽기가 겹쳐 전체 실행 중 가끔 실패한다).
    final store = _MemoryStore();
    await pumpApp(tester);
    final context = tester.element(find.byKey(const ValueKey('topbar-settings')));
    showSettingsDialog(
      context,
      controller: FakeController(),
      theme: ThemeController(SettingsStore(null)),
      notifyFile: config,
      settings: store,
    );
    await tester.pumpAndSettle();
    await section(tester, SettingsSection.notify);
    Switch toggle(String key) => tester.widget<Switch>(
      find.descendant(of: find.byKey(ValueKey('notify-$key')), matching: find.byType(Switch)),
    );
    expect(toggle('needs_permission').value, isFalse);
    expect(toggle('needs_input').value, isTrue, reason: '없으면 기본값(켬)');
    expect(toggle('done').value, isTrue);
    expect(find.text(ko.settingsNotifyHint), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('notify-done-switch')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('notify-needs_permission-switch')));
    await tester.pump();
    expect(toggle('done').value, isFalse);
    expect(toggle('needs_permission').value, isTrue);
    // 앱 설정이 config.toml보다 앞선다. config.toml은 고치지 않는다.
    expect(store.loadNotifyOverrides(), {'done': false, 'needs_permission': true});
    expect(config.readAsStringSync(), contains('needs_permission = false'));
    expect(effectiveNotifyPrefs(store, config).done, isFalse);
    expect(effectiveNotifyPrefs(store, config).needsPermission, isTrue);
    await tester.tap(find.byKey(const ValueKey('settings-undo')));
    await tester.pumpAndSettle();
    expect(store.loadNotifyOverrides(), isEmpty);
    expect(toggle('needs_permission').value, isFalse);
    expect(toggle('done').value, isTrue);
  });

  testWidgets('기본 에이전트로 열리고 계정 검색은 기본값을 바꾸지 않는다', (tester) async {
    final c = await pumpApp(tester);
    c.rememberAgent(Agent.codex);
    await openSettings(tester);
    await section(tester, SettingsSection.claude);
    expect(find.byKey(const ValueKey('settings-group-codex')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('settings-search')), 'Jira');
    await tester.pump();
    await section(tester, SettingsSection.claude);
    expect(find.text(ko.accNoServer), findsOneWidget);
    expect(c.lastAgent, Agent.codex);
  });

  testWidgets('연결된 계정: 서버에 연결되지 않으면 안내만 (화면은 accounts_section_test)', (tester) async {
    await pumpApp(tester);
    await openSettings(tester);
    await section(tester, SettingsSection.claude);
    expect(find.text(ko.accNoServer), findsNothing);
    expect(find.byKey(const ValueKey('agent-tab-agents-option')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('agent-tab-accounts')));
    await settle(tester);
    expect(find.text(ko.accNoServer), findsOneWidget);
  });

  test('알림 복원은 사용자가 지정한 앱 알림 값만 제거한다', () async {
    final file = File('${dir.path}/app_settings.json')
      ..writeAsStringSync('{"notifications":{"done":false,"other":true}}');
    final store = SettingsStore(file);
    await store.resetNotifyOverrides();
    expect(store.loadNotifyOverrides(), isEmpty);
    expect(file.readAsStringSync(), contains('other'));
  });

  testWidgets('여러 낱말 검색과 일반 기본값 복원은 다른 메뉴를 유지한다', (tester) async {
    final theme = ThemeController(SettingsStore(null));
    await theme.setConfirmExit(true);
    await theme.setConfirmTabStop(false);
    await theme.setSpacing(LineSpacing.wide);
    await pumpApp(tester, theme: theme);
    await openSettings(tester);
    await tester.enterText(find.byKey(const ValueKey('settings-search')), '  종료   일반 ');
    await tester.pump();
    expect(find.byKey(const ValueKey('settings-nav-notify')), findsNothing);
    await section(tester, SettingsSection.general);
    expect(find.byKey(const ValueKey('settings-undo')), findsNothing);
    await tester.tap(find.text(ko.resetDefaults));
    await tester.pumpAndSettle();
    expect(theme.confirmExit, isFalse, reason: '기본은 묻지 않고 서버를 둔 채 닫기 (orca·herdr)');
    expect(theme.confirmTabStop, isTrue);
    expect(tester.widget<PwButton>(find.byKey(const ValueKey('settings-reset'))).onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey('settings-undo')));
    await tester.pumpAndSettle();
    expect(theme.confirmExit, isTrue);
    expect(theme.confirmTabStop, isFalse);
    expect(find.byKey(const ValueKey('settings-undo')), findsNothing);
    expect(theme.spacing, LineSpacing.wide);
  });

  testWidgets('검색으로 [세션까지 모두 종료]를 찾는다', (tester) async {
    await pumpApp(tester);
    await openSettings(tester);
    for (final query in ['세션까지', '백그라운드에서']) {
      await tester.enterText(find.byKey(const ValueKey('settings-search')), query);
      await tester.pump();
      expect(find.byKey(const ValueKey('settings-nav-general')), findsOneWidget, reason: query);
    }
  });

  test('종료 전 확인은 기본 끔이고, 켠 값만 저장된다', () async {
    final file = File('${dir.path}/app_settings.json');
    expect(ThemeController(SettingsStore(file)).confirmExit, isFalse);
    await ThemeController(SettingsStore(file)).setConfirmExit(true);
    expect(ThemeController(SettingsStore(file)).confirmExit, isTrue);
  });

  Future<void> openWithStopAll(WidgetTester tester, Future<void> Function()? onStopAll) async {
    final c = await pumpApp(tester);
    showSettingsDialog(
      tester.element(find.byKey(const ValueKey('topbar-settings'))),
      controller: c,
      theme: ThemeController(SettingsStore(null)),
      onStopAll: onStopAll,
    );
    await settle(tester);
  }

  testWidgets('[세션까지 모두 종료]는 일반 칸의 따로 된 버튼: 확인 창에서 눌러야만 실행, 기본은 취소', (tester) async {
    var stopped = 0;
    await openWithStopAll(tester, () async => stopped++);
    final button = find.byKey(const ValueKey('settings-stop-all'));
    expect(button, findsOneWidget);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text(ko.stopAllTitle), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(stopped, 0, reason: 'Enter로 실행되지 않는다');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(stopped, 0);

    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-ok')));
    await tester.pumpAndSettle();
    expect(stopped, 1);
  });

  testWidgets('[세션까지 모두 종료]가 도는 동안 버튼은 진행 중 표시로 막혀 다시 눌리지 않는다', (tester) async {
    var calls = 0;
    final done = Completer<void>();
    await openWithStopAll(tester, () {
      calls++;
      return done.future;
    });
    final button = find.byKey(const ValueKey('settings-stop-all'));
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-ok')));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(tester.widget<PwButton>(button).onPressed, isNull);
    expect(tester.widget<PwButton>(button).label, ko.stopAllRunning);

    await tester.tap(button, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text(ko.stopAllTitle), findsNothing, reason: '확인 창도 다시 뜨지 않는다');
    expect(calls, 1);

    done.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<PwButton>(button).onPressed, isNotNull);
    expect(tester.widget<PwButton>(button).label, ko.exitStopAll);
  });

  testWidgets('앱이 띄운 서버가 아니면 [세션까지 모두 종료]가 없다', (tester) async {
    await openWithStopAll(tester, null);
    expect(find.byKey(const ValueKey('settings-stop-all')), findsNothing);
  });

  test('새 화면 옵션은 앱 설정에서 다시 읽는다', () async {
    final file = File('${dir.path}/app_settings.json');
    final theme = ThemeController(SettingsStore(file));
    await theme.setConfirmExit(false);
    await theme.setRestoreTabs(false);
    await SettingsStore(file).saveSplitLayouts({
      'p1': {'id': 1},
    });
    expect(SettingsStore(file).loadSplitLayouts(), isEmpty);
    await theme.setSpacing(LineSpacing.wide);
    await theme.setPerformance(PerformanceMode.eco);
    await theme.setArt(false);
    final saved = ThemeController(SettingsStore(file));
    expect(saved.confirmExit, isFalse);
    expect(saved.restoreTabs, isFalse);
    expect(saved.spacing, LineSpacing.wide);
    expect(saved.performance, PerformanceMode.eco);
    expect(saved.showArt, isFalse);
  });

  testWidgets('검색과 그림 전환, 터미널 간격 복원 및 성능 모드 저장', (tester) async {
    final theme = ThemeController(SettingsStore(null));
    await pumpApp(tester, theme: theme);
    await openSettings(tester);
    await tester.enterText(find.byKey(const ValueKey('settings-search')), ko.paletteLabel);
    await tester.pump();
    expect(find.byKey(const ValueKey('settings-nav-notify')), findsNothing);
    await section(tester, SettingsSection.appearance);
    await tester.tap(find.byKey(const ValueKey('palette-forest')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('art-switch')));
    await tester.tap(find.byKey(const ValueKey('art-switch')));
    await tester.pumpAndSettle();
    expect(theme.showArt, isFalse);
    await section(tester, SettingsSection.performance);
    await tester.tap(find.byKey(const ValueKey('speed-eco')));
    await tester.pumpAndSettle();
    await section(tester, SettingsSection.terminal);
    await tester.tap(find.byKey(const ValueKey('spacing-wide')));
    await tester.pumpAndSettle();
    final restored = theme;
    expect(restored.showArt, isFalse);
    expect(restored.performance.keep, 1);
    expect(PerformanceMode.balanced.keep, 4);
    expect(PerformanceMode.smooth.keep, 8);
    expect(Beat.idleAfter, const Duration(seconds: 15));
    addTearDown(() => Beat.idleAfter = const Duration(seconds: 30));
    expect(restored.spacing.height, greaterThan(1.2));
    await tester.tap(find.byKey(const ValueKey('terminal-reset')));
    await tester.pumpAndSettle();
    expect(theme.spacing.height, 1.2);
  });

  testWidgets('성능 모드 안내가 고른 모드를 따라가고 누를 수 없는 줄은 없다', (tester) async {
    final theme = ThemeController(SettingsStore(null));
    await pumpApp(tester, theme: theme);
    await openSettings(tester);
    await section(tester, SettingsSection.performance);
    expect(find.text(ko.hiddenTabs), findsOneWidget);
    expect(find.text(ko.performanceHint(4, 30, slowOutput: true)), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('speed-smooth')));
    await tester.pumpAndSettle();
    expect(find.text(ko.performanceHint(8, 60, slowOutput: false)), findsOneWidget);
    expect(find.byIcon(Icons.timer_outlined), findsNothing);
  });

  testWidgets('스크롤백이 길면 성능 모드 안내의 숨은 탭 수도 실제로 붙여 두는 수로 준다', (tester) async {
    final theme = ThemeController(SettingsStore(null));
    await theme.setPerformance(PerformanceMode.smooth);
    await theme.setTerminalScrollback(10000);
    await pumpApp(tester, theme: theme);
    await openSettings(tester);
    await section(tester, SettingsSection.performance);
    expect(find.text(ko.performanceHint(4, 60, slowOutput: false)), findsOneWidget);
    await theme.setTerminalScrollback(50000);
    await tester.pumpAndSettle();
    expect(find.text(ko.performanceHint(1, 60, slowOutput: false)), findsOneWidget);
    await theme.setTerminalScrollback(terminalScrollbackDefault);
    await tester.pumpAndSettle();
    expect(find.text(ko.performanceHint(8, 60, slowOutput: false)), findsOneWidget);
  });

  testWidgets('외형과 성능은 각 칸을 열기 전 값으로 따로 되돌린다', (tester) async {
    final theme = ThemeController(SettingsStore(null));
    await pumpApp(tester, theme: theme);
    await openSettings(tester);
    await section(tester, SettingsSection.appearance);
    await tester.tap(find.byKey(const ValueKey('palette-forest')));
    await tester.pumpAndSettle();
    await section(tester, SettingsSection.performance);
    await tester.tap(find.byKey(const ValueKey('speed-eco')));
    await tester.pumpAndSettle();
    final undo = find.byKey(const ValueKey('settings-undo'));
    await tester.tap(undo);
    await tester.pumpAndSettle();
    expect(theme.performance, PerformanceMode.balanced);
    expect(theme.palette, PaletteChoice.forest);
    await section(tester, SettingsSection.appearance);
    await tester.tap(undo);
    await tester.pumpAndSettle();
    expect(theme.palette, PaletteChoice.basic);
  });

  testWidgets('터미널 배경 투명도는 미리보기와 기본값 복원, 취소에 반영된다', (tester) async {
    final theme = ThemeController(SettingsStore(null));
    await theme.setPalette(PaletteChoice.grandPrix);
    await theme.setTerminalTransparency(23);
    await pumpApp(tester, theme: theme);
    await openSettings(tester);
    await section(tester, SettingsSection.terminal);
    final slider = find.byKey(const ValueKey('terminal-transparency'));
    await tester.ensureVisible(slider);
    await tester.tap(slider);
    await tester.pumpAndSettle();
    expect(theme.terminalTransparency, 50);
    final preview = find.byKey(const ValueKey('terminal-preview-background'));
    expect(tester.widget<ColoredBox>(preview).color.a, .5);
    await tester.tap(find.byKey(const ValueKey('terminal-reset')));
    await tester.pumpAndSettle();
    expect(theme.terminalTransparency, isNull);
    await tester.tap(find.byKey(const ValueKey('terminal-undo')));
    await tester.pumpAndSettle();
    expect(theme.terminalTransparency, 23);
    await theme.setArt(false);
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(slider).onChanged, isNull);
    expect(tester.widget<ColoredBox>(preview).color.a, 1);
  });

  testWidgets('터미널 기본값 복원과 변경 취소는 크기와 줄 간격을 함께 바꾼다', (tester) async {
    final theme = ThemeController(SettingsStore(null));
    await theme.setTerminalFontSize(17);
    await theme.setSpacing(LineSpacing.wide);
    await theme.setTerminalScrollback(50000);
    await pumpApp(tester, theme: theme);
    await openSettings(tester);
    await section(tester, SettingsSection.terminal);
    await tester.tap(find.byKey(const ValueKey('terminal-reset')));
    await tester.pumpAndSettle();
    expect(theme.terminalFontSize, terminalFontDefault);
    expect(theme.spacing, LineSpacing.normal);
    expect(theme.terminalScrollback, terminalScrollbackDefault);
    await tester.ensureVisible(find.byKey(const ValueKey('terminal-undo')));
    await tester.tap(find.byKey(const ValueKey('terminal-undo')));
    await tester.pumpAndSettle();
    expect(theme.terminalFontSize, 17);
    expect(theme.spacing, LineSpacing.wide);
    expect(theme.terminalScrollback, 50000);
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
            diagUnlock.unlocked = true; // 개발자 칸도 넘치지 않는지 본다.
            addTearDown(() => diagUnlock.unlocked = false);
            await tester.pumpWidget(PitwallApp(controller: c, theme: t, language: lc, pet: pet));
            await openSettings(tester);
            // 업데이트 칸은 업데이트 컨트롤러가 있어야 보인다 (넘침은 update_ui_test가 본다).
            for (final s in SettingsSection.values.where((s) => s != SettingsSection.update)) {
              await tester.ensureVisible(find.byKey(ValueKey('settings-nav-${s.name}')));
              await section(tester, s);
              expect(find.byKey(const ValueKey('settings-nav')), findsOneWidget);
              expectClean(tester, reason: s.name);
            }
            if (lang == AppLanguage.en) expect(hangulTexts(tester), isEmpty);
          });
        }
      }
    }
  });
}

/// 알림 켬/끔을 메모리에만 두는 앱 설정.
class _MemoryStore extends SettingsStore {
  _MemoryStore() : super(null);

  @override
  Future<void> replaceNotifyOverrides(Map<String, bool> values) async {
    _notify..clear()..addAll(values);
  }
  final _notify = <String, bool>{};

  @override
  Map<String, bool> loadNotifyOverrides() => {..._notify};

  @override
  Future<void> saveNotifyOverride(String key, bool on) async => _notify[key] = on;
}
