import 'dart:async';
// 업데이트 상태: 자동 확인 설정, 지금 확인, 준비·실행, zip 설치, 지난 결과 (DESIGN.md M6.6, M6.8).

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/update/installer.dart';
import 'package:pitwall_app/update/registry.dart';
import 'package:pitwall_app/update/release.dart';
import 'package:pitwall_app/update/signature.dart';
import 'package:pitwall_app/update/update_controller.dart';
import 'package:pitwall_app/update/update_log.dart';

import 'fake_exe.dart';

/// 안의 앱 버전이 [version]인 릴리스 zip.
Uint8List releaseZip({String version = '0.3.0'}) {
  final a = Archive();
  for (final (name, data) in [('pitwall_app.exe', fakeAppExe(version)), ('pitwall.exe', utf8.encode('new server'))]) {
    a.add(ArchiveFile(name, data.length, data));
  }
  return Uint8List.fromList(ZipEncoder().encode(a));
}

/// 테스트 키(고정 시드)로 서명한 `.sig` 내용(base64)과 그 공개 키.
Future<({String sig, String pub})> testSign(List<int> message) async {
  final ed = DartEd25519();
  final pair = await ed.newKeyPairFromSeed(List.filled(32, 7));
  final pub = await pair.extractPublicKey();
  final sig = await ed.sign(message, keyPair: pair);
  return (sig: base64.encode(sig.bytes), pub: base64.encode(pub.bytes));
}

class FakeRegistry implements DisplayVersionStore {
  FakeRegistry(this.value);
  String? value;

  @override
  String? read() => value;

  @override
  void write(String version) => value = version;

  String? uninstall;

  @override
  String? readUninstall() => uninstall;

  @override
  void writeUninstall(String command) => uninstall = command;
}

