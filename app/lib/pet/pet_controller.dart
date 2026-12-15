// 펫 상태. 세션 목록을 보고 보일 상태·말풍선을 정하고, 설정과 가져온 펫을 관리한다.
// 쓰기 동작(가져오기·이름 바꾸기·삭제)은 모두 사용자가 펫 빠른 패널에서 누른 버튼에서만 부른다.
// 세션에 대해 하는 일은 말풍선을 눌렀을 때 크게 보기를 여는 것(openSession)뿐이다.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart' show WidgetBuilder;

import '../i18n/strings.dart';
import '../state/board_controller.dart';
import 'pet_anim.dart';
import 'pet_file_picker.dart';
import 'pet_grip.dart';
import 'pet_library.dart';
import 'pet_mood.dart';
import 'pet_settings.dart';
import 'pet_svg.dart';

/// 쉬는 중·완료는 기본 그림.
PetSlot slotFor(PetMood mood) => switch (mood) {
  PetMood.idle || PetMood.done => PetSlot.base,
  PetMood.working => PetSlot.working,
  PetMood.waiting => PetSlot.waiting,
};

/// 내장 펫 "피트"의 칸별 그림.
const builtinPetAssets = {
  PetSlot.base: 'assets/pets/default.svg',
  PetSlot.working: 'assets/pets/default-working.svg',
  PetSlot.waiting: 'assets/pets/default-waiting.svg',
};

/// 내장 펫 칸 그림을 읽는다. 없으면 null.
typedef BuiltinPetLoader = Future<String?> Function(PetSlot slot);

/// 앱 번들에서 내장 펫 그림을 읽는다.
Future<String?> loadBuiltinPetAsset(PetSlot slot) async {
  final path = builtinPetAssets[slot];
  return path == null ? null : rootBundle.loadString(path);
}

/// 펫 말풍선에 옮겨 그리는 권한 요청 내용. 승인 팝업(approval_inbox.dart)이 매번 새로 채운다.
class PetApproval {
  const PetApproval({required this.owner, required this.id, required this.builder});

  /// 채운 쪽. 사라질 때 자기 것만 지운다([releaseApproval]).
  final Object owner;

  /// 보이는 요청 id. 바뀌면 말풍선을 바꿈 애니메이션으로 갈아 끼운다.
  final String id;
  final WidgetBuilder builder;
}

class PetController extends ChangeNotifier {
  PetController({
    required this.board,
    required PetSettingsStore store,
    PetLibrary? library,
    PickSvgFile? pickFile,
    DateTime Function()? now,
    this.builtin,
  }) : _store = store,
       library = library ?? (store.petsRoot == null ? null : PetLibrary(store.petsRoot!)),
       _pick = pickFile ?? pickSvgFile,
       _now = now ?? DateTime.now,
       _settings = store.load() {
    board.addListener(_onBoard);
    _recompute();
    ready = _loaded = _start();
  }

  /// 처음 고른 펫 파일을 다 읽으면 끝난다 (그 전에는 내장 펫을 그린다). 펫이 꺼져 있으면 읽지 않는다.
  late final Future<void> ready;

  /// 마지막으로 시작한 그림 불러오기(켜기·고르기·가져오기)가 끝나면 끝난다.
  @visibleForTesting
  Future<void> get loaded => _loaded;
  late Future<void> _loaded;

  final BoardController board;
  final PetSettingsStore _store;

  /// 펫 그림 자리와 마우스 처리 (빠른 패널 위에서도 펫을 끌 수 있게, pet_grip.dart).
  final grip = PetGrip();

  /// null이면(APPDATA를 모름) 가져오기를 막는다.
  final PetLibrary? library;
  final PickSvgFile _pick;
  final DateTime Function() _now;

  PetSettings _settings;
  PetSettings get settings => _settings;

  var _tracker = PetMoodTracker();
  PetMood _mood = PetMood.idle;
  PetMood get mood => _mood;

  PetBubble? _bubble;

  /// 말풍선을 켰고 대기 세션이 있을 때만.
  PetBubble? get bubble => _settings.bubble ? _bubble : null;

  Timer? _doneTimer;

  /// 펫 말풍선에 띄울 권한 요청. null이면 없다. 응답은 그 안의 버튼·단축키를 사용자가 눌렀을 때만 간다.
  final approval = ValueNotifier<PetApproval?>(null);

  /// 승인 팝업을 펫 말풍선으로 옮길지: 펫과 대기 말풍선을 둘 다 켰을 때.
  bool get hostsApproval => _settings.enabled && _settings.bubble;

  /// [owner]가 채운 권한 요청을 지운다. 펫이 이미 닫혔으면 아무것도 하지 않는다.
  void releaseApproval(Object owner) {
    if (!_disposed && approval.value?.owner == owner) approval.value = null;
  }

