import 'dart:ffi';
import 'dart:io';

import '../pet/pet_file_picker.dart' show Win32Heap;

/// Codex가 공식 지원하는 설정 링크만 연다. 승인 여부는 Codex에서 사용자가 결정한다.
Future<void> openCodexSettings() async {
  const link = 'codex://settings';
  if (Platform.isMacOS) {
    final result = await Process.run('/usr/bin/open', [link]);
    if (result.exitCode != 0) throw StateError('open failed');
  } else if (Platform.isWindows) {
    _shellOpen('open', link);
  } else {
    throw UnsupportedError('codex');
  }
}

void exploreFolder(String path) => _shellOpen('explore', path);

/// http·https 주소를 기본 브라우저로 연다(Windows). 거르는 일은 부르는 쪽이 한다.
void openWebLink(String url) => _shellOpen('open', url);

void _shellOpen(String verb, String path) {
  final heap = Win32Heap();
  try {
    final open = DynamicLibrary.open('shell32.dll')
        .lookupFunction<_ShellExecuteC, _ShellExecuteDart>('ShellExecuteW');
    final r = open(
      0,
      heap.wide(verb),
      heap.wide(path),
      nullptr,
      nullptr,
      _swShowNormal,
    );
    // 32 이하는 실패 (Win32 문서). 목록 위 오류 한 줄로 보인다.
    if (r <= 32) throw StateError('ShellExecute $r');
  } finally {
    heap.freeAll();
  }
}

const _swShowNormal = 1;
typedef _ShellExecuteC = IntPtr Function(
  IntPtr,
  Pointer<Uint16>,
  Pointer<Uint16>,
  Pointer<Uint16>,
  Pointer<Uint16>,
  Int32,
);
typedef _ShellExecuteDart = int Function(
  int,
  Pointer<Uint16>,
  Pointer<Uint16>,
  Pointer<Uint16>,
  Pointer<Uint16>,
  int,
);
