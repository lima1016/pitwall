// 펫 설정 (DESIGN.md 8.1 "펫 (앱)" 저장). `app_settings.json`의 `pet` 객체 하나.
// 다른 필드(theme, server_exe, 모르는 필드)는 그대로 둔다. 토큰·포트 같은 값은 넣지 않는다.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../i18n/strings.dart';

enum PetPosition {
  sidebar('sidebar'),
  corner('corner'),

  /// 사용자가 끌어다 놓은 자리 ([PetSettings.freeX]·[PetSettings.freeY]).
  free('free');

  const PetPosition(this.wire);
  final String wire;
}

/// 펫 그림 칸. `base`는 필수, 나머지는 상태별 선택.
enum PetSlot {
  base('base'),
  idle('idle'),
  working('working'),
  waiting('waiting'),
  done('done');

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

const minPetSize = 48;
/// 설정 값의 상한. 보이는 크기는 위치·창 크기에 따라 더 작을 수 있다(`petDisplaySize`).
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
    this.position = PetPosition.sidebar,
    this.size = defaultPetSize,
    this.bubble = true,
    this.selected,
    this.pets = const [],
    this.freeX = 0,
    this.freeY = 0,
  });

  final bool enabled;
  final PetPosition position;

  /// [PetPosition.free]일 때 펫 자리. 펫이 움직일 수 있는 범위(펫 크기와 가장자리 여백을 뺀 폭·높이)에서의
  /// 비율 0~1. x는 왼쪽에서, y는 아래에서 잰다. 비율이라 창 크기가 바뀌어도 창 밖으로 나가지 않는다.
  final double freeX;
  final double freeY;
  final int size;
  final bool bubble;

  /// 고른 펫 id. null이면 내장 펫.
  final String? selected;
  final List<PetEntry> pets;

  PetEntry? get selectedEntry {
    for (final p in pets) {
      if (p.id == selected) return p;
    }
    return null;
  }

  PetSettings copyWith({
    bool? enabled,
    PetPosition? position,
    int? size,
    bool? bubble,
    String? Function()? selected,
    List<PetEntry>? pets,
    double? freeX,
    double? freeY,
  }) => PetSettings(
    enabled: enabled ?? this.enabled,
    position: position ?? this.position,
    size: size == null ? this.size : clampPetSize(size),
    bubble: bubble ?? this.bubble,
    selected: selected == null ? this.selected : selected(),
    pets: pets ?? this.pets,
    freeX: freeX == null ? this.freeX : clampPetFraction(freeX),
    freeY: freeY == null ? this.freeY : clampPetFraction(freeY),
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'position': position.wire,
    'free': {'x': freeX, 'y': freeY},
    'size': size,
    'bubble': bubble,
    'selected': selected,
    'pets': [for (final p in pets) p.toJson()],
  };

  /// 깨진 값은 그 값만 기본값. 형식이 아닌 id·중복 id·base 없는 펫은 버린다.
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
    final size = v['size'];
    final sel = v['selected'];
    var position = PetPosition.sidebar;
    for (final p in PetPosition.values) {
      if (p.wire == v['position']) position = p;
    }
    final free = v['free'];
    double fraction(Object? n) => n is num && n.isFinite ? clampPetFraction(n.toDouble()) : 0;
    final freeX = free is Map ? fraction(free['x']) : 0.0;
    final freeY = free is Map ? fraction(free['y']) : 0.0;
    return PetSettings(
      enabled: enabled is bool ? enabled : true,
      position: position,
      size: size is num && size.isFinite ? clampPetSize(size) : defaultPetSize,
      bubble: bubble is bool ? bubble : true,
      selected: sel is String && seen.contains(sel) ? sel : null,
      pets: List.unmodifiable(pets),
      freeX: freeX,
      freeY: freeY,
    );
  }
}

/// 자유 위치 비율은 0~1.
double clampPetFraction(double v) => v.isNaN ? 0 : v.clamp(0.0, 1.0).toDouble();

/// `app_settings.json` 안의 `pet`만 읽고 쓴다. 파일 위치는 `SettingsStore`와 같다.
class PetSettingsStore {
  PetSettingsStore(this.file);
  final File? file;

  /// 가져온 펫 파일 폴더: 설정 파일 옆 `pets` (`%APPDATA%\pitwall\pets`).
  Directory? get petsRoot {
    final f = file;
    return f == null ? null : Directory('${f.parent.path}${Platform.pathSeparator}pets');
  }

  Map<String, Object?>? _read() {
    final f = file;
    if (f == null) return null;
    try {
      if (!f.existsSync()) return null;
      var text = f.readAsStringSync();
      if (text.startsWith('﻿')) text = text.substring(1);
      final json = jsonDecode(text);
      return json is Map ? json.cast<String, Object?>() : null;
    } on Object {
      return null;
    }
  }

  PetSettings load() => PetSettings.fromJson(_read()?['pet']);

  /// `pet`만 바꾸고 나머지 필드는 그대로. 임시 파일에 쓴 뒤 바꿔 넣는다. 실패는 조용히 넘긴다.
  Future<void> save(PetSettings s) async {
    final f = file;
    if (f == null) return;
    final json = {...?_read(), 'pet': s.toJson()};
    try {
      await f.parent.create(recursive: true);
      final tmp = File('${f.path}.pet.tmp');
      await tmp.writeAsString(const JsonEncoder.withIndent('  ').convert(json), flush: true);
      await tmp.rename(f.path);
    } on FileSystemException {
      // 저장 실패는 조용히 넘어간다 (다음 실행에 이전 값).
    }
  }
}
