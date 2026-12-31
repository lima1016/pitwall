// 흐린 글자(SGR 2)를 테마에서 보이게 그리는 터미널.
// xterm2는 흐린 글자를 글자색 × 0.66으로 그려서, 밝은 테마의 검은 기본 글자색은 그대로 검다.
// 그러면 Claude Code 입력칸의 추천 문구가 직접 친 글자처럼 보인다.
// 기본 글자색의 흐린 글자만 ANSI 8(brightBlack)로 바꾼다. 색 번호로 넣어서 테마를 바꾸면 같이 바뀐다.
// 색이 정해진 흐린 글자는 xterm2 방식(× 0.66) 그대로 둔다.
//
// Windows 10 기본 ConPTY는 빈 입력칸에 첫 글자를 칠 때 SI(0x0F)를 보내고, 그것이 한 칸을 차지한 것으로 보고
// 다음 출력에서 Backspace로 돌아와 글자를 쓴다. SI에서 커서가 그대로면 한 칸 더 돌아가 앞 공백을 덮는다
// (회사 PC에서 띄어쓰기가 사라져 보임). Windows에서는 홀로 온 SI에 커서를 한 칸 옮겨 ConPTY와 자리를 맞춘다.
// `ESC ( B` 바로 뒤 SI는 프로그램이 보낸 것이라 옮기지 않는다(새 ConPTY, 옮기면 입력칸 커서가 밀린다).

import 'dart:async';

import 'package:xterm2/xterm.dart';

class FaintTerminal extends Terminal {
  FaintTerminal({super.maxLines, super.windowsPtyMode, super.reflowEnabled}) {
    if (_live.length >= 64) _live.removeWhere((r) => r.target == null);
    _live.add(WeakReference(this));
  }

  static final _live = <WeakReference<FaintTerminal>>[];

  /// 스크롤백 줄 수. 처음에는 [maxLines].
  late int _scrollback = maxLines;
  int get scrollback => _scrollback;

  /// 스크롤백 줄 수를 그 자리에서 바꾼다(설정 변경). 줄이면 오래된 줄부터 버리고, 늘리면 지금 줄을 그대로 둔다.
  set scrollback(int lines) {
    if (lines == _scrollback) return;
    _scrollback = lines;
    for (final b in [mainBuffer, altBuffer]) {
      b.lines.maxLength = lines < viewHeight ? viewHeight : lines;
    }
    notifyListeners();
  }

  /// 진단: 살아 있는 터미널 수와 줄 버퍼 추정 크기(바이트, 칸 하나 16바이트 xterm2_core).
  /// 버린 터미널은 GC 전까지 수에 남을 수 있지만 줄은 이미 비워 크기는 작다.
  static (int, int) liveBuffers() {
    _live.removeWhere((r) => r.target == null);
    var bytes = 0;
    for (final r in _live) {
      final t = r.target!;
      bytes += (t.mainBuffer.lines.length + t.altBuffer.lines.length) * t.viewWidth * 16;
    }
    return (_live.length, bytes);
  }

  // 출력 해석 중 커서 위치 질의 등에 답하는 바이트는 키 입력과 구분한다.
  bool _reading = false;
  bool get replying => _reading;

  int _column = 0, _row = 0;

  // 전체 화면을 다시 그리는 중의 커서는 입력칸이 아니다. 스크롤백과 무관한 화면 행을 기억한다.
  (int, int) get imeCell {
    if (cursorVisibleMode && !synchronizedUpdateMode) {
      return (buffer.cursorX, buffer.cursorY);
    }
    return (_column.clamp(0, viewWidth - 1), _row.clamp(0, viewHeight - 1));
  }

  @override
  void write(String data) {
    if (cursorVisibleMode && !synchronizedUpdateMode) {
      _column = buffer.cursorX;
      _row = buffer.cursorY;
    }
    if (windowsPtyMode) {
      if (data.contains('\x0f')) {
        _noteShiftIns(data);
      } else {
        _tail = _designateStart(_tail.isEmpty ? data : _tail + data);
      }
    }
    _reading = true;
    try {
      super.write(data);
    } finally {
      _reading = false;
      // SI는 한 글자라 조각 안에서 끝난다. 해석기가 SI로 처리하지 않은 것(문자열 안)이 남아 다음 조각과 어긋나지 않게.
      _siAfterDesignate.clear();
    }
  }

