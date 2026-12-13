#include "proc_sample.h"

#include <windows.h>
#include <psapi.h>
#include <pdh.h>
#include <pdhmsg.h>
#include <future>
#include <string>
#include <map>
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

constexpr int64_t kMb = 1024 * 1024;

// 전체 카운터에서 현재 앱에 해당하는 항목만 합산한다. 접근 불가와 유휴 상태를 구분한다.
struct Gpu {
  PDH_HQUERY query = nullptr;
  PDH_HCOUNTER engine = nullptr, dedicated = nullptr, shared = nullptr;
  std::wstring prefix = L"pid_" + std::to_wstring(::GetCurrentProcessId()) + L"_";
  explicit Gpu(bool engine_only = false) {
    if (PdhOpenQueryW(nullptr, 0, &query) != ERROR_SUCCESS) return;
    PdhAddEnglishCounterW(query, LR"(\GPU Engine(*)\Utilization Percentage)", 0, &engine);
    if (engine_only) return;
    PdhAddEnglishCounterW(query, LR"(\GPU Process Memory(*)\Dedicated Usage)", 0, &dedicated);
    PdhAddEnglishCounterW(query, LR"(\GPU Process Memory(*)\Shared Usage)", 0, &shared);
  }
  ~Gpu() { if (query) PdhCloseQuery(query); }
  int64_t Read(PDH_HCOUNTER counter, bool peak = false, double scale = 1.0) const {
    if (!counter) return -1;
    DWORD bytes = 0, count = 0;
    if (PdhGetFormattedCounterArrayW(counter, PDH_FMT_DOUBLE, &bytes, &count, nullptr)
        != PDH_MORE_DATA || bytes > 16 * 1024 * 1024) return -1;
    std::vector<uint64_t> buffer((bytes + 7) / 8);
    auto items = reinterpret_cast<PDH_FMT_COUNTERVALUE_ITEM_W*>(buffer.data());
    if (PdhGetFormattedCounterArrayW(counter, PDH_FMT_DOUBLE, &bytes, &count, items)
        != ERROR_SUCCESS) return -1;
    double sum = 0;
    bool found = false;
    for (DWORD i = 0; i < count; ++i) {
      const auto& item = items[i];
      if (!item.szName || wcsncmp(item.szName, prefix.c_str(), prefix.size()) != 0 ||
          item.FmtValue.CStatus > PDH_CSTATUS_NEW_DATA) continue;
      const double v = item.FmtValue.doubleValue;
      if (!(v >= 0 && v < 1e17)) continue;
      found = true;
      if (!peak) sum += v;
      else if (v > sum) sum = v;
    }
    return found ? static_cast<int64_t>((peak ? sum * scale : sum / kMb) + 0.5) : -1;
  }
};

int64_t PrivateBytes(DWORD pid) {
  HANDLE h = ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_VM_READ, FALSE, pid);
  if (!h) return -1;
  PROCESS_MEMORY_COUNTERS_EX m{};
  const bool ok = ::GetProcessMemoryInfo(h, reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&m), sizeof(m)) != 0;
  ::CloseHandle(h);
  return ok ? static_cast<int64_t>(m.PrivateUsage) : -1;
}

