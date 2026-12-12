// 앱 안 업데이트: 버전·태그 형식, 세 버전 일치, 릴리스 응답 해석, 설치 판정, 실행 인자 (DESIGN.md M6.6).

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/update/release.dart';
import 'package:pitwall_app/update/version.dart';

const allAssets = [releaseAsset, releaseSumAsset, releaseSigAsset];

String release(String tag, {List<String> assets = allAssets, String? base}) =>
    jsonEncode({
      'tag_name': tag,
      'assets': [
        for (final a in assets)
          {
            'name': a,
            'browser_download_url': '${base ?? 'https://github.com/lima1016/pitwall/releases/download/$tag'}/$a',
          },
      ],
    });

void main() {
  final current = ReleaseVersion.parse('0.2.1')!;

  group('ReleaseVersion', () {
    test('태그는 정확히 v<정수>.<정수>.<정수>만 받는다', () {
      expect(ReleaseVersion.parseTag('v1.2.3')?.tag, 'v1.2.3');
      expect(ReleaseVersion.parseTag('v10.0.12')?.tag, 'v10.0.12');
      for (final bad in [
        '1.2.3',
        'v1.2',
        'v1.2.3-rc1',
        'v1.2.3 ',
        ' v1.2.3',
        'v1.2.3&calc',
        'v01.2.3x',
        'V1.2.3',
        '',
      ]) {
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
      expect(
        r.zipUrl.toString(),
        'https://github.com/lima1016/pitwall/releases/download/v0.3.0/pitwall-windows-x64.zip',
      );
      expect(r.sumUrl.toString(), '${r.zipUrl}.sha256');
      expect(r.sigUrl.toString(), '${r.zipUrl}.sig');
    });

    test('macOS는 macOS zip이 올라온 뒤에만 새 버전으로 본다', () {
      const win = [releaseAsset, releaseSumAsset, releaseSigAsset];
      expect(interpretRelease(200, release('v0.3.0', assets: win), current, mac: true), isA<UpToDate>());
      final noSig = release('v0.3.0', assets: [...win, releaseMacAsset, '$releaseMacAsset.sha256']);
      expect(interpretRelease(200, noSig, current, mac: true), isA<UpToDate>(), reason: '서명이 없으면 받지 않는다');
      final all = release(
        'v0.3.0',
        assets: [...win, releaseMacAsset, '$releaseMacAsset.sha256', '$releaseMacAsset.sig'],
      );
      final r = interpretRelease(200, all, current, mac: true) as UpdateAvailable;
      for (final u in [r.zipUrl, r.sumUrl, r.sigUrl]) {
        expect(u.pathSegments.last, startsWith(releaseMacAsset));
      }
    });

    test('.sha256 자산이 없으면 앱에서 설치하지 않는다(최신으로 본다)', () {
      final noSum = release('v0.3.0', assets: [releaseAsset, releaseSigAsset]);
      expect(interpretRelease(200, noSum, current), isA<UpToDate>());
    });

    test('.sig 자산이 없으면 앱에서 설치하지 않는다(서명 없는 릴리스, 최신으로 본다)', () {
      final noSig = release('v0.3.0', assets: [releaseAsset, releaseSumAsset]);
      expect(interpretRelease(200, noSig, current), isA<UpToDate>());
    });

    test('.sig 주소가 다른 태그면 받지 않는다', () {
      final body = jsonEncode({
        'tag_name': 'v0.3.0',
        'assets': [
          for (final a in [releaseAsset, releaseSumAsset])
            {'name': a, 'browser_download_url': 'https://github.com/lima1016/pitwall/releases/download/v0.3.0/$a'},
          {
            'name': releaseSigAsset,
            'browser_download_url': 'https://github.com/lima1016/pitwall/releases/download/v0.2.9/$releaseSigAsset',
          },
        ],
      });
      expect(interpretRelease(200, body, current), isA<UpToDate>());
    });

    test('자산 주소가 이 저장소·이 태그·https가 아니면 받지 않는다', () {
      for (final base in [
        'https://github.com/someone/pitwall/releases/download/v0.3.0',
        'https://github.com/lima1016/pitwall/releases/download/v0.2.9',
        'http://github.com/lima1016/pitwall/releases/download/v0.3.0',
        'https://evil.example/lima1016/pitwall/releases/download/v0.3.0',
      ]) {
        expect(interpretRelease(200, release('v0.3.0', base: base), current), isA<UpToDate>(), reason: base);
      }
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

  test('작업 폴더는 설치 폴더 옆 .update', () {
    expect(updateWorkDir(r'C:\Programs\pitwall'), r'C:\Programs\pitwall.update');
    expect(updateWorkDir(r'C:\Programs\pitwall\'), r'C:\Programs\pitwall.update');
    expect(updateWorkDir('/opt/pitwall/'), '/opt/pitwall.update');
  });

  test('교체 도우미 실행: PowerShell·cmd 없이 apply.exe update-apply', () {
    final sep = Platform.pathSeparator;
    final l = updateLaunch(r'C:\Programs\pitwall', ReleaseVersion.parse('0.3.0'), lang: 'en');
    expect(
      l.exe,
      r'C:\Programs\pitwall.update'
      '${sep}apply.exe',
    );
    expect(l.args, ['update-apply', '--target', r'C:\Programs\pitwall', '--version', '0.3.0', '--lang', 'en']);
    expect(l.workingDirectory, r'C:\Programs\pitwall.update');
    // 진행 창 언어(M6.10). 기본은 한국어.
    expect(
      updateLaunch(r'C:\Programs\pitwall', null).args,
      ['update-apply', '--target', r'C:\Programs\pitwall', '--lang', 'ko'],
    );
  });
}
