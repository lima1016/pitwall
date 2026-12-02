// 업데이트 기록 (DESIGN.md M6.8 "다음 실행 때").
// `%APPDATA%\pitwall\logs\update.log`에 준비 실패와 지난 교체 기록(apply.log·result.json)을 남긴다.
// 작업 폴더는 다음 실행 때 지워지므로, 회사 PC에서 업데이트가 왜 실패했는지 볼 수 있는 곳은 여기뿐이다.
// 256KB를 넘으면 `update.log.1` 하나로 돌린다. 경로·토큰·프롬프트는 넣지 않는다. 쓰기에 실패해도 던지지 않는다.

import 'dart:io';

/// 기본 위치. APPDATA를 모르면 null(기록하지 않는다).
File? updateLogFile(Map<String, String> env) {
  final appData = env['APPDATA'];
  if (appData == null || appData.isEmpty) return null;
  final sep = Platform.pathSeparator;
  return File('$appData${sep}pitwall${sep}logs${sep}update.log');
}

class UpdateLog {
  UpdateLog(this.file, {this.maxBytes = 256 * 1024, DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final File? file;

  /// 이보다 커지면 `.1`로 돌린다.
  final int maxBytes;
  final DateTime Function() _clock;

  /// 줄마다 UTC 시각을 붙여 더한다. 업데이트 때만 몇 줄 쓰므로 동기로 쓴다.
  void append(List<String> lines) {
    final f = file;
    if (f == null || lines.isEmpty) return;
    try {
      f.parent.createSync(recursive: true);
      if (f.existsSync() && f.lengthSync() > maxBytes) {
        f.renameSync('${f.path}.1');
      }
      final at = _clock().toUtc().toIso8601String();
      final text = lines.map((l) => '$at $l\n').join();
      f.writeAsStringSync(text, mode: FileMode.append, flush: true);
    } catch (_) {
      // 기록은 돕는 일이다. 실패해도 업데이트는 계속한다.
    }
  }
}
