#ifndef RUNNER_DESKTOP_CHANNEL_H_
#define RUNNER_DESKTOP_CHANNEL_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>
#include <shellapi.h>
#include <commctrl.h>

#include <cstdint>
#include <memory>
#include <optional>
#include <string>

// 앱 창과 Windows 알림. 메서드 채널 "pitwall/desktop".
// 앱 -> 런너: setTitle {title}, isForeground -> bool, flash, bringToFront,
//             notify {key?, title, body} -> bool,
//             processImageName {pid} -> string? (실행 파일 이름, DESIGN.md 7.2),
//             processMemory {pid} -> int? (working set 바이트, DESIGN.md M6.9)
//             diagMessagesStart, diagMessagesStop -> [slow 수, [[at, ms, msg, 창, 보냄], ...]]
//             (진단 기록 중 100ms 넘게 걸린 Windows 메시지, msg_watch.h)
// 런너 -> 앱: notificationClicked {key?}
// 알림은 트레이 아이콘 풍선(Shell_NotifyIconW NIF_INFO)이다. Windows 10/11에서는 토스트로 보인다.
// 알림 패키지(플러그인)를 쓰지 않는 이유는 DESIGN.md 13장.
//
// 커스텀 제목 표시줄. 같은 방식의 채널 "pitwall/window".
// 앱 -> 런너: drag, resizeTop, minimize, toggleMaximize, close, isMaximized -> bool
// 런너 -> 앱: maximizedChanged {maximized},
//             filesDropped {paths, x, y} (파일 끌어다 놓기, DESIGN.md M6.6. x·y는 클라이언트 물리 픽셀)
// WM_NCCALCSIZE에서 위쪽 캡션만 없애고 왼·오른·아래 테두리는 기본 계산에 맡긴다
// (크기 조절 테두리, 그림자, 스냅·최대화 애니메이션이 그대로 남는다).
class DesktopChannel {
 public:
  DesktopChannel(flutter::BinaryMessenger* messenger, HWND window);
  ~DesktopChannel();

  DesktopChannel(const DesktopChannel&) = delete;
  DesktopChannel& operator=(const DesktopChannel&) = delete;

  // 기본 제목 표시줄을 없애도록 창 테두리를 다시 계산시킨다.
  // FlutterWindow가 이 객체를 desktop_에 넣은 뒤에 불러야 한다.
  void ApplyFrame();

  // 파일 끌어다 놓기를 Flutter 화면 자식 창에서도 받는다 (DESIGN.md M6.6). 마우스 아래 자식 창이
  // 파일을 받지 않으면 Windows는 부모로 올려 보내지 않고 금지 커서를 보인다.
  void AcceptDropsOn(HWND child);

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
  // 트레이 아이콘 오른쪽 클릭 메뉴 (#271): [알림 끄기](체크) · [종료]. 글자는 앱이 준다(setTrayMenu).
  void ShowTrayMenu(int x, int y);
  // 살아 있는 pid의 실행 파일 이름(예: pitwall.exe, UTF-8). 없거나 끝났으면 nullopt.
  static std::optional<std::string> ProcessImageName(int64_t pid);
  // pid의 working set 바이트. 못 열거나 못 읽으면 nullopt.
  static std::optional<int64_t> ProcessMemory(int64_t pid);

  void HandleWindowCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  // 누른 마우스로 시스템 이동/크기 조절 루프를 시작한다 (hit = HTCAPTION, HTTOP).
  void StartSystemDrag(WPARAM hit);
  // 최대화 상태가 바뀌었으면 앱에 알린다.
  void NotifyMaximized();
  // WM_DROPFILES: 경로들과 놓은 자리를 앱에 넘기고 drop을 놓아 준다.
  void SendDroppedFiles(HDROP drop);
  // 자식 창 서브클래스: WM_DROPFILES만 받고 나머지는 엔진 창 프로시저로.
  static LRESULT CALLBACK ChildDropProc(HWND hwnd, UINT message, WPARAM wparam,
                                        LPARAM lparam, UINT_PTR id,
                                        DWORD_PTR self);
  // 최대화 때 화면 밖으로 나가는 테두리 두께 (위쪽을 이만큼 띄운다).
  int MaximizedInset() const;

  HWND window_;
  // 파일 놓기를 받는 Flutter 화면 자식 창 (서브클래스를 건 창). 없으면 nullptr.
  HWND drop_child_ = nullptr;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> window_channel_;
  bool maximized_ = false;
  // 탐색기가 다시 시작되면 오는 메시지. 트레이 아이콘을 다시 붙인다.
  UINT taskbar_created_;
  bool tray_added_ = false;
  std::wstring tip_ = L"pitwall";
  // 메뉴 글자와 [알림 끄기] 체크. 글자를 받기 전에는 메뉴를 띄우지 않는다.
  std::wstring menu_mute_;
  std::wstring menu_quit_;
  bool muted_ = false;
  // 메뉴 주인으로 쓰는 숨은 창: 메뉴를 띄울 때 앱 창이 앞으로 나오지 않게 한다.
  HWND menu_owner_ = nullptr;
  // 마지막 알림의 세션 key. 풍선은 알림마다 값을 실을 수 없어 마지막 것을 연다.
  std::optional<std::string> last_key_;
};

#endif  // RUNNER_DESKTOP_CHANNEL_H_
