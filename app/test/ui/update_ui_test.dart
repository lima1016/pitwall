// 앱 안 업데이트 화면 (DESIGN.md M6.6, M6.8): 설정 창 "업데이트" 줄, 상단 바 알약, 확인창, zip 설치, 지난 결과 알림.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/update/installer.dart';
import 'package:pitwall_app/update/registry.dart';
import 'package:pitwall_app/update/release.dart';
import 'package:pitwall_app/update/update_controller.dart';
import 'package:pitwall_app/update/version.dart';
import 'package:pitwall_app/ui/update_dialog.dart';

import '../widget_test.dart' show pumpApp, session;

void main() {
  const ko = KoStrings();
  late Directory dir;
  late File file;
  late List<UpdateLaunch> launched;
  late int quits;
  late String tag;
  late List<String> staged;
  late bool failDownload;
  late String? picked;
  late String? sumBeside;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('pitwall-update-ui-');
    file = File('${dir.path}${Platform.pathSeparator}app_settings.json');
    launched = [];
    quits = 0;
    tag = 'v0.3.0';
    staged = [];
    failDownload = false;
    picked = null;
    sumBeside = null;
  });
  tearDown(() => dir.deleteSync(recursive: true));

  UpdateController make({bool installable = true}) {
    final c = UpdateController(
      store: SettingsStore(file),
      current: ReleaseVersion.parse('0.2.1')!,
      installDir: r'C:\pitwall',
      installable: installable,
      fetch: (_, _) async => (
        status: 200,
        body: jsonEncode({
          'tag_name': tag,
          'assets': [
            for (final a in [releaseAsset, releaseSumAsset])
              {'name': a, 'browser_download_url': 'https://github.com/lima1016/pitwall/releases/download/$tag/$a'},
          ],
        }),
      ),
      download: (uri, _, _) async {
        if (failDownload) throw const UpdateFailure(UpdateFailReason.download);
        final zip = Uint8List.fromList([1, 2, 3]);
        return uri.path.endsWith('.sha256') ? Uint8List.fromList(utf8.encode(sha256Hex(zip))) : zip;
      },
      readZip: (_) async => Uint8List.fromList([1, 2, 3]),
      readSum: (_) async => sumBeside,
      stage: ({required installDir, required zip, version}) async => staged.add(version?.tag ?? 'zip'),
      pickZip: () async => picked,
      launch: (l) async => launched.add(l),
      registry: _NoRegistry(),
      quit: () => quits++,
    );
    addTearDown(c.dispose);
    return c;
  }

  Future<void> openSettings(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('topbar-settings')));
    await tester.pumpAndSettle();
  }

  testWidgets('설정 일반: 현재 버전, 자동 확인 켬/끔(저장), 지금 확인', (tester) async {
    final u = make();
    tag = 'v0.2.1';
    await pumpApp(tester, update: u);
    await openSettings(tester);
    expect(find.text(appVersion), findsOneWidget);
    expect(find.text(ko.updateAuto), findsOneWidget);
    // 업데이트 묶음은 일반 칸 아래쪽이라 스크롤해서 누른다.
    await tester.ensureVisible(find.byKey(const ValueKey('update-auto-off')));
    await tester.tap(find.byKey(const ValueKey('update-auto-off')));
    await tester.pumpAndSettle();
    // 저장은 update_controller_test가 본다 (실제 파일 쓰기는 가짜 시계 밖에서 끝난다).
    expect(u.autoCheck, isFalse);

    await tester.ensureVisible(find.byKey(const ValueKey('update-check-now')));
    await tester.tap(find.byKey(const ValueKey('update-check-now')));
    await tester.pumpAndSettle();
    expect(find.text(ko.updateLatest), findsOneWidget);
    expect(find.byKey(const ValueKey('topbar-update')), findsNothing);
  });

  testWidgets('새 버전: 설정에 [업데이트], 상단 바 알약', (tester) async {
    final u = make();
    await u.checkNow();
    await pumpApp(tester, update: u);
    expect(find.byKey(const ValueKey('topbar-update')), findsOneWidget);
    expect(find.text(ko.updatePill('v0.3.0')), findsOneWidget);
    await openSettings(tester);
    expect(find.text(ko.updateAvailable('v0.3.0')), findsOneWidget);
    expect(find.byKey(const ValueKey('update-install')), findsOneWidget);
  });

  testWidgets('설치 스크립트로 깔지 않았으면 [업데이트]가 비활성이고 이유를 보인다', (tester) async {
    final u = make(installable: false);
    await u.checkNow();
    await pumpApp(tester, update: u);
    await openSettings(tester);
    expect(find.text(ko.updateNotInstallable), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('update-install')), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.byType(UpdateConfirmDialog), findsNothing);
  });

  testWidgets('알약 → 확인창: 실행 중인 owned 세션 수를 알리고 [업데이트]를 눌러야 설치한다', (tester) async {
    final u = make();
    await u.checkNow();
    await pumpApp(
      tester,
      update: u,
      sessions: [
        session('a', tag: 't1', status: Status.working),
        session('b', tag: 't2', status: Status.ended),
        session('c', status: Status.working),
      ],
    );
    await tester.tap(find.byKey(const ValueKey('topbar-update')));
    await tester.pumpAndSettle();
    expect(find.byType(UpdateConfirmDialog), findsOneWidget);
    expect(find.text(ko.updateConfirmBody('v0.3.0')), findsOneWidget);
    expect(find.text(ko.updateSessionsEnd(1)), findsOneWidget);

    await tester.tap(find.byKey(UpdateConfirmDialog.cancelKey));
    await tester.pumpAndSettle();
    expect(launched, isEmpty);

    await tester.tap(find.byKey(const ValueKey('topbar-update')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(UpdateConfirmDialog.installKey));
    await tester.pumpAndSettle();
    expect(launched, hasLength(1));
    expect(quits, 1);
  });

  testWidgets('세션이 없으면 경고 줄이 없다', (tester) async {
    final u = make();
    await u.checkNow();
    await pumpApp(tester, update: u);
    await tester.tap(find.byKey(const ValueKey('topbar-update')));
    await tester.pumpAndSettle();
    expect(find.textContaining('끝납니다'), findsNothing);
  });

  testWidgets('업데이트 컨트롤러가 없으면(테스트 셸) 업데이트 줄과 알약이 없다', (tester) async {
    await pumpApp(tester);
    expect(find.byKey(const ValueKey('topbar-update')), findsNothing);
    await openSettings(tester);
    expect(find.text(ko.updateAuto), findsNothing);
  });

  testWidgets('[업데이트]: 준비해 교체를 맡기고 끝낸다', (tester) async {
    final u = make();
    await u.checkNow();
    await pumpApp(tester, update: u);
    await tester.tap(find.byKey(const ValueKey('topbar-update')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(UpdateConfirmDialog.installKey));
    await tester.pumpAndSettle();
    expect(staged, ['v0.3.0']);
    expect(launched.single.args, contains('update-apply'));
  });

  testWidgets('내려받기 실패: 앱에 남아 이유와 zip 안내를 보인다', (tester) async {
    failDownload = true;
    final u = make();
    await u.checkNow();
    await pumpApp(tester, update: u);
    await tester.tap(find.byKey(const ValueKey('topbar-update')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(UpdateConfirmDialog.installKey));
    await tester.pumpAndSettle();
    expect(quits, 0);
    expect(find.text(ko.updateInstallFailed(ko.updateFailDownload)), findsOneWidget, reason: '스낵바');
    await openSettings(tester);
    expect(find.text(ko.updateInstallFailed(ko.updateFailDownload)), findsWidgets);
    expect(find.text(ko.updateFailZipHint), findsOneWidget);
  });

  testWidgets('zip 파일로 설치: 고르고 확인하면 설치, .sha256이 없으면 그 사실을 알린다', (tester) async {
    final u = make();
    picked = r'C:\Downloads\pitwall-windows-x64.zip';
    await pumpApp(tester, update: u);
    await openSettings(tester);
    expect(find.text(ko.updateZipHint), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('update-zip-pick')));
    await tester.tap(find.byKey(const ValueKey('update-zip-pick')));
    await tester.pumpAndSettle();
    expect(find.text(ko.updateZipConfirmBody('pitwall-windows-x64.zip', verified: false)), findsOneWidget);
    await tester.tap(find.byKey(UpdateConfirmDialog.installKey));
    await tester.pumpAndSettle();
    expect(staged, ['zip']);
    expect(launched.single.args, ['update-apply', '--target', r'C:\pitwall']);
    expect(quits, 1);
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
  });
}

class _NoRegistry implements DisplayVersionStore {
  @override
  String? read() => null;

  @override
  void write(String version) {}
}
