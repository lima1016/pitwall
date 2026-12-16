#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <timeapi.h>

#include "flutter_window.h"
#include "msg_watch.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // 디버그 빌드('flutter run')만 부모 콘솔에 붙는다. 릴리스가 붙으면 그 콘솔이 닫힐 때 같이
  // 꺼지고, 먼저 붙은 프로세스가 끝나면 콘솔 창이 앱의 주 창으로 잡혀 앱만 닫으려 해도 콘솔과
  // 거기 붙은 서버까지 닫힌다(#335).
#ifndef NDEBUG
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }
#endif

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  // Dart 타이머를 1ms 단위로 깨운다. 기본(약 15.6ms)이면 고주사율 화면에서 펫이 갱신을 고르게 건너뛰지
  // 못한다(pet_pacer.dart). Windows 10 2004부터 이 프로세스에만 적용된다.
  ::timeBeginPeriod(1);

  flutter::DartProject project(L"data");
  // Skia로 그린다. Impeller(3.50 Windows 기본)보다 빈 화면 기준 메모리가
  // 약 145MB 적다 (2026-12-02 측정, DESIGN.md 13장).
  project.set_impeller_switch(flutter::ImpellerSwitch::Disabled);

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  const bool setup = !command_line_arguments.empty() &&
                     command_line_arguments.front() == "--setup";
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project, setup);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(setup ? 830 : 1360, setup ? 530 : 860);
  if (!window.Create(L"pitwall", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    msg_watch::DispatchBegin(msg);
    ::DispatchMessage(&msg);
    msg_watch::DispatchEnd();
  }

  ::timeEndPeriod(1);
  ::CoUninitialize();
  return EXIT_SUCCESS;
}
