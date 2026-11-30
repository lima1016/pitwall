// 앱 설정 파일 `%APPDATA%\pitwall\app_settings.json`에서 서버 실행 파일 경로만 읽는다 (DESIGN.md 7.2, 8.1).
// 테마 저장(M5.2)과 같은 파일이다. 이 코드는 읽기만 하고 쓰지 않는다. `server_exe`는 사용자가 직접 넣는다.

import 'dart:convert';
import 'dart:io';

File? appSettingsFile(Map<String, String> env) {
  final appData = env['APPDATA'];
  if (appData == null || appData.isEmpty) return null;
  return File('$appData\\pitwall\\app_settings.json');
}

/// `server_exe` 문자열. 파일이 없거나 깨졌거나 문자열이 아니면 null. 경로 검증은 locate가 한다.
String? readServerExeSetting(File? file) {
  if (file == null) return null;
  try {
    var text = file.readAsStringSync();
    if (text.startsWith('﻿')) text = text.substring(1);
    final json = jsonDecode(text);
    final v = json is Map ? json['server_exe'] : null;
    return v is String && v.trim().isNotEmpty ? v.trim() : null;
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
}
