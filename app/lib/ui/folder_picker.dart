// 프로젝트 폴더 고르기 (DESIGN.md M5.3 → 2026-12-01 "폴더 선택 창").
// Windows 기본 폴더 선택 창(`IFileOpenDialog` + `FOS_PICKFOLDERS`)을 dart:ffi로 연다. 플러그인을 쓰지 않는
// 이유와 방식은 펫 파일 선택(pet_file_picker.dart)과 같다: 대화상자가 자기 메시지 루프를 돌므로 별도
// isolate(스레드)에서 부르고, 앱 창을 소유자로 둔다. 경로 하나만 돌려주고 검사는 서버가 한다.

import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import '../i18n/strings.dart';
import '../notify/desktop_shell.dart' show runnerPick;
import '../pet/pet_file_picker.dart' show Win32Heap, appOwnerWindow;

/// 고른 폴더 경로. 취소하면 null. 창을 열 수 없으면 예외(Windows가 아니어도).
typedef PickFolder = Future<String?> Function();

Future<String?> pickFolderNative() async {
  if (Platform.isMacOS) return runnerPick('pickFolder');
  if (!Platform.isWindows) throw UnsupportedError('folder picker needs Windows or macOS');
  final owner = appOwnerWindow();
  final title = L.addPickerTitle;
  return Isolate.run(() => _pick(owner, title));
}

// ---- Win32 / COM ----

const _coinitApartmentThreaded = 0x2;
const _clsctxInprocServer = 0x1;
const _fosNoChangeDir = 0x8;
const _fosPickFolders = 0x20;
const _fosForceFileSystem = 0x40;
const _fosPathMustExist = 0x800;
const _fosDontAddToRecent = 0x2000000;
const _sigdnFileSysPath = 0x80058000;
const _hresultCancelled = 0x800704C7; // HRESULT_FROM_WIN32(ERROR_CANCELLED)

// CLSID_FileOpenDialog {DC1C5A9C-E88A-4DDE-A5A1-60F82A20AEF7}
const _clsidFileOpenDialog = (0xDC1C5A9C, 0xE88A, 0x4DDE, [0xA5, 0xA1, 0x60, 0xF8, 0x2A, 0x20, 0xAE, 0xF7]);
// IID_IFileOpenDialog {D57C7288-D4AD-4768-BE02-9D969532D960}
const _iidFileOpenDialog = (0xD57C7288, 0xD4AD, 0x4768, [0xBE, 0x02, 0x9D, 0x96, 0x95, 0x32, 0xD9, 0x60]);

// vtable 순서: IUnknown(0 QueryInterface, 1 AddRef, 2 Release), IModalWindow(3 Show),
// IFileDialog(... 9 SetOptions, 10 GetOptions, ... 17 SetTitle, ... 20 GetResult), IShellItem(5 GetDisplayName).
const _release = 2;
const _show = 3;
const _setOptions = 9;
const _getOptions = 10;
const _setTitle = 17;
const _getResult = 20;
const _getDisplayName = 5;

typedef _CoInitC = Int32 Function(Pointer<Void>, Uint32);
typedef _CoInitDart = int Function(Pointer<Void>, int);
typedef _CoUninitC = Void Function();
typedef _CoUninitDart = void Function();
typedef _CoCreateC = Int32 Function(Pointer<Uint8>, Pointer<Void>, Uint32, Pointer<Uint8>, Pointer<Pointer<Void>>);
typedef _CoCreateDart = int Function(Pointer<Uint8>, Pointer<Void>, int, Pointer<Uint8>, Pointer<Pointer<Void>>);
typedef _CoTaskMemFreeC = Void Function(Pointer<Void>);
typedef _CoTaskMemFreeDart = void Function(Pointer<Void>);

typedef _ReleaseC = Uint32 Function(Pointer<Void>);
typedef _ReleaseDart = int Function(Pointer<Void>);
typedef _ShowC = Int32 Function(Pointer<Void>, IntPtr);
typedef _ShowDart = int Function(Pointer<Void>, int);
typedef _SetOptionsC = Int32 Function(Pointer<Void>, Uint32);
typedef _SetOptionsDart = int Function(Pointer<Void>, int);
typedef _GetOptionsC = Int32 Function(Pointer<Void>, Pointer<Uint32>);
typedef _GetOptionsDart = int Function(Pointer<Void>, Pointer<Uint32>);
typedef _SetTitleC = Int32 Function(Pointer<Void>, Pointer<Uint16>);
typedef _SetTitleDart = int Function(Pointer<Void>, Pointer<Uint16>);
typedef _GetResultC = Int32 Function(Pointer<Void>, Pointer<Pointer<Void>>);
typedef _GetResultDart = int Function(Pointer<Void>, Pointer<Pointer<Void>>);
typedef _GetDisplayNameC = Int32 Function(Pointer<Void>, Uint32, Pointer<Pointer<Uint16>>);
typedef _GetDisplayNameDart = int Function(Pointer<Void>, int, Pointer<Pointer<Uint16>>);

/// COM 객체 [obj]의 vtable [index]번 함수 주소.
Pointer<Void> _slot(Pointer<Void> obj, int index) => obj.cast<Pointer<Pointer<Void>>>().value[index];

