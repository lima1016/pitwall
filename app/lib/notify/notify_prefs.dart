// 알림 설정 읽기 (DESIGN.md 5장 `config.toml`, 8.1 "알림 (앱)" 설정).
// 사용자가 설정 창에서 바꾼 값은 앱 설정(`app_settings.json` `notifications`)에 있고 그것이 앞선다.
// 바꾼 적 없는 값은 runtime.json과 같은 폴더의 config.toml을 읽는다. config.toml은 절대 쓰지 않는다
// (서버가 프로젝트를 저장할 때 통째로 다시 쓰므로 앱이 쓴 값이 사라질 수 있다).
// TOML 전체가 아니라 `[notifications]` 표의 `키 = true|false`와 최상위 `notifications.키 = …`만 읽는다.
// 못 읽는 것은 모두 기본값으로 떨어지고 예외를 밖으로 내지 않는다.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../api/runtime.dart';
import '../diag/diag_recorder.dart';
import '../settings/app_settings.dart';
import 'notify_rules.dart';

/// runtime.json과 같은 폴더의 config.toml (`PITWALL_HOME`, 아니면 `~/.pitwall`). 위치를 모르면 null.
File? configFile(Map<String, String> env) {
  final runtime = runtimeFile(env);
  if (runtime == null) return null;
  final sep = Platform.isWindows ? r'\' : '/';
  return File('${runtime.parent.path}${sep}config.toml');
}

/// 이 프로세스 환경의 앱 설정과 config.toml. 한 번 만들어 두고 읽은 내용 캐시를 같이 쓴다.
final _envStore = SettingsStore.forEnvironment();
final _envConfig = configFile(Platform.environment);

/// 이 프로세스 환경 기준으로 읽는다 (앱 설정 + config.toml).
NotifyPrefs readNotifyPrefsFromEnvironment() => effectiveNotifyPrefs(_envStore, _envConfig);

/// 실제로 쓰는 값: 앱 설정 > config.toml > 기본(켬). 알릴 때마다 다시 읽어 바꾼 값이 바로 적용된다.
NotifyPrefs effectiveNotifyPrefs(SettingsStore store, File? config) {
  final base = readNotifyPrefs(config);
  final o = store.loadNotifyOverrides();
  return NotifyPrefs(
    needsPermission: o['needs_permission'] ?? base.needsPermission,
    needsInput: o['needs_input'] ?? base.needsInput,
    done: o['done'] ?? base.done,
  );
}

/// 마지막으로 읽은 config.toml. 수정 시각·크기가 같으면 다시 읽지 않는다(알림마다 불린다).
({String path, (DateTime, int) stamp, NotifyPrefs prefs})? _configCache;

/// config.toml을 실제로 읽은 횟수(테스트용).
@visibleForTesting
int debugNotifyConfigReads = 0;

NotifyPrefs readNotifyPrefs(File? file) => diag.measure(DiagWork.io, () => _readNotifyPrefs(file));

NotifyPrefs _readNotifyPrefs(File? file) {
  if (file == null) return NotifyPrefs.defaults;
  try {
    final st = file.statSync();
    if (st.type == FileSystemEntityType.notFound) return NotifyPrefs.defaults;
    final stamp = (st.modified, st.size);
    if (_configCache case final c? when c.path == file.path && c.stamp == stamp) return c.prefs;
    debugNotifyConfigReads++;
    final prefs = parseNotifyPrefs(utf8.decode(file.readAsBytesSync()));
    _configCache = (path: file.path, stamp: stamp, prefs: prefs);
    return prefs;
  } on Object {
    return NotifyPrefs.defaults;
  }
}

const _section = 'notifications';

NotifyPrefs parseNotifyPrefs(String text) {
  final values = <String, bool>{};
  String? table; // 지금 줄이 속한 표 이름. 최상위면 null.
  for (var line in const LineSplitter().convert(text.startsWith('﻿') ? text.substring(1) : text)) {
    final hash = line.indexOf('#');
    if (hash >= 0) line = line.substring(0, hash);
    line = line.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('[')) {
      // `[[projects]]` 같은 배열 표는 "다른 표"다. 닫는 괄호가 없는 깨진 줄은 어느 표인지 모르니 그 아래를 읽지 않는다.
      table = line.startsWith('[[') || !line.endsWith(']') ? '' : line.substring(1, line.length - 1).trim();
      continue;
    }
    final eq = line.indexOf('=');
    if (eq <= 0) continue;
    var key = _unquote(line.substring(0, eq).trim());
    final value = switch (line.substring(eq + 1).trim()) {
      'true' => true,
      'false' => false,
      _ => null,
    };
    if (value == null) continue;
    if (table == null && key.startsWith('$_section.')) {
      key = _unquote(key.substring(_section.length + 1).trim());
    } else if (table != _section) {
      continue;
    }
    values[key] = value;
  }
  const d = NotifyPrefs.defaults;
  return NotifyPrefs(
    needsPermission: values['needs_permission'] ?? d.needsPermission,
    needsInput: values['needs_input'] ?? d.needsInput,
    done: values['done'] ?? d.done,
  );
}

String _unquote(String k) =>
    k.length >= 2 && (k.startsWith('"') && k.endsWith('"') || k.startsWith("'") && k.endsWith("'"))
    ? k.substring(1, k.length - 1)
    : k;