  /// 고른 가져온 펫이 없을 때 내장 펫 칸 그림을 읽는다. null이면 한 장짜리 내장 펫(`builtinPetPicture`).
  final BuiltinPetLoader? builtin;

  /// 고른 펫의 칸별 그림(검사·정리된 SVG와, CSS 애니메이션이 있으면 미리 나눈 층). 비었으면 내장 펫.
  Map<PetSlot, PetArt> _arts = const {};
  int _loadGen = 0;

  /// 지금 상태에 그릴 그림. 상태별이 없으면 기본, 그것도 없으면 null(내장 펫).
  PetArt? artFor(PetMood mood) => _arts[slotFor(mood)] ?? _arts[PetSlot.base];

  /// [artFor]의 SVG 글자.
  @visibleForTesting
  String? svgFor(PetMood mood) => artFor(mood)?.svg;

  /// 펫 빠른 패널 미리보기용: 그 펫의 칸 SVG.
  Future<String?> preview(String id, PetSlot slot) async => library?.load(id, slot);

  String? _error;
  String? get error => _error;
  bool _busy = false;
  bool get busy => _busy;
  bool _disposed = false;

  bool get canImport => library != null;

  void clearError() {
    if (_error == null) return;
    _error = null;
    _notify();
  }

  // ---- 상태 ----

  void _onBoard() {
    if (_recompute()) _notify();
  }

  /// 보일 상태와 말풍선을 다시 정한다. 바뀌었으면 true.
  bool _recompute() {
    final sessions = board.board.sessions;
    final now = _now();
    final mood = _tracker.observe(petMoodOf(sessions), now);
    final bubble = petBubble(sessions);
    _doneTimer?.cancel();
    final left = _tracker.remaining(now);
    if (left != null) {
      _doneTimer = Timer(left, () {
        if (!_disposed && _recompute()) _notify();
      });
    }
    final changed =
        mood != _mood ||
        bubble?.title != _bubble?.title ||
        bubble?.first.key != _bubble?.first.key ||
        bubble?.subtitle != _bubble?.subtitle;
    _mood = mood;
    _bubble = bubble;
    return changed;
  }

  /// 말풍선을 누르면: 보드 순서의 첫 대기 세션 크게 보기 (카드·알림 클릭과 같은 경로).
  void openFirstWaiting() {
    final b = _bubble;
    if (b != null) board.openSession(b.first);
  }

  // ---- 설정 ----

  Future<void> _saving = Future.value();

  /// 지금까지 요청한 저장이 다 끝나면 끝난다.
  Future<void> get saved => _saving;

  /// 저장은 하나씩 차례로, 실행할 때의 최신 값으로 한다(빠르게 여러 번 바꿔도 마지막 값이 남는다).
  void _update(PetSettings next) {
    _settings = next;
    _notify();
    _saving = _saving.then((_) => _store.save(_settings));
  }

  void setEnabled(bool v) {
    if (v == _settings.enabled) return;
    if (v) {
      // 켤 때 이미 끝나 있으면 done 점프 없이 idle.
      _tracker = PetMoodTracker();
      _recompute();
    }
    _update(_settings.copyWith(enabled: v));
    // 꺼져 있는 동안은 그림(층마다 SVG 글자, 큰 펫이면 수십 MB)을 들고 있지 않는다. 켜면 다시 읽는다.
    _loaded = _loadSvgs();
  }

  /// 끌어다 놓은 자리. 끄는 동안이 아니라 놓을 때 한 번만 부른다(저장 한 번).
  void setPlace(double x, double y) => _update(_settings.copyWith(x: x, y: y));

  /// 펫 그림 흐리게 (0~[maxPetFade]).
  void setFade(double v) {
    final f = clampPetFade(v);
    if (f != _settings.fade) _update(_settings.copyWith(fade: f));
  }
  void setSize(int v) {
    final s = clampPetSize(v);
    if (s != _settings.size) _update(_settings.copyWith(size: s));
  }

  void setBubble(bool v) => _update(_settings.copyWith(bubble: v));

  /// null이면 기본 랙돌.
  Future<void> select(String? id) async {
    if (BuiltinPet.find(id) == null && !_settings.pets.any((p) => p.id == id)) return;
    _update(_settings.copyWith(selected: () => id));
    await (_loaded = _loadSvgs());
  }

  Future<void> _start() async {
    final lib = library;
    if (lib != null) {
      for (final p in _settings.pets) {
        await lib.removeRetiredSlots(p.id);
      }
    }
    await _loadSvgs();
  }

