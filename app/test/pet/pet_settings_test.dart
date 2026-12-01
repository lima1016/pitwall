// 펫 설정 저장/불러오기 (DESIGN.md 8.1 "펫 (앱)" 저장). app_settings.json의 다른 필드를 지우지 않는다.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/pet/pet_settings.dart';
import 'package:pitwall_app/pet/pet_svg.dart';
import 'package:pitwall_app/settings/app_settings.dart';

void main() {
  late Directory tmp;
  late File file;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('pitwall-pet-settings-');
    file = File('${tmp.path}${Platform.pathSeparator}app_settings.json');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Map<String, Object?> readJson() => jsonDecode(file.readAsStringSync()) as Map<String, Object?>;

  group('PetSettings.fromJson', () {
    test('자유 위치: position "free"와 free.x·y(0~1로 맞춤), 깨졌으면 0. 저장하고 다시 읽으면 같다', () {
      final s = PetSettings.fromJson({
        'position': 'free',
        'free': {'x': 0.25, 'y': 3},
      });
      expect(s.position, PetPosition.free);
      expect(s.freeX, 0.25);
      expect(s.freeY, 1);
      final broken = PetSettings.fromJson({
        'position': 'free',
        'free': {'x': 'a', 'y': double.nan},
      });
      expect((broken.freeX, broken.freeY), (0, 0));
      expect(PetSettings.fromJson({'free': 3}).freeX, 0);
      final back = PetSettings.fromJson(s.toJson());
      expect((back.position, back.freeX, back.freeY), (PetPosition.free, 0.25, 1.0));
    });

    test('없거나 객체가 아니면 기본값 (켜짐, 사이드바, 64, 말풍선 켬, 내장 펫)', () {
      for (final v in [null, 'x', 3, <Object?>[]]) {
        final s = PetSettings.fromJson(v);
        expect(s.enabled, isTrue);
        expect(s.position, PetPosition.sidebar);
        expect(s.size, 64);
        expect(s.bubble, isTrue);
        expect(s.selected, isNull);
        expect(s.pets, isEmpty);
      }
    });

    test('깨진 값은 그 값만 기본값', () {
      final s = PetSettings.fromJson({
        'enabled': 'yes',
        'position': 'middle',
        'size': 'big',
        'bubble': false,
        'selected': 7,
      });
      expect(s.enabled, isTrue);
      expect(s.position, PetPosition.sidebar);
      expect(s.size, 64);
      expect(s.bubble, isFalse);
      expect(s.selected, isNull);
    });

    test('크기는 48~320, 8 단위로 맞춘다', () {
      expect(minPetSize, 48);
      expect(maxPetSize, 320);
      expect(PetSettings.fromJson({'size': 10}).size, 48);
      expect(PetSettings.fromJson({'size': 999}).size, 320);
      expect(PetSettings.fromJson({'size': 321}).size, 320);
      expect(PetSettings.fromJson({'size': 200}).size, 200);
      expect(PetSettings.fromJson({'size': 70}).size, 72);
      expect(PetSettings.fromJson({'size': 96.0}).size, 96);
      expect(PetSettings.fromJson({'size': double.infinity}).size, 64);
      expect(PetSettings.fromJson({'size': '200'}).size, 64);
      expect(clampPetSize(51), 48);
      expect(const PetSettings().copyWith(size: 5000).size, 320);
      expect(PetSettings.fromJson(const PetSettings(size: 320).toJson()).size, 320);
    });

    test('형식이 아닌 id(경로 탈출 등)와 중복 id는 버리고, 없는 펫을 고른 상태면 내장 펫', () {
      final s = PetSettings.fromJson({
        'selected': 'gone',
        'pets': [
          {'id': 'abc123', 'name': '고양이', 'slots': ['base', 'waiting', 'nope']},
          {'id': '../evil', 'name': 'x', 'slots': ['base']},
          {'id': 'ABC', 'name': 'x', 'slots': ['base']},
          {'id': 'abc123', 'name': 'dup', 'slots': ['base']},
          {'id': 'a' * 33, 'name': 'x', 'slots': ['base']},
          {'id': 'nobase', 'name': 'x', 'slots': ['idle']},
          'junk',
        ],
      });
      expect(s.pets.map((p) => p.id), ['abc123']);
      expect(s.pets.single.slots, {PetSlot.base, PetSlot.waiting});
      expect(s.selected, isNull);
      expect(isValidPetId('abc123'), isTrue);
      expect(isValidPetId('..'), isFalse);
      expect(isValidPetId(r'a\b'), isFalse);
      expect(isValidPetId(''), isFalse);
    });

    // #31: 사용자가 고르는 상한(max_svg_kb)은 없앴다. 상한은 20MB 고정.
    test('SVG 크기 상한은 20MB 고정. 예전 max_svg_kb는 읽을 때 무시하고 쓰지 않는다', () {
      expect(petSvgHardLimitBytes, 20 * 1024 * 1024);
      for (final old in [512, 2048, 40960, 'big', null]) {
        final s = PetSettings.fromJson({'max_svg_kb': old, 'size': 96, 'bubble': false});
        expect(s.size, 96, reason: '다른 필드는 그대로 ($old)');
        expect(s.bubble, isFalse);
        expect(s.toJson().containsKey('max_svg_kb'), isFalse);
      }
      expect(const PetSettings().toJson().containsKey('max_svg_kb'), isFalse);
    });

    test('이름이 없거나 비면 기본 이름, 너무 길면 자른다', () {
      final s = PetSettings.fromJson({
        'pets': [
          {'id': 'a1', 'slots': ['base']},
          {'id': 'a2', 'name': 'x' * 100, 'slots': ['base']},
        ],
      });
      expect(s.pets[0].name, '펫');
      expect(s.pets[1].name.length, maxPetNameLength);
    });
  });

  group('PetSettingsStore', () {
    test('파일이 없거나 깨졌으면 기본값', () {
      final store = PetSettingsStore(file);
      expect(store.load().enabled, isTrue);
      file.writeAsStringSync('{not json');
      expect(store.load().size, 64);
      expect(PetSettingsStore(null).load().position, PetPosition.sidebar);
    });

    test('저장하면 pet만 바꾸고 theme·server_exe·모르는 필드는 그대로 둔다', () async {
      file.writeAsStringSync(
        jsonEncode({'theme': 'light', 'server_exe': r'C:\tools\pitwall.exe', 'future': {'x': 1}}),
      );
      final store = PetSettingsStore(file);
      const settings = PetSettings(
        enabled: false,
        position: PetPosition.corner,
        size: 96,
        bubble: false,
        selected: 'abc',
        pets: [
          PetEntry(id: 'abc', name: '고양이', slots: {PetSlot.base, PetSlot.done}),
        ],
      );
      await store.save(settings);

      final json = readJson();
      expect(json['theme'], 'light');
      expect(json['server_exe'], r'C:\tools\pitwall.exe');
      expect(json['future'], {'x': 1});
      expect(json.keys.toSet(), {'theme', 'server_exe', 'future', 'pet'});
      expect(file.readAsStringSync().toLowerCase().contains('token'), isFalse);

      final back = store.load();
      expect(back.enabled, isFalse);
      expect(back.position, PetPosition.corner);
      expect(back.size, 96);
      expect(back.bubble, isFalse);
      expect((json['pet'] as Map).containsKey('max_svg_kb'), isFalse);
      expect(back.selected, 'abc');
      expect(back.pets.single.name, '고양이');
      expect(back.pets.single.slots, {PetSlot.base, PetSlot.done});

      // 테마 저장도 pet을 지우지 않는다(같은 파일의 모르는 필드 보존 규칙).
      await SettingsStore(file).saveTheme(ThemeChoice.dark);
      expect(readJson()['theme'], 'dark');
      expect(store.load().size, 96);
    });

    test('BOM이 붙은 파일도 읽는다', () async {
      file.writeAsStringSync('\uFEFF${jsonEncode({'pet': {'size': 80}})}');
      expect(PetSettingsStore(file).load().size, 80);
    });

    test('펫 폴더는 설정 파일 옆 pets', () {
      expect(PetSettingsStore(file).petsRoot!.path, '${tmp.path}${Platform.pathSeparator}pets');
      expect(PetSettingsStore(null).petsRoot, isNull);
    });
  });
}
