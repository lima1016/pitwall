// 커스텀 제목 표시줄의 창 명령 (DESIGN.md 8.1 "M6.0 UI 개편" 창 = 상단 바). 런너 대신 가짜 핸들러로 본다.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/notify/desktop_shell.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(WindowChrome.channelName);
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  List<MethodCall> mockRunner({bool maximized = false}) {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'isMaximized' ? maximized : null;
    });
    return calls;
  }

  test('알림 채널과 다른 채널을 쓴다 (앱 쪽 핸들러가 하나씩이라 겹치지 않게)', () {
    expect(WindowChrome.channelName, isNot(ChannelDesktopShell.channelName));
  });

  test('창 명령: 끌기, 위로 크기 조절, 최소화, 최대화 전환, 닫기', () async {
    final calls = mockRunner();
    final chrome = WindowChrome();
    addTearDown(chrome.dispose);
    await chrome.drag();
    await chrome.resizeTop();
    await chrome.minimize();
    await chrome.toggleMaximize();
    await chrome.close();
    expect(calls.map((c) => c.method), ['drag', 'resizeTop', 'minimize', 'toggleMaximize', 'close']);
  });

  test('처음 최대화 상태를 묻고, 런너가 알리면 바뀐다', () async {
    mockRunner(maximized: true);
    final chrome = WindowChrome();
    addTearDown(chrome.dispose);
    expect(chrome.maximized, isFalse);
    var notified = 0;
    chrome.addListener(() => notified++);
    await chrome.init();
    expect(chrome.maximized, isTrue);
    expect(notified, 1);

    await messenger.handlePlatformMessage(
      WindowChrome.channelName,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('maximizedChanged', {'maximized': false})),
      (_) {},
    );
    expect(chrome.maximized, isFalse);
    expect(notified, 2);
  });

  test('런너가 없어도(테스트, 다른 OS) 던지지 않는다', () async {
    final chrome = WindowChrome();
    addTearDown(chrome.dispose);
    await chrome.init();
    await chrome.drag();
    await chrome.close();
    expect(chrome.maximized, isFalse);
  });
}
