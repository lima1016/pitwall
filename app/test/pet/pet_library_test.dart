// 펫 파일 가져오기·불러오기·삭제. 임시 폴더만 쓴다.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/pet/pet_library.dart';
import 'package:pitwall_app/pet/pet_settings.dart';
import 'package:pitwall_app/pet/pet_svg.dart';

const ok = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><circle cx="5" cy="5" r="4"/></svg>';
final sep = Platform.pathSeparator;
// #31: 상한은 20MB 고정.
const defaultLimit = petSvgHardLimitBytes;

/// 정확히 [size] 바이트인 정상 SVG.
List<int> sized(int size) =>
    utf8.encode(ok.replaceFirst('<circle', '${' ' * (size - utf8.encode(ok).length)}<circle'));

void main() {
  late Directory tmp;
  late Directory root;
  late PetLibrary lib;
  var n = 0;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('pitwall-pet-lib-');
    root = Directory('${tmp.path}${sep}pets');
    lib = PetLibrary(root, newId: () => 'id${++n}');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  File src(String name, Object content) {
    final f = File('${tmp.path}$sep$name');
    content is String ? f.writeAsStringSync(content) : f.writeAsBytesSync(content as List<int>);
    return f;
  }

  test('새 펫: 검사 통과한 파일을 pets/<id>/base.svg로 복사, 이름은 파일 이름', () async {
    final entry = await lib.importNew(src('My Cat.svg', ok));
    expect(entry.id, 'id1');
    expect(entry.name, 'My Cat');
    expect(entry.slots, {PetSlot.base});
    final copied = File('${root.path}${sep}id1${sep}base.svg');
    expect(copied.readAsStringSync(), ok);
    expect(await lib.load('id1', PetSlot.base), ok);
  });

  test('기본 id 생성기는 형식에 맞는 id를 만든다', () {
    final a = defaultPetId();
    expect(isValidPetId(a), isTrue);
    expect(a == defaultPetId(), isFalse);
  });

  test('가져오기는 넘겨받은 상한을 따른다 (같으면 통과, 1바이트 넘으면 거절)', () async {
    const limit = 512 * 1024;
    final exact = sized(limit);
    expect((await lib.importNew(src('exact.svg', exact), maxBytes: limit)).slots, {PetSlot.base});
    await expectLater(
      lib.importNew(src('over.svg', [...exact, 32]), maxBytes: limit),
      throwsA(isA<PetSvgException>().having((e) => e.problem, 'p', PetSvgProblem.tooLarge).having((e) => e.limitBytes, 'limit', limit)),
    );
    // 상한을 올리면 같은 파일을 받는다.
    expect((await lib.importNew(src('over.svg', [...exact, 32]), maxBytes: 2 * 1024 * 1024)).slots, {PetSlot.base});
    // 상태별 칸도 같은 규칙.
    await expectLater(
      lib.importSlot('id1', PetSlot.working, src('over2.svg', [...exact, 32]), maxBytes: limit),
      throwsA(isA<PetSvgException>().having((e) => e.problem, 'p', PetSvgProblem.tooLarge)),
    );
  });

  test('불러오기는 절대 상한만 본다: 상한을 낮춰도 이미 가져온 큰 펫은 그대로', () async {
    final big = sized(3 * 1024 * 1024);
    final e = await lib.importNew(src('big.svg', big), maxBytes: 5 * 1024 * 1024);
    // 사용자가 상한을 512KB로 낮춘 뒤에도 불러오기는 된다.
    expect(await lib.load(e.id, PetSlot.base), isNotNull);
    // 바깥에서 절대 상한보다 커진 파일은 null.
    File('${root.path}$sep${e.id}${sep}base.svg').writeAsBytesSync(sized(petSvgHardLimitBytes + 1));
    expect(await lib.load(e.id, PetSlot.base), isNull);
  });

  test('크기 초과·깨진 SVG는 거절하고 아무 것도 만들지 않는다', () async {
    final big = src('big.svg', sized(defaultLimit + 1));
    await expectLater(lib.importNew(big), throwsA(isA<PetSvgException>().having((e) => e.problem, 'p', PetSvgProblem.tooLarge)));
    await expectLater(
      lib.importNew(src('broken.svg', '<svg><g>')),
      throwsA(isA<PetSvgException>().having((e) => e.problem, 'p', PetSvgProblem.broken)),
    );
    await expectLater(
      lib.importNew(File('${tmp.path}${sep}missing.svg')),
      throwsA(isA<PetSvgException>().having((e) => e.problem, 'p', PetSvgProblem.unreadable)),
    );
    expect(root.existsSync() ? root.listSync() : const [], isEmpty);
  });

  test('저장되는 파일은 외부 href를 지운 내용이다', () async {
    final e = await lib.importNew(
      src('x.svg', '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 4 4"><image href="https://evil.example/a.png"/></svg>'),
    );
    expect((await lib.load(e.id, PetSlot.base))!.contains('evil.example'), isFalse);
  });

  test('예전 칸 파일(idle.svg·done.svg)을 지우고 다른 칸은 둔다', () async {
    final e = await lib.importNew(src('a.svg', ok));
    await lib.importSlot(e.id, PetSlot.waiting, src('w.svg', ok));
    final dir = '${root.path}$sep${e.id}';
    File('$dir${sep}idle.svg').writeAsStringSync(ok);
    File('$dir${sep}done.svg').writeAsStringSync(ok);
    await lib.removeRetiredSlots(e.id);
    expect(File('$dir${sep}idle.svg').existsSync(), isFalse);
    expect(File('$dir${sep}done.svg').existsSync(), isFalse);
    expect(await lib.load(e.id, PetSlot.base), isNotNull);
    expect(await lib.load(e.id, PetSlot.waiting), isNotNull);
    await lib.removeRetiredSlots('../evil');
    await lib.removeRetiredSlots('nope0');
  });

  test('상태별 칸 가져오기·지우기, 펫 삭제', () async {
    final e = await lib.importNew(src('a.svg', ok));
    await lib.importSlot(e.id, PetSlot.waiting, src('w.svg', ok.replaceFirst('r="4"', 'r="3"')));
    expect((await lib.load(e.id, PetSlot.waiting))!.contains('r="3"'), isTrue);
    await expectLater(lib.importSlot(e.id, PetSlot.working, src('bad.svg', 'nope')), throwsA(isA<PetSvgException>()));
    expect(File('${root.path}$sep${e.id}${sep}working.svg').existsSync(), isFalse);

    await lib.removeSlot(e.id, PetSlot.waiting);
    expect(await lib.load(e.id, PetSlot.waiting), isNull);

    await lib.delete(e.id);
    expect(Directory('${root.path}$sep${e.id}').existsSync(), isFalse);
  });

  test('불러올 때도 검사한다: 바깥에서 깨지거나 커진 파일은 null', () async {
    final e = await lib.importNew(src('a.svg', ok));
    final f = File('${root.path}$sep${e.id}${sep}base.svg');
    f.writeAsStringSync('<svg><broken');
    expect(await lib.load(e.id, PetSlot.base), isNull);
    f.writeAsStringSync('<!DOCTYPE svg><svg xmlns="http://www.w3.org/2000/svg"/>');
    expect(await lib.load(e.id, PetSlot.base), isNull);
    f.deleteSync();
    expect(await lib.load(e.id, PetSlot.base), isNull);
  });

  test('형식이 아닌 id는 경로로 쓰지 않는다', () async {
    expect(await lib.load('..', PetSlot.base), isNull);
    await expectLater(lib.delete(r'..\..'), throwsArgumentError);
    await expectLater(lib.importSlot('../x', PetSlot.base, src('a.svg', ok)), throwsArgumentError);
    expect(tmp.existsSync(), isTrue);
  });

  test('파일 이름에서 펫 이름 만들기', () {
    expect(petNameFromPath(r'C:\pics\Robot Friend.SVG'), 'Robot Friend');
    expect(petNameFromPath('/x/.svg'), '펫');
    expect(petNameFromPath('/x/${'n' * 80}.svg').length, maxPetNameLength);
  });
}
