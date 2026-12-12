// OS마다 다른 단축키. `Platform.isMacOS`와 달리 테스트에서 바꿀 수 있는 [defaultTargetPlatform]을 본다.

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart' show HardwareKeyboard;

bool get isMac => defaultTargetPlatform == TargetPlatform.macOS;

/// 명령 키(저장·보내기·경로 열기)를 누르고 있는지. Windows는 Ctrl, macOS는 Cmd(Ctrl도 된다).
bool get commandPressed {
  final k = HardwareKeyboard.instance;
  return k.isControlPressed || (isMac && k.isMetaPressed);
}

/// 화면에 적는 명령 키 이름.
String get commandKeyName => isMac ? 'Cmd' : 'Ctrl';
