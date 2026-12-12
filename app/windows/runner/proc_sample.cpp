#include "proc_sample.h"

#include <windows.h>
#include <psapi.h>
#include <tlhelp32.h>

#include <chrono>
#include <condition_variable>
#include <deque>
#include <mutex>
#include <thread>
#include <unordered_map>
#include <vector>

namespace proc_sample {
namespace {

using flutter::EncodableList;
using flutter::EncodableValue;

// 서버 아래 프로세스를 이만큼까지만 본다(이상한 프로세스 트리에서 오래 돌지 않게).
constexpr size_t kMaxTree = 512;

uint64_t Ticks(const FILETIME& t) {
  return (static_cast<uint64_t>(t.dwHighDateTime) << 32) | t.dwLowDateTime;
}

struct Times {
  uint64_t created = 0;
  uint64_t cpu = 0;
};

// 연 프로세스의 시작 시각과 CPU(kernel+user). 못 열면 false.
bool ProcessTimes(DWORD pid, Times* out) {
  HANDLE h = ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (h == nullptr) return false;
  FILETIME created, exited, kernel, user;
  const bool ok = ::GetProcessTimes(h, &created, &exited, &kernel, &user) != 0;
  ::CloseHandle(h);
  if (!ok) return false;
  out->created = Ticks(created);
  out->cpu = Ticks(kernel) + Ticks(user);
  return true;
}

// 지난 호출의 서버 pid와 그 아래 프로세스별 (시작 시각, CPU). 시작 시각으로 pid 재사용을 가른다.
int64_t g_server = -1;
std::unordered_map<DWORD, Times> g_last;

// 링 표본 하나: epoch ms와 누적값.
struct Tick {
  int64_t at_ms = 0;
  uint64_t idle = 0, kernel = 0, user = 0, app = 0, server = 0, faults = 0;
};

// 2분치. 멈춤은 끝난 직후 묻는다.
constexpr size_t kRing = 1200;
constexpr auto kRingEvery = std::chrono::milliseconds(100);

int64_t NowMs() {
  FILETIME ft;
  ::GetSystemTimePreciseAsFileTime(&ft);
  return static_cast<int64_t>((Ticks(ft) - 116444736000000000ULL) / 10000);
}

Tick Take(HANDLE server) {
  Tick t;
  t.at_ms = NowMs();
  FILETIME fi, fk, fu;
  if (::GetSystemTimes(&fi, &fk, &fu)) {
    t.idle = Ticks(fi);
    t.kernel = Ticks(fk);
    t.user = Ticks(fu);
  }
  FILETIME c, e, k, u;
  if (::GetProcessTimes(::GetCurrentProcess(), &c, &e, &k, &u)) t.app = Ticks(k) + Ticks(u);
  if (server != nullptr && ::GetProcessTimes(server, &c, &e, &k, &u)) t.server = Ticks(k) + Ticks(u);
  PROCESS_MEMORY_COUNTERS m{};
  m.cb = sizeof(m);
  if (::GetProcessMemoryInfo(::GetCurrentProcess(), &m, sizeof(m))) t.faults = m.PageFaultCount;
  return t;
}

// 앱이 끝날 때(정적 소멸) 돌던 스레드를 멈추고 기다린다.
class Ring {
 public:
  ~Ring() { Stop(); }

  void Start(int64_t server_pid) {
    Stop();
    HANDLE h = nullptr;
    if (server_pid > 0 && server_pid <= MAXDWORD) {
      h = ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, static_cast<DWORD>(server_pid));
    }
    {
      std::lock_guard<std::mutex> l(mu_);
      server_ = h;
      ticks_.clear();
      ticks_.push_back(Take(h));
      run_ = true;
    }
    thread_ = std::thread([this] { Loop(); });
  }

  void Stop() {
    {
      std::lock_guard<std::mutex> l(mu_);
      run_ = false;
    }
    cv_.notify_all();
    if (thread_.joinable()) thread_.join();
    std::lock_guard<std::mutex> l(mu_);
    if (server_ != nullptr) ::CloseHandle(server_);
    server_ = nullptr;
    ticks_.clear();
  }

  EncodableValue Window(int64_t from_ms, int64_t to_ms) {
    std::lock_guard<std::mutex> l(mu_);
    if (!run_ || ticks_.empty()) return EncodableValue();
    Push(Take(server_));
    // from 이전(또는 같은) 마지막 표본부터 to 이후(또는 같은) 첫 표본까지. 링 밖이면 끝 표본.
    const Tick* a = &ticks_.front();
    for (const auto& t : ticks_) {
      if (t.at_ms > from_ms) break;
      a = &t;
    }
    const Tick* b = &ticks_.back();
    for (const auto& t : ticks_) {
      if (t.at_ms >= to_ms) {
        b = &t;
        break;
      }
    }
    if (b->at_ms <= a->at_ms) return EncodableValue();
    const auto d = [](uint64_t x, uint64_t y) { return static_cast<int64_t>(x > y ? x - y : 0); };
    const int64_t total = d(b->kernel, a->kernel) + d(b->user, a->user);
    const int64_t idle = d(b->idle, a->idle);
    return EncodableValue(EncodableList{
        EncodableValue(b->at_ms - a->at_ms), EncodableValue(total),
        EncodableValue(total > idle ? total - idle : int64_t{0}),
        EncodableValue(d(b->app, a->app)), EncodableValue(d(b->server, a->server)),
        EncodableValue(d(b->faults, a->faults))});
  }

