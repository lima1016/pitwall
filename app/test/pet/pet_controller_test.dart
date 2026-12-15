// 펫 컨트롤: 세션 → 상태·말풍선, 말풍선 클릭, 가져오기·관리.
// 파일은 임시 폴더만 쓴다. 파일 선택 창은 가짜 함수로 바꿔 끼운다.

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/pet/pet_controller.dart';
import 'package:pitwall_app/pet/pet_file_picker.dart';
import 'package:pitwall_app/pet/pet_mood.dart';
import 'package:pitwall_app/pet/pet_settings.dart';

import 'fakes.dart';
import 'pet_fixtures.dart';

String svg(int r) => '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><circle cx="5" cy="5" r="$r"/></svg>';

void main() {
  test('x64 OPENFILENAMEW 구조체 크기는 152바이트', () {
    if (sizeOf<IntPtr>() == 8) expect(debugOpenFileNameSize, 152);
  });

  group('클래식 피트의 상태별 SVG', () {
    String file(PetSlot s) => File(builtinPetAssets[s]!).readAsStringSync();

    test('기본·작업 중·기다림 3장을 불러 상태마다 고른다. 쉼·끝남은 기본 그림', () async {
      final board = FakeBoard();
      final pet = PetController(board: board, store: PetSettingsStore(null), builtin: (s) async => file(s));
      addTearDown(() {
        pet.dispose();
        board.dispose();
      });
      await pet.ready;
      expect(pet.settings.builtin, BuiltinPet.pit);
      expect(pet.artFor(PetMood.idle), isNull);
      await pet.select('@classic');
      expect(pet.svgFor(PetMood.idle), file(PetSlot.base));
      expect(pet.svgFor(PetMood.working), file(PetSlot.working));
      expect(pet.svgFor(PetMood.waiting), file(PetSlot.waiting));
      expect(pet.svgFor(PetMood.done), file(PetSlot.base));
      expect(pet.artFor(PetMood.working)!.animated, isTrue);
      expect(pet.artFor(PetMood.idle)!.animated, isTrue);
      expect(pet.artFor(PetMood.waiting)!.animated, isTrue);
    });

    test('불러오기에 실패하면 그림 없음(null) = 한 장짜리 내장 펫으로 떨어진다', () async {
      final board = FakeBoard();
      final pet = PetController(
        board: board,
        store: PetSettingsStore(null),
        builtin: (s) async => s == PetSlot.base ? null : throw StateError('no asset'),
      );
      addTearDown(() {
        pet.dispose();
        board.dispose();
      });
      await pet.ready;
      await pet.select('@classic');
      for (final m in PetMood.values) {
        expect(pet.artFor(m), isNull, reason: '$m');
      }
    });

    test('펫을 끄면 내장 그림도 들고 있지 않는다', () async {
      final board = FakeBoard();
      final store = PetSettingsStore(null);
      final pet = PetController(board: board, store: store, builtin: (s) async => file(s));
      addTearDown(() {
        pet.dispose();
        board.dispose();
      });
      await pet.ready;
      await pet.select('@classic');
      expect(pet.artFor(PetMood.working), isNotNull);
      pet.setEnabled(false);
      await pet.loaded;
      expect(pet.artFor(PetMood.working), isNull);
    });
  });

  group('상태와 말풍선', () {
    late FakeBoard board;
    late PetController pet;

    setUp(() {
      board = FakeBoard();
      pet = PetController(board: board, store: PetSettingsStore(null));
    });
    tearDown(() {
      pet.dispose();
      board.dispose();
    });

    test('세션 없음 idle, 작업 working, 대기 waiting + 말풍선', () {
      expect(pet.mood, PetMood.idle);
      expect(pet.bubble, isNull);
      board.set([session('a', Status.working)]);
      expect(pet.mood, PetMood.working);
      board.set([session('a', Status.working), session('b', Status.needsPermission)]);
      expect(pet.mood, PetMood.waiting);
      expect(pet.bubble!.title, ko.petBubblePermission(1));
    });

    test('말풍선을 끄면 bubble이 없다 (상태는 그대로)', () {
      board.set([session('b', Status.needsInput)]);
      pet.setBubble(false);
      expect(pet.bubble, isNull);
      expect(pet.mood, PetMood.waiting);
    });

    test('말풍선 클릭은 첫 대기 세션 크게 보기만 연다. 권한 응답·중지·지우기 요청은 0건', () {
      board.set([
        session('a', Status.working),
        session('b', Status.needsPermission, tag: 'tag-b'),
        session('c', Status.needsInput),
      ]);
      pet.openFirstWaiting();
      expect(board.focusKey, 'tag-b');
      expect(board.writes, isEmpty);
    });

    test('대기가 없으면 말풍선 클릭은 아무것도 하지 않는다', () {
      board.set([session('a', Status.working)]);
      pet.openFirstWaiting();
      expect(board.focusKey, isNull);
    });
  });

  testWidgets('done은 4초 뒤 idle로 돌아간다 (타이머)', (tester) async {
    var now = DateTime(2026, 11, 30, 9);
    final board = FakeBoard();
    final pet = PetController(board: board, store: PetSettingsStore(null), now: () => now);
    addTearDown(() {
      pet.dispose();
      board.dispose();
    });
    board.set([session('a', Status.working)]);
    board.set([session('a', Status.ended)]);
    expect(pet.mood, PetMood.done);
    now = now.add(PetMoodTracker.doneFor);
    await tester.pump(PetMoodTracker.doneFor);
    expect(pet.mood, PetMood.idle);
  });

  test('켤 때 이미 끝나 있으면 done 없이 idle', () {
    final board = FakeBoard();
    final pet = PetController(board: board, store: PetSettingsStore(null));
    addTearDown(() {
      pet.dispose();
      board.dispose();
    });
    board.set([session('a', Status.working)]);
    pet.setEnabled(false);
    board.set([session('a', Status.ended)]);
    pet.setEnabled(true);
    expect(pet.mood, PetMood.idle);
  });

  group('가져오기·관리', () {
    late Directory tmp;
    late File settingsFile;
    late FakeBoard board;
    late PetSettingsStore store;
    late PetController pet;
    String? picked;
    Object? pickError;
    var picks = 0;

    File write(String name, Object content) {
      final f = File('${tmp.path}${Platform.pathSeparator}$name');
      content is String ? f.writeAsStringSync(content) : f.writeAsBytesSync(content as List<int>);
      return f;
    }

    PetController make() => PetController(
      board: board,
      store: store,
      pickFile: () async {
        picks++;
        if (pickError != null) throw pickError!;
        return picked;
      },
    );

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('pitwall-pet-ctl-');
      settingsFile = File('${tmp.path}${Platform.pathSeparator}app_settings.json');
      settingsFile.writeAsStringSync(jsonEncode({'theme': 'dark'}));
      store = PetSettingsStore(settingsFile);
      board = FakeBoard();
      picked = null;
      pickError = null;
      picks = 0;
      pet = make();
    });
    tearDown(() async {
      await pet.saved;
      pet.dispose();
      board.dispose();
      tmp.deleteSync(recursive: true);
    });

    test('SVG 가져오기: 새 펫을 만들고 고르며, 다시 켜도 유지된다', () async {
      picked = write('Cat.svg', svg(4)).path;
      await pet.importNew();
      expect(pet.error, isNull);
      final entry = pet.settings.pets.single;
      expect(entry.name, 'Cat');
      expect(pet.settings.selected, entry.id);
      expect(pet.svgFor(PetMood.working), svg(4));
      await pet.saved;
      final again = make();
      addTearDown(again.dispose);
      await again.ready;
      expect(again.settings.selected, entry.id);
      expect(again.svgFor(PetMood.idle), svg(4));
      expect(jsonDecode(settingsFile.readAsStringSync())['theme'], 'dark');
    });

    test('시작할 때 예전 칸 파일(쉬는 중·완료)을 지운다', () async {
      picked = write('Cat.svg', svg(4)).path;
      await pet.importNew();
      await pet.saved;
      final dir = '${pet.library!.root.path}${Platform.pathSeparator}${pet.settings.pets.single.id}';
      final idle = File('$dir${Platform.pathSeparator}idle.svg')..writeAsStringSync(svg(2));
      final done = File('$dir${Platform.pathSeparator}done.svg')..writeAsStringSync(svg(2));
      final again = make();
      addTearDown(again.dispose);
      await again.ready;
      expect(idle.existsSync(), isFalse);
      expect(done.existsSync(), isFalse);
      expect(again.svgFor(PetMood.done), svg(4));
    });

    test('펫을 꺼 두면 그림을 메모리에 들고 있지 않고, 켜면 다시 불러온다', () async {
      picked = write('Cat.svg', svg(4)).path;
      await pet.importNew();
      expect(pet.svgFor(PetMood.idle), svg(4));
      pet.setEnabled(false);
      expect(pet.artFor(PetMood.idle), isNull);
      await pet.saved;

      final again = make();
      addTearDown(again.dispose);
      await again.ready;
      expect(again.settings.enabled, isFalse);
      expect(again.artFor(PetMood.idle), isNull, reason: '꺼진 채 시작하면 파일을 읽지 않는다');
      again.setEnabled(true);
      await again.loaded;
      expect(again.svgFor(PetMood.idle), svg(4));
      // 켜기도 설정 파일에 쓴다. 다 쓰기 전에 임시 폴더를 지우면 Windows가 거절한다.
      await again.saved;
    });

    test('CSS 애니메이션이 있는 SVG는 불러올 때 한 번 층으로 나눠 둔다, 없으면 층 없음', () async {
      picked = write('Garden.svg', animatedPetSvg).path;
      await pet.importNew();
      expect(pet.error, isNull);
      final art = pet.artFor(PetMood.idle)!;
      expect(art.animated, isTrue);
      expect(art.layers.length, 7);
      expect(art.svg, animatedPetSvg);
      expect(pet.svgFor(PetMood.idle), animatedPetSvg);

      picked = write('Plain.svg', svg(4)).path;
      await pet.importNew();
      expect(pet.artFor(PetMood.idle)!.animated, isFalse);
    });

    test('취소하면 아무것도 바뀌지 않고, 창을 못 열면 오류 한 줄', () async {
      await pet.importNew();
      expect(picks, 1);
      expect(pet.settings.pets, isEmpty);
      expect(pet.error, isNull);
      pickError = StateError('x');
      await pet.importNew();
      expect(pet.error, ko.petErrPicker);
    });

    // #31: 상한은 20MB 고정. 넘으면 가져오지 않고 "최대 20MB"를 알린다.
    test('20MB를 넘는 SVG·깨진 SVG는 오류를 보이고 펫을 만들지 않는다', () async {
      picked = write('big.svg', utf8.encode(svg(4).replaceFirst('<circle', '${' ' * (20 * 1024 * 1024)}<circle'))).path;
      await pet.importNew();
      expect(pet.error, ko.petErrTooLarge('20MB'));
      expect(pet.settings.pets, isEmpty);
      picked = write('broken.svg', '<svg><g').path;
      await pet.importNew();
      expect(pet.error, ko.petErrBroken);
      expect(pet.settings.pets, isEmpty);
      expect(pet.busy, isFalse);
    });

    test('상태별 그림: 있으면 그 상태에 쓰고, 지우면 기본 그림', () async {
      picked = write('a.svg', svg(4)).path;
      await pet.importNew();
      final id = pet.settings.selected!;
      picked = write('w.svg', svg(2)).path;
      await pet.importSlot(id, PetSlot.waiting);
      expect(pet.settings.pets.single.slots, {PetSlot.base, PetSlot.waiting});
      expect(pet.svgFor(PetMood.waiting), svg(2));
      expect(pet.svgFor(PetMood.working), svg(4));
      await pet.clearSlot(id, PetSlot.waiting);
      expect(pet.svgFor(PetMood.waiting), svg(4));
      await pet.clearSlot(id, PetSlot.base);
      expect(pet.settings.pets.single.slots, {PetSlot.base}, reason: '기본 칸은 지우지 않는다');
    });

    test('이름 바꾸기 (빈 이름 거절), 삭제하면 폴더를 지우고 내장 펫으로', () async {
      picked = write('a.svg', svg(4)).path;
      await pet.importNew();
      final id = pet.settings.selected!;
      expect(pet.rename(id, '   '), isFalse);
      expect(pet.rename(id, '  새 이름 '), isTrue);
      expect(pet.settings.pets.single.name, '새 이름');
      final dir = Directory('${store.petsRoot!.path}${Platform.pathSeparator}$id');
      expect(dir.existsSync(), isTrue);
      await pet.delete(id);
      expect(dir.existsSync(), isFalse);
      expect(pet.settings.pets, isEmpty);
      expect(pet.settings.selected, isNull);
      expect(pet.svgFor(PetMood.idle), isNull);
    });

    test('저장된 파일이 바깥에서 깨졌으면 조용히 내장 펫', () async {
      picked = write('a.svg', svg(4)).path;
      await pet.importNew();
      final id = pet.settings.selected!;
      await pet.saved;
      File('${store.petsRoot!.path}${Platform.pathSeparator}$id${Platform.pathSeparator}base.svg')
          .writeAsStringSync('<svg><oops');
      final again = make();
      addTearDown(again.dispose);
      await again.ready;
      expect(again.settings.selected, id);
      expect(again.svgFor(PetMood.idle), isNull);
      expect(again.error, isNull);
    });

    test('APPDATA를 모르면 가져오기를 막는다', () async {
      final none = PetController(board: board, store: PetSettingsStore(null), pickFile: () async => 'x');
      addTearDown(none.dispose);
      expect(none.canImport, isFalse);
      await none.importNew();
      expect(none.settings.pets, isEmpty);
    });

    test('#31: 예전 기본 상한(5MB)보다 큰 SVG도 20MB 이하면 가져온다', () async {
      final big = utf8.encode(svg(4).replaceFirst('<circle', '${' ' * (6 * 1024 * 1024)}<circle'));
      picked = write('big.svg', big).path;
      await pet.importNew();
      expect(pet.error, isNull);
      expect(pet.svgFor(PetMood.idle), isNotNull);
    });

    test('#31: 예전 설정의 max_svg_kb(512)는 무시하고, 저장하면 빠진다. 다른 필드는 그대로', () async {
      settingsFile.writeAsStringSync(jsonEncode({
        'theme': 'light',
        'language': 'en',
        'server_exe': r'C:\tools\pitwall.exe',
        'future': {'x': 1},
        'pet': {'enabled': false, 'size': 96, 'max_svg_kb': 512},
      }));
      final old = make();
      addTearDown(old.dispose);
      await old.ready;
      expect(old.settings.enabled, isFalse);
      expect(old.settings.size, 96);
      // 예전 상한 512KB보다 큰 파일도 받는다.
      picked = write('mid.svg', utf8.encode(svg(4).replaceFirst('<circle', '${' ' * (1024 * 1024)}<circle'))).path;
      await old.importNew();
      expect(old.error, isNull);
      await old.saved;
      final json = jsonDecode(settingsFile.readAsStringSync()) as Map;
      expect((json['pet'] as Map).containsKey('max_svg_kb'), isFalse);
      expect((json['pet'] as Map)['size'], 96);
      expect((json['pet'] as Map)['enabled'], isFalse);
      expect(json['theme'], 'light');
      expect(json['language'], 'en');
      expect(json['server_exe'], r'C:\tools\pitwall.exe');
      expect(json['future'], {'x': 1});
    });

    test('크기·자리·흐리게·켜기 설정은 저장된다', () async {
      pet.setSize(999);
      expect(pet.settings.size, 320);
      pet.setSize(200);
      pet.setPlace(0.2, 0.7);
      pet.setFade(0.5);
      pet.setEnabled(false);
      expect(pet.settings.size, 200);
      await pet.saved;
      final back = store.load();
      expect(back.size, 200);
      expect((back.x, back.y, back.fade), (0.2, 0.7, 0.5));
      expect(back.enabled, isFalse);
    });
  });
}
