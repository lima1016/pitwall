// 앱 창과 Windows 알림 (DESIGN.md 8.1 "알림 (앱)" 구현).
// Windows 런너(windows/runner/desktop_channel.cpp)가 Win32를 부르고 메서드 채널 `pitwall/desktop`으로 연다.
// 알림 패키지(플러그인)를 쓰지 않는 이유는 DESIGN.md 13장. 판단 로직은 이 인터페이스만 안다.

import 'package:flutter/services.dart';

import 'notify_rules.dart';

abstract interface class DesktopShell {
  /// 앱 창이 맨 앞(활성)이고 최소화되지 않았는지. 모르면 false(알리는 쪽으로).
  Future<bool> isForeground();

  Future<void> setTitle(String title);

  /// 작업 표시줄 아이콘 깜빡임. 창이 앞으로 오면 저절로 멈춘다.
  Future<void> flash();

  /// 창을 앞으로 가져온다 (최소화돼 있으면 복원).
  Future<void> bringToFront();

  Future<void> notify(ToastSpec toast);

  /// 사용자가 알림을 눌렀을 때. key는 [ToastSpec.key] (묶음이면 null).
  void setClickHandler(void Function(String? key) handler);
}

/// 런너의 메서드 채널. 채널이 없거나(테스트, 다른 OS) 오류가 나도 던지지 않는다.
class ChannelDesktopShell implements DesktopShell {
  ChannelDesktopShell([MethodChannel? channel]) : _channel = channel ?? const MethodChannel(channelName);

  static const channelName = 'pitwall/desktop';

  final MethodChannel _channel;

  Future<T?> _call<T>(String method, [Object? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<bool> isForeground() async => await _call<bool>('isForeground') ?? false;

  @override
  Future<void> setTitle(String title) => _call<void>('setTitle', {'title': title});

  @override
  Future<void> flash() => _call<void>('flash');

  @override
  Future<void> bringToFront() => _call<void>('bringToFront');

  @override
  Future<void> notify(ToastSpec toast) =>
      _call<void>('notify', {'key': toast.key, 'title': toast.title, 'body': toast.body});

  @override
  void setClickHandler(void Function(String? key) handler) {
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'notificationClicked') return null;
      final args = call.arguments;
      final key = args is Map ? args['key'] : null;
      handler(key is String && key.isNotEmpty ? key : null);
      return null;
    });
  }
}