void main() {
  final sep = Platform.pathSeparator;
  late Directory dir;
  late File file;
  late String install;
  late int fetches;
  late bool offline;
  Completer<void>? gate;
  late String tag;
  late List<UpdateLaunch> launched;
  late List<Uri> downloads;
  late int quits;
  late int serverStops;
  bool stopOk = true;
  late Uint8List zip;
  late String sum;
  late String sig;
  late String testKey;
  late FakeRegistry registry;
  late File logFile;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('pitwall-upd-');
    logFile = File('${dir.path}${sep}logs${sep}update.log');
    file = File('${dir.path}${sep}app_settings.json');
    install = '${dir.path}${sep}pitwall';
    Directory(install).createSync();
    File('$install${sep}pitwall.exe').writeAsStringSync('old server');
    File('$install${sep}uninstall.ps1').writeAsStringSync('u');
    fetches = 0;
    gate = null;
    offline = false;
    tag = 'v0.3.0';
    launched = [];
    downloads = [];
    quits = 0;
    serverStops = 0;
    zip = releaseZip();
    sum = '${sha256Hex(zip)}  $releaseAsset';
    final signed = await testSign(zip);
    sig = signed.sig;
    testKey = signed.pub;
    registry = FakeRegistry('0.2.0')..uninstall = 'powershell.exe -NoProfile -File "uninstall.ps1"';
  });
  tearDown(() => dir.deleteSync(recursive: true));

  String releaseBody(String t) => jsonEncode({
    'tag_name': t,
    'assets': [
      for (final a in [releaseAsset, releaseSumAsset, releaseSigAsset])
        {'name': a, 'browser_download_url': 'https://github.com/lima1016/pitwall/releases/download/$t/$a'},
    ],
  });

  UpdateController make({bool installable = true, UpdateLauncher? launch, Downloader? download}) => UpdateController(
    store: SettingsStore(file),
    current: ReleaseVersion.parse('0.2.1')!,
    installDir: install,
    installable: installable,
    fetch: (_, _) async {
      fetches++;
      await gate?.future;
      if (offline) throw const SocketException('offline');
      return (status: 200, body: releaseBody(tag));
    },
    log: UpdateLog(logFile),
    download:
        download ??
        (uri, max, onProgress) async {
          downloads.add(uri);
          final bytes = uri.path.endsWith('.sha256')
              ? Uint8List.fromList(utf8.encode(sum))
              : uri.path.endsWith('.sig')
              ? Uint8List.fromList(utf8.encode(sig))
              : zip;
          if (bytes.length > max) throw const UpdateFailure(UpdateFailReason.download);
          onProgress(bytes.length, bytes.length);
          return bytes;
        },
    readZip: (path) async => File(path).readAsBytes(),
    launch: launch ?? (l) async => launched.add(l),
    verifySignature: (zip, sig) => verifyUpdateSignature(zip, sig, keys: [testKey]),
    stopServer: () async {
      serverStops++;
      return stopOk;
    },
    registry: registry,
    quit: () => quits++,
  );

  /// 준비까지 마친 컨트롤러. 파일을 쓰므로 가짜 시계 밖에서 만든다(안에서 만든 Future를 밖에서 기다리면 멈춘다).
  Future<UpdateController> makeReady(WidgetTester tester) async => (await tester.runAsync(() async {
    final c = make();
    await c.checkNow();
    await c.prepare();
    return c;
  }))!;

  test('서버를 멈추지 못하면 교체하지 않고 재시도할 수 있다', () async {
    final c = make();
    await c.checkNow();
    await c.prepare();
    stopOk = false;
    await c.apply();
    expect(c.installError, UpdateFailReason.stop);
    expect(launched, isEmpty);
    expect(quits, 0);
    stopOk = true;
    await c.apply();
    expect(launched, hasLength(1));
  });

  test('자동 확인은 기본 켬이고 끄면 저장된다(다른 필드는 그대로)', () async {
    file.writeAsStringSync(jsonEncode({'theme': 'dark'}));
    final c = make();
    expect(c.autoCheck, isTrue);
    await c.setAutoCheck(false);
    expect(c.autoCheck, isFalse);
    final json = jsonDecode(file.readAsStringSync()) as Map;
    expect(json['update_check'], false);
    expect(json['theme'], 'dark');
    expect(make().autoCheck, isFalse);
  });

  test('[나중에]를 누른 단계는 저장되어 다시 켠 컨트롤러도 안다', () async {
    final c = make();
    expect(c.laterStage, isNull);
    await c.rememberLater('available:v0.3.0');
    expect(make().laterStage, 'available:v0.3.0');
  });

  testWidgets('자동 확인은 시작 5초 뒤 한 번', (tester) async {
    final c = make();
    c.scheduleAutoCheck();
    await tester.pump(const Duration(seconds: 4));
    expect(fetches, 0);
    await tester.pump(const Duration(seconds: 2));
    expect(fetches, 1);
    expect(c.phase, UpdatePhase.available);
    expect(c.available?.tag, 'v0.3.0');
    await tester.pump(const Duration(minutes: 10));
    expect(fetches, 1);
    c.dispose();
  });

  testWidgets('최신이면 그 뒤 6시간마다 다시 확인한다', (tester) async {
    tag = 'v0.2.1';
    final c = make();
    c.scheduleAutoCheck();
    await tester.pump(const Duration(seconds: 6));
    expect(fetches, 1);
    await tester.pump(const Duration(hours: 5, minutes: 59));
    expect(fetches, 1);
    await tester.pump(const Duration(minutes: 2));
    expect(fetches, 2);
    tag = 'v0.3.0';
    await tester.pump(const Duration(hours: 6));
    expect(fetches, 3);
    expect(c.phase, UpdatePhase.available);
    c.dispose();
  });

  testWidgets('새 버전을 찾은 뒤에도 6시간마다 확인해 더 높은 버전으로 바꾸고, 실패하면 그대로 둔다', (tester) async {
    final c = make();
    c.scheduleAutoCheck();
    await tester.pump(const Duration(seconds: 6));
    expect(c.available?.tag, 'v0.3.0');
    final phases = <UpdatePhase>{};
    c.addListener(() => phases.add(c.phase));
    offline = true;
    await tester.pump(const Duration(hours: 6));
    expect(fetches, 2);
    expect(c.available?.tag, 'v0.3.0');
    offline = false;
    tag = 'v0.4.0';
    await tester.pump(const Duration(hours: 6));
    expect(c.available?.tag, 'v0.4.0');
    expect(phases, {UpdatePhase.available}, reason: '확인 중 화면으로 깜빡이지 않는다');
    c.dispose();
  });

  testWidgets('받아 둔 것보다 높은 버전이 나오면 새 버전 있음으로 돌아가고, 같거나 실패하면 준비됨 그대로', (tester) async {
    final c = await makeReady(tester);
    expect(c.phase, UpdatePhase.ready);
    c.scheduleAutoCheck();
    await tester.pump(const Duration(seconds: 6));
    expect(c.staged?.version?.tag, 'v0.3.0');
    offline = true;
    await tester.pump(const Duration(hours: 6));
    expect(c.staged?.version?.tag, 'v0.3.0');
    offline = false;
    tag = 'v0.4.0';
    downloads.clear();
    await tester.pump(const Duration(hours: 6));
    expect(c.staged, isNull);
    expect(c.available?.tag, 'v0.4.0');
    expect(downloads, isEmpty, reason: '받는 것은 누를 때만');
    c.dispose();
  });

  testWidgets('자동 확인 응답을 기다리는 사이 적용을 시작했으면 준비된 것을 거두지 않는다', (tester) async {
    final c = await makeReady(tester);
    gate = Completer<void>();
    tag = 'v0.4.0';
    c.scheduleAutoCheck();
    await tester.pump(const Duration(seconds: 6));
    final applying = c.apply();
    gate!.complete();
    await applying;
    await tester.pump();
    expect(launched.single.args, contains('0.3.0'));
    expect(c.staged?.version?.tag, 'v0.3.0');
    c.dispose();
  });

  testWidgets('손으로 고른 zip이 준비됐으면 자동 확인하지 않는다', (tester) async {
    late UpdateController c;
    await tester.runAsync(() async {
      c = make();
      final f = File('${dir.path}/local.zip')..writeAsBytesSync(zip);
      File('${f.path}.sig').writeAsStringSync(sig);
      await c.prepareZip(f.path);
    });
    tag = 'v0.4.0';
    c.scheduleAutoCheck();
    await tester.pump(const Duration(hours: 7));
    expect(fetches, 0);
    expect(c.phase, UpdatePhase.ready);
    c.dispose();
  });

  test('[업데이트]는 받기 직전에 다시 확인해 그 사이 나온 최신 버전을 받는다', () async {
    final c = make();
    await c.checkNow();
    tag = 'v0.4.0';
    zip = releaseZip(version: '0.4.0');
    sum = '${sha256Hex(zip)}  $releaseAsset';
    sig = (await testSign(zip)).sig;
    await c.prepare();
    expect(c.staged?.version?.tag, 'v0.4.0');
    expect(downloads.every((u) => u.path.contains('/v0.4.0/')), isTrue);
  });

  test('받기 직전 확인이 실패하면 이미 찾은 버전을 받는다', () async {
    final c = make();
    await c.checkNow();
    offline = true;
    await c.prepare();
    expect(c.staged?.version?.tag, 'v0.3.0');
  });

  testWidgets('켜 둔 동안 자동 확인을 끄면 다음 주기에 묻지 않고, 다시 켜면 다음 주기부터 묻는다', (tester) async {
    tag = 'v0.2.1';
    final c = make();
    c.scheduleAutoCheck();
    await tester.pump(const Duration(seconds: 6));
    expect(fetches, 1);
    await tester.runAsync(() => c.setAutoCheck(false));
    await tester.pump(const Duration(hours: 6));
    expect(fetches, 1);
    await tester.runAsync(() => c.setAutoCheck(true));
    await tester.pump(const Duration(hours: 6));
    expect(fetches, 2);
    c.dispose();
  });

  testWidgets('dispose 뒤에는 묻지 않는다', (tester) async {
    tag = 'v0.2.1';
    final c = make();
    c.scheduleAutoCheck();
    c.dispose();
    await tester.pump(const Duration(hours: 12));
    expect(fetches, 0);
  });

  testWidgets('자동 확인을 끄면 스스로 접속하지 않는다', (tester) async {
    file.writeAsStringSync(jsonEncode({'update_check': false}));
    final c = make();
    c.scheduleAutoCheck();
    await tester.pump(const Duration(minutes: 1));
    expect(fetches, 0);
    expect(c.phase, UpdatePhase.idle);
    c.dispose();
  });

  test('[지금 확인]은 설정과 상관없이 확인한다', () async {
    file.writeAsStringSync(jsonEncode({'update_check': false}));
    final c = make();
    tag = 'v0.2.1';
    await c.checkNow();
    expect(fetches, 1);
    expect(c.phase, UpdatePhase.upToDate);
  });

  test('준비: 확인한 자산만 내려받아 검증·준비하고 준비됨이 된다. 서버·앱은 그대로', () async {
    final c = make();
    await c.checkNow();
    await c.prepare();
    expect(downloads.map((u) => u.pathSegments.last), [releaseSumAsset, releaseSigAsset, releaseAsset]);
    expect(File('$install.update${sep}new${sep}pitwall_app.exe').readAsBytesSync(), fakeAppExe('0.3.0'));
    expect(c.phase, UpdatePhase.ready);
    expect(c.staged?.version, ReleaseVersion.parse('0.3.0'));
    expect(c.available, isNull);
    expect(serverStops, 0, reason: '세션을 끝내지 않는다');
    expect(launched, isEmpty);
    expect(quits, 0);
    expect(c.installError, isNull);
  });

  test('적용: 준비된 뒤에만 서버를 끄고 apply.exe를 띄운 뒤 앱을 끝낸다', () async {
    final c = make();
    await c.checkNow();
    await c.apply();
    expect(launched, isEmpty, reason: '준비 전에는 적용하지 않는다');
    await c.prepare();
    await c.apply();
    expect(serverStops, 1);
    expect(launched.single.args, ['update-apply', '--target', install, '--version', '0.3.0', '--lang', 'ko']);
    expect(quits, 1);
  });

  test('준비됨인 동안 [지금 확인]은 무시한다', () async {
    final c = make();
    await c.checkNow();
    await c.prepare();
    tag = 'v0.4.0';
    final before = fetches;
    await c.checkNow();
    expect(fetches, before);
    expect(c.phase, UpdatePhase.ready);
  });

  test('서명된 옛 zip을 높은 태그로 올렸으면(안의 버전이 다르면) 준비하지 않는다', () async {
    zip = releaseZip(version: '0.2.0');
    sum = '${sha256Hex(zip)}  $releaseAsset';
    sig = (await testSign(zip)).sig;
    final c = make();
    await c.checkNow();
    await c.prepare();
    expect(c.installError, UpdateFailReason.version);
    expect(c.staged, isNull);
    expect(Directory('$install.update').existsSync(), isFalse);
    expect(logFile.readAsStringSync(), contains('prepare failed reason=version'));
  });

  test('체크섬이 다르면 준비하지 않고 앱은 그대로다', () async {
    sum = '${'0' * 64}  $releaseAsset';
    final c = make();
    await c.checkNow();
    await c.prepare();
    expect(c.installError, UpdateFailReason.checksum);
    expect(c.phase, UpdatePhase.available, reason: '다시 시도할 수 있다');
    expect(c.staged, isNull);
    expect(Directory('$install.update').existsSync(), isFalse);
    expect(serverStops, 0);
    expect(launched, isEmpty);
    expect(quits, 0);
    expect(logFile.readAsStringSync(), contains('prepare failed reason=checksum'));
  });

  group('서명', () {
    Future<UpdateController> prepared() async {
      final c = make();
      await c.checkNow();
      await c.prepare();
      return c;
    }

    void expectRejected(UpdateController c) {
      expect(c.installError, UpdateFailReason.signature);
      expect(c.phase, UpdatePhase.available, reason: '다시 시도할 수 있다');
      expect(c.staged, isNull);
      expect(Directory('$install.update').existsSync(), isFalse, reason: '풀기 전에 거부한다');
      expect(launched, isEmpty);
      expect(logFile.readAsStringSync(), contains('prepare failed reason=signature'));
    }

    test('다른 바이트에 대한 서명이면 sha256이 맞아도 거부한다', () async {
      sig = (await testSign([1, 2, 3])).sig;
      expectRejected(await prepared());
    });

    test('릴리스 키가 아닌 키로 서명했으면 거부한다', () async {
      final c = UpdateController(
        store: SettingsStore(file),
        current: ReleaseVersion.parse('0.2.1')!,
        installDir: install,
        installable: true,
        fetch: (_, _) async => (status: 200, body: releaseBody(tag)),
        log: UpdateLog(logFile),
        download: (uri, max, onProgress) async => uri.path.endsWith('.sha256')
            ? Uint8List.fromList(utf8.encode(sum))
            : uri.path.endsWith('.sig')
            ? Uint8List.fromList(utf8.encode(sig))
            : zip,
        launch: (l) async => launched.add(l),
        registry: registry,
        quit: () => quits++,
      );
      await c.checkNow();
      await c.prepare();
      expectRejected(c);
    });

    test('.sig 내용이 깨졌거나 64바이트가 아니면 거부한다', () async {
      for (final bad in ['', 'not base64!!', base64.encode(List.filled(32, 1))]) {
        sig = bad;
        expectRejected(await prepared());
        logFile.deleteSync();
      }
    });
  });

  test('내려받기 실패는 설명과 함께 update.log에 남는다', () async {
    final c = make(
      download: (uri, max, onProgress) async =>
          throw const UpdateFailure(UpdateFailReason.download, 'http 403 host=github.com'),
    );
    await c.checkNow();
    await c.prepare();
    expect(c.installError, UpdateFailReason.download);
    expect(logFile.readAsStringSync(), contains('prepare failed reason=download detail=http 403 host=github.com'));
  });

  test('설치 스크립트로 설치하지 않았으면 준비·적용하지 않는다', () async {
    final c = make(installable: false);
    await c.checkNow();
    expect(c.canInstall, isFalse);
    await c.prepare();
    await c.prepareZip('${dir.path}${sep}x.zip');
    await c.apply();
    expect(downloads, isEmpty);
    expect(launched, isEmpty);
    expect(quits, 0);
  });

  test('실행에 실패하면 앱을 끝내지 않고 작업 폴더를 치우고 새 버전 있음으로 돌아간다', () async {
    final c = make(launch: (_) async => throw const ProcessException('apply.exe', []));
    await c.checkNow();
    await c.prepare();
    await c.apply();
    expect(quits, 0);
    expect(c.installError, UpdateFailReason.launch);
    expect(c.launchFailed, isTrue);
    expect(c.phase, UpdatePhase.available);
    expect(c.staged, isNull);
    expect(Directory('$install.update').existsSync(), isFalse);
  });

  group('zip 파일로 설치', () {
    late String zipPath;
    setUp(() {
      zipPath = '${dir.path}${sep}pitwall-windows-x64.zip';
      File(zipPath).writeAsBytesSync(zip);
      File('$zipPath.sig').writeAsStringSync(sig);
    });

    /// 안의 앱 버전이 [version]인 zip과 맞는 `.sig`를 둔다.
    Future<void> placeZip(String version) async {
      final z = releaseZip(version: version);
      File(zipPath).writeAsBytesSync(z);
      File('$zipPath.sig').writeAsStringSync((await testSign(z)).sig);
    }

    test('고른 zip을 적용하지 않고 종료해도 실패로 알리거나 자동 적용하지 않는다', () async {
      final c = make();
      await c.prepareZip(zipPath);
      expect(c.phase, UpdatePhase.ready);
      final next = make()..recover();
      await next.cleanedUp;
      expect(next.recovered, isNull);
      expect(next.staged, isNull);
      expect(File(zipPath).existsSync(), isTrue);
      expect(launched, isEmpty);
    });

    test('.sig가 맞으면 네트워크 없이 준비하고, 적용할 때 버전 인자를 넣지 않는다', () async {
      final c = make();
      await c.prepareZip(zipPath);
      expect(downloads, isEmpty, reason: '네트워크를 쓰지 않는다');
      expect(c.phase, UpdatePhase.ready);
      expect(c.staged?.version, isNull);
      expect(c.staged?.zipName, 'pitwall-windows-x64.zip');
      expect(quits, 0);
      await c.apply();
      expect(launched.single.args, ['update-apply', '--target', install, '--lang', 'ko']);
      expect(quits, 1);
    });

    test('옆에 .sig가 없으면 거부하고 아무것도 풀지 않는다(.sha256이 맞아도)', () async {
      File('$zipPath.sig').deleteSync();
      File('$zipPath.sha256').writeAsStringSync(sum);
      final c = make();
      await c.prepareZip(zipPath);
      expect(c.installError, UpdateFailReason.unsigned);
      expect(c.staged, isNull);
      expect(Directory('$install.update').existsSync(), isFalse);
      expect(logFile.readAsStringSync(), contains('prepare failed reason=unsigned'));
    });

    test('.sha256은 있으면 확인한다: 맞으면 준비, 다르면 거부', () async {
      File('$zipPath.sha256').writeAsStringSync(sum);
      final ok = make();
      await ok.prepareZip(zipPath);
      expect(ok.phase, UpdatePhase.ready);
      Directory('$install.update').deleteSync(recursive: true);

      File('$zipPath.sha256').writeAsStringSync('${'1' * 64}  x');
      final c = make();
      await c.prepareZip(zipPath);
      expect(c.installError, UpdateFailReason.checksum);
      expect(c.staged, isNull);
    });

    test('.sig가 틀리거나 깨졌으면 거부', () async {
      final otherSig = (await testSign([9])).sig;
      for (final bad in [otherSig, 'broken']) {
        File('$zipPath.sig').writeAsStringSync(bad);
        final c = make();
        await c.prepareZip(zipPath);
        expect(c.installError, UpdateFailReason.signature);
        expect(c.staged, isNull);
        expect(Directory('$install.update').existsSync(), isFalse);
      }
    });

    test('.sig 끝의 줄바꿈은 무시한다', () async {
      File('$zipPath.sig').writeAsStringSync('$sig\r\n');
      final c = make();
      await c.prepareZip(zipPath);
      expect(c.phase, UpdatePhase.ready);
    });

    test('.sha256이 맞아도 .sig가 틀리면 거부', () async {
      File('$zipPath.sha256').writeAsStringSync(sum);
      File('$zipPath.sig').writeAsStringSync((await testSign([9])).sig);
      final c = make();
      await c.prepareZip(zipPath);
      expect(c.installError, UpdateFailReason.signature);
    });

    // 지금 버전은 0.2.1. 서명된 옛 릴리스로 되돌리지 못하게 한다. 같은 버전은 복구용으로 허용한다.
    test('안의 버전이 지금보다 낮으면 거부, 같거나 높으면 준비', () async {
      await placeZip('0.2.0');
      final old = make();
      await old.prepareZip(zipPath);
      expect(old.installError, UpdateFailReason.older);
      expect(old.staged, isNull);
      expect(Directory('$install.update').existsSync(), isFalse);
      expect(logFile.readAsStringSync(), contains('prepare failed reason=older'));

      for (final v in ['0.2.1', '0.4.0']) {
        await placeZip(v);
        final c = make();
        await c.prepareZip(zipPath);
        expect(c.phase, UpdatePhase.ready, reason: v);
        expect(c.installError, isNull, reason: v);
        Directory('$install.update').deleteSync(recursive: true);
      }
    });

    test('필요한 파일이 없는 zip은 거부', () async {
      final a = Archive()..add(ArchiveFile('readme.txt', 1, [65]));
      final bad = Uint8List.fromList(ZipEncoder().encode(a));
      File(zipPath).writeAsBytesSync(bad);
      File('$zipPath.sig').writeAsStringSync((await testSign(bad)).sig);
      final c = make();
      await c.prepareZip(zipPath);
      expect(c.installError, UpdateFailReason.archive);
      expect(c.staged, isNull);
      expect(launched, isEmpty);
    });
  });

  group('recover', () {
    test('다른 폴더는 시작과 준비 때 모두 보존한다', () async {
      Directory('$install.update').createSync();
      File('$install.update/pending.json').writeAsStringSync('{}');
      File('$install.update/result.json').writeAsStringSync('{}');
      final note = File('$install.update${sep}notes.txt')..writeAsStringSync('user');
      final c = make()..recover();
      await c.cleanedUp;
      expect(note.existsSync(), isTrue);
      await c.checkNow();
      await c.prepare();
      expect(c.installError, UpdateFailReason.files);
      expect(note.readAsStringSync(), 'user');
    });

    test('준비 폴더에 다른 파일이 섞이면 자동 정리도 덮어쓰기도 하지 않는다', () async {
      final c = make();
      await c.checkNow();
      await c.prepare();
      final note = File('$install.update/notes.txt')..writeAsStringSync('user');
      final next = make()..recover();
      await next.cleanedUp;
      expect(note.readAsStringSync(), 'user');
      expect(next.staged, isNull);
      expect(clearWorkDir(install), isFalse);
    });

    test('보관한 원본이 바뀌면 적용하지 않는다', () async {
      final c = make();
      await c.checkNow();
      await c.prepare();
      File('$install.update/verified.zip').writeAsBytesSync([1]);
      final next = make()..recover();
      await next.cleanedUp;
      expect(next.installError, UpdateFailReason.signature);
      expect(next.staged, isNull);
      expect(serverStops, 0);
    });

    test('일반 종료 후 내려받은 원본을 다시 검증하고 준비한다', () async {
      final c = make();
      await c.checkNow();
      await c.prepare();
      expect(c.phase, UpdatePhase.ready);
      downloads.clear();
      File('$install.update/new/pitwall_app.exe').writeAsStringSync('changed');
      final next = make()..recover();
      await next.cleanedUp;
      expect(next.recovered, isNull);
      expect(next.phase, UpdatePhase.ready);
      expect(File('$install.update/new/pitwall_app.exe').lengthSync(), greaterThan(7));
      expect(downloads, isEmpty);
      expect(serverStops, 0);
    });

    test('받아 둔 것을 되살리는 중에 자동 확인 차례가 와도 끝난 뒤 확인한다', () async {
      final c = make();
      await c.checkNow();
      await c.prepare();
      tag = 'v0.4.0';
      final next = make()..recover();
      expect(next.phase, UpdatePhase.preparing);
      await next.autoCheckNow();
      expect(next.available?.tag, 'v0.4.0');
      expect(next.staged, isNull);
    });

    test('지난 결과를 한 번 알리고 작업 폴더를 치우고 등록 버전을 맞춘다', () async {
      createUpdateWork(install);
      File('$install.update${sep}pending.json').writeAsStringSync(jsonEncode({'version': '0.2.1'}));
      File('$install.update${sep}result.json').writeAsStringSync(jsonEncode({'status': 'ok'}));
      final c = make()..recover();
      expect(Directory('$install.update').existsSync(), isTrue, reason: '첫 화면 전에 지우기를 기다리지 않는다');
      expect(c.recovered, isA<UpdateSucceeded>());
      expect(c.takeRecoveredNotice(), isA<UpdateSucceeded>());
      expect(c.takeRecoveredNotice(), isNull, reason: '알림은 한 번');
      await c.cleanedUp;
      expect(Directory('$install.update').existsSync(), isFalse);
      expect(registry.value, '0.2.1');
      expect(registry.uninstall, '"$install\\pitwall.exe" uninstall-app', reason: 'M6.10 제거 명령도 맞춘다');
    });

    test('교체 도우미가 이미 update.log에 남겼으면(logged) apply.log를 다시 옮기지 않는다', () {
      createUpdateWork(install);
      File('$install.update${sep}pending.json').writeAsStringSync(jsonEncode({'version': '0.3.0'}));
      File('$install.update${sep}apply.log').writeAsStringSync('t1 start version=0.3.0\n');
      File('$install.update${sep}result.json')
          .writeAsStringSync(jsonEncode({'status': 'failed', 'reason': 'swap', 'logged': true}));
      make().recover();
      final text = logFile.readAsStringSync();
      expect(text, contains('recover current=0.2.1 outcome=failed swap'));
      expect(text, isNot(contains('apply: ')));
      expect(text, contains('result: '));
    });

    test('실패 결과는 남는다', () {
      createUpdateWork(install);
      File('$install.update${sep}pending.json').writeAsStringSync(jsonEncode({'version': '0.3.0'}));
      File('$install.update${sep}result.json').writeAsStringSync(jsonEncode({'status': 'failed', 'reason': 'in_use'}));
      final c = make()..recover();
      expect((c.recovered as UpdateNotFinished).reason, 'in_use');
    });

    test('지우기 전에 apply.log와 결과를 update.log에 옮겨 남긴다', () async {
      createUpdateWork(install);
      File('$install.update${sep}pending.json').writeAsStringSync(jsonEncode({'version': '0.3.0'}));
      File('$install.update${sep}apply.log')
          .writeAsStringSync('t1 start version=0.3.0\nt2 move-new gave up os_error=5 tries=61\n');
      File('$install.update${sep}result.json')
          .writeAsStringSync(jsonEncode({'status': 'failed', 'reason': 'swap', 'os_error': 5}));
      final c = make()..recover();
      await c.cleanedUp;
      expect(Directory('$install.update').existsSync(), isFalse);
      final text = logFile.readAsStringSync();
      expect(text, contains('recover current=0.2.1'));
      expect(text, contains('apply: t2 move-new gave up os_error=5 tries=61'));
      expect(text, contains('result: {"status":"failed","reason":"swap","os_error":5}'));
      expect((c.recovered as UpdateNotFinished).osError, 5);
    });

    test('작업 폴더가 없으면 결과 없음', () {
      final c = make()..recover();
      expect(c.recovered, isNull);
      expect(c.takeRecoveredNotice(), isNull);
    });
  });

  test('늦은 버전 조회가 수동 준비 완료 상태에 미치는 영향', () async {
    final c = make();
    gate = Completer<void>();
    final pending = c.checkNow();
    final f = File('${dir.path}/local.zip')..writeAsBytesSync(zip);
    File('${f.path}.sig').writeAsStringSync(sig);
    await c.prepareZip(f.path);
    expect(c.phase, UpdatePhase.ready);
    gate!.complete();
    await pending;
    expect(c.phase, UpdatePhase.ready);
  });
  test('버전 조회 완료 후 늦은 파일 읽기 실패', () async {
    final c = make();
    final pending = c.checkNow();
    await c.prepareZip('${dir.path}/missing.zip');
    await pending;
    expect(c.phase, isNot(UpdatePhase.checking));
  });
}
