// 흐린 글자(SGR 2)를 테마에서 보이게 그리는 터미널.
// xterm2는 흐린 글자를 글자색 × 0.66으로 그려서, 밝은 테마의 검은 기본 글자색은 그대로 검다.
// 그러면 Claude Code 입력칸의 추천 문구가 직접 친 글자처럼 보인다.
// 기본 글자색의 흐린 글자만 ANSI 8(brightBlack)로 바꾼다. 색 번호로 넣어서 테마를 바꾸면 같이 바뀐다.
// 색이 정해진 흐린 글자는 xterm2 방식(× 0.66) 그대로 둔다.
//
// Windows 10 기본 ConPTY는 빈 입력칸에 첫 글자를 칠 때 SI(0x0F)를 보내고, 그것이 한 칸을 차지한 것으로 보고
// 다음 출력에서 Backspace로 돌아와 글자를 쓴다. SI에서 커서가 그대로면 한 칸 더 돌아가 앞 공백을 덮는다
// (회사 PC에서 띄어쓰기가 사라져 보임). Windows에서는 SI에 커서를 한 칸 옮겨 ConPTY와 자리를 맞춘다.

import 'package:xterm2/xterm.dart';

class FaintTerminal extends Terminal {
  FaintTerminal({super.maxLines, super.windowsPtyMode, super.reflowEnabled});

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

  @override
  void shiftIn() {
    super.shiftIn();
    if (windowsPtyMode) moveCursorX(1);
  }
}
