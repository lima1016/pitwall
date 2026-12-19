// 진단 기록의 터미널 출력 기록 (DESIGN.md 7장 10).
// 회사 PC에서만 화면이 어긋나는 문제(지운 글자가 남음, 줄이 한 칸 밀림)를 집에서 다시 그려 보려고 남긴다.
// 개발자 칸에서 켰을 때만 만든다. 메모리에 모았다가 기록을 끝낼 때 파일 하나로 쓴다.
// 상한을 넘으면 오래된 앞부분을 조각 단위로 버린다. 조각마다 칸이 그때 화면부터 다시 남기므로 남은 부분만으로 다시 그릴 수 있다.
// 남기는 것: 포커스된 칸의 출력 바이트, 칸을 처음 볼 때의 화면, 크기, 키 이름, 확정한 글자 수.
// 친 글자 내용은 남기지 않는다. 출력·화면은 [TraceMask]로 글자를 가려서 남긴다(폭·이스케이프는 그대로).

import 'dart:collection';
import 'dart:convert';

import 'trace_mask.dart';

class TerminalTrace {
  TerminalTrace({required Map<String, Object?> header, this.maxBytes = 8 * 1024 * 1024, DateTime Function()? clock})
    : _clock = clock ?? DateTime.now {
    _start = _clock();
    _header = jsonEncode({'k': 'env', ...header});
  }

  /// 파일 전체(UTF-8, 줄바꿈 포함)가 이 크기를 넘지 않게 오래된 조각부터 버린다.
  final int maxBytes;
  final DateTime Function() _clock;
  late final DateTime _start;
  late final String _header;
  static const _cutLine = '{"k":"cut"}';

  /// 조각 하나의 크기. 버릴 때 이만큼씩 버린다.
  int get _segmentBytes => maxBytes ~/ 4;
  final _segments = ListQueue<_Segment>()..add(_Segment());
  int _segmentsBytes = 0;
  int _panes = 0;
  final _masks = <int, TraceMask>{};

  /// 새 조각이 시작될 때마다 바뀐다. 칸은 이 값이 바뀌면 다음에 쓰기 전에 화면부터 다시 남긴다([begin]의 `again`).
  int generation = 0;

  /// 앞부분을 버린 적이 있다.
  bool cut = false;

  int get bytes => _size(_header) + (cut ? _size(_cutLine) : 0) + _segmentsBytes;

  static int _size(String line) => utf8.encode(line).length + 1;

  void _append(String line, int size) {
    final seg = _segments.last;
    seg.lines.add(line);
    seg.bytes += size;
    _segmentsBytes += size;
    while (_segments.length > 1 && bytes + (cut ? 0 : _size(_cutLine)) > maxBytes) {
      _segmentsBytes -= _segments.removeFirst().bytes;
      cut = true;
    }
    if (seg.bytes >= _segmentBytes) {
      _segments.add(_Segment());
      generation++;
    }
  }

  void _add(int pane, String kind, Map<String, Object?> fields) {
    final ms = _clock().difference(_start).inMilliseconds;
    final line = jsonEncode({'ms': ms, 'p': pane, 'k': kind, ...fields});
    final size = _size(line);
    if (size <= _segmentBytes) {
      _append(line, size);
      return;
    }
    // 조각보다 큰 한 줄(아주 큰 출력 조각)은 남기지 않고 빠졌다는 것만 남긴다.
    final skip = jsonEncode({'ms': ms, 'p': pane, 'k': 'skip'});
    _append(skip, _size(skip));
  }

  /// 칸 하나를 처음 볼 때: 그때 화면과 커서, 서버에 마지막으로 보낸 크기([sent]). 이 뒤 출력은 이 화면 위에 그린 것이다.
  /// 칸 번호를 돌려준다. 같은 칸이 다시 남길 때는 [pane]에 그 번호와 [again]에 까닭을 준다:
  /// `segment`(새 조각, 다시 그린 화면과 같아야 한다), `focus`(포커스가 없던 동안 출력을 못 남김).
  int begin({
    int? pane,
    String? again,
    required int cols,
    required int rows,
    required int cursorX,
    required int cursorY,
    required List<String> screen,
    (int, int)? sent,
  }) {
    final id = pane ?? ++_panes;
    // 포커스가 없던 동안 놓친 출력이 있으면 그 사이 이스케이프 상태를 모르니 가리개를 새로 시작한다.
    if (again != 'segment') _masks.remove(id);
    _add(id, 'begin', {
      'again': ?again,
      'cols': cols,
      'rows': rows,
      'x': cursorX,
      'y': cursorY,
      if (sent != null) 'sent': [sent.$1, sent.$2],
      'screen': [for (final line in screen) TraceMask.screen(line)],
    });
    return id;
  }

  /// 출력 조각. 글자를 가린 바이트만 남긴다.
  void output(int pane, List<int> data) =>
      _add(pane, 'out', {'d': base64Encode((_masks[pane] ??= TraceMask()).output(data))});

  /// 크기: `view`(화면이 정함), `sent`(서버에 보냄), `replay`(지난 출력을 그 크기로 다시 그림), `replay-done`.
  void size(int pane, String kind, int cols, int rows) => _add(pane, kind, {'cols': cols, 'rows': rows});

  /// 터미널을 지우고 새로 받음(`reset`) 같은 표시.
  void mark(int pane, String kind) => _add(pane, kind, const {});

  /// 글자가 아닌 키(backspace, enter, …)의 이름.
  void key(int pane, String name) => _add(pane, 'key', {'name': name});

  /// 텍스트 입력으로 확정해 보낸 글자 수. 내용은 남기지 않는다.
  void text(int pane, int chars) => _add(pane, 'text', {'n': chars});

  String toJsonl() {
    final out = StringBuffer()..writeln(_header);
    if (cut) out.writeln(_cutLine);
    for (final seg in _segments) {
      for (final l in seg.lines) {
        out.writeln(l);
      }
    }
    return out.toString();
  }
}

class _Segment {
  final lines = <String>[];
  int bytes = 0;
}
