#include "desktop_channel.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>

#include <cstdint>
#include <iterator>
#include <utility>

#include "resource.h"
#include "utils.h"

namespace {

constexpr UINT kTrayCallback = WM_APP + 0x51;
constexpr UINT kTrayId = 1;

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
      taskbar_created_(::RegisterWindowMessageW(L"TaskbarCreated")) {
  channel_->SetMethodCallHandler(
      [this](const Call& call,
             std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
        HandleMethodCall(call, std::move(result));
      });
}

DesktopChannel::~DesktopChannel() {
  channel_->SetMethodCallHandler(nullptr);
  RemoveTrayIcon();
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
  } else {
    result->NotImplemented();
  }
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
    default:
      break;
  }
  return true;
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
