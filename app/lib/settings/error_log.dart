// 앱 오류 기록.
// 잡은 오류를 `%APPDATA%\pitwall\logs\app.log`에 머리 한 줄(시각·종류·오류 타입)과 소스 위치으로 남긴다.
// 1MB를 넘으면 `app.log.1` 하나로 돌린다. 프롬프트·터미널 내용은 일부러 넣지 않는다.
// 쓰기에 실패해도 앱은 계속 돈다. 같은 오류가 잇따르면 횟수만 세고, 1분에 30개까지만 쓴다.
// 파일 쓰기는 UI 스레드를 막지 않게 모아서 비동기로 한다.

import 'dart:io';

import 'package:flutter/foundation.dart';

import '../diag/diag_recorder.dart';
import 'app_dir.dart';

/// 기본 위치 `<앱 폴더>/logs/app.log` ([appDataDir]). 폴더를 모르면 null(기록하지 않는다).
File? errorLogFile(Map<String, String> env, {bool? macos}) {
  final dir = appDataDir(env, macos: macos);
  if (dir == null) return null;
  final sep = appDataSep(macos: macos);
  return File('$dir${sep}logs${sep}app.log');
}

class ErrorLog {
  ErrorLog(
    this.file, {
    this.maxBytes = 1024 * 1024,
    this.maxMessage = 500,
    this.maxStackLines = 40,
    this.window = const Duration(minutes: 1),
    this.maxPerWindow = 30,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final File? file;

  /// 이보다 커지면 `.1`로 돌린다.
  final int maxBytes;

  /// 머리 줄에 넣는 오류 메시지 최대 글자 수.
  final int maxMessage;
  final int maxStackLines;

  /// 같은 오류가 이 시간 안에 다시 나면 세기만 한다. 이 시간마다 [maxPerWindow]개까지만 쓴다.
  final Duration window;
  final int maxPerWindow;
  final DateTime Function() _clock;

  File? get previous {
    final f = file;
    return f == null ? null : File('${f.path}.1');
  }

  // 같은 오류 묶기와 쓰기 한도. 빌드마다 같은 오류가 나도 파일이 매 프레임 커지지 않게 한다.
  String? _lastKey;
  DateTime? _lastAt;
  int _repeats = 0;
  DateTime? _windowStart;
  int _inWindow = 0;
  int _dropped = 0;

  // 쓸 글자는 모아 두었다가 UI 스레드를 막지 않게 비동기로 한꺼번에 쓴다.
  final _pending = StringBuffer();
  Future<void>? _writing;

  /// 오류 하나를 남긴다. 파일 쓰기는 비동기로 나중에 한다. 실패는 조용히 넘긴다.
  void record(String kind, Object error, StackTrace? stack) {
    if (file == null) return;
    try {
      final now = _clock();
      final (head, body) = _format(kind, error, stack);
      final key = '[$kind] $head\n$body';
      if (key == _lastKey && _lastAt != null && now.difference(_lastAt!) < window) {
        _repeats++;
        return;
      }
      _flushRepeats(now);
      _lastKey = key;
      _lastAt = now;
      if (!_admit(now)) return;
      _pending.write('${now.toIso8601String()} [$kind] $head\n$body');
      _schedule();
    } on Object {
      // 로그 때문에 앱이 멈추면 안 된다.
    }
  }

  /// 앞 오류가 반복된 횟수를 한 줄로 남긴다.
  void _flushRepeats(DateTime now) {
    if (_repeats == 0) return;
    final n = _repeats;
    _repeats = 0;
    if (_admit(now)) _pending.write('${now.toIso8601String()} [repeat] previous error repeated $n more time(s)\n');
  }

  /// 시간 창마다 [maxPerWindow]개까지. 넘친 개수는 다음 창 첫 줄에 남긴다.
  bool _admit(DateTime now) {
    final start = _windowStart;
    if (start == null || now.difference(start) >= window) {
      _windowStart = now;
      _inWindow = 0;
      if (_dropped > 0) {
        _pending.write('${now.toIso8601String()} [dropped] $_dropped error(s) not logged (rate limit)\n');
        _dropped = 0;
        _inWindow++;
      }
    }
    if (_inWindow >= maxPerWindow) {
      _dropped++;
      return false;
    }
    _inWindow++;
    return true;
  }

  void _schedule() {
    _writing ??= _drain().whenComplete(() {
      _writing = null;
      // 마지막 쓰기와 이 콜백 사이에 들어온 기록.
      if (_pending.isNotEmpty) _schedule();
    });
  }

  Future<void> _drain() async {
    while (_pending.isNotEmpty) {
      final text = _pending.toString();
      _pending.clear();
      await _write(text);
    }
  }

  Future<void> _write(String text) async {
    final f = file;
    if (f == null) return;
    try {
      await f.parent.create(recursive: true);
      if (await f.exists()) {
        final len = await f.length();
        if (len > 0 && len + text.length > maxBytes) {
          final old = previous!;
          if (await old.exists()) await old.delete();
          await f.rename(old.path);
        }
      }
      await f.writeAsString(text, mode: FileMode.append);
    } on Object {
      // 로그 때문에 앱이 멈추면 안 된다.
    }
  }

  /// 모아 둔 반복 횟수까지 포함해 지금까지의 기록을 파일에 쓰고 끝날 때까지 기다린다 (테스트, 종료 전).
  Future<void> flush() async {
    try {
      _flushRepeats(_clock());
      _schedule();
      while (_writing != null) {
        await _writing;
      }
    } on Object {
      // 던지지 않는다.
    }
  }

  /// 머리(메시지 한 줄)와 스택 줄들. 시각은 쓸 때 붙인다.
  (String, String) _format(String kind, Object error, StackTrace? stack) {
    var message = '$error'.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (message.length > maxMessage) message = '${message.substring(0, maxMessage)}…';
    final b = StringBuffer();
    if (stack != null) {
      final lines = '$stack'.split('\n').where((l) => l.trim().isNotEmpty).take(maxStackLines);
      for (final l in lines) {
        b.writeln('    $l');
      }
    }
    return (message, b.toString());
  }

  // 예외 메시지와 파일 경로는 사용자 입력을 포함할 수 있다. 패키지·SDK 소스 위치만 추린다.
  static final _source = RegExp(r'\(((?:package|dart):[\w./-]+:\d+(?::\d+)?)\)\s*$');

  void _recordException(String kind, Object error, StackTrace? stack) {
    try {
      final locations = stack
          ?.toString()
          .split('\n')
          .take(maxStackLines)
          .map((line) => _source.firstMatch(line)?.group(1))
          .whereType<String>()
          .join('\n');
      record(kind, error.runtimeType.toString(), locations == null ? null : StackTrace.fromString(locations));
    } on Object {
      // 기록할 수 없어도 기존 오류 처리기는 호출한다.
    }
  }

  /// 프레임워크 오류와 잡지 못한 비동기 오류를 기록하게 한다. 기존 처리도 그대로 부른다.
  void install() {
    final previousFlutter = FlutterError.onError;
    FlutterError.onError = (details) {
      diag.note(Incident.framework);
      _recordException('flutter', details.exception, details.stack);
      previousFlutter?.call(details);
    };
    final dispatcher = PlatformDispatcher.instance;
    final previousPlatform = dispatcher.onError;
    dispatcher.onError = (error, stack) {
      diag.note(Incident.asyncError);
      _recordException('uncaught', error, stack);
      return previousPlatform?.call(error, stack) ?? false;
    };
  }
}
