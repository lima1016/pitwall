// 움직이는 펫 SVG를 층으로 나누기 (DESIGN.md 8.1 "펫 (앱)" 움직이는 SVG).
// 작은 XML 토크나이저, 층 분리(요소 수·나머지 숨김·defs 정리), transform-origin과 중첩 체인,
// viewBox → 위젯 좌표, 층 상한, 지원 안 하는 경우 정지 그림.

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/pet/pet_affine.dart';
import 'package:pitwall_app/pet/pet_anim.dart';
import 'package:pitwall_app/pet/pet_svg.dart';
import 'package:pitwall_app/pet/pet_xml.dart';

import 'pet_fixtures.dart';

Matcher near(double v, [double eps = 1e-6]) => closeTo(v, eps);

int count(String haystack, String needle) => needle.allMatches(haystack).length;

void expectPoint((double, double) p, double x, double y, [double eps = 1e-6]) {
  expect(p.$1, near(x, eps));
  expect(p.$2, near(y, eps));
}

void main() {
  group('XML 토크나이저', () {
    test('요소 이름·속성·위치·자식, 주석·CDATA·처리 명령은 건너뛴다', () {
      const src = '<?xml version="1.0"?><!-- c --><svg viewBox="0 0 4 4"><g id=\'a\' class="x y"><rect/></g>'
          '<style><![CDATA[#a{}]]></style><svg:circle r="1"></svg:circle></svg>';
      final root = parsePetXml(src);
      expect(root.name, 'svg');
      expect(root.attr('viewBox'), '0 0 4 4');
      expect(root.children.map((c) => c.name), ['g', 'style', 'circle']);
      final g = root.children.first;
      expect(g.attr('id'), 'a');
      expect(g.classes, ['x', 'y']);
      expect(src.substring(g.start, g.end), '<g id=\'a\' class="x y"><rect/></g>');
      expect(g.children.single.selfClosing, isTrue);
      expect(root.children[1].innerText(src), '#a{}');
      expect(g.children.single.parent, g);
    });

    test('엔티티는 속성 값을 읽을 때 푼다', () {
      final root = parsePetXml('<svg><g style="a:&quot;b&quot;&amp;&#65;&#x42;"/></svg>');
      expect(root.children.single.attr('style'), 'a:"b"&AB');
    });

    test('깨진 XML은 FormatException', () {
      for (final bad in ['<svg><g></svg>', '<svg', '<svg><!-- </svg>', '<g/>', '<svg a="1></svg>', '', 'text']) {
        expect(() => parsePetXml(bad), throwsFormatException, reason: bad);
      }
    });
  });

  group('층 분리 (사용자 펫과 같은 구조의 합성 SVG)', () {
    final art = buildPetArt(animatedPetSvg);

    test('정적 층 + 움직이는 요소마다 한 층, 문서 순서', () {
      expect(art.animated, isTrue);
      expect(art.layers.map((l) => l.label), ['static', 'flower', 'kid0', 'kid1', 'mote', 'mote', 'flut']);
      expect(art.layers.first.chain, isEmpty);
    });

    test('중첩 요소는 바깥 애니메이션까지 체인으로(ring → kid, fall → flut)', () {
      List<String> chain(int i) => [for (final c in art.layers[i].chain) c.label];
      expect(chain(1), ['flower']);
      expect(chain(2), ['ring', 'kid0']);
      expect(chain(3), ['ring', 'kid1']);
      expect(chain(4), ['mote']);
      expect(chain(6), ['fall', 'flut']);
    });

    test('각 층은 자기 그림만 남기고 나머지 그림 요소는 지운다', () {
      final total = <String, int>{};
      for (final l in art.layers) {
        for (final tag in ['<use', '<image', '<circle', '<ellipse']) {
          total[tag] = (total[tag] ?? 0) + count(l.svg, tag);
        }
      }
      // 원본의 그림 요소 하나하나가 정확히 한 층에만 있다 (defs 안 plate 이미지는 쓰는 층에만).
      expect(total['<use'], 1);
      expect(total['<circle'], 2);
      expect(total['<ellipse'], 1);
      final s = art.layers.first.svg;
      expect(s, contains('<use href="#plate"'));
      expect(s, isNot(contains('<circle')));
      expect(s, isNot(contains('kid0img')));
      final flower = art.layers[1].svg;
      expect(flower, contains('flowerimg'));
      expect(flower, isNot(contains('<use')));
      expect(flower, contains('<style>')); // 구조(그룹·style)는 남는다
    });

    test('쓰지 않는 defs 항목은 층에서 뺀다 (plate는 쓰는 층에만, 그라디언트는 mote 층에만)', () {
      expect(art.layers[0].svg, contains('id="plate"'));
      expect(art.layers[1].svg, isNot(contains('id="plate"')));
      expect(art.layers[4].svg, contains('id="moteg"'));
      expect(art.layers[4].svg, isNot(contains('id="plate"')));
      expect(art.layers[1].svg, isNot(contains('id="moteg"')));
      for (final l in art.layers) {
        expect(l.svg, isNot(contains('id="unused"')));
      }
    });

    test('층 SVG는 모두 flutter_svg 파서로 읽힌다', () {
      for (final l in art.layers) {
        expect(petSvgParses(l.svg), isTrue, reason: l.label);
      }
    });

    test('원본(정리된 전체 SVG)도 그대로 갖고 있다 (애니메이션 줄이기용)', () {
      expect(art.svg, animatedPetSvg);
    });

    test('mote 인라인 style의 길이·delay가 층 애니메이션에 들어간다', () {
      final m = art.layers[4].chain.single;
      expect(m.animation.duration, near(8.2));
      expect(m.animation.delay, near(-8.5));
    });
  });

  group('기준점과 좌표', () {
    test('view-box 기준 transform-origin(px)은 회전해도 제자리', () {
      final art = buildPetArt(animatedPetSvg);
      final flower = art.layers[1];
      for (final t in [0.0, 0.7, 1.6, 2.9]) {
        final s = samplePetLayer(flower, t);
        expectPoint(s.matrix.applyTo(50, 50), 50, 50);
      }
      // 1.6초(3.2초 주기 절반)면 +7도
      expect(samplePetLayer(flower, 1.6).matrix.rotationDeg, near(7, 1e-3));
    });

    test('%와 키워드 기준점은 viewBox 크기 기준', () {
      final art = buildPetArt(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 100"><style>#a{transform-origin:50% 50%;'
        'animation:r 4s linear infinite}#b{transform-origin:right bottom;animation:r 4s linear infinite}'
        '@keyframes r{to{transform:rotate(360deg)}}</style>'
        '<g id="a"><rect width="10" height="10"/></g><g id="b"><rect width="10" height="10"/></g></svg>',
      );
      expectPoint(samplePetLayer(art.layers[0], 1).matrix.applyTo(100, 50), 100, 50);
      expectPoint(samplePetLayer(art.layers[1], 1).matrix.applyTo(200, 100), 200, 100);
    });

    test('기준점이 없으면 부모 좌표의 원점(0,0): 부모 변환을 거쳐 viewBox로 옮긴다', () {
      final art = buildPetArt(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100"><style>.s{animation:r 4s linear infinite}'
        '@keyframes r{to{transform:rotate(360deg)}}</style>'
        '<g transform="translate(30,40) scale(2)"><g class="s"><rect width="1" height="1"/></g></g></svg>',
      );
      final s = samplePetLayer(art.layers.single, 1); // 90도
      expectPoint(s.matrix.applyTo(30, 40), 30, 40);
      // 지역 (1,0) = viewBox (32,40) → 90도 돌면 지역 (0,1) = viewBox (30,42)
      expectPoint(s.matrix.applyTo(32, 40), 30, 42);
    });

    test('움직이는 요소 자신의 transform 속성은 CSS가 덮으므로 층에서 지우고 체인의 기본값으로 둔다', () {
      final art = buildPetArt(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100"><style>.f{animation:f 2s linear infinite}'
        '@keyframes f{50%{opacity:0}}.m{animation:m 2s linear infinite}@keyframes m{to{transform:translate(10px,0)}}</style>'
        '<g class="f" transform="translate(5,6)"><rect width="1" height="1"/></g>'
        '<g class="m" transform="translate(5,6)"><rect width="1" height="1"/></g></svg>',
      );
      for (final l in art.layers) {
        expect(l.svg, isNot(contains('translate(5,6)')));
      }
      // opacity만 움직이면 원래 transform이 그대로 적용된다
      final f = samplePetLayer(art.layers[0], 1);
      expect(f.opacity, near(0));
      expectPoint(f.matrix.applyTo(0, 0), 5, 6);
      // transform을 움직이면 원래 transform 대신 애니메이션 값 (반 주기: 5px)
      expectPoint(samplePetLayer(art.layers[1], 1).matrix.applyTo(0, 0), 5, 0);
    });

    test('중첩 체인: 바깥 회전 + 안쪽 이동이 합쳐진다, 불투명도는 곱한다', () {
      final art = buildPetArt(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100"><style>'
        '#o{transform-origin:50px 50px;animation:r 4s linear infinite}@keyframes r{to{transform:rotate(360deg)}}'
        '#i{animation:m 4s linear infinite}@keyframes m{50%{opacity:0.5;transform:translate(10px,0)}}</style>'
        '<g id="o"><g id="i"><rect x="50" y="10" width="1" height="1"/></g></g></svg>',
      );
      final s = samplePetLayer(art.layers.single, 2); // 바깥 180도, 안쪽 (10,0) 이동·0.5
      expect(s.opacity, near(0.5));
      // (50,10) → 안쪽 (60,10) → (50,50) 기준 180도 → (40,90)
      expectPoint(s.matrix.applyTo(50, 10), 40, 90, 1e-6);
    });

    test('viewBox → 위젯 좌표 (BoxFit.contain, 가운데)', () {
      PetAffine fit(String vb, double size) =>
          buildPetArt('<svg xmlns="http://www.w3.org/2000/svg" viewBox="$vb"><rect width="1" height="1"/></svg>')
              .viewToBox(size);
      expectPoint(fit('0 0 100 100', 50).applyTo(100, 100), 50, 50);
      expectPoint(fit('0 0 200 100', 100).applyTo(0, 0), 0, 25);
      expectPoint(fit('0 0 200 100', 100).applyTo(200, 100), 100, 75);
      expectPoint(fit('10 20 100 100', 100).applyTo(10, 20), 0, 0);
      // viewBox가 없으면 width/height
      final noVb = buildPetArt('<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20"><rect width="1" height="1"/></svg>');
      expectPoint(noVb.viewToBox(80).applyTo(40, 20), 80, 60);
    });
  });

  group('층 상한', () {
    test('넘는 요소는 정적 층으로 합쳐지고, 그림 요소는 빠짐없이 한 번씩', () {
      final art = buildPetArt(manyMotesSvg(40), maxLayers: 8);
      expect(art.layers.length, lessThanOrEqualTo(8));
      expect(art.layers.where((l) => l.chain.isNotEmpty).length, 7);
      expect(art.layers.last.chain, isEmpty);
      expect(art.layers.fold(0, (n, l) => n + count(l.svg, '<circle')), 40);
    });

    test('기본 상한은 16 (합성 장수를 줄인다, 성능 보고서 2026-12-02)', () {
      expect(petMaxLayers, 16);
      final art = buildPetArt(manyMotesSvg(60));
      expect(art.layers.length, 16);
    });
  });

  group('지원 안 하면 정지 그림(층 없음)', () {
    for (final (name, svg) in [
      ('style 없음', '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 4 4"><rect width="4" height="4"/></svg>'),
      ('깨진 CSS', wrap('#a{animation:r 1s', '<g id="a"><rect width="1" height="1"/></g>')),
      ('키프레임 없음', wrap('#a{animation:nope 1s infinite}', '<g id="a"><rect width="1" height="1"/></g>')),
      ('색만 바꾸는 키프레임', wrap('#a{animation:c 1s infinite}@keyframes c{to{fill:red}}', '<g id="a"><rect width="1" height="1"/></g>')),
      (
        'fill-box 기준 회전(기준 상자를 계산하지 않는다)',
        wrap('#a{transform-box:fill-box;transform-origin:center;animation:r 1s infinite}@keyframes r{to{transform:rotate(90deg)}}',
            '<g id="a"><rect width="1" height="1"/></g>'),
      ),
      (
        '읽을 수 없는 기준점',
        wrap('#a{transform-origin:2em 1em;animation:r 1s infinite}@keyframes r{to{transform:rotate(90deg)}}',
            '<g id="a"><rect width="1" height="1"/></g>'),
      ),
      (
        'use가 그려지는 요소를 가리킴',
        wrap('#a{animation:r 1s infinite}@keyframes r{to{transform:rotate(90deg)}}',
            '<g id="a"><rect id="r" width="1" height="1"/></g><use href="#r" x="2"/>'),
      ),
      (
        '중첩 svg 안의 요소',
        wrap('#a{animation:r 1s infinite}@keyframes r{to{transform:rotate(90deg)}}',
            '<svg viewBox="0 0 2 2" width="2" height="2"><g id="a"><rect width="1" height="1"/></g></svg>'),
      ),
      ('defs 안의 요소', wrap('#a{animation:r 1s infinite}@keyframes r{to{opacity:0}}', '<defs><g id="a"><rect width="1" height="1"/></g></defs><use href="#a"/>')),
      ('깨진 XML', '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 4 4"><style>#a{animation:r 1s}</style><g id="a"></svg>'),
    ]) {
      test(name, () {
        final art = buildPetArt(svg);
        expect(art.animated, isFalse);
        expect(art.layers, isEmpty);
        expect(art.svg, svg);
      });
    }

    test('fill-box여도 이동만 하면 기준점이 필요 없어 움직인다', () {
      final art = buildPetArt(wrap('#a{transform-box:fill-box;animation:m 1s infinite}@keyframes m{to{transform:translate(3px,0)}}',
          '<g id="a"><rect width="1" height="1"/></g>'));
      expect(art.animated, isTrue);
    });
  });

  group('preparePetArt (isolate)', () {
    test('층을 미리 파싱해 보고 하나라도 실패하면 정지 그림', () async {
      final good = await preparePetArt(animatedPetSvg);
      expect(good.layers.length, 7);
      final still = await preparePetArt(
        wrap('#a{animation:r 1s infinite}@keyframes r{to{opacity:0}}', '<g id="a"><rect width="1" height="1"/></g>'),
        verify: (_) => false,
      );
      expect(still.animated, isFalse);
    });
  });

  test('SVG transform 속성 파싱 (부모 좌표 계산에 쓴다)', () {
    expectPoint(parseSvgTransform('translate(30,40) scale(2)')!.applyTo(1, 0), 32, 40);
    expectPoint(parseSvgTransform('rotate(90 10 10)')!.applyTo(20, 10), 10, 20);
    expectPoint(parseSvgTransform('matrix(1 0 0 1 5 6)')!.applyTo(0, 0), 5, 6);
    expect(parseSvgTransform('wobble(3)'), isNull);
    expect(parseSvgTransform(null), PetAffine.identity);
  });
}

String wrap(String css, String body) =>
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><style>$css</style>$body</svg>';
