// 앱 설정 (DESIGN.md 8.1 "라이트 테마", 7.2). `%APPDATA%\pitwall\app_settings.json` 한 파일.
// 필드: `theme`(앱이 읽고 쓴다), `server_exe`(사용자가 직접 넣고 앱은 읽기만 한다).
// 토큰·포트 같은 값은 절대 넣지 않는다 (runtime.json과 별개). 저장할 때 모르는 필드는 그대로 둔다.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;

enum ThemeChoice {
  light('light', ThemeMode.light),
  dark('dark', ThemeMode.dark),
  system('system', ThemeMode.system);

  const ThemeChoice(this.wire, this.mode);
  final String wire;
  final ThemeMode mode;

  static ThemeChoice parse(Object? v) {
    for (final c in values) {
      if (c.wire == v) return c;
    }
    return system;
  }
}

/// `%APPDATA%\pitwall\app_settings.json`. APPDATA를 모르면 null (저장하지 않는다).
File? settingsFile(Map<String, String> env) {
  final appData = env['APPDATA'];
  if (appData == null || appData.isEmpty) return null;
  final sep = Platform.isWindows ? r'\' : '/';
  return File('$appData${sep}pitwall${sep}app_settings.json');
}

class SettingsStore {
  SettingsStore(this.file);

  /// 이 프로세스 환경의 기본 위치.
  factory SettingsStore.forEnvironment() => SettingsStore(settingsFile(Platform.environment));

  final File? file;

  /// 파일의 JSON 객체. 없거나 깨졌거나 객체가 아니면 null. 메모장이 붙이는 BOM은 건너뛴다.
  Map<String, Object?>? _read() {
    final f = file;
    if (f == null) return null;
    try {
      if (!f.existsSync()) return null;
      var text = f.readAsStringSync();
      if (text.startsWith('﻿')) text = text.substring(1);
      final json = jsonDecode(text);
      return json is Map ? json.cast<String, Object?>() : null;
    } on Object {
      return null;
    }
  }

  /// 없거나 깨졌거나 모르는 값이면 시스템.
  ThemeChoice loadTheme() => ThemeChoice.parse(_read()?['theme']);

  /// `server_exe` 문자열(앞뒤 공백 제거). 없거나 문자열이 아니거나 비었으면 null. 경로 검증은 locate가 한다.
  String? loadServerExe() {
    final v = _read()?['server_exe'];
    return v is String && v.trim().isNotEmpty ? v.trim() : null;
  }

  /// `theme`만 바꾸고 나머지 필드(`server_exe`, 모르는 필드)는 그대로 둔다.
  /// 임시 파일에 쓴 뒤 바꿔 넣는다. 실패해도 앱은 계속 동작한다(다음 실행에 기본값).
  Future<void> saveTheme(ThemeChoice choice) async {
    final f = file;
    if (f == null) return;
    final json = {...?_read(), 'theme': choice.wire};
    try {
      await f.parent.create(recursive: true);
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(const JsonEncoder.withIndent('  ').convert(json), flush: true);
      await tmp.rename(f.path);
    } on FileSystemException {
      // 저장 실패는 조용히 넘어간다.
    }
  }
}

/// 테마 선택 상태. 바꾸면 화면에 알리고 설정 파일에 저장한다.
class ThemeController extends ChangeNotifier {
  ThemeController(this._store) : _choice = _store.loadTheme();

  final SettingsStore _store;
  ThemeChoice _choice;
  ThemeChoice get choice => _choice;

  Future<void> setChoice(ThemeChoice c) async {
    if (c == _choice) return;
    _choice = c;
    notifyListeners();
    await _store.saveTheme(c);
  }
}
