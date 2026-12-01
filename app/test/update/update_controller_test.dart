// 업데이트 상태: 자동 확인 설정, 지금 확인, 설치 실행 (DESIGN.md M6.6).

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/update/release.dart';
import 'package:pitwall_app/update/update_controller.dart';

void main() {
  late Directory dir;
  late File file;
  late int fetches;
  late String tag;
  late List<UpdateLaunch> launched;
  late int quits;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('pitwall-upd-');
    file = File('${dir.path}${Platform.pathSeparator}app_settings.json');
    fetches = 0;
    tag = 'v0.3.0';
    launched = [];
    quits = 0;
  });
  tearDown(() => dir.deleteSync(recursive: true));

  UpdateController make({bool installable = true}) => UpdateController(
    store: SettingsStore(file),
    current: ReleaseVersion.parse('0.2.1')!,
    installDir: r'C:\pitwall',
    installable: installable,
    fetch: (_, _) async {
      fetches++;
      return (
        status: 200,
        body: jsonEncode({
          'tag_name': tag,
          'assets': [
            {'name': releaseAsset},
          ],
        }),
      );
    },
    launch: (l) async => launched.add(l),
    quit: () => quits++,
  );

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
    // 새 버전을 찾았으면 더 묻지 않는다.
    await tester.pump(const Duration(hours: 24));
    expect(fetches, 3);
    c.dispose();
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

  test('설치: 실행한 뒤 앱을 끝낸다', () async {
    final c = make();
    await c.checkNow();
    await c.install();
    expect(launched, hasLength(1));
    expect(launched.single.environment['PITWALL_VERSION'], 'v0.3.0');
    expect(launched.single.environment['PITWALL_INSTALL_DIR'], r'C:\pitwall');
    expect(quits, 1);
  });

  test('설치 스크립트로 설치하지 않았으면 설치하지 않는다', () async {
    final c = make(installable: false);
    await c.checkNow();
    expect(c.canInstall, isFalse);
    await c.install();
    expect(launched, isEmpty);
    expect(quits, 0);
  });

  test('실행에 실패하면 앱을 끝내지 않는다', () async {
    final c = UpdateController(
      store: SettingsStore(file),
      current: ReleaseVersion.parse('0.2.1')!,
      installDir: r'C:\pitwall',
      installable: true,
      fetch: (_, _) async => (status: 200, body: jsonEncode({'tag_name': 'v0.3.0', 'assets': [{'name': releaseAsset}]})),
      launch: (_) async => throw const ProcessException('cmd.exe', []),
      quit: () => quits++,
    );
    await c.checkNow();
    await c.install();
    expect(quits, 0);
    expect(c.launchFailed, isTrue);
  });
}