  // 화면 지우기(ED 2)를 처리한 묶음이 끝날 때 한 번만 알린다.
  // 동기화 출력은 여러 write에 걸칠 수 있어 화면 갱신 알림을 기다린다.
  void Function()? onDisplayErased;

  @override
  void eraseDisplay() {
    super.eraseDisplay();
    if (!isUsingAltBuffer && buffer.scrollBack > 0 && onDisplayErased != null) {
      addListener(_afterErase);
    }
  }

  void _afterErase() {
    removeListener(_afterErase);
    onDisplayErased?.call();
  }

  // Codex가 대화를 직접 스크롤할 때는 시작 전 출력이 남아 있어도 휠을 가로채지 않는다.
  bool _preferAppScroll = false;
  set preferAppScroll(bool value) {
    if (_preferAppScroll == value) return;
    _preferAppScroll = value;
    notifyListeners();
  }

  bool get _scrollHistory =>
      !isUsingAltBuffer && buffer.scrollBack > 0 && !(_preferAppScroll && super.mouseMode.reportScroll);

  // xterm2는 휠 보고가 켜지면 스크롤 위젯을 바꾸고 누적 이동량을 줄 높이로 나눈다.
  // 기록이 있으면 기본 스크롤을 유지해 진행 중인 터치패드 동작과 글꼴 변경 뒤의 방향을 보존한다.
  @override
  MouseMode get mouseMode {
    final mode = super.mouseMode;
    if (!_encodingMouse && mode.reportScroll && _scrollHistory) {
      return MouseMode.clickOnly;
    }
    return mode;
  }

  // 클릭·버튼 해제·이동을 인코딩할 때는 프로그램이 요청한 모드를 그대로 쓴다.
  bool _encodingMouse = false;
  @override
  bool mouseInput(
    TerminalMouseButton button,
    TerminalMouseButtonState buttonState,
    CellOffset position, {
    bool motion = false,
    TerminalMouseModifiers modifiers = TerminalMouseModifiers.none,
    CellOffset? pixelPosition,
  }) {
    final wheel = button == TerminalMouseButton.wheelUp || button == TerminalMouseButton.wheelDown;
    if (wheel && _scrollHistory) return false;
    _encodingMouse = true;
    try {
      return super.mouseInput(
        button,
        buttonState,
        position,
        motion: motion,
        modifiers: modifiers,
        pixelPosition: pixelPosition,
      );
    } finally {
      _encodingMouse = false;
    }
  }

  /// 이 시간 안에 이어 오는 크기 변경은 끌기(분할선·창 크기)로 보고 마지막 것만 적용한다.
  /// 칸 수가 바뀔 때마다 스크롤백(최대 1만 줄)을 모두 고쳐 한 번에 수 ms~10 ms가 걸린다 (렉 개선 2026-12-08).
  static const resizeSettle = Duration(milliseconds: 80);

  Timer? _quiet;
  (int, int, int?, int?)? _pending;

  /// 화면 크기 변경. 끌기 중이 아니면 바로, 끌기 중이면 멈춘 뒤 한 번.
  @override
  void resize(int newWidth, int newHeight, [int? pixelWidth, int? pixelHeight]) {
    if (_held) {
      _pending = (newWidth, newHeight, pixelWidth, pixelHeight);
      return;
    }
    if (_quiet?.isActive ?? false) {
      _pending = (newWidth, newHeight, pixelWidth, pixelHeight);
      _quiet!.cancel();
      _quiet = Timer(resizeSettle, flushResize);
      return;
    }
    _pending = null;
    _quiet = Timer(resizeSettle, () {});
    super.resize(newWidth, newHeight, pixelWidth, pixelHeight);
  }

  bool _held = false;

  /// [releaseResize]까지 크기 변경을 모아 둔다. 숨겼던 그리기 객체에 이 터미널을 다시 물리면 그 객체가 숨은 동안의
  /// 크기(선반이면 창 전체)를 배치 전에 먼저 적용한다. 그 크기로 갔다 오면 화면 아래쪽 줄이 잘린다.
  void holdResize() => _held = true;

  /// 배치가 끝났다: 모아 둔 마지막 크기만 적용한다.
  void releaseResize() {
    if (!_held) return;
    _held = false;
    flushResize();
  }

  /// 끌기가 아직 이어져 크기 변경을 미뤄 두었다.
  bool get resizePending => _pending != null;

