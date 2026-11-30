// 화면 문구는 사전에만 둔다 (DESIGN.md 8.1 "언어"). lib/ 아래에서 주석이 아닌 문자열 리터럴에 한글이 있으면
// 그 문구는 영어로 바뀌지 않는다. 한국어 사전(lib/i18n/ko.dart)만 예외다. 주석의 한글은 괜찮다.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final _hangul = RegExp(r'[ᄀ-ᇿㄱ-ㆎ가-힣]');

/// Dart 소스에서 문자열 리터럴 안의 한글 위치(줄 번호)를 찾는다. 주석은 건너뛴다.
/// 보간(`${...}`) 안의 코드도 문자열 안으로 본다(그 안에 한글 리터럴이 있으면 어차피 잡혀야 한다).
List<int> hangulInStrings(String src) {
  final hits = <int>[];
  var line = 1;
  var i = 0;
  final n = src.length;
  void advance(int k) {
    for (var j = 0; j < k && i < n; j++, i++) {
      if (src.codeUnitAt(i) == 0x0A) line++;
    }
  }

  bool at(String s) => src.startsWith(s, i);

  while (i < n) {
    if (at('//')) {
      while (i < n && src[i] != '\n') {
        i++;
      }
      continue;
    }
    if (at('/*')) {
      var depth = 0;
      while (i < n) {
        if (at('/*')) {
          depth++;
          advance(2);
        } else if (at('*/')) {
          depth--;
          advance(2);
          if (depth == 0) break;
        } else {
          advance(1);
        }
      }
      continue;
    }
    final raw = src[i] == 'r' && i + 1 < n && (src[i + 1] == "'" || src[i + 1] == '"');
    final q = raw ? i + 1 : i;
    if (q < n && (src[q] == "'" || src[q] == '"')) {
      // 앞 글자가 식별자의 일부면(예: 변수 이름 끝의 r) 문자열이 아니다.
      if (raw && i > 0 && RegExp(r'[A-Za-z0-9_$]').hasMatch(src[i - 1])) {
        advance(1);
        continue;
      }
      final quote = src[q];
      final triple = src.startsWith(quote * 3, q);
      final close = triple ? quote * 3 : quote;
      advance(q - i + close.length);
      while (i < n) {
        if (!raw && src[i] == r'\') {
          advance(2);
          continue;
        }
        if (at(close)) {
          advance(close.length);
          break;
        }
        if (!triple && src[i] == '\n') break; // 닫히지 않은 줄 (있을 수 없지만 무한 루프 방지)
        if (_hangul.hasMatch(src[i])) hits.add(line);
        advance(1);
      }
      continue;
    }
    advance(1);
  }
  return hits.toSet().toList()..sort();
}

void main() {
  test('스캐너: 주석의 한글은 무시하고 문자열 안의 한글만 잡는다', () {
    final src = [
      r'// 주석 한글',
      r'/* 블록 /* 중첩 */ 주석 */',
      r"final a = 'english'; // 끝 주석 한글",
      r'final b = "한글";',
      r"final c = r'원시 \';",
      r"final d = '''",
      r'여러 줄',
      r"''';",
      r"final e = 'it\'s 한';",
      r"final f = '$name ${x ? 'a' : 'b'}'; // 보간 뒤 주석 한글",
    ].join('\n');
    expect(hangulInStrings(src), [4, 5, 7, 9]);
  });

  test('lib/ 아래 주석이 아닌 문자열 리터럴에 한글이 없다 (한국어 사전 ko.dart만 예외)', () {
    final allowed = {'lib/i18n/ko.dart'};
    final found = <String>[];
    final files = Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'));
    for (final f in files) {
      final path = f.path.replaceAll(r'\', '/');
      if (allowed.contains(path)) continue;
      for (final line in hangulInStrings(f.readAsStringSync())) {
        found.add('$path:$line');
      }
    }
    expect(found, isEmpty, reason: '화면 문구는 lib/i18n/ 사전에 두고 L.키로 읽는다');
  });
}
