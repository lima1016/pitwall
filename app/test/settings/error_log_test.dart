// 앱 오류 기록.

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
    final f = errorLogFile({'APPDATA': r'C:\Users\u\AppData\Roaming'}, macos: false)!;
    expect(f.path.replaceAll(r'\', '/'), endsWith('pitwall/logs/app.log'));
    expect(errorLogFile({}, macos: false), isNull);
    ErrorLog(null).record('x', 'boom', null);
  });

  test('머리 한 줄(시각·종류·메시지)과 스택을 남기고, 메시지는 잘라서 한 줄로', () async {
    final f = logIn(dir);
    final log = ErrorLog(f, maxMessage: 10, clock: () => DateTime.utc(2026, 12, 1, 9));
    log.record('flutter', 'line one\nline two is long', StackTrace.fromString('#0 a\n#1 b\n'));
    await log.flush();
    final text = f.readAsStringSync();
    expect(text, '2026-12-01T09:00:00.000Z [flutter] line one l…\n    #0 a\n    #1 b\n');
  });

  test('크기를 넘으면 app.log.1 하나로 돌린다', () async {
    final f = logIn(dir);
    final log = ErrorLog(f, maxBytes: 120, clock: () => DateTime.utc(2026));
    for (var i = 0; i < 10; i++) {
      log.record('uncaught', 'error number $i', null);
      await log.flush();
    }
    expect(f.lengthSync(), lessThanOrEqualTo(120));
    expect(log.previous!.existsSync(), isTrue);
    expect(f.readAsStringSync(), contains('error number 9'));
    expect(File('${log.previous!.path}.1').existsSync(), isFalse, reason: '이전 파일은 하나만');
  });

  test('쓸 수 없는 위치여도 던지지 않는다', () async {
    // 파일이 있어야 할 자리에 폴더가 있다.
    final f = logIn(dir);
    Directory(f.path).createSync(recursive: true);
    final log = ErrorLog(f)..record('flutter', 'boom', null);
    await log.flush();
  });

  test('UI 스레드에서 바로 쓰지 않는다: record는 파일을 건드리지 않고 돌아오고, 나중에 비동기로 쓴다', () async {
    final f = logIn(dir);
    final log = ErrorLog(f)..record('flutter', 'boom', null);
    expect(f.existsSync(), isFalse);
    await log.flush();
    expect(f.readAsStringSync(), contains('[flutter] boom'));
  });

  test('같은 오류가 잇따르면 한 번 쓰고 횟수만 남긴다. 시간 창이 지나면 다시 쓴다', () async {
    final f = logIn(dir);
    var now = DateTime.utc(2026, 12, 1);
    final log = ErrorLog(f, clock: () => now);
    for (var i = 0; i < 500; i++) {
      log.record('flutter', 'overflow by 3px', StackTrace.fromString('#0 build'));
    }
    log.record('flutter', 'other error', null);
    await log.flush();
    var text = f.readAsStringSync();
    expect('overflow by 3px'.allMatches(text), hasLength(1));
    expect(text, contains('previous error repeated 499 more time(s)'));
    expect(text.indexOf('repeated'), lessThan(text.indexOf('other error')), reason: '다른 오류 앞에 횟수');

    // 같은 오류라도 1분이 지나면 다시 쓴다. 끝에 남은 반복은 flush가 쓴다.
    log.record('flutter', 'other error', null);
    now = now.add(const Duration(minutes: 2));
    log.record('flutter', 'other error', null);
    await log.flush();
    text = f.readAsStringSync();
    expect('other error'.allMatches(text), hasLength(2));
    expect(text, contains('previous error repeated 1 more time(s)'));
  });

  test('1분에 정한 개수까지만 쓰고, 넘친 개수는 다음 창 첫 줄에 남긴다', () async {
    final f = logIn(dir);
    var now = DateTime.utc(2026, 12, 1);
    final log = ErrorLog(f, maxPerWindow: 3, clock: () => now);
    for (var i = 0; i < 10; i++) {
      log.record('uncaught', 'distinct $i', null);
    }
    await log.flush();
    expect(RegExp(r'distinct \d').allMatches(f.readAsStringSync()), hasLength(3));
    now = now.add(const Duration(minutes: 1));
    log.record('uncaught', 'later', null);
    await log.flush();
    final text = f.readAsStringSync();
    expect(text, contains('[dropped] 7 error(s) not logged'));
    expect(text, contains('later'));
  });

  test('install은 FlutterError.onError를 감싸 기록하고 기존 처리도 부른다', () async {
    final f = logIn(dir);
    final original = FlutterError.onError;
    var forwarded = 0;
    FlutterError.onError = (_) => forwarded++;
    final dispatcherOriginal = PlatformDispatcher.instance.onError;
    addTearDown(() {
      FlutterError.onError = original;
      PlatformDispatcher.instance.onError = dispatcherOriginal;
    });
    final log = ErrorLog(f)..install();
    FlutterError.onError!(FlutterErrorDetails(exception: StateError('broken widget')));
    expect(forwarded, 1);
    await log.flush();
    expect(f.readAsStringSync(), contains('[flutter] StateError'));

    expect(PlatformDispatcher.instance.onError!(ArgumentError('async'), StackTrace.empty), isFalse);
    await log.flush();
    expect(f.readAsStringSync(), contains('[uncaught] ArgumentError'));
    PlatformDispatcher.instance.onError!(
      const FormatException('Bearer private-token', 'private-prompt'),
      StackTrace.fromString(
        '#0 parse (package:pitwall_app/api/types.dart:23:4)\n#1 private-input (file:///secret.dart:2:1)',
      ),
    );
    await log.flush();
    final text = f.readAsStringSync();
    expect(text, contains('FormatException'));
    expect(text, contains('package:pitwall_app/api/types.dart:23:4'));
    expect(text, isNot(contains('private-')));
    expect(text, isNot(contains('secret.dart')));
    expect(text, isNot(contains('broken widget')));
  });
}
