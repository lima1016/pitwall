// 앱 안 업데이트 화면 (DESIGN.md M6.6): 설정 창 "업데이트" 줄, 상단 바 알약, 확인창.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/settings/app_settings.dart';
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

  setUp(() {
    dir = Directory.systemTemp.createTempSync('pitwall-update-ui-');
    file = File('${dir.path}${Platform.pathSeparator}app_settings.json');
    launched = [];
    quits = 0;
    tag = 'v0.3.0';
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
            {'name': releaseAsset},
          ],
        }),
      ),
      launch: (l) async => launched.add(l),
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
    await tester.tap(find.byKey(const ValueKey('update-auto-off')));
    await tester.pumpAndSettle();
    // 저장은 update_controller_test가 본다 (실제 파일 쓰기는 가짜 시계 밖에서 끝난다).
    expect(u.autoCheck, isFalse);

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
}