bool _failed(int hr) => hr < 0;

Pointer<Uint8> _guid(Win32Heap heap, (int, int, int, List<int>) g) {
  final p = heap.zeroed<Uint8>(16);
  final (d1, d2, d3, d4) = g;
  for (var i = 0; i < 4; i++) {
    p[i] = (d1 >> (8 * i)) & 0xFF;
  }
  p[4] = d2 & 0xFF;
  p[5] = (d2 >> 8) & 0xFF;
  p[6] = d3 & 0xFF;
  p[7] = (d3 >> 8) & 0xFF;
  for (var i = 0; i < 8; i++) {
    p[8 + i] = d4[i];
  }
  return p;
}

void _releaseObj(Pointer<Void> obj) {
  if (obj.address == 0) return;
  _slot(obj, _release).cast<NativeFunction<_ReleaseC>>().asFunction<_ReleaseDart>()(obj);
}

/// 창을 띄우지 않고 대화상자 객체를 만들어 옵션·제목만 설정한 뒤 해제한다. 돌려준 값은 다시 읽은 옵션.
/// GUID·vtable 순서가 맞는지 테스트가 확인한다(Windows에서만).
int debugProbeFolderDialog() => int.parse(_pick(0, 'probe', probe: true)!);

String? _pick(int owner, String title, {bool probe = false}) {
  final ole = DynamicLibrary.open('ole32.dll');
  final coInit = ole.lookupFunction<_CoInitC, _CoInitDart>('CoInitializeEx');
  final coUninit = ole.lookupFunction<_CoUninitC, _CoUninitDart>('CoUninitialize');
  final coCreate = ole.lookupFunction<_CoCreateC, _CoCreateDart>('CoCreateInstance');
  final memFree = ole.lookupFunction<_CoTaskMemFreeC, _CoTaskMemFreeDart>('CoTaskMemFree');

  // 셸 대화상자는 STA가 필요하다(S_OK/S_FALSE일 때만 짝을 맞춰 해제).
  final init = coInit(nullptr, _coinitApartmentThreaded);
  final heap = Win32Heap();
  var dialog = Pointer<Void>.fromAddress(0);
  var item = Pointer<Void>.fromAddress(0);
  try {
    final out = heap.zeroed<Pointer<Void>>(sizeOf<Pointer<Void>>());
    var hr = coCreate(
      _guid(heap, _clsidFileOpenDialog),
      nullptr,
      _clsctxInprocServer,
      _guid(heap, _iidFileOpenDialog),
      out,
    );
    if (_failed(hr)) throw StateError('CoCreateInstance 0x${(hr & 0xFFFFFFFF).toRadixString(16)}');
    dialog = out.value;

    final opts = heap.zeroed<Uint32>(4);
    _slot(dialog, _getOptions).cast<NativeFunction<_GetOptionsC>>().asFunction<_GetOptionsDart>()(dialog, opts);
    final flags =
        opts.value |
        _fosPickFolders |
        _fosForceFileSystem |
        _fosPathMustExist |
        _fosNoChangeDir |
        _fosDontAddToRecent;
    hr = _slot(dialog, _setOptions).cast<NativeFunction<_SetOptionsC>>().asFunction<_SetOptionsDart>()(dialog, flags);
    if (_failed(hr)) throw StateError('SetOptions');
    hr = _slot(dialog, _setTitle).cast<NativeFunction<_SetTitleC>>().asFunction<_SetTitleDart>()(dialog, heap.wide(title));
    if (_failed(hr)) throw StateError('SetTitle');
    if (probe) {
      _slot(dialog, _getOptions).cast<NativeFunction<_GetOptionsC>>().asFunction<_GetOptionsDart>()(dialog, opts);
      return '${opts.value}';
    }

    hr = _slot(dialog, _show).cast<NativeFunction<_ShowC>>().asFunction<_ShowDart>()(dialog, owner);
    if ((hr & 0xFFFFFFFF) == _hresultCancelled) return null;
    if (_failed(hr)) throw StateError('Show 0x${(hr & 0xFFFFFFFF).toRadixString(16)}');

    final itemOut = heap.zeroed<Pointer<Void>>(sizeOf<Pointer<Void>>());
    hr = _slot(dialog, _getResult).cast<NativeFunction<_GetResultC>>().asFunction<_GetResultDart>()(dialog, itemOut);
    if (_failed(hr)) throw StateError('GetResult');
    item = itemOut.value;

    final nameOut = heap.zeroed<Pointer<Uint16>>(sizeOf<Pointer<Uint16>>());
    hr = _slot(item, _getDisplayName)
        .cast<NativeFunction<_GetDisplayNameC>>()
        .asFunction<_GetDisplayNameDart>()(item, _sigdnFileSysPath, nameOut);
    if (_failed(hr)) throw StateError('GetDisplayName');
    final name = nameOut.value;
    try {
      final units = <int>[];
      for (var i = 0; name[i] != 0; i++) {
        units.add(name[i]);
      }
      return units.isEmpty ? null : String.fromCharCodes(units);
    } finally {
      memFree(name.cast<Void>());
    }
  } finally {
    _releaseObj(item);
    _releaseObj(dialog);
    heap.freeAll();
    if (init == 0 || init == 1) coUninit();
  }
}
