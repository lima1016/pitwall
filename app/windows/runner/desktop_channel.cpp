#include "desktop_channel.h"

#include <flutter/standard_method_codec.h>
#include <psapi.h>
#include <shellapi.h>
#include <windowsx.h>

#include <cstdint>
#include <iterator>
#include <utility>

#include "msg_watch.h"
#include "proc_sample.h"
#include "resource.h"
#include "utils.h"

namespace {

constexpr UINT kTrayCallback = WM_APP + 0x51;
constexpr UINT kTrayId = 1;
constexpr UINT kMenuMute = 1;
constexpr UINT kMenuQuit = 2;

using flutter::EncodableMap;
using flutter::EncodableValue;
using Call = flutter::MethodCall<EncodableValue>;

std::wstring Utf16FromUtf8(const std::string& s) {
  if (s.empty()) {
    return std::wstring();
  }
  const int len = static_cast<int>(s.size());
  const int n = ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s.data(),
                                      len, nullptr, 0);
  if (n <= 0) {
    return std::wstring();
  }
  std::wstring out(static_cast<size_t>(n), L'\0');
  ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s.data(), len,
                        out.data(), n);
  return out;
}

// 인자 맵의 문자열 값. 없거나 문자열이 아니면 nullopt.
std::optional<std::string> StringArg(const Call& call, const char* name) {
  const auto* map = std::get_if<EncodableMap>(call.arguments());
  if (map == nullptr) {
    return std::nullopt;
  }
  const auto it = map->find(EncodableValue(name));
  if (it == map->end()) {
    return std::nullopt;
  }
  const auto* s = std::get_if<std::string>(&it->second);
  if (s == nullptr) {
    return std::nullopt;
  }
  return *s;
}

// 고정 길이 버퍼에 넣는다. 넘치면 자른다 (풍선 제목 64자, 본문 256자, 툴팁 128자).
template <size_t N>
void CopyTruncated(wchar_t (&dst)[N], const std::wstring& src) {
  ::wcsncpy_s(dst, N, src.c_str(), _TRUNCATE);
}

HICON AppIcon(int size) {
  return static_cast<HICON>(::LoadImageW(::GetModuleHandleW(nullptr),
                                         MAKEINTRESOURCEW(IDI_APP_ICON),
                                         IMAGE_ICON, size, size, LR_SHARED));
}

}  // namespace

DesktopChannel::DesktopChannel(flutter::BinaryMessenger* messenger,
                               HWND window)
    : window_(window),
      channel_(std::make_unique<flutter::MethodChannel<EncodableValue>>(
          messenger, "pitwall/desktop",
          &flutter::StandardMethodCodec::GetInstance())),
      window_channel_(std::make_unique<flutter::MethodChannel<EncodableValue>>(
          messenger, "pitwall/window",
          &flutter::StandardMethodCodec::GetInstance())),
      taskbar_created_(::RegisterWindowMessageW(L"TaskbarCreated")) {
  channel_->SetMethodCallHandler(
      [this](const Call& call,
             std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
        HandleMethodCall(call, std::move(result));
      });
  window_channel_->SetMethodCallHandler(
      [this](const Call& call,
             std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
        HandleWindowCall(call, std::move(result));
      });
  maximized_ = ::IsZoomed(window_) != FALSE;
  // 파일 끌어다 놓기 (DESIGN.md M6.6). Flutter 자식 창은 받지 않으므로 부모인 이 창으로 온다.
  ::DragAcceptFiles(window_, TRUE);
}

void DesktopChannel::ApplyFrame() {
  // 창은 이미 만들어졌으므로 WM_NCCALCSIZE를 다시 받아 기본 제목 표시줄을 없앤다.
  // 생성자 안에서 부르면 FlutterWindow::desktop_이 아직 비어 있어 메시지가 기본 처리로
  // 가고 캡션이 남는다. desktop_에 넣은 뒤에 부른다.
  ::SetWindowPos(window_, nullptr, 0, 0, 0, 0,
                 SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER |
                     SWP_NOOWNERZORDER | SWP_NOACTIVATE);
}

