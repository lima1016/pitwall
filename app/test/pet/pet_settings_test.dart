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

    test('SVG 최대 크기: 기본 5MB, 고를 수 있는 값만 받고 나머지는 기본값', () {
      expect(petSvgLimitChoicesKb, [512, 2048, 5120, 10240, 20480]);
      expect(defaultPetSvgKb, 5120);
      expect(const PetSettings().maxSvgKb, 5120);
      expect(PetSettings.fromJson({}).maxSvgKb, 5120);
      for (final kb in petSvgLimitChoicesKb) {
        expect(PetSettings.fromJson({'max_svg_kb': kb}).maxSvgKb, kb);
      }
      expect(PetSettings.fromJson({'max_svg_kb': 2048.0}).maxSvgKb, 2048);
      for (final bad in [0, -1, 1000, 512.5, 999999, 'big', null, true, double.nan]) {
        expect(PetSettings.fromJson({'max_svg_kb': bad}).maxSvgKb, defaultPetSvgKb, reason: '$bad');
      }
    });

    test('SVG 최대 크기는 절대 상한(20MB)을 넘지 않는다', () {
      expect(petSvgHardLimitBytes, 20 * 1024 * 1024);
      // 설정 파일을 손으로 고쳐도 상한을 넘는 값은 기본값.
      expect(PetSettings.fromJson({'max_svg_kb': 40960}).maxSvgKb, defaultPetSvgKb);
      // 코드에서 직접 만들어도 바이트 상한은 절대 상한으로 자른다.
      expect(const PetSettings(maxSvgKb: 1 << 30).maxSvgBytes, petSvgHardLimitBytes);
      expect(const PetSettings(maxSvgKb: 512).maxSvgBytes, 512 * 1024);
      // copyWith는 고를 수 있는 값만 받는다.
      expect(const PetSettings().copyWith(maxSvgKb: 2048).maxSvgKb, 2048);
      expect(const PetSettings(maxSvgKb: 2048).copyWith(maxSvgKb: 3000).maxSvgKb, 2048);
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
        maxSvgKb: 10240,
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
      expect(back.maxSvgKb, 10240);
      expect((json['pet'] as Map)['max_svg_kb'], 10240);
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
