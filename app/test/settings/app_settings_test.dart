import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/launch_types.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/pet/pet_settings.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/settings/error_log.dart';

void main() {
  test('설정 저장 실패를 알리고 다음 저장이 성공하면 해제한다', () async {
    final tmp = Directory.systemTemp.createTempSync('pitwall-save-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final f = File('${tmp.path}/s.json');
    final store = SettingsStore(f);
    final block = Directory('${f.path}.tmp')..createSync();
    await store.saveUpdateCheck(false);
    expect(store.saveFailed.value, isTrue);
    block.deleteSync();
    await store.saveUpdateCheck(false);
    expect(store.saveFailed.value, isFalse);
  });

  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('pitwall_settings_');
    file = File('${dir.path}${Platform.pathSeparator}pitwall${Platform.pathSeparator}app_settings.json');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('보드 목록 보기·오른쪽 패널: 기본값이면 키를 쓰지 않고, 바꾸면 다시 켜도 남는다', () async {
    final store = SettingsStore(file);
    expect(store.loadBoardList(), isFalse);
    expect(store.loadRightPanel(), isNull);
    await store.saveBoardList(true);
    await store.saveRightPanel(false);
    final again = SettingsStore(file);
    expect(again.loadBoardList(), isTrue);
    expect(again.loadRightPanel(), isFalse);
    await again.saveBoardList(false);
    await again.saveRightPanel(null);
    final text = file.readAsStringSync();
    expect(text, isNot(contains('board_list')));
    expect(text, isNot(contains('right_panel')));
  });

  test('새 세션 창 마지막 위치: 새 worktree만 키로 남고, 메인 폴더면 지운다', () async {
    final store = SettingsStore(file);
    expect(store.loadLastLocation(), LaunchLocation.mainFolder);
    await store.saveLastLocation(LaunchLocation.newWorktree);
    expect(SettingsStore(file).loadLastLocation(), LaunchLocation.newWorktree);
    await store.saveLastLocation(LaunchLocation.mainFolder);
    expect(file.readAsStringSync(), isNot(contains('last_location')));
  });

  test('설정 파일 위치는 %APPDATA%\\pitwall\\app_settings.json, APPDATA가 없으면 null', () {
    final s = Platform.pathSeparator;
    expect(settingsFile({'APPDATA': r'C:\Users\u\AppData\Roaming'}, macos: false)!.path,
        'C:\\Users\\u\\AppData\\Roaming${s}pitwall${s}app_settings.json');
    expect(settingsFile({}, macos: false), isNull);
    expect(settingsFile({'APPDATA': ''}, macos: false), isNull);
  });

  test('macOS는 ~/Library/Application Support/pitwall, HOME이 없으면 null', () {
    expect(settingsFile({'HOME': '/Users/u', 'APPDATA': 'x'}, macos: true)!.path,
        '/Users/u/Library/Application Support/pitwall/app_settings.json');
    expect(errorLogFile({'HOME': '/Users/u'}, macos: true)!.path,
        '/Users/u/Library/Application Support/pitwall/logs/app.log');
    expect(settingsFile({}, macos: true), isNull);
  });

  test('배경 투명도는 드래그가 끝나면 저장하고 초기화하면 테마별 기본값을 따른다', () async {
    final store = SettingsStore(file);
    final theme = ThemeController(store);
    expect(theme.terminalTransparency, isNull);
    expect(theme.terminalOpacity(.91), .91);
    theme.previewTransparency(35);
    expect(theme.terminalOpacity(.91), .65);
    expect(file.existsSync(), isFalse);
    await theme.setTerminalTransparency(35);
    expect(ThemeController(SettingsStore(file)).terminalTransparency, 35);
    await theme.setArt(false);
    expect(theme.terminalOpacity(.91), 1);
    await theme.setArt(true);
    expect(theme.terminalOpacity(.91), .65);
    expect(theme.terminalOpacity(1), 1);
    await theme.setTerminalTransparency(0);
    expect(theme.terminalOpacity(.91), 1);
    await theme.setTerminalTransparency(100);
    expect(theme.terminalOpacity(.91), 0);
    await theme.setTerminalTransparency(null);
    expect(jsonDecode(file.readAsStringSync()), isNot(contains('terminal_transparency')));
    for (final v in [-1, 101, '30', 0.5]) {
      file.writeAsStringSync(jsonEncode({'terminal_transparency': v}));
      expect(ThemeController(SettingsStore(file)).terminalTransparency, isNull);
    }
  });

  test('파일이 없으면 시스템', () {
    expect(SettingsStore(file).loadTheme(), ThemeChoice.system);
    expect(SettingsStore(null).loadTheme(), ThemeChoice.system);
  });

  test('깨진 파일, 모르는 값, 잘못된 타입이면 시스템', () {
    file.parent.createSync(recursive: true);
    for (final body in ['{oops', '[]', '{"theme": "sepia"}', '{"theme": 3}', '{}']) {
      file.writeAsStringSync(body);
      expect(SettingsStore(file).loadTheme(), ThemeChoice.system, reason: body);
    }
  });

  test('저장하고 다시 읽는다. 폴더가 없으면 만든다', () async {
    final store = SettingsStore(file);
    await store.saveTheme(ThemeChoice.light);
    expect(SettingsStore(file).loadTheme(), ThemeChoice.light);
    await store.saveTheme(ThemeChoice.dark);
    expect(SettingsStore(file).loadTheme(), ThemeChoice.dark);
  });

  test('파일에는 화면 설정만 들어간다 (토큰·포트 등 없음)', () async {
    await SettingsStore(file).saveTheme(ThemeChoice.system);
    final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
    expect(json.keys, ['theme']);
    expect(json['theme'], 'system');
  });

  group('palette (기본·낙서장)', () {
    test('없거나 모르는 값이면 기본', () {
      expect(SettingsStore(null).loadPalette(), PaletteChoice.basic);
      file.parent.createSync(recursive: true);
      for (final body in ['{}', '{"palette": "sepia"}', '{"palette": 1}']) {
        file.writeAsStringSync(body);
        expect(SettingsStore(file).loadPalette(), PaletteChoice.basic, reason: body);
      }
    });

    test('낙서장과 파노라마를 오가고 재시작해도 마지막 선택과 일반 밝기를 보존한다', () async {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('{"palette":"coni","theme":"light","last_panorama_palette":"pi"}');
      final store = SettingsStore(file);
      final theme = ThemeController(store);
      expect(theme.palette, PaletteChoice.sketchbook);
      expect(theme.panoramaStyle, PaletteChoice.midnight);
      await theme.setPalette(PaletteChoice.aurora);
      await theme.setPalette(PaletteChoice.basic);
      final next = ThemeController(store);
      expect(next.choice, ThemeChoice.light);
      expect(next.palette, PaletteChoice.basic);
      expect(next.panoramaStyle, PaletteChoice.aurora);
    });

    test('예전 펫 테마만 낙서장으로 옮기고 밝기와 독립 펫 설정은 보존한다', () async {
      file.parent.createSync(recursive: true);
      for (final name in ['mugunghwa', 'pit', 'pi', 'coni']) {
        file.writeAsStringSync(jsonEncode({
          'palette': name, 'last_pet_palette': name, 'theme': 'dark', 'pet': {'selected': '@somi'},
        }));
        final store = SettingsStore(file);
        expect(store.loadPalette(), PaletteChoice.sketchbook);
        final theme = ThemeController(store);
        expect(theme.palette, PaletteChoice.sketchbook);
        await theme.setPalette(PaletteChoice.forest);
        final saved = jsonDecode(file.readAsStringSync()) as Map;
        expect(saved.containsKey('last_pet_palette'), isFalse);
        expect(saved['theme'], 'dark');
        expect(saved['pet']['selected'], '@somi');
      }
    });

    test('palette만 바꾸고 다른 필드는 그대로 둔다', () async {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('{"theme": "dark", "server_exe": "x.exe"}');
      await SettingsStore(file).savePalette(PaletteChoice.sketchbook);
      expect(SettingsStore(file).loadPalette(), PaletteChoice.sketchbook);
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      expect(json, {'theme': 'dark', 'server_exe': 'x.exe', 'palette': 'sketchbook'});
    });

    test('ThemeController가 palette를 기억하고 바꾸면 알린다', () async {
      final t = ThemeController(SettingsStore(file));
      expect(t.palette, PaletteChoice.basic);
      var told = 0;
      t.addListener(() => told++);
      await t.setPalette(PaletteChoice.sketchbook);
      expect(t.palette, PaletteChoice.sketchbook);
      expect(told, 1);
      expect(ThemeController(SettingsStore(file)).palette, PaletteChoice.sketchbook);
      await t.setPalette(PaletteChoice.forest);
      expect(jsonDecode(file.readAsStringSync())['palette'], 'forest');
      expect(SettingsStore(file).loadPalette(), PaletteChoice.forest);
      await t.setPalette(PaletteChoice.grandPrix);
      expect(SettingsStore(file).loadPalette(), PaletteChoice.grandPrix);
    });
  });

  group('terminal_font_size (#338)', () {
    late Directory dir;
    late File file;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('pitwall-font');
      file = File('${dir.path}/pitwall/app_settings.json');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('없거나 정수가 아니거나 범위 밖이면 기본 13', () {
      expect(SettingsStore(file).loadTerminalFontSize(), 13);
      file.parent.createSync(recursive: true);
      for (final v in ['"15"', '9', '21', '14.5', 'null']) {
        file.writeAsStringSync('{"terminal_font_size": $v}');
        expect(SettingsStore(file).loadTerminalFontSize(), 13, reason: v);
      }
      file.writeAsStringSync('{"terminal_font_size": 18}');
      expect(SettingsStore(file).loadTerminalFontSize(), 18);
    });

    test('ThemeController: 범위 안으로 맞춰 바꾸고 알리며, 기본값이면 파일에서 뺀다', () async {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('{"theme": "dark"}');
      final t = ThemeController(SettingsStore(file));
      expect(t.terminalFontSize, 13);
      var told = 0;
      t.addListener(() => told++);

      await t.setTerminalFontSize(16);
      expect(t.terminalFontSize, 16);
      expect(told, 1);
      expect(jsonDecode(file.readAsStringSync()), {'theme': 'dark', 'terminal_font_size': 16});
      expect(ThemeController(SettingsStore(file)).terminalFontSize, 16);

      await t.setTerminalFontSize(99);
      expect(t.terminalFontSize, terminalFontMax);
      await t.setTerminalFontSize(terminalFontMax);
      expect(told, 2, reason: '같은 값이면 알리지 않는다');
      await t.setTerminalFontSize(1);
      expect(t.terminalFontSize, terminalFontMin);

      await t.setTerminalFontSize(terminalFontDefault);
      expect(jsonDecode(file.readAsStringSync()), {'theme': 'dark'});
    });
  });

  group('terminal_scrollback', () {
    late Directory dir;
    late File file;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('pitwall-scrollback');
      file = File('${dir.path}/pitwall/app_settings.json');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('없거나 고를 수 있는 값이 아니면 기본 5천 줄', () {
      expect(terminalScrollbackDefault, 5000);
      expect(terminalScrollbackChoices, [5000, 10000, 25000, 50000]);
      expect(SettingsStore(file).loadTerminalScrollback(), 5000);
      file.parent.createSync(recursive: true);
      for (final v in ['"10000"', '7000', '0', '-1', '10000.0', 'null']) {
        file.writeAsStringSync('{"terminal_scrollback": $v}');
        expect(SettingsStore(file).loadTerminalScrollback(), 5000, reason: v);
      }
      file.writeAsStringSync('{"terminal_scrollback": 25000}');
      expect(SettingsStore(file).loadTerminalScrollback(), 25000);
    });

    test('ThemeController: 바꾸면 알리고 저장하며, 기본값이면 파일에서 뺀다', () async {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('{"theme": "dark"}');
      final t = ThemeController(SettingsStore(file));
      expect(t.terminalScrollback, 5000);
      var told = 0;
      t.addListener(() => told++);

      await t.setTerminalScrollback(50000);
      expect(t.terminalScrollback, 50000);
      expect(told, 1);
      expect(jsonDecode(file.readAsStringSync()), {'theme': 'dark', 'terminal_scrollback': 50000});
      expect(ThemeController(SettingsStore(file)).terminalScrollback, 50000);

      await t.setTerminalScrollback(50000);
      await t.setTerminalScrollback(12345);
      expect(told, 1, reason: '같은 값이나 고를 수 없는 값은 무시한다');
      expect(t.terminalScrollback, 50000);

      await t.setTerminalScrollback(terminalScrollbackDefault);
      expect(jsonDecode(file.readAsStringSync()), {'theme': 'dark'});
    });
  });

  test('파일 경로가 없으면 저장은 아무것도 하지 않는다', () async {
    await SettingsStore(null).saveTheme(ThemeChoice.light);
  });

  group('server_exe (DESIGN.md 7.2)', () {
    const exe = r'D:\dev\pitwall\target\release\pitwall.exe';
    void write(String body) {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(body);
    }

    test('테마와 같은 파일에서 server_exe를 읽는다 (앞뒤 공백 제거)', () {
      write(jsonEncode({'theme': 'light', 'server_exe': '  $exe '}));
      final store = SettingsStore(file);
      expect(store.loadServerExe(), exe);
      expect(store.loadTheme(), ThemeChoice.light);
    });

    test('메모장 BOM이 있어도 두 필드를 읽는다', () {
      write('\uFEFF${jsonEncode({'theme': 'dark', 'server_exe': exe})}');
      expect(SettingsStore(file).loadServerExe(), exe);
      expect(SettingsStore(file).loadTheme(), ThemeChoice.dark);
    });

    test('없음·깨짐·문자열 아님·빈 값은 null', () {
      expect(SettingsStore(null).loadServerExe(), isNull);
      expect(SettingsStore(file).loadServerExe(), isNull);
      for (final body in ['{oops', '[1,2]', '{"server_exe": 3}', '{"server_exe": "  "}', '{"theme": "dark"}']) {
        write(body);
        expect(SettingsStore(file).loadServerExe(), isNull, reason: body);
      }
    });

    test('테마를 저장해도 server_exe와 모르는 필드는 지우지 않는다', () async {
      write(jsonEncode({'theme': 'dark', 'server_exe': exe, 'future_field': 1}));
      await ThemeController(SettingsStore(file)).setChoice(ThemeChoice.light);
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      expect(json, {'theme': 'light', 'server_exe': exe, 'future_field': 1});
      expect(SettingsStore(file).loadServerExe(), exe);
    });

    test('server_exe만 있는 파일(사용자가 직접 만든 것)에 테마를 더한다', () async {
      write('\uFEFF${jsonEncode({'server_exe': exe})}');
      await SettingsStore(file).saveTheme(ThemeChoice.dark);
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      expect(json, {'server_exe': exe, 'theme': 'dark'});
    });

    test('앱(테마 저장)은 server_exe를 만들지 않는다', () async {
      await SettingsStore(file).saveTheme(ThemeChoice.light);
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      expect(json.containsKey('server_exe'), isFalse);
    });
  });

  group('ThemeController', () {
    test('처음 값은 저장된 값, 바꾸면 알리고 저장한다', () async {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('{"theme": "dark"}');
      final c = ThemeController(SettingsStore(file));
      expect(c.choice, ThemeChoice.dark);
      var notified = 0;
      c.addListener(() => notified++);
      await c.setChoice(ThemeChoice.light);
      expect(c.choice, ThemeChoice.light);
      expect(notified, 1);
      expect(SettingsStore(file).loadTheme(), ThemeChoice.light);
      await c.setChoice(ThemeChoice.light);
      expect(notified, 1, reason: '같은 값이면 알리지 않는다');
    });

    test('ThemeChoice → ThemeMode', () {
      expect(ThemeChoice.light.mode.name, 'light');
      expect(ThemeChoice.dark.mode.name, 'dark');
      expect(ThemeChoice.system.mode.name, 'system');
    });
  });

  group('language (DESIGN.md 8.1 "언어")', () {
    void write(String body) {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(body);
    }

    test('없음·깨짐·모르는 값·잘못된 타입이면 system', () {
      expect(SettingsStore(null).loadLanguage(), LanguageChoice.system);
      expect(SettingsStore(file).loadLanguage(), LanguageChoice.system);
      for (final body in ['{oops', '[]', '{}', '{"language": "ja"}', '{"language": "KO"}', '{"language": 1}']) {
        write(body);
        expect(SettingsStore(file).loadLanguage(), LanguageChoice.system, reason: body);
      }
    });

    test('저장하고 다시 읽는다', () async {
      final store = SettingsStore(file);
      for (final c in LanguageChoice.values) {
        await store.saveLanguage(c);
        expect(SettingsStore(file).loadLanguage(), c);
      }
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      expect(json, {'language': 'en'}, reason: '언어 말고 다른 값(토큰·포트 등)은 넣지 않는다');
    });

    test('언어를 저장해도 theme·server_exe·sidebar_expanded·pet·모르는 필드는 그대로', () async {
      final before = {
        'theme': 'dark',
        'server_exe': r'D:\pitwall.exe',
        'sidebar_expanded': ['p1'],
        'pet': {'enabled': true, 'size': 64},
        'future_field': 1,
      };
      write('\uFEFF${jsonEncode(before)}');
      await LanguageController(SettingsStore(file), systemLocale: () => const Locale('ko')).setChoice(LanguageChoice.en);
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      expect(json, {...before, 'language': 'en'});
    });

    test('테마를 저장해도 language는 그대로', () async {
      write(jsonEncode({'language': 'en'}));
      await SettingsStore(file).saveTheme(ThemeChoice.light);
      expect(SettingsStore(file).loadLanguage(), LanguageChoice.en);
    });

    test('system 해석: Windows UI 언어가 한국어면 ko, 그 밖에는 en', () {
      expect(resolveLanguage(LanguageChoice.system, const Locale('ko')), AppLanguage.ko);
      expect(resolveLanguage(LanguageChoice.system, const Locale('ko', 'KR')), AppLanguage.ko);
      for (final l in [const Locale('en'), const Locale('en', 'US'), const Locale('ja', 'JP'), const Locale('zh'), const Locale('und')]) {
        expect(resolveLanguage(LanguageChoice.system, l), AppLanguage.en, reason: '$l');
      }
      expect(resolveLanguage(LanguageChoice.ko, const Locale('en')), AppLanguage.ko);
      expect(resolveLanguage(LanguageChoice.en, const Locale('ko')), AppLanguage.en);
    });
  });

  group('LanguageController', () {
    test('처음 값은 저장된 값이고 현재 사전(L)을 그 언어로 맞춘다', () {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('{"language": "en"}');
      final c = LanguageController(SettingsStore(file), systemLocale: () => const Locale('ko'));
      expect(c.choice, LanguageChoice.en);
      expect(c.language, AppLanguage.en);
      expect(currentLanguage, AppLanguage.en);
      expect(L.permAllow, 'Allow');
    });

    test('system이면 시스템 로케일을 따른다', () {
      LanguageController(SettingsStore(null), systemLocale: () => const Locale('ja'));
      expect(currentLanguage, AppLanguage.en);
      LanguageController(SettingsStore(null), systemLocale: () => const Locale('ko', 'KR'));
      expect(currentLanguage, AppLanguage.ko);
    });

    test('바꾸면 알리고 저장하고 현재 사전을 바꾼다. 같은 값이면 알리지 않는다', () async {
      final c = LanguageController(SettingsStore(file), systemLocale: () => const Locale('ko'));
      expect(c.choice, LanguageChoice.system);
      expect(currentLanguage, AppLanguage.ko);
      var notified = 0;
      c.addListener(() => notified++);
      await c.setChoice(LanguageChoice.en);
      expect(notified, 1);
      expect(L.permAllow, 'Allow');
      expect(SettingsStore(file).loadLanguage(), LanguageChoice.en);
      await c.setChoice(LanguageChoice.en);
      expect(notified, 1, reason: '같은 값이면 알리지 않는다');
      await c.setChoice(LanguageChoice.system);
      expect(notified, 2);
      expect(currentLanguage, AppLanguage.ko);
    });

    test('system일 때 시스템 언어가 바뀌면 따라가고, 직접 고른 언어는 그대로', () async {
      var locale = const Locale('ko');
      final c = LanguageController(SettingsStore(null), systemLocale: () => locale);
      var notified = 0;
      c.addListener(() => notified++);
      locale = const Locale('en');
      c.systemLocaleChanged();
      expect(currentLanguage, AppLanguage.en);
      expect(notified, 1);
      c.systemLocaleChanged();
      expect(notified, 1, reason: '해석 결과가 같으면 알리지 않는다');

      await c.setChoice(LanguageChoice.ko);
      locale = const Locale('ja');
      c.systemLocaleChanged();
      expect(currentLanguage, AppLanguage.ko);
    });
  });

  group('알림 켬/끔 (`notifications`, DESIGN.md 8.1 "알림 (앱)")', () {
    test('없거나 깨졌거나 객체가 아니면 빈 값. bool이 아닌 값과 모르는 키는 버린다', () {
      expect(SettingsStore(file).loadNotifyOverrides(), isEmpty);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('{"notifications": "off"}');
      expect(SettingsStore(file).loadNotifyOverrides(), isEmpty);
      file.writeAsStringSync('{"notifications": {"done": false, "needs_input": "no", "other": true}}');
      expect(SettingsStore(file).loadNotifyOverrides(), {'done': false});
    });

    test('한 값만 바꾸고 다른 알림 값·다른 필드는 그대로 둔다', () async {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('{"theme": "dark", "server_exe": "C:/x/pitwall.exe", "notifications": {"needs_input": false}}');
      final store = SettingsStore(file);
      await Future.wait([store.saveNotifyOverride('done', false), store.saveNotifyOverride('needs_permission', true)]);
      final json = jsonDecode(file.readAsStringSync()) as Map;
      expect(json['theme'], 'dark');
      expect(json['server_exe'], 'C:/x/pitwall.exe');
      expect(json['notifications'], {'needs_input': false, 'done': false, 'needs_permission': true});
    });
  });

  group('분할 배치 (`split_layouts`, DESIGN.md 8.1 "분할 화면")', () {
    test('저장하고 다시 읽는다. 다른 필드는 그대로', () async {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('{"theme": "dark"}');
      final store = SettingsStore(file);
      final layouts = {
        'p1': {
          'tree': {'pane': 0},
          'panes': [
            {'tabs': ['a', 'b'], 'active': 'b'},
          ],
          'active_pane': 0,
        },
      };
      await store.saveSplitLayouts(layouts);
      expect(SettingsStore(file).loadSplitLayouts(), layouts);
      expect((jsonDecode(file.readAsStringSync()) as Map)['theme'], 'dark');
    });

    test('없거나 깨졌거나 객체가 아니면 빈 값', () {
      expect(SettingsStore(file).loadSplitLayouts(), isEmpty);
      expect(SettingsStore(null).loadSplitLayouts(), isEmpty);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('{"split_layouts": [1]}');
      expect(SettingsStore(file).loadSplitLayouts(), isEmpty);
    });
  });

  group('읽기 캐시', () {
    test('여러 번 불러도 파일은 한 번만 읽고, 저장한 값은 바로 보인다', () async {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(jsonEncode({'theme': 'dark', 'language': 'en'}));
      final store = SettingsStore(file);
      store.loadTheme();
      store.loadLanguage();
      store.loadServerExe();
      expect(store.debugReads, 1);
      await store.saveTheme(ThemeChoice.light);
      expect(store.loadTheme(), ThemeChoice.light);
      expect(store.loadLanguage(), LanguageChoice.en);
      expect(store.debugReads, 1, reason: '자기가 쓴 값은 다시 읽지 않는다');
    });

    test('저장 직후 다른 쓰기(펫 설정)가 끼어들면 그 내용을 다시 읽어 다음 저장이 지우지 않는다', () async {
      final store = SettingsStore(file);
      store.debugAfterRename = () {
        store.debugAfterRename = null;
        file.writeAsStringSync(jsonEncode({'theme': 'dark', 'pet': {'on': true}}));
      };
      await store.saveTheme(ThemeChoice.dark);
      await store.saveLanguage(LanguageChoice.en);
      final json = jsonDecode(file.readAsStringSync()) as Map;
      expect(json['pet'], {'on': true});
      expect(json['language'], 'en');
    });

    test('밖에서 파일을 고치면(server_exe 직접 넣기) 다시 읽는다', () async {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('{}');
      final store = SettingsStore(file);
      expect(store.loadServerExe(), isNull);
      file.writeAsStringSync(jsonEncode({'server_exe': r'C:\x\pitwall.exe'}));
      expect(store.loadServerExe(), r'C:\x\pitwall.exe');
    });
  });

  test('Jira 계정을 지우면 그 사이트의 팀 보드·멈춤 상태·저장한 보기를 뺀다', () async {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(jsonEncode({
      'theme': 'dark',
      'jira_team_boards': {'s1': [1, 2], 's2': [3]},
      'jira_stalled_statuses': {'s1': ['10'], 's2': ['20']},
      'jira_views': [
        {'site_id': 's1', 'name': 'a', 'jql': 'x'},
        {'site_id': 's2', 'name': 'b', 'jql': 'y'},
      ],
    }));
    final store = SettingsStore(file);
    await store.forgetJiraSite('s1');
    final json = jsonDecode(SettingsStore(file).file!.readAsStringSync()) as Map;
    expect(json['jira_team_boards'], {'s2': [3]});
    expect(json['jira_stalled_statuses'], {'s2': ['20']});
    expect(json['jira_views'], [
      {'site_id': 's2', 'name': 'b', 'jql': 'y'},
    ]);
    expect(json['theme'], 'dark');
    // 열려 있던 화면이 지우기 전 값을 들고 저장해도 되살아나지 않는다.
    await store.saveJiraTeamBoards({'s1': [9], 's2': [3]});
    await store.saveJiraStalledStatuses({'s1': ['1']});
    expect(store.loadJiraTeamBoards(), {'s2': [3]});
    expect(store.loadJiraStalledStatuses(), isEmpty);
  });

  group('깨진 파일', () {
    test('저장하면 깨진 파일을 .bad로 남기고 기본값에서 시작한다', () async {
      file.parent.createSync(recursive: true);
      const broken = '{"theme": "dark", "update_check": false,';
      file.writeAsStringSync(broken);
      final store = SettingsStore(file);
      expect(store.loadTheme(), ThemeChoice.system);
      await store.saveLanguage(LanguageChoice.en);
      expect(File('${file.path}.bad').readAsStringSync(), broken);
      expect(jsonDecode(file.readAsStringSync()), {'language': 'en'});
      // 다음 저장은 새 파일에 이어 쓰고 .bad는 그대로 둔다.
      await store.saveTheme(ThemeChoice.light);
      expect(jsonDecode(file.readAsStringSync()), {'language': 'en', 'theme': 'light'});
      expect(File('${file.path}.bad').readAsStringSync(), broken);
    });

    test('.bad는 하나만: 다시 깨지면 덮어쓴다', () async {
      file.parent.createSync(recursive: true);
      File('${file.path}.bad').writeAsStringSync('old');
      file.writeAsStringSync('[1]');
      await SettingsStore(file).saveTheme(ThemeChoice.dark);
      expect(File('${file.path}.bad').readAsStringSync(), '[1]');
      expect(dir.listSync(recursive: true).whereType<File>().length, 2);
    });

    test('읽지 못한 파일(깨짐이 아니라 읽기 실패)은 덮어쓰지 않는다', () async {
      Directory(file.path).createSync(recursive: true);
      await SettingsStore(file).saveTheme(ThemeChoice.dark);
      expect(File('${file.path}.tmp').existsSync(), isFalse);
      expect(File('${file.path}.bad').existsSync(), isFalse);
    });

    test('정상 파일은 .bad를 만들지 않는다', () async {
      await SettingsStore(file).saveTheme(ThemeChoice.dark);
      await SettingsStore(file).saveTheme(ThemeChoice.light);
      expect(File('${file.path}.bad').existsSync(), isFalse);
    });
  });

  test('펫 설정도 같은 저장 차례를 탄다: 동시에 저장해도 서로 지우지 않는다', () async {
    final store = SettingsStore(file);
    final pet = PetSettingsStore.shared(store);
    await Future.wait([
      store.saveTheme(ThemeChoice.dark),
      pet.save(const PetSettings(size: 96)),
      store.saveLanguage(LanguageChoice.en),
    ]);
    final json = jsonDecode(file.readAsStringSync()) as Map;
    expect(json['theme'], 'dark');
    expect(json['language'], 'en');
    expect((json['pet'] as Map)['size'], 96);
    expect(pet.load().size, 96);
    expect(identical(pet.file, store.file), isTrue);
  });
}
