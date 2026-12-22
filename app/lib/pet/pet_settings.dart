// 펫 설정. `app_settings.json`의 `pet` 객체 하나.
// 다른 필드(theme, server_exe, 모르는 필드)는 그대로 둔다. 토큰·포트 같은 값은 넣지 않는다.

import 'dart:io';

import 'package:flutter/foundation.dart';

import '../i18n/strings.dart';
import '../settings/app_settings.dart';

/// 가져온 펫의 영숫자 id와 겹치지 않는다. 기본 선택(null, 예전 피트)은 몽이로 이어진다.
enum BuiltinPet {
  mong('@mong'),
  somi('@somi');

  const BuiltinPet(this.id);
  final String? id;

  static BuiltinPet? find(String? id) {
    if (id == null) return mong;
    for (final pet in values) {
      if (pet.id == id) return pet;
    }
    return null;
  }
}

/// 펫 그림 칸. `base`는 필수(쉬는 중·완료도 이 그림), 나머지는 상태별 선택.
/// 예전 칸 `idle`·`done`은 읽을 때 버리고 파일은 시작할 때 지운다([retiredPetSlotFiles]).
enum PetSlot {
  base('base'),
  working('working'),
  waiting('waiting');

  const PetSlot(this.wire);
  final String wire;

  String get fileName => '$wire.svg';

  static PetSlot? parse(Object? v) {
    for (final s in values) {
      if (s.wire == v) return s;
    }
    return null;
  }
}

/// 없앤 칸의 파일 이름 (2026-12-07).
const retiredPetSlotFiles = ['idle.svg', 'done.svg'];

const minPetSize = 48;
/// 설정 값의 상한. 보이는 크기는 창 크기에 따라 더 작을 수 있다(`petDisplaySize`).
const maxPetSize = 320;
const defaultPetSize = 64;
const maxPetNameLength = 40;

// SVG 크기 상한은 20MB 고정(`petSvgHardLimitBytes`, #31). 예전 버전이 쓴 `max_svg_kb`는 읽을 때 무시하고
// 다음 저장 때 `pet` 객체에서 빠진다.

final _idPattern = RegExp(r'^[a-z0-9]{1,32}$');

/// 앱이 만든 id 형식. 이 형식이 아니면 경로로 쓰지 않는다.
bool isValidPetId(String id) => _idPattern.hasMatch(id);

/// 48~320, 8 단위.
int clampPetSize(num v) {
  final snapped = ((v / 8).round() * 8).clamp(minPetSize, maxPetSize);
  return snapped.toInt();
}

/// 이름 정리: 앞뒤 공백 제거, 줄바꿈 없음, 40자. 비면 기본 이름.
String cleanPetName(String? name) {
  final t = (name ?? '').replaceAll(RegExp(r'[\r\n\t]+'), ' ').trim();
  if (t.isEmpty) return L.petTitle;
  return t.length > maxPetNameLength ? t.substring(0, maxPetNameLength) : t;
}

@immutable
class PetEntry {
  const PetEntry({required this.id, required this.name, required this.slots});
  final String id;
  final String name;
  final Set<PetSlot> slots;

  PetEntry copyWith({String? name, Set<PetSlot>? slots}) =>
      PetEntry(id: id, name: name ?? this.name, slots: slots ?? this.slots);

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'slots': [for (final s in PetSlot.values) if (slots.contains(s)) s.wire],
  };

  static PetEntry? fromJson(Object? v) {
    if (v is! Map) return null;
    final id = v['id'];
    if (id is! String || !isValidPetId(id)) return null;
    final rawSlots = v['slots'];
    final slots = <PetSlot>{
      if (rawSlots is List)
        for (final s in rawSlots) ?PetSlot.parse(s),
    };
    if (!slots.contains(PetSlot.base)) return null;
    final name = v['name'];
    return PetEntry(id: id, name: cleanPetName(name is String ? name : null), slots: Set.unmodifiable(slots));
  }
}

@immutable
class PetSettings {
  const PetSettings({
    this.enabled = true,
    this.size = defaultPetSize,
    this.bubble = true,
    this.mongChristmas,
    this.selected,
    this.pets = const [],
    this.x = defaultPetX,
    this.y = defaultPetY,
    this.fade = 0,
  });

  final bool enabled;
  final int size;
  final bool bubble;

  /// null이면 기간에 맞춰 입고 벗는다. 펫 선택과는 따로 보관한다.
  final bool? mongChristmas;

  /// 고른 펫 id. null이면 기본 펫(몽이).
  final String? selected;
  BuiltinPet? get builtin => BuiltinPet.find(selected);
  final List<PetEntry> pets;

  /// 펫 자리. 펫이 움직일 수 있는 범위(오버레이에서 펫 크기와 양쪽 여백을 뺀
  /// 폭·높이)에서의 비율 0~1. x는 왼쪽에서, y는 아래에서 잰다. 비율이라 창 크기가 바뀌어도 창 안에 있다.
  final double x;
  final double y;

  /// 펫 그림을 흐리게 하는 정도 0~[maxPetFade] (0 = 원래대로). 말풍선은 흐리게 하지 않는다.
  final double fade;

  PetEntry? get selectedEntry {
    for (final p in pets) {
      if (p.id == selected) return p;
    }
    return null;
  }

