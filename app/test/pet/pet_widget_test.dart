// 펫 위젯 (DESIGN.md 8.1 "펫 (앱)"): 말풍선 표시/숨김, 끌어 옮기기·오른쪽 클릭, 위치(사이드바·구석·직접 놓기),
// 사이드바 접힘, 라이트/다크, 내장 펫 폴백, 펫 창.
// 펫은 계속 움직이므로 오버레이가 있는 테스트는 pumpAndSettle 대신 pump를 쓴다.

import 'dart:io';

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/main.dart' show themeFor;
import 'package:pitwall_app/pet/pet_controller.dart';
import 'package:pitwall_app/pet/pet_figure.dart';
import 'package:pitwall_app/pet/pet_library.dart';
import 'package:pitwall_app/pet/pet_menu.dart';
import 'package:pitwall_app/pet/pet_mood.dart';
import 'package:pitwall_app/pet/pet_overlay.dart';
import 'package:pitwall_app/pet/pet_settings.dart';
import 'package:pitwall_app/theme/tokens.dart';
import 'package:pitwall_app/ui/dialog_kit.dart';

import 'fakes.dart';

/// 파일 없이 정해진 설정으로 시작하고 저장을 기록한다.
class MemoryStore extends PetSettingsStore {
  MemoryStore(this.initial) : super(null);
  PetSettings initial;
  final saves = <PetSettings>[];

  @override
  PetSettings load() => initial;

  @override
  Future<void> save(PetSettings s) async => saves.add(s);
}

const screen = Size(1200, 800);
const sidebarW = 248.0;

class Harness {
  Harness(this.board, this.pet, this.store, this.taps);
  final FakeBoard board;
  final PetController pet;
  final MemoryStore store;
  final List<Offset> taps;
}

Future<Harness> pumpLayer(
  WidgetTester tester, {
  List<Session> sessions = const [],
  PetSettings settings = const PetSettings(),
  Palette palette = Palette.dark,
  PetController Function(FakeBoard board, MemoryStore store)? make,
  double sidebarWidth = sidebarW,
}) async {
  tester.view.physicalSize = screen;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final board = FakeBoard();
  final store = MemoryStore(settings);
  final pet = make?.call(board, store) ?? PetController(board: board, store: store);
  addTearDown(() {
    pet.dispose();
    board.dispose();
  });
  board.set(sessions);
  final taps = <Offset>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: themeFor(palette),
      home: Scaffold(
        body: PetScope(
          controller: pet,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 셸 대신: 아무 곳이나 누르면 기록되는 바탕.
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) => taps.add(d.globalPosition),
                child: const SizedBox.expand(),
              ),
              PetLayer(pet: pet, sidebarWidth: sidebarWidth),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 200));
  return Harness(board, pet, store, taps);
}

final figure = find.byKey(const ValueKey('pet-figure'));
final bubble = find.byKey(const ValueKey('pet-bubble'));

