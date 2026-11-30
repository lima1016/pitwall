// 메모리 패널 편집 상태 (DESIGN.md 8장 "오른쪽 패널" 메모리, 8.1 "M5.5 메모리/Git 패널").
// 웹 web/src/components/MemoryPanel.tsx의 로직을 화면 없이 옮겼다.
//
// "방금 변경됨": `memory.changed`에는 해시가 없으므로 목록을 다시 읽어 마지막으로 본(또는 직접 저장한)
// 해시와 비교한다. 같으면 내 저장이 만든 이벤트라 표시하지 않는다. 저장 요청 중인 파일은 건너뛰고
// 저장 응답이 오면 그 해시로 판단한다 (13장 결정 기록).
// 409 충돌은 자동으로 덮어쓰지 않는다. 사용자가 [최신 내용 불러오기]나 [그래도 내 내용으로 저장]을 고른다.

import 'package:flutter/foundation.dart';

import '../api/client.dart';
import '../api/project_types.dart';
import '../i18n/ko.dart';

typedef MemoryLoader = Future<MemoryListing> Function();
typedef MemorySaver = Future<MemorySaved> Function(String path, String content, String? baseHash);

/// 편집 중인 내용. `base`는 편집을 시작한 내용의 해시 (`PUT`의 `base_hash`, null이면 새 파일).
@immutable
class MemoryEdit {
  const MemoryEdit({required this.path, required this.base, required this.content});
  final String path;
  final String? base;
  final String content;
}

/// 409 충돌. `latest`가 null이면 파일이 지워졌다.
@immutable
class MemoryConflict {
  const MemoryConflict({required this.path, required this.latest});
  final String path;
  final MemoryFile? latest;
}

/// 화면에 보일 오류 문구. 서버 `{ error }` 문구만 쓰고 그 밖의 예외 내용은 보이지 않는다.
String describeApiError(Object e) => e is ApiException ? e.toString() : Ko.notConnected;

class MemoryEditor extends ChangeNotifier {
  MemoryEditor({required MemoryLoader load, required MemorySaver save}) : _load = load, _save = save;

  final MemoryLoader _load;
  final MemorySaver _save;

  MemoryListing? _listing;
  MemoryListing? get listing => _listing;

  /// 목록을 못 읽었을 때의 오류. 다시 읽으면 지운다.
  String? loadError;

  String? _selected;
  MemoryEdit? _edit;
  MemoryEdit? get edit => _edit;

  final _changed = <String>{};

  /// "방금 변경됨"이 붙은 파일.
  Set<String> get changed => Set.unmodifiable(_changed);

  bool saving = false;
  String? saveError;
  MemoryConflict? conflict;

  // 마지막으로 본(또는 직접 저장한) 해시. 처음 읽기 전에는 null.
  Map<String, String>? _known;
  // 저장 요청 중인 파일. 그 사이 다시 읽은 해시로는 판단하지 않는다.
  final _savingPaths = <String>{};
  // 늦게 온 이전 목록 응답을 버린다.
  int _seq = 0;
  bool _disposed = false;

  /// 지금 고른 파일. 고르지 않았으면 첫 파일.
  String? get current {
    final s = _selected;
    if (s != null) return s;
    final files = _listing?.files;
    return files == null || files.isEmpty ? null : files.first.path;
  }

  MemoryFile? get file {
    final c = current;
    return c == null ? null : _listing?.file(c);
  }

  /// 지금 고른 파일을 편집 중인가.
  bool get editing => _edit != null && _edit!.path == current;

  /// 저장하지 않은 수정이 있는가 (닫기·다른 파일 고르기 전에 확인).
  bool get dirty => _edit != null;

  /// 편집 칸에 보일 내용.
  String get text => editing ? _edit!.content : (file?.content ?? '');

  bool get showConflict => conflict != null && conflict!.path == current;

  bool get canSave => editing && !saving && !showConflict;

  /// 다른 파일로 옮길 때 수정을 버려야 하는가. 화면이 먼저 확인을 받는다.
  bool needsDiscardConfirm(String path) => _edit != null && _edit!.path != path;

  /// 처음, 그리고 `memory.changed`가 올 때마다 부른다.
  Future<void> reload() async {
    final seq = ++_seq;
    try {
      final next = await _load();
      if (seq != _seq || _disposed) return;
      _apply(next);
    } on Object catch (e) {
      if (seq != _seq || _disposed) return;
      loadError = describeApiError(e);
    }
    _notify();
  }

