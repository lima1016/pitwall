# 앱 렌더러별 메모리 측정 (2026-12-02)

사용자 요청: "herdr보다 무겁다. 메모리를 많이 안 썼으면 좋겠다." 앱(`pitwall_app.exe`)의 메모리를 렌더러와 펫에 따라 잰다. 서버(`pitwall.exe`)는 약 18MB라 대상이 아니다.

## 1. 방법

- 빌드: develop 5a1b1f4, release. `app/windows/runner/main.cpp`의 `DartProject::set_impeller_switch`만 바꿔 세 벌을 만들었다: `Default`(지정 안 함), `Enabled`(Impeller), `Disabled`(Skia).
- 실행: 조합마다 **새로 실행**한다. 같은 프로세스에서 펫을 껐다 켜면 해제한 메모리가 OS로 바로 돌아오지 않아 숫자가 그대로일 수 있다(2026-12-02 GPU 보고서 "펫을 꺼도 그대로"의 함정).
- 격리: 실행마다 임시 `APPDATA`(앱 설정·펫 파일 복사, `pet.enabled`만 바꿈)와 임시 `PITWALL_HOME`을 써서 사용 중인 pitwall과 섞이지 않게 했다. 세션 0개, 보드 화면.
- 기록: 45초 예열 뒤 30초 동안 2초 간격. working set, private bytes, GPU Process Memory(Shared/Dedicated). 스크립트 `measure-renderer.ps1`, 원자료 `2026-12-02-renderer-memory.csv`.
- 한계: 측정 중 다른 세션이 pitwall을 다시 띄우며 같은 이름의 프로세스가 함께 꺼진 실행이 몇 번 있어 그 줄(값 0 또는 중간에 끊김)은 뺐다. 측정용 창이 앞 창이 아니어서 펫은 3초 뒤 멈춘 상태였을 수 있다(구운 비트맵은 그대로 들고 있다). 세션이 많은 화면, 터미널 4칸은 재지 않았다.

## 2. 결과 (끝까지 잰 실행만)

| 렌더러 | 펫 | working set | private | GPU 전용 | GPU 공유 |
|---|---|---|---|---|---|
| Default | 끔 | 123 | 230 | 114 | 9 |
| Default | 켬 | 123~126 | 231~232 | 114~115 | 8~10 |
| Impeller | 끔 | 123 | 231 | 114 | 9 |
| Impeller | 켬 | 125~127 | 233 | 114~117 | 9~10 |
| **Skia** | 끔 | **108** | **142** | **48** | 4 |
| **Skia** | 켬 | **106~108** | **148~151** | **54~55** | 4 |

(MB, 평균)

- Default = Impeller다(Flutter 3.50 Windows 기본이 Impeller임을 확인).
- **Skia가 private 약 85MB, GPU 전용 약 60MB 적다.** 합쳐 약 145MB.
- 펫을 켜도 2~8MB(GPU 6MB)만 늘었다. 지금 16층 + 1.25배 굽기 구조에서는 펫이 큰 몫이 아니다.

## 3. 결정과 남은 일

- 렌더러를 Skia로 고정하고, flutter_svg 캐시 상한(4MB)과 PTY 대기열 바이트 상한(1MB)을 넣었다 (DESIGN.md 13장 2026-12-02).
- 남은 측정: 세션 여러 개 + 크게 보기 터미널 4칸에서 Impeller와 Skia 비교(Skia 래스터 캐시가 커지는지), 화면이 깨지거나 느려지는 곳이 없는지 사용자 눈으로 확인.
