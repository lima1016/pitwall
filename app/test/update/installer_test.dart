// 업데이트 준비: sha256 해석, zip 풀기와 경로 검사, 작업 폴더 준비, 지난 결과 읽기 (DESIGN.md M6.8).

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/update/installer.dart';
import 'package:pitwall_app/update/registry.dart';
import 'package:pitwall_app/update/release.dart';

/// 이름 → 내용으로 zip을 만든다.
Uint8List makeZip(Map<String, String> files) {
  final a = Archive();
  files.forEach((name, body) {
    final data = utf8.encode(body);
    a.add(ArchiveFile(name, data.length, data));
  });
  return Uint8List.fromList(ZipEncoder().encode(a));
}

Uint8List releaseZip() => makeZip({
  'pitwall_app.exe': 'new app',
  'pitwall.exe': 'new server',
  'data/app.so': 'so',
  'data/flutter_assets/a.txt': 'a',
});

class FakeRegistry implements DisplayVersionStore {
  FakeRegistry(this.value);
  String? value;
  int writes = 0;

  @override
  String? read() => value;

  @override
  void write(String version) {
    writes++;
    value = version;
  }

  String? uninstall;

  @override
  String? readUninstall() => uninstall;

  @override
  void writeUninstall(String command) => uninstall = command;
}

