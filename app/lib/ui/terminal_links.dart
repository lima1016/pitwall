// 터미널 경로 Ctrl+클: 줄 글자에서 경로를 찾고, 있는 경로만 탐색기로 연다.
// 터미널 출력은 믿을 수 없는 글자다. 파일은 탐색기에서 고르기만 하고 실행하지 않는다.

import 'dart:io' show FileSystemEntity, FileSystemEntityType, Platform, Process;

import 'system_open.dart' show openWebLink;

/// 경로 조각을 끊는 글자 (공백은 따로 본다).
const _breakers = '"\'`<>|()[]{},;';

/// 조각 끝에서 떼는 문장 부호.
const _trailing = '.,:;!?';

/// 조각 끝의 `:줄` 또는 `:줄:칸`.
final _lineSuffix = RegExp(r':\d+(:\d+)?$');

/// 드라이브 절대 경로 (`C:\`, `C:/`).
final _drive = RegExp(r'^[A-Za-z]:[\\/]');

/// 이보다 긴 조각은 경로로 보지 않는다.
const _maxLength = 1000;

bool _isBreak(int code) =>
    code <= 0x20 || _breakers.codeUnits.contains(code) || (code >= 0x2300 && code <= 0x25FF);

/// [line]의 [index] 글자를 덮는 경로 후보. [start]..[end]는 밑줄 칠 자리(`:줄`까지, 문장 부호 제외),
/// [path]는 `:줄`·`:줄:칸`을 뗀 경로. 없으면 null.
({int start, int end, String path})? pathCandidateAt(String line, int index) {
  final chunk = _chunkAt(line, index);
  if (chunk == null) return null;
  final start = chunk.start;
  var end = chunk.end;
  // 끝의 문장 부호를 뗀다. 드라이브 콜론(`C:`)은 남긴다.
  while (end - start > 2 && _trailing.contains(line[end - 1])) {
    end--;
  }
  if (index >= end) return null;
  final shown = line.substring(start, end);
  var path = shown;
  // 주소의 `:포트`는 줄 번호가 아니다.
  if (_webScheme.hasMatch(path)) return (start: start, end: end, path: path);
  for (var m = _lineSuffix.firstMatch(path); m != null; m = _lineSuffix.firstMatch(path)) {
    path = path.substring(0, m.start);
    while (path.length > 2 && _trailing.contains(path[path.length - 1])) {
      path = path.substring(0, path.length - 1);
    }
  }
  if (path.isEmpty) return null;
  return (start: start, end: end, path: path);
}

/// 경로 후보 하나. [parts]는 줄마다 밑줄 칠 자리(글자 위치, 끝은 제외).
typedef PathCandidate = ({List<({int row, int start, int end})> parts, String path});

/// 나뉜 경로를 위아래로 이만큼까지 잇는다.
const _maxJoin = 3;

/// Claude Code는 터미널 폭보다 조금 좁게 줄을 바꾼다. 그 여유 칸 수.
const _wrapSlack = 8;

/// [line]에서 [index]를 덮는, 끊는 글자 사이의 조각.
({int start, int end})? _chunkAt(String line, int index) {
  if (index < 0 || index >= line.length || _isBreak(line.codeUnitAt(index))) return null;
  var start = index;
  while (start > 0 && !_isBreak(line.codeUnitAt(start - 1))) {
    start--;
  }
  var end = index + 1;
  while (end < line.length && !_isBreak(line.codeUnitAt(end))) {
    end++;
  }
  return (start: start, end: end);
}

/// 차지하는 칸 수(한글 같은 넓은 글자는 둘).
int _cells(String s) => s.runes.fold(0, (n, r) => n + (r >= 0x1100 ? 2 : 1));