DesktopChannel::~DesktopChannel() {
  if (drop_child_ != nullptr) {
    ::RemoveWindowSubclass(drop_child_, &DesktopChannel::ChildDropProc, 1);
    ::DragAcceptFiles(drop_child_, FALSE);
    drop_child_ = nullptr;
  }
  ::DragAcceptFiles(window_, FALSE);
  channel_->SetMethodCallHandler(nullptr);
  window_channel_->SetMethodCallHandler(nullptr);
  RemoveTrayIcon();
  if (menu_owner_ != nullptr) {
    ::DestroyWindow(menu_owner_);
  }
}

void DesktopChannel::HandleWindowCall(
    const Call& call,
    std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  const std::string& method = call.method_name();
  if (method == "isMaximized") {
    result->Success(EncodableValue(::IsZoomed(window_) != FALSE));
    return;
  }
  if (method != "drag" && method != "resizeTop" && method != "minimize" &&
      method != "toggleMaximize" && method != "close") {
    result->NotImplemented();
    return;
  }
  // 이동·크기 조절 루프는 마우스를 뗄 때까지 돌아오지 않으므로 먼저 답한다.
  result->Success();
  if (method == "drag") {
    StartSystemDrag(HTCAPTION);
  } else if (method == "resizeTop") {
    if (!::IsZoomed(window_)) {
      StartSystemDrag(HTTOP);
    }
  } else if (method == "minimize") {
    ::ShowWindow(window_, SW_MINIMIZE);
  } else if (method == "toggleMaximize") {
    ::ShowWindow(window_, ::IsZoomed(window_) ? SW_RESTORE : SW_MAXIMIZE);
  } else if (method == "close") {
    // 시스템 X와 같은 길: Flutter 엔진이 앱에 종료 요청을 보내 종료 확인(ExitGuard)을 탄다.
    ::PostMessageW(window_, WM_CLOSE, 0, 0);
  }
}

void DesktopChannel::StartSystemDrag(WPARAM hit) {
  POINT pt{};
  ::GetCursorPos(&pt);
  // Flutter 화면(자식 창)이 쥔 마우스 캡처를 놓아야 시스템 루프가 마우스를 받는다.
  ::ReleaseCapture();
  ::SendMessageW(window_, WM_NCLBUTTONDOWN, hit, MAKELPARAM(pt.x, pt.y));
}

int DesktopChannel::MaximizedInset() const {
  const UINT dpi = ::GetDpiForWindow(window_);
  return ::GetSystemMetricsForDpi(SM_CYFRAME, dpi) +
         ::GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
}

void DesktopChannel::NotifyMaximized() {
  const bool now = ::IsZoomed(window_) != FALSE;
  if (now == maximized_) {
    return;
  }
  maximized_ = now;
  EncodableMap args;
  args[EncodableValue("maximized")] = EncodableValue(now);
  window_channel_->InvokeMethod(
      "maximizedChanged", std::make_unique<EncodableValue>(std::move(args)));
}

void DesktopChannel::AcceptDropsOn(HWND child) {
  if (child == nullptr || drop_child_ != nullptr) {
    return;
  }
  if (!::SetWindowSubclass(child, &DesktopChannel::ChildDropProc, 1,
                           reinterpret_cast<DWORD_PTR>(this))) {
    return;
  }
  drop_child_ = child;
  ::DragAcceptFiles(child, TRUE);
}

LRESULT CALLBACK DesktopChannel::ChildDropProc(HWND hwnd, UINT message,
                                               WPARAM wparam, LPARAM lparam,
                                               UINT_PTR /*id*/,
                                               DWORD_PTR self) {
  if (message == WM_DROPFILES) {
    // 자식 창은 최상위 창 클라이언트 (0,0)부터 덮으므로 좌표는 그대로 Flutter 화면 물리 픽셀이다.
    reinterpret_cast<DesktopChannel*>(self)->SendDroppedFiles(
        reinterpret_cast<HDROP>(wparam));
    return 0;
  }
  if (message == WM_NCDESTROY) {
    ::RemoveWindowSubclass(hwnd, &DesktopChannel::ChildDropProc, 1);
    reinterpret_cast<DesktopChannel*>(self)->drop_child_ = nullptr;
  }
  return ::DefSubclassProc(hwnd, message, wparam, lparam);
}

