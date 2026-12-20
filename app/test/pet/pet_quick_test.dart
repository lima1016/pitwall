// 펫 빠른 패널 (#30): 사이드바 아래쪽 줄의 펫 버튼을 누르면
// 그 자리에 팝오버가 뜨고, 그 안의 설정 UI(PetSettingsPane)로 바꾼 값이 바로 펫 컨트롤러에 들어간다.
// 켜진 펫은 계속 움직여 pumpAndSettle이 끝나지 않으므로 정해진 시간만 흘린다.

import 'dart:io';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/i18n/strings.dart';
import 'package:pitwall_app/main.dart';
import 'package:pitwall_app/pet/pet_controller.dart';
import 'package:pitwall_app/pet/pet_menu.dart';
import 'package:pitwall_app/pet/pet_settings.dart';
import 'package:pitwall_app/settings/app_settings.dart';
import 'package:pitwall_app/state/board_controller.dart';
import 'package:pitwall_app/state/sidebar_tree.dart';
import 'package:pitwall_app/ui/top_bar.dart' show SidebarRail;
import 'package:pitwall_app/ui/sidebar.dart';

import '../ui/language_test.dart' show expectClean, hangulTexts;
import '../widget_test.dart' show FakeController, projects, pumpApp;
import 'fakes.dart' show FakeBoard;
import 'pet_widget_test.dart' show MemoryStore;

