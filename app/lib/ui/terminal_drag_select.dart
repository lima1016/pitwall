// 터미널 마우스 드래그 선택 보정 (2026-12-08).
//
// xterm2 5.5.0은 드래그 시작점을 화면 좌표로만 들고 있다가 움직일 때마다 지금 스크롤 위치로 다시 칸을 계산한다.
// 그래서 드래그 중에 스크롤하면 시작점이 같이 움직여 선택이 줄어든다. 가장자리 자동 스크롤도 하지 않는다.
// 여기서는 누른 칸을 버퍼 앵커로 붙잡아 두고, xterm이 선택을 고친 직후(마이크로태스크)와 스크롤될 때마다
// 시작점은 앵커, 끝점은 지금 마우스 아래 칸으로 선택을 다시 놓는다. 위·아래 끝 밖으로 끌면 저절로 스크롤한다.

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

  /// 누를 때의 선택. xterm이 이번 드래그로 선택을 바꿨는지 보려고 둔다(프로그램이 마우스를 가져가면 안 바꾼다).
  BufferRange? _before;
  ScrollPosition? _position;
  Timer? _auto;

  /// 자동 스크롤 한 번 간격.
  static const autoInterval = Duration(milliseconds: 40);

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
    _position?.addListener(_onScroll);
  }

  void move(PointerMoveEvent e) {
    if (_start == null) return;
    _last = e.position;
    if (!_dragging && (e.position - _down!).distance < 2) return;
    _dragging = true;
    // xterm 제스처는 이 이벤트를 우리보다 뒤에 받아 선택을 고친다. 그 뒤에 바로잡는다.
    scheduleMicrotask(_apply);
    _syncAuto();
  }

  void reset() {
    _auto?.cancel();
    _auto = null;
    _position?.removeListener(_onScroll);
    _position = null;
    _start?.dispose();
    _start = null;
    _down = null;
    _last = null;
    _before = null;
    _dragging = false;
  }

  void _onScroll() {
    if (_dragging) _apply();
  }

  /// 마우스가 터미널 위·아래 끝 밖이면 그만큼 계속 스크롤한다.
  void _syncAuto() {
    final dir = _outside();
    if (dir == 0) {
      _auto?.cancel();
      _auto = null;
    } else {
      _auto ??= Timer.periodic(autoInterval, (_) => _tick());
    }
  }

  /// 끝 밖으로 나간 거리(줄 수, 위는 음수). 안이면 0.
  double _outside() {
    final v = view();
    final last = _last;
    if (v == null || last == null) return 0;
    final rt = v.renderTerminal;
    final y = rt.globalToLocal(last).dy;
    if (y < 0) return y / rt.lineHeight;
    if (y > rt.size.height) return (y - rt.size.height) / rt.lineHeight;
    return 0;
  }

  void _tick() {
    final pos = _position;
    final v = view();
    final out = _outside();
    if (pos == null || v == null || out == 0 || !_dragging) {
      _auto?.cancel();
      _auto = null;
      return;
    }
    // 멀리 끌수록 빨리: 한 번에 1~5줄.
    final lines = out.sign * math.min(5, math.max(1, out.abs().ceil()));
    final to = (pos.pixels + lines * v.renderTerminal.lineHeight).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if (to != pos.pixels) pos.jumpTo(to);
  }

  void _apply() {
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
