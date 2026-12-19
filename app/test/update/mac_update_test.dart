// macOS 앱 안 업데이트 (DESIGN.md M6.11).

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/update/installer.dart';
import 'package:pitwall_app/update/mac_update.dart';
import 'package:pitwall_app/update/release.dart';
import 'package:pitwall_app/update/update_controller.dart';
import 'package:pitwall_app/update/update_log.dart';

const _bins = ['pitwall_app', 'pitwall', 'pitwall-hook'];

Uint8List zipOf({List<String> bins = _bins, List<ArchiveFile> extra = const []}) {
  final a = Archive();
  for (final b in bins) {
    a.addFile(ArchiveFile.string('pitwall.app/Contents/MacOS/$b', b));
  }
  extra.forEach(a.addFile);
  return ZipEncoder().encodeBytes(a);
}

Matcher failsWith(UpdateFailReason r) => throwsA(isA<UpdateFailure>().having((e) => e.reason, 'reason', r));

void main() {
  test('번들 폴더는 pitwall.app 안에서 돌 때만', () {
    expect(macBundleOf('/Applications/pitwall.app/Contents/MacOS/pitwall_app'), '/Applications/pitwall.app');
    expect(macBundleOf('/Users/u/My Apps/pitwall.app/Contents/MacOS/pitwall_app'), '/Users/u/My Apps/pitwall.app');
    // 개발 빌드(pitwall_app.app), 이름을 바꾼 앱, Windows 경로.
    expect(macBundleOf('/b/Products/Debug/pitwall_app.app/Contents/MacOS/pitwall_app'), isNull);
    expect(macBundleOf('/Applications/notpitwall.app/Contents/MacOS/pitwall_app'), isNull);
    expect(macBundleOf(r'C:\pitwall\pitwall_app.exe'), isNull);
  });

  test('작업 폴더는 같은 폴더의 숨은 이름', () {
    expect(updateWorkDir('/Applications/pitwall.app'), '/Applications/.pitwall.app.update');
    expect(macStagedBundle('/Applications/pitwall.app'), '/Applications/.pitwall.app.update/new/pitwall.app');
  });

  group('zip 검사', () {
    test('실행 파일 셋이 든 pitwall.app만 받는다', () {
      checkMacZip(zipOf());
      expect(() => checkMacZip(zipOf(bins: ['pitwall_app', 'pitwall'])), failsWith(UpdateFailReason.archive));
      expect(() => checkMacZip(Uint8List.fromList([1, 2, 3])), failsWith(UpdateFailReason.archive));
    });

    test('번들 밖으로 나가는 경로와 링크는 거절한다', () {
      for (final name in ['../evil', 'pitwall.app/../../evil', '/etc/evil', 'other.app/x']) {
        expect(
          () => checkMacZip(zipOf(extra: [ArchiveFile.string(name, 'x')])),
          failsWith(UpdateFailReason.archive),
          reason: name,
        );
      }
      checkMacZip(zipOf(extra: [ArchiveFile.symlink('pitwall.app/Contents/Frameworks/A', 'Versions/Current/A')]));
      for (final to in ['/etc', '../../../evil']) {
        expect(
          () => checkMacZip(zipOf(extra: [ArchiveFile.symlink('pitwall.app/Contents/link', to)])),
          failsWith(UpdateFailReason.archive),
          reason: to,
        );
      }
    });
  });

  test('다시 켜기: 앱이 끝나기를 기다렸다 연다. 경로는 인자로만 넘긴다', () {
    final l = macRelaunch('/Applications/a"; rm x/pitwall.app', 42);
    expect(l.exe, '/bin/sh');
    expect(l.args.sublist(2), ['pitwall-relaunch', '42', '/Applications/a"; rm x/pitwall.app']);
    expect(l.args[1], isNot(contains('rm x')));
  });

  group('적용', () {
    late Directory dir;
    late List<String> steps;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('pitwall-mac-update-');
      steps = [];
    });
    tearDown(() => dir.deleteSync(recursive: true));

    UpdateController make({Object? swapError, bool stopped = true, bool rollbackFails = false}) => UpdateController(
      store: SettingsStore(File('${dir.path}/app_settings.json')),
      installDir: '${dir.path}/pitwall.app',
      installable: true,
      log: UpdateLog(File('${dir.path}/update.log')),
      readZip: (_) async => Uint8List(3),
      readSum: (_) async => null,
      readSig: (_) async => base64.encode(List.filled(64, 0)),
      verifySignature: (_, _) async => true,
      stage: ({required installDir, required zip, version, current}) async {
        createUpdateWork(installDir);
        steps.add('stage');
      },
      swapBundle: (d) {
        if (rollbackFails && steps.contains('stop')) throw const UpdateFailure(UpdateFailReason.swap);
        steps.add('swap');
        if (swapError != null) throw swapError;
      },
      stopServer: () async {
        steps.add('stop');
        return stopped;
      },
      launch: (l) async => steps.add('launch ${l.exe}'),
      quit: () => steps.add('quit'),
    );

    testWidgets('맞바꾸고 나서 서버를 끄고 다시 켠다', variant: TargetPlatformVariant.only(TargetPlatform.macOS), (t) async {
      final c = make();
      await c.prepareZip('/x/pitwall-macos-arm64.zip');
      await c.apply();
      expect(steps, ['stage', 'swap', 'stop', 'launch /bin/sh', 'quit']);
      c.dispose();
    });

    testWidgets('종료 실패 시 원래 번들로 복구한다', variant: TargetPlatformVariant.only(TargetPlatform.macOS), (t) async {
      final c = make(stopped: false);
      await c.prepareZip('/x/pitwall-macos-arm64.zip');
      await c.apply();
      expect(steps, ['stage', 'swap', 'stop', 'swap']);
      expect(c.installError, UpdateFailReason.stop);
      c.dispose();
    });

    testWidgets('복구까지 실패하면 이전 번들을 자동으로 삭제하지 않는다', variant: TargetPlatformVariant.only(TargetPlatform.macOS), (t) async {
      final c = make(stopped: false, rollbackFails: true);
      await c.prepareZip('/x/pitwall-macos-arm64.zip');
      await c.apply();
      expect(c.installError, UpdateFailReason.swap);
      expect(clearWorkDir(c.installDir), isFalse);
      c.dispose();
    });

    testWidgets('맞바꾸지 못하면 서버를 끄지 않고 앱에 남는다', variant: TargetPlatformVariant.only(TargetPlatform.macOS), (t) async {
      final c = make(swapError: const UpdateFailure(UpdateFailReason.swap, 'errno=1'));
      await c.prepareZip('/x/pitwall-macos-arm64.zip');
      await c.apply();
      expect(steps, ['stage', 'swap']);
      expect(c.installError, UpdateFailReason.swap);
      expect(c.staged, isNull);
      expect(File('${dir.path}/update.log').readAsStringSync(), contains('errno=1'));
      c.dispose();
    });
  });

  // 명령은 가짜(어느 OS에서나 돈다). 진짜 명령은 아래 "실제 번들"이 macOS CI에서 본다.
  group('준비 버전 확인', () {
    late Directory dir;
    late String installed;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('pitwall-mac-stage-');
      installed = '${dir.path}/pitwall.app';
    });
    tearDown(() => dir.deleteSync(recursive: true));

    CommandRunner inside(String version) =>
        (exe, args) async => (code: 0, out: exe.endsWith('PlistBuddy') ? '$version\n' : '');
    final v021 = ReleaseVersion.parse('0.2.1')!, v030 = ReleaseVersion.parse('0.3.0')!;

    test('고른 zip(태그 없음): 지금보다 낮으면 older, 같거나 높으면 준비', () async {
      await expectLater(
        stageMacUpdate(installDir: installed, zip: zipOf(), current: v021, run: inside('0.2.0')),
        failsWith(UpdateFailReason.older),
      );
      expect(Directory(updateWorkDir(installed)).existsSync(), isFalse);
      for (final v in ['0.2.1', '0.3.0']) {
        await stageMacUpdate(installDir: installed, zip: zipOf(), current: v021, run: inside(v));
        expect(File('${updateWorkDir(installed)}/pending.json').existsSync(), isTrue, reason: v);
      }
      await expectLater(
        stageMacUpdate(installDir: installed, zip: zipOf(), current: v021, run: inside('garbage')),
        failsWith(UpdateFailReason.version),
      );
    });

    test('릴리스: 안의 버전이 태그와 같고 지금보다 높아야 한다(같은 버전도 거부)', () async {
      await stageMacUpdate(installDir: installed, zip: zipOf(), version: v030, current: v021, run: inside('0.3.0'));
      for (final (v, tag) in [('0.2.1', v021), ('0.2.0', v030)]) {
        await expectLater(
          stageMacUpdate(installDir: installed, zip: zipOf(), version: tag, current: v021, run: inside(v)),
          failsWith(UpdateFailReason.version),
          reason: '$v in $tag',
        );
      }
    });
  });

  // 진짜 ditto·codesign·renamex_np. macOS CI에서만 돈다.
  group('실제 번들', skip: Platform.isMacOS ? false : 'macOS에서만', () {
    late Directory dir;
    late String installed;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('pitwall-mac-real-');
      installed = '${dir.path}/Apps/pitwall.app';
    });
    tearDown(() => dir.deleteSync(recursive: true));

    void sh(String exe, List<String> args) {
      final r = Process.runSync(exe, args);
      expect(r.exitCode, 0, reason: '$exe ${r.stderr}');
    }

    void bundle(String path, String version) {
      Directory('$path/Contents/MacOS').createSync(recursive: true);
      for (final b in _bins) {
        File('/bin/echo').copySync('$path/Contents/MacOS/$b');
      }
      File('$path/Contents/Info.plist').writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>pitwall_app</string>
<key>CFBundleIdentifier</key><string>dev.pitwall.test</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
</dict></plist>
''');
      sh('/usr/bin/codesign', ['--force', '--deep', '--sign', '-', path]);
    }

    Uint8List zipped(String version, {void Function(String path)? tamper}) {
      final path = '${dir.path}/build/pitwall.app';
      bundle(path, version);
      tamper?.call(path);
      sh('/usr/bin/ditto', ['-c', '-k', '--keepParent', path, '${dir.path}/new.zip']);
      return File('${dir.path}/new.zip').readAsBytesSync();
    }

    String versionOf(String path) =>
        '${Process.runSync('/usr/libexec/PlistBuddy', ['-c', 'Print :CFBundleShortVersionString', '$path/Contents/Info.plist']).stdout}'
            .trim();

    final v1 = ReleaseVersion.parse('1.0.0')!, v2 = ReleaseVersion.parse('1.1.0')!;

    test('풀어 두고 맞바꾸면 새 버전이고, 다음 실행은 성공으로 본다', () async {
      bundle(installed, '1.0.0');
      expect(canSelfUpdateMac('$installed/Contents/MacOS/pitwall_app'), isTrue);
      await stageMacUpdate(installDir: installed, zip: zipped('1.1.0'), version: v2, current: v1);
      expect(versionOf(installed), '1.0.0', reason: '준비는 설치된 앱을 건드리지 않는다');
      swapMacBundle(installed);
      expect(versionOf(installed), '1.1.0');
      sh('/usr/bin/codesign', ['--verify', '--deep', '--strict', installed]);
      expect(versionOf(macStagedBundle(installed)), '1.0.0');
      expect(readUpdateOutcome(installed, v2), isA<UpdateSucceeded>());
    });

    test('버전이 다르거나 서명이 깨진 번들은 준비하지 않는다', () async {
      bundle(installed, '1.0.0');
      await expectLater(
        stageMacUpdate(installDir: installed, zip: zipped('1.0.5'), version: v2, current: v1),
        failsWith(UpdateFailReason.version),
      );
      await expectLater(
        stageMacUpdate(
          installDir: installed,
          zip: zipped(
            '1.1.0',
            tamper: (p) => File('$p/Contents/Info.plist').writeAsStringSync('\n', mode: FileMode.append),
          ),
          version: v2,
          current: v1,
        ),
        failsWith(UpdateFailReason.archive),
      );
      expect(Directory(updateWorkDir(installed)).existsSync(), isFalse);
      expect(versionOf(installed), '1.0.0');
    });

    test('맞바꿀 것이 없으면 실패하고 설치된 앱은 그대로다', () {
      bundle(installed, '1.0.0');
      expect(() => swapMacBundle(installed), failsWith(UpdateFailReason.swap));
      expect(versionOf(installed), '1.0.0');
    });
  });
}
