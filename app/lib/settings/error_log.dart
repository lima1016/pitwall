// 앱 오류 기록 (DESIGN.md M6.7 "앱 오류 기록").
// 잡은 오류를 `%APPDATA%\pitwall\logs\app.log`에 머리 한 줄(시각·종류·메시지 앞 500자)과 스택으로 남긴다.
// 1MB를 넘으면 `app.log.1` 하나로 돌린다. 프롬프트·터미널 내용은 일부러 넣지 않는다.
// 쓰기에 실패해도 앱은 계속 돈다.

import 'dart:io';

import 'package:flutter/foundation.dart';

/// 기본 위치. APPDATA를 모르면 null(기록하지 않는다).
File? errorLogFile(Map<String, String> env) {
  final appData = env['APPDATA'];
  if (appData == null || appData.isEmpty) return null;
  final sep = Platform.isWindows ? r'\' : '/';
  return File('$appData${sep}pitwall${sep}logs${sep}app.log');
}

class ErrorLog {
  ErrorLog(this.file, {this.maxBytes = 1024 * 1024, this.maxMessage = 500, this.maxStackLines = 40, DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final File? file;

  /// 이보다 커지면 `.1`로 돌린다.
  final int maxBytes;

  /// 머리 줄에 넣는 오류 메시지 최대 글자 수.
  final int maxMessage;
  final int maxStackLines;
  final DateTime Function() _clock;

  File? get previous {
    final f = file;
    return f == null ? null : File('${f.path}.1');
  }

  /// 오류 하나를 남긴다. 실패는 조용히 넘긴다.
  void record(String kind, Object error, StackTrace? stack) {
    final f = file;
    if (f == null) return;
    try {
      final text = _format(kind, error, stack);
      f.parent.createSync(recursive: true);
      if (f.existsSync() && f.lengthSync() + text.length > maxBytes && f.lengthSync() > 0) {
        final old = previous!;
        if (old.existsSync()) old.deleteSync();
        f.renameSync(old.path);
      }
      f.writeAsStringSync(text, mode: FileMode.append, flush: true);
    } on Object {
      // 로그 때문에 앱이 멈추면 안 된다.
    }
  }

  String _format(String kind, Object error, StackTrace? stack) {
    var message = '$error'.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (message.length > maxMessage) message = '${message.substring(0, maxMessage)}…';
    final b = StringBuffer('${_clock().toIso8601String()} [$kind] $message\n');
    if (stack != null) {
      final lines = '$stack'.split('\n').where((l) => l.trim().isNotEmpty).take(maxStackLines);
      for (final l in lines) {
        b.writeln('    $l');
      }
    }
    return b.toString();
  }

  /// 프레임워크 오류와 잡지 못한 비동기 오류를 기록하게 한다. 기존 처리도 그대로 부른다.
  void install() {
    final previousFlutter = FlutterError.onError;
    FlutterError.onError = (details) {
      record('flutter', details.exception, details.stack);
      previousFlutter?.call(details);
    };
    final dispatcher = PlatformDispatcher.instance;
    final previousPlatform = dispatcher.onError;
    dispatcher.onError = (error, stack) {
      record('uncaught', error, stack);
      return previousPlatform?.call(error, stack) ?? false;
    };
  }
}
