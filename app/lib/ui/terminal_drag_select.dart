// xterm2 5.6.0은 드래그와 가장자리 자동 스크롤 때 처음 누른 화면 좌표로 선택을 다시 만든다.
// 선택이 바뀌거나 스크롤할 때 처음 누른 버퍼 칸을 기준으로 바로잡는다.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerDeviceKind, kPrimaryButton;
import 'package:flutter/services.dart' show HardwareKeyboard, LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';
import 'package:xterm2/xterm.dart';

class TerminalDragSelect {
  TerminalDragSelect({required this.view, required this.controller, required this.terminal});

  final TerminalViewState? Function() view;
  final TerminalController controller;

  /// 지금 터미널 (다시 만들면 바뀐다).
  final Terminal Function() terminal;

  /// 누른 칸. 버퍼 줄에 붙어 있어 스크롤·새 출력에도 같은 글자를 가리킨다.
  CellAnchor? _start;
  Offset? _down;
  Offset? _last;
  bool _dragging = false;
  Timer? _edgeTimer;

  /// 누를 때의 선택. xterm이 이번 드래그로 선택을 바꿨는지 보려고 둔다(프로그램이 마우스를 가져가면 안 바꾼다).
  BufferRange? _before;
  ScrollPosition? _position;
  bool _applying = false;

  void down(PointerDownEvent e) {
    reset();
    if (e.kind != PointerDeviceKind.mouse || e.buttons != kPrimaryButton) return;
    final v = view();
    if (v == null) return;
    final rt = v.renderTerminal;
    final local = rt.globalToLocal(e.position);
    if (!(Offset.zero & rt.size).contains(local)) return;
    _start = terminal().buffer.createAnchorFromOffset(rt.getCellOffset(local));
    _down = e.position;
    _last = e.position;
    _before = controller.selection;
    _position = v.scrollableState?.position;
  }

  void move(PointerMoveEvent e) {
    if (_start == null) return;
    _last = e.position;
    if (!_dragging) {
      if ((e.position - _down!).distance < 2) return;
      _dragging = true;
      controller.addListener(_apply);
      _position?.addListener(_apply);
    }
    if (_edgeStep() == 0) {
      _stopEdge();
    } else {
      _edgeTimer ??= Timer.periodic(const Duration(milliseconds: 50), (_) => _scrollEdge());
    }
  }

  // 화면 밖은 xterm이 처리한다. 안쪽 한 줄에 머무를 때만 한 줄씩 이어서 선택한다.
  double _edgeStep() {
    final rt = view()?.renderTerminal;
    if (rt == null || !rt.attached || !rt.hasSize || _last == null) return 0;
    final y = rt.globalToLocal(_last!).dy;
    if (y < 0 || y > rt.size.height) return 0;
    final band = math.min(rt.lineHeight, rt.size.height / 2);
    if (y < band) return -rt.lineHeight;
    if (y > rt.size.height - band) return rt.lineHeight;
    return 0;
  }

  void _scrollEdge() {
    final pos = _position;
    final step = _edgeStep();
    if (pos == null || step == 0 || _start?.attached != true || controller.selection == null ||
        view()?.scrollableState?.position != pos || !pos.hasContentDimensions) {
      _stopEdge();
      return;
    }
    final next = (pos.pixels + step).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if (next == pos.pixels) {
      _stopEdge();
      return;
    }
    pos.jumpTo(next);
  }

  void _stopEdge() {
    _edgeTimer?.cancel();
    _edgeTimer = null;
  }

  void reset() {
    _stopEdge();
    if (_dragging) {
      controller.removeListener(_apply);
      _position?.removeListener(_apply);
    }
    _position = null;
    _start?.dispose();
    _start = null;
    _down = null;
    _last = null;
    _before = null;
    _dragging = false;
  }

  void _apply() {
    // setSelection도 같은 리스너를 호출한다.
    if (_applying) return;
    _applying = true;
    try {
      _restoreSelection();
    } finally {
      _applying = false;
    }
  }

  void _restoreSelection() {
    final start = _start;
    final last = _last;
    final v = view();
    if (start == null || last == null || v == null || !start.attached) return;
    final now = controller.selection;
    // xterm이 이번 드래그로 선택을 만들지 않았다(프로그램이 마우스를 가져갔다): 건드리지 않는다.
    if (now == null || now == _before) return;
    final rt = v.renderTerminal;
    final local = rt.globalToLocal(last);
    // 끝 밖이면 화면 맨 위·아래 줄로 본다.
    final clamped = Offset(local.dx, local.dy.clamp(0, math.max(0, rt.size.height - 1)).toDouble());
    final from = start.offset;
    final to = rt.getCellOffset(clamped);
    final buffer = terminal().buffer;
    final block = HardwareKeyboard.instance.logicalKeysPressed.any(
      (k) => k == LogicalKeyboardKey.altLeft || k == LogicalKeyboardKey.altRight,
    );
    final mode = block ? SelectionMode.block : SelectionMode.line;
    if (to.isAfterOrSame(from)) {
      controller.setSelection(
        buffer.createAnchorFromOffset(_cellStart(from)),
        buffer.createAnchorFromOffset(_cellEnd(to)),
        mode: mode,
      );
    } else {
      controller.setSelection(
        buffer.createAnchorFromOffset(_cellEnd(from)),
        buffer.createAnchorFromOffset(_cellStart(to)),
        mode: mode,
      );
    }
    _before = null;
  }

  // xterm2 RenderTerminal의 칸 경계와 같게: 넓은 글자(한글 등)의 오른쪽 반 칸은 그 글자 시작으로.
  CellOffset _cellStart(CellOffset p) {
    final line = terminal().buffer.lines[p.y];
    if (p.x > 0 && line.getWidth(p.x) == 0 && line.getWidth(p.x - 1) == 2) return CellOffset(p.x - 1, p.y);
    return p;
  }

  CellOffset _cellEnd(CellOffset p) {
    final s = _cellStart(p);
    final width = terminal().buffer.lines[s.y].getWidth(s.x) == 2 ? 2 : 1;
    return CellOffset(math.min(s.x + width, terminal().viewWidth), s.y);
  }
}
