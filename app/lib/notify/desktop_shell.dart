// 앱 창과 Windows 알림.
// Windows 런너(windows/runner/desktop_channel.cpp)가 Win32를 부르고 메서드 채널 `pitwall/desktop`으로 연다.
// 알림 패키지(플러그인)를 쓰지 않는 이유는 DESIGN.md 13장. 판단 로직은 이 인터페이스만 안다.

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter/services.dart';

import '../diag/diag_recorder.dart';
import 'notify_rules.dart';

/// 커스텀 제목 표시줄의 창 명령.
/// 런너(desktop_channel.cpp)가 같은 방식의 채널 `pitwall/window`로 연다. 알림 채널과 나눈 것은
/// 앱 쪽 메서드 핸들러가 채널마다 하나뿐이라 알림 클릭 핸들러와 겹치지 않게 하려는 것이다.
/// 채널이 없거나(테스트, 다른 OS) 오류가 나도 던지지 않는다.
class WindowChrome extends ChangeNotifier {
  WindowChrome([MethodChannel? channel]) : _channel = channel ?? const MethodChannel(channelName) {
    _channel.setMethodCallHandler(_onCall);
  }

  static const channelName = 'pitwall/window';

  final MethodChannel _channel;
  bool _maximized = false;
  bool _disposed = false;

  /// 창이 최대화돼 있는지 (최대화 버튼 아이콘, 위쪽 크기 조절 띠).
  bool get maximized => _maximized;

  /// 창에 파일을 끌어다 놓았을 때 (DESIGN.md M6.6 "파일 끌어다 놓기"). 자리는 최상위 창 클라이언트
  /// 좌표의 물리 픽셀(= Flutter 화면 물리 픽셀).
  void Function(List<String> paths, Offset physical)? onFilesDropped;

  /// macOS 앱 메뉴에서 설정을 선택했다.
  void Function()? onOpenSettings;

  Future<Object?> _onCall(MethodCall call) async {
    final args = call.arguments;
    if (call.method == 'maximizedChanged') {
      final v = args is Map ? args['maximized'] : null;
      if (v is bool) _set(v);
    } else if (call.method == 'openSettings' && !_disposed) {
      onOpenSettings?.call();
    } else if (call.method == 'filesDropped' && args is Map) {
      final raw = args['paths'], x = args['x'], y = args['y'];
      if (raw is! List || x is! num || y is! num) return null;
      final paths = [for (final p in raw) if (p is String && p.isNotEmpty) p];
      if (paths.isEmpty || _disposed) return null;
      onFilesDropped?.call(paths, Offset(x.toDouble(), y.toDouble()));
    }
    return null;
  }

  void _set(bool v) {
    if (_disposed || v == _maximized) return;
    _maximized = v;
    notifyListeners();
  }

  Future<T?> _call<T>(String method) async {
    try {
      return await diag.measureAsync(DiagWork.native, () => _channel.invokeMethod<T>(method));
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// 처음 최대화 상태를 읽는다.
  Future<void> init() async {
    final v = await _call<bool>('isMaximized');
    if (v != null) _set(v);
  }

  /// 창 끌기 시작 (누른 채 움직이는 동안 시스템이 옮긴다).
  Future<void> drag() {
    diag.event(DiagEvent.drag);
    return _call<void>('drag');
  }

  /// 위쪽 가장자리 크기 조절 시작.
  Future<void> resizeTop() {
    diag.event(DiagEvent.drag);
    return _call<void>('resizeTop');
  }

  Future<void> minimize() => _call<void>('minimize');

  Future<void> toggleMaximize() => _call<void>('toggleMaximize');

  /// 창 닫기. 런너가 `WM_CLOSE`를 보내 시스템 X와 같은 종료 확인 흐름을 탄다.
  Future<void> close() => _call<void>('close');

  @override
  void dispose() {
    _disposed = true;
    _channel.setMethodCallHandler(null);
    super.dispose();
  }
}

/// macOS 런너의 고르기 창(NSOpenPanel): `pickFolder` 또는 `pickFile {extension}`.
/// 고른 경로, 취소하거나 채널이 없으면 null. Windows는 dart:ffi로 직접 연다(folder_picker.dart).
Future<String?> runnerPick(String method, [Map<String, Object?>? args]) async {
  try {
    return await const MethodChannel(ChannelDesktopShell.channelName).invokeMethod<String>(method, args);
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}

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

  /// 트레이 아이콘 오른쪽 클릭 메뉴의 글자와 [알림 끄기] 체크 (#271). 부르면 아이콘이 없어도 붙인다.
  /// [종료]는 런너가 창 X와 같은 길로 처리한다.
  Future<void> setTrayMenu({required String mute, required String quit, required bool muted});

  /// 메뉴에서 [알림 끄기]를 눌렀을 때.
  void setMuteHandler(void Function() handler);
}

/// 런너의 메서드 채널. 채널이 없거나(테스트, 다른 OS) 오류가 나도 던지지 않는다.
class ChannelDesktopShell implements DesktopShell {
  ChannelDesktopShell([MethodChannel? channel]) : _channel = channel ?? const MethodChannel(channelName);

  static const channelName = 'pitwall/desktop';

  final MethodChannel _channel;

  Future<T?> _call<T>(String method, [Object? args]) async {
    try {
      return await diag.measureAsync(DiagWork.native, () => _channel.invokeMethod<T>(method, args));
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

  void Function(String? key)? _onClick;
  void Function()? _onMute;
  bool _listening = false;

  /// 런너가 부르는 메서드는 채널 하나에 처리기 하나라 여기서 나눈다.
  void _listen() {
    if (_listening) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'notificationClicked':
          final args = call.arguments;
          final key = args is Map ? args['key'] : null;
          _onClick?.call(key is String && key.isNotEmpty ? key : null);
        case 'trayMuteToggled':
          _onMute?.call();
      }
      return null;
    });
  }

  @override
  void setClickHandler(void Function(String? key) handler) {
    _onClick = handler;
    _listen();
  }

  @override
  Future<void> setTrayMenu({required String mute, required String quit, required bool muted}) =>
      _call<void>('setTrayMenu', {'mute': mute, 'quit': quit, 'muted': muted});

  @override
  void setMuteHandler(void Function() handler) {
    _onMute = handler;
    _listen();
  }
}