struct Times {
  int64_t group = 0;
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

static bool reset_next = true;


EncodableValue Window(int64_t from_ms, int64_t to_ms) { return g_ring.Window(from_ms, to_ms); }

struct Group {
  int64_t kind = 0, cpu = 0, bytes = 0;
};

// 종료 시 비동기 작업이 먼저 정리되도록 future보다 앞에 둔다.
static std::unique_ptr<Gpu> gpu;
static EncodableValue Collect(int64_t server_pid, bool reset) {
  static int64_t serial = 0;
  if (reset || !gpu) {
    gpu = std::make_unique<Gpu>();
    g_last.clear();
    g_server = -1;
    serial = 0;
  }
  const bool valid = gpu->query && PdhCollectQueryData(gpu->query) == ERROR_SUCCESS;
  MEMORYSTATUSEX mem{};
  mem.dwLength = sizeof(mem);
  const int64_t available = GlobalMemoryStatusEx(&mem) ? static_cast<int64_t>(mem.ullAvailPhys / kMb) : -1;
  DWORD handles = 0;
  GetProcessHandleCount(GetCurrentProcess(), &handles);
  IO_COUNTERS io{};
  const bool has_io = GetProcessIoCounters(GetCurrentProcess(), &io) != 0;
  int64_t threads = -1, codex = 0, children = 0, server_mb = -1;
  std::map<int64_t, Group> groups;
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
    const auto bytes = PrivateBytes(static_cast<DWORD>(server_pid));
    if (bytes >= 0) server_mb = bytes / kMb;

    struct Entry {
      DWORD pid;
      DWORD parent;
      bool claude, codex;
    };
    std::vector<Entry> all;
    HANDLE snap = ::CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snap != INVALID_HANDLE_VALUE) {
      PROCESSENTRY32W pe{};
      pe.dwSize = sizeof(pe);
      for (BOOL more = ::Process32FirstW(snap, &pe); more;
           more = ::Process32NextW(snap, &pe)) {
        if (pe.th32ProcessID == GetCurrentProcessId()) threads = pe.cntThreads;
        all.push_back({pe.th32ProcessID, pe.th32ParentProcessID,
                       ::_wcsicmp(pe.szExeFile, L"claude.exe") == 0,
                       ::_wcsicmp(pe.szExeFile, L"codex.exe") == 0});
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
        if (parent == static_cast<DWORD>(server_pid)) {
          const auto old = g_last.find(e.pid);
          t.group = !fresh && old != g_last.end() && old->second.created == t.created
              ? old->second.group : ++serial;
        } else {
          t.group = now.at(parent).group;
        }
        auto& g = groups[t.group];
        if (e.codex) { ++codex; g.kind = 1; }
        if (e.claude && !g.kind) g.kind = 2;
        const auto b = PrivateBytes(e.pid);
        if (b < 0) g.bytes = -1;
        else if (g.bytes >= 0) g.bytes += b;
        now[e.pid] = t;
        if (e.claude) claude++;
        queue.push_back({e.pid, t.created});
        if (now.size() >= kMaxTree) break;
      }
    }
    tree_count = static_cast<int64_t>(now.size());
    for (const auto& [pid, t] : now) {
      const auto before = tree_delta;
      const auto it = g_last.find(pid);
      if (it != g_last.end() && it->second.created == t.created) {
        if (t.cpu > it->second.cpu) tree_delta += static_cast<int64_t>(t.cpu - it->second.cpu);
      } else if (!fresh) {
        // 지난 호출 뒤에 생긴 프로세스: 쓴 CPU 전부가 이 구간 몫이다.
        tree_delta += static_cast<int64_t>(t.cpu);
      }
      groups[t.group].cpu += tree_delta - before;
    }
  }
  g_last = std::move(now);

  EncodableList out{
      EncodableValue(idle), EncodableValue(kernel), EncodableValue(user),
      EncodableValue(app_cpu), EncodableValue(app_private),
      EncodableValue(app_ws), EncodableValue(app_faults),
      EncodableValue(server_cpu), EncodableValue(tree_delta),
      EncodableValue(claude), EncodableValue(tree_count)};
  for (const auto& item : groups) {
    if (item.second.bytes < 0) children = -1;
    else if (children >= 0) children += item.second.bytes;
  }
  out.emplace_back(valid ? gpu->Read(gpu->engine, true) : -1);
  out.emplace_back(valid ? gpu->Read(gpu->dedicated) : -1);
  out.emplace_back(valid ? gpu->Read(gpu->shared) : -1);
  out.emplace_back(available);
  out.emplace_back(server_mb);
  out.emplace_back(static_cast<int64_t>(handles));
  out.emplace_back(threads);
  out.emplace_back(has_io ? static_cast<int64_t>(io.ReadTransferCount / kMb) : -1);
  out.emplace_back(has_io ? static_cast<int64_t>(io.WriteTransferCount / kMb) : -1);
  out.emplace_back(codex);
  out.emplace_back(children < 0 ? int64_t{-1} : children / kMb);
  for (const auto& [id, g] : groups) {
    out.emplace_back(id);
    out.emplace_back(g.kind);
    out.emplace_back(g.cpu);
    out.emplace_back(g.bytes < 0 ? int64_t{-1} : g.bytes / kMb);
  }
  return EncodableValue(std::move(out));
}

// Windows 성능 카운터와 프로세스 열거는 UI 스레드에서 기다리지 않는다.
static std::future<EncodableValue> pending;

void StopRing() {
  g_ring.Stop();
  reset_next = true;
  if (!pending.valid() || pending.wait_for(std::chrono::seconds(0)) == std::future_status::ready) {
    gpu.reset();
  }
}

EncodableValue Poll() {
  if (!pending.valid()) return EncodableValue();
  if (pending.wait_for(std::chrono::seconds(0)) != std::future_status::ready)
    return EncodableValue(false);
  try { return pending.get(); } catch (...) { return EncodableValue(); }
}

EncodableValue Sample(int64_t server_pid) {
  if (pending.valid() && std::holds_alternative<bool>(Poll())) return EncodableValue();
  try {
    pending = std::async(std::launch::async, Collect, server_pid, reset_next);
    reset_next = false;
    return EncodableValue(false);
  } catch (...) { return EncodableValue(); }
}

// 대시보드는 앱 한 개만 잰다. 프로세스 열거와 진단용 링은 시작하지 않는다.
static std::future<EncodableValue> dashboard;

EncodableValue DashboardPoll() {
  if (!dashboard.valid()) return EncodableValue();
  if (dashboard.wait_for(std::chrono::seconds(0)) != std::future_status::ready)
    return EncodableValue(false);
  try { return dashboard.get(); } catch (...) { return EncodableValue(); }
}

EncodableValue DashboardSample() {
  if (std::holds_alternative<bool>(DashboardPoll())) return EncodableValue();
  try {
    dashboard = std::async(std::launch::async, [] {
      Gpu counter(true);
      const bool first = counter.engine && PdhCollectQueryData(counter.query) == ERROR_SUCCESS;
      const Tick a = Take(nullptr);
      std::this_thread::sleep_for(std::chrono::milliseconds(600));
      const Tick b = Take(nullptr);
      const bool valid = first && PdhCollectQueryData(counter.query) == ERROR_SUCCESS;
      const auto total = b.kernel + b.user;
      const auto start = a.kernel + a.user;
      // 0.1% 단위. 실패한 값은 유휴 상태와 구별한다.
      const int64_t cpu = start && total > start && b.app >= a.app && a.app
          ? static_cast<int64_t>(1000.0 * static_cast<double>(b.app - a.app) /
                                 static_cast<double>(total - start) + 0.5) : -1;
      return EncodableValue(EncodableList{
          EncodableValue(cpu),
          EncodableValue(valid ? counter.Read(counter.engine, true, 10.0) : int64_t{-1})});
    });
    return EncodableValue(false);
  } catch (...) { return EncodableValue(); }
}

}  // namespace proc_sample
