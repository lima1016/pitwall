// 펫 위: 말풍선 표시/숨김, 끌어 옮기기(패널 위에서도)·오른쪽 클릭, 손바닥 커서,
// 흐리게, 라이트/다크, 내장 펫 폴백, 펫 창.
// 펫은 계속 움직이므로 오버레이가 있는 테스트는 pumpAndSettle 대신 pump를 쓴다.

import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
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
import 'package:pitwall_app/state/notices.dart';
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
  NoticeCenter? notices,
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
      builder: notices == null ? null : (context, child) => NoticeScope(notices: notices, child: child!),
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
              PetLayer(pet: pet),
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
  test('몽이의 산타 옷 원화는 평상복 원화와 따로 둔다', () {
    expect(BuiltinPet.values, [BuiltinPet.mong, BuiltinPet.somi]);
    final files = Directory('assets/pets').listSync().whereType<File>().map((file) => file.uri.pathSegments.last);
    expect(files.where((name) => name.endsWith('.png')), unorderedEquals([
      for (final pet in BuiltinPet.values)
        for (final mood in PetMood.values) '${pet.name}-${mood.name}.png',
      for (final mood in PetMood.values) 'mong-actions-${mood.name}.png',
      'mong-christmas.png',
      'mong-santa.png',
      for (final mood in PetMood.values) 'mong-santa-${mood.name}.png',
    ]));
  });

  testWidgets('크리스마스가 지나면 켜 둔 앱에서도 원래 몽이로 돌아간다', (tester) async {
    var now = DateTime(2026, 12, 25, 23, 59, 59);
    final h = await pumpLayer(
      tester,
      make: (board, store) => PetController(board: board, store: store, now: () => now),
    );
    const art = AssetImage('assets/pets/mong-christmas.png');
    expect(find.image(art), findsOneWidget);
    now = DateTime(2026, 12, 26);
    await tester.pump(const Duration(seconds: 1));
    expect(find.image(art), findsNothing);
    expect(tester.widget<PetFigure>(figure).crew, BuiltinPet.mong);
    expect(h.store.saves, isEmpty);
  });

  testWidgets('기간 중 원래 옷으로 바꾼 선택은 저장하고 다시 입히면 자동 종료를 유지한다', (tester) async {
    final h = await pumpLayer(
      tester,
      make: (board, store) => PetController(board: board, store: store, now: () => DateTime(2026, 12, 22)),
    );
    const art = AssetImage('assets/pets/mong-christmas.png');
    h.pet.setMongChristmas(false);
    h.pet.setSize(120);
    await tester.pump();
    expect(find.image(art), findsNothing);
    expect(PetSettings.fromJson(h.store.saves.last.toJson()).mongChristmas, isFalse);
    h.pet.setMongChristmas(true);
    await tester.pump();
    expect(h.store.saves.last.toJson().containsKey('mongChristmas'), isFalse);
    expect(find.image(art), findsOneWidget);
    await h.pet.select('@somi');
    await tester.pump();
    expect(find.image(art), findsNothing);
    expect(tester.widget<PetFigure>(figure).crew, BuiltinPet.somi);
  });

  for (final (id, name) in [(null, 'mong'), ('@mong', 'mong'), ('@somi', 'somi')]) {
    testWidgets('$name 펫은 세션 상태에 따라 네 그림을 바꿔 보여준다', (tester) async {
      final h = await pumpLayer(
        tester,
        settings: PetSettings(selected: id),
        make: (board, store) => PetController(board: board, store: store, now: tester.binding.clock.now),
      );
      for (final (status, mood) in [
        (Status.starting, 'idle'),
        (Status.working, 'working'),
        (Status.needsInput, 'waiting'),
        (Status.idle, 'done'),
      ]) {
        h.board.set([session('a', status)]);
        await tester.pump();
        final path = 'assets/pets/$name-$mood.png';
        expect(find.image(AssetImage(path)), findsOneWidget);
        expect(File(path).existsSync(), isTrue);
      }
      await tester.pump(PetMoodTracker.doneFor);
      expect(find.image(AssetImage('assets/pets/$name-idle.png')), findsOneWidget);
    });
  }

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
      // 기본 자리(오른쪽 아래 구석)의 펫은 피해서 누른다.
      for (final at in const [Offset(600, 400), Offset(20, 20), Offset(20, 780)]) {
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

  group('자리 (끌어서 놓기)', () {
    testWidgets('기본 자리는 오른쪽 아래 구석(창 끝까지). 오른쪽 절반이라 말풍선은 오른쪽 정렬', (tester) async {
      await pumpLayer(tester, sessions: [session('a', Status.needsPermission)]);
      final r = tester.getRect(figure);
      expect(r.right, screen.width);
      expect(r.bottom, screen.height);
      expect(r.width, 64);
      expect(tester.getRect(bubble).right, r.right);
    });

    testWidgets('끌면 커서를 따라오고, 놓으면 그 자리를 비율로 한 번만 저장한다', (tester) async {
      final h = await pumpLayer(tester);
      final start = tester.getRect(figure);
      final g = await tester.startGesture(tester.getCenter(figure));
      await g.moveBy(const Offset(-20, 0));
      await g.moveBy(const Offset(-380, -300));
      await tester.pump();
      final moved = tester.getRect(figure);
      expect(moved.left, closeTo(start.left - 400, 1));
      expect(moved.top, closeTo(start.top - 300, 1));
      expect(h.store.saves, isEmpty, reason: '끄는 동안은 저장하지 않는다');
      await g.up();
      await tester.pump();
      expect(h.store.saves.length, 1);
      final s = h.store.saves.last;
      final size = moved.width;
      expect(s.x, closeTo(moved.left / (screen.width - size), 0.01));
      expect(s.y, closeTo((screen.height - moved.bottom) / (screen.height - size), 0.01));
      expect(tester.getRect(figure).left, closeTo(moved.left, 1));
      expect(tester.getRect(figure).bottom, closeTo(moved.bottom, 1));
    });

    testWidgets('왼쪽·위 창 끝까지 붙여 놓을 수 있고, 창 밖으로는 못 나간다', (tester) async {
      final h = await pumpLayer(tester);
      final g = await tester.startGesture(tester.getCenter(figure));
      await g.moveBy(const Offset(-20, 0));
      await g.moveBy(const Offset(-5000, -5000));
      await tester.pump();
      final r = tester.getRect(figure);
      expect(r.left, 0, reason: '왼쪽 벽 없이 창 끝까지');
      expect(r.top, 0);
      await g.up();
      await tester.pump();
      expect((h.store.saves.last.x, h.store.saves.last.y), (0.0, 1.0));
    });

    testWidgets('저장된 자리에 그린다. 왼쪽 절반이면 말풍선은 왼쪽 정렬', (tester) async {
      await pumpLayer(
        tester,
        sessions: [session('a', Status.needsPermission)],
        settings: const PetSettings(size: 64, x: 0, y: 0.5),
      );
      final r = tester.getRect(figure);
      expect(r.left, 0);
      expect(screen.height - r.bottom, closeTo((screen.height - 64) * 0.5, 1));
      expect(tester.getRect(bubble).left, r.left);
      expect(tester.takeException(), isNull);
    });

    testWidgets('창이 작아져도 펫은 창 안에 있다', (tester) async {
      await pumpLayer(tester, settings: const PetSettings(size: 96, x: 1, y: 1));
      tester.view.physicalSize = const Size(700, 500);
      await tester.pump();
      final r = tester.getRect(figure);
      expect(r.right, lessThanOrEqualTo(700.5));
      expect(r.top, greaterThanOrEqualTo(-0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('끌기가 취소되면 저장하지 않고 원래 자리', (tester) async {
      final h = await pumpLayer(tester);
      final start = tester.getRect(figure);
      final g = await tester.startGesture(tester.getCenter(figure));
      await g.moveBy(const Offset(-200, -100));
      await tester.pump();
      await g.cancel();
      await tester.pump();
      expect(h.store.saves, isEmpty);
      expect(tester.getRect(figure), start);
    });
  });

  group('커서', () {
    testWidgets('펫 위 커서는 Windows 기본 손(click). 앱이 따로 그리는 커서는 없다', (tester) async {
      await pumpLayer(tester);
      final region = tester.widget<MouseRegion>(find.byKey(const ValueKey('pet-grip')));
      expect(region.cursor, SystemMouseCursors.click);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(10, 10));
      await mouse.moveTo(tester.getCenter(figure));
      await tester.pump();
      expect(find.byIcon(Icons.pan_tool_outlined), findsNothing);
      expect(find.byIcon(Icons.pan_tool), findsNothing);
    });
  });

  group('흐리게', () {
    testWidgets('펫 그림만 흐리게, 말풍선은 그대로', (tester) async {
      final h = await pumpLayer(tester, sessions: [session('a', Status.needsPermission)]);
      expect(tester.widget<Opacity>(find.byKey(const ValueKey('pet-fade-art'))).opacity, 1, reason: '0이면 불투명도 1');
      h.pet.setFade(0.4);
      await tester.pump();
      final fade = tester.widget<Opacity>(find.byKey(const ValueKey('pet-fade-art')));
      expect(fade.opacity, closeTo(0.6, 1e-9));
      expect(find.descendant(of: find.byKey(const ValueKey('pet-fade-art')), matching: figure), findsOneWidget);
      expect(find.ancestor(of: bubble, matching: find.byKey(const ValueKey('pet-fade-art'))), findsNothing);
    });

    testWidgets('흐리게를 켜고 끄고 바꿔도 펫 그림은 다시 만들어지지 않고 자리도 그대로 (움직임이 처음으로 튀지 않게)', (tester) async {
      final h = await pumpLayer(tester, sessions: [session('a', Status.working)]);
      final before = tester.state(find.byType(PetFigure));
      final rect = tester.getRect(figure);
      for (final f in [0.4, 0.0, 0.2, 0.6, 0.0]) {
        h.pet.setFade(f);
        await tester.pump();
        expect(tester.state(find.byType(PetFigure)), same(before), reason: 'fade $f');
        expect(tester.getRect(figure), rect, reason: 'fade $f');
      }
    });
  });

  group('빠른 패널', () {
    testWidgets('펫을 오른쪽 클릭하면 빠른 패널이 뜬다', (tester) async {
      await pumpLayer(tester);
      await tester.tap(figure, buttons: kSecondaryButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(PetSettingsPane), findsOneWidget);
    });

    testWidgets('패널이 열려 있어도 펫을 끌어 옮길 수 있고 패널은 열린 채', (tester) async {
      final h = await pumpLayer(tester);
      await tester.tap(figure, buttons: kSecondaryButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(PetSettingsPane), findsOneWidget);
      final start = tester.getRect(figure);
      final g = await tester.startGesture(start.center);
      // 패널(펫 위쪽에 뜬다)과 겹치지 않는 왼쪽으로 옮긴다. 패널과 겹친 곳은 패널이 받는다.
      await g.moveBy(const Offset(-20, 0));
      await g.moveBy(const Offset(-880, -200));
      await tester.pump();
      await tester.pump();
      expect(tester.getRect(figure).left, closeTo(start.left - 900, 1));
      await g.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(h.store.saves.length, 1);
      expect(find.byType(PetSettingsPane), findsOneWidget, reason: '펫을 끄는 것은 패널 바깥 누르기가 아니다');
      // 옮긴 뒤에도 패널 위 손잡이가 새 자리를 덮는다: 한 번 더 끌 수 있다.
      final again = tester.getRect(figure);
      final g2 = await tester.startGesture(again.center);
      await g2.moveBy(const Offset(20, 0));
      await g2.moveBy(const Offset(80, 0));
      await tester.pump();
      await tester.pump();
      expect(tester.getRect(figure).left, closeTo(again.left + 100, 1));
      await g2.up();
      await tester.pump();
      expect(h.store.saves.length, 2);
    });

    testWidgets('패널 바깥(펫이 아닌 곳)을 누르면 닫힌다', (tester) async {
      await pumpLayer(tester);
      await tester.tap(figure, buttons: kSecondaryButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tapAt(const Offset(600, 300));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(PetSettingsPane), findsNothing);
    });
  });

  group('큰 크기 (48~320)', () {
    test('보이는 크기: 창이 작으면 짧은 변의 절반까지, 최소 48', () {
      const wide = Size(1200, 800);
      expect(petDisplaySize(320, window: wide), 320);
      expect(petDisplaySize(320, window: const Size(900, 500)), 250);
      expect(petDisplaySize(64, window: const Size(100, 60)), 48);
    });

    testWidgets('320: 넘침 없이 그리고 말풍선 꼬리는 말풍선 안쪽 위치', (tester) async {
      await pumpLayer(
        tester,
        sessions: [session('a', Status.needsPermission)],
        settings: const PetSettings(size: 320),
      );
      final r = tester.getRect(figure);
      expect(r.width, 320);
      expect(r.right, screen.width);
      expect(r.bottom, screen.height);
      final box = tester.getRect(find.descendant(of: bubble, matching: find.byType(PwPressable)));
      final tail = tester.getRect(find.byKey(const ValueKey('pet-bubble-tail')));
      expect(tail.left, greaterThanOrEqualTo(box.left));
      expect(tail.right, lessThanOrEqualTo(box.right));
      // 대기 중 펫이 가장 높이 뛰어도 말풍선을 덮지 않는다
      expect(box.bottom, lessThanOrEqualTo(r.top - petPeakRise(PetMood.waiting, r.width)));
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
          body: Stack(children: [PetLayer(pet: pet)]),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('pet-builtin')), findsOneWidget);
    expect(find.byKey(const ValueKey('pet-custom')), findsNothing);

    await tester.runAsync(() => pet.select(pet.settings.pets.first.id));
    await tester.pump();
    // 새 그림을 굽는 동안은 바로 전에 구운 그림(내장 펫)을 그대로 그린다.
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
            // M6.0: 펫 창 대신 설정 창 "펫" 칸에 같은 위젯이 들어간다.
            body: SingleChildScrollView(padding: const EdgeInsets.all(24), child: PetSettingsPane(pet: pet)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return (pet, store);
    }

    testWidgets('크리스마스 옷을 바꿔도 몽이 선택과 크기는 그대로이고 솜이에게는 적용하지 않는다', (tester) async {
      final (pet, store) = await pumpMenu(tester, settings: const PetSettings(selected: '@mong', size: 144));
      final toggle = find.descendant(of: find.byKey(const ValueKey('pet-christmas')), matching: find.byType(Switch));
      for (var i = 0; i < 2; i++) {
        final before = tester.widget<Switch>(toggle).value;
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        final saved = PetSettings.fromJson(store.saves.last.toJson());
        expect(saved.selected, '@mong');
        expect(saved.size, 144);
        expect(pet.mongChristmas, !before);
        expect(saved.mongChristmas, pet.settings.mongChristmas);
        expect(find.image(const AssetImage('assets/pets/mong-christmas.png')), before ? findsNothing : findsOneWidget);
      }
      await tester.tap(find.byKey(const ValueKey('pet-tile-@somi')));
      await tester.pumpAndSettle();
      expect(toggle, findsNothing);
    });

    testWidgets('내장 펫을 바꿔도 가져온 펫 목록과 섞이지 않고 선택을 복원한다', (tester) async {
      final (pet, store) = await pumpMenu(tester);
      expect(find.descendant(of: find.byKey(const ValueKey('pet-tile-@mong')), matching: find.text('몽이')), findsOneWidget);
      expect(find.byKey(const ValueKey('pet-tile-@classic')), findsNothing);
      expect(find.descendant(of: find.byKey(const ValueKey('pet-tile-@somi')), matching: find.text('솜이')), findsOneWidget);
      expect(find.byKey(const ValueKey('pet-tile-builtin')), findsNothing);
      for (final id in ['@somi', '@mong']) {
        final tile = find.byKey(ValueKey('pet-tile-$id'));
        await tester.ensureVisible(tile);
        await tester.tap(tile);
        await tester.pumpAndSettle();
        expect(pet.settings.selected, id);
        final saved = PetSettings.fromJson(store.saves.last.toJson());
        expect(saved.selected, id);
        expect(saved.pets, isEmpty);
      }
    });

    testWidgets('켜기·말풍선을 바꾸면 저장된다. 위치 선택은 없다(끌어서 놓는다)', (tester) async {
      final (pet, store) = await pumpMenu(tester);
      expect(find.text(ko.petEnabled), findsOneWidget);
      expect(find.text(ko.petMong), findsOneWidget);
      expect(find.byKey(const ValueKey('pet-seg-PetPosition.corner')), findsNothing);
      await tester.tap(find.descendant(of: find.byKey(const ValueKey('pet-bubble-toggle')), matching: find.byType(Switch)));
      await tester.pumpAndSettle();
      expect(pet.settings.bubble, isFalse);
      await tester.tap(find.descendant(of: find.byKey(const ValueKey('pet-enabled')), matching: find.byType(Switch)));
      await tester.pumpAndSettle();
      expect(pet.settings.enabled, isFalse);
      await tester.pump();
      expect(store.saves.last.enabled, isFalse);
    });

    testWidgets('크기 슬라이더는 48~320(8 단위), 흐리게 슬라이더는 0~80%(5% 단위)', (tester) async {
      final (pet, store) = await pumpMenu(tester, settings: const PetSettings(size: 128));
      final slider = tester.widget<Slider>(find.byKey(const ValueKey('pet-size')));
      expect(slider.min, 48);
      expect(slider.max, 320);
      expect(slider.divisions, (320 - 48) ~/ 8);
      pet.setSize(320);
      await tester.pumpAndSettle();
      expect(store.saves.last.size, 320);
      expect(find.text(ko.petSizeValue(320)), findsOneWidget);
      final fade = tester.widget<Slider>(find.byKey(const ValueKey('pet-fade')));
      expect(fade.min, 0);
      expect(fade.max, maxPetFade);
      expect(fade.divisions, 16);
      expect(find.text(ko.petFade), findsOneWidget);
      expect(find.text(ko.petFadeValue(0)), findsOneWidget);
      pet.setFade(0.33);
      await tester.pumpAndSettle();
      expect(store.saves.last.fade, 0.35);
      expect(find.text(ko.petFadeValue(35)), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    // #31: 최대 파일 크기를 고르는 UI는 없앴다. 안내 문구에 고정 상한 20MB만.
    testWidgets('최대 파일 크기 선택 UI가 없고, 안내는 최대 20MB', (tester) async {
      await pumpMenu(tester);
      expect(find.byKey(const ValueKey('pet-max-svg')), findsNothing);
      expect(find.byKey(const ValueKey('pet-seg-512')), findsNothing);
      // 안내(상한 포함)는 [SVG 가져오기…] 툴팁으로 (패널을 작게).
      expect(find.byTooltip(ko.petImportHint('20MB')), findsOneWidget);
      expect(find.text(ko.petImportHint('20MB')), findsNothing);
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
      for (final slot in ['working', 'waiting']) {
        expect(find.byKey(ValueKey('pet-slot-$slot')), findsOneWidget);
      }
      for (final slot in ['base', 'idle', 'done']) {
        expect(find.byKey(ValueKey('pet-slot-$slot')), findsNothing);
      }
      expect(find.byTooltip('waiting.svg'), findsOneWidget, reason: '파일 이름은 표시 아이콘 툴팁');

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