  PetSettings copyWith({
    bool? enabled,
    int? size,
    bool? bubble,
    bool? Function()? mongChristmas,
    String? Function()? selected,
    List<PetEntry>? pets,
    double? x,
    double? y,
    double? fade,
  }) => PetSettings(
    enabled: enabled ?? this.enabled,
    size: size == null ? this.size : clampPetSize(size),
    bubble: bubble ?? this.bubble,
    mongChristmas: mongChristmas == null ? this.mongChristmas : mongChristmas(),
    selected: selected == null ? this.selected : selected(),
    pets: pets ?? this.pets,
    x: x == null ? this.x : clampPetFraction(x),
    y: y == null ? this.y : clampPetFraction(y),
    fade: fade == null ? this.fade : clampPetFade(fade),
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'place': {'x': x, 'y': y},
    'fade': fade,
    'size': size,
    'bubble': bubble,
    if (mongChristmas != null) 'mongChristmas': mongChristmas,
    'selected': selected,
    'pets': [for (final p in pets) p.toJson()],
  };

  /// 깨진 값은 그 값만 기본값. 형식이 아닌 id·중복 id·base 없는 펫은 버린다.
  /// 자리: `place`가 있으면 그 값, 없고 #87 버전의 `free`가 있으면 그 값. 둘 다 없으면 예전 `position`을
  /// 옮겨 읽는다(`corner` = 오른쪽 아래, `sidebar`·없음 = 기본 자리). 다음 저장 때 `position`·`free`는 빠진다.
  static PetSettings fromJson(Object? v) {
    if (v is! Map) return const PetSettings();
    final pets = <PetEntry>[];
    final seen = <String>{};
    final raw = v['pets'];
    if (raw is List) {
      for (final item in raw) {
        final e = PetEntry.fromJson(item);
        if (e != null && seen.add(e.id)) pets.add(e);
      }
    }
    final enabled = v['enabled'];
    final bubble = v['bubble'];
    final christmas = v['mongChristmas'];
    final size = v['size'];
    final sel = v['selected'] == '@nori' ? BuiltinPet.mong.id : v['selected'];
    final fade = v['fade'];
    // #87 버전은 끌어 놓은 자리를 `free`에 저장했다. `place`가 없으면 그 값을 쓴다.
    final place = v['place'] is Map ? v['place'] : (v['free'] is Map ? v['free'] : null);
    double fraction(Object? n, double fallback) => n is num && n.isFinite ? clampPetFraction(n.toDouble()) : fallback;
    final x = place is Map ? fraction(place['x'], defaultPetX) : (v['position'] == 'corner' ? 1.0 : defaultPetX);
    final y = place is Map ? fraction(place['y'], defaultPetY) : defaultPetY;
    return PetSettings(
      enabled: enabled is bool ? enabled : true,
      size: size is num && size.isFinite ? clampPetSize(size) : defaultPetSize,
      bubble: bubble is bool ? bubble : true,
      mongChristmas: christmas is bool ? christmas : null,
      selected: sel is String && (seen.contains(sel) || BuiltinPet.find(sel) != null) ? sel : null,
      pets: List.unmodifiable(pets),
      x: x,
      y: y,
      fade: fade is num && fade.isFinite ? clampPetFade(fade.toDouble()) : 0,
    );
  }
}

/// 기본 자리: 오른쪽 아래 구석. 왼쪽 아래는 사이드바 아래쪽 줄(연결 상태·펫 버튼)을 가린다.
const defaultPetX = 1.0;
const defaultPetY = 0.0;

/// 흐리게 상한. 더 흐리면 펫이 안 보여 켠 이유가 없다.
const maxPetFade = 0.8;

/// 흐리게는 0~[maxPetFade], 5% 단위.
double clampPetFade(double v) => v.isNaN ? 0 : ((v * 20).round() / 20).clamp(0.0, maxPetFade).toDouble();

/// 자유 위치 비율은 0~1.
double clampPetFraction(double v) => v.isNaN ? 0 : v.clamp(0.0, 1.0).toDouble();

/// `app_settings.json` 안의 `pet`만 읽고 쓴다. 읽기·쓰기는 [SettingsStore]를 거쳐
/// 다른 설정 저장과 같은 차례를 탄다(따로 쓰면 서로의 값을 지운다).
class PetSettingsStore {
  /// 앱에서는 [PetSettingsStore.shared]로 앱 설정과 같은 [SettingsStore]를 쓴다.
  PetSettingsStore(File? file) : this.shared(SettingsStore(file));
  PetSettingsStore.shared(this._settings);

  final SettingsStore _settings;
  File? get file => _settings.file;

  /// 가져온 펫 파일 폴더: 설정 파일 옆 `pets` (`%APPDATA%\pitwall\pets`).
  Directory? get petsRoot {
    final f = file;
    return f == null ? null : Directory('${f.parent.path}${Platform.pathSeparator}pets');
  }

  PetSettings load() => PetSettings.fromJson(_settings.loadPet());

  /// `pet`만 바꾸고 나머지 필드는 그대로. 실패는 조용히 넘긴다(다음 실행에 이전 값).
  Future<void> save(PetSettings s) => _settings.savePet(s.toJson());
}