void main() {
  group('말풍선', () {
    testWidgets('대기 세션이 있으면 개수와 첫 세션 이름', (tester) async {
      final waiting = session('abcdef1234', Status.needsPermission);
      await pumpLayer(tester, sessions: [session('w', Status.working), waiting]);
      expect(bubble, findsOneWidget);
      expect(find.text(ko.petBubblePermission(1)), findsOneWidget);
      expect(find.text(waiting.name), findsOneWidget);
    });

    testWidgets('대기가 없으면 숨김, 대기가 생기면 나타나고 사라지면 숨김', (tester) async {
      final h = await pumpLayer(tester, sessions: [session('a', Status.working)]);
      expect(bubble, findsNothing);
      h.board.set([session('a', Status.needsInput)]);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(ko.petBubbleInput(1)), findsOneWidget);
      h.board.set([session('a', Status.working)]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300)); // 사라지는 전환이 끝날 때까지
      expect(bubble, findsNothing);
    });

    testWidgets('설정으로 끄면 대기가 있어도 숨김', (tester) async {
      await pumpLayer(
        tester,
        sessions: [session('a', Status.needsPermission)],
        settings: const PetSettings(bubble: false),
      );
      expect(bubble, findsNothing);
      expect(figure, findsOneWidget);
    });

    testWidgets('누르면 첫 대기 세션 크게 보기, 바탕으로 클릭이 새지 않고 쓰기 요청 0건', (tester) async {
      final h = await pumpLayer(
        tester,
        sessions: [session('a', Status.needsInput, tag: 'tag-a'), session('b', Status.needsPermission)],
      );
      await tester.tap(find.text(ko.petBubbleMixed(2)));
      await tester.pump();
      expect(h.board.focusKey, 'tag-a');
      expect(h.taps, isEmpty);
      expect(h.board.writes, isEmpty);
    });
  });

  group('클릭', () {
    testWidgets('펫 그림은 마우스를 받는다(끌어 옮기기). 그냥 눌렀다 떼면 아무것도 저장하지 않는다', (tester) async {
      final h = await pumpLayer(tester, sessions: [session('a', Status.working)]);
      final center = tester.getCenter(figure);
      await tester.tapAt(center);
      await tester.pump();
      expect(h.taps, isEmpty, reason: '펫 자리는 펫이 받는다. 펫은 끌어서 치울 수 있다');
      expect(h.store.saves, isEmpty);
    });

    testWidgets('펫 바깥(오버레이 나머지 영역)도 그대로 아래로 간다', (tester) async {
      final h = await pumpLayer(tester, sessions: [session('a', Status.needsPermission)]);
      for (final at in const [Offset(600, 400), Offset(20, 20), Offset(1180, 780)]) {
        await tester.tapAt(at);
      }
      expect(h.taps.length, 3);
    });

    testWidgets('펫을 끄면 오버레이가 아무것도 그리지 않는다', (tester) async {
      final h = await pumpLayer(tester, settings: const PetSettings(enabled: false));
      expect(figure, findsNothing);
      await tester.tapAt(const Offset(40, 700));
      expect(h.taps.length, 1);
    });
  });

  group('위치', () {
    testWidgets('사이드바 아래(기본): 왼쪽 16, 연결 상태 줄 위, 사이드바 폭 안', (tester) async {
      await pumpLayer(tester, sessions: [session('a', Status.needsPermission)]);
      final r = tester.getRect(figure);
      expect(r.left, petEdge);
      expect(r.bottom, screen.height - petSidebarBottom);
      expect(r.width, 64);
      final b = tester.getRect(bubble);
      expect(b.left, petEdge);
      expect(b.right, lessThanOrEqualTo(sidebarW - petEdge));
      expect(b.bottom, lessThanOrEqualTo(r.top));
    });

    testWidgets('오른쪽 아래 구석: 오른쪽·아래 16, 말풍선 오른쪽 정렬', (tester) async {
      await pumpLayer(
        tester,
        sessions: [session('a', Status.needsPermission)],
        settings: const PetSettings(position: PetPosition.corner, size: 96),
      );
      final r = tester.getRect(figure);
      expect(r.right, screen.width - petEdge);
      expect(r.bottom, screen.height - petEdge);
      expect(r.width, 96);
      expect(tester.getRect(bubble).right, screen.width - petEdge);
    });

    testWidgets('설정을 바꾸면 바로 옮겨 간다', (tester) async {
      final h = await pumpLayer(tester);
      h.pet.setPosition(PetPosition.corner);
      h.pet.setSize(128);
      await tester.pump();
      final r = tester.getRect(figure);
      expect(r.right, screen.width - petEdge);
      expect(r.width, 128);
      expect(h.store.saves.last.position, PetPosition.corner);
    });
  });

  group('끌어 옮기기 (자유 위치)', () {
    testWidgets('끌면 따라오고, 놓으면 그 자리를 비율로 한 번만 저장한다', (tester) async {
      final h = await pumpLayer(tester);
      final start = tester.getRect(figure);
      final g = await tester.startGesture(tester.getCenter(figure));
      await g.moveBy(const Offset(20, 0));
      await g.moveBy(const Offset(380, -300));
      await tester.pump();
      final moved = tester.getRect(figure);
      expect(moved.left, closeTo(start.left + 400, 1));
      expect(moved.top, closeTo(start.top - 300, 1));
      expect(h.store.saves, isEmpty, reason: '끄는 동안은 저장하지 않는다');
      await g.up();
      await tester.pump();
      expect(h.store.saves.length, 1);
      final s = h.store.saves.last;
      expect(s.position, PetPosition.free);
      final size = moved.width;
      expect(s.freeX, closeTo((moved.left - petEdge) / (screen.width - size - petEdge * 2), 0.01));
      expect(s.freeY, closeTo((screen.height - moved.bottom - petEdge) / (screen.height - size - petEdge * 2), 0.01));
      // 놓은 뒤에도 그 자리에 있다.
      expect(tester.getRect(figure).left, closeTo(moved.left, 1));
      expect(tester.getRect(figure).bottom, closeTo(moved.bottom, 1));
    });

    testWidgets('창 밖으로는 끌어낼 수 없다', (tester) async {
      final h = await pumpLayer(tester);
      final g = await tester.startGesture(tester.getCenter(figure));
      await g.moveBy(const Offset(20, 0));
      await g.moveBy(const Offset(-5000, 5000));
      await tester.pump();
      final r = tester.getRect(figure);
      expect(r.left, petEdge);
      expect(r.bottom, screen.height - petEdge);
      await g.up();
      await tester.pump();
      expect(h.store.saves.last.freeX, 0);
      expect(h.store.saves.last.freeY, 0);
    });

    testWidgets('저장된 자유 위치에 그린다. 오른쪽 절반이면 말풍선은 오른쪽 정렬', (tester) async {
      await pumpLayer(
        tester,
        sessions: [session('a', Status.needsPermission)],
        settings: const PetSettings(position: PetPosition.free, size: 64, freeX: 1, freeY: 0.5),
      );
      final r = tester.getRect(figure);
      expect(r.right, screen.width - petEdge);
      final range = screen.height - 64 - petEdge * 2;
      expect(screen.height - r.bottom, closeTo(petEdge + range * 0.5, 1));
      expect(tester.getRect(bubble).right, r.right);
      expect(tester.takeException(), isNull);
    });

    testWidgets('창이 작아져도 자유 위치 펫은 창 안에 있다', (tester) async {
      await pumpLayer(tester, settings: const PetSettings(position: PetPosition.free, size: 96, freeX: 1, freeY: 1));
      tester.view.physicalSize = const Size(700, 500);
      await tester.pump();
      final r = tester.getRect(figure);
      expect(r.right, lessThanOrEqualTo(700 - petEdge + 0.5));
      expect(r.top, greaterThanOrEqualTo(petEdge - 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('펫을 오른쪽 클릭하면 펫 빠른 패널이 뜬다', (tester) async {
      await pumpLayer(tester);
      await tester.tap(figure, buttons: kSecondaryButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(PetSettingsPane), findsOneWidget);
    });

    testWidgets('설정의 [직접 놓기]를 고르면 저장된 자유 위치로 간다', (tester) async {
      final h = await pumpLayer(tester, settings: const PetSettings(freeX: 1, freeY: 0));
      h.pet.setPosition(PetPosition.free);
      await tester.pump();
      expect(tester.getRect(figure).right, screen.width - petEdge);
      expect(tester.getRect(figure).bottom, screen.height - petEdge);
    });
  });

  group('사이드바를 접으면', () {
    testWidgets('"사이드바 아래" 펫은 창 왼쪽 아래 구석으로 가고 사이드바 폭에 맞춰 줄이지 않는다', (tester) async {
      await pumpLayer(
        tester,
        sessions: [session('a', Status.needsPermission)],
        settings: const PetSettings(size: 320),
        sidebarWidth: 0,
      );
      final r = tester.getRect(figure);
      expect(r.left, petEdge);
      expect(r.bottom, screen.height - petEdge);
      expect(r.width, 320);
      expect(tester.takeException(), isNull);
    });
  });

  group('큰 크기 (48~320)', () {
    test('보이는 크기: 사이드바 위치는 사이드바 폭 안으로 줄이고, 창이 작으면 짧은 변의 절반까지', () {
      const wide = Size(1200, 800);
      expect(petDisplaySize(320, PetPosition.sidebar, sidebarWidth: sidebarW, window: wide), sidebarW - petEdge * 2);
      expect(petDisplaySize(160, PetPosition.sidebar, sidebarWidth: sidebarW, window: wide), 160);
      expect(petDisplaySize(320, PetPosition.corner, sidebarWidth: sidebarW, window: wide), 320);
      expect(petDisplaySize(320, PetPosition.corner, sidebarWidth: sidebarW, window: const Size(900, 500)), 250);
      expect(petDisplaySize(64, PetPosition.corner, sidebarWidth: sidebarW, window: const Size(100, 60)), 48);
    });

    testWidgets('사이드바 위치에서 320이면 사이드바 폭에 맞춰 그리고 말풍선도 사이드바 안', (tester) async {
      await pumpLayer(
        tester,
        sessions: [session('a', Status.needsPermission)],
        settings: const PetSettings(size: 320),
      );
      final r = tester.getRect(figure);
      expect(r.left, petEdge);
      expect(r.width, sidebarW - petEdge * 2);
      expect(r.right, lessThanOrEqualTo(sidebarW - petEdge));
      final b = tester.getRect(bubble);
      expect(b.right, lessThanOrEqualTo(sidebarW - petEdge));
      // 대기 중 펫이 가장 높이 뛰어도 말풍선을 덮지 않는다
      final box = tester.getRect(find.descendant(of: bubble, matching: find.byType(PwPressable)));
      expect(box.bottom, lessThanOrEqualTo(r.top - petPeakRise(PetMood.waiting, r.width)));
      expect(tester.takeException(), isNull);
    });

    testWidgets('구석 위치 320: 넘침 없이 그리고 말풍선 꼬리는 말풍선 안쪽 위치', (tester) async {
      await pumpLayer(
        tester,
        sessions: [session('a', Status.needsPermission)],
        settings: const PetSettings(position: PetPosition.corner, size: 320),
      );
      final r = tester.getRect(figure);
      expect(r.width, 320);
      expect(r.right, screen.width - petEdge);
      expect(r.bottom, screen.height - petEdge);
      final box = tester.getRect(find.descendant(of: bubble, matching: find.byType(PwPressable)));
      final tail = tester.getRect(find.byKey(const ValueKey('pet-bubble-tail')));
      expect(tail.left, greaterThanOrEqualTo(box.left));
      expect(tail.right, lessThanOrEqualTo(box.right));
      expect(box.right, screen.width - petEdge);
      expect(tester.takeException(), isNull);
    });
  });

  for (final (name, palette) in [('다크', Palette.dark), ('라이트', Palette.light)]) {
    testWidgets('$name 테마: 말풍선 색은 그 테마 토큰, 넘침 없음', (tester) async {
      await pumpLayer(tester, sessions: [session('a', Status.needsPermission)], palette: palette);
      final title = tester.widget<Text>(find.text(ko.petBubblePermission(1)));
      expect(title.style!.color, palette.fg);
      final surface = find.descendant(of: bubble, matching: find.byType(AnimatedContainer));
      final deco = tester.widget<AnimatedContainer>(surface.first).decoration! as BoxDecoration;
      expect(deco.color, palette.surface);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('상태를 접근성 라벨로도 알린다 (색만으로 구분하지 않음)', (tester) async {
    final h = await pumpLayer(tester, sessions: [session('a', Status.working)]);
    expect(find.bySemanticsLabel(ko.petMoodWorking), findsOneWidget);
    h.board.set([session('a', Status.needsInput)]);
    await tester.pump();
    expect(find.bySemanticsLabel(ko.petMoodWaiting), findsOneWidget);
    expect(find.byKey(const ValueKey('pet-glow')), findsOneWidget);
  });

  testWidgets('펫 파일이 깨졌으면 내장 펫, 정상이면 가져온 펫을 그린다', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('pitwall-pet-widget-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final root = Directory('${tmp.path}${Platform.pathSeparator}pets');
    final lib = PetLibrary(root);
    late PetController pet;
    await tester.runAsync(() async {
      final good = File('${tmp.path}${Platform.pathSeparator}good.svg')
        ..writeAsStringSync('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 4 4"><rect width="4" height="4"/></svg>');
      final e = await lib.importNew(good);
      final broken = await lib.importNew(good);
      File('${root.path}${Platform.pathSeparator}${broken.id}${Platform.pathSeparator}base.svg')
          .writeAsStringSync('<svg><nope');
      final settings = PetSettings(selected: broken.id, pets: [e, broken]);
      final board = FakeBoard();
      pet = PetController(board: board, store: MemoryStore(settings), library: lib);
      addTearDown(() {
        pet.dispose();
        board.dispose();
      });
      await pet.ready;
    });
    tester.view.physicalSize = screen;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: themeFor(Palette.dark),
        home: Scaffold(
          body: Stack(children: [PetLayer(pet: pet, sidebarWidth: sidebarW)]),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('pet-builtin')), findsOneWidget);
    expect(find.byKey(const ValueKey('pet-custom')), findsNothing);

    await tester.runAsync(() => pet.select(pet.settings.pets.first.id));
    await tester.pump();
    // 새 그림을 굽는 동안은 바로 전에 구운 그림(내장 펫)을 그대로 그린다 (DESIGN.md 8.1 "펫" CPU).
    for (var n = 0; n < 100 && find.byKey(const ValueKey('pet-custom')).evaluate().isEmpty; n++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    expect(find.byKey(const ValueKey('pet-custom')), findsOneWidget);
  });

  group('펫 창', () {
    Future<(PetController, MemoryStore)> pumpMenu(WidgetTester tester, {PetSettings settings = const PetSettings(), Palette palette = Palette.dark}) async {
      tester.view.physicalSize = screen;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final board = FakeBoard();
      final store = MemoryStore(settings);
      final pet = PetController(board: board, store: store);
      addTearDown(() {
        pet.dispose();
        board.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: themeFor(palette),
          home: Scaffold(
            // M6.0: 펫 창 대신 설정 창 "펫" 칸에 같은 위젯이 들어간다 (DESIGN.md 8.1 "M6.0 UI 개편").
            body: SingleChildScrollView(padding: const EdgeInsets.all(24), child: PetSettingsPane(pet: pet)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return (pet, store);
    }

    testWidgets('켜기·위치·말풍선을 바꾸면 저장된다', (tester) async {
      final (pet, store) = await pumpMenu(tester);
      expect(find.text(ko.petEnabled), findsOneWidget);
      expect(find.text(ko.petBuiltinName), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('pet-seg-PetPosition.corner')));
      await tester.pumpAndSettle();
      expect(pet.settings.position, PetPosition.corner);
      await tester.tap(find.descendant(of: find.byKey(const ValueKey('pet-bubble-toggle')), matching: find.byType(Switch)));
      await tester.pumpAndSettle();
      expect(pet.settings.bubble, isFalse);
      await tester.tap(find.descendant(of: find.byKey(const ValueKey('pet-enabled')), matching: find.byType(Switch)));
      await tester.pumpAndSettle();
      expect(pet.settings.enabled, isFalse);
      await tester.pump();
      expect(store.saves.last.enabled, isFalse);
      expect(store.saves.last.position, PetPosition.corner);
    });

    testWidgets('크기 슬라이더는 48~320(8 단위), 사이드바 위치에서 폭보다 크면 줄어든다는 안내', (tester) async {
      final (pet, store) = await pumpMenu(tester, settings: const PetSettings(size: 128));
      final slider = tester.widget<Slider>(find.byKey(const ValueKey('pet-size')));
      expect(slider.min, 48);
      expect(slider.max, 320);
      expect(slider.divisions, (320 - 48) ~/ 8);
      expect(find.byKey(const ValueKey('pet-size-cap')), findsNothing);
      pet.setSize(320);
      await tester.pumpAndSettle();
      expect(store.saves.last.size, 320);
      expect(find.text(ko.petSizeValue(320)), findsOneWidget);
      // 사이드바 폭 248 - 양쪽 16 = 216
      expect(find.text(ko.petSizeSidebarCap(216)), findsOneWidget);
      expect(find.byKey(const ValueKey('pet-size-cap')), findsOneWidget);
      pet.setPosition(PetPosition.corner);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('pet-size-cap')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    // #31: 최대 파일 크기를 고르는 UI는 없앴다. 안내 문구에 고정 상한 20MB만.
    testWidgets('최대 파일 크기 선택 UI가 없고, 안내는 최대 20MB', (tester) async {
      await pumpMenu(tester);
      expect(find.byKey(const ValueKey('pet-max-svg')), findsNothing);
      expect(find.byKey(const ValueKey('pet-seg-512')), findsNothing);
      expect(find.text(ko.petImportHint('20MB')), findsOneWidget);
    });

    testWidgets('가져온 펫: 이름 바꾸기(빈 이름 거절)와 상태별 칸 목록, 라이트 테마', (tester) async {
      const entry = PetEntry(id: 'cat1', name: '고양이', slots: {PetSlot.base, PetSlot.waiting});
      final (pet, _) = await pumpMenu(
        tester,
        settings: const PetSettings(selected: 'cat1', pets: [entry]),
        palette: Palette.light,
      );
      expect(find.text('고양이'), findsOneWidget);
      expect(find.text(ko.petInUse), findsOneWidget);
      for (final slot in ['idle', 'working', 'waiting', 'done']) {
        expect(find.byKey(ValueKey('pet-slot-$slot')), findsOneWidget);
      }
      expect(find.text('waiting.svg'), findsOneWidget);

      await tester.tap(find.byTooltip(ko.petRename));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('pet-rename-field')), '  ');
      await tester.tap(find.byKey(const ValueKey('pet-rename-save')));
      await tester.pumpAndSettle();
      expect(find.text(ko.petNameEmpty), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('pet-rename-field')), '나비');
      await tester.tap(find.byKey(const ValueKey('pet-rename-save')));
      await tester.pumpAndSettle();
      expect(pet.settings.pets.single.name, '나비');
      expect(find.text('나비'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('삭제는 확인 창에서 [삭제]를 눌러야 한다', (tester) async {
      const entry = PetEntry(id: 'cat1', name: '고양이', slots: {PetSlot.base});
      final (pet, _) = await pumpMenu(tester, settings: const PetSettings(pets: [entry]));
      await tester.tap(find.byTooltip(ko.petDelete));
      await tester.pumpAndSettle();
      expect(find.text(ko.petDeleteConfirm('고양이')), findsOneWidget);
      await tester.tap(find.text(ko.permCancel));
      await tester.pumpAndSettle();
      expect(pet.settings.pets, hasLength(1));
    });
  });
}