void DesktopChannel::SendDroppedFiles(HDROP drop) {
  // 놓은 자리: 이 창 클라이언트 좌표. 캡션이 없어 Flutter 화면 물리 픽셀과 같다.
  POINT pt{};
  ::DragQueryPoint(drop, &pt);
  flutter::EncodableList paths;
  const UINT count = ::DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
  for (UINT i = 0; i < count; ++i) {
    const UINT len = ::DragQueryFileW(drop, i, nullptr, 0);
    if (len == 0) {
      continue;
    }
    std::wstring path(static_cast<size_t>(len) + 1, L'\0');
    if (::DragQueryFileW(drop, i, path.data(), len + 1) == 0) {
      continue;
    }
    path.resize(len);
    std::string utf8 = Utf8FromUtf16(path.c_str());
    if (!utf8.empty()) {
      paths.emplace_back(std::move(utf8));
    }
  }
  ::DragFinish(drop);
  if (paths.empty()) {
    return;
  }
  EncodableMap args;
  args[EncodableValue("paths")] = EncodableValue(std::move(paths));
  args[EncodableValue("x")] = EncodableValue(static_cast<int32_t>(pt.x));
  args[EncodableValue("y")] = EncodableValue(static_cast<int32_t>(pt.y));
  window_channel_->InvokeMethod(
      "filesDropped", std::make_unique<EncodableValue>(std::move(args)));
}

