// 화면 언어 (DESIGN.md 8.1 "언어"): 상단 바 언어 전환, 바꾸면 앱 전체가 바로 다시 그려짐, 다시 켜도 유지,
// 영어(더 길 수 있다)로 주요 화면이 다크·라이트·좁은 창에서 넘치지 않음.

import 'dart:async';
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:flutter/rendering.dart' show RenderFlex;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/en.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/pet/pet_controller.dart';
import 'package:pitwall_app/pet/pet_menu.dart';
import 'package:pitwall_app/pet/pet_overlay.dart';
import 'package:pitwall_app/pet/pet_settings.dart';
import 'package:pitwall_app/server/supervisor.dart' show LaunchPhase;
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/new_session_dialog.dart';
import 'package:pitwall_app/ui/server_launch.dart';
import 'package:pitwall_app/ui/sidebar.dart';

import '../pet/fakes.dart' show FakeBoard;
import '../pet/pet_widget_test.dart' show MemoryStore;
import '../widget_test.dart' show FakeSupervisor, answerable, pumpApp, session;
import 'dashboard_test.dart' as dash;
import 'focus_split_test.dart' show menuTap, tabMenu;

final _hangul = RegExp(r'[\uAC00-\uD7A3]');

/// \uADF8\uB9AC\uAE30 \uC624\uB958\uAC00 \uC5C6\uC5B4\uC57C \uD55C\uB2E4. \uB118\uCE68\uC774\uBA74 \uB118\uCE5C Flex\uB97C \uB9CC\uB4E0 \uC704\uC82F\uC744 \uC54C\uB824 \uC900\uB2E4.
void expectClean(WidgetTester tester, {String? reason}) {
  final e = tester.takeException();
  if (e == null) return;
  final where = [
    for (final r in tester.allRenderObjects)
      if (r is RenderFlex && r.toStringShort().contains('OVERFLOWING')) '${r.debugCreator}',
  ];
  fail('${reason ?? ''} $e\n${where.join('\n')}');
}

/// 화면에 보이는 Text 중 한글이 든 것. 세션·프로젝트 이름은 테스트 데이터라 영어다.
List<String> hangulTexts(WidgetTester tester) => [
  for (final t in tester.widgetList<Text>(find.byType(Text)))
    if ((t.data ?? t.textSpan?.toPlainText() ?? '').contains(_hangul)) t.data ?? t.textSpan!.toPlainText(),
];

