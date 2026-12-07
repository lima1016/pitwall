// 앱 쪽 파일 폴더 (DESIGN.md 5장 "앱 쪽 파일").
// Windows `%APPDATA%\pitwall`, macOS `~/Library/Application Support/pitwall`.

import 'dart:io';

/// 앱 파일 폴더. 환경 변수를 모르면 null(저장·기록하지 않는다). [macos]는 테스트용.
String? appDataDir(Map<String, String> env, {bool? macos}) {
  if (macos ?? Platform.isMacOS) {
    final home = env['HOME'];
    if (home == null || home.isEmpty) return null;
    return '$home/Library/Application Support/pitwall';
  }
  final appData = env['APPDATA'];
  if (appData == null || appData.isEmpty) return null;
  return '$appData${appDataSep(macos: false)}pitwall';
}

/// [appDataDir] 아래 경로를 이을 때 쓰는 구분자.
String appDataSep({bool? macos}) => Platform.isWindows && !(macos ?? false) ? r'\' : '/';