const _button = ValueKey('pet-quick');
const _panel = ValueKey('pet-quick-panel');

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<PetController> pumpWithPet(
  WidgetTester tester, {
  PetSettings settings = const PetSettings(enabled: true),
  Size size = const Size(1400, 900),
  ThemeController? theme,
  LanguageController? language,
  SidebarTree? tree,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final c = FakeController();
  addTearDown(c.dispose);
  c.board.replace(projects, const []);
  c.debugSet(status: ConnectionStatus.open);
  final board = FakeBoard();
  final pet = PetController(board: board, store: MemoryStore(settings));
  addTearDown(() {
    pet.dispose();
    board.dispose();
  });
  await tester.pumpWidget(
    PitwallApp(controller: c, theme: theme ?? ThemeController(SettingsStore(null)), language: language, pet: pet, tree: tree),
  );
  await settle(tester);
  return pet;
}

Future<void> openPanel(WidgetTester tester) async {
  await tester.tap(find.byKey(_button));
  await settle(tester);
}

void main() {
  testWidgets('펫 버튼은 사이드바 아래쪽 줄(연결 상태 옆)에 있다', (tester) async {
    await pumpWithPet(tester);
    final button = find.descendant(of: find.byType(Sidebar), matching: find.byKey(_button));
    expect(button, findsOneWidget);
    expect(find.byTooltip(ko.petQuickOpen), findsOneWidget);
    // 연결 상태 줄과 같은 줄, 그 오른쪽.
    final conn = tester.getRect(find.byType(ConnectionIndicator));
    final b = tester.getRect(button);
    expect(b.center.dy, closeTo(conn.center.dy, 2));
    expect(b.left, greaterThanOrEqualTo(conn.right - 1));
    expect(b.right, lessThanOrEqualTo(Sidebar.width));
  });

  testWidgets('사이드바를 접어도 띠 맨 아래 설정 위에 펫 버튼이 있고 패널이 열린다', (tester) async {
    final tree = SidebarTree(SettingsStore(null))..toggleCollapsed();
    addTearDown(tree.dispose);
    await pumpWithPet(tester, tree: tree);
    expect(find.byType(Sidebar), findsNothing);
    final rail = find.byKey(const ValueKey('sidebar-rail'));
    final button = find.descendant(of: rail, matching: find.byKey(_button));
    expect(button, findsOneWidget);
    expect(find.byTooltip(ko.petQuickOpen), findsOneWidget);
    final settings = tester.getRect(find.descendant(of: rail, matching: find.byKey(const ValueKey('topbar-settings'))));
    final b = tester.getRect(button);
    expect(b.size, settings.size, reason: '설정과 같은 크기');
    expect(b.center.dx, closeTo(settings.center.dx, 1));
    expect(b.bottom, lessThanOrEqualTo(settings.top), reason: '설정 바로 위');
    await openPanel(tester);
    final panel = tester.getRect(find.byKey(_panel));
    expect(panel.left, greaterThanOrEqualTo(SidebarRail.width), reason: '띠 바깥에 뜬다');
  });

  testWidgets('펫 컨트롤러가 없으면 버튼이 없다', (tester) async {
    await pumpApp(tester);
    expect(find.byKey(_button), findsNothing);
  });

  testWidgets('누르면 패널이 열리고 그 안에 펫 설정이 하나', (tester) async {
    await pumpWithPet(tester);
    expect(find.byKey(_panel), findsNothing);
    await openPanel(tester);
    expect(find.byKey(_panel), findsOneWidget);
    expect(find.descendant(of: find.byKey(_panel), matching: find.byType(PetSettingsPane)), findsOneWidget);
    expect(find.text(ko.petEnabled), findsOneWidget);
    // 패널은 사이드바 오른쪽 바깥, 버튼과 아래를 맞춰 뜬다. 사이드바 아래 펫을 가리지 않는다.
    final panel = tester.getRect(find.byKey(_panel));
    final button = tester.getRect(find.byKey(_button));
    expect(panel.left, greaterThanOrEqualTo(Sidebar.width));
    expect(panel.left, greaterThan(button.right));
    expect(panel.bottom, closeTo(button.bottom, 4), reason: '버튼과 아래를 맞춘다(버튼 안쪽 여백만큼 차이)');
    // 작게(2026-12-01 사용자 요청): 폭 300 이하, 켜기·말풍선 설명은 줄이 아니라 툴팁.
    expect(panel.width, lessThanOrEqualTo(300));
    expect(find.text(ko.petEnabledHint), findsNothing);
    expect(find.byTooltip(ko.petEnabledHint), findsOneWidget);
    expect(find.byTooltip(ko.petBubbleHint), findsOneWidget);
  });

  testWidgets('패널에서 바꾼 값은 바로 펫 컨트롤러에 들어가고 패널은 열린 채', (tester) async {
    final pet = await pumpWithPet(tester);
    await openPanel(tester);
    expect(find.byKey(const ValueKey('pet-seg-PetPosition.corner')), findsNothing, reason: '위치 선택은 없다(끌어서 놓는다)');
    await tester.drag(find.byKey(const ValueKey('pet-fade')), const Offset(60, 0));
    await settle(tester);
    expect(pet.settings.fade, greaterThan(0));
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('pet-bubble-toggle')), matching: find.byType(Switch)));
    await settle(tester);
    expect(pet.settings.bubble, isFalse);
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('pet-enabled')), matching: find.byType(Switch)));
    await settle(tester);
    expect(pet.settings.enabled, isFalse);
    expect(find.byKey(_panel), findsOneWidget);
    // 끄면 버튼 아이콘이 윤곽으로 바뀐다.
    expect(find.descendant(of: find.byKey(_button), matching: find.byIcon(Icons.pets_outlined)), findsOneWidget);
  });

  testWidgets('Esc로 닫힌다', (tester) async {
    await pumpWithPet(tester);
    await openPanel(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.byKey(_panel), findsNothing);
  });

  testWidgets('바깥을 누르면 닫힌다', (tester) async {
    await pumpWithPet(tester);
    await openPanel(tester);
    await tester.tapAt(const Offset(1200, 300));
    await settle(tester);
    expect(find.byKey(_panel), findsNothing);
  });

  testWidgets('[닫기]로 닫힌다', (tester) async {
    await pumpWithPet(tester);
    await openPanel(tester);
    await tester.tap(find.byKey(const ValueKey('pet-quick-close')));
    await settle(tester);
    expect(find.byKey(_panel), findsNothing);
  });

  group('넘치지 않고 화면 안에 들어온다', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('pitwall_pet_quick_'));
    tearDown(() => dir.deleteSync(recursive: true));

    // 가져온 펫(이름 바꾸기·삭제·상태별 칸)이 있어야 패널 안 줄이 가장 빽빽하다.
    const entry = PetEntry(id: 'cat1', name: 'A cat with a fairly long name', slots: {PetSlot.base, PetSlot.waiting});
    for (final lang in AppLanguage.values) {
      for (final light in [false, true]) {
        for (final size in const [Size(1400, 900), Size(640, 480)]) {
          testWidgets('${lang.name} ${light ? 'light' : 'dark'} ${size.width.toInt()}x${size.height.toInt()}', (tester) async {
            addTearDown(() => setLanguage(AppLanguage.ko));
            final t = ThemeController(SettingsStore(null));
            await t.setChoice(light ? ThemeChoice.light : ThemeChoice.dark);
            final file = File('${dir.path}${Platform.pathSeparator}app_settings.json');
            final lc = LanguageController(SettingsStore(file), systemLocale: () => Locale(lang.name));
            await pumpWithPet(
              tester,
              size: size,
              theme: t,
              language: lc,
              settings: const PetSettings(enabled: true, size: 320, selected: 'cat1', pets: [entry]),
            );
            await openPanel(tester);
            expectClean(tester, reason: 'panel');
            final r = tester.getRect(find.byKey(_panel));
            expect(r.left, greaterThanOrEqualTo(0));
            expect(r.top, greaterThanOrEqualTo(0));
            expect(r.right, lessThanOrEqualTo(size.width));
            expect(r.bottom, lessThanOrEqualTo(size.height));
            if (lang == AppLanguage.en) expect(hangulTexts(tester), isEmpty);
          });
        }
      }
    }
  });
}
