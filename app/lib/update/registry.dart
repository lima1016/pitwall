// 제거 등록 버전·명령 맞추기 (DESIGN.md M6.8 "다음 실행 때", M6.10).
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

  /// `UninstallString`. 키가 없으면 null.
  String? readUninstall();

  /// `UninstallString`과 `QuietUninstallString`을 같은 명령으로 쓴다.
  void writeUninstall(String command);
}

/// 제거 명령 (DESIGN.md M6.10): PowerShell 대신 설치된 `pitwall.exe uninstall-app`.
/// 레지스트리 명령이라 구분자는 늘 `\`이다.
String uninstallCommand(String installDir) {
  var d = installDir;
  while (d.length > 1 && (d.endsWith(r'\') || d.endsWith('/'))) {
    d = d.substring(0, d.length - 1);
  }
  return '"$d\\pitwall.exe" uninstall-app';
}

/// 키가 있고 제거 명령이 새 명령이 아니면 고친다. 고쳤으면 true. 예전 설치본도 업데이트하면 새 제거를 쓴다.
bool syncUninstallCommand(DisplayVersionStore store, String installDir) {
  try {
    final want = uninstallCommand(installDir);
    final now = store.readUninstall();
    if (now == null || now == want) return false;
    store.writeUninstall(want);
    return true;
  } catch (_) {
    return false;
  }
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
  String? read() => _read('DisplayVersion');

  @override
  void write(String version) => _write('DisplayVersion', version);

  @override
  String? readUninstall() => _read('UninstallString');

  @override
  void writeUninstall(String command) {
    _write('UninstallString', command);
    _write('QuietUninstallString', command);
  }

  String? _read(String name) {
    if (!Platform.isWindows) return null;
    final get = DynamicLibrary.open('advapi32.dll').lookupFunction<_RegGetValueC, _RegGetValueDart>('RegGetValueW');
    final heap = Win32Heap();
    try {
      final buf = heap.zeroed<Uint16>(_maxChars * 2);
      final size = heap.zeroed<Uint32>(4)..value = _maxChars * 2;
      final rc = get(
        _hkeyCurrentUser,
        heap.wide(uninstallKey),
        heap.wide(name),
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

  void _write(String name, String value) {
    if (!Platform.isWindows) return;
    final set = DynamicLibrary.open('advapi32.dll')
        .lookupFunction<_RegSetKeyValueC, _RegSetKeyValueDart>('RegSetKeyValueW');
    final heap = Win32Heap();
    try {
      final data = heap.wide(value);
      set(
        _hkeyCurrentUser,
        heap.wide(uninstallKey),
        heap.wide(name),
        _regSz,
        data.cast(),
        (value.length + 1) * 2,
      );
    } finally {
      heap.freeAll();
    }
  }
}
