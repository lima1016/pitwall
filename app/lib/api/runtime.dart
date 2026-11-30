// runtime.json 읽기 (DESIGN.md 7.1). 서버가 시작할 때 쓰는 { port, token, pid }.
// 토큰은 메모리에만 두고 toString·로그·화면 어디에도 내보내지 않는다.

import 'dart:convert';
import 'dart:io';

/// 서버 접속 정보. `toString`에 토큰을 넣지 않는다.
class RuntimeInfo {
  const RuntimeInfo({required this.port, required this.token, this.pid});

  final int port;
  final String token;

  /// 파일을 쓴 서버 프로세스 pid. 없거나 숫자가 아니면 null (7.2 살아 있는 서버 판정에 쓴다).
  final int? pid;

  @override
  String toString() => 'RuntimeInfo(port: $port, pid: $pid)';
}

sealed class RuntimeResult {
  const RuntimeResult();
}

class RuntimeOk extends RuntimeResult {
  const RuntimeOk(this.info);
  final RuntimeInfo info;

  @override
  String toString() => 'RuntimeOk($info)';
}

/// 파일이 없다: 서버가 꺼져 있다 (서버는 종료할 때 파일을 지운다).
class RuntimeMissing extends RuntimeResult {
  const RuntimeMissing();
}

/// 파일은 있지만 읽을 수 없거나 내용이 틀렸다.
class RuntimeInvalid extends RuntimeResult {
  const RuntimeInvalid();
}

/// `pitwall_core::paths::pitwall_home()`과 같은 규칙:
/// `PITWALL_HOME`이 비어 있지 않으면 그 아래, 아니면 `%USERPROFILE%\.pitwall`.
File? runtimeFile(Map<String, String> env) {
  final sep = Platform.isWindows ? r'\' : '/';
  final custom = env['PITWALL_HOME'];
  if (custom != null && custom.isNotEmpty) {
    return File('$custom${sep}runtime.json');
  }
  final home = env['USERPROFILE'] ?? env['HOME'];
  if (home == null || home.isEmpty) return null;
  return File('$home$sep.pitwall${sep}runtime.json');
}

/// 이 프로세스 환경 기준 runtime.json을 읽는다.
RuntimeResult readRuntime() => readRuntimeFile(runtimeFile(Platform.environment));

RuntimeResult readRuntimeFile(File? file) {
  if (file == null) return const RuntimeMissing();
  final String text;
  try {
    if (!file.existsSync()) return const RuntimeMissing();
    text = file.readAsStringSync();
  } on FileSystemException {
    // 지우는 순간과 겹치면 사라졌을 수 있다.
    return file.existsSync() ? const RuntimeInvalid() : const RuntimeMissing();
  } on FormatException {
    return const RuntimeInvalid();
  }
  final Object? json;
  try {
    json = jsonDecode(text.startsWith('﻿') ? text.substring(1) : text);
  } on FormatException {
    return const RuntimeInvalid();
  }
  if (json is! Map) return const RuntimeInvalid();
  final port = json['port'];
  final token = json['token'];
  if (port is! int || port < 1 || port > 65535) return const RuntimeInvalid();
  if (token is! String || token.isEmpty) return const RuntimeInvalid();
  final pid = json['pid'];
  return RuntimeOk(RuntimeInfo(port: port, token: token, pid: pid is int && pid > 0 ? pid : null));
}
