// 앱 오류 기록 (DESIGN.md M6.7 "앱 오류 기록").

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/settings/error_log.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('pitwall_errlog_'));
  tearDown(() => dir.deleteSync(recursive: true));

  File logIn(Directory d) => File('${d.path}${Platform.pathSeparator}logs${Platform.pathSeparator}app.log');

  test('기본 위치는 %APPDATA%\\pitwall\\logs\\app.log, APPDATA가 없으면 기록하지 않는다', () {
    final f = errorLogFile({'APPDATA': r'C:\Users\u\AppData\Roaming'})!;
    expect(f.path.replaceAll(r'\', '/'), endsWith('pitwall/logs/app.log'));
    expect(errorLogFile({}), isNull);
    ErrorLog(null).record('x', 'boom', null);
  });

  test('머리 한 줄(시각·종류·메시지)과 스택을 남기고, 메시지는 잘라서 한 줄로', () {
    final f = logIn(dir);
    final log = ErrorLog(f, maxMessage: 10, clock: () => DateTime.utc(2026, 12, 1, 9));
    log.record('flutter', 'line one\nline two is long', StackTrace.fromString('#0 a\n#1 b\n'));
    final text = f.readAsStringSync();
    expect(text, '2026-12-01T09:00:00.000Z [flutter] line one l…\n    #0 a\n    #1 b\n');
  });

  test('크기를 넘으면 app.log.1 하나로 돌린다', () {
    final f = logIn(dir);
    final log = ErrorLog(f, maxBytes: 120, clock: () => DateTime.utc(2026));
    for (var i = 0; i < 10; i++) {
      log.record('uncaught', 'error number $i', null);
    }
    expect(f.lengthSync(), lessThanOrEqualTo(120));
    expect(log.previous!.existsSync(), isTrue);
    expect(f.readAsStringSync(), contains('error number 9'));
    expect(File('${log.previous!.path}.1').existsSync(), isFalse, reason: '이전 파일은 하나만');
  });

  test('쓸 수 없는 위치여도 던지지 않는다', () {
    // 파일이 있어야 할 자리에 폴더가 있다.
    final f = logIn(dir);
    Directory(f.path).createSync(recursive: true);
    ErrorLog(f).record('flutter', 'boom', null);
  });

  test('install은 FlutterError.onError를 감싸 기록하고 기존 처리도 부른다', () {
    final f = logIn(dir);
    final original = FlutterError.onError;
    var forwarded = 0;
    FlutterError.onError = (_) => forwarded++;
    final dispatcherOriginal = PlatformDispatcher.instance.onError;
    addTearDown(() {
      FlutterError.onError = original;
      PlatformDispatcher.instance.onError = dispatcherOriginal;
    });
    ErrorLog(f).install();
    FlutterError.onError!(FlutterErrorDetails(exception: StateError('broken widget')));
    expect(forwarded, 1);
    expect(f.readAsStringSync(), contains('[flutter] Bad state: broken widget'));

    expect(PlatformDispatcher.instance.onError!(ArgumentError('async'), StackTrace.empty), isFalse);
    expect(f.readAsStringSync(), contains('[uncaught] Invalid argument(s): async'));
  });
}
