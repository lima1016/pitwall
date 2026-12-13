#ifndef RUNNER_PROC_SAMPLE_H_
#define RUNNER_PROC_SAMPLE_H_

#include <flutter/encodable_value.h>

#include <cstdint>

// 진단 기록 중에만: 멈춤 때 PC가 바빴는지, Windows가 앱 메모리를 회수했는지 가를 누적값.
// 숫자만 돌려준다(프로세스 이름·경로·명령줄은 내보내지 않는다).
namespace proc_sample {

// [시스템 idle, kernel(idle 포함), user, 앱 CPU, 앱 private 바이트, 앱 working set 바이트, 앱 페이지 폴트,
//  서버 CPU, 서버 아래 프로세스 CPU의 지난 호출 뒤 증가분, claude.exe 수, 서버 아래 프로세스 수].
// CPU는 100ns 단위 누적. [server_pid]가 0이거나 없으면 서버 값은 0.
// 첫 호출(또는 서버가 바뀐 뒤)의 증가분은 0이다: 그때부터 센다.
// 뒤에 앱 GPU(가장 바쁜 엔진)·전용/공유 MB·가용 MB·서버 MB·핸들·스레드·읽기/쓰기 MB·Codex 수·자식 MB.
// 이어서 [익명 번호, 종류(1 Codex, 2 Claude), CPU 증가분, private MB] 반복. 측정 불가 값은 -1.
flutter::EncodableValue Sample(int64_t server_pid);
flutter::EncodableValue Poll();

// 대시보드 전용 단발 측정. 진단 기록과 카운터를 공유하지 않는다.
flutter::EncodableValue DashboardSample();
flutter::EncodableValue DashboardPoll();

// 멈춤 구간을 정확히 재려고, 100ms마다 가벼운 누적값(시스템·앱·서버 CPU, 앱 페이지 폴트)을 링에 쌓는
// 스레드를 켠다/끈다. UI 스레드는 건드리지 않는다. 기록 중에만 켠다.
void StartRing(int64_t server_pid);
void StopRing();

// [from_ms, to_ms](epoch ms) 구간을 덮는 두 표본 사이 값:
// [구간 ms, 시스템 CPU 전체, 바쁨, 앱 CPU, 서버 CPU(모두 100ns), 앱 페이지 폴트 수]. 링이 꺼져 있으면 null.
flutter::EncodableValue Window(int64_t from_ms, int64_t to_ms);

}  // namespace proc_sample

#endif  // RUNNER_PROC_SAMPLE_H_