  /// 미뤄 둔 크기를 적용하는 중. 이미 기다렸으니 서버에도 바로 보낸다(기다림이 두 번 겹치지 않게).
  bool get settling => _settling;
  bool _settling = false;

  /// 미뤄 둔 크기 변경이 있으면 지금 적용한다.
  void flushResize() {
    final p = _pending;
    _pending = null;
    if (p == null) return;
    _settling = true;
    try {
      super.resize(p.$1, p.$2, p.$3, p.$4);
    } finally {
      _settling = false;
    }
  }

  /// 기다리지 않고 바로 바꾼다(다시 그리기용 크기). 미뤄 둔 것은 그대로 남는다.
  void resizeNow(int newWidth, int newHeight) => super.resize(newWidth, newHeight);

  /// 미뤄 둔 크기 변경을 버린다(칸이 사라질 때).
  void cancelResize() {
    _held = false;
    _quiet?.cancel();
    _pending = null;
  }

  /// 늘 묶음(bracketed paste)으로 보낸다. 묶지 않으면 claude가 탭·줄바꿈을 Tab·Enter 키로 받아 탭이 사라지고 줄마다 제출된다.
  /// xterm은 `?2004h`를 받았을 때만 묶는데, 그 출력을 놓치면 claude는 다음 입력을 받은 뒤에야 다시 보낸다.
  /// 이 터미널에는 claude만 돌고 claude는 늘 묶음을 받는다.
  @override
  void paste(String text) {
    final known = bracketedPasteMode;
    setBracketedPasteMode(true);
    try {
      super.paste(text);
    } finally {
      setBracketedPasteMode(known);
    }
  }

  /// ANSI 8(brightBlack).
  static const _dimColor = 8;

  /// SGR 2가 켜져 있다.
  bool _faint = false;

  /// 흐림을 [_dimColor] 글자색으로 바꿔 두었다(기본 글자색이었다).
  bool _dim = false;

  void _applyDim() {
    super.unsetCursorFaint();
    super.setForegroundColor16(_dimColor);
    _dim = true;
  }

  @override
  void setCursorFaint() {
    _faint = true;
    if (cursor.foreground == 0) {
      _applyDim();
    } else {
      super.setCursorFaint();
    }
  }

  @override
  void unsetCursorFaint() {
    _faint = false;
    super.unsetCursorFaint();
    if (_dim) {
      _dim = false;
      super.resetForeground();
    }
  }

  @override
  void resetForeground() {
    super.resetForeground();
    _dim = false;
    if (_faint && cursor.foreground == 0) _applyDim();
  }

  @override
  void setForegroundColor16(int color) {
    _dim = false;
    super.setForegroundColor16(color);
  }

  @override
  void setForegroundColor256(int index) {
    _dim = false;
    super.setForegroundColor256(index);
  }

  @override
  void setForegroundColorRgb(int r, int g, int b) {
    _dim = false;
    super.setForegroundColorRgb(r, g, b);
  }

  @override
  void resetCursorStyle() {
    super.resetCursorStyle();
    _faint = false;
    _dim = false;
  }

  // 프로그램이 보낸 글자 집합 되돌리기(ESC ( B 바로 뒤 SI)는 새 ConPTY가 그대로 넘긴다. 칸을 차지하지 않는다.
  // 받은 바이트에서 SI마다 바로 앞이 ESC ( B인지 적어 두고, 해석기가 SI를 부를 때 차례로 꺼낸다.
  static const _designate = '\x1b(B';
  String _tail = '';
  final _siAfterDesignate = <bool>[];

  void _noteShiftIns(String data) {
    final s = _tail + data;
    for (var i = s.indexOf('\x0f', _tail.length); i >= 0; i = s.indexOf('\x0f', i + 1)) {
      _siAfterDesignate.add(i >= _designate.length && s.startsWith(_designate, i - _designate.length));
    }
    _tail = _designateStart(s);
  }

  /// 끝이 ESC ( B(또는 그 앞부분)로 끝나면 그 부분. 다음 조각 첫 SI의 앞을 볼 때 쓴다.
  static String _designateStart(String s) {
    for (var n = _designate.length; n > 0; n--) {
      if (s.endsWith(_designate.substring(0, n))) return _designate.substring(0, n);
    }
    return '';
  }

  @override
  void shiftIn() {
    super.shiftIn();
    final fromProgram = _siAfterDesignate.isNotEmpty && _siAfterDesignate.removeAt(0);
    if (windowsPtyMode && !fromProgram) moveCursorX(1);
  }
}
