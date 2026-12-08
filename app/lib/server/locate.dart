// 서버 실행 파일(Windows `pitwall.exe`, macOS `pitwall`) 찾기 (DESIGN.md 7.2).
// 순서: (1) 앱 실행 파일과 같은 폴더 (2) app_settings.json의 server_exe (3) PATH.
// 조건: 절대 경로, 파일 이름이 정확히 서버 이름(대소문자 무시), 일반 파일로 존재.
// macOS는 `pitwall.app/Contents/MacOS/`에 앱(`pitwall_app`)과 서버(`pitwall`)가 함께 있다.
// 하드코딩한 개발 경로는 두지 않는다.

import 'dart:io';

/// 서버 실행 파일 이름. [windows]는 테스트용.
String serverExeNameFor({bool? windows}) => (windows ?? Platform.isWindows) ? 'pitwall.exe' : 'pitwall';

/// 이 OS의 서버 실행 파일 이름.
String get serverExeName => serverExeNameFor();

enum ExeSource { besideApp, settings, path }

sealed class LocateResult {
  const LocateResult();
}

class ExeFound extends LocateResult {
  const ExeFound(this.path, this.source);
  final String path;
  final ExeSource source;
}

/// 못 찾았다. [searched]는 화면에 보여 줄 본 위치 목록(순서대로).
class ExeNotFound extends LocateResult {
  const ExeNotFound(this.searched);
  final List<String> searched;
}

typedef IsFile = bool Function(String path);

bool _isFileOnDisk(String path) {
  try {
    return FileSystemEntity.typeSync(path) == FileSystemEntityType.file;
  } on FileSystemException {
    return false;
  }
}

/// Windows 절대 경로: `C:\…`, `C:/…`, UNC `\\server\share\…`.
bool isAbsoluteWindowsPath(String p) => RegExp(r'^[A-Za-z]:[\\/]').hasMatch(p) || p.startsWith(r'\\');

bool _isAbsolute(String p, bool windows) => windows ? isAbsoluteWindowsPath(p) : p.startsWith('/');

String dirnameOf(String p) {
  final i = p.lastIndexOf(RegExp(r'[\\/]'));
  return i <= 0 ? p : p.substring(0, i);
}

String basenameOf(String p) {
  final i = p.lastIndexOf(RegExp(r'[\\/]'));
  return i < 0 ? p : p.substring(i + 1);
}

String _join(String dir, String name, bool windows) =>
    dir.endsWith(r'\') || dir.endsWith('/') ? '$dir$name' : '$dir${windows ? r'\' : '/'}$name';

/// 서버 실행 파일을 찾는다. [windows]는 테스트용(기본은 이 OS).
LocateResult locateServerExe({
  required String appExe,
  required String? settingsExe,
  required String? pathEnv,
  IsFile isFile = _isFileOnDisk,
  bool? windows,
}) {
  final win = windows ?? Platform.isWindows;
  final name = serverExeNameFor(windows: win);
  bool acceptable(String p) => _isAbsolute(p, win) && basenameOf(p).toLowerCase() == name && isFile(p);
  final searched = <String>[];

  // (1) 앱 실행 파일 옆
  if (_isAbsolute(appExe, win)) {
    final beside = _join(dirnameOf(appExe), name, win);
    searched.add(beside);
    if (acceptable(beside)) return ExeFound(beside, ExeSource.besideApp);
  }

  // (2) 설정. 조건에 안 맞으면 무시하고 다음으로.
  final s = settingsExe?.trim();
  if (s != null && s.isNotEmpty) {
    searched.add(s);
    if (acceptable(s)) return ExeFound(s, ExeSource.settings);
  }

  // (3) PATH. 상대 경로 항목(`.` 등)은 현재 폴더 바꿔치기를 막으려고 건너뛴다.
  final seen = <String>{};
  for (var dir in (pathEnv ?? '').split(win ? ';' : ':')) {
    dir = dir.trim();
    if (dir.length >= 2 && dir.startsWith('"') && dir.endsWith('"')) dir = dir.substring(1, dir.length - 1);
    if (dir.isEmpty || !_isAbsolute(dir, win)) continue;
    final candidate = _join(dir, name, win);
    if (!seen.add(candidate.toLowerCase())) continue;
    if (acceptable(candidate)) return ExeFound(candidate, ExeSource.path);
  }
  searched.add('PATH');
  return ExeNotFound(searched);
}
