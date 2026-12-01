// 다음·이전 대기 세션 단축키 Ctrl+Alt+J / Ctrl+Alt+K (DESIGN.md 8.1 "크게 보기 이동", 2026-12-01).
// 터미널에 포커스가 있어도, 분할 중에도 동작하고 터미널로는 아무것도 보내지 않는다.

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/api/types.dart';
import 'package:pitwall_app/i18n/ko.dart';

import '../widget_test.dart' show pumpApp, session;
import 'focus_split_test.dart' show connectFakeSocket, inputs, open, owned, panes, splitKey, windows;

Future<void> waitKey(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyEvent(key, platform: 'windows');
  await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
  await tester.pump();
}

void main() {
  testWidgets('터미널에 포커스가 있어도 Ctrl+Alt+J/K로 대기 세션을 오간다. 터미널로는 보내지 않는다', (tester) async {
    windows();
    final c = await pumpApp(
      tester,
      sessions: [
        owned('taga1111'),
        session('obsw2222', status: Status.needsInput),
        session('obsw3333', project: 'p2', workspace: r'C:\work\web', status: Status.needsInput),
      ],
    );
    final sent = connectFakeSocket(c);
    await open(tester, 'taga1111');
    expect(tester.testTextInput.hasAnyClients, isTrue, reason: '터미널이 포커스를 잡고 있다');

    await waitKey(tester, LogicalKeyboardKey.keyJ);
    expect(c.focusKey, 'obsw2222', reason: '지금 세션이 대기가 아니면 처음부터');
    expect(inputs(sent, 'taga1111'), isEmpty, reason: 'Ctrl+Alt+J를 claude로 보내지 않는다(Ctrl+J는 줄바꿈)');

    await waitKey(tester, LogicalKeyboardKey.keyJ);
    expect(c.focusKey, 'obsw3333', reason: '프로젝트와 상관없이 모든 대기 세션');
    await waitKey(tester, LogicalKeyboardKey.keyK);
    expect(c.focusKey, 'obsw2222');
  });

  testWidgets('분할 중에도 동작한다: 활성 칸을 그 세션으로', (tester) async {
    windows();
    final c = await pumpApp(tester, sessions: [owned('taga1111'), session('obsw2222', status: Status.needsInput)]);
    await open(tester, 'taga1111');
    await splitKey(tester);
    expect(panes, findsNWidgets(2));
    await waitKey(tester, LogicalKeyboardKey.keyJ);
    expect(c.focusKey, 'obsw2222');
    expect(panes, findsNWidgets(2), reason: '분할은 그대로');
  });

  testWidgets('대기 세션이 없으면 아무 일도 없다', (tester) async {
    windows();
    final c = await pumpApp(tester, sessions: [owned('taga1111'), owned('tagb2222')]);
    await open(tester, 'taga1111');
    await waitKey(tester, LogicalKeyboardKey.keyJ);
    expect(c.focusKey, 'taga1111');
  });

  test('탭 툴팁 안내는 실제로 되는 키를 말한다', () {
    expect(ko.focusTabHint, contains('Ctrl+Alt+J'));
    expect(ko.focusTabHint, contains('터미널 밖'));
  });
}
