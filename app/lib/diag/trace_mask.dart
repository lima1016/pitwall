// 터미널 출력 기록에 쓰기 전에 글자를 가린다 (DESIGN.md 7장 10).
// 화면이 어긋나는 문제는 이스케이프 코드·제어 문자·글자 폭에 달려 있고 글자 내용과는 상관없다.
// 그래서 그것들은 그대로 두고 글자만 폭이 같은 가짜 글자로 바꾼다.
//
// 바꾸는 규칙:
// - ASCII 영문자·숫자 → `x`. 공백·문장 부호는 그대로(프롬프트·표 정렬).
// - 그 밖의 글자는 터미널과 같은 폭 표([unicodeV11])로: 폭 2 → `가`, 폭 1 → `?`, 폭 0(결합 문자) → 뺀다.
// - 선·블록·도형·화살표·점자(스피너)·그림 문자와 그것을 잇는 ZWJ·VS15/16은 그대로. 비밀이 없고 칸 계산이 까다로운 글자다.
//   글자·숫자를 닮은 기호(동그라미 숫자, U+1F130 같은 둘러싼 글자)는 폭 규칙으로 간다.
//   국기 글자(지역 표시)는 짝·폭이 같게 U+1F1FD 하나로, 태그 글자는 U+E0078 하나로 바꾼다(끝 태그 U+E007F는 그대로).
// - CSI·ESC 시퀀스·제어 문자는 그대로. CSI 매개변수가 [_csiMax]자를 넘으면 숫자를 `x`로 바꾸고 시퀀스로 보지 않는다.
//   8비트 C1(CSI U+009B, OSC U+009D, DCS U+0090, SOS·PM·APC, ST U+009C)도 ESC 형태와 같이 본다.
// - OSC(제목·OSC 7 폴더·OSC 8 링크)는 앞머리·번호·`;`·끝맺음만 두고 내용은 `x`. OSC 52(클립보드)는 내용을 뺀다.
// - DCS는 앞머리(매개변수·마지막 바이트)만, APC·PM·SOS는 내용을 모두 `x`.
// - 깨진 UTF-8 → `?`.

import 'dart:convert';

import 'package:xterm2/xterm.dart' show unicodeV11;

/// 한 칸의 출력을 가린다. 조각 사이에 걸친 UTF-8 바이트와 이스케이프 상태를 이어서 본다.
class TraceMask {
  TraceMask() {
    _decoder = const Utf8Decoder(allowMalformed: true)
        .startChunkedConversion(StringConversionSink.fromStringSink(_text));
  }

  final _text = StringBuffer();
  late final ByteConversionSink _decoder;
  _State _state = _State.ground;
  final _selector = StringBuffer();
  int _csiLen = 0;

  /// 이보다 긴 CSI 매개변수는 정상 시퀀스가 아니라고 보고 숫자를 가린다(트루컬러 앞·뒤 색을 함께 써도 41자).
  static const _csiMax = 48;

  /// 출력 조각 [data]를 가린 바이트. 끝에 걸친 UTF-8 조각은 다음 조각과 이어서 본다.
  List<int> output(List<int> data) {
    _decoder.add(data);
    final text = _text.toString();
    _text.clear();
    final out = StringBuffer();
    for (final rune in text.runes) {
      _step(rune, out);
    }
    return utf8.encode(out.toString());
  }

  /// 화면 한 줄(이스케이프 없음)을 가린 글.
  static String screen(String line) {
    final out = StringBuffer();
    for (final rune in line.runes) {
      if (_isControl(rune)) {
        out.writeCharCode(rune);
      } else {
        _printable(rune, out);
      }
    }
    return out.toString();
  }

  static const _esc = 0x1b;
  static const _bel = 0x07;
  static const _can = 0x18;
  static const _sub = 0x1a;
  static const _st8 = 0x9c;

  static bool _isControl(int r) => r < 0x20 || (r >= 0x7f && r < 0xa0);

