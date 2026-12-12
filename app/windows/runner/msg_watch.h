#ifndef RUNNER_MSG_WATCH_H_
#define RUNNER_MSG_WATCH_H_

#include <flutter/encodable_value.h>
#include <windows.h>

// 진단 기록 중에만: UI 스레드에서 100ms 넘게 걸린 Windows 메시지를 남긴다.
// 이 앱은 UI(Dart)와 플랫폼 스레드가 같아서, Windows 메시지 처리가 길면 앱 전체가 멈춘다.
// 보낸 메시지(SendMessage: IME·접근성·다른 프로그램)는 스레드 훅으로, 넣은 메시지는 메시지 루프에서 잰다.
// 메시지 번호·걸린 시간·때만 남긴다(내용 없음).
namespace msg_watch {

void Start();

// 남긴 것을 돌려주고 멈춘다: [slow 수, [[at ms, ms, msg, 창(1) 또는 엔진 작업(0), 보냄(1)/넣음(0)], ...],
// 창 끌기·크기 조절 중 느렸던 수(slow에서 뺀 것)].
flutter::EncodableValue Stop();

// 메시지 루프가 DispatchMessage 앞뒤로 부른다. 기록 중이 아니면 바로 돌아간다.
void DispatchBegin(const MSG& msg);
void DispatchEnd();

}  // namespace msg_watch

#endif  // RUNNER_MSG_WATCH_H_
