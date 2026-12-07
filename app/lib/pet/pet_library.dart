// 가져온 펫 파일. `%APPDATA%\pitwall\pets\<id>\<slot>.svg`.
// 검사를 통과한 정리된 내용만 복사한다. 원본 경로는 기억하지 않는다.
// id는 앱이 만든 형식(`isValidPetId`)만 경로로 쓴다.

import 'dart:io';
import 'dart:math';

import 'pet_settings.dart';
import 'pet_svg.dart';

/// 시각 + 난수, 소문자 영숫자 32자 이하.
String defaultPetId() {
  final t = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
  final r = Random.secure().nextInt(1 << 30).toRadixString(36);
  return '$t$r';
}

/// 파일 이름(확장자 뺀)에서 펫 이름.
String petNameFromPath(String path) {
  final base = path.split(RegExp(r'[\\/]')).last;
  final dot = base.lastIndexOf('.');
  return cleanPetName(dot > 0 ? base.substring(0, dot) : (dot == 0 ? '' : base));
}

class PetLibrary {
  PetLibrary(this.root, {String Function()? newId}) : _newId = newId ?? defaultPetId;

  final Directory root;
  final String Function() _newId;

  String _sep() => Platform.pathSeparator;

  Directory _dir(String id) {
    if (!isValidPetId(id)) throw ArgumentError.value(id, 'id', 'invalid pet id');
    return Directory('${root.path}${_sep()}$id');
  }

  File _file(String id, PetSlot slot) => File('${_dir(id).path}${_sep()}${slot.fileName}');

  static Future<String> _readChecked(File src, int maxBytes) async {
    final limit = effectivePetSvgLimit(maxBytes);
    final List<int> bytes;
    try {
      // 크기를 먼저 보고 큰 파일은 읽지 않는다.
      if (await src.length() > limit) throw PetSvgException(PetSvgProblem.tooLarge, limitBytes: limit);
      bytes = await src.readAsBytes();
    } on FileSystemException {
      throw const PetSvgException(PetSvgProblem.unreadable);
    }
    return checkPetSvg(bytes, maxBytes: limit);
  }

  Future<void> _write(File f, String text) async {
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(text, flush: true);
    await tmp.rename(f.path);
  }

  /// [src]를 기본 그림으로 하는 새 펫. 검사 실패면 [PetSvgException], 아무것도 만들지 않는다.
  /// 상한은 20MB 고정(#31). [maxBytes]는 테스트가 작은 값으로 바꿔 끼울 때만 쓴다(20MB를 넘을 수 없다).
  Future<PetEntry> importNew(File src, {int maxBytes = petSvgHardLimitBytes}) async {
    final text = await _readChecked(src, maxBytes);
    var id = _newId();
    while (await _dir(id).exists()) {
      id = _newId();
    }
    try {
      await _write(_file(id, PetSlot.base), text);
    } on FileSystemException {
      await _tryDelete(_dir(id));
      rethrow;
    }
    return PetEntry(id: id, name: petNameFromPath(src.path), slots: const {PetSlot.base});
  }

  /// 칸 하나를 [src]로 바꾼다.
  Future<void> importSlot(String id, PetSlot slot, File src, {int maxBytes = petSvgHardLimitBytes}) async {
    final target = _file(id, slot);
    final text = await _readChecked(src, maxBytes);
    await _write(target, text);
  }

  Future<void> removeSlot(String id, PetSlot slot) async {
    final f = _file(id, slot);
    if (await f.exists()) await f.delete();
  }

  Future<void> delete(String id) async => _tryDelete(_dir(id));

  /// 없앤 칸 파일([retiredPetSlotFiles])을 지운다. 형식이 아닌 id·실패는 조용히 넘긴다.
  Future<void> removeRetiredSlots(String id) async {
    if (!isValidPetId(id)) return;
    for (final name in retiredPetSlotFiles) {
      try {
        final f = File('${_dir(id).path}${_sep()}$name');
        if (await f.exists()) await f.delete();
      } on FileSystemException {
        // 다음 시작 때 다시 해 본다.
      }
    }
  }

  Future<void> _tryDelete(Directory d) async {
    if (await d.exists()) await d.delete(recursive: true);
  }

  /// 칸 내용(정리된 SVG). 없거나 형식이 아니거나 검사에 실패하면 null (조용히 내장 펫으로).
  /// 크기는 절대 상한만 본다: 가져오기 상한을 낮춰도 이미 가져온 더 큰 펫은 그대로 보인다.
  Future<String?> load(String id, PetSlot slot) async {
    if (!isValidPetId(id)) return null;
    try {
      return await _readChecked(_file(id, slot), petSvgHardLimitBytes);
    } on PetSvgException {
      return null;
    } on FileSystemException {
      return null;
    }
  }
}
