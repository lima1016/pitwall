// 서버 프로세스 실행·확인·종료 (DESIGN.md 7.2). 테스트는 가짜로 바꿔 끼운다.

import 'dart:io';

abstract class ProcessOps {
  /// 콘솔 창 없이(detached) 실행하고 pid를 돌려준다. 셸을 거치지 않는다.
  Future<int> startDetached(String exe, List<String> args, {required String workingDirectory});

  /// 실행 중인 pid의 이미지 이름(예: `pitwall.exe`). 그 pid가 없으면 null.
  Future<String?> imageName(int pid);

  /// 강제 종료. 호출하기 전에 반드시 [imageName]과 health로 대상을 확인한다.
  bool kill(int pid);
}

class SystemProcessOps implements ProcessOps {
  const SystemProcessOps();

  @override
  Future<int> startDetached(String exe, List<String> args, {required String workingDirectory}) async {
    // Windows detached = DETACHED_PROCESS: 콘솔 창이 뜨지 않고 앱이 꺼져도 살아 있다.
    final p = await Process.start(
      exe,
      args,
      mode: ProcessStartMode.detached,
      workingDirectory: workingDirectory,
      runInShell: false,
    );
    return p.pid;
  }

  @override
  Future<String?> imageName(int pid) async {
    // PATH 바꿔치기를 피하려고 System32의 tasklist를 절대 경로로 부른다.
    final root = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    try {
      final r = await Process.run('$root\\System32\\tasklist.exe', [
        '/FI',
        'PID eq $pid',
        '/FO',
        'CSV',
        '/NH',
      ]).timeout(const Duration(seconds: 5));
      if (r.exitCode != 0) return null;
      return parseTasklistImage(r.stdout is String ? r.stdout as String : '', pid);
    } catch (_) {
      return null;
    }
  }

  @override
  bool kill(int pid) => Process.killPid(pid);
}

/// `tasklist /FO CSV /NH` 출력에서 pid가 맞는 줄의 이미지 이름. 없으면 null.
/// 없을 때 나오는 안내 문구는 Windows 언어마다 달라서 따옴표로 시작하는 CSV 줄만 본다.
String? parseTasklistImage(String stdout, int pid) {
  for (final line in stdout.split(RegExp(r'\r?\n'))) {
    final t = line.trim();
    if (!t.startsWith('"')) continue;
    final fields = t.substring(1, t.endsWith('"') ? t.length - 1 : t.length).split('","');
    if (fields.length >= 2 && fields[1] == '$pid') return fields[0];
  }
  return null;
}
