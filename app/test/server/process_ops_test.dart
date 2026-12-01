// pid의 이미지 이름은 콘솔 프로그램(tasklist) 대신 런너 채널 `pitwall/desktop`의
// `processImageName`으로 받는다 (DESIGN.md 7.2 "자식 프로세스 창"). 런너 대신 가짜 핸들러로 본다.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pitwall_app/notify/desktop_shell.dart';
import 'package:pitwall_app/server/process_ops.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(ChannelDesktopShell.channelName);
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  List<MethodCall> mockRunner(Object? Function(MethodCall call) reply) {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return reply(call);
    });
    return calls;
  }

  test('같은 채널로 pid를 보내고 런너가 돌려준 이미지 이름을 쓴다', () async {
    final calls = mockRunner((_) => 'pitwall.exe');
    expect(await const SystemProcessOps().imageName(4242), 'pitwall.exe');
    expect(calls.single.method, 'processImageName');
    expect(calls.single.arguments, {'pid': 4242});
  });

  test('전체 경로가 와도 파일 이름만 쓴다', () async {
    mockRunner((_) => r'C:\apps\pitwall\pitwall.exe');
    expect(await const SystemProcessOps().imageName(1), 'pitwall.exe');
  });

  test('프로세스가 없으면(null·빈 값) null', () async {
    mockRunner((_) => null);
    expect(await const SystemProcessOps().imageName(1), isNull);
    mockRunner((_) => '');
    expect(await const SystemProcessOps().imageName(1), isNull);
  });

  test('런너에 메서드가 없거나 오류를 내도 던지지 않고 null (죽이지 않는 쪽)', () async {
    expect(await const SystemProcessOps().imageName(1), isNull);
    messenger.setMockMethodCallHandler(channel, (call) async => throw PlatformException(code: 'boom'));
    expect(await const SystemProcessOps().imageName(1), isNull);
  });

  test('서버 메모리는 processMemory로 pid를 보내고 받은 바이트 수를 쓴다', () async {
    final calls = mockRunner((_) => 12345);
    expect(await const SystemProcessOps().processMemory(4242), 12345);
    expect(calls.single.method, 'processMemory');
    expect(calls.single.arguments, {'pid': 4242});
  });

  test('메모리를 못 재면(null·메서드 없음·오류) null', () async {
    mockRunner((_) => null);
    expect(await const SystemProcessOps().processMemory(1), isNull);
    messenger.setMockMethodCallHandler(channel, null);
    expect(await const SystemProcessOps().processMemory(1), isNull);
    messenger.setMockMethodCallHandler(channel, (call) async => throw PlatformException(code: 'boom'));
    expect(await const SystemProcessOps().processMemory(1), isNull);
  });
}
