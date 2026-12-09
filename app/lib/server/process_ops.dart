// 서버 프로세스 실행·확인·종료 (DESIGN.md 7.2). 테스트는 가짜로 바꿔 끼운다.
// 앱은 GUI라서 콘솔 프로그램(tasklist 등)을 실행하면 콘솔 창이 잠깐 뜬다. 그래서 실행하지 않고
// 런너 채널로 Win32를 부른다 (7.2 "자식 프로세스 창").

import 'dart:io';

import 'package:flutter/services.dart';

import '../diag/diag_recorder.dart';
import '../notify/desktop_shell.dart';

abstract class ProcessOps {
  /// 콘솔 창 없이(detached) 실행하고 pid를 돌려준다. 셸을 거치지 않는다.
  Future<int> startDetached(String exe, List<String> args, {required String workingDirectory});

  /// 실행 중인 pid의 이미지 이름(예: `pitwall.exe`). 그 pid가 없으면 null.
  Future<String?> imageName(int pid);

  /// 실행 중인 pid의 메모리(working set, 바이트). 못 재면 null (대시보드 pitwall 상태, M6.9).
  Future<int?> processMemory(int pid);

  /// 강제 종료. 호출하기 전에 반드시 [imageName]과 health로 대상을 확인한다.
  bool kill(int pid);
}

class SystemProcessOps implements ProcessOps {
  const SystemProcessOps([this._channel = const MethodChannel(ChannelDesktopShell.channelName)]);

  final MethodChannel _channel;

  @override
  Future<int> startDetached(String exe, List<String> args, {required String workingDirectory}) async {
    // Windows detached = DETACHED_PROCESS: 콘솔 창이 뜨지 않고 앱이 꺼져도 살아 있다.
    // (서버가 실행하는 git 등은 서버 쪽 `pitwall_core::process::command`가 CREATE_NO_WINDOW로 띄운다.)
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
    // 런너: OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION) + QueryFullProcessImageNameW.
    // 채널이 없거나 오류면 null이다. null이면 끄지 않으므로 안전한 쪽이다.
    try {
      final path = await diag.measureAsync(
        DiagWork.native,
        () => _channel.invokeMethod<String>('processImageName', {'pid': pid}),
      );
      if (path == null || path.isEmpty) return null;
      final name = path.split(RegExp(r'[\\/]')).last;
      return name.isEmpty ? null : name;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<int?> processMemory(int pid) async {
    // 런너: OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION) + GetProcessMemoryInfo의 WorkingSetSize.
    try {
      return await diag.measureAsync(DiagWork.native, () => _channel.invokeMethod<int>('processMemory', {'pid': pid}));
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  bool kill(int pid) => Process.killPid(pid);
}
