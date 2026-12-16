// 고주사율 화면의 펫 간격: 화면 갱신 몇 번에 한 장 그릴지, 기다릴 시간, 간격이 어긋나면 건너뛰기를 끈다.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/pet/pet_pacer.dart';

void main() {
  setUp(() => PetPacer.irregular = false);
  tearDown(() => PetPacer.irregular = false);

  test('90Hz 미만은 화면 갱신마다, 그 이상은 초당 60장 이상이 되게 건너뛴다', () {
    expect(PetPacer.stepFor(60), 1);
    expect(PetPacer.stepFor(75), 1);
    expect(PetPacer.stepFor(120), 2);
    expect(PetPacer.stepFor(144), 2);
    expect(PetPacer.stepFor(165), 2);
    expect(PetPacer.stepFor(240), 4);
    expect(PetPacer.stepFor(0), 1, reason: '모르면 건너뛰지 않는다');
  });

  test('기다릴 시간은 건너뛸 갱신 수보다 조금 길고 다음 갱신보다 짧다', () {
    expect(PetPacer.waitFor(60), isNull);
    final w = PetPacer.waitFor(144)!;
    const period = 1e6 / 144;
    expect(w.inMicroseconds, greaterThan(period));
    expect(w.inMicroseconds, lessThan(2 * period - 2000));
  });

  test('간격이 고르면 계속 건너뛰고, 자주 어긋나면 화면 갱신마다로 돌아간다', () {
    const hz = 144.0;
    final p = PetPacer();
    final even = Duration(microseconds: (2 * 1e6 / hz).round());
    for (var i = 0; i < 40; i++) {
      p.check(even, hz);
    }
    expect(PetPacer.irregular, isFalse);
    expect(PetPacer.stepFor(hz), 2);

    final late = Duration(microseconds: (3 * 1e6 / hz).round());
    for (var i = 0; i < 20; i++) {
      p.check(i.isEven ? late : even, hz);
    }
    expect(PetPacer.irregular, isTrue);
    expect(PetPacer.stepFor(hz), 1);
    expect(PetPacer.waitFor(hz), isNull);
  });

  test('가끔 한 번 어긋나는 것은 끄지 않는다', () {
    const hz = 144.0;
    final p = PetPacer();
    final even = Duration(microseconds: (2 * 1e6 / hz).round());
    final late = Duration(microseconds: (3 * 1e6 / hz).round());
    for (var i = 0; i < 100; i++) {
      p.check(i % 10 == 0 ? late : even, hz);
    }
    expect(PetPacer.irregular, isFalse);
  });
}
