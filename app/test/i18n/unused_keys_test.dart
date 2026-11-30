// 사전(Strings/KoStrings/EnStrings)에는 화면이 실제로 쓰는 키만 둔다. 테스트에서만 쓰는 키도 남기지 않는다.
// lib/i18n/ 밖의 lib/ 코드에서 `.키`로 한 번도 읽지 않는 키를 찾는다.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Strings의 모든 키는 lib/(사전 밖)에서 쓰인다', () {
    final decl = RegExp(r'^\s+(?:String|bool|int)(?: get)? ([a-zA-Z0-9_]+)\s*[;(]', multiLine: true);
    final keys = {for (final m in decl.allMatches(File('lib/i18n/strings.dart').readAsStringSync())) m.group(1)!};
    expect(keys, isNotEmpty);
    final src = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.dart') && !f.path.replaceAll(r'\', '/').startsWith('lib/i18n/')) f.readAsStringSync(),
    ].join('\n');
    final unused = [
      for (final k in keys.toList()..sort())
        if (!RegExp('\\.$k\\b').hasMatch(src)) k,
    ];
    expect(unused, isEmpty, reason: '안 쓰는 키는 strings.dart·ko.dart·en.dart에서 지운다');
  });
}
