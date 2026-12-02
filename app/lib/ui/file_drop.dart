// 파일 끌어다 놓기 (DESIGN.md M6.6 "파일 끌어다 놓기").
// 런너가 WM_DROPFILES로 받은 경로를 놓은 자리의 터미널 칸에 넣는다. 앱은 파일을 읽지 않는다.
// 칸 고르기는 히트 테스트로 한다: IndexedStack 뒤에 숨은 칸이나 Offstage는 맞지 않으므로 보이는 칸 하나만 받는다.

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// 놓은 경로들을 터미널에 넣을 글자로. Windows Terminal과 같이 공백이 있으면 큰따옴표로 감싸고
/// 여러 개는 공백 하나로 잇는다. 빈 경로는 버린다.
String dropText(List<String> paths) =>
    [for (final p in paths) if (p.isNotEmpty) p.contains(' ') ? '"$p"' : p].join(' ');

/// 경로를 받을 수 있는 터미널 칸.
abstract interface class TerminalDropTarget {
  /// 칸의 맨 바깥 렌더 객체. 놓은 자리의 히트 테스트 경로에 있으면 이 칸이다. 없으면 null.
  RenderObject? get dropRenderObject;

  /// 지금 받을 수 있는가(끝난 세션·끊김이면 false).
  bool get acceptsDrop;

  /// [text]를 붙여넣는다.
  void receiveDrop(String text);
}

/// 화면에 있는 터미널 칸 목록. 칸이 만들어질 때 넣고 없어질 때 뺀다.
class TerminalDropTargets {
  final _targets = <TerminalDropTarget>[];

  void add(TerminalDropTarget t) => _targets.add(t);

  void remove(TerminalDropTarget t) => _targets.remove(t);

  /// 논리 좌표 [at]에 놓은 [paths]를 그 자리를 덮는 보이는 칸에 넣는다. 넣었으면 true.
  bool drop(List<String> paths, Offset at, {required int viewId}) {
    final text = dropText(paths);
    if (text.isEmpty || _targets.isEmpty) return false;
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, at, viewId);
    final hit = {for (final e in result.path) e.target};
    for (final t in _targets) {
      final ro = t.dropRenderObject;
      if (ro == null || !hit.contains(ro)) continue;
      if (!t.acceptsDrop) return false;
      t.receiveDrop(text);
      return true;
    }
    return false;
  }

  /// 런너가 준 물리 픽셀 자리(최상위 창 클라이언트 좌표)를 [dpr]로 나눠 [drop].
  bool dropPhysical(List<String> paths, Offset physical, {double? dpr, int? viewId}) {
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    final ratio = dpr ?? view?.devicePixelRatio ?? 1;
    final id = viewId ?? view?.viewId;
    if (id == null || ratio <= 0) return false;
    return drop(paths, physical / ratio, viewId: id);
  }
}

/// 앱 전체에서 하나. `TerminalPane`이 넣고 빼고, `main.dart`가 런너 알림을 넘긴다.
final terminalDropTargets = TerminalDropTargets();