 private:
  void Loop() {
    std::unique_lock<std::mutex> l(mu_);
    while (run_) {
      if (cv_.wait_for(l, kRingEvery, [this] { return !run_; })) break;
      HANDLE h = server_;
      l.unlock();
      const Tick t = Take(h);  // Stop은 스레드를 기다린 뒤에 핸들을 닫는다.
      l.lock();
      if (run_) Push(t);
    }
  }

  void Push(const Tick& t) {
    ticks_.push_back(t);
    if (ticks_.size() > kRing) ticks_.pop_front();
  }

  std::mutex mu_;
  std::condition_variable cv_;
  std::deque<Tick> ticks_;
  std::thread thread_;
  HANDLE server_ = nullptr;
  bool run_ = false;
};

Ring g_ring;

}  // namespace

void StartRing(int64_t server_pid) { g_ring.Start(server_pid); }

void StopRing() { g_ring.Stop(); }

EncodableValue Window(int64_t from_ms, int64_t to_ms) { return g_ring.Window(from_ms, to_ms); }

EncodableValue Sample(int64_t server_pid) {
  int64_t idle = 0, kernel = 0, user = 0;
  FILETIME fi, fk, fu;
  if (::GetSystemTimes(&fi, &fk, &fu)) {
    idle = static_cast<int64_t>(Ticks(fi));
    kernel = static_cast<int64_t>(Ticks(fk));
    user = static_cast<int64_t>(Ticks(fu));
  }

  int64_t app_cpu = 0, app_private = 0, app_ws = 0, app_faults = 0;
  {
    FILETIME c, e, k, u;
    if (::GetProcessTimes(::GetCurrentProcess(), &c, &e, &k, &u)) {
      app_cpu = static_cast<int64_t>(Ticks(k) + Ticks(u));
    }
    PROCESS_MEMORY_COUNTERS_EX m{};
    m.cb = sizeof(m);
    if (::GetProcessMemoryInfo(::GetCurrentProcess(),
                               reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&m),
                               sizeof(m))) {
      app_private = static_cast<int64_t>(m.PrivateUsage);
      app_ws = static_cast<int64_t>(m.WorkingSetSize);
      app_faults = static_cast<int64_t>(m.PageFaultCount);
    }
  }

  int64_t server_cpu = 0, tree_delta = 0, claude = 0, tree_count = 0;
  const bool fresh = server_pid != g_server;
  g_server = server_pid;
  std::unordered_map<DWORD, Times> now;
  Times server{};
  if (server_pid > 0 && server_pid <= MAXDWORD &&
      ProcessTimes(static_cast<DWORD>(server_pid), &server)) {
    server_cpu = static_cast<int64_t>(server.cpu);

    struct Entry {
      DWORD pid;
      DWORD parent;
      bool claude;
    };
    std::vector<Entry> all;
    HANDLE snap = ::CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snap != INVALID_HANDLE_VALUE) {
      PROCESSENTRY32W pe{};
      pe.dwSize = sizeof(pe);
      for (BOOL more = ::Process32FirstW(snap, &pe); more;
           more = ::Process32NextW(snap, &pe)) {
        all.push_back({pe.th32ProcessID, pe.th32ParentProcessID,
                       ::_wcsicmp(pe.szExeFile, L"claude.exe") == 0});
      }
      ::CloseHandle(snap);
    }

    // 서버에서 아래로. 부모보다 먼저 시작한 "자식"은 pid가 재사용된 남의 프로세스라 뺀다.
    std::deque<std::pair<DWORD, uint64_t>> queue;
    queue.push_back({static_cast<DWORD>(server_pid), server.created});
    while (!queue.empty() && now.size() < kMaxTree) {
      const auto [parent, parent_created] = queue.front();
      queue.pop_front();
      for (const auto& e : all) {
        if (e.parent != parent || e.pid == parent || now.count(e.pid) > 0) {
          continue;
        }
        Times t{};
        if (!ProcessTimes(e.pid, &t) || t.created < parent_created) continue;
        now[e.pid] = t;
        if (e.claude) claude++;
        queue.push_back({e.pid, t.created});
        if (now.size() >= kMaxTree) break;
      }
    }
    tree_count = static_cast<int64_t>(now.size());
    for (const auto& [pid, t] : now) {
      const auto it = g_last.find(pid);
      if (it != g_last.end() && it->second.created == t.created) {
        if (t.cpu > it->second.cpu) tree_delta += static_cast<int64_t>(t.cpu - it->second.cpu);
      } else if (!fresh) {
        // 지난 호출 뒤에 생긴 프로세스: 쓴 CPU 전부가 이 구간 몫이다.
        tree_delta += static_cast<int64_t>(t.cpu);
      }
    }
  }
  g_last = std::move(now);

  return EncodableValue(EncodableList{
      EncodableValue(idle), EncodableValue(kernel), EncodableValue(user),
      EncodableValue(app_cpu), EncodableValue(app_private),
      EncodableValue(app_ws), EncodableValue(app_faults),
      EncodableValue(server_cpu), EncodableValue(tree_delta),
      EncodableValue(claude), EncodableValue(tree_count)});
}

}  // namespace proc_sample
