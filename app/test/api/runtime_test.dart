import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/runtime.dart';

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('pitwall_rt_'));
  tearDown(() => dir.deleteSync(recursive: true));

  File file(String name) => File('${dir.path}${Platform.pathSeparator}$name');

  group('runtimeFile', () {
    final s = Platform.pathSeparator;

    test('PITWALL_HOME이 있으면 그 아래 runtime.json', () {
      final f = runtimeFile({'PITWALL_HOME': r'C:\ph', 'USERPROFILE': r'C:\Users\u'});
      expect(f!.path, 'C:\\ph${s}runtime.json');
    });

    test('PITWALL_HOME이 비어 있으면 %USERPROFILE%\\.pitwall', () {
      final f = runtimeFile({'PITWALL_HOME': '', 'USERPROFILE': r'C:\Users\u'});
      expect(f!.path, 'C:\\Users\\u$s.pitwall${s}runtime.json');
    });

    test('홈을 모르면 null', () {
      expect(runtimeFile({}), isNull);
    });
  });

  group('readRuntimeFile', () {
    test('파일이 없으면 missing', () {
      expect(readRuntimeFile(file('runtime.json')), isA<RuntimeMissing>());
      expect(readRuntimeFile(null), isA<RuntimeMissing>());
    });

    test('깨진 JSON은 invalid', () {
      final f = file('runtime.json')..writeAsStringSync('{not json');
      expect(readRuntimeFile(f), isA<RuntimeInvalid>());
    });

    test('필드가 빠지거나 타입이 틀리면 invalid', () {
      for (final body in [
        '[]',
        '{"port": 7311}',
        '{"token": "t"}',
        '{"port": "7311", "token": "t"}',
        '{"port": 0, "token": "t"}',
        '{"port": 70000, "token": "t"}',
        '{"port": 7311, "token": ""}',
      ]) {
        final f = file('runtime.json')..writeAsStringSync(body);
        expect(readRuntimeFile(f), isA<RuntimeInvalid>(), reason: body);
      }
    });

    test('정상이면 포트와 토큰. 모르는 필드는 무시', () {
      final f = file('runtime.json')
        ..writeAsStringSync('{"port": 7311, "token": "abc123", "pid": 42, "extra": true}');
      final r = readRuntimeFile(f);
      expect(r, isA<RuntimeOk>());
      final info = (r as RuntimeOk).info;
      expect(info.port, 7311);
      expect(info.token, 'abc123');
      expect(info.pid, 42);
    });

    test('pid가 없거나 숫자가 아니면 null (포트·토큰은 그대로 쓴다)', () {
      for (final body in ['{"port": 1, "token": "t"}', '{"port": 1, "token": "t", "pid": "42"}', '{"port": 1, "token": "t", "pid": 0}']) {
        final f = file('runtime.json')..writeAsStringSync(body);
        final r = readRuntimeFile(f);
        expect(r, isA<RuntimeOk>(), reason: body);
        expect((r as RuntimeOk).info.pid, isNull, reason: body);
      }
    });

    test('UTF-8 BOM이 있어도 읽는다', () {
      final f = file('runtime.json')
        ..writeAsBytesSync([0xEF, 0xBB, 0xBF, ...'{"port": 1, "token": "t"}'.codeUnits]);
      expect(readRuntimeFile(f), isA<RuntimeOk>());
    });
  });

  test('토큰은 toString에 나오지 않는다', () {
    const info = RuntimeInfo(port: 7311, token: 'secret-token-value');
    expect(info.toString(), isNot(contains('secret-token-value')));
    expect(RuntimeOk(info).toString(), isNot(contains('secret-token-value')));
  });
}