  Future<void> _loadSvgs() async {
    final gen = ++_loadGen;
    final entry = _settings.enabled ? _settings.selectedEntry : null;
    final lib = library;
    final next = <PetSlot, PetArt>{};
    if (entry != null && lib != null) {
      for (final slot in entry.slots) {
        final text = await lib.load(entry.id, slot);
        if (gen != _loadGen || _disposed) return;
        // 층 나누기·미리 파싱은 여기서 한 번만(별도 isolate). 그릴 때는 다시 파싱하지 않는다.
        if (text != null) next[slot] = await preparePetArt(text);
      }
    } else if (_settings.enabled && _settings.builtin == BuiltinPet.classic && builtin != null) {
      // 내장 펫 "피트"의 상태별 그림. 하나라도 못 읽으면 모두 버리고 한 장짜리 내장 펫으로 둔다.
      try {
        for (final slot in builtinPetAssets.keys) {
          final text = await builtin!(slot);
          if (gen != _loadGen || _disposed) return;
          if (text == null) throw StateError('missing builtin pet $slot');
          next[slot] = await preparePetArt(text);
        }
      } on Object {
        next.clear();
      }
    }
    if (gen != _loadGen || _disposed) return;
    _arts = next;
    _notify();
  }

  // ---- 가져오기·관리 (펫 빠른 패널의 버튼) ----

  Future<File?> _pickFile() async {
    try {
      final path = await _pick();
      return path == null ? null : File(path);
    } on Object {
      _error = L.petErrPicker;
      _notify();
      return null;
    }
  }

  Future<T?> _run<T>(Future<T> Function() body) async {
    if (_busy) return null;
    _busy = true;
    _error = null;
    _notify();
    try {
      return await body();
    } on PetSvgException catch (e) {
      _error = e.message;
      return null;
    } on FileSystemException {
      _error = L.petErrSave;
      return null;
    } finally {
      _busy = false;
      _notify();
    }
  }

  /// [SVG 가져오기…]: 고른 파일을 기본 그림으로 하는 새 펫을 만들고 그 펫을 고른다.
  Future<void> importNew() async {
    final lib = library;
    if (lib == null || _busy) return;
    final file = await _pickFile();
    if (file == null) return;
    // 상한은 20MB 고정(#31, `petSvgHardLimitBytes`, 라이브러리 기본값).
    final entry = await _run(() => lib.importNew(file));
    if (entry == null) return;
    _update(_settings.copyWith(pets: [..._settings.pets, entry], selected: () => entry.id));
    await (_loaded = _loadSvgs());
  }

  /// 상태별 칸 [가져오기…].
  Future<void> importSlot(String id, PetSlot slot) async {
    final lib = library;
    if (lib == null || _busy || !_settings.pets.any((p) => p.id == id)) return;
    final file = await _pickFile();
    if (file == null) return;
    final ok = await _run(() async {
      await lib.importSlot(id, slot, file);
      return true;
    });
    if (ok != true) return;
    _replaceEntry(id, (e) => e.copyWith(slots: {...e.slots, slot}));
    if (_settings.selected == id) await (_loaded = _loadSvgs());
  }

  /// 상태별 칸 [지우기]. 기본 칸은 지우지 않는다.
  Future<void> clearSlot(String id, PetSlot slot) async {
    final lib = library;
    if (lib == null || slot == PetSlot.base) return;
    final ok = await _run(() async {
      await lib.removeSlot(id, slot);
      return true;
    });
    if (ok != true) return;
    _replaceEntry(id, (e) => e.copyWith(slots: {...e.slots}..remove(slot)));
    if (_settings.selected == id) await (_loaded = _loadSvgs());
  }

  /// 빈 이름이면 false(바꾸지 않는다).
  bool rename(String id, String name) {
    if (name.trim().isEmpty) return false;
    _replaceEntry(id, (e) => e.copyWith(name: cleanPetName(name)));
    return true;
  }

  /// 확인 창을 거친 뒤 부른다. 폴더를 지우고, 고른 펫이었으면 내장 펫으로.
  Future<void> delete(String id) async {
    final lib = library;
    if (lib == null || !_settings.pets.any((p) => p.id == id)) return;
    final ok = await _run(() async {
      await lib.delete(id);
      return true;
    });
    if (ok != true) return;
    final wasSelected = _settings.selected == id;
    _update(
      _settings.copyWith(
        pets: [for (final p in _settings.pets) if (p.id != id) p],
        selected: wasSelected ? () => null : null,
      ),
    );
    if (wasSelected) await (_loaded = _loadSvgs());
  }

  void _replaceEntry(String id, PetEntry Function(PetEntry) f) {
    _update(_settings.copyWith(pets: [for (final p in _settings.pets) p.id == id ? f(p) : p]));
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    grip.dispose();
    approval.dispose();
    _doneTimer?.cancel();
    board.removeListener(_onBoard);
    super.dispose();
  }
}
