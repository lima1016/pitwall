// 펫 SVG 파일 고르기 (DESIGN.md 13장).
// `file_selector`는 플러그인이라 Windows 빌드에 개발자 모드(심볼릭 링크)가 필요하다. 그래서
// comdlg32 `GetOpenFileNameW`를 dart:ffi로 직접 부른다. 대화상자는 자기 메시지 루프를 돌므로
// Flutter UI 스레드를 막지 않게 별도 isolate(스레드)에서 부르고, 앱 창을 소유자로 둔다.
// 경로 하나만 돌려준다. 파일 내용은 부르는 쪽이 검사한다.

import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import '../i18n/strings.dart';
import '../notify/desktop_shell.dart' show runnerPick;

/// 고른 파일 경로. 취소하면 null. 창을 못 열면 예외.
typedef PickSvgFile = Future<String?> Function();

/// Windows·macOS가 아니면 아무것도 열지 않는다(null).
Future<String?> pickSvgFile() => pickFileNative(L.petPickerFilter, '*.svg');

/// 파일 하나를 고르는 OS 대화상자. [label]은 형식 이름, [pattern]은 `*.zip` 꼴. 업데이트 zip 고르기도 쓴다.
/// macOS는 런너의 NSOpenPanel([runnerPick]).
Future<String?> pickFileNative(String label, String pattern) async {
  if (Platform.isMacOS) return runnerPick('pickFile', {'extension': pattern.replaceFirst('*.', '')});
  if (!Platform.isWindows) return null;
  final owner = appOwnerWindow();
  final filter = '$label\u0000$pattern\u0000\u0000';
  return Isolate.run(() => _pick(owner, filter));
}

// ---- Win32 ----

/// 구조체 배치 확인용 (x64 `OPENFILENAMEW`는 152바이트).
int get debugOpenFileNameSize => sizeOf<_OpenFileName>();

final class _OpenFileName extends Struct {
  @Uint32()
  external int lStructSize;
  external Pointer<Void> hwndOwner;
  external Pointer<Void> hInstance;
  external Pointer<Uint16> lpstrFilter;
  external Pointer<Uint16> lpstrCustomFilter;
  @Uint32()
  external int nMaxCustFilter;
  @Uint32()
  external int nFilterIndex;
  external Pointer<Uint16> lpstrFile;
  @Uint32()
  external int nMaxFile;
  external Pointer<Uint16> lpstrFileTitle;
  @Uint32()
  external int nMaxFileTitle;
  external Pointer<Uint16> lpstrInitialDir;
  external Pointer<Uint16> lpstrTitle;
  @Uint32()
  external int flags;
  @Uint16()
  external int nFileOffset;
  @Uint16()
  external int nFileExtension;
  external Pointer<Uint16> lpstrDefExt;
  @IntPtr()
  external int lCustData;
  external Pointer<Void> lpfnHook;
  external Pointer<Uint16> lpTemplateName;
  external Pointer<Void> pvReserved;
  @Uint32()
  external int dwReserved;
  @Uint32()
  external int flagsEx;
}

const _ofnHideReadOnly = 0x4;
const _ofnNoChangeDir = 0x8;
const _ofnPathMustExist = 0x800;
const _ofnFileMustExist = 0x1000;
const _ofnExplorer = 0x80000;
const _ofnDontAddToRecent = 0x2000000;
const _heapZeroMemory = 0x8;
const _coinitApartmentThreaded = 0x2;
const _maxPath = 32768;

typedef _GetOpenFileNameC = Int32 Function(Pointer<_OpenFileName>);
typedef _GetOpenFileNameDart = int Function(Pointer<_OpenFileName>);
typedef _GetProcessHeapC = IntPtr Function();
typedef _GetProcessHeapDart = int Function();
typedef _HeapAllocC = Pointer<Void> Function(IntPtr, Uint32, IntPtr);
typedef _HeapAllocDart = Pointer<Void> Function(int, int, int);
typedef _HeapFreeC = Int32 Function(IntPtr, Uint32, Pointer<Void>);
typedef _HeapFreeDart = int Function(int, int, Pointer<Void>);
typedef _CoInitC = Int32 Function(Pointer<Void>, Uint32);
typedef _CoInitDart = int Function(Pointer<Void>, int);
typedef _CoUninitC = Void Function();
typedef _CoUninitDart = void Function();
typedef _CommDlgErrC = Uint32 Function();
typedef _CommDlgErrDart = int Function();
typedef _GetForegroundWindowC = IntPtr Function();
typedef _GetForegroundWindowDart = int Function();
typedef _GetWindowPidC = Uint32 Function(IntPtr, Pointer<Uint32>);
typedef _GetWindowPidDart = int Function(int, Pointer<Uint32>);
typedef _GetCurrentPidC = Uint32 Function();
typedef _GetCurrentPidDart = int Function();

