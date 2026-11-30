// 앱 안 업데이트: 버전·태그 형식, 세 버전 일치, 릴리스 응답 해석, 설치 판정, 실행 인자 (DESIGN.md M6.6).

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/update/release.dart';
import 'package:pitwall_app/update/version.dart';

String release(String tag, {List<String> assets = const [releaseAsset, '$releaseAsset.sha256']}) => jsonEncode({
  'tag_name': tag,
  'assets': [
    for (final a in assets) {'name': a, 'browser_download_url': 'https://example.invalid/$a'},
  ],
});

void main() {
  final current = ReleaseVersion.parse('0.2.1')!;

  group('ReleaseVersion', () {
    test('태그는 정확히 v<정수>.<정수>.<정수>만 받는다', () {
      expect(ReleaseVersion.parseTag('v1.2.3')?.tag, 'v1.2.3');
      expect(ReleaseVersion.parseTag('v10.0.12')?.tag, 'v10.0.12');
      for (final bad in ['1.2.3', 'v1.2', 'v1.2.3-rc1', 'v1.2.3 ', ' v1.2.3', 'v1.2.3&calc', 'v01.2.3x', 'V1.2.3', '']) {
        expect(ReleaseVersion.parseTag(bad), isNull, reason: bad);
      }
    });

    test('비교는 숫자 순서다', () {
      ReleaseVersion v(String s) => ReleaseVersion.parse(s)!;
      expect(v('0.10.0') > v('0.9.9'), isTrue);
      expect(v('1.0.0') > v('0.99.99'), isTrue);
      expect(v('0.2.1') > v('0.2.1'), isFalse);
      expect(v('0.2.0') > v('0.2.1'), isFalse);
    });

    test('앱 버전 상수, pubspec, Cargo.toml이 같다', () {
      expect(ReleaseVersion.parse(appVersion), isNotNull);
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final pub = RegExp(r'^version:\s*([0-9.]+)\+', multiLine: true).firstMatch(pubspec)!.group(1);
      final cargo = File('../Cargo.toml').readAsStringSync();
      final ws = RegExp(r'\[workspace\.package\][^\[]*?^version\s*=\s*"([^"]+)"', multiLine: true).firstMatch(cargo)!;
      expect(pub, appVersion);
      expect(ws.group(1), appVersion);
    });
  });

  group('interpretRelease', () {
    test('더 높은 태그와 자산이 있으면 새 버전', () {
      final r = interpretRelease(200, release('v0.3.0'), current);
      expect(r, isA<UpdateAvailable>());
      expect((r as UpdateAvailable).version.tag, 'v0.3.0');
    });

    test('같거나 낮으면 최신', () {
      expect(interpretRelease(200, release('v0.2.1'), current), isA<UpToDate>());
      expect(interpretRelease(200, release('v0.1.9'), current), isA<UpToDate>());
    });

    test('자산이 아직 없으면 최신으로 본다', () {
      expect(interpretRelease(200, release('v0.3.0', assets: ['other.zip']), current), isA<UpToDate>());
    });

    test('200이 아니거나 JSON이 깨졌거나 태그 형식이 다르면 확인 실패', () {
      expect(interpretRelease(404, release('v0.3.0'), current), isA<CheckFailed>());
      expect(interpretRelease(200, '{not json', current), isA<CheckFailed>());
      expect(interpretRelease(200, '[]', current), isA<CheckFailed>());
      expect(interpretRelease(200, release('v0.3.0-beta'), current), isA<CheckFailed>());
      expect(interpretRelease(200, jsonEncode({'tag_name': 'v0.3.0', 'assets': 'x'}), current), isA<CheckFailed>());
    });
  });

  group('checkForUpdate', () {
    test('정해진 주소와 헤더로 한 번 묻는다', () async {
      Uri? uri;
      Map<String, String>? headers;
      final r = await checkForUpdate(
        current: current,
        fetch: (u, h) async {
          uri = u;
          headers = h;
          return (status: 200, body: release('v0.3.0'));
        },
      );
      expect(r, isA<UpdateAvailable>());
      expect(uri.toString(), 'https://api.github.com/repos/lima1016/pitwall/releases/latest');
      expect(headers, {'User-Agent': 'pitwall-app', 'Accept': 'application/vnd.github+json'});
    });

    test('네트워크 오류는 확인 실패', () async {
      final r = await checkForUpdate(current: current, fetch: (_, _) async => throw const SocketException('down'));
      expect(r, isA<CheckFailed>());
    });
  });

  group('설치 가능 판정', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('pitwall-update-'));
    tearDown(() => dir.deleteSync(recursive: true));

    String exe() => '${dir.path}${Platform.pathSeparator}pitwall_app.exe';
    void touch(String name) => File('${dir.path}${Platform.pathSeparator}$name').writeAsStringSync('');

    test('pitwall.exe와 uninstall.ps1이 함께 있을 때만', () {
      expect(canSelfUpdate(exe()), isFalse);
      touch('pitwall.exe');
      expect(canSelfUpdate(exe()), isFalse);
      touch('uninstall.ps1');
      expect(canSelfUpdate(exe()), isTrue);
    });
  });

  test('실행 인자와 환경 변수', () {
    final l = updateLaunch(ReleaseVersion.parseTag('v0.3.0')!, r'C:\Users\me\AppData\Local\Programs\pitwall');
    expect(l.exe, 'cmd.exe');
    expect(l.args, [
      '/c',
      'start',
      'pitwall update',
      'powershell.exe',
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-Command',
      'irm https://raw.githubusercontent.com/lima1016/pitwall/v0.3.0/install.ps1 | iex',
    ]);
    expect(l.environment, {
      'PITWALL_VERSION': 'v0.3.0',
      'PITWALL_INSTALL_DIR': r'C:\Users\me\AppData\Local\Programs\pitwall',
      'PITWALL_UPDATE': '1',
    });
  });
}