/// [row]줄 [index] 글자의 경로 후보들, 긴 것부터. 자동 줄바꿈과 앱이 직접 나눈 경로를 이어 본다.
/// 잘못 이은 것은 부르는 쪽이 있는 경로인지 보고 거른다.
/// [isWrapped]는 터미널이 윗줄에서 그대로 넘긴 줄인지.
List<PathCandidate> pathCandidatesAt({
  required int row,
  required int index,
  required int cols,
  required String? Function(int row) rowText,
  required bool Function(int row) isWrapped,
}) {
  final line = rowText(row);
  final here = line == null ? null : _chunkAt(line, index);
  if (line == null || here == null) return const [];

  final earlyBreaks = <int>{};
  /// [upper]줄 끝 조각과 다음 줄 첫 조각이 이어지면 그 두 조각.
  (({int start, int end}), ({int start, int end}))? joint(int upper) {
    final a = rowText(upper)?.trimRight();
    final b = rowText(upper + 1);
    if (a == null || b == null || a.isEmpty || b.trim().isEmpty) return null;
    final tail = _chunkAt(a, a.length - 1);
    final head = _chunkAt(b, b.length - b.trimLeft().length);
    if (tail == null || head == null) return null;
    final fits = _cells(a) + _cells(b.substring(head.start, head.end)) <= cols - _wrapSlack;
    if (fits && !isWrapped(upper + 1)) {
      // Codex가 직접 나눈 줄은 창을 넓힌 뒤에도 그대로 남는다.
      if (_drive.hasMatch(b.substring(head.start))) return null;
      earlyBreaks.add(upper + 1);
    }
    return (tail, head);
  }

  final up = [(row: row, start: here.start, end: here.end)];
  while (up.length <= _maxJoin) {
    final j = joint(up.first.row - 1);
    if (j == null || j.$2.start != up.first.start) break;
    up.insert(0, (row: up.first.row - 1, start: j.$1.start, end: j.$1.end));
  }
  final parts = [...up];
  while (parts.length - up.length < _maxJoin) {
    final j = joint(parts.last.row);
    if (j == null || j.$1.end != parts.last.end) break;
    parts.add((row: parts.last.row + 1, start: j.$2.start, end: j.$2.end));
  }

  final out = <PathCandidate>[];
  final at = up.length - 1;
  for (var from = 0; from <= at; from++) {
    for (var to = parts.length - 1; to >= at; to--) {
      final used = parts.sublist(from, to + 1);
      final text = [for (final q in used) rowText(q.row)!.substring(q.start, q.end)].join();
      if (used.length > 1 && !text.contains(RegExp(r'[\\/]'))) continue;
      var offset = index - here.start;
      for (final q in used.takeWhile((q) => q.row < row)) {
        offset += q.end - q.start;
      }
      final found = pathCandidateAt(text, offset);
      if (found == null) continue;
      // 여백이 있는 줄까지 이을 때는 일반 문장이나 웹 주소가 합쳐지지 않게 한다.
      if (used.skip(1).any((q) => earlyBreaks.contains(q.row)) &&
          (!_drive.hasMatch(found.path) || !RegExp(r'\.[\w-]+$').hasMatch(found.path))) {
        continue;
      }
      var left = found.end;
      final cut = <({int row, int start, int end})>[];
      for (final q in used) {
        if (left <= 0) break;
        final n = left < q.end - q.start ? left : q.end - q.start;
        cut.add((row: q.row, start: q.start, end: q.start + n));
        left -= n;
      }
      out.add((parts: cut, path: found.path));
    }
  }
  out.sort((a, b) => b.path.length.compareTo(a.path.length));
  return out;
}

/// 주소 첫머리. 이것으로 시작하는 조각만 주소로 본다.
final _webScheme = RegExp(r'^https?://', caseSensitive: false);

/// 이보다 긴 주소는 열지 않는다.
const _maxUrlLength = 2000;

/// [candidate]가 http·https 주소면 그 주소(붙은 한글 같은 ASCII 밖 글자부터는 뗀다), 아니면 null.
/// 그 밖의 형식(`file:`, `javascript:` 등)은 열지 않는다.
String? terminalUrlOf(String candidate) {
  if (!_webScheme.hasMatch(candidate)) return null;
  var end = 0;
  while (end < candidate.length) {
    final c = candidate.codeUnitAt(end);
    if (c <= 0x20 || c >= 0x7F) break;
    end++;
  }
  var url = candidate.substring(0, end);
  while (url.isNotEmpty && _trailing.contains(url[url.length - 1])) {
    url = url.substring(0, url.length - 1);
  }
  if (url.length > _maxUrlLength) return null;
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty || (uri.scheme != 'http' && uri.scheme != 'https')) return null;
  return url;
}

/// 주소를 기본 브라우저로 여는 한 곳. 테스트에서 바꿔 끼운다. http·https만 넘긴다([terminalUrlOf]).
void Function(String url) urlLauncher = _launchUrl;

void _launchUrl(String url) {
  if (terminalUrlOf(url) == null) return;
  if (Platform.isMacOS) {
    Process.start('/usr/bin/open', ['--', url]).ignore();
  } else if (Platform.isWindows) {
    try {
      openWebLink(url);
    } catch (_) {
      // 열 브라우저가 없으면 아무 일 없음(경로 Ctrl+클릭과 같다).
    }
  }
}

enum TerminalPathKind { file, directory }

typedef TerminalPath = ({String path, TerminalPathKind kind});

