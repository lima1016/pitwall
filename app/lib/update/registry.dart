// 제거 등록 버전 맞추기 (DESIGN.md M6.8 "다음 실행 때").
// install.ps1이 `HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall\pitwall`에 남긴 `DisplayVersion`이
// 지금 앱 버전과 다르면 고쳐 쓴다(설정 > 앱에 보이는 버전). 키가 없으면(설치 스크립트로 깔지 않음) 만들지 않는다.
// advapi32를 dart:ffi로 부른다. 실패해도 조용히 넘어간다.

import 'dart:ffi';
import 'dart:io';

import '../pet/pet_file_picker.dart' show Win32Heap;

const uninstallKey = r'Software\Microsoft\Windows\CurrentVersion\Uninstall\pitwall';

/// 지금 값을 읽고 쓰는 동작. 테스트는 가짜를 쓴다.
abstract class DisplayVersionStore {
  /// 키가 없으면 null.
  String? read();
  void write(String version);
}

/// 다르면 고친다. 고쳤으면 true.
bool syncDisplayVersion(DisplayVersionStore store, String version) {
  try {
    final now = store.read();
    if (now == null || now == version) return false;
    store.write(version);
    return true;
  } catch (_) {
    return false;
  }
}

typedef _RegGetValueC = Int32 Function(
  IntPtr,
  Pointer<Uint16>,
  Pointer<Uint16>,
  Uint32,
  Pointer<Uint32>,
  Pointer<Void>,
  Pointer<Uint32>,
);
typedef _RegGetValueDart = int Function(
  int,
  Pointer<Uint16>,
  Pointer<Uint16>,
  int,
  Pointer<Uint32>,
  Pointer<Void>,
  Pointer<Uint32>,
);
typedef _RegSetKeyValueC = Int32 Function(IntPtr, Pointer<Uint16>, Pointer<Uint16>, Uint32, Pointer<Void>, Uint32);
typedef _RegSetKeyValueDart = int Function(int, Pointer<Uint16>, Pointer<Uint16>, int, Pointer<Void>, int);

const _hkeyCurrentUser = 0x80000001;
const _rrfRtRegSz = 0x00000002;
const _regSz = 1;
const _maxChars = 256;

class Win32DisplayVersionStore implements DisplayVersionStore {
  const Win32DisplayVersionStore();

  @override
  String? read() {
    if (!Platform.isWindows) return null;
    final get = DynamicLibrary.open('advapi32.dll').lookupFunction<_RegGetValueC, _RegGetValueDart>('RegGetValueW');
    final heap = Win32Heap();
    try {
      final buf = heap.zeroed<Uint16>(_maxChars * 2);
      final size = heap.zeroed<Uint32>(4)..value = _maxChars * 2;
      final rc = get(
        _hkeyCurrentUser,
        heap.wide(uninstallKey),
        heap.wide('DisplayVersion'),
        _rrfRtRegSz,
        nullptr,
        buf.cast(),
        size,
      );
      if (rc != 0) return null;
      final units = <int>[];
      for (var i = 0; i < _maxChars && buf[i] != 0; i++) {
        units.add(buf[i]);
      }
      return String.fromCharCodes(units);
    } finally {
      heap.freeAll();
    }
  }

  @override
  void write(String version) {
    if (!Platform.isWindows) return;
    final set = DynamicLibrary.open('advapi32.dll')
        .lookupFunction<_RegSetKeyValueC, _RegSetKeyValueDart>('RegSetKeyValueW');
    final heap = Win32Heap();
    try {
      final data = heap.wide(version);
      set(
        _hkeyCurrentUser,
        heap.wide(uninstallKey),
        heap.wide('DisplayVersion'),
        _regSz,
        data.cast(),
        (version.length + 1) * 2,
      );
    } finally {
      heap.freeAll();
    }
  }
}