void main() {
  late Directory dir;
  late File file;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('pitwall_lang_');
    file = File('${dir.path}${Platform.pathSeparator}app_settings.json');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  LanguageController controller({Locale locale = const Locale('ko')}) =>
      LanguageController(SettingsStore(file), systemLocale: () => locale);

  // M6.0: 언어 전환은 상단 바에서 설정 창 "일반"으로 옮겼다 (DESIGN.md 8.1 "M6.0 UI 개편").
  Future<void> openSettings(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('topbar-settings')));
    await tester.pumpAndSettle();
  }

  group('언어 전환', () {
    testWidgets('설정 창에 [시스템] [한국어] [English]. 누르면 화면 문구가 바로 영어로, 다시 누르면 한국어로', (tester) async {
      final lang = controller();
      await pumpApp(tester, language: lang);
      expect(find.text(ko.boardEmptyTitle), findsOneWidget);
      await openSettings(tester);
      expect(find.text(ko.languageSystem), findsWidgets);
      expect(find.text('한국어'), findsOneWidget);
      expect(find.text('English'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('language-en')));
      await tester.pump();
      expect(lang.choice, LanguageChoice.en);
      expect(find.text(en.boardEmptyTitle), findsOneWidget);
      expect(find.text(en.projectsAll), findsOneWidget, reason: '사이드바도 바로 바뀐다');
      expect(find.text(en.themeLight), findsOneWidget, reason: '테마 전환도 바로 바뀐다');
      expect(hangulTexts(tester), ['한국어'], reason: '언어 이름 말고는 한글이 남지 않는다');

      await tester.tap(find.byKey(const ValueKey('language-ko')));
      await tester.pump();
      expect(find.text(ko.boardEmptyTitle), findsOneWidget);
      expect(find.text(en.boardEmptyTitle), findsNothing);
    });

    testWidgets('고른 언어는 저장되어 다시 켜도 유지된다', (tester) async {
      await pumpApp(tester, language: controller());
      await openSettings(tester);
      await tester.tap(find.byKey(const ValueKey('language-en')));
      await tester.pump();
      // 저장은 실제 파일 입출력이라 가짜 시계 밖에서 끝나기를 기다린다.
      for (var i = 0; i < 50 && SettingsStore(file).loadLanguage() != LanguageChoice.en; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      expect(SettingsStore(file).loadLanguage(), LanguageChoice.en);

      // 다시 켬: 테스트 기본 언어(한국어)에서 새 컨트롤러가 저장된 값을 읽는다.
      setLanguage(AppLanguage.ko);
      await tester.pumpWidget(const SizedBox());
      final again = controller();
      expect(again.choice, LanguageChoice.en);
      await pumpApp(tester, language: again);
      expect(find.text(en.boardEmptyTitle), findsOneWidget);
      await openSettings(tester);
      final selected = tester.getSemantics(find.byKey(const ValueKey('language-en-option')));
      expect(selected.flagsCollection.isSelected, Tristate.isTrue);
    });

    testWidgets('시스템: Windows 언어가 한국어가 아니면 영어', (tester) async {
      await pumpApp(tester, language: controller(locale: const Locale('ja', 'JP')));
      expect(find.text(en.boardEmptyTitle), findsOneWidget);
    });

    testWidgets('const로 만든 화면과 열려 있는 대화상자도 바로 다시 그린다', (tester) async {
      final lang = controller();
      final c = await pumpApp(tester, status: ConnectionStatus.connecting, language: lang);
      expect(find.text(ko.connConnecting), findsWidgets);
      // 연결 중 스피너가 돌아 pumpAndSettle을 쓸 수 없다.
      await tester.tap(find.byKey(const ValueKey('topbar-settings')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('language-en')));
      await tester.pump();
      expect(find.text(en.connConnecting), findsWidgets);
      expect(find.text(en.settingsGeneral), findsWidgets, reason: '열린 설정 창도 바로 바뀐다');
      Navigator.of(tester.element(find.byKey(const ValueKey('settings-nav')))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      c.debugSet(status: ConnectionStatus.open);
      await tester.pump();
      unawaitedDialog(tester, c, 'p1');
      await tester.pumpAndSettle();
      expect(find.text(en.newTitle), findsOneWidget);
      // 저장(실제 파일 쓰기)은 가짜 시계 안에서 끝나지 않으므로 기다리지 않는다. 알림은 저장 전에 간다.
      unawaited(lang.setChoice(LanguageChoice.ko));
      await tester.pump();
      expect(find.text(ko.newTitle), findsOneWidget);
      expect(find.text(ko.newSubmit), findsOneWidget);
    });
  });

  group('영어로 넘치지 않는다', () {
    setUp(() => setLanguage(AppLanguage.en));

    final long = 'x' * 200;
    List<Session> many() => [
      for (var i = 0; i < 12; i++)
        session(
          's${i}abcdefgh',
          project: i.isEven ? 'p1' : 'p2',
          branch: i == 0 ? long : 'feat/x$i',
          activity: i == 1 ? long : 'Editing lib/main.dart',
          prompt: i == 2 ? long : 'Fix the failing test',
          status: Status.values[i % Status.values.length],
          pending: i.isEven ? answerable : const InputPending('Which option should I take?'),
          tag: i % 3 == 0 ? 't$i' : null,
        ),
    ];

    for (final light in [false, true]) {
      final theme = light ? 'light' : 'dark';
      for (final size in const [Size(1400, 900), Size(1100, 700), Size(640, 480)]) {
        final label = '$theme ${size.width.toInt()}x${size.height.toInt()}';

        testWidgets('보드·사이드바 트리 ($label)', (tester) async {
          final t = ThemeController(SettingsStore(null));
          await t.setChoice(light ? ThemeChoice.light : ThemeChoice.dark);
          await pumpApp(tester, sessions: many(), theme: t, language: controller(locale: const Locale('en')), size: size);
          expect(find.text(en.projectsAll), findsOneWidget);
          expectClean(tester);
          // 프로젝트 줄 꺾쇠로 펼치면 세션 줄(상태 글자)이 보인다.
          await tester.tap(find.byKey(const ValueKey('tree-chevron-p1')));
          await tester.tap(find.byKey(const ValueKey('tree-chevron-p2')));
          await tester.pump();
          expect(find.text(en.navStatus(Status.needsPermission)), findsWidgets);
          expectClean(tester);
          expect(hangulTexts(tester), everyElement('한국어'), reason: '좁으면 언어 이름 대신 KO');
        });

        testWidgets('크게 보기·분할 ($label)', (tester) async {
          final t = ThemeController(SettingsStore(null));
          await t.setChoice(light ? ThemeChoice.light : ThemeChoice.dark);
          final c = await pumpApp(tester, sessions: many(), theme: t, size: size);
          final owned = c.board.sessions.firstWhere((s) => s.origin is OwnedOrigin && !s.status.isWaiting);
          c.openSession(owned);
          await tester.pump();
          // 세션 중지는 지금 탭의 ×(이름은 툴팁).
          final stops = find.text(en.sessionStop).evaluate().length + find.byTooltip(en.sessionStop).evaluate().length;
          expect(stops, greaterThan(0));
          expectClean(tester);
          final observed = c.board.sessions.firstWhere((s) => s.origin is ObservedOrigin && s.status.isWaiting);
          c.openSession(observed);
          await tester.pump();
          expect(find.text(en.focusObserved), findsOneWidget);
          expectClean(tester);
          await tabMenu(tester);
          expect(find.text(en.tabCopyPath), findsOneWidget);
          expectClean(tester);
          await menuTap(tester, en.splitRight);
          expect(find.text(en.panePickTitle), findsWidgets);
          expectClean(tester);
        });

        testWidgets('대시보드 ($label)', (tester) async {
          await dash.pump(
            tester,
            sessions: dash.liveSessions,
            theme: light ? ThemeChoice.light : ThemeChoice.dark,
            size: size,
            setup: dash.standard,
          );
          await dash.openDashboard(tester);
          // 패널 제목은 목업 `.ph`처럼 대문자로 바꾸지 않는다. 머리줄 부제와 타일도 영어.
          expect(find.text(en.dashProjectTokens), findsOneWidget);
          expect(find.text(en.dashRange(2)), findsOneWidget);
          expect(find.text(en.dashCostSub), findsOneWidget);
          expectClean(tester);
          // 프로젝트 상세를 펼쳐 모델 표까지.
          await tester.ensureVisible(find.byKey(const ValueKey('project-toggle-p1')));
          await tester.tap(find.byKey(const ValueKey('project-toggle-p1')));
          await tester.pumpAndSettle();
          expectClean(tester);
          expect(hangulTexts(tester), isEmpty);
        });

        testWidgets('새 세션 창 ($label)', (tester) async {
          final c = await pumpApp(tester, sessions: many(), size: size);
          unawaitedDialog(tester, c, 'p1');
          await tester.pumpAndSettle();
          expect(find.text(en.newTitle), findsOneWidget);
          for (final loc in [en.newLocExisting, en.newLocMain, en.newLocNew]) {
            await tester.tap(find.text(loc));
            await tester.pumpAndSettle();
            expectClean(tester, reason: loc);
          }
          expect(hangulTexts(tester), isEmpty);
        });

        testWidgets('펫 설정과 말풍선 ($label)', (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final board = FakeBoard();
          final pet = PetController(board: board, store: MemoryStore(const PetSettings(enabled: true)));
          addTearDown(() {
            pet.dispose();
            board.dispose();
          });
          board.set([session('a', project: null, status: Status.needsPermission), session('b', project: null, status: Status.needsInput)]);
          await tester.pumpWidget(
            MaterialApp(
              theme: themeFor(light ? Palette.light : Palette.dark),
              home: Scaffold(
                body: PetScope(
                  controller: pet,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      // 설정 창 "펫" 칸의 내용 폭(좁은 창의 설정 창 본문과 비슷하게).
                      Align(
                        alignment: Alignment.topRight,
                        child: SizedBox(
                          width: (size.width - 32 - 132).clamp(0, 520).toDouble(),
                          height: size.height - 32,
                          child: SingleChildScrollView(padding: const EdgeInsets.all(24), child: PetSettingsPane(pet: pet)),
                        ),
                      ),
                      PetLayer(pet: pet, sidebarWidth: Sidebar.width),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(find.text(en.petBubbleMixed(2)), findsOneWidget);
          await tester.pump(const Duration(milliseconds: 400));
          expect(find.text(en.petEnabled), findsOneWidget);
          expectClean(tester);
          // 크기 슬라이더 끝(320)과 사이드바 폭 안내(216px)도 영어로 넘치지 않는다.
          pet.setSize(320);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(find.text(en.petSizeValue(320)), findsOneWidget);
          expect(find.text(en.petSizeSidebarCap(216)), findsOneWidget);
          expectClean(tester);
          expect(hangulTexts(tester), isEmpty);
        });

        testWidgets('서버 실행 실패 화면과 종료 확인 창 ($label)', (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final sup = FakeSupervisor()..fakePhase = LaunchPhase.notFound;
          addTearDown(sup.dispose);
          await tester.pumpWidget(
            MaterialApp(
              theme: themeFor(light ? Palette.light : Palette.dark),
              home: Scaffold(
                body: Builder(
                  builder: (context) => Column(
                    children: [
                      Expanded(child: LaunchGate(supervisor: sup, onRetry: () {}, child: const SizedBox())),
                      TextButton(
                        onPressed: () => showDialog<void>(context: context, builder: (_) => const ExitDialog(count: 3)),
                        child: const Text('exit'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          expect(find.text(en.exeNotFoundTitle), findsOneWidget);
          expectClean(tester);
          sup.set(LaunchPhase.failed);
          await tester.pump();
          expect(find.text(en.startFailedTitle), findsOneWidget);
          expectClean(tester);
          await tester.tap(find.text('exit'));
          await tester.pumpAndSettle();
          expect(find.text(en.exitTitle(3)), findsOneWidget);
          expectClean(tester);
          expect(hangulTexts(tester), isEmpty);
        });
      }
    }
  });
}

/// 새 세션 창을 연다(닫힐 때까지 기다리지 않는다).
void unawaitedDialog(WidgetTester tester, BoardController c, String projectId) {
  final context = tester.element(find.byType(Sidebar));
  showNewSessionDialog(context, c, projectId: projectId);
}
