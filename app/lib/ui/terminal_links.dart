// 터미널 경로 Ctrl+클릭 (DESIGN.md 8.1 "경로 Ctrl+클릭"): 줄 글자에서 경로를 찾고, 있는 경로만 탐색기로 연다.
// 터미널 출력은 믿을 수 없는 글자다. 파일은 탐색기에서 고르기만 하고 실행하지 않는다.

import 'dart:io' show FileSystemEntity, FileSystemEntityType, Platform, Process;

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
  if (index < 0 || index >= line.length || _isBreak(line.codeUnitAt(index))) return null;
  var start = index;
  while (start > 0 && !_isBreak(line.codeUnitAt(start - 1))) {
    start--;
  }
  var end = index + 1;
  while (end < line.length && !_isBreak(line.codeUnitAt(end))) {
    end++;
  }
  // 끝의 문장 부호를 뗀다. 드라이브 콜론(`C:`)은 남긴다.
  while (end - start > 2 && _trailing.contains(line[end - 1])) {
    end--;
  }
  if (index >= end) return null;
  final shown = line.substring(start, end);
  var path = shown;
  for (var m = _lineSuffix.firstMatch(path); m != null; m = _lineSuffix.firstMatch(path)) {
    path = path.substring(0, m.start);
    while (path.length > 2 && _trailing.contains(path[path.length - 1])) {
      path = path.substring(0, path.length - 1);
    }
  }
  if (path.isEmpty) return null;
  return (start: start, end: end, path: path);
}

enum TerminalPathKind { file, directory }

typedef TerminalPath = ({String path, TerminalPathKind kind});

/// [candidate]를 실제로 있는 경로로 푼다. 드라이브 절대 경로가 아니면 [workspace] 기준 상대 경로로 본다.
/// UNC·`/`·`\`·`~`로 시작하면, 너무 길면, 없으면 null.
TerminalPath? resolveTerminalPath(
  String candidate,
  String? workspace, {
  FileSystemEntityType Function(String path)? typeOf,
}) {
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
  final path = _normalize(joined);
  if (path == null) return null;
  final type = (typeOf ?? terminalPathType)(path);
  return switch (type) {
    FileSystemEntityType.file => (path: path, kind: TerminalPathKind.file),
    FileSystemEntityType.directory => (path: path, kind: TerminalPathKind.directory),
    _ => null,
  };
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

/// 터미널이 경로가 있는지 볼 때 쓰는 함수. 테스트에서 바꿔 끼운다.
FileSystemEntityType Function(String path) terminalPathType = FileSystemEntity.typeSync;

/// 탐색기를 띄우는 한 곳. 테스트에서 바꿔 끼운다. Windows가 아니면 아무 일 없음.
void Function(List<String> args) explorerLauncher = _launchExplorer;

void _launchExplorer(List<String> args) {
  if (!Platform.isWindows) return;
  Process.start('explorer.exe', args).ignore();
}
