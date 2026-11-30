#ifndef RUNNER_DESKTOP_CHANNEL_H_
#define RUNNER_DESKTOP_CHANNEL_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <cstdint>
#include <memory>
#include <optional>
#include <string>

// 앱 창과 Windows 알림 (docs/DESIGN.md 8.1 "알림 (앱)"). 메서드 채널 "pitwall/desktop".
// 앱 -> 런너: setTitle {title}, isForeground -> bool, flash, bringToFront,
//             notify {key?, title, body} -> bool,
//             processImageName {pid} -> string? (실행 파일 이름, DESIGN.md 7.2)
// 런너 -> 앱: notificationClicked {key?}
// 알림은 트레이 아이콘 풍선(Shell_NotifyIconW NIF_INFO)이다. Windows 10/11에서는 토스트로 보인다.
// 알림 패키지(플러그인)를 쓰지 않는 이유는 DESIGN.md 13장.
class DesktopChannel {
 public:
  DesktopChannel(flutter::BinaryMessenger* messenger, HWND window);
  ~DesktopChannel();

  DesktopChannel(const DesktopChannel&) = delete;
  DesktopChannel& operator=(const DesktopChannel&) = delete;

  // 최상위 창 메시지를 먼저 본다. 처리했으면 true.
  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);

 private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  bool IsForeground() const;
  void SetTitle(const std::wstring& title);
  void Flash();
  void BringToFront();
  bool Notify(const std::wstring& title, const std::wstring& body,
              std::optional<std::string> key);
  bool EnsureTrayIcon();
  void RemoveTrayIcon();
  void SendClicked();
  // 살아 있는 pid의 실행 파일 이름(예: pitwall.exe, UTF-8). 없거나 끝났으면 nullopt.
  static std::optional<std::string> ProcessImageName(int64_t pid);

  HWND window_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  // 탐색기가 다시 시작되면 오는 메시지. 트레이 아이콘을 다시 붙인다.
  UINT taskbar_created_;
  bool tray_added_ = false;
  std::wstring tip_ = L"pitwall";
  // 마지막 알림의 세션 key. 풍선은 알림마다 값을 실을 수 없어 마지막 것을 연다.
  std::optional<std::string> last_key_;
};

#endif  // RUNNER_DESKTOP_CHANNEL_H_