void DesktopChannel::HandleMethodCall(
    const Call& call,
    std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  const std::string& method = call.method_name();
  if (method == "isForeground") {
    result->Success(EncodableValue(IsForeground()));
  } else if (method == "setTitle") {
    const auto title = StringArg(call, "title");
    if (!title) {
      result->Error("bad_args", "title is required");
      return;
    }
    SetTitle(Utf16FromUtf8(*title));
    result->Success();
  } else if (method == "flash") {
    Flash();
    result->Success();
  } else if (method == "bringToFront") {
    BringToFront();
    result->Success();
  } else if (method == "notify") {
    const auto title = StringArg(call, "title");
    const auto body = StringArg(call, "body");
    if (!title || !body) {
      result->Error("bad_args", "title and body are required");
      return;
    }
    auto key = StringArg(call, "key");
    if (key && key->empty()) {
      key.reset();
    }
    result->Success(EncodableValue(
        Notify(Utf16FromUtf8(*title), Utf16FromUtf8(*body), std::move(key))));
  } else if (method == "setTrayMenu") {
    const auto mute = StringArg(call, "mute");
    const auto quit = StringArg(call, "quit");
    if (!mute || !quit) {
      result->Error("bad_args", "mute and quit are required");
      return;
    }
    menu_mute_ = Utf16FromUtf8(*mute);
    menu_quit_ = Utf16FromUtf8(*quit);
    muted_ = false;
    if (const auto* map = std::get_if<EncodableMap>(call.arguments())) {
      const auto it = map->find(EncodableValue("muted"));
      if (it != map->end()) {
        const auto* b = std::get_if<bool>(&it->second);
        muted_ = b != nullptr && *b;
      }
    }
    result->Success(EncodableValue(EnsureTrayIcon()));
  } else if (method == "processImageName") {
    const auto* map = std::get_if<EncodableMap>(call.arguments());
    const EncodableValue* pid = nullptr;
    if (map != nullptr) {
      const auto it = map->find(EncodableValue("pid"));
      if (it != map->end() && (std::holds_alternative<int32_t>(it->second) ||
                               std::holds_alternative<int64_t>(it->second))) {
        pid = &it->second;
      }
    }
    if (pid == nullptr) {
      result->Error("bad_args", "pid is required");
      return;
    }
    // StandardMethodCodec는 32비트에 들어가면 int32, 아니면 int64로 보낸다.
    const auto name = ProcessImageName(pid->LongValue());
    result->Success(name ? EncodableValue(*name) : EncodableValue());
  } else if (method == "processMemory") {
    const auto* map = std::get_if<EncodableMap>(call.arguments());
    const EncodableValue* pid = nullptr;
    if (map != nullptr) {
      const auto it = map->find(EncodableValue("pid"));
      if (it != map->end() && (std::holds_alternative<int32_t>(it->second) ||
                               std::holds_alternative<int64_t>(it->second))) {
        pid = &it->second;
      }
    }
    if (pid == nullptr) {
      result->Error("bad_args", "pid is required");
      return;
    }
    const auto bytes = ProcessMemory(pid->LongValue());
    result->Success(bytes ? EncodableValue(*bytes) : EncodableValue());
  } else if (method == "diagMessagesStart") {
    msg_watch::Start();
    result->Success();
  } else if (method == "diagMessagesStop") {
    result->Success(msg_watch::Stop());
  } else if (method == "dashboardSample") {
    if (::IsIconic(window_)) {
      result->Success();
    } else {
      result->Success(proc_sample::DashboardSample());
    }
  } else if (method == "dashboardPoll") {
    result->Success(proc_sample::DashboardPoll());
  } else if (method == "diagSample") {
    // pid가 없거나 숫자가 아니면 0: 시스템·앱 값만 잰다.
    int64_t pid = 0;
    if (const auto* map = std::get_if<EncodableMap>(call.arguments())) {
      const auto it = map->find(EncodableValue("pid"));
      if (it != map->end() && (std::holds_alternative<int32_t>(it->second) ||
                               std::holds_alternative<int64_t>(it->second))) {
        pid = it->second.LongValue();
      }
    }
    result->Success(proc_sample::Sample(pid));
  } else if (method == "diagSampleReady") {
    result->Success(proc_sample::Poll());
  } else if (method == "diagRingStart") {
    int64_t pid = 0;
    if (const auto* map = std::get_if<EncodableMap>(call.arguments())) {
      const auto it = map->find(EncodableValue("pid"));
      if (it != map->end() && (std::holds_alternative<int32_t>(it->second) ||
                               std::holds_alternative<int64_t>(it->second))) {
        pid = it->second.LongValue();
      }
    }
    proc_sample::StartRing(pid);
    result->Success();
  } else if (method == "diagRingStop") {
    proc_sample::StopRing();
    result->Success();
  } else if (method == "diagWindow") {
    // [from_ms, to_ms]. 모양이 틀리면 null.
    const auto* list = std::get_if<flutter::EncodableList>(call.arguments());
    const auto num = [](const EncodableValue& v) {
      return std::holds_alternative<int32_t>(v) || std::holds_alternative<int64_t>(v);
    };
    if (list == nullptr || list->size() != 2 || !num((*list)[0]) || !num((*list)[1])) {
      result->Success();
      return;
    }
    result->Success(proc_sample::Window((*list)[0].LongValue(), (*list)[1].LongValue()));
  } else {
    result->NotImplemented();
  }
}

std::optional<int64_t> DesktopChannel::ProcessMemory(int64_t pid) {
  if (pid <= 0 || pid > MAXDWORD) {
    return std::nullopt;
  }
  // 대시보드 pitwall 상태(M6.9). 콘솔 프로그램 없이 Win32로 working set을 읽는다.
  HANDLE process = ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE,
                                 static_cast<DWORD>(pid));
  if (process == nullptr) {
    return std::nullopt;
  }
  std::optional<int64_t> out;
  PROCESS_MEMORY_COUNTERS counters{};
  counters.cb = sizeof(counters);
  if (::GetProcessMemoryInfo(process, &counters, sizeof(counters))) {
    out = static_cast<int64_t>(counters.WorkingSetSize);
  }
  ::CloseHandle(process);
  return out;
}

