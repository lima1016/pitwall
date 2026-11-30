// 펫 SVG 검사와 정리 (DESIGN.md 8.1 "펫 (앱)" 보안).
// 크기·인코딩·DOCTYPE/ENTITY·svg 요소·미리 파싱을 모두 통과해야 받는다.
// 그리기 전에 문서 밖을 가리키는 href는 지운다. flutter_svg는 스크립트를 실행하지 않는다.

import 'dart:convert';
import 'dart:isolate';

import 'package:vector_graphics_compiler/vector_graphics_compiler.dart' as vgc;

import '../i18n/ko.dart';

const maxPetSvgBytes = 512 * 1024;

enum PetSvgProblem { tooLarge, notUtf8, doctype, notSvg, broken, unreadable }

class PetSvgException implements Exception {
  const PetSvgException(this.problem);
  final PetSvgProblem problem;

  String get message => switch (problem) {
    PetSvgProblem.tooLarge => Ko.petErrTooLarge,
    PetSvgProblem.notUtf8 => Ko.petErrNotUtf8,
    PetSvgProblem.doctype => Ko.petErrDoctype,
    PetSvgProblem.notSvg => Ko.petErrNotSvg,
    PetSvgProblem.broken => Ko.petErrBroken,
    PetSvgProblem.unreadable => Ko.petErrUnreadable,
  };

  @override
  String toString() => message;
}

final _doctype = RegExp(r'<!\s*(DOCTYPE|ENTITY)', caseSensitive: false);
final _svgTag = RegExp(r'<(\w+:)?svg[\s>/]', caseSensitive: false);

// href="…", xlink:href='…' (대소문자 무시, = 앞뒤 공백 허용).
final _href = RegExp(r'''\s(?:[\w-]+:)?href\s*=\s*("[^"]*"|'[^']*')''', caseSensitive: false);
final _safeImage = RegExp(r'^data:image/(png|jpe?g|gif|webp|bmp)[;,]', caseSensitive: false);

/// 문서 안 참조(`#id`)와 `data:image/…`만 남기고 나머지 href 속성은 통째로 지운다.
String sanitizePetSvg(String svg) => svg.replaceAllMapped(_href, (m) {
  final quoted = m.group(1)!;
  final value = quoted.substring(1, quoted.length - 1).trim();
  if (value.startsWith('#') || _safeImage.hasMatch(value)) return m.group(0)!;
  return ' ';
});

/// 검사를 통과하면 정리된 SVG 글자를 돌려주고, 아니면 [PetSvgException].
/// 파싱은 UI가 멈추지 않게 별도 isolate에서 한다.
Future<String> checkPetSvg(List<int> bytes) async {
  if (bytes.length > maxPetSvgBytes) throw const PetSvgException(PetSvgProblem.tooLarge);
  final String text;
  try {
    text = const Utf8Decoder(allowMalformed: false).convert(bytes);
  } on FormatException {
    throw const PetSvgException(PetSvgProblem.notUtf8);
  }
  final body = text.startsWith('﻿') ? text.substring(1) : text;
  if (body.contains('\u0000')) throw const PetSvgException(PetSvgProblem.notUtf8);
  if (_doctype.hasMatch(body)) throw const PetSvgException(PetSvgProblem.doctype);
  if (!_svgTag.hasMatch(body)) throw const PetSvgException(PetSvgProblem.notSvg);
  final clean = sanitizePetSvg(body);
  final ok = await Isolate.run(() => petSvgParses(clean));
  if (!ok) throw const PetSvgException(PetSvgProblem.broken);
  return clean;
}

/// flutter_svg와 같은 파서(`vector_graphics_compiler`)로 읽어 본다. 크기(viewBox/width·height)가
/// 없으면 flutter_svg도 그리지 못하므로 실패다. 네이티브 경로 최적화는 끈다(그리기 결과와 무관).
bool petSvgParses(String svg) {
  try {
    vgc.encodeSvg(
      xml: svg,
      debugName: 'pet',
      enableClippingOptimizer: false,
      enableMaskingOptimizer: false,
      enableOverdrawOptimizer: false,
    );
    return true;
  } on Object {
    return false;
  }
}
