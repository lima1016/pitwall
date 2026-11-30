// 펫 SVG 검사와 정리 (DESIGN.md 8.1 "펫 (앱)" 보안).
// 크기(가져오기는 설정 상한, 불러오기는 절대 상한 20MB)·인코딩·DOCTYPE/ENTITY·svg 요소·미리 파싱을 모두 통과해야 받는다.
// 그리기 전에 문서 밖을 가리키는 href는 지운다. flutter_svg는 스크립트를 실행하지 않는다.

import 'dart:convert';
import 'dart:isolate';

import 'package:vector_graphics_compiler/vector_graphics_compiler.dart' as vgc;

import '../i18n/ko.dart';

/// 펫 SVG 하나의 절대 상한(20MB). 설정(`max_svg_kb`)이 무엇이든 이보다 큰 파일은 읽지 않는다.
/// 불러오기(이미 가져온 파일)는 이 값만 본다. 가져오기는 사용자가 고른 더 작은 값을 쓴다.
const petSvgHardLimitBytes = 20 * 1024 * 1024;

/// [maxBytes]를 절대 상한 안으로.
int effectivePetSvgLimit(int maxBytes) => maxBytes.clamp(0, petSvgHardLimitBytes);

enum PetSvgProblem { tooLarge, notUtf8, doctype, notSvg, broken, unreadable }

class PetSvgException implements Exception {
  const PetSvgException(this.problem, {this.limitBytes = petSvgHardLimitBytes});
  final PetSvgProblem problem;

  /// [PetSvgProblem.tooLarge]일 때 넘은 상한.
  final int limitBytes;

  String get message => switch (problem) {
    PetSvgProblem.tooLarge => Ko.petErrTooLarge(
      Ko.petSvgSize(limitBytes),
      canRaise: limitBytes < petSvgHardLimitBytes,
    ),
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
/// [maxBytes]는 절대 상한([petSvgHardLimitBytes])을 넘을 수 없다.
/// 크기 검사 뒤의 디코딩·정규식·파싱은 수 MB 파일에서도 UI가 멈추지 않게 모두 별도 isolate에서 한다.
Future<String> checkPetSvg(List<int> bytes, {int maxBytes = petSvgHardLimitBytes}) async {
  final limit = effectivePetSvgLimit(maxBytes);
  if (bytes.length > limit) throw PetSvgException(PetSvgProblem.tooLarge, limitBytes: limit);
  final (clean, problem) = await Isolate.run(() => _checkSync(bytes));
  if (problem != null) throw PetSvgException(problem);
  return clean!;
}

(String?, PetSvgProblem?) _checkSync(List<int> bytes) {
  final String text;
  try {
    text = const Utf8Decoder(allowMalformed: false).convert(bytes);
  } on FormatException {
    return (null, PetSvgProblem.notUtf8);
  }
  final body = text.startsWith('﻿') ? text.substring(1) : text;
  if (body.contains('\u0000')) return (null, PetSvgProblem.notUtf8);
  if (_doctype.hasMatch(body)) return (null, PetSvgProblem.doctype);
  if (!_svgTag.hasMatch(body)) return (null, PetSvgProblem.notSvg);
  final clean = sanitizePetSvg(body);
  if (!petSvgParses(clean)) return (null, PetSvgProblem.broken);
  return (clean, null);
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
