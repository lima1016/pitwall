// 터미널 글자 입력을 Windows 엔진처럼 흉내 낸다 (DESIGN.md 11장 "한글 IME").
// 처리되지 않은 글자 키는 엔진이 텍스트 입력 버퍼에 덧붙이고 버퍼 전체를 updateEditingValue로 보낸다.
// 앱이 setEditingState로 버퍼를 비우면 그 뒤부터 빈 버퍼에 덧붙인다.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _Buffer {
  int clients = -1;
  int resets = 0;
  String text = '';
}

final _buffers = Expando<_Buffer>();

int _count(WidgetTester tester, String method) => tester.testTextInput.log.where((c) => c.method == method).length;

/// 엔진 입력 버퍼를 지금 연결·비우기 상태에 맞춘다.
_Buffer _buffer(WidgetTester tester) {
  var b = _buffers[tester.testTextInput];
  if (b == null) {
    // testTextInput은 테스트끼리 같은 객체라 테스트가 끝나면 버퍼를 버린다.
    b = _buffers[tester.testTextInput] = _Buffer();
    final input = tester.testTextInput;
    addTearDown(() => _buffers[input] = null);
  }
  final clients = _count(tester, 'TextInput.setClient');
  final resets = _count(tester, 'TextInput.setEditingState');
  if (b.clients != clients || b.resets != resets) {
    b
      ..clients = clients
      ..resets = resets
      ..text = (tester.testTextInput.editingState?['text'] as String?) ?? '';
  }
  return b;
}

/// 글자 키 하나를 누른다. 키 이벤트를 아무도 처리하지 않았으면 엔진처럼 텍스트 입력으로 글자를 넘긴다.
Future<void> typeKey(WidgetTester tester, LogicalKeyboardKey key, String char) async {
  final handled = await tester.sendKeyEvent(key, platform: 'windows');
  if (!handled && tester.testTextInput.hasAnyClients) {
    final b = _buffer(tester);
    b.text += char;
    tester.testTextInput.updateEditingValue(
      TextEditingValue(text: b.text, selection: TextSelection.collapsed(offset: b.text.length)),
    );
  }
  await tester.pump();
}
