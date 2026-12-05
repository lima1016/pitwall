// config.toml [notifications] 읽기. 실제 ~/.pitwall은 건드리지 않고 임시 폴더만 쓴다.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/notify/notify_prefs.dart';
import 'package:pitwall_app/notify/notify_rules.dart';
import 'package:pitwall_app/settings/app_settings.dart';

void expectPrefs(NotifyPrefs p, {required bool perm, required bool input, required bool done}) {
  expect(p.needsPermission, perm, reason: 'needs_permission');
  expect(p.needsInput, input, reason: 'needs_input');
  expect(p.done, done, reason: 'done');
}

void main() {
  group('parseNotifyPrefs', () {
    test('서버가 쓰는 모양 그대로', () {
      const text = '''
port = 7311

[[projects]]
name = "cdp-backend"
path = "C:/work/cdp-backend"

[notifications]
needs_permission = false
needs_input = true
done = true
''';
      expectPrefs(parseNotifyPrefs(text), perm: false, input: true, done: true);
    });

    test('빠진 키는 기본값, 표가 없으면 모두 기본값', () {
      expectPrefs(parseNotifyPrefs('[notifications]\ndone = false\n'), perm: true, input: true, done: false);
      expectPrefs(parseNotifyPrefs('port = 7311\n'), perm: true, input: true, done: true);
      expectPrefs(parseNotifyPrefs(''), perm: true, input: true, done: true);
    });

    test('주석, 공백, 따옴표 키, CRLF, BOM', () {
      const text = '\uFEFF# 알림\r\n[ notifications ]  # 표\r\n  "needs_input"=false # 끔\r\n\tdone = true\r\n';
      expectPrefs(parseNotifyPrefs(text), perm: true, input: false, done: true);
    });

    test('다른 표의 같은 이름 키는 읽지 않는다', () {
      const text = '[other]\nneeds_permission = false\n[notifications]\ndone = true\n[after]\nneeds_input = false\n';
      expectPrefs(parseNotifyPrefs(text), perm: true, input: true, done: true);
    });

    test('최상위 점 표기 notifications.키', () {
      expectPrefs(parseNotifyPrefs('notifications.needs_permission = false\n'), perm: false, input: true, done: true);
    });

    test('true/false가 아닌 값은 무시하고 기본값', () {
      const text = '[notifications]\nneeds_permission = "no"\nneeds_input = 0\ndone = yes\n';
      expectPrefs(parseNotifyPrefs(text), perm: true, input: true, done: true);
    });

    test('깨진 줄이 있어도 나머지는 읽는다', () {
      const text = '[notifications\n=== \n[notifications]\nneeds_input = false\n';
      expectPrefs(parseNotifyPrefs(text), perm: true, input: false, done: true);
    });
  });

  group('readNotifyPrefs', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('pitwall-notify-'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('파일이 없거나 위치를 모르면 기본값', () {
      expectPrefs(readNotifyPrefs(File('${dir.path}/config.toml')), perm: true, input: true, done: true);
      expectPrefs(readNotifyPrefs(null), perm: true, input: true, done: true);
    });

    test('파일을 읽는다', () {
      final f = File('${dir.path}/config.toml')..writeAsStringSync('[notifications]\ndone = false\n');
      expectPrefs(readNotifyPrefs(f), perm: true, input: true, done: false);
    });

    test('알릴 때마다 부르지만 파일이 그대로면 다시 읽지 않고, 바뀌면 다시 읽는다', () {
      final f = File('${dir.path}/config.toml')..writeAsStringSync('[notifications]\ndone = false\n');
      final before = debugNotifyConfigReads;
      expectPrefs(readNotifyPrefs(f), perm: true, input: true, done: false);
      expectPrefs(readNotifyPrefs(f), perm: true, input: true, done: false);
      expect(debugNotifyConfigReads - before, 1);
      f.writeAsStringSync('[notifications]\nneeds_input = false\ndone = true\n');
      expectPrefs(readNotifyPrefs(f), perm: true, input: false, done: true);
      expect(debugNotifyConfigReads - before, 2);
    });

    test('UTF-8이 아니어도 기본값으로 떨어진다', () {
      final f = File('${dir.path}/config.toml')..writeAsBytesSync([0xff, 0xfe, 0x00, 0xd8, 0x41]);
      expectPrefs(readNotifyPrefs(f), perm: true, input: true, done: true);
    });

    test('위치: runtime.json과 같은 폴더 (PITWALL_HOME, 아니면 ~/.pitwall)', () {
      final sep = Platform.isWindows ? r'\' : '/';
      expect(configFile({'PITWALL_HOME': dir.path})!.path, '${dir.path}${sep}config.toml');
      expect(configFile({'USERPROFILE': r'C:\Users\me'})!.path, 'C:\\Users\\me$sep.pitwall${sep}config.toml');
      expect(configFile({}), isNull);
    });
  });

  test('effectiveNotifyPrefs: 앱 설정 > config.toml > 기본(켬)', () {
    final dir = Directory.systemTemp.createTempSync('pitwall_notify_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final config = File('${dir.path}${Platform.pathSeparator}config.toml')
      ..writeAsStringSync('[notifications]\nneeds_permission = false\nneeds_input = false\n');
    final json = File('${dir.path}${Platform.pathSeparator}app_settings.json')
      ..writeAsStringSync('{"notifications": {"needs_input": true, "done": false}}');
    final p = effectiveNotifyPrefs(SettingsStore(json), config);
    expect(p.needsPermission, isFalse, reason: '앱 설정에 없으면 config.toml');
    expect(p.needsInput, isTrue, reason: '앱 설정이 앞선다');
    expect(p.done, isFalse);
    expectPrefs(effectiveNotifyPrefs(SettingsStore(null), null), perm: true, input: true, done: true);
  });
}
