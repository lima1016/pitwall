// 펫 SVG 안 CSS 애니메이션 부분 집합.
// 파서: 키프레임(퍼센트·from/to·묶음), animation 축약·개별 속성, 선택자(#id/.class), 우선순위,
// 지원 안 하는 속성 무시, 깨진 CSS → 빈 결과. 시간 샘플: 보간·timing-function·음수 delay·alternate·반복 끝.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/pet/pet_affine.dart';
import 'package:pitwall_app/pet/pet_css.dart';

/// 점 (x, y)를 [m]으로 옮긴 결과.
(double, double) apply(PetAffine m, double x, double y) => m.applyTo(x, y);

Matcher near(double v) => closeTo(v, 1e-6);

void main() {
  group('변환 목록 파싱', () {
    test('rotate/scale/translate/translateX/translateY와 단위', () {
      expect(parsePetTransformOps('rotate(90deg)'), [const PetRotate(90)]);
      expect(parsePetTransformOps('rotate(0)'), [const PetRotate(0)]);
      expect(parsePetTransformOps('scale(1.5)'), [const PetScale(1.5, 1.5)]);
      expect(parsePetTransformOps('scale(2, 3)'), [const PetScale(2, 3)]);
      expect(parsePetTransformOps('translate(6px,-18px)'), [const PetTranslate(6, -18)]);
      expect(parsePetTransformOps('translate(5px)'), [const PetTranslate(5, 0)]);
      expect(parsePetTransformOps('translateX(-16px) rotate(-60deg)'), [
        const PetTranslate(-16, 0),
        const PetRotate(-60),
      ]);
      expect(parsePetTransformOps('translateY(3px)'), [const PetTranslate(0, 3)]);
      expect(parsePetTransformOps('none'), isEmpty);
      expect(parsePetTransformOps('rotate(0.5turn)'), [const PetRotate(180)]);
    });

    test('지원 안 하는 함수·단위가 있으면 목록 전체를 버린다(null)', () {
      expect(parsePetTransformOps('skewX(10deg)'), isNull);
      expect(parsePetTransformOps('translate(10%, 0)'), isNull);
      expect(parsePetTransformOps('rotate(1rad'), isNull);
      expect(parsePetTransformOps('matrix(1,0,0,1,0,0)'), isNull);
    });
  });

  group('스타일시트 파싱', () {
    const css = '''
      /* 주석 */
      #flower{transform-box:view-box;transform-origin:532px 545px;animation:fsway 3.2s ease-in-out infinite}
      @keyframes fsway{0%,100%{transform:rotate(-7deg)}50%{transform:rotate(7deg)}}
      .mote{animation:mote 7s ease-in-out infinite}
      @keyframes mote{0%,100%{opacity:0;transform:translate(0,0)}50%{opacity:1;transform:translate(6px,-18px)}}
      @keyframes spin{to{transform:rotate(360deg)}}
      #ring{animation:spin 40s linear infinite}
      .flut{animation:flut 2.5s ease-in-out infinite alternate}
      #kid1{animation:hop 1.1s ease-in-out -0.22s infinite}
    ''';
    final sheet = parsePetCss(css);

    test('묶음 퍼센트 0%,100%는 두 키프레임, from/to는 0과 1', () {
      final f = sheet.keyframes['fsway']!;
      expect(f.frames.map((k) => k.offset), [0, 0.5, 1]);
      expect(f.frames.first.transform, [const PetRotate(-7)]);
      expect(f.frames.last.transform, [const PetRotate(-7)]);
      final spin = sheet.keyframes['spin']!;
      expect(spin.frames.single.offset, 1);
    });

    test('animation 축약: 이름·길이·timing·delay(음수)·반복·방향', () {
      final a = sheet.styleFor(tag: 'g', id: 'flower').animation!;
      expect(a.name, 'fsway');
      expect(a.duration, near(3.2));
      expect(a.timing, PetTiming.easeInOut);
      expect(a.delay, 0);
      expect(a.iterations, double.infinity);
      expect(a.direction, PetDirection.normal);
      final kid = sheet.styleFor(tag: 'g', id: 'kid1').animation!;
      expect(kid.delay, near(-0.22));
      final flut = sheet.styleFor(tag: 'g', classes: ['flut']).animation!;
      expect(flut.direction, PetDirection.alternate);
    });

    test('transform-origin(px)과 transform-box', () {
      final s = sheet.styleFor(tag: 'g', id: 'flower');
      expect(s.originX, const PetLength(532, false));
      expect(s.originY, const PetLength(545, false));
      expect(s.transformBox, 'view-box');
      final none = sheet.styleFor(tag: 'g', id: 'ring');
      expect(none.originX, isNull);
      expect(none.transformBox, isNull);
    });

    test('인라인 style의 개별 속성이 규칙을 덮는다(우선순위: class < id < 인라인)', () {
      final s = sheet.styleFor(
        tag: 'circle',
        classes: ['mote'],
        inlineStyle: 'animation-duration:8.2s;animation-delay:-8.5s',
      );
      final a = s.animation!;
      expect(a.name, 'mote');
      expect(a.duration, near(8.2));
      expect(a.delay, near(-8.5));
      expect(a.timing, PetTiming.easeInOut);
    });

    test('id 규칙은 뒤에 와도 앞에 와도 class 규칙을 이긴다', () {
      final s = parsePetCss('#a{animation:x 2s} .b{animation:y 3s} @keyframes x{to{opacity:0}} @keyframes y{to{opacity:0}}');
      expect(s.styleFor(tag: 'g', id: 'a', classes: ['b']).animation!.name, 'x');
      final later = parsePetCss('.b{animation:y 3s} .b{animation:z 1s}');
      expect(later.styleFor(tag: 'g', classes: ['b']).animation!.name, 'z');
    });

    test('태그가 붙은 선택자, 쉼표 목록. 자손·의사 선택자는 무시', () {
      final s = parsePetCss('g.a, #b{animation:x 1s} svg .c{animation:x 1s} .d:hover{animation:x 1s}');
      expect(s.styleFor(tag: 'g', classes: ['a']).animation, isNotNull);
      expect(s.styleFor(tag: 'circle', classes: ['a']).animation, isNull);
      expect(s.styleFor(tag: 'rect', id: 'b').animation, isNotNull);
      expect(s.styleFor(tag: 'g', classes: ['c']).animation, isNull);
      expect(s.styleFor(tag: 'g', classes: ['d']).animation, isNull);
    });

    test('지원 안 하는 속성(색, d, filter 등)은 키프레임에서 무시한다', () {
      final s = parsePetCss('@keyframes c{0%{fill:red;d:path("M0 0")}50%{fill:blue;opacity:.5}}');
      final k = s.keyframes['c']!;
      expect(k.frames.length, 2);
      expect(k.frames[0].transform, isNull);
      expect(k.frames[0].opacity, isNull);
      expect(k.frames[1].opacity, 0.5);
      expect(k.hasMotion, isTrue);
      final colorOnly = parsePetCss('@keyframes c{to{fill:red}}');
      expect(colorOnly.keyframes['c']!.hasMotion, isFalse);
    });

    test('-webkit- 접두 키프레임, @media 같은 다른 블록은 건너뛴다, !important 무시', () {
      final s = parsePetCss('@media (x){.a{animation:q 1s}} @-webkit-keyframes q{to{opacity:0 !important}} .b{animation:q 1s}');
      expect(s.keyframes['q']!.frames.single.opacity, 0);
      expect(s.styleFor(tag: 'g', classes: ['a']).animation, isNull);
      expect(s.styleFor(tag: 'g', classes: ['b']).animation, isNotNull);
    });

    test('ms 단위, 개별 속성, 반복 횟수, reverse·alternate-reverse', () {
      final s = parsePetCss(
        '.a{animation-name:q;animation-duration:500ms;animation-iteration-count:3;animation-direction:alternate-reverse;'
        'animation-timing-function:ease-in;animation-delay:250ms}',
      );
      final a = s.styleFor(tag: 'g', classes: ['a']).animation!;
      expect(a.duration, near(0.5));
      expect(a.delay, near(0.25));
      expect(a.iterations, 3);
      expect(a.direction, PetDirection.alternateReverse);
      expect(a.timing, PetTiming.easeIn);
    });

    test('animation 목록(쉼표)이면 첫 번째만 쓴다', () {
      final s = parsePetCss('.a{animation:p 1s linear, q 2s}');
      expect(s.styleFor(tag: 'g', classes: ['a']).animation!.name, 'p');
    });

    test('깨진 CSS는 예외 없이 빈 결과(정지 그림)', () {
      for (final bad in [
        '#a{animation:x 1s',
        '@keyframes x{0%{transform:rotate(',
        '}}}{{{',
        '@keyframes {',
        '#a{animation:x 1s}} @keyframes x{to{transform:rotate(10deg)}',
        '\u0000￿',
        '',
      ]) {
        final s = parsePetCss(bad);
        expect(s, isA<PetStyleSheet>(), reason: bad);
      }
      expect(parsePetCss('#a{animation:x 1s').styleFor(tag: 'g', id: 'a').animation, isNull);
    });

    test('길이가 0이거나 없으면 움직이지 않는다', () {
      final s = parsePetCss('.a{animation:q}.b{animation:q 0s}');
      expect(s.styleFor(tag: 'g', classes: ['a']).animation, isNull);
      expect(s.styleFor(tag: 'g', classes: ['b']).animation, isNull);
    });
  });

  group('timing-function', () {
    test('linear는 그대로, ease 계열은 CSS 3차 베지어', () {
      expect(PetTiming.linear.transform(0.3), near(0.3));
      for (final t in [PetTiming.ease, PetTiming.easeIn, PetTiming.easeOut, PetTiming.easeInOut]) {
        expect(t.transform(0), near(0));
        expect(t.transform(1), near(1));
      }
      expect(PetTiming.easeInOut.transform(0.5), closeTo(0.5, 1e-4));
      expect(PetTiming.easeIn.transform(0.25), lessThan(0.25));
      expect(PetTiming.easeOut.transform(0.25), greaterThan(0.25));
      // ease(0.25,0.1,0.25,1)의 x=0.5에서 y ≈ 0.8024
      expect(PetTiming.ease.transform(0.5), closeTo(0.8024, 1e-3));
    });

    test('cubic-bezier(...)도 읽고, steps 같은 모르는 값은 linear', () {
      final s = parsePetCss('.a{animation:q 1s cubic-bezier(0.42,0,0.58,1)}.b{animation:q 1s steps(4)}');
      expect(s.styleFor(tag: 'g', classes: ['a']).animation!.timing.transform(0.5), closeTo(0.5, 1e-4));
      expect(s.styleFor(tag: 'g', classes: ['b']).animation!.timing, PetTiming.linear);
    });
  });

  group('시간 샘플', () {
    final sheet = parsePetCss('''
      @keyframes fsway{0%,100%{transform:rotate(-7deg)}50%{transform:rotate(7deg)}}
      @keyframes spin{to{transform:rotate(360deg)}}
      @keyframes mote{0%,100%{opacity:0;transform:translate(0,0)}50%{opacity:1;transform:translate(6px,-18px)}}
      @keyframes hop{0%,100%{transform:scale(1) rotate(0)}30%{transform:scale(1.05) rotate(-2deg)}}
      @keyframes fade{50%{opacity:0.2}}
      @keyframes mix{0%{transform:rotate(90deg)}100%{transform:scale(2)}}
    ''');
    PetAnimation anim(String name, double dur, {PetTiming timing = PetTiming.linear, double delay = 0, double iterations = double.infinity, PetDirection direction = PetDirection.normal}) =>
        PetAnimation(name: name, duration: dur, timing: timing, delay: delay, iterations: iterations, direction: direction);

    test('키프레임 사이 보간(linear): 처음·중간·끝', () {
      final a = anim('fsway', 4);
      final k = sheet.keyframes['fsway']!;
      expect(samplePetAnimation(a, k, 0).transform!.rotationDeg, near(-7));
      expect(samplePetAnimation(a, k, 1).transform!.rotationDeg, near(0));
      expect(samplePetAnimation(a, k, 2).transform!.rotationDeg, near(7));
      expect(samplePetAnimation(a, k, 3).transform!.rotationDeg, near(0));
      expect(samplePetAnimation(a, k, 4).transform!.rotationDeg, near(-7)); // 다음 반복
    });

    test('0%가 없으면 원래 값(변환 없음)에서 시작: to{rotate(360deg)}', () {
      final k = sheet.keyframes['spin']!;
      final a = anim('spin', 40);
      expect(samplePetAnimation(a, k, 10).transform!.rotationDeg, near(90));
      expect(samplePetAnimation(a, k, 20).transform!.rotationDeg.abs(), near(180));
    });

    test('아주 짧은 시간(1e-320s 등)이나 아주 긴 경과 시간에도 던지지 않는다. 반복을 셀 수 없으면 정지', () {
      final k = sheet.keyframes['fsway']!;
      for (final (dur, t) in [(1e-320, 1.0), (5e-324, 0.5), (1e-300, 1e10), (1e-10, 1e10)]) {
        for (final dir in PetDirection.values) {
          final a = anim('fsway', dur, direction: dir);
          expect(() => samplePetAnimation(a, k, t), returnsNormally, reason: '$dur $t $dir');
        }
      }
      expect(samplePetAnimation(anim('fsway', 1e-320), k, 1).transform, isNull);
      expect(samplePetAnimation(anim('fsway', 1e-320, iterations: 3), k, 1).transform, isNull);
    });

    test('opacity와 translate를 같이', () {
      final k = sheet.keyframes['mote']!;
      final s = samplePetAnimation(anim('mote', 2), k, 0.5); // 25% → 0%과 50% 사이 절반
      expect(s.opacity, near(0.5));
      final (x, y) = apply(s.transform!, 0, 0);
      expect(x, near(3));
      expect(y, near(-9));
    });

    test('opacity만 있는 키프레임은 변환 없음(null), 빠진 끝은 원래 불투명도 1', () {
      final k = sheet.keyframes['fade']!;
      final s = samplePetAnimation(anim('fade', 2), k, 1);
      expect(s.transform, isNull);
      expect(s.opacity, near(0.2));
      expect(samplePetAnimation(anim('fade', 2), k, 0).opacity, near(1));
    });

    test('timing-function은 키프레임 구간마다 적용한다', () {
      final k = sheet.keyframes['fsway']!;
      final lin = samplePetAnimation(anim('fsway', 4), k, 0.5).transform!.rotationDeg;
      final eased = samplePetAnimation(anim('fsway', 4, timing: PetTiming.easeInOut), k, 0.5).transform!.rotationDeg;
      expect(lin, near(-3.5));
      expect(eased, lessThan(lin)); // 구간 앞쪽에서 더 느리다
      expect(samplePetAnimation(anim('fsway', 4, timing: PetTiming.easeInOut), k, 1).transform!.rotationDeg, closeTo(0, 1e-3));
    });

    test('음수 delay는 그만큼 앞에서 시작한다', () {
      final k = sheet.keyframes['fsway']!;
      final s = samplePetAnimation(anim('fsway', 4, delay: -2), k, 0);
      expect(s.transform!.rotationDeg, near(7));
    });

    test('양수 delay 전과 유한 반복이 끝난 뒤는 원래 상태(변환 없음)', () {
      final k = sheet.keyframes['fsway']!;
      expect(samplePetAnimation(anim('fsway', 4, delay: 1), k, 0.5).transform, isNull);
      expect(samplePetAnimation(anim('fsway', 4, iterations: 2), k, 7).transform, isNotNull);
      expect(samplePetAnimation(anim('fsway', 4, iterations: 2), k, 8.5).transform, isNull);
    });

    test('alternate는 홀수 번째 반복을 거꾸로, reverse는 늘 거꾸로', () {
      final k = sheet.keyframes['spin']!;
      expect(samplePetAnimation(anim('spin', 4, direction: PetDirection.alternate), k, 1).transform!.rotationDeg, near(90));
      // 두 번째 반복(거꾸로)의 1초 지점: 270° = -90°
      expect(samplePetAnimation(anim('spin', 4, direction: PetDirection.alternate), k, 5).transform!.rotationDeg, near(-90));
      expect(samplePetAnimation(anim('spin', 4, direction: PetDirection.reverse), k, 1).transform!.rotationDeg, near(-90));
      expect(samplePetAnimation(anim('spin', 4, direction: PetDirection.alternateReverse), k, 5).transform!.rotationDeg, near(90));
    });

    test('scale과 rotate가 같이 있는 목록을 함수별로 보간', () {
      final k = sheet.keyframes['hop']!;
      final s = samplePetAnimation(anim('hop', 1), k, 0.15).transform!; // 0%→30% 절반
      expect(s.scaleX, closeTo(1.025, 1e-6));
      expect(s.rotationDeg, near(-1));
    });

    test('함수 종류가 다르면 행렬로 보간한다(끝값은 정확)', () {
      final k = sheet.keyframes['mix']!;
      final end = samplePetAnimation(anim('mix', 1, iterations: 1), k, 0.999999).transform!;
      expect(end.a, closeTo(2, 1e-4));
      expect(end.b, closeTo(0, 1e-4));
      final start = samplePetAnimation(anim('mix', 1), k, 0).transform!;
      expect(start.rotationDeg, near(90));
    });

    test('없는 키프레임 이름은 null', () {
      expect(sheet.keyframes['nope'], isNull);
    });
  });
}
