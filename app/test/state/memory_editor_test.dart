// 메모리 편집 상태 (DESIGN.md 13장 해시 판단).
// 웹 MemoryPanel.test.tsx와 같은 시나리오를 네트워크 없이 확인한다.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/client.dart';
import 'package:pitwall_app/api/project_types.dart';
import 'package:pitwall_app/state/memory_editor.dart';

MemoryFile f(String path, String content, String hash) => MemoryFile(path: path, content: content, hash: hash);

MemoryListing listing(List<MemoryFile> files, [List<MemorySkipped> skipped = const []]) =>
    MemoryListing(files: files, skipped: skipped);

class Save {
  Save(this.path, this.content, this.baseHash);
  final String path;
  final String content;
  final String? baseHash;
}

/// 서버 흉내: 목록은 [disk]를 그대로 돌려주고, 저장은 [onSave]가 정한다(기본: 해시 검사 후 반영).
class FakeSource {
  FakeSource(this.disk);
  MemoryListing disk;
  final saves = <Save>[];
  int loads = 0;
  int _n = 0;

  /// 있으면 저장 응답을 이 신호까지 미룬다.
  Completer<void>? holdSave;

  /// 있으면 다음 목록 응답을 이 신호까지 미룬다.
  Completer<void>? holdLoad;

  Future<MemoryListing> load() async {
    loads++;
    final snapshot = disk;
    final gate = holdLoad;
    if (gate != null) await gate.future;
    return snapshot;
  }

  Future<MemorySaved> save(String path, String content, String? baseHash) async {
    saves.add(Save(path, content, baseHash));
    final gate = holdSave;
    if (gate != null) await gate.future;
    final cur = disk.file(path);
    if (cur?.hash != baseHash) throw const ApiException(409, 'file changed since it was read');
    final hash = 'saved-${++_n}';
    disk = disk.withFile(f(path, content, hash));
    return MemorySaved(path: path, hash: hash);
  }