/// [candidate]를 절대 경로로 바꾼다(디스크는 보지 않는다). 드라이브 절대 경로가 아니면 [workspace] 기준 상대 경로로 본다.
/// UNC·`/`·`\`·`~`로 시작하면, 너무 길면 null.
String? terminalAbsolutePath(String candidate, String? workspace) {
  if (candidate.isEmpty || candidate.length > _maxLength) return null;
  final String joined;
  if (_drive.hasMatch(candidate)) {
    joined = candidate;
  } else {
    final first = candidate[0];
    if (first == '/' || first == r'\' || first == '~') return null;
    if (workspace == null || workspace.isEmpty || !_drive.hasMatch(workspace)) return null;
    joined = '$workspace\\$candidate';
  }
  return _normalize(joined);
}

/// 파일·폴더면 [TerminalPath], 아니면(없음 포함) null.
TerminalPath? terminalPathOf(String path, FileSystemEntityType type) => switch (type) {
  FileSystemEntityType.file => (path: path, kind: TerminalPathKind.file),
  FileSystemEntityType.directory => (path: path, kind: TerminalPathKind.directory),
  _ => null,
};

/// [terminalAbsolutePath]로 바꾸고 [typeOf]로 있는지 본다. 없으면 null.
TerminalPath? resolveTerminalPath(
  String candidate,
  String? workspace, {
  required FileSystemEntityType Function(String path) typeOf,
}) {
  final path = terminalAbsolutePath(candidate, workspace);
  return path == null ? null : terminalPathOf(path, typeOf(path));
}

/// 경로 종류를 [terminalPathType]으로 비동기로 보고 [ttl] 동안 기억한다(없음도). Ctrl을 누른 채 마우스를 움직일
/// 때마다 디스크를 보면 네트워크 드라이브에서 UI가 멈춘다. 같은 경로를 동시에 물으면 한 번만 본다.
class TerminalPathCache {
  TerminalPathCache({
    this.ttl = const Duration(seconds: 3),
    DateTime Function()? now,
    this.typeOf,
  }) : _now = now ?? DateTime.now;

  final Duration ttl;
  final DateTime Function() _now;

  /// 없으면 [terminalPathType].
  final Future<FileSystemEntityType> Function(String path)? typeOf;

  /// 이만큼 차면 비운다(기억은 잠깐이다).
  static const maxEntries = 256;
  final _known = <String, ({FileSystemEntityType type, DateTime at})>{};
  final _pending = <String, Future<FileSystemEntityType>>{};

  /// 기억해 둔 종류. 모르거나 [ttl]이 지났으면 null.
  FileSystemEntityType? known(String path) {
    final k = _known[path];
    if (k == null) return null;
    if (_now().difference(k.at) > ttl) {
      _known.remove(path);
      return null;
    }
    return k.type;
  }

  /// 종류를 본다. 실패하면 없음.
  Future<FileSystemEntityType> lookup(String path) {
    if (known(path) case final t?) return Future.value(t);
    return _pending[path] ??= () async {
      FileSystemEntityType t;
      try {
        t = await (typeOf ?? terminalPathType)(path);
      } catch (_) {
        t = FileSystemEntityType.notFound;
      }
      _pending.remove(path);
      if (_known.length >= maxEntries) _known.clear();
      _known[path] = (type: t, at: _now());
      return t;
    }();
  }
}

/// `C:\a\.\b\..\c` → `C:\a\c`. 구분자는 `\`. 드라이브 위로 올라가면 null.
String? _normalize(String path) {
  final parts = path.split(RegExp(r'[\\/]+'));
  final drive = parts.first.toUpperCase();
  final out = <String>[];
  for (final p in parts.skip(1)) {
    if (p.isEmpty || p == '.') continue;
    if (p == '..') {
      if (out.isEmpty) return null;
      out.removeLast();
      continue;
    }
    out.add(p);
  }
  return out.isEmpty ? '$drive\\' : '$drive\\${out.join(r'\')}';
}

/// 탐색기 인자: 폴더는 그 폴더를 열고, 파일은 그 폴더를 열어 파일을 고르기만 한다(실행하지 않는다).
List<String> explorerArgs(TerminalPath target) =>
    target.kind == TerminalPathKind.directory ? [target.path] : ['/select,', target.path];

/// 터미널이 경로가 있는지 볼 때 쓰는 함수. UI를 막지 않게 비동기다. 테스트에서 바꿔 끼운다.
Future<FileSystemEntityType> Function(String path) terminalPathType = FileSystemEntity.type;

/// 탐색기를 띄우는 한 곳. 테스트에서 바꿔 끼운다. macOS는 Finder(`open`), 그 밖의 OS는 아무 일 없음.
void Function(List<String> args) explorerLauncher = _launchExplorer;

void _launchExplorer(List<String> args) {
  if (Platform.isMacOS) {
    Process.start('/usr/bin/open', finderArgs(args)).ignore();
    return;
  }
  if (!Platform.isWindows) return;
  Process.start('explorer.exe', args).ignore();
}

/// [explorerArgs]를 macOS `open` 인자로: 파일은 Finder에서 고르기만(`-R`), 폴더는 연다. 실행하지 않는다.
/// `--` 뒤에 두어 `-`로 시작하는 경로를 옵션으로 읽지 않게 한다.
List<String> finderArgs(List<String> explorer) =>
    explorer.length == 2 && explorer.first == '/select,' ? ['-R', '--', explorer[1]] : ['--', ...explorer];
