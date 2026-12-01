// 펫 그림 자리와 마우스 처리를 펫 층 밖과 나눈다 (DESIGN.md 8.1 "펫 (앱)" 끌어 옮기기).
// 펫 빠른 패널은 대화상자라 화면 전체를 투명한 막으로 덮는다. 그 위에서도 펫을 끌 수 있게 패널이 펫 자리에
// 투명한 손잡이를 두고, 손잡이가 받은 마우스를 여기로 넘기면 펫 층([PetPointerHandler])이 처리한다.

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Offset, Rect;

/// 펫 층이 구현한다. 좌표는 모두 화면(전역) 좌표.
abstract interface class PetPointerHandler {
  void hover(Offset global);
  void exit();
  void down(Offset global);
  void start();
  void update(Offset global);
  void end();
  void cancel();
}

class PetGrip extends ChangeNotifier {
  Rect? _rect;

  /// 지금 펫 그림의 화면 좌표. 펫이 꺼져 있거나 아직 그리지 않았으면 null.
  Rect? get rect => _rect;

  bool _disposed = false;

  /// 펫 층이 그린 뒤에 부른다. 바뀌었을 때만 알린다. 컨트롤러가 먼저 정리됐으면(앱 종료) 무시한다.
  void setRect(Rect? r) {
    if (_disposed || r == _rect) return;
    _rect = r;
    notifyListeners();
  }

  /// 지금 펫 층. 없으면(펫 층이 없는 화면) 손잡이가 아무것도 하지 않는다.
  PetPointerHandler? handler;

  @override
  void dispose() {
    _disposed = true;
    handler = null;
    super.dispose();
  }
}