class Win32Heap {
  Win32Heap() {
    final k32 = DynamicLibrary.open('kernel32.dll');
    _heap = k32.lookupFunction<_GetProcessHeapC, _GetProcessHeapDart>('GetProcessHeap')();
    _alloc = k32.lookupFunction<_HeapAllocC, _HeapAllocDart>('HeapAlloc');
    _free = k32.lookupFunction<_HeapFreeC, _HeapFreeDart>('HeapFree');
  }
  late final int _heap;
  late final _HeapAllocDart _alloc;
  late final _HeapFreeDart _free;
  final _owned = <Pointer<Void>>[];

  Pointer<T> zeroed<T extends NativeType>(int bytes) {
    final p = _alloc(_heap, _heapZeroMemory, bytes);
    if (p.address == 0) throw StateError('HeapAlloc');
    _owned.add(p);
    return p.cast<T>();
  }

  Pointer<Uint16> wide(String s) {
    final units = s.codeUnits;
    final p = zeroed<Uint16>((units.length + 1) * 2);
    for (var i = 0; i < units.length; i++) {
      p[i] = units[i];
    }
    return p;
  }

  void freeAll() {
    for (final p in _owned) {
      _free(_heap, 0, p);
    }
    _owned.clear();
  }
}

/// 이 프로세스의 앞 창(방금 버튼을 누른 앱 창). 다른 프로세스 창이면 0(소유자 없음).
int appOwnerWindow() {
  if (!Platform.isWindows) return 0;
  try {
    final u32 = DynamicLibrary.open('user32.dll');
    final k32 = DynamicLibrary.open('kernel32.dll');
    final hwnd = u32.lookupFunction<_GetForegroundWindowC, _GetForegroundWindowDart>('GetForegroundWindow')();
    if (hwnd == 0) return 0;
    final heap = Win32Heap();
    try {
      final pid = heap.zeroed<Uint32>(4);
      u32.lookupFunction<_GetWindowPidC, _GetWindowPidDart>('GetWindowThreadProcessId')(hwnd, pid);
      final me = k32.lookupFunction<_GetCurrentPidC, _GetCurrentPidDart>('GetCurrentProcessId')();
      return pid.value == me ? hwnd : 0;
    } finally {
      heap.freeAll();
    }
  } on Object {
    return 0;
  }
}

String? _pick(int owner, String filter) {
  final comdlg = DynamicLibrary.open('comdlg32.dll');
  final ole = DynamicLibrary.open('ole32.dll');
  final getOpen = comdlg.lookupFunction<_GetOpenFileNameC, _GetOpenFileNameDart>('GetOpenFileNameW');
  final lastError = comdlg.lookupFunction<_CommDlgErrC, _CommDlgErrDart>('CommDlgExtendedError');
  final coInit = ole.lookupFunction<_CoInitC, _CoInitDart>('CoInitializeEx');
  final coUninit = ole.lookupFunction<_CoUninitC, _CoUninitDart>('CoUninitialize');

  // 탐색기 스타일 대화상자는 셸(COM)을 쓴다. 이 스레드를 STA로 초기화한다(S_OK/S_FALSE만 짝을 맞춰 해제).
  final hr = coInit(nullptr, _coinitApartmentThreaded);
  final heap = Win32Heap();
  try {
    final ofn = heap.zeroed<_OpenFileName>(sizeOf<_OpenFileName>());
    final file = heap.zeroed<Uint16>(_maxPath * 2);
    ofn.ref
      ..lStructSize = sizeOf<_OpenFileName>()
      ..hwndOwner = Pointer.fromAddress(owner)
      ..lpstrFilter = heap.wide(filter)
      ..nFilterIndex = 1
      ..lpstrFile = file
      ..nMaxFile = _maxPath
      ..flags =
          _ofnExplorer |
          _ofnFileMustExist |
          _ofnPathMustExist |
          _ofnNoChangeDir |
          _ofnHideReadOnly |
          _ofnDontAddToRecent;
    if (getOpen(ofn) == 0) {
      // 0이면 취소, 아니면 대화상자 오류.
      if (lastError() != 0) throw StateError('GetOpenFileNameW');
      return null;
    }
    final units = <int>[];
    for (var i = 0; i < _maxPath && file[i] != 0; i++) {
      units.add(file[i]);
    }
    return units.isEmpty ? null : String.fromCharCodes(units);
  } finally {
    heap.freeAll();
    if (hr == 0 || hr == 1) coUninit();
  }
}
