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
flutter::EncodableValue Sample(int64_t server_pid);

}  // namespace proc_sample

#endif  // RUNNER_PROC_SAMPLE_H_
