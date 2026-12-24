// 앱 안 업데이트 화면 (DESIGN.md M6.6, M6.8): 설정 창 "업데이트" 줄, 알림 말풍선·⚙ 점(#273), 확인창, zip 설치, 지난 결과 알림.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/update/installer.dart';
import 'package:pitwall_app/update/registry.dart';
import 'package:pitwall_app/update/release.dart';
import 'package:pitwall_app/update/release_notes.dart' show WhatsNew;
import 'package:pitwall_app/update/update_controller.dart';
import 'package:pitwall_app/update/update_log.dart';
import 'package:pitwall_app/update/version.dart';
import 'package:pitwall_app/ui/update_dialog.dart';

import '../widget_test.dart' show pumpApp, session;
import '../update/release_notes_test.dart' show MemoryWhatsNewStore, note;
import 'language_test.dart' show expectClean;

void main() {
  const ko = KoStrings();
  late Directory dir;
  late File file;
  late File logFile;
  late List<UpdateLaunch> launched;
  late int quits;
  late String tag;
  late List<String> staged;
  late bool failDownload;
  late String? picked;
  late String? sumBeside;
  late String? sigBeside;
  late Completer<void>? gate;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('pitwall-update-ui-');
    file = File('${dir.path}${Platform.pathSeparator}app_settings.json');
    // 실제 %APPDATA%\pitwall\logs\update.log에 쓰지 않는다.
    logFile = File('${dir.path}${Platform.pathSeparator}update.log');
    launched = [];
    quits = 0;
    tag = 'v0.3.0';
    staged = [];
    failDownload = false;
    picked = null;
    sumBeside = null;
    sigBeside = null;
    gate = null;
  });
  tearDown(() => dir.deleteSync(recursive: true));

  UpdateController make({bool installable = true}) {
    final c = UpdateController(
      store: SettingsStore(file),
      current: ReleaseVersion.parse('0.2.1')!,
      installDir: '${dir.path}/pitwall',
      installable: installable,
      fetch: (_, _) async => (
        status: 200,
        body: jsonEncode({
          'tag_name': tag,
          'assets': [
            for (final a in [
              for (final zip in [releaseAsset, releaseMacAsset]) ...[zip, '$zip.sha256', '$zip.sig'],
            ])
              {'name': a, 'browser_download_url': 'https://github.com/lima1016/pitwall/releases/download/$tag/$a'},
          ],
        }),
      ),
      download: (uri, _, _) async {
        await gate?.future;
        if (failDownload) throw const UpdateFailure(UpdateFailReason.download);
        final zip = Uint8List.fromList([1, 2, 3]);
        if (uri.path.endsWith('.sig')) return Uint8List.fromList(utf8.encode(base64.encode(List.filled(64, 0))));
        return uri.path.endsWith('.sha256') ? Uint8List.fromList(utf8.encode(sha256Hex(zip))) : zip;
      },
      // 서명 확인 자체는 signature_test·update_controller_test가 본다.
      verifySignature: (_, _) async => true,
      log: UpdateLog(logFile),
      readZip: (_) async => Uint8List.fromList([1, 2, 3]),
      readSum: (_) async => sumBeside,
      readSig: (_) async => sigBeside,
      stage: ({required installDir, required zip, version, current}) async { createUpdateWork(installDir); staged.add(version?.tag ?? 'zip'); },
      pickZip: () async => picked,
      launch: (l) async => launched.add(l),
      registry: _NoRegistry(),
      quit: () => quits++,
    );
    addTearDown(c.dispose);
    return c;
  }

  // 업데이트는 설정 창의 따로 된 "업데이트" 칸에 있다 (8.1 "설정 창 칸 나누기").
  Future<void> openSettings(WidgetTester tester) async {
    final settings = find.byKey(const ValueKey('topbar-settings'));
    await tester.tap(settings);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-nav-update')));
    await tester.pumpAndSettle();
  }

  testWidgets('설정 업데이트 칸: 현재 버전, 자동 확인 켬/끔(저장), 지금 확인', (tester) async {
    final u = make();
    tag = 'v0.2.1';
    await pumpApp(tester, update: u);
    await openSettings(tester);
    expect(find.text(appVersion), findsOneWidget);
    expect(find.text(ko.updateAuto), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('update-auto-switch')));
    await tester.pumpAndSettle();
    // 저장은 update_controller_test가 본다 (실제 파일 쓰기는 가짜 시계 밖에서 끝난다).
    expect(u.autoCheck, isFalse);

    await tester.tap(find.byKey(const ValueKey('update-check-now')));
    await tester.pumpAndSettle();
    expect(find.text(ko.updateLatest), findsOneWidget);
    expect(find.byKey(const ValueKey('topbar-update')), findsNothing);
  });

  testWidgets('안 본 새 기능이 있으면 업데이트 칸 옆에 점, 업데이트 칸을 열면 점과 카드가 사라진다', (tester) async {
    final u = make();
    final store = MemoryWhatsNewStore('0.5.0');
    final w = WhatsNew(notes: [note('0.6.0', features: 2)], store: store, firstRun: false, current: '0.6.0');
    await pumpApp(tester, update: u, whatsNew: w);
    await tester.tap(find.byKey(const ValueKey('topbar-settings')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-nav-whats-new-dot')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-nav-update-dot')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('settings-nav-update')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-nav-whats-new-dot')), findsNothing);
    expect(find.byKey(const ValueKey('whats-new-card')), findsNothing);
    expect(store.seen, '0.6.0');
  });

  testWidgets('새 기능 카드 [모두 보기]는 설정 창 업데이트 칸의 새 기능 기록을 그 버전으로 펼쳐 연다', (tester) async {
    final u = make();
    final notes = [note('0.6.0', features: 2), note('0.5.0', features: 2), note('0.4.0', features: 2)];
    final w = WhatsNew(notes: notes, store: MemoryWhatsNewStore('0.4.0'), firstRun: false, current: '0.6.0');
    await pumpApp(tester, update: u, whatsNew: w);
    expect(find.byKey(const ValueKey('whats-new-card')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('whats-new-all')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('whats-new-card')), findsNothing);
    expect(find.byKey(const ValueKey('settings-group-whats-new')), findsOneWidget);
    expect(find.text('0.5.0-f0'), findsOneWidget);
    expect(find.text('0.4.0-f0'), findsNothing);
  });

  testWidgets('업데이트 칸 맨 위에 현재 버전이 크게, 목록 맨 아래에는 늘 버전', (tester) async {
    final u = make();
    await pumpApp(tester, update: u);
    await tester.tap(find.byKey(const ValueKey('topbar-settings')));
    await tester.pumpAndSettle();
    // 어느 칸에 있든 목록 아래에 버전이 보인다.
    expect(find.byKey(const ValueKey('settings-nav-version')), findsOneWidget);
    expect(find.text('pitwall v$appVersion'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('settings-nav-update')));
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byKey(const ValueKey('update-hero')), matching: find.text(appVersion)), findsOneWidget);
    expect(
      find.descendant(of: find.byKey(const ValueKey('update-hero')), matching: find.byKey(const ValueKey('update-check-now'))),
      findsOneWidget,
    );
  });

  for (final lang in AppLanguage.values) {
    for (final size in const [Size(1400, 900), Size(640, 480)]) {
      for (final ready in const [false, true]) {
        testWidgets('업데이트 칸은 넘치지 않는다 ${lang.name} ${size.width.toInt()} (${ready ? '준비됨' : '새 버전 있음'})', (tester) async {
          setLanguage(lang);
          final u = make();
          await u.checkNow();
          if (ready) await u.prepare();
          await pumpApp(tester, update: u, size: size);
          await openSettings(tester);
          expect(find.byKey(const ValueKey('update-hero')), findsOneWidget);
          expectClean(tester, reason: 'update');
        });
      }
    }
  }

  testWidgets('새 버전이 있으면 목록의 "업데이트" 옆에 점', (tester) async {
    final u = make();
    await pumpApp(tester, update: u);
    await tester.tap(find.byKey(const ValueKey('topbar-settings')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-nav-update-dot')), findsNothing);
    await u.checkNow();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-nav-update-dot')), findsOneWidget);
  });

  testWidgets('새 버전: 머리 줄 알약 없이 알림 말풍선 한 번과 ⚙ 점, 설정에 [업데이트]', (tester) async {
    final u = make();
    await u.checkNow();
    await pumpApp(tester, update: u);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('topbar-update')), findsNothing);
    expect(find.text(ko.updatePill('v0.3.0')), findsOneWidget);
    expect(find.byKey(const ValueKey('notice-update-download')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-update-dot')), findsOneWidget);
    await openSettings(tester);
    expect(find.text(ko.updateAvailable('v0.3.0')), findsOneWidget);
    expect(find.byKey(const ValueKey('update-install')), findsOneWidget);
  });

  testWidgets('[나중에]면 말풍선을 내리고 다시 띄우지 않는다. ⚙ 점은 남고 누르면 [업데이트] 칸', (tester) async {
    final u = make();
    await u.checkNow();
    await pumpApp(tester, update: u);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('notice-update-later')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('notice-update-download')), findsNothing);
    await u.checkNow();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('notice-update-download')), findsNothing);
    expect(find.byKey(const ValueKey('settings-update-dot')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('topbar-settings')));
    await tester.pumpAndSettle();
    expect(find.text(ko.updateAvailable('v0.3.0')), findsOneWidget, reason: '점이 있으면 업데이트 칸을 바로 연다');
  });

  testWidgets('[나중에]를 저장해 둔 버전은 앱을 켜도 말풍선 없이 ⚙ 점만. 새 버전이면 다시 뜬다', (tester) async {
    // 저장 자체는 update_controller_test가 본다 (실제 파일 쓰기는 가짜 시계 밖에서 끝난다).
    await tester.runAsync(() => SettingsStore(file).saveUpdateLater('available:v0.3.0'));
    final again = make();
    await again.checkNow();
    await pumpApp(tester, update: again);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('notice-update-download')), findsNothing);
    expect(find.byKey(const ValueKey('settings-update-dot')), findsOneWidget);

    await tester.pumpWidget(const SizedBox()); // 앱을 끈다
    tag = 'v0.4.0';
    final newer = make();
    await newer.checkNow();
    await pumpApp(tester, update: newer);
    await tester.pumpAndSettle();
    expect(find.text(ko.updatePill('v0.4.0')), findsOneWidget);
  });

  testWidgets('설치 스크립트로 깔지 않았으면 [업데이트]가 비활성이고 이유를 보인다', (tester) async {
    final u = make(installable: false);
    await u.checkNow();
    await pumpApp(tester, update: u);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('notice-update-download')), findsNothing, reason: '설치할 수 없으면 말풍선도 점도 없다');
    expect(find.byKey(const ValueKey('settings-update-dot')), findsNothing);
    await openSettings(tester);
    expect(find.text(ko.updateNotInstallable), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('update-install')), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(staged, isEmpty);
    expect(find.byType(UpdateConfirmDialog), findsNothing);
  });

  testWidgets('macOS는 [업데이트] 대신 설치 명령을 보이고 복사한다', (tester) async {
    String? clip;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'Clipboard.setData') clip = (c.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final u = make(installable: false);
    await u.checkNow();
    await pumpApp(tester, update: u);
    await openSettings(tester);
    expect(find.text(ko.updateAvailable('v0.3.0')), findsOneWidget);
    expect(find.text(ko.updateMacHint), findsOneWidget);
    expect(find.text(ko.updateNotInstallable), findsNothing);
    expect(find.byKey(const ValueKey('update-install')), findsNothing);
    await tester.tap(find.byTooltip(ko.copyCommand));
    await tester.pumpAndSettle();
    expect(clip, macInstallCommand);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('macOS도 [업데이트]로 받고, 실패하면 설치 명령도 보인다', (tester) async {
    final u = make();
    await u.checkNow();
    failDownload = true;
    await pumpApp(tester, update: u);
    await openSettings(tester);
    expect(find.text(ko.updateMacHint), findsNothing);
    await tester.tap(find.byKey(const ValueKey('update-install')));
    await tester.pumpAndSettle();
    expect(find.text(ko.updateMacHint), findsOneWidget);
    failDownload = false;
    await tester.tap(find.byKey(const ValueKey('update-install')));
    await tester.pumpAndSettle();
    expect(staged, ['v0.3.0']);
    expect(find.byKey(const ValueKey('update-apply')), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('[받기]: 확인창 없이 내려받아 준비만 하고, 말풍선이 [다시 시작해서 업데이트]로 바뀐다', (tester) async {
    final u = make();
    await u.checkNow();
    await pumpApp(tester, update: u, sessions: [session('a', tag: 't1', status: Status.working)]);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('notice-update-download')));
    await tester.pumpAndSettle();
    expect(find.byType(UpdateConfirmDialog), findsNothing);
    expect(staged, ['v0.3.0']);
    expect(launched, isEmpty, reason: '세션을 끝내지 않는다');
    expect(quits, 0);
    expect(find.byKey(const ValueKey('notice-update-apply')), findsOneWidget);
    expect(find.text(ko.updateReady('v0.3.0')), findsOneWidget);
  });

  testWidgets('내려받는 동안 말풍선은 내려가고 ⚙ 점도 없다. 다 받으면 준비됨 말풍선', (tester) async {
    gate = Completer<void>();
    final u = make();
    await u.checkNow();
    await pumpApp(tester, update: u);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('notice-update-download')));
    await tester.pump();
    expect(find.byKey(const ValueKey('notice-update-download')), findsNothing);
    expect(find.byKey(const ValueKey('settings-update-dot')), findsNothing);
    gate!.complete();
    await tester.pumpAndSettle();
    expect(staged, ['v0.3.0']);
    expect(find.byKey(const ValueKey('notice-update-apply')), findsOneWidget);
  });

  testWidgets('준비됨 말풍선 → 확인창: 실행 중인 세션 수를 알리고, 취소하면 준비된 채, [업데이트]면 적용', (tester) async {
    final u = make();
    await u.checkNow();
    await u.prepare();
    await pumpApp(
      tester,
      update: u,
      sessions: [
        session('a', tag: 't1', status: Status.working),
        session('b', tag: 't2', status: Status.ended),
      ],
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('notice-update-apply')));
    await tester.pumpAndSettle();
    expect(find.byType(UpdateConfirmDialog), findsOneWidget);
    expect(find.text(ko.updateConfirmBody('v0.3.0')), findsOneWidget);
    expect(find.text(ko.updateSessionsEnd(1)), findsOneWidget);
    expect(find.byKey(const ValueKey('ending-a')), findsOneWidget);
    expect(find.byKey(const ValueKey('ending-b')), findsNothing);
    expect(find.text(ko.updateVerified), findsOneWidget);

    await tester.tap(find.byKey(UpdateConfirmDialog.cancelKey));
    await tester.pumpAndSettle();
    expect(launched, isEmpty);
    expect(u.phase, UpdatePhase.ready);

    // 말풍선은 닫혔다. ⚙ 점 → 업데이트 칸에서 다시.
    await tester.tap(find.byKey(const ValueKey('topbar-settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('update-apply')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(UpdateConfirmDialog.installKey));
    await tester.pumpAndSettle();
    expect(launched, hasLength(1));
    expect(quits, 1);
    expect(staged, ['v0.3.0'], reason: '다시 내려받지 않는다');
  });

  testWidgets('확인창이 떠 있는 사이 더 높은 버전이 나왔으면 [업데이트]는 그 버전을 받는다', (tester) async {
    final u = make();
    await u.checkNow();
    await u.prepare();
    await pumpApp(tester, update: u);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('notice-update-apply')));
    await tester.pumpAndSettle();
    tag = 'v0.4.0';
    await u.autoCheckNow();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(UpdateConfirmDialog.installKey));
    await tester.pumpAndSettle();
    expect(launched, isEmpty);
    expect(staged, ['v0.3.0', 'v0.4.0']);
    expect(find.text(ko.updateReady('v0.4.0')), findsOneWidget);
  });

  testWidgets('세션이 없으면 경고 줄이 없다', (tester) async {
    final u = make();
    await u.checkNow();
    await u.prepare();
    await pumpApp(tester, update: u);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('notice-update-apply')));
    await tester.pumpAndSettle();
    expect(find.byType(UpdateConfirmDialog), findsOneWidget);
    expect(find.textContaining('끝납니다'), findsNothing);
  });

  testWidgets('업데이트 컨트롤러가 없으면(테스트 셸) 업데이트 줄과 점이 없다', (tester) async {
    await pumpApp(tester);
    expect(find.byKey(const ValueKey('settings-update-dot')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('topbar-settings')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-nav-update')), findsNothing);
    expect(find.text(ko.updateAuto), findsNothing);
  });

  testWidgets('설정 [업데이트] → 준비됨 상태 줄과 [다시 시작해서 업데이트] → 확인창 → 적용', (tester) async {
    final u = make();
    await u.checkNow();
    await pumpApp(tester, update: u);
    await openSettings(tester);
    await tester.tap(find.byKey(const ValueKey('update-install')));
    await tester.pumpAndSettle();
    expect(find.byType(UpdateConfirmDialog), findsNothing);
    expect(staged, ['v0.3.0']);
    expect(find.text(ko.updateReady('v0.3.0')), findsWidgets, reason: '설정 칸과 알림 말풍선');
    await tester.tap(find.byKey(const ValueKey('update-apply')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(UpdateConfirmDialog.installKey));
    await tester.pumpAndSettle();
    expect(launched.single.args, contains('update-apply'));
    expect(quits, 1);
  });

  testWidgets('내려받기 실패: 앱에 남아 이유와 zip 안내를 보인다', (tester) async {
    failDownload = true;
    final u = make();
    await u.checkNow();
    await pumpApp(tester, update: u);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('notice-update-download')));
    await tester.pumpAndSettle();
    expect(quits, 0);
    expect(find.text(ko.updateInstallFailed(ko.updateFailDownload)), findsOneWidget, reason: '알림 말풍선');
    await openSettings(tester);
    expect(find.text(ko.updateInstallFailed(ko.updateFailDownload)), findsWidgets);
    expect(find.text(ko.updateFailZipHint), findsOneWidget);
    expect(logFile.readAsStringSync(), contains('prepare failed reason=download'), reason: '임시 폴더 기록에만 쓴다');
  });

  testWidgets('zip 파일로 설치: 서명이 맞으면 고를 때 준비만 하고, 확인창에서 적용한다', (tester) async {
    sigBeside = base64.encode(List.filled(64, 0));
    final u = make();
    picked = r'C:\Downloads\pitwall-windows-x64.zip';
    await pumpApp(tester, update: u);
    await openSettings(tester);
    expect(find.text(ko.updateZipHint), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('update-zip-pick')));
    await tester.tap(find.byKey(const ValueKey('update-zip-pick')));
    await tester.pumpAndSettle();
    expect(find.byType(UpdateConfirmDialog), findsNothing);
    expect(staged, ['zip']);
    expect(launched, isEmpty);
    expect(find.text(ko.updateReadyZip), findsWidgets, reason: '설정 칸과 알림 말풍선');
    await tester.ensureVisible(find.byKey(const ValueKey('update-apply')));
    await tester.tap(find.byKey(const ValueKey('update-apply')));
    await tester.pumpAndSettle();
    expect(find.text(ko.updateZipConfirmBody('pitwall-windows-x64.zip')), findsOneWidget);
    await tester.tap(find.byKey(UpdateConfirmDialog.installKey));
    await tester.pumpAndSettle();
    expect(launched.single.args, ['update-apply', '--target', '${dir.path}/pitwall', '--lang', 'ko']);
    expect(quits, 1);
  });

  testWidgets('zip 옆에 .sig가 없으면 준비하지 않고 서명 파일을 받으라고 알린다', (tester) async {
    sumBeside = sha256Hex(Uint8List.fromList([1, 2, 3]));
    picked = r'C:\Downloads\pitwall-windows-x64.zip';
    final u = make();
    await pumpApp(tester, update: u);
    await openSettings(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('update-zip-pick')));
    await tester.tap(find.byKey(const ValueKey('update-zip-pick')));
    await tester.pumpAndSettle();
    expect(staged, isEmpty);
    expect(u.staged, isNull);
    expect(u.installError, UpdateFailReason.unsigned);
    expect(find.text(ko.updateInstallFailed(ko.updateFailUnsigned)), findsWidgets);
    expect(find.byKey(const ValueKey('update-apply')), findsNothing);
    expect(updateFailText(UpdateFailReason.older), ko.updateFailOlder);
  });

  testWidgets('zip 고르기를 취소하면 아무것도 하지 않는다', (tester) async {
    final u = make();
    await pumpApp(tester, update: u);
    await openSettings(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('update-zip-pick')));
    await tester.tap(find.byKey(const ValueKey('update-zip-pick')));
    await tester.pumpAndSettle();
    expect(find.byType(UpdateConfirmDialog), findsNothing);
    expect(staged, isEmpty);
  });

  testWidgets('설치 스크립트로 깔지 않았으면 zip 줄이 없다', (tester) async {
    await pumpApp(tester, update: make(installable: false));
    await openSettings(tester);
    expect(find.byKey(const ValueKey('update-zip')), findsNothing);
  });

  testWidgets('지난 업데이트 결과는 앱이 뜬 뒤 한 번 알린다', (tester) async {
    expect(recoveredText(const UpdateSucceeded(ReleaseVersion(0, 3, 0))), ko.updateDone('v0.3.0'));
    expect(recoveredText(const UpdateNotFinished('in_use')), contains(ko.updateNotFinishedInUse));
    expect(recoveredText(const UpdateNotFinished('interrupted')), contains(ko.updateNotFinishedOther));
    expect(recoveredText(null), isNull);
    // 새 버전 넣기 실패(swap)는 따로 안내한다. OS 오류 번호로는 문구를 고르지 않는다.
    expect(recoveredText(const UpdateNotFinished('swap', osError: 5)), contains(ko.updateNotFinishedSwap));
    expect(recoveredText(const UpdateNotFinished('in_use', osError: 5)), contains(ko.updateNotFinishedInUse));
    final held = recoveredText(const UpdateNotFinished('in_use', osError: 32, holders: ['pitwall_app.exe', 'pitwall.exe']))!;
    expect(held, contains(ko.updateNotFinishedInUse));
    expect(held, contains(ko.updateNotFinishedHolders('pitwall_app.exe, pitwall.exe')));
  });
}

class _NoRegistry implements DisplayVersionStore {
  @override
  String? read() => null;

  @override
  void write(String version) {}

  @override
  String? readUninstall() => null;

  @override
  void writeUninstall(String command) {}
}
