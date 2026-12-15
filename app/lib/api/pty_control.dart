import 'dart:typed_data';

// 동기화 시작과 커서 표시 전환만 온 조각은 본문이 도착한 시점과 구분한다.
bool syncMarkerOnly(Uint8List data) {
  if (data.length < '\x1b[?2026h'.length || data.first != 27) return false;
  var start = false;
  var i = 0;
  bool take(String code) {
    if (i + code.length > data.length) return false;
    for (var j = 0; j < code.length; j++) {
      if (data[i + j] != code.codeUnitAt(j)) return false;
    }
    i += code.length;
    return true;
  }

  while (i < data.length) {
    if (take('\x1b[?2026h')) {
      start = true;
    } else if (!take('\x1b[?25l') && !take('\x1b[?25h')) {
      return false;
    }
  }
  return start;
}
