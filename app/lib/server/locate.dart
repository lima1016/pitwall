// 서버 실행 파일(pitwall.exe) 찾기 (DESIGN.md 7.2).
// 순서: (1) 앱 exe와 같은 폴더 (2) app_settings.json의 server_exe (3) PATH.
// 조건: 절대 경로, 파일 이름이 정확히 pitwall.exe(대소문자 무시), 일반 파일로 존재.
// 하드코딩한 개발 경로는 두지 않는다.

import 'dart:io';

const serverExeName = 'pitwall.exe';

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

String dirnameOf(String p) {
  final i = p.lastIndexOf(RegExp(r'[\\/]'));
  return i <= 0 ? p : p.substring(0, i);
}

String basenameOf(String p) {
  final i = p.lastIndexOf(RegExp(r'[\\/]'));
  return i < 0 ? p : p.substring(i + 1);
}

String _join(String dir, String name) =>
    dir.endsWith(r'\') || dir.endsWith('/') ? '$dir$name' : '$dir\\$name';

bool _acceptable(String p, IsFile isFile) =>
    isAbsoluteWindowsPath(p) && basenameOf(p).toLowerCase() == serverExeName && isFile(p);

LocateResult locateServerExe({
  required String appExe,
  required String? settingsExe,
  required String? pathEnv,
  IsFile isFile = _isFileOnDisk,
}) {
  final searched = <String>[];

  // (1) 앱 exe 옆
  if (isAbsoluteWindowsPath(appExe)) {
    final beside = _join(dirnameOf(appExe), serverExeName);
    searched.add(beside);
    if (_acceptable(beside, isFile)) return ExeFound(beside, ExeSource.besideApp);
  }

  // (2) 설정. 조건에 안 맞으면 무시하고 다음으로.
  final s = settingsExe?.trim();
  if (s != null && s.isNotEmpty) {
    searched.add(s);
    if (_acceptable(s, isFile)) return ExeFound(s, ExeSource.settings);
  }

  // (3) PATH. 상대 경로 항목(`.` 등)은 현재 폴더 바꿔치기를 막으려고 건너뛴다.
  final seen = <String>{};
  for (var dir in (pathEnv ?? '').split(';')) {
    dir = dir.trim();
    if (dir.length >= 2 && dir.startsWith('"') && dir.endsWith('"')) dir = dir.substring(1, dir.length - 1);
    if (dir.isEmpty || !isAbsoluteWindowsPath(dir)) continue;
    final candidate = _join(dir, serverExeName);
    if (!seen.add(candidate.toLowerCase())) continue;
    if (_acceptable(candidate, isFile)) return ExeFound(candidate, ExeSource.path);
  }
  searched.add('PATH');
  return ExeNotFound(searched);
}