void main() {
  final sep = Platform.pathSeparator;
  late Directory root;
  late String install;
  late String work;

  setUp(() {
    root = Directory.systemTemp.createTempSync('pitwall-inst-');
    install = '${root.path}${sep}pitwall';
    work = '$install.update';
    Directory(install).createSync();
    File('$install${sep}pitwall.exe').writeAsStringSync('old server');
    File('$install${sep}pitwall_app.exe').writeAsStringSync('old app');
    File('$install${sep}uninstall.ps1').writeAsStringSync('uninstall');
  });
  tearDown(() => root.deleteSync(recursive: true));

  String read(String path) => File(path).readAsStringSync();

  group('sha256', () {
    test('hex와 이름이 든 줄, hex만 있는 줄을 읽는다', () {
      final h = 'A' * 64;
      expect(parseSha256('$h  pitwall-windows-x64.zip\n'), 'a' * 64);
      expect(parseSha256('  ${'b' * 64}'), 'b' * 64);
    });

    test('형식이 다르면 null', () {
      expect(parseSha256(''), isNull);
      expect(parseSha256('a' * 63), isNull);
      expect(parseSha256('${'g' * 64} x'), isNull);
    });

    test('바이트 해시', () {
      expect(sha256Hex(utf8.encode('abc')), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
    });
  });

  group('zip 항목 경로', () {
    test('보통 경로는 조각으로', () {
      expect(safeEntryPath('data/app.so'), ['data', 'app.so']);
      expect(safeEntryPath(r'data\flutter_assets\x'), ['data', 'flutter_assets', 'x']);
      expect(safeEntryPath('data/'), ['data']);
    });

    test('위험한 경로는 null', () {
      for (final bad in ['', '/etc/x', r'\x', '../x', 'a/../../x', r'C:\x', 'C:x', 'a/./b', 'x:stream']) {
        expect(safeEntryPath(bad), isNull, reason: bad);
      }
    });
  });

  group('unpackZip', () {
    test('풀고 폴더 구조를 지킨다', () {
      final dest = '${root.path}${sep}out';
      unpackZip(releaseZip(), dest);
      expect(read('$dest${sep}pitwall_app.exe'), 'new app');
      expect(read('$dest${sep}data${sep}flutter_assets${sep}a.txt'), 'a');
    });

    test('위험한 항목이 있으면 아무것도 쓰지 않는다', () {
      final dest = '${root.path}${sep}out';
      final zip = makeZip({'pitwall_app.exe': 'a', 'pitwall.exe': 'b', '../evil.txt': 'x'});
      expect(() => unpackZip(zip, dest), throwsA(isA<UpdateFailure>()));
      expect(Directory(dest).existsSync(), isFalse);
      expect(File('${root.path}${sep}evil.txt').existsSync(), isFalse);
    });

    test('필수 파일이 루트에 없으면 거부', () {
      final zip = makeZip({'pitwall_app.exe': 'a', 'sub/pitwall.exe': 'b'});
      expect(
        () => unpackZip(zip, '${root.path}${sep}out'),
        throwsA(isA<UpdateFailure>().having((e) => e.reason, 'reason', UpdateFailReason.archive)),
      );
    });

    test('zip이 아니면 archive 실패', () {
      expect(
        () => unpackZip(Uint8List.fromList(utf8.encode('not a zip')), '${root.path}${sep}out'),
        throwsA(isA<UpdateFailure>().having((e) => e.reason, 'reason', UpdateFailReason.archive)),
      );
    });
  });

  group('stageUpdate', () {
    test('new·apply.exe·pending.json·uninstall.ps1을 두고 설치 폴더는 그대로', () async {
      await stageUpdate(installDir: install, zip: releaseZip(), version: ReleaseVersion.parse('0.3.0'));
      expect(read('$work${sep}new${sep}pitwall_app.exe'), 'new app');
      expect(read('$work${sep}new${sep}uninstall.ps1'), 'uninstall');
      expect(read('$work${sep}apply.exe'), 'old server', reason: '지금 설치된 pitwall.exe 사본');
      expect(jsonDecode(read('$work${sep}pending.json')), {'version': '0.3.0'});
      expect(read('$install${sep}pitwall_app.exe'), 'old app');
    });

    test('지난번 작업 폴더가 남아 있으면 지우고 다시 만든다', () async {
      Directory('$work${sep}new${sep}stale').createSync(recursive: true);
      await stageUpdate(installDir: install, zip: releaseZip());
      expect(Directory('$work${sep}new${sep}stale').existsSync(), isFalse);
      expect(jsonDecode(read('$work${sep}pending.json')), {'version': null});
    });

    test('zip이 나쁘면 작업 폴더를 남기지 않는다', () async {
      await expectLater(
        stageUpdate(installDir: install, zip: makeZip({'readme.txt': 'x'})),
        throwsA(isA<UpdateFailure>()),
      );
      expect(Directory(work).existsSync(), isFalse);
      expect(read('$install${sep}pitwall_app.exe'), 'old app');
    });
  });

  group('readUpdateOutcome', () {
    final v030 = ReleaseVersion.parse('0.3.0')!;
    final v022 = ReleaseVersion.parse('0.2.2')!;

    void writeWork({Object? pending, Object? result}) {
      Directory(work).createSync();
      if (pending != null) File('$work${sep}pending.json').writeAsStringSync(jsonEncode(pending));
      if (result != null) File('$work${sep}result.json').writeAsStringSync(jsonEncode(result));
    }

    test('작업 폴더가 없으면 null', () {
      expect(readUpdateOutcome(install, v030), isNull);
    });

    test('ok이고 버전이 같으면 성공', () {
      writeWork(pending: {'version': '0.3.0'}, result: {'status': 'ok', 'version': '0.3.0'});
      final r = readUpdateOutcome(install, v030);
      expect(r, isA<UpdateSucceeded>());
      expect((r as UpdateSucceeded).version, v030);
    });

    test('zip 설치(버전 모름)는 ok면 지금 버전으로 성공', () {
      writeWork(pending: {'version': null}, result: {'status': 'ok'});
      expect((readUpdateOutcome(install, v022) as UpdateSucceeded).version, v022);
    });

    test('failed면 이유와 함께 실패', () {
      writeWork(pending: {'version': '0.3.0'}, result: {'status': 'failed', 'reason': 'in_use'});
      expect((readUpdateOutcome(install, v022) as UpdateNotFinished).reason, 'in_use');
    });

    test('결과 없이 pending만 있으면: 지금 버전이 같으면 성공, 다르면 끊김', () {
      writeWork(pending: {'version': '0.3.0'});
      expect(readUpdateOutcome(install, v030), isA<UpdateSucceeded>());
      expect((readUpdateOutcome(install, v022) as UpdateNotFinished).reason, 'interrupted');
    });

    test('ok인데 지금 버전이 기대와 다르면 실패', () {
      writeWork(pending: {'version': '0.3.0'}, result: {'status': 'ok', 'version': '0.3.0'});
      expect((readUpdateOutcome(install, v022) as UpdateNotFinished).reason, 'version');
    });

    test('failed면 OS 오류 번호와 남은 프로그램 이름을 읽는다(형식 검사, 5개까지)', () {
      writeWork(
        pending: {'version': '0.3.0'},
        result: {
          'status': 'failed',
          'reason': 'swap',
          'os_error': 5,
          'holders': ['pitwall_app.exe', '<b>', 'a.exe', 'b.exe', 'c.exe', 'd.exe', 'e.exe', 7],
        },
      );
      final r = readUpdateOutcome(install, v022) as UpdateNotFinished;
      expect(r.reason, 'swap');
      expect(r.osError, 5);
      expect(r.holders, ['pitwall_app.exe', 'a.exe', 'b.exe', 'c.exe', 'd.exe']);
    });

    test('OS 오류 번호와 이름이 없거나 이상하면 비운다', () {
      writeWork(pending: {'version': '0.3.0'}, result: {'status': 'failed', 'reason': 'in_use', 'os_error': 'x', 'holders': 'x'});
      final r = readUpdateOutcome(install, v022) as UpdateNotFinished;
      expect(r.osError, isNull);
      expect(r.holders, isEmpty);
    });

    test('이상한 이유 문자열은 그대로 내지 않는다', () {
      writeWork(pending: {'version': '0.3.0'}, result: {'status': 'failed', 'reason': '<script>'});
      expect((readUpdateOutcome(install, v022) as UpdateNotFinished).reason, 'failed');
    });
  });

  group('제거 등록 버전', () {
    test('다르면 고치고, 같거나 키가 없으면 쓰지 않는다', () {
      final r = FakeRegistry('0.2.1');
      expect(syncDisplayVersion(r, '0.2.2'), isTrue);
      expect(r.value, '0.2.2');
      expect(syncDisplayVersion(r, '0.2.2'), isFalse);
      final none = FakeRegistry(null);
      expect(syncDisplayVersion(none, '0.2.2'), isFalse);
      expect(none.writes, 0);
    });

    test('제거 명령: 키가 있고 새 명령이 아니면 pitwall.exe uninstall-app으로 고친다 (M6.10)', () {
      final r = FakeRegistry('0.3.2')
        ..uninstall = r'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\P\pitwall\uninstall.ps1"';
      expect(syncUninstallCommand(r, r'C:\P\pitwall'), isTrue);
      expect(r.uninstall, r'"C:\P\pitwall\pitwall.exe" uninstall-app');
      expect(syncUninstallCommand(r, r'C:\P\pitwall'), isFalse, reason: '같으면 쓰지 않는다');
      final none = FakeRegistry(null);
      expect(syncUninstallCommand(none, r'C:\P\pitwall'), isFalse, reason: '등록이 없으면 만들지 않는다');
      expect(none.uninstall, isNull);
    });
  });
}
