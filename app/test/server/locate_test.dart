// 서버 실행 파일 찾기 순서와 경로 검증 (DESIGN.md 7.2).

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/server/app_settings.dart';
import 'package:pitwall_app/server/locate.dart';

const appExe = r'C:\Program Files\pitwall\pitwall_app.exe';
const beside = r'C:\Program Files\pitwall\pitwall.exe';
const fromSettings = r'D:\dev\pitwall\target\release\pitwall.exe';
const inPath = r'C:\tools\bin\pitwall.exe';
const pathEnv = r'C:\Windows\System32;C:\tools\bin';

LocateResult run(Set<String> files, {String? settings, String? path = pathEnv}) => locateServerExe(
  appExe: appExe,
  settingsExe: settings,
  pathEnv: path,
  isFile: (p) => files.contains(p.toLowerCase()),
);

Set<String> lower(Iterable<String> s) => s.map((e) => e.toLowerCase()).toSet();

void main() {
  group('찾는 순서', () {
    test('(1) 앱 exe 옆이 먼저', () {
      final r = run(lower([beside, fromSettings, inPath]), settings: fromSettings);
      expect(r, isA<ExeFound>().having((f) => f.path, 'path', beside).having((f) => f.source, 'src', ExeSource.besideApp));
    });

    test('(2) 옆에 없으면 app_settings.json의 server_exe', () {
      final r = run(lower([fromSettings, inPath]), settings: fromSettings);
      expect(r, isA<ExeFound>().having((f) => f.path, 'path', fromSettings).having((f) => f.source, 'src', ExeSource.settings));
    });

    test('(3) 그다음 PATH', () {
      final r = run(lower([inPath]), settings: fromSettings);
      expect(r, isA<ExeFound>().having((f) => f.path, 'path', inPath).having((f) => f.source, 'src', ExeSource.path));
    });

    test('못 찾으면 본 위치를 순서대로 돌려준다', () {
      final r = run({}, settings: fromSettings);
      expect(r, isA<ExeNotFound>().having((n) => n.searched, 'searched', [beside, fromSettings, 'PATH']));
    });

    test('설정이 없으면 본 위치에도 없다', () {
      final r = run({}, settings: null);
      expect((r as ExeNotFound).searched, [beside, 'PATH']);
    });
  });

  group('경로 검증', () {
    test('server_exe가 상대 경로면 무시하고 PATH로 간다', () {
      final r = run(lower([r'pitwall.exe', inPath]), settings: r'pitwall.exe');
      expect((r as ExeFound).source, ExeSource.path);
    });

    test('server_exe의 파일 이름이 pitwall.exe가 아니면 무시한다', () {
      const evil = r'C:\Users\me\Downloads\evil.exe';
      final r = run(lower([evil]), settings: evil, path: '');
      expect(r, isA<ExeNotFound>());
    });

    test('파일 이름은 대소문자를 가리지 않는다', () {
      const upper = r'D:\Dev\PITWALL.EXE';
      final r = run(lower([upper]), settings: upper, path: '');
      expect((r as ExeFound).path, upper);
    });

    test('PATH의 상대 경로 항목(현재 폴더 바꿔치기)과 빈 항목은 건너뛴다', () {
      final r = locateServerExe(
        appExe: appExe,
        settingsExe: null,
        pathEnv: r'.;;bin;"C:\quoted dir";C:\tools\bin\',
        isFile: (p) => p == r'.\pitwall.exe' || p == r'bin\pitwall.exe' || p == r'C:\tools\bin\pitwall.exe',
      );
      expect((r as ExeFound).path, r'C:\tools\bin\pitwall.exe');
    });

    test('따옴표로 감싼 PATH 항목도 읽는다', () {
      final r = locateServerExe(
        appExe: appExe,
        settingsExe: null,
        pathEnv: r'"C:\quoted dir"',
        isFile: (p) => p == r'C:\quoted dir\pitwall.exe',
      );
      expect((r as ExeFound).path, r'C:\quoted dir\pitwall.exe');
    });

    test('디렉터리나 없는 파일은 후보가 아니다 (실제 파일 시스템)', () {
      final dir = Directory.systemTemp.createTempSync('pitwall_loc_');
      addTearDown(() => dir.deleteSync(recursive: true));
      Directory('${dir.path}\\pitwall.exe').createSync(); // 같은 이름의 폴더
      final app = '${dir.path}\\pitwall_app.exe';
      expect(locateServerExe(appExe: app, settingsExe: null, pathEnv: ''), isA<ExeNotFound>());

      final other = Directory('${dir.path}\\real')..createSync();
      final exe = File('${other.path}\\pitwall.exe')..writeAsStringSync('MZ');
      final r = locateServerExe(appExe: app, settingsExe: exe.path, pathEnv: '');
      expect((r as ExeFound).path, exe.path);
    });
  });

  group('app_settings.json의 server_exe', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('pitwall_settings_'));
    tearDown(() => dir.deleteSync(recursive: true));

    File file(String text) => File('${dir.path}\\app_settings.json')..writeAsStringSync(text);

    test('위치: %APPDATA%\\pitwall\\app_settings.json', () {
      expect(appSettingsFile({'APPDATA': r'C:\Users\me\AppData\Roaming'})?.path,
          r'C:\Users\me\AppData\Roaming\pitwall\app_settings.json');
      expect(appSettingsFile({}), isNull);
      expect(appSettingsFile({'APPDATA': ''}), isNull);
    });

    test('테마와 함께 있는 server_exe를 읽는다', () {
      expect(readServerExeSetting(file(jsonEncode({'theme': 'light', 'server_exe': fromSettings}))), fromSettings);
    });

    test('BOM이 있어도 읽는다', () {
      expect(readServerExeSetting(file('\uFEFF${jsonEncode({'server_exe': fromSettings})}')), fromSettings);
    });

    test('없음·깨짐·문자열 아님·빈 값은 null', () {
      expect(readServerExeSetting(File('${dir.path}\\nope.json')), isNull);
      expect(readServerExeSetting(null), isNull);
      expect(readServerExeSetting(file('{oops')), isNull);
      expect(readServerExeSetting(file('[1,2]')), isNull);
      expect(readServerExeSetting(file(jsonEncode({'server_exe': 3}))), isNull);
      expect(readServerExeSetting(file(jsonEncode({'server_exe': '  '}))), isNull);
      expect(readServerExeSetting(file(jsonEncode({'theme': 'dark'}))), isNull);
    });
  });
}
