// 업데이트 기록 파일.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/update/installer.dart';
import 'package:pitwall_app/update/update_log.dart';

void main() {
  final sep = Platform.pathSeparator;
  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('pitwall-ulog-');
    file = File('${dir.path}${sep}logs${sep}update.log');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('위치는 %APPDATA%\\pitwall\\logs\\update.log, APPDATA가 없으면 null', () {
    expect(updateLogFile({'APPDATA': r'C:\Users\u\AppData\Roaming'}, macos: false)!.path,
        endsWith('pitwall${sep}logs${sep}update.log'));
    expect(updateLogFile({}, macos: false), isNull);
  });

  test('macOS는 ~/Library/Application Support/pitwall/logs', () {
    expect(updateLogFile({'HOME': '/Users/u'}, macos: true)!.path,
        '/Users/u/Library/Application Support/pitwall/logs/update.log');
  });

  test('줄마다 UTC 시각을 붙여 더하고, 폴더가 없으면 만든다', () {
    final log = UpdateLog(file, clock: () => DateTime.utc(2026, 12, 2, 13, 0, 0));
    log.append(['a', 'b']);
    log.append(['c']);
    expect(file.readAsStringSync(), '2026-12-02T13:00:00.000Z a\n2026-12-02T13:00:00.000Z b\n2026-12-02T13:00:00.000Z c\n');
  });

  test('상한을 넘으면 .1 하나로 돌린다', () {
    final log = UpdateLog(file, maxBytes: 100);
    log.append(['x' * 90]);
    log.append(['y' * 90]);
    expect(File('${file.path}.1').readAsStringSync(), contains('x' * 90));
    expect(file.readAsStringSync(), contains('y' * 90));
    expect(file.readAsStringSync(), isNot(contains('x' * 90)));
  });

  test('파일이 없으면(null) 아무것도 하지 않고, 쓰기 실패도 던지지 않는다', () {
    UpdateLog(null).append(['a']);
    // 폴더 자리에 파일이 있어 만들 수 없다.
    File('${dir.path}${sep}logs').writeAsStringSync('x');
    UpdateLog(file).append(['a']);
  });

  group('내려받기 실패 설명', () {
    final uri = Uri.parse('https://release-assets.githubusercontent.com/x/y.zip?token=SECRET');

    test('호스트와 예외 종류만 남기고 쿼리·메시지는 넣지 않는다', () {
      final d = downloadFailureDetail(const SocketException('boom', osError: OSError('refused', 10061)), uri);
      expect(d, 'socket errno=10061 host=release-assets.githubusercontent.com');
      expect(d, isNot(contains('SECRET')));
      expect(downloadFailureDetail(const HandshakeException('bad cert'), uri), 'tls host=release-assets.githubusercontent.com');
      expect(downloadFailureDetail(const HttpException('x'), uri), 'http_error host=release-assets.githubusercontent.com');
      expect(downloadFailureDetail(StateError('x'), uri), 'other StateError host=release-assets.githubusercontent.com');
    });
  });
}
