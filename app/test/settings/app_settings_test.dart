import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/settings/app_settings.dart';

void main() {
  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('pitwall_settings_');
    file = File('${dir.path}${Platform.pathSeparator}pitwall${Platform.pathSeparator}app_settings.json');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('설정 파일 위치는 %APPDATA%\\pitwall\\app_settings.json, APPDATA가 없으면 null', () {
    expect(settingsFile({'APPDATA': r'C:\Users\u\AppData\Roaming'})!.path,
        r'C:\Users\u\AppData\Roaming\pitwall\app_settings.json');
    expect(settingsFile({}), isNull);
    expect(settingsFile({'APPDATA': ''}), isNull);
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

  test('파일 경로가 없으면 저장은 아무것도 하지 않는다', () async {
    await SettingsStore(null).saveTheme(ThemeChoice.light);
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
}
