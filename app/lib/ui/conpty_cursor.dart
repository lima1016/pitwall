/// Windows 10 내장 ConPTY는 커서 숨기기(DECTCEM `ESC[?25l`)를 `?` 없이 `ESC[25l`로 보낸다
/// (보이기는 `ESC[?25h`로 맞게 보낸다). 터미널은 이를 모르는 모드로 버려서, 화면을 고쳐 그리는 동안
/// 커서가 숨지 않고 엉뚱한 자리에 비친다. `CSI 25 l`은 따로 쓰이는 뜻이 없어 숨기기로 바꿔 읽는다.
///
/// 조각 경계에 걸치면 끝의 앞부분(`ESC`, `ESC[`, `ESC[2`, `ESC[25`)을 다음 조각까지 잡아 둔다.
/// 끝나지 않은 이스케이프 시퀀스는 터미널도 다음 글자를 기다리므로 화면에 보이는 차이는 없다.
class ConptyCursorFix {
  static const _bad = '\x1b[25l';
  static const _good = '\x1b[?25l';

  String _carry = '';

  String apply(String data) {
    var s = _carry.isEmpty ? data : _carry + data;
    _carry = '';
    if (s.contains(_bad)) s = s.replaceAll(_bad, _good);
    final esc = s.lastIndexOf('\x1b');
    if (esc >= 0 && s.length - esc < _bad.length && _bad.startsWith(s.substring(esc))) {
      _carry = s.substring(esc);
      s = s.substring(0, esc);
    }
    return s;
  }
}
