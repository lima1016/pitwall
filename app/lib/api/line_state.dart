// 입력칸에 쓰던 글이 있는지 판정 (M6.2 [세션에 보내기]). 서버 `team/delivery.rs`의
// `typing_after`·`is_dialog_key`·`is_terminal_report`와 같은 규칙이다. 한쪽을 고치면 다른 쪽도 고친다.

/// 이 입력 뒤 입력칸에 글이 남아 있는지. [prev]는 앞의 값.
bool typingAfter(bool prev, String data) => lineEffect(data) ?? prev;

/// 입력 하나가 줄에 주는 변화. 기존 상태를 유지하는 키는 null이다.
bool? lineEffect(String data) {
  if (data.isEmpty || isTerminalReport(data)) return null;
  // 붙여넣기는 안에 줄 끝이 있어도 제출하지 않는다.
  if (data.startsWith('\x1b[200~')) return true;
  // Esc 한 번은 쓰던 글을 지우지 않는다. 두 번이 지운다.
  if (data == '\x1b' || _isSilentKey(data)) return null;
  if (data == '\x1b\x1b' || data.contains('\r') || data.contains('\x03')) return false;
  return true;
}

/// 입력 줄에 글을 넣지 않는 키: Shift+Tab, 좌우 화살표, Home, End, Backspace.
bool _isSilentKey(String d) =>
    d == '\x1b[Z' ||
    d == '\x7f' ||
    (d.length == 3 && d[0] == '\x1b' && (d[1] == '[' || d[1] == 'O') && 'CDHF'.contains(d[2]));

/// 권한·질문 화면에서 고르는 키: 숫자 하나, 화살표 같은 ESC 시퀀스.
bool isDialogKey(String d) =>
    (d.length == 1 && d.codeUnitAt(0) >= 0x30 && d.codeUnitAt(0) <= 0x39) ||
    (d.length >= 3 && d[0] == '\x1b' && (d[1] == '[' || d[1] == 'O') && !d.startsWith('\x1b[200~'));

/// 터미널이 사용자 키 없이 스스로 보내는 바이트로만 이뤄졌는지(포커스, 질의 응답, OSC·DCS, 마우스).
bool isTerminalReport(String data) {
  var i = 0;
  while (i < data.length) {
    final n = _reportLen(data, i);
    if (n == null) return false;
    i += n;
  }
  return data.isNotEmpty;
}

bool _digit(int c) => c >= 0x30 && c <= 0x39;

/// CSI 인자 글자(숫자, `;`).
bool _param(int? c) => c != null && (_digit(c) || c == 0x3b);

int? _reportLen(String s, int at) {
  final c = s.codeUnits;
  int? get(int i) => at + i < c.length ? c[at + i] : null;
  if (get(0) != 0x1b) return null;
  final k = get(1);
  if (k == 0x5b) {
    // CSI
    final t = get(2);
    if (t == 0x49 || t == 0x4f) return 3; // I O
    if (t == 0x4d) {
      // X10 마우스
      final a = get(3), b = get(4), d = get(5);
      if (a != null && b != null && d != null && a >= 0x20 && b >= 0x20 && d >= 0x20) return 6;
      return null;
    }
    if (t == 0x3c) {
      // SGR 마우스
      var i = 3;
      while (_param(get(i))) {
        i++;
      }
      final e = get(i);
      return (e == 0x4d || e == 0x6d) ? i + 1 : null;
    }
    final p = (t == 0x3f || t == 0x3e) ? 1 : 0;
    var i = 2 + p;
    while (_param(get(i))) {
      i++;
    }
    final e = get(i);
    if (e == null) return null;
    if (e == 0x52 || e == 0x63 || e == 0x6e || e == 0x74) return i + 1; // R c n t
    if (e == 0x75 && p == 1 && t == 0x3f) return i + 1; // kitty ?…u
    if (e == 0x24 && get(i + 1) == 0x79) return i + 2; // $y
    return null;
  }
  if (k == 0x5d || k == 0x50) {
    // OSC·DCS: BEL 또는 ST까지
    for (var i = 2; at + i < c.length; i++) {
      if (c[at + i] == 0x07) return i + 1;
      if (c[at + i] == 0x1b && get(i + 1) == 0x5c) return i + 2;
    }
    return null;
  }
  return null;
}
