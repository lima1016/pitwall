// 펫 SVG 검사·정리.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/i18n/ko.dart';
import 'package:pitwall_app/pet/pet_anim.dart';
import 'package:pitwall_app/pet/pet_settings.dart';
import 'package:pitwall_app/pet/pet_svg.dart';

const ok =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><circle cx="5" cy="5" r="4" fill="#f00"/></svg>';

const png1x1 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

/// 이 테스트 안에서 만든 HttpClient 수. 외부 URL을 읽으려 하면 늘어난다.
class CountingHttp extends HttpOverrides {
  int created = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    created++;
    return super.createHttpClient(context);
  }
}

Future<PetSvgProblem?> problemOf(List<int> bytes, {int? maxBytes}) async {
  try {
    await (maxBytes == null ? checkPetSvg(bytes) : checkPetSvg(bytes, maxBytes: maxBytes));
    return null;
  } on PetSvgException catch (e) {
    return e.problem;
  }
}

/// 정확히 [size] 바이트인 정상 SVG (공백으로 채운다).
List<int> svgOfSize(int size) {
  final pad = size - utf8.encode(ok).length;
  return utf8.encode(ok.replaceFirst('<circle', '${' ' * pad}<circle'));
}

void main() {
  test('정상 SVG는 통과하고 정리된 글자를 돌려준다', () async {
    expect(await checkPetSvg(utf8.encode(ok)), ok);
  });

  test('정한 상한과 정확히 같으면 통과, 1바이트 넘으면 거절', () async {
    for (final limit in [512 * 1024, 2 * 1024 * 1024]) {
      final exact = svgOfSize(limit);
      expect(exact.length, limit);
      expect(await problemOf(exact, maxBytes: limit), isNull);
      expect(await problemOf([...exact, 32], maxBytes: limit), PetSvgProblem.tooLarge);
    }
  });

  test('상한을 주지 않거나 절대 상한보다 크게 줘도 20MB를 넘으면 거절', () async {
    final over = List<int>.filled(petSvgHardLimitBytes + 1, 32);
    expect(await problemOf(over), PetSvgProblem.tooLarge);
    expect(await problemOf(over, maxBytes: petSvgHardLimitBytes * 4), PetSvgProblem.tooLarge);
  });

  test('절대 상한과 정확히 같은 큰 SVG도 검사(파싱 포함)를 통과한다', () async {
    expect(await problemOf(svgOfSize(petSvgHardLimitBytes)), isNull);
  });

  test('큰 SVG를 검사하는 동안에도 이 isolate(UI)의 타이머가 돈다', () async {
    // 디코딩·파싱이 이 isolate에서 돌면 그동안 타이머가 하나도 돌지 못한다.
    final bytes = svgOfSize(petSvgHardLimitBytes);
    var ticks = 0;
    final timer = Timer.periodic(const Duration(milliseconds: 5), (_) => ticks++);
    final sw = Stopwatch()..start();
    await checkPetSvg(bytes);
    sw.stop();
    timer.cancel();
    final ms = sw.elapsedMilliseconds;
    // 막혔으면 거의 0번이다. Windows 타이머는 15.6ms 단위이고 전체 테스트가 함께 돌면 더 늦으므로
    // 50ms에 한 번 이상이면 돈 것으로 본다 (5ms의 1/4로 잡으면 부하에 따라 실패했다).
    if (ms >= 100) {
      expect(ticks, greaterThanOrEqualTo(ms ~/ 50), reason: '$ms ms 동안 $ticks번');
    }
  });

  // #31: 상한은 20MB 고정. 넘으면 "최대 20MB"를 알린다(상한을 올리라는 안내는 없다).
  test('20MB를 넘으면 거절하고 오류 문구에 최대 20MB', () async {
    final over = List<int>.filled(petSvgHardLimitBytes + 1, 32);
    try {
      await checkPetSvg(over);
      fail('거절해야 한다');
    } on PetSvgException catch (e) {
      expect(e.limitBytes, petSvgHardLimitBytes);
      expect(e.message, ko.petErrTooLarge('20MB'));
      expect(e.message, contains('20MB'));
    }
    // 상한보다 큰 값을 넘겨도 20MB로 자른다.
    try {
      await checkPetSvg(over, maxBytes: 1 << 40);
      fail('거절해야 한다');
    } on PetSvgException catch (e) {
      expect(e.limitBytes, petSvgHardLimitBytes);
    }
  });

  test('크기 표시: KB와 MB', () {
    expect(ko.petSvgSize(512 * 1024), '512KB');
    expect(ko.petSvgSize(2 * 1024 * 1024), '2MB');
    expect(ko.petSvgSize(20 * 1024 * 1024), '20MB');
    expect(ko.petImportHint('5MB'), contains('5MB'));
  });

  test('UTF-8이 아니면, svg 요소가 없으면, XML이 깨졌으면 거절', () async {
    expect(await problemOf([0xff, 0xfe, 0x00, 0x3c]), PetSvgProblem.notUtf8);
    expect(await problemOf(utf8.encode('<html><body/></html>')), PetSvgProblem.notSvg);
    expect(await problemOf(utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"><circle')), PetSvgProblem.broken);
    // 크기(viewBox/width·height)가 없으면 flutter_svg도 그리지 못하므로 거절한다.
    expect(await problemOf(utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"><rect/></svg>')), PetSvgProblem.broken);
    expect(await problemOf(utf8.encode('')), PetSvgProblem.notSvg);
  });

  test('DOCTYPE·ENTITY(엔티티 확장)는 거절', () async {
    const bomb =
        '<?xml version="1.0"?><!DOCTYPE svg [<!ENTITY a "aaaaaaaa"><!ENTITY b "&a;&a;&a;&a;">]>'
        '<svg xmlns="http://www.w3.org/2000/svg"><text>&b;</text></svg>';
    expect(await problemOf(utf8.encode(bomb)), PetSvgProblem.doctype);
    expect(await problemOf(utf8.encode('<!entity x "y"><svg/>')), PetSvgProblem.doctype);
  });

  test('BOM은 건너뛴다', () async {
    expect(await problemOf([0xEF, 0xBB, 0xBF, ...utf8.encode(ok)]), isNull);
  });

  group('sanitizePetSvg', () {
    test('http/https/file/상대 경로 href는 지우고 #참조와 data:image는 남긴다', () {
      const src =
          '<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 4 4">'
          '<defs><rect id="ok" width="1" height="1"/></defs>'
          '<image href="http://evil.example/a.png" width="1" height="1"/>'
          "<image xlink:href='https://evil.example/b.png'/>"
          '<image href = "file:///C:/Windows/win.ini"/>'
          '<use href="other.svg#x"/>'
          '<image HREF="//evil.example/c.png"/>'
          '<use xlink:href="#ok"/>'
          '<image width="1" height="1" href="data:image/png;base64,$png1x1"/>'
          '<image href="data:text/html;base64,AAAA"/>'
          '</svg>';
      final out = sanitizePetSvg(src);
      for (final bad in ['evil.example', 'file:', 'other.svg', 'text/html']) {
        expect(out.contains(bad), isFalse, reason: bad);
      }
      expect(out.contains('xlink:href="#ok"'), isTrue);
      expect(out.contains('data:image/png;base64,$png1x1'), isTrue);
      // 지운 뒤에도 그대로 파싱된다.
      expect(petSvgParses(out), isTrue);
    });

    test('외부 URL이 든 SVG를 검사·파싱해도 네트워크 요청이 없다', () async {
      const src =
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">'
          '<image href="http://127.0.0.1:9/x.png" width="10" height="10"/>'
          '<rect width="10" height="10" fill="url(http://127.0.0.1:9/p.svg#g)"/></svg>';
      final http = CountingHttp();
      await HttpOverrides.runWithHttpOverrides(() async {
        await checkPetSvg(utf8.encode(src));
        // 정리하지 않은 원본을 파서에 직접 넣어도 외부 URL을 읽지 않는다.
        expect(petSvgParses(src), isTrue);
      }, http);
      expect(http.created, 0);
    });
  });

  const svgFiles = {
    PetSlot.base: 'test/pet/fixtures/default.svg',
    PetSlot.working: 'test/pet/fixtures/default-working.svg',
    PetSlot.waiting: 'test/pet/fixtures/default-waiting.svg',
  };
  test('상태별 SVG 예제 3장은 검사를 통과한다', () async {
    for (final f in svgFiles.values) {
      final bytes = File(f).readAsBytesSync();
      expect(bytes.length, lessThan(8 * 1024), reason: f);
      expect(await problemOf(bytes), isNull, reason: f);
    }
  });

  test('예제 SVG의 각 동작이 Flutter에서 층을 나눈 뒤에도 재생된다', () async {
    const motions = {
      PetSlot.base: {'breathe', 'blink', 'flick'},
      PetSlot.working: {'bank', 'race'},
      PetSlot.waiting: {'tilt', 'wave', 'bounce'},
    };
    for (final slot in PetSlot.values) {
      final art = await preparePetArt(File(svgFiles[slot]!).readAsStringSync());
      final names = {
        for (final layer in art.layers)
          for (final link in layer.chain) link.animation.name,
      };
      expect(names, motions[slot], reason: slot.name);
    }
  });
}
