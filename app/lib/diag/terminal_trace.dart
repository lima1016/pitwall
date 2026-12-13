// 진단 기록의 터미널 출력 기록 (DESIGN.md 7장 10).
// 회사 PC에서만 화면이 어긋나는 문제(지운 글자가 남음, 줄이 한 칸 밀림)를 집에서 다시 그려 보려고 남긴다.
// 개발자 칸에서 켰을 때만 만든다. 메모리에 모았다가 기록을 끝낼 때 파일 하나로 쓴다.
// 남기는 것: 포커스된 칸의 출력 바이트, 칸을 처음 볼 때의 화면, 크기, 키 이름, 확정한 글자 수.
// 친 글자 내용은 남기지 않는다(출력에 echo된 것은 화면과 같으니 남는다).

import 'dart:convert';

class TerminalTrace {
  TerminalTrace({required Map<String, Object?> header, this.maxBytes = 2 * 1024 * 1024, DateTime Function()? clock})
    : _clock = clock ?? DateTime.now {
    _start = _clock();
    _append(jsonEncode({'k': 'env', ...header}));
  }

  /// 이만큼 차면 더 남기지 않는다. 다시 그리려면 앞부분부터 있어야 하므로 오래된 것을 버리지 않는다.
  final int maxBytes;
  final DateTime Function() _clock;
  late final DateTime _start;
  final _lines = <String>[];
  int _bytes = 0;
  int _panes = 0;

  /// 상한에 닿아 멈췄다.
  bool full = false;

  int get bytes => _bytes;

  void _append(String line) {
    final size = utf8.encode(line).length + 1;
    // 64비트 경과 시간과 줄바꿈을 포함한 마지막 표시의 공간을 남긴다.
    if (_bytes + size + 40 <= maxBytes) {
      _lines.add(line);
      _bytes += size;
      return;
    }
    full = true;
    final end = jsonEncode({'ms': _clock().difference(_start).inMilliseconds, 'k': 'full'});
    if (_bytes + end.length + 1 <= maxBytes) {
      _lines.add(end);
      _bytes += end.length + 1;
    }
  }

  void _add(int pane, String kind, Map<String, Object?> fields) {
    if (full) return;
    final line = jsonEncode({'ms': _clock().difference(_start).inMilliseconds, 'p': pane, 'k': kind, ...fields});
    _append(line);
  }

  /// 칸 하나를 처음 볼 때: 그때 화면과 커서, 서버에 마지막으로 보낸 크기([sent]). 이 뒤 출력은 이 화면 위에 그린 것이다.
  /// 칸 번호를 돌려준다.
  int begin({
    required int cols,
    required int rows,
    required int cursorX,
    required int cursorY,
    required List<String> screen,
    (int, int)? sent,
  }) {
    final pane = ++_panes;
    _add(pane, 'begin', {
      'cols': cols,
      'rows': rows,
      'x': cursorX,
      'y': cursorY,
      if (sent != null) 'sent': [sent.$1, sent.$2],
      'screen': screen,
    });
    return pane;
  }

  void output(int pane, List<int> data) => _add(pane, 'out', {'d': base64Encode(data)});

  /// 크기: `view`(화면이 정함), `sent`(서버에 보냄), `replay`(지난 출력을 그 크기로 다시 그림), `replay-done`.
  void size(int pane, String kind, int cols, int rows) => _add(pane, kind, {'cols': cols, 'rows': rows});

  /// 터미널을 지우고 새로 받음(`reset`) 같은 표시.
  void mark(int pane, String kind) => _add(pane, kind, const {});

  /// 글자가 아닌 키(backspace, enter, …)의 이름.
  void key(int pane, String name) => _add(pane, 'key', {'name': name});

  /// 텍스트 입력으로 확정해 보낸 글자 수. 내용은 남기지 않는다.
  void text(int pane, int chars) => _add(pane, 'text', {'n': chars});

  String toJsonl() => _lines.isEmpty ? '' : '${_lines.join('\n')}\n';
}
