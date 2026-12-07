// 메서드 채널 `pitwall/desktop`. 런너 대신 가짜 핸들러로 본다.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/notify/desktop_shell.dart';
import 'package:pitwall_app/notify/notify_rules.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(ChannelDesktopShell.channelName);
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  List<MethodCall> mockRunner({bool foreground = false}) {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'isForeground' ? foreground : null;
    });
    return calls;
  }

  test('보내는 값: 제목, 깜빡임, 앞으로, 알림(key, title, body)', () async {
    final calls = mockRunner(foreground: true);
    final shell = ChannelDesktopShell();
    expect(await shell.isForeground(), isTrue);
    await shell.setTitle('pitwall (2)');
    await shell.flash();
    await shell.bringToFront();
    await shell.notify(const ToastSpec(key: 'tag-1', title: 'app · tag-1', body: '입력을 기다립니다'));
    await shell.notify(const ToastSpec(key: null, title: '세션 2개를 확인하세요', body: 'a, b'));
    expect(calls.map((c) => c.method), ['isForeground', 'setTitle', 'flash', 'bringToFront', 'notify', 'notify']);
    expect(calls[1].arguments, {'title': 'pitwall (2)'});
    expect(calls[4].arguments, {'key': 'tag-1', 'title': 'app · tag-1', 'body': '입력을 기다립니다'});
    expect(calls[5].arguments, {'key': null, 'title': '세션 2개를 확인하세요', 'body': 'a, b'});
  });

  test('런너에 채널이 없거나 오류를 내도 던지지 않는다. 앞에 있는지 모르면 false(알린다)', () async {
    final shell = ChannelDesktopShell();
    expect(await shell.isForeground(), isFalse);
    await shell.setTitle('x');
    await shell.notify(const ToastSpec(key: 'k', title: 't', body: 'b'));

    messenger.setMockMethodCallHandler(channel, (call) async => throw PlatformException(code: 'boom'));
    expect(await shell.isForeground(), isFalse);
    await shell.flash();
  });

  test('트레이 메뉴: 글자·체크를 보내고, 런너가 보낸 trayMuteToggled를 넘긴다. 알림 클릭 처리기와 같이 산다 (#271)', () async {
    final calls = mockRunner();
    final shell = ChannelDesktopShell();
    await shell.setTrayMenu(mute: '알림 끄기', quit: '종료', muted: true);
    expect(calls.single.method, 'setTrayMenu');
    expect(calls.single.arguments, {'mute': '알림 끄기', 'quit': '종료', 'muted': true});

    var toggled = 0;
    final clicked = <String?>[];
    shell.setClickHandler(clicked.add);
    shell.setMuteHandler(() => toggled++);
    Future<void> send(String method, [Object? args]) => messenger.handlePlatformMessage(
      ChannelDesktopShell.channelName,
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
      (_) {},
    );
    await send('trayMuteToggled');
    await send('notificationClicked', {'key': 'tag-1'});
    expect(toggled, 1);
    expect(clicked, ['tag-1']);
  });

  test('런너가 보낸 notificationClicked를 key와 함께 넘긴다. key가 없거나 비면 null', () async {
    final shell = ChannelDesktopShell();
    final clicked = <String?>[];
    shell.setClickHandler(clicked.add);
    Future<void> send(Object? args) => messenger.handlePlatformMessage(
      ChannelDesktopShell.channelName,
      const StandardMethodCodec().encodeMethodCall(MethodCall('notificationClicked', args)),
      (_) {},
    );
    await send({'key': 'tag-1'});
    await send({'key': ''});
    await send(null);
    await messenger.handlePlatformMessage(
      ChannelDesktopShell.channelName,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('somethingElse')),
      (_) {},
    );
    expect(clicked, ['tag-1', null, null]);
  });
}