  MemoryEditor editor() => MemoryEditor(load: load, save: save);
}

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  test('처음 읽으면 첫 파일을 고르고, 표시는 없다', () async {
    final src = FakeSource(listing([f('CLAUDE.md', 'a', 'h1'), f('.claude/x.md', 'b', 'h2')]));
    final e = src.editor();
    expect(e.listing, isNull);
    await e.reload();
    expect(e.current, 'CLAUDE.md');
    expect(e.text, 'a');
    expect(e.changed, isEmpty);
    expect(e.dirty, isFalse);
    expect(e.canSave, isFalse);
  });

  test('읽기 실패면 loadError, 다시 읽으면 지운다', () async {
    var fail = true;
    final e = MemoryEditor(
      load: () async => fail ? throw const ApiException(500, 'boom') : listing([f('CLAUDE.md', 'a', 'h1')]),
      save: (_, _, _) async => throw UnimplementedError(),
    );
    await e.reload();
    expect(e.loadError, 'boom');
    fail = false;
    await e.reload();
    expect(e.loadError, isNull);
    expect(e.listing!.files.length, 1);
  });

  test('편집 후 저장: 편집을 시작한 해시를 base_hash로 보낸다. 내 저장이 만든 이벤트는 표시하지 않는다', () async {
    final src = FakeSource(listing([f('CLAUDE.md', 'a', 'h1')]));
    final e = src.editor();
    await e.reload();
    e.change('ab');
    expect(e.dirty, isTrue);
    expect(e.canSave, isTrue);
    e.change('abc');
    await e.save();
    expect(src.saves.single.baseHash, 'h1');
    expect(src.saves.single.content, 'abc');
    expect(e.dirty, isFalse);
    expect(e.text, 'abc');
    // 서버가 내 저장으로 memory.changed를 보내 다시 읽는다.
    await e.reload();
    expect(e.changed, isEmpty);
    expect(e.saveError, isNull);
  });

  test('바깥에서 바뀐 파일: 편집하지 않았으면 최신 내용으로 바뀌고 "방금 변경됨"', () async {
    final src = FakeSource(listing([f('CLAUDE.md', 'a', 'h1'), f('.claude/x.md', 'b', 'h2')]));
    final e = src.editor();
    await e.reload();
    src.disk = src.disk.withFile(f('.claude/x.md', 'B', 'h2b')).withFile(f('CLAUDE.md', 'A', 'h1b'));
    await e.reload();
    expect(e.changed, {'CLAUDE.md', '.claude/x.md'});
    expect(e.text, 'A');
    // 그 파일을 열면 표시를 지운다.
    e.choose('.claude/x.md');
    expect(e.changed, {'CLAUDE.md'});
    expect(e.text, 'B');
  });

  test('편집 중인 파일이 바깥에서 바뀌면 내 수정은 그대로, 표시만', () async {
    final src = FakeSource(listing([f('CLAUDE.md', 'a', 'h1')]));
    final e = src.editor();
    await e.reload();
    e.change('mine');
    src.disk = listing([f('CLAUDE.md', 'theirs', 'h9')]);
    await e.reload();
    expect(e.text, 'mine');
    expect(e.dirty, isTrue);
    expect(e.changed, {'CLAUDE.md'});
  });

  test('409 충돌: 덮어쓰지 않고 최신 내용을 보인다. [최신 내용 불러오기]는 내 수정을 버린다', () async {
    final src = FakeSource(listing([f('CLAUDE.md', 'a', 'h1')]));
    final e = src.editor();
    await e.reload();
    e.change('mine');
    src.disk = listing([f('CLAUDE.md', 'theirs', 'h9')]);
    await e.save();
    expect(src.saves.length, 1);
    expect(e.conflict, isNotNull);
    expect(e.showConflict, isTrue);
    expect(e.conflict!.latest!.content, 'theirs');
    expect(e.text, 'mine', reason: '내 수정은 편집 칸에 그대로');
    expect(e.canSave, isFalse, reason: '충돌 중에는 [저장]이 아니라 두 선택지만');
    e.loadLatest();
    expect(e.conflict, isNull);
    expect(e.dirty, isFalse);
    expect(e.text, 'theirs');
    expect(e.changed, isEmpty);
    expect(src.saves.length, 1, reason: '불러오기는 아무것도 쓰지 않는다');
  });

  test('409 충돌: [그래도 내 내용으로 저장]은 최신 해시로 다시 저장한다', () async {
    final src = FakeSource(listing([f('CLAUDE.md', 'a', 'h1')]));
    final e = src.editor();
    await e.reload();
    e.change('mine');
    src.disk = listing([f('CLAUDE.md', 'theirs', 'h9')]);
    await e.save();
    await e.overwrite();
    expect(src.saves.map((s) => s.baseHash), ['h1', 'h9']);
    expect(src.disk.file('CLAUDE.md')!.content, 'mine');
    expect(e.conflict, isNull);
    expect(e.dirty, isFalse);
    expect(e.changed, isEmpty);
  });

  test('409 충돌인데 파일이 지워졌으면 덮어쓰기는 base_hash null(새 파일)', () async {
    final src = FakeSource(listing([f('CLAUDE.md', 'a', 'h1')]));
    final e = src.editor();
    await e.reload();
    e.change('mine');
    src.disk = listing([]);
    await e.save();
    expect(e.conflict, isNotNull);
    expect(e.conflict!.latest, isNull);
    expect(e.text, 'mine', reason: '목록에서 사라져도 편집 칸은 남는다');
    await e.overwrite();
    expect(src.saves.last.baseHash, isNull);
    expect(src.disk.file('CLAUDE.md')!.content, 'mine');
  });

  test('저장 중에 온 memory.changed는 저장 응답 해시로 판단한다 (내 저장이면 표시 없음)', () async {
    final src = FakeSource(listing([f('CLAUDE.md', 'a', 'h1')]));
    final e = src.editor();
    await e.reload();
    e.change('mine');
    src.holdSave = Completer<void>();
    final saving = e.save();
    await settle();
    expect(e.saving, isTrue);
    // 서버는 이미 썼고 이벤트가 먼저 왔다고 흉내: 목록에는 아직 모르는 해시.
    src.disk = listing([f('CLAUDE.md', 'mine', 'saved-1')]);
    await e.reload();
    expect(e.changed, isEmpty, reason: '저장 중인 파일은 다시 읽은 해시로 판단하지 않는다');
    src.disk = listing([f('CLAUDE.md', 'a', 'h1')]); // FakeSource 해시 검사용으로 되돌림
    src.holdSave!.complete();
    await saving;
    expect(e.saving, isFalse);
    expect(e.changed, isEmpty);
    expect(e.dirty, isFalse);
  });

  test('저장 사이에 바깥에서 또 바뀌었으면 그 내용을 보이고 표시한다', () async {
    final src = FakeSource(listing([f('CLAUDE.md', 'a', 'h1')]));
    final e = src.editor();
    await e.reload();
    e.change('mine');
    src.holdSave = Completer<void>();
    final saving = e.save();
    await settle();
    src.disk = listing([f('CLAUDE.md', 'other', 'h-other')]);
    await e.reload();
    src.disk = listing([f('CLAUDE.md', 'a', 'h1')]);
    src.holdSave!.complete();
    await saving;
    expect(e.changed, {'CLAUDE.md'});
  });

  test('저장 중에 더 고쳤으면 편집은 남기고 기준 해시를 저장 응답 해시로 바꾼다', () async {
    final src = FakeSource(listing([f('CLAUDE.md', 'a', 'h1')]));
    final e = src.editor();
    await e.reload();
    e.change('one');
    src.holdSave = Completer<void>();
    final saving = e.save();
    await settle();
    e.change('one two');
    src.holdSave!.complete();
    await saving;
    src.holdSave = null;
    expect(e.dirty, isTrue);
    expect(e.text, 'one two');
    await e.save();
    expect(src.saves.last.baseHash, 'saved-1');
    expect(e.conflict, isNull);
    expect(src.disk.file('CLAUDE.md')!.content, 'one two');
  });

  test('저장 실패(409 말고)는 saveError, 편집은 남는다', () async {
    final e = MemoryEditor(
      load: () async => listing([f('CLAUDE.md', 'a', 'h1')]),
      save: (_, _, _) async => throw const ApiException(400, 'not allowed'),
    );
    await e.reload();
    e.change('x');
    await e.save();
    expect(e.saveError, 'not allowed');
    expect(e.dirty, isTrue);
    e.change('xy');
    expect(e.saveError, isNull, reason: '다시 고치면 지운다');
  });

  test('다른 파일로 갈 때 수정이 있으면 확인이 필요하다. 고르면 수정은 버려진다', () async {
    final src = FakeSource(listing([f('CLAUDE.md', 'a', 'h1'), f('.claude/x.md', 'b', 'h2')]));
    final e = src.editor();
    await e.reload();
    expect(e.needsDiscardConfirm('.claude/x.md'), isFalse);
    e.change('edit');
    expect(e.needsDiscardConfirm('CLAUDE.md'), isFalse, reason: '같은 파일');
    expect(e.needsDiscardConfirm('.claude/x.md'), isTrue);
    e.choose('.claude/x.md');
    expect(e.dirty, isFalse);
    e.choose('CLAUDE.md');
    expect(e.text, 'a');
  });

  test('[되돌리기]는 수정과 충돌·오류를 지운다', () async {
    final src = FakeSource(listing([f('CLAUDE.md', 'a', 'h1')]));
    final e = src.editor();
    await e.reload();
    e.change('x');
    e.revert();
    expect(e.dirty, isFalse);
    expect(e.text, 'a');
  });

  test('늦게 온 이전 목록 응답은 버린다', () async {
    final src = FakeSource(listing([f('CLAUDE.md', 'old', 'h1')]));
    final e = src.editor();
    final gate = src.holdLoad = Completer<void>();
    final slow = e.reload();
    src.holdLoad = null;
    src.disk = listing([f('CLAUDE.md', 'new', 'h2')]);
    await e.reload();
    expect(e.text, 'new');
    // 첫 요청이 이제야 끝난다.
    gate.complete();
    await slow;
    expect(e.text, 'new');
    expect(e.changed, isEmpty);
  });

  test('파일이 없으면 current는 null, 건너뛴 파일은 그대로 보관', () async {
    final src = FakeSource(listing([], [const MemorySkipped(path: '.claude/a.png', reason: 'binary')]));
    final e = src.editor();
    await e.reload();
    expect(e.current, isNull);
    expect(e.listing!.skipped.single.reason, 'binary');
  });

  test('dispose 뒤 늦은 응답은 무시한다 (예외 없음)', () async {
    final src = FakeSource(listing([f('CLAUDE.md', 'a', 'h1')]));
    final e = src.editor();
    src.holdLoad = Completer<void>();
    final pending = e.reload();
    e.dispose();
    src.holdLoad!.complete();
    await pending;
  });

  test('저장 전에 시작한 조회가 저장 후 도착', () async {
    final source = FakeSource(listing([f('CLAUDE.md', 'old', 'h1')]));
    final e = source.editor();
    await e.reload();
    source.holdLoad = Completer<void>();
    final pending = e.reload();
    e.change('new');
    await e.save();
    expect(e.file?.content, 'new');
    source.holdLoad!.complete();
    await pending;
    expect(source.disk.file('CLAUDE.md')?.content, 'new');
    expect(e.file?.content, 'new');
  });
}