  /// 새 목록을 반영하고, 아는 해시와 다른 파일에 "방금 변경됨"을 붙인다.
  void _apply(MemoryListing next) {
    final first = _known == null;
    final hashes = _known ??= <String, String>{};
    final present = {for (final f in next.files) f.path};
    for (final f in next.files) {
      if (_savingPaths.contains(f.path)) continue;
      if (!first && hashes[f.path] != f.hash) _changed.add(f.path);
      hashes[f.path] = f.hash;
    }
    hashes.removeWhere((path, _) => !present.contains(path) && !_savingPaths.contains(path));
    _changed.removeWhere((path) => !present.contains(path));
    _listing = next;
    loadError = null;
  }

  /// 파일 고르기. 수정이 있으면 화면이 먼저 [needsDiscardConfirm]으로 확인한다.
  void choose(String path) {
    if (_edit?.path != path) _edit = null;
    if (conflict?.path != path) conflict = null;
    saveError = null;
    _selected = path;
    _changed.remove(path);
    _notify();
  }

  /// 편집 칸이 바뀌었다.
  void change(String content) {
    final cur = current;
    if (cur == null) return;
    final e = _edit;
    _edit = e != null && e.path == cur
        ? MemoryEdit(path: cur, base: e.base, content: content)
        : MemoryEdit(path: cur, base: file?.hash, content: content);
    // 목록에서 사라져도(충돌로 지워짐) 편집 중인 파일을 계속 보이게 고정한다.
    _selected = cur;
    saveError = null;
    _notify();
  }

  /// [되돌리기]
  void revert() {
    _edit = null;
    conflict = null;
    saveError = null;
    _notify();
  }

  /// [저장]
  Future<void> save() async {
    final e = _edit;
    if (e == null || saving || showConflict) return;
    await _store(e);
  }

  /// [최신 내용 불러오기]: 내 수정을 버린다. 아무것도 쓰지 않는다.
  void loadLatest() {
    final c = conflict;
    if (c == null) return;
    _edit = null;
    conflict = null;
    _changed.remove(c.path);
    _notify();
  }

  /// [그래도 내 내용으로 저장]: 최신 해시(지워졌으면 null)로 다시 저장한다.
  Future<void> overwrite() async {
    final c = conflict;
    final e = _edit;
    if (c == null || e == null || e.path != c.path || saving) return;
    final target = MemoryEdit(path: e.path, base: c.latest?.hash, content: e.content);
    _edit = target;
    _changed.remove(c.path);
    await _store(target);
  }

  Future<void> _store(MemoryEdit target) async {
    final path = target.path;
    final content = target.content;
    _savingPaths.add(path);
    saving = true;
    saveError = null;
    _notify();
    try {
      final res = await _save(path, content, target.base);
      _savingPaths.remove(path);
      if (_disposed) return;
      final seen = _listing?.file(path)?.hash;
      if (seen != null && seen != target.base && seen != res.hash) {
        // 저장 사이에 다른 곳에서 또 바꿨다. 그 내용을 보이고 표시한다.
        _known?[path] = seen;
        _changed.add(path);
      } else {
        _known?[path] = res.hash;
        _listing = (_listing ?? MemoryListing.empty).withFile(MemoryFile(path: path, content: content, hash: res.hash));
      }
      final e = _edit;
      if (e != null && e.path == path) {
        // 저장 중에 더 고쳤으면 편집은 남기고 기준을 방금 저장한 해시로 (13장 결정 기록).
        _edit = e.content == content ? null : MemoryEdit(path: path, base: res.hash, content: e.content);
      }
      conflict = null;
    } on Object catch (e) {
      _savingPaths.remove(path);
      if (_disposed) return;
      if (e is ApiException && e.statusCode == 409) {
        // 덮어쓰지 않는다. 최신 내용을 다시 읽어 보여 주고 사용자가 고른다.
        try {
          final next = await _load();
          if (_disposed) return;
          _seq++; // 그 사이 시작된 이전 목록 요청보다 이 결과가 새롭다.
          _apply(next);
          conflict = MemoryConflict(path: path, latest: next.file(path));
        } on Object catch (err) {
          if (_disposed) return;
          saveError = describeApiError(err);
        }
      } else {
        saveError = describeApiError(e);
      }
    } finally {
      saving = false;
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
