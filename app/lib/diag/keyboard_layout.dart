// 지금 맨 앞 창의 키보드 배열(HKL)을 16진 8자리로 읽는다. 예: 04120412(한국어).
// 진단 요약 전용. Windows가 아니거나 읽지 못하면 빈 문자열.

import 'dart:ffi';
import 'dart:io' show Platform;

typedef _GetForegroundWindowC = IntPtr Function();
typedef _GetForegroundWindow = int Function();
typedef _GetWindowThreadProcessIdC = Uint32 Function(IntPtr hwnd, Pointer<Uint32> pid);
typedef _GetWindowThreadProcessId = int Function(int hwnd, Pointer<Uint32> pid);
typedef _GetKeyboardLayoutC = IntPtr Function(Uint32 thread);
typedef _GetKeyboardLayout = int Function(int thread);

String keyboardLayout() {
  if (!Platform.isWindows) return '';
  try {
    final user32 = DynamicLibrary.open('user32.dll');
    final fg = user32.lookupFunction<_GetForegroundWindowC, _GetForegroundWindow>('GetForegroundWindow');
    final tid = user32.lookupFunction<_GetWindowThreadProcessIdC, _GetWindowThreadProcessId>('GetWindowThreadProcessId');
    final layout = user32.lookupFunction<_GetKeyboardLayoutC, _GetKeyboardLayout>('GetKeyboardLayout');
    final hwnd = fg();
    final hkl = layout(hwnd == 0 ? 0 : tid(hwnd, nullptr));
    if (hkl == 0) return '';
    return (hkl & 0xFFFFFFFF).toRadixString(16).toUpperCase().padLeft(8, '0');
  } catch (_) {
    return '';
  }
}