std::optional<std::string> DesktopChannel::ProcessImageName(int64_t pid) {
  if (pid <= 0 || pid > MAXDWORD) {
    return std::nullopt;
  }
  // 콘솔 프로그램(tasklist)을 실행하지 않고 Win32로 직접 본다 (DESIGN.md 7.2 "자식 프로세스 창").
  HANDLE process = ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE,
                                 static_cast<DWORD>(pid));
  if (process == nullptr) {
    return std::nullopt;
  }
  std::optional<std::string> out;
  DWORD exit_code = 0;
  // 끝났지만 누가 핸들을 쥐고 있어 아직 열리는 프로세스는 없는 것으로 본다.
  if (::GetExitCodeProcess(process, &exit_code) && exit_code == STILL_ACTIVE) {
    wchar_t buffer[MAX_PATH * 4];
    DWORD size = static_cast<DWORD>(std::size(buffer));
    if (::QueryFullProcessImageNameW(process, 0, buffer, &size) && size > 0) {
      std::wstring path(buffer, size);
      const size_t slash = path.find_last_of(L"\\/");
      if (slash != std::wstring::npos) {
        path = path.substr(slash + 1);
      }
      out = Utf8FromUtf16(path.c_str());
    }
  }
  ::CloseHandle(process);
  if (out && out->empty()) {
    out.reset();
  }
  return out;
}

bool DesktopChannel::HandleMessage(UINT message, WPARAM wparam,
                                   LPARAM lparam) {
  if (message == WM_NCCALCSIZE && wparam == TRUE) {
    // 기본 계산(왼·오른·아래 테두리)을 받은 뒤 위쪽만 원래 창 위치로 되돌린다 = 캡션 없음.
    auto* params = reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam);
    const LONG top = params->rgrc[0].top;
    ::DefWindowProcW(window_, message, wparam, lparam);
    params->rgrc[0].top = top;
    if (::IsZoomed(window_)) {
      // 최대화된 창은 테두리 두께만큼 화면 밖으로 나간다. 상단 바가 잘리지 않게 띄운다.
      params->rgrc[0].top += MaximizedInset();
    }
    return true;  // FlutterWindow가 0을 돌려준다.
  }
  if (message == WM_DROPFILES) {
    SendDroppedFiles(reinterpret_cast<HDROP>(wparam));
    return true;
  }
  if (message == WM_SIZE) {
    NotifyMaximized();
    return false;  // 자식 창 크기 맞추기는 기본 처리에 맡긴다.
  }
  if (taskbar_created_ != 0 && message == taskbar_created_) {
    if (tray_added_) {
      tray_added_ = false;
      EnsureTrayIcon();
    }
    return false;
  }
  if (message != kTrayCallback) {
    return false;
  }
  // NOTIFYICON_VERSION_4: lparam 아래 16비트가 알림 종류다.
  switch (LOWORD(lparam)) {
    case NIN_BALLOONUSERCLICK:
      BringToFront();
      SendClicked();
      break;
    case NIN_SELECT:
    case NIN_KEYSELECT:
    case WM_LBUTTONUP:
      BringToFront();
      break;
    case WM_CONTEXTMENU:
      // NOTIFYICON_VERSION_4: wparam에 화면 좌표가 온다.
      ShowTrayMenu(GET_X_LPARAM(wparam), GET_Y_LPARAM(wparam));
      break;
    default:
      break;
  }
  return true;
}

void DesktopChannel::ShowTrayMenu(int x, int y) {
  if (menu_mute_.empty() || menu_quit_.empty()) {
    return;
  }
  if (menu_owner_ == nullptr) {
    menu_owner_ = ::CreateWindowExW(WS_EX_TOOLWINDOW, L"STATIC", L"", WS_POPUP,
                                    0, 0, 0, 0, nullptr, nullptr,
                                    ::GetModuleHandleW(nullptr), nullptr);
    if (menu_owner_ == nullptr) {
      return;
    }
  }
  HMENU menu = ::CreatePopupMenu();
  if (menu == nullptr) {
    return;
  }
  ::AppendMenuW(menu, MF_STRING | (muted_ ? MF_CHECKED : MF_UNCHECKED),
                kMenuMute, menu_mute_.c_str());
  ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  ::AppendMenuW(menu, MF_STRING, kMenuQuit, menu_quit_.c_str());
  // 주인 창이 앞에 있어야 메뉴 밖을 누를 때 닫힌다.
  ::SetForegroundWindow(menu_owner_);
  const UINT cmd = static_cast<UINT>(::TrackPopupMenu(
      menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON, x, y, 0,
      menu_owner_, nullptr));
  ::PostMessageW(menu_owner_, WM_NULL, 0, 0);
  ::DestroyMenu(menu);
  if (cmd == kMenuMute) {
    channel_->InvokeMethod("trayMuteToggled", nullptr);
  } else if (cmd == kMenuQuit) {
    // 창 X와 같은 길: 종료 확인(ExitGuard)이 뜰 수 있으니 창을 앞으로 가져온다.
    BringToFront();
    ::PostMessageW(window_, WM_CLOSE, 0, 0);
  }
}

