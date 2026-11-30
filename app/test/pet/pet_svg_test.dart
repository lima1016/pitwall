// 펫 SVG 검사·정리 (DESIGN.md 8.1 "펫 (앱)" 보안).

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/pet/pet_svg.dart';

const ok = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><circle cx="5" cy="5" r="4" fill="#f00"/></svg>';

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

Future<PetSvgProblem?> problemOf(List<int> bytes) async {
  try {
    await checkPetSvg(bytes);
    return null;
  } on PetSvgException catch (e) {
    return e.problem;
  }
}

void main() {
  test('정상 SVG는 통과하고 정리된 글자를 돌려준다', () async {
    expect(await checkPetSvg(utf8.encode(ok)), ok);
  });

  test('512KB를 넘으면 거절 (경계 포함)', () async {
    final pad = maxPetSvgBytes - utf8.encode(ok).length;
    final exact = utf8.encode(ok.replaceFirst('<circle', '${' ' * pad}<circle'));
    expect(exact.length, maxPetSvgBytes);
    expect(await problemOf(exact), isNull);
    expect(await problemOf([...exact, 32]), PetSvgProblem.tooLarge);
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

  test('내장 펫 SVG는 검사를 통과한다', () async {
    final bytes = File('assets/pets/default.svg').readAsBytesSync();
    expect(bytes.length, lessThan(8 * 1024));
    expect(await problemOf(bytes), isNull);
  });
}