  void _step(int r, StringBuffer out) {
    switch (_state) {
      case _State.ground:
        if (r == _esc) {
          out.writeCharCode(r);
          _state = _State.esc;
        } else if (_isControl(r)) {
          out.writeCharCode(r);
          _enter(switch (r) {
            0x9b => _State.csi,
            0x9d => _State.oscSelector,
            0x90 => _State.dcsHead,
            0x98 || 0x9e || 0x9f => _State.string,
            _ => _State.ground,
          });
        } else {
          _printable(r, out);
        }
      case _State.esc:
        if (r >= 0x80 && r < 0xa0) {
          _state = _State.ground;
          _step(r, out);
          return;
        }
        if (r >= 0x80) {
          _printable(r, out);
          _state = _State.ground;
          return;
        }
        out.writeCharCode(r);
        if (r == _esc || (r < 0x20 && r != _can && r != _sub)) return;
        _enter(switch (r) {
          0x5b => _State.csi, // [
          0x5d => _State.oscSelector, // ]
          0x50 => _State.dcsHead, // P
          0x5f || 0x5e || 0x58 => _State.string, // _ ^ X
          >= 0x20 && < 0x30 => _State.escIntermediate,
          _ => _State.ground,
        });
      case _State.escIntermediate:
        if (r >= 0x80 && r < 0xa0) {
          _state = _State.ground;
          _step(r, out);
          return;
        }
        if (r >= 0x80) {
          _printable(r, out);
          _state = _State.ground;
          return;
        }
        out.writeCharCode(r);
        if (r == _esc) {
          _state = _State.esc;
        } else if (r == _can || r == _sub || r >= 0x30) {
          _state = _State.ground;
        }
      case _State.csi:
        if (r >= 0x80 && r < 0xa0) {
          _state = _State.ground;
          _step(r, out);
          return;
        }
        if (r >= 0x80) {
          _printable(r, out);
          return;
        }
        if (r >= 0x20 && r <= 0x3f && ++_csiLen > _csiMax) {
          _state = _State.csiOverflow;
          _step(r, out);
          return;
        }
        out.writeCharCode(r);
        if (r == _esc) {
          _state = _State.esc;
        } else if (r == _can || r == _sub || (r >= 0x40 && r <= 0x7e)) {
          _state = _State.ground;
        }
      case _State.csiOverflow:
        if (r >= 0x30 && r <= 0x3f) {
          out.writeCharCode(r <= 0x39 ? 0x78 : r);
        } else {
          _state = _State.ground;
          _step(r, out);
        }
      case _State.oscSelector:
        if (_endsString(r, out, bel: true)) return;
        if (r >= 0x30 && r <= 0x39) {
          out.writeCharCode(r);
          _selector.writeCharCode(r);
        } else if (r == 0x3b) {
          out.writeCharCode(r);
          _state = _selector.toString() == '52' ? _State.oscDrop : _State.oscBody;
        } else {
          _state = _State.oscBody;
          _masked(r, out);
        }
      case _State.oscBody:
        if (_endsString(r, out, bel: true)) return;
        _masked(r, out);
      case _State.oscDrop:
        _endsString(r, out, bel: true);
      case _State.dcsHead:
        if (_endsString(r, out, bel: false)) return;
        if (r >= 0x20 && r <= 0x3f) {
          out.writeCharCode(r);
        } else if (r >= 0x40 && r <= 0x7e) {
          out.writeCharCode(r);
          _state = _State.string;
        } else {
          _state = _State.string;
          _masked(r, out);
        }
      case _State.string:
        if (_endsString(r, out, bel: false)) return;
        _masked(r, out);
      case _State.stringEsc:
        if (r == 0x5c) {
          // ESC \ (ST)
          out.writeCharCode(r);
          _state = _State.ground;
        } else {
          // 끝맺지 않은 ESC는 문자열을 끊고 새 시퀀스를 시작한다.
          _state = _State.esc;
          _step(r, out);
        }
    }
  }

  /// OSC·DCS 같은 문자열을 끝내는 글자면 쓰고 true.
  bool _endsString(int r, StringBuffer out, {required bool bel}) {
    if (r == _esc) {
      out.writeCharCode(r);
      _state = _State.stringEsc;
      return true;
    }
    if (r == _can || r == _sub || r == _st8 || (bel && r == _bel)) {
      out.writeCharCode(r);
      _state = _State.ground;
      return true;
    }
    return false;
  }

  void _enter(_State next) {
    _state = next;
    if (next == _State.oscSelector) _selector.clear();
    if (next == _State.csi) _csiLen = 0;
  }

  /// 문자열 내용: 구분자 `;`와 제어 문자만 두고 나머지는 `x`.
  static void _masked(int r, StringBuffer out) {
    if (r == 0x3b || _isControl(r)) {
      out.writeCharCode(r);
    } else {
      out.write('x');
    }
  }

  static void _printable(int r, StringBuffer out) {
    if (r < 0x80) {
      final letterOrDigit = (r >= 0x30 && r <= 0x39) || (r >= 0x41 && r <= 0x5a) || (r >= 0x61 && r <= 0x7a);
      out.writeCharCode(letterOrDigit ? 0x78 : r);
      return;
    }
    if (r >= 0x1f1e6 && r <= 0x1f1ff) {
      out.writeCharCode(0x1f1fd); // 지역 표시 글자: 국기 짝은 그대로, 글자는 가린다
      return;
    }
    if (r >= 0xe0020 && r <= 0xe007e) {
      out.writeCharCode(0xe0078); // 태그 글자
      return;
    }
    if (_keep(r)) {
      out.writeCharCode(r);
      return;
    }
    switch (unicodeV11.wcwidth(r)) {
      case 0:
        return;
      case 2:
        out.writeCharCode(0xac00); // 가
      default:
        out.write('?');
    }
  }

  /// 내용이 없고 칸 계산에 중요한 기호: 그대로 둔다.
  static bool _keep(int r) =>
      r == 0xb7 || // ·
      r == 0x2022 || // •
      r == 0x2026 || // …
      r == 0x200d || // ZWJ
      r == 0xfe0e ||
      r == 0xfe0f ||
      (r >= 0x2190 && r <= 0x21ff) || // 화살표
      (r >= 0x2300 && r <= 0x23ff) || // 기술 기호(Claude Code 표시 U+23BF·U+23FA)
      (r >= 0x2500 && r <= 0x2775) || // 선·블록·도형·기타 기호·딩뱃(프롬프트 U+276F, 스피너 U+273B)
      (r >= 0x2794 && r <= 0x27bf) || // 딩뱃 나머지(U+2776–2793 동그라미 숫자는 뺌)
      (r >= 0x2800 && r <= 0x28ff) || // 점자(스피너)
      (r >= 0x1f000 && r <= 0x1f0ff) || // 마작·도미노·카드
      (r >= 0x1f300 && r <= 0x1faff) || // 그림 문자·피부색(U+1F100–1F2FF 둘러싼 글자·숫자·한자는 뺌)
      r == 0xe007f; // 끝 태그
}

enum _State {
  ground,
  esc,
  escIntermediate,
  csi,
  csiOverflow,
  oscSelector,
  oscBody,
  oscDrop,
  dcsHead,
  string,
  stringEsc,
}