bool DesktopChannel::IsForeground() const {
  if (::IsIconic(window_)) {
    return false;
  }
  HWND fg = ::GetForegroundWindow();
  return fg != nullptr &&
         (fg == window_ || ::GetAncestor(fg, GA_ROOTOWNER) == window_);
}

void DesktopChannel::SetTitle(const std::wstring& title) {
  ::SetWindowTextW(window_, title.c_str());
  tip_ = title;
  if (!tray_added_) {
    return;
  }
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = window_;
  nid.uID = kTrayId;
  nid.uFlags = NIF_TIP | NIF_SHOWTIP;
  CopyTruncated(nid.szTip, tip_);
  ::Shell_NotifyIconW(NIM_MODIFY, &nid);
}

void DesktopChannel::Flash() {
  if (IsForeground()) {
    return;
  }
  // 창이 앞으로 올 때까지 작업 표시줄 아이콘만 깜빡인다 (Windows가 몇 번 깜빡인 뒤 강조 색으로 남긴다).
  FLASHWINFO info{};
  info.cbSize = sizeof(info);
  info.hwnd = window_;
  info.dwFlags = FLASHW_TRAY | FLASHW_TIMERNOFG;
  info.uCount = 0;
  info.dwTimeout = 0;
  ::FlashWindowEx(&info);
}

void DesktopChannel::BringToFront() {
  ::ShowWindow(window_, ::IsIconic(window_) ? SW_RESTORE : SW_SHOW);
  ::SetForegroundWindow(window_);
}

bool DesktopChannel::EnsureTrayIcon() {
  if (tray_added_) {
    return true;
  }
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = window_;
  nid.uID = kTrayId;
  nid.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_SHOWTIP;
  nid.uCallbackMessage = kTrayCallback;
  nid.hIcon = AppIcon(::GetSystemMetrics(SM_CXSMICON));
  CopyTruncated(nid.szTip, tip_);
  if (!::Shell_NotifyIconW(NIM_ADD, &nid)) {
    return false;
  }
  nid.uVersion = NOTIFYICON_VERSION_4;
  ::Shell_NotifyIconW(NIM_SETVERSION, &nid);
  tray_added_ = true;
  return true;
}

void DesktopChannel::RemoveTrayIcon() {
  if (!tray_added_) {
    return;
  }
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = window_;
  nid.uID = kTrayId;
  ::Shell_NotifyIconW(NIM_DELETE, &nid);
  tray_added_ = false;
}

bool DesktopChannel::Notify(const std::wstring& title,
                            const std::wstring& body,
                            std::optional<std::string> key) {
  if (!EnsureTrayIcon()) {
    return false;
  }
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = window_;
  nid.uID = kTrayId;
  nid.uFlags = NIF_INFO;
  CopyTruncated(nid.szInfoTitle, title);
  // 본문이 비면 풍선이 뜨지 않는다.
  CopyTruncated(nid.szInfo, body.empty() ? std::wstring(L" ") : body);
  nid.dwInfoFlags = NIIF_USER | NIIF_LARGE_ICON | NIIF_RESPECT_QUIET_TIME;
  nid.hBalloonIcon = AppIcon(::GetSystemMetrics(SM_CXICON));
  if (!::Shell_NotifyIconW(NIM_MODIFY, &nid)) {
    return false;
  }
  last_key_ = std::move(key);
  return true;
}

void DesktopChannel::SendClicked() {
  EncodableMap args;
  args[EncodableValue("key")] =
      last_key_ ? EncodableValue(*last_key_) : EncodableValue();
  channel_->InvokeMethod("notificationClicked",
                         std::make_unique<EncodableValue>(std::move(args)));
}
