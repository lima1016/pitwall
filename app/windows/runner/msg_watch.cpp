#include "msg_watch.h"

#include <algorithm>
#include <cstdint>
#include <vector>

namespace msg_watch {
namespace {

using flutter::EncodableList;
using flutter::EncodableValue;

constexpr ULONGLONG kSlowMs = 100;
constexpr size_t kKeep = 10;

struct Open {
  ULONGLONG at;
  UINT msg;
  HWND hwnd;
  bool sent;
};

struct Slow {
  int64_t at_ms;
  int64_t ms;
  UINT msg;
  bool window;
  bool sent;
};

bool g_on = false;
ULONGLONG g_start = 0;
HHOOK g_call = nullptr;
HHOOK g_ret = nullptr;
std::vector<Open> g_open;
std::vector<Slow> g_slow;
int64_t g_slow_count = 0;

// 보이는 창(앱 창과 그 안의 Flutter 뷰)이면 true, 엔진 작업 창(메시지 전용)이면 false.
bool IsWindowTree(HWND hwnd) {
  if (hwnd == nullptr) return false;
  HWND root = ::GetAncestor(hwnd, GA_ROOT);
  return root != nullptr && ::IsWindowVisible(root);
}

void Begin(UINT msg, HWND hwnd, bool sent) {
  g_open.push_back({::GetTickCount64(), msg, hwnd, sent});
}

void End() {
  if (g_open.empty()) return;
  const Open o = g_open.back();
  g_open.pop_back();
  const ULONGLONG ms = ::GetTickCount64() - o.at;
  if (ms < kSlowMs) return;
  g_slow_count++;
  g_slow.push_back({static_cast<int64_t>(o.at - g_start),
                    static_cast<int64_t>(ms), o.msg, IsWindowTree(o.hwnd),
                    o.sent});
  std::sort(g_slow.begin(), g_slow.end(),
            [](const Slow& a, const Slow& b) { return a.ms > b.ms; });
  if (g_slow.size() > kKeep) g_slow.pop_back();
}

LRESULT CALLBACK CallProc(int code, WPARAM wparam, LPARAM lparam) {
  if (code == HC_ACTION && g_on) {
    const auto* c = reinterpret_cast<const CWPSTRUCT*>(lparam);
    Begin(c->message, c->hwnd, true);
  }
  return ::CallNextHookEx(nullptr, code, wparam, lparam);
}

LRESULT CALLBACK RetProc(int code, WPARAM wparam, LPARAM lparam) {
  if (code == HC_ACTION && g_on) End();
  return ::CallNextHookEx(nullptr, code, wparam, lparam);
}

}  // namespace

void Start() {
  if (g_on) return;
  g_open.clear();
  g_slow.clear();
  g_slow_count = 0;
  g_start = ::GetTickCount64();
  const DWORD thread = ::GetCurrentThreadId();
  g_call = ::SetWindowsHookExW(WH_CALLWNDPROC, CallProc, nullptr, thread);
  g_ret = ::SetWindowsHookExW(WH_CALLWNDPROCRET, RetProc, nullptr, thread);
  g_on = true;
}

EncodableValue Stop() {
  g_on = false;
  if (g_call != nullptr) ::UnhookWindowsHookEx(g_call);
  if (g_ret != nullptr) ::UnhookWindowsHookEx(g_ret);
  g_call = nullptr;
  g_ret = nullptr;
  g_open.clear();
  EncodableList list;
  for (const auto& s : g_slow) {
    list.push_back(EncodableValue(EncodableList{
        EncodableValue(s.at_ms), EncodableValue(s.ms),
        EncodableValue(static_cast<int64_t>(s.msg)),
        EncodableValue(static_cast<int64_t>(s.window ? 1 : 0)),
        EncodableValue(static_cast<int64_t>(s.sent ? 1 : 0))}));
  }
  return EncodableValue(
      EncodableList{EncodableValue(g_slow_count), EncodableValue(list)});
}

void DispatchBegin(const MSG& msg) {
  if (g_on) Begin(msg.message, msg.hwnd, false);
}

void DispatchEnd() {
  if (g_on) End();
}

}  // namespace msg_watch
