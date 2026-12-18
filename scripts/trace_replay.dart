// 진단 기록의 터미널 출력 기록(terminal.jsonl, DESIGN.md 7장 10)을 앱과 같은 터미널 설정으로 다시 그린다.
// 회사 PC에서만 화면이 어긋나는 문제를 집에서 보려고 쓴다. 키를 누른 때마다 화면과, 앱 터미널 크기와
// 서버에 보낸 크기가 다른 채로 출력을 받은 곳을 보여 준다. 기록이 새 조각에서 화면을 다시 남긴 곳(`again: segment`)에서는
// 다시 그린 화면이 앱 화면과 같은지 비교해 다르면 `!! 화면 다름`으로 알린다.
//
//   cd app && flutter pub get --offline
//   dart --packages=app/.dart_tool/package_config.json scripts/trace_replay.dart <terminal.jsonl> [칸 번호]
//
// 칸 번호를 안 주면 출력이 가장 많은 칸. 처음 화면은 글자만 남아 있어(색 없음) 첫 화면의 색은 다를 수 있다.

import 'dart:convert';
import 'dart:io';

import 'package:xterm2_core/xterm2_core.dart';

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('usage: trace_replay.dart <terminal.jsonl> [pane]');
    exit(2);
  }
  final events = [
    for (final l in File(args[0]).readAsLinesSync())
      if (l.trim().isNotEmpty) jsonDecode(l) as Map<String, dynamic>,
  ];
  final env = events.firstWhere((e) => e['k'] == 'env', orElse: () => const {});
  print('env: ${jsonEncode(env)}');
  final pane = args.length > 1 ? int.parse(args[1]) : _busiestPane(events);
  print('pane: $pane');

  Terminal? t;
  (int, int)? sent;
  var mismatchShown = false;
  var decoder = _decoder();

  Terminal fresh(int cols, int rows) {
    final term = Terminal(maxLines: 10000, windowsPtyMode: true, reflowEnabled: false);
    term.resize(cols, rows);
    decoder = _decoder();
    return term;
  }

  for (final e in events) {
    if (e['p'] != pane) {
      if (e['k'] == 'full') print('[${e['ms']}ms] 기록이 상한에 닿아 여기서 끝남');
      if (e['k'] == 'cut') print('기록 앞부분은 상한 때문에 버렸다');
      continue;
    }
    final ms = e['ms'];
    switch (e['k']) {
      case 'begin':
        final screen = (e['screen'] as List).cast<String>();
        final again = e['again'];
        if (t case final old? when again == 'segment') _compare(old, screen, e['x'] as int, e['y'] as int, ms);
        if (again == 'focus') print('[$ms ms] 포커스가 없던 동안의 출력은 기록에 없다. 앱 화면부터 다시 그린다');
        final term = t = fresh(e['cols'] as int, e['rows'] as int);
        final s = e['sent'];
        if (s is List) sent = (s[0] as int, s[1] as int);
        term.write('\x1b[H${screen.join('\r\n')}\x1b[${(e['y'] as int) + 1};${(e['x'] as int) + 1}H');
        print('[$ms ms] 시작 ${term.viewWidth}x${term.viewHeight}, 서버에 보낸 크기 ${_size(sent)}');
      case 'out':
        final term = t;
        if (term == null) continue;
        if (sent != null && sent != (term.viewWidth, term.viewHeight)) {
          if (!mismatchShown) {
            print('[$ms ms] !! 크기 어긋남: 앱 터미널 ${term.viewWidth}x${term.viewHeight}, 서버 PTY ${_size(sent)}');
          }
          mismatchShown = true;
        } else {
          mismatchShown = false;
        }
        decoder.feed(base64Decode(e['d'] as String), term);
      case 'view' || 'replay' || 'replay-done':
        t?.resize(e['cols'] as int, e['rows'] as int);
        print('[$ms ms] ${e['k']} ${e['cols']}x${e['rows']}');
      case 'sent':
        sent = (e['cols'] as int, e['rows'] as int);
        print('[$ms ms] 서버에 크기 보냄 ${_size(sent)}');
      case 'reset':
        final term = t;
        if (term != null) t = fresh(term.viewWidth, term.viewHeight);
        print('[$ms ms] reset');
      case 'key':
        if (t case final term?) _dump(term, '[$ms ms] key ${e['name']} 누르기 직전');
      case 'text':
        print('[$ms ms] 글자 ${e['n']}개 확정');
      case 'composing' || 'composing-end':
        print('[$ms ms] ${e['k']}');
      case 'skip':
        print('[$ms ms] !! 너무 큰 출력 조각이 기록에서 빠졌다. 이 뒤 화면은 다를 수 있다');
    }
  }
  if (t case final term?) _dump(term, '끝 화면');
}

/// 다시 그린 화면과 앱이 기록한 화면(같은 시각)이 다르면 처음 다른 줄을 알린다.
void _compare(Terminal t, List<String> screen, int x, int y, Object? ms) {
  final b = t.buffer;
  final top = b.lines.length - b.viewHeight;
  final mine = [for (var i = top < 0 ? 0 : top; i < b.lines.length; i++) b.lines[i].toString().trimRight()];
  final rows = mine.length > screen.length ? mine.length : screen.length;
  for (var i = 0; i < rows; i++) {
    final a = i < mine.length ? mine[i] : '';
    final c = i < screen.length ? screen[i] : '';
    if (a == c) continue;
    print('[$ms ms] !! 화면 다름 (줄 $i)\n  다시 그림|$a\n  앱 화면 |$c');
    return;
  }
  if ((b.cursorX, b.cursorY) != (x, y)) print('[$ms ms] !! 커서 다름: 다시 그림 ${b.cursorX},${b.cursorY}, 앱 $x,$y');
}

String _size((int, int)? s) => s == null ? '?' : '${s.$1}x${s.$2}';

int _busiestPane(List<Map<String, dynamic>> events) {
  final count = <int, int>{};
  for (final e in events) {
    if (e['k'] == 'out') count[e['p'] as int] = (count[e['p'] as int] ?? 0) + 1;
  }
  if (count.isEmpty) return 1;
  return count.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
}

void _dump(Terminal t, String title) {
  final b = t.buffer;
  print('---- $title (커서 ${b.cursorX},${b.cursorY})');
  final top = b.lines.length - b.viewHeight;
  for (var i = top < 0 ? 0 : top; i < b.lines.length; i++) {
    print('${(i - top).toString().padLeft(3)}|${b.lines[i].toString().trimRight()}');
  }
}

/// 조각 경계에서 잘린 UTF-8(한글)을 이어 붙인다. 앱의 터미널 칸과 같다.
class _Chunked {
  final _pending = <int>[];
  void feed(List<int> bytes, Terminal t) {
    _pending.addAll(bytes);
    var end = _pending.length;
    // 끝에 덜 온 멀티바이트 문자가 있으면 다음 조각까지 남긴다.
    for (var i = 1; i <= 3 && i <= _pending.length; i++) {
      final b = _pending[_pending.length - i];
      if (b & 0xC0 == 0x80) continue;
      final need = b >= 0xF0
          ? 4
          : b >= 0xE0
          ? 3
          : b >= 0xC0
          ? 2
          : 1;
      if (need > i) end = _pending.length - i;
      break;
    }
    t.write(utf8.decode(_pending.sublist(0, end), allowMalformed: true));
    _pending.removeRange(0, end);
  }
}

_Chunked _decoder() => _Chunked();
