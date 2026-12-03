# pitwall 설계 문서

- 상태: v0.3.x 기준, 계속 고친다 (M6 진행 중)
- 작성일: 2026-11-10
- 대상 독자: pitwall을 구현하는 사람과 Claude Code

이 문서는 구현의 기준이다. 구현 중 이 문서와 다른 결정을 내려야 하면, 코드를 바꾸기 전에 이 문서의 해당 부분을 먼저 고치고 이유를 "결정 기록"에 남긴다.

---

## 1. 배경과 목표

### 1.1 문제
- 프로젝트 3개, 프로젝트마다 Claude Code 세션 3~4개를 IDE 터미널에서 동시에 돌린다.
- 어느 세션이 입력이나 권한 승인을 기다리는지 알려면 IDE 창과 탭을 하나씩 열어 봐야 한다.
- 세션들이 프로젝트 메모리(`CLAUDE.md`, `.claude/`)를 갱신하는데, 프로젝트별로 한눈에 볼 곳이 없다.

### 1.2 목표
1. 모든 프로젝트의 모든 세션 상태를 한 화면에서 본다.
2. 나를 기다리는 세션(권한 요청, 질문)을 모아 보고, 그 자리에서 승인하거나 답한다.
3. 상황판에서 프로젝트와 작업 위치(worktree)를 골라 새 세션을 띄운다.
4. 프로젝트별 메모리와 git 상태를 본다.
5. 다른 개발자가 쉽게 설치할 수 있도록 가볍게 배포한다. 단일 바이너리, Windows 우선 지원.

### 1.3 하지 않는 것 (Non-goals)
- 코드 편집기, diff 리뷰, 머지, PR 생성. IDE와 GitHub가 한다.
- Claude Code 외 다른 에이전트 CLI 지원. 범위가 넓어지면 Orca 같은 도구와 정면으로 비교된다.
- 원격 접속, 팀 공유, 클라우드 동기화. 로컬 전용이다.
- Claude Code의 내부 파일(`~/.claude/projects/**/*.jsonl`) 형식에 의존하는 기능. 비공식 형식이라 깨질 수 있다. 꼭 필요하면 "선택 기능"으로만 둔다. 지금 있는 선택 기능은 사용량·비용 집계(3.3) 하나뿐이고, 상태 판단 같은 핵심 흐름은 이 파일을 읽지 않는다. (→ 2026-12-02 사용량 집계는 지웠다. 세션 복원(M6.3)은 파일이 있는지만 보고 내용은 읽지 않는다)

### 1.4 포지셔닝
"IDE 옆에 띄워 두는 Claude Code 관제탑. 안전한 승인, 한 화면 응답, 프로젝트 메모리 관리."
- 권한은 Claude Code 기본 규칙을 따른다. `--dangerously-skip-permissions`를 기본으로 켜지 않는다.

---

## 2. 핵심 개념

| 용어 | 정의 |
|---|---|
| Project | 사용자가 등록한 git 저장소 루트 폴더. 예: `~/work/cdp-backend` |
| Workspace | 세션이 실행되는 실제 폴더. 프로젝트 메인 폴더 또는 그 프로젝트의 git worktree |
| Session | Claude Code 프로세스 하나. Claude Code의 `session_id`로 식별 |
| Observed session | 사용자가 직접(예: IntelliJ 터미널) 띄운 세션. hook으로만 상태를 받는다 |
| Owned session | pitwall이 PTY로 직접 띄운 세션. 입출력을 pitwall이 가진다 |
| Pending request | 세션이 사용자에게 요청한 것. 권한 요청(permission) 또는 질문(question) |

### 2.1 세션 상태

```
starting ──▶ working ◀──▶ needs_permission
               │  ▲          
               │  └──────▶ needs_input
               ▼
             idle ──▶ working
               │
               ▼
     ended / failed / stopped
```

| 상태 | 의미 | 들어오는 계기 |
|---|---|---|
| `starting` | 세션이 등록됐고 아직 첫 지시가 없음 | `SessionStart` hook, 또는 owned 세션 spawn |
| `working` | Claude가 처리 중 | `UserPromptSubmit`, `PreToolUse`, `PostToolUse`, 권한 응답 직후 |
| `needs_permission` | 도구 사용 승인 대기 | `PermissionRequest` hook. 보조로 `Notification`(`notification_type = permission_prompt`) |
| `needs_input` | Claude가 사용자 입력을 기다림 (질문 등) | `Notification` hook의 `notification_type`이 `elicitation_dialog` 또는 `agent_needs_input`. `Stop` 이후 질문으로 끝난 경우는 판별하지 않음 |
| `idle` | 응답을 끝내고 다음 지시를 기다림 | `Stop` hook |
| `ended` | 세션 정상 종료 | `SessionEnd` hook, owned 프로세스 정상 종료 |
| `failed` | 비정상 종료 | owned 프로세스 비정상 종료 코드 |
| `stopped` | 사용자가 pitwall에서 중지 | 중지 API |

추가 규칙:
- observed 세션에서 hook이 일정 시간(기본 30분) 동안 오지 않으면 `stale` 표시를 붙인다. 상태 자체는 바꾸지 않는다.
- 사용자가 Esc로 중단하면 `Stop` hook이 오지 않는다(공식 문서). 그 세션은 다음 hook이 올 때까지 `working`으로 남고, 오래되면 `stale`로 보인다.
- `Notification`의 `idle_prompt`는 상태를 바꾸지 않는다 (이미 `idle`).
- 끝난 상태(`ended`/`failed`/`stopped`)의 세션은 사용자가 보드에서 지울 때까지 남는다 (`DELETE /api/sessions/:id`). 지워도 상태 전환이 아니라 보드 목록에서 빼는 것이다. 같은 `session_id`로 hook이 다시 오면 새 세션으로 등록된다.
- 끝나지 않았어도 `stale` 표시가 붙은 observed 세션은 지울 수 있다. 터미널 창을 닫으면 `SessionEnd`가 오지 않아 끝난 상태가 되지 않기 때문이다(13장 결정 기록, 2026-12-04). 마찬가지로 상태는 바꾸지 않고 목록에서만 뺀다. owned 세션은 `stale`이 되지 않으므로 끝나야 지울 수 있다.
- 단 끝난 observed 세션은 서버가 최근 30개까지만 남긴다. 넘으면 가장 오래전에 갱신된 것부터 목록에서 빼고 `session.removed`를 보낸다(사용자가 지운 것과 같다). owned 세션은 세지 않는다(끝난 PTY는 따로 최근 16개, 4.5). 오래 켜 두면 IDE에서 띄웠다 끝낸 세션이 끝없이 쌓이기 때문이다 (13장 결정 기록).
- 상태 전환은 `pitwall-core`의 한 곳(상태 머신 모듈)에서만 일어난다. 테스트로 전환표를 고정한다.

---

## 3. 전체 구조

```
┌──────────────────────── 사용자 PC ────────────────────────┐
│                                                           │
│  IntelliJ 터미널의 claude ──hook──┐                         │
│                                  ▼                         │
│  pitwall hook <event> ──HTTP(token)──▶ ┌──────────────┐    │
│  (Claude Code가 실행하는 명령)          │ pitwall 서버   │    │
│                                        │ 127.0.0.1     │    │
│  pitwall이 띄운 claude ◀──PTY──────────▶│ (axum+tokio)  │    │
│                                        └──────┬───────┘    │
│                                   REST + WebSocket          │
│                                               ▼            │
│                            Flutter 앱 (app/)               │
└───────────────────────────────────────────────────────────┘
```

Flutter 데스크톱 앱(`app/`, M5)이 유일한 UI 클라이언트다. 서버는 REST/WebSocket API만 제공하고 정적 파일(웹 UI)은 제공하지 않는다. 브라우저 UI(`web/`, React)는 2026-12-02에 지웠다(13장). 이 문서의 M1~M4와 8장에 남은 "웹"·"브라우저" 설명은 앱이 따라 만든 동작의 기록으로 남겨 둔다.

### 3.1 저장소 구조

```
pitwall/
├─ Cargo.toml                 # workspace
├─ crates/
│  ├─ pitwall-core/src/       # 도메인 로직. HTTP를 모른다
│  │  ├─ project.rs           # 프로젝트 등록, 설정 파일
│  │  ├─ session/             # 세션 모델, 상태 머신(state.rs), 레지스트리
│  │  ├─ hooks/               # hook 이벤트 파싱, 상태 반영
│  │  ├─ permission.rs        # 대기 중인 권한 요청과 응답 대기(oneshot)
│  │  ├─ pty.rs, term_modes.rs  # owned 세션 spawn, 입출력 스트림, 터미널 모드
│  │  ├─ launch.rs, process.rs  # owned 세션 만들기, 자식 프로세스 만들기(창 숨김)
│  │  ├─ memory.rs, memory/   # CLAUDE.md, .claude/ 읽기·쓰기·감시
│  │  ├─ git.rs, files.rs     # git 명령 실행·worktree, 읽기 전용 파일 목록·내용
│  │  ├─ artifacts.rs         # worktree 빌드 결과(jar·war)를 메인 폴더로 복사 (M6.1)
│  │  ├─ paths.rs             # 경로 유틸 (Windows 우선, 트랜스크립트 홈)
│  │  ├─ restore/             # 세션 복원 (M6.3)
│  │  ├─ maintenance.rs       # 디스크 재기·정리 (M6.9)
│  │  ├─ accounts/            # 연결된 계정 GitHub·GitLab·Jira (M6.5)
│  │  ├─ jira/                # Jira 알림·작업 공간 (M6.5-J1, J2)
│  │  ├─ discover.rs          # 홈 아래 git 저장소 자동 탐색 (프로젝트 추가 후보, 6.1)
│  │  └─ events.rs            # 내부 이벤트 버스 (tokio broadcast)
│  └─ pitwall-cli/src/        # 실행 파일 `pitwall`
│     ├─ main.rs              # clap: serve(기본), init, hook, statusline, update-apply, 클라이언트 명령(sessions/spawn/wait/send/stop/tail)
│     ├─ server/              # axum 라우터, REST, WebSocket, 토큰 미들웨어
│     ├─ client/              # 클라이언트 명령 (M6.4, docs/cli.md)
│     └─ hook.rs, init.rs, statusline.rs, update.rs, runtime.rs
├─ app/                       # (M5) Flutter 데스크톱 앱 (Windows). 서버 API의 클라이언트
│  ├─ lib/api/                # API 타입·REST·WebSocket·runtime.json 읽기 (한 곳에 모은다)
│  ├─ lib/update/             # 앱 업데이트 (M6.6, M6.8)
│  ├─ lib/                    # 상태(ChangeNotifier), 테마 토큰, 화면, 펫, 설정, 문구
│  └─ test/
└─ docs/
   ├─ DESIGN.md, building.md, cli.md, manual-test.md
   └─ mockups/, superpowers/
```

원칙: `pitwall-core`는 axum이나 HTTP 타입에 의존하지 않는다. Flutter 앱은 코어를 직접 링크하지 않고 서버 API만 쓴다 (13장 결정 기록). 이전 계획의 `desktop/`(Tauri)은 Flutter 앱으로 대체한다.

### 3.2 기술 선택

| 영역 | 선택 | 비고 |
|---|---|---|
| 비동기 런타임 | tokio | |
| HTTP, WebSocket | axum | |
| PTY | portable-pty | Windows는 ConPTY |
| 파일 감시 | notify | |
| 직렬화 | serde, serde_json | |
| CLI | clap | |
| 로깅 | tracing | |
| git | `git` 명령 실행 | `git2`는 쓰지 않는다. worktree 지원과 사용자 git 설정을 그대로 따르기 위해. 모든 git 실행에 시간 제한을 건다(30초, `worktree add`만 120초). 넘으면 프로세스를 죽이고 git 실패로 본다 |
| 데스크톱 앱 (M5) | Flutter 3.50 (Dart 3.14), Windows만 | 가볍다: Chromium(웹뷰) 없이 직접 그린다. 렌더러는 Skia로 고정한다(`app/windows/runner/main.cpp`, Impeller보다 메모리가 적다, 13장 2026-12-02). 빈 앱 release 빌드 약 25MB. 위젯을 직접 그리므로 꾸미기 자유도가 높다 |
| 앱 상태 관리 | Flutter 기본 `ChangeNotifier` | 의존성 없음. 상태가 "연결 + 세션/프로젝트 목록" 하나라 riverpod의 provider 그래프가 필요 없다 (13장) |
| 앱 HTTP/WebSocket | `dart:io` `HttpClient`, `WebSocket` | 헤더를 직접 정할 수 있어 서버 검사(7장)를 그대로 통과한다. 추가 패키지 없음 |
| 앱 터미널 (M5.2) | `xterm2` pub 패키지 (MIT, `xterm` 4.0.0을 이어 관리하는 포크) | 2026-12-01 `xterm` 4.0.0에서 바꿈. 동기화 출력(mode 2026), Windows ConPTY 줄바꿈 처리, 빠른 파서 |
| 앱 폰트 | Inter, JetBrains Mono (번들 예정). 지금은 이름만 지정하고 없으면 Segoe UI/맑은 고딕, Cascadia Code/Consolas로 대체 | `google_fonts`의 실행 중 다운로드는 오프라인에서 실패하고 외부 요청이 생긴다. 번들하면 항상 같은 모양이다. M5.1 작업 환경에서 폰트 파일을 받을 수 없어 번들은 뒤로 미뤘다 (13장) |

### 3.3 사용량·비용 집계 (선택 기능)

프로젝트별 토큰 사용량과 비용을 보여 준다. M1~M4에 없던 새 기능이고, 이번 범위는 백엔드(`pitwall-core::usage`, REST 하나)뿐이다. 화면은 다음 작업에서 한다. (→ 2026-12-01 M6.9에서 앱 화면을 뺐고, 2026-12-02 부르는 곳이 없어 서버 API와 `usage.rs`도 지웠다. 13장)

- 데이터 출처: Claude Code가 세션마다 남기는 트랜스크립트 `<트랜스크립트 홈>/<인코딩된 cwd>/<session_id>.jsonl`. 이 파일은 비공식 형식이라 이 기능만 "선택 기능"으로 읽는다 (1.3). 못 읽어도 다른 기능에는 영향이 없다.
- 트랜스크립트 홈: `CLAUDE_CONFIG_DIR` 환경 변수가 있으면 그 아래 `projects/`, 없으면 `~/.claude/projects/`.
- 폴더 이름 인코딩: 세션을 실행한 cwd 문자열에서 ASCII 영문자(`a-zA-Z`)와 숫자(`0-9`)가 아닌 문자를 하나하나 `-`로 바꾼다 (`C:\git\pitwall` → `C--git-pitwall`, `C:\Users\Kim Y\my.app` → `C--Users-Kim-Y-my-app`). 점·공백·밑줄·괄호·물결 모두 해당하고, 연속돼도 합치지 않으며, 알파벳 대소문자는 그대로 둔다. 한글 같은 비ASCII 문자의 실제 동작은 실측하지 못해, 보수적으로 문자 하나당 `-` 하나로 처리한다 [확인 필요].
- 파일 한 줄씩 JSON으로 읽고 `type`이 `cost-state`인 줄만 본다. 이 줄에 Claude Code가 계산한 세션 전체 합계(`totalCostUSD`, `modelUsage.<모델>.{inputTokens, outputTokens, thinkingTokens, cacheReadInputTokens, cacheCreationInputTokens, costUSD}`)가 있다. pitwall은 가격표를 두지 않고 이 값을 그대로 쓴다.
  - 한 파일에 `cost-state`가 여러 줄이면 `totalCostUSD`가 가장 큰 줄 하나를 쓴다 (같으면 뒤의 줄). 합계는 누적값이라 보통 마지막 줄이 가장 크다.
  - 깨진 줄, 알 수 없는 필드, 숫자가 아닌 값은 그 줄(또는 그 필드)만 건너뛴다. `cost-state`가 없는 파일은 세션 목록에 넣지 않는다.
  - 파일이 크므로 줄을 `cost-state` 문자열로 먼저 걸러 낸 뒤에만 JSON으로 파싱한다.
  - 파일마다 읽은 결과를 (경로, 크기, 수정 시각)으로 메모리에 캐시한다. 셋이 같으면 다시 읽지 않는다 (요청마다 모든 트랜스크립트를 다시 읽지 않게). 캐시는 파일 4096개를 넘으면 비운다.
- 프로젝트 집계: 프로젝트 루트와 그 프로젝트의 모든 git worktree(`git worktree list --porcelain`, `git::worktree_paths`)를 cwd로 보고 각 트랜스크립트 폴더를 읽어 합친다. 인코딩 결과가 같은 폴더는 한 번만 읽는다 (메인 worktree는 루트와 같은 경로다).
- 트랜스크립트가 없는 프로젝트(새 프로젝트, 홈을 못 찾음, 폴더 없음, 권한 없음)는 오류가 아니라 빈 결과(`total_cost_usd: 0`, 빈 목록)다.
- 안전: 읽기만 한다. 폴더 이름은 등록된 프로젝트 경로와 git이 알려 준 그 프로젝트 worktree 경로로만 만들고, 요청에서 오는 값은 프로젝트 id 하나뿐이다. 인코딩 결과는 `[A-Za-z0-9-]`뿐이라 구분자나 `.`, `..`이 남지 않고 트랜스크립트 홈 바로 아래 한 단계 폴더만 가리킨다 (빈 이름은 거부). `.jsonl` 일반 파일만 열고 심볼릭 링크는 따라가지 않는다. 프롬프트·응답 내용은 읽어도 보관하거나 로그에 남기지 않는다 (`cost-state` 줄의 숫자만 쓴다).

---

## 4. Claude Code 연동

> 구현 전에 반드시 Claude Code 공식 hooks 문서(https://code.claude.com/docs)에서 이벤트 이름, 입력 JSON 필드, 출력 형식, 타임아웃 기본값을 다시 확인한다. 아래 내용은 설계 시점 기준이며 확인되지 않은 부분은 [확인 필요]로 표시했다.

### 4.1 hook 설치 (`pitwall init`)
- 대상: 사용자 전역 설정 `~/.claude/settings.json`. 프로젝트별 설정은 건드리지 않는다.
- 순서:
  1. 기존 파일을 `~/.claude/settings.json.pitwall-backup-<timestamp>`로 백업한다.
  2. 추가할 hook을 기존 설정과 **병합**한다. 기존 hook은 지우거나 바꾸지 않는다.
  3. 변경 diff를 보여 주고 확인(y/N)을 받은 뒤 쓴다. `--yes`로 생략 가능.
  4. `pitwall init --uninstall`은 pitwall이 추가한 항목만 제거한다. 식별을 위해 명령 문자열에 `pitwall hook`이 들어간 항목만 대상으로 한다.
- 등록할 이벤트: `SessionStart`, `SessionEnd`, `UserPromptSubmit`, `PreToolUse`, `PostToolUse`, `Notification`, `Stop`, `PermissionRequest`
- 각 hook의 명령: `"<pitwall 실행 파일 절대 경로>" hook <EventName>`. PATH에 의존하지 않는다 (개발 빌드, Windows PATH 문제).
- `--uninstall` 식별 규칙: 명령 문자열에 pitwall 실행 파일 이름(`pitwall` 또는 `pitwall.exe`)과 ` hook `이 함께 들어간 항목만 제거한다.
- matcher는 쓰지 않는다 (모든 도구, 모든 notification_type).
- **앱에서 연결하기 (#40, 2026-11-30)**: 사용자가 `pitwall init`을 손으로 치지 않아도 되게 서버가 같은 일을 API로 한다(`GET /api/hooks/status`·`GET /api/hooks/preview`·`POST /api/hooks/install`·`POST /api/hooks/uninstall`, 6.1). CLI `pitwall init`은 그대로 둔다.
  - 병합·백업·임시 파일 후 바꿔 넣기·`--uninstall` 식별 규칙은 `pitwall-cli/src/init.rs` **한 곳**의 함수를 CLI와 API가 같이 쓴다(`init::status`, `init::preview`, `init::apply`). 규칙은 위와 같다. 확인(y/N)은 CLI에서는 터미널, 앱에서는 미리 보기 대화상자의 [추가] 버튼이다.
  - 대상 파일은 서버의 `AppState.claude_settings`(기본 `~/.claude/settings.json`), 명령에 넣는 실행 파일은 `AppState.hook_exe`(기본 지금 서버 실행 파일 `current_exe`, 정규화). 둘 다 주입할 수 있고, 테스트 빌드의 기본값은 없음(None → 503)이라 테스트가 실제 사용자 설정을 건드릴 수 없다.
  - 상태: `installed` = 등록할 8개 이벤트 모두에 지금 실행 파일 경로의 pitwall 명령이 있다. `missing` = pitwall 명령이 하나도 없다(파일이 없어도). `outdated` = pitwall 명령은 있지만 일부 이벤트가 빠졌거나 실행 파일 경로가 지금 서버와 다르다(예: 앱을 옮겨 설치함). 비교는 `hook_command`로 만든 문자열 그대로.
  - 파일이 JSON으로 읽히지 않거나 모양이 다르면 쓰지 않고 422 `{ error }`(CLI와 같은 문구).
  - 다른 `/api/*`처럼 토큰·Origin·Host 검사 범위 안이다. 요청 본문은 받지 않는다(경로·명령은 서버가 정한다). 파일 I/O는 `spawn_blocking`.
- **hook 실행 파일 (2026-12-01)**: hook 명령은 서버 exe가 아니라 pitwall 홈의 사본 `bin/pitwall-hook.exe`(Windows 밖은 `pitwall-hook`)를 실행한다. Claude Code는 이벤트마다 hook을 실행하고, Windows는 실행 중인 exe를 덮어쓰지 못하게 하므로, hook이 서버 exe를 직접 가리키면 `cargo build`·앱 업데이트가 "Access is denied"로 부딪혔다.
  - 서버가 켜질 때(그리고 `pitwall init`이) 자기 exe와 내용이 다르면 사본을 바꾼다: 새 사본을 `.new`로 쓰고, 지금 사본은 이름을 `.old`로 바꿔 치운 뒤(실행 중이어도 Windows가 허용) 새 사본을 놓는다. 같으면 쓰지 않는다. 남은 `.new`/`.old`는 다음 시작 때 지운다. 사본을 못 만들면 예전처럼 서버 exe 경로를 쓴다.
  - 전역 설치(`AppState.hook_exe`, `pitwall init`)와 세션 hook(4.5) 모두 이 사본 경로를 쓴다. 그래서 예전 경로로 연결한 사용자는 상태가 `outdated`로 바뀌고, 앱의 연결 카드로 한 번 다시 연결한다(전역 설정은 사용자 확인 없이 바꾸지 않는다).
  - `--uninstall`·`is_pitwall_command` 식별 규칙에 `pitwall-hook`/`pitwall-hook.exe` 이름을 더한다.

### 4.2 `pitwall hook <event>` 서브커맨드
curl 대신 자체 서브커맨드를 쓴다. Windows와 macOS에서 똑같이 동작하고, 토큰 처리와 실패 처리를 한 곳에서 할 수 있다.

- stdin으로 받은 hook JSON을 그대로 `POST http://127.0.0.1:<port>/hooks/<event>`로 보낸다.
- 포트와 토큰은 `~/.pitwall/runtime.json`에서 읽는다 (서버가 시작할 때 쓴다). `PITWALL_HOME` 환경 변수로 `~/.pitwall` 위치를 바꿀 수 있다 (테스트용).
- **서버가 꺼져 있거나 응답이 없으면 아무것도 출력하지 않고 exit 0.** Claude Code 작업을 절대 막지 않는다.
  - 인자가 틀려도 같다 (2026-12-04): `pitwall hook …`·`pitwall statusline …`의 인자 읽기가 실패하면 clap 오류(exit 2) 대신 아무것도 출력하지 않고 exit 0. Claude Code는 hook의 exit 2를 "막기"로 읽어 `PreToolUse`·`UserPromptSubmit`을 멈춘다. 사본 `pitwall-hook.exe`(4.1)도 같은 실행 파일이라 같다. 다른 명령은 clap 오류 그대로.
- 일반 이벤트는 짧은 타임아웃(1초)으로 보내고 응답을 기다리지 않는다.
- **남은 `runtime.json` (2026-12-04)**: 보내기 전에 파일의 `pid` 프로세스가 살아 있는지 본다(Windows `OpenProcess` + 종료 코드, `procs::is_alive`). 확실히 끝났으면 접속하지 않고 끝낸다. 권한이 없는 등 모르면 살아 있다고 보고 보낸다(Windows 밖은 늘 보낸다). 접속 타임아웃은 250 ms(`runtime::EVENT_CONNECT_TIMEOUT`)로 따로 둔다: Windows는 닫힌 루프백 포트 접속이 거부를 다시 시도해 약 2초 걸리므로, pid가 재사용돼 살아 있어 보여도 전송 타임아웃(1초)을 다 쓰지 않게 한다. `pitwall statusline`(4.5)도 같다. 앱이 서버를 강제 종료하면 파일이 남는데(7.2), 이게 없으면 이벤트마다 hook이 1초씩 걸렸다.
- `PermissionRequest`만 응답을 기다린다 (4.4).
- 본문은 4 MiB까지 보낸다. 넘으면 보내지 않는다. 서버 `/hooks/<event>`도 같은 상수로 한도를 둔다 (어긋나면 큰 권한 요청이 413으로 조용히 사라진다).
- **프록시를 쓰지 않는다 (2026-12-04)**: `127.0.0.1`의 서버에 붙는 HTTP 클라이언트(`pitwall hook`, `pitwall statusline`, CLI 명령(4.7), 시작 때 health 확인)는 `HTTP_PROXY`/`HTTPS_PROXY`/`ALL_PROXY`를 따르지 않는다(`runtime::loopback_config`). ureq 기본 설정은 이 환경 변수를 읽고 루프백도 예외로 두지 않아, 그대로 두면 hook 본문(프롬프트·도구 입력), 토큰, 권한 결정이 프록시를 거쳐 나간다. 연결된 계정(7.3)의 외부 접속은 지금처럼 프록시 환경 변수를 따른다.

### 4.3 이벤트별 처리

| hook | 사용하는 필드 | 처리 |
|---|---|---|
| `SessionStart` | `session_id`, `cwd`, `source`(`startup`/`resume`/`clear`/`compact`/`fork`), `model`(없을 수 있음) | 세션 등록. `cwd`로 프로젝트와 workspace 매칭. 상태 `starting` |
| `UserPromptSubmit` | `session_id`, `prompt` | 상태 `working`, 마지막 지시 저장. 앞 300자까지만 남긴다(넘으면 끝에 `…`, 13장 결정 기록) |
| `PreToolUse` | `session_id`, `tool_name`, `tool_input` | 상태 `working`, "현재 작업" 표시 (예: `Bash: ./gradlew test`). 서버에서 디바운스 |
| `PostToolUse` | `session_id`, `tool_name` | "현재 작업" 표시를 지운다 (도구 실행이 끝났다는 뜻). 별도 활동 로그는 M1에 두지 않는다 (13장 결정 기록) |
| `Notification` | `session_id`, `message`, `title`(선택), `notification_type` | `notification_type`으로 판별 (2.1). 알림 발송 |
| `PermissionRequest` | `session_id`, `tool_name`, `tool_input` | `needs_permission`, 대기 요청 생성 (4.4) |
| `Stop` | `session_id`, `last_assistant_message`, `background_tasks` | 상태 `idle`. 단 `background_tasks`가 비어 있지 않으면(백그라운드 셸·하위 에이전트·모니터 등이 아직 돌고 있어 Claude가 끝나면 스스로 다시 일한다) `working`으로 두고 "현재 작업"을 `background: N task(s)`로 둔다. 배열 항목의 내용(`status` 값 등)은 문서에 정해져 있지 않으므로 개수만 쓴다. 필드가 없으면(옛 Claude Code) 비어 있는 것으로 본다. 다시 일하기 시작하면 hook(`UserPromptSubmit` 등)이 와서 그대로 `working`이다 |
| `SessionEnd` | `session_id`, `reason`(`clear`/`resume`/`logout`/`prompt_input_exit`/`other`) | 상태 `ended`. SessionEnd hook 전체 예산이 1.5초이므로 전송 타임아웃 1초를 넘기지 않는다 |

- `cwd` 매칭 규칙: 등록된 프로젝트 경로 또는 그 프로젝트의 worktree 경로(`git worktree list --porcelain`으로 구함) 아래면 그 프로젝트 소속이다. 어디에도 안 맞으면 "미분류" 프로젝트로 보여 주고, UI에서 등록을 제안한다.
  - worktree 목록은 캐시해 두고, 어디에도 안 맞는 `cwd`가 오면(새로 만든 worktree일 수 있다) 다시 읽는다. hook은 어느 프로젝트인지 모르므로 모든 프로젝트를, pitwall이 세션을 띄울 때(`POST /api/sessions`)는 그 프로젝트 하나만 다시 읽는다. git은 보드 잠금 밖에서 부른다.
- 경로 비교는 정규화(대소문자, 구분자, 심볼릭 링크) 후 한다. Windows에서 특히 주의한다.
- 모든 hook 입력에는 공통 필드 `session_id`, `transcript_path`, `cwd`, `hook_event_name`, `permission_mode`가 온다. `transcript_path`는 읽지 않는다 (1.3).

### 4.4 권한 승인 흐름 (핵심 기능)

observed 세션과 owned 세션 모두 같은 방식으로 처리한다.

```
Claude Code ─▶ pitwall hook PermissionRequest ─▶ POST /hooks/PermissionRequest
                                                   │ 대기 요청 생성, UI로 이벤트
                                                   │ 사용자 응답 또는 타임아웃까지 대기
사용자 ─▶ UI [허용] / [거부] ─▶ POST /api/sessions/:id/permission
                                                   │
          hook이 결정을 stdout으로 출력 ◀────────────┘
```

- 서버는 요청마다 `tokio::sync::oneshot`을 만들고, UI 응답이 오면 결정을 보낸다.
- hook 출력 형식 (2026-11-10 공식 문서 확인. 입력에는 `tool_name`, `tool_input`, `permission_suggestions`가 온다. M3 시작 시 실제 동작으로 한 번 더 확인):
  ```json
  {"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}
  ```
  거부: `"behavior":"deny"`, `"message"`(Claude에게 전할 사유). `interrupt`, `updatedInput`, `updatedPermissions`는 쓰지 않는다.
- 공식 문서: 결정 없이 exit 0 하면 원래 권한 흐름대로 진행된다. 침묵은 승인이 아니다.
- **타임아웃 동작**: 정해진 시간(기본 50초. Claude Code hook 타임아웃보다 짧게) 안에 응답이 없으면 **아무 결정도 출력하지 않고 exit 0** 한다. 그러면 Claude Code가 원래대로 터미널에서 사용자에게 묻는다. pitwall이 대신 허용하는 일은 절대 없다.
- 터미널에서 먼저 답한 경우: 대기 요청이 남아 있을 수 있으므로, 같은 세션에서 `PostToolUse`나 `UserPromptSubmit`, `Stop`이 오면 그 세션의 대기 요청을 정리한다.
- 구현 세부 (M3, 13장 결정 기록):
  - 대기 요청의 기준은 세션의 `pending` 하나다. 상태 머신이 `pending`에서 권한 요청을 빼면(터미널 응답, 중지, 종료, 같은 세션의 새 권한 요청) 그 요청의 oneshot도 함께 정리되고, 기다리던 hook은 결정 없이 끝난다.
  - 서버 대기 시간은 `pitwall_core::permission::WAIT_TIMEOUT`(50초). 결정이 오면 `POST /hooks/PermissionRequest`가 200 + 위 출력 JSON을, 결정이 없으면(타임아웃, 정리됨) 204 빈 본문을 돌려준다. `pitwall hook`은 200이고 본문이 올바른 결정 JSON일 때만 stdout에 쓴다. 본문을 그대로 넘기지 않고 서버가 만드는 필드(`hookEventName`, `decision.behavior`, 거부의 `decision.message`)만으로 다시 만든다(2026-12-04). 서버를 흉내 낸 응답이 `updatedPermissions`·`updatedInput` 같은 필드를 더해도 Claude Code에 닿지 않는다.
  - `pitwall hook PermissionRequest`의 HTTP 타임아웃은 서버 대기 시간 + 5초(55초). 서버의 204나 마지막 순간의 결정이 도착할 여유를 둔다. 어느 쪽이 먼저 끝나도 결과는 "출력 없음"이다. Claude Code command hook 기본 타임아웃(600초, 2026-11-14 공식 문서 확인)보다 짧다.
  - 타임아웃이나 hook 연결 끊김: 세션은 `needs_permission` 그대로 두고(실제로 터미널에서 묻고 있다) `request_id`만 비운다. UI는 "터미널에서 답하세요"로 보여 준다.
  - 보드가 없을 때 (2026-12-04, 13장): `/ws` 클라이언트가 하나도 없으면(앱을 닫고 서버만 둠, `pitwall serve`만 실행) 답할 사람이 없으므로 기다리지 않고 바로 204를 준다. 세션은 위 타임아웃과 같은 모양(`needs_permission`, `request_id` 없음)으로 반영한다. 기다리는 중에 마지막 `/ws` 연결이 끊기면 대기 중인 요청을 모두 만료시킨다(`request.resolved` `timed_out`, hook은 204). 어느 쪽도 결정을 만들지 않는다. 앱이 다시 붙은 뒤에 오는 요청부터 다시 보드에서 답할 수 있다.
  - 거부할 때 `message`가 없으면 기본 사유("Denied by the user in pitwall.")를 넣는다. 공식 문서가 `message`의 필수 여부를 밝히지 않아 항상 보낸다.
  - 이미 정리됐거나 없는 요청에 대한 응답은 404. 결정은 한 번만 전달된다.
- "항상 허용" 같은 규칙 저장 기능은 MVP에서 하지 않는다. 그건 Claude Code의 permissions 설정이 할 일이다.

### 4.5 owned 세션 (PTY)
- spawn: `portable-pty`로 `claude`를 실행한다. `cwd`는 workspace 경로.
- 첫 지시가 있으면 `claude "<prompt>"` 형태로 실행 인자에 넣어 바로 넘긴다 (12장, 13장 결정 기록). PTY 준비 타이밍에 의존하지 않는다. 첫 지시 바로 앞에는 `--`를 넣는다(`claude [--settings <파일>] -- "<prompt>"`). `-`로 시작하는 첫 지시(`--dangerously-skip-permissions`, `-p …`)가 claude 옵션으로 읽히지 않게 한다. `--`는 늘 맨 마지막 인자 앞이고, 그 뒤에 다른 옵션을 붙이지 않는다 (13장 2026-12-04).
- 출력은 바이트 스트림 그대로 WebSocket으로 보내고, 클라이언트(앱의 터미널 위젯)가 그린다. 서버는 출력을 해석하지 않는다.
- 서버는 세션마다 최근 출력 일부(예: 256KB 링버퍼)를 보관해서, 클라이언트를 새로 열어도 화면을 복원한다.
- 터미널 모드 복원 (2026-12-02): 대체 화면·마우스 보고·붙여넣기 같은 모드는 프로그램이 시작할 때 한 번만 켠다(`CSI ? Pn h`). 출력이 길어져 그 시퀀스가 링버퍼 밖으로 밀려나면, 다시 붙은 터미널은 일반 화면·마우스 꺼짐으로 시작해 휠이 Claude Code로 가지 않고 위 내용을 볼 수 없다. 그래서 서버는 링버퍼에서 밀려나는 바이트의 DEC 사설 모드 설정/해제(`CSI ? … h`/`l`, `ESC c`는 모두 지움)만 훑어 "링버퍼 맨 앞 시점의 모드"를 기억하고, attach할 때 그 모드를 되살리는 시퀀스를 링버퍼 앞에 붙여 보낸다(대체 화면 모드를 먼저, 나머지는 번호 순). 동기화 출력(`2026`)은 되살리지 않는다. 화면 내용·색·그 밖의 출력은 여전히 해석하지 않는다. `pitwall tail`도 같은 attach를 쓰므로 맨 앞에 이 시퀀스가 붙을 수 있다(원래 제어 문자를 그대로 쓰는 명령이다).
- 크기 기록 (2026-12-02): Windows ConPTY는 터미널 크기가 바뀔 때마다 그 크기로 화면 전체를 맨 위(`CSI H`)부터 다시 그려 보낸다. 실시간으로 보는 터미널은 크기가 같이 바뀌어 제자리에 덮이지만, 다시 붙는 새 터미널(세션 전환 뒤 5초가 지남, 앱 재시작, 재연결)이 링버퍼를 지금 크기 하나로 그리면 예전 크기로 그린 화면이 스크롤백에 사본으로 쌓인다(로고·대화가 여러 번 보임). 그래서 링버퍼는 크기가 바뀐 절대 바이트 위치와 크기(spawn 때 크기 + `resize`)를 기억하고, 밀려난 구간의 것은 맨 앞 시점의 크기 하나만 남긴다(`pty::RingBuffer::mark_size`, `SizeMark`). attach·`reset`은 `data`와 함께 `sizes: [{ offset, cols, rows }]`(첫 것은 `offset` 0)를 보낸다. `offset`은 모드 복원 시퀀스를 붙인 뒤의 `data` 기준이다. 클라이언트는 다시 그릴 때만 각 구간을 그 크기로 그린 뒤 자기 크기로 돌아가고, 그동안의 크기 변경은 서버에 보내지 않는다. 실시간 출력에는 `sizes`가 없다. 앱이 연결 안에서 보관한 출력(5초 안에 화면을 다시 열 때)도 같은 방식으로 자기가 보낸 `resize` 지점을 표시해 둔다(9장 M5.2 PtyHub).
- 터미널 크기 변경(resize)을 지원한다.
- 입력은 PTY마다 하나인 쓰기 스레드가 큐(256조각)로 받아 순서대로 쓴다. 보내는 쪽(WebSocket)은 쓰기를 기다리지 않는다. 프로세스가 입력을 읽지 않아 큐가 차면 그 입력은 버린다(디버그 로그). 쓰기와 resize·중지는 잠금을 나눠, 막힌 쓰기가 중지 버튼·resize·종료 처리·WebSocket 연결을 붙잡지 않는다.
- owned 세션도 hook을 통해 상태를 받는다. 즉 상태 판단 경로는 하나뿐이다. PTY는 입출력 전달만 한다.
- 렌더러: Claude Code는 기본 렌더러로 띄운다. pitwall은 `CLAUDE_CODE_NO_FLICKER` 같은 렌더러 변수를 넣지 않는다. 사용자가 fullscreen을 원하면 자기 설정이나 pitwall을 띄운 환경 변수로 켜고, 그 값은 그대로 물려준다 (13장 결정 기록, 2026-12-02).
- 부모 Claude 세션 표시 빼기: pitwall 서버·앱이 Claude Code 세션 안(Bash 도구 등)에서 켜졌으면 Claude Code가 자식 프로세스에 넣는 값이 남아 있다. spawn할 때 공식 문서(code.claude.com/docs/en/env-vars)가 "Claude Code가 자식 프로세스에 넣는다"고 적은 7개 `CLAUDECODE`, `CLAUDE_CODE_CHILD_SESSION`, `CLAUDE_CODE_SESSION_ID`, `CLAUDE_PID`, `CLAUDE_EFFORT`, `CLAUDE_CODE_MESSAGING_SOCKET`, `CLAUDE_CODE_MESSAGING_TOKEN`을 뺀다(`pty::PARENT_SESSION_ENV`). 그대로 넘기면 띄운 claude가 자기를 중첩 세션으로 보고 대화 기록을 저장하지 않아(docs/en/errors "Transcript saving is off — inherited CLAUDE_CODE_CHILD_SESSION marker") [이어서 하기]·`--resume`이 안 된다. 사용자가 정하는 변수(`CLAUDE_CODE_PLUGIN_DIRS` 등)와 문서에 없는 변수는 건드리지 않는다.
- owned 세션과 hook 이벤트 연결: spawn할 때 환경 변수 `PITWALL_SESSION_TAG=<uuid>`를 넣고, `pitwall hook`이 이 값을 함께 보낸다. 서버는 첫 hook에서 `session_id`와 tag를 묶는다.
  - 전달: `pitwall hook`은 hook JSON 본문을 건드리지 않고 HTTP 헤더 `X-Pitwall-Session-Tag: <uuid>`로 보낸다. 서버는 uuid로 읽히지 않거나 모르는 tag는 무시한다 (observed로 처리).
  - 묶기 전 id: spawn 직후에는 Claude `session_id`를 아직 모르므로 세션 id를 tag 문자열로 둔다. 첫 hook에서 id를 `session_id`로 바꾸고 `session.removed`(옛 id)와 `session.upserted`(새 id)를 보낸다. 클라이언트는 `origin.tag`로 같은 세션임을 안다.
  - 다시 묶기: 묶인 세션이 끝난 상태(`/clear` 뒤의 `SessionEnd` 등)에서 같은 tag로 새 `session_id`가 오면 그 id로 다시 묶는다. 묶인 세션이 살아 있는데 다른 `session_id`가 같은 tag로 오면(세션 안에서 띄운 하위 claude가 env를 물려받은 경우) 그 hook은 observed로 처리한다.
  - `/clear` 순서 뒤바뀜: `/clear`의 새 `SessionStart`(`source`가 `clear`)는 hook마다 따로 보내므로 앞 세션의 `SessionEnd`보다 먼저 도착할 수 있다. 그래서 `source`가 `clear`인 `SessionStart`는 묶인 세션이 살아 있어도 그 id로 다시 묶는다. 옮긴 뒤 같은 tag로 오는 옛 `session_id`의 hook(늦게 온 `SessionEnd` 등)은 버린다(서버가 켜져 있는 동안 최근 64개 기억). 결과는 순서대로 왔을 때와 같다. 옛 id의 `SessionStart`(`/resume`으로 돌아온 경우)는 버리지 않고 위 규칙대로 다시 묶는다.
  - 대화 고르기로 연 세션 (M6.3 "이전 대화 열기", 2026-12-04): `claude --resume`(id 없이)은 고르기 화면 전에 새 id로 `startup`을 보내는지 공식 문서에 없다[확인 필요]. 그래서 두 순서 모두 같은 결과가 나오게 한다: `source`가 `resume`인 `SessionStart`는 같은 tag의 묶인 세션이 **아직 지시를 받지 않았으면**(`last_prompt` 없음) 살아 있어도 그 id로 다시 묶는다. 하위 claude(물려받은 tag)는 지시를 받은 뒤에야 생기므로 이 규칙에 걸리지 않는다. 고른 id가 보드에 **끝난** 세션으로 있으면(바깥에서 쓰다 끝난 observed 등) 그 세션을 보드에서 먼저 빼고(`session.removed`, owned면 tag도 [지우기]처럼 은퇴) 묶는다. 뺀 세션이 owned였으면 그 마지막 화면 PTY는 서버가 꺼질 때까지 남는다(알려진 한계). 살아 있는 세션이면 건드리지 않는다(같은 대화를 두 곳에서 연 경우, 6.1 "세션 복원 API 세부"의 알려진 한계와 같다).
  - 지운 owned 세션의 tag (#72): 보드에서 지운(dismiss) owned 세션의 tag는 서버가 켜져 있는 동안 기억한다(최근 64개). 그 tag를 단 hook이 오면 세션을 새로 만들지 않고 버린다. 중지 직후 앱이 바로 지운 뒤에도 늦게 도착한 `Stop`/`SessionEnd`(또는 살아남은 프로세스의 hook)가 observed 세션으로 다시 생겨 "pitwall 밖에서 시작한 세션" 탭이 뜨던 문제를 막는다. tag 없는 hook과 기억하지 않은 tag(서버 재시작 뒤 등)는 지금처럼 observed로 처리한다.
  - `pty.*` 메시지의 `session_id`는 현재 id와 tag 문자열 둘 다 받는다 (id가 바뀌는 사이의 경합 방지). `pty.output`은 보낼 때의 현재 id를 쓴다.
- **세션 hook (2026-12-01)**: owned 세션은 사용자 `settings.json`에 pitwall hook이 없어도(연결하기 전이어도) 상태가 보여야 한다. 서버가 켜질 때 pitwall 홈(`runtime.json`과 같은 폴더)에 `session-hooks.json`(`{"hooks": {<HookKind::ALL 각각>: [{"hooks":[{"type":"command","command":"\"<지금 서버 exe>\" hook <이벤트> --session"}]}]}}`)을 쓰고, owned 세션을 `claude --settings <그 파일> [첫 지시]`로 띄운다. 전역 `settings.json`은 건드리지 않는다.
  - Claude Code는 `--settings`의 hook과 사용자·프로젝트 설정의 hook을 **둘 다** 실행한다(2026-12-01 이 PC에서 `claude -p --settings`로 확인: `--settings`의 SessionStart/UserPromptSubmit/Stop hook이 돌았고, 전역 pitwall hook도 같은 세션을 보냈다. 공식 문서 hooks "Hook entries merge across settings levels"). 그래서 전역 pitwall hook이 있으면 owned 세션 이벤트가 두 번 온다.
  - 중복 막기: `--session`으로 실행된 `pitwall hook`은 `X-Pitwall-Hook-Source: session` 헤더를 붙인다. 서버는 세션 hook을 켰을 때, **owned tag가 있는데 이 헤더가 없는** hook(전역 hook에서 온 것)을 아무것도 하지 않고 204로 끝낸다. `PermissionRequest`도 204(결정 없음)라 세션 hook 쪽 대기만 남는다. 전역 hook이 예전 exe를 가리켜도 같다. tag가 없는 hook(바깥 세션)은 지금처럼 처리한다.
  - 전역 hook 일찍 끝내기 (2026-12-04): 세션 hook으로 띄울 때(`--settings`를 붙일 때와 정확히 같은 조건) spawn 환경에 `PITWALL_SESSION_HOOKS=1`(`pty::SESSION_HOOKS_ENV`)도 넣는다. `--session` 없이(전역 hook으로) 실행된 `pitwall hook`은 이 값이 `1`이고 tag가 있으면 stdin만 읽고 `runtime.json` 읽기·접속 없이 exit 0으로 끝낸다(출력 없음). 서버가 어차피 204로 버릴 이벤트라 결과는 같고, 이벤트마다 전역 hook의 접속·업로드·파싱을 아낀다. 위의 서버 쪽 버리기는 그대로 둔다(이 변수를 모르는 예전 hook exe, 업데이트 전에 띄운 세션). 세션 hook 없이 띄울 때는 서버 환경에서 물려받은 값도 지운다(지우지 않으면 pitwall을 owned 세션 안에서 켰을 때 전역 hook이 꺼진다). 하위 claude는 tag와 함께 이 값도 물려받아 전역 hook이 바로 끝난다(아래 "같이 바뀌는 점"과 결과가 같다).
  - 같이 바뀌는 점: owned 세션 안에서 띄운 하위 claude(env로 tag를 물려받음)는 `--settings`가 없어 전역 hook으로만 보내므로, 세션 hook을 켜면 보드에 observed로 따로 뜨지 않는다(위 "다시 묶기"의 observed 처리 대신 버려진다).
  - 파일을 못 쓰거나 exe 경로를 모르면(테스트 빌드 포함) 세션 hook을 끄고 예전처럼 전역 hook에만 기댄다. Windows 배치 파일(`claude.cmd`)로 띄울 때 파일 경로에 cmd 특수 문자가 있으면 마찬가지로 끈다(4.5 첫 지시 규칙과 같은 이유).
- **세션 컨텍스트 (2026-12-02)**: owned 세션의 컨텍스트 창 사용률(%)을 카드·탭·사이드바에 보인다. hook 입력에는 이 값이 없고, 대화 기록 `.jsonl`은 읽지 않는다(CLAUDE.md). 공식 경로인 statusLine 입력 JSON의 `context_window.used_percentage`(code.claude.com/docs/en/statusline)를 쓴다.
  - 넣는 곳: 세션 hook과 같은 `session-hooks.json`에 `"statusLine": {"type":"command","command":"\"<hook exe>\" statusline","padding":0}`을 더한다. `--settings`는 사용자·프로젝트 설정보다 우선하므로(code.claude.com/docs/en/settings) owned 세션에서는 이 명령이 실행된다. 사용자 `settings.json`은 건드리지 않는다. pitwall 밖에서 띄운 세션에는 들어가지 않아 사용률이 없다(`null`).
  - `pitwall statusline`: stdin(최대 1 MB)에서 `session_id`와 `context_window.used_percentage`(없거나 `null`이면 `null`)만 꺼내 `POST /statusline { session_id, used_percentage }`(hook과 같은 토큰, owned tag 헤더)로 보낸다. 타임아웃 300 ms(접속 250 ms), 실패는 무시한다. `runtime.json`의 서버 프로세스가 끝났으면 보내지 않는다(4.2 "남은 `runtime.json`"). 보고는 아래 "원래 상태 줄 이어 실행"과 함께(따로 스레드에서) 돌리고, 사용자 출력은 나오는 대로 쓴 뒤 끝내기 전에 보고를 기다린다. 상태 줄이 늦어지는 시간은 둘의 합이 아니라 큰 쪽이다(2026-12-04). 대화 내용·경로는 보내지 않는다.
  - **원래 상태 줄 이어 실행**: 사용자가 쓰던 statusLine이 있으면 그것을 같은 stdin으로 실행하고 stdout을 그대로 내보낸다(예: Orca의 상태 줄이 계속 값을 받는다). 찾는 순서는 Claude Code 우선순위대로 `<project_dir>/.claude/settings.local.json` → `<project_dir>/.claude/settings.json` → 사용자 설정(`CLAUDE_CONFIG_DIR` 또는 `~/.claude/settings.json`). `project_dir`은 입력의 `workspace.project_dir`(없으면 `cwd`). `type`이 `command`가 아니거나 pitwall 자신의 `statusline` 명령이면 건너뛴다(재귀 방지). 셸은 Claude Code와 같게: Windows는 Git Bash(`CLAUDE_CODE_GIT_BASH_PATH` → PATH의 `bash.exe` 중 WSL(`System32`·`WindowsApps`)이 아닌 것 → PATH의 `git.exe`가 든 Git 설치 폴더의 `bin\bash.exe`. Git 기본 설치는 PATH에 `Git\cmd`만 넣는다, 2026-12-03 결정 기록), 없으면 `powershell -NoProfile -Command`; 그 밖은 `sh -c`. 5초가 넘으면 끊고 아무것도 내보내지 않는다. 없으면 아무것도 출력하지 않는다(상태 줄이 비어 있는 것은 전과 같다).
  - 서버: `Session.context_percent`(0~100 정수, 반올림·자름, 모르면 `null`). owned 세션만 받고, session_id로 못 찾으면 tag로 찾는다. 값이 바뀔 때만 `session.upserted`, `updated_at`은 건드리지 않는다(목록 순서가 흔들리지 않게). 상태 전환이 아니다.
  - 앱: 카드, 크게 보기 탭, 오른쪽 worktree 패널 세션 줄, 크게 보기 아래 정보 줄에 (사이드바 세션 줄은 2026-12-02에 뺐다, 결정 기록) **막대 게이지 + `NN%`**를 늘 보인다(마우스를 올리지 않아도 얼마나 찼는지 보이게, 2026-12-02 사용자 요청. 툴팁 "컨텍스트 NN% 사용"은 설명). 막대와 글자는 70% 미만 `accent`/`fg2`, 70% 이상 `hot`(주황), 90% 이상 `bad`(빨강). `null`이면 그리지 않는다. 끄기는 기존 [세션 중지](확인창)를 쓴다.
- Windows ConPTY 시작 질의: ConPTY는 시작할 때 커서 위치 질의(`ESC[6n`)를 보내고 답이 올 때까지 프로세스를 멈춘다. 브라우저가 붙지 않아도 claude가 시작되도록, 첫 출력이 이 질의로 시작하면 서버가 떼어 내고 `ESC[1;1R`로 답한다. 이것 말고는 출력을 해석하지 않는다.
- 프로세스 종료: exit code 0이면 `ended`, 아니면 `failed`. 중지 API는 먼저 `stopped`로 바꾼 뒤 프로세스를 죽인다. Windows에서 직접 자식(`claude.cmd`면 `cmd.exe`)만 죽여도, 프로세스가 끝나면 ConPTY를 닫으므로 같은 콘솔에 붙은 손자 프로세스(`node`)도 함께 끝난다. 테스트 `kill_takes_down_the_whole_tree`가 이를 지킨다(#72). 종료 후에도 링버퍼는 남겨 마지막 화면을 볼 수 있다. 끝난 PTY는 최근 16개까지만 남기고, 보드에서 세션을 지우면 그 PTY도 지운다(M6.7).
- 실행 파일: `PATH`에서 `claude`를 찾는다 (Windows는 `PATHEXT`). Windows에서 찾은 파일이 `.cmd`/`.bat`(npm 설치)이면 인자가 `cmd.exe` 규칙으로 다시 해석되므로, 첫 지시에 `cmd.exe` 특수 문자(`" % ^ & | < > ! ( )`, 줄바꿈)가 있으면 실행하지 않고 오류를 낸다.

### 4.6 새 세션 만들기
입력: 프로젝트, 작업 위치, 브랜치 이름(선택), 기준(선택), 첫 지시(선택)

| 작업 위치 | 동작 |
|---|---|
| 새 worktree | `git -C <project> worktree add -b <branch> -- <dir> [<base>]`. `<dir>` 기본값은 `<project>-<branch 마지막 조각>`. 이미 있으면 오류 |
| 기존 worktree | 선택한 worktree 경로에서 실행 |
| 메인 폴더 | 프로젝트 루트에서 실행. UI에 "다른 세션과 파일 충돌 주의" 경고 |

- 브랜치 이름 검증: 공백이 들어가면 안 되며, `git check-ref-format --branch`를 통과해야 한다.
- **브랜치 이름 자동 (2026-12-03)**: 새 worktree에서 `branch`가 없거나 공백뿐이면 서버가 서킷 이름 목록(`pitwall-core/src/names.rs`, 소문자 영문 한 단어)에서 하나를 무작위로 고른다. 쓰이는 이름은 뺀다: 그 이름의 로컬 브랜치가 있음, `<project>-<이름>` 폴더가 있음. 목록을 다 쓰면 `<이름>-2`, `-3`…(가장 작은 숫자부터). 이름 고르기와 `git worktree add`는 서버 안에서 한 번에 하나씩 한다(동시에 눌러도 같은 이름을 고르지 않게). 그래도 git이 실패하면 그대로 422(다시 고르지 않는다). 지운 이름을 기록해 두지 않으므로 정리된 worktree의 이름은 다시 나올 수 있다.
- **기준 (2026-12-03, Orca와 같다)**: 새 worktree는 `base`에서 갈라진다. `base`가 없으면 기본 기준: `refs/remotes/origin/HEAD`가 가리키는 브랜치 → `origin/main` → `origin/master` → `main` → `master` 중 처음 있는 것, 모두 없으면 메인 폴더 HEAD. `fetch`는 하지 않는다(마지막으로 받아 둔 원격 상태). `base`를 주면 `-`로 시작하지 않고 `git rev-parse --verify --quiet <base>^{commit}`이 성공해야 한다(아니면 400 `invalid base`).
- worktree 생성이 실패하면 세션을 만들지 않고 git 오류 메시지를 그대로 보여 준다.
- 기존 worktree는 그 프로젝트의 `git worktree list` 결과에 있는 경로만 받는다 (임의 폴더 실행 방지). 새 worktree 폴더 위치는 기본값만 쓴다.
- 첫 지시는 `-`로 시작해도 그대로 받는다. 서버가 `--` 뒤에 넘겨 지시 글로만 쓰인다 (4.5).
- API 응답: 성공 201 + 세션. 입력 오류(브랜치, 위치, worktree 경로, 첫 지시) 400, 없는 프로젝트 404, git 실패 422 (`error`에 git stderr 그대로), 실행 실패 500.

### 4.7 pitwall CLI (M6.4)

에이전트나 스크립트가 실행 중인 pitwall 서버를 통해 owned 세션(작업자)을 띄우고 기다리고 읽는 명령. 서버의 클라이언트일 뿐이고 서버 API는 바꾸지 않는다 (기존 REST 6.1, WebSocket 6.2만 쓴다). 코드는 `crates/pitwall-cli/src/client/`에 둔다.

**연결과 보안**
- `runtime.json`(`pitwall_core::paths::pitwall_home()`, `PITWALL_HOME` 존중)의 `port`·`token`을 읽어 `http://127.0.0.1:<port>`, `ws://127.0.0.1:<port>/ws`에 붙는다. 다른 호스트는 쓰지 않는다. 앱(7.1)과 같은 "Origin 없는 비브라우저 클라이언트"로, REST와 `/ws` 모두 `Authorization: Bearer <token>` 헤더를 쓴다.
- 토큰은 메모리에만 두고 stdout·stderr·오류 메시지에 절대 내지 않는다. 서버 응답 본문의 `error`만 보여 준다.
- `runtime.json`을 지우거나 고치지 않는다(서버 소유, 5장).
- REST 요청 하나의 시간 제한은 10초(spawn은 git worktree 생성이 있어 60초). 접속 시간 제한은 3초.

**명령** (`<id>`는 세션 id 또는 owned 세션의 tag. 둘 다 `GET /api/sessions`에서 `id`나 `origin.tag`가 같은 세션으로 찾는다. 첫 hook 전후로 id가 바뀌어도(4.5) spawn이 준 tag로 계속 가리킬 수 있다)

| 명령 | 동작 |
|---|---|
| `pitwall sessions [--project <p>] [--json]` | 세션 목록. `--project`는 아래 프로젝트 찾기 규칙, `GET /api/sessions?project=<id>` |
| `pitwall spawn --project <p> (--worktree <branch> \| --main \| --existing <path>) [--prompt <text>] [--wait-start] [--timeout <dur>] [--json]` | owned 세션 생성(`POST /api/sessions`, 4.6). 위치 셋 중 정확히 하나가 필요하다(기본값 없음: 스크립트가 메인 폴더에서 실수로 돌지 않게). 출력은 세션 id(첫 hook 전이라 tag와 같다). `--wait-start`면 첫 hook이 와서 id가 Claude `session_id`로 바뀔 때까지 기다리고 그 id를 낸다(기본 시간 제한 60초) |
| `pitwall wait <id> --until waiting\|idle\|done\|any [--timeout <dur>] [--json]` | WebSocket 이벤트로 상태를 기다린다. 이미 조건이면 바로 끝난다. 출력은 `<현재 id> <상태>` 한 줄 |
| `pitwall send <id> <text> [--enter] [--force]` | owned 세션 PTY에 입력(`pty.input`). `--enter`면 글자를 보낸 뒤 Enter(`\r`)를 따로 보낸다 |
| `pitwall stop <id>` | owned 세션 중지(`POST /api/sessions/:id/stop`). 확인 질문 없음 |
| `pitwall tail <id> [--follow] [--bytes N]` | `pty.attach`로 링버퍼(최근 출력)를 stdout에 그대로(raw, 제어 문자 포함) 쓴다. `--bytes N`이면 링버퍼의 마지막 N바이트만. `--follow`면 이후 출력도 계속 쓰고 세션이 끝난 상태가 되면 끝난다 |

- `wait --until`: `waiting` = `needs_permission`/`needs_input`, `idle` = `idle`(한 턴을 끝내고 다음 지시를 기다림), `done` = `ended`/`failed`/`stopped`(프로세스가 끝남), `any` = 위 셋 중 아무거나. `waiting`/`idle`을 기다리는 중 세션이 끝난 상태가 되면 더 기다릴 수 없으므로 종료 코드 6.
- id 따라가기: 기다리는 세션의 `origin.tag`를 기억해서 `session.upserted`의 `id` 또는 `origin.tag`가 같으면 같은 세션으로 본다. `session.removed`가 오면 3초 안에 같은 tag의 `session.upserted`가 오는지 본다(4.5의 id 바뀜은 두 이벤트가 이어서 온다). 오지 않거나 observed 세션이면 "세션이 사라짐"(종료 코드 5).
- 시간 순서: WebSocket을 먼저 연결(서버가 구독 후 스냅샷을 보낸다)한 다음 REST로 세션을 찾는다. 그 사이의 변경을 놓치지 않는다.
- `send`가 거절하는 경우(종료 코드 6): observed 세션(PTY가 없다), 끝난 상태의 세션, `needs_permission`인 세션(`--force` 없으면). 권한 프롬프트가 떠 있는 터미널에 스크립트가 보낸 글자("y", Enter 등)가 들어가면 사람 대신 도구 사용을 허락하게 된다. 그 상태에서는 사람이 보드나 터미널에서 답해야 한다. `--force`는 사람이 직접 판단해 쓰는 것이고 스크립트에 넣지 않는 것을 README에 적는다.
- `send --enter`: Claude Code 입력창은 한 번에 들어온 여러 글자를 붙여넣기로 볼 수 있어 글자와 `\r`을 한 덩어리로 보내면 제출되지 않을 수 있다. 그래서 글자를 보내고 200ms 뒤 `\r`을 따로 보낸다.
- `tail` 링버퍼 끝 판단: 서버는 `pty.attach`를 받으면 다음 메시지를 읽기 전에 링버퍼를 보낸다. CLI는 attach 뒤 WebSocket Ping을 보내고 Pong이 올 때까지 받은 출력을 링버퍼로 본다(Pong이 5초 안에 안 오면 그때까지 받은 것으로 끝낸다).
- `sessions`/`wait`/`send`/`stop`/`tail`은 observed 세션도 찾는다. `send`·`stop`·`tail`은 owned만 받는다(observed면 종료 코드 6).
- 프로젝트 찾기(`--project <p>`): `GET /api/projects`에서 (1) `id`가 같은 것, (2) `name`이 같은 것(Windows·그 밖 모두 대소문자 무시, 둘 이상이면 모호함 오류), (3) 경로로 보고 `paths::compare_key`가 같은 것. 없으면 종료 코드 5. CLI는 프로젝트를 등록하지 않는다(앱·보드에서 등록).
- `--existing <path>`: 상대 경로는 현재 폴더 기준으로 절대 경로로 바꿔 보낸다. 그 프로젝트의 worktree인지는 서버가 검사한다(4.6).
- 시간 표기 `<dur>`: `500ms`, `30s`, `5m`, `2h`, 단위 없는 숫자는 초. 0이나 음수, 모르는 단위는 인자 오류. `wait`의 기본은 시간 제한 없음.

**출력 형식**
- 사람용(기본): `sessions`는 머리줄이 있는 고정 폭 표 `ID  PROJECT  STATUS  ORIGIN  WHERE  AGE`. `PROJECT`는 프로젝트 이름(없으면 `-`), `WHERE`는 브랜치(없으면 workspace 폴더 이름), `AGE`는 `started_at`부터 지난 시간(`45s`, `12m`, `3h`, `2d`). 세션이 없으면 `no sessions` 한 줄. `spawn`은 id 한 줄, `wait`은 `<id> <status>` 한 줄, `send`·`stop`은 출력 없음.
- `--json`(`sessions`, `spawn`, `wait`): 서버의 세션 객체(5.1, `GET /api/sessions`와 같은 모양)를 그대로 낸다. `sessions`는 배열, `spawn`·`wait`은 객체 하나. 마지막에 줄바꿈 하나.
- 오류는 stderr에 `pitwall: <설명>` 한 줄. stdout에는 쓰지 않는다.

**종료 코드** (Windows·Unix 같음)

| 코드 | 뜻 |
|---|---|
| 0 | 성공 |
| 1 | 그 밖의 오류 (서버 500, 예상하지 못한 응답, 입출력 실패) |
| 2 | 잘못된 인자 (clap 기본과 같다. 시간 표기 오류 포함) |
| 3 | 서버가 실행 중이 아님 (`runtime.json` 없음·깨짐, 접속 거부, 접속 시간 초과, 기다리는 중 연결 끊김) |
| 4 | 인증 실패 (401/403: `runtime.json`이 다른 서버의 것) |
| 5 | 없음 (세션·프로젝트 없음, 서버 404, 기다리는 중 세션이 사라짐) |
| 6 | 거절 (서버 400/409/422, observed 세션에 send/stop/tail, `needs_permission`에 `--force` 없는 send, 끝난 세션에 send, `waiting`/`idle`을 기다리는데 세션이 끝남) |
| 7 | 시간 초과 (`wait --timeout`, `spawn --wait-start`) |

**만들지 않는 것**: 권한 요청에 답하는 명령(allow/deny). pitwall의 핵심 약속은 "권한은 사람만 답한다"이고(7장, 9장 M6), 에이전트가 CLI로 다른 작업자의 권한을 허락하면 그 약속이 사라진다. 프로젝트 등록·세션 지우기 명령도 이 단계 범위 밖이다.

---

## 5. 데이터와 저장

MVP에는 DB를 두지 않는다.

| 파일 | 내용 |
|---|---|
| `~/.pitwall/config.toml` | 등록한 프로젝트 목록(프로젝트별 세션 그룹 이름 포함), 포트, 알림 설정 |
| `~/.pitwall/accounts.json` | 연결된 계정(M6.5, 7.3) 목록: provider, 주소, 표시 이름 등 비밀이 아닌 것만. 토큰은 Windows 자격 증명 관리자(`pitwall:account:<id>`). 연결이 없으면 파일도 없다 |
| `~/.pitwall/jira_seen.json` | Jira 알림(M6.5-J1)에서 사이트마다 마지막 확인 시각과 이미 알린 키 최근 500개. 다시 켜도 같은 일을 다시 알리지 않게 한다 |
| `~/.pitwall/jira_notify.json` | Jira 알림 설정 `{ enabled, interval_minutes }`(기본 켬, 5분). 앱 설정 화면이 API로 읽고 쓴다 |
| `~/.pitwall/runtime.json` | 실행 중인 서버의 포트, 토큰, PID. 서버 정상 종료 시 삭제(아래 추가 규칙). Unix는 권한 0600. Windows는 사용자 프로필 폴더의 기본 ACL에 맡긴다 (결정 기록) |
| `~/.pitwall/server.lock` | 서버 한 개 잠금(2026-12-04). 내용 없음. 서버가 켜져 있는 동안 혼자 열어 쥔다(아래 추가 규칙) |
| 메모리 상태 | 세션 목록과 상태, 대기 요청, 활동 로그. 서버를 재시작하면 사라진다 |
| `~/.pitwall/sessions.json` | owned 세션 기록(M6.3 세션 복원). 프롬프트·출력·도구 입력은 남기지 않는다. 아래 규칙 |

`runtime.json` 추가 규칙 (13장 결정 기록, 2026-11-30):
- `port`는 실제로 바인딩한 포트다. 설정 포트를 못 써서 OS가 정한 포트로 바꿨으면(7장 1항 아래) 그 포트를 쓴다.
- 서버가 비정상 종료되면(강제 종료, 크래시) 파일이 남는다. 읽는 쪽(`pitwall hook`, 앱)은 남은 파일을 지우지 않는다. hook은 `pid` 프로세스가 끝났으면 접속하지 않고, 살아 있어 보이면 짧은 접속 타임아웃 뒤 조용히 끝난다(4.2). 앱은 `GET /api/health`로 살아 있는지 본다 (7.2).
- 서버는 시작할 때 이 파일을 통째로 덮어쓴다. 다만 그 전에 파일이 가리키는 서버가 그 토큰으로 `GET /api/health`에 200을 주면 "이미 실행 중"으로 보고 시작하지 않는다(exit 1). 포트 폴백이 생겨 두 번째 서버가 조용히 다른 포트에 떠 hook을 가로채는 일을 막는다.
- 서버 한 개 잠금 (2026-12-04, 13장): 위 확인 → bind 사이에 두 서버가 함께 시작하면 둘 다 뜰 수 있었다. 그래서 서버는 무엇보다 먼저 `server.lock`(`runtime.json`과 같은 폴더)을 혼자만 쓸 수 있게 연다(Windows: 공유 모드 0, 그 밖: `File::try_lock`). 열지 못하면 다른 서버가 쥐고 있는 것이라 위와 같은 "이미 실행 중"(exit 1, `runtime.json`을 읽을 수 있으면 그 포트·pid)으로 끝난다. 잠금은 프로세스가 끝날 때까지 쥐고, 강제 종료(앱의 `TerminateProcess`, 7.2)나 크래시여도 OS가 푼다. 파일은 지우지 않는다. health 확인은 잠금이 없던 예전 버전 서버 때문에 그대로 둔다.
- 서버는 정상 종료할 때 이 파일의 `pid`가 자기 pid일 때만 지운다. 다른 서버가 쓴 파일은 건드리지 않는다.

`sessions.json` 규칙 (M6.3, 13장 결정 기록, 코드: `pitwall-core::restore`):
- 위치: `pitwall_home()/sessions.json` (`PITWALL_HOME`을 따른다). 서버만 읽고 쓴다.
- 형식: `{ "version": 1, "sessions": [기록…] }`. 기록 = `{ tag, session_id, project_id, workspace, location, branch, started_at, last_at, last_status, resumed_from, prompted, name }`.
  - `prompted`: 이 대화가 지시를 한 번이라도 받았는가(`UserPromptSubmit` hook, 첫 지시 포함). [이어서 하기]로 띄운 세션은 이어 받은 기록의 값을 물려받는다. 없는 기록(예전 파일)은 false. 기록이 새 `session_id`를 얻을 때 그 id의 대화 기록 파일이 이미 있으면(CLAUDE.md 예외 2와 같은 존재 확인, 이 순간 한 번) 참이다: 대화 고르기로 연 지난 대화(M6.3 "이전 대화 열기")는 지시 전에도 이어 열 수 있다. 지시 없이 띄웠다 닫은 세션은 Claude Code가 대화 기록을 만들지 않아 `--resume`이 "대화 없음"으로 끝나므로 목록에 넣지 않는다(2026-12-02 사용자 보고).
  - `tag`: owned 세션 tag(uuid, 기록의 키). `session_id`: hook이 준 Claude `session_id`(공식 필드), 아직 묶이지 않았으면 `null`. `/clear` 등으로 다시 묶이면 새 id로 바뀐다.
  - `location`: `main_folder`(작업 폴더가 프로젝트 루트) 또는 `worktree`. `workspace`는 작업 폴더 절대 경로.
  - `last_status`: 마지막으로 쓸 때의 세션 상태(2.1의 이름). `started_at`/`last_at`: RFC 3339.
  - `resumed_from`: 이 세션이 [이어서 하기]로 띄운 것이면 이어 받은 `session_id`.
  - `name`: 사용자가 붙인 세션 이름(`PATCH /api/sessions/:id`). 없으면 `null`. 바뀌면 다시 쓴다. [이어서 하기]·가져오기로 띄운 새 세션이 이 이름(가져오기는 observed 세션의 이름)을 이어 받는다. observed 세션 이름은 서버가 켜져 있는 동안만 남는다.
  - 세션 그룹(8.1 "세션 그룹")은 기록에 두지 않는다(2026-12-04 사용자 결정: 다시 연 세션도 그룹 없이 시작). 예전 파일의 `group` 키는 읽을 때 무시하고 다음에 쓸 때 사라진다.
  - 제목·첫 지시·마지막 프롬프트·현재 활동·대기 요청·터미널 출력은 **남기지 않는다**. 제목은 hook 공식 필드에 없고, 지시로 만들면 프롬프트를 남기게 된다. 화면은 브랜치·폴더 이름·시각으로 구분한다.
- 언제 쓰나: owned 세션이 생길 때, hook으로 `session_id`가 묶이거나 바뀔 때, 이름이 바뀔 때, 상태가 끝남(`ended`/`failed`/`stopped`)으로 바뀌거나 끝남에서 살아날 때, 브랜치·프로젝트가 바뀔 때. 다른 상태 변화(작업 중 ↔ 쉼 등)로는 쓰지 않는다. 서버는 보드 이벤트(`session.upserted`)를 구독해 기록하므로 보드 코드에 손대지 않는다. 이벤트를 놓치면(버스 지연) 보드 전체를 다시 훑는다.
- 쓰기: 같은 폴더의 `sessions.json.tmp`에 쓰고 디스크에 내린 뒤(`sync_all`) `rename`으로 바꾼다(원자적). 쓰기 실패는 경고 로그만 남기고 서버는 계속 동작한다.
- 상한: 50개. 넘으면 `last_at`이 오래된 것부터 버린다. 같은 `session_id`를 가진 기록은 가장 최근 것 하나만 남기고, `resumed_from`이 있는 기록이 `session_id`를 얻으면 이어 받은 원래 기록(`session_id == resumed_from`)을 지운다(이어서 하기를 여러 번 해도 한 줄).
- 이어 열 수 없게 된 대화: `resumed_from`이 있는 기록이 `session_id`를 한 번도 얻지 못하고 `failed`로 끝나면(hook 하나 없이 `claude --resume`이 끝남. Claude가 오래된 대화 기록을 지웠거나 id를 거절한 경우) 그 기록과 원래 기록(`session_id == resumed_from`)을 함께 지운다. 대화 기록이 남아 있는지는 Claude 내부 파일이라 미리 보지 않는다("절대 하지 말 것").
- 읽기: 파일이 없으면 빈 목록. JSON이 깨졌거나 `version`이 1이 아니면 덮어쓰지 않고 `sessions.broken-<UTC 시각>.json`으로 이름을 바꿔 두고 빈 목록으로 시작한다(경고 로그). 기록 하나가 깨졌으면 그 기록만 건너뛴다. 모르는 필드는 무시한다.

`config.toml` 규칙 (13장 결정 기록, 2026-12-04):
- 쓰기: `sessions.json`과 같이 같은 폴더의 `config.toml.tmp`에 쓰고 디스크에 내린 뒤 `rename`으로 바꾼다(원자적, `pitwall_core::atomic_file`). 세션 hook 설정 파일(`session-hooks.json`, 4.1)도 같은 방식으로 쓴다.
- 읽기: 파일이 없으면 기본값. TOML이 깨졌으면 서버 시작을 막지 않는다: `config.toml.bak`(있으면 `.bak.1`, `.bak.2`…)으로 이름을 바꿔 두고 기본값으로 시작하며 옮긴 경로만 경고 로그로 남긴다(내용은 남기지 않는다). 이름을 못 바꾸면 덮어쓰지 않으려고 예전처럼 시작하지 않는다.

`config.toml` 예시:
```toml
port = 7311

[[projects]]
name = "cdp-backend"
path = "C:/work/cdp-backend"

# 세션 그룹(8.1 "세션 그룹"). 없으면 쓰지 않는다
[[projects.groups]]
id = "3f9a0c1e"
name = "대응"

[notifications]
needs_permission = true
needs_input = true
done = true
```

### 5.1 핵심 타입 (Rust 기준 개요)
```rust
struct Project { id: ProjectId, name: String, path: PathBuf }
struct SessionGroup { id: String, name: String } // 프로젝트별, config.toml [[projects]].groups

struct Session {
    id: SessionId,                // Claude Code session_id
    project_id: Option<ProjectId>, // None이면 미분류
    workspace: PathBuf,
    branch: Option<String>,
    origin: Origin,               // Observed | Owned { tag: Uuid }
    status: Status,
    current_activity: Option<String>, // 예: "Bash: ./gradlew test"
    last_prompt: Option<String>,
    pending: Option<PendingRequest>,
    name: Option<String>,         // 사용자가 붙인 이름(탭 이름 바꾸기). None이면 화면이 자동 이름
    group: Option<String>,        // 세션 그룹 id(8.1 "세션 그룹"). 그 세션 프로젝트의 그룹만. None이면 "그룹 없음"
    started_at: DateTime<Utc>,
    updated_at: DateTime<Utc>,
}

enum PendingRequest {
    // request_id가 None이면 보드에서 답할 수 없는 요청(Notification만 왔거나, 타임아웃 뒤 터미널로 넘어감)
    Permission { request_id: Option<Uuid>, tool_name: String, summary: String },
    Input { message: String },
}
```

---

## 6. API

모든 요청에 토큰이 필요하다 (7장). 응답은 JSON.

### 6.1 REST
| 메서드 | 경로 | 설명 |
|---|---|---|
| GET | `/api/projects` | 프로젝트 목록과 세션 수, 대기 수, 세션 그룹 `groups: [{ id, name }]`(만든 순서) |
| POST | `/api/projects` | 프로젝트 등록 `{ path }` |
| GET | `/api/discover` | 프로젝트 추가 후보. 홈 아래 흔한 개발 폴더와 사용자가 쓰는 폴더(등록된 프로젝트·세션 작업 폴더 옆)에서 찾은 git 저장소 `[{ path, name }]` (등록된 것 제외) |
| DELETE | `/api/projects/:id` | 등록 해제 (파일은 건드리지 않음). 그 프로젝트의 세션 그룹도 함께 지우고, 세션의 `group`을 비운다 |
| POST | `/api/projects/:id/groups` | 세션 그룹 만들기 `{ name }`(8.1 "세션 그룹"). 앞뒤 공백을 자르고 1~40자(글자 수), 제어 문자·같은 이름·프로젝트당 20개 넘음은 400, 없는 프로젝트 404. 201 + `{ id, name }`. id는 서버가 정하는 16진수 8자 |
| PATCH | `/api/projects/:id/groups/:group_id` | 그룹 이름 바꾸기·순서 옮기기 `{ name?, position? }`(둘 다 없으면 400). `name` 검사는 만들기와 같다. `position`은 옮긴 뒤 목록에서의 자리(0부터, 끝을 넘으면 맨 끝). 없는 프로젝트·그룹 404. 200 + `{ id, name }` |
| DELETE | `/api/projects/:id/groups/:group_id` | 그룹 풀기. 그룹만 지우고 세션은 멈추지 않는다. 그 그룹의 세션은 `group: null`(`session.upserted`). 없으면 404, 성공 204 |
| GET | `/api/sessions` | 전체 세션. `?project=` 필터 |
| POST | `/api/sessions` | owned 세션 생성 `{ project_id, location, branch?, base?, worktree?, prompt?, resume? }`. 새 worktree에서 `branch`가 없으면 서버가 이름을 짓는다(4.6). `resume: true`면 id 없이 `claude --resume`(대화 고르기, M6.3 "이전 대화 열기") |
| POST | `/api/sessions/:id/stop` | owned 세션 중지. observed는 400 |
| DELETE | `/api/sessions/:id` | 끝난 세션(`ended`/`failed`/`stopped`)이나 `stale` observed 세션(2.1)을 보드에서 지운다. 파일이나 git에는 영향 없음. 그 밖의 살아 있는 세션(`starting`/`working`/`needs_permission`/`needs_input`/`idle`)은 400, 없는 세션 404, 성공 204 + `session.removed` |
| PATCH | `/api/sessions/:id` | 세션 이름 바꾸기(탭 이름, 8.1 "탭 이름 바꾸기")와 그룹 옮기기(8.1 "세션 그룹"). 본문 `{ name?: string \| null, group?: string \| null }`. **키가 없으면 그 값은 그대로**, `null`이면 지운다. 이름: 앞뒤 공백을 자르고, 비었거나 `null`이면 자동 이름으로 돌린다. 40자(글자 수) 넘음·제어 문자는 400. 그룹: 그 세션 프로젝트의 그룹 id만(미분류 세션·다른 프로젝트 그룹·없는 그룹은 400). 없는 세션 404. 검사가 하나라도 실패하면 아무것도 바꾸지 않는다. 200 + 바뀐 `Session`, 곧바로 `session.upserted`. 상태 전환이 아니고 `updated_at`도 바꾸지 않는다. owned·observed 둘 다(observed의 이름·그룹은 서버가 켜져 있는 동안만). id 또는 owned tag |
| POST | `/api/sessions/:id/permission` | `{ request_id, decision: "allow" \| "deny", message? }` |
| GET | `/api/projects/:id/memory` | `CLAUDE.md`, `CLAUDE.local.md`, `.claude/` 아래 텍스트 파일 목록과 내용 |
| PUT | `/api/projects/:id/memory` | `{ path, content, base_hash }`. 충돌 시 409 |
| GET | `/api/projects/:id/git` | 현재 브랜치, worktree 목록, 변경 파일 수, 최근 커밋 10개 |
| GET | `/api/projects/:id/files?root=` | 그 프로젝트 worktree(`root`) 하나의 파일 목록(`git ls-files`, 무시 파일 제외). 읽기 전용 (아래 "파일 API 세부") |
| GET | `/api/projects/:id/files/content?root=&path=` | 그 worktree 안 텍스트 파일 하나의 내용. 읽기 전용 |
| POST | `/api/projects/:id/worktrees/remove` | `{ path }` worktree를 지우고 합쳐진 브랜치면 브랜치도 지운다 (M6.1). `{ branch, branch_deleted }`. 살아 있는 세션·커밋 안 된 변경 409 |
| GET | `/api/projects/:id/worktrees/cleanable` | 지워도 잃을 게 없는 worktree 경로 `{ paths: [...] }` (M6.1 "정리 가능"). 읽기만. 없는 프로젝트 404, git 저장소가 아니면 422 |
| GET | `/api/health` | 살아 있는 서버인지 확인 (7.2). 토큰 필요. `{ pid, version }`. 다른 상태를 건드리지 않는 가벼운 응답 |
| POST | `/hooks/:event` | `pitwall hook` 전용 |
| POST | `/statusline` | `pitwall statusline` 전용. `{ session_id, used_percentage }` → owned 세션의 `context_percent` (4.5 "세션 컨텍스트"). 204 |
| GET | `/api/accounts` | 연결된 계정(M6.5, 7.3). `{ github: null \| { state: "not_installed" \| "logged_out" \| "hosts", hosts: [{host, login, ok}] }, accounts: [{ id, provider, kind?, base_url, email?, label?, allow_insecure, login?, verified_at?, status?, checked_at? }] }`. 외부 요청 없음(캐시만). 토큰은 어떤 응답에도 없다 |
| POST | `/api/accounts/github/check` | `gh auth status --json hosts --active`를 지금 실행(5초 제한)하고 결과를 캐시 |
| POST | `/api/accounts` | `{ provider: "gitlab" \| "jira", kind?: "cloud" \| "server", base_url, email?, token, label?, allow_insecure? }` → 사용자 조회로 확인 후 저장, 201. 확인 실패 422 `{ error: <code> }`(아무것도 저장 안 함), 주소 오류 400 `{ error: "invalid_url" \| "http_insecure" }` |
| POST | `/api/accounts/:id/check` | 저장된 토큰으로 다시 확인. `?if_stale=1`이면 10분 안의 결과는 그대로 |
| PUT | `/api/accounts/:id/token` | `{ token }` 같은 사용자 토큰일 때만 바꾼다. 다르면 422 `login_mismatch` |
| DELETE | `/api/accounts/:id` | 목록과 자격 증명에서 지운다. 204 |
| GET | `/api/jira/notices` | Jira 알림(M6.5-J1): 이번 서버 실행에서 받은 최근 알림 50개(M6.5-J2부터 알림마다 `read: bool`), `unread`, 사이트별 상태 `{ site_id, state: "ok"\|"failing"\|"waiting", error?, next_check_at? }`. 외부 요청 없음 |
| POST | `/api/jira/notices/read` | 읽음. `{ keys: [...] }`이면 그 알림만(M6.5-J2), 없으면 모두(`seq`까지). 204 |
| POST | `/api/jira/notices/hide` | `{ keys: [...] }` 이번 서버 실행 동안 목록에서 뺀다(읽음 포함, 본 것 기록은 그대로). 204 (M6.5-J2) |
| GET/PUT | `/api/jira/notify-settings` | `{ enabled, interval_minutes: 1\|5\|15 }`. 그 밖의 값은 400 |
| GET | `/api/jira/sites` | Jira 작업 공간(M6.5-J2): 연결된 사이트와 내 id·이름. 외부 요청 없음 |
| GET | `/api/jira/:site/fields` · `/filters` · `/counts` · `/mentions` | 값 목록(30분 캐시) · 즐겨찾기 필터 · 내 이슈 개수 · 나를 멘션 목록 |
| POST | `/api/jira/:site/search` | `{ jql, page_token?, max? }` → `{ issues, next_page_token?, total? }` (줄에 Cloud `parent`, M6.5-J3 에픽별 묶기). 50개씩, JQL 4000자 상한 |
| GET | `/api/jira/:site/issues/:key` · `/transitions` | 상세(설명·최근 댓글 20, 본문은 일반 글자로 변환) · 가능한 상태 전환 |
| POST | `/api/jira/:site/issues/:key/transitions` · `/comments` | **Jira에 쓰기**(사용자가 누를 때 한 번만, 재시도 없음): 상태 바꾸기 `{ id }` → 204 / 422 `needs_screen`, 댓글 `{ parts }` → 201 / 504 `unknown_result` |
| GET | `/api/jira/:site/users?issue=&q=` | 멘션 후보 최대 10. 세부: spec `2026-12-02-jira-workspace-design.md` 5.7 |
| GET | `/api/jira/:site/boards` · `/flagged-field` | 보드 목록(최대 50, 30분 캐시) · "Flagged" 필드 id(없으면 비움). M6.5-J3, spec `2026-12-02-jira-easy-design.md` 9장 |
| POST | `/api/jira/:site/team` | `{ board_id, stalled_statuses? }` → 팀 현황(범위·범위 JQL `scope.jql`·범주별 개수·멈춤·기한 지남·담당자 없음·오래 안 움직임·팀원별·먼저 챙길 이슈 20). 500개 넘으면 422 `too_many`, 진행 중 스프린트 없으면 404 `no_active_sprint` (M6.5-J3) |
| GET | `/api/jira/:site/issues/:key/assignable?q=` | 담당자 후보 최대 10 (M6.5-J3) |
| PUT | `/api/jira/:site/issues/:key/assignee` | **Jira에 쓰기**(J2와 같은 규칙: 누를 때 한 번만, 재시도 없음): 담당자 바꾸기 `{ id }` → 204 / 504 `unknown_result`. "없음"으로 되돌리기는 하지 않는다 (M6.5-J3) |
| GET | `/api/hooks/status` | Claude Code hook 설치 상태 (4.1). `{ state: "installed" \| "missing" \| "outdated", settings_path }`. 읽기만 한다 |
| GET | `/api/hooks/preview` | 설치하면 바뀔 내용. `{ settings_path, changes: [{ event, command, action: "add" \| "update" }], diff, backup }`(`backup` = 지금 파일이 있어 백업이 생긴다). 쓰지 않는다 |
| POST | `/api/hooks/install` | 백업 후 병합해서 쓴다. `{ state, settings_path, changed, backup_path }`(`backup_path`는 백업이 없으면 null) |
| POST | `/api/hooks/uninstall` | pitwall 항목만 지운다. 응답 모양은 install과 같다 |
| GET | `/api/sessions/resumable` | 이어서 할 수 있는 세션 목록 (M6.3, 아래 세부) |
| POST | `/api/sessions/resumable/:session_id/resume` | 같은 위치에서 `claude --resume <session_id>`를 owned로 띄운다. 201 + 세션 |
| DELETE | `/api/sessions/resumable/:session_id` | 목록과 `sessions.json`에서만 지운다(git·폴더는 건드리지 않음). 204 |
| POST | `/api/sessions/:id/adopt` | 끝난 observed 세션을 같은 위치에서 `claude --resume <id>`로 owned로 띄운다(pitwall로 가져오기, 아래 세부). 201 + 세션 |
| GET | `/api/maintenance/disk?days=1` | 디스크 항목 다섯 개의 크기와 지울 수 있는 양 (M6.9). `days`는 1(기본)/3/5, 그 밖은 400. 항목마다 `by_days`에 1/3/5일 셈이 모두 있다. 재기·정리가 도는 중이면 409 |
| POST | `/api/maintenance/disk/clean` | `{ ids, days }` 기간이 지난 파일만 지운다 (M6.9). `{ removed_files, removed_bytes, skipped_in_use, skipped_protected }`. 대상은 서버가 다시 고른다. 400·409는 위와 같다 |
| GET | `/api/status` | pitwall 상태 (M6.9). `{ pid, uptime_secs, sessions_live, sessions_ended, ptys_live, ptys_exited, ring_bytes }` |

#### 프로젝트 탐색 API 세부 (13장 결정 기록)
- `GET /api/discover` → `[{ path, name }]`. 사이드바의 "프로젝트 추가"가 직접 경로 입력 대신 고를 후보를 보여 주려고 쓴다. 읽기 전용이고, 요청에서 오는 값이 없다 (경로는 서버가 홈에서만 만든다). 다른 `/api/*`와 같이 토큰과 Origin 검사 범위 안에 있다.
- 탐색 규칙 (`pitwall-core::discover`): 홈 디렉터리 아래 `git`, `Git`, `Projects`, `projects`, `code`, `Code`, `dev`, `src`, `Documents/GitHub` 중 **있는 폴더만** 루트로 삼는다. Windows에서는 홈이 속한 드라이브 루트(예 `C:\`) 아래의 `git`, `Git`, `Projects`, `projects`, `code`, `Code`, `dev`, `src`도 같은 방식으로 훑는다(`Documents/GitHub`는 홈 전용). 다른 OS는 홈 아래만 본다. 두 곳이 겹치면 경로 비교 키로 한 번만 낸다. 각 루트의 자식(1단계)과 손자(2단계)까지만 보고, `.git` **디렉터리**가 있는 폴더를 후보로 한다. 후보 폴더 안으로는 더 들어가지 않는다.
- 사용자 폴더 구조 따라가기 (2026-12-01): 폴더 이름 목록만으로는 사람마다 다른 위치(예 `D:\work\clients`)를 못 찾는다. 그래서 **등록된 프로젝트 경로**와 **보드에 있는 세션의 작업 폴더**(서버가 이미 아는 값)를 힌트로 삼아, 힌트가 속한 저장소 최상위 폴더(`.git` 디렉터리나 파일이 있는 가장 가까운 조상)의 **부모**도 루트로 훑는다(자식·손자). 저장소가 아니거나 저장소가 홈 자신 또는 그 위(홈 전체가 dotfiles 저장소인 경우)면 힌트 자신의 부모를 쓴다. 홈보다 위 폴더(예 `C:\Users`)는 루트로 쓰지 않고, 루트가 홈이나 드라이브 루트면 자식만 본다(넓어서). 추가 루트는 처음 나온 순서로 중복 없이 20개까지. 처음 하나를 [폴더 선택…]으로 넣거나 그 폴더에서 claude를 한 번 쓴 뒤부터 옆 저장소들이 후보로 뜬다.
  - 들어가지 않는 곳: `node_modules`, 이름이 `.`으로 시작하는 숨김 폴더(`.git` 포함), 심볼릭 링크.
  - 이미 등록된 프로젝트 경로는 제외한다 (`paths::compare_key`로 비교). 같은 폴더가 여러 루트로 잡혀도(Windows `git`/`Git`) 한 번만 낸다.
  - 이름(대소문자 무시) → 경로 순으로 정렬하고 최대 100개. 홈이나 루트 폴더가 없으면 빈 목록과 200.
- 파일 시스템을 훑으므로 다른 블로킹 작업(git, 파일 쓰기)과 같이 `spawn_blocking`으로 처리한다.

#### 메모리 API 세부 (M4, 13장 결정 기록)
- 경로 규칙은 `pitwall-core`의 `memory` 모듈 한 곳에 둔다. REST와 파일 감시가 같은 검사를 쓴다.
  - 경로는 프로젝트 루트 기준 상대 경로, 구분자는 `/`. 허용: `CLAUDE.md`, `CLAUDE.local.md`, `.claude/` 아래 파일. Windows는 대소문자를 무시하고 비교한다.
  - 단 `.claude/worktrees/` 아래는 허용하지 않는다 (Claude Code가 worktree 체크아웃을 두는 곳이라 메모리 파일이 아니고, `target/`·`node_modules/`처럼 파일이 많다). `.claude/` 아래 깊이도 목록 한도와 같게 둔다: 경로 조각 9개(`.claude` + 폴더 7단계 + 파일)까지. 목록·읽기·쓰기·감시가 이 규칙 하나를 쓴다.
  - 거부: 빈 경로, 절대 경로, 드라이브·루트 접두사, `.`/`..` 조각, 빈 조각, `\`, `:`(Windows 대체 데이터 스트림), NUL, `.`이나 공백으로 끝나는 조각(Windows가 지워서 해석함), Windows 장치 이름(`CON`, `NUL`, `COM1` 등).
  - 하드 링크는 경로로 구별할 수 없어 막지 못한다 (프로젝트 폴더에 쓸 수 있는 사람만 만들 수 있다).
  - 실제 파일은 심볼릭 링크와 junction을 풀어서 다시 검사한다. 풀린 경로도 프로젝트(정규화한 루트) 안의 허용된 경로여야 한다. 링크로 프로젝트 밖이나 허용되지 않은 파일(`src/` 등)로 나가면 거부한다.
  - 기존 파일 쓰기는 검사한 그 파일에만 한다. 검사와 쓰기 사이에 그 자리가 링크로 바뀌어도 따라가지 않는다: Windows는 마지막 조각을 링크를 따라가지 않고(`FILE_FLAG_OPEN_REPARSE_POINT`) 열어 보통 파일인지 보고, Unix는 열기 직전 `lstat`과 연 파일의 (dev, inode)가 같아야 한다. 연 뒤 실제 경로를 다시 풀어 그대로인지도 본다(부모 폴더가 링크로 바뀐 경우). 해시 비교와 쓰기는 그 핸들 하나로 한다. 어긋나면 거부(400). 새 파일은 `create_new`로 만들어 이미 있는 링크를 따라가지 않는다.
- 텍스트 파일만: UTF-8이고 NUL 바이트가 없으며 1 MiB 이하. 그 밖의 파일은 목록의 `skipped`에 이유(`binary`, `too_large`)와 함께 보여 주고 내용은 보내지 않는다. 쓰기도 거부한다.
- `.claude/` 목록은 깊이 8단계, 파일 500개까지만 읽는다. 디렉터리 링크는 따라 내려가지 않는다.
- `GET /api/projects/:id/memory` → `{ files: [{ path, content, hash }], skipped: [{ path, reason }] }`. `hash`는 내용의 SHA-256 16진수.
- `PUT /api/projects/:id/memory` `{ path, content, base_hash }`:
  - `base_hash`가 현재 파일 해시와 다르면 409 `{ error, current_hash }` (파일이 없어졌으면 `current_hash: null`).
  - `base_hash: null`은 "새 파일 만들기"다. 파일이 이미 있으면 409. 부모 폴더는 이미 있어야 한다 (폴더를 만들지 않는다).
  - 허용되지 않은 경로, 텍스트가 아닌 대상, 1 MiB 초과 내용은 400. 없는 프로젝트 404. 성공 200 `{ path, hash }`.
- 파일 감시: 등록된 프로젝트마다 루트(비재귀, `CLAUDE.md`, `CLAUDE.local.md`)와 `.claude/`(재귀)를 `notify`로 감시한다. `.claude/`가 나중에 생기면 그때 감시를 붙인다. 같은 파일의 연속 이벤트는 짧게(200ms) 모아서 `memory.changed`를 한 번 보낸다. 이벤트가 끊이지 않아도 모으기 시작한 뒤 1초 안에는 보낸다. 허용되지 않는 경로의 이벤트는 모으는 시간을 늘리지 않는다. pitwall이 저장한 변경도 알린다 (클라이언트가 해시로 구분).
  - 감시 루트는 등록할 때 한 번만 정규화하고 그 경로로 감시를 건다. 이벤트 경로는 그 루트와 조각 단위 문자열 비교(Windows 대소문자 무시)와 경로 규칙 검사로 먼저 거르고, 디스크를 보는 일(폴더인지 확인)은 걸러진 이벤트에만, 감시 상태 잠금 밖에서 한다.

#### git API 세부 (M4)
- `GET /api/projects/:id/git` → `{ branch, default_base, worktrees: [{ path, head, branch, detached, bare }], changed_files, recent_commits: [{ hash, short_hash, author, date, subject }] }`.
  - `branch`: detached HEAD면 `null`. `changed_files`: `git status --porcelain` 줄 수(추적 안 된 파일 포함). `recent_commits`: `git log -n 10`. 커밋이 없는 저장소면 빈 목록.
  - 상태 조회 명령은 `git --no-optional-locks`로 실행한다. 다른 세션의 git 작업과 index 잠금으로 부딪히지 않게 한다.
  - git 저장소가 아니거나 git 실행이 실패하면 422 (`error`에 git stderr). 없는 프로젝트 404.

#### 파일 API 세부 (2026-12-01, 앱 오른쪽 패널 파일 탭, 13장)
- 목적: 크게 보기 오른쪽 패널에서 지금 세션 worktree의 폴더 구조를 보고 파일 내용을 읽는다. **읽기 전용**이다. 쓰기·지우기·이름 바꾸기 API는 만들지 않는다.
- `root`(쿼리): 절대 경로. 그 프로젝트의 `git worktree list` 경로(bare 제외, 메인 폴더 포함) 중 하나이거나 그 **안**이어야 한다(`paths::is_within`, 여럿이면 가장 깊은 worktree). 세션 작업 위치가 worktree 하위 폴더일 수 있어서다(observed 세션, `project::match_project`와 같은 규칙). 아니면 400. 서버는 요청 문자열이 아니라 **그 목록에서 찾은 worktree 경로**를 root로 쓰고, 목록·내용의 경로는 모두 그 worktree 기준이다. 목록 응답에 그 경로를 `root`로 돌려준다. 없는 프로젝트 404.
- `GET /api/projects/:id/files?root=` → `{ root, files: ["src/main.rs", …], truncated }`(`root`는 서버가 고른 worktree 경로).
  - `git --no-optional-locks -C <root> ls-files -z --cached --others --exclude-standard`. 추적 파일과 무시되지 않은 새 파일(untracked)만 나온다. `.gitignore`된 것(`node_modules`, `target`, `.env` 등)은 나오지 않는다.
  - 경로는 root 기준 상대 경로, 구분자 `/`. 중복을 빼고 정렬한다. `.git` 조각이 든 경로는 뺀다.
  - 최대 20,000개. 넘으면 앞 20,000개와 `truncated: true`.
  - git 실패(저장소 아님 등)는 422 (`error`에 git stderr).
- `GET /api/projects/:id/files/content?root=&path=` → 200 `{ path, content }` 또는 200 `{ path, skipped: "binary" | "too_large" }`(내용 없음).
  - `path` 검사는 메모리 API와 같은 `check_rel_path`(빈 경로·절대 경로·`..`·`\`·`:`·NUL·`.`/공백으로 끝나는 조각·장치 이름 거부)에 더해, 어느 조각이든 `.git`(대소문자 무시)이면 400.
  - 실제 파일은 심볼릭 링크·junction을 풀어서 다시 검사한다. 풀린 경로도 정규화한 root 안이어야 한다. 밖이면 400. 디렉터리 등 파일이 아니면 400, 없으면 404.
  - `git check-ignore -q`로 무시 대상이면 400. 목록에 안 나오는 파일(`.env` 등)을 경로를 알아도 내용으로 꺼내지 못하게 한다.
  - 텍스트만: UTF-8, NUL 없음, 1 MiB 이하(메모리 API와 같은 `read_text`). 아니면 `skipped`.
  - 경로 검사·링크 풀기·텍스트 읽기는 `pitwall-core`에서 메모리 API와 같은 코드를 쓴다(복사하지 않고 공용 함수로 뺀다).
- 둘 다 `spawn_blocking`. 다른 `/api/*`처럼 토큰·Origin 검사 안. 서버 로그에 파일 경로와 내용을 남기지 않는다(오류도 종류만).
- 파일 감시는 하지 않는다. 앱이 [새로고침]이나 root가 바뀔 때 다시 읽는다.
#### 세션 복원 API 세부 (M6.3, 5장 `sessions.json`)
- "이어서 할 수 있는 세션"은 사용자가 **끝내지 않았는데** 끊긴 대화다(2026-12-02 사용자 결정 "사용자가 직접 종료했으면 끝난 작업"). 서버가 켜질 때 읽은 `sessions.json` 기록 중 `last_status`가 `stopped`·`ended`가 아닌 것(서버·PC가 꺼지며 끊긴 세션, 크래시 `failed`)에, **이번 실행에서 `failed`로 끝난 owned 세션**을 더한 것이다. 사용자가 끝낸 세션, 곧 pitwall UI로 중지한 `stopped`(세션 [중지], 앱을 닫을 때 [모두 끄기])와 Claude가 정상 종료한 `ended`(`/exit` 등)는 넣지 않고, 이미 목록에 있던 같은 `session_id`도 뺀다. 기록은 파일에 남는다(디스크 정리 보호용). 끝난 세션이 보드에 남아 있어도 조건을 채우면 목록에 보인다. 조건:
  1. owned 기록이고 `session_id`가 있으며 그 형식이 안전하다(아래). `prompted`가 참이다.
  4. Claude Code의 대화 기록 파일이 있다: Claude 설정 폴더(`CLAUDE_CONFIG_DIR` 또는 `~/.claude`)의 `projects/*/<session_id>.jsonl` 중 하나가 파일로 있다. 내용은 읽지 않는다(CLAUDE.md 예외 2). `projects` 폴더가 없거나 읽을 수 없으면 이 조건은 건너뛴다(빼지 않는다). Claude가 오래된 대화를 지웠거나(`cleanupPeriodDays`) 첫 메시지 전에 끝난 세션을 미리 거른다. Orca도 다시 열기 전에 대화 기록을 찾는다(2026-12-02 사용자 요청 "orca처럼").
  2. 지금 보드에 같은 id의 **살아 있는** 세션이 없다(사용자가 바깥에서 이미 이어서 연 경우 등).
  3. `project_id`가 아직 등록된 프로젝트이고, `workspace` 폴더가 아직 있다.
  - 같은 `session_id`는 한 줄만(가장 최근). `last_at` 최근 순.
- `GET /api/sessions/resumable` → `[{ session_id, project_id, workspace, location, branch, started_at, last_at, last_status, name }]`. 조건은 요청할 때마다 다시 본다(폴더 삭제, 프로젝트 해제가 바로 반영). 복원 기능이 꺼져 있으면(테스트 등) 빈 목록.
- `session_id` 형식: 1~128자, ASCII 영문·숫자·`-`·`_`만, 첫 글자는 영문·숫자(`-`로 시작해 플래그로 읽히지 않게). 실제 값은 uuid다. 이 검사로 4.5의 Windows `.cmd` 규칙(`cmd.exe` 특수 문자)도 자연히 지켜지고, 실행 인자 전체를 같은 특수 문자 검사에 한 번 더 통과시킨다.
- `POST /api/sessions/resumable/:session_id/resume`: 
  - 형식이 틀리면 400, 목록에 없으면(조건을 못 채움 포함) 404, 같은 id의 살아 있는 세션이 보드에 있으면 409.
  - 작업 폴더가 프로젝트 루트이거나 그 프로젝트의 `git worktree list`에 있어야 한다(4.6의 "임의 폴더 실행 방지"와 같은 규칙). 아니면 400.
  - 보드에 같은 id의 **끝난** 세션이 있으면 먼저 보드에서 지운다(`session.removed`). 그래야 새 tag의 첫 hook이 그 id로 묶인다(4.5 묶기 규칙은 이미 있는 id면 묶지 않는다).
  - 실행은 새 세션 만들기(4.5)와 같은 경로다: `PATH`의 `claude`, 새 tag, 같은 PTY·hook 묶기 규칙. 인자는 `["--resume", <session_id>]`이고, 세션 hook이 켜져 있으면 새 세션과 같이 맨 앞에 `--settings <파일>`이 붙는다(4.5 "세션 hook". 빠지면 서버가 그 세션의 hook을 버린다). 브랜치는 그 폴더의 지금 브랜치. 실행 실패 500(세션을 남기지 않는다). 성공하면 201 + 세션이고 그 항목은 목록에서 빠진다. 새 기록에는 `resumed_from`이 붙는다.
  - `claude --resume <session_id>`의 공식 동작 (CLI reference·Sessions 문서, 2026-12-01 확인): ID·이름·트랜스크립트 경로를 받는다. `--fork-session` 없이는 **같은 session_id를 이어 쓴다**(그래서 위의 "끝난 세션을 먼저 지운다"가 필요하다). ID는 지금 폴더와 그 worktree에서 먼저 찾고 다른 프로젝트까지 찾으므로 폴더가 달라도 열리지만, pitwall은 원래 폴더에서만 띄운다. 같은 세션을 두 곳에서 동시에 이어 열면 한 트랜스크립트에 같이 쓴다: pitwall 안에서는 409로 막지만 바깥 터미널에서 따로 연 것은 막지 못한다(알려진 한계).
  - 같은 항목에 대한 동시 요청은 하나만 실행된다(목록에서 먼저 빼고, 실패하면 되돌린다).
- `DELETE /api/sessions/resumable/:session_id`: 형식이 틀리면 400, 목록과 파일 어디에도 없으면 404, 성공 204. 그 `session_id`의 기록을 파일에서 모두 지운다.
- `POST /api/sessions/:id/adopt` (pitwall로 가져오기, 2026-12-02 사용자 결정 "끝난 뒤에만 가져오기"): pitwall 밖에서 시작한(observed) 세션은 그 터미널의 입출력을 pitwall이 가져올 수 없으므로, **끝난 뒤에** 같은 대화를 pitwall 안에서 이어서 연다. 돌고 있는 세션은 같은 대화를 두 프로세스가 이어 쓰게 되므로 받지 않는다.
  - 조건: 형식이 안전하다(위 `session_id` 형식, 아니면 400). 보드에 그 id의 세션이 있고 observed이며(owned·없음은 404) 끝났다(`ended`/`failed`/`stopped`, 아니면 409). `project_id`가 등록된 프로젝트다(미분류·해제됨은 404). 대화 기록 파일이 있다(위 조건 4와 같은 확인, 없다고 확인되면 404). 작업 폴더가 프로젝트 루트나 그 worktree다(아니면 400).
  - 실행은 [이어서 하기]와 같다: 보드의 끝난 세션을 먼저 지우고 `["--resume", <id>]`로 owned를 띄운다. 새 기록(`sessions.json`)에 `resumed_from`이 붙고 `prompted`는 참이다(대화 기록이 있으므로). 같은 id 동시 요청은 하나만 실행한다(409). 실행 실패 500. 코드는 `pitwall-core::restore`의 `Restore::adopt` 하나(CLAUDE.md 예외 2의 파일 확인을 그대로 쓴다).
- `POST /api/sessions`의 `resume: true` (이전 대화 열기, 2026-12-04): 그 위치에서 `claude --resume`을 **id 없이** 띄운다. 어느 대화를 열지는 Claude Code의 대화 고르기 화면(공식 CLI, 기본은 지금 worktree의 대화)에서 사용자가 고른다. pitwall은 대화 목록을 만들지 않고 대화 기록 파일을 열거하지 않는다. orca·herdr 등 다른 도구로 쓰던 대화를 옮겨 오는 길이다.
  - `location`은 `main_folder`나 `existing_worktree`만 받는다. `new_worktree`(새 폴더에는 지난 대화가 없다)나 `prompt`가 같이 오면 400(`--resume` 뒤의 값은 대화 id·이름으로 읽힌다). 인자는 `["--resume"]`이고 세션 hook이 켜져 있으면 앞에 `--settings <파일>`이 붙는다.
  - 고른 대화와의 묶기는 4.5 "대화 고르기로 연 세션". 고르지 않고 Esc로 닫으면 Claude Code가 하는 대로 둔다(끝나면 끝난 세션, 새 대화면 새 세션).
- 이 API들은 WebSocket 이벤트를 따로 보내지 않는다. 앱은 연결할 때와 [이어서 하기]/[지우기] 뒤에 목록을 다시 받는다.

### 6.2 WebSocket `/ws`
서버 → 클라이언트:
- 보드 스냅샷 틀 (2026-12-04, 13장): 연결 직후와, 서버가 보드 이벤트를 놓쳐 다시 맞출 때(이벤트 채널 `Lagged`) 서버는 지금 세션 전체를 `{"type":"board.snapshot_begin"}` → 세션마다 `session.upserted` → `{"type":"board.snapshot_end"}` 순서로 보낸다(세션이 없어도 두 표시는 온다). 클라이언트는 시작과 끝 사이의 `session.upserted`를 모았다가 끝 표시에서 세션 목록을 그것으로 통째로 바꾼다. 밀린 사이 놓친 `session.removed`가 남긴 유령 카드가 이렇게 사라진다. 틀 사이에 다른 이벤트는 끼지 않는다(같은 연결에서 차례로 보낸다).
- `session.upserted` (세션 전체 스냅샷)
- `session.removed` `{ session_id }` (owned 세션 id 바뀜, spawn 실패, 끝난 세션 지우기, 끝난 observed 세션이 30개를 넘어 오래된 것 빼기)
- `request.created` `{ session_id, request_id, tool_name, summary }` (보드에서 답할 수 있는 권한 요청만)
- `request.resolved` `{ session_id, request_id, resolution }`. `resolution`: `allow`, `deny`, `cleared`(터미널 응답·중지·종료·새 요청으로 정리), `timed_out`(타임아웃 또는 hook 연결 끊김. 터미널로 넘어감)
- `memory.changed` `{ project_id, path }`
- `artifact.copied` `{ project_id, file, dir, dest, error? }` (빌드 결과를 메인 폴더로 복사했다, M6.1 "빌드 결과 메인으로 복사"). `file`은 파일 이름, `dir`은 프로젝트 기준 폴더(`build/libs`·`target`), `dest`는 복사한 곳 전체 경로. `error`가 있으면 복사하지 못했다(대상 파일이 다른 프로그램에 잡혀 있는 등)
- `jira.notice` `{ notice: { site_id, kind: "assigned"|"mentioned", issue_key, summary, actor, excerpt?, url, key, at?, status? } }` (M6.5-J1. `at`(할당·댓글 시각)·`status`(`{ name, category }`)는 M6.5-J2). `excerpt`는 멘션 댓글 앞 80자이고 로그에 남기지 않는다. 이 이벤트의 알림에는 `read`가 없다(새 알림이라 안 읽음)
- `jira.unread` `{ count }`
- `pty.output` `{ session_id, data(base64), reset?, sizes? }`. `sizes`는 다시 그릴 출력(attach 직후 링버퍼, `reset`)에만 있고 `[{ offset, cols, rows }]`로 `data` 안에서 터미널 크기가 바뀐 곳을 알린다(4.5 "크기 기록"). `reset: true`면 클라이언트는 그 터미널 화면과 보관 출력을 지우고 `data`(서버 링버퍼 전체)부터 다시 그린다. 서버는 출력 전달이 밀려 중간 출력을 놓쳤을 때(실시간 채널 `Lagged`) 이렇게 다시 맞춘다. 보통 출력과 attach 직후 링버퍼에는 `reset`이 없다.
  - 출력 모아 보내기 (2026-12-04): 서버는 PTY가 읽은 조각마다 메시지를 만들지 않는다. 연결마다 터미널별로 아직 못 보낸 출력을 모아 두고, 그 연결의 보내기 큐(메시지 8개)에 자리가 나면 모인 것을 메시지 하나로 보낸다. 출력이 이어지는 동안은 터미널마다 5ms(Windows 타이머로는 약 15ms)에 한 번만 보내고, 모인 것이 16KB를 넘으면 기다리지 않는다. 쉬다가 온 첫 출력(키 입력 되울림)은 바로 보낸다. 클라이언트가 밀리면 메시지가 커지고 수가 준다. 못 보낸 출력이 링버퍼 크기(256KB)를 넘으면 그것을 버리고 링버퍼 전체를 `reset`으로 보낸다(놓친 것보다 큰 `reset`을 보내지 않는다). `reset`을 기다리는 동안 온 출력은 그 뒤에 붙인다. PTY가 끝나면 모인 출력을 보내고 끝낸다. 형식은 그대로 JSON + base64다(바이너리 프레임은 쓰지 않는다, 13장 2026-12-04).

클라이언트 → 서버:
- `pty.input` `{ session_id, data }`
- `pty.resize` `{ session_id, cols, rows }`
- `pty.attach` `{ session_id }` (링버퍼 내용 먼저 받기)
- `pty.detach` `{ session_id }` (그 연결의 출력 전달 멈추기, M6.7. 다시 attach하면 링버퍼부터)
- 메시지 하나(프레임 하나도)의 최대 크기는 8 MiB다(2026-12-04, 13장). 가장 큰 정상 메시지는 붙여넣기 `pty.input`이고 앱은 나눠 보내지 않는다. 넘으면 서버가 그 연결을 닫는다(클라이언트는 다시 붙는다).

---

## 7. 보안

pitwall은 프로세스를 실행하고 권한 요청에 답할 수 있다. 다음은 필수 사항이다.

1. `127.0.0.1`에만 바인딩한다. `0.0.0.0` 옵션은 만들지 않는다.
   - 포트 폴백 (2026-11-30): 설정 포트(`--port` 또는 `config.toml`, 기본 7311) bind가 `AddrInUse`(사용 중)나 `PermissionDenied`(Windows os error 10013: Hyper-V/WSL 등이 잡은 예약 포트 범위)로 실패하면 `127.0.0.1:0`(OS가 정하는 포트)으로 **한 번만** 다시 한다. 주소는 바꾸지 않는다. 그 밖의 오류는 그대로 실패. 바뀐 포트는 경고 로그로 알리고 `runtime.json`·시작 로그에 실제 포트를 쓴다. hook과 앱은 `runtime.json`의 포트만 쓰므로 고정 포트에 의존하지 않는다.
2. 서버 시작 시 256비트 랜덤 토큰을 만든다.
   - hook·앱·CLI: `~/.pitwall/runtime.json`에서 읽고 `Authorization: Bearer <token>` 헤더로 보낸다. 쿠키는 쓰지 않는다. 토큰은 시작 로그·콘솔에 출력하지 않는다(브라우저 UI를 지운 2026-12-02부터. 그 전에는 시작 URL `#token=…`으로 브라우저에 넘겼다).
   - WebSocket: 헤더를 못 붙이는 클라이언트를 위해 `Sec-WebSocket-Protocol: pitwall, <token>`도 받는다(예전 브라우저 UI가 쓰던 방식, 서버 검사는 그대로 둔다). 서버는 `pitwall`을 선택해 응답한다. URL 쿼리는 로그에 남을 수 있어 쓰지 않는다.
3. `Origin` 헤더 검사: REST와 WebSocket 모두 `http://127.0.0.1:<port>`만 허용한다. 다른 웹사이트가 localhost로 요청을 보내는 공격(DNS rebinding, CSRF)을 막는다. `Host` 헤더도 검사한다 (`127.0.0.1:<port>`만).
   - `Origin`이 없는 요청(`pitwall hook` 같은 비브라우저 클라이언트)은 허용하되 토큰은 반드시 검사한다.
   - 서버는 정적 파일을 내주지 않는다(브라우저 UI 없음). API·hook·`/ws` 밖의 경로는 404다. 그래도 브라우저가 다른 사이트에서 localhost로 보내는 요청을 막도록 Origin·Host 검사는 그대로 둔다.
4. 메모리 편집 API는 등록된 프로젝트 경로 아래의 허용된 파일(`CLAUDE.md`, `CLAUDE.local.md`, `.claude/**`의 텍스트 파일)만 다룬다. `..` 같은 경로 탈출을 막는다.
   - 파일 API(6.1 "파일 API 세부")는 읽기만 한다. 등록된 프로젝트의 worktree 안, `.git` 밖, git이 무시하지 않는 텍스트 파일만 내준다. 링크로 worktree 밖에 닿는 것도 막는다.
5. 서버 로그에 프롬프트 내용과 도구 입력을 기본으로 남기지 않는다.
6. 텔레메트리 없음.
7. 외부 접속은 앱의 업데이트뿐이다: 확인(M6.6, `api.github.com` 최신 릴리스 읽기)과, 사용자가 [업데이트]를 눌렀을 때 그 릴리스의 zip·`.sha256`·`.sig` 자산 내려받기(M6.8, `github.com/lima1016/pitwall/releases/download/…`와 그 리디렉션). 토큰·사용자 정보를 보내지 않고, 설정 `update_check`를 끄면 사용자가 [지금 확인]을 누르기 전에는 접속하지 않는다. sha256·서명 검증은 앱이 한다(9장 "코드 서명"의 "업데이트 서명").
8. 연결된 계정(M6.5)의 외부 접속은 **서버**가 사용자가 등록한 주소로만 한다. 규칙은 7.3. 앱은 여전히 `127.0.0.1`(과 7항의 업데이트)에만 접속한다.

### 7.1 Flutter 데스크톱 클라이언트 인증 (M5)

서버는 바꾸지 않는다. Flutter 앱은 브라우저가 아니라 `pitwall hook`과 같은 "Origin 없는 비브라우저 클라이언트"로 들어간다. 아래는 `crates/pitwall-cli/src/server/auth.rs`의 `guard`와 `ws.rs`를 기준으로 한 설명이다.

- **토큰 출처**: `runtime.json`을 읽는다. 위치는 `pitwall_core::paths::pitwall_home()`과 같은 규칙이다. `PITWALL_HOME` 환경 변수가 있고 비어 있지 않으면 `<PITWALL_HOME>/runtime.json`, 아니면 `%USERPROFILE%\.pitwall\runtime.json`. 내용은 `{ port, token, pid }`. 파일이 없거나 JSON이 깨졌거나 `port`/`token`이 없으면 "서버가 실행 중이 아닙니다" 상태다.
- **토큰 보관**: 메모리(연결 객체의 필드)에만 둔다. 디스크·설정·클립보드에 쓰지 않고, 로그·오류 메시지·화면에 절대 출력하지 않는다 (`toString`에도 넣지 않는다). 서버를 다시 띄우면 토큰이 바뀌므로 재연결할 때마다 `runtime.json`을 다시 읽는다.
- **접속 주소**: 항상 `http://127.0.0.1:<port>`, `ws://127.0.0.1:<port>/ws`. `runtime.json`에 다른 호스트가 있어도 쓰지 않는다(호스트 필드는 없다). `localhost`도 쓰지 않는다 (아래 Host 검사).
- **Host 검사** (`guard`: `Host`가 정확히 `127.0.0.1:<port>`여야 함, 아니면 403): `dart:io`의 `HttpClient`와 `WebSocket.connect`는 요청 URI에서 `Host`를 만든다. 기본 포트(80)가 아니면 `<host>:<port>` 형태라, `127.0.0.1:<port>`로 접속하면 그대로 `Host: 127.0.0.1:<port>`가 간다. `localhost`로 접속하면 `Host: localhost:<port>`가 되어 403이므로 쓰지 않는다. 앱은 `Host`를 직접 덮어쓰지 않는다.
- **Origin 검사** (`guard`: `Origin`이 있으면 `http://127.0.0.1:<port>`여야 함, 없으면 통과): `dart:io` `HttpClient`와 `WebSocket.connect`는 `Origin`을 스스로 붙이지 않는다. 앱도 붙이지 않는다. 그래서 `pitwall hook`처럼 "Origin 없음 → 토큰만 검사" 경로로 들어간다 (13장 "Origin 없는 요청은 토큰만 검사").
- **토큰 전달**: REST와 `/ws` 모두 `Authorization: Bearer <token>` 헤더다. `has_token`은 경로와 상관없이 Bearer를 먼저 보므로 `/ws`도 이 헤더로 통과한다. 브라우저와 달리 `dart:io` `WebSocket.connect(url, headers: …)`는 헤더를 붙일 수 있어 `Sec-WebSocket-Protocol`에 토큰을 싣지 않는다 (업그레이드 응답에 프로토콜이 되돌아오지 않게, 하위 프로토콜은 요청하지 않는다. 서버의 `ws.protocols(["pitwall"])`는 클라이언트가 요청하지 않으면 아무것도 고르지 않고 업그레이드한다).
- **검증**: M5.1 테스트에서 가짜 `HttpServer`로 앱이 실제로 보내는 헤더를 받아 `Host == 127.0.0.1:<port>`, `Origin` 없음, `Authorization == Bearer <token>`, `/ws`에 토큰이 든 `Sec-WebSocket-Protocol` 없음을 고정한다. 실제 서버(`PITWALL_HOME`을 임시 폴더로 둔 `pitwall serve`)에 붙는지는 수동 시나리오로 한 번 더 본다.
- 401(토큰 틀림: 서버가 다시 떠서 토큰이 바뀐 경우 등)이나 403을 받으면 `runtime.json`을 다시 읽어 재시도한다. 응답 본문은 화면에 그대로 보여 주지 않는다 (토큰이 들어갈 일은 없지만 원칙상 상태 코드만 보인다).

### 7.3 연결된 계정의 외부 접속 (M6.5, #37)

설계 원문: `docs/superpowers/specs/2026-12-01-m6-5-connected-accounts-design.md`.

- **누가**: 서버(`pitwall-core::accounts`)만. GitHub은 `gh` CLI가 접속하고 pitwall은 GitHub 토큰을 갖지 않는다. GitLab·Jira는 서버가 ureq로 접속한다.
- **어디로**: 등록된 `base_url`의 호스트·포트뿐. 리디렉트를 따라가지 않는다(3xx → `redirect`, 토큰이 다른 호스트로 가지 않게). `base_url`은 경로를 포함할 수 있고 끝 `/`를 지운다. 쿼리·프래그먼트가 있으면 거절.
- **언제**: 사용자가 연결된 계정 화면을 열 때(마지막 확인이 10분보다 오래된 계정만), [다시 확인]·[추가]·[토큰 바꾸기]를 누를 때만. 서버 시작·타이머·백그라운드에서는 접속하지 않는다.
- **http**: 기본 거절(`http_insecure`). 사용자가 추가 대화상자에서 "암호화 안 된 연결 허용(사내망 전용)"을 체크했을 때만 저장하고 목록에 경고를 표시한다.
- **인증서·프록시**: TLS는 native-tls(Windows는 SChannel)라 Windows 인증서 저장소의 회사 루트 인증서를 그대로 믿는다. 프록시는 `HTTPS_PROXY`/`HTTP_PROXY`/`NO_PROXY` 환경 변수(ureq `Proxy::try_from_env`). Windows 시스템 프록시 설정은 읽지 않는다.
- **제한**: 연결 5초, 전체 10초, 응답 본문 256 KiB, 동시 확인 4개(블로킹 작업이 permit을 쥐어 요청이 취소돼도 넘지 않는다), 같은 계정 확인이 돌고 있으면 그 결과를 기다린다. 토큰을 바꾸면 그 전에 시작한 확인 결과는 버린다. 앱은 이 요청들을 45초까지 기다린다.
- **저장 순서**: 토큰을 자격 증명 관리자에 먼저 쓰고 성공하면 목록에 넣는다. `accounts.json`은 저장 락 안에서 그때의 목록을 쓴다(동시 저장이 섞이거나 오래된 목록으로 덮이지 않는다). 토큰을 바꾸는 동안 연결 해제됐으면 방금 쓴 토큰을 지운다. 같은 계정 판단은 `login`(바뀌지 않는 식별자)으로 한다.
- **확인 요청**:

| provider | 요청 | 인증 | 사용자 식별자(`login`) / 표시 이름 |
|---|---|---|---|
| GitLab | `GET <base>/api/v4/user` | `PRIVATE-TOKEN: <token>` | `username` / 같음 |
| Jira Cloud | `GET <base>/rest/api/3/myself` | Basic `email:API 토큰` | `accountId` / `displayName` |
| Jira Server/DC | `GET <base>/rest/api/2/myself` | `Bearer <PAT>` (Jira 8.14+) | `name` / `displayName` |
| GitHub | `gh auth status --json hosts --active` (절대 `--show-token` 없이) | `gh` 로그인 | 호스트별 `login` |

- **오류 코드**: `unauthorized`(401/403), `unreachable`(DNS·접속 거부·시간 초과), `tls`, `not_found`(404), `redirect`, `http_insecure`, `unsupported_os`, `login_mismatch`, `other`(그 밖, 본문 초과 포함). Jira 작업 공간(M6.5-J2)은 여기에 `bad_request`(400, 잘못된 `:key`·페이지 토큰·댓글 조각·전환 id), `jql`(400, `message`는 Jira 문구 첫 줄 200자), `needs_screen`(422), `unknown_result`(504)을, M6.5-J3 팀 현황은 `too_many`(422, 범위가 500개 넘음)·`no_active_sprint`(404)를 더하고, 없는 `:site`는 404 `not_found`, Jira 401·403은 401, 그 밖 Jira·연결 오류는 502로 준다.
- **토큰**: 요청 본문으로 한 번 받아 확인 → 자격 증명 관리자에 쓰고 버린다. 확인할 때마다 자격 증명 관리자에서 읽어 요청 하나에만 쓴다. 로그·tracing·응답·오류 문자열에 넣지 않는다(`Secret` 타입의 `Debug`는 `***`). Windows가 아니면 `unsupported_os`.
- **주기 확인 예외 (Jira 알림, M6.5-J1)**: 연결된 계정 중 Jira만, 다음이 모두 맞을 때 서버가 주기적으로 묻는다: Jira 계정 1개 이상, 알림 켬(`jira_notify.json`), `/ws` 클라이언트 1개 이상(앱이 꺼져 있으면 묻지 않는다). 간격 1·5·15분(기본 5). 한 번에 사이트마다 할당 검색 1번(최대 50, `expand=changelog`), 멘션 후보 검색 1번(최대 20), 후보가 있을 때만 이슈마다 댓글 1번(최대 10). 시간 조건은 서버 시간대 문제를 피하려고 상대 시간 `-<분>m`(지난 확인 이후 + 1분 겹침)만 쓴다. 429면 그 사이트는 두 주기 건너뛰고, 실패해도 재시도 루프 없이 다음 주기를 기다린다. API: Cloud `/rest/api/2/search/jql`(예전 `/search`는 제거 중, CHANGE-2046), Server/DC `/rest/api/2/search`, 댓글 `/rest/api/2/issue/{key}/comment?orderBy=-created`. Cloud도 v2를 써서 멘션이 wiki 표기(`[~accountid:<id>]`, Server는 `[~<name>]`)로 온다. 출처: Jira Cloud OpenAPI `swagger.v3.json`, Jira Server REST 9.12
- **PR/MR과 CI (M6.5-3) · 이슈 목록 (M6.5-2)**: 크게 보기에서 탭을 열 때(같은 탭 1분 안에는 다시 묻지 않음)·↻·새 세션 창 [이슈에서]를 열 때만 묻는다. 타이머 없음. 쓰기는 `git push`(사용자 git 인증, `--force` 없음)와 PR/MR 만들기 두 가지이고 누를 때 한 번만 보낸다. 자세한 요청은 9장 M6.5-3.
- **Jira 작업 공간 (M6.5-J2, spec `2026-12-02-jira-workspace-design.md` 5장)**: 앱의 Jira 화면이 열려 있을 때, 사용자가 목록을 고르거나 누를 때만 묻는다. 타이머·자동 새로고침 없음. 값 목록(프로젝트·상태·유형·우선순위)·즐겨찾기 필터는 사이트마다 서버 메모리 30분 캐시. **쓰기는 두 가지뿐**: 상태 전환(`POST /issue/{key}/transitions`)과 댓글(`POST /issue/{key}/comment`, 멘션은 서버가 조각 목록을 wiki 표기 `[~accountid:<id>]`/`[~<name>]`로 만든다, id는 `[A-Za-z0-9:._@-]{1,128}`만). 쓰기는 사용자가 누를 때 한 번만 보내고 서버·앱 모두 다시 보내지 않는다(시간 초과면 `unknown_result`로 알리고 목록만 다시 받는다). 쓰기 요청 본문 64 KiB 상한. 댓글 본문·JQL은 로그에 남기지 않는다. Cloud 검색 `/rest/api/2/search/jql`(nextPageToken, 전체 개수 없음), Server `/rest/api/2/search`(startAt, total). 멘션 후보 `/rest/api/2/user/viewissue/search`(Cloud `query`, Server `username`). 출처는 spec 9장

### 7.2 앱이 서버를 띄우고 끌 때 (M5.1+, 9장)

앱은 프로세스를 실행하고 끌 수 있게 된다. 다음을 지킨다.

- **살아 있는 서버 판정**: `runtime.json`의 포트로 `GET http://127.0.0.1:<port>/api/health`를 그 토큰으로 보낸다(타임아웃 1.5초). 200이고 본문 `pid`가 `runtime.json`의 `pid`와 같아야 살아 있다. 접속 거부·타임아웃·401/403·pid 다름·본문 깨짐은 모두 "죽은 파일"이다. 앱은 이 파일을 지우지 않는다(서버 소유, 5장). 새 서버가 덮어쓴다.
- **실행 파일 경로 검증**: 후보는 아래 순서로 보고 처음 통과한 것을 쓴다. 하드코딩한 개발 경로는 없다.
  1. 앱 exe(`Platform.resolvedExecutable`)와 같은 폴더의 `pitwall.exe`
  2. 앱 설정 `%APPDATA%\pitwall\app_settings.json`의 `server_exe` (8.1 "저장"과 같은 파일)
  3. `PATH`의 각 폴더 아래 `pitwall.exe`
  - 통과 조건: 절대 경로, 파일 이름이 정확히 `pitwall.exe`(대소문자 무시), 일반 파일로 존재. `PATH`의 상대 경로 항목(`.` 등, 현재 폴더 바꿔치기)은 건너뛴다. `server_exe`가 조건에 안 맞으면 무시하고 다음 후보로 간다.
  - 못 찾으면 실행하지 않고 "서버 실행 파일을 찾을 수 없습니다"와 본 위치 목록, `server_exe` 설정 안내를 보인다.
- **실행**: `"<pitwall.exe>" serve --no-open`, `ProcessStartMode.detached`(Windows `DETACHED_PROCESS`: 콘솔 창 없음, 앱이 꺼져도 살아 있다), 셸을 거치지 않는다(`runInShell: false`, 인자는 고정 값뿐). 작업 폴더는 실행 파일 폴더. 환경 변수는 앱의 것을 물려준다(`PITWALL_HOME` 포함). 서버는 늘 그렇듯 `127.0.0.1`에만 바인딩하고, 앱도 `127.0.0.1`에만 접속한다 (7.1).
- **시작 대기**: 200ms마다 `runtime.json`을 읽어 `pid`가 방금 띄운 프로세스 pid와 같고 health를 통과하면 연결한다. 최대 15초. 그 전에 프로세스가 사라지면 바로 실패로 본다. 다른 서버가 이미 떠 있으면 새 서버는 `server.lock`을 못 잡고 곧바로 끝난다(5장). 예전 health 확인 때와 같이 "먼저 죽음"으로 보인다. 토큰은 지금처럼 메모리에만 둔다.
- **끌 때 확인**: 앱은 **이번 실행에서 자기가 띄운 서버만** 끈다. 끄기 직전에 (a) health 응답 `pid`가 띄운 pid와 같고 (b) 런너 채널 `processImageName`(아래 "자식 프로세스 창")으로 본 그 pid의 이미지 이름이 `pitwall.exe`일 때만 `Process.killPid`(TerminateProcess)로 끈다. 하나라도 어긋나면 아무것도 죽이지 않는다. 강제 종료라 `runtime.json`이 남지만 위 판정으로 무시된다.
- **세션 보호**: 앱이 띄운 서버라도 살아 있는 owned 세션(`starting`/`working`/`needs_permission`/`needs_input`/`idle`/모르는 상태)이 있으면 사용자 확인 없이 끄지 않는다. 세션 목록을 서버에서 다시 받지 못해 0개임을 확인할 수 없으면 서버를 끄지 않고 둔다. observed 세션은 서버가 꺼져도 hook이 조용히 끝나므로(4.2) 세지 않는다. 기다리던 권한 요청은 결정 없이 터미널로 넘어간다(4.4).
- **자식 프로세스 창** (2026-11-30): 앱이 띄운 서버는 콘솔이 없다(`DETACHED_PROCESS`). 콘솔 없는 프로세스나 GUI 앱이 콘솔 프로그램(`git.exe`, `cmd.exe`, `tasklist.exe` 등)을 실행하면 Windows가 새 콘솔 창을 만들어 잠깐 보였다 사라진다. 그래서 서버·CLI는 자식 프로세스를 항상 `pitwall_core::process::command`로 만들고, 이 함수는 Windows에서 `CREATE_NO_WINDOW`(0x08000000)를 건다. 테스트 코드도 `Command::new`를 직접 쓰지 않는다. claude PTY는 `portable_pty`의 ConPTY로 띄우므로(`std::process::Command`가 아님) 해당 없다. 앱은 콘솔 프로그램을 실행하지 않는다: pid의 이미지 이름은 `tasklist` 대신 런너 채널 `pitwall/desktop`의 `processImageName {pid}`(`OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION)` + `QueryFullProcessImageNameW`, 이미 끝난 프로세스면 null)로 받는다.

---

## 8. 화면 (UI)

> 2026-12-02: 브라우저 UI(`web/`)를 지웠다(13장). 이 절(8.1 앞)은 웹 UI 때 정한 화면 규칙의 기록이고, 앱(8.1)이 "웹과 같다"고 가리키는 기준으로 남겨 둔다. 지금 화면은 8.1을 따른다.

목업 기준: 3단 레이아웃.

- **상단 바**: 입력 대기, 작업 중, 완료 개수. [+ 새 세션]
- **왼쪽**: [프로젝트 추가] 버튼(아이콘, 아래 "프로젝트 추가 창")이 PROJECTS 섹션 맨 위("전체 세션" 위)에 있고, 그 아래로 프로젝트 목록(세션 수, 대기 배지, 상태별 점), "나를 기다리는 세션" 목록
  - 개별 프로젝트 줄에는 살아 있는 세션의 상태 종류별로 색 점 하나와 개수를 이름 옆에 보여 준다(`working`/`starting`/`needs_permission`/`needs_input`/`idle`, 색은 `StatusBadge`와 같은 변수). 상태 종류별로 하나씩만 찍어 세션이 많아도 한 줄에 들어가고, 점 옆 숫자와 `title`/`aria-label`("작업 중 2")로 색만으로 구분하지 않게 한다. "전체 세션"과 "미분류" 줄은 기존 숫자 배지만 쓴다.
  - 끝난 세션도 개수로 보인다. 살아 있는 상태 점들 뒤에 `done`(`ended`+`stopped`, 옅은 회색 체크 느낌)과 `failed`(빨강) 점을 붙인다. 한 줄에 들어가게 종류별 하나씩만 찍는다. 줄에 마우스를 올리면 `title`에 상태별 개수 전체를 적는다(예: "working 1 · done 2 · failed 1"). 줄 오른쪽의 숫자 배지는 살아 있는 세션 수 그대로다.
- **가운데**: 세션 카드 그리드. 카드는 이름, 프로젝트, 브랜치, 상태, 최근 활동을 보여 준다.
  - `needs_permission`: 도구와 명령 요약, [허용] [거부]
  - `needs_input`: Claude 메시지. owned 세션이면 답장 입력칸, observed 세션이면 "IDE 터미널에서 답하세요" 안내
  - 카드 제목을 누르면 크게 보기. 카드의 빈 곳(본문 아무 데나)을 눌러도 같다. 카드 안의 버튼·링크([허용] [거부], [세션 중지], [×], 프로젝트 등록)는 자기 동작만 하고 크게 보기를 열지 않는다. 키보드는 기존 제목 버튼(Tab, Enter/Space)이 맡고 카드 자체는 포커스를 받지 않는다. owned 세션은 xterm.js 터미널이 열린다.
- **크게 보기**: 위쪽에 다른 세션으로 바로 가는 버튼 줄, [← 전체 보기], [세션 중지]
  - 끝난 상태(`ended`/`failed`/`stopped`) 카드에만 [×] 지우기 버튼. `DELETE /api/sessions/:id`를 부르고, 카드는 서버의 `session.removed`로 사라진다. 살아 있는 세션에는 버튼이 없다. 예외: `stale` 표시가 붙은 observed 세션은 끝나지 않았어도 [×]가 있다(서버 지우기 규칙과 같다, 2.1. owned는 끝나야 한다, 13장 2026-12-04).
  - **중지하면 카드도 사라진다**: [세션 중지]를 누른 세션은 `App`의 "자동 지우기 대기" 목록(sessionKey 집합)에 들어간다. 서버에서 그 세션이 터미널 상태(`stopped`/`ended`/`failed`)로 바뀐 `session.upserted`가 오면 그때 `DELETE`를 자동으로 부른다(stop 응답 직후에 부르면 아직 터미널 상태가 아니라 거절될 수 있어서 상태 변화를 본다). 중지 확인창에 "카드도 함께 사라진다"고 알린다. stop 요청이 실패하면 대기 목록에서 뺀다. 자동 지우기가 실패하면(네트워크 등) 오류 배너만 띄우고 카드는 남아 기존 [×]로 지울 수 있다. 사용자가 중지를 누르지 않고 스스로 끝난 세션은 결과를 볼 수 있게 자동으로 지우지 않는다. 크게 보기로 보던 세션이 지워지면 보드로 돌아가고, 분할 보기에서는 그 칸만 빠진다.
  - **같은 프로젝트 탭**: 위쪽 탭 줄은 지금 보는 세션과 같은 프로젝트(`project_id`가 같은 것, 미분류는 미분류끼리)의 세션만 보이고, 맨 앞에 프로젝트 이름(미분류면 "미분류")을 작은 라벨로 붙인다. `Alt+→` / `Alt+←`로 그 탭 줄의 다음/이전 세션(끝에서 돌아감)으로 간다. `Ctrl+Tab`은 브라우저가 가로채서 쓰지 않는다. `j`/`k`와 같은 규칙이라 입력칸·터미널(xterm의 textarea)에 포커스가 있으면 무시한다(터미널에서 Alt+화살표는 단어 이동으로 쓰인다). 크게 보기에서만 동작하고 분할 보기에서는 끈다. 탭 버튼 `title`에 단축키 힌트를 적는다. `j`/`k`(대기 세션 이동)는 그대로다. 브라우저의 뒤로/앞으로 가기도 `Alt+←/→`이므로 크게 보기에서 이 키는 `preventDefault`로 막는다.

**디자인 톤.** Linear 풍 다크 전용 테마다. 표면은 `--bg` → `--panel` → `--surface` → `--surface-hover` 네 단계 밝기로 깊이를 표현하고, 그림자는 쓰지 않는다. 테두리와 버튼·카드 배경은 반투명 흰색(`--line`, `--fill`)이다. 보라 계열(`--brand` 버튼 배경, `--accent` 링크·활성)은 CTA와 활성 상태에만 쓴다. 폰트는 Inter(본문 400, 강조 510, 제목·활성 590, 700 금지), 세션 코드·브랜치·경로·해시·명령 미리보기는 JetBrains Mono다. 모든 값은 `web/src/index.css`의 `:root` 변수에 모여 있다.
**아이콘 시스템.** 외부 아이콘 라이브러리 없이 `web/src/components/Icon.tsx` 하나에 직접 그린 SVG를 둔다. 24x24 viewBox, `stroke="currentColor" fill="none" strokeWidth="1.6"`, 둥근 끝(round cap/join)으로 통일하고 크기(기본 16px)만 prop으로 받는다. 색은 부모의 글자색을 그대로 물려받는다. 아이콘은 `aria-hidden`이라 시각 장식일 뿐이고, 버튼의 접근성 이름은 기존 `aria-label`/`title`이 그대로 맡는다. 텍스트 문자(▶ ⋯ × +)나 이모지를 아이콘 대용으로 쓰지 않는다.
**빈 상태.** 텅 빈 화면은 `web/src/components/EmptyState.tsx`로 통일한다. 흐린 아이콘(48px), 제목 한 줄, 설명 한두 줄, 선택적 행동 버튼을 가운데 정렬한다. 세션 없는 보드, 사용량 없는 프로젝트 카드, 메모리 파일 없는 패널에 쓴다.
**밀도와 간격.** 간격은 8px 배수 스케일(8/16/24/32, 필요할 때만 4)을 쓴다. 로고는 기하학적 워드마크 SVG + `pitwall` 글자, 언어 전환은 pill 안에 두 옵션이 든 세그먼트 컨트롤 하나, 스크롤바는 얇고 어두운 테마 전용 스타일이다.
**대시보드 비용 표기.** 비용은 Claude Code가 "API로 썼다면"으로 환산해 로그에 남긴 값이라 정액제(Max 등) 사용자의 실제 청구액이 아니다. 비용 제목 옆에 "(API 환산, 참고용)" 안내를 붙이고, 토큰(입력/출력/캐시) 숫자를 비용과 같은 비중의 큰 숫자로 보여 준다.
- **분할 보기** (여러 세션을 나란히 본다. Orca의 Split Anything 참고). 백엔드 변경 없이 `web/`만 바꾼다. `PtyHub`는 이미 tag별로 구독을 여러 개 받으므로 터미널 여러 개를 동시에 마운트하면 각자 독립적으로 attach된다.
  - **고정(pin)**: 크게 보기 위쪽 세션 탭마다, 그리고 세션 카드에 [분할 보기에 추가] 아이콘 버튼(`columns` 아이콘, `aria-pressed`)이 있다. 누르면 그 세션이 고정 목록(`App`의 `pinnedKeys`, `sessionKey` 배열, 고정한 순서)에 들어가고, 다시 누르면 빠진다. 고정은 **최대 4개**다. 4개가 차면 아직 고정 안 된 세션의 버튼은 `disabled`가 되고 `title`로 이유("분할 보기는 최대 4개…")를 보여 준다. 이미 고정된 세션의 버튼은 4개일 때도 눌러서 뺄 수 있다.
  - **화면**: 살아 있는 고정 세션이 1개 이상이면 보드/크게 보기 대신 `SplitView`가 가운데 영역을 채운다. 레이아웃은 CSS grid: 1개 = 한 칸, 2개 = 가로 2분할, 3~4개 = 2x2(3개면 마지막 칸이 아래 줄을 가로로 다 채운다). 대시보드 보기가 우선이라 [대시보드]를 누르면 그대로 대시보드가 보인다. 오른쪽 메모리/Git 패널과 키보드 단축키(`j`/`k`/`a`/`d`)는 분할 보기에서는 쓰지 않는다(단축키 대상이 화면에 보이지 않을 수 있어 실수로 답하는 일을 막는다. 답은 칸 안의 버튼으로 한다).
  - **칸**: 작은 머리줄(세션 이름, 상태 뱃지, [고정 해제], owned면 [세션 중지])과 그 아래 본문. owned 세션은 `Terminal`(`key={tag}`, 칸마다 독립), observed 세션은 크게 보기와 같은 안내(IDE 터미널에서 답하세요). 권한 요청이 답할 수 있는 상태면 칸 안에 [허용] [거부]가 보인다(`PermissionBlock`, 카드·크게 보기와 같은 컴포넌트). [고정 해제]는 그 칸만 뺀다. 마지막 칸을 빼면 원래 화면(보드나 크게 보기)으로 돌아간다.
  - **고정에서 자동으로 빠지는 경우**: 세션이 `session.removed`로 사라지거나 끝난 상태(`ended`/`failed`/`stopped`)가 되면 고정에서 뺀다. 단, owned 세션은 첫 hook에서 id가 바뀌며 `removed`와 `upserted`가 따로 오므로(4.5) 그 사이에 잠깐 목록에 없다고 고정을 풀지 않는다(tag로 이어진다).
  - **더 넣기**: 분할 보기 위쪽에도 고정되지 않은 세션 줄([분할 보기에 추가] 버튼)이 있어, 분할 보기를 벗어나지 않고 칸을 늘릴 수 있다.
  - **4개 제한의 이유**: 칸마다 xterm.js 인스턴스(캔버스/DOM 렌더러와 최대 256KB 출력 버퍼)와 PTY 구독이 하나씩 붙는다. 같은 `/ws` 연결로 모든 출력이 들어오고 브라우저가 칸마다 그려야 하므로, 여러 개를 동시에 띄우면 CPU와 메모리 부담이 커지고 칸 하나가 읽을 수 없을 만큼 작아진다. 2x2면 일반 모니터에서 터미널로 쓸 수 있는 크기가 남는 한계라 4로 정했다. 실측으로 더 늘릴 수 있다는 근거가 생기면 `session.ts`의 `MAX_PINNED` 한 곳만 고친다.
- **프로젝트 추가 창**: 사이드바 하단의 경로 입력 폼을 없애고, [프로젝트 추가] 버튼이 작은 대화상자(`role="dialog"`)를 연다. 경로를 타이핑하는 것이 아니라 고르는 방식이 주가 된다.
  - 열 때 `GET /api/discover`를 부른다. 결과는 검색 가능한 목록이다. 위쪽 검색 칸에 입력하면 이름이나 경로(대소문자 무시, 부분 일치)로 거른다. 항목을 누르면 그 경로로 `POST /api/projects { path }`를 보내 바로 등록하고 창을 닫는다. 등록에 실패하면(409 등) 창 안에 서버 오류를 그대로 보여 준다.
  - 불러오는 중에는 "찾는 중…", 후보가 없으면 `EmptyState`(직접 입력 안내), 검색 결과가 없으면 그 안내를 보여 준다. 탐색 요청이 실패하면 오류를 보이고 직접 입력은 계속 쓸 수 있다.
  - 자동 탐색에 없는 폴더를 위해 목록 아래에 "경로 직접 입력"을 접어 둔다(`<details>`). 펼치면 경로 입력칸과 [추가]가 있고 동작은 이전 폼과 같다.
  - Esc나 [닫기]로 닫는다.
- **오른쪽 패널**: 프로젝트 하나의 [메모리] [Git] 탭. 프로젝트 줄 [⋯] 메뉴의 "메모리/Git 보기"로 명시적으로 열 때만 보인다. 프로젝트 이름을 눌러 세션 목록을 거르는 동작(필터)과는 별개의 상태다. 보드(전체 보기) 옆에만 보이고 크게 보기와 대시보드에서는 숨긴다.
  - 패널이 열려 있을 때 다른 프로젝트의 "메모리/Git 보기"를 누르면 그 프로젝트로 바뀐다. 패널 머리의 [닫기] 버튼으로 닫는다. 열린 프로젝트를 등록 해제하면 함께 닫힌다.
  - 메모리: 파일 목록(건너뛴 파일은 이유와 함께), 고른 파일 편집, [저장] [되돌리기]. 저장은 편집을 시작한 내용의 해시를 `base_hash`로 보낸다.
  - 409 충돌: 덮어쓰지 않는다. "다른 곳에서 바뀌었다" 안내와 최신 내용을 보여 주고, 사용자가 [최신 내용 불러오기](내 수정 버림) 또는 [그래도 내 내용으로 저장](최신 해시로 다시 저장)을 고른다.
  - `memory.changed`를 받으면 목록을 다시 읽고, 마지막으로 본(또는 직접 저장한) 해시와 다른 파일에 "방금 변경됨"을 붙인다. 내가 저장해서 생긴 이벤트는 해시가 같아 표시되지 않는다. 저장 요청 중에 온 이벤트는 저장 응답의 해시와 비교한다. 표시는 그 파일을 열면 지운다.
  - 편집하지 않은 파일은 최신 내용으로 바로 바뀐다. 편집 중인 파일은 내 수정을 그대로 두고 "방금 변경됨"만 띄운다.
  - Git: 현재 브랜치(detached면 표시), 변경 파일 수, worktree 목록, 최근 커밋 10개, [새로고침]. 실패(422)는 git 오류를 그대로 보여 준다.
- **프로젝트 줄 액션**: 기본 상태의 줄에는 이름과 세션 개수 배지만 보인다. 마우스를 올리거나 키보드 포커스가 가면(터치 화면은 항상) 오른쪽에 [▶]와 [⋯]가 부드럽게 나타난다. [⋯]는 작은 메뉴(`role="menu"`)를 열고, 항목은 "메모리/Git 보기", "새 worktree로 세션 시작…", "등록 해제"다. 메뉴는 한 번에 하나만 열리고, 항목을 고르거나 바깥을 누르거나 Esc를 누르면 닫힌다(Esc는 포커스를 [⋯]로 돌려준다). 버튼의 aria-label은 이전과 같다.
- **프로젝트별 새 세션**: [⋯] 메뉴의 "새 worktree로 세션 시작…"(→ 2026-12-03 "새 세션"). 그 프로젝트를 고른 상태로 새 세션 창을 연다.
- **프로젝트에서 바로 시작**: 줄의 [▶] 버튼. 창 없이 `POST /api/sessions { project_id, location: "main_folder" }`(첫 지시 없음)를 보내고, 성공하면 새 세션의 크게 보기를 연다.
  - 보내는 중에는 그 줄의 [▶]를 막는다. 실패하면 사이드바 프로젝트 목록 아래에 서버 오류를 그대로 보여 준다(예: git 저장소가 아님).
- **새 세션 창**: 프로젝트, 작업 위치(새 worktree / 기존 worktree / 메인 폴더), 브랜치, 첫 지시, 실행될 명령 미리보기
  - 새 worktree인데 브랜치 칸이 비어 있으면 창을 열 때와 새 worktree를 고를 때 `session-YYYYMMDD-HHMMSS`(브라우저 현지 시각)를 채운다. 사용자가 고칠 수 있고, 검사(비어 있으면 안 됨, 공백 없음, 서버의 `git check-ref-format`)는 그대로다.
  - 기존 worktree는 M2에서 경로를 직접 입력받는다. worktree 목록은 M4의 `/api/projects/:id/git`이 생기면 고르기로 바꾼다. 서버가 `git worktree list`로 검증한다 (4.6).
  - 만들고 나면 새 세션의 크게 보기(터미널)를 바로 연다.
- **크게 보기와 터미널**: owned 세션은 `origin.tag`로 식별한다. 첫 hook에서 `session_id`가 바뀌어도 같은 화면과 같은 터미널을 유지한다.
  - 브라우저는 `pty.*`를 tag로 보낸다. 연결 하나에서 터미널마다 `pty.attach`는 한 번만 보내고, 받은 출력은 브라우저가 터미널마다 최대 256KB 보관한다. 화면을 오가면 보관한 출력을 다시 그린다.
  - 연결이 끊겼다가 다시 붙으면 보관한 출력을 버리고 터미널을 지운 뒤 다시 attach한다 (서버 링버퍼로 복원).
- **알림**: 브라우저 Notification API. `needs_permission`, `needs_input` 때. 탭 제목에 대기 수 표시 (`(2) pitwall`)
  - 세션 상태가 대기 상태로 **바뀔 때** 한 번만 알린다. 같은 상태가 다시 와도(스냅샷, 재연결) 다시 알리지 않는다.
  - 보드 창에 포커스가 있으면 알리지 않는다 (이미 보고 있다). 처음 열 때 이미 대기 중인 세션도 그래서 알리지 않는다.
  - 알림 권한은 사용자의 첫 클릭이나 키 입력 때 한 번 요청한다 (Firefox 등은 사용자 동작 없이 요청을 막는다). 거부되거나 API가 없으면 조용히 포기한다.
- **권한 승인 UI (M3)**: 카드와 크게 보기 둘 다. `request_id`가 있을 때만 [허용] [거부]. 없으면 "터미널에서 답하세요" 안내만. [거부]를 누르면 사유 입력칸(선택)이 열린다. 요청 중에는 버튼을 막고, 실패(404 등)는 오류 배너로 보여 준다.
- **키보드 단축키 (M3)**: 텍스트 입력 중(입력칸, xterm 포함)이나 Ctrl/Alt/Meta를 누른 상태, 새 세션 창이 열려 있을 때는 동작하지 않는다.
  - `j` / `k`: 다음 / 이전 대기 세션 선택 (크게 보기에서는 그 세션으로 이동)
  - `a`: 선택한 세션의 권한 요청 허용. `d`: 거부(사유 없이). 사유를 쓰려면 [거부] 버튼을 쓴다.
  - Enter는 쓰지 않는다. 버튼에 포커스가 있을 때 Enter가 그 버튼을 누르는 기본 동작과 겹쳐 실수로 허용할 수 있다.

- **보드/대시보드 전환**: 상단 바에 [보드] [대시보드] 토글(`aria-pressed`)이 있다. [대시보드]를 누르면 가운데 영역이 대시보드로 바뀌고 [보드]를 누르면 돌아온다.
  - **보던 세션으로 돌아가기**: 크게 보기 중에 [대시보드]로 오면 보던 세션(`focusKey`)은 그대로 남는다. 이때 상단 바에 "← 〈세션 이름〉(으)로 돌아가기" 칩이 보이고, 누르면 `onViewChange('board')`로 그 세션의 크게 보기로 바로 돌아간다. 보던 세션이 없거나 보드 화면이면 칩은 없다. 대시보드에서 사이드바의 프로젝트(필터)를 고르거나 새 세션을 만들면 보드로 돌아간다.
- **사용량/비용 대시보드**: 등록된 모든 프로젝트를 한눈에 본다 (3.3, 6.1). 새 집계 API는 없고, 프로젝트마다 `GET /api/projects/:id/usage`를 따로 불러 브라우저에서 합친다. (→ M6.9에서 토큰·비용 화면을 뺐고, 사용량 API는 2026-12-02에 지웠다)
  - 상단 요약: 전체 세션 상태 개수(입력 대기·작업 중·완료. 상단 바와 같은 분류)와 총 비용(불러온 프로젝트의 `total_cost_usd` 합).
  - 프로젝트 카드: 이름, 세션 상태 개수, 총 비용, 모델별 비용 표(비용이 큰 상위 3개, 나머지는 "외 N개"), 토큰 합계(입력·출력·캐시 읽기·캐시 쓰기).
  - 형식: 비용은 `$1,234.50`처럼 소수점 2자리, 토큰은 `1,234,567`처럼 천단위 구분.
  - 불러오는 중에는 카드마다 "불러오는 중…". 트랜스크립트가 없는 프로젝트는 200 빈 결과라 0으로 보여 준다. 요청이 실패한 프로젝트만 카드에 오류를 보이고 총합에서는 뺀다 (요약에 "일부 프로젝트는 불러오지 못해 합계에서 빠졌습니다" 표시). [새로고침] 버튼으로 다시 부른다.
  - 디자인은 기존 다크 테마 변수(`--panel`, `--fill`, `--line`, `--accent` 등)만 쓴다.
  - **시각화** (외부 차트 라이브러리 없이 SVG로 직접 그린다. 막대가 그려질 때 폭 transition 정도만 쓰고 `prefers-reduced-motion`이면 끈다):
    - 상단 요약에 전체 세션 상태 분포를 가로 스택 막대로 보여 준다 (입력 대기 / 작업 중 / 완료, 기존 상태별 색 변수 재사용). 세션이 없으면 그리지 않는다. 같은 개수를 텍스트로도 쓴다 (색만으로 구분하지 않는다).
    - 프로젝트별 비용 비교: 가로 막대 그래프. 비용이 큰 프로젝트가 가장 긴 막대(최대값 기준 비율), 프로젝트 이름 + 막대 + 비용 숫자. 비용 큰 순으로 정렬한다. 비용이 모두 0이면 막대는 비워 두고 숫자만 둔다.
    - 프로젝트 카드 안: 모델별 비용 비율을 작은 가로 스택 막대로 보여 주고, 기존 상위 3개 표는 범례로 남긴다.
    - 막대에는 `role="img"`와 `aria-label`로 값을 요약한다.
  - **모델별 자세히 보기** (사용자 요청: 어떤 모델을 썼고 토큰을 어떻게 썼는지 더 자세히). 새 API 없이 `usage.by_model`의 기존 필드만 쓴다.
    - 프로젝트 카드: 상위 3개 요약(스택 막대, 표, "외 N개")은 그대로 두고, 그 아래에 "모델별 자세히 보기" 토글 버튼(`aria-expanded`, 기본 접힘)을 둔다. 펼치면 **모든** 모델을 한 줄씩, 모델 이름·입력·출력·캐시 읽기·캐시 쓰기 토큰(천단위 구분)·비용 표로 보여 준다. 접혀 있을 때는 이 표를 DOM에 그리지 않는다.
    - 대시보드 상단 요약 아래에 "모델별 사용량" 섹션: 불러온 모든 프로젝트의 `by_model`을 모델 이름 기준으로 합산한다. 가로 막대 그래프(`BarList` 재사용) 두 개를 보여 준다. (1) 모델별 비용, (2) 모델별 총 토큰(입력+출력+캐시 읽기+캐시 쓰기). 각각 큰 순으로 정렬하고 값은 숫자로도 쓴다. 모델이 하나도 없으면 섹션을 그리지 않는다. `thinking_tokens`는 출력 토큰에 이미 포함돼 있는지 확인되지 않아([확인 필요]) 합산에 넣지 않는다.
    - 모델 이름은 줄바꿈 없이 한 줄로 보인다. 칸이 좁으면 말줄임(`…`)으로 자르고 전체 이름은 `title`로 보여 준다.
  - **모니터링 보드 레이아웃** (피드백: "빽빽해서 보기 싫다", "Grafana처럼 모니터링으로 보이게"). 데이터·API·텍스트 라벨은 그대로 두고 배치와 스타일만 바꾼다.
    - **패널**: 화면 전체를 CSS grid 패널 모음으로 만든다. 패널은 메인 배경보다 한 단계 밝은 표면(`--surface`)에 옅은 반투명 흰색 테두리(`--line`)를 두고, 제목 표시줄(작은 대문자 라벨 + 옅은 하단 테두리)과 내용 영역으로 나뉜다. 패널 사이 간격과 패널 안 패딩은 16~20px로 넉넉히 둔다(다른 화면의 8px 밀도 규칙은 대시보드에 적용하지 않는다).
    - **스탯 타일**: 총 비용, 상태별 개수(입력 대기·작업 중·완료), 토큰 4종(입력·출력·캐시 읽기·캐시 쓰기)은 각각 독립된 타일 패널이다. 32~40px 큰 숫자 + 그 아래 작은 라벨. 입력 대기가 1 이상이면 숫자를 `--hot` 색으로 칠한다. 숫자를 한 줄에 붙여 나열하지 않는다.
    - **위에서 아래 순서**: 제목 줄([새로고침]) → 스탯 타일 그리드(비용·상태 개수, 토큰, 상태 분포 막대) → "모델별 사용량" 그래프 패널(비용, 토큰 두 그래프) → "프로젝트별 비용" 그래프 패널 → 프로젝트 패널 그리드(화면이 넓으면 2~3열).
    - **그래프 패널**: 가로 막대 그래프는 배경에 옅은 격자선(25% 간격 세로선, 행 사이 가로선)을 깔고, 막대 사이 간격을 넓히고, 값은 막대 끝에 붙인다. 상태 분포 막대는 패널 아래에 범례(색 점 + 라벨 + 개수)를 둔다. 여전히 외부 라이브러리 없이 SVG로 그린다.
    - **프로젝트 패널**: 제목 줄에 이름과 비용, 내용은 세로 간격으로 나눈 섹션(상태 개수 미니 타일 → 토큰 4종 미니 타일 → 모델별 막대와 표 → 자세히 보기)이다.

### 8.1 Flutter 데스크톱 앱 화면 (M5)

웹 UI와 같은 화면 구성과 디자인 톤을 따른다. 다른 점만 적는다.

- **테마 토큰**: `web/src/index.css`의 `:root` 값(웹 원본은 2026-12-02 지움, 지금 기준은 `app/lib/theme/tokens.dart`)(표면 4단계, 텍스트 4단계, `--brand`/`--accent`, `--line`/`--fill`, `--hot`/`--ok`/`--bad`, 차트 계열 색, radius `4/6/8/12/pill`, 간격 `4/8/16/24/32`)을 Dart 상수 한 파일(`app/lib/theme/tokens.dart`)에 그대로 옮긴다. 반투명 흰색은 같은 알파 값의 `Color`로 쓴다. 그림자는 쓰지 않는다. M5.2부터 다크와 라이트 두 벌이다(아래 "라이트 테마"). 폰트는 Inter(본문 400, 강조 510, 제목·활성 590)와 JetBrains Mono(세션 id·브랜치·경로·명령)이고(→ M6.0부터 본문은 Pretendard이고 글꼴 파일을 앱에 넣는다. 아래 "M6.0 UI 개편"), 웹 CSS와 같은 순서의 시스템 폰트를 대체 목록으로 둔다(`app/lib/theme/tokens.dart`의 `F`). 가변 폰트 굵기 510/590은 `FontVariation('wght', …)`로 내고, 가변 축이 없는 대체 폰트에서는 `FontWeight.w500/w600`이 쓰인다.
- **상태 배지 색**: 웹 `.badge-*`와 같다. `working`/`starting` = accent, `needs_permission`/`needs_input` = hot(굵게), `idle`/`ended` = ok, `failed` = bad, `stopped` = muted. 서버가 모르는 상태값을 보내면 "알 수 없음"(muted)으로 보이고 크래시하지 않는다. 색만으로 구분하지 않도록 라벨 텍스트를 같이 쓴다.
- **라이트 테마 (M5.2, 사용자 요청: "밝은 테마도 넣어줘 나 보여줄때 라이트로 보여줘")**: 앱만의 기능이다(웹은 다크 전용 그대로).
  - 토큰은 다크와 **같은 이름**의 값 세트 두 벌(`Palette.dark`, `Palette.light`, `app/lib/theme/tokens.dart`)이고, 위젯은 `context.pal`로 지금 테마의 값을 읽는다. 상수 색을 위젯에 직접 쓰지 않는다.
  - 라이트 값(Linear 라이트 톤): `bg` `#fbfbfc`, `panel` `#f4f5f6`, `surface` `#ffffff`, `surfaceHover` `#f0f1f3`, `fg` `#1a1b1e`, `fg2` `#3c4048`, `muted` `#5c6068`, `faint` `#8a8f98`, `brand`/`accent` `#5e6ad2`(흰 배경 대비 약 5.0:1, 흰 글자 버튼도 같은 대비), `accentHover` `#4c57c2`, `line` `rgba(0,0,0,0.08)`, `lineSoft` `rgba(0,0,0,0.05)`, 카드 바탕 `fill`은 불투명 흰색(배경보다 한 단계 밝은 면), `fillHover` `rgba(0,0,0,0.04)`.
  - 상태 색은 라이트 배경에서 글자 대비 4.5:1 이상이 되게 어둡게 바꾼다: `hot` `#c2410c`(약 5.2:1), `ok` `#047857`(약 5.4:1), `bad` `#b91c1c`(약 6.4:1), `accent` `#5e6ad2`(약 5.0:1), `muted` `#5c6068`(약 6.3:1). 다크 값은 그대로다. `faint`(`#8a8f98`, 약 3.3:1)는 보조 라벨에만 쓰고 정보가 그것뿐인 글자에는 쓰지 않는다.
  - **전환**: 상단 바(가운데 영역 머리줄 오른쪽)의 세그먼트 컨트롤 [라이트] [다크] [시스템]. 시스템은 Windows 앱 모드를 따른다. 기본값은 시스템. → M6.0: 설정 창 "일반"의 [시스템] [라이트] [다크]로 옮긴다(상단 바에서는 없앤다).
  - **저장**: `%APPDATA%\pitwall\app_settings.json`(`{"theme": "light" | "dark" | "system"}`)에 저장해 다시 켜도 유지한다. 파일이 없거나 깨졌거나 모르는 값이면 시스템으로 시작한다. 이 파일에는 테마 같은 화면 설정만 두고 토큰·포트·경로 같은 값은 절대 넣지 않는다(`runtime.json`과 다른 파일, 다른 폴더). 쓰기는 임시 파일에 쓴 뒤 바꿔 넣는다.
    - 예외 하나 (2026-11-30, 7.2): `server_exe`(선택, 문자열, `pitwall.exe` 절대 경로). 비밀 값이 아니고 사용자가 직접 넣는 값이다. 앱은 읽기만 하고 쓰지 않는다. 테마를 저장할 때는 모르는 필드(`server_exe` 포함)를 지우지 않고 그대로 둔다.
  - **터미널 색**도 테마를 따라 바뀐다. 다크는 배경 `bg`·글자 `fg`와 어두운 배경용 ANSI 16색, 라이트는 흰 배경·`fg` 글자와 흰 배경에서 읽히는 ANSI 16색(VS Code 라이트 계열)이다.
  - **다크 = Dracula (2026-12-01, 사용자 요청: "다크 모드 너무 어두워서 드라큘라 테마로")**: 앱 `Palette.dark`만 Dracula 색으로 바꾼다(웹은 그대로). 표면은 `bg` `#282a36`(Dracula 배경), `panel` `#21222c`(사이드바·설정 목록, VS Code Dracula처럼 한 단계 어둡게), `surface` `#343746`, `surfaceHover` `#3c3f52`, `surface2` `#2e303e`, `termBg` `#21222c`. 글자 `fg` `#f8f8f2`, `fg2` `#d6d7e0`, `muted` `#a3abd0`(배경 대비 약 6:1), `faint` `#6272a4`(Dracula comment, 보조 라벨만). 브랜드·작업 중 `#bd93f9`(purple), 브랜드 버튼 글자 `onBrand`는 `#282a36`(흰 글자는 대비가 모자란다). `hot` `#ffb86c`(orange), `ok` `#50fa7b`(green), `bad` `#ff5555`(red), 준비됨 `#8be9fd`(cyan), 차트 계열 purple·cyan·pink·comment. 터미널은 Dracula 배경·글자와 Dracula ANSI 16색이다. 라이트는 그대로다.
  - **상태 `starting` = "준비됨"**: Claude가 켜졌고 첫 지시를 기다리는 상태라 "시작 중"이 아니라 "준비됨"(Ready)으로 부르고, 작업 중(`run`, 보라)과 구별되는 `ready` 색(다크 `#8be9fd`, 라이트 `#0e7490`)과 `readyBg`를 쓴다. pill은 도는 고리가 아니라 점이다. 펫 반응은 그대로다. 묶음은 2026-12-02부터 따로 "준비됨"이다(아래 "M6.0 UI 개편" 보드 묶음, 13장).
- **M5.2 크게 보기**: 카드를 누르면 연다.
  - 머리줄: [← 전체 보기], 세션 이름, 상태 배지, owned이고 끝나지 않았으면 [세션 중지](확인창: "카드도 함께 사라집니다"). 같은 프로젝트 탭과 `Alt+←/→`는 M5.3. (→ 2026-12-01: 머리줄은 없애고 탭 줄부터, 중지는 탭 닫기로. 8.1 "M6.0 UI 개편"의 "앱 크게 보기 머리줄·프로젝트 라벨 없앰")
  - 권한 요청이 보드에서 답할 수 있으면(`needs_permission`이고 `request_id`가 있음) 터미널 위에 요약과 [허용] [거부]. 아니면 owned는 "터미널에서 답하세요", observed는 "IDE 터미널에서 답하세요".
  - owned 세션: `xterm` 터미널(입력 가능). 끝난 세션은 마지막 화면을 읽기 전용으로 보여 주고 "세션이 끝났습니다. 마지막 화면입니다." 연결이 끊긴 동안은 "연결이 끊겼습니다. 다시 연결될 때까지 터미널 입력이 멈춥니다."
  - observed 세션: 웹과 같은 "pitwall 밖에서 시작한 세션이라 여기서 터미널을 볼 수 없습니다" + "IDE 터미널에서 답하세요" 안내, 현재 활동, 마지막 지시, 입력 대기 메시지.
  - 카드: 답할 수 있는 권한 요청이면 카드에도 [허용] [거부]. 끝난 세션 카드와 `stale` observed 세션 카드에는 [×](보드에서 지우기). 카드 안 버튼은 카드 열기와 따로 동작한다.
- **크게 보기 이동 (앱, M5.3 앞당김 2026-11-30)**: 웹 8장 "같은 프로젝트 탭"과 M3 `j`/`k`를 앱으로 옮긴다. (→ 2026-12-01: 앱의 키 이동은 모두 없앴다. 아래 "앱 단축키 없앰", 13장)
  - 머리줄 아래에 탭 줄 하나(→ 2026-12-01: 머리줄과 앞의 프로젝트 라벨은 없앴다): 맨 앞에 프로젝트 이름 라벨(미분류면 "미분류"), 그 뒤로 지금 세션과 `project_id`가 같은 세션(미분류는 미분류끼리)만 보드와 같은 순서로. 탭은 상태 배지 + 이름, 지금 세션은 활성 모양. 누르면 그 세션으로 바뀐다. 툴팁에 이름·마지막 지시·상태(단축키 힌트는 2026-12-01에 없앴다). 탭이 많으면 가로로 스크롤된다. 오른쪽 끝에 분할 버튼(아래 "분할 화면").
  - **2026-12-01 앱 단축키 없앰**: 크게 보기의 `Alt+→`/`Alt+←`(같은 프로젝트 탭), `j`/`k`와 `Ctrl+Alt+J`/`Ctrl+Alt+K`(다음·이전 대기 세션)를 없앴다(사용자 요청, 13장). 앱은 이 키를 가로채지 않고 모두 터미널(Claude Code)로 보낸다. 이동은 탭 줄·사이드바·인박스를 누르거나, 권한에 답한 뒤 뜨는 칩("다음 대기: X" / "이전 세션: X")으로 한다. 앱에 남은 키는 터미널 입력을 돕는 키(8.1 "M5.2 터미널 키", M6.6 이미지 붙여넣기), 메모리 편집기 `Ctrl+S`, 입력칸의 `Esc`, 키보드 접근성(Tab/Enter/Space, 목록 안 화살표)뿐이다.
  - 크게 보기로 보던 세션이 지워지면(`session.removed`) 보드로 돌아간다(웹과 같다). owned 세션은 id 교체 틈(4.5)을 기다리려고 1.5초 동안 같은 tag가 다시 오지 않을 때만 지워진 것으로 본다. 이 앱에서 지우는 중(`dismissSession`)인 세션은 기다리지 않는다.
- **M5.2 터미널 키**: `Ctrl+C`는 항상 터미널로 간다(claude 중단). 복사는 `Ctrl+Shift+C`와 `Ctrl+Insert`, 붙여넣기는 `Ctrl+V`·`Ctrl+Shift+V`·`Shift+Insert`(2026-12-02 더함: Windows 터미널의 표준 키인데 앱 단축키 표에 없어 Insert 키 코드로 Claude Code에 넘어가 아무 일도 없었다, 13장). xterm 패키지 기본 단축키의 `Ctrl+A`(전체 선택)는 셸의 줄 처음 이동과 겹쳐 뺀다. 한글 입력은 Flutter 텍스트 입력(IME 조합)을 거친다. 텍스트 입력 연결은 xterm 내장(`CustomTextEdit`)을 쓰지 않고 `TerminalPane`이 직접 붙인다(13장 2026-11-30 결정). 크게 보기에 들어오거나 다시 연결되면 터미널이 바로 포커스를 갖고, 터미널을 누르면 다시 포커스를 잡는다. 끝난 세션·끊김 동안은 포커스와 텍스트 입력을 붙이지 않는다. 한계는 11장. → M6.6: 이미지 붙여넣기(아래 "M6.6 이미지 붙여넣기").
- **M5.4 대시보드** (웹 8장 "보드/대시보드 전환", "사용량/비용 대시보드", "모니터링 보드 레이아웃"을 그대로 옮긴다. 다른 점만 적는다) (→ M6.9에서 토큰·비용 화면을 뺐고, 사용량 API는 2026-12-02에 지웠다):
  - **전환**: 연결된 동안 상단 바 오른쪽(테마 전환 왼쪽)에 [보드] [대시보드] 세그먼트 컨트롤(→ M6.0: 상단 바 왼쪽 탭). 상태는 `BoardController.view`(`AppView.board`/`dashboard`)다. 대시보드가 크게 보기보다 우선이다(크게 보기 중에 [대시보드]를 눌러도 `focusKey`는 그대로 남는다). 사이드바에서 범위(프로젝트·전체·미분류)를 고르거나 세션을 열면(`openSession`) 보드로 돌아간다.
  - **돌아가기 칩**: 대시보드에서 크게 보기로 보던 세션이 있으면 상단 바 왼쪽(대시보드 제목 옆)에 "〈세션 이름〉(으)로 돌아가기" 칩(뒤로 화살표 아이콘, accent 반투명 pill, 이름이 길면 말줄임). 누르면 `view = board`가 되어 그 세션의 크게 보기로 바로 간다. 보던 세션이 없거나 지워졌으면 칩은 없다.
  - **데이터**: 대시보드에 들어올 때마다 프로젝트마다 `GET /api/projects/:id/usage`를 따로 부른다(새 집계 API 없음, 6.1). 프로젝트 id 목록이 바뀌거나 [새로고침]을 누르거나 `/ws`가 다시 열리면(`BoardController.connectionEpoch`가 바뀐다. 끊긴 동안 실패한 요청이 남아 있을 수 있다, 13장 2026-12-01) 다시 부르고, 늦게 온 옛 응답은 버린다. 끊긴 동안(reconnecting)은 부르지 않는다. 실패한 프로젝트만 패널에 오류(서버 오류 문구 또는 상태 코드, 연결 실패는 고정 문구)를 보이고 합계에서 뺀다. 세션 수는 보드와 같은 세션 목록(필터와 무관한 전체)에서 웹 `countByGroup` 규칙(입력 대기 = `needs_permission`+`needs_input`, 작업 중 = `working`+`starting`, 완료 = `idle`+`ended`)으로 센다. → 2026-12-02: 앱은 `starting`을 따로 "준비됨"으로 센다(작업 중 = `working`만, 13장). (→ M6.9에서 토큰·비용 화면을 뺐고, 사용량 API는 2026-12-02에 지웠다)
  - **숫자 형식**: 웹과 같다. 비용 `$1,234.50`(소수 2자리, 천단위), 토큰 `1,234,567`. 숫자는 고정폭 숫자(tabular figures)로 그려 갱신 때 흔들리지 않게 한다.
  - **비용 표기**: 비용이 보이는 모든 곳(총 비용 타일, 모델별 비용 그래프, 프로젝트별 비용 패널, 프로젝트 패널의 모델별 비용)에 "(API 환산, 참고용)"을 정보 아이콘과 함께 붙이고, 마우스를 올리면 웹 `costNoteTip`과 같은 설명을 툴팁으로 보인다. 프로젝트 패널 머리줄의 비용 숫자도 같은 툴팁을 단다.
  - **차트**: `CustomPainter`로 직접 그린다(외부 패키지 없음, 13장). 가로 막대 목록(이름 + 격자선 25% 간격 + 막대 + 막대 끝 값, 행 사이 옅은 가로선, 큰 순 정렬은 호출하는 쪽)과 가로 스택 막대(상태 분포, 모델별 비율) 두 가지뿐이다. 막대는 처음 그릴 때 약 300ms 늘어나며, 각 막대·스택은 `Semantics` 라벨로 값을 요약한다(색만으로 구분하지 않고 값 텍스트를 같이 쓴다). 색은 `context.pal`의 `accent`, 상태 색(`hot`/`accent`/`ok`), 차트 계열 색(`series1~4`)만 쓴다. 다크·라이트 모두 같은 코드다.
  - **배치**: 웹 순서 그대로. 제목 줄([새로고침]) → 스탯 타일(총 비용 · 입력 대기 · 작업 중 · 완료) → "토큰 합계" 타일 4개 → 세션 상태 패널(세션이 있을 때만) → 일부 실패 안내 → "모델별 사용량" 패널(비용·토큰 그래프 두 개, 넓으면 나란히) → "프로젝트별 비용" 패널 → 프로젝트 패널 그리드(최소 폭 360px, 넓으면 2~3열). 패널 안 패딩 20px, 패널 사이 16~20px. 프로젝트 패널의 "모델별 자세히 보기"는 접혀 있으면 표를 만들지 않는다. 좁은 패널에서는 표를 가로로 스크롤한다.
  - **가독성 개편 + 프로젝트별 토큰** (사용자 피드백: "대시보드 내용 눈에 잘 안 들어와, 숫자도 너무 크고, 프로젝트별 토큰 소모량 넣으면 좋겠다". 앱만 바꾼다. 웹은 이번 범위 밖이라 그대로 두고 데이터·API·숫자 계산 규칙(`countByGroup`, thinking 제외 합산, 실패 프로젝트는 합계에서 뺌)은 같다. 위 "배치"·"스탯 타일 32~40px"·"차트"의 두 종류 제한 대신 이 규칙을 따른다):
    - **정보 위계**: 한눈에 "어느 프로젝트가 토큰을 얼마나 썼나"가 먼저 보인다. 토큰이 주인공이고 비용(API 환산, 사용자는 정액제)은 보조 정보로 작고 흐리게 둔다.
    - **배치** (패널 수를 줄인다): 제목 줄([새로고침]) → 요약 줄(스탯 타일 5개: 총 토큰 · 입력 대기 · 작업 중 · 완료 · 총 비용) → 일부 실패 안내(흐린 한 줄) → "프로젝트별 토큰" 패널 → "모델별 사용량" 패널 → "프로젝트 상세" 패널. 따로 있던 "토큰 합계" 타일 4개, 세션 상태 분포 패널, "프로젝트별 비용" 패널, 모델별 비용 그래프는 없앤다(값은 범례·요약 타일·보조 열로 옮긴다). (→ M6.0: 머리줄 → 타일 4개 → [모델별 | 프로젝트별] → 프로젝트 상세. 아래 "M6.0 UI 개편" 대시보드)
    - **숫자 크기**: 스탯 타일 숫자 22px(590), 라벨 12px(→ M6.0: 목업 `.tile`대로 30px, 타일이 4개로 줄어 자리가 넉넉하다). 큰 토큰 수는 축약해 쓴다(`999`, `34.5K`, `345K`, `1.2M`, `12.3M`, `1.2B`. 100 미만 단위까지 소수 한 자리, `.0`은 뺀다, 반올림해서 1000이 되면 다음 단위로). 축약한 곳에는 마우스를 올리면 천단위 정확한 값(`1,234,567`)을 툴팁으로 보인다. 비용은 기존 `$1,234.50` 형식을 그대로 쓴다.
    - **프로젝트별 토큰** (핵심 패널): 프로젝트마다 한 줄. 이름 | 입력·출력·캐시 읽기·캐시 쓰기 토큰을 쌓은 가로 막대(가장 많이 쓴 프로젝트의 총 토큰이 막대 칸 전체) | 막대 끝에 축약 총 토큰 | 오른쪽 끝에 비용(작은 흐린 글자). 총 토큰이 큰 순(같으면 프로젝트 목록 순서). 패널 위에 색 범례 하나(색 점 + 종류 + 전체 합계 축약, 툴팁은 정확한 값). 줄에 마우스를 올리면 네 종류와 합계의 정확한 값을 툴팁으로, `Semantics`도 같은 값을 읽는다. 색은 입력 `series1`, 출력 `series2`, 캐시 읽기 `series4`, 캐시 쓰기 `series3`(두 테마 모두 같은 토큰 이름).
    - **데이터 없음**: 사용량이 비었거나(`by_model` 없음, 총 토큰 0) 요청이 실패한 프로젝트는 그 줄 막대 자리에 흐린 "데이터 없음"만 쓰고 맨 아래로 보낸다(빨간 오류를 띄우지 않는다. 실패 이유는 그 글자의 툴팁). 아직 응답이 없으면 같은 자리에 "불러오는 중…". 실패가 있으면 요약 아래 흐린 안내 한 줄은 남긴다(합계에서 빠졌다는 사실은 알려야 한다).
    - **모델별 사용량**: 한 패널, 같은 모양의 쌓은 막대(같은 색·범례)로 모델별 토큰, 총 토큰 큰 순, 오른쪽 끝에 비용. 모델이 없으면 패널을 그리지 않는다.
    - **프로젝트 상세**: 한 패널 안에 프로젝트마다 접힌 줄(펼침 화살표, 이름, 상태 개수 `대기 n · 작업 n · 완료 n`, 축약 총 토큰, 비용). 순서는 "프로젝트별 토큰"과 같다. 줄을 누르면(`Semantics expanded`) 토큰 네 종류의 정확한 값과 모든 모델 표(기존 "모델별 자세히 보기" 표)가 펼쳐진다. 접혀 있으면 표를 만들지 않는다. 데이터가 없는 프로젝트는 펼쳐도 "데이터 없음".
    - **정렬·여백**: 패널 안 패딩 20px(→ M6.0: 18px), 패널 사이 16px, 막대 줄 높이 36px(→ M6.0: 줄 사이 가로선 대신 막대 칸 25% 세로 눈금선). 이름 칸 폭은 두 막대 패널이 같은 규칙(패널 폭의 28%, 96~200px)이라 세로로 줄이 맞는다. 숫자는 모두 고정폭 숫자, 오른쪽 정렬 열(총 토큰·비용)은 고정 폭.
- **문구**: 이번 단계는 한국어만 둔다. 문구는 `app/lib/i18n/` 한 곳에 모아 나중에 영어를 더할 수 있게 한다 (웹과 같은 사전 방식).
- **M5.1 화면** (읽기 전용):
  - 왼쪽 사이드바: 워드마크, 연결 상태 표시(연결 중 / 실시간 / 끊김·다시 연결 중), "전체 세션"과 프로젝트 목록(이름, 살아 있는 세션 수, 대기 수), 세션은 있는데 프로젝트가 없는 경우 "미분류". 누르면 보드를 그 프로젝트로 거른다. 추가·삭제·새 세션 버튼은 없다.
  - 오른쪽: 세션 카드 그리드(창 폭에 맞춰 열 수가 바뀐다). 카드는 이름(웹 `sessionName`과 같은 규칙: workspace 마지막 조각 · id 앞 8자. → 2026-12-03: 기본 위치 worktree(`<프로젝트>-<브랜치 마지막 조각>`)면 폴더 대신 브랜치 이름), 프로젝트 이름(미분류면 "미분류"), 브랜치(없으면 "브랜치 없음"), 상태 배지, 현재 활동, 마지막 지시를 보여 준다. 대기 중이면 권한 요약이나 Claude 메시지를 보이지만 버튼은 없다. `stale`이면 "30분 넘게 소식 없음".
  - 카드를 누르면 상세 자리표시 화면(세션 정보 + "터미널은 다음 단계(M5.2)에서" 안내, [← 전체 보기]). owned 세션은 `origin.tag`로 식별해서 첫 hook에서 id가 바뀌어도 같은 화면이 유지된다.
  - 서버가 안 떠 있으면(`runtime.json` 없음·깨짐, 접속 거부) 가운데에 "서버가 실행 중이 아닙니다" 빈 상태와 `pitwall` 실행 안내, [다시 시도] 버튼. 연결된 뒤 끊기면 보드는 마지막 상태로 남고 사이드바에 "끊김·다시 연결 중"이 보인다. 다시 연결이 3번 연달아 실패하면(접속 거부, `runtime.json` 없음·깨짐. 토큰 거절은 세지 않는다) 서버가 없다고 보고 같은 "서버가 실행 중이 아닙니다" 화면과 [다시 시도]로 바꾼다. 다시 연결은 뒤에서 계속한다(13장 2026-12-04).
- **M5.3 사이드바·새 세션·프로젝트 관리** (웹 8장 "프로젝트 추가 창", "프로젝트 줄 액션", "프로젝트에서 바로 시작", "새 세션 창"과 같은 동작. 다른 점만 적는다):
  - [프로젝트 추가]는 PROJECTS 라벨 아래, "전체 세션" 위(→ M6.0: "프로젝트" 섹션 제목 옆 [+] 아이콘). 누르면 추가 창: 열 때 `GET /api/discover`, 검색 칸(이름·경로, 대소문자 무시 부분 일치), 항목을 누르면 `POST /api/projects { path }` 후 프로젝트 목록을 다시 받고 닫는다. 서버가 이미 등록된 것을 빼고 주지만 앱도 등록된 경로(대소문자·구분자 무시)는 한 번 더 뺀다. 경로 직접 입력은 창 아래 접힌 "경로 직접 입력"(펼치면 입력칸 + [추가]). → 2026-12-01: 직접 입력 대신 목록 아래 [폴더 선택…] 버튼이 Windows 폴더 선택 창(`IFileOpenDialog` + `FOS_PICKFOLDERS`, dart:ffi, 앱 창 소유, 별도 isolate)을 연다. 고르면 그 경로로 바로 등록하고, 취소하면 아무것도 하지 않는다. 창을 열 수 없을 때(Windows가 아님, COM 오류)만 예전 직접 입력칸을 펼친다. 폴더 선택 창 주소 칸에 경로를 붙여 넣을 수도 있다. 실패는 창 안에 서버 오류 그대로. Esc·[닫기]로 닫는다.
  - 프로젝트 줄: 폴더 아이콘, 이름, 상태 점(살아 있는 상태 `working`/`needs_permission`/`needs_input`/`idle`/`starting` 순서로 종류별 하나씩, 색은 상태 배지와 같다), 그 뒤 `done`(ended+stopped, 체크 아이콘, muted)과 `failed`(bad) 점. 점 옆에 개수. 줄 툴팁은 상태별 개수 전체("작업 중 1 · 완료 2 · 실패 1"). 오른쪽 숫자 배지(살아 있는 수)와 대기 배지는 그대로. "전체 세션"과 "미분류"는 점 없이 숫자만. → M6.0: 점만 남기고 점 옆 개수·숫자 배지·대기 배지는 없앤다(개수는 툴팁에). "전체 세션"·"미분류"의 숫자는 0이면 그리지 않는다.
  - 마우스를 올리거나 줄 안에 키보드 포커스가 있으면 숫자 배지 자리에 [▶](바로 시작)와 [⋯]가 나타난다. [▶]는 확인 창 없이 `POST /api/sessions { project_id, location: "main_folder" }`(첫 지시 없음)(→ 2026-12-01: `new_worktree` + 자동 브랜치, 아래 "한 번 누르기 시작 = 새 worktree". 메인 폴더는 [⋯] "메인 폴더에서 시작")(→ 2026-12-04: 다시 메인 폴더, 8.1 "한 번 누르기 시작 = 메인 폴더"), 보내는 중엔 그 줄의 [▶]를 막고, 실패하면 프로젝트 목록 아래에 오류. [⋯] 메뉴: "메모리/Git 보기"(사이드바 위젯의 선택 콜백 `onOpenPanels(projectId)`가 있을 때만. 앱(`main.dart`)은 이것을 M5.5 패널의 `showProjectPanels`에 이어 항상 보인다), "새 worktree로 세션 시작…"(그 프로젝트를 고른 새 세션 창), "등록 해제"(확인 창에서 [등록 해제]를 눌러야 `DELETE /api/projects/:id`. 보던 필터면 "전체 세션"으로). 메뉴는 바깥 클릭·Esc·항목 선택으로 닫힌다.
  - 프로젝트 이름 클릭은 보드 거르기만 한다. 크게 보기를 보고 있었으면 보드로 돌아간다(기존 `setFilter`).
    - → 2026-11-30 바뀜: 프로젝트 줄을 누르면 거르지 않고 그 프로젝트의 터미널을 연다(아래 "사이드바 트리와 프로젝트 = 터미널"). "전체 세션"·"미분류" 줄은 그대로 `setFilter`.
  - 새 세션 창: 프로젝트, 작업 위치(새 worktree / 기존 worktree / 메인 폴더 세그먼트), 새 worktree 브랜치(→ 2026-12-03: 빈 칸, 안내 글자 "자동". 비워 두면 서버가 서킷 이름을 짓는다, 4.6)와 기준(빈 칸, 안내 글자는 `GET /api/projects/:id/git`의 `default_base`. 비워 두면 기본 기준, 4.6), 기존 worktree는 `GET /api/projects/:id/git`의 `worktrees`에서 메인 폴더와 bare를 뺀 목록에서 고른다(불러오기 실패·없음이면 안내와 함께 경로 직접 입력칸), 메인 폴더면 주의 문구, 첫 지시(선택), 실행될 명령 미리보기. 검사는 웹 `launch.ts`와 같다(브랜치 비어 있음·공백, worktree 비어 있음). 성공하면 창을 닫고 응답 세션을 보드에 넣은 뒤(같은 tag가 이미 왔으면 넣지 않는다) 그 세션의 크게 보기를 연다. [▶]도 같다.
  - 컨트롤러의 쓰기 메서드(`discover`, `addProject`, `removeProject`, `createSession`, `quickStart`, `worktrees`)는 사용자가 누른 버튼에서만 부른다. 세션을 끄거나 권한에 답하는 동작은 이 단계에 새로 없다.
  - 이번 단계에서 하지 않은 것: "나를 기다리는 세션" 목록, 크게 보기의 같은 프로젝트 탭과 `Alt+←/→`, 상단 바 [+ 새 세션]. 따로 붙인다. (→ 인박스와 [+ 새 세션]은 M6.0에서 했다.)
- **분할 화면 (M5.5에서 구현, 지금은 요구사항만)**. 사용자 피드백 원문: "split 누르면 해당 화면에서 좁아져야지 뭔가 창이 뜨는듯한 느낌이자나... 창이 바로 나뉘어야지". 그래서 웹의 "핀 고정 → 별도 분할 보기 화면" 방식은 쓰지 않는다.
  - **2026-12-03 칸마다 탭 줄 (orca 방식)**. 사용자 요청 원문: "orca랑 split 기능 똑같이좀 넣어줘봐", "split 해도 창만 split 된거처럼 보이고 위에 tab은 유지돼", "split 4칸으로 했는데 3칸만 됨". 이 항목이 아래 이전 규칙보다 앞선다(바뀐 곳에 "→ 2026-12-03" 표시). 설계 `docs/superpowers/specs/2026-12-03-split-pane-tabs-design.md`.
    - **모델** (`SplitLayout`): 이진 트리 그대로. 칸마다 탭(세션 key) 목록·활성 탭·칸 안 최근 사용 순서. 세션은 칸 하나에만 있다. 빈 칸은 없다: 탭이 다 빠진 칸은 닫히고 형제가 그 자리를 채운다(마지막 한 칸만 남는다). 고르기 칸은 없앴다.
    - **화면**: 화면 전체 탭 줄과 칸 머리줄(이름·배지·중지·닫기)을 없앴다. 칸마다 맨 위에 그 칸의 탭 줄(41px, 탭 모양은 예전 크게 보기 탭)과 끝의 [+](이 프로젝트에서 새 worktree로 바로 시작해 이 칸에 연다, 미분류면 없음). 본문은 그 칸 활성 탭의 터미널 하나(탭을 바꾸면 갈아 끼운다). 한 칸일 때도 그 칸 탭 줄 하나라 겉보기는 예전과 같다.
    - **활성 칸**: 칸을 누르면 활성. 비활성 칸은 바탕색을 5% 덧칠한다(불투명도 0.95와 같은 모양, `Opacity`는 칸마다 합성 레이어를 만들어 쓰지 않는다). 분할 중 활성 칸의 활성 탭 아래에 2px accent 밑줄. 활성 칸의 활성 탭이 "지금 세션"(아래 정보 줄·오른쪽 패널·[답한 뒤] 칩은 활성 칸 탭 줄 끝).
    - **나누기**: 탭 오른쪽 클릭 메뉴 "분할로 옮기기 → 오른쪽 / 왼쪽 / 아래 / 위"(칸에 탭이 둘 이상일 때만 보인다, 단축키 없음). 탭을 끌어 칸 본문 가장자리(25%)에 놓아도 같다. 그 탭이 그 칸 옆 새 칸으로 옮겨 가고 새 칸이 활성.
    - **옮기기**: 탭을 다른 칸 본문 가운데에 놓으면 그 칸 탭 줄 끝으로, 탭 줄 위에 놓으면 그 자리에 끼운다(같은 칸이면 순서 바꾸기, 2px accent 세로 막대로 자리 표시). 놓아도 그대로인 자리(탭 하나뿐인 칸의 자기 가장자리, 맞닿은 형제 칸의 붙은 쪽 가장자리, 자기 칸 가운데)는 표시도 받기도 않는다(orca `pane-column-split-drop-no-op`).
    - **칸 수 제한 없음**: 4칸 제한(`splitMax`)을 없앴다. 나누면 두 칸 모두 최소 크기(폭 240, 높이 140 + 탭 줄 41) 이상일 때만 그 방향 메뉴가 켜지고 가장자리 자리를 받는다. 메모리는 칸 수만큼 는다(칸마다 터미널 하나). 경계선을 끌어도 양쪽이 그 안 칸들의 최소(위아래는 탭 줄 포함) 아래로 줄지 않는다. 창이 배치 전체 최소보다 작으면(넓은 화면에서 만든 배치를 작은 창에서 복원 등) 배치를 최소 크기로 그리고 가로·세로 스크롤로 본다(2026-12-03).
    - **세션이 칸에 들어오는 규칙**: `openSession`(카드·사이드바·알림·새 세션)은 그 프로젝트 배치를 열고, 그 탭이 있는 칸·탭을 활성으로(없으면 활성 칸 끝에 붙인다). 그 프로젝트에 새로 생긴 세션은 활성 칸 끝에 붙고 활성은 그대로. 칸 [+]로 만든 세션은 응답 사이에 다른 칸을 눌렀어도 그 칸에 들어간다. 목록에서 사라진 세션 탭은 빠진다(owned는 id 교체 틈 1.5초를 기다린다, 컨트롤러가 처리).
    - **배치 유지**: 프로젝트마다 배치 하나(미분류는 하나). 보드로 나가도, 다른 프로젝트로 옮겨도, 범위를 골라도 버리지 않는다. 앱 설정 `split_layouts`(프로젝트 id, 미분류 `"_"` → `{tree, panes:[{tabs, active}], active_pane}`, 세션 key와 칸 구조만)에 300ms 모아서 저장하고(파일은 처음 한 번만 읽고 그 뒤로는 앱이 가진 값을 고쳐 쓴다. 앱을 닫은 뒤에는 저장을 예약하지 않는다), 그 프로젝트를 처음 크게 볼 때 복원한다. 지금 목록에 없는 key는 빼고 빈 칸은 접는다. 모양이 틀리면 조용히 한 칸. 서버를 다시 켜면 owned key가 바뀌어 그 탭은 빠진다(받아들임). 등록 해제한 프로젝트의 배치는 지운다.
    - **탭 ×** (사용자 결정 "orca처럼 바로 종료"): owned 살아 있음은 확인창 없이 바로 중지(실패하면 오류 배너, 탭은 남는다). 끝난 세션은 보드에서 지우기, observed는 탭만 닫기(예전과 같다). 닫은 탭은 다시 열 때까지 칸에 다시 붙지 않는다. 칸 닫기 버튼은 없다(orca의 "칸 닫기 = 그 칸 탭 모두 종료"는 여러 세션을 확인 없이 끄게 되어 넣지 않았다). 권한 응답은 보내지 않는다.
    - **탭 이름 바꾸기** (2026-12-03, 사용자 피드백 "tab 이름 고치게 해주는거"): 탭 오른쪽 클릭 메뉴에 [이름 바꾸기](연필 아이콘, 경로 복사 위)를 둔다. 누르면 작은 창: 입력칸 하나(지금 붙인 이름, 없으면 비어 있고 자동 이름 "폴더 · id 앞 8자"를 힌트로), [취소] [저장]. Enter = 저장. 앞뒤 공백을 자르고 비워서 저장하면 자동 이름으로 돌아간다. 40자를 넘으면 창 안 한 줄 "40자까지". 저장은 `PATCH /api/sessions/:id`이고 화면은 서버의 `session.upserted`로 바뀐다(실패하면 오류 배너). 이름은 서버 `Session.name`이라 탭·보드 카드·사이드바·인박스·알림 제목·[이어서 하기] 줄이 모두 같은 이름(앱 `Session.name` = 붙인 이름 → 자동 이름)을 쓴다. 더블클릭 편집과 단축키는 없다(사용자 선택: 메뉴만).
  - **제자리 분할**: VS Code/tmux처럼 지금 보는 크게 보기 화면에서 [Split]을 누르면 그 자리에서 바로 둘로 나뉜다. 화면 전환이나 새 창은 없다. 기존 세션은 원래 칸에 그대로 남고(터미널도 끊기지 않는다), 새 칸에는 "같은 프로젝트의 세션 고르기" 목록과 [새 세션 시작]이 보인다. 고르면 그 칸이 그 세션이 된다.
  - **크기 조절**: 칸 사이 경계선을 드래그해서 비율을 바꾼다. 칸마다 최소 폭/높이를 두어 터미널이 읽을 수 없을 만큼 작아지지 않게 한다. 경계선은 마우스를 올리면 커서와 색이 바뀐다.
  - **닫기**: 칸의 [닫기]를 누르면 그 칸이 사라지고 이웃 칸이 바로 그 자리를 채운다(합쳐짐). 마지막 한 칸이 남으면 보통 크게 보기다. 세션이 지워지거나(`session.removed`) 중지로 사라지면 그 칸도 닫힌다(owned 세션의 id 교체 틈에는 tag로 이어져 닫히지 않는다).
  - **최대 4칸** (→ 2026-12-03: 제한 없음, 최소 크기로만). 4칸이면 [Split]이 비활성화되고 이유를 툴팁으로 보인다 (웹의 4개 제한과 같은 이유: 칸마다 터미널과 PTY 구독이 붙는다).
  - [Split]은 포커스된 칸을 나눈다. 나누는 방향은 칸의 긴 쪽(가로가 길면 좌우, 세로가 길면 위아래)이다.
  - **구현 세부 (2026-11-30, M5.5에서 앞당김)**. 위 요구사항을 아래처럼 구현한다. 달라진 점은 13장에 적었다.
    - [Split]은 크게 보기 탭 줄 오른쪽 끝의 아이콘 버튼 두 개 [오른쪽으로 나누기] [아래로 나누기](툴팁)다. 방향은 사용자가 고른다(위 "긴 쪽" 자동 규칙 대신, 사용자 지시). 활성 칸을 나누고, 새 칸이 활성이 된다. 4칸이면 둘 다 비활성이고 툴팁이 이유를 말한다. → 2026-12-01 바뀜(아래 줄, 13장).
    - **2026-12-01 탭 메뉴로 옮김**: 탭 줄에는 아이콘 버튼을 두지 않는다. 탭을 오른쪽 클릭하면 메뉴가 뜬다: [오른쪽으로 나누기] [아래로 나누기] / [작업 위치 경로 복사] / 그 탭의 닫기 동작(탭 ×와 같은 `closeFocusTab`, 이름도 × 툴팁과 같다). 나누기 동작은 그대로다(활성 칸을 나누고 새 칸은 고르기 칸). 4칸이면 나누기 두 항목이 막히고 메뉴에 이유(`splitMax`)를 한 줄 보인다.
      - 나누기 단축키(`Ctrl+\` / `Ctrl+Shift+\`)는 두었다가 2026-12-01에 없앴다(위 "앱 단축키 없앰"). 이 키는 터미널로 간다. 나누기는 탭 메뉴로만 한다.
      - 탭은 키보드 포커스를 받지 않으므로 메뉴는 마우스로만 연다. → 2026-12-01: 탭도 Tab으로 포커스를 받고 Enter/Space로 고른다(아래 "키보드 접근성"). 메뉴는 그대로 마우스(오른쪽 클릭)로만 열고, 나누기 단축키는 없다.
    - **2026-12-01 탭 끌어다 나누기** (사용자 요청 "orca 보면 탭 끌어다 당겨서 split 가능하게 하자나 이거도 넣으면 좋을꺼같아"): 탭 줄의 탭을 끌어 칸 위에 놓는다. 끄는 동안 칸 위에 놓일 자리를 반투명하게 보인다.
      - 놓을 자리: 칸의 왼쪽·오른쪽·위·아래 가장자리(칸 폭·높이의 25%)면 그 칸을 그 방향으로 나누고 새 칸에 그 세션을 넣는다(새 칸이 활성). 가운데면 나누지 않고 그 칸의 세션을 바꾼다(탭 누름과 같다).
      - 이미 다른 칸에 떠 있는 세션이면 복사가 아니라 옮긴다: 원래 칸을 닫는다. 같은 세션이 두 칸에 뜨지 않는다. 자기 칸 위에 놓으면 아무 일도 없다. 칸이 하나뿐이고 그 칸의 세션을 그 칸 가장자리에 놓으면 아무 일도 없다(옮길 곳이 자기 자신).
      - 4칸이면 가장자리 자리는 보이지 않고 가운데만 받는다(`splitMax`와 같은 이유). → 2026-12-03: 칸 크기로만 막는다.
      - 칸 밖(탭 줄 등)에 놓으면 취소다(Flutter `Draggable`은 Esc 취소가 없어 넣지 않는다). 끌지 않은 클릭·가운데 클릭·오른쪽 클릭 메뉴는 그대로다. 끌기는 6px 넘게 움직여야 시작한다(`Draggable` 기본은 마우스 1px이라 살짝 흔들린 클릭이 끌기로 바뀌어 탭 전환·×가 먹지 않는다). 그 칸에 이미 있는 세션을 그 칸 위로 끌면 받지 않고 자리도 보이지 않는다(놓아도 아무 일이 없으므로).
      - (→ 2026-12-03: `splitWith`/`moveTo`로 바뀌었다, 위 "칸마다 탭 줄".) 모델: `SplitLayout.dropAt(target, key, edge)` 하나가 나누기·옮기기·바꾸기를 한다(`edge` = left/right/top/bottom/center). 화면은 위치를 `edge`로 바꾸기만 한다.
    - **2026-12-01 오른쪽 패널 (worktree)** (목업 `docs/mockups/worktree-tab.html`, 13장): 크게 보기 오른쪽에 접었다 펼 수 있는 패널을 둔다. 왼쪽 사이드바(프로젝트 목록)는 그대로다. 패널은 지금 세션(활성 칸)의 프로젝트를 보여 준다.
      - 머리줄: 패널 이름 [worktree] / [새로고침] / [접기 ›]. 접으면 오른쪽 끝에 얇은 줄(28px)이 남고 그 줄을 누르면 다시 편다. 접고 펴는 키는 없다(`Ctrl+Shift+E`는 2026-12-01에 없앴다, 위 "앱 단축키 없앰"). 버튼 툴팁에도 키를 적지 않는다. 탭 줄에는 패널 버튼을 두지 않는다.
      - 좁은 창(980px 미만)에서 펴면 패널이 칸 위에 겹치고 오른쪽 줄은 그대로 남는다(줄이 빠지면 칸·터미널 폭이 바뀐다). 이때 접기 버튼은 하나만: 머리줄의 [접기 ›]는 숨기고 줄의 화살표가 ‹(펴기)에서 ›(접기)로 바뀐다(2026-12-02 사용자 요청: "새로고침 옆 ›와 그 옆 ‹가 너무 겹친다").
      - 열림/닫힘은 사용자가 바꾸기 전까지 "자동"이다: 크게 보기 너비가 980px 이상이면 열림, 좁으면 닫힘. 사용자가 바꾸면 그 값을 컨트롤러에 둔다(크게 보기를 다녀와도 남고, 저장하지 않는다). 좁은 창에서 열면 패널이 터미널 위에 겹쳐 뜬다(칸 크기를 줄이지 않는다). 겹친 층은 그림자 없이 왼쪽 `lineStrong` 선으로 나눈다(테마 토큰 "그림자는 쓰지 않는다", 2026-12-01).
      - 내용: `GET /api/projects/:id/git`의 `worktrees`(bare 제외)에서 메인 폴더(프로젝트 경로)를 뺀 것을 브랜치 이름 순으로(메인 폴더 카드는 두지 않는다, 2026-12-02 결정 기록. 메인 폴더 세션은 보드·사이드바에서 보고, 메인 폴더에서 시작은 사이드바 [⋯] "메인 폴더에서 시작"으로 한다(→ 2026-12-04: 사이드바 [▶])). 남는 worktree가 없으면 "아직 worktree가 없습니다" 한 줄. 카드마다 브랜치(detached면 "detached HEAD"), 경로(말줄임, 전체는 툴팁), 그 경로에서 도는 세션들(세션 `workspace`와 경로 비교 키가 같은 것, 상태 점·이름·상태. 누르면 그 세션 크게 보기. pitwall이 띄운 살아 있는 세션(`canStop`)은 줄 끝에 [⏹ 중지]: 분할 칸 머리줄과 같은 중지 확인창을 거쳐야만 stop, 중지 중엔 비활성. observed·끝난 세션에는 두지 않는다). 카드 [여기서 세션 시작](그 worktree에 끝나지 않은 세션이 없을 때만 보인다. 이미 도는 세션이 있으면 헷갈려서 2026-12-01에 숨겼다)은 `existing_worktree`(그 경로)로 `createSession`을 바로 보낸다(첫 지시 없음, 사이드바 [▶]와 같은 결). 맨 위 [새 worktree…]는 그 프로젝트를 고른 새 세션 창을 연다.
      - 프로젝트가 바뀌거나 그 프로젝트 세션들의 작업 폴더 모음이 바뀌면(새 worktree 세션이 생김) 다시 읽는다. 미분류 세션이면 "등록된 프로젝트의 세션만 worktree를 볼 수 있습니다" 한 줄. 연결이 없거나 git 실패는 패널 안 오류 한 줄과 [새로고침].
      - 브랜치 카드에는 [정리] 아이콘 버튼 (M6.1 "worktree 동작". [main에 합치기]는 2026-12-02에 없앰). 아이콘은 브랜치 이름 길이와 상관없이 카드 머리줄 오른쪽 끝에 붙는다(이름·메인 배지가 남는 폭을 맡고 이름은 말줄임). 세션 줄의 [중지] 아이콘이 없는 줄도 그 자리를 비워 두어 상태 글자가 줄마다 같은 곳에 선다.
      - **세션 줄 메뉴** (2026-12-01): 세션 줄을 오른쪽 클릭하면 메뉴 [열기](크게 보기) / [작업 위치 경로 복사] / 구분선 / [세션 삭제]. [세션 삭제]는 owned 살아 있음이면 [중지]와 같은 확인창을 거쳐야만 중지하고(끝나면 보드에서도 지운다, 기존 자동 지우기), 끝난 세션이나 `stale` observed 세션이면 바로 보드에서 지운다(`DELETE /api/sessions/:id`, 보드 카드 ×와 같다). 그 밖의 터미널에서 띄운 살아 있는 세션(observed)은 pitwall이 끌 수 없어 항목을 끄고 아래에 "끝난 뒤에 지울 수 있다" 한 줄을 적는다. 오른쪽 클릭만으로는 아무것도 열거나 지우지 않는다.
      - 바뀐 파일 수, 파일 트리, [파일 보기]는 다음 단계(파일 탭, 새 서버 API)에서 넣는다. → 파일 트리는 아래 "파일 탭"(2026-12-01). 바뀐 파일 수·M/A 표시는 아직 아니다.
    - **2026-12-04 worktree 탭 줄 목록 (A안)**: 위 카드 모양(테두리·경로 줄·"정리 가능" 배지·카드 아래 [여기서 세션 시작]·목록 위 [새 worktree…])을 줄 목록으로 바꾼다. 서버·읽는 시점은 그대로.
      - 머리줄: [파일] [worktree] 탭 / [+](새 worktree…, [worktree] 탭과 보드에서만) / [새로고침] / [접기 ›].
      - 지금 칸: 활성 칸 세션의 작업 위치와 같은 worktree를 맨 위에 accent 테두리·옅은 accent 바탕으로, 위에 "지금" 라벨. 메인 폴더거나 목록에 없으면 없다. 정리 가능이어도 지금 칸에만 둔다.
      - 그 아래 "작업 중 N" 묶음(나머지, 브랜치 이름순), 맨 아래 "정리 가능 N" 묶음(이름을 흐린 색으로, 머리줄 툴팁은 정리 가능 기준, 오른쪽 끝 [모두 정리] 글자 버튼). 빈 묶음은 머리줄도 없다.
      - worktree 줄: 브랜치 아이콘 + 이름(툴팁 = 전체 경로). 마우스를 올리거나 줄 안에 포커스가 있을 때만 오른쪽 끝에 [▶](여기서 세션 시작, 끝나지 않은 세션이 없을 때만)·[정리](detached·bare 아님). 처리 중이면 도는 표시가 늘 보인다. 세션이 없고 아이콘이 숨어 있으면 흐린 "세션 없음". 세션 줄은 그 아래 들여 쓴다(위 세션 줄·메뉴 그대로).
      - worktree 줄 오른쪽 클릭 메뉴: [여기서 세션 시작] / [경로 복사] / [탐색기에서 열기] / 구분선 / [정리]. 조건이 안 맞는 항목은 꺼 둔다. [탐색기에서 열기]는 앱이 `explorer.exe <경로>`를 띄우고, 실패하면 목록 위 오류 한 줄.
      - 모든 프로젝트 보기(보드): 지금 칸·하위 묶음 머리줄은 없고, 프로젝트 묶음 안에서 정리 가능을 흐리게 맨 아래로. 목록 맨 위 "정리 가능 N개 · [모두 정리]"는 그대로.
    - **2026-12-01 오른쪽 패널 파일 탭** (목업 `docs/mockups/worktree-tab.html` ①, 13장): 지금 세션 worktree의 폴더 구조를 보고 파일을 눌러 읽는다. 경로를 세션 입력창에 넣을 수 있다.
      - 패널 머리줄의 이름 자리를 탭 두 개 [파일] [worktree]로 바꾼다. [새로고침]·[접기 ›]는 그대로(지금 탭을 다시 읽는다). 처음엔 [파일]. 고른 탭은 컨트롤러에 둔다(크게 보기를 다녀와도 남고, 저장하지 않는다). 300px 폭에 들어가도록 탭은 아이콘 없이 글자만 쓰고, worktree를 읽는 동안은 [새로고침] 자리에 도는 표시를 둔다. [파일] 탭은 한 번 열면 [worktree]를 다녀와도 다시 읽지 않는다.
      - root = 활성 칸 세션의 `workspace`. 위에 한 줄로 그 worktree의 브랜치(없으면 폴더 이름)와 "지금 탭의 worktree". 미분류 세션이면 worktree 탭과 같은 안내 한 줄. 서버가 400(등록된 worktree가 아님, 예: 지워진 worktree)이면 "이 세션의 작업 위치는 이 프로젝트의 worktree가 아닙니다" 한 줄.
      - 목록: `GET /files`의 평평한 목록으로 앱이 트리를 만든다. 폴더 먼저, 그다음 파일, 각각 이름순(대소문자 무시). 처음엔 모두 접힘. 폴더를 누르면 펴고 접는다. 편 폴더 모음은 root마다 컨트롤러에 둔다(앱을 끄면 사라진다). 많은 줄은 보이는 것만 그린다(`ListView.builder`). `truncated`면 맨 아래 "파일이 많아 20,000개까지만 보입니다" 한 줄.
      - root가 바뀌면(활성 칸 세션이 다른 worktree) 다시 읽는다. 같은 root면 다시 읽지 않는다. 파일 감시는 없다(새 파일은 [새로고침]).
      - **파일 이름 검색** (2026-12-01 추가): 목록 위 검색칸. 이미 받은 목록을 앱에서 거른다(서버를 다시 부르지 않는다). 공백으로 나눈 낱말이 모두 경로에 들어 있으면(대소문자 무시) 맞는다. 결과는 평평한 목록으로, 파일 이름에 맞은 것 먼저, 그다음 경로 순. 줄에는 파일 이름 뒤에 폴더 경로를 흐리게. 누르기·[@ 세션에 넣기]·[경로 복사]는 트리 줄과 같다. [×]나 Esc로 지우면 트리로 돌아간다. root가 바뀌면 검색어도 지운다.
        - 비용: 처음 검색할 때 소문자 경로 색인(`FileIndex`)을 한 번 만들고(대문자가 없는 경로는 같은 문자열을 써서 메모리가 늘지 않는다), 글자마다 목록을 한 번만 훑는다. 서버가 정렬해 주므로 다시 정렬하지 않고 "이름에 맞음 / 경로에만 맞음"으로 나누기만 한다. 같은 검색어면 지난 결과를, 폴더를 펴고 접지 않았으면 지난 트리 줄을 그대로 쓴다(세션 상태가 바뀌어 다시 그려도 다시 계산하지 않는다). 2만 개 기준 테스트 모드에서 검색 한 번이 63ms에서 약 2ms로 줄었다.
        - 트리 만들기 비용 (2026-12-02): `FileTree.build`는 노드마다 소문자 이름 키를 한 번만 만들어 정렬 비교에서 `toLowerCase`를 다시 부르지 않고, 직전 부모 폴더를 기억해 같은 폴더 파일이 이어서 올 때(서버 정렬) 부모 경로 자르기·맵 조회를 건너뛴다. 중복 제거는 경로 전체 집합 대신 정렬 뒤 이웃끼리 비교한다(입력 순서와 상관없이 맞다). 디버그 테스트 2만 개 기준 깊은 구조 3.8 → 2.9ms, 한 폴더 1000개씩 9 → 4ms. isolate로 옮기는 것은 2만 개 문자열을 넘기는 비용이 build 자체와 비슷해 하지 않는다.
      - 파일 줄을 누르면 **파일 시트**를 연다(아래). 줄에 마우스를 올리면 끝에 아이콘 두 개: [@ 세션에 넣기] [경로 복사]. 폴더 줄도 같다.
      - **[@ 세션에 넣기]**: 활성 칸 세션의 터미널 입력으로 `@<상대 경로> `(끝에 공백 하나, 구분자 `/`, 폴더도 끝 `/` 없이)를 `pty.input`으로 보낸다. **Enter는 보내지 않는다**(사용자가 이어서 쓰고 직접 보낸다). 보낸 뒤 포커스를 그 터미널로 옮긴다. pitwall이 띄운 세션(`isOwned`)이고 작업 위치가 그 worktree 루트일 때만 보인다(하위 폴더면 `@` 상대 경로가 어긋나므로 두지 않는다. pitwall이 띄운 세션은 늘 루트에서 시작한다). **상태가 `working`·`idle`이거나, Claude가 첫 hook을 보낸 뒤의 `starting`("준비됨")일 때만 누를 수 있다**(2026-12-02 바꿈, 13장. 사용자 보고 "처음 세션 시작했을 때 아무 대화 안 친 채로 파일 mention 하려니 비활성"): 첫 hook(`SessionStart`)이 오면 서버가 세션 id를 tag에서 Claude `session_id`로 바꾸므로(4.5 "묶기 전 id"), `id != tag`면 Claude Code가 떠서 첫 지시를 기다리는 입력칸이 있는 것이다. 묶이기 전(`id == tag`)의 `starting`은 Claude가 아직 뜨는 중이고 폴더 신뢰 확인 같은 선택 메뉴가 떠 있을 수 있어 막는다(툴팁 "Claude가 켜지는 중에는 넣지 않습니다"). `needs_permission`·`needs_input`이면 터미널에 Claude Code 선택 메뉴가 떠 있어 경로의 글자(예 숫자)가 메뉴를 고를 수 있고, 그러면 사용자 응답 없이 권한을 허용하는 셈이 된다(CLAUDE.md 금지). 그때는 비활성이고 툴팁에 "응답을 기다리는 중에는 넣지 않습니다". 경로에 공백이 있으면 막고 툴팁에 이유("공백이 든 경로는 @ 참조 형식이 공식 문서에 없어 넣지 않습니다. [경로 복사]를 쓰세요"). `@` 참조 동작은 공식 문서(code.claude.com common-workflows "Reference files and directories": 파일은 내용, 폴더는 목록, 상대/절대 경로)로 확인했다. 공백·`\` 경로는 문서에 없다.
      - **[경로 복사]**: root 기준 상대 경로(`/`)를 클립보드에. 잠깐 체크 표시.
      - **파일 시트**: 메모리 시트(`ProjectPanelSheet`)와 같은 모양으로 창 오른쪽에서 밀려 나온다(폭 `min(640, 창 폭의 55%)`, 최소 420, 창 높이 전체). 머리줄: 파일 이름, 상대 경로(말줄임), [@ 세션에 넣기](위와 같은 조건. 누르면 시트를 닫고 넣는다: 시트가 떠 있으면 터미널이 키 입력을 받지 못한다), [경로 복사], [닫기]. 본문: mono 글꼴, 왼쪽 줄 번호, 줄바꿈 없이 가로 스크롤, 글자 선택·복사 가능, 줄 단위로 보이는 것만 그린다. `skipped`면 "바이너리 파일이라 보여 주지 않습니다" / "1 MiB가 넘어 보여 주지 않습니다". 오류는 시트 안 한 줄과 [다시 시도]. 바깥(흐린 배경)·Esc·[닫기]로 닫는다. 한 번에 한 파일. 열 때마다 서버에서 다시 읽는다(캐시 없음).
      - 이번에 하지 않는 것: 수정, 파일 내용 검색(grep), 문법 강조, git 변경 표시(M/A), 이미지 미리보기, 웹 UI, 파일 감시, 가운데 파일 탭(목업의 "가운데 읽기 전용 탭"은 시트로 대신한다. 나란히 보기가 필요해지면 다시 정한다).
      - API 타입·호출은 `app/lib/api/`(파일 타입은 `file_types.dart`)에 둔다.
    - 배치는 이진 트리다. 나누면 활성 칸 자리가 [기존 칸 | 새 칸](또는 위/아래)으로 바뀌고 비율은 반반. 같은 칸 위젯은 `GlobalKey`로 옮겨 붙여 터미널 상태(스크롤, 포커스, 구독)가 그대로다.
    - **상태는 하나**: 배치(`SplitLayout`)는 화면 위젯이 아니라 `BoardController.split`에 두고, 화면 이동 상태(`view`·`focusKey`, 13장 2026-11-30 "화면 이동 상태" 결정)와 같은 곳에서 바꾼다. 크게 보기를 열면(`openSession`) 한 칸 배치가 생기고, 크게 보기를 닫으면(`closeSession`, [← 전체 보기], 사이드바 범위 고르기) 버린다. 대시보드로 가도 버리지 않으므로 돌아가기 칩을 누르면 나눠 둔 칸 그대로 돌아온다(웹 `pinnedKeys`가 대시보드를 오가도 남는 것과 같다).
    - **바깥에서 세션 열기**: 카드·사이드바·알림 클릭·새 세션이 모두 부르는 `openSession`은 분할 중이면 탭과 같은 규칙을 쓴다(그 세션이 이미 칸에 있으면 그 칸을 활성, 없으면 활성 칸을 그 세션으로 바꾼다). 분할은 유지되고 칸 수는 늘지 않는다. 단, 이 규칙은 **같은 프로젝트**(`project_id`가 같은 것, 미분류는 미분류끼리) 세션일 때만이다.
    - **분할은 프로젝트마다 (2026-12-02)**: 다른 프로젝트의 세션을 열면 지금 배치를 그 프로젝트 몫으로 남겨 두고(칸이 둘 이상일 때만), 연 세션의 프로젝트 배치로 바꾼다. 그 프로젝트에 남겨 둔 배치가 있으면 그것을 꺼내(그 사이 목록에서 사라진 세션의 칸은 닫고) 위 규칙으로 세션을 보여 주고, 없으면 한 칸부터. 그래서 a 프로젝트를 둘로 나눈 채 b 세션을 열어도 b 화면에 a 세션 칸이 섞이지 않고, a로 돌아오면 나눠 둔 그대로다. 남겨 둔 배치는 앱 메모리에만 두고(세션 key와 칸 모양뿐), 크게 보기를 닫을 때(아래) 함께 버린다.
    - (→ 2026-12-03: 고르기 칸 없음.) 새 칸은 "같은 프로젝트의 세션 고르기" 목록이다. 나눈 칸 세션과 같은 프로젝트 세션을 보드 순서로 보여 주고, 이미 다른 칸에 열린 세션은 "열려 있음"으로 막는다. 고르면 그 칸이 그 세션이 된다. 목록 아래 "새 세션 시작"(그 프로젝트가 등록돼 있을 때만, 미분류는 없음): [바로 시작 (메인 폴더)]은 사이드바 [▶]와 같은 요청(메인 폴더, 첫 지시 없음)을 바로 보내고(→ 2026-12-01: [바로 시작 (새 worktree)], 사이드바 [▶]와 같은 새 worktree 요청), [새 worktree로…]는 그 프로젝트를 고른 새 세션 창(처음 위치 새 worktree, 사이드바와 같은 창)을 연다. 둘 다 `createSession(req, intoPane: 칸 id)`라 만든 세션은 응답을 기다리는 사이 다른 칸을 눌렀어도 그 칸에 열리고 그 칸이 활성이 된다(`openInPane`, 그 칸이 닫혔으면 `openSession` 규칙). 보내는 동안 두 버튼은 막히고, 실패하면 칸 안에 서버 오류를 보이고 고르기는 그대로다.
    - 경계선: 칸 사이 8px 잡기 영역 가운데에 짧은 손잡이(`line` 색, 칸 테두리가 이미 경계를 보여 주므로 전체 길이 선은 겹쳐 그리지 않는다). 마우스를 올리거나 끄는 동안 전체 길이 2px accent 선이 되고 커서가 좌우/상하 크기 조절 모양이 된다. 비율은 칸 최소 크기(폭 240, 높이 140 논리 픽셀)를 지키게 자른다. 공간이 두 최소 크기보다 작으면 반반.
    - 활성 칸: 칸 아무 곳이나 누르면 활성. 활성 칸은 accent 테두리, 나머지는 `line` 테두리. 활성 칸 세션이 크게 보기의 "지금 세션"이다(머리줄 이름·중지, 탭 줄의 활성 탭과 같은 프로젝트 범위). 키 입력은 활성 칸 터미널로만 간다: 터미널은 활성 칸일 때만 스스로 포커스를 잡고(`TerminalPane.autofocus`), 터미널 없는 칸(고르기·observed·끝난 세션)이 활성이 되면 포커스를 터미널 밖으로 옮긴다.
    - (→ 2026-12-03: 화면 전체 탭 줄 없음, 칸마다 탭 줄.) 탭 줄은 분할 중에도 보인다. 탭을 누르면 그 세션이 이미 칸에 있으면 그 칸을 활성으로, 없으면 활성 칸을 그 세션으로 바꾼다.
    - (→ 2026-12-03: 칸 머리줄·[닫기] 없음.) 칸 머리줄(분할 중에만): 세션 이름, 상태 배지, owned이고 끝나지 않았으면 [세션 중지](아이콘, 크게 보기와 같은 확인창), [닫기]. 고르기 칸은 "세션 고르기"와 [닫기]. 본문은 크게 보기와 같다(권한 요청이 답할 수 있으면 그 칸 안에 [허용] [거부], owned는 터미널, observed는 IDE 안내).
    - [닫기]는 확인 없이 칸만 닫는다(세션은 그대로 돈다). 형제 칸(또는 형제 묶음)이 부모 자리를 채운다. 닫은 칸이 활성이었으면 그 자리를 채운 칸의 첫 칸이 활성. 한 칸만 남으면 칸 머리줄과 테두리가 사라지고 보통 크게 보기 모양이 된다.
    - 세션이 지워지면(`session.removed`) 그 칸만 닫힌다. owned는 위 "크게 보기 이동"과 같이 1.5초 기다린다. 이 앱의 중지·자동 지우기로 활성 칸 세션이 지워져도 분할은 유지되고 남은 칸으로 활성이 옮겨 간다. 세션이 있는 칸이 하나도 남지 않으면 보드로 돌아간다. 끝난 세션(스스로 끝남)은 마지막 화면을 볼 수 있게 칸을 닫지 않는다.
    - (→ 2026-12-03: 버리지 않고 프로젝트마다 저장한다.) [← 전체 보기](또는 사이드바에서 범위 고르기)로 보드에 가면 분할은 버린다. 다음에 크게 보기를 열면 한 칸부터. 대시보드는 버리지 않는다(위 "상태는 하나").
- **사이드바 트리와 프로젝트 = 터미널 (앱, 2026-11-30, Orca식 내비게이션)**. 사용자 피드백 원문: "전체 세션 프로젝트가 섞여있어서 헷갈린다. 그리고 프로젝트 누르면 세션 카드형식으로 나오는데 누름과 동시에 그냥 클로드 터미널창 보여지는게 좋을꺼같고 왼쪽 프로젝트 리스트에서 해당 프로젝트 누르면 리스트 하위로 세션 뭐있는지랑 해당 세션들 상태도 보여지면 좋은꺼깥아 orca 처럼". 앱만 바꾼다(웹·서버 그대로, 새 API 없음).
  - **트리**: 프로젝트 줄 맨 앞 폴더 아이콘 자리에 펼침 꺾쇠(`›`, 펼치면 90° 돈다). 펼친 프로젝트 아래에 그 프로젝트 세션이 보드와 같은 순서로 한 줄씩: 들여쓰기 + 왼쪽 옅은 안내선(`lineSoft`), 상태 점(상태 배지 색), 이름(브랜치가 있으면 브랜치(mono), 없으면 `sessionName`), 오른쪽에 짧은 상태 글자(시작 중 / 작업 중 / 승인 대기 / 입력 대기 / 응답 완료 / 종료됨 / 중지됨 / 실패. 한국어 상태 이름은 카드·인박스·웹과 같은 한 벌, 13장 2026-12-01). 대기(`needs_permission`/`needs_input`) 세션은 점에 옅은 hot 고리, 글자는 hot 색 굵게 + `hotBg` pill로 눈에 띄게. 끝난 세션은 이름을 흐리게. 툴팁은 "이름 · 상태". (→ 2026-12-02: 오른쪽 상태 글자는 대기 pill만 남기고 나머지 상태 글자·컨텍스트 게이지는 뺀다. 상태는 점·체크로 본다, 결정 기록) 세션이 하나도 없으면 "세션 없음 · ▶ 시작" 줄 하나([▶]와 같은 바로 시작). → M6.0: 이 줄은 없앤다(프로젝트 줄 [▶]로 시작). 줄 상태 점·개수·대기 배지·[▶]·[⋯]는 그대로다.
  - **펼침**: 프로젝트 줄을 누르면 펼쳐진다(이미 펼쳐져 있으면 그대로). 꺾쇠를 누르면 이동 없이 펼침/접힘만 바꾼다. 기본은 접힘. 펼친 프로젝트 id 목록을 앱 설정 파일(`app_settings.json`의 `sidebar_expanded`, 문자열 배열)에 저장해 다시 켜도 남는다(토큰·경로 없음, 테마 저장과 같은 규칙: 모르는 필드는 그대로, 임시 파일 후 바꿔 넣기, 저장은 한 번에 하나씩 차례로).
  - **프로젝트 줄 누르기 = 그 프로젝트 터미널** (`BoardController.openProject`): 카드 보드로 거르지 않고 바로 크게 보기를 연다. 고르는 세션: 끝나지 않은 세션 중 ① `needs_permission`(50초 뒤 터미널로 넘어가 가장 급하다) ② `needs_input` ③ 나머지. 같은 순위면 `updated_at`(없으면 `started_at`)이 가장 최근인 세션, 그래도 같으면 보드 순서의 뒤쪽. 분할 중이면 `openSession` 규칙 그대로(이미 칸에 있으면 그 칸을 활성, 없으면 활성 칸을 그 세션으로). 대시보드에 있었으면 보드로 돌아간다. 거르기(`filter`)는 "전체 세션"으로 돌려 [← 전체 보기]가 말 그대로 전체(프로젝트별 묶음)로 간다.
  - **살아 있는 세션이 없으면 프로젝트 빈 화면** (`BoardController.projectHome`): 크게 보기를 닫고(분할도 버린다, 범위 고르기와 같다) 터미널 자리에 빈 상태: 프로젝트 이름, "실행 중인 세션이 없습니다"(끝난 세션이 있으면 "끝난 세션 N개는 왼쪽 목록에서 열 수 있습니다"), [바로 시작](사이드바 [▶]와 같은 요청, 보내는 중엔 막힘, 실패는 그 아래 서버 오류) [새 worktree로…](그 프로젝트를 고른 새 세션 창). 만든 세션은 `createSession` → `openSession`이라 터미널이 바로 열린다. 이 화면 동안 `filter`는 그 프로젝트(`ProjectFilter`)라 알림의 "보이는 세션" 판단도 그 프로젝트 범위다. 그 사이 프로젝트가 등록 해제되면 보드로.
  - **세션 줄 누르기 = 그 세션 터미널** (`openSession`, 카드·알림과 같은 규칙. 분할 중이면 활성 칸에 연다, 이미 다른 칸에 있으면 그 칸을 활성). 지금 보고 있는 세션 줄(보드 보기에서 `focusKey`)은 줄 배경 + 왼쪽 accent 선 + 굵은 글자로 강조, 분할의 다른 칸에 열린 세션은 글자만 한 단계 진하게. 프로젝트 줄은 그 프로젝트 빈 화면을 볼 때 강조하고, 지금 세션이 그 프로젝트에 있으면 이름만 진하게 한다. "전체 세션"·"미분류" 줄은 크게 보기·빈 화면이 아닐 때 그 범위면 강조.
  - **"전체 세션" 보드는 프로젝트별로 묶는다** (→ M6.0: 상태 묶음 "나를 기다림/작업 중/완료"로 바뀐다. 아래 "M6.0 UI 개편" 보드): 등록된 프로젝트 순서대로 머리글(꺾쇠 없는 폴더 아이콘, 이름 버튼(누르면 `openProject`), 살아 있는 수, 대기 수) + 그 아래 카드 그리드. 세션 없는 프로젝트는 머리글도 없다. 미분류(그리고 목록에 아직 없는 프로젝트 id)는 맨 뒤 "미분류" 묶음. "미분류" 범위나 테스트용 프로젝트 범위(`setFilter(ProjectFilter)`)는 묶지 않고 예전처럼 한 그리드.
  - 그대로인 것: [⋯] 메뉴(메모리/Git, 새 worktree, 등록 해제), [▶], 상태 점·개수, 알림 클릭 → `openSession`, 돌아가기 칩, 같은 프로젝트 탭, 분할, 터미널 입력.
- **세션 그룹 (앱, 2026-12-03, 사용자 피드백 "프로젝트 하위에서도 그룹을 만들어 세션1,2,3은 대응, 4,5,6은 개발처럼 나눠 보기")**. 목업 `docs/mockups/session-groups.html`의 A안(사이드바만, 사용자 선택), 모양은 v2(아래 "모양"). 프로젝트 안에서 사용자가 이름을 붙인 그룹으로 세션 줄을 묶는다. 탭 줄·보드·분할은 그대로다.
  - **저장** (사용자 결정: 디스크를 거의 쓰지 않고, 지우면 남는 것이 없게): 그룹 목록은 서버 `config.toml`의 그 `[[projects]]` 안 `groups`(`{ id, name }`, 없으면 키를 쓰지 않는다), 세션이 어느 그룹인지는 서버 메모리의 `Session.group`뿐이다(서버가 켜져 있는 동안. `sessions.json`에 두지 않는다, 2026-12-04). 새 파일을 만들지 않고, 앱 설정 파일에도 그룹을 두지 않는다. 그룹 접힘은 앱 메모리에만 둔다(기본 펼침, 저장하지 않음).
  - **정리**: 그룹 풀기 → 그 그룹의 세션에서 곧바로 지운다. 프로젝트 등록 해제 → 그룹 목록이 프로젝트 항목과 함께 사라지고 세션의 `group`도 지운다. 디스크에는 그룹 목록(`config.toml`)만 있다. 프로젝트당 그룹 20개, 이름 40자 상한.
  - **세션은 늘 "그룹 없음"으로 시작한다** (사용자 결정 2026-12-04 "세션은 무조건 group 없이 만들어지는걸로"): 새 세션, [이어서 하기]·가져오기로 다시 연 세션 모두. 그룹 줄의 "이 그룹에서 새 세션"은 두지 않는다. 처음(2026-12-03)에는 다시 연 세션이 원래 그룹으로 돌아갔으나 바꿨다. observed·owned 모두 서버가 켜져 있는 동안만 기억한다.
  - **모양 (2026-12-04 v2, 목업 `docs/mockups/session-groups-v2.html` A "폴더", 사용자 선택)**: 처음 모양("그룹 없음" 제목 줄이 마지막)이 이상하다는 피드백("그룹핑한거 ui 이상하다")으로 다시 그렸다. 그룹이 하나라도 있는 프로젝트를 펼치면 위에서부터 그룹 없는 세션 줄(제목 줄 없이, 지금 세션 줄과 같은 자리) → 그룹 폴더들(저장된 순서). 그룹 줄: 꺾쇠(누르면 접기/펴기) + 폴더 아이콘(펼침이면 열린 폴더) + 이름(`fg2`, 590) + 살아 있는 세션 수(흐린 작은 숫자). 그 그룹 세션 줄은 한 단계(12px) 안쪽. 빈 그룹도 보인다(끌어 넣을 자리). 그룹 줄에는 [⋯]가 없다(오른쪽 클릭). 그룹이 하나도 없는 프로젝트는 지금과 똑같다. 세션 줄 모양·"끝난 N개"·"이어서 하기" 줄은 그대로이고, 끝난 세션은 "끝난 N개"를 펼쳤을 때 자기 그룹 안에 보인다.
  - **만들기·이름 바꾸기**: 프로젝트 오른쪽 클릭(또는 [⋯]) "새 그룹", 또는 세션 줄 오른쪽 클릭 → "그룹으로 옮기기" → "새 그룹…". 창을 띄우지 않고 그룹들 맨 아래에 입력칸 줄이 생긴다(Enter·다른 곳 누르기 = 만들기, Esc = 취소, 비었으면 취소, 40자에서 더 입력되지 않는다). 세션 줄에서 만들었으면 만든 뒤 그 세션을 넣는다. 이름 바꾸기는 그룹 줄 오른쪽 클릭 → "이름 바꾸기"로 그 줄이 입력칸이 된다(같은 규칙). 실패하면 오류 배너.
  - **옮기기**: 세션 줄을 끌어 그룹 폴더(그룹 줄이나 그 그룹 세션 줄 위 아무 데나)에 놓으면 그 그룹으로, 프로젝트 줄이나 그룹 없는 세션 줄 위에 놓으면 그룹에서 뺀다(사용자 요청 "세션도 마우스로 끌어서 group으로 넣을수있게"). 놓일 곳은 accent 테두리와 옅은 accent 바탕. 다른 프로젝트에는 놓을 수 없다. 또는 세션 줄 오른쪽 클릭 → "그룹으로 옮기기" → 그룹들(지금 그룹은 체크, 막힘) / "그룹에서 빼기"(그룹에 있을 때만) / "새 그룹…". 저장은 `PATCH /api/sessions/:id { group }`, 화면은 `session.upserted`로 바뀐다.
  - **그룹 순서** (사용자 요청 "group도 그안에서 마우스로 이동 가능"): 그룹 줄을 끌어 다른 그룹 폴더 위·아래 절반에 놓으면 그 앞·뒤로 옮긴다(놓일 자리에 2px accent 선). 같은 프로젝트 안에서만. 저장은 `PATCH /api/projects/:id/groups/:group_id { position }`(서버 `config.toml`의 `groups` 배열 순서, 새 저장 값 없음).
  - **그룹 풀기**: 그룹 줄 오른쪽 클릭 → "그룹 풀기". 확인창 없이 바로(세션은 멈추지 않고 그룹 없는 세션이 된다). 그룹 목록은 그룹 API 응답 뒤 `GET /api/projects`로 다시 읽는다.
  - **오른쪽 클릭 메뉴** (사용자 요청 "웬만하면 오른쪽 마우스 액션좀 넣자"): 프로젝트 줄 오른쪽 클릭은 [⋯]와 같은 메뉴를 누른 자리에 연다([⋯]는 남긴다, 사용자 결정 2026-12-04). 메뉴의 "위로 이동"/"아래로 이동"은 뺐다(끌어서 순서 바꾸기만). 그룹 줄: 이름 바꾸기 / 그룹 풀기. 세션 줄 (2026-12-04 사용자 요청 "세션 줄 메뉴에 세항목 넣자"): 그룹으로 옮기기 ▸ / 이름 바꾸기(탭과 같은 이름 창 `askSessionName`) / 작업 위치 경로 복사 / 구분선 / 세션 중지(owned이고 살아 있을 때만, 탭·오른쪽 패널과 같은 확인창 `confirmStopSession`). 그룹이 없는 프로젝트에서도 같은 메뉴다. 공용 위젯 `app/lib/ui/context_menu.dart`(`ContextMenuRegion`, 메뉴 모양은 `pwMenuStyle`·`pwMenuItemStyle`).
- **사이드바 개편 (앱, 2026-12-02, B안)** (목업 `docs/mockups/sidebar-refresh.html`, 13장). 사용자 요청 원문: "왼쪽 목록 리스트 ui 개선하고싶은데 일단 프로젝트 위치도 좀 변경했으면 좋겠도 모양도 변경했으면 좋겠고 각 프로젝트가 구분이 좀 잘 가게 했으면좋겠는데 우리 ui 컨셉은 모던하고 심플하고 깔끔하게 하는게 목적이야", 목업 세 안 중 "B가 좋다", "B이긴 하지만 A의 그 색깔은 좋은거같아 B는 너무 진하다", 위치 변경 = "끌어서 순서 바꾸기". 앱만 바꾼다(웹·서버 그대로, 새 API 없음).
  - **순서** (위에서부터): 섹션 제목 "프로젝트" [+] → "전체 세션" → 프로젝트들 → "미분류" → 서버 오류 → "나를 기다리는 세션" 인박스(예전 맨 위에서 프로젝트 아래로) → 아래쪽 연결 상태 줄. 섹션 제목 글자는 `faint` 대신 `muted`(대비 3.3:1 → 6:1).
  - **프로젝트 줄**: 꺾쇠 + 20px 둥근 사각 아이콘(이름 첫 글자, `trim` 뒤 첫 grapheme 대문자, 빈 이름은 `?`) + 이름 13.5px. 오른쪽은 대기 세션이 있으면 대기 수 배지(`hotBg` 바탕, `hot` 글자)와 대기를 뺀 상태 점, 없으면 상태 점만. 프로젝트 줄 사이(첫 줄 위는 빼고)에 1px `lineSoft` 구분선.
  - **프로젝트 색**: 프로젝트 id의 FNV-1a 32비트 해시 `% 6`으로 6색 중 하나. 저장하지 않고 고르는 설정도 없다(나중 과제). 다크(Dracula 바탕, purple·pink·blue는 한 단계 밝게) `#C6A3FA` `#8BE9FD` `#FF8ACD` `#50FA7B` `#F1FA8C` `#9AAEFF`, 라이트 `#5B21B6` `#155E75` `#9D174D` `#065F46` `#854D0E` `#1D4ED8`. 주황은 "대기"(`hot`) 뜻이라 뺐다. 아이콘 바탕은 그 색 알파 0.12, 글자는 그 색(목업 A의 옅은 색). 글자는 실제 아이콘 바탕(그 옅은 색을 `panel`, 호버면 `fillHover`까지 섞은 것) 대비 4.5:1 이상. 대기 배지는 종류별 개수("승인 대기: 1, 입력 대기: 2")를 접근성 라벨로 읽힌다. 프로젝트 목록은 사이드바 스크롤 안의 sliver라 끌면서 위·아래 가장자리에 닿으면 사이드바가 스크롤된다.
  - **세션 줄**: 펼친 프로젝트의 세션·"끝난 N개"·이어서 하기 줄 왼쪽 안내선을 그 프로젝트 색(알파 0.45, 1.5px)으로. 지금 보는 세션 줄의 왼쪽 강조선은 프로젝트 색, 배경은 그 색 알파 0.14.
  - **순서 바꾸기**: 프로젝트 줄 아무 데나 누른 채 움직이면 끌기가 된다(손잡이 없음. 2026-12-02 사용자 요청 "줄 전체는 안돼?"). 6px(`dragSlop`)을 움직여야 끌기가 되고, 그 전에 떼면 지금처럼 클릭(그 프로젝트 터미널 열기)이다. **끄는 동안 아무것도 접거나 옮기지 않는다** (2026-12-04 사용자 결정, 아래): 잡은 줄은 제자리에서 흐려지고(알파 0.4), 마우스 옆에 프로젝트 이름표가 따라오며, 놓일 자리에 2px accent 가로선이 보인다. 놓일 자리는 포인터가 어느 프로젝트 묶음(줄 + 펼친 세션)의 위 절반이면 그 앞, 아래 절반이면 그 뒤, 목록 맨 아래보다 아래면 맨 끝. 제자리(자기 앞·뒤)면 선이 없고 놓아도 그대로다. 그래서 긴 프로젝트를 옮길 때도, 긴 프로젝트 위로 옮길 때도 놓고 싶은 곳을 가리키기만 하면 된다. 구분선·바탕색은 바뀌지 않는다(2026-12-02 사용자 피드백). 포인터가 목록 위·아래 가장자리 32px 안이면 사이드바를 굴리고 놓일 자리를 다시 계산한다. 처음(2026-12-02)에는 끄는 동안 모든 프로젝트를 접어 한 줄 높이만큼 움직이면 자리가 바뀌게 했으나, 위 프로젝트가 접히면서 잡은 줄이 마우스에서 튀거나(또는 목록이 마우스 쪽으로 끌려와) 사용자가 "여전히 이상해"라고 해서 바꿨다. [⋯] 메뉴의 "위로/아래로 이동"은 2026-12-04에 뺐다(사용자 결정, 끌기만). 순서는 앱 설정 `app_settings.json`의 `project_order`(문자열 배열, 화면 순서 그대로)에 저장한다. 저장된 순서에 있는 프로젝트가 먼저, 없는 프로젝트(새로 추가)는 서버 순서대로 그 뒤. 없는 id는 무시한다. 배열이 아니거나 깨졌으면 빈 순서(서버 순서). 저장 규칙은 `sidebar_expanded`와 같다(모르는 필드 그대로, 임시 파일 후 바꿔 넣기).
  - 그대로인 것: 펼침·저장, 프로젝트 줄 누르기 = 터미널, [▶]·[⋯], 끝난 세션 접기, 이어서 하기, 컨텍스트 %, 연결 상태 줄·펫 버튼, 키보드 이동.
- **알림 (앱, 2026-11-30)**. 웹 8장 "알림" 규칙에 데스크톱 동작을 더한다.
  - **언제**: 세션 상태가 `needs_permission`/`needs_input`으로 **바뀔 때** 한 번 (웹 `trackWaiting`과 같다. owned 세션은 tag로 기억해 id가 바뀌어도 다시 알리지 않는다). 같은 상태가 다시 와도(스냅샷, 재연결, 같은 요청) 다시 알리지 않고, 다른 상태로 갔다가 돌아오면 다시 알린다. `needs_permission` ↔ `needs_input`도 바뀐 것이다.
  - **설정**: `config.toml`의 `[notifications]` `needs_permission`/`needs_input`/`done`(기본 true/true/true, 5장. 완료도 2026-12-01부터 기본으로 켠다)을 따른다. `done`은 상단 바 "완료"와 같은 분류(`idle`, `ended`)로 바뀔 때다. `idle` ↔ `ended`는 같은 "완료"라 다시 알리지 않는다. 처음 보는 세션이 이미 완료 상태면 알리지 않는다(앱을 켤 때 끝난 세션이 한꺼번에 알려지지 않게).
    - 서버에 설정을 내려주는 API가 없어서, 앱이 `runtime.json`과 같은 폴더(7.1 규칙)의 `config.toml`을 **읽기만** 한다. 알릴 일이 생길 때마다 다시 읽어 고친 값이 바로 적용된다. 파일이 없거나 깨졌거나 값이 true/false가 아니면 기본값. `[notifications]` 표 안의 `키 = true|false`와 최상위 `notifications.키 = …`만 읽는 최소 파서다.
    - → 2026-12-01: 사용자가 설정 창 "알림"에서 켬·끔을 바꿀 수 있다. 바꾼 값은 앱 설정 `app_settings.json`의 `notifications`(`needs_permission`/`needs_input`/`done` → bool)에 저장하고 `config.toml`보다 앞선다. 바꾼 적 없는 값은 위처럼 `config.toml`, 없으면 켬이다. 앱은 여전히 `config.toml`을 쓰지 않는다(서버가 프로젝트를 저장할 때 자기가 가진 값으로 통째로 다시 써서 앱이 쓴 값이 사라진다).
  - **띄우지 않는 경우**: 앱 창이 앞에 있고 그 세션이 화면에 보일 때. "보인다"는 크게 보기로 그 세션을 보고 있거나(분할 중이면 어느 칸에든 열려 있으면, `BoardController.split`), 보드(크게 보기 아님)에서 지금 거른 범위에 그 세션이 들어 있는 경우다. 대시보드(M5.4 `view = dashboard`)를 보고 있으면 크게 보던 세션(돌아가기 칩)이 남아 있어도 어떤 세션도 보이지 않는 것으로 본다. 웹은 창에 포커스가 있으면 모두 알리지 않지만, 앱은 다른 세션 크게 보기(터미널)에 들어가 있으면 대기 세션 카드가 안 보이므로 알린다(사용자 지시).
  - **모양**: Windows 알림. 제목은 세션 이름(`sessionName` 규칙), 본문은 상태 문구("권한 요청을 기다립니다" / "입력을 기다립니다" / "작업을 마쳤습니다")뿐이다. 프롬프트, 도구 입력, 권한 요약, Claude 메시지는 넣지 않는다(7장 5항 취지. 알림 센터에 기록이 남는다). 한 번에 여러 세션이면 알림 하나로 묶는다("세션 N개를 확인하세요" + 이름 최대 3개).
  - **누르면**: 앱 창을 앞으로(최소화돼 있으면 복원) 가져오고 그 세션 크게 보기를 연다. 카드 클릭과 같은 `BoardController.openSession`이라 대시보드에 있었으면 보드로 돌아가고, 이후 대시보드의 돌아가기 칩도 이 세션을 가리킨다(따로 기억하는 상태 없음). 묶음 알림이거나 세션이 이미 없으면 창만 앞으로 가져온다. 알림에는 [허용] 같은 버튼이 없다. 권한 응답은 앱 화면의 버튼으로만 한다.
  - **작업 표시줄 깜빡임**: 알릴 일이 생겼는데 창이 앞에 있지 않으면 작업 표시줄 아이콘을 깜빡인다(`FlashWindowEx`, 창이 앞으로 오면 멈춘다). 설정에서 끈 종류는 깜빡이지도 않는다.
  - **창 제목**: 대기(`needs_permission` + `needs_input`) 세션 수를 붙인다. `pitwall (2)`, 0이면 `pitwall`. 거른 범위와 상관없이 전체 수다. 트레이 아이콘 툴팁도 같다.
  - **구현**: 플러그인 없이 Windows 런너(`app/windows/runner/desktop_channel.cpp`)가 Win32를 부르고 메서드 채널 `pitwall/desktop`으로 연다. 앱 → 런너: `setTitle {title}`, `isForeground` → bool, `flash`, `bringToFront`, `notify {key?, title, body}`. 런너 → 앱: `notificationClicked {key?}`. 알림은 트레이 아이콘 풍선(`Shell_NotifyIconW` `NIF_INFO`, Windows 10/11에서는 토스트로 보이고 알림 센터에 남는다)이다. 트레이 아이콘은 첫 알림 때 생기고 앱이 끝나면 지운다. 아이콘을 눌러도 창이 앞으로 온다. 판단 로직은 `app/lib/notify/`의 순수 Dart이고, 채널이 없으면(테스트, 다른 OS) 조용히 아무것도 하지 않는다.
- **M5.5 메모리/Git 패널** (웹 8장 "오른쪽 패널"과 같은 동작. 새 API 없음, 6.1 메모리·git API 그대로).
  - **여는 방법**: 공개 함수 `showProjectPanels(context, controller, project)`(`app/lib/ui/project_panels.dart`) 하나. 프로젝트 이름을 누르는 것(필터)으로는 절대 열리지 않는다(13장 2026-11-15 결정과 같은 이유). 사이드바 [⋯] 메뉴의 "메모리/Git 보기"가 이 함수를 부른다(사이드바 `onOpenPanels` 콜백 → `main.dart`의 `openProjectPanels`가 프로젝트 id로 `ProjectSummary`를 찾아 부른다. 그 사이 등록 해제됐으면 열지 않는다).
  - **모양**: 창 오른쪽에서 밀려 나오는 시트(폭 `min(640, 창 폭의 55%)`, 최소 420, 창 높이 전체). 웹처럼 보드 옆에 붙는 칸이 아니라 보드 위에 떠서, 보드·크게 보기·분할 레이아웃을 건드리지 않는다. 바깥(흐린 배경)을 누르거나 Esc나 머리의 [닫기]로 닫는다. 메모리에 저장하지 않은 수정이 있으면 닫기 전에 "저장하지 않은 수정을 버릴까요?"를 묻는다. 열린 프로젝트가 목록에서 사라지면(등록 해제) 시트도 닫는다.
  - 머리: 프로젝트 이름, 경로(mono, 말줄임, 툴팁), [닫기]. 그 아래 [메모리] [Git] 탭. 탭을 오가도 편집 중인 메모리는 남는다.
  - **메모리 탭**: 왼쪽 파일 목록(건너뛴 파일은 아래에 이유와 함께), 오른쪽 편집 칸(mono)과 [되돌리기] [저장]. 규칙은 8장 "오른쪽 패널"의 메모리 항목 그대로다: 저장은 편집을 시작한 내용의 해시를 `base_hash`로 보낸다. 409는 덮어쓰지 않고 안내와 최신 내용을 보여 준 뒤 [최신 내용 불러오기](내 수정 버림) / [그래도 내 내용으로 저장](최신 해시로, 파일이 지워졌으면 `base_hash: null`로 다시 저장) 중 사용자가 고른다. 다른 파일을 고를 때 저장하지 않은 수정이 있으면 확인한다.
  - **"방금 변경됨"**: `BoardController`가 `/ws`의 `memory.changed`를 프로젝트별 번호(`MemoryRevisions`)로 올리고, 열린 패널이 그 번호가 바뀌면 목록을 다시 읽는다. 해시 비교 규칙(내 저장이 만든 이벤트는 표시 안 함, 저장 요청 중 온 이벤트는 저장 응답 해시와 비교, 편집 안 한 파일은 바로 최신 내용, 편집 중이면 내 수정 유지 + 표시)은 웹과 같다. 앱은 `/ws`가 다시 열릴 때마다(끊긴 사이 이벤트를 놓쳤을 수 있다) 모든 프로젝트 번호를 올려 열린 패널이 다시 읽게 한다.
  - 저장이 끝났는데 그 사이 사용자가 더 고쳤으면 편집은 남기고 기준 해시만 저장 응답의 해시로 바꾼다(다음 저장이 내 저장과 충돌하지 않게).
  - **Git 탭**: 현재 브랜치(detached면 "detached HEAD"), 변경 파일 수, worktree 목록(경로 mono + 브랜치/detached/bare), 최근 커밋 10개(짧은 해시, 제목, 작성자 · 날짜), [새로고침]. 실패(422)는 git 오류 문구를 그대로 보인다. 탭을 처음 열 때 읽는다.
- **펫 (앱, 2026-11-30)**. 사용자 요청 원문: "orca 보면 pet 이런거있자나 우리도 방해되지 않을 특정 위치에 펫 놔둘수있게 할수있나? svg 올리면." 세션 상태를 보여 주는 작은 데스크톱 컴패니언이다. 앱만의 기능이고 새 API·서버 변경은 없다. 코드는 `app/lib/pet/`에 모은다.
  - **상태 매핑** (`petMoodOf`, 순수 함수, 거른 범위와 상관없이 전체 세션): `needs_permission`/`needs_input`이 하나라도 있으면 `waiting`, 아니면 `working`이 하나라도 있으면 `working`, 아니면 세션이 하나 이상 있으면(모두 `starting`/`idle`/`ended`/`failed`/`stopped`/모르는 상태) `done`. `starting`은 "준비됨"(첫 지시를 기다림)이라 작업 중으로 세지 않는다(2026-12-01, 13장. 그전에는 "시작 중"이라 `working`으로 셌다), 세션이 없으면 `idle`. `done`은 **잠깐**만이다: `working`/`waiting`에서 `done`으로 바뀐 순간부터 4초 동안만 보이고 그 뒤 `idle`. 앱을 켰을 때(또는 펫을 켰을 때) 이미 다 끝나 있으면 `done`을 건너뛰고 `idle`이다(알림의 "완료 첫 관찰 무시"와 같은 이유).
  - **그림**: 펫마다 기본 SVG 하나(`base`)와 선택인 상태별 SVG(`idle`/`working`/`waiting`/`done`). 지금 상태의 SVG가 있으면 그것, 없으면 기본 SVG를 그린다. 상태 움직임은 SVG와 상관없이 상태마다 같고, 뜨는 높이는 px 고정이 아니라 **펫 크기의 비율**이다(2026-11-30 사용자 피드백 "별로 움직이는지 모르겠다"로 키움): `working` 가볍게 위아래(1.2초, 크기의 6%), `waiting` 통통 튀기(0.9초, 14%) + 살짝 크게(1.08배) + 뒤에 옅은 `hot` 후광, `idle` 숨쉬기(3.2초, 위아래 3% + 0.95~1.0배) + 불투명도 0.9, `done` 한 번 점프(0.7초, 22%) 후 멈춤. 크기 변화는 바닥 가운데 기준. SVG가 스스로 움직이면(아래 "움직이는 SVG") 상태 움직임은 절반(높이·배율 변화 모두)만 얹는다(둘이 겹쳐 어지럽지 않게, 불투명도는 그대로). 값은 `petPose` 테스트로 고정한다. 앱에 내장 펫 하나가 있다: 레이싱 헬멧을 쓴 동그란 드라이버 **"피트"**(2026-12-02 바꿈, 목업 `docs/mockups/pet-character.html` A안, 13장. 직접 그린 단순한 도형, 저장소 MIT). 기본·쉼은 `app/assets/pets/default.svg`(SVG 자체 움직임 없음: 쉬는 동안 펫 시계가 초당 4장으로 머물게), 상태별은 `default-working.svg`(바이저 안 눈이 좌우로, 속도선), `default-waiting.svg`(주황 눈 + 깜박이는 느낌표), `default-done.svg`(흔드는 체커 깃발). 상태별 그림의 움직임은 "움직이는 SVG"의 CSS 부분 집합만 쓴다. 고른 가져온 펫이 없으면 `PetController`가 이 네 장을 가져온 펫처럼 불러 칸별 그림으로 쓴다(앱 시작 때 한 번, 별도 isolate에서 층 나누기). 불러오기에 실패하면 지금처럼 `default.svg` 한 장(`builtinPetPicture`)으로 떨어진다.
  - **움직이는 SVG (CSS 애니메이션 부분 집합, 2026-11-30)**: `flutter_svg`는 CSS 애니메이션을 그리지 않아, `<style>`의 `@keyframes`로 움직이는 SVG가 정지 그림이 됐다. 앱이 직접 부분 집합을 읽어 움직인다(`pet_css.dart`, `pet_anim.dart`).
    - 읽는 것: `<style>` 안의 `#id`·`.class` 선택자(태그를 붙여도 됨, 쉼표 목록)와 요소의 `style` 속성에서 `animation`(줄임형과 개별 속성: 이름, 길이, timing-function, delay, iteration-count, direction), `transform-origin`(px·%·키워드), `transform-box`. timing은 `linear`/`ease`/`ease-in`/`ease-out`/`ease-in-out`/`cubic-bezier()`, delay는 음수 포함, 반복은 `infinite` 또는 숫자, 방향은 `normal`/`reverse`/`alternate`/`alternate-reverse`. `@keyframes`는 퍼센트·`from`/`to`·묶음(`0%,100%`). 키프레임 속성은 `transform`의 `rotate`(deg/turn/rad/grad), `scale`/`scaleX`/`scaleY`, `translate`/`translateX`/`translateY`(px)와 `opacity`.
    - 무시하는 것: 그 밖의 속성(색, `fill`, path `d` 등)은 그 속성만 무시. `transform` 안에 모르는 함수·단위(`skew`, `matrix`, `%` translate 등)가 하나라도 있으면 그 키프레임의 transform을 무시. `steps()`·`step-start`/`step-end`는 `linear`로 근사. 키프레임별 timing, `@media` 등 다른 @규칙, 자손·속성 선택자, SMIL(`<animate>`), `fill-mode`(시작 전·끝난 뒤는 기본 상태), `play-state`. 어떤 입력에도 예외를 밖으로 내지 않고, 구조가 깨지면 빈 시트(정지 그림).
    - 그리는 법(**층 방식**): 애니메이션이 걸린 요소마다 "그 요소의 그림만 남긴" 같은 viewBox의 SVG 층을 만들고, 사이의 정적 그림도 문서 순서를 지키며 층으로 묶는다. 층들을 `Stack`에 문서 순서로 쌓고 층마다 Flutter `Transform`과 불투명도만 프레임마다 바꾼다(SVG는 다시 파싱하지 않는다). 구운 층의 불투명도(층 애니메이션 × 상태 움직임)는 `RawImage`의 그리기 알파로 주고 `Opacity` 위젯을 쓰지 않는다(층마다 합성 레이어가 생긴다, 13장 2026-12-02). 굽기 전(`SvgPicture`)에만 `Opacity`를 쓴다. 층 그림은 처음 한 번 `펫 크기 × devicePixelRatio` 비트맵으로 구워 두고 프레임마다 그 비트맵만 옮겨 그린다(굽는 동안은 그 층의 `SvgPicture`). Impeller(Flutter 3.50 Windows 기본)에는 래스터 캐시가 없어 `RepaintBoundary`로 감싸도 층 그림(마스크·블러·그림자 필터 포함)을 프레임마다 다시 그리기 때문이다(13장 2026-12-01). 앱은 지금 Skia로 그리지만(13장 2026-12-02 렌더러), 층마다 변환·불투명도가 프레임마다 바뀌어 래스터 캐시에 기대지 않고 굽기를 그대로 둔다. 층을 SVG로 읽을 때 flutter_svg 전역 캐시에 컴파일한 바이트가 남으므로 펫 위젯이 생길 때 그 상한을 4MB로 줄인다(`petSvgCacheBytes`, 기본 32MB). `transform-origin`은 viewBox 좌표를 `BoxFit.contain` 배치에 맞춰 위젯 좌표로 옮긴다. 중첩된 애니메이션 요소(예: 링 회전 안의 아이 hop)는 바깥부터 체인으로 합성하고, class로 여러 요소에 같은 애니메이션이 걸리면 요소마다 층이다. 움직이는 요소의 `transform` 속성은 CSS가 덮으므로 무시한다.
    - 층은 **16개까지**(2026-12-02 32에서 낮춤, 13장). 문서 순서로 하나씩 더해 보고 넘으면 그 요소(와 그 아래)는 정적 층에 남는다. 이어지는 정적 그림은 이미 한 층으로 묶이므로 상한은 움직이는 요소 수만 줄인다(움직이는 요소가 15개 이하인 펫은 그대로다). 층 만들기·미리 파싱은 불러올 때 한 번, 별도 isolate에서 한다.
    - 굽기는 **한 프레임에 한 장**이다(2026-12-02, 13장): 층(또는 정지 그림)을 하나 구울 때마다 다음 프레임까지 기다린다. 펫을 켜거나 그림이 바뀔 때 층 16장을 한 프레임에 몰아 구워 화면이 튀던 것을 나눈다. 다 구울 때까지는 지금처럼 바로 전 비트맵(처음이면 `SvgPicture`)을 그린다.
    - 시계는 상태 움직임과 같은 **끊어 그리는 시계** 하나다(아래 "프레임"). 상태 움직임과 같은 규칙으로 멈춘다(아래 CPU).
  - **프레임 (2026-12-02 바꿈, 13장. Orca처럼 끊어 그린다)**: 펫은 vsync(60fps)마다 그리지 않고 `Timer`로 정해진 간격에만 한 장씩 그린다. 움직이는 SVG가 있거나 상태가 `working`/`waiting`/`done`이면 **약 67ms(초당 15장)**, 움직이는 SVG 없이 `idle`이면 **250ms(초당 4장)**. 처음에는 Orca 스프라이트처럼 8장·2장이었는데 사용자가 "pet 움직이는 거 버벅거리는 것 같다"고 해 15장·4장으로 올렸다(2026-12-02, 13장). 창 전체를 다시 그리는 횟수는 60fps 때의 약 1/4이다. `Ticker`·`AnimationController`는 쓰지 않는다: 둘이 도는 동안 Flutter는 vsync마다 `compositeFrame`을 하고, Windows Flutter는 프레임마다 창 전체를 다시 그려 내보내 펫이 작아도 GPU가 창 전체를 초당 60번 그렸다(docs/perf/2026-12-02 3.1). Orca(Chromium)는 펫 영역만 다시 그려 같은 움직임이 거의 공짜이고, Flutter에서는 그릴 장수를 줄이는 것이 같은 효과를 내는 길이다. 그리는 위치(상태 움직임 진행도, SVG 시계)는 프레임 시각(실제 경과 시간)으로 계산한다: Dart `Timer`가 늦게 깨어나도(이 PC에서 33ms Timer가 46~113ms, 13장 2026-12-01) 그 장이 늦게 뜰 뿐 움직임이 밀리거나 느려지지 않는다. 다음 장은 경과 시간이 간격의 배수가 되는 때로 맞춰 예약해 늦은 깨어남이 쌓이지 않는다. 테스트는 `debugPetClocksRunning`(돌고 있는 펫 시계 수)으로 멈춤을 확인한다.
  - **CPU**: 상태 움직임과 SVG 자체 움직임은 위의 끊어 그리는 시계 하나를 같이 쓴다. 창이 **숨겨지거나 최소화**(`hidden`/`paused`/`detached`)면 둘 다 멈춘다. 포커스만 잃은 `inactive`에서는 **3초까지만** 움직이고 그 뒤 둘 다 멈춘다(Windows는 옆 창을 보기만 해도 `inactive`라 바로 멈추면 터미널을 보는 동안 펫이 멈춰 보였고, 다른 창에 완전히 가려져도 `hidden`을 알리지 않아 계속 움직이게 두면 뒤에 깔린 창이 프레임마다 그렸다, 13장 2026-12-01). `resumed`가 되면 바로 다시 움직이고, `inactive`인 채로 펫 상태(`mood`)가 바뀌면 바로 움직이며 그때부터 다시 3초를 센다(10초였을 때 세션이 많으면 상태가 자주 바뀌어 뒤에 있는 창도 거의 늘 움직였다, 13장 2026-12-02). `MediaQuery.disableAnimations`면 층 없이 원래 SVG 한 장을 정지로 그리고 프레임을 요청하지 않는다. `done`은 한 번 돌고 멈춘다(SVG 자체 움직임이 없으면 프레임 요청도 멈춤). 펫이 꺼져 있으면 위젯이 없고 고른 펫 그림도 읽어 두지 않는다(켜면 다시 읽는다). 정지 그림(내장 펫, 층 없는 SVG, 애니메이션 줄이기의 한 장)도 층처럼 한 번 비트맵으로 구워 그린다: 펫이 멈춰 있어도 터미널 출력 등으로 창이 다시 그려지면 Impeller가 벡터·블러를 다시 그리기 때문이다. 구운 비트맵은 화면 픽셀의 1.25배로 굽고(`petBakePixels`), (그림, 층인지, 크기, dpr)마다 펫 위젯 안에 최근 3벌까지(합계 픽셀 상한 `petBakeBudgetPixels`의 2배) 두고, 상태별 그림으로 바뀔 때 이미 구운 것이면 바로 그 비트맵을 쓴다. 새로 굽는 동안은 바로 전 비트맵(그 그림 그대로)을 계속 그리고 `SvgPicture`로 돌아가지 않는다(상태가 바뀔 때마다 벡터 그리기로 떨어지지 않게). 처음 한 번은 구운 것이 없으니 `SvgPicture`다. 펫 오버레이는 자기 `RepaintBoundary` 안에 있어 펫 프레임이 셸의 다른 부분을 다시 칠하지 않는다(13장 2026-12-01 "앱 성능 2차").
  - **말풍선**: `waiting`이고 설정이 켜져 있으면(기본 켬) 펫 위에 짧은 말풍선. 첫 줄은 개수: 모두 권한이면 "승인 대기 N개", 모두 입력이면 "입력 대기 N개", 섞이면 "대기 N개". 둘째 줄은 첫 대기 세션(보드 순서) 이름(`sessionName` 규칙, 말줄임). 프롬프트·도구 입력·권한 요약·Claude 메시지는 절대 넣지 않는다(7장 5항, 알림과 같은 원칙). 누르면 그 세션 크게 보기(`BoardController.openSession`, 카드·알림 클릭과 같은 경로). 권한 응답 버튼은 없다.
  - **위치** (2026-12-01 바꿈, 13장. 예전 [사이드바 아래]·[오른쪽 아래] 선택은 없앴다): 펫 그림을 마우스로 끌어 창 안(상단 바 아래 오버레이) 아무 곳에나 놓는다. 고르는 위치 설정은 없다.
    - 끄는 동안 펫이 커서를 따라온다(누른 곳 기준, 끌기 문턱만큼 늦지 않게). 놓으면 그 자리를 저장한다. 저장은 놓을 때 한 번(끄는 동안은 저장하지 않는다), 움직이지 않고 눌렀다 떼면 저장하지 않는다. 끌기가 취소되면(다른 제스처가 가져감 등) 저장하지 않고 원래 자리로 돌아간다.
    - 창 끝까지 붙여 놓을 수 있다(가장자리 여백 0, 2026-12-01 사용자 보고 "왼쪽 화면 끝까지 못 놔, 벽 같은 게 있어서"). 창 밖으로는 못 나간다. SVG 안의 투명한 여백은 그대로 보인다.
    - 자리는 펫이 움직일 수 있는 범위(오버레이 폭·높이에서 펫 크기를 뺀 것)에서의 비율 0~1(x는 왼쪽에서, y는 아래에서)로 저장한다. 창 크기가 바뀌어도 창 밖으로 나가지 않는다.
    - 기본 자리(저장된 자리가 없을 때)는 오른쪽 아래 구석(x 1, y 0)이다. 왼쪽 아래는 사이드바 아래쪽 줄(연결 상태·펫 버튼)을 가린다. #87 버전이 저장한 끌어 놓은 자리(`free: {x, y}`)는 그대로 이어받고, 그보다 예전 설정의 `position: "corner"`는 오른쪽 아래로, `"sidebar"`·없음은 기본 자리로 옮겨 읽는다.
    - 말풍선은 펫 가운데가 오버레이 왼쪽 절반이면 왼쪽 정렬(꼬리 왼쪽), 오른쪽 절반이면 오른쪽 정렬이다. 펫 그림의 그쪽 끝을 고정해 말풍선이 넓어도 펫이 밀리지 않는다. 사이드바를 접고 펴도 펫 자리는 그대로다(오버레이는 상단 바 아래 전체다).
  - **크기**: 기본 64px, 설정 값 48~320px(8px 단위, 2026-11-30 사용자 요청 "크기도 좀 더 키우고 싶어"로 128에서 올림). 설정 파일 값도 이 범위로 맞추고 숫자가 아니면 기본값. **보이는 크기**(`petDisplaySize`)는 창 짧은 변의 절반까지, 최소 48px로 줄인 것이다(예전 사이드바 위치의 216px 상한은 위치 선택과 같이 없앴다). 저장 값은 줄이지 않는다.
  - **흐리게** (2026-12-01, 13장, 사용자 요청 "불러온 svg 흐림도 설정할 수 있어? 좀 흐리게 만들어서 보고 싶은 사람도 있잖아"): 펫 그림의 불투명도를 낮춘다. 설정 값 0~80%(5% 단위, 기본 0 = 원래대로, 80%보다 흐리면 펫이 안 보여 상한). 내장 펫·가져온 펫 모두 같은 값 하나. 말풍선은 흐리게 하지 않는다(읽혀야 한다). 0이어도 `Opacity`(불투명도 1)를 늘 둔다: 0일 때만 빼면 흐리게를 켜고 끌 때 위젯 구조가 바뀌어 펫 그림(`PetFigure`)이 새로 만들어지고, 움직임 시계와 구운 그림이 처음으로 돌아가 펫이 튄다(2026-12-02 사용자 보고 "흐리게 하면 svg가 이동해", 13장).
  - **클릭·커서** (2026-12-01 바꿈, 13장): 펫 그림은 마우스를 받는다 — 끌면 옮기고(위 "위치"), 오른쪽 클릭이면 펫 빠른 패널을 펫 옆에 연다(사이드바를 접어 아래쪽 줄의 펫 버튼이 안 보일 때도 설정할 수 있다). 오래 올리면 툴팁 "끌어서 옮기기 · 오른쪽 클릭: 펫 설정". 펫 자리의 클릭은 그 아래(사이드바 줄, 터미널)로 가지 않는다(예전 `IgnorePointer` 클릭 통과는 없앴다. 가리면 펫을 옮긴다). 오버레이에서 클릭을 받는 것은 펫 그림과 말풍선뿐이고 나머지 영역은 hit test 대상이 아니다. 펫을 끄면 오버레이 전체가 통과한다.
    - **커서** (2026-12-01, 사용자 요청 "그냥 window에서 기본으로 하는 손으로"): 펫 위에서는 Windows 기본 손 커서(링크 위와 같은 `SystemMouseCursors.click`, 끄는 동안도 같다). Windows에는 손바닥(grab) 시스템 커서가 없어(Flutter `grab`은 화살표로 나온다) 한때 앱이 손바닥 아이콘을 직접 그렸으나, 모양·색이 시스템 커서와 달라 없앴다.
    - **빠른 패널이 열려 있어도 끌기** (2026-12-01 사용자 보고 "펫 설정 열면 펫은 못 움직이네"): 빠른 패널은 대화상자라 투명한 막이 펫을 덮는다. 패널은 펫 자리에 투명한 손잡이(`PetGripArea`)를 두고, 손잡이가 받은 마우스를 펫 층에 넘긴다(`PetGrip`: 펫 층이 그린 뒤 펫 그림의 화면 좌표를 알리고, 끌기 처리기는 펫 층 하나). 그래서 패널을 연 채 펫을 끌어 바꾼 값을 보며 자리를 옮길 수 있고, 펫을 끄는 것은 패널 바깥 누르기로 치지 않아 패널은 열린 채다. 손잡이는 패널보다 아래라 패널과 겹치는 곳은 패널이 받는다.
  - **관리**: 상단 바 오른쪽(보기 전환 왼쪽)의 펫 아이콘 버튼 → "펫" 창(→ M6.0: 버튼과 창을 없애고 같은 내용을 설정 창 "펫" 칸으로 옮긴다 → 2026-12-01 #30: 설정 창 "펫" 칸도 없애고 **사이드바 아래쪽 줄의 펫 버튼 → 빠른 패널** 한 곳으로 옮긴다. 아래 "빠른 패널"). 켜기/끄기, 크기 슬라이더(48~320, 8px 단위), 흐리게 슬라이더(0~80%, 5% 단위), 말풍선 켜기(위치 선택은 없다: 펫을 끌어서 놓는다. 켜기·말풍선의 설명은 줄이 아니라 이름 툴팁), 펫 목록(내장 펫 + 가져온 펫, 썸네일과 이름, 누르면 고름). 가져온 펫마다 [이름 바꾸기](빈 이름 거절, 40자까지) [삭제](확인 창), 상태별 칸 4개([가져오기…] / 있으면 [지우기]). 목록 아래 [SVG 가져오기…](안내 문구는 버튼 툴팁). 안내 문구와 크기 초과 오류에는 고정 상한("최대 20MB")이 보인다(#31로 "최대 파일 크기" 세그먼트는 없앴다). [SVG 가져오기…]는 고른 파일을 기본 SVG로 하는 새 펫을 만들고(이름은 파일 이름) 그 펫을 고른다. 내장 펫은 이름 바꾸기·삭제·상태별 칸이 없다. 오류(크기 초과·깨진 SVG 등)는 창 안 한 줄로 보인다.
  - **빠른 패널** (2026-12-01, #30, 사용자 요청 원문: "orca 처럼 밑에 footer 쪽에 pet 설정 바로 할수있게 하고싶은데"): 사이드바 아래쪽 줄 오른쪽 끝의 작은 펫 아이콘 버튼(툴팁 "펫 설정", 펫이 켜져 있으면 채운 아이콘, 꺼져 있으면 윤곽 아이콘)을 누르면 사이드바 오른쪽 바깥에 작은 팝오버가 뜬다. 내용은 위 "관리"의 설정 UI 그대로(`PetSettingsPane`, 같은 위젯 하나, 새로 만들지 않는다). 바꾼 값은 즉시 반영·저장된다(따로 [저장] 없음). 팝오버: 머리줄(제목 "펫" + [닫기]), 폭 최대 300px(창이 좁으면 창 폭 − 16px, 2026-12-01 360에서 줄임), 왼쪽 끝은 사이드바 오른쪽 끝 + 6px, 아래 끝은 버튼 아래 끝에 맞춘다. 사이드바 아래의 펫을 가리지 않아 바꾼 값이 펫에 어떻게 보이는지 바로 본다(2026-12-01 사용자 보고 "펫 설정이 너무 pet이랑 겹쳐서 아예 안보이는데"). 오른쪽에 자리가 없을 만큼 창이 좁으면 예전처럼 버튼 위에 띄운다(오른쪽 끝을 버튼에 맞추고 좌우 8px 안). 높이는 남는 공간까지(넘치면 안에서 스크롤). 배경은 어둡게 하지 않는다. Esc·바깥 클릭·[닫기]로 닫힌다. 이름 바꾸기·삭제 확인 창은 팝오버 위에 뜬다. 펫 컨트롤러가 없으면(테스트) 버튼을 그리지 않는다. 펫 그림을 오른쪽 클릭해도 같은 패널이 펫 옆에 뜬다(2026-12-01, 위 "클릭").
  - **파일 선택**: Win32 `GetOpenFileNameW`(comdlg32)를 `dart:ffi`로 직접 부른다(필터 `*.svg`, 파일 있어야 함, 현재 폴더 안 바꿈). UI가 멈추지 않게 별도 isolate에서 부르고, 앱 창을 소유자로 둔다. `file_selector` 플러그인은 쓰지 않는다(13장).
  - **저장**: 가져온 파일은 검사를 통과하면 `%APPDATA%\pitwall\pets\<id>\<slot>.svg`(`slot` = `base`/`idle`/`working`/`waiting`/`done`)로 복사한다. 원본 경로는 저장하지 않는다. `id`는 앱이 만든 `[a-z0-9]{1,32}`이고, 설정에서 읽은 `id`가 이 형식이 아니면 그 항목은 버린다(경로 탈출 방지). 메타데이터와 선택 상태는 `app_settings.json`의 `pet` 객체 하나: `{ "enabled": bool, "place": { "x": 0~1, "y": 0~1 }, "fade": 0~0.8, "size": 48~320, "bubble": bool, "selected": id|null, "pets": [{ "id", "name", "slots": ["base", …] }] }`. 저장할 때 `theme`·`server_exe`·모르는 필드는 그대로 둔다(테마 저장과 같은 규칙, 임시 파일 후 바꿔 넣기). 예전 버전이 쓴 `pet.position`·`pet.free`는 위 "위치"대로 옮겨 읽고 다음 저장 때 빠진다. `pet.max_svg_kb`는 읽을 때 무시하고 다음 저장 때 `pet` 객체에서 빠진다(다른 필드는 그대로, #31). 값이 깨졌으면 그 값만 기본값. 토큰·포트는 넣지 않는다. 삭제하면 그 폴더를 지우고, 고른 펫이었으면 내장 펫으로 돌아간다.
  - **보안**: SVG 크기는 가져올 때와 불러올 때 모두 고정 상한 20MB(코드 상수 `petSvgHardLimitBytes`) 이하다(#31, 사용자가 고르는 상한은 없앴다). 넘으면 가져오지 않고 "최대 20MB"를 알린다. 그 밖에 UTF-8, `<!DOCTYPE`·`<!ENTITY` 없음(엔티티 확장 차단), `<svg` 요소 있음, `vector_graphics_compiler`로 미리 파싱해 성공해야 받는다. 크기 검사 뒤의 디코딩·검사·미리 파싱은 수 MB 파일에서도 UI가 멈추지 않게 모두 별도 isolate(`Isolate.run`)에서 한다. 가져올 때와 불러올 때(파일이 바깥에서 바뀌었을 수 있다) 둘 다 검사하고, 불러오기·그리기에 실패하면 오류 없이 내장 펫을 그린다. 그리기 전에 `href`/`xlink:href` 값 중 `#…`(문서 안 참조)와 `data:image/…`가 아닌 것(`http:`/`https:`/`file:`/상대 경로)은 지운다. `flutter_svg`도 `<image>`는 `data:`만 처리해 외부 URL을 읽지 않지만 두 겹으로 막는다. SVG의 `<script>`·이벤트 속성·`foreignObject`는 `flutter_svg`가 실행하거나 그리지 않아 스크립트 실행 경로가 없다.
- **언어 (앱, 2026-11-30)**. 사용자 요청: "영어 ui 도 넣어줘"(GitHub에 공개해 다른 개발자도 설치해 쓴다). 화면 문구는 한국어와 영어 두 벌이다.
  - **사전**: `app/lib/i18n/strings.dart`의 추상 클래스 `Strings`를 `KoStrings`(`ko.dart`)와 `EnStrings`(`en.dart`)가 구현한다. 키를 더하면 두 사전 모두 구현해야 컴파일된다(빠진 키는 컴파일 오류). 개수·이름·상태처럼 인자가 있는 문구는 메서드이고 영어는 단수·복수를 나눈다. 화면은 전역 `L.키`로 지금 언어의 사전을 읽는다. 한글은 `ko.dart`에만 둔다(`lib/` 아래 주석이 아닌 문자열 리터럴에 한글이 없는지 테스트가 검사한다). `flutter_localizations`·`intl`은 쓰지 않는다.
  - **설정**: `app_settings.json`의 `language`: `"system"` | `"ko"` | `"en"`. 기본값과 없음·깨짐·모르는 값은 `system`. `system`은 Windows 표시 언어(`PlatformDispatcher.instance.locale`)가 `ko`면 한국어, 그 밖에는 영어다. 저장 규칙은 테마와 같다(다른 필드 보존, 임시 파일 후 바꿔 넣기).
  - **전환**: 상단 바 테마 전환 오른쪽의 세그먼트 컨트롤 [시스템] [한국어] [English](테마 전환과 같은 모양, 창 폭이 1100px보다 좁으면 아이콘·`KO`·`EN`과 툴팁). → M6.0: 설정 창 "일반"으로 옮긴다(좁은 모양은 없앤다). 언어 이름 "한국어"/"English"는 어느 언어에서나 그 언어로 쓴다. 바꾸면 재시작 없이 앱 전체(열린 대화상자, 펫 말풍선 포함)가 바로 다시 그려진다. Windows 알림은 그다음 알림부터 새 언어로 나온다(창 제목 `pitwall (N)`은 언어와 상관없다)(`LanguageScope`가 아래 요소를 모두 다시 그리게 표시한다. 위젯 상태는 남는다). `system`이면 Windows 표시 언어가 바뀐 것도 따라간다.
  - **형식**: 앱에는 상대 시간 문구가 없다(→ M6.0부터 있다. 아래 "화면 시간 문구"). 숫자는 두 언어 모두 `1,234`, `$12.50`, `1.2K`처럼 같은 형식이다.
  - **넘침**: 영어 문구가 더 길 수 있다. 상단 바 오른쪽 전환들은 왼쪽에 160px를 남기고 넘치면 줄여 그린다(→ M6.0: 전환들은 설정 창으로 갔고 상단 바는 "M6.0 UI 개편"의 좁은 창 규칙). 크게 보기 머리줄은 [← 돌아가기] 라벨과 세션 이름을 함께 말줄임하고, 아주 좁으면(420px 미만) 돌아가기·중지를 아이콘만 두고 상태 배지를 뺀다. 분할 칸 머리줄과 세션 고르기 줄의 상태 배지는 말줄임한다. 주요 화면은 영어로 라이트·다크 × 1400·1100·640 폭에서 넘치지 않는지 테스트한다.
  - 서버 CLI(`pitwall --help`) 도움말은 영어다.
- **M6.0 UI 개편 (앱, #30, #31)**. 화면 기준은 `docs/mockups/ui-refresh.html`(사용자 승인)이다. 색·간격·반경·문구는 목업 CSS 변수를 따르고, 목업에만 있던 단계는 `Palette`에 같은 이름으로 더한다(`surface2`, `lineStrong`, `hotLine`, `okBg`, `run`, `runBg`, `termBg`, `kbd`). 앱만 바꾼다(웹·서버·새 API 없음). 아래가 위 M5 규칙과 다르면 이 절이 이긴다.
  - **글꼴**: 본문은 Pretendard(400/500/600, `app/assets/fonts/Pretendard-*.otf`. 590 이상은 모두 600으로 그려서 700(Bold) 파일은 2026-12-02에 뺐다), 터미널·명령·경로·브랜치·숫자 코드는 JetBrains Mono(400/500, `JetBrainsMono-*.ttf`). 둘 다 SIL OFL이고 라이선스 파일(`*-OFL.txt`)을 같은 폴더에 둔다. `pubspec.yaml`에 등록하고 대체 글꼴 목록(`Segoe UI`, `Malgun Gothic` / `Cascadia Code`, `Consolas`)은 그대로 둔다. 굵기 510·590은 정적 글꼴이라 500·600으로 그린다. 기본 크기는 13px(목업 `body`). 위젯 테스트는 Flutter 테스트 글꼴로 그리므로 글꼴 파일이 넘침 테스트 결과를 바꾸지 않는다.
  - **창 = 상단 바 (커스텀 제목 표시줄)**: Windows 기본 제목 표시줄을 숨기고 앱 상단 바(높이 44px, `panel` 바탕, 아래 `line`)가 창 맨 위 전체 폭을 맡는다. 사이드바와 가운데 영역은 그 아래에 있다.
    - 러너(`app/windows/runner/desktop_channel.cpp`)가 `WM_NCCALCSIZE`에서 위쪽 캡션만 없앤다(왼·오른·아래는 기본 계산이라 크기 조절 테두리와 그림자, 스냅·최대화 애니메이션이 그대로다). 최대화 중에는 화면 밖으로 나가는 테두리 두께만큼 위를 띄운다. 위쪽 크기 조절은 상단 바 맨 위 4px(최대화가 아닐 때)가 맡는다.
    - 같은 런너 클래스의 두 번째 채널 `pitwall/window`(앱 쪽 메서드 핸들러는 채널마다 하나라 알림 클릭 핸들러가 있는 `pitwall/desktop`과 나눈다): 앱 → 런너 `drag`(`ReleaseCapture` + `WM_NCLBUTTONDOWN`/`HTCAPTION`), `resizeTop`(`HTTOP`, 최대화 중이면 무시), `minimize`, `toggleMaximize`, `close`(`WM_CLOSE`를 보낸다 → 시스템 X와 같은 종료 확인 흐름 `ExitGuard`/`AppLifecycleListener`를 탄다), `isMaximized` → bool. 런너 → 앱 `maximizedChanged {maximized}`(`WM_SIZE`에서 바뀔 때만), `filesDropped {paths, x, y}`(아래 M6.6 "파일 끌어다 놓기"). 앱 쪽은 `WindowChrome`(`app/lib/notify/desktop_shell.dart`) 하나이고 채널이 없으면(테스트) 조용히 아무것도 하지 않는다. `PitwallApp`에 `WindowChrome`이 없으면(테스트 셸) 창 버튼과 끌기가 없다.
    - 상단 바의 빈 곳(로고, 탭·버튼 사이 여백)을 끌면 창이 움직이고, 두 번 누르면 최대화/복원. 창 버튼 3개(최소화, 최대화/복원 — 최대화 상태면 복원 아이콘, 닫기)는 46×44, 닫기 hover는 `#E81123` 바탕 흰 아이콘.
    - Windows 11 스냅 레이아웃(최대화 버튼 hover 메뉴)은 이번에 넣지 않는다: Flutter 화면이 자식 HWND로 클라이언트 영역 전체를 덮어 최상위 창의 `WM_NCHITTEST`가 그 자리에서 불리지 않는다. 자식 창 서브클래싱(`HTTRANSPARENT`)과 비클라이언트 마우스 메시지 처리, hover 상태를 앱에 되돌려 주는 일이 필요하고 실제 창에서만 확인된다. `Win+Z`와 화면 가장자리로 끌기 스냅은 그대로 된다(11장).
  - **상단 바 구성** (왼쪽부터): 로고(글자 폭만 차지하는 칸, 왼쪽 여백 14px·오른쪽 10px — 20px 마크: 둥근 `fg` 사각 안 막대 3줄, 마지막 줄 `hot`, 임시 — 와 `pitwall`), 사이드바 접기/펴기 버튼(아래 "사이드바 접기"), 여백(창 끌기), 대기 인박스 버튼, 설정(⚙), 창 버튼. 상단 바에는 [+ 새 세션] 버튼을 두지 않는다(13장 결정 기록, 2026-12-01). 찾기 자리(`Ctrl K`)는 없앴다(13장 2026-12-01 "상단 바 찾기 자리 없앰").
    - **배치** (두 묶음): **왼쪽** = 로고 칸 바로 뒤에 사이드바 접기 버튼, 로고 칸은 사이드바 폭(248px)이 아니라 글자 폭이다. 화면 전환([대시보드]·[◆ Jira] 버튼)은 2026-12-02(M6.5-J3)에 상단 바에서 빼고 사이드바 맨 위 메뉴로 옮겼다(아래 "사이드바"). **오른쪽** = 세션 수 칩 세 개(준비됨이 있으면 네 개, 아래), 업데이트 알약, 설정, 창 버튼. 사이는 빈 곳(창 끌기). 어떤 폭(최대화한 4K 포함)에서도 닫기 버튼의 오른쪽 끝이 창 오른쪽 끝이다.
    - **세션 수 칩** (2026-12-01, M6.9에서 대시보드 타일을 옮김): `● 대기 N` `● 작업 N` `● 준비 N` `● 완료 N`. 셈은 M5.4 `countByGroup`(대기 = 인박스와 같은 `needs_permission`+`needs_input`, 작업 = `working`, 준비 = `starting`(2026-12-02, 점은 `ready` 청록), 완료 = `idle`+`ended`). 연결된 동안 늘 보인다(0이어도). 준비 칩만 1 이상일 때 보인다(잠깐 머무는 상태라 칸을 늘 차지하지 않게. 넷이면 좁은 창 반응형이 그만큼 일찍 줄인다). 대기 칩만 누를 수 있고 N>0이면 `hot` 색과 새로 생길 때 한 번 커지는 강조, 누르면 인박스 맨 위 세션 크게 보기(기존 인박스 알약과 같다, 키 `topbar-inbox`). 작업·준비·완료 칩은 표시만.
    - **좁은 창 반응형**: 두 묶음을 글자가 다 보이는 폭으로 재서(`TopBarFit`, 언어마다 글자 길이가 다르다) 간격 8px까지 다 안 들어가면 세션 수 칩은 점과 숫자만이 된다. 어느 폭에서도 넘치지 않는다.
    - 새 세션 창(8.1 M5.3)은 사이드바·프로젝트 화면·빈 보드의 버튼으로 연다. 단축키 `N`은 2026-12-01에 없앴다(8.1 "크게 보기 이동"의 "앱 단축키 없앰"). 창 제목은 버튼과 구별되게 "새 세션 만들기"로 바꾼다. 빈 보드 버튼은 등록된 프로젝트가 하나도 없으면 대신 프로젝트 추가 창을 연다.
    - 대기 인박스 버튼: 기다리는 세션(`needs_permission`/`needs_input`)이 **0개면 그리지 않는다**(아이콘만 있는 비활성 버튼과 "기다리는 세션 없음" 툴팁은 없앤다). 1개 이상이면 글자가 있는 주황 알약 — 점 + "대기 N" / "N waiting"(`hot` 글자, `hotBg` 바탕, `hotLine` 테두리, 높이 26px). 누르면 **인박스 맨 위 세션(아래 정렬)의 크게 보기**를 연다(`openSession`). 툴팁은 설명형 "권한·입력을 기다리는 세션 N개 — 눌러서 열기". 새로 생길 때(0 → 1 이상) 한 번만 짧게 커졌다 돌아온다(0.5초, 수만 바뀔 때는 아님. "애니메이션 줄이기"면 생략). 상단 바가 아이콘만 모드로 접히면 "N"만 있는 알약. 사이드바 인박스로 스크롤하는 방식은 고르지 않았다(사이드바가 이미 늘 보인다).
    - 좁은 창: 800px 미만이면 로고 칸을 마크만으로 줄인다. 세그먼트는 위 "좁은 창 반응형" 규칙으로 접힌다. 640px에서도 넘치지 않는다.
  - **설정 창** (상단 바 ⚙, 대화상자 720×500, 창이 작으면 창 안으로 줄인다): 왼쪽 목록(160px, `panel`) [일반] [알림] [서버] [연결된 계정](2026-12-01 #30: [펫] 칸은 없앴다), 오른쪽 내용(스크롤). Esc·바깥 클릭·[닫기]로 닫는다. 바꾸면 바로 적용·저장된다(따로 [저장] 없음).
    - 일반: 테마 [시스템] [라이트] [다크], 언어 [시스템] [한국어] [English](언어 이름 규칙은 위 "언어"와 같다). 테마·언어 저장 규칙은 그대로다. 목업의 "창을 닫을 때 확인" 토글은 넣지 않는다: 지금 종료 확인은 "앱이 띄운 서버에 살아 있는 owned 세션이 있을 때"만 묻는 동작이라 끌 수 있는 설정이 없고, 새 동작은 이 단계 범위가 아니다.
    - ~~펫: 예전 상단 바 펫 버튼과 "펫" 창은 없애고 그 내용을 그대로 이 칸으로 옮긴다~~ → 2026-12-01 #30: 이 칸을 없애고 같은 위젯(`PetSettingsPane`)을 사이드바 아래쪽 줄의 펫 빠른 패널(8.1 "펫 (앱)" 빠른 패널)로 옮겼다. 설정 창에는 펫 항목이 없다.
    - 알림: 세 값(권한 요청/입력 대기/완료)마다 [켬] [끔]. 누르면 바로 앱 설정에 저장되고 다음 알림부터 적용된다(위 "알림 (앱)"의 2026-12-01 항목). 처음 값은 `config.toml`, 없으면 켬. 아래에 "기본은 모두 켬입니다" 안내.
    - 서버: 주소(`127.0.0.1:<port>`, 연결 안 됐으면 "연결 안 됨"), 버전(`GET /api/health`의 `version`, 이 칸을 열 때 한 번 부른다. 실패·빈 값이면 "—"), "앱을 닫으면"(`ServerSupervisor.ownsServer`가 참이면 "서버도 같이 꺼짐" + 안내 "실행 중인 세션이 있으면 먼저 물어봅니다", 아니면 "서버는 계속 실행됨" + 안내 "앱을 다시 켜면 이 서버에 그대로 붙습니다". 2026-12-01 사용자 요청: "이 앱이 띄운 서버 · 아니요"가 무슨 뜻인지 모르겠다 → 누가 켰는지 대신 닫을 때 일어나는 일을 보인다).
    - 연결된 계정 (M6.5-1, 7.3, spec `docs/superpowers/specs/2026-12-01-m6-5-connected-accounts-design.md` 6장): GitHub 카드(`gh` 상태, [다시 확인]), GitLab·Jira 카드(목록, [추가]·다시 확인·[토큰 바꾸기]·[연결 해제]). 서버에 연결되지 않았으면 안내 한 줄. 화면 상태는 이 칸이 열려 있을 때만 든다(`AccountsController`).
    - **설정 창 개편 (2026-12-01, 사용자 요청: "설정창 너무 별로")**: 대화상자 760×540. 왼쪽 목록 맨 위에 로고 마크 + "설정", 고른 칸은 `brand` 세로 막대·`brand` 아이콘·`fillHover` 바탕. 오른쪽은 칸 제목(18px) 아래 한 줄 설명을 두고, 줄들을 제목 있는 묶음 카드(`surface2` 바탕, `line` 테두리, 반경 10, 카드 안 줄 사이 선)로 나눈다. 일반 = [화면](테마·언어) [Claude Code] [업데이트], 알림 = [알림 받을 상황] + 설정 파일 안내, 서버 = [로컬 서버]. 줄 이름 왼쪽에 작은 아이콘을 둔다. 동작·저장 규칙과 키는 그대로다.
    - **설정 창 칸 나누기 (2026-12-01, 사용자 요청: "업데이트랑 버전 진짜 중요한데 너무 숨겨져 있다", "일반에 다 들어있어?")**: 왼쪽 목록은 [일반] [Claude Code] [알림] [서버] [연결된 계정] [업데이트]. 일반은 테마·언어만, Claude Code 칸은 hook 연결 묶음(상태·다시 연결·해제). 업데이트 칸 맨 위 카드에 현재 버전(mono 22px)과 [지금 확인]/[업데이트], 그 아래 상태 한 줄(점 색: 새 버전 `brand`, 최신 `ok`, 실패 `bad`), 아래 묶음에 자동 확인·zip 설치. 새 버전을 찾으면 목록의 "업데이트" 옆에 `hot` 점. 목록 맨 아래에는 어느 칸에서나 `pitwall vX.Y.Z`(mono, `faint`). 업데이트 컨트롤러가 없으면(테스트) 업데이트 칸이 없다. 상단 바 업데이트 알약은 그대로 설치 확인창을 연다(→ 2026-12-02 M6.8 "준비와 적용 나누기": 알약은 내려받기를 시작하고, 준비된 뒤에 확인창을 연다).
    - 상단 바(가운데 영역 머리줄)의 테마·언어 전환 위젯과 펫 버튼, 보드/대시보드 세그먼트는 없앤다.
  - **사이드바** (폭 248, `panel`): 위에서부터
    - **화면 메뉴** (M6.5-J3, 맨 위): `[세션 · 대시보드 · Jira]` 세 줄(아이콘 + 이름, 지금 화면은 강조), 아래 구분선. 누르면 `BoardController.setView`. 연결된 동안만 보이고, Jira 줄은 Jira 계정이 있을 때만(파란 둥근 마름모, 안 읽은 알림 수 배지). **Jira 화면에서는** 사이드바 자리(폭·접기 그대로)에 메뉴 아래로 Jira 메뉴(사이트·알림·내 할 일·내 이슈[담당·등록·멘션·지켜보기]·팀·Jira 즐겨찾기)가 프로젝트 목록 대신 들어가고, 가운데는 목록 | 상세 두 칸이다(상세는 이슈를 고를 때만 열리고 [×]로 닫는다, 2026-12-03 사용자 "이슈 안 골랐을 때 빈칸으로 열려 있는데")(사이드바 옆에 Jira 메뉴 칸이 하나 더 생기지 않는다). Jira 화면 상태(작업 공간 컨트롤러)는 셸이 Jira 화면을 열 때 만들어 사이드바와 가운데에 같이 주고, 닫을 때 버린다(타이머 없음).
    - **"나를 기다리는 세션" 인박스** (M5.3 잔여): `needs_permission`/`needs_input` 세션 전체(거른 범위와 상관없이). 정렬: `needs_permission` 먼저(시간이 지나면 터미널로 넘어가 더 급하다), 그다음 `needs_input`. 같은 종류면 오래 기다린 것(`updated_at`이 이른 것, 없으면 뒤로), 그래도 같으면 보드 순서. 줄: 종류 아이콘(권한 = 방패, 입력 = 말풍선, `hot`), 제목(세션 이름, `sessionName`), 둘째 줄 "종류 · 프로젝트"(권한 요청/입력 대기, 미분류면 "미분류"), 오른쪽에 경과 시간(`updated_at`부터, "12초"/"3분"/"2시간"/"3일", 1초마다 갱신, `updated_at`이 없으면 비움). 누르면 그 세션 크게 보기(`openSession`). 섹션 제목 옆에 개수(`hot`). 대기가 없으면 섹션째 숨긴다. 권한 요약·메시지는 넣지 않는다. (→ 2026-12-02: 사이드바 맨 위가 아니라 프로젝트 목록 아래로, 8.1 "사이드바 개편")
    - **"프로젝트" 섹션**: 제목 오른쪽에 [+](프로젝트 추가, 툴팁 "프로젝트 추가"). "전체 세션" 줄(그리드 아이콘, 살아 있는 수는 0보다 클 때만 흐린 숫자), 프로젝트 줄, "미분류"(있을 때만, "전체 세션"과 같은 모양).
    - **프로젝트 줄**: 꺾쇠(트리, 기존 규칙), 이름, 오른쪽에 상태 점만(종류별 하나, 개수 숫자 없음. 대기 점은 옅은 `hotBg` 고리. 개수는 줄 툴팁과 접근성 라벨에 남는다). 살아 있는 수 배지·대기 배지는 없앤다. 마우스를 올리거나 줄 안에 포커스가 있으면 점 자리에 [▶] [⋯](기존 동작 그대로). 높이 30px, 반경 7px.
    - **트리 세션 줄**: 기존 규칙 그대로(들여쓰기 30px, 높이 28px). 세션이 없는 프로젝트를 펼쳤을 때의 "세션 없음 · ▶ 시작" 줄은 없앤다(줄의 [▶]로 시작한다).
    - **아래쪽**: 위 `line` 선 아래 한 줄 — 연결 상태 점(실시간이면 `ok`) + "실시간 · 127.0.0.1:<port>"(포트를 모르면 "실시간"만) + 오른쪽 끝에 펫 버튼(누르면 펫 빠른 패널, 8.1 "펫 (앱)" 빠른 패널. 펫 컨트롤러가 없으면 없음). 줄 높이는 버튼이 들어와도 예전과 같게 위아래 여백을 줄인다. → 2026-12-01: 연결됐는데 hook 상태가 `missing`/`outdated`면 그 아래에 작은 한 줄 "hook 미연결 · 연결하기"(낡았으면 "hook 경로 낡음 · 연결하기", 플러그 아이콘, `hot` 글자 + accent 링크, 툴팁은 연결 카드 설명)을 더한다(그때만 줄이 그만큼 높아지고 펫 버튼은 세로 가운데). 누르면(키보드 Enter/Space도) 보드 연결 카드와 같은 미리 보기 대화상자(`showHooksConnectDialog`)라 [추가]를 눌러야만 쓴다. 보드 카드가 없는 크게 보기·대시보드에서도 보인다. hook 상태가 바뀌면 사이드바(shell)도 다시 그린다(드물게 바뀐다). 펫은 이 줄 위에 배경 카드 없이 얹힌다(펫 위치 규칙 그대로).
    - 사이드바 맨 위 워드마크 칸은 없앤다(로고는 상단 바로).
    - **사이드바 접기** (2026-12-01, 13장): 상단 바 로고 바로 뒤 아이콘 버튼(펼침 = `menu_open` "사이드바 접기", 접힘 = `menu` "사이드바 펴기")으로 사이드바 전체를 숨기고 다시 보인다. 접으면 사이드바 자리(248px)가 사라지고 가운데 영역(보드·크게 보기·대시보드)이 그만큼 넓어진다. 접힘 여부는 앱 설정 파일 `sidebar_collapsed`(bool, `true`일 때만 접힘, 기본 펼침)에 저장해 다시 켜도 남는다(`SidebarTree`가 트리 펼침과 같이 맡는다). 단축키는 두지 않는다(`Ctrl+B`는 Claude Code가 쓴다). 대기 세션은 접혀 있어도 상단 바 인박스 알약으로 보인다. 펫 위치 규칙은 그대로다.
  - **보드** (가운데, 크게 보기가 아닐 때):
    - 머리줄(보드 안, 위에 붙음): 제목(범위 이름 — "모든 프로젝트" / 프로젝트 이름 / "미분류", 17px 600), 보조 글자 "세션 N개 · 대기 M"(대기 0이면 뒤 조각 없음), 오른쪽에 상태 필터 세그먼트 [전체 n] [대기 n] [작업 중 n] [준비됨 n] [완료 n]과 [카드] [목록] 전환 세그먼트(아이콘, 툴팁). 둘 다 `BoardController`에 두어 크게 보기를 다녀와도 남는다(저장하지 않는다). 좁으면 세그먼트 줄이 제목 아래로 내려간다.
    - **묶음**: 지금 범위(사이드바 "전체 세션"/"미분류"/프로젝트 빈 화면이 아닌 거르기)의 세션을 상태 묶음 네 개로 나눈다(2026-12-02 "준비됨"을 작업 중에서 뗐다, 13장) — "나를 기다림"(`needs_permission`/`needs_input`), "작업 중"(`working`), "준비됨"(`starting`, 첫 지시를 기다림), "완료"(`idle`/`ended`와 `failed`/`stopped`/모르는 상태. 상태 글자로 구분된다). 묶음 머리줄: 상태 점, 이름, 개수(흐리게), 오른쪽 끝까지 가는 구분선. 빈 묶음은 머리줄째 숨긴다. 묶음 안 순서는 보드 순서 그대로. 필터 세그먼트로 한 묶음만 고르면 그 묶음만. 예전 "전체 세션 = 프로젝트별 묶음"은 이것으로 바뀐다.
      - **2026-12-01 보드 프로젝트별 묶기**: 화면의 묶음 머리줄은 상태 대신 **프로젝트**다(`groupByProject`). 머리줄: 그 프로젝트에서 가장 급한 상태의 점(대기 `hot` > 작업 중 `run` > 준비됨 `ready` > 완료 `ok`), 프로젝트 이름(미분류는 "미분류"), 세션 수, 구분선. 순서: 대기 세션이 있는 프로젝트 먼저, 그다음 등록 순서, 미분류는 맨 끝. 묶음 안은 대기 → 작업 중 → 준비됨 → 완료(같은 상태 안은 보드 순서). 상태 필터는 먼저 적용하고, 남은 세션이 없는 프로젝트는 묶음째 숨긴다. 상태 분류(위 네 묶음)는 필터 세그먼트와 개수, 카드/줄 나누기에 그대로 쓴다.
    - **카드 보기**: 프로젝트마다 "나를 기다림"·"작업 중"·"준비됨"은 카드 그리드(최소 폭 330px, 간격 12px), 그 아래 "완료"는 목록 줄. **목록 보기**: 모두 목록 줄.
    - **대기 카드**: `hotLine` 1px 테두리 + 4px `hotBg` 고리. 윗줄 제목 + pill("권한 요청" 방패 / "입력 대기" 말풍선, `hot`). 메타 줄(폴더 아이콘 + 프로젝트, 가지 아이콘 + 브랜치 — 있는 것만. 모델은 서버가 주지 않아 없다). 권한 요청이면 `surface2` 상자 안에 명령 코드 블록(요약, mono, `termBg`, 한 줄 말줄임. 넘치면 [전체 보기], 아래 "권한 요약 전체 보기")과 [허용] [거부…](기존 `PermissionActions`, 누르기 전 요청 0건 규칙 그대로) 또는 답할 수 없으면 기존 안내. **남은 시간 막대는 넣지 않는다**: 서버가 요청 시각·마감을 주지 않는다(`updated_at`은 다른 hook에도 바뀐다). 입력 대기면 Claude 메시지(따옴표, 3줄 말줄임)와 기존 안내. 아래 줄: 경과("3분 전", `updated_at`).
    - **2026-12-02 카드는 상태 글자·활동 없이 컨텍스트만** (사용자 요청, 결정 기록): 대기가 아닌 카드(작업 중·준비됨·완료)는 상태 pill과 현재 활동 줄을 두지 않는다. 제목 앞에 상태 표시(작업 중 = 아래 `RunSpinner` 고리, 그 밖 = 상태 색 점, 완료 = 체크, 실패 = `bad` 점) + 제목, 오른쪽에 컨텍스트 게이지(막대 48px, 4.5 "세션 컨텍스트". observed는 값이 없어 비움), 메타 줄, 아래 줄 "12분째"는 그대로. 대기 카드는 아래 그대로(pill·질문 상자). 아래 "작업 중 카드"의 pill·현재 활동은 이것으로 바뀐다.
    - **작업 중 카드**: 제목 + pill("작업 중"/"시작 중", 오른쪽 1/4이 빈 고리 `RunSpinner`가 한 바퀴 1.6초로 천천히 돈다. 매 vsync가 아니라 6단계로 끊어(약 267ms마다 한 칸, `Timer`. 13장 2026-12-02) 돌아 그 사이에는 프레임을 요청하지 않는다(13장 2026-12-01). 화면의 모든 고리가 시계(`Timer`) 하나를 같이 쓰고, 보이는 고리가 없으면 시계도 멈춘다(고리마다 따로 돌면 위상이 어긋나 고리 수만큼 창을 더 자주 다시 그린다). 접근성 "애니메이션 줄이기"(`MediaQuery.disableAnimations`)면 멈춘 고리, `TickerMode`가 꺼진 곳에서는 프레임을 요청하지 않는다. 테스트 공통 설정(`test/flutter_test_config.dart`)은 애니메이션 줄이기를 켜서 `pumpAndSettle`이 끝나게 하고, 도는 동작은 따로 켜고 확인한다), 메타 줄, 현재 활동(`current_activity`가 `도구: 대상` 모양이면 도구는 mono 흐리게 + 대상, 아니면 그대로), 아래 줄: "12분째"(`started_at`부터, 없으면 비움). `stale`이면 메타 줄에 "30분 넘게 소식 없음".
    - **목록 줄** (높이 40px, 한 상자 안에 줄마다 위 `line`): 상태 아이콘(완료 = 체크 `ok`, 실패 = `bad`, 그 밖은 상태 점), 제목, "프로젝트 · 브랜치"(흐리게), 상태 글자, 경과. 끝난 세션(`ended`/`failed`/`stopped`)이면 오른쪽 끝 [×](보드에서 지우기, 기존). 목업의 "모두 지우기"와 "커밋 N개"·토큰은 새 동작·새 데이터라 넣지 않는다. (→ 2026-12-01: 보드 머리줄에 [끝난 세션 지우기], 아래 "끝난 세션 정리")
    - 카드·줄을 누르면 크게 보기(기존). 카드 안 버튼은 카드를 열지 않는다(기존).
  - **2026-12-01 앱 크게 보기 머리줄·프로젝트 라벨 없앰, 탭 [+]** (13장): 크게 보기에서는 가운데 위 머리줄([← 전체 보기]·이름·배지)을 두지 않고 탭 줄부터 시작한다(터미널을 그만큼 크게). 이름·상태는 탭과 아래 정보 줄에 있고, 보드로 돌아가기는 사이드바 "전체 세션"(늘 보인다). 탭 줄 맨 앞의 프로젝트 이름 라벨과 구분선도 없앤다(사이드바에서 고른 프로젝트와 겹친다). 탭들 바로 뒤에 [+] 아이콘: 지금 세션 프로젝트의 메인 폴더로 바로 시작(`quickStart`, 첫 지시 없음, 사이드바 [▶]와 같은 결, 보내는 중엔 비활성, 실패는 사이드바 오류 줄). (→ 2026-12-01: 새 worktree로 바로 시작, 아래 "한 번 누르기 시작 = 새 worktree")(→ 2026-12-04: 다시 메인 폴더, 아래 "한 번 누르기 시작 = 메인 폴더") 미분류 세션이면 [+]가 없다. 새 worktree로 시작은 오른쪽 패널 [새 worktree…]. 대시보드·프로젝트 빈 화면의 머리줄은 그대로. 아래 줄의 머리줄 이야기는 이 결정 전 모습이다.
  - **크게 보기**: 탭 줄은 그대로. 가운데 위 머리줄([← 전체 보기]·이름·배지)은 2026-12-01에 없앴다(위 "앱 크게 보기 머리줄·프로젝트 라벨 없앰"). 머리줄에 있던 [세션 중지] 버튼은 탭 닫기로 합친다(아래 "탭 닫기"). 칸 아래에 **아래 정보 줄**(높이 28px, `panel`, 위 `line`)을 창 폭 전체로 하나 둔다(2026-12-01 사용자 요청으로 오른쪽 검사 패널을 대체, 13장).
    - 보이는 것은 시작(현지 `HH:mm`, `started_at`이 없으면 그 칸째 뺌), 작업 위치(작업 폴더 mono), 브랜치(없으면 "브랜치 없음")뿐이다. 라벨은 11px 흐리게, 값은 한 줄 말줄임에 전체는 툴팁. 분할 중이면 활성 칸 세션.
    - 권한 요청은 창 폭과 관계없이 늘 터미널 위 상자(분할 중이면 칸 안) 한 벌이다.
    - 변경 파일·[리뷰하고 피드백]·[main에 합치기]는 M6.1/M6.2에서 API와 함께 자리를 정한다(기존 git API는 세션 worktree의 파일 목록을 주지 않는다).
    - **탭 닫기** (#30): 탭마다 오른쪽에 닫기 ×(14px 아이콘 버튼)가 있다. 마우스를 올린 탭과 지금 탭에서만 보이고, 다른 탭에서는 자리만 차지한다(올렸을 때 탭 폭이 흔들리지 않게). 탭 위에서 **가운데(휠) 버튼**을 누르면 ×와 같다. 왼쪽 버튼 누르기는 그대로 그 세션 보기. 닫는 규칙(`closeFocusTab` 한 곳):
      - (→ 2026-12-03: 확인창 없이 바로 중지, 위 "분할 화면" "칸마다 탭 줄".) owned이고 끝나지 않은 세션(`canStop`): 기존 중지 확인창(`confirmStopSession`)을 그대로 띄운다. [중지]를 눌렀을 때만 stop을 보내고 탭을 닫는다. 취소하면 탭도 닫지 않는다. 중지된 세션의 카드는 기존 "중지하면 카드도 사라진다" 규칙으로 지워진다. × 툴팁 "세션 중지".
      - 끝난 세션(`ended`/`failed`/`stopped`): 확인 없이 보드에서 지운다(기존 `DELETE /api/sessions/:id`). 툴팁 "닫고 보드에서 지우기".
      - observed이고 끝나지 않은 세션: pitwall이 중지할 수 없으므로 **탭만 닫는다**. 그 세션을 크게 보기 탭 목록에서 빼 둔다(`BoardController`의 "닫은 탭" 집합, 저장하지 않음). 카드·사이드바 등에서 그 세션을 다시 열면 목록으로 돌아온다. 툴팁 "탭 닫기".
      - 닫은 탭이 지금 탭이면 탭 줄의 오른쪽 옆 탭(없으면 왼쪽 옆)으로 옮긴다. 남은 탭이 없으면 보드로 돌아간다. 분할 중에 닫은 세션이 칸에 열려 있으면 그 칸만 닫는다(기존 칸 닫기 규칙).
      - 권한 응답은 보내지 않는다. 확인창 없이 owned 세션을 중지하는 경로는 없다(둘 다 테스트로 고정). → 2026-12-03: 탭 ×는 확인 없이 중지한다(사용자 결정).
      - **분할 칸 머리줄은 바꾸지 않는다**: 칸 [닫기]는 지금처럼 레이아웃만 합치고(세션 중지 없음), owned 세션의 칸 [세션 중지] 아이콘도 그대로 둔다. 칸 닫기에 중지를 섞으면 "칸 닫기 = 화면만"이라는 규칙과 헷갈려서, 이번에는 탭만 바꾼다.
      - 보드 카드의 중지 버튼과 [×]는 그대로다.
  - **빈 상태** (`EmptyState` 하나를 모든 패널이 쓴다): 가운데 정렬, 최대 폭 420px. 44px 둥근 상자(`surface`, `line` 테두리) 안 22px 아이콘, 제목(15px 600), 설명(`muted`), 선택인 명령 칩(`termBg`, mono, 흐린 `$` + 명령 + [복사] 아이콘 버튼 → 클립보드), 선택인 행동 버튼. 보드가 비었으면(범위 전체) 아이콘 터미널, "아직 세션이 없습니다", 설명, [+ 새 세션](상단 바와 같은 동작). `pitwall init` 명령 칩은 없앴다(→ 아래 "Claude Code 연결 카드", #40). 필터로 비었으면 칩·버튼 없이 제목과 설명만. 서버 없음·프로젝트 빈 화면·대시보드·메모리 패널의 빈 상태도 같은 위젯이다.
  - **Claude Code 연결 카드** (#40, 4.1 "앱에서 연결하기"): 연결되면(서버 `open`) `GET /api/hooks/status`를 한 번 부르고(`/ws`가 다시 열릴 때마다 다시), 결과가 `missing`/`outdated`면 보드 머리줄 위(빈 상태 화면 포함, 크게 보기·대시보드에는 없음)에 카드 하나: 플러그 아이콘, 제목 "Claude Code 연결하기"(outdated면 "Claude Code 연결 다시 하기"), 설명 한 줄 "세션 상태와 권한 요청을 받으려면 Claude Code 설정에 pitwall hook을 한 번 추가해야 합니다. 기존 설정은 백업하고 다른 항목은 바꾸지 않습니다."(outdated면 "pitwall 실행 파일 위치가 바뀌어 hook 경로를 고쳐야 합니다." 한 줄을 앞에), 오른쪽 [연결하기]. 상태 요청이 실패하면(422 깨진 설정, 503 등) 카드를 그리지 않는다(앱이 고칠 수 없다, CLI 오류 문구로 안내되는 경로가 남는다).
    - [연결하기] → **미리 보기 대화상자**: 설정 파일 경로(mono, 말줄임, 툴팁), 추가·변경될 hook 목록(이벤트 이름 + "추가"/"경로 변경", 명령 mono 한 줄 말줄임), 백업 안내("기존 파일은 `settings.json.pitwall-backup-<시각>`으로 백업합니다", 파일이 없으면 "새 파일을 만듭니다"). [취소] [추가]. **[추가]를 눌러야만** `POST /api/hooks/install`을 보낸다(미리 보기를 여는 것만으로는 쓰지 않는다). 성공하면 대화상자 안에 "연결했습니다. 이미 열려 있는 claude 세션은 다시 시작해야 반영됩니다."와 백업 경로, [닫기]. 실패하면 대화상자 안 한 줄 오류(서버 문구).
    - **처음 켤 때 바로 열기 (2026-12-01)**: 앱을 켠 뒤 처음 상태가 `missing`/`outdated`로 읽히면, 카드를 누르지 않아도 위 미리 보기 대화상자를 **한 번** 바로 연다(크게 보기·대시보드에 있어도). 쓰기는 여전히 [추가]를 눌러야만 한다. [취소]로 닫으면 이번 실행 동안은 다시 열지 않고 카드·사이드바 연결 줄이 남는다. `installed`이거나 상태를 모르면 열지 않는다(`BoardController.takeHooksPrompt`, 화면은 `HooksAutoPrompt`).
    - 설정 창 일반 칸 아래에 "Claude Code" 묶음: 상태 한 줄(연결됨 / 연결 안 됨 / 다시 연결 필요 / 확인할 수 없음 + 설정 파일 경로), [다시 연결](미리 보기 대화상자와 같은 흐름), [연결 해제](확인 창 → `POST /api/hooks/uninstall`, pitwall 항목만 지운다). 상태가 바뀌면 보드 카드도 바로 따라간다(`BoardController.hooks`).
  - **대시보드** (목업 `#dash`, `.tile`/`.panel`/`.chart`/`.hb`. 데이터·계산 규칙은 위 "M5.4 대시보드" 그대로, 새 API 없음): 가운데 영역 여백 좌우 28 · 위 18 · 아래 28(보드와 같다).
    - **머리줄**: 제목("사용량·비용", 17px 600) + 부제 "전체 기간 · 프로젝트 N개"(12.5px `muted`) + 오른쪽 [새로고침]. 목업의 "최근 7일" 부제와 [오늘] [7일] [30일] 세그먼트는 넣지 않는다: `GET /api/projects/:id/usage`가 기간 쿼리를 받지 않고 기록 전체를 합친다(`api::get_usage` → `usage::project_usage`). 기간 필터는 서버 API가 생기면 이 자리에 붙인다. (→ M6.9에서 토큰·비용 화면을 뺐고, 사용량 API는 2026-12-02에 지웠다)
    - **스탯 타일 4개** (`.tiles`, 최소 폭 170, 간격 16, 한 줄 높이 맞춤): 라벨 12px `muted` → 값 30px(650, 고정폭 숫자) → 부제 11.5px `faint`. 패딩 16 18 18, 반경 10, `line` 테두리. ① "세션" = 보드 세션 수 전체, 부제 "작업 중 n · 완료 n"(`countByGroup`). ② "토큰" = 총 토큰 축약(정확한 값 툴팁), 부제 "입력 X · 출력 Y"(축약). ③ "나를 기다림" = 대기 수(0보다 크면 `hot` 글자·`hotBg` 바탕·`hotLine` 테두리), 부제 "권한 요청 a · 입력 대기 b". 목업의 "권한 요청 117 · 평균 응답 9초"(기간 누적 요청 수·응답 시간)는 서버에 없는 데이터라 지금 대기 수로 바꾼다. ④ "API 환산 비용" = 합계 비용, 부제 "구독 요금과 무관한 참고값" + 정보 아이콘(툴팁 `costNoteTip`).
    - **패널** (`.panel`): `surface`, 1px `line`, 반경 10. 제목 줄 12×16, 12.5px 600 `fg2`, 아래 `line`, 오른쪽 끝에 안내(비용 열이 있으면 "(API 환산, 참고용)" 11.5px `faint`). 본문 패딩 18. 패널 사이 16.
    - **차트 줄** (`.charts`): 본문 폭 880px 이상이면 [모델별 사용량(1.4) | 프로젝트별 토큰(1)] 나란히(위 맞춤), 좁으면 프로젝트별 토큰이 위. 모델이 없으면 프로젝트별 토큰 한 패널. 목업의 "일별 토큰" 세로 막대는 일별 데이터가 없어 기존 모델별 쌓은 막대(`TokenStackList`)가 그 자리를 맡는다. 막대 칸에 25% 간격 세로 눈금선(`lineSoft`)을 긋고 줄 사이 가로선은 없앤다. 범례·정확한 값 툴팁·데이터 없음·불러오는 중 규칙은 그대로.
    - **프로젝트 상세** 패널은 차트 줄 아래 전체 폭(펼침·모델 표 그대로).
  - **앱 아이콘** (`app/windows/runner/resources/app_icon.ico`, Flutter 기본 로고를 바꾼다): 상단 바 로고(`BrandMark`)와 같은 20단위 도형 — 둥근 사각형(반경 5) 안에 막대 3줄(`4.5,5,11` / `4.5,8.9,7.5` / `4.5,12.8,4.5`, 높이 2.2), 마지막 막대만 주황 `#FB923C`. 어두운 작업 표시줄에서도 보이게 바탕은 밝은 `#F0F1F2`, 막대는 짙은 `#0B0C0D`다(앱 안 로고는 테마 색을 그대로 쓴다). 크기 16/24/32/48/64는 32비트 BMP(+AND 마스크), 256은 PNG. 48 미만은 막대를 픽셀 격자에 맞춘다. 새 패키지 없이 `app/tool/app_icon.dart`(dart:io만, PNG 압축은 `ZLibCodec`)가 만들고(`cd app && flutter pub run tool/app_icon.dart`), `test/tool/app_icon_test.dart`가 구조·색과 커밋된 파일이 스크립트 결과와 같은지 확인한다. 창·작업 표시줄 아이콘(`win32_window.cpp`)과 트레이 아이콘(`desktop_channel.cpp` `AppIcon`, `SM_CXSMICON` 크기)이 모두 이 리소스(`IDI_APP_ICON`)를 쓴다.
  - **화면 시간 문구**: 이 단계부터 앱에 상대 시간 문구가 있다(인박스 경과, 카드 "3분 전"/"12분째"). 두 언어 사전의 메서드(`L.agoShort`, `L.ago`, `L.elapsedFor`)로 만들고 단위는 초·분·시간·일, 버림.
  - **한 번 누르기 시작 = 메인 폴더 (2026-12-04, 사용자 피드백 "누를 때마다 worktree가 쌓이고, 빌드한 jar을 세션 worktree에서 찾아야 한다")**: 창 없이 바로 시작하는 버튼 — 사이드바 프로젝트 줄 [▶], 크게 보기 탭·칸 끝 [+], 프로젝트 빈 화면 [바로 시작] — 은 모두 같은 요청(`BoardController.quickRequest`)을 보낸다: `{ project_id, location: "main_folder" }`, 첫 지시 없음. 새 worktree는 새 세션 창([⋯]·빈 화면·오른쪽 패널의 "새 세션")에서 고를 때만 만든다(브랜치 칸을 비우면 서버가 이름을 짓는다, 4.6). [⋯] "메인 폴더에서 시작" 항목은 [▶]와 같아져서 없앤다. 툴팁: [▶] "〈프로젝트〉: 메인 폴더에서 Claude 바로 시작", [+] "새 세션 (메인 폴더에서 바로 시작)". 앱의 자동 브랜치 이름(`defaultBranch`, `session-YYYYMMDD-HHMMSS`)과 같은 초 `-2` 붙이기도 쓸 곳이 없어 지운다. 아래 2026-12-01 항목은 이 결정 전 모습이다.
  - **(→ 2026-12-04: 메인 폴더, 위 항목) 한 번 누르기 시작 = 새 worktree (2026-12-01, 사용자 결정 "새 worktree로 시작")**: 창 없이 바로 시작하는 버튼 넷 — 사이드바 프로젝트 줄 [▶], 크게 보기 탭 끝 [+], 프로젝트 빈 화면 [바로 시작], 분할 새 칸 [바로 시작 (새 worktree)] — 은 모두 같은 요청(`BoardController.quickRequest`)을 보낸다: `{ project_id, location: "new_worktree", branch }`, 첫 지시 없음. `branch`는 새 세션 창과 같은 자동 이름(`defaultBranch`, `session-YYYYMMDD-HHMMSS`, 현지 시각)이고, 이 앱이 같은 프로젝트에 같은 이름을 이미 만들었으면(같은 초에 또 누름) `-2`, `-3`…을 붙인다. 새 API는 없다(4.6 `POST /api/sessions` 그대로, 서버가 `git worktree add`를 한다).
    - "메인 폴더에서 시작"(예전 [▶])은 사이드바 [⋯] 메뉴 항목으로 옮긴다(`quickStartMain`, 메인 폴더 + 첫 지시 없음, 보내는 중엔 그 프로젝트의 [▶]와 함께 막힘). 오른쪽 패널 "메인 폴더" 카드의 [여기서 세션 시작]은 위치를 고른 동작이라 그대로 메인 폴더다.
    - 툴팁·라벨도 바꾼다: [▶] "〈프로젝트〉: 새 worktree에서 Claude 바로 시작", [+] "새 세션 (새 worktree로 바로 시작)", 칸 [바로 시작 (새 worktree)].
    - 이 결정은 2026-11-14 "[▶]는 메인 폴더"(새 worktree는 부수 효과가 있어 한 번 클릭으로 하지 않는다)와 2026-12-01 "탭 [+] 메인 폴더 바로 시작"을 다듬는다. 세션마다 브랜치·폴더가 따로 생겨 같은 폴더 세션끼리 섞이지 않고(M6.1 "작업 = worktree"), 끝나면 오른쪽 패널 [main에 합치기]·[정리]로 마무리한다.
  - **세션 구별 (2026-12-01)**: 이름("폴더 · id 앞 8자")만으로는 같은 폴더 세션이 무엇을 하는지 알 수 없어 마지막 지시(`last_prompt`)의 앞부분(`promptSnippet`: 공백을 한 칸으로, 80자 넘으면 말줄임)을 쓴다. **툴팁에만** 넣는다(2026-12-01 사용자 요청으로 바뀜: "실시간으로 굳이 저렇게 안 보여 줘도"): 대기·작업 중 카드는 이름 툴팁, 목록 줄은 이름 툴팁, 크게 보기 탭은 툴팁 첫 줄들(이름, 지시 앞부분). 카드 부제와 탭 이름 뒤 글자는 없앴다.
    - 크게 보기 탭의 상태 자리: 작업 중(`working`)이면 보드 카드 상태 pill과 같은 도는 고리(`RunSpinner`, 공유 시계라 탭이 많아도 가볍다), 그 밖은 지금처럼 상태 글리프. 지시가 없으면 아무것도 붙이지 않는다. 화면에만 보이고 로그·알림에는 넣지 않는다(7장 5항, 알림 규칙 그대로). 사이드바 트리 줄은 셸 알림(M6.7 "셸 다시 빌드 줄이기")이 지시 갱신에 울리지 않아 낡은 글자가 남을 수 있어 넣지 않는다.
  - **완료 표시 (2026-12-01)**: 끝난 것이 눈에 띄게 두 가지를 더한다.
    - **확인하지 않은 완료 점**: 세션이 작업 중·시작 중·대기에서 `idle`/`ended`/`failed`로 바뀌었는데(`/ws`의 `session.upserted`로 본 변화) 그때 그 세션을 크게 보기(분할이면 어느 칸이든, 대시보드는 안 보이는 것으로 본다)로 보고 있지 않았으면 "확인하지 않은 완료"로 기억한다. 그 세션을 열면(`openSession`·`openInPane`) 지우고, 다시 작업 중·대기가 되면 지운다. 처음 받은 목록에서 이미 끝나 있던 세션과 `stopped`(사용자가 멈춤)는 표시하지 않는다. `BoardController` 앱 메모리에만 두고 저장하지 않는다. 보이는 곳: 크게 보기 탭(이름 뒤), 사이드바 트리 세션 줄(상태 글자 앞), 보드 목록 줄(이름 뒤). accent 7px 점, 툴팁·접근성 라벨 "새로 끝남 (아직 열어 보지 않음)".
    - **탭 상태 기호**: 탭 앞 6px 색 점 대신 목록 줄과 같은 `StatusGlyph` — 완료(`idle`/`ended`) 체크 `ok`, 실패 오류 아이콘 `bad`, 중지 정지 아이콘 `muted`, 그 밖은 상태 색 점. 색만으로 구분하지 않는다(UI 원칙).
  - **끝난 세션 정리 (2026-12-01)**: 끝난 세션이 쌓여 보드·사이드바가 길어지는 것을 줄인다. 서버 쪽 상한(끝난 observed 세션 30개)은 다른 작업에서 한다.
    - 보드 머리줄(제목·상태 필터·카드/목록 전환 뒤)에 [끝난 세션 지우기](지금 보드 범위 — "전체 세션"/"미분류"/프로젝트 — 에 끝난 세션 `ended`/`failed`/`stopped`가 하나라도 있을 때만, 상태 필터와는 상관없이 범위 전체). 보드가 프로젝트별 묶음이라(2026-12-01 "보드 프로젝트별 묶기") "완료" 묶음 머리줄이 따로 없다. 확인 창("끝난 세션 N개(종료됨·실패·중지됨)를 보드에서 지웁니다…", [끝난 세션 지우기] danger)에서 눌러야만 그 범위의 끝난 세션을 하나씩 기존 `DELETE /api/sessions/:id`로 지운다(`dismissFinished`, 새 API 없음, 하나가 실패해도 나머지는 계속, 오류는 배너). `idle`(응답 완료)과 살아 있는 세션은 건드리지 않는다.
    - 사이드바 트리: 펼친 프로젝트의 끝난 세션 줄은 목록 끝 "끝난 N개" 줄 하나로 접는다(꺾쇠, 누르면 펴고 접기, 프로젝트마다, 저장하지 않음, 기본 접힘). 지금 크게 보는 세션이나 분할 칸에 열린 끝난 세션은 접혀 있어도 그 줄을 보인다.
  - **빠른 이동 (`Ctrl+K`, 2026-12-01)**: 같은 날 만들었다가 앱 단축키를 모두 없애며 같이 없앴다(13장). 키로만 열던 창이라 단축키 없이는 열 길이 없다. `Ctrl+K`는 터미널로 간다(Claude Code의 "줄 끝까지 지우기").
  - **답한 뒤 칩 (2026-12-01)**: 크게 보기 권한 상자에서 [허용]/[거부]를 누르면(`noteAnswered`) 탭 줄 오른쪽 끝에 돌아가기 칩(`ResumeChip`과 같은 모양, 최대 260px)이 뜬다. 다른 대기 세션이 있으면 "다음 대기: 〈이름〉"(→, 대기 세션 순서에서 그다음), 없으면 바로 전에 크게 보던 세션 "이전 세션: 〈이름〉"(←). 누르면 `openSession`. 다른 세션으로 옮기거나 크게 보기를 닫으면 사라진다. "바로 전 세션"과 "답한 세션"은 `BoardController`의 앱 메모리에만 두고(저장하지 않는다), 보드에서 바로 연 세션은 이전 세션이 없다. 권한 응답 자체는 바꾸지 않는다.
  - **권한 요약 전체 보기 (2026-12-01)**: 카드의 명령 코드 블록(한 줄)과 크게 보기 권한 상자의 요약(세 줄)은 넘치면 말줄임 아래에 [전체 보기]를 보인다(`ExpandableCode`). 누르면 전체 요약을 고를 수 있는 글자(`SelectableText`, mono)로 최대 높이 240px 안에서 스크롤해 보이고 [접기]로 돌아간다. 다 들어가면 버튼이 없다. 카드 안에서 눌러도 카드를 열지 않는다. 요청이 바뀌면 접힌 상태로 돌아간다. 권한 응답과는 상관없다(읽고 나서 사용자가 [허용]/[거부]를 누른다).
  - **키보드 접근성 (2026-12-01)**: 누를 수 있는 것은 모두 Tab으로 포커스를 받고 Enter/Space로 눌린다. 공통 `HoverSurface`(그래서 `PwButton`·`PwIconButton`), 크게 보기 탭과 탭 ×, 보드 카드·목록 줄, 인박스 줄, 세그먼트(보드/대시보드, 보드 필터·보기 전환)가 대상이다(`PwFocusable`, `FocusableActionDetector`). 포커스는 키보드로 옮겼을 때만 `ring` 2px 테두리로 위에 덧그린다(레이아웃이 흔들리지 않게, 웹 `:focus-visible`). 마우스로 눌러도 포커스를 가져가지 않아 터미널 포커스는 그대로다. 비활성 버튼은 포커스를 받지 않는다.
    - 권한 [허용]도 키보드로 누를 수 있지만 사용자가 Tab으로 옮겨 Enter/Space를 눌렀을 때만 보낸다. 자동 포커스는 두지 않는다(13장 2026-11-14 "Enter는 쓰지 않음"의 이유: 포커스가 우연히 [허용]에 있는 일을 만들지 않는다). 요청이 바뀌면 버튼이 새로 만들어져 포커스가 이어지지 않는다(테스트로 고정).
    - 사이드바는 Tab 순서를 위젯 순서(위에서 아래)로 한다(`WidgetOrderTraversalPolicy`). 읽기 순서 정책은 꺾쇠·[▶]·[⋯]가 겹친 프로젝트 줄에서 같은 줄을 오가며 빠져나오지 못했다.
    - 탭 ×의 누르는 자리는 22px(아이콘 14px + 여백)로 키운다(예전 16px은 작아서 놓쳤다).

UI 원칙:
- 상태는 색만으로 구분하지 않는다. 라벨 텍스트와 아이콘을 같이 쓴다.
- 언어: 한국어와 영어. 규칙은 8.1 "언어 (앱)". 문구는 `app/lib/i18n/` 사전에만 둔다. 라이브러리는 쓰지 않는다.
- CLI 출력(`pitwall init` 등)은 영어만 지원한다.
- 키보드만으로 대기 세션 사이를 이동하고 승인할 수 있게 한다 (M3).

---

## 9. 마일스톤

각 마일스톤은 "완료 기준"을 모두 통과해야 끝난다.

### M0. 저장소 골격
- Cargo workspace(`pitwall-core`, `pitwall-cli`), `web/` Vite 프로젝트
- `cargo fmt`, `cargo clippy -D warnings`, `cargo test`, 프론트 `lint`·`typecheck`·`test`가 도는 GitHub Actions (Windows, macOS, Linux)
- 완료 기준: `cargo run -p pitwall-cli`가 빈 페이지를 내장 UI로 띄운다. CI 3개 OS 통과 (→ 웹은 2026-12-02 지웠고 CI는 Windows·Linux만 돈다)

### M1. hook 수신 + 읽기 전용 보드
- `pitwall init` (백업, 병합, diff 확인, uninstall)
- `pitwall hook <event>`
- 서버: 토큰, Origin 검사, `/hooks/*`, 상태 머신, `/api/projects`, `/api/sessions`, WebSocket `session.*`
- UI: 프로젝트 목록, 세션 카드, 상태 배지, 대기 목록
- 완료 기준: IntelliJ(또는 아무 터미널)에서 띄운 claude 세션 3개가 보드에 나타나고, 작업 중 → 대기 → 응답 완료 상태가 실시간으로 바뀐다. 서버를 끈 상태에서도 claude가 정상 동작한다

### M2. owned 세션 (PTY)
- `POST /api/sessions`, worktree 생성, PTY spawn, 링버퍼, `pty.*` WebSocket
- UI: 새 세션 창, 크게 보기 xterm.js 터미널, 세션 중지
- 완료 기준: 상황판에서 새 worktree로 세션을 만들고, 브라우저 터미널에서 대화하고, 새로고침 후에도 화면이 복원된다. Windows에서 동작한다

### M3. 승인과 알림
- `PermissionRequest` 대기와 응답, 타임아웃 시 터미널로 넘기기, 대기 요청 정리
- UI: 카드와 크게 보기의 [허용] [거부], 브라우저 알림, 탭 제목 배지, 키보드 단축키
- 완료 기준: observed 세션의 권한 요청을 보드에서 허용하면 Claude가 계속 진행한다. 50초 동안 응답하지 않으면 터미널에 원래 권한 프롬프트가 뜬다

### M4. 메모리와 git 패널
- 메모리 파일 목록, 보기, 편집(충돌 검사), `notify`로 변경 감지
- git 요약 (`git status --porcelain`, `git worktree list --porcelain`, `git log`)
- 완료 기준: 세션이 `CLAUDE.md`를 고치면 패널에 "방금 변경됨"이 뜬다. 보드에서 편집해 저장하면 파일에 반영된다

### M5. Flutter 데스크톱 앱 (Windows)
기존 Rust 서버와 REST/WebSocket API는 그대로 두고, 같은 API를 쓰는 네이티브 클라이언트 `app/`을 만든다 (3.2, 7.1, 8.1). `web/`은 Flutter 앱이 기능을 다 따라올 때까지 그대로 뒀다가 2026-12-02에 지웠다(13장). 각 단계는 `flutter analyze` 경고 0, `flutter test` 통과, `flutter build windows --release` 성공이 공통 완료 기준이다.

- **M5.1 앱 뼈대 + 서버 연결 + 읽기 전용 세션 보드**
  - `flutter create --platforms=windows --org dev.pitwall --project-name pitwall_app app`. Windows만.
  - 연결: `runtime.json` 읽기 → `GET /api/projects`, `GET /api/sessions` → `/ws` 연결, `session.upserted`/`session.removed`로 실시간 갱신. `request.*`, `memory.changed`, `pty.output`과 모르는 `type`은 이번 단계에서 무시한다(세션 카드는 `session.upserted`로 이미 갱신된다).
  - 재연결: 끊기면 백오프(0.5초부터 두 배씩, 최대 10초. 웹 `defaultBackoff`와 같다)로 다시 붙는다. 앱은 `/ws`에 15초마다 ping을 보내고(`WebSocket.pingInterval`) 그 안에 pong이 없으면 끊긴 것으로 보아 다시 붙는다(소켓은 열려 있는데 서버가 멈춘 경우, 13장 2026-12-01). 다시 붙을 때마다 `runtime.json`을 다시 읽고(포트·토큰이 바뀌었을 수 있다), `/ws`가 열리면 REST로 프로젝트와 세션 목록을 다시 받아 통째로 바꾼다(끊긴 사이의 `session.removed`를 놓쳤을 수 있다). 그 뒤 오는 이벤트를 위에 적용한다. 모르는 `project_id`의 세션이 오면 프로젝트 목록을 다시 받는다(프로젝트 이벤트는 없다). 서버가 세션 스냅샷(연결 직후, 밀려서 다시 맞출 때)을 `board.snapshot_begin`·`board.snapshot_end`로 감싸 보내면, 그 사이의 `session.upserted`는 모아 두었다가 끝 표시에서 그 세션들만 남기고 나머지는 지운 뒤 화면을 한 번 다시 그린다(목록 동기화 전에 끝났으면 REST 목록 위에 그 스냅샷을 놓고 그 뒤 이벤트를 적용한다). 끝 표시 없이 끊기면 모은 것은 버린다. 감싸지 않는 예전 서버면 지금처럼 upsert만 적용한다(13장 2026-12-04).
  - 서버가 없으면 "서버가 실행 중이 아닙니다" 화면과 [다시 시도]. 서버 자동 실행은 ~~M5.5~~ → M5.1+로 앞당겼다(아래).
  - 타입은 `app/lib/api/` 한 곳(예전 웹 타입과 같은 모양, 웹은 2026-12-02 지움). 파싱은 모르는 필드·모르는 상태값·모르는 `origin`/`pending` 종류가 와도 크래시하지 않는다(모르는 상태는 `unknown`, 필드 누락은 기본값, 아예 못 읽는 항목은 그 항목만 건너뛴다).
  - 상태는 `ChangeNotifier` 하나(`BoardController`).
  - 화면: 8.1 "M5.1 화면". 쓰기 동작(승인·중지·새 세션·지우기·프로젝트 추가)은 만들지 않는다.
  - 테스트: `runtime.json`(없음/깨짐/정상/`PITWALL_HOME`), JSON 파싱(모르는 상태값 포함), 이벤트 적용(upsert/remove, owned id 교체), 가짜 `HttpServer`로 REST+WS 연결·헤더(7.1)·재연결, 주요 위젯(카드, 사이드바, 서버 없음 화면).
  - 완료 기준: `pitwall serve`가 떠 있으면 앱이 세션 카드와 프로젝트를 보여 주고 아무 터미널에서 띄운 claude의 상태 변화가 실시간으로 바뀐다. 서버를 끄면 "끊김·다시 연결 중", 다시 켜면 자동으로 붙는다. 서버 없이 앱을 켜면 "서버가 실행 중이 아닙니다"와 [다시 시도]가 보인다. 토큰은 화면·로그 어디에도 나오지 않는다.
- **M5.2 터미널 + 크게 보기 + 권한 승인/거부**
  - 크게 보기에 `xterm` 패키지 터미널(owned 세션). `pty.attach`/`pty.input`/`pty.resize`, 연결당 터미널마다 attach 한 번, 재연결 시 터미널을 지우고 다시 attach (8장 "크게 보기와 터미널" 규칙 그대로).
  - 카드와 크게 보기의 [허용] [거부](사유 입력), `request_id`가 없으면 "터미널에서 답하세요". 세션 중지(확인 후, 중지하면 카드 자동 지우기), 끝난 세션 [×].
  - PTY는 웹 `PtyHub`(`web/src/api/pty.ts`)와 같은 규칙을 Dart로 옮긴다(`app/lib/api/pty.dart`): 터미널은 owned `tag`로 구분하고 서버에도 tag로 보낸다. 연결마다 tag당 `pty.attach`는 한 번만(서버에 detach가 없어 다시 attach하면 링버퍼가 두 번 그려진다). `pty.output`은 base64를 풀어 UTF-8 조각 경계를 이어 붙여(스트리밍 디코더) 그린다. `session.upserted`로 id → tag를 배우고, 아직 모르는 id의 출력은 최대 256개·1MB까지 잡아 뒀다가 흘려보낸다(조각 하나가 링버퍼만큼 클 수 있어 바이트 상한도 둔다). 터미널마다 최근 출력 256KB를 보관해 화면을 다시 열면 다시 그린다. 다시 연결되면 보관 출력을 버리고 터미널을 지운 뒤(새 터미널 객체) 다시 attach하고, 마지막 크기로 `pty.resize`를 보낸다. 보관 출력에는 서버 `sizes`와 자기가 보낸 `pty.resize` 지점을 크기 표시로 붙여 두고(조각 목록 타입은 그대로, `Expando`), 다시 그릴 때만 화면에 `replaySize`·`replayDone`으로 그 크기를 알린다. 화면은 그동안 서버에 크기를 보내지 않고 끝나면 자기 크기로 돌아간다(4.5 "크기 기록"). 보관 출력 앞이 잘리면 잘린 구간의 마지막 크기를 맨 앞에 남긴다.
  - 권한 응답은 사용자가 [허용]이나 [거부 보내기]를 눌렀을 때만 `POST /api/sessions/:id/permission`(id는 owned면 tag)을 보낸다. 요청 id마다 보내는 중에는 다시 보내지 않고 버튼을 막는다. 404는 "이미 처리됐거나 터미널로 넘어간 요청", 그 밖의 실패는 오류 배너. 앱에는 자동으로 허용하는 코드 경로가 없다(테스트로 고정).
  - 라이트 테마와 테마 전환·저장(8.1 "라이트 테마").
  - 테스트: PtyHub 동등 로직(한 번만 attach, 재연결 시 reset·재attach·resize, id → tag, 보관 출력, 버퍼 상한), 권한 버튼(누르기 전 요청 0건, 누르면 정확히 1건, allow/deny 본문, 보내는 중 비활성), 가짜 서버로 권한 POST 본문과 중복 방지, 테마 설정 저장/불러오기(없음/깨짐/모르는 값, 토큰 없음), 라이트/다크 전환 위젯.
  - 완료 기준: 앱에서 owned 세션 터미널로 대화하고 재연결 후 화면이 복원된다. observed 세션의 권한 요청을 앱에서 허용하면 Claude가 진행한다. 50초 무응답이면 터미널 프롬프트로 넘어간다(앱은 대신 허용하지 않는다). 상단 바에서 라이트/다크/시스템을 바꾸면 보드·카드·터미널 색이 바로 바뀌고, 앱을 다시 켜도 고른 테마가 유지된다.
- **M5.3 사이드바 완성**
  - 프로젝트 줄의 상태 점과 개수, 완료/실패 개수, "나를 기다리는 세션" 목록, 크게 보기의 같은 프로젝트 탭과 `Alt+←/→` 이동, 프로젝트 추가 창(자동 탐색 `GET /api/discover` + 직접 입력), 등록 해제, 새 세션 창과 [▶] 바로 시작.
    - → 사이드바 작업(8.1 "M5.3 사이드바·새 세션·프로젝트 관리")에서 상태 점·개수, 완료/실패 점, 프로젝트 추가·등록 해제, 새 세션 창, [▶]를 했고 [⋯] "메모리/Git 보기"는 M5.5 패널에 이었다. 같은 프로젝트 탭·`Alt+←/→`·`j`/`k`는 크게 보기 작업(8.1 "크게 보기 이동")에서 했다 (→ 같은 프로젝트 탭 키 `Alt+←/→`·`j`/`k`는 2026-12-01 없앰, 8.1 '앱 단축키 없앰'). "나를 기다리는 세션" 목록과 상단 바 [+ 새 세션]은 남아 있어 아래 완료 기준은 아직 다 채우지 않았다. (→ 인박스는 M6.0에서 했고 상단 바 [+ 새 세션]은 2026-12-01에 없앴다)
  - 완료 기준: 웹 사이드바(8장)에서 할 수 있는 일을 앱에서 모두 할 수 있다.
- **M5.4 Grafana 스타일 대시보드** (→ M6.9에서 토큰·비용 화면을 뺐고, 사용량 API는 2026-12-02에 지웠다)
  - 8장 "사용량/비용 대시보드"와 "모니터링 보드 레이아웃"을 앱에서 차트로 그린다(스탯 타일, 상태 분포, 모델별·프로젝트별 막대). 차트 패키지를 쓸지는 이 단계 시작 때 정하고 결정 기록에 남긴다.
    - → 패키지 없이 `CustomPainter`로 그린다(13장 2026-11-30). 화면 규칙은 8.1 "M5.4 대시보드".
    - 서버 변경 없음. 앱에 `GET /api/projects/:id/usage` 호출(`PitwallApi.usage`)과 `ProjectUsage` 타입(`app/lib/api/usage.dart`, 웹 `ProjectUsage`와 같은 모양, 관대한 파싱)을 더한다.
    - 테스트: 사용량 파싱(필드 누락·숫자 아님·못 읽는 모델 항목), 형식(`$1,234.50`, `1,234,567`), 집계(상태별 수, 토큰 합계, 모델 합산·정렬, 프로젝트별 비용 정렬, 상위 3개 + 기타), 불러오기(프로젝트별 상태, 옛 응답 버리기, 실패), 가짜 서버로 usage 요청 경로·헤더, 위젯(전환 토글, 같은 숫자, 비용 안내 문구, 자세히 보기, 돌아가기 칩, 다크·라이트·좁은 창에서 넘침 없음).
  - 완료 기준: 웹 대시보드와 같은 숫자가 앱에 보인다.
  - 가독성 개편 + 프로젝트별 토큰 (8.1 "M5.4 대시보드"의 같은 이름 항목): 테스트는 축약 표기(경계·반올림 승격), 프로젝트별 토큰 행(총 토큰 순 정렬, 데이터 없음·불러오는 중은 맨 아래), 모델별 쌓은 행, 위젯(프로젝트별 토큰 막대·범례 존재, 정확한 값 툴팁, 데이터 없음 문구, 상세 펼침, 다크·라이트 렌더).
- **M5.5 분할 화면, 메모리/Git 패널, 서버 자동 실행, exe 패키징**
  - 8.1의 제자리 분할(최대 4칸, 드래그 크기 조절, 닫으면 합쳐짐). 메모리 편집(충돌 409 처리)과 Git 패널.
    - 메모리/Git 패널 세부는 8.1 "M5.5 메모리/Git 패널". `memory.changed`는 이 단계부터 무시하지 않고 패널로 전달한다. 테스트: 메모리·git 파싱(모르는 필드·깨진 항목), 가짜 `HttpServer`로 GET/PUT 본문·409·422·`memory.changed` 전달, 편집 상태 로직(내 저장 이벤트 미표시, 바깥 변경 표시, 편집 중 바깥 변경, 409 두 선택, 저장 중 이벤트, 늦게 온 응답 버림), 위젯(탭, 저장 버튼, 충돌 버튼, 닫기 확인, 라이트/다크, 프로젝트 클릭으로 열리지 않음).
  - ~~서버가 없으면 앱이 `pitwall serve --no-open`을 띄우고 `runtime.json`이 생길 때까지 기다린다. 실행 파일 위치 찾기 규칙은 이 단계에서 정한다.~~ → M5.1+로 앞당김(아래, 2026-11-30).
  - 배포용 exe 묶음(설치 프로그램 여부는 이 단계에서 정한다).
  - 완료 기준: 크게 보기에서 [Split]을 누르면 그 자리에서 나뉘고, 경계선 드래그·닫기가 된다. 서버를 따로 켜지 않아도 앱만 실행하면 보드가 보인다.
- **M5.1+ 서버 자동 실행·종료 (M5.5에서 앞당김. M5.2와 나란히 진행해 M5.2 뒤에 합쳤다)**
  - 이유(사용자 피드백 원문): "앱 엑스버튼 눌렀는데 종료가 안됐나봐 다시 켜니까 서버가 실행중이라고 안켜지네 이거 불편허더". 실제 원인은 둘이었다: 앱은 서버를 따로 띄워야만 동작했고 죽은 서버가 남긴 `runtime.json`을 따라가다 실패했다. 또 기본 포트 7311이 Windows 예약 포트 범위에 걸려 bind가 os error 10013으로 실패했다.
  - 서버: 포트 폴백(7장 1항), `GET /api/health`(6.1), 시작 시 이중 실행 확인과 `runtime.json` 덮어쓰기(5장).
  - 앱 시작: `runtime.json` 읽기 → health(7.2). 살아 있으면 그 서버에 붙는다(앱 소유 아님). 없거나 죽었으면 실행 파일을 찾아(7.2 순서) `serve --no-open`을 detached로 띄우고 새 `runtime.json`(새 pid)과 health를 최대 15초 기다린 뒤 연결한다. 그동안 가운데 영역에 "서버 시작 중…". 못 찾으면 "서버 실행 파일을 찾을 수 없습니다" + 본 위치 목록 + `server_exe` 안내, 시간 초과·실행 실패면 "서버를 시작하지 못했습니다". 둘 다 [다시 시도]가 있고 처음부터 다시 한다. "서버가 실행 중이 아닙니다" 화면의 [다시 시도]도 같은 순서를 다시 탄다.
  - 연결된 뒤 서버가 죽으면 지금처럼 재연결만 하고 자동으로 다시 띄우지 않는다 (사용자가 일부러 끈 서버를 되살리지 않는다). 다시 연결이 3번 연달아 실패하면 "서버가 실행 중이 아닙니다"와 [다시 시도]를 보인다(8.1). [다시 시도]가 이 시작 순서를 다시 탄다(2026-12-04).
  - 앱 종료(창 X): `AppLifecycleListener.onExitRequested`로 가로챈다(새 패키지 없음).
    1. 이번 실행에서 앱이 띄운 서버가 아니면(이미 떠 있던 서버, 서버 없음): 그냥 종료. 서버는 그대로.
    2. 앱이 띄웠고 `GET /api/sessions`로 센 살아 있는 owned 세션이 0개: 서버를 끄고(7.2 확인) 종료.
    3. 앱이 띄웠고 살아 있는 owned 세션이 N개: 대화상자 "세션 N개가 실행 중입니다" [서버를 백그라운드에 두고 닫기](기본: 처음 포커스, Enter) [세션까지 모두 종료] [취소](Esc). "세션까지 모두 종료"를 누르면 각 세션에 `POST /api/sessions/:id/stop`을 보낸 뒤 서버를 끈다. [취소]는 앱을 닫지 않는다.
    - 세션 목록을 못 받으면 1번처럼 서버를 그대로 두고 종료한다. 사용자 확인 없이 세션을 죽이는 경로는 없다(테스트로 고정).
  - 테스트: 실행 파일 찾기 순서와 검증, 죽은 `runtime.json` 판정(없음·접속 거부·401·pid 다름), 시작 대기(성공·15초 타임아웃·먼저 죽음), 종료 세 분기(가짜 프로세스·가짜 서버), 대화상자 위젯(기본 버튼이 백그라운드 유지), 테마를 저장해도 `server_exe`가 남는지(8.1 "저장"). 서버: 폴백 bind, health 인증·본문, 이중 실행 판정.
  - 완료 기준: 서버를 따로 켜지 않아도 앱만 실행하면 보드가 보인다. 죽은 `runtime.json`이 남아 있어도 앱이 새 서버를 띄워 붙는다. 7311이 막혀 있어도 서버가 다른 포트로 뜬다. 앱이 띄운 서버는 세션이 없으면 앱과 함께 꺼지고, 세션이 있으면 묻는다.
- **M5.1+ 알림 (2026-11-30, 웹 M3의 브라우저 알림·탭 제목 배지를 앱으로. M6 메모의 "OS 알림"을 앞당김)**
  - 8.1 "알림 (앱)". 새 API·서버 변경 없음. 새 패키지 없음(13장).
  - 테스트: 판단 로직(바뀔 때 한 번, 같은 상태 반복은 무시, 다시 바뀌면 다시, owned tag, 완료 첫 관찰 무시, 설정별 거르기, 보이는 세션 제외, 묶음), 문구에 프롬프트·도구 입력·권한 요약이 없는지, `config.toml` 읽기(없음·깨짐·주석·다른 표·true/false 아님), 채널(가짜 메서드 채널로 보내는 값, 채널 없음), 알림 클릭 → 창 앞으로 + 크게 보기, 창 제목, 알림 경로에서 권한 응답·중지 요청이 0건.
  - 완료 기준: 앱 창이 뒤에 있을 때 세션이 권한을 요청하면 Windows 알림과 작업 표시줄 깜빡임이 오고, 알림을 누르면 앱이 앞으로 와서 그 세션 크게 보기가 열린다. 창 제목에 대기 수가 보인다. 같은 요청으로 알림이 두 번 오지 않는다.
- **M5.1+ 펫 (2026-11-30, 사용자 요청)**
  - 8.1 "펫 (앱)". 새 API·서버 변경 없음. 새 패키지는 `flutter_svg`(와 미리 파싱용 `vector_graphics_compiler`, 둘 다 플러그인 아닌 순수 Dart) 하나. 파일 선택은 `dart:ffi`(13장).
  - 테스트: 상태 매핑 순수 함수(대기 우선, 작업, 완료, 없음, 모르는 상태)와 `done` 4초·첫 관찰 무시, 말풍선 문구(권한/입력/섞임, 프롬프트·요약 없음), 설정 저장/불러오기(다른 필드 보존, 깨진 값, 잘못된 id 버림, 크기 범위), 가져오기(크기 초과·깨진 SVG·DOCTYPE 거절, 복사 위치, 이름 바꾸기, 삭제), 외부 `href` 제거와 그릴 때 네트워크 요청 0건, 위젯(말풍선 표시/숨김/끄기, 말풍선 클릭 → 크게 보기, 펫 자리 클릭 통과, 위치 두 가지, 라이트/다크, 깨진 파일이면 내장 펫).
  - 움직이는 SVG·큰 크기(2026-11-30 사용자 피드백) 테스트: CSS 파서(키프레임 보간, 묶음 퍼센트, from/to, timing-function, 음수 delay, alternate, 지원 안 하는 속성 무시, 깨진 CSS → 정지), `transform-origin` 환산, 층 분리(요소 수, 나머지 숨김, 중첩 체인, 16개 상한), 사용자 SVG와 같은 구조의 작은 합성 픽스처로 여러 층이 그려지고 시간이 지나면 변환이 바뀜, `inactive`에서 계속·`hidden`/`paused`에서 멈춤, 애니메이션 줄이기면 정지, 상태 움직임 값(크기 비례), 크기 48~320 저장·검증, 큰 크기에서 넘침 없음·사이드바 폭 맞춤·말풍선 위치.
  - 완료 기준: 앱에서 펫이 사이드바 아래(또는 오른쪽 아래)에 보이고 세션 상태에 따라 움직임이 바뀐다. 대기 세션이 생기면 말풍선이 뜨고 누르면 그 세션 크게 보기가 열린다. SVG를 가져와 펫을 바꾸고 다시 켜도 유지된다. 펫 자리를 눌러도 아래 화면이 반응한다.

### M6. 에이전트 작업 흐름 (Orca·herdr에서 가져온 것)
pitwall의 강점(hook 기반 정확한 상태, 권한 승인 UI, 메모리 편집, 사용량)은 그대로 두고, 병렬 에이전트 도구(Orca: worktree 단위 작업·diff 리뷰·GitHub 연동, herdr: 세션 복원·에이전트가 쓰는 CLI)의 장점을 더한다. 화면 기준은 `docs/mockups/ui-refresh.html`. 각 단계는 M5 공통 완료 기준(앱 `flutter analyze` 0, `flutter test`, release 빌드, Rust 게이트)을 따른다. 단계마다 시작할 때 세부 규칙(API 모양, 화면, 테스트 목록)을 이 문서에 먼저 적는다. GitHub 이슈: milestone "M6 · Agent workflow".

하지 않는 것: 화면을 읽어 상태를 판정하기(hook이 더 정확하다), Codex 등 다른 에이전트 지원, 모바일 앱, 원격 서버. 권한 요청에 사용자 응답 없이 `allow`를 보내는 경로는 M6의 어떤 기능(CLI 포함)에도 만들지 않는다.

- **M6.0 UI 개편과 M5 잔여 (#30, #31)**
  - 목업대로: 제목 표시줄을 앱 상단 바와 합친다(Windows 러너에서 기본 제목 표시줄을 숨기고 창 끌기·스냅·최대화·창 버튼을 앱이 그린다). 상단 바: 로고, 보드/대시보드 탭, 대기 인박스 버튼(개수 배지), 설정(⚙). 새 세션은 사이드바·프로젝트 화면·빈 보드의 버튼(상단 바 [+ 새 세션] 버튼과 단축키 `N`은 2026-12-01에 없앴다, 결정 기록). `Ctrl+K` 찾기 자리와 빠른 이동도 2026-12-01에 없앴다(결정 기록).
  - 설정 창(대화상자, 왼쪽 목록): 일반(테마·언어·닫을 때 확인), 알림, 서버, 연결된 계정(M6.5-1, 7.3). 펫 설정은 사이드바 아래쪽 줄의 펫 빠른 패널(2026-12-01, #30). 테마·언어 전환은 상단 바에서 설정 창으로 옮긴다.
  - 사이드바: 맨 위 "나를 기다리는 세션" 인박스(권한/입력 대기, 경과 시간, 누르면 크게 보기) — M5.3 잔여. 프로젝트 줄은 상태 점만, ▶·⋯는 hover에서만, 0 배지·"세션 없음" 줄 제거, "프로젝트 추가"는 섹션 제목 옆 `+`. worktree는 프로젝트 아래 하위 줄(M6.1이 채운다). 아래쪽: 연결 상태 한 줄(오른쪽 끝 펫 빠른 패널 버튼)과 배경 없는 펫.
  - 보드: 대기/작업 중/완료 묶음, 대기 카드는 주황 테두리와 명령·[허용][거부](목업의 남은 시간 막대는 넣지 않는다: 서버가 요청 마감을 주지 않는다, 결정 기록 2026-11-30), 완료는 목록 줄로 접기, 상단 필터 세그먼트와 카드/목록 전환.
  - 크게 보기: 터미널과 아래 정보 줄(컨텍스트 게이지·작업 위치·브랜치. 시작 시각과 하는 일은 2026-12-02에 뺐다, 결정 기록). 오른쪽 검사 패널은 2026-12-01에 없앴다(13장). 변경 파일과 리뷰·합치기 버튼은 M6.1/M6.2에서 자리를 정한다.
  - 글꼴: Pretendard(본문, 한·영)와 JetBrains Mono(터미널·명령)를 앱에 넣는다(둘 다 SIL OFL, `app/assets/fonts/`, 라이선스 파일 함께). 빈 상태는 아이콘·제목·설명·명령 칩(복사)·행동 버튼.
  - 펫 SVG 크기: 사용자가 고르는 상한(512KB~20MB)을 없애고 20MB 고정 하나만 둔다. 넘으면 가져오지 않고 상한을 알려 준다. 예전 설정 값은 무시하고 다른 필드는 보존한다 (#31).
  - 완료 기준: 목업의 보드·크게 보기·대시보드·설정·빈 상태가 앱에서 같은 구조로 보인다(라이트/다크, 한/영, 좁은 창 넘침 없음). 새 세션(빈 보드·사이드바·프로젝트 화면의 버튼. 상단 바 버튼과 단축키 `N`은 2026-12-01에 없앴다)과 사이드바 인박스가 동작해 M5.3 완료 기준을 채운다.
- **M6.1 작업 = worktree (#32)** (트레이·단축키 #33은 뺐다, 결정 기록 2026-12-01)
  - 새 세션의 기본 위치를 "새 worktree"로 한다(브랜치 이름 자동 제안 유지). ~~사이드바 worktree 하위 줄(앞섬/뒤처짐)~~은 하지 않는다(결정 기록 2026-12-01).
  - worktree 동작 (2026-12-01 세부 규칙, 2026-12-02 합치기 없앰): 오른쪽 worktree 패널(8.1) 카드에 [정리]를 둔다. 메인 폴더 카드와 detached·bare worktree에는 없다. 확인 대화상자를 거쳐 사용자가 누를 때만 git을 한 번 실행한다(주기 실행 없음). 끝나면 패널이 git 요약을 다시 읽는다. [main에 합치기](`git merge --no-ff`)는 없앴다(결정 기록 2026-12-02): 합치기는 사용자가 git·PR로 직접 한다.
    - **정리** `POST /api/projects/:id/worktrees/remove { path }`: 막는 경우(409): 그 경로 안에서 끝나지 않은 세션이 있음(세션 `workspace`가 경로 안), 커밋 안 된 변경(추적 안 된 파일 포함). 통과하면 `git worktree remove <path>`(`--force` 없음). 브랜치는 메인 폴더 HEAD에 이미 합쳐졌을 때만(`merge-base --is-ancestor`) `git branch -d`로 지운다. 안 합쳐졌으면 브랜치는 남긴다(커밋을 잃지 않게). 합쳐졌는데 `branch -d`가 실패하면 "안 합쳐서 남김"과 섞지 않고 409로 알린다(worktree는 이미 지워짐). `{ branch, branch_deleted }`.
    - **정리 규칙은 한 곳**: 판단·실행은 `pitwall-core/src/git.rs`의 `remove_worktree` 하나다. M6.9 대시보드 worktree 정리도 이 함수를 쓰고 같은 규칙(합쳐진 브랜치만 자동 삭제, "브랜치도 지우기" 선택 없음)을 따른다(결정 기록 2026-12-01).
    - 공통: `path`는 그 프로젝트 `git worktree list`에 있는 경로여야 하고(경로 비교 키), 메인 폴더·bare·detached면 400. 없는 프로젝트 404. 그 밖의 git 실패는 422(git 메시지 그대로). git 실행은 `spawn_blocking`.
    - 앱: 카드 [여기서 세션 시작] 옆에 정리 아이콘 버튼(`delete_outline`, 툴팁). 확인 창에 경로와 "합쳐진 브랜치면 브랜치도 지우고, 아니면 남깁니다". 결과·막힘은 패널 안 한 줄. 진행 중에는 그 카드 버튼을 끈다.
    - **정리 가능 표시 (2026-12-02, 사용자 결정)**: [▶]·탭 [+]가 세션마다 worktree를 만들어 디스크와 브랜치가 쌓이므로, 지워도 잃을 게 없는 worktree를 알려 주고 한 번에 지우게 한다. 날짜는 보지 않는다.
      - 기준(모두 만족): 메인 폴더·bare·detached가 아님, 그 경로 안에 끝나지 않은 세션이 없음(정리와 같은 판단), 브랜치가 메인 폴더 HEAD의 조상(합쳐졌거나 새 커밋 없음, `merge-base --is-ancestor`), 커밋 안 된 변경 없음(추적 안 된 파일 포함). 이 경우 [정리]가 브랜치까지 지워도 커밋을 잃지 않는다. git이 실패하거나 폴더가 없어 판단할 수 없는 worktree는 넣지 않는다.
      - 서버: `GET /api/projects/:id/worktrees/cleanable` → `{ paths }`. 판단은 `pitwall-core/src/git.rs`의 `cleanable_worktrees` 하나(정리 규칙과 같은 함수 `is_ancestor`·`has_changes`를 쓴다). 읽기만 하고, 합쳐진 것만 `status`를 부른다. `spawn_blocking`.
      - 앱: 패널이 git 요약을 읽을 때 같이 읽는다(주기 실행 없음). 실패하면 표시만 없고 패널은 그대로다. 해당 카드 머리줄에 "정리 가능" 배지(메인 배지와 같은 모양). 하나 이상이면 목록 위에 "정리 가능 N개" 한 줄과 [모두 정리]. 확인 창에 개수·경로와 "합쳐진 브랜치도 지웁니다"를 적고, 누르면 정리 API를 경로마다 차례로 부른다(서버가 매번 다시 검사한다. 일괄 지우기 API는 두지 않는다). 끝나면 "N개 정리했습니다"(실패가 있으면 "N개 정리, M개 못 함: 첫 오류") 한 줄을 보이고 다시 읽는다. 진행 중에는 [모두 정리]와 카드 정리 버튼을 끈다. (→ 2026-12-04: 배지 대신 "정리 가능" 묶음, 8.1 "worktree 탭 줄 목록")
    - **세션이 끝날 때 정리 안내 (2026-12-04, 사용자 결정)**: [정리]가 패널 안에만 있어 worktree가 쌓이므로, 세션이 끝나는 순간에 그 worktree를 지울지 한 줄로 묻는다. 새 API는 없다(위 정리 가능 목록과 정리 API를 그대로 쓴다).
      - 언제: 앱이 `/ws`로 owned 세션이 `ended`나 `stopped`로 **바뀌는** 것을 받았을 때(탭 ×로 중지, `/exit`, 패널 [중지] 모두). `failed`는 [이어서 하기] 대상이라 묻지 않는다(M6.3). 앱을 켤 때 이미 끝나 있던 세션, observed 세션, 미분류 세션, `workspace`가 프로젝트 메인 폴더인 세션도 묻지 않는다.
      - 판단: 그 프로젝트의 `GET /api/projects/:id/worktrees/cleanable`에 그 `workspace`가 있을 때만(경로 비교 키). 실패하면 조용히 묻지 않는다. 같은 경로는 앱 실행 동안 한 번만 묻는다.
      - 모양: 창 아래 한 줄 알림(스낵바, 10초) "〈브랜치(없으면 폴더 이름)〉 worktree 정리 가능"과 [지우기]. 누르면 정리 API를 부르고 결과를 같은 자리에 한 줄("worktree를 정리했습니다." / "정리하지 못했습니다: 〈서버 오류〉"). 확인 창은 두지 않는다(지워도 잃는 것이 없는 worktree만 묻고, 서버가 다시 검사한다). 정리하면 worktree 패널을 다시 읽는다.
    - **빌드 결과 메인으로 복사 (2026-12-04, 사용자 결정)**: worktree 세션에서 빌드한 jar을 메인 프로젝트의 같은 폴더에서 바로 찾게 한다. 링크(junction)는 쓰지 않는다: 시험해 보니 `git worktree remove`가 링크를 따라가 메인의 파일까지 지웠고, 메인에서 `gradle clean`하면 worktree 빌드가 끊긴 링크로 실패했다(결정 기록 2026-12-04). 설정은 없다.
      - 대상: 살아 있는(끝나지 않은) owned 세션 중 프로젝트에 속하고, `workspace`가 메인 폴더와 다르며 연결된 worktree(`<workspace>/.git`이 파일)인 것. 그 `workspace` 바로 아래 `build/libs`(Gradle)와 `target`(Maven) 폴더의 바로 아래 파일 중 확장자가 `.jar`·`.war`인 일반 파일(링크 아님). 하위 폴더는 보지 않는다.
      - 방식: 서버가 1초마다 대상 폴더를 읽어 파일 크기·수정 시각을 본다(파일 감시 없음, git 실행 없음). 세션이 대상이 된 첫 확인에서 본 파일은 기준으로만 삼고 복사하지 않는다(예전 빌드 결과를 덮어쓰지 않게). 그 뒤 크기·수정 시각이 바뀐 파일이 다음 확인까지 그대로면(쓰기가 끝남) 메인 폴더의 같은 상대 경로(`<메인>/build/libs/<이름>`)로 복사한다. 같은 폴더에 임시 이름으로 복사한 뒤 이름을 바꿔 끼운다. 폴더가 없으면 만든다. 같은 이름이 있으면 덮어쓴다(마지막 빌드가 이긴다).
      - 결과: 복사할 때마다 `artifact.copied`. 실패(대상이 잠김 등)도 `error`와 함께 한 번 보내고, 그 파일이 다시 바뀔 때까지 다시 하지 않는다. 앱은 창 아래 스낵바 한 줄 "〈이름〉 → 메인 〈상대 폴더〉" / "〈이름〉을 메인으로 복사하지 못했습니다: 〈오류〉"(6초).
      - worktree에 남은 파일은 건드리지 않는다(worktree를 정리할 때 함께 지워진다. `build/`·`target/`은 보통 git이 무시하므로 정리 가능 판단에 영향이 없다). 메인에서 지워도 worktree로 되돌리지 않는다(한 방향).
      - 코드: 판단·복사는 `pitwall-core/src/artifacts.rs` 하나(`ArtifactSync::tick`), 서버는 1초 간격 작업에서 대상 목록을 만들어 `spawn_blocking`으로 부른다.
    - **모든 프로젝트 보기 (2026-12-02, 사용자 요청)**: 보드의 worktree 패널은 사이드바에서 프로젝트를 골랐으면(`ProjectFilter`) 그 프로젝트만(위와 같다), 그 밖("전체 세션"·"미분류"·대기 필터)이면 **모든 프로젝트**를 보인다. 머리의 프로젝트 고르기는 없애고 머리에는 "worktree"(프로젝트 하나면 "worktree · 〈이름〉") 글자만 둔다.
      - 모양: 맨 위 [새 worktree…](→ 2026-12-03 [새 세션], 프로젝트를 고르지 않은 새 세션 창) → "정리 가능 N개"(모든 프로젝트 합계)와 [모두 정리] → 프로젝트 묶음. 묶음 머리줄은 꺾쇠·프로젝트 이름·worktree 개수이고 누르면 접고 편다(앱 메모리에만, 저장 안 함). 메인 폴더를 뺀 worktree가 없는 프로젝트는 묶음을 두지 않는다(읽기에 실패한 프로젝트는 머리줄과 오류 한 줄). 모든 프로젝트에 없으면 "아직 worktree가 없습니다" 한 줄. 같은 저장소의 폴더를 프로젝트 둘로 등록해 같은 worktree가 두 번 나오면 먼저 나온 프로젝트에만 둔다(정리 가능 합계도). 카드는 프로젝트 하나일 때와 같다(정리 가능 배지, [정리], 세션 줄·[중지], [여기서 세션 시작]). (→ 2026-12-04: 줄 목록, [새 worktree…]는 머리줄 [+], 8.1 "worktree 탭 줄 목록")
      - [모두 정리]: 확인 창에 개수와 프로젝트별 경로. 누르면 정리 API를 프로젝트·경로마다 차례로 부른다(일괄 API 없음, 위와 같다). 결과 한 줄도 합계.
      - 읽기: 새 API 없음. 프로젝트마다 git 요약 + 정리 가능 목록을 패널을 열 때·[새로고침]·정리 뒤·세션 작업 위치가 바뀔 때만 읽고(주기 실행 없음), 동시에 4개 프로젝트까지만 부른다(프로젝트가 많아도 서버·git이 몰리지 않게). 세션 작업 위치가 바뀌면 작업 폴더 모음이 바뀐 프로젝트만 1.5초 모았다가 다시 읽고 나머지는 읽은 것을 그대로 둔다. [새로고침]·패널 열기·정리 뒤는 모두 읽는다(13장 2026-12-04).
  - ~~트레이 아이콘(대기 수 배지, 메뉴: 열기/대기 세션/종료)과 전역 단축키(앱 앞으로 + 첫 대기 세션).~~ 하지 않는다(#33 닫음).
  - 완료 기준: 앱에서 새 worktree 세션을 만들고, 끝나면 main에 합치고 정리까지 앱 안에서 끝난다. (트레이·전역 단축키 항목은 #33을 닫으며 뺐다, 결정 기록 2026-12-01)
- **M6.2 diff 리뷰 루프 (#34) — 하지 않는다** (결정 기록 2026-12-01). 아래는 기록으로만 남긴다.
  - 세션(또는 worktree)의 변경을 기준 브랜치 대비 파일별 diff로 보여 준다. 변경 줄에 메모를 달고 [에이전트에게 보내기]를 누르면 메모를 파일·줄 정보와 함께 한 덩어리 지시문으로 만들어 그 owned 세션 터미널에 입력한다(사용자가 누를 때만). observed 세션은 클립보드 복사만.
  - 완료 기준: 크게 보기에서 diff를 보고 줄 메모 몇 개를 에이전트에게 보내면 에이전트가 그 지시로 이어서 작업한다.
- **M6.3 세션 복원 (#35)**
  - owned 세션의 기록(프로젝트, 위치/worktree, 브랜치, tag, Claude `session_id`, 시작·마지막 시각, 마지막 상태. 제목은 hook 공식 필드에 없어 남기지 않는다, 5장)을 `~/.pitwall/sessions.json`에 남긴다(프롬프트·출력은 남기지 않는다). 서버가 다시 시작되면 "이어서 할 수 있는 세션" 목록으로 보이고 [이어서 하기]는 같은 위치에서 `claude --resume <session_id>`를 owned로 띄운다. Claude Code 내부 파일 형식에는 기대지 않는다(`session_id`는 hook 공식 필드).
  - 완료 기준: 작업 중 서버(또는 PC)를 재시작해도 앱에서 그 세션을 같은 대화로 이어서 연다.
  - **앱 화면: 사이드바 "이어서 하기"** (목업 `docs/mockups/session-restore.html`의 A, 13장 2026-12-01 결정):
    - **자리**: 펼친 프로젝트의 세션 줄들 바로 아래에 "이어서 하기 N" 머리줄 하나(되감기 아이콘, 개수 칩, 접힘 꺾쇠). 그 프로젝트에 이어서 할 세션이 없으면 줄이 없다. 프로젝트가 접혀 있으면 보이지 않는다. 미분류·전체 줄에는 붙이지 않는다(`project_id`가 있는 기록만 목록에 나온다).
    - **펼침**: 머리줄을 누르면 아래 세션 줄을 펴고 접는다(기본 접힘). 앱이 서버에 붙은 뒤 처음 받은 목록에 항목이 있으면 그 프로젝트들을 한 번 펼치고 "이어서 하기"도 펴 둔다(재시작 직후 눈에 띄게). 그 뒤로는 사용자가 정한 대로 둔다. 펼침 상태는 저장하지 않는다.
    - **세션 줄**: 브랜치(mono, 없으면 작업 폴더 이름) + 마지막 활동 시각(`last_at`, 사이드바 인박스와 같은 상대 시각 표기). 마우스를 올리거나 키보드 포커스가 오면 시각 대신 [이어서](주 버튼, 작게) [×](목록에서 지우기, 툴팁 "목록에서 지우기 — git·폴더는 그대로") 버튼. 줄 툴팁: 작업 폴더 전체 경로와 마지막 상태.
    - **[이어서]**: `POST /api/sessions/resumable/:session_id/resume`. 누르는 동안 그 줄은 진행 표시로 막는다(두 번 누르기 방지). 성공하면 받은 세션을 보드에 넣고 그 세션 크게 보기를 연다(새 세션 만들기와 같은 `openSession` 경로). 실패하면 사이드바 오류 줄(`sidebarError`)에 서버 `error`를 보이고 목록을 다시 받는다. 확인 대화상자는 없다(되돌리기 쉬운 동작: 세션을 끄면 된다).
    - **[×]**: `DELETE /api/sessions/resumable/:session_id`. 확인 대화상자 없이 지운다(목록 기록만 지우고 git·폴더·대화 기록은 그대로라, 바깥에서 `claude --resume`으로는 여전히 열 수 있다). 404면 이미 없는 것으로 보고 조용히 목록에서 뺀다.
    - **데이터**: `BoardController`가 서버에 붙을 때(첫 연결·다시 연결) 한 번 `GET /api/sessions/resumable`을 받는다. [이어서]·[×] 뒤와 프로젝트 등록 해제 뒤에 다시 받는다. owned 세션이 끝남 상태로 바뀌거나 보드에서 지워지면 0.6초 뒤 한 번 다시 받는다(서버가 기록을 쓸 틈). 주기적으로 묻지 않는다. 실패하면 빈 목록으로 두고 사이드바에 오류를 띄우지 않는다(복원은 부가 기능).
    - 타입·REST 호출은 `app/lib/api/`에 둔다(`Resumable`: `session_id`, `project_id`, `workspace`, `location`, `branch`, `started_at`, `last_at`, `last_status`, `name`. 줄 이름은 `name` → 브랜치 → 폴더 이름 순). 웹 화면은 이번 범위 밖이다.
    - 문구(한/영): "이어서 하기"/"Resume", "이어서"/"Resume", "목록에서 지우기"/"Remove from list".
  - **pitwall로 가져오기 (2026-12-02)**: 끝난 observed 세션의 보드 목록 줄과 크게 보기 본문(observed 안내 아래)에 [pitwall로 가져오기]를 둔다. 프로젝트가 없는(미분류) 세션에는 두지 않는다. 누르는 동안 그 버튼을 막고, 성공하면 [이어서]처럼 받은 세션을 보드에 넣고 크게 보기를 연다. 실패는 그 자리 한 줄. 돌고 있는 observed 세션에는 버튼이 없다(끝나면 생긴다).
  - **이전 대화 열기 (2026-12-04)**: 프로젝트 [⋯] 메뉴의 "메인 폴더에서 시작" 아래에 "이전 대화 열기"를 둔다(→ 2026-12-04: "메인 폴더에서 시작"은 [▶]와 같아져 없어지고 "이전 대화 열기"만 남는다, 8.1 "한 번 누르기 시작 = 메인 폴더"). 누르면 메인 폴더에서 `POST /api/sessions`(`location: main_folder`, `resume: true`)로 띄우고 [바로 시작]처럼 크게 보기를 연다(보내는 중 다시 누르지 않음, 실패는 사이드바 오류 줄). 터미널에 Claude Code의 대화 고르기 화면이 뜬다. 보드에 카드가 없는 대화(pitwall을 켜기 전에 끝낸 orca·herdr 세션, 강제 종료로 `SessionEnd`가 안 온 세션)를 여는 길이다. worktree의 대화는 고르기 화면의 `Ctrl+W`로 보인다(공식 sessions 문서). 문구(한/영): "이전 대화 열기"/"Open past conversation".
  - 테스트: 서버 쪽은 이미 있는 restore 테스트(core·server). 앱: 목록 파싱, 연결 때 한 번 받기, 프로젝트 아래 머리줄·개수·펼침, 처음 받은 목록이면 자동 펼침, hover 버튼, [이어서] 성공 → 크게 보기·실패 → 오류 줄, [×] 성공·404, 라이트/다크·한/영 넘침 없음.
- **M6.4 pitwall CLI (#36)**
  - 에이전트·스크립트가 pitwall을 통해 작업자를 다룬다: `pitwall sessions [--json]`, `pitwall spawn --project <p> [--worktree <branch>] [--prompt <text>]`, `pitwall wait <id> --until waiting|done|any [--timeout]`, `pitwall send <id> <text>`, `pitwall stop <id>`, `pitwall tail <id>`. `runtime.json` 토큰으로 기존 REST/WS를 쓴다. 권한 응답 명령은 만들지 않는다(사람만 답한다).
  - 세부 규칙(인자, 출력 형식, 종료 코드, id 따라가기, `send`의 권한 대기 보호)은 4.7. 서버 API 변경 없음. 테스트: 인자 파싱·시간 표기·표/JSON 출력 단위 테스트, 임시 `PITWALL_HOME`과 실제 서버(무작위 포트, claude 대신 셸)로 sessions/spawn/wait(태그→id 바뀜)/send/stop/tail 통합 테스트, 서버 없음·토큰 틀림 종료 코드.
  - 완료 기준: 한 에이전트가 CLI로 작업자 두 개를 띄우고 "대기/완료"를 기다린 뒤 결과를 읽을 수 있고, 그 과정이 앱 보드에 그대로 보인다.
- **M6.5 외부 작업 도구 연동 (선택, #37, #38, #39)**
  - **M6.5-1 연결된 계정 (#37)**: 설정 → 연결된 계정에서 GitHub·GitLab·Jira를 연결·확인·해제한다. GitHub은 이미 로그인된 `gh`를 쓰고(GitHub Enterprise 포함, `gh`에 로그인된 호스트마다 한 줄), GitLab·Jira(Cloud/Server·DC)는 주소와 토큰을 받아 토큰은 Windows 자격 증명 관리자에 둔다. Jira Server는 PAT만 받는다. 만료된 토큰은 [토큰 바꾸기](같은 사용자만). 외부 접속·보안 규칙은 7.3, API는 6.1, 화면은 spec 6장.
    - 성능: 연결이 없으면 외부 요청 0번. 서버 시작 때 `accounts.json`만 읽는다. 타이머·폴링 없음. 앱 상태는 설정 창이 열려 있을 때만 둔다(`BoardController`에 넣지 않는다).
    - 완료 기준: 연결·확인·해제가 앱에서 끝나고, 연결이 없을 때 서버 시작 시 외부 요청·`gh` 실행이 0번(테스트), `pitwall hook` 실행 시간 증가 5ms 이하(측정, 13장).
  - **M6.5-2 이슈에서 시작 (#38)**: 프로젝트 저장소의 열린 이슈(GitHub `gh issue list`, GitLab `/projects/:id/issues`, Jira JQL) → [worktree에서 시작](브랜치 `issue-<key>-<slug>`, 첫 지시에 이슈 제목·본문). 프로젝트 ↔ 계정은 `origin` 호스트로 자동 연결, Jira는 프로젝트 키를 고른다. 화면을 열 때만 한 페이지(최대 50개).
    - **2026-12-04 화면** (목업 `docs/mockups/github-pr.html` ⑤): GitHub·GitLab은 따로 화면을 만들지 않고 **새 세션 창**에 [빈 작업 | 이슈에서] 세그먼트를 둔다. Jira는 이미 Jira 화면의 [worktree에서 시작]이 있어 여기 넣지 않는다. [이슈에서]는 프로젝트 `origin` 호스트에 맞는 연결된 계정이 있을 때만 보인다. 거르기 칩 [나에게 할당](기본) [전체 열림], 번호·제목 찾기(받은 50개 안에서), ↻. 줄: 번호, 제목, 라벨, 경과·댓글 수, 이미 그 이슈 브랜치(`issue-<번호>-…`)의 세션이 있으면 "세션 있음". 고르면 아래에 첫 지시 미리보기(고칠 수 있다: "GitHub 이슈 #<번호>를 해결해 줘: <제목>" + 본문 앞 1000자). [시작] = 새 worktree + 브랜치 `issue-<번호>-<slug>`(Jira와 같은 slug 규칙). 목록은 창을 열 때와 ↻ 때만 받는다.
  - **M6.5-J1 Jira 알림** (spec `docs/superpowers/specs/2026-12-02-jira-workspace-design.md` 4장): 나에게 새로 할당된 이슈(담당자가 나로 바뀜 또는 나에게 할당된 채 만들어짐)와 댓글 멘션을 Windows 알림으로 알리고, 상단 바 [◆ Jira] 버튼·Jira 화면(알림 목록)에 안 읽은 수를 단다(크게 보기 오른쪽 [Jira] 탭은 2026-12-04에 없앰). 내가 한 행동, 설명의 멘션은 알리지 않는다. 처음 연결할 때는 예전 일을 알리지 않는다. 한 번 확인에서 2개 이상이면 토스트 하나로 묶는다. 알림을 누르면 Jira 화면이 열린다. 목록이 실제로 보일 때 모두 읽음. 2단계(M6.5-J2 큰 화면)는 같은 화면을 키운다.
    - 완료 기준: 가짜 Jira로 할당·멘션 끝-끝, 앱이 꺼져 있으면 확인 0번, 다시 켜도 중복 없음(테스트). 사용자 Jira에서 할당·멘션을 한 번씩 해 보고 간격 안에 알림이 오는지(수동).
  - **M6.5-J2 Jira 작업 공간** (spec 같은 파일 5장, 목업 `docs/mockups/jira-workspace.html`, 계획 `docs/superpowers/plans/2026-12-02-jira-workspace-j2-plan.md`): 상단 바 [◆ Jira]를 왼쪽(알림·내 이슈[담당·등록·멘션·지켜보기]·Jira 즐겨찾기) / 가운데(한 줄 머리 줄[검색·[필터] 창·`{}` JQL]·이슈 표, 2026-12-03. 저장한 필터는 [필터] 창 맨 위 목록과 맨 아래 [＋ 지금 조건 저장], 2026-12-04) / 오른쪽(상세·댓글) 작업 공간으로 키운다. 상세에서 **상태 바꾸기와 댓글(@멘션)**을 한다. 알림 화면은 날짜 묶기·거르기·하나씩 읽음·숨기기로 바꾸고, 보이기만 해서는 읽음이 되지 않는다. 크게 보기 오른쪽 패널에는 Jira 탭을 두지 않는다(2026-12-04, 큰 화면과 겹친다).
    - 성능: 화면이 열려 있을 때만 요청·상태(`JiraWorkspaceController`는 화면과 함께 버림), 자동 새로고침 없음, 50개씩·보이는 줄만, 아바타 이미지 받지 않음.
    - 완료 기준: 가짜 Jira로 목록·페이지·필터·JQL 오류·상세·상태 바꾸기·멘션 댓글 끝-끝(테스트), 쓰기 시간 초과 때 재시도 0번(테스트), 화면을 닫으면 Jira 요청 0번(테스트). 사용자 Jira에서 담당·등록 목록, 상태 한 번 바꾸기, 멘션 댓글 한 번(받는 사람에게 Jira 알림이 가는지)(수동).
  - **M6.5-J3 Jira 쉽게 쓰기** (spec `docs/superpowers/specs/2026-12-02-jira-easy-design.md`, 목업 `docs/mockups/jira-easy.html`): 이슈가 많고 복잡하다는 불만에 맞춰 "할 일부터" 보이게 한다. **내 할 일**(Jira 화면 첫 화면): 진행 중 / 확인 필요 / 할 일을 나란히 세 칸, 칸마다 따로 스크롤·20개씩, 완료 숨김. **빠른 보기 칩**: 기한 지남·오래 안 움직임·이번 스프린트·멈춘 이슈·담당자 없음·최근 본 것·에픽별 묶기([필터] 창 안, 켠 것만 머리 줄 아래 칩). **세션 연결**: 브랜치 `issue-<KEY>-…` 세션 상태를 카드·목록·상세에 보이고 누르면 연다. **팀 현황**(PM·PL): 보드 하나(스크럼은 진행 중 스프린트, 칸반은 보드 필터의 열린 이슈+최근 2주 완료)를 서버가 최대 500개만 세어 숫자 칸·팀원별 진행·먼저 챙길 이슈 20을 준다. **담당자 바꾸기**(쓰기 세 번째, 사람 지정만). "멈춘 이슈"는 플래그(Flagged 필드)와 사용자가 고른 "멈춤으로 볼 상태"만 센다(짐작하지 않음). Jira 화면에서는 앱 사이드바 자리에 Jira 메뉴가 들어가 사이드바가 하나가 되고, 들어가는 곳은 사이드바 맨 위 `[세션 · 대시보드 · Jira]`(상단 바 두 버튼은 뺀다, `feat/sidebar-refresh` 뒤 따로 한 브랜치).
    - 메뉴 "팀"의 보드 줄마다 [×](툴팁 "빼기")가 있어 보드 고르기 창([＋ 보드])을 열지 않고 뺀다. 보던 보드를 빼면([×]든 창에서 풀든) 그 팀 현황을 남기지 않고 내 할 일로 돌아간다. 알림 화면에는 [모두 읽음] 옆에 [모두 지우기]가 있어 지금 거르기(전체·할당·멘션)로 보이는 알림을 한 요청으로 숨긴다(줄의 [숨기기]와 같다).
    - 성능: 내 할 일은 JQL 2~3번(각 20개), 알림·세션 연결은 요청 0번. 팀 현황은 고를 때·↻ 때만, 필드 최소·최대 5페이지. 보드 목록·플래그 필드 30분 캐시. 화면을 닫으면 결과를 버린다.
    - 완료 기준: 가짜 Jira로 내 할 일 세 칸·빠른 보기·팀 현황(스크럼·칸반·too_many·스프린트 없음)·담당자 바꾸기 끝-끝(테스트), 담당자 쓰기 시간 초과 때 재시도 0번(테스트). 사용자 Jira에서 담당자 한 번 바꾸기, 플래그 이슈가 멈춤으로 잡히는지, 스크럼·칸반 보드 하나씩(수동).
  - **M6.5-3 PR/MR 초안과 CI (#39)**: worktree의 커밋으로 PR(GitHub)·MR(GitLab) 초안(제목·본문 미리보기 후 사용자가 보냄), 실패한 CI job 로그 끝부분을 에이전트에게 보내기(사용자가 누를 때만). Jira는 해당 없음.
    - **2026-12-04 화면** (목업 `docs/mockups/github-pr.html` ①~④, 사용자 승인): 별도 화면 없이 크게 보기 **아래 정보 줄 오른쪽 끝**에 PR 칸을 둔다. 세션 = worktree = 브랜치라 PR은 그 세션에 붙는다. 프로젝트 `origin`이 연결된 GitHub·GitLab 계정의 호스트가 아니면 칸이 없다(요청 0번).
      - **PR 없음**: 브랜치가 기본 브랜치가 아니고 기본 브랜치보다 앞선 커밋이 있으면 [PR 만들기](GitLab은 [MR 만들기]). 커밋이 없으면 아무것도 없다.
      - **초안 창**: 브랜치 → 대상 브랜치(기본: 저장소 기본 브랜치, 고를 수 있다), 제목(브랜치가 `issue-<번호>-…`면 이슈 제목, 아니면 첫 커밋 제목), 본문(`Closes #<번호>`(이슈 브랜치일 때) + 커밋 제목 목록), "초안으로"(기본 켬). 아래 줄에 "커밋 N개 · 푸시 안 됨/됨". [푸시하고 올리기](이미 푸시됐으면 [올리기]). 반드시 이 창을 거친다. 자동으로 만들거나 올리지 않는다.
      - **푸시** (사용자 결정 2026-12-04 "너가 추천하는걸로"): 버튼을 눌렀을 때만 서버가 그 worktree에서 `git push -u origin <브랜치>`를 한 번 실행한다. 인증은 사용자 git 설정(자격 증명 관리자·`gh` 로그인)을 그대로 쓰고 pitwall은 토큰을 넣지 않는다. `--force`류는 어떤 경우에도 쓰지 않는다. 거절(원격이 앞섬)·인증 실패·push hook 실패면 창 안 한 줄로 알리고 PR을 만들지 않는다. 다시 보내지 않는다.
      - **PR 있음**: 칩 `#<번호>`, 초안이면 "초안", CI가 있으면 `CI` 상태(진행 중 / 통과 / 실패, 실패면 칩이 빨강). CI가 없는 저장소(체크·파이프라인 0개)는 CI 칸 없이 번호만. 닫힌·합쳐진 PR은 칩에 "합쳐짐"/"닫힘"을 보이고 [PR 만들기]는 다시 나오지 않는다.
      - **새로 확인**: 크게 보기에서 그 탭을 열 때(같은 탭은 1분 안에 다시 묻지 않는다)와 칩 옆 ↻를 누를 때만. 타이머·자동 새로고침 없음(CI 진행 중이어도, 사용자 결정 2026-12-04).
      - **CI 실패 상자**: 실패 칩을 누르면 정보 줄 위에 상자: PR 제목·번호·브랜치, ↻, [브라우저로 열기], job 목록(상태·이름·걸린 시간, 실패 먼저), 고른 실패 job의 로그 끝 80줄(4,000자까지, ANSI 제거), [세션에 보내기]. [세션에 보내기]는 그 세션 터미널에 "CI가 실패했어. 고쳐 줘 (<job 이름>)" + 로그를 붙여 넣고 Enter까지 보낸다(이미지 붙여넣기와 같은 PTY 입력 경로). 누를 때만, 한 번.
      - **요청** [확인 필요: 구현 전에 `gh` 매뉴얼·GitLab API 문서로 필드 이름을 다시 본다]: GitHub은 `gh`만(7.3) — PR 찾기 `gh pr list --head <브랜치> --state all --json number,title,state,isDraft,url --limit 1`, 만들기 `gh pr create --draft --base --head --title --body-file -`, 체크 `gh pr checks <번호> --json name,state,bucket,link`, 로그 `gh run view <run id> --log-failed`. GitLab은 등록된 `base_url`로만 — MR 찾기 `GET /projects/:id/merge_requests?source_branch=`, 만들기 `POST /projects/:id/merge_requests`(초안은 제목 앞 `Draft: `), 파이프라인 job `GET /projects/:id/pipelines/:pid/jobs`, 로그 `GET /projects/:id/jobs/:job_id/trace`(끝부분만 남긴다). 프로젝트 `:id`는 `origin` 경로를 URL 인코딩해 쓴다.
      - **제한**: 7.3 제한(5초 연결, 10초 전체, 256 KiB)을 따르고 로그만 1 MiB까지 받아 끝 80줄만 남긴다. PR 본문·로그는 서버 로그에 남기지 않는다. 쓰기(푸시, PR/MR 만들기)는 사용자가 누를 때 한 번만 보내고 다시 보내지 않는다(시간 초과면 "결과를 모름"으로 알리고 PR 찾기만 다시 한다).
      - 완료 기준: 가짜 `gh`·가짜 GitLab으로 PR/MR 찾기·만들기·체크·로그 끝-끝, 연결 없음·`origin`이 다른 호스트면 요청 0번, 탭을 열지 않으면 요청 0번(테스트). CI 없는 저장소에서 칩에 번호만. 사용자 저장소 하나에서 초안 PR을 실제로 한 번 올려 본다(수동).
  - 완료 기준(전체): 연결한 사용자가 이슈 → worktree 세션 → PR/MR 초안까지 앱 안에서 끝낸다. 연결하지 않은 사용자에게는 다른 기능이 그대로 동작한다.

- **M6.6 앱 안 업데이트와 이미지 붙여넣기 (사용자 요청, 2026-12-01)**
  - **이미지 붙여넣기** (앱 터미널, `TerminalPane`): Windows용 Claude Code의 "클립보드 이미지 붙여넣기" 키는 `Alt+V`다(공식 문서 interactive-mode "General controls": "`Alt+V` (Windows and WSL) — Paste image from clipboard"). Claude Code가 OS 클립보드에서 이미지를 직접 읽으므로 앱은 키만 넘긴다.
    - `Alt+V`: PTY에 `ESC v`(`\x1bv`, VT의 Alt+글자 표기)를 보낸다. 클립보드를 앱이 읽지 않는다.
    - `Ctrl+V`: 클립보드에 텍스트가 있으면 지금처럼 텍스트 붙여넣기. 텍스트가 없으면(이미지만 있는 경우 등) `Alt+V`와 같이 `\x1bv`를 보낸다. 다른 터미널(Windows Terminal)에서 Ctrl+V로 이미지를 붙이던 습관을 그대로 쓰게 한다.
    - `Ctrl+Shift+V`: 텍스트 붙여넣기만(텍스트가 없으면 아무것도 하지 않는다).
    - `Shift+Insert`: `Ctrl+V`와 같다(텍스트가 있으면 텍스트, 없으면 `\x1bv`). Windows Terminal에서 `Shift+Insert`는 `Ctrl+V`와 같은 붙여넣기다.
    - 끝난 세션·끊김(`readOnly`)이면 아무것도 보내지 않는다. 키 안내 문구에 "이미지 Alt+V"를 더한다.
  - **파일 끌어다 놓기** (앱 터미널, 2026-12-02 사용자 요청 "claude code에서는 파일 끌어서 놔두면 경로 자동 입력, pitwall에서 켠 claude code는 안 돼", 13장): 탐색기 등에서 파일·폴더를 끌어 터미널 칸에 놓으면 그 경로를 입력한다. Windows Terminal과 같다: 경로에 공백이 있으면 큰따옴표로 감싸고, 여러 개면 공백 하나로 잇는다(`dropText`). Claude Code가 그 경로를 받아 파일·이미지로 다룬다. 앱은 파일을 읽지 않는다.
    - 런너: **Flutter 화면 자식 창**과 최상위 창 둘 다에 `DragAcceptFiles`. 자식 창은 Flutter 엔진의 창이라 `SetWindowSubclass`로 `WM_DROPFILES`만 가로챈다(나머지 메시지는 그대로 엔진에). 처음에는 최상위 창에만 걸었는데, Windows는 마우스 아래 창(Flutter 자식 창)이 파일을 받지 않으면 부모로 올려 보내지 않고 금지 커서를 보였다(2026-12-02 사용자 확인 "마우스가 금지 표시로 바뀌고 파일 안 넣어져", 13장). `WM_DROPFILES`에서 `DragQueryFileW`로 경로들, `DragQueryPoint`로 놓은 자리(받은 창의 클라이언트 좌표. 자식 창은 최상위 창 클라이언트 (0,0)부터 덮으므로 어느 쪽이든 Flutter 화면 물리 픽셀)를 읽고 `DragFinish`. 채널 `pitwall/window`로 `filesDropped {paths, x, y}`. 플러그인(`desktop_drop` 등)은 쓰지 않는다(13장 2026-11-30 알림과 같은 이유).
    - 앱: `WindowChrome`이 받아 `terminalDropTargets`(`app/lib/ui/file_drop.dart`)에 넘긴다. 물리 픽셀을 dpr로 나눠 논리 좌표로 바꾸고, 그 자리를 덮는 **보이는 터미널 칸 하나**에 붙여넣기로 넣는다(`Terminal.paste`, 붙여넣기 모드면 괄호 붙여넣기). 넣은 칸이 포커스를 갖는다. 터미널이 아닌 곳(사이드바·상단 바)이나 끝난 세션·끊김(`readOnly`) 칸에 놓으면 아무것도 하지 않는다.
    - 한계: 앱을 관리자 권한으로 실행하면 Windows(UIPI)가 일반 권한 탐색기의 끌어 놓기를 막는다. 끄는 동안 놓일 칸을 미리 보여 주지는 않는다(`WM_DROPFILES`는 놓을 때만 온다).
    - [확인 필요 → 수동 시나리오] ConPTY를 거친 `\x1bv`를 Claude Code가 Alt+V로 받는지는 문서에 바이트 수준 설명이 없다. 설치본에서 이미지를 복사한 뒤 Ctrl+V·Alt+V로 `[Image #1]`이 생기는지 본다. 안 되면 이 항목을 고친다.
  - **경로 Ctrl+클릭 (앱 터미널, 2026-12-04 사용자 요청 "파일 위치 줄 때 ctrl + click 하면 그 폴더 켜지게")**: Orca·VS Code 터미널처럼 `Ctrl`을 누른 채 터미널 글자 위의 경로를 누르면 연다. 앱 단축키가 아니라 마우스 동작이다(키는 그대로 터미널로 간다, 13장 2026-12-01).
    - 보이기: `Ctrl`을 누른 채 마우스가 경로 위에 있으면 그 경로에 밑줄(`TerminalController.underline`)과 손가락 커서. `Ctrl`을 떼거나 벗어나면 지운다. `Ctrl` 없는 누르기·끌어 선택은 지금 그대로다.
    - 경로 찾기(`app/lib/ui/terminal_links.dart`, 순수 함수): 누른 칸의 줄 글자에서 공백·따옴표·괄호·`|`·`<>`·`,;`과 상자 그리기 문자(`U+2300`~`U+25FF`, Claude Code 화면 테두리)를 경계로 한 조각을 잡는다. 끝의 `.,:;!?`와 `:줄`·`:줄:칸`은 떼고 본다(밑줄은 `:줄`까지). 절대 경로는 드라이브 경로(`C:\…`, `C:/…`)만, 그 밖은 그 세션 `workspace` 기준 상대 경로로 본다. `.`·`..`을 풀고 구분자는 `\`로 바꾼다. UNC(`\\서버\…`)·`/`로 시작·`~`는 보지 않는다. 그 경로가 **실제로 있을 때만** 링크다(없으면 아무 일 없음).
    - 열기: 폴더면 `explorer.exe <폴더>`, 파일이면 그 파일이 있는 폴더를 열고 파일을 고른다(`explorer.exe /select, <파일>`). 파일을 기본 앱으로 **실행하지 않는다**(터미널 출력은 믿을 수 없는 글자라 실행 위험). 실행은 한 함수(`explorerLauncher`)로 모아 테스트에서 바꿔 끼운다. Windows가 아니면 아무 일 없음.
    - 범위 밖: 공백이 든 경로(따옴표 없이 찍힌 `C:\Program Files\…`), 줄바꿈으로 두 줄에 걸친 경로, URL(`http…`). 끝난 세션(읽기 전용) 터미널에서도 연다.
  - **줄바꿈 `Shift+Enter` (2026-12-01)**: 앱 터미널에서 `Shift+Enter`가 줄바꿈이 아니라 제출이 됐다(사용자 보고). xterm 패키지는 `Shift+Enter`를 `\x1b[13;2u`로 보낸다. Claude Code 공식 문서(code.claude.com/docs/en/interactive-mode "Multiline input", terminal-config)는 "Enter는 제출, 제출하지 않고 줄을 바꾸려면 `Ctrl+J`를 누르거나 `\` 뒤에 Enter. 둘 다 설정 없이 모든 터미널에서 된다"고 한다. 그래서 `TerminalPane`이 `Shift+Enter`(Shift만, 숫자패드 Enter 포함, 키 반복도)를 먼저 받아 PTY에 `Ctrl+J`와 같은 LF(`\n`, 0x0A)를 보내고 키를 삼킨다. 그냥 `Enter`는 그대로(CR). 끝난 세션·끊김(`readOnly`)이면 아무것도 보내지 않는다. 키 안내 문구는 "줄바꿈 Shift+Enter · 복사 Ctrl+Shift+C · 붙여넣기 Ctrl+V · 이미지 Alt+V · Ctrl+C는 claude 중단 키"로 바꾼다("Ctrl+C는 claude로 보냅니다"가 Ctrl+C로 제출한다는 뜻으로 읽혔다).
  - **앱 안 업데이트**: 새 릴리스가 있으면 앱이 알려 주고, 사용자가 누르면 설치 스크립트로 새 버전을 설치한 뒤 앱을 다시 켠다. 자동 설치는 하지 않는다(누를 때만).
    - **앱 버전**: `app/lib/update/version.dart`의 상수 `appVersion`. `app/pubspec.yaml`의 `version`(`+빌드 번호` 앞)과 `Cargo.toml` `[workspace.package] version`과 같아야 하고 테스트가 셋을 맞춘다. 릴리스 때 세 곳을 함께 올린다.
    - **확인**: `GET https://api.github.com/repos/lima1016/pitwall/releases/latest`(초안·사전 릴리스 제외). 그래서 릴리스 워크플로는 사전 릴리스로 올리지 않는다(v0.2.1부터 정식 릴리스), 헤더 `User-Agent: pitwall-app`, `Accept: application/vnd.github+json`, 시간 제한 10초. 토큰·사용자 정보·설치 정보는 보내지 않는다. 응답의 `tag_name`이 정확히 `v<정수>.<정수>.<정수>`이고 자산 `pitwall-windows-x64.zip`이 있고 `appVersion`보다 높을 때만 "새 버전 있음". 그 밖(형식 다름, 자산 없음, 네트워크 오류, 200 아님, JSON 깨짐)은 "확인 실패" 또는 "최신"으로 조용히 끝난다. 응답 본문은 화면·로그에 내지 않는다.
    - **언제**: 설정 `update_check`(`app_settings.json`, bool, 기본 true)가 켜져 있으면 앱 시작 5초 뒤 한 번, 그 뒤 앱이 켜져 있는 동안 6시간마다 한 번. 타이머는 하나만 두고(다음 확인 때까지 하는 일이 없다), 확인할 때마다 연결을 새로 열고 끝나면 닫는다. 새 버전을 이미 찾았으면 더 묻지 않는다. 꺼져 있으면 앱은 스스로 외부에 접속하지 않는다. 설정 창의 [지금 확인]은 설정과 상관없이 누를 때 한 번 확인한다.
    - **화면**: 설정 창 "일반" 아래 "업데이트" 줄들 — 현재 버전(mono), "업데이트 자동 확인" 켬/끔(Segmented [켬] [끔], 바로 저장), 상태 한 줄(확인 중… / 최신 버전입니다 / vX.Y.Z를 설치할 수 있습니다 / 확인하지 못했습니다)과 [지금 확인] 또는 [업데이트]. 새 버전이 있고 설치할 수 있으면(아래) 상단 바 설정(⚙) 왼쪽에 `brand` 알약 "vX.Y.Z 업데이트"(누르면 아래 확인창, 좁으면 아이콘만). 설치할 수 없으면 알약은 없고 설정 창에만 보인다.
    - **설치할 수 있는 경우**: 앱 exe 폴더에 `pitwall.exe`와 `uninstall.ps1`(install.ps1이 만든다)이 함께 있을 때만. 아니면(개발 빌드, zip을 손으로 푼 경우) [업데이트]는 비활성이고 "설치 스크립트로 설치한 경우에만 앱에서 업데이트할 수 있습니다".
    - **확인창** (→ 2026-12-02: 내려받은 뒤 [다시 시작해서 업데이트]를 누를 때 뜬다, M6.8 "준비와 적용 나누기"): "pitwall을 닫고 vX.Y.Z를 설치합니다. 설치 창이 열리고 끝나면 pitwall이 다시 켜집니다." 서버의 살아 있는 owned 세션(7.2 "세션 보호"와 같은 기준, 보드 상태로 센다)이 N개면 "실행 중인 세션 N개가 끝납니다"를 `bad` 색으로 더한다. [업데이트] [취소].
    - **실행**: `cmd.exe /c start "pitwall update" powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/lima1016/pitwall/<tag>/install.ps1 | iex"`(셸 인자는 고정 문자열 + 위 형식 검사를 통과한 태그뿐). 설치 스크립트는 그 태그의 것을 쓴다(main이 아니다). 환경 변수: `PITWALL_VERSION=<tag>`, `PITWALL_INSTALL_DIR=<앱 exe 폴더>`, `PITWALL_UPDATE=1`. 띄운 뒤 앱은 종료 확인(ExitGuard) 없이 바로 끝난다(사용자가 이미 확인했다). 서버는 install.ps1이 설치 폴더의 프로세스를 끄면서 함께 꺼진다.
    - **install.ps1** `PITWALL_UPDATE=1`(앱 업데이트): `pitwall init`을 건너뛰고(hook 명령은 같은 경로라 다시 쓸 일이 없다), 바탕화면 바로가기는 이미 있을 때만 새로 쓰고(사용자가 지운 것을 되살리지 않는다), 설치가 끝나면 `pitwall_app.exe`를 띄운다. 바로가기를 만든 뒤에는 (업데이트든 새 설치든) `ie4uinit.exe -show`로 Windows 아이콘 캐시를 새로 고친다(같은 exe 경로의 예전 아이콘이 남아 있는 일을 막는다). 실패하면 오류를 보이고 Enter를 기다린다(창이 바로 닫혀 이유를 못 보는 일이 없게). 체크섬 검증은 그대로다.
  - 테스트: 버전 비교·태그 형식, 세 버전 일치, 확인 응답 해석(가짜 HTTP), 자동 확인 끔이면 접속 없음, 설치 가능 판정(임시 폴더), 실행 인자·환경 변수, 설정 창·상단 바 알약 위젯, 터미널 `Alt+V`/`Ctrl+V`(텍스트 있음·없음)/`Ctrl+Shift+V`.
  - 완료 기준: 설치본(v0.2.1+)에서 다음 릴리스가 나오면 앱이 알려 주고, [업데이트] 한 번으로 새 버전이 깔려 다시 켜진다. 앱 터미널에서 이미지를 Claude Code에 붙여넣을 수 있다.

- **M6.7 오래 켜 두기: 메모리·성능·안정성 (사용자 요청, 2026-12-01)**
  - 목표: 하루 종일 켜 두어도 서버·앱 메모리가 "지금까지 연 세션 수"가 아니라 "지금 보는 것"에 비례하고, 앱이나 서버에 오류가 나면 원인이 파일에 남는다. 사용자 보고(13장 "앱 성능 2차"): 0.2.1 설치본이 하루 켜 둔 뒤 CPU 1.71코어·working set 1.3GB.
  - **1. 측정**: `release.yml`의 수동 실행(`workflow_dispatch`)에 입력 `mode`(`release` 기본 / `profile`)를 둔다. `profile`은 `flutter build windows --profile`로 묶어 artifact `pitwall-windows-x64-profile`로만 올리고 릴리스에는 올리지 않는다(이 PC에는 Windows 빌드 도구가 없다). `scripts/measure.ps1`은 `pitwall`·`pitwall_app` 프로세스의 CPU(코어 수로 환산), working set, private bytes를 정한 간격마다 CSV로 남긴다. 전후 숫자는 13장에 적는다.
  - **2. 서버 PTY 정리**: 끝난 PTY는 마지막 화면용 링버퍼만 남는데 지금은 서버가 꺼질 때까지 모두 남는다. (a) 보드에서 세션을 지우면(`DELETE /api/sessions/:id`) 그 세션의 PTY도 지운다. (b) 끝난 PTY는 끝난 순서로 최근 16개까지만 두고 오래된 것부터 지운다. 지운 PTY에 대한 `pty.attach`·`pitwall tail`은 지금의 "PTY 없음"과 같이 다룬다. 살아 있는 PTY는 개수 제한이 없다.
  - **3. `pty.detach`**: 클라이언트 → 서버 `pty.detach { session_id }`는 그 연결에서 그 터미널의 출력 전달을 멈춘다. 모르는 id·attach하지 않은 터미널이면 아무 일도 없다. 다시 `pty.attach`하면 링버퍼부터 다시 온다. 서버는 attach할 때 끝난 전달 작업을 연결의 목록에서 치운다.
    - 앱 `PtyHub`: 터미널 화면이 하나도 남지 않은 지 5초가 지난 tag는 `pty.detach`를 보내고 보관한 출력을 버린다. 5초 안에 다시 붙으면 그대로 쓴다(분할·탭 전환으로 위젯이 떨어졌다 다시 붙는 경우). 타이머는 쓰지 않고, 출력이 올 때(1초에 한 번까지)와 화면이 붙을 때 한꺼번에 훑는다: 출력이 오지 않는 터미널은 비용이 없고, 위젯이 사라진 뒤 남는 타이머도 없다. detach한 tag로 늦게 온 출력은 잡아 두지 않고 버린다. 다시 볼 때는 새로 attach해서 서버 링버퍼로 복원한다. 그래서 안 보는 세션의 출력은 앱으로 오지 않는다.
    - 앱 `PtyHub`는 화면 하나에 한 번에 16KB까지만 넘긴다. 그보다 큰 출력(다시 붙을 때 오는 링버퍼 최대 256KB, 화면을 다시 열 때 보관 출력)은 16KB 조각으로 잘라 이벤트 루프를 한 번씩 돌려 가며(`Timer.run`) 넘기고, 그동안 온 출력은 그 뒤에 붙여 순서를 지킨다. 작은 조각은 앞 조각에 합쳐 한 차례에 16KB까지. 다시 연결되면(화면을 지울 때) 남은 조각은 버리고, 화면을 떼면 그 화면 몫도 버린다. 한 번에 넘기면 터미널 해석(UTF-8·이스케이프·줄 배치)이 UI 스레드의 한 프레임을 수십 ms 막는다. base64·JSON 풀기는 수 ms라 UI 스레드에 둔다(isolate로 옮기면 복사 비용이 비슷하다, 13장 2026-12-01).
    - 웹(`web/src/api/pty.ts`)은 이번에 바꾸지 않는다. 서버는 detach를 보내지 않는 클라이언트도 지금처럼 다룬다.
    - 앱이 세션마다 기억하는 작은 모음도 그 세션이 지워지면 버린다: `PtyHub`의 id → tag(`session.removed`, `/ws`가 다시 열려 목록을 통째로 받을 때 목록에 없는 id), 크게 보기의 닫은 탭(observed), 크게 보기 화면의 칸 GlobalKey와 칸 세션의 마지막 모습(칸이 어느 쪽에서 닫혀도, 칸에 없는 세션). 숫자는 작지만 하루 종일 켜 두면 연 세션 수만큼 쌓였다(13장 2026-12-01).
  - **4. 터미널 스크롤백**: 칸마다 5000줄 → 3000줄. 다시 붙으면 어차피 서버 링버퍼(256KB) 만큼만 복원되고, 넓은 창에서 칸당 메모리가 약 40% 준다.
  - **5. 셸 다시 빌드 줄이기**: `BoardController`에 알림 `shell`을 따로 둔다. 세션 upsert 중 활동 글자(`current_activity`, `last_prompt`, `updated_at`)만 바뀐 것은 `shell`을 울리지 않는다. 상태·이름·브랜치·작업 위치·프로젝트·권한 요청·stale이 바뀌거나, 그 세션이 대기(`needs_permission`/`needs_input`) 상태면(인박스가 `updated_at`을 보인다) 울린다. 세션 이외의 상태(연결, 거르기, 크게 보기, 분할 등)는 지금처럼 둘 다 울린다. 사이드바와 상단 바는 `shell`만 듣는다. 가운데 영역(보드·크게 보기·대시보드)과 크게 보기의 오른쪽 패널·칸 동기화는 `content`(활동 글자만 바뀐 upsert에는 울리지 않고, hook 상태처럼 `shell`이 울리지 않는 화면 변화에는 울린다)를 듣는다. 활동 글자를 보이는 작은 위젯(카드의 활동 줄·시간 줄, 목록 줄의 시간, observed 크게 보기의 현재 활동·마지막 지시)만 `LiveSession`으로 감싸 `activity` 알림(활동만 바뀐 upsert에만 울린다)을 듣고 자기 세션 객체가 바뀌었을 때만 다시 그린다. 그래서 작업 중 hook마다 보드 전체·칸마다 터미널이 다시 빌드되지 않는다(2026-12-01 이전에는 가운데 영역이 전체 알림을 들었다). 오른쪽 패널은 `content`가 울려도 그 프로젝트 세션 줄의 재료(세션 key·작업 위치·상태·중지 가능·중지 중, 지금 세션, 프로젝트 목록)가 같으면 다시 그리지 않는다. 터미널의 레이아웃 뒤 크기 알림 콜백은 한 프레임에 하나만 건다. 보드는 지금처럼 한 번에 다 그린다(세션 수십 개 규모라 나눠 그리기(lazy)는 카드 높이가 제각각인 Wrap 배치를 바꿔야 해서 하지 않았다). hook은 도구를 쓸 때마다 오므로 작업 중에는 대부분이 활동만 바뀐 upsert다. `BoardState.byKey`는 key 색인으로 찾는다(목록이 바뀌면 다시 만든다).
  - **6. 사이드바 시간**: 사이드바 전체를 1초마다 다시 빌드하던 타이머를 없앤다. 인박스의 시간 글자 하나(`AgoText`)가 자기 표시 단위의 다음 경계(1시간 미만은 다음 분, 그 밖은 다음 시)에 맞춰 자기만 다시 그린다. 1분 미만인 글자들은 1초 시계 하나를 같이 듣는다(줄마다 타이머면 위상이 어긋나 줄 수만큼 초당 다시 그린다, 13장 2026-12-02). 화면에서 빠지면 타이머도 멈춘다.
  - **7. 앱 오류 기록**: `FlutterError.onError`와 `PlatformDispatcher.instance.onError`로 잡은 오류를 `%APPDATA%\pitwall\logs\app.log`에 한 줄 머리(시각·종류·메시지 앞 500자)와 스택으로 남긴다. 1MB를 넘으면 `app.log.1` 하나로 돌린다. 프롬프트·터미널 내용은 일부러 넣지 않는다. 쓰기에 실패해도 앱은 계속 돈다. 기존 처리(디버그 콘솔 출력)는 그대로 부른다. 같은 오류(종류·메시지·스택이 같음)가 1분 안에 다시 나면 쓰지 않고 세었다가 다음 다른 오류 앞(또는 종료 전 flush)에 "repeated N more time(s)" 한 줄로 남기고, 1분마다 30줄까지만 쓴다(넘친 개수는 다음 1분 첫 줄 `[dropped]`). 파일 쓰기는 UI 스레드를 막지 않게 모아서 비동기로 하고(파일마다 flush 하지 않는다), 기록 함수는 어떤 경우에도 던지지 않는다(13장 2026-12-01).
  - **8. 서버 로그 파일**: `pitwall serve`는 stderr와 함께 `<pitwall_home>/logs/server.log`(기본 `~/.pitwall/logs/server.log`)에 쓴다. 새 의존성 없이 `tracing_subscriber` writer로 붙이고, 5MB를 넘으면 `server.log.1` 하나로 돌린다. 패닉 훅이 패닉 메시지와 위치를 같은 로그에 `error`로 남긴다. 로그 수준 기본 `info`, `RUST_LOG`로 바꾼다. 프롬프트·도구 입력은 지금처럼 남기지 않는다. 로그 파일을 열 수 없으면 stderr만 쓴다.
  - **9. 오래 켜 두기 테스트**: Rust: 끝난 PTY가 상한(테스트는 작은 값)을 넘지 않고 오래된 것부터 빠짐, 세션을 지우면 PTY도 없음, `pty.detach` 뒤에는 출력이 오지 않고 다시 attach하면 링버퍼가 옴(서버 끝-끝), 로그 회전. Dart: 터미널을 붙였다 떼기를 반복해도 `PtyHub` 항목·보관 바이트가 0으로 돌아오고 attach마다 detach가 한 번씩 나감, 5초 안에 다시 붙으면 detach 없음(가짜 시계), 활동만 바뀐 upsert에 `shell`이 울리지 않음, `AgoText`는 경계마다 한 번 다시 그리고 dispose 뒤 타이머가 없음, 오류 로그 회전.
  - 완료 기준: 위 테스트와 게이트 통과. profile 빌드로 "세션 20개 열고 닫기 + 1시간 켜 두기" 전후 숫자를 13장에 남긴다(측정은 설치본에서 사람이 한다).
- **M6.9 대시보드 개편: 토큰·비용을 빼고 디스크 정리, worktree 정리, pitwall 상태 (사용자 요청, 2026-12-01)**
  - 대시보드 구성이 바뀐다 (앱만): 토큰·비용 표시(총 토큰·총 비용 타일, 모델별 사용량, 프로젝트별 토큰, 프로젝트 상세)를 모두 뺀다. 남는 것은 위에서부터 **큰 숫자 타일 4개**(지울 수 있음 = 체크한 항목의 지울 수 있는 크기와 파일 수, 디스크 사용 = 다섯 항목 전체 크기, 메모리 = 앱+서버 합과 각각, 터미널 = 살아 있는 PTY 수와 끝난 수·켜진 시간) → **[디스크] 패널**이다(2026-12-01 사용자 피드백 개편, 결정 기록). 세션 수(입력 대기 · 작업 중 · 완료)는 대시보드가 아니라 상단 바 숫자 칩으로 옮긴다(8.1 상단 바, `feat/ui-layout-tidy` 뒤에 넣는다). worktree 목록은 대시보드가 아니라 "전체 세션" 보드의 오른쪽 worktree 패널(M6.1)에서 본다(같은 순서로 넣는다). 앱은 대시보드에서 `GET /api/projects/:id/usage`를 더는 부르지 않는다. 서버의 `usage.rs`와 사용량 API, 웹 대시보드는 그대로 둔다(웹을 어떻게 할지는 M7 메모). (→ 2026-12-02 웹과 서버 사용량 API·`usage.rs`도 지웠다, 13장) 이 항목이 M5.4·M6.0의 앱 대시보드 배치 규칙을 대신한다.
  - 왜: Claude Code를 오래 쓰면 `~/.claude`와 `%TEMP%`에 기록·임시 파일이 쌓여 디스크를 먹고 PC가 느려진다(사용자 보고). 대시보드에서 크기를 보고 지우게 한다. 같은 패널에 다 쓴 worktree 정리와 pitwall 자신의 무게(오래 켜 두기 목표, M6.7)를 보여 준다.
  - 하지 않는 것: 폴더 자체를 지우지 않는다(폴더 안 파일만). 사용자가 경로를 입력해 지우게 하지 않는다. 자동·주기 정리를 하지 않는다(누를 때만). `memory/`, `settings.json`, `plugins/`, 로그인 정보, `history.jsonl`은 건드리지 않는다. 휴지통으로 옮기지 않고 바로 지운다(용량 확보가 목적, 확인 창에서 알린다). 웹(`web/`)은 이번 범위 밖이다(앱만).
  - 가벼움: 계속 도는 타이머·감시가 없다. 크기 재기는 대시보드를 열거나 [새로고침]를 누를 때만 서버의 blocking 작업으로 한다. 한 번에 하나의 재기/정리만 돈다(겹치면 409). 폴더는 항목마다 한 번만 돌고 1/3/5일 셈을 함께 낸다. 앱은 기간을 바꿀 때 서버를 다시 부르지 않는다. 파일 크기·수정 시각·속성은 폴더 목록을 읽을 때 같이 온 값(`DirEntry::metadata`)을 쓰고 파일마다 따로 열지 않는다(2026-12-02, 결정 기록).
  - **디스크 항목** (서버가 위치를 정한다. `~/.claude`는 `CLAUDE_CONFIG_DIR`가 있으면 그 폴더, `%TEMP%`는 서버의 `std::env::temp_dir()`):
    | id | 위치 | 지우는 것 | 보호 |
    |---|---|---|---|
    | `claude_cache` | `~/.claude/{paste-cache, shell-snapshots, debug, image-cache, todos, statsig, logs}` | 안의 파일 | 기간 |
    | `claude_checkpoints` | `~/.claude/file-history/<session_id>/` | 세션 폴더 안의 파일 | 기간 + 세션 보호 |
    | `claude_transcripts` | `~/.claude/projects/<프로젝트>/<session_id>.jsonl`, 같은 이름의 `<session_id>/` 폴더 안 파일(subagents, tool-results) | 파일 | 기간 + 세션 보호. `memory/`는 목록에도 넣지 않는다 |
    | `temp` | `%TEMP%` 아래 전체 | 파일, 그 뒤 비게 된 하위 폴더 | 기간 |
    | `pitwall_backups` | `settings.json.pitwall-backup-*` (`pitwall init`이 만든 것) | 가장 최근 3개를 뺀 나머지 | 개수 |
    - 폴더 목록은 공식 문서(code.claude.com/docs/en/claude-directory, "Cleaned up automatically")가 Claude Code가 스스로 지우는 것으로 적은 경로만 고른다. 파일 이름과 수정 시각만 보고 내용은 읽지 않는다. `plans/`, `tasks/`, `uploads/`, `backups/`, `cache/`, `telemetry/`, `plugins/`는 넣지 않는다.
    - `claude_cache`는 기간만 본다(세션 id로 거르지 않는다). N일 넘게 살아 있는 세션의 셸 스냅샷이 지워질 수 있지만, Claude Code가 정상 종료 때 스스로 지우는 파일이라 다시 만들어진다(빌더 판단, 2026-12-01).
    - 기간: 수정 시각이 N일보다 오래된 파일만 지운다. N은 1(기본)/3/5 중 고른다(2026-12-01 사용자 결정, 처음 7/14/30에서 바꿈). 기간은 재기 요청마다 넘기고 저장하지 않는다.
    - 세션 보호: 세션 id(`<session_id>.jsonl`의 파일 이름, `file-history/<session_id>`의 폴더 이름)가 다음 중 하나면 기간과 상관없이 남긴다. ① 보드에 끝나지 않은 세션으로 있다 ② M6.3 `sessions.json` 기록에 `session_id`로 있다(`Restore::known_session_ids`, 서버 시작 때 목록이 아니라 파일 전체. 이번 실행에서 끝난 owned 세션도 포함. 복원 기능이 꺼져 있으면 빈 목록) ③ 수정 시각이 기간 안이다.
    - 사용 중: 지우다가 실패하면(Windows에서 다른 프로세스가 연 파일, 권한 없음) 그 파일은 건너뛰고 셈만 한다. 다시 시도하지 않는다.
    - `%TEMP%` 확인: 서버가 받은 `temp_dir()`이 드라이브 루트, 홈과 같거나 홈의 상위, 마지막 이름에 `temp`·`tmp`가 없는 폴더면 `temp` 줄은 `root: null`·0으로 두고 지우지 않는다(환경 변수가 잘못돼 넓은 폴더를 가리킬 때를 막는다, 리뷰 2026-12-01).
    - 안전: 심볼릭 링크·정션·재분석 지점은 따라가지도 지우지도 않는다(링크 자체도 남긴다). 지우기 직전에 대상의 정규화된 경로가 그 항목의 루트 아래인지 다시 확인한다. 각 항목 루트 폴더 자체는 지우지 않는다.
  - **worktree 정리**: 대시보드에 두지 않는다(2026-12-01 사용자 피드백, 결정 기록). "전체 세션"·프로젝트 보드의 오른쪽 worktree 패널(크게 보기의 M6.1 패널을 세션 없이, [worktree]만. 머리의 프로젝트 고르기는 2026-12-02에 없애고 "전체 세션"은 모든 프로젝트를 묶어 보인다, M6.1 "모든 프로젝트 보기")에서 보고 M6.1 [main에 합치기]·[정리]로 지운다. 따로 목록 API를 두지 않는다(M6.1 git 요약을 쓴다).
  - **pitwall 상태**: 서버 가동 시간, PID, 세션 수(살아 있음/끝남), PTY 수(살아 있음/끝남)와 링버퍼 합계 바이트, 앱 메모리(`ProcessInfo.currentRss`)와 서버 메모리. 서버 메모리는 새 Rust 의존성 없이 앱 runner 채널(`pitwall/desktop`)에 `processMemory {pid}` 메서드를 더해 얻는다(`OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION)` + `GetProcessMemoryInfo`의 `WorkingSetSize`, `processImageName`과 같은 방식). 앱은 콘솔 프로그램(`tasklist`)을 부르지 않는다(7.2 "자식 프로세스 창"). PID는 `runtime.json`의 값이고, 대시보드를 열 때와 [새로고침] 때만 부른다. 실패하면 "알 수 없음".
  - API (모두 토큰·Origin 검사 안, 6.1):
    - `GET /api/maintenance/disk?days=1` → `{ days, items: [{ id, root, total_bytes, total_files, removable_bytes, removable_files, protected_files, by_days: [{ days, removable_bytes, removable_files, protected_files }] }] }`. 루트가 없으면 0으로 채운 줄. `removable_*`·`protected_files`는 요청한 `days` 값이고, `by_days`는 1/3/5일 순서로 셋 다 있다. 앱은 `by_days`가 없는 줄이 있으면(옛 서버) 기간을 바꿀 때 다시 부른다.
    - `POST /api/maintenance/disk/clean` `{ ids: [...], days }` → `{ removed_files, removed_bytes, skipped_in_use, skipped_protected }`. 지우는 대상은 서버가 그 자리에서 다시 고른다(재기 결과를 믿지 않는다).
    - worktree 지우기는 새 API를 두지 않고 M6.1의 `POST /api/projects/:id/worktrees/remove`를 쓴다.
    - `GET /api/status` → `{ pid, uptime_secs, sessions_live, sessions_ended, ptys_live, ptys_exited, ring_bytes }`.
  - 앱 화면: 머리줄(제목, [새로고침]) → 타일 4개 → 디스크 패널. 디스크 패널 제목 줄 오른쪽에 기간 고르기([1일 넘음] [3일 넘음] [5일 넘음], "그보다 오래된 파일"로 읽히게), 본문은 항목마다 한 줄(체크박스, 이름, 가로 막대 = 전체 크기 대비 지울 수 있는 크기, 오른쪽에 "지울 수 있는 크기 / 전체 크기", 체크포인트·대화 기록은 보호된 수도), 맨 아래 오른쪽에 [선택 항목 정리 · 크기]. 기본 체크는 `claude_cache`·`temp`·`pitwall_backups`이고, 체크포인트와 대화 기록은 사용자가 직접 체크한다. 확인 창에 지울 크기·파일 수와 "바로 삭제되어 되돌릴 수 없고, 지운 세션은 이어서 하기(resume)·되돌리기(rewind)를 할 수 없다"를 적는다. 대화 기록을 지우면 서버 사용량 API(웹)의 합계도 줄어든다는 점은 앱에서 비용을 보여 주지 않으므로 따로 알리지 않는다. 끝나면 "T개 중 N개 지움(크기). M개는 사용 중이라 지우지 못했습니다."(사용 중이 없으면 "N개 지움(크기).")를 보이고 다시 잰다. 사용 중이거나 권한이 없어 지우기를 거절당한 파일은 건너뛰고 다시 시도하지 않는다. pitwall 상태(메모리·터미널·켜진 시간)는 따로 패널을 두지 않고 타일 두 개에 담는다.
  - 코드 위치: 디스크 재기·지우기는 `pitwall-core/src/maintenance.rs`(경로는 `paths` 유틸, Windows 우선), worktree는 `git.rs`에 함수 추가, 라우트는 `pitwall-cli/src/server/`, 앱은 `app/lib/api/`(타입·REST)와 `app/lib/ui/dashboard_maintenance.dart`.
  - 이 마일스톤은 Claude Code 내부 폴더의 파일을 지운다. 내부 파일 *형식*은 읽지 않지만, CLAUDE.md의 "내부 파일 형식 의존 금지" 예외 목록에 `maintenance.rs`를 더한다(usage.rs와 같은 조건: 폴더가 없거나 구조가 바뀌면 조용히 0, 다른 기능을 깨지 않는다).
  - 완료 기준: ① 대시보드를 열면 다섯 항목의 크기가 보인다 ② 7일 기준 정리 뒤 기간 안 파일, 살아 있는 세션·이어서 하기 목록의 세션 파일, `memory/`가 그대로다 ③ 열려 있는 파일은 건너뛰고 셈에 나온다 ④ 정션이 있어도 그 밖의 파일은 지워지지 않는다(테스트) ⑤ 변경 있는 worktree는 지울 수 없고 합쳐진 worktree는 브랜치와 함께 지워진다(M6.1 `remove_worktree`) ⑥ 대시보드 타일에 앱·서버 메모리와 PTY 수가 보인다 ⑦ 대시보드를 열지 않으면 아무것도 돌지 않는다 ⑧ 앱 대시보드에 토큰·비용이 없고 사용량 API를 부르지 않는다.

- **M6.8 회사 PC에서도 끝나는 업데이트 (사용자 보고, 2026-12-01)**
  - 배경: 회사 PC에서 v0.2.1 → v0.2.2 앱 업데이트가 중간에 끊겼다. 파일은 다 바뀌었지만 `uninstall.ps1`을 쓴 직후에 멈췄다. 그래서 제거 등록 버전은 0.2.1로 남았고 앱도 다시 켜지지 않았다. Defender 기록은 없어 회사 보안 제품(EDR)이 PowerShell을 끊은 것으로 본다. `irm … | iex`, `-ExecutionPolicy Bypass`, 앱 → cmd → powershell 연쇄는 모두 "PowerShell 다운로드 크래들"(MITRE ATT&CK T1059.001) 탐지 대상이다. 게다가 install.ps1은 `data\`를 지운 뒤 덮어쓰므로, 복사 도중 끊겼다면 앱이 켜지지 않았다.
  - 목표: (1) 어디서 끊겨도 "옛 버전 그대로" 또는 "새 버전 완성" 둘 중 하나로 남는다. (2) 앱 업데이트는 PowerShell을 쓰지 않는다. (3) 네트워크가 막혀도 브라우저로 받은 zip으로 앱에서 설치할 수 있다. (4) 끝나지 않은 업데이트를 다음 실행 때 알린다.
  - **작업 폴더**: 설치 폴더 `<dest>`(예: `%LOCALAPPDATA%\Programs\pitwall`) 옆의 `<dest>.update\`. 같은 부모라 같은 드라이브이고, 그래서 폴더 이름 바꾸기 한 번이 원자적이다. 안에 `new\`(풀어 둔 새 버전), `apply.exe`(교체 도우미), `pending.json`, `result.json`, `old\`(교체 직후 옛 버전)가 생긴다.
  - **앱 업데이트 흐름** (`app/lib/update/installer.dart`):
    1. 확인 응답에서 자산 `pitwall-windows-x64.zip`과 `pitwall-windows-x64.zip.sha256`의 `browser_download_url`을 함께 읽는다. 둘 다 `https://github.com/lima1016/pitwall/releases/download/<tag>/<자산 이름>`과 정확히 같아야 하고, `.sha256`이 없으면 앱에서 설치하지 않는다(최신으로 본다). (→ 2026-12-04: `pitwall-windows-x64.zip.sig`도 같은 규칙으로 있어야 한다. "코드 서명"의 "업데이트 서명")
    2. [업데이트]를 누르면 앱이 켜진 채로 zip(상한 300MB)과 `.sha256`(상한 4KB)을 내려받는다. sha256이 맞으면 `<dest>.update\new\`에 푼다. (→ 2026-12-04: `.sig`(상한 4KB)도 받고, 풀기 전에 zip 바이트 전체의 ed25519 서명을 확인한다. 맞지 않으면 "서명이 맞지 않습니다"로 실패한다) 풀 때 `..`·절대 경로·드라이브 문자가 든 항목이 하나라도 있으면 전체를 거부한다. 루트에 `pitwall_app.exe`와 `pitwall.exe`가 있어야 한다. 그다음 `<dest>\uninstall.ps1`을 `new\`에 복사하고, 지금 설치된 `<dest>\pitwall.exe`를 `apply.exe`로 복사하고, `pending.json`(`{"version":"X.Y.Z"}`)을 쓴다. 상태 줄과 알약은 "내려받는 중… N%" / "준비 중…"을 보인다. 여기까지는 `<dest>`를 건드리지 않으므로, 실패하면 `<dest>.update`를 지우고 "업데이트를 준비하지 못했습니다(이유)"로 끝난다. 앱은 그대로 쓴다.
    3. 앱이 띄운 서버가 있으면 끈다(7.2와 같은 확인). `apply.exe update-apply --target <dest> --version X.Y.Z`를 콘솔 없이(detached) 띄우고 앱은 끝난다.
  - **준비와 적용 나누기 (2026-12-02, 13장, 사용자 결정: "누를 때만 받고, 버튼 누를 때 적용")**: 위 2와 3을 떼어 둔다. 예전에는 2가 끝나자마자 3으로 넘어가 내려받기가 끝나는 순간 앱이 꺼지고 세션이 끝났다.
    - [업데이트](상단 바 알약, 설정 창 업데이트 칸)를 누르면 확인창 없이 바로 2를 한다. 서버·세션은 건드리지 않으므로 앱을 계속 쓴다. 알약은 꺼진 채 "내려받는 중… N%" / "준비 중…"을 보이고, 설정 창 상태 줄도 같다. sha256 계산과 zip 풀기는 별도 isolate에서 한다.
    - 2가 끝나면 **준비됨**(`UpdatePhase.ready`): 상태 줄 "vX.Y.Z를 받아 두었습니다. 다시 시작하면 바뀝니다", 설정 창 버튼과 알약은 [다시 시작해서 업데이트]. 누르면 확인창("pitwall을 닫고 vX.Y.Z로 바꿉니다…" + 살아 있는 owned 세션 수 경고)을 띄우고 [업데이트]를 눌렀을 때만 3을 한다. 취소하면 준비된 채로 둔다.
    - 준비됨인 동안은 자동 확인·[지금 확인]을 하지 않는다. 적용하지 않고 앱을 끄면 다음 실행 때 `recover`가 작업 폴더를 지우므로 다시 내려받는다(앱을 닫을 때 적용하지 않는다). 3이 실패하면(도우미 실행 실패) 작업 폴더를 지우고 새 버전 있음으로 돌아간다.
    - zip 파일로 설치도 같다: zip을 고르면 확인창 없이 검증·준비해 준비됨이 되고, 적용 확인창에 zip 이름과 검증 여부(`.sha256` 없으면 그 사실)를 적는다.
  - **`pitwall update-apply`** (숨은 명령, `crates/pitwall-cli/src/update.rs`, 표준 라이브러리만 → M6.10부터 진행 창에 `winsafe`): `--target`, 선택 `--version`. 작업 폴더는 늘 `<target>.update`로 정해지고 다른 경로는 받지 않는다. `new\pitwall_app.exe`가 없으면 아무것도 하지 않는다.
    1. `<target>` → `<target>.update\old`. 실패하면 0.5초마다 30초까지 다시 한다(설치 폴더 exe를 쥔 프로세스, 예를 들어 끝나 가는 앱이나 hook이 놓을 때까지). 끝내 못 하면 `result.json`에 `failed`/`in_use`를 쓴다.
    2. `new\` → `<target>`. 실패하면 1과 같이 0.5초마다 30초까지 다시 한다(→ 2026-12-02: 회사 PC 보안 프로그램이 막 푼 새 exe를 검사하느라 잠깐 쥐는 경우). 끝내 못 하면 `old\`를 `<target>`으로 되돌리고 `failed`/`swap`을 쓴다.
    3. 성공하면 `ok`를 쓰고 `old\`를 지운다(실패해도 괜찮다).
    4. 어느 경우든 마지막에 `<target>\pitwall_app.exe`를 띄운다. 실패면 옛 버전이 다시 켜져 결과를 알린다.
    - 1과 2 사이(2를 다시 하는 동안 최대 30초)에 강제로 끊기면 `<target>`이 비어 바로가기가 듣지 않는다. 이때는 `<target>.update\old`를 `<target>`으로 되돌리거나 install.ps1로 다시 깐다(11장).
    - **기록 (2026-12-02, 사용자 보고: "회사 PC에서 업데이트 누르면 옛 버전으로 다시 켜진다")**: 실패해도 왜인지 알 길이 없었다. 단계마다 `<target>.update\apply.log`에 한 줄(UTC 시각, 단계, 결과, 실패면 OS 오류 번호)을 더한다. 1이나 2를 끝내 못 하면 아직 떠 있는 pitwall 프로세스(`pitwall_app.exe`·`pitwall.exe`, Windows `tasklist`를 창 없이 실행해 이름으로 찾는다)의 이름과 pid(최대 5개)를 apply.log와 `result.json`(`holders`: 이름 목록, `os_error`: 마지막 OS 오류 번호)에 쓴다. 오류 번호는 기록용이다: 폴더 안 파일을 다른 프로세스가 쥐고 있으면 Windows는 폴더 이름 바꾸기에 5(접근 거부)를 돌려준다(2026-12-02 실측, 32가 아니다). 그래서 번호만으로 보안 프로그램인지 가르지 않는다. 알림 문구는 이유로만 고른다: `in_use`는 "설치 폴더를 쓰는 프로그램이 있어", `swap`은 "새 버전 파일을 다른 프로그램(보안 검사 등)이 쓰고 있어". 경로·프롬프트·토큰은 쓰지 않는다. 파일을 쥔 프로세스를 정확히 찾는 Restart Manager는 FFI(`unsafe`)가 필요해 쓰지 않는다(워크스페이스가 `unsafe_code`를 막는다). 이름으로만 찾으므로 다른 설치본의 pitwall도 목록에 들 수 있다.
  - **다음 실행 때** (`UpdateController.recover`, 앱 시작 때 한 번): `<installDir>.update`가 있으면 읽고 지운다.
    - `result.json`이 `ok`이고 지금 버전이 `pending.json` 버전과 같으면 "vX.Y.Z로 업데이트했습니다" 알림을 한 번 띄운다.
    - `failed`이거나, `result.json` 없이 `pending.json`만 있고 지금 버전이 그 버전이 아니면 "업데이트를 마치지 못했습니다" 알림을 띄우고 설정 창 상태 줄에도 남긴다. [업데이트]로 다시 할 수 있다.
    - 지울 수 없으면(`apply.exe`가 아직 끝나는 중) 그대로 두고, 다음 업데이트를 시작할 때 다시 지운다.
    - 지우기 전에 `apply.log`와 `result.json`을 `%APPDATA%\pitwall\logs\update.log`에 붙여 남긴다(256KB를 넘으면 `update.log.1` 하나로 돌린다). 실패 알림과 설정 창 상태 줄에는 쥔 프로그램 이름(`holders`)이 있으면 "쓰고 있는 프로그램: A, B"를 덧붙인다.
    - 준비(내려받기·검증·풀기)가 실패해도 `update.log`에 한 줄(UTC 시각, 이유, HTTP 상태나 예외 종류, 접속한 호스트)을 남긴다. 예외 메시지 원문·경로는 쓰지 않는다.
    - 설치 스크립트로 깐 경우(`canInstall`), 제거 등록(`HKCU\…\Uninstall\pitwall`)의 `DisplayVersion`이 지금 버전과 다르면 고쳐 쓴다(advapi32를 dart:ffi로 부른다). install.ps1이 끝을 맺지 못한 경우도 이렇게 맞춰진다.
  - **zip 파일로 설치**: 설정 창 "업데이트" 아래 "zip 파일로 설치" 줄의 [zip 고르기…](`canInstall`일 때만). 안내 문구는 "github.com/lima1016/pitwall/releases에서 pitwall-windows-x64.zip을 받아 고릅니다"이다. 고른 zip 옆에 `<zip 이름>.sha256`이 있으면 검증하고, 맞지 않으면 거부한다. 없으면 검증 없이 진행하되 확인창에 그 사실을 적는다. (→ 2026-12-04: 옆에 `<zip 이름>.sig`가 있으면 서명도 확인하고 맞지 않으면 거부한다. 없으면 위처럼 진행한다. "업데이트 서명") 그다음은 위 2~3과 같다(버전을 모르므로 `--version`을 빼고, 다음 실행 때 "업데이트했습니다(vX.Y.Z)"에는 새 앱의 버전을 쓴다). 내려받기가 실패한 상태 줄에는 이 방법을 안내한다.
  - **install.ps1** (처음 설치, v0.2.2 이하 앱의 업데이트, 손으로 깔 때): 같은 원칙으로 바꾼다. 내려받고 검증하고 `$tmp`에 푼 뒤 `<dest>.new`로 옮긴다. 그다음 실행 중인 pitwall을 끄고 `<dest>` → `<dest>.old`(30초 재시도) → `<dest>.new` → `<dest>` 순서로 바꾼다. 실패하면 되돌리고, 성공하면 `<dest>.old`를 지운다. 제거 등록 버전은 새 exe를 실행해서 얻지 않고 릴리스 태그에서 얻는다(`PITWALL_ZIP`일 때만 `--version`). 릴리스에 `.sha256` 자산이 없거나 내용이 SHA-256 값이 아니면 설치하지 않고 멈춘다(검증 없이 깔지 않는다, 2026-12-04). `<dest>`·`<dest>.new`·`<dest>.old` 중 하나라도 비어 있지 않은 폴더(또는 파일)인데 `pitwall.exe`·`pitwall_app.exe`가 없으면 아무것도 바꾸지 않고 멈춘다(`PITWALL_INSTALL_DIR`이 사용자 폴더를 가리킬 때 이름 바꾸기·지우기로 날리지 않게). `uninstall.ps1`도 폴더에 `pitwall.exe`나 `pitwall_app.exe`가 있을 때만 폴더를 지운다. 
  - 외부 접속(7장 7): 확인(`api.github.com`)에 더해 사용자가 [업데이트]를 눌렀을 때 위 자산 주소(2026-12-04부터 `.sig`까지 셋, `github.com`, GitHub이 돌려주는 자산 저장소로의 리디렉션 포함)만 받는다. 토큰·사용자 정보는 보내지 않는다.
  - **나중에 할 일: 내려받기 시스템 프록시 (2026-12-02, 사용자 결정 "나중에 할일로 적어두고")**: 앱의 확인·내려받기(Dart `HttpClient`)는 Windows 시스템 프록시(인터넷 옵션·자동 구성 스크립트)를 읽지 않고 `HTTPS_PROXY` 환경 변수만 본다. 그래서 프록시를 거쳐야 하는 회사망에서는 브라우저로는 GitHub가 열려도 앱 업데이트가 "내려받지 못했습니다"로 끝날 수 있다. 원인인지는 아직 모른다. 회사 PC의 `update.log`에 `prepare failed reason=download detail=socket errno=…` 또는 `http 407 host=…`(프록시 인증 필요)가 남으면 그때 앱이 Windows에 그 주소의 프록시를 물어(WinHTTP 프록시 조회) 그 길로 받게 한다. 프록시 인증은 [확인 필요].
  - 테스트: Dart — 자산 주소 검사(다른 저장소·태그·호스트·http 거부, `.sha256` 없음), sha256 파일 해석, zip 풀기(정상, `..`·절대 경로 거부, 필수 파일 없음), 준비 단계(가짜 내려받기: 체크섬 불일치·크기 초과면 `<dest>`가 그대로이고 작업 폴더가 지워짐, 성공이면 `new\`·`apply.exe`·`pending.json`·`uninstall.ps1`), 실행 인자, `recover`(ok·failed·pending만·지금 버전이 같으면 ok), 설정 창 줄과 zip 확인창. Rust — 임시 폴더로 바꾸기 성공, 첫 이름 바꾸기가 계속 실패하면 `in_use`이고 `<target>` 그대로, 두 번째가 실패하면 되돌림, 작업 폴더에 `new`가 없으면 아무것도 안 함.
  - 완료 기준: 위 테스트와 게이트 통과. 설치본에서 (a) 다음 릴리스를 앱 [업데이트]로 깔고 다시 켜진다, (b) 브라우저로 받은 zip으로 깔린다, (c) 업데이트 중 `pitwall.exe`를 다른 프로세스가 쥐고 있으면 옛 버전이 다시 켜지고 실패를 알린다. 이 셋은 사람이 확인한다.

- **M6.10 업데이트·제거 진행 창과 PowerShell 없는 제거 (사용자 요청, 2026-12-02)**
  - 배경: [다시 시작해서 업데이트]를 누르면 앱이 꺼진 뒤 새 앱이 켜질 때까지(막히면 30초 넘게) 화면에 아무것도 없었다. 설정 > 앱에서 제거하면 PowerShell 창이 떴다가 사라지고, 폴더 지우기는 숨은 창에서 해서 실패해도 알 수 없었다. 사용자 보고: "update가 되고있는건지 느린건지 전혀 모르겠어". 목업(사용자 승인): https://claude.ai/artifact/H1DTNzL7k4jJsrdhCBu4RD
  - **진행 창** (`crates/pitwall-cli/src/progress/`): `update-apply`와 `uninstall-app`이 띄우는 작은 창. Win32 창을 `winsafe`로 만들고 안쪽은 GDI로 직접 그린다(`unsafe` 없음, 워크스페이스 `unsafe_code = "forbid"` 그대로). 앱이 꺼진 뒤에도 보인다. Windows가 아니면 창 없이 같은 일만 한다.
    - 크기는 460×300(논리 픽셀, DPI 배율을 따른다)으로 고정한다. 내용에 따라 늘거나 줄지 않는다.
    - 위에서부터: 머리(pitwall 심볼 막대 세 개 + 제목 + 둘째 줄), 단계 막대 4줄, 상태 한 줄, 구분선, 아래 줄(왼쪽 `n/4 · m:ss`, 오른쪽 버튼). 제목과 둘째 줄은 처음부터 끝까지 바뀌지 않는다. 결과·이유는 상태 줄 한 줄에만 쓴다(넘치면 줄임표).
    - 단계 막대는 상태만 보인다(차오르는 연출 없음): 빈 막대 = 아직, 주황 전체 = 하는 중, 진한 색 전체 = 끝남, 주황 깜빡임(0.5초) + 오른쪽 `n/61` = 다른 프로그램 때문에 기다리는 중, 빨강 = 실패. 진행률을 실제로 잴 수 있는 "설치 폴더 지우기"만 지운 파일 수만큼 차고 오른쪽에 `n/전체`를 쓴다.
    - 색: pitwall 심볼에서 온다. 주황 `#FB923C`는 "하는 중·기다리는 중"에만 쓴다. Windows 앱 모드(`HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize\AppsUseLightTheme`, 없으면 라이트)를 따라 라이트/다크를 고르고, 다크면 제목 표시줄도 다크로 한다(`DWMWA_USE_IMMERSIVE_DARK_MODE`). 라이트: 바탕 `#F7F7F8`, 글자 `#0B0C0D`, 흐린 글자 `#6B7079`, 빈 막대 `#E3E5E8`, 끝남 `#0B0C0D`, 실패 `#DC2626`, 성공 `#16A34A`. 다크: 바탕 `#1F2028`, 글자 `#F4F4F5`, 흐린 글자 `#9097A8`, 빈 막대 `#33353F`, 끝남 `#F4F4F5`, 실패 `#F87171`, 성공 `#4ADE80`. 글꼴은 Windows 기본(Segoe UI, 한글은 맑은 고딕).
    - 언어: 업데이트는 앱이 `--lang ko|en`을 넘긴다. 제거는 `%APPDATA%\pitwall\app_settings.json`의 `language`(`ko`/`en`, `system`이거나 없으면 Windows 표시 언어가 한국어일 때 ko)를 읽는다.
    - 문구(8장 문구 원칙: 짧게, 설명·부연 없이). 진행 중에는 상태 줄이 비어 있다.

      | 경우 | ko | en |
      |---|---|---|
      | 업데이트 제목 / 둘째 줄 | pitwall을 업데이트하는 중 / `vA → vB` | Updating pitwall / `vA → vB` |
      | 업데이트 단계 | pitwall 끄기 · 옛 파일 치우기 · 새 버전 넣기 · 다시 켜기 | Close pitwall · Move old files · Put new version · Restart |
      | 제거 제목 / 둘째 줄 | pitwall을 제거하는 중 / 설치 폴더 | Removing pitwall / install folder |
      | 제거 단계 | pitwall 끄기 · Claude Code 연결 해제 · 바로가기 지우기 · 설치 폴더 지우기 | Close pitwall · Disconnect Claude Code · Remove shortcuts · Delete install folder |
      | 기다리는 중 | 다른 프로그램이 파일을 쓰는 중 · 기다리는 중 | Another program is using the files · waiting |
      | 업데이트 성공 | vB 버전으로 업데이트했습니다 | Updated to vB |
      | 업데이트 실패 | 다른 프로그램이 새 파일을 쓰고 있었습니다 · vA 버전으로 되돌림 (`in_use`: 다른 프로그램이 설치 폴더를 쓰고 있었습니다 · 바꾸지 않음) | Another program was using the new files · rolled back to vA (`in_use`: … the install folder · nothing changed) |
      | 제거 성공 | pitwall을 제거했습니다 | pitwall was removed |
      | 제거 일부 실패 | 파일 N개 남음 · 폴더를 쓰는 창을 닫고 다시 시도 | N files left · close windows using the folder and retry |

    - 버튼은 끝났을 때만 아래 줄 오른쪽에 나온다. 성공: 업데이트는 버튼 없이 새 앱을 띄우고 1.5초 뒤 창을 닫는다. 제거는 [닫기]. 실패: [기록 복사] [기록 폴더 열기] [다시 시도] [닫기]. [기록 복사]는 이번 실행의 기록 줄을 클립보드에 넣고, [기록 폴더 열기]는 `%APPDATA%\pitwall\logs`를 탐색기로 연다. [다시 시도]는 1단계부터 다시 한다.
    - 창 [X]는 [닫기]와 같다. 작업 중에는 닫을 수 없다(누르면 무시).
  - **`update-apply`에 더한 것**
    - 1단계 "pitwall 끄기": 실행 파일이 `<target>` 아래에 있는 프로세스(끝나 가는 앱, 앱이 띄운 서버)가 사라질 때까지 0.25초마다 10초까지 기다린다. 끄지는 않는다(앱이 이미 끄고 나간다). 그다음 M6.8의 1~3.
    - 실패하면 창을 띄운 채 기다리고, [닫기]를 누르면 그때 옛 앱을 띄운다. 성공하면 바로 새 앱을 띄운다.
    - 남은 프로세스(`holders`)는 `tasklist` 이름 대신 실행 파일 경로로 찾는다: `<target>`·`new\` 아래 exe로 떠 있는 프로세스(Toolhelp 스냅숏 + `QueryFullProcessImageName`). 다른 설치본의 pitwall은 더 들지 않는다.
    - 기록을 `%APPDATA%\pitwall\logs\update.log`에도 직접 붙이고 `result.json`에 `"logged": true`를 쓴다. 앱 `recover`는 이 표시가 있으면 apply.log를 다시 옮기지 않는다(이 표시가 없는 옛 `apply.exe`의 결과는 지금처럼 옮긴다).
    - 앱은 `--lang`을 넘긴다. `apply.exe`는 설치된 `pitwall.exe` 사본이라 앱과 버전이 같다. 그래서 진행 창은 이 버전이 설치된 뒤의 다음 업데이트부터 보인다.
  - **`pitwall uninstall-app`** (숨은 명령, `crates/pitwall-cli/src/uninstall.rs`): PowerShell 없이 제거한다.
    - 제거 등록(`HKCU\…\Uninstall\pitwall`)의 `UninstallString`·`QuietUninstallString`은 `"<dest>\pitwall.exe" uninstall-app`이다.
    - 설치 폴더 안의 exe로는 그 폴더를 지울 수 없다. 그래서 처음 실행은 자신을 `%TEMP%\pitwall-uninstall-<pid>.exe`로 복사하고, 그 사본을 `uninstall-app --target <dest>`로 띄운 뒤 끝난다. 사본이 창을 띄우고 아래 4단계를 한다. `--target`은 사본이 `%TEMP%`에서 돌 때만 받고, 그 폴더에 `pitwall.exe`와 `pitwall_app.exe`가 함께 있을 때만 지운다(엉뚱한 폴더를 지우지 않는다).
    1. pitwall 끄기: 실행 파일이 `<dest>` 아래인 프로세스를 끈다.
    2. Claude Code 연결 해제: `~/.claude/settings.json`에서 pitwall 항목만 지운다(`init::apply`의 제거, 백업 먼저). 파일이 없거나 pitwall 항목이 없으면 건너뛴다.
    3. 바로가기 지우기: 시작 메뉴 `Programs\pitwall.lnk`, 바탕화면 `pitwall.lnk`, 제거 등록 키.
    4. 설치 폴더 지우기: 파일을 하나씩 지우며 막대를 채운다. 못 지운 파일은 0.5초마다 10초까지 다시 하고, 그래도 남으면 실패(남은 수)로 끝난다. 빈 폴더까지 지운다.
    - 설정과 기록(`~/.pitwall`, `%APPDATA%\pitwall`)은 지우지 않는다. 기록은 `%APPDATA%\pitwall\logs\uninstall.log`(256KB, `.1` 하나).
    - `%TEMP%` 사본은 실행 중이라 스스로 지울 수 없어 남는다. Windows 임시 파일 정리에 맡긴다.
  - **install.ps1**: 제거 등록 명령을 위처럼 바꾼다. 단 설치한 `pitwall.exe`가 `uninstall-app`을 모르면(`PITWALL_VERSION`으로 옛 릴리스를 깔 때, `uninstall-app --help`가 0이 아니면) 예전 PowerShell 명령을 쓴다. `uninstall.ps1`은 그대로 쓴다(손으로 지울 때의 대안이고, 앱의 `canSelfUpdate`가 설치 스크립트로 깔았는지 이 파일로 판단한다).
  - **앱**: 설치 스크립트로 깐 경우 `recover` 때 제거 등록의 `UninstallString`이 새 명령이 아니면 고쳐 쓴다(`DisplayVersion` 맞추기와 같은 곳). 그래서 예전 설치본도 이 버전으로 업데이트하면 새 제거를 쓴다.
  - 테스트: Rust — 진행 상태 모델(단계 전환, 깜빡임, `n/4 · m:ss`, 상태 줄, 버튼, 고정 크기 안의 배치), 문구 ko/en, `update-apply`가 단계마다 보내는 알림 순서(성공·`in_use`·`swap`), 프로세스 경로 거르기, `uninstall-app`(가짜 프로세스·임시 settings.json·임시 바로가기·가짜 등록·남는 파일), `--target` 검사(`%TEMP%` 밖, 필요한 exe 없음이면 거부), 앱 설정 언어 읽기. Dart — `--lang` 인자, `UninstallString` 맞추기, `logged` 표시. 창 그리기는 임시 폴더 시뮬레이션에서 `PrintWindow` 캡처로 사람이 확인한다.
  - 완료 기준: 위 테스트와 게이트 통과. 임시 폴더 시뮬레이션에서 업데이트 3경우(정상·잠깐 막힘·되돌림)와 제거 2경우(정상·일부 남음)의 창 캡처가 목업과 같은 구성이다.

- **코드 서명 (사용자 요청, 2026-12-01)**
  - 목표: 릴리스의 `pitwall.exe`·`pitwall_app.exe`에 Authenticode 서명을 붙인다. 그러면 SmartScreen 평판이 버전이 아니라 게시자에 쌓이고, 회사 보안 제품의 "평판 낮은 무서명 실행 파일" 규칙을 덜 탄다. IT가 "이 게시자 허용" 규칙(AppLocker·WDAC)을 만들 수도 있다 (M6.8 배경).
  - 방식: SignPath Foundation의 무료 OSS 서명. 인증서는 SignPath Foundation 명의라 게시자도 "SignPath Foundation"으로 보인다. 조건: OSI 라이선스(MIT), 독점 구성요소 없음(업스트림 OSS의 서명 안 된 DLL은 같이 넣어도 된다), 팀원 전원 MFA, 릴리스마다 사람이 서명을 승인, 홈페이지(README)에 "Code signing policy"(역할·개인정보 문구·"Free code signing provided by SignPath.io, certificate by SignPath Foundation")를 둔다. 신청: https://signpath.org/apply.
  - 상태 (2026-12-01): SignPath Foundation 신청이 거절됐다(별, 외부 언급, 기여자 같은 공개 지표 부족). 당분간 서명 없이 릴리스한다. 워크플로의 서명 단계와 `.signpath/` 설정은 그대로 둔다. 변수가 없으면 꺼져 있고, 프로젝트가 알려진 뒤 다시 신청할 때 쓴다.
  - [확인 필요] 메인테이너가 한 명이라 Author·Reviewer·Approver를 겸한다. 허용되는지는 문서에 없어 신청할 때 묻는다. 승인 기간도 문서에 없다.
  - 서명 대상: 이 저장소에서 빌드한 `pitwall.exe`, `pitwall_app.exe`만. `flutter_windows.dll`·VC++ 런타임 DLL은 그대로 넣는다. 설정은 `.signpath/artifact-configuration.xml`(SignPath 프로젝트에 같은 내용을 올린다).
  - 릴리스 워크플로: 저장소 변수 `SIGNPATH_ORGANIZATION_ID`가 있고 `v*` 태그일 때만 켠다.
    1. 풀어 둔 `dist/pitwall`을 `actions/upload-artifact`로 올린다.
    2. `signpath/github-action-submit-signing-request@v3`(비밀 `SIGNPATH_API_TOKEN`, 변수 `SIGNPATH_PROJECT_SLUG`(기본 `pitwall`)·`SIGNPATH_SIGNING_POLICY_SLUG`(기본 `release-signing`)·`SIGNPATH_ARTIFACT_CONFIGURATION_SLUG`(비우면 기본 구성))로 요청하고, 사람이 승인할 때까지 최대 1시간 기다린다.
    3. 받은 두 exe의 서명이 `Valid`인지 확인하고 바꿔 넣은 뒤 지금처럼 zip·sha256을 만든다.
    - 변수가 없으면 지금처럼 서명 없이 올린다. 서명 단계가 실패하면 릴리스를 올리지 않는다(서명 안 된 것을 서명된 척 올리지 않는다).
  - 이후 (서명이 실제로 붙은 다음): 앱 업데이트(M6.8)가 새 `pitwall.exe`·`pitwall_app.exe`의 서명이 유효하고 게시자가 같은지 확인한 뒤에만 교체하게 한다. 첫 서명 릴리스 전에는 확인할 대상이 없어 넣지 않는다.
  - **업데이트 서명 (ed25519, 2026-12-04, 사용자 승인)**: Authenticode와 따로, 우리 키로 릴리스 zip에 서명하고 앱이 확인한다.
    - 배경: 앱은 zip과 같은 릴리스에 있는 `.sha256`만 확인했다. GitHub 계정이나 릴리스가 털리면 zip과 `.sha256`을 함께 바꿀 수 있어 막아 주는 것이 없다. Authenticode는 위처럼 막혔다.
    - 키: 비밀 키(PKCS#8 PEM)는 GitHub Actions 비밀 `UPDATE_SIGNING_KEY`에만 두고, 메인테이너가 오프라인 백업을 따로 둔다. 공개 키(32바이트, base64)는 앱 `app/lib/update/signature.dart`의 `updateSigningKeys` 목록과 `.github/update-signing-key.pub.pem`(CI 검증용 SPKI PEM)에 둔다. 테스트가 둘이 같은지 본다.
    - 릴리스 워크플로("package zip" 다음 "sign zip"): 비밀을 `$env:RUNNER_TEMP`의 임시 파일에 쓰고(출력하지 않는다) `openssl pkeyutl -sign -rawin`으로 zip 바이트에 서명한 뒤 임시 키를 지운다. 서명 64바이트를 base64 한 줄(ASCII)로 `pitwall-windows-x64.zip.sig`에 쓴다. 이어 저장소의 공개 키로 `openssl pkeyutl -verify`를 돌려, 비밀이 틀리면 작업이 실패한다. `.sig`는 zip·`.sha256`과 함께 릴리스에 올린다. openssl은 PATH에서 찾고, 없으면 Git for Windows의 `usr\bin\openssl.exe`를 쓴다.
      - 태그 릴리스에 비밀이 없으면 작업을 실패시킨다(새 앱은 서명 없는 릴리스를 받지 않는다). 수동 실행은 비밀이 있을 때만 서명한다.
    - 앱(M6.8): 확인 응답에 `.sig` 자산도 zip·`.sha256`과 같은 규칙(정확한 주소)으로 있어야 새 버전으로 본다. 없으면 최신으로 본다. [업데이트]는 `.sha256`·`.sig`(상한 4KB)·zip을 받아 sha256을 확인하고, 풀기 전에 zip 바이트 전체의 서명을 목록의 키로 확인한다(하나라도 맞으면 통과). `.sig` 내용이 깨졌거나(base64가 아니거나 64바이트가 아님) 서명이 맞지 않으면 실패로 끝난다(`UpdateFailReason.signature`, "서명이 맞지 않습니다"). `.sig`를 내려받지 못하면 다른 자산처럼 "내려받지 못했습니다"다. 어느 쪽이든 풀지 않는다. 1MB가 넘으면 별도 isolate에서 확인한다. 구현은 `cryptography` pub 패키지의 순수 Dart ed25519(`DartEd25519`)이고, OpenSSL이 만든 서명을 받는지 테스트 벡터로 확인한다.
    - zip 파일로 설치: 옆에 `<zip 이름>.sig`가 있으면 확인하고 맞지 않으면 거부한다. 없으면 지금처럼 `.sha256`만 보거나 검증 없이 진행한다. 사용자가 직접 고르는 동작이고 네트워크가 막힌 곳의 대안이라 막지 않는다. 확인창의 "확인하지 않았습니다"는 `.sig`·`.sha256`이 둘 다 없을 때만 보인다.
    - CLI(Rust): 릴리스를 내려받지 않는다. `update-apply`는 앱이 검증해 풀어 둔 `new\`를 바꿔 넣기만 하므로 서명 확인을 더하지 않는다.
    - install.ps1: sha256만 본다. Windows PowerShell 5.1에는 ed25519가 없고, 스크립트 자체가 같은 GitHub(`raw.githubusercontent.com`)에서 오므로 계정이 털리면 스크립트도 바뀐다. 스크립트 안에서 서명을 확인해도 막아 주는 것이 없다.
    - 넘어가기: 이 버전보다 옛 앱은 `.sig`를 모르고 지금처럼 sha256으로만 업데이트한다. 이 버전부터는 유효한 서명이 있어야 업데이트한다. 비밀 키를 잃으면 깔린 앱은 새 키를 받을 길이 없다(새 키를 넣은 앱도 옛 키로 서명돼야 받는다). 그때는 손으로 다시 깔아야 하므로 키 백업은 필수다(메인테이너가 오프라인에 보관한다).
    - 키 바꾸기: 한 릴리스에서 새 공개 키를 목록에 더해(옛 키로 서명) 내보내고, 그다음 릴리스부터 새 키로 서명한다. 옛 키는 대부분 넘어간 뒤 목록에서 뺀다.
    - 이 서명은 Authenticode를 대신하지 않는다. SmartScreen·회사 보안 제품은 이 서명을 모른다.
    - 테스트: Dart — 서명 확인(OpenSSL 테스트 벡터 통과, 한 바이트 바꾼 메시지·서명 거부, base64·길이 이상 거부, 여러 키 중 하나), 공개 키 PEM과 목록이 같음, 확인 응답에 `.sig` 없으면 최신, 준비 단계(`.sig` 없음·깨짐·불일치면 `signature`로 실패하고 작업 폴더 없음), 고른 zip(`.sig` 맞음·틀림·없음).

### M7 이후 (범위 밖, 메모만)
- 배포: `npx pitwall-cli`, scoop, winget, Homebrew
- 선택 기능: 세션 기록 검색 (공식 데이터만 사용), macOS/Linux 앱

---

## 10. 테스트 전략
- `pitwall-core`
  - 상태 머신: 이벤트 순서별 전환표 테스트
  - hook JSON 파싱: 실제 hook 페이로드 예시를 `tests/fixtures/`에 저장하고 파싱 테스트. 모르는 필드가 와도 깨지지 않아야 한다 (`#[serde(default)]`, 알 수 없는 필드 허용)
  - 권한 대기: 응답, 타임아웃, 중복 응답, 터미널에서 먼저 답한 경우
  - cwd 매칭: Windows 경로, 대소문자, worktree 경로
  - 메모리 경로 검증: 경로 탈출 시도 거부
- `pitwall-cli`
  - 토큰 없는 요청 401, 잘못된 Origin 403
  - `init` 병합: 기존 hook이 있는 settings.json, hook이 없는 경우, 파일이 없는 경우, 망가진 JSON인 경우(쓰지 않고 오류)
- 프론트: 상태별 카드 렌더링, 승인 버튼 동작, WebSocket 재연결
- Flutter 앱: 터미널은 디코더/스트림을 close 하지 않아도 받은 출력이 바로 버퍼에 렌더링되는지 확인한다 (조각 경계에서 잘린 한글 포함)
- 수동 시나리오 체크리스트: `docs/manual-test.md`에 마일스톤별로 정리

---

## 11. 위험과 대응

| 위험 | 대응 |
|---|---|
| Claude Code hook 형식이 바뀜 | 필드를 관대하게 파싱. fixture 테스트. 실패해도 claude를 막지 않음 |
| `PermissionRequest` 출력 형식이 설계와 다름 | M3 시작 전에 공식 문서와 실제 동작으로 확인하고 이 문서를 고침 |
| Windows PTY와 경로 문제 | M0부터 CI에 Windows 포함. 경로 정규화 유틸을 한 곳에 둠 |
| 사용자 settings.json 손상 | 항상 백업, 병합, 확인 후 쓰기. 파싱 실패 시 쓰지 않음 |
| Anthropic이 비슷한 기능을 공식 제공 | 범위를 좁게 유지. 메모리 관리와 IDE 병행 사용에 집중 |
| Flutter 앱 터미널(`xterm` 4.0.0 → `xterm2`)의 한글 IME | `xterm` 4.0.0 내장 텍스트 입력은 `TextInputConfiguration`에 `viewId`를 넣지 않는데, Windows 엔진(`text_input_plugin.cc`)은 `viewId`가 없으면 `TextInput.setClient`를 거절한다. 그러면 일반 글자·IME·SendInput 유니코드가 모두 버려지고 Enter·화살표 같은 키 이벤트만 간다. 그래서 `hardwareKeyboardOnly: true`로 내장 입력을 끄고, `TerminalPane`이 `viewId`를 넣어 직접 붙인 텍스트 입력으로 받는다. 글자는 한 통로로만 받는다: 텍스트 입력이 붙어 있으면 Ctrl·Alt 없는(또는 AltGr = Ctrl+Alt) 인쇄 가능한 글자 키는 처리하지 않은 것으로 돌려(`skipRemainingHandlers`) 엔진이 텍스트 입력으로 넘기게 하고(TextField와 같은 경로), 텍스트 입력이 없을 때만 키 이벤트의 `character`로 보낸다. 두 통로가 같은 글자를 함께 보내면 두 번 쳐진다. 조합 중인 글자(`composing`이 비어 있지 않은 값)는 PTY로 보내지 않고 xterm 렌더러의 `composingText`로 커서 자리에 그리기만 한다. 확정된 글자는 엔진 입력 버퍼(조합 부분을 뺀 텍스트)에서 지난번 보낸 것과의 공통 앞부분 뒤만 보낸다. 확정마다 버퍼를 비우면(`setEditingState`) 비우기가 엔진에 닿기 전에 온 다음 값에 이미 보낸 글자가 다시 들어 있어 두 번 쳐진다. 그래서 버퍼는 64자를 넘고 조합 중이 아닐 때만 비우고, 비우기 전 버퍼로 시작하지 않는 값이 오면 그때 엔진이 비웠다고 본다. 조합 중에는 키 이벤트를 터미널로 보내지 않는다(xterm 내장과 같은 규칙). 위젯 테스트는 `setClient`의 `viewId`와 조합 중/확정 값을 흉내 내 확인하지만, 실제 Windows IME의 메시지 순서는 수동 시나리오로만 확인된다. 알려진 한계: 후보창(한자 변환 등) 위치가 커서와 어긋날 수 있다. 조합 중에 `Enter`를 누르면 마지막 글자 확정과 Enter의 순서가 IME에 따라 다를 수 있다. 너비 2칸 문자(한글)의 커서 위치는 xterm 패키지의 폭 계산을 따른다. 수동 시나리오로 확인하고, 문제가 크면 붙여넣기(`Ctrl+V`)나 IDE 터미널을 안내한다. 패키지가 2023년 4.0.0 이후 갱신이 드물어 Flutter 새 버전과의 호환도 단계마다 빌드로 확인한다 |
| Flutter 앱 알림을 플러그인 없이 트레이 풍선으로 띄움 (8.1 "알림 (앱)") | 풍선은 Windows 설정(앱 알림 끔, 방해 금지)에 따라 안 보일 수 있다. 그래도 작업 표시줄 깜빡임과 창 제목 배지는 동작한다. 풍선에는 알림마다 클릭 대상을 실을 수 없어, 알림 센터에 남은 예전 알림을 눌러도 마지막 알림의 세션이 열린다. 묶음 알림은 창만 앞으로 가져온다. Windows가 다른 앱이 앞에 있을 때 창을 앞으로 가져오는 것을 막으면 깜빡임으로 대신한다. 모두 수동 시나리오로 확인한다. 개발자 모드를 켤 수 있는 빌드 환경이 되면 알림 패키지로 바꿀 수 있게, 판단 로직(`app/lib/notify/`)과 창 동작 인터페이스(`DesktopShell`)를 나눠 두었다 |
| 콘솔 없는 서버·GUI 앱이 실행한 `git`/`cmd`/`tasklist`가 콘솔 창을 잠깐 띄움 | 서버·CLI의 자식 프로세스는 `pitwall_core::process::command` 한 곳에서 만들고 Windows에서 `CREATE_NO_WINDOW`를 건다. 헬퍼가 플래그를 거는지 테스트한다. 앱은 콘솔 프로그램 대신 Win32 호출(런너 채널)을 쓴다 (7.2 "자식 프로세스 창") |
| 사용자가 가져온 펫 SVG가 악성·거대함 (8.1 "펫 (앱)") | 크기 상한(가져오기·불러오기 모두 20MB 고정, #31), DOCTYPE/ENTITY 거절, 미리 파싱(별도 isolate), 외부 `href` 제거, 실패하면 내장 펫. `flutter_svg`는 스크립트를 실행하지 않고 외부 URL을 읽지 않는다. 수 MB의 아주 복잡한 경로는 그리기가 느리고 메모리를 더 쓸 수 있다(20MB까지 받으므로 생길 수 있다. `flutter_svg` 컴파일은 릴리스에서 별도 isolate지만 래스터화는 UI 쪽이다). 수동 시나리오로 확인한다 |
| 움직이는 펫 SVG의 층이 많음 (8.1 "펫 (앱)" 움직이는 SVG) | 층마다 그 요소만 남긴 SVG 문자열을 따로 들고(큰 `data:` 이미지를 담은 요소면 층 하나가 수백 KB), 층마다 그림을 그려 `Stack`으로 겹치므로 메모리와 합성 비용이 층 수에 비례한다. 층은 16개 상한(2026-12-02 32에서 낮춤), 층 만들기·미리 파싱은 불러올 때 한 번(별도 isolate), 프레임마다 바뀌는 것은 층의 `Transform`/`Opacity`뿐이고 층마다 `RepaintBoundary`. 창이 숨겨지거나 최소화되면 멈추고, 애니메이션 줄이기면 층 없이 한 장. 사용자 실제 SVG(약 1MB, 층 32개)로 수동 확인한다. 느리면 상한을 낮추거나 펫을 끈다. → 2026-12-01 실측: 층마다 블러 마스크가 들어 있는 그 SVG로 앱이 CPU 코어 1.3개·메모리 1.5GB를 썼다(펫 끔 0.4개·0.26GB). 층을 한 번 비트맵으로 굽는 것으로 바꿨다(13장) |

| 회사 보안 제품(EDR·AppLocker)이 업데이트를 끊음 (M6.8) | 앱 업데이트에서 PowerShell·원격 스크립트 실행을 뺐다. 교체는 이름 바꾸기 두 번이고 실패하면 되돌린다. 1과 2 사이에 강제로 끊기면 `<dest>`가 비므로 `<dest>.update\old`를 되돌리거나 install.ps1로 다시 깐다. exe가 무서명이라 평판·경로 기반 차단(AppLocker 기본 규칙은 `%LOCALAPPDATA%`를 허용하지 않는다)은 막지 못한다. 그때는 zip 파일로 설치하거나 IT에 예외를 요청한다. 코드 서명은 따로 다룬다 |

---

## 12. 열린 질문
- ~~첫 지시를 PTY 입력으로 넣을지, `claude` 실행 인자로 넘길지~~ → 실행 인자로 넘김. PTY가 준비됐는지 기다릴 필요가 없고, 공식 CLI가 `claude "<prompt>"` 형태의 초기 지시 인자를 지원한다 (2026-11-14)
- ~~`Notification` 메시지만으로 `needs_input`을 판별할 수 있는지~~ → `notification_type`으로 해결 (2026-11-10)
- ~~기본 포트 번호 (임시 7311). 사용 중이면 자동으로 다음 포트를 쓸지~~ → 7311 유지, bind 실패(사용 중·Windows 예약 범위)면 OS가 정한 포트로 한 번 폴백 (7장 1항, 2026-11-30)
- observed 세션에 답장(텍스트 입력)할 방법이 있는지. 현재 설계는 "IDE 터미널에서 답하기" 안내만 함

---

## 13. 결정 기록
| 날짜 | 결정 | 이유 |
|---|---|---|
| 2026-11-10 | 백엔드 Rust, 프론트 React/TS | 단일 바이너리 배포, Windows PTY 지원, 나중에 Tauri로 같은 코어 재사용 |
| 2026-11-10 | 이름 pitwall, 이름에 "Claude" 넣지 않음 | 상표 문제 회피 |
| 2026-11-10 | 상태 판단은 hook 하나로만 | observed와 owned 세션을 같은 경로로 처리, 출력 파싱 의존 제거 |
| 2026-11-10 | 권한 타임아웃 시 결정을 내리지 않음 | pitwall이 대신 허용하는 일이 없도록 |
| 2026-11-10 | git은 명령 실행 방식 | worktree 지원, 사용자 git 설정 존중 |
| 2026-11-10 | `needs_input`은 `Notification.notification_type`으로 판별 | 공식 문서에 타입 필드가 있음. 메시지 문구 해석보다 안정적 |
| 2026-11-10 | hook 명령에 실행 파일 절대 경로 사용 | PATH 의존 제거. 개발 빌드와 Windows에서 바로 동작 |
| 2026-11-10 | WebSocket 토큰은 `Sec-WebSocket-Protocol`로 전달 | 브라우저 WebSocket은 Authorization 헤더 불가. 쿼리는 로그 노출 위험. 쿠키는 쓰지 않는 원칙 |
| 2026-11-10 | Windows `runtime.json`은 별도 ACL 설정 없음 | `%USERPROFILE%` 기본 ACL이 사용자, SYSTEM, Administrators만 허용. 직접 ACL 조작은 unsafe Win32 API가 필요해 M1 범위 대비 위험이 큼 |
| 2026-11-10 | Origin 없는 요청은 토큰만 검사 | `pitwall hook`은 브라우저가 아니라 Origin을 보내지 않음. 브라우저 공격은 Origin 검사와 토큰으로 막힘 |
| 2026-11-10 | UI 한국어/영어 지원, 사전 파일 방식 | 사용자 요청. 문구가 적어 i18n 라이브러리 없이 충분. CLI는 오픈소스 관례대로 영어만 |
| 2026-11-14 | `PostToolUse`는 활동 로그를 쌓지 않고 "현재 작업" 표시만 지운다 | 8장 UI 설계는 세션 카드에 활동 "로그"가 아니라 현재 활동 한 줄만 보여 준다. `Session`에 로그 필드가 없고 M1 완료 기준에도 로그 요구가 없다. 과거 활동 기록이 꼭 필요해지면 그때 별도 마일스톤으로 설계한다 |
| 2026-11-14 | owned 세션의 첫 지시는 `claude "<prompt>"` 실행 인자로 넘긴다 | PTY에 입력을 쓰려면 claude가 입력을 받을 준비가 됐는지 타이밍을 맞춰야 해서 깨지기 쉽다. 실행 인자는 공식 CLI가 지원하고 타이밍 문제가 없다 |
| 2026-11-14 | owned 세션은 첫 hook 전까지 tag 문자열을 id로 쓰고, 첫 hook에서 `session_id`로 바꾼다 | `Session.id`는 Claude `session_id`라는 5.1 정의를 지키면서 spawn 직후부터 보드에 보여야 한다. 바꿀 때 removed/upserted를 보내고 `origin.tag`로 이어 준다 |
| 2026-11-14 | tag는 HTTP 헤더 `X-Pitwall-Session-Tag`로 보낸다 | hook JSON 본문을 그대로 전달하는 4.2 원칙 유지. 본문을 다시 직렬화하지 않아도 된다 |
| 2026-11-14 | 살아 있는 owned 세션의 tag로 다른 `session_id`가 오면 observed로 처리 | 세션 안에서 띄운 하위 claude가 env를 물려받아 owned 세션 카드를 가로채는 일을 막는다. `/clear`처럼 앞 세션이 끝난 뒤면 다시 묶는다 |
| 2026-11-14 | Windows에서 `claude`가 배치 파일이면 `cmd.exe` 특수 문자가 든 첫 지시는 거부 | 배치 파일 인자는 `cmd.exe`가 다시 해석해 명령 주입이 가능하다 (BatBadBut). 첫 지시 없이 띄운 뒤 터미널에서 입력하면 된다 |
| 2026-12-04 | owned 세션의 첫 지시 앞에 `--`를 넣는다(`claude [--settings <파일>] -- "<prompt>"`). `-`로 시작하는 첫 지시는 거부하지 않는다 | 첫 지시가 `--dangerously-skip-permissions`·`-p foo`처럼 `-`로 시작하면 claude 옵션으로 읽혔다. 공식 CLI 문서(cli-reference)는 `--`를 따로 적지 않아 직접 확인했다: Claude Code 2.1.335, npm `claude.cmd`를 거쳐 `claude --settings s.json -- "--version"`은 버전을 찍지 않고 지시로 받았고, `--` 없이는 버전을 찍었다. `--`는 `cmd.exe` 특수 문자가 아니라 배치 파일 규칙(위 줄)과 겹치지 않는다 |
| 2026-11-14 | Windows ConPTY의 시작 커서 질의 하나는 서버가 답한다 | portable-pty가 `PSEUDOCONSOLE_INHERIT_CURSOR`로 ConPTY를 만들어, 답이 없으면 브라우저가 붙을 때까지 claude가 멈춘다. 링버퍼에 질의를 남기면 나중에 붙은 xterm.js가 답을 claude 입력으로 보내므로 떼어 낸다 |
| 2026-11-14 | 기존 worktree는 `git worktree list`에 있는 경로만 허용 | API로 임의 폴더에서 프로세스를 띄우지 못하게 한다 |
| 2026-11-14 | M2 새 세션 창의 기존 worktree는 경로 직접 입력 | worktree 목록 API는 M4(`/api/projects/:id/git`) 범위다. M2에서 API를 늘리지 않고, 서버 검증(4.6)으로 임의 폴더 실행은 막힌다 |
| 2026-11-14 | 브라우저는 터미널마다 연결당 `pty.attach`를 한 번만 보내고 출력을 직접 보관한다 | 서버에 detach 메시지가 없어 attach할 때마다 링버퍼가 다시 오면 화면에 같은 내용이 두 번 그려진다(React StrictMode 이중 마운트, 화면 전환). 연결당 한 번이면 링버퍼 → 실시간 순서가 한 번만 온다 |
| 2026-11-14 | 접속 토큰을 메모리 변수 대신 `sessionStorage`에 보관 | M2 완료 기준("새로고침 후에도 화면이 복원된다")과 메모리 전용 저장이 충돌한다. `sessionStorage`는 `localStorage`보다 수명이 짧고(탭을 닫으면 삭제) 쿠키가 아니라 자동 전송되지 않으며 다른 탭·사이트와 공유되지 않아, XSS 외의 공격 표면을 늘리지 않으면서 새로고침 생존 요건을 만족한다 |
| 2026-11-14 | `PendingRequest::Permission.request_id`를 `Option<Uuid>`로 둔다 | `Notification(permission_prompt)`만 온 요청과 타임아웃으로 터미널에 넘어간 요청은 보드에서 답할 방법이 없다. 상태는 `needs_permission`이 맞으므로 요청은 남기고 "답할 수 없음"을 `None`으로 표시한다 |
| 2026-11-14 | 대기 oneshot은 세션 `pending`을 따라간다 | 정리 규칙을 상태 머신(state.rs) 한 곳에 두고, oneshot은 `pending`에서 빠지면 함께 버린다. 같은 세션에서 권한 요청이 겹치면 앞 요청은 결정 없이 터미널로 넘어간다(허용으로 처리되는 일 없음) |
| 2026-11-14 | `pitwall hook PermissionRequest`의 HTTP 타임아웃은 서버 대기(50초) + 5초 | 둘이 같으면 서버의 204나 마지막 순간의 결정과 경합한다. 어느 쪽이든 결과가 "출력 없음"이라 안전하고, 600초 기본 hook 타임아웃보다 충분히 짧다 |
| 2026-12-04 | 루프백 HTTP 클라이언트(hook·statusline·CLI·health 확인)는 프록시 환경 변수를 따르지 않는다(`proxy(None)`). 연결된 계정의 외부 접속은 그대로 따른다 (4.2) | 점검 지적: ureq 3 기본 설정이 `HTTP(S)_PROXY`/`ALL_PROXY`를 읽고 `127.0.0.1`도 예외로 두지 않아, 회사 프록시 환경에서 hook 본문·Bearer 토큰·권한 결정이 프록시(CONNECT 터널 안은 평문)로 나갔다 |
| 2026-12-04 | `pitwall hook PermissionRequest`는 서버 본문을 그대로 쓰지 않고 `hookEventName`·`decision.behavior`·거부 `message`만으로 다시 만든다 (4.4) | 점검 지적(보안 강화): allow/deny만 확인하고 본문을 그대로 넘겨, 포트를 가로챈 응답이 `updatedPermissions`(영구 허용 규칙) 같은 필드를 덧붙일 수 있었다. 서버(`Decision::hook_output`)가 만드는 출력은 그대로 통과한다 |
| 2026-12-04 | `pitwall hook`·`statusline`은 인자 읽기에 실패해도 exit 0으로 조용히 끝난다 (4.2) | 점검 지적: `Cli::parse()`는 인자 오류에 exit 2를 내는데, Claude Code는 hook의 exit 2를 막기로 읽는다. 예전 hook 명령이 새 exe와 인자가 어긋나면 모든 도구 호출과 지시가 막힐 수 있었다 |
| 2026-11-14 | 거부 결정에는 항상 `message`를 넣는다 | 공식 문서가 `message`의 필수 여부를 밝히지 않는다. 사유가 없으면 기본 문구를 쓴다 |
| 2026-12-04 | `/ws` 클라이언트가 없으면 권한 요청을 기다리지 않고 바로 204, 마지막 클라이언트가 끊기면 대기 요청을 만료 | 앱을 닫고 서버만 두면 아무도 답할 수 없는데 Claude Code가 매 요청 50초씩 멈췄다. 결정 없음(204)이라 터미널이 바로 묻고, pitwall이 대신 허용하는 경로는 여전히 없다 |
| 2026-11-14 | 브라우저 알림은 대기 상태로 바뀔 때 한 번, 보드 창에 포커스가 없을 때만 | 재연결 스냅샷이나 새로고침마다 같은 알림이 반복되지 않게 한다. 보고 있는 화면에서 알림은 소음이고, 처음 열 때 이미 대기 중인 세션은 화면에 보인다 |
| 2026-11-14 | 키보드 단축키 `j`/`k` 이동, `a` 허용, `d` 거부. Enter는 쓰지 않음 | 텍스트 입력과 겹치지 않는 한 글자 키. Enter는 포커스된 버튼의 기본 동작과 겹쳐 의도치 않은 허용 위험이 있다. 키보드 거부는 사유 없이(기본 사유) 보낸다 |
| 2026-11-14 | 메모리 경로는 요청 경로와 링크를 푼 실제 경로를 둘 다 검사한다 | `..` 검사만으로는 심볼릭 링크·junction으로 프로젝트 밖이나 허용 안 된 파일에 닿는 것을 막지 못한다. 실제 경로도 "프로젝트 안의 허용된 경로"여야 한다 |
| 2026-11-14 | 메모리 경로에 `\`와 `:`를 받지 않는다 | 구분자를 `/` 하나로 고정해 OS마다 해석이 갈리지 않게 한다. `:`는 Windows 대체 데이터 스트림(`CLAUDE.md:x`)으로 검사를 우회하는 길이다 |
| 2026-11-14 | 텍스트 파일 기준: UTF-8, NUL 없음, 1 MiB 이하. 나머지는 `skipped`로 표시 | 메모리 파일은 사람이 읽는 작은 텍스트다. 큰 파일이나 바이너리를 JSON에 싣지 않고, 숨기지도 않아 사용자가 이유를 알 수 있다 |
| 2026-11-14 | `PUT memory`의 `base_hash: null`은 새 파일 만들기, 부모 폴더는 만들지 않는다 | 충돌 검사 규칙 하나로 "없던 파일"까지 다룬다 (있으면 409). 폴더를 만들면 링크 검사 대상이 늘어난다. `CLAUDE.local.md`처럼 루트에 새로 만드는 경우는 충분히 된다 |
| 2026-11-14 | 해시는 SHA-256 (`sha2` 크레이트) | 충돌 감지가 목적이라 가볍고 표준적인 해시면 된다. 내용 길이 비교 같은 약한 방법은 같은 길이 수정에서 놓친다 |
| 2026-11-14 | 메모리 감시는 루트 비재귀 + `.claude/` 재귀 | 루트를 재귀로 감시하면 큰 저장소(`node_modules`, `target`)에서 Linux inotify 감시 수가 폭증한다 |
| 2026-11-14 | git 상태 조회는 `--no-optional-locks`, git 실패는 422 | 패널 조회가 세션들의 git 작업과 index 잠금으로 부딪히지 않게 한다. 422는 4.6의 git 실패 규칙과 같다 |
| 2026-12-04 | git 명령에 시간 제한(30초, `worktree add` 120초). 넘으면 죽이고 git 실패 | 네트워크 드라이브나 멈춘 post-checkout hook에서 git이 끝나지 않으면 blocking 스레드가 영영 잡혔다 |
| 2026-11-14 | 끝난 세션 지우기 `DELETE /api/sessions/:id` 추가 (M1~M4 밖의 작은 기능). 끝난 상태만 허용 | 끝난 세션이 보드에 계속 쌓이고 지울 방법이 없었다. 살아 있는 세션을 지우면 다음 hook에서 다시 생겨 혼란스럽고 대기 중인 권한 요청을 잃으므로 400으로 막는다 |
| 2026-12-04 | `stale` observed 세션도 `DELETE /api/sessions/:id`로 지울 수 있다 | 터미널 창을 닫은 세션은 `SessionEnd`가 오지 않아 끝나지 않은 채 남고 지울 방법이 없었다. 30분 넘게 hook이 없는 세션이라 다음 hook에서 다시 생겨도 혼란이 적다. 상태 전환이 아니라 목록에서 빼기라 상태 머신 규칙은 그대로다 |
| 2026-11-14 | 보드의 [×] 지우기는 서버가 끝난 상태로 보낸 카드에만 보인다 | 상태 판단은 서버 한 곳이다. owned 세션이 `/clear`로 잠깐 `ended`였다가 다시 살아나는 틈에 지우면 다음 `SessionStart`가 observed로 등록될 수 있지만, 브라우저는 그 경합을 알 수 없어 서버 상태를 그대로 따른다 |
| 2026-12-04 | 앱의 [×]·오른쪽 패널 [세션 삭제]는 끝난 세션과 `stale` observed 세션에 보인다(`Session.canDismiss`). 탭 ×, [끝난 세션 지우기], 자동 지우기는 그대로 끝난 세션만 | 서버가 `stale` observed 세션도 지우게 됐다(PR #175). 터미널 창을 닫아 `SessionEnd`가 안 온 세션을 앱에서 지울 길이 없었다. 판단은 서버 규칙과 똑같이 맞춘다 |
| 2026-11-14 | "방금 변경됨"은 클라이언트가 해시로 판단한다 | `memory.changed`에는 해시가 없다(`{ project_id, path }`). 이벤트를 받으면 목록을 다시 읽어 마지막으로 본 해시나 내가 저장한 응답 해시와 비교한다. 같으면 내 저장이 만든 이벤트라 표시하지 않는다 |
| 2026-11-14 | 메모리 저장 충돌(409)은 자동으로 덮어쓰지 않고 사용자가 고른다 | 세션이 방금 고친 `CLAUDE.md`를 보드가 모르고 지우면 안 된다. 최신 내용을 보여 주고 불러오기나 명시적 덮어쓰기를 고르게 한다 |
| 2026-11-14 | 새 worktree 브랜치 기본값 `session-YYYYMMDD-HHMMSS` | 매번 이름을 지어야 해서 불편하다는 피드백. 타임스탬프는 겹치기 어렵고 `git check-ref-format`을 통과하며, worktree 폴더 이름(`<프로젝트>-<마지막 조각>`)도 그대로 읽힌다 |
| 2026-12-03 | 새 worktree 브랜치 기본값을 서버가 고르는 서킷 이름(`monza`, 겹치면 `-2`…)으로 바꾸고, 기본 기준을 Orca와 같은 순서(`origin/HEAD` → `origin/main` → `origin/master` → `main` → `master`, fetch 없음)로 한다. 새 세션 창에서 기준을 바꿀 수 있다 | 피드백: "세션 시작할 때 이름 너무 길고 왜 main branch에서 시작 안 하냐". 사용자 결정("서킷 이름으로 하자", "orca랑 맞추자"). 쓰이는 이름은 서버만 정확히 알아서 클라이언트가 아니라 서버가 고른다. 지금까지는 메인 폴더 HEAD에서 갈라져, 메인 폴더가 다른 브랜치면 그 커밋까지 따라왔다 |
| 2026-12-03 | 세션 이름은 기본 위치 worktree면 폴더(`pitwall-jarama`) 대신 브랜치(`jarama`)를 쓴다. 새 세션 창을 여는 버튼·메뉴 문구는 "새 worktree…" 대신 "새 세션"(뒤 "…" 없음), 오른쪽 패널의 빈 worktree 안내는 한 줄 | 사용자: "꼭 pitwall- 붙여야 해?", "'새 worktree...' 이름 왜 이래", "1,3 진행". 폴더 이름의 프로젝트 접두사는 같은 부모 폴더의 다른 프로젝트와 겹치지 않게 남기고 화면에서만 뺀다. 창에서 메인 폴더·기존 worktree도 고르므로 "새 worktree"는 맞지 않는다 |
| 2026-11-14 | 사이드바 프로젝트 줄마다 새 세션 [+] 버튼 | 등록한 프로젝트로 세션을 만들려면 멀리 있는 상단 버튼을 눌러 프로젝트를 다시 골라야 했다. 새 세션 창의 `defaultProjectId`를 그대로 쓴다 |
| 2026-11-14 | 오른쪽 패널은 프로젝트를 골랐을 때 전체 보기에서만 보인다 | 패널은 프로젝트 단위라 "전체"나 "미분류"에는 대상이 없다. 크게 보기에서는 터미널 폭이 더 중요하다 |
| 2026-11-14 | 사이드바 프로젝트 줄에 [▶] 바로 시작 버튼 (메인 폴더, 첫 지시 없음, 확인 창 없음) | 사용자 요청: 프로젝트를 누르면 창 없이 바로 claude를 켜고 싶다. 입력이 필요 없는 위치는 메인 폴더뿐이다. 새 worktree는 브랜치·폴더를 만드는 부수 효과가 있어 한 번 클릭으로 하지 않는다. 기존 [+] 창은 그대로 둔다 |
| 2026-11-15 | 프로젝트 줄의 [+] [▶] [×] 세 버튼을 호버/포커스 때 나타나는 [▶] + [⋯] 메뉴로 정리 | 피드백: 줄마다 버튼 세 개가 붙어 어수선하다. 자주 쓰는 바로 시작만 남기고 드물게 쓰는 새 worktree 세션·등록 해제는 메뉴로 옮겼다. 동작과 aria-label은 그대로 |
| 2026-11-15 | 프로젝트별 사용량·비용 집계 `GET /api/projects/:id/usage` 추가 (M1~M4 밖의 새 기능, 백엔드만). Claude Code 트랜스크립트의 `cost-state` 줄을 읽는다 | 사용자 요청: 프로젝트별·전체 토큰 비용을 보고 싶다. Claude Code가 이미 계산해 둔 합계라 가격표를 따로 두지 않는다. 1.3의 "내부 파일 형식에 의존하지 않는다"의 예외로, 이 기능 하나만 "선택 기능"으로 두고 못 읽으면 빈 결과로 처리한다. 다른 기능은 이 파일을 읽지 않는다 (→ 2026-12-02 지움) |
| 2026-11-15 | `cost-state`가 여러 줄이면 `totalCostUSD`가 가장 큰 줄을 쓴다 | 누적값이라 마지막 줄과 같은 경우가 대부분이지만, 파일이 이어 붙거나 일부가 잘려도 작은 값으로 덮어쓰지 않는다 |
| 2026-11-15 | 트랜스크립트 홈을 못 찾거나 폴더·파일이 없거나 줄이 깨져도 오류 없이 건너뛴다 | 트랜스크립트가 아직 없는 새 프로젝트가 많고, 비공식 형식이라 줄 하나가 달라졌다고 전체가 실패하면 안 된다 |
| 2026-11-15 | 사용량 폴더 이름은 프로젝트 루트와 그 worktree 경로로만 만들고, 인코딩 결과가 `.`/`..`/빈 이름이면 읽지 않는다 | 요청이 통제하는 값이 없어 트랜스크립트 홈 밖을 읽을 길이 없다. 그래도 인코딩 함수 한 곳에서 구분자 제거와 특수 이름 거부를 같이 보장한다 |
| 2026-11-15 | UI를 Linear 풍 다크 전용 테마로 교체 (CSS 변수, Inter/JetBrains Mono). 기능·DOM 구조는 그대로 | 피드백: 디자인이 밋밋하다. 라이트/다크 분기를 없애 토큰을 한 벌로 줄이고, 그림자 대신 반투명 테두리와 표면 밝기 단계로 입체감을 낸다. 폰트는 Google Fonts에서 불러오므로 오프라인이면 시스템 폰트로 대체된다 |
| 2026-11-15 | CLAUDE.md의 "내부 파일 형식에 의존하지 않는다" 금지 규칙에 사용량/비용 대시보드(`usage.rs`) 한정 명시적 예외를 추가 | 사용자가 정확한 토큰·비용을 위해 이 형식을 읽는 것을 명시적으로 요청했다. 규칙을 몰래 어기지 않고 범위를 좁혀 문서로 남긴다. 포맷이 바뀌면 빈 결과로 떨어지고 다른 기능은 이 파일을 읽지 않는다 (→ 2026-12-02 지움) |
| 2026-11-15 | 트랜스크립트 폴더 이름 인코딩을 "`:`, `\`, `/`만 `-`"에서 "ASCII 영문/숫자가 아닌 모든 문자를 하나씩 `-`"로 수정. 비ASCII는 같은 규칙으로 보수적 처리 | 실측 결과 점·공백·밑줄·괄호 등도 `-`가 된다. 이전 규칙은 이런 경로의 폴더를 못 찾아 사용량이 빈 결과가 됐다. 인코딩 결과가 `[A-Za-z0-9-]`뿐이라 `.`/`..`/NUL 별도 거부는 불필요해졌다. 비ASCII 실제 동작은 미확인 |
| 2026-11-15 | 프로젝트 이름 클릭(필터)과 오른쪽 패널 열기를 분리한다. 패널은 [⋯] 메뉴의 "메모리/Git 보기"로만 열고 `panelProjectId`를 필터와 별도 상태로 둔다 | 피드백: 프로젝트를 누르면 왜 자꾸 옆에 메모리/git 패널이 떠서 헷갈린다. 이전 결정("프로젝트를 골랐을 때 전체 보기에서만 패널을 보인다", 2026-11-14)을 대체한다. 목록 거르기는 자주, 패널은 가끔 쓰므로 가끔 쓰는 쪽을 명시적 동작으로 옮겼다 |
| 2026-11-15 | 사용량/비용 대시보드는 프로젝트마다 `GET /api/projects/:id/usage`를 불러 브라우저에서 합친다. 전체 집계 API는 만들지 않는다 | 사용자 지시. 프로젝트가 몇 개 안 되고 API 표면을 늘리지 않는다. 한 프로젝트가 실패해도 나머지는 보이고 합계에서만 빠진다 (→ 2026-12-02 지움) |
| 2026-12-02 | 서버 사용량 API(`GET /api/projects/:id/usage`)와 `pitwall-core/src/usage.rs`를 지우고 CLAUDE.md의 사용량 예외를 뺀다. 세션 복원이 쓰는 트랜스크립트 홈 계산은 `paths::claude_projects_dir`로 옮긴다 | M6.9에서 앱 화면을 빼고 웹도 지워 부르는 클라이언트가 없다. Claude Code 내부 형식을 읽는 코드를 줄인다(사용자 결정) |
| 2026-11-15 | 보드/대시보드 전환은 라우터 없이 `App`의 `view` 상태 하나로 한다 | 화면이 둘뿐이고 새로고침 뒤 복원 요건이 없다. 의존성을 늘리지 않는다 |
| 2026-11-15 | UI 디테일 개선: 직접 그린 SVG 아이콘 세트(`Icon.tsx`), 빈 상태 컴포넌트(`EmptyState.tsx`), 워드마크, 언어 세그먼트 컨트롤, 다크 스크롤바, 8px 배수 간격. 기능은 그대로, 접근성 레이블 유지 | 피드백: 색만 바꿨지 여전히 허접하다. 텍스트 문자 버튼, 텅 빈 화면, 과한 여백이 원인이다. 외부 아이콘 라이브러리는 의존성만 늘려 쓰지 않는다 |
| 2026-11-15 | 대시보드 비용에 "(API 환산, 참고용)" 안내를 붙이고 토큰 사용량을 비용만큼 강조 | 사용자가 정액제라 비용은 청구액이 아닌 API 환산값이다. 오해를 막고 실제로 의미 있는 토큰 사용량을 비중 있게 보여 준다 |
| 2026-11-20 | 프로젝트 추가를 경로 직접 입력에서 "자동 탐색 후보 고르기"로 바꾸고 `GET /api/discover`(`pitwall-core::discover`)를 추가한다. 경로 직접 입력은 대화상자 안에 접어서 남긴다 | 사용자 요청: 폴더 경로를 매번 타이핑하는 게 불편하다(herdr, orca 참고). 홈 아래 흔한 개발 폴더를 깊이 2단계까지만 훑어 `.git` 디렉터리가 있는 폴더를 후보로 낸다. 자동 탐색에 없는 폴더도 있으므로 직접 입력은 없애지 않는다 |
| 2026-11-20 | 탐색은 요청 값 없이 서버가 만든 홈 경로만 읽고, 후보 폴더 안·`node_modules`·숨김 폴더·심볼릭 링크는 따라가지 않으며 100개로 자른다 | 사용자 홈 전체를 재귀로 훑으면 느리고(`node_modules` 등) 링크로 엉뚱한 곳을 읽을 수 있다. 깊이와 개수를 고정해 비용 상한을 둔다. 후보를 고른 뒤 등록은 기존 `POST /api/projects` 검증을 그대로 거친다 |
| 2026-11-20 | Windows에서 탐색 루트에 홈이 속한 드라이브 루트(`C:\git` 등)를 추가한다. 다른 OS는 홈 아래만 | 실사용: 저장소가 `C:\git`에 모여 있어 홈 아래만 보면 결과가 0개였다. 드라이브 루트도 서버가 홈 경로에서 계산한 값이라 요청 값이 들어오지 않고, 같은 이름 목록·깊이 2·100개 상한이 그대로 적용된다 |
| 2026-11-20 | 대시보드를 숫자 나열에서 SVG 막대(프로젝트별 비용, 세션 상태 분포, 카드 안 모델별 비용)로 보강. 차트 라이브러리는 쓰지 않는다 | 사용자 요청: 숫자만 나열하지 말고 시각화. 막대 몇 개를 그리려고 의존성을 늘리지 않고, 값도 텍스트로 같이 둬서 색에만 의존하지 않는다 |
| 2026-11-20 | 모델별 사용량 상세: 카드에 접이식 전체 모델 표, 대시보드 상단에 전 프로젝트 합산 모델별 비용·토큰 막대를 추가한다. API 변경 없이 web/만 바꾼다 | 사용자 요청: 어떤 AI를 썼고 토큰을 어떻게 썼는지 자세히. `by_model`에 이미 토큰 종류별 값이 있다. 기존 상위 3개 요약은 한눈에 보기용이라 유지하고 상세는 접어 카드를 길게 만들지 않는다. 총 토큰에서 `thinking_tokens`는 뺀다(출력에 포함 여부 미확인이라 이중 계산 방지) |
| 2026-11-20 | 대시보드를 Grafana 풍 모니터링 보드(패널 grid, 큰 숫자 스탯 타일, 격자선 있는 그래프 패널, 섹션으로 나뉜 프로젝트 패널)로 다시 디자인한다. 8px 밀도 규칙은 대시보드에서 16~20px 패널 간격/패딩으로 완화 | 사용자 피드백 "빽빽해서 보기 싫다", "Grafana 느낌으로 모니터링처럼". 데이터·API·텍스트 라벨은 그대로고 `Dashboard.tsx`, `charts.tsx`, CSS만 바뀐다 |
| 2026-11-20 | 대시보드에서 보던 세션으로 돌아가는 칩을 상단 바에 추가한다 (`TopBar`의 선택 prop `resumeSession`). 상태(`focusKey` 유지)와 [보드] 토글 동작은 그대로 | 사용자 피드백: "어떻게 돌아가는지 모르겠다". 돌아가는 길(보드 토글)은 이미 있었지만 눈에 띄지 않았다. 새 상태를 만들지 않고 기존 `onViewChange('board')`를 부르는 버튼만 더한다 |
| 2026-11-20 | 사이드바 [프로젝트 추가]를 PROJECTS 섹션 맨 위로 옮긴다 | 사용자 요청. 프로젝트가 늘면 목록 맨 아래 버튼이 멀어진다 |
| 2026-11-20 | 프로젝트 줄에 상태 종류별 색 점 + 개수를 보여 준다 (개별 프로젝트만, 종류당 하나). 새 API 없이 이미 가진 `sessions`로 센다 | 사용자 요청(herdr/orca처럼 한눈에). 세션마다 점을 찍으면 많을 때 한 줄을 넘기므로 종류별 하나로 압축. 색만으로 구분하지 않도록 숫자와 `title`을 같이 둔다 |
| 2026-11-20 | 세션 카드 전체 클릭으로 크게 보기를 연다. 카드는 포커스를 받지 않고 기존 제목 버튼이 키보드 접근을 맡는다. 안쪽 버튼·링크 클릭은 `closest('button, a')`로 걸러 버블링으로 열리지 않게 한다 | 사용자 요청. article에 `role=button`을 얹으면 안쪽 버튼이 중첩 인터랙티브가 되어 접근성이 나빠진다. 제목 버튼을 유지하는 쪽이 더 단순하고 안전하다 |
| 2026-11-30 | 분할 보기(`SplitView`): 세션을 최대 4개까지 고정(pin)해 나란히 본다. 고정 상태는 `App`의 `pinnedKeys`(sessionKey 배열) 하나이고 새 API·서버 상태는 없다. 보드 단축키와 오른쪽 패널은 분할 보기에서 끈다. 분할 보기를 잠시 숨기는 기능은 두지 않는다 | 사용자 요청(Orca Split Anything). `PtyHub`가 tag별 다중 구독을 이미 지원해 데이터 계층은 그대로다. 4개는 xterm 인스턴스와 PTY 구독이 칸마다 붙는 브라우저 부담과 칸 크기 한계 때문이다. 단축키는 화면에 안 보이는 세션에 a/d가 가는 사고를 막으려고 껐고, 숨김 토글은 상태가 하나 더 늘어서 필요가 확인되면 추가한다. owned 세션은 id 교체 틈에 고정이 풀리지 않게 tag(`sessionKey`)로 고정한다 |
| 2026-11-30 | 중지한 세션은 터미널 상태가 된 `session.upserted`를 보고 `DELETE`를 자동 호출해 카드를 지운다(프론트만, 새 API 없음). 사용자가 중지하지 않고 스스로 끝난 세션은 자동으로 지우지 않는다 | 사용자가 중지 후 [×]를 또 누르는 게 번거롭다고 함. stop 응답 직후에는 터미널 상태가 아니어서 DELETE가 거절될 수 있어 상태 변화를 기다린다. 끝난 세션의 결과는 보고 싶을 수 있어 중지 의사를 밝힌 경우만 지운다 |
| 2026-11-30 | 크게 보기 탭 줄은 같은 프로젝트 세션만 보이고 `Alt+→/←`로 이동한다. `Ctrl+Tab`은 쓰지 않는다. `Alt+←/→`는 입력칸·터미널 포커스일 때 무시한다 | 프로젝트가 많으면 전체 목록 탭이 섞여 찾기 어렵다. `Ctrl+Tab`은 브라우저가 가로챈다. 터미널에서 Alt+화살표는 단어 이동이라 `j`/`k`와 같은 규칙으로 무시한다. 브라우저 뒤로/앞으로와 겹치지만 크게 보기에서 `preventDefault`한다 |
| 2026-11-30 | 사이드바 프로젝트 줄에 끝난 세션 점을 더한다: `done`(ended+stopped)과 `failed` 두 종류만, 살아 있는 점 뒤에 | Orca처럼 완료된 세션을 한눈에 보려는 요청. stopped와 ended는 둘 다 "끝남"이라 합쳐 한 줄에 들어가게 하고 실패만 빨강으로 구분한다 |
| 2026-11-30 | Flutter 데스크톱 클라이언트(`app/`, M5) 도입. 서버·API는 그대로, `web/`은 Flutter가 기능을 다 따라올 때까지 유지. 이전 Tauri 계획(`desktop/`)은 이것으로 대체 | 사용자 결정: 더 가볍고 예쁜 네이티브 앱. Chromium 없이 Skia/Impeller로 그려 빈 앱 release 빌드가 약 25MB이고 위젯을 직접 그려 꾸미기 자유도가 높다. 기존 API의 클라이언트일 뿐이라 서버 위험이 없고, 웹을 유지해 기능 공백이 없다. 코어를 FFI로 링크하지 않아 앱과 서버를 따로 고칠 수 있다 |
| 2026-12-02 | 브라우저 UI(`web/`, React+Vite)를 지우고 Flutter 앱만 클라이언트로 둔다. 서버는 정적 파일 내장(`rust-embed`, `embed.rs`, `build.rs`의 `web/dist`)과 브라우저 열기(`webbrowser`)를 빼고 API·hook·`/ws`만 둔다. 그 밖의 경로(`/` 포함)는 404. 시작 로그에 토큰이 든 URL을 찍지 않는다. `serve --no-open`은 앱이 넘기므로 받기만 하고(숨김, 하는 일 없음) 남긴다. Host·Origin·토큰 검사와 `Sec-WebSocket-Protocol` 토큰 경로는 그대로 | 사용자 결정("웹은 왜 유지해? 지금 app만 유지하면 되잖아. 웹 지워."). 앱이 웹 기능을 따라왔고 새 기능은 앱에만 들어가 웹이 뒤처졌다. 두 클라이언트를 맞추는 비용, CI의 npm 단계가 없어진다. 보안 검사는 약하게 하지 않는다: 브라우저 UI가 없어도 다른 사이트가 localhost로 보내는 요청은 막아야 한다 |
| 2026-11-30 | Flutter 분할 화면은 제자리 분할(크게 보기에서 [Split] → 그 자리에서 둘로, 경계선 드래그, 닫으면 합쳐짐, 최대 4칸). 웹의 핀 고정 → 별도 분할 보기 방식은 앱에 쓰지 않는다 | 사용자 피드백: "split 누르면 해당 화면에서 좁아져야지 뭔가 창이 뜨는듯한 느낌이자나... 창이 바로 나뉘어야지". VS Code/tmux 방식이 보던 맥락을 잃지 않는다. 4칸 제한은 웹과 같은 이유 |
| 2026-12-03 | 크게 보기 분할을 orca 방식으로: 칸마다 탭 줄(화면 전체 탭 줄·칸 머리줄·고르기 칸 없음), 세션은 칸 하나에만, 빈 칸은 닫힘, 칸 수 제한 없음(최소 크기만), 배치는 프로젝트마다 `app_settings.json` `split_layouts`에 저장·복원(보드로 나가도 남음), 탭 ×는 owned를 확인 없이 중지 | 사용자 요청 "orca랑 split 기능 똑같이". 칸 하나 = 세션 하나 구조라 이미 칸에 있는 탭을 끌면 원래 칸이 닫혀 4칸이 3칸이 되고, 세션 하나뿐인 프로젝트는 나눌 수 없었다. 칸 수·저장·탭 ×는 사용자가 orca 쪽을 골랐다 |
| 2026-11-30 | Flutter 앱 상태 관리는 `ChangeNotifier`(Flutter 기본) | riverpod보다 단순한 쪽. 상태가 연결 하나와 세션·프로젝트 목록뿐이고, 의존성을 늘리지 않으며 테스트에서 컨트롤러를 바로 만들어 쓸 수 있다. 화면이 늘어 상태가 얽히면 그때 다시 본다 |
| 2026-11-30 | Flutter 앱은 REST와 `/ws` 모두 `Authorization: Bearer` 헤더로 토큰을 보내고 `Origin`을 붙이지 않는다. 서버 변경 없음 | `dart:io`는 WebSocket에도 헤더를 붙일 수 있고, 서버 `has_token`은 `/ws`에서도 Bearer를 받는다. Origin 없는 비브라우저 클라이언트 규칙(`pitwall hook`과 같은 경로)이라 서버를 고칠 필요가 없다. 토큰을 하위 프로토콜에 싣지 않으면 업그레이드 응답·프록시 로그에 남을 여지도 줄어든다 |
| 2026-11-30 | Flutter 앱 폰트(Inter, JetBrains Mono)는 `google_fonts` 실행 중 다운로드 대신 번들(OFL 라이선스 파일 포함)로 한다. M5.1에서는 폰트 파일을 `app/assets/fonts/`에 넣지 못해, 이름과 시스템 대체 목록(웹 CSS와 같은 순서)만 지정했다. 파일을 넣고 `pubspec.yaml`의 `fonts:`에 등록하면 코드 변경 없이 적용된다 | 오프라인에서도 같은 모양이고, 앱이 외부로 요청을 보내지 않는다(텔레메트리 없음 원칙과 같은 방향). M5.1 작업 환경에서 외부 다운로드가 막혀 있었다. 웹도 Google Fonts를 못 받으면 같은 시스템 폰트로 떨어지므로 지금 모양은 오프라인 웹과 같다 |
| 2026-11-30 | Flutter 앱에 라이트 테마를 더한다(다크/라이트/시스템, 기본 시스템). 토큰은 같은 이름의 두 벌, 선택은 `%APPDATA%\pitwall\app_settings.json`. `path_provider` 없이 `APPDATA` 환경 변수로 찾는다. 터미널 색도 따른다. 웹은 다크 전용 그대로 | 사용자 요청("밝은 테마도 넣어줘 나 보여줄때 라이트로 보여줘"). 같은 이름의 토큰이면 위젯은 그대로 두고 값만 바뀐다. Windows만 대상이라 플러그인 의존성을 늘리지 않는다. 설정 파일은 비밀이 없는 화면 설정 전용으로 `runtime.json`과 분리한다 |
| 2026-11-30 | 앱 터미널: `Ctrl+C`는 항상 PTY로, 복사는 `Ctrl+Shift+C`, 붙여넣기 `Ctrl+V`/`Ctrl+Shift+V`. xterm 패키지 기본 `Ctrl+A` 전체 선택은 뺀다. 재연결 때 화면 지우기는 터미널 객체를 새로 만들어 한다 | 선택 영역이 있을 때 `Ctrl+C`를 복사로 바꾸면 claude를 멈추려던 입력이 사라질 수 있다(Windows Terminal의 기본과 같은 편을 고름). `Ctrl+A`는 셸에서 줄 처음 이동이다. `xterm` 4.0.0에는 reset API가 없어 새 객체가 가장 확실하다 |
| 2026-12-02 | 앱 터미널에 `Shift+Insert`(붙여넣기, `Ctrl+V`와 같이 텍스트가 없으면 이미지 키)와 `Ctrl+Insert`(복사)를 더한다 | 사용자 보고("claude에서 shift + insert 누르면 원래 붙여넣기 되잖아, pitwall에서 켠 claude code에서는 안 된다"). 앱이 xterm 기본 단축키 표를 자기 표(`terminalShortcuts`)로 바꾸면서 두 키가 빠졌고, `Shift+Insert`가 Insert 키 코드(`ESC [2;2~`)로 PTY에 갔다. Windows 터미널의 표준 복사·붙여넣기 키라 터미널 입력을 돕는 키로 본다(2026-12-01 "앱 단축키 없앰"이 남긴 범위 안) |
| 2026-12-02 | 앱 터미널에 파일 끌어다 놓기: 런너가 `DragAcceptFiles`/`WM_DROPFILES`로 받아 `pitwall/window` `filesDropped`로 넘기고, 앱은 놓은 자리의 터미널 칸에 경로를 붙여넣는다(공백 있으면 큰따옴표, 여러 개는 공백). 플러그인 없음 | 사용자 요청("claude code 에서는 원래 파일 끌어서 놔두면 해당 파일에 대한 경로 자동으로 입력 됐꺼든? 근데 pitwall에서 켠 claude code는 그게 안돼"). Windows Terminal이 경로를 글자로 넣어 주고 Claude Code가 해석하므로 앱도 경로만 넣는다. `desktop_drop` 같은 플러그인은 개발자 모드가 필요해 알림·창 버튼처럼 런너 채널로 한다. OLE `IDropTarget`은 끄는 동안 칸 표시를 할 수 있지만 COM 구현이 크고, 놓는 순간만 있으면 되어 `WM_DROPFILES`로 충분하다. 관리자 권한 실행에서 안 되는 것(UIPI)은 받아들인다(사용자 확인) |
| 2026-12-04 | 앱 터미널에서 `Ctrl`+클릭한 경로(드라이브 절대 경로, 세션 workspace 기준 상대 경로, `:줄` 무시, 있는 경로만)를 탐색기로 연다. 폴더는 그 폴더, 파일은 `/select,`로 고르기만 하고 실행하지 않는다 | 사용자 요청("파일 위치 줄 때 ctrl + click 하면 그 폴더 켜지게, orca나 기본으로 제공되는 key"). Orca·VS Code 터미널이 `Ctrl`+클릭으로 링크를 연다. 터미널 출력은 믿을 수 없어 파일을 기본 앱으로 열지 않는다 |
| 2026-12-02 | 파일 끌어다 놓기는 Flutter 화면 자식 창에도 `DragAcceptFiles`를 걸고 `SetWindowSubclass`로 그 창의 `WM_DROPFILES`를 받는다 | 바로 위 행의 [확인 필요]를 설치본에서 확인했다: 최상위 창에만 걸면 마우스 아래 자식 창이 파일을 받지 않아 금지 커서가 뜨고 아무것도 오지 않았다(사용자 "마우스가 금지 표시로 바뀌고 파일 안넣어지는데"). 앱은 관리자 권한이 아니었다. 자식 창 서브클래스는 `WM_DROPFILES` 하나만 처리하고 나머지는 엔진 창 프로시저로 넘긴다 |
| 2026-12-04 | 앱은 `board.snapshot_begin`~`board.snapshot_end` 사이에 온 세션만 남긴다. 표시가 없으면(예전 서버) 예전처럼 upsert만 적용한다 | 코드 점검: 밀려서 다시 맞출 때(`Lagged`) 서버 스냅샷은 upsert뿐이라 그 사이 지워진 세션이 유령 카드로 남았다. 재연결 때의 REST 동기화로는 이 경우를 못 잡는다 |
| 2026-11-30 | Flutter 앱은 `/ws`가 열릴 때마다 REST로 세션·프로젝트 목록을 다시 받아 통째로 바꾼다 | 서버 스냅샷은 upsert만 보내서 끊긴 사이 지워진 세션이 남는다. 프로젝트 변경 이벤트도 없다. 웹은 이 동기화를 하지 않지만 앱은 오래 켜 두는 창이라 맞춘다 |
| 2026-12-04 | `/ws` 보드 스냅샷을 `board.snapshot_begin`/`board.snapshot_end`로 감싼다(6.2) | 연결 중에 이벤트가 밀려 다시 맞출 때는 upsert만 다시 보내서, 그 사이 놓친 `session.removed`의 세션이 유령 카드로 남았다. 끝 표시에서 목록을 통째로 바꾸면 REST 재조회 없이도 맞는다 |
| 2026-12-04 | `/ws` 클라이언트 메시지 크기 상한 8 MiB(프레임도 같음) | tungstenite 기본(메시지 64 MiB)에 기대고 있었다. 붙여넣기 `pty.input`을 나눠 보내지 않으므로 큰 로그 붙여넣기는 들어가게 1 MiB보다 넉넉히 둔다 |
| 2026-11-30 | 서버 자동 실행·종료를 M5.5에서 M5.1+로 앞당긴다 | 사용자 불편: 앱 X를 눌러도 서버가 남거나, 죽은 서버의 `runtime.json`을 따라가 "서버 없음"에 막혔다. 앱만 켜면 되는 흐름이 분할 화면보다 먼저 필요하다 |
| 2026-11-30 | 설정 포트 bind가 `AddrInUse`/`PermissionDenied`(Windows 10013)면 `127.0.0.1:0`으로 한 번 폴백 | 7311이 Windows 예약 포트 범위(Hyper-V/WSL)에 걸려 서버가 아예 안 떴다. hook과 앱은 `runtime.json`의 포트만 쓰므로 포트가 바뀌어도 된다. 다음 포트를 차례로 찾는 방식은 예약 범위가 넓으면 오래 걸리고 결과가 같다 |
| 2026-11-30 | 앱 알림은 알림 패키지(`flutter_local_notifications`, `local_notifier`) 대신 Windows 런너의 Win32 호출(`Shell_NotifyIconW` 풍선, `FlashWindowEx`, `SetWindowTextW`, `SetForegroundWindow`)을 메서드 채널 `pitwall/desktop`으로 쓴다. 새 패키지 없음 | 두 패키지 모두 Windows 지원은 되지만 Flutter 플러그인이라 Windows 빌드에 심볼릭 링크(개발자 모드)가 필요하다. 이 개발 PC에서 `flutter pub add flutter_local_notifications` 직후 "Building with plugins requires symlink support"가 나왔다. 지금 앱은 플러그인이 하나도 없어 개발자 모드 없이 빌드되고, 사용자마다 빌드 환경을 바꾸게 하고 싶지 않다. 풍선은 Windows 10/11에서 토스트로 보이고, 토스트 API와 달리 AUMID 레지스트리 등록이나 시작 메뉴 바로가기 같은 시스템 변경이 필요 없다. 대가는 알림마다 클릭 대상을 실을 수 없다는 것(11장) |
| 2026-11-30 | 앱 알림 설정은 앱이 `config.toml` `[notifications]`를 직접 읽는다(읽기 전용, 최소 파서). 서버 API는 추가하지 않는다 | 설정을 내려주는 API가 없고 이번 작업은 서버를 바꾸지 않는다. 앱은 이미 같은 폴더의 `runtime.json`을 읽는다. 웹은 이 설정을 읽지 않고 대기 두 종류를 항상 알린다(기본값과 같다). 서버에 설정 API가 생기면 그쪽으로 바꾼다 |
| 2026-11-30 | 앱은 창이 앞에 있어도 화면에 안 보이는 세션(다른 세션 크게 보기, 다른 프로젝트로 거른 보드)은 알린다. 웹은 포커스가 있으면 알리지 않는 규칙 그대로 | 사용자 지시("앱 창이 앞에 있고 그 세션을 이미 보고 있으면 띄우지 않기"). 앱은 터미널 하나에 오래 들어가 있는 일이 많아 다른 세션의 대기를 놓치기 쉽다 |
| 2026-11-30 | 앱 알림 문구는 세션 이름과 상태만. 웹과 달리 권한 요약·Claude 메시지를 본문에 넣지 않는다 | 사용자 지시. Windows 알림 센터에 기록이 남고 잠금 화면에도 보일 수 있어 7장 5항(프롬프트·도구 입력을 남기지 않는다) 취지에 맞춘다 |
| 2026-11-30 | 앱 창 제목 배지는 `pitwall (2)` (웹 탭은 `(2) pitwall`) | 사용자 지시. 작업 표시줄과 Alt+Tab에서 앱 이름이 먼저 보인다 |
| 2026-11-30 | `GET /api/health`(토큰 필요, `{ pid, version }`) 추가 | 앱이 남은 `runtime.json`이 살아 있는 서버인지 알아야 한다. 기존 `/api/projects`도 인증된 GET이지만 pid가 없어 "이 파일을 쓴 바로 그 서버"인지와 끌 대상 pid를 확인할 수 없다. 토큰을 요구해 다른 프로세스가 pid를 캐지 못하게 한다 |
| 2026-11-30 | 서버는 시작할 때 `runtime.json`이 가리키는 서버가 health에 답하면 "이미 실행 중"으로 끝난다 | 폴백 때문에 두 번째 서버가 조용히 다른 포트에 떠 `runtime.json`을 덮어쓰면 첫 서버의 세션이 hook을 잃는다. 응답이 없으면 죽은 파일로 보고 덮어쓴다 |
| 2026-12-04 | 서버는 시작하자마자 `server.lock`을 혼자 열어 쥐고(Windows 공유 모드 0), 못 열면 "이미 실행 중"으로 끝난다. 끝날 때는 자기 pid의 `runtime.json`만 지운다 | `runtime.json` 확인 → health → bind가 원자적이지 않아 동시에 시작한 두 서버가 다른 포트로 둘 다 떴고, 먼저 끝난 서버가 남은 서버의 `runtime.json`을 지웠다. 파일 잠금은 프로세스가 죽으면 OS가 풀어 강제 종료와도 맞는다 |
| 2026-11-30 | 앱 종료 정책: 앱이 띄운 서버만 끈다. 살아 있는 owned 세션이 0개로 확인될 때만 묻지 않고 끄고, 있으면 [백그라운드에 두고 닫기](기본)/[세션까지 모두 종료]/[취소]로 묻는다. 끄기 전 health pid와 `tasklist` 이미지 이름을 확인한다 | 사용자가 따로 띄운 서버나 돌아가는 claude 세션을 앱 종료가 몰래 죽이면 안 된다. 기본을 "남겨 두기"로 해 실수로 Enter를 눌러도 작업이 살아남는다. pid 재사용으로 엉뚱한 프로세스를 죽이지 않게 두 가지를 확인한다 |
| 2026-11-30 | 앱은 죽은 `runtime.json`을 지우지 않는다 | 서버 소유 파일이다. 지우는 순간 새 서버가 쓰는 파일과 경합할 수 있다. 서버가 시작할 때 덮어쓴다 |
| 2026-12-04 | `pitwall hook`·`statusline`은 `runtime.json`의 `pid` 프로세스가 끝났으면 접속하지 않고, 접속 타임아웃을 250 ms로 따로 둔다. 파일은 지금처럼 지우지 않는다 (4.2) | 점검 측정: 앱이 서버를 TerminateProcess로 끄면 파일이 남고, Windows는 닫힌 루프백 포트 접속에 약 2초 걸려 hook이 전송 타임아웃(1초)을 다 썼다(남은 파일 1090 ms, 없을 때 112 ms). 모든 도구 호출마다 PreToolUse·PostToolUse가 1초씩 늦어진다 |
| 2026-11-30 | 서버 실행 파일 경로를 `app_settings.json`의 `server_exe`로도 받는다 (8.1 "경로를 넣지 않는다"의 예외) | 개발 중이나 앱과 따로 설치한 경우 앱 exe 옆에 `pitwall.exe`가 없다. 비밀 값이 아니고 사용자가 직접 넣는 값이며, 파일 이름이 `pitwall.exe`인 절대 경로만 받는다 |
| 2026-11-30 | M5.2(테마)와 M5.1+(`server_exe`)가 따로 만든 설정 읽기를 `app/lib/settings/app_settings.dart`의 `SettingsStore` 하나로 합친다. 테마 저장은 파일을 읽어 `theme`만 바꾸고 나머지 필드는 그대로 쓴다. 읽기는 둘 다 BOM을 건너뛴다 | 같은 파일을 두 코드가 따로 읽고 쓰면 테마 저장이 사용자가 넣은 `server_exe`를 지운다. 사용자가 메모장으로 `server_exe`를 넣으면 BOM이 붙을 수 있다 |
| 2026-11-30 | 앱 터미널의 텍스트 입력은 xterm 내장(`CustomTextEdit`)을 끄고(`hardwareKeyboardOnly: true`) `TerminalPane`이 `viewId`를 넣은 `TextInputClient`로 직접 붙인다. 포커스 노드도 `TerminalPane`이 갖고 크게 보기 진입·재연결·클릭 때 직접 잡는다 | 실서버에서 크게 보기 터미널에 글자가 하나도 안 들어갔다. `xterm` 4.0.0이 `viewId` 없이 `setClient`를 보내 Windows 엔진이 거절했기 때문이다(Enter·화살표만 키 이벤트로 갔다). 패키지는 pub 캐시라 고칠 수 없고 갱신도 드물어, 포크보다 앱 쪽 작은 클라이언트가 덜 무겁다 |
| 2026-11-30 | 앱 M5.3: 새 세션 창의 기존 worktree는 경로 입력 대신 `GET /api/projects/:id/git` 목록에서 고른다(실패·없으면 직접 입력). 사이드바의 "메모리/Git 보기"는 선택 콜백 `onOpenPanels`가 있을 때만 보인다 | 8장이 "git API가 생기면 고르기로 바꾼다"고 적어 둔 것을 앱에서 먼저 한다. 새 서버 API는 없다. 패널은 다른 작업에서 만들고 있어 자리만 두고 병합 때 콜백으로 잇는다 |
| 2026-11-30 | 앱 대시보드(M5.4) 차트는 `fl_chart` 대신 `CustomPainter`로 직접 그린다 | 필요한 차트가 가로 막대 목록과 가로 스택 막대 둘뿐이라 각 수십 줄이면 된다. 패키지를 더하면 의존성과 빌드 크기가 늘고(전이 의존성 포함), 오프라인 빌드 환경에서 받을 수 없을 수 있으며, 축·범례·툴팁 기본 스타일을 Linear 톤과 `context.pal` 두 테마에 맞추려고 덮어쓰는 코드가 오히려 더 길다. 웹도 같은 이유로 라이브러리 없이 SVG로 그린다(8장) |
| 2026-11-30 | 앱의 보드/대시보드 상태는 `BoardController.view` 하나로 두고, 대시보드가 크게 보기보다 우선한다. `setFilter`·`openSession`은 보드로 돌린다 | 웹 `App`의 `view`와 같은 동작(크게 보기 중 대시보드에 가도 `focusKey`가 남아 돌아가기 칩을 만든다). 사이드바가 이미 컨트롤러를 통해 범위를 바꾸므로 같은 곳에서 보드로 돌리면 사이드바를 고치지 않아도 된다 |
| 2026-11-30 | 앱의 메모리/Git 패널은 보드 옆 칸이 아니라 오른쪽에서 밀려 나오는 모달 시트로, `showProjectPanels` 함수로만 연다. 저장하지 않은 수정이 있으면 닫기 전에 확인한다 | 사용자 피드백("왜 자꾸 옆에 나와")대로 명시적 동작으로만 연다. 보드·크게 보기·분할 레이아웃(다른 작업과 병합되는 파일)을 건드리지 않아 병합 충돌이 적고, 크게 보기 중에도 열 수 있다. 바깥 클릭으로 닫히는 모달이라 실수로 편집을 잃지 않게 확인을 둔다 |
| 2026-11-30 | 앱은 `/ws`가 다시 열릴 때마다 모든 프로젝트의 메모리 번호를 올려 열린 패널이 목록을 다시 읽게 한다 | 끊긴 사이의 `memory.changed`를 놓칠 수 있다. 세션 목록을 다시 받는 13장 결정과 같은 이유이고, 패널이 열려 있을 때만 요청이 나간다 |
| 2026-11-30 | 저장 응답이 왔을 때 사용자가 그 사이 더 고쳤으면 앱은 편집을 남기고 기준 해시를 저장 응답 해시로 바꾼다 (웹은 옛 해시를 남겨 다음 저장이 409) | 내 저장이 만든 변경과 충돌한다고 알리는 것은 잘못된 안내다. 해시는 서버가 준 값이라 바깥 변경을 놓치지 않는다 |
| 2026-11-30 | 앱의 화면 이동 상태는 `BoardController`의 `view`·`focusKey` 하나다. 알림 클릭·카드·새 세션은 모두 `openSession`(보드로 돌림), 대시보드 돌아가기 칩은 `setView(board)`로 같은 `focusKey`에 돌아간다. 알림의 "보이는 세션" 판단은 대시보드면 아무 세션도 보이지 않는 것으로 본다 | 사이드바·대시보드·알림을 병합하면서 각자 화면 상태를 따로 두지 않게 했다. 대시보드에서도 칩을 위해 `focusKey`가 남는데, 알림이 이것을 "보고 있다"로 읽으면 대시보드에서 대기 세션 알림이 빠진다 |
| 2026-11-30 | 앱의 크게 보기 같은 프로젝트 탭·`Alt+←/→`·`j`/`k`를 M5.3에서, 제자리 분할을 M5.5에서 앞당겨 함께 만든다. 서버 API 변경 없음 | 분할 칸 고르기와 탭 줄이 같은 "같은 프로젝트 세션" 목록을 쓰고, 분할 중 단축키를 끄는 규칙도 한 곳에서 정해야 한다. 기존 REST/WS와 tag별 여러 구독(`PtyHub`)만으로 된다 (→ 2026-12-01 앱 단축키 없앰) |
| 2026-11-30 | 앱 분할 버튼은 방향을 고르는 두 개([오른쪽으로 나누기] [아래로 나누기])로 하고, 8.1의 "칸의 긴 쪽으로 자동" 규칙은 쓰지 않는다 | 사용자 지시("오른쪽으로/아래로"). 자동 방향은 누르기 전에 결과를 알 수 없다. VS Code도 두 방향을 따로 둔다 |
| 2026-11-30 | 앱 분할 배치는 이진 트리, 칸 위젯은 `GlobalKey`로 옮겨 붙인다. 칸 [닫기]는 확인 없이 칸만 닫는다 | 나눌 때 기존 칸의 터미널을 새로 만들면 256KB 보관 출력으로 다시 그려지며 깜빡이고 스크롤 위치를 잃는다. 닫기는 세션을 죽이지 않으므로 확인이 필요 없다 |
| 2026-11-30 | 앱에서 크게 보기·분할 칸의 owned 세션이 목록에서 사라지면 1.5초 뒤에도 없을 때만 닫는다(이 앱이 지우는 중이면 바로) | owned 세션은 첫 hook에서 `session.removed`와 `session.upserted`가 따로 와서(4.5) 그 틈에 닫으면 터미널이 끊긴다. 웹 `ownedSeen`처럼 영원히 남기면 정말 지워진 칸이 닫히지 않는다 |
| 2026-11-30 | 분할 작업과 대시보드·알림을 병합하면서 분할 배치(`SplitLayout`)를 `FocusScreen` 위젯에서 `BoardController.split`으로 옮긴다. `focusKey`를 따라가던 화면 쪽 사본(`_lastFocusKey`)은 없앤다. 분할 중 알림 클릭·카드·사이드바의 `openSession`은 탭과 같은 규칙(이미 칸에 있으면 그 칸 활성, 없으면 활성 칸을 바꿈)이고 분할은 유지한다. 대시보드로 가도 분할은 남고, 크게 보기를 닫을 때만 버린다 | 위젯에 두면 대시보드로 가는 순간 `FocusScreen`이 사라지며 분할이 날아가 돌아가기 칩이 한 칸으로 돌아온다. 웹도 분할 상태(`pinnedKeys`)를 `App`에 두어 대시보드를 오가도 남고, 분할 중 세션을 열어도 분할을 풀지 않는다. 알림을 눌렀을 때 칸을 새로 만들면 4칸 제한과 부딪히고 사용자가 만든 배치가 바뀌므로, 사용자가 이미 아는 탭 규칙을 그대로 쓴다 |
| 2026-11-30 | 서버·CLI의 자식 프로세스는 Windows에서 항상 `CREATE_NO_WINDOW`로 실행한다(`pitwall_core::process::command` 한 곳, 테스트 코드 포함). 앱의 `tasklist` 실행은 런너 채널 `processImageName`(Win32 `QueryFullProcessImageNameW`)으로 바꾼다 | 사용자 보고("대시보드 누르면 창이 잠깐 떴다 사라짐"). 앱이 `DETACHED_PROCESS`로 띄운 서버는 콘솔이 없어 `git`을 실행할 때마다 새 콘솔 창이 생겼다. GUI 앱의 `tasklist`도 같다. Win32 호출은 창이 없고, Windows 언어마다 다른 출력을 파싱할 필요도 없다 |
| 2026-11-30 | 앱 대시보드를 토큰 중심으로 다시 짠다: 스탯 타일 숫자 22px·축약 표기(정확한 값은 툴팁), 핵심 패널은 "프로젝트별 토큰"(입력/출력/캐시 읽기/캐시 쓰기 쌓은 막대, 총 토큰 순), 비용은 보조 열로. 패널은 요약 → 프로젝트별 토큰 → 모델별 → 프로젝트 상세 펼침으로 줄인다. 못 읽은 프로젝트는 빨간 오류 대신 흐린 "데이터 없음". 웹은 그대로 둔다 | 사용자 피드백 "눈에 잘 안 들어온다, 숫자가 너무 크다, 프로젝트별 토큰 소모량". 사용자는 정액제라 의미 있는 값은 토큰이고 비용은 API 환산 참고값이다. 숫자 계산 규칙과 API는 바꾸지 않아 웹과 같은 합계가 나온다 |
| 2026-11-30 | 앱 사이드바를 프로젝트 → 세션 트리로 바꾸고, 프로젝트 줄 클릭은 보드 거르기 대신 그 프로젝트 터미널을 연다(`openProject`: 승인 대기 > 입력 대기 > 최근 활동, 살아 있는 세션이 없으면 프로젝트 빈 화면). 기존 테스트의 "프로젝트 클릭 = 거르기"는 "프로젝트 클릭 = 터미널"로 의미를 바꿨다 | 사용자 원문: "전체 세션 프로젝트가 섞여있어서 헷갈린다. 그리고 프로젝트 누르면 세션 카드형식으로 나오는데 누름과 동시에 그냥 클로드 터미널창 보여지는게 좋을꺼같고 왼쪽 프로젝트 리스트에서 해당 프로젝트 누르면 리스트 하위로 세션 뭐있는지랑 해당 세션들 상태도 보여지면 좋은꺼깥아 orca 처럼". 거르기는 카드를 한 번 더 눌러야 터미널에 닿는다. 승인 대기를 먼저 고르는 것은 50초 뒤 터미널 프롬프트로 넘어가기 때문이다. 끝난 세션만 있으면 마지막 화면보다 새로 시작할 일이 많아 빈 화면(시작 버튼)을 보인다 |
| 2026-11-30 | 사이드바 세션 줄·프로젝트 줄로 여는 세션은 분할 중이면 활성 칸에 연다(이미 칸에 있으면 그 칸 활성). 살아 있는 세션이 없는 프로젝트를 누르면 분할을 버리고 빈 화면 | 카드·탭·알림과 같은 `openSession` 규칙 하나로 둔다(8.1 "바깥에서 세션 열기"). 빈 화면은 칸 하나가 아니라 범위 고르기와 같은 화면 이동이라 분할을 버린다 |
| 2026-12-02 | 앱 사이드바 B안: 프로젝트마다 id 해시로 정한 색 아이콘(첫 글자)과 색 안내선, 프로젝트 사이 구분선, 인박스를 프로젝트 아래로. 프로젝트 순서는 끌기·[⋯] 위로/아래로 이동으로 바꾸고 앱 설정 `project_order`에 둔다 | 사용자 요청: "각 프로젝트가 구분이 좀 잘 가게… 모던하고 심플하고 깔끔하게", 목업 세 안 중 B, 색은 A처럼 옅게, 위치 변경 = 끌어서 순서 바꾸기. 색을 고르는 설정은 요청이 없어 해시로만 정한다(저장할 것이 없다). 순서는 한 사람의 화면 취향이라 서버 API를 늘리지 않고 앱 설정에 둔다 |
| 2026-11-30 | "전체 세션" 보드는 프로젝트별 머리글로 묶고 미분류를 맨 뒤에 둔다. 트리 펼침 상태는 `app_settings.json`의 `sidebar_expanded`(프로젝트 id 배열)에 저장한다 | 사용자 원문 "섞여있어서 헷갈린다". 펼침은 화면 설정이라 테마와 같은 파일에 둔다(비밀 값 아님). 기본 접힘은 프로젝트가 많을 때 목록이 길어지지 않게 하려고 |
| 2026-11-30 | 앱 펫(8.1 "펫 (앱)"): SVG 렌더링은 `flutter_svg`, 메타데이터는 `app_settings.json`의 `pet` 객체, 파일은 `%APPDATA%\pitwall\pets\<id>\` | 사용자 요청(Orca 펫처럼, SVG 올려서). `flutter_svg`는 플러그인이 아니라 개발자 모드 없이 빌드된다. 화면 설정 전용 파일(8.1 "저장")에 함께 두고, SVG 본문은 클 수 있어 설정 파일이 아니라 펫 폴더에 둔다 |
| 2026-12-02 | 내장 펫을 로봇에서 레이싱 헬멧 드라이버 "피트"로 바꾸고, 상태별 그림 3장(작업 중·나를 기다림·끝남)을 더한다. 쉼 그림에는 SVG 자체 움직임을 넣지 않는다 | 사용자 요청("우리 기본 펫 좀 우리만의 캐릭터로 다시 제공해보자")과 선택("A로 하자", 목업 `pet-character.html`). pitwall(피트 월) 이름과 이어지고, 예전 "피트"의 동그란 몸·보라색을 이어받아 바꿔도 낯설지 않다. 쉼에서 눈 깜박임을 빼는 것은 움직이는 SVG가 있으면 펫 시계가 초당 15장으로 돌아 쉬는 동안의 GPU 절감(4장)이 사라지기 때문이다. 가져온 펫과 같은 경로(`preparePetArt`)로 불러 새 그리기 코드가 없다 |
| 2026-11-30 | 펫 SVG 파일 고르기는 `file_selector` 대신 `dart:ffi`로 Win32 `GetOpenFileNameW`를 별도 isolate에서 부른다 | `flutter pub add file_selector` 직후 "Building with plugins requires symlink support"(개발자 모드 필요)가 다시 나왔다. 알림 때(2026-11-30)와 같은 이유로 플러그인을 들이지 않는다. 런너 C++ 채널을 늘리지 않아도 되고, isolate라 대화상자가 떠 있는 동안 Flutter UI 스레드를 막지 않는다 |
| 2026-11-30 | 펫 그림은 클릭을 통과시키고(`IgnorePointer`) 말풍선만 클릭을 받는다. 오버레이는 셸 `Stack` 한 곳에서 얹고 사이드바 위젯은 고치지 않는다 | "방해되지 않을" 곳이 요구사항이다. 펫이 사이드바 줄이나 터미널 위에 겹쳐도 아래 동작을 막지 않는다. 사이드바는 다른 작업이 크게 고치는 중이라 폭 상수(`Sidebar.width`)만 읽는다 |
| 2026-11-30 | 펫 `done`은 작업·대기에서 끝남으로 바뀐 뒤 4초만, 처음 볼 때 이미 끝나 있으면 `idle` | 끝난 세션이 보드에 오래 남아 `done`을 계속 보이면 "방금 끝남"이라는 뜻이 사라진다. 앱을 켤 때마다 점프하지 않게 알림과 같은 규칙을 쓴다 |
| 2026-11-30 | 펫 SVG 크기 상한을 고정 512KB에서 사용자 설정(`pet.max_svg_kb`: 512KB/2MB/5MB/10MB/20MB, 기본 5MB)으로 바꾼다. 가져오기는 설정 값, 불러오기는 절대 상한 20MB(코드 상수)만 본다. 고를 수 없는 값·깨진 값은 기본값 | 사용자 요청("svg 왜 512 kb 이하야.... 512보다 큰거도 설정할수있게해줘"). 512KB는 근거 없는 값이었고 일러스트 도구가 내보낸 SVG는 쉽게 넘는다. 기본 5MB는 대부분의 내보낸 펫 그림을 받으면서 수십 MB짜리 실수(래스터를 base64로 박은 파일 등)는 막는 선이다. 불러오기에 설정 값을 쓰면 상한을 낮추는 순간 이미 고른 펫이 조용히 내장 펫으로 바뀌므로 절대 상한만 본다. 20MB 절대 상한은 설정 파일을 손으로 고쳐도 넘을 수 없게 코드에 두고, 크기 검사 뒤 디코딩·정규식·미리 파싱을 모두 별도 isolate로 옮겨 수 MB에서도 UI가 멈추지 않게 한다 |
| 2026-11-30 | 앱 화면 문구를 한국어·영어 두 벌로 한다. 추상 클래스 `Strings`를 `KoStrings`/`EnStrings`가 구현하고 화면은 전역 `L`로 읽는다. 언어는 `app_settings.json`의 `language`(`system`/`ko`/`en`, 기본 `system` = Windows 표시 언어가 ko면 한국어, 아니면 영어) | 사용자 요청("영어 ui 도 넣어줘"). 공개 저장소라 한국어를 모르는 사용자가 설치한다. 같은 인터페이스를 구현하게 해서 빠진 키가 컴파일 오류가 된다. `flutter_localizations`/`intl`·ARB 생성은 의존성과 빌드 단계만 늘리고, 이 앱에 필요한 것(단수·복수 두 가지, 같은 숫자 형식)은 사전 메서드로 충분하다. InheritedWidget 대신 전역 사전을 쓴 것은 수백 곳의 호출부에 `context`를 넘기지 않기 위해서다 |
| 2026-11-30 | 언어를 바꾸면 `LanguageScope`가 그 아래 모든 요소를 다시 그리게 표시한다(요소를 새로 만들지 않는다) | 전역 사전은 의존성 추적이 없어 `const` 위젯과 열린 대화상자가 저절로 다시 그려지지 않는다. 앱 전체에 새 Key를 주면 터미널·입력값·분할 상태가 사라진다. 언어 전환은 드문 동작이라 전체 다시 그리기 비용은 문제가 되지 않는다 |
| 2026-11-30 | 영어 문구가 길어 생기는 넘침은 문구를 줄이지 않고 레이아웃으로 막는다: 상단 바 오른쪽은 왼쪽 160px를 남기고 줄여 그리기, 크게 보기 머리줄·분할 칸·세션 고르기 줄은 말줄임, 아주 좁으면 아이콘만 | 영어 문구는 웹 `en.ts`와 같은 말을 유지한다. 창 폭·글꼴에 따라 달라지는 문제라 한국어에서도 같은 장치로 막는다. 넘침은 라이트·다크 × 세 폭 위젯 테스트로 확인한다 |
| 2026-11-30 | 펫 SVG의 CSS 애니메이션은 부분 집합(`animation`, `@keyframes`, transform의 rotate/scale/translate, `opacity`)만 앱이 직접 읽어 움직인다 | 사용자 피드백("svg 펫 올렸는데 별로 움직이는지 모르겠는데"). `flutter_svg`는 CSS 애니메이션을 그리지 않는다. 일러스트 도구가 내보내는 펫 움직임은 거의 요소 단위의 회전·크기·이동·투명도라 이 부분 집합으로 대부분 움직인다. 색·경로 모양 보간이나 SMIL까지 하려면 SVG 렌더러를 새로 만들어야 하고 새 패키지를 들이지 않는 원칙(플러그인 없음)과도 맞지 않는다. 모르는 것은 정지로 떨어져 깨지지 않는다 |
| 2026-11-30 | 움직이는 SVG는 요소마다 "그 요소만 남긴" SVG 층을 만들어 `Stack`에 쌓고 층에 Flutter `Transform`/`Opacity`를 건다(층 32개 상한, 문서 순서로 앞에서부터) | 프레임마다 SVG 문자열을 고쳐 다시 파싱하면 1MB 파일에서 프레임당 수십 ms라 불가능하다. 층 방식은 파싱을 불러올 때 한 번(isolate)으로 끝내고 프레임 비용을 합성(행렬 곱)으로 줄인다. 문서 순서를 지키면 겹침 순서가 원본과 같다. 상한을 넘을 때 큰 요소를 먼저 고르는 우선순위는 두지 않았다: 사용자 SVG에서 큰 요소(꽃·링·아이)는 문서 앞쪽이라 이미 먼저 층을 받고, 잘리는 것은 끝의 작은 꽃잎뿐이며, 요소 면적을 재려면 이미지·경로 경계 계산이 더 필요하다 |
| 2026-11-30 | 펫 크기 설정 상한을 128에서 320px로. 사이드바 위치에서는 사이드바 폭(216px)까지만 보이고 화면 쪽으로 넘치지 않는다. 펫 움직임은 `inactive`(포커스만 잃음)에서도 계속, `hidden`/`paused`에서만 멈춘다 | 사용자 요청("크기도 좀 더 키우고 싶어"). 넘치게 두면 사이드바 옆 터미널 글자를 가린다. 큰 펫은 오른쪽 아래 위치에서 쓴다. Windows 데스크톱은 옆 창을 보기만 해도 `inactive`라 기존 규칙이면 터미널을 보는 동안 펫이 늘 멈춰 있었다. 숨김·최소화에서는 여전히 멈춰 CPU를 쓰지 않는다 |
| 2026-11-30 | M6 범위: UI 개편(+M5 잔여), worktree 작업 흐름과 트레이·단축키, diff 리뷰 루프, 세션 복원, pitwall CLI, GitHub 연동(선택) | 사용자 요청("orca랑 herdr의 장점을 담은거였으면"). 화면 읽기 상태 판정·다른 에이전트·모바일은 범위를 넓혀 핵심(정확한 상태와 사람의 승인)을 흐리므로 뺀다 |
| 2026-11-30 | GitHub 계정은 설정 창에서 원하는 사용자만 연결한다(선택). 토큰은 Windows 자격 증명 관리자 | 사용자 결정("연동하고싶으면 연동할수있게"). 공개 앱이라 GitHub 없이도 모든 핵심 기능이 동작해야 한다 |
| 2026-11-30 | 펫 SVG 크기 상한은 사용자 설정 없이 20MB 고정 | 사용자 피드백("그닥 필요없는거같은데 걍 너무 크면 안받으면되는데"). 고를 이유가 없는 설정을 줄인다 |
| 2026-11-30 | M6 화면 기준은 `docs/mockups/ui-refresh.html`(Pretendard + JetBrains Mono, 커스텀 제목 표시줄, 사이드바 인박스, 설정 창) | 사용자 피드백("너무 허접해보이긴한다", 목업 승인). Windows 기본 제목 표시줄·기본 글꼴·글자 아이콘이 미완성처럼 보였다 |
| 2026-11-30 | M6.0 제목 표시줄은 패키지 없이 런너의 `WM_NCCALCSIZE`(위쪽 캡션만 제거)와 기존 채널 `pitwall/desktop`의 창 명령으로 만든다. 닫기는 `WM_CLOSE`를 보내 시스템 X와 같은 종료 확인을 탄다. Windows 11 스냅 레이아웃(최대화 버튼 hover)은 뺀다 | 새 패키지(window_manager 등) 없이 하라는 지시. 왼·오른·아래 테두리를 기본 계산에 맡기면 크기 조절·그림자·스냅이 그대로 남는다. 스냅 레이아웃은 Flutter 자식 HWND가 클라이언트 전체를 덮어 최상위 창의 `HTMAXBUTTON` 판정을 받으려면 자식 창 서브클래싱과 비클라이언트 마우스 처리가 필요하고 실제 창에서만 확인된다 |
| 2026-11-30 | 상단 바 인박스 버튼은 첫 대기 세션(인박스 정렬 맨 위)의 크게 보기를 연다. 펫 설정은 설정 창 "펫" 칸으로 옮기고 펫 창·버튼은 없앤다 | 사이드바 인박스는 늘 보이므로 스크롤·강조는 할 일이 없다. 같은 설정 UI를 두 곳에 두지 않는다 |
| 2026-11-30 | 보드는 프로젝트별 묶음 대신 상태 묶음(나를 기다림/작업 중/완료)과 필터·카드/목록 전환. 대기 카드의 남은 시간 막대, 모델·토큰 메타, 검사 패널의 변경 파일, "창을 닫을 때 확인" 토글은 넣지 않는다 | 목업 승인(#30). 서버가 요청 마감·모델·토큰·worktree 파일 목록을 주지 않고, 종료 확인에는 끌 설정이 없다. 데이터 없이 그리면 틀린 정보가 되고 새 동작은 범위 밖이다 |
| 2026-11-30 | 작업 중 pill의 고리는 멈춘 고리 대신 천천히 돈다(1.6초). "애니메이션 줄이기"면 멈춘다. 테스트는 공통 설정에서 플랫폼 "애니메이션 줄이기"를 켠다 | 사용자 지시(#30): 멈춘 고리는 작업 중으로 읽히지 않는다. 끝없는 회전이 테스트의 `pumpAndSettle`을 막지 않게 접근성 설정을 존중하는 방식을 골랐다(실제 사용자 설정과 같은 경로). 이 설정은 `AnimationController` forward도 빠르게 하므로 움직임 시간을 재는 테스트는 그 안에서 다시 끈다 |
| 2026-11-30 | 상단 바 찾기 자리는 최대 폭만 차지하고 남는 폭은 전부 오른쪽 묶음 앞으로 보낸다 | 사용자 보고(#30): 최대화하면 상단 바 오른쪽 버튼이 화면 중간쯤에 머문다(4K 3840px에서 창 버튼이 x≈2930). `Flexible(찾기)`와 `Spacer`가 남는 폭을 반씩 나눠 가져 찾기 몫만큼 오른쪽 묶음이 밀렸다 |
| 2026-11-30 | 상단 바를 세 묶음으로: 왼쪽 보드/대시보드 세그먼트 하나, 창 가운데 찾기 자리, 오른쪽 버튼 묶음. 찾기 자리는 360→180px로 줄다가 돋보기 버튼으로 접히고, 그다음 세그먼트·[+ 새 세션]이 아이콘만이 된다. 접힘은 글자 폭을 재서 정한다 | 사용자 피드백(#30): "board랑 dashboard 버튼 위치도 좀 너무 애매하다", "검색은 화면 최소화했을때 창 반응형으로 안되네". 떠 있는 탭 두 개는 찾기 자리 옆에서 버튼인지 탭인지 읽히지 않았다. 창 폭 고정 값(1000px)으로 찾기를 통째로 숨기면 한국어·영어 글자 길이 차이 때문에 한쪽은 일찍 사라지고 한쪽은 넘친다 |
| 2026-11-30 | 상단 바 인박스 버튼은 기다리는 세션이 없으면 그리지 않고, 있으면 "대기 N" 글자가 있는 주황 알약으로 그린다. 새로 생길 때 한 번만 짧게 강조 | 사용자 피드백(#30): "nothing is wating은 뭐냐 저거 저기있으면 누가 알아". 아이콘만 있는 비활성 버튼은 무엇인지, 왜 안 눌리는지 알 수 없었다. 할 일이 없을 때는 자리를 비우고 생겼을 때 글자로 말하는 쪽이 읽힌다. 끝없이 깜빡이는 강조는 산만하고 테스트의 `pumpAndSettle`도 막는다 |
| 2026-11-30 | 크게 보기 머리줄의 [세션 중지]를 없애고 탭마다 닫기 ×(가운데 버튼도 같음)를 둔다. owned 살아 있음 = 중지 확인창 후 중지, 끝남 = 보드에서 지우기, observed = 탭만 닫기. 분할 칸 머리줄은 그대로 | 사용자 피드백(#30): "stop session버튼 따로 두지말고 그 탭에서 닫기버튼 해서 탭닫으면 session 종료되게 하자", "탭 마우스 휠버튼으로도 종료 할수있게". 확인창은 실수로 휠을 눌러 세션을 죽이지 않게 남긴다. observed는 pitwall이 죽일 수 없어 탭만 닫는다. 칸 닫기는 "화면만 합친다"는 기존 규칙과 섞이면 헷갈려서 바꾸지 않는다 |
| 2026-11-30 | M6.4 CLI는 권한 응답(allow/deny) 명령을 만들지 않는다. `send`는 세션이 `needs_permission`이면 `--force` 없이 거절한다 | "권한은 사람만 답한다"(7장, M6). 에이전트가 CLI로 다른 작업자의 권한을 허락하는 길이 생기면 보드의 승인 흐름이 의미를 잃는다. 권한 프롬프트가 뜬 터미널에 스크립트가 "y"·Enter를 넣는 것도 같은 결과라 막는다 |
| 2026-11-30 | M6.4 CLI는 서버 API를 바꾸지 않고 기존 REST/WS만 쓴다. WebSocket 클라이언트는 동기 `tungstenite`(0.29, axum이 이미 쓰는 버전)를 정식 의존성으로 들인다 | 새 crate가 의존성 트리에 늘지 않는다(axum `ws`가 같은 버전을 끌어온다). CLI는 한 번에 연결 하나라 async 런타임 없이 소켓 읽기 시간 제한으로 대기·시간 초과를 처리하는 편이 단순하다 |
| 2026-11-30 | M6.4 CLI 종료 코드: 0 성공, 1 기타, 2 인자, 3 서버 없음, 4 인증, 5 없음, 6 거절, 7 시간 초과 | 스크립트가 "다시 시도할 일(3)", "고칠 일(2, 4, 5, 6)", "더 기다릴 일(7)"을 메시지 파싱 없이 나눠야 한다. 2는 clap의 인자 오류 코드와 맞췄다 |
| 2026-11-30 | M6.4 `spawn`은 위치(`--worktree`/`--main`/`--existing`)를 반드시 하나 받는다 | 앱의 기본값(새 worktree)은 브랜치 이름 제안과 함께라 CLI에서 그대로 쓸 수 없고, 메인 폴더를 기본으로 하면 여러 작업자가 같은 폴더에서 파일 충돌을 낸다 |
| 2026-12-01 | M6.6: 앱 안 업데이트를 넣는다. 알림 + 사용자가 누르는 [업데이트]만(자동 설치 없음), 자동 확인은 설정으로 끌 수 있다(기본 켬). 설치는 새 코드 대신 그 태그의 install.ps1을 쓴다 | 사용자 요청("매번 새로 받는 게 아니라 앱 자체에서 업데이트"). 업데이트는 서버를 재시작해 세션이 끊기므로 사용자가 고른 때에만 한다. 다운로드·체크섬·프로세스 정리·바로가기·제거 등록이 install.ps1에 이미 있어 두 벌을 만들지 않는다. 외부 접속이 처음 생기므로 끌 수 있게 하고 토큰·사용자 정보는 보내지 않는다 |
| 2026-12-01 | M6.5를 GitHub 하나에서 GitHub·GitLab·Jira로 넓힌다. GitHub은 `gh` 로그인을 쓰고, GitLab·Jira는 주소+토큰(Windows 자격 증명 관리자)으로 서버가 직접 확인한다(접근 A). 외부 접속은 서버만, 등록된 주소로만, 사용자가 화면을 열거나 누를 때만 한다(7.3) | 사용자 요청: "37번 github 연결하는김에 jira랑 gitlab도 지원하게 해주자", Orca가 사내망 Jira까지 붙는 것을 참고. B(셋 다 토큰)는 GitHub 토큰까지 보관하고, C(셋 다 CLI)는 Jira 공식 CLI가 없고 사내 PC에 `glab` 설치가 어렵다. 사용자 조건 "성능에 문제없게 하고 pitwall이 버벅거리지않게 메모리나 cpu도 항상 염두"에 따라 주기 작업 없이 화면에 비례해서만 접속한다 |
| 2026-12-04 | M6.5-3은 별도 GitHub 화면 없이 크게 보기 정보 줄 끝 PR 칸(초안 창, CI 칩, 실패 로그를 세션에 보내기), M6.5-2의 GitHub·GitLab은 새 세션 창 [이슈에서]. 푸시는 [푸시하고 올리기]를 누를 때만 서버가 `git push -u`(force 없음), CI는 탭을 열 때·↻만 확인하고 진행 중이어도 다시 묻지 않는다. CI 없는 저장소는 번호만 | 목업 `github-pr.html` 사용자 승인("오 좋다"), 푸시·확인 주기는 "너가 추천하는걸로". 내 PR·리뷰 목록은 GitHub·GitLab 웹이 더 잘해 만들지 않는다(가볍게, M6.7). Jira 이슈 시작은 이미 Jira 화면에 있다 |
| 2026-12-02 | Jira 알림은 서버가 `/ws` 클라이언트가 있을 때만 주기적으로(기본 5분) 상대 시간 JQL로 묻고, 앱이 배지·Windows 알림을 띄운다. Jira 화면은 상단 바 [대시보드] 옆 [◆ Jira] 토글로 연다 | 사용자: "jira를 진짜 많이 봐 내가 담당자 된거, 다 멘션한거, 이런거 진짜 알람오면 좋을꺼같은데", 기록 목록 대신 "알람 온 count같은거 jira 쪽에 띄워주는건 어때", 큰 화면은 목업 A안과 가운데 큰 화면을 골랐다. webhook은 사용자 PC로 닿지 않고, `comment ~ currentUser()`는 놓치거나 잘못 잡아 후보 찾기에만 쓰고 댓글로 확인한다. "화면을 열 때만 접속"(7.3)의 예외라 조건을 좁힌다 |
| 2026-12-01 | M6.5-1 측정: TLS(native-tls)가 들어가며 `pitwall.exe`가 6.57MB → 7.05MB, `crypt32.dll`·`secur32.dll`을 새로 가져온다. 이 둘을 지연 로드(`/DELAYLOAD`, `crates/pitwall-cli/build.rs`)로 바꿔 `pitwall hook`(서버 없음, 50회 평균 6번의 중앙값)이 9.87ms → 9.98ms(+0.1ms). 지연 로드 없이는 10.66ms(+0.8ms). 웹(`web/src/api/types.ts`)에는 계정 타입을 넣지 않는다(웹은 이 API를 쓰지 않는다, hook API와 같은 관례) | 완료 기준 "hook 실행 시간 증가 5ms 이하". 지연 로드한 실행 파일로 gitlab.com에 틀린 토큰을 보내 `unauthorized`(HTTPS 정상)를 확인했다 |
| 2026-12-01 | M6.6: 앱 터미널의 이미지 붙여넣기는 `Alt+V` → `\x1bv`, `Ctrl+V`는 클립보드에 텍스트가 없을 때 같은 키를 넘긴다 | 사용자 보고("pitwall로 켠 claude code는 이미지 붙여넣기가 안 된다"). 앱이 Ctrl+V를 텍스트 붙여넣기로 가로채 이미지만 있을 때 아무 일도 없었다. Windows Claude Code의 이미지 키는 공식 문서상 `Alt+V`이고 클립보드는 Claude Code가 직접 읽는다 |
| 2026-12-01 | 앱 터미널의 `Shift+Enter`는 PTY에 LF(`\n`, `Ctrl+J`와 같다)를 보내 줄을 바꾼다. 그냥 `Enter`는 그대로 제출. 키 안내 문구에 "줄바꿈 Shift+Enter"를 더하고 `Ctrl+C`는 "claude 중단 키"로 적는다 | 사용자 보고: `Shift+Enter`가 제출됐다(xterm 패키지가 `\x1b[13;2u`를 보낸다). Claude Code 공식 문서(interactive-mode "Multiline input", terminal-config): 줄바꿈은 설정 없이 모든 터미널에서 `Ctrl+J` 또는 `\` + Enter. "Ctrl+C는 claude로 보냅니다"는 Ctrl+C가 제출 키처럼 읽혔다 |
| 2026-12-01 | 펫 층은 불러올 때 한 번 비트맵으로 굽고 프레임마다 비트맵만 옮긴다. 작업 중 고리는 12단계 `Timer`로 끊어 돈다 | 사용자 보고("exe 자체가 계속 버벅"). 설치본 실측(세션 2개 작업 중): 1MB 펫 SVG(32층, 바깥 `<g>`에 `feGaussianBlur` 45 마스크와 그림자 필터)로 CPU 코어 1.27개·메모리 1.58GB, 같은 SVG에서 `<style>`만 뺀 정지 그림 0.42개·0.36GB, 펫 끔 0.43개·0.26GB, 펫 끄고 창 최소화 0.002개. Impeller는 래스터 캐시가 없어 층마다 마스크·블러를 프레임마다 다시 그렸고, 펫이 없어도 작업 중 고리 하나가 창 전체를 초당 60번 다시 그리게 했다. 구운 비트맵을 옮기는 것은 지금 층 변환과 같은 모양이고(마스크는 원래도 층 안에서 걸렸다), 9px 고리는 133ms 단계로 돌아도 눈에 띄게 다르지 않다 |
| 2026-12-01 | 크게 보기 오른쪽 검사 패널(340px)을 없애고 칸 아래 한 줄(시작·작업 위치·브랜치)로 옮긴다. 권한 요청은 늘 터미널 위 상자 | 사용자 요청("옆에 세션 보여주는거 밑으로 내릴 수 있나? 시작, 작업위치, 브랜치만"). 프로젝트·상태·출처는 탭 줄·탭·머리줄에 이미 있어 겹쳤고, 340px가 터미널 폭을 줄였다. 패널이 없으니 권한 버튼은 원래 자리 하나로 돌아간다 |
| 2026-12-01 | 앱 성능 2차: 작업 중 고리는 시계 하나를 같이 쓴다. 펫·터미널·사이드바·상단 바·가운데 영역은 `RepaintBoundary`로 나눠 한쪽이 움직여도 다른 쪽을 다시 칠하지 않는다. 움직이지 않는 펫 그림(내장·가져온 정지 SVG)도 한 번 비트맵으로 굽는다. 펫을 끄면 펫 그림을 메모리에 들고 있지 않는다 | 사용자 보고("메모리랑 cpu 사용 진짜 개선", "pet도 버벅", 1차 수정 뒤). 설치본 0.2.1을 펫을 끈 채 재면 CPU 0.39코어·메모리 약 700MB였다. 고리마다 133ms `Timer`가 따로 돌아 고리 6개면 위상이 어긋난 채 초당 최대 45번 창 전체를 그렸다. 셸에 `RepaintBoundary`가 하나도 없어 펫이 움직이는 매 프레임마다 터미널 글자까지 UI 스레드에서 다시 칠했다. 정지 그림은 층이 없어 구운 비트맵을 쓰지 않았고 Impeller는 벡터 그림을 매 프레임 다시 그렸다. 펫을 30fps `Timer`로 끊는 방안은 버렸다: 이 PC에서 33ms Dart `Timer`가 46~113ms로 튀어 펫이 더 버벅인다. 로컬에 Visual Studio가 없어 Windows 빌드 실측은 설치본으로 한다 |
| 2026-12-01 | 앱 터미널 글자 입력을 한 통로(텍스트 입력)로 모으고, 확정 글자는 엔진 입력 버퍼에서 새로 늘어난 부분만 보낸다. 버퍼는 64자를 넘을 때만 비운다 | 글자가 가끔 두 번 쳐졌다. 확정마다 `setEditingState`로 비웠는데, 빨리 치면 비우기가 엔진에 닿기 전에 다음 확정 값(앞 글자 포함)이 와서 앞 글자를 또 보냈다(UI 스레드가 바쁠수록 잦다). 키 이벤트 `character`와 텍스트 입력이 같은 글자를 함께 보낼 수 있는 경로도 없앤다. 실제 Windows IME 순서는 수동 시나리오로 확인한다 |
| 2026-12-01 | 앱 터미널 패키지를 `xterm` 4.0.0에서 `xterm2` 5.5.0(MIT)으로 바꾼다. `windowsPtyMode`를 Windows에서 켜고, 커서 깜박임은 끈다. 텍스트 입력은 계속 `TerminalPane`이 직접 붙인다(`hardwareKeyboardOnly: true`) | pitwall 안의 Claude Code가 무겁고 깜박였다. `xterm` 4.0.0은 2024년 이후 갱신이 없고, 동기화 출력(mode 2026)을 몰라 Claude Code가 화면을 고치는 도중의 반쪽 화면까지 그렸다. `xterm2`는 그 동안 마지막 완성 화면을 그리고, 파서·그리기 할당·배경(같은 색 구간을 한 번에)을 줄였다. 글자는 여전히 칸마다 그린다. 사용법이 같아 import만 바꾸면 됐다. `xterm3`는 AGPL이라 MIT인 pitwall에 넣지 않고, `flutter_alacritty`(Rust 엔진, GPU 글리프 아틀라스)는 API가 달라 다시 붙여야 해서 이번에는 미룬다. 커서 깜박임은 깜박일 때마다 터미널을 다시 그리므로 끈다. `xterm2`의 내장 IME 입력은 키 반복을 키 경로로 보내 통로가 둘이 되므로 쓰지 않는다. 효과는 CI 빌드로 잰다 |
| 2026-12-01 | 앱의 프로젝트 추가는 경로 직접 입력 대신 Windows 폴더 선택 창을 쓴다. 자동 탐색은 폴더 이름 목록에 더해 등록된 프로젝트·세션 작업 폴더가 속한 저장소의 부모 폴더도 훑는다 | 사용자 요청: 경로를 타이핑하지 않고 찾아서 고르고 싶다, `git` 같은 폴더 이름은 사람마다 다르다. 서버가 이미 아는 경로만 힌트로 쓰므로 요청에서 오는 값이 없고, Claude Code 내부 파일은 읽지 않는다. 폴더 선택 창은 플러그인 대신 펫 파일 선택과 같은 dart:ffi 방식(개발자 모드 불필요) |
| 2026-12-01 | 한국어 상태 이름을 한 벌로 맞춘다: 시작 중 / 작업 중 / 승인 대기 / 입력 대기 / 응답 완료(`idle`) / 종료됨 / 실패 / 중지됨. 사이드바 줄과 카드·웹이 같은 이름을 쓴다. `needs_permission`+`needs_input` 묶음 개수의 이름은 "입력 대기" 대신 "대기" | 사용자 요청("유휴, 시작중 이런거 정리"). `idle`이 사이드바에선 "유휴", 카드·웹에선 "대기"여서 나를 기다리는 세션의 "대기"와 겹쳤다. "유휴"는 낯선 말이고 `idle`은 Stop hook = 응답을 끝낸 상태라 "응답 완료"로 쓴다. `ended`는 "완료"/"종료"가 섞여 있어 "종료됨"(중지됨과 같은 꼴). "권한 요청"/"승인 대기"도 섞여 있어 상태 이름은 "입력 대기"와 짝인 "승인 대기", 요청 자체(상자 제목·알림 설정)는 "권한 요청"으로 둔다. 묶음 개수는 권한 요청도 포함하므로 "입력 대기"가 틀린 이름이었다 |
| 2026-12-01 | 화면 문구 정리: 전체 보드 제목은 사이드바 줄과 같은 "전체 세션"(돌아가기 버튼은 동작이라 "전체 보기" 그대로), 사이드바 인박스 제목은 보드 묶음과 같은 "나를 기다림"(짧은 칸·필터는 "대기"), 프로젝트 추가 창의 검색 결과 없음 안내는 숨은 직접 입력칸 대신 [폴더 선택…]을 가리킨다. 말투는 합니다체, 단축키는 Ctrl+K 꼴, 경로 예시는 Windows 구분자 | 사용자 요청(한국어 개선). 같은 화면·묶음을 세 가지 이름으로 불렀고, 직접 입력칸을 폴더 선택 창 뒤로 숨긴 뒤에도 안내가 그 칸을 가리켰다 |
| 2026-12-01 | 앱 크게 보기의 나누기 아이콘 두 개를 탭 줄에서 빼고, 탭 오른쪽 클릭 메뉴와 단축키(Ctrl+\ / Ctrl+Shift+\)로 옮긴다 | 사용자 요청("아이콘들이 여기 저기 있어서 split 저렇게 아이콘 말고 탭 오른쪽 버튼 눌러서 split"). 오른쪽에 파일·worktree 패널이 들어오면 탭 줄 아이콘이 더 늘어난다. 메뉴만 두면 기능을 찾기 어려워 메뉴 항목에 단축키를 같이 적는다. 목업 docs/mockups/worktree-tab.html (→ 2026-12-01 앱 단축키 없앰) |
| 2026-12-03 | 세션 이름 바꾸기: 서버 `Session.name` + `PATCH /api/sessions/:id`, `sessions.json` 기록에 `name`, 앱은 탭 오른쪽 클릭 메뉴 [이름 바꾸기] 하나 | 사용자 피드백("tab 이름 고치게 해주는거"). 저장 위치는 앱 설정 대신 서버(사용자 선택): 알림·사이드바·[이어서 하기]까지 같은 이름이 보이고 앱을 다시 켜도 남는다. 이름은 사용자가 적은 표시용 값이라 프롬프트·출력 기록 금지 규칙에 걸리지 않는다. 여는 방법은 메뉴만(사용자 선택, 더블클릭 없음) |
| 2026-12-03 | 세션 그룹: 그룹 목록은 `config.toml` 프로젝트 항목의 `groups`, 소속은 `Session.group`·`sessions.json` 기록의 `group`. 그룹 CRUD는 `/api/projects/:id/groups`, 옮기기는 `PATCH /api/sessions/:id`에 `group`을 더하고 키가 없으면 그대로로 바꿈. 앱은 사이드바 트리만(A안) | 사용자 피드백(프로젝트 안 그룹)과 결정(A안, 디스크·찌꺼기 최소, 이어서 하기는 원래 그룹, 새 세션은 그룹 없음). 앱 설정에 두면 사라진 세션의 소속이 계속 쌓이고 [이어서 하기]로 이어 받을 수 없다. 서버 기록에 두면 기록·프로젝트와 함께 지워지고 새 파일이 없다. 같은 PATCH에 이름과 그룹을 함께 받으려면 키 없음과 `null`을 구분해야 한다 |
| 2026-12-04 | 세션 그룹 v2: 그룹 없는 세션을 맨 위(제목 줄 없음), 그룹은 폴더 줄. 세션은 그룹 폴더 아무 데나 끌어 넣고, 그룹 줄을 끌어 순서를 바꾼다(`PATCH …/groups/:group_id { position }`). 그룹·세션·프로젝트 줄 오른쪽 클릭 메뉴(공용 `ContextMenuRegion`), 그룹 줄 [⋯]·이름 창 없앰(줄 안 입력칸), 프로젝트 [⋯]는 남기고 "위로/아래로 이동"은 뺌 | 사용자 피드백("그룹핑한거 ui 이상하다", "group도 그안에서 마우스로 이동", "세션도 마우스로 끌어서 group으로", "… 눌러서 하는거보다 편할꺼같아"), 목업 v2 세 안 중 A(폴더) 선택. 순서는 그룹 목록 배열 순서라 새 저장 값이 없다. 프로젝트 [⋯] 유지·이동 항목 제거는 사용자 결정(pitwall-a4 경유) |
| 2026-12-04 | 프로젝트 끌기: 끄는 동안 접지 않고 잡은 줄은 제자리(흐리게), 이름표가 마우스를 따라오고 놓일 자리에 가로선(묶음 위·아래 절반). 2026-12-02의 "끄는 동안 모두 접기"를 없앤다 | 사용자 피드백("세션 많은 프로젝트 밑에 프로젝트 올릴때 여전히 이상해"): 접으면 위 프로젝트 높이만큼 줄이 튀거나 목록이 끌려온다. 두 안(접지 않고 선 / 접되 튀는 것만 고침) 중 사용자 선택. 놓일 곳을 가리키면 되므로 긴 프로젝트를 옮길 때도 한 줄만 움직이면 된다(12-02 요구 유지). 같은 문제를 접기 방식 안에서 고치려던 #173은 닫는다 |
| 2026-12-04 | 세션 그룹: 다시 연 세션([이어서 하기]·가져오기)도 그룹 없이 시작. `sessions.json` 기록의 `group`과 그 정리(서버 시작·그룹 풀기·등록 해제 때)를 없앤다. 세션 줄 오른쪽 클릭에 이름 바꾸기·작업 위치 경로 복사·중지(owned이고 살아 있을 때) | 사용자 결정("세션은 무조건 group 없이 만들어지는걸로 하자", "세션 줄 메뉴에 세항목 넣자"). 기록의 그룹 값은 다시 열 때만 쓰였으므로 디스크에 둘 까닭이 없어졌다(사용자 요구: 쓰레기값 최소). "이 그룹에서 새 세션"은 넣지 않는다 |
| 2026-12-01 | 크게 보기 탭을 끌어 칸 가장자리에 놓으면 그 방향으로 나누고, 가운데면 그 칸의 세션을 바꾼다. 다른 칸에 있던 세션은 옮긴다 | 사용자 요청("orca 보면 탭 끌어다 당겨서 split 가능하게 하자나"). 우클릭 메뉴·단축키만으로는 찾기 어렵다. 복제 대신 옮기기는 같은 PTY를 두 칸에서 그리지 않으려는 것. 사용자가 제안 동작을 승인("응 해보자") |
| 2026-12-01 | 앱 크게 보기 오른쪽에 접는 worktree 패널을 둔다. 접고 펴는 키는 Ctrl+Shift+E (목업의 Ctrl+B 아님) | 사용자 요청("왼쪽은 프로젝트 리스트로 오른쪽에 file worktree"). Ctrl+B는 Claude Code가 실행 중 명령을 백그라운드로 보내는 키라 가로채면 안 된다. 서버 API는 이미 있는 git 요약만 쓴다. 파일 탭은 새 API와 보안 범위를 정한 뒤 따로 넣는다 (→ 2026-12-01 앱 단축키 없앰) |
| 2026-12-01 | 릴리스 워크플로에서 `--prerelease`를 뺀다. v0.2.1은 정식(latest) 릴리스로 바꿨다 | v0.1.0~v0.2.1이 모두 사전 릴리스라 `releases/latest`가 404였다. 앱 업데이트 확인(M6.6)이 다음 버전을 찾지 못한다. install.ps1은 `releases?per_page=1`이라 영향이 없었다 |
| 2026-12-01 | 상단 바(설정 옆)의 [+ 새 세션] 버튼을 없앤다. 단축키 `N`, 사이드바·프로젝트 화면·빈 보드의 새 세션 버튼은 그대로 둔다 | 사용자 요청: "설정 옆에 새 세션 버튼 없애줘". 새 세션은 프로젝트를 고르고 시작하는 일이라 사이드바·프로젝트 화면에서 이미 할 수 있고, 상단 바 주 버튼이 겹쳤다 (→ 2026-12-01 앱 단축키 없앰) |
| 2026-12-01 | M6.7 오래 켜 두기: 끝난 PTY는 최근 16개만, 세션을 지우면 PTY도 지운다. `pty.detach`를 더하고 앱은 화면이 없는 터미널을 5초 뒤 detach한다. 스크롤백 3000줄. 활동 글자만 바뀐 upsert는 사이드바·상단 바를 다시 빌드하지 않는다. 사이드바 1초 타이머 대신 시간 글자만 경계마다. 앱 오류는 `app.log`, 서버는 `server.log`(각 1개 회전) | 사용자 요청("계속 켜 놓으면 메모리 먹는 것, 성능, 안정성"). 코드 읽기로 찾은 원인: 서버 PTY 맵이 끝난 세션을 지우지 않고(세션당 256KB 링버퍼), 서버에 detach가 없어 한 번 연 세션의 출력을 앱이 끝까지 받아 JSON·base64를 풀고 256KB씩 보관했고, hook마다 셸 전체를 다시 빌드했다. 웹은 detach를 몰라도 되게 서버는 옛 동작을 유지한다. 로그는 새 의존성 없이(이 PC에 Rust가 없어 Cargo.lock을 갱신할 수 없다) 직접 회전한다 |
| 2026-12-01 | 오른쪽 worktree 패널의 세션 줄에 [⏹ 중지]를 둔다(owned 살아 있음만, 기존 중지 확인창). 서버 API는 그대로 | 사용자 요청("worktree 여기서 세션 시작은 있는데 세션 종료는 없다"). 시작한 자리에서 끌 수 없어 탭을 찾아가야 했다. 우클릭 메뉴는 찾기 어렵고, 카드 단위 "전부 종료"는 한 번에 여러 세션을 끄는 위험이 있어 줄마다 하나로 둔다 |
| 2026-12-01 | owned 세션은 `claude --settings <pitwall 홈>/session-hooks.json`으로 그 세션에만 hook을 넣는다. 전역 hook이 같은 owned 세션 이벤트를 보내면(헤더 `X-Pitwall-Hook-Source: session` 없음) 서버가 버린다 (4.5 "세션 hook") | 사용자 보고: Claude 연결 전에 pitwall에서 연 세션이 일을 시켜도 계속 "준비됨". 사용자 의견("수동이 아니라 자동으로 연결해 줘야 하는 거 아니야"). pitwall이 띄우는 세션은 pitwall이 명령줄을 정하므로 전역 설정을 바꾸지 않고도 늘 연결할 수 있다. `--settings` hook과 전역 hook이 둘 다 도는 것을 실제로 확인해서, 권한 요청이 두 번 뜨지 않게 서버에서 한쪽을 버린다. 바깥 세션의 전역 연결은 그대로 사용자 확인을 거친다 |
| 2026-12-04 | 세션 hook으로 띄운 owned 세션에는 `PITWALL_SESSION_HOOKS=1`을 넣고, 이 값과 tag가 있는 전역 hook(`--session` 없음)은 아무것도 보내지 않고 끝난다. 서버 쪽 버리기는 그대로 (4.5 "세션 hook") | 점검 지적(성능): 전역 hook이 있으면 owned 세션 이벤트마다 전역 hook도 `runtime.json` 읽기·TCP·본문 업로드·서버 JSON 파싱까지 다 한 뒤 204로 버려졌다. 서버가 버릴 조건(owned tag + 세션 hook 켜짐 + 세션 헤더 없음)을 hook이 spawn 환경으로 미리 안다 |
| 2026-12-02 | owned 세션의 컨텍스트 사용률을 statusLine(`--settings`)으로 받아 카드·탭·사이드바에 보이고 70%/90%에서 색을 바꾼다. 사용자가 쓰던 statusLine은 pitwall이 같은 입력으로 이어 실행한다 | 사용자 요청: "해당 세션이 대화 얼만큼했는지 orca처럼 보여줄수있나? 대화 많이 한 흔적이 있으면 그 세션 종료하거나". hook에는 사용률이 없고 `.jsonl`을 읽으면 내부 형식에 기대게 된다(CLAUDE.md). statusLine은 공식 입력이지만 설정당 하나라 그대로 바꾸면 사용자 상태 줄(이 PC는 Orca)이 사라지므로 이어 실행한다. 표시는 컨텍스트 %·카드·탭·사이드바·색 경고를 사용자가 골랐다 |
| 2026-12-02 | 컨텍스트 표시를 작은 회색 `NN%` 칩에서 막대 게이지 + 숫자로 바꾸고, 오른쪽 worktree 패널 세션 줄과 크게 보기 아래 정보 줄에도 둔다. 아래 정보 줄은 시작 시각을 빼고 컨텍스트·하는 일(owned만; observed는 본문에 이미 현재 활동 줄이 있다)·작업 위치·브랜치로 한다 | 사용자 피드백(띄워 보고): "worktree에는 안보여", "왜 마우스를 올려야 볼수있어 orca처럼 바로 눈에 보이게", "footer에 시작시간 있는데 … 저런 정보는 필요없을꺼같은데". 회색 작은 글자는 눈에 띄지 않았다. 하는 일은 서버가 이미 주는 `current_activity`라 새 API가 없다 |
| 2026-12-03 | statusLine 이어 실행의 Git Bash 찾기에 PATH의 `git.exe`가 든 Git 설치 폴더의 `bin\bash.exe`를 더하고 `WindowsApps`의 WSL `bash`도 뺀다 | Git 기본 설치는 PATH에 `Git\cmd`만 넣어 `bash`가 `System32`(WSL)만 보였다. 그러면 PowerShell로 떨어져 사용자 상태 줄(Orca)이 pitwall 세션에서 깨질 수 있다. 사용자 PC에서 `chain_passes_stdin_and_returns_stdout`이 실패해 찾았다(CI는 `Git\usr\bin`이 PATH에 있어 통과). 부하 탓이라고 한 첫 판단은 틀렸다 |
| 2026-12-02 | 보드 카드에서 상태 pill(대기 제외)과 현재 활동 줄을 빼고 제목 앞 상태 점 + 오른쪽 컨텍스트 게이지로 한다. 사이드바 세션 줄은 컨텍스트 게이지와 상태 글자를 빼고 대기 pill만 남긴다. 크게 보기 아래 정보 줄의 하는 일도 뺀다 | 사용자 요청: "'작업중' '준비됨' 이런거 말고 powershell bash 이런거 말고 그냥 컨텍스트 얼만큼 썼는지만 보여줘도 될꺼같음", "왼쪽 전체 세션에도 컨텍스트 몇퍼센트인지 보여주자나 그거는 빼자". 승인 대기는 50초 뒤 터미널로 넘어가 놓치면 안 되므로 pill을 남긴다. observed 세션은 사용률이 없어 점과 이름만 보인다. observed 크게 보기 본문의 현재 활동 줄은 터미널이 없어 그대로 둔다 |
| 2026-12-01 | hook 명령은 pitwall 홈의 사본 `bin/pitwall-hook.exe`를 실행한다. 서버가 켜질 때 자기 exe와 다르면 이름 바꾸기로 교체한다 (4.1 "hook 실행 파일") | 사용자 요청("access is denied 되는 거 개선할 수 있어?"). 전역 hook이 개발 빌드 `target\debug\pitwall.exe`를 가리켜, 세션이 많을 때 `cargo build`가 실행 중인 exe와 자주 부딪혔다. 설치본도 업데이트로 exe를 바꿀 때 같은 위험이 있다. 실행 중인 exe라도 이름 바꾸기는 되므로 사본을 바꿀 수 있다. 사용자는 한 번 다시 연결해야 한다 |
| 2026-12-01 | Claude 연결이 없거나 낡았으면 앱을 켤 때 연결 미리 보기 창을 한 번 바로 연다. 자동으로 쓰지는 않는다(8.1 "처음 켤 때 바로 열기") | 사용자 요청("자동으로 아예"를 검토하다 사용자가 고른 안: "처음 열었을 때 사용자에게 바로 claude 연결할 수 있게 설정 파일이든 뭐든 보여 줘서 사용자가 클릭할 수 있게"). 사용자 전역 설정은 확인 없이 쓰지 않는다는 원칙과 CLAUDE.md(개발 중 실제 settings.json 수정 금지)를 지키면서, 카드를 찾아 누르는 단계를 없앤다 |
| 2026-11-30 | 서버가 hook 설치 상태·미리 보기·설치·제거 API(`/api/hooks/*`)를 두고, 앱은 hook이 없거나 경로가 낡았으면 보드 위에 "Claude Code 연결하기" 카드 → 미리 보기 → [추가]로 쓴다. 병합·백업 규칙은 `init.rs` 한 곳을 CLI와 같이 쓴다. 빈 상태의 `pitwall init` 칩은 없앤다 | 사용자 피드백(#40): "pitwall init은 왜해야해? 이거 수동으로 사용자가 입력해야해?". 앱으로 설치한 사용자는 터미널에서 exe 경로를 찾아 명령을 칠 이유가 없다. 사용자 설정 파일을 쓰는 일이라 미리 보기와 명시적 [추가] 없이 쓰지 않는다. 앱을 다른 폴더로 옮기면 hook 경로가 끊기므로 `outdated`를 따로 알린다. 테스트 빌드의 기본 경로를 없애 실제 `~/.claude/settings.json`을 건드릴 수 없게 한다 |
| 2026-12-01 | #33(트레이 아이콘·전역 단축키)과 #34(M6.2 diff 리뷰 루프)를 하지 않는다. M6.0의 남은 일(#30 펫 빠른 패널, #40 hook 연결)을 먼저 한다 | 사용자 결정: "pitwall은 안정성과 성능 경량화가 목표. 버벅거리거나 느려지면 안 된다". 트레이는 창을 닫아도 앱을 상주시키고 전역 단축키는 늘 켜진 OS 연동을 더한다. diff 리뷰는 `git diff` 실행과 큰 diff 그리기 비용을 앱에 더한다. 둘 다 "지금 보는 것에 비례"(M6.7)와 맞지 않는다 |
| 2026-12-01 | M6.3 [이어서 하기]는 `claude --resume <session_id>`(`--fork-session` 없이)로 같은 session_id를 이어 쓴다. 기록에 제목은 남기지 않는다 | 공식 CLI reference·Sessions 문서로 `--resume`이 ID를 받고 기본은 같은 ID를 이어 쓴다는 것을 확인했다. 제목은 hook 공식 필드가 아니고, 지시문으로 만들면 프롬프트를 저장하게 된다 |
| 2026-12-01 | M6.3 이어서 할 세션 목록은 사이드바의 프로젝트 아래 "이어서 하기" 묶음에 둔다(보드 맨 위 묶음이 아니라) | 사용자 결정(목업 A/B 비교 후 "사이드바로 하자"). 어느 프로젝트 작업인지 위치로 보이고, 보드·크게 보기·대시보드 어디서나 보인다 |
| 2026-12-01 | M6.3 [이어서 하기]가 hook 없이 실패로 끝나면 원래 기록까지 지운다. `sessions.json`은 `sync_all` 뒤 `rename` | 리뷰(tubeworm-e4): Claude가 대화 기록을 지운 항목이 목록에 계속 남는다. 기록이 있는지 미리 보려면 `~/.claude/projects`를 읽어야 해서 금지 규칙에 걸리므로, 실제로 열어 보고 실패하면 지운다. 한 번이라도 묶였던 세션의 실패는 그대로 둔다 |
| 2026-12-04 | `config.toml`은 원자적으로 쓰고, 깨졌으면 `.bak`으로 옮기고 기본값으로 시작한다(5장) | 쓰는 중 끊기면 반쯤 쓴 설정이 남았고, 깨진 설정은 서버 시작을 이유도 안 보이고 막았다(앱이 띄운 서버는 콘솔이 없다). `sessions.json`의 깨진 파일 처리와 맞춘다 |
| 2026-12-02 | M6.3 [이어서 하기] 목록에 이번 실행에서 끝난 세션을 더하고, 지시를 한 번도 받지 않은 세션(`prompted` 거짓)은 뺀다 | 사용자 테스트: 지시 없이 띄운 세션만 목록에 남아 [이어서]가 "세션 끝남"으로 끝났고, 닫기 버튼(서버는 계속 실행)만으로는 목록이 바뀌지 않았다. 사용자 결정 "1,2 해보자". 열자마자 대화 없이 끝난 세션을 목록에서 지우는 안(3)은 하지 않는다 |
| 2026-12-02 | M6.3 [이어서 하기]는 목록에 넣기 전에 `projects/*/<session_id>.jsonl`이 있는지만 본다(내용은 읽지 않음). CLAUDE.md "내부 파일 형식에 의존하지 않는다"에 예외 2로 적는다 | 사용자 결정("읽는거로 바꿔 orca처럼"). 설치된 Orca가 다시 열기 전에 대화 기록을 찾는 것을 확인했다. 파일 이름만 보므로 형식이 바뀌어도 내용 해석이 깨질 일은 없고, 폴더를 못 찾으면 예전처럼 보여 준다 |
| 2026-12-02 | CI·Release 빌드 시간을 줄인다. CI: 증분 빌드·디버그 정보 끔, Rust 캐시는 push(develop·main)에서만 저장, 웹 lint·typecheck·test는 ubuntu에서만. Release: 서버·앱을 따로 동시에 빌드하고 묶기 job이 모은다. main push에서 서버 release 빌드·Flutter SDK 캐시를 미리 데운다(묶기·올리기는 안 함) | 사용자 요청("build 오래걸리거든? 속도 개선"). 측정(GitHub 기록): PR CI Windows 약 2.8분(`cargo test` 60초), Release 약 8.5분. 태그 실행은 다른 태그의 캐시를 못 읽고 기본 브랜치 캐시만 읽어서, 서버 release 빌드 139초·Flutter SDK 설치 111초·캐시 저장 80초를 매번 처음부터 했다 |
| 2026-12-02 | M6.5-J2를 목업 `jira-workspace.html`로 다시 정한다: 큰 화면 = 알림·내 이슈(담당·보고·멘션·지켜봄)·즐겨찾기 필터·저장 보기 / 필터 칩+JQL / 상세. 오른쪽 [Jira] 탭은 이 세션의 이슈+요약. 쓰기는 상태 바꾸기와 댓글(@멘션)만 넣고, 알림은 누른 것만 읽음. "내 팀" 보기는 미룬다 | 사용자: "대시보드 옆 jira tab하고 오른쪽 jira 기능이랑 똑같은 거 같은데", "담당자나 보고자로 들어가 있는 issue도 목록", "jira처럼 필터", 목업 승인("좋아 이대로"), "상태나 댓글도 달 수 있나? mention도". 예전 spec은 편집을 비목표로 뒀지만 사용자 요청으로 상태·댓글만 연다. 쓰기는 누를 때 한 번만·재시도 없음으로 중복 댓글을 막는다 |
| 2026-12-04 | 크게 보기 오른쪽 패널의 [Jira] 탭을 없앤다. 탭은 [파일] [worktree] 둘이고, Jira는 상단 [◆ Jira] 화면 하나로 본다 | 사용자: "그냥 오른쪽 worktree에서는 jira 빼자". "이 세션의 이슈 + 요약"으로 바꾼 뒤에도 알림·내 담당은 큰 화면과 겹치고, 세션 이슈는 브랜치가 `issue-<KEY>-…`일 때만 이어져 쓸 일이 적다 |
| 2026-12-02 | M6.5-J2 앱 세부: [worktree에서 시작] 브랜치 slug는 제목의 영문·숫자만 소문자로 `-`로 잇고 40자까지(없으면 `issue-<KEY>`). 프로젝트는 새 세션 창의 고르기 그대로(첫 프로젝트가 기본, 사용자가 바꾼다). Windows 알림 하나는 키 `jira:<site>:<issue>`로 띄워 누르면 알림 화면에서 그 이슈(멘션이면 그 댓글)를 연다. 오른쪽 탭 카드의 댓글 줄은 "새 댓글 N" 대신 "댓글 N · 마지막 작성자 시각"(새 댓글을 가를 본 시각 기록이 앱에 없다). 이슈 유형 색은 영어 이름(bug·story·epic)만 가른다 | 앱에서 정한 것. 본 시각 기록을 더 두지 않으려고 댓글 줄을 단순하게 했다. `lib/` 문자열에 한글을 두지 않는 규칙 때문에 한국어 유형 이름은 기본색(이름은 툴팁) |
| 2026-12-02 | M6.5-J3 "Jira 쉽게 쓰기"를 더한다: 내 할 일 세 칸(첫 화면), 빠른 보기 칩, 세션 연결, PM·PL용 팀 현황, 담당자 바꾸기. "멈춘 이슈"는 플래그 + 사용자가 고른 상태만 세고, "리뷰 대기"처럼 상태 이름으로 짐작해야 하는 숫자는 넣지 않는다. 담당자를 "없음"으로 되돌리기는 뺀다 | 사용자: "jira 이슈 관리하기 힘들다 너무 복잡하다 너무 많다", "pm이나 pl 입장에서도 생각해야", 목업 1~3 고름, "담당자 바꾸기 넣고". 세 묶음을 위아래로 쌓으면 한 묶음이 40개일 때 다음 묶음이 밀려 내려간다는 지적으로 나란히 세 칸. 칸반 보드는 스프린트가 없어 "열린 이슈 + 최근 2주 완료"로 센다. 담당자 해제 본문은 공식 문서로 확인되지 않았다 |
| 2026-12-02 | 화면 전환을 상단 바 버튼([대시보드]·[◆ Jira])에서 사이드바 맨 위 `[세션 · 대시보드 · Jira]`로 옮기고, Jira 화면에서는 앱 사이드바 자리에 Jira 메뉴를 넣어 사이드바를 하나로 한다. 이름은 "이슈"가 아니라 "Jira", 아이콘은 Jira 로고가 아닌 비슷한 파란 마름모 | 사용자: "대시보드랑 jira 있는 버튼 위치 너무 애매한데", 목업 A/B 중 "B가 괜찮은거같은데", "이슈가 아니라 jira 아니야?", "사이드바 2개 너무 별로야". 로고는 Atlassian 상표 지침상 승인 없이 쓰지 않는다 |
| 2026-12-03 | M6.5-J3 Jira 메뉴 이름을 맡은 일·올린 일·@나·지켜보기(내 이슈 아래, 아이콘), pitwall 저장 보기를 "저장한 필터"(＋ 필터 저장)로 바꾼다(설정 키 `jira_views`는 그대로). 목록 머리 줄은 한 줄(제목·개수 | 검색 · [필터 (n)] · `{}` · ↻)로, 빠른 보기·조건 여섯 개는 [필터] 창 안, 켠 것만 둘째 줄 칩(×·모두 지우기). [기본 | JQL]은 `{}` 하나로. 만들어지는 JQL은 그대로 | 사용자: "내 담당 / 내가 보고함 / 나를 멘션 / 지켜보는 중 / 지금 보기를 저장 이런거 별로", "너무 별로다 막 3줄씩 있으니까" |
| 2026-12-03 | Jira 메뉴 팀 보드 줄에 [×], 보던 보드를 빼면 내 할 일로 돌아간다. 알림 화면에 [모두 지우기](지금 거르기로 보이는 알림을 한 번에 숨김) | 사용자: "삭제할떄는 또 보드 고르기? 들어가서 uncheck 해야되는게 불편", "a-board를 보고있던 상태에서 해당 board를 uncheck 해서 list에서 없어졌는데도 그 board가 화면에 남아있어", "jira 알람 한번에 지울수있는거도 제공하자" |
| 2026-12-03 | Jira 한국어 이름을 다시 바꾼다: 내 이슈 맡은 일·올린 일 → 담당·등록(멘션·지켜보기는 그대로), 내 할 일 칸 지금 하는 중·나를 기다림·다음 할 일 → 진행 중·확인 필요·할 일(설명의 "멈춘 내 이슈" → "막힌 이슈"), 팀 현황 열 "맡은 일" → "담당", [보드 고르기] → [＋ 보드], 보드 [×] 툴팁 "빼기". 키·동작은 그대로 | 사용자: "보드빼기 보드 고르기 올린일 맡은일 진짜 별로", "지금하는중 나를 기다림 다음 할일 멈춘내 이슈 한국말좀 바꾸자", 보기 중 "담당, 등록, 멘션, 지켜보기"·"진행 중 · 확인 필요 · 할 일"·"＋ 보드 / ×만"을 고름 |
| 2026-12-04 | 저장한 필터를 왼쪽 Jira 메뉴에서 빼고 목록 [필터] 창 안으로 옮긴다: 맨 위 저장한 필터 목록(누르면 그 목록을 열고 창을 닫음, ⋯ 이름 바꾸기·삭제는 창 안 한 줄 입력칸), 맨 아래 [＋ 지금 조건 저장](켠 조건이 없으면 흐리고 눌리지 않음, 이름은 "목록 이름 · 켠 조건"으로 미리 채움). JQL 모드는 머리 줄 ☆로 저장. 저장 형식(`jira_views`, 저장한 JQL을 목록으로 연다)은 그대로 | 사용자: "저장한 필터 사용방법도 모르겠고 뭐 어케 쓰는지도 모르겠는데", "필터 저장할걸 왜 저기에 보여줘야해?" → [필터] 창 안 목업(`docs/mockups/jira-saved-filter.html`)에 "오 좋다". 조건은 오른쪽 위에서 켜는데 저장은 왼쪽 맨 아래, 빈 제목만 보이는 게 헷갈렸다 |
| 2026-12-04 | "멈춘 이슈"·"멈춤"을 "보류"로 바꾼다(빠른 보기 칩, 팀 현황 칸·열·꼬리표, 확인 필요 칸 설명, 설정 "보류로 볼 상태"). 세는 방식(플래그 + 고른 상태)은 그대로 | 사용자: "멈춘 이슈는 뭐냐 다른말 없나? 막힌이슈 말고" → 보류·플래그·걸림 중 "보류" |
| 2026-12-04 | 알림 숨기기·[모두 지우기]가 서버에서 실패하면 그 알림과 안 읽은 수를 되돌리고 알림 머리 줄에 "지우지 못했습니다" 한 줄(다음 숨기기 때 지움). 보드 고르기 창은 보드 목록을 못 받으면 [다시 시도] | 점검 중 의심("실패를 삼켜 다음에 말없이 돌아옴", "창을 다시 열어야 재시도")에 사용자 "다 고쳐야하는거아니야?". 보드 저장 엇갈림은 설정 저장이 차례대로 돌고 한 번에 한 사이트만 바꿔 실제로 덮이지 않아 고치지 않는다 |
| 2026-12-04 | 위 "되돌리고 한 줄"을 바꾼다: 알림 읽음(줄·[모두 읽음])·숨기기·[모두 지우기]가 pitwall 서버에서 실패하면 화면은 누른 대로 두고 앱이 적어 두었다가, 서버에 다시 연결될 때(`JiraNotices.reload`) 한 번 다시 보낸다. 타이머·Jira 요청은 없고, 앱을 끄면 잊는다. 오류 문구 없음 | 읽음 실패 때 배지는 서버 수로 돌아오는데 줄은 읽음이라 [읽음]을 다시 누를 수 없었다. 사용자: "이거 그럼 어케 계속 안읽음인가?" → A(다시 연결될 때 다시 보내기), "다시 연결될때까지 계속 jira 찔러봐야해?"에 아니라고 설명 |
| 2026-12-02 | M6.3 [이어서 하기] 목록에서 사용자가 끝낸 세션(`stopped`: [중지]·앱 종료 [모두 끄기], `ended`: `/exit` 등 정상 종료)을 뺀다. 서버·PC가 꺼지며 끊긴 세션과 `failed`만 남긴다. 같은 날 "이번 실행에서 끝난 세션을 더한다"를 `failed`만으로 줄인다 | 사용자 결정: "사용자가 직접 종료했으면 끝난 작업 따로 하지말라고", "우리 ui 통해서 종료한건 … 그냥 끝낸걸로 하라고", `/exit`도 뺀다. 목록은 사용자가 끝내지 않은 일을 다시 여는 곳이다 |
| 2026-12-02 | 끝난 observed 세션을 [pitwall로 가져오기]로 같은 위치에서 `claude --resume`해 owned로 연다(`POST /api/sessions/:id/adopt`). 돌고 있는 세션은 받지 않는다 | 사용자 질문 "pitwall 밖에서 시작한 세션은 pitwall로 못 들고와?" → 결정 "1번(끝난 뒤에만)". 다른 프로그램이 쥔 터미널 입출력은 가져올 수 없고, 돌고 있을 때 이어 열면 한 대화를 두 프로세스가 같이 쓴다. 종료를 기다렸다 자동으로 여는 방식(2번)은 고르지 않았다 |
| 2026-12-04 | 프로젝트 [⋯]에 "이전 대화 열기"(`POST /api/sessions` `resume: true` → id 없이 `claude --resume`)를 더한다. `source = resume`인 `SessionStart`는 묶인 세션이 지시 전이면 살아 있어도 다시 묶고, 고른 id의 끝난 보드 세션은 먼저 뺀다. 기록이 `session_id`를 얻을 때 대화 기록 파일이 있으면 `prompted`다 | 사용자 피드백: herdr·orca를 쓰던 사람이 쓰던 세션을 그대로 가져올 수 있나. 카드가 있는 끝난 세션은 [pitwall로 가져오기]가 있으나 카드가 없는 대화는 열 길이 없었다. 사용자 결정 "추천안으로"(끝난 것만 + 대화 고르기). Orca는 대화 기록 내용을 읽어 목록을 만들지만(설치본 확인) pitwall은 공식 고르기 화면을 써 내부 형식에 기대지 않는다. 고르기 전 hook 순서가 문서에 없어 두 순서 모두 맞게 했고, 그래서 2026-12-01 "`resume`은 넣지 않는다"를 지시 전 세션에 한해 바꾼다(하위 claude는 지시 뒤에 생긴다) |
| 2026-12-01 | M6.9 관리 패널: 디스크 정리(공식 문서가 Claude Code 자동 정리 대상으로 적은 폴더·대화 기록·체크포인트·%TEMP%·init 백업의 파일만, 기간 N일, 살아 있는 세션·이어서 하기 세션 보호, 사용 중이면 건너뜀), worktree 정리(`git worktree remove`, force 없음), pitwall 상태(앱 RSS + runner 채널 `processMemory`) | 사용자 요청("쓰레기 값·임시값·cache가 쌓기만 하고 삭제는 안 하니 pitwall에서 관리", 디스크 용량, "사용 중이면 건너뛰면 된다", "폴더가 아니라 하위 파일만"). `claude purge`는 공식이지만 그 프로젝트의 `memory/`까지 지우고 세션을 골라 남길 수 없어 쓰지 않는다. `cleanupPeriodDays`만 줄이는 방법은 바로 지워지지 않고 사용자 `settings.json`을 고쳐야 한다. 서버 메모리는 새 Rust 의존성 없이(이 PC에서 Cargo.lock을 갱신할 수 없다, M6.7) 앱 runner 채널로 잰다. `tasklist`는 콘솔 창이 번쩍이고 출력이 언어마다 달라 쓰지 않는다(2026-11-30 결정과 같은 이유) |
| 2026-12-01 | 앱 대시보드에서 토큰·비용 표시를 모두 뺀다. 세션 수 타일만 남기고 디스크·worktree·pitwall 패널을 둔다(M6.9). 서버 사용량 API와 웹은 그대로 | 사용자 요청("토큰, 비용 기록 왜해? 대시보드 지금 저거 다 뺄껀데? 파일 정리랑 메모리 등 이런 거 다 추가하기로 했잖아"). 앱이 대시보드를 열 때 프로젝트마다 사용량 API를 부르던 비용도 없어진다 (→ 2026-12-02 지움) |
| 2026-12-01 | M6.8: 앱 업데이트는 PowerShell 대신 앱이 직접 내려받고 sha256을 검증해 `<dest>.update\new`에 푼다. 교체는 설치된 `pitwall.exe` 사본(`update-apply`)이 폴더 이름 바꾸기 두 번으로 하고 실패하면 되돌린다. zip 파일로 설치, 다음 실행 때 결과 알림, 제거 등록 버전 맞추기를 더한다. install.ps1도 `<dest>.new`/`<dest>.old` 교체로 바꾼다 | 사용자 보고: 회사 PC에서 업데이트가 중간에 막혔다(파일은 바뀌었는데 등록 버전 0.2.1, 앱이 다시 켜지지 않음). `irm … iex`·`-ExecutionPolicy Bypass`·앱→cmd→powershell은 EDR이 다운로드 크래들로 잡는 모양이고, `data\`를 지우고 덮어쓰는 방식은 복사 도중 끊기면 앱을 못 켜게 만든다. Velopack은 설치 위치·패키징을 통째로 바꿔야 해서 이번에는 쓰지 않는다. 무서명 exe라 평판 기반 차단은 남는다. 코드 서명(SignPath Foundation, OSS 무료)은 따로 다룬다 |
| 2026-12-04 | install.ps1은 `.sha256` 자산이 없으면 멈추고(검증 없이 깔지 않음), 비어 있지 않은데 pitwall 설치가 아닌 폴더(`<dest>`·`.new`·`.old`)는 바꾸거나 지우지 않는다. `uninstall.ps1`도 pitwall exe가 있는 폴더만 지운다 (M6.8 install.ps1) | 점검 지적: `.sha256`이 없으면 검증을 건너뛰었고, `PITWALL_INSTALL_DIR`이 기존 사용자 폴더면 `<dest>.old`로 옮긴 뒤 통째로 지웠다 |
| 2026-12-02 | M6.8: `update-apply` 2단계(`new` → `<target>`)도 30초까지 다시 하고, 단계별 기록(`apply.log`)을 남긴다. 앱은 다음 실행 때 이를 `%APPDATA%\pitwall\logs\update.log`로 옮기고 실패 알림에 쥔 프로그램 이름을 보인다. 준비 실패도 같은 파일에 남긴다. 실패 때 OS 오류 번호와 남은 pitwall 프로세스(`tasklist`)를 적는다. Restart Manager는 `unsafe` FFI가 필요해 쓰지 않는다 | 사용자 보고: 회사 PC에서 [업데이트] → 앱이 꺼졌다가 창 없이 옛 버전으로 다시 켜지는 일이 잦다. 개인 PC에서는 재현되지 않아(릴리스 zip을 풀자마자 교체 6번 모두 성공) 원인을 확정할 증거가 필요하다. 2단계는 한 번만 시도해 보안 프로그램이 새 exe를 잠깐 쥐면 바로 되돌렸다. 작업 폴더는 다음 실행 때 지워져 결과 코드도 사라졌다 |
| 2026-12-02 | M6.10: 업데이트 교체와 제거에 진행 창을 띄우고, 제거를 PowerShell 대신 `pitwall uninstall-app`으로 한다. 창은 `winsafe`(안전한 Win32 래퍼)로 만들고 안쪽은 직접 그린다. 크기 고정, 단계 막대는 상태만, 결과는 상태 줄 한 줄 | 사용자 보고: 업데이트·제거가 되고 있는지 알 수 없었다. Flutter 창은 런타임이 바꾸거나 지울 설치 폴더 안에 있어 통째로 옮겨 띄워야 하므로 쓰지 않았다. Win32를 직접 부르면 `unsafe`가 필요한데 워크스페이스가 막으므로, `unsafe`를 감싼 `winsafe`(MIT, 0.0.x)를 쓴다. 시제품(220KB)으로 한글·진행 막대·스레드 갱신을 확인했다. 진행률이 없는 단계에 차오르는 게이지를 보이지 않고, 창이 늘었다 줄었다 하지 않게 한다(사용자 의견) |
| 2026-12-01 | M6.1(#32)은 worktree [main에 합치기]·[정리]만 오른쪽 worktree 패널에 넣고, 사이드바 worktree 하위 줄(앞섬/뒤처짐)은 하지 않는다. 합치기 충돌은 `merge --abort`로 되돌리고 파일 목록만 보여 준다 | 사용자 결정("3, 4번만 하고 사이드바 줄은 빼자"), 목표는 안정성·경량화. 앞섬/뒤처짐은 git을 돌려야 알 수 있어 사이드바가 자주 다시 그려지는 곳에 비용을 더한다. 합치기·정리는 누를 때 한 번만 git을 부른다. 충돌 상태로 두면 메인 폴더에서 도는 다른 세션과 사용자 작업이 반쯤 합쳐진 파일 위에서 돌게 되므로, 되돌리고 사용자(또는 에이전트)가 직접 풀게 한다 |
| 2026-12-02 | 오른쪽 worktree 패널의 [main에 합치기]와 서버 `POST /api/projects/:id/worktrees/merge`, `git::merge_worktree`를 없앤다. [정리]는 그대로 | 사용자 결정: "오른쪽 worktree에 main에 합치기 이거 없애도 될꺼같고". 합치기는 PR(develop → main 흐름)과 git으로 하고 있어 앱 버튼을 쓰지 않는다. 버튼만 숨기면 쓰지 않는 API와 충돌 처리 코드가 남으므로 함께 지운다. 정리의 "합쳐진 브랜치만 지움" 판단(`merge-base --is-ancestor`)은 그대로다 |
| 2026-12-02 | worktree 패널에 "정리 가능" 배지와 [모두 정리]를 둔다. 기준은 지워도 잃을 게 없는 것(합쳐졌거나 새 커밋 없음 + 변경 없음 + 끝나지 않은 세션 없음), 날짜는 보지 않는다. 일괄 지우기 API 없이 정리 API를 차례로 부른다. 사이드바에는 두지 않는다 | 사용자 결정(기준 "지워도 잃을 게 없는 것", 표시 "패널 표시 + [모두 정리]"). [▶]가 세션마다 worktree·브랜치를 만들어 자동 정리 없이 쌓인다. 날짜 기준은 커밋을 잃을 수 있어 뺐다. 사이드바는 다른 개편과 겹친다 |
| 2026-12-04 | 오른쪽 worktree 탭을 지금 칸·작업 중·정리 가능 줄 목록으로 바꾸고, 줄 아이콘은 마우스를 올렸을 때만, worktree 줄 오른쪽 클릭 메뉴([여기서 세션 시작]·[경로 복사]·[탐색기에서 열기]·[정리])와 머리줄 [+]를 둔다. 서버 변경 없음 | 사용자: "오른쪽 worktree ui나 기능 개선", 목업 A안 선택("A로 하자"). 상태 줄(B안)은 worktree마다 git을 더 돌려 "더 무거워지나?"에 맞지 않아 뺐다 |
| 2026-12-02 | "전체 세션" 보드의 worktree 패널에서 프로젝트 고르기를 없애고 모든 프로젝트 worktree를 프로젝트별 묶음으로 보이며, [모두 정리]도 모든 프로젝트에 걸친다. 사이드바에서 프로젝트를 고르면 그 프로젝트만. 빈 프로젝트는 묶음을 두지 않는다 | 사용자 요청: "전체 세션에서는 옆에 worktree에 모든 프로젝트의 worktree 보여주면 안돼? 위에 필터 구지 없애고 어차피 해당 프로젝트 들어가면 해당 프로젝트의 worktree만 보여주면되고 그리고 전체 세션에서 전체 worktree보여질때 거기서 세션 정리 한번에 하는것도 있으면 좋을꺼같아". 새 API 없이 프로젝트마다 기존 API를 부르고, 동시 4개로 묶어 프로젝트가 많아도 버벅이지 않게 한다. 빈 묶음은 접어 두는 것보다 숨기는 쪽이 줄이 적다 |
| 2026-12-04 | worktree 패널은 세션 작업 위치가 바뀌면 바뀐 프로젝트만 1.5초 모았다가 다시 읽는다 | 코드 점검: 세션이 하나 시작·종료될 때마다 모든 프로젝트의 git 요약·정리 가능 목록을 다시 읽어 프로젝트가 많으면 git 프로세스가 수십 개 떴다. 세션이 몰려 생길 때도 한 번만 읽는다 |
| 2026-12-04 | worktree 세션의 `build/libs`·`target` 아래 `.jar`·`.war`를 다 써지면 메인 폴더 같은 경로로 복사하고 `artifact.copied`로 알린다(1초 폴링). 링크(junction)는 쓰지 않는다 | 사용자 피드백: worktree에서 빌드한 jar을 세션 폴더에서 찾아야 했다. junction은 시험에서 `git worktree remove`가 링크를 따라가 메인 jar을 지웠고, 메인 `gradle clean` 뒤 worktree 빌드가 실패했다(Gradle clean·탐색기·PowerShell 삭제는 안전). 관리자 권한 없이 심볼릭 링크는 만들 수 없다. Orca도 빌드 결과를 메인으로 옮기지 않는다(사용자 PC의 Orca 설정에 공유 경로 없음) |
| 2026-12-04 | owned 세션이 `ended`·`stopped`로 끝날 때 그 worktree가 정리 가능이면 스낵바 한 줄 "정리 가능 [지우기]"를 띄운다(M6.1 "세션이 끝날 때 정리 안내"). 새 API 없음 | 사용자 피드백: worktree가 계속 쌓였고 [정리]는 오른쪽 패널 안에만 있어 쓰이지 않았다. `failed`는 이어서 하기 대상이라 뺀다 |
| 2026-12-04 | worktree 패널은 세션 작업 위치가 바뀌면 바뀐 프로젝트만 1.5초 모았다가 다시 읽는다 | 코드 점검: 세션이 하나 시작·종료될 때마다 모든 프로젝트의 git 요약·정리 가능 목록을 다시 읽어 프로젝트가 많으면 git 프로세스가 수십 개 떴다. 세션이 몰려 생길 때도 한 번만 읽는다 |
| 2026-12-02 | 오른쪽 worktree 패널에서 메인 폴더 카드를 뺀다(메인 배지, 카드의 "메인 폴더에서 시작"도 함께). 남는 worktree가 없으면 안내 한 줄 | 사용자 요청("worktree에 main 세션은 항상 있어? 없애줘 왜 있어야하는데"). 메인 폴더는 worktree 정리 대상이 아니고, 메인 폴더 세션은 보드·사이드바에, 메인 폴더에서 시작은 사이드바 [⋯]에 있다 |
| 2026-12-01 | worktree 정리 로직은 `git::remove_worktree` 하나로 두고 #32(오른쪽 패널)와 M6.9(대시보드)가 같이 쓴다. 브랜치는 메인 폴더 HEAD에 합쳐졌을 때만 자동으로 `branch -d`하고, 체크박스는 두지 않는다 | 사용자 결정(추천안). 같은 일을 두 곳에서 다른 규칙으로 하면 한쪽은 브랜치를 남기고 한쪽은 지우는 식으로 헷갈린다. 합쳐진 브랜치는 지워도 커밋을 잃지 않고, 안 합쳐진 브랜치는 `-d`가 거절하므로 선택지가 필요 없다 |
| 2026-12-01 | `Stop`에 `background_tasks`가 비어 있지 않으면 `idle`이 아니라 `working`(현재 작업 `background: N task(s)`)으로 둔다. API·웹·앱 타입은 바꾸지 않는다 | 사용자 보고("응답 완료라고 되어 있는데 들어와 보면 아직 진행 중"). 이 세션으로 재현: 백그라운드 `sleep 45`를 걸고 차례를 끝내자 보드가 37초 동안 `idle`(응답 완료)이었고, 작업이 끝나 Claude가 다시 일하자 1.5초 안에 `working`으로 돌아왔다. 공식 hooks 문서는 `Stop` 입력의 `background_tasks`·`session_crons`가 "끝남"과 "백그라운드 작업이 깨울 때까지 쉼"을 가르게 한다고 적는다. 예약(`session_crons`)만 있는 경우는 지금 아무것도 돌지 않으므로 `idle`로 둔다. 하위 에이전트의 도구 hook은 부모 `session_id`로 와서(`agent_id`로 구분) 지금도 `working`으로 바꾼다. Esc로 끊으면 `Stop`이 오지 않아 `working`에 남는 반대 문제는 hook이 없어 이번 범위 밖이다 |
| 2026-12-01 | 코드 서명은 SignPath Foundation(무료 OSS)으로 한다. 릴리스 워크플로는 저장소 변수가 있을 때만 서명 단계를 켜고, 서명은 `pitwall.exe`·`pitwall_app.exe`만 한다 | 사용자 결정("추천하는 거, 무료로"). Azure Artifact Signing은 개인 자격이 미국·캐나다 거주자뿐이고 유료다. 일반 인증서는 하드웨어 토큰이 필요해 CI에 붙이기 어렵다. 승인 전에도 릴리스가 지금처럼 나가야 해서 변수로 켠다. 서드파티 DLL은 SignPath 규칙상 그 메인테이너가 서명할 몫이다 |
| 2026-12-01 | 앱 크게 보기의 가운데 위 머리줄([← 전체 보기]·이름·상태)과 탭 줄 앞 프로젝트 라벨을 없애고, 탭 끝에 [+](메인 폴더 바로 시작)를 둔다 | 사용자 요청("전체보기랑 세션 이름 상태 헤더 없애도 될 것 같다, 화면을 크게", "탭 옆 프로젝트 이름도 없애도", "orca처럼 탭 쪽 + 버튼으로 세션 추가"). 이름·상태는 탭에, 돌아가기는 늘 보이는 사이드바 "전체 세션"에, 프로젝트는 사이드바에 이미 있다. [+]는 사용자가 "바로 시작"(새 세션 창 대신)을 골랐다 |
| 2026-12-01 | 앱 오른쪽 패널에 [파일] 탭을 더한다: 지금 세션 worktree의 폴더 트리, 파일을 누르면 오른쪽 시트로 읽기 전용 내용, [@ 세션에 넣기](Enter 없이 `@경로 `)와 [경로 복사]. 서버는 읽기 전용 `GET /api/projects/:id/files`·`/files/content`를 더한다 | 사용자 요청("폴더 구조 보고 파일 눌러서 내용 읽고 싶어", "파일 경로를 claude 세션에 넘길 수도"). 내용 자리는 사용자가 시트(B)를 골랐다: 가운데 탭은 탭·분할이 세션만 다루는 구조를 넓혀야 하고, 패널 안 미리보기는 코드 읽기에 좁다. 목록은 `git ls-files`(무시 파일 제외)라 `node_modules`·`.env`가 저절로 빠지고, 내용도 `check-ignore`로 같은 범위만 내준다. 경로 검사·링크 풀기·텍스트 읽기는 메모리 API 코드를 공용으로 쓴다. `@` 참조는 공식 문서로 확인했고 공백 경로는 문서에 없어 막는다. 사용자 확인 없이 세션에 보내는 길이 없도록 Enter는 보내지 않는다 |
| 2026-12-02 | [@ 세션에 넣기]를 Claude가 첫 hook을 보낸 뒤의 `starting`("준비됨")에서도 누를 수 있게 한다. 첫 hook 전(세션 id가 아직 tag)만 막는다 | 사용자 보고("처음 세션 시작했을때 아무 대화 안친채로 옆에 file worktree에서 파일 mention 하려고 아이콘 누르려니까 … 비활성화"). `starting`은 2026-12-02부터 "준비됨"으로 보이는데 막혀 있었다. 첫 hook(`SessionStart`)이 오면 Claude Code가 입력칸을 띄운 뒤라 `@경로 `를 넣어도 메뉴를 고르지 않는다. 그 전에는 폴더 신뢰 확인 메뉴가 떠 있을 수 있어 그대로 막는다(사용자 응답 없이 고르는 일을 막는 CLAUDE.md 규칙). 새 API 없이 이미 받는 `id`와 `origin.tag`로 가린다 |
| 2026-12-01 | owned 세션은 `CLAUDE_CODE_NO_FLICKER=1`로 fullscreen 렌더러를 켜고 띄운다. 이미 그 변수가 있으면 따른다(끄는 방법) | 사용자 요청("처음 켜질 때 tui fullscreen 켜진 상태로"). 공식 문서(code.claude.com/docs/en/fullscreen)에 있는 실행별 방법이라 사용자 `settings.json`을 고치지 않는다. `--settings '{"tui":"fullscreen"}'`는 `tui`를 받는지 문서로 확인하지 못했고, `claude.cmd`면 `"`·`{`를 cmd.exe가 다시 해석한다. 남은 일: 링버퍼에서 대체 화면 진입 시퀀스가 밀려나면 다시 붙을 때 화면이 깨질 수 있고, ConPTY 잔상(`CLAUDE_CODE_ALT_SCREEN_FULL_REPAINT`)과 앱 `xterm2`의 마우스 전달은 따로 확인한다 |
| 2026-12-02 | 위 결정을 되돌린다: owned 세션에 `CLAUDE_CODE_NO_FLICKER`를 넣지 않고 Claude Code 기본 렌더러로 띄운다. 사용자가 환경에 넣어 두면 그대로 물려준다 | 사용자 요청("tui fullscreen 기능 빼자, 기본으로 켜게"). 같이 물은 "시작이 느리다"는 이 변수 때문이 아니었다: ConPTY로 재 보니 켜고 끈 것, 세션 hook `--settings` 유무와 상관없이 입력창까지 0.75~0.95초, 새 worktree 만들기 0.36초 |
| 2026-12-02 | owned 세션을 띄울 때 부모 Claude 세션 표시 7개(`CLAUDECODE`, `CLAUDE_CODE_CHILD_SESSION` 등, 공식 문서가 "자식 프로세스에 넣는다"고 적은 것만)를 환경에서 뺀다 | 사용자 보고: pitwall 세션에 "⚠ Transcript saving is off — inherited CLAUDE_CODE_CHILD_SESSION marker"가 떴다. Claude 세션 셸에서 pitwall을 켜면 그 표시가 이어져 띄운 claude가 대화 기록을 저장하지 않는다. 공식 문서(errors)가 런처를 거쳐 새어 든 경우를 "잘못 분류"라 하고, 런처 환경에서 빼라고 안내한다. `CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1`을 넣는 방법도 있지만, 남은 세션 id·메시징 소켓까지 정리하려고 빼는 쪽을 골랐다 |
| 2026-12-01 | 코드 서명 없이 릴리스한다. SignPath 서명 단계는 지우지 않고 꺼 둔다(저장소 변수 없음) | SignPath Foundation이 공개 지표(별·외부 언급·기여자) 부족으로 거절했다. 사용자 결정("서명없이 가야할꺼같네"). 유료 구독은 쓰지 않는다. 업데이트가 중간에 멈추는 문제는 M6.8에서 서명과 상관없이 고쳤고, 서명이 줄여 주는 건 평판 기반 차단뿐이다. 알려지면 다시 신청한다 |
| 2026-12-04 | 릴리스 zip에 우리 ed25519 키로 서명(`.sig`, base64 한 줄)을 붙이고, 앱은 서명이 맞을 때만 업데이트한다. 공개 키는 앱에 목록으로 넣고(키 바꾸기용), 태그 릴리스는 비밀 `UPDATE_SIGNING_KEY`가 없으면 실패한다. 고른 zip은 옆에 `.sig`가 있을 때만 확인한다. install.ps1·CLI는 바꾸지 않는다 | 사용자 승인. `.sha256`은 같은 릴리스에서 와서 GitHub 계정·릴리스가 털리면 함께 바뀐다. Authenticode는 SignPath가 거절했고 유료는 쓰지 않는다(위 두 줄). ed25519는 키가 작고 CI에서 OpenSSL(`pkeyutl -rawin`)로 서명할 수 있다. 앱은 순수 Dart `cryptography`(dint.dev 검증된 게시자, 많이 쓰임)로 확인하고, OpenSSL이 만든 서명을 받는지 테스트 벡터로 본다. install.ps1은 PowerShell 5.1에 ed25519가 없고 스크립트도 같은 GitHub에서 와서 더할 것이 없다. Rust는 릴리스를 내려받지 않는다. 옛 앱은 `.sig`를 무시하고 sha256으로 계속 업데이트된다. 비밀 키를 잃으면 깔린 앱을 더 업데이트할 수 없어 오프라인 백업을 둔다 |
| 2026-12-01 | 지운 owned 세션의 tag를 서버가 켜져 있는 동안 기억해(최근 64개) 그 tag의 늦은 hook을 버린다. 프로세스 트리 종료 코드는 더하지 않는다 | #72 사용자 보고: 세션을 닫자 "pitwall 밖에서 시작한 세션" 탭이 떴다. 중지는 상태를 먼저 `stopped`로 바꾸고 앱이 바로 지우므로, 그 뒤에 오는 같은 tag의 hook이 모르는 `session_id`로 observed 세션을 새로 만들었다. 모르는 tag 전체를 버리면 서버 재시작 뒤 owned 세션을 다시 잡는 길이 막혀서 지운 tag만 고른다. 이슈에 적힌 "`cmd.exe`만 죽고 `node`가 남는다"는 가설은 테스트(cmd.exe 아래 ping)로 재현되지 않았다. ConPTY를 닫으면 손자 프로세스도 끝나므로 `taskkill`·Job Object는 더하지 않고 회귀 테스트만 둔다 |
| 2026-12-01 | 마지막 지시(`last_prompt`)는 앞 300자까지만 저장한다(글자 단위, 넘으면 `…`) | 리뷰 지적: 프롬프트 전체를 저장하고 세션 upsert마다 모든 클라이언트로 보냈다. 붙여 넣은 긴 로그·파일 내용이면 도구를 쓸 때마다 큰 메시지가 나간다. 카드는 한두 줄만 보이므로 앞부분이면 충분하다. 자르는 곳은 `hooks`의 이벤트 변환이고, 도구 요약(120자)과 같은 방식이다 |
| 2026-12-01 | 끝난 observed 세션은 서버가 최근 30개만 남기고, 넘으면 오래된 것부터 빼며 `session.removed`를 보낸다. owned 세션은 이 상한에 들지 않는다 | 리뷰 지적: 끝난 observed 세션은 사용자가 지우기 전에는 없어지지 않아, 오래 켜 두면 서버 메모리와 첫 목록(`GET /api/sessions`)이 끝없이 커진다. 사용자 결정: "최근 N개만 보존". 끝난 PTY 상한(16개, M6.7)과 같은 방식이다. owned 세션은 PTY와 함께 앱이 지우므로 따로 세지 않는다 |
| 2026-12-01 | `source`가 `clear`인 `SessionStart`는 같은 tag의 묶인 세션이 살아 있어도 다시 묶고, 옮긴 뒤 옛 `session_id`의 늦은 hook은 버린다 | 리뷰 지적(추정): hook은 이벤트마다 따로 보내 순서가 보장되지 않는다. `/clear`의 새 `SessionStart`가 앞 세션의 `SessionEnd`보다 먼저 오면 묶인 세션이 아직 살아 있어 새 세션이 observed로 생기고, owned 카드는 끝나 PTY를 잃었다. `source = clear`는 세션 안에서 새로 띄운 하위 claude(`startup`)와 구별되므로 "살아 있으면 observed" 규칙(2026-11-14)은 그대로 둔다. 하위 claude 안에서 `/clear`하면 owned 카드를 가져가는 경우가 남지만 드물다. `resume`은 하위 `claude --resume`과 구별되지 않아 넣지 않는다 |
| 2026-12-01 | 펫 설정을 사이드바 footer의 빠른 패널로 옮기고 설정 창 펫 칸을 없앤다 | 사용자 요청("orca 처럼 밑에 footer 쪽에 pet 설정 바로 할수있게 하고싶은데"). 펫 그림은 클릭 통과 유지 |
| 2026-12-01 | 앱 다크 테마를 Dracula 색으로 바꾼다(웹은 그대로). 상태 `starting`의 이름을 "준비됨"으로 바꾸고 cyan `ready` 색을 따로 준다 | 사용자 요청: 다크가 너무 어둡고, 시작 중과 작업 중이 둘 다 보라라 구별이 안 된다. `starting`은 첫 지시를 기다리는 상태라 일하는 중처럼 보이면 안 된다 |
| 2026-12-01 | 설정 창을 묶음 카드·칸 설명·강조된 선택 표시로 개편하고 760×540으로 키운다 | 사용자 요청: 설정 창이 밋밋하고 일반 칸에 줄이 구분 없이 이어진다 |
| 2026-12-01 | 앱 "완료" 알림(`[notifications] done`)을 기본으로 켠다(서버 `Notifications::default`와 앱 `NotifyPrefs.defaults`). `config.toml`에 값이 적혀 있으면 그 값을 따른다 | 사용자 요청("작업 완료되면 알림 오게, 기본으로 켜 놓는 걸로"). 여러 세션을 띄워 두고 다른 일을 하다 끝난 걸 놓치는 게 더 큰 불편이다. 창이 앞에 있고 그 세션이 보이면 여전히 알리지 않으므로 소음은 크지 않다 |
| 2026-12-01 | 파일 탭에 파일 이름 검색칸을 더하고(앱에서 거르기만, 서버 변경 없음), worktree 카드의 [여기서 세션 시작]은 그 worktree에 끝나지 않은 세션이 없을 때만 보인다. 파일 내용 검색(grep)은 하지 않는다 | 사용자 요청("파일 검색 정도는 제공해도", "지금 pitwall에서 연 세션인데 여기서 세션 시작 버튼은 왜 있어"). 이름 검색은 받아 둔 목록만 쓰므로 가볍다. 내용 검색은 새 서버 API와 큰 저장소 비용이 들어 경량화 목표와 맞지 않는다. 한 worktree에서 세션 두 개를 같이 돌리는 일은 드물고, 필요하면 [새 worktree…]나 사이드바로 띄울 수 있다 |
| 2026-12-02 | 파일 탭 트리 만들기를 가볍게 한다: 정렬 키 한 번, 직전 부모 기억, 경로 집합 대신 정렬 뒤 이웃 중복 제거. isolate는 쓰지 않는다 | 사용자 목표 "어떤 환경에서도 메모리·CPU를 최소로, 빠르게"(tubeworm-94에서 넘겨받음). 임시 벤치(커밋 안 함, 디버그) 2만 개: 깊은 구조 3.8 → 2.9ms, 한 폴더에 몰린 구조 9 → 4ms, 2만 개짜리 `Set` 메모리가 없어진다. 94가 잰 28ms는 첫 호출(JIT 예열 포함)이었고 같은 조건의 첫 호출은 15 → 13ms다 |
| 2026-12-01 | 앱 상단 바의 찾기 자리(`Ctrl K`, 동작 없음)를 없애고, 로고 칸을 사이드바 폭(248px)이 아니라 글자 폭으로 줄여 [보드] [대시보드]를 로고 바로 옆에 둔다. 로고 뒤에 사이드바 접기 버튼을 두고 접힘을 `sidebar_collapsed`에 저장한다 | 사용자 요청("맨 위 검색하는 거 필요 없을 것 같고 보드랑 대시보드 버튼은 왼쪽으로", "화면을 좀 더 넓게", "왼쪽 프로젝트 리스트 접고 열 수 있도록"). 찾기는 M6.4 뒤로 미룬 빈 자리라 지금 쓸모가 없다. 사이드바 접기 단축키는 `Ctrl+B`를 Claude Code가 쓰므로 두지 않는다 |
| 2026-12-01 | worktree 패널 세션 줄에 오른쪽 클릭 메뉴([열기] [경로 복사] [세션 삭제])를 둔다. [세션 삭제]는 owned 살아 있음 = 중지 확인창, 끝남 = 보드에서 지우기, observed 살아 있음 = 꺼 둠 | 사용자 요청("worktree에서 세션 오른쪽 클릭해서 삭제할 수 있게"). 살아 있는 세션을 확인 없이 끄는 길을 새로 만들지 않으려고 기존 [중지] 확인창과 지우기를 그대로 쓴다 |
| 2026-12-01 | 펫 빠른 패널을 버튼 위가 아니라 사이드바 오른쪽 바깥에 띄운다 | 사용자 보고("펫 설정이 너무 pet이랑 겹쳐서 아예 안보이는데"). 패널이 사이드바 아래의 펫 자리를 덮어, 바로 반영되는 값을 펫에서 볼 수 없었다. 사용자가 "사이드바 옆" 안을 골랐다 |
| 2026-12-01 | 설정 창을 칸별로 나눠 업데이트·Claude Code를 따로 된 칸으로 빼고, 목록 맨 아래에 버전을 늘 보인다. 알림 켬·끔을 설정 창에서 바꾸고 앱 설정에 저장한다(`config.toml`은 계속 읽기만) | 사용자 요청: 버전·업데이트가 일반 칸 아래에 숨어 있고, 알림을 끌 수 없다. 앱이 `config.toml`을 쓰면 서버가 프로젝트 저장 때 덮어써 값이 사라지므로 앱 설정에 두고 앞세운다. 서버 설정 API는 이번 범위 밖이다 |
| 2026-12-02 | 상단 바 업데이트 알약은 지금처럼 누르면 바로 설치 확인 창을 연다(설정 창 "업데이트" 칸으로 보내지 않는다) | 사용자 결정("미뤄 둔 작은 일"). 바로 설치하는 쪽이 빠르고, 확인 창을 거치므로 실수로 설치되지 않는다 |
| 2026-12-01 | 설정 서버 칸의 "이 앱이 띄운 서버 예/아니요"를 "앱을 닫으면: 서버도 같이 꺼짐 / 서버는 계속 실행됨"으로 바꾼다. 펫 삭제 확인 문구는 "\"이름\" 펫을 지울까요?" 한 줄로 줄인다(파일 이야기를 빼서 원본까지 지운다는 오해를 없앤다) | 사용자 요청: 누가 켰는지는 와닿지 않고, "가져온 SVG 파일도 함께 지워집니다"는 내 컴퓨터의 원본도 지운다는 느낌이다. 가져오기는 검사한 내용을 앱 폴더로 복사하고 원본 경로를 기억하지 않으므로 지우는 것은 복사본뿐이다. 원본이 남는다는 설명도 길다는 사용자 의견("그냥 펫 이름 + 펫을 지울까요?")에 따라 문구에서 뺐다 |
| 2026-12-01 | 펫을 마우스로 끌어 창 안 아무 데나 놓을 수 있게 한다(위치 `free`, 자리는 비율로 저장). 펫 그림의 클릭 통과를 없애고 오른쪽 클릭으로 빠른 패널을 연다. 사이드바를 접으면 [사이드바 아래] 펫은 왼쪽 아래 구석으로 간다 | 사용자 요청("사이드바 접으면 펫도 어정쩡하게 남아 있네, 펫 위치 자유자재로 변경하게, 고정시키지 말고"). 끌려면 펫이 마우스를 받아야 해서 클릭 통과는 같이 둘 수 없다. 가리면 펫을 옮기면 된다. 픽셀이 아니라 비율로 저장해 창 크기가 바뀌어도 창 안에 있다. 사이드바를 접으면 펫 버튼도 숨으므로 펫 자체에서 설정을 열 길이 필요하다 |
| 2026-12-01 | 펫은 `starting`(준비됨) 세션을 작업 중으로 세지 않는다(쉬는 중) | 사용자 질문("펫에서 준비됨은 없고 쉬는 중은 있는데 무슨 차이야") 뒤 결정. `starting`을 "준비됨"으로 바꾼 뒤(#80) 펫만 예전 뜻(시작 중 = 일하는 중)을 따라, 아무 일도 하지 않는 세션에도 펫이 일하는 모습이었다 |
| 2026-12-02 | 앱 상태 묶음에 "준비됨"(`starting`)을 따로 둔다: 순서 대기 → 작업 중 → 준비됨 → 완료. 보드 필터 세그먼트 [준비됨 n]과 상단 바 칩 `● 준비 N`(`ready` 점, 1 이상일 때만)을 더하고, 카드 보기에서는 카드로 둔다. 작업 중 개수에서 뺀다 | 사용자 결정("미뤄 둔 작은 일" (a)안). 첫 지시를 기다리는 세션이 "작업 중"으로 세어져 일하는 중처럼 보였다. 펫(쉬는 중)·색(`ready`)과 뜻을 맞춘다 |
| 2026-12-01 | 메모리 경로 규칙에서 `.claude/worktrees/` 아래와 목록 한도보다 깊은 경로를 뺀다. 메모리 감시는 루트를 등록 때 한 번만 정규화하고, 이벤트가 이어져도 1초 안에는 `memory.changed`를 보낸다 | 리뷰 지적. `.claude/worktrees/<이름>/target`·`node_modules` 변경이 감시기로 쏟아져 이벤트마다 잠금 안에서 경로를 여러 번 정규화했고, 끊이지 않는 이벤트 때문에 200ms 모으기가 끝나지 않아 `memory.changed`가 아예 안 나갔다. worktree 체크아웃은 메모리 파일이 아니고 목록에도 쓸모없는 소스 파일이 섞였다 |
| 2026-12-01 | PTY 입력은 PTY마다 쓰기 스레드 하나가 크기 256의 큐로 받는다. 큐가 차면 입력을 버린다 | 리뷰 지적. 쓰기가 입력 잠금을 잡은 채 막히면(프로세스가 입력을 안 읽음) 같은 잠금을 쓰던 중지·resize·종료 스레드와, 쓰기를 기다리던 WebSocket 연결 전체가 멈췄다. 큐가 찬 상태는 이미 입력이 전달되지 않는 상태라, 연결을 멈추는 것보다 넘친 입력을 버리는 편이 낫다 |
| 2026-12-01 | `pty.output`에 `reset`(선택)을 더한다. 출력 전달이 밀려 중간 출력을 놓치면 서버가 링버퍼 전체를 `reset: true`로 다시 보낸다. 보드 이벤트는 서버에서 한 번만 JSON으로 만들어 모든 연결이 나눠 쓰고, 출력의 현재 id는 연결마다 보드 이벤트로 갱신해 둔다 | 리뷰 지적. 놓친 출력을 버리면 xterm 상태(대체 화면, 커서, 색)가 어긋난 채 남는다. attach처럼 링버퍼를 다시 보내되, 클라이언트가 이어 붙이면 화면이 겹치므로 지우라는 표시가 필요하다. 출력 조각마다 보드 전체 잠금과 선형 탐색을 하던 것, 연결마다 같은 이벤트를 다시 직렬화하던 것도 함께 줄인다 |
| 2026-12-02 | 링버퍼가 터미널 크기가 바뀐 위치를 기억하고, attach·`reset`의 `pty.output`에 `sizes`를 붙인다. 클라이언트는 다시 그릴 때 각 구간을 그때 크기로 그린 뒤 자기 크기로 돌아간다(4.5 "크기 기록") | 사용자 보고: 다시 연 세션에 로고·대화가 여러 번 겹쳐 보였다. ConPTY는 크기가 바뀔 때마다 화면 전체를 맨 위부터 다시 그리는데, 다시 붙는 터미널이 그 출력을 지금 크기 하나로 그려 예전 화면이 스크롤백에 쌓였다. 실제 세션 출력과 녹화한 출력을 xterm2에 다시 흘려 확인했다: 한 크기로 그리면 로고 3~4번·줄 49개 중복, 그때 크기로 바꿔 가며 그리면 로고 1번·중복 0. 다시 그릴 때 지난 출력을 버리는 방법은 스크롤백을 잃어 고르지 않았다 |
| 2026-12-04 | `pty.output`은 JSON + base64 그대로 두고 바이너리 프레임은 쓰지 않는다. 대신 서버가 연결·터미널마다 못 보낸 출력을 모아 보낸다(출력이 이어지면 5ms에 한 번, 큐 8개). 못 보낸 출력이 링버퍼 크기(256KB)를 넘을 때만 `reset`을 보낸다(6.2 "출력 모아 보내기") | 측정(`app/tool/pty_decode_bench.dart`, 릴리스 서버 + 가짜 `claude.cmd`가 64MB를 `type`, 속도를 묶을 수 있는 Dart 클라이언트). 앱 쪽: UTF-8 프레임 + `jsonDecode` + `base64Decode`는 140~300MB/s, 같은 바이트의 xterm 해석은 20~38MB/s라 받기 비용의 약 1/8이다. 10MB/s면 16ms 프레임에 약 1ms(해석은 약 7ms)이고 ConPTY가 세션 하나에 내는 출력은 2MB/s 안팎이었다. 바이너리 프레임으로 아낄 수 있는 것은 이 1ms 정도라 프로토콜을 바꿀 만하지 않다. 문제는 서버에 있었다: ConPTY는 평균 89바이트 조각을 내서 조각마다 메시지를 만들면(봉투 포함 전송량 +129%) 세션 하나에 서버가 한 코어(64MB에 CPU 52초)를, 셋이면 1.8코어를 쓰고 그 세션 출력 자체도 느려졌다(35초 → 53초). 또 실시간 채널 상한이 조각 1024개(약 90KB)라 조금만 밀려도 256KB `reset`을 받아 다시 밀렸다: 3MB/s 클라이언트는 받은 바이트의 89%, 세 칸을 6MB/s로 받으면 98%가 `reset`이었다. 고친 뒤 같은 측정: 메시지 76.9만 → 약 7천 개, 전송량 +34%, 서버 CPU 52초 → 15초(세 칸 95초 → 27초), 출력 속도는 attach 안 한 때와 같음, 3MB/s 클라이언트의 `reset` 비율 89% → 10%. 키 입력 되울림은 기다리지 않게 쉬다 온 첫 출력은 바로 보낸다 |
| 2026-12-01 | 펫 움직임은 `inactive`가 10초 이어지면 멈추고, `resumed`나 펫 상태가 바뀌면 바로 다시 움직인다 (2026-11-30 "inactive에서도 계속"을 바꾼다) | 사용자 결정. 하루 켜 둔 앱의 CPU를 읽어 보니 펫 idle 숨쉬기(`repeat`)가 창이 다른 창 뒤에 있어도 프레임마다 그렸다. Windows는 가려진 창을 `hidden`으로 알리지 않는다. 옆 창을 잠깐 보는 동안은 계속 움직여 2026-11-30의 불만("멈춰 보인다")은 다시 생기지 않는다 |
| 2026-12-01 | 펫 구운 비트맵을 그림·크기·dpr마다 최근 6벌까지 두고, 새로 굽는 동안은 바로 전 비트맵을 그린다 | 코드 읽기: 상태별 그림이 있는 펫은 상태가 바뀔 때마다 구운 비트맵을 버리고 다시 굽는 동안 비싼 `SvgPicture` 경로로 그렸다. 펫 상태는 hook마다 오갈 수 있다. 상한은 기본 펫(64px)이면 수백 KB, 큰 층 펫이면 수십 MB라 벌 수와 픽셀 합 둘 다로 묶는다 |
| 2026-12-01 | 가운데 영역은 전체 알림 대신 `content`를 듣고, 활동 글자는 `LiveSession` 작은 위젯만 다시 그린다. 오른쪽 패널은 자기 프로젝트 세션 줄 재료가 바뀔 때만 다시 그린다 | 코드 읽기: M6.7 뒤에도 가운데 영역이 모든 알림을 들어, 활동 글자만 바뀐 hook마다 크게 보기·칸마다 터미널·오른쪽 패널·보드 전체(나눠 그리기 없음)를 다시 빌드했고 칸마다 레이아웃 뒤 콜백을 하나씩 더 걸었다. 테스트는 위젯 객체가 그대로인지로 다시 빌드하지 않았음을 확인한다 |
| 2026-12-01 | 앱 오류 기록은 같은 오류를 묶어 세고 1분에 30줄까지만, 파일 쓰기는 비동기로 모아서 한다 | 코드 읽기: 오류마다 UI 스레드에서 동기 쓰기와 flush를 했다. 빌드 중 나는 오류(레이아웃 넘침 등)는 프레임마다 반복되어 UI를 더 느리게 하고 로그를 1MB씩 돌렸다. 앱이 바로 죽는 경우 마지막 몇 줄을 잃을 수 있지만, Flutter 오류는 대부분 앱을 끝내지 않는다 |
| 2026-12-01 | 터미널 큰 출력(링버퍼 복원 등)은 16KB씩 이벤트 루프를 돌려 가며 화면에 넘기고 순서를 지킨다. base64 풀기는 isolate로 옮기지 않는다 | 코드 읽기: 다시 붙을 때 오는 256KB가 한 번에 터미널 해석으로 가서 한 프레임을 길게 막았다. 막는 쪽은 터미널 해석이라(터미널 객체는 UI isolate에 있다) `compute`로 base64만 옮겨서는 줄지 않는다 |
| 2026-12-01 | 앱 대시보드는 `/ws`가 다시 열리면 프로젝트 목록이 같아도 사용량을 다시 부른다 | 코드 읽기: 같은 id 목록이면 다시 부르지 않아, 끊긴 동안 실패한 프로젝트가 다시 연결된 뒤에도 오류로 남았다 |
| 2026-12-04 | 앱: 붙었던 서버에 다시 연결이 3번 연달아 실패하면(토큰 거절 제외) "서버가 실행 중이 아닙니다"와 [다시 시도]로 바꾸고, 다시 연결은 뒤에서 계속한다. 서버를 스스로 다시 띄우지는 않는다 | 코드 점검: 서버가 죽으면(크래시, 강제 종료) 앱이 "다시 연결 중"에 끝없이 머물렀고 그 상태에는 [다시 시도]가 없었다. 자동으로 다시 띄우면 사용자가 일부러 끈 서버를 되살린다(9장 M5.1+). [다시 시도]가 서버 준비(health → 없으면 실행)를 탄다. 사용자가 서버를 직접 다시 켜면 그대로 붙는다 |
| 2026-12-01 | 앱 `/ws`는 15초마다 ping을 보내 pong이 없으면 끊고 다시 연결한다 | 코드 읽기: 소켓이 닫히지 않은 채 서버가 멈추면(디버거, 멈춘 프로세스) 앱은 끝없이 "연결됨"으로 남았다. 서버(axum/tungstenite)는 소켓을 계속 읽으므로 ping에 pong을 자동으로 답한다. CLI 클라이언트도 이미 ping을 쓴다 |
| 2026-12-01 | 앱의 세션별 작은 기억(id → tag, 닫은 탭, 칸 GlobalKey·마지막 모습)은 세션·칸이 사라지면 버린다 | 코드 읽기: 지우는 곳이 한쪽 길(화면의 칸 [닫기], 같은 세션 다시 열기)뿐이라 컨트롤러 쪽에서 닫힌 칸·지워진 세션의 항목이 앱을 켜 둔 동안 남았다 |
| 2026-12-01 | 앱의 누를 수 있는 표면(공통 버튼, 탭, 카드, 목록 줄, 인박스 줄, 세그먼트)을 키보드로 포커스·실행할 수 있게 하고 포커스 테두리를 보인다. 탭 × 누르는 자리를 22px로 키운다 | UX 점검: `HoverSurface`가 `GestureDetector`만 써서 [허용]/[거부]를 포함한 대부분의 버튼을 키보드로 누를 수 없었다. 자동 포커스는 두지 않아 의도치 않은 허용 위험(2026-11-14)은 그대로 막는다 |
| 2026-12-01 | 카드·크게 보기의 권한 요약이 넘치면 [전체 보기]로 전체 명령을 펼친다(고를 수 있는 글자, 높이 한도 안 스크롤) | UX 점검: 카드는 한 줄, 크게 보기는 세 줄에서 잘려 긴 Bash 명령을 다 읽지 않고 허용할 수 있었다 |
| 2026-12-01 | 크게 보기·프로젝트 빈 화면에서 상단 바 [보드]를 다시 누르면 보드로 돌아간다 | UX 점검: 크게 보기도 [보드]가 켜진 것으로 보여 `setView`가 같은 값이라 아무 일도 하지 않았다. 머리줄의 [← 전체 보기]를 없앤 뒤(2026-12-01) 보드로 가는 길이 사이드바 "전체 세션"뿐이었다 |
| 2026-12-01 | 크게 보기에 다음·이전 대기 세션 단축키 `Ctrl+Alt+J`/`Ctrl+Alt+K`를 둔다. 터미널보다 먼저 받고 분할 중에도 동작한다. 탭 툴팁 안내를 실제 동작에 맞춘다 | UX 점검: 안내한 `Alt+←/→`·`j`/`k`는 터미널 포커스에서 양보하고 분할 중엔 꺼져 크게 보기에서 거의 동작하지 않았다. Claude Code 공식 키 문서에 `Ctrl+Alt` 조합이 없어 겹치지 않는다 (→ 2026-12-01 앱 단축키 없앰) |
| 2026-12-01 | 크게 보기에서 권한에 답하면 "다음 대기: X" 또는 "이전 세션: X" 칩을 탭 줄 끝에 보인다(앱 메모리만) | UX 점검: 인박스·알림으로 대기 세션에 들어가 답하고 나면 원래 보던 세션이나 다음 대기로 가는 길이 없었다(`openSession`이 이전 세션을 기억하지 않음) |
| 2026-12-01 | 좁은 창에서 겹쳐 뜨는 오른쪽 패널의 그림자를 없애고 왼쪽 `lineStrong` 선으로 바꾼다 | 8.1 테마 토큰 규칙("그림자는 쓰지 않는다")과 어긋났다 |
| 2026-12-01 | hook이 없거나 낡았으면 사이드바 연결 줄 아래에 "hook 미연결 · 연결하기"를 보이고 같은 미리 보기 흐름을 연다 | UX 점검: 연결 카드는 보드에만 있어 크게 보기·대시보드에서 지내는 동안 상태 판정이 안 되는 이유를 알 수 없었다 |
| 2026-12-01 | 한 번 누르기 시작([▶], 탭 [+], 빈 화면·칸 [바로 시작])을 새 worktree + 자동 브랜치 이름으로 바꾸고, "메인 폴더에서 시작"은 사이드바 [⋯] 메뉴로 옮긴다 | 사용자 결정("새 worktree로 시작"). 2026-11-14 "[▶] 메인 폴더"와 2026-12-01 "[+] 바로 시작(메인 폴더)"을 다듬는다: 같은 폴더에서 여러 세션이 섞이는 문제를 피하고 M6.1 "작업 = worktree" 흐름(합치기·정리)과 맞춘다. 브랜치 이름은 새 세션 창의 자동 제안과 같은 규칙이라 입력 없이 보낼 수 있다 |
| 2026-12-04 | 한 번 누르기 시작([▶], 탭·칸 [+], 빈 화면 [바로 시작])을 다시 메인 폴더로 하고, [⋯] "메인 폴더에서 시작"과 앱 자동 브랜치 이름(`defaultBranch`, 같은 초 `-2`)을 지운다. 새 worktree는 새 세션 창에서 고를 때만 | 사용자 피드백: 누를 때마다 `<프로젝트>-session-<시각>` worktree가 쌓이고(정리 흐름 없음), 빌드 결과(jar)를 원래 프로젝트가 아니라 세션 worktree에서 찾아야 했다. Orca도 메인 체크아웃을 기본 작업 공간으로 둔다. 새 세션 창 브랜치 이름은 서버가 짓는다(2026-12-03 서킷 이름) |
| 2026-12-01 | 카드 부제·목록 줄 툴팁·크게 보기 탭(툴팁, 같은 폴더 탭이면 이름 뒤)에 마지막 지시 앞부분을 보인다 | UX 점검: 같은 폴더 세션이 "폴더 · id 8자"로만 보여 구별할 수 없었다. 서버가 이미 주는 `last_prompt`라 새 API가 없다 |
| 2026-12-01 | 위 결정을 바꾼다: 마지막 지시는 카드·탭 글자로 보이지 않고 툴팁에만 둔다. 크게 보기 탭의 작업 중 세션은 도는 고리를 보인다 | 사용자 요청("전체 세션에 내가 prompt 보낸 것까지 실시간으로 보이는데 굳이 안 보여 줘도", "작업 중일 때 로딩바, 세션 tab에도"). 성능 차이는 거의 없다(서버가 300자로 자르고, 앱은 지시만 바뀐 갱신에 활동 줄만 다시 그린다). 같은 폴더 세션 구별은 툴팁으로 남는다 |
| 2026-12-01 | 확인하지 않은 완료(작업 중·대기 → 완료·실패, 그 뒤 열지 않음)를 탭·사이드바 트리·목록 줄에 점으로 보이고, 탭 상태 점을 체크·오류 모양으로 바꾼다(앱 메모리만) | UX 점검: 끝난 세션은 탭·트리에서 색 점 하나뿐이라 어느 일이 끝났는지 놓쳤다. 서버 상태를 바꾸지 않는 화면 표시라 새 API가 없다 |
| 2026-12-01 | 보드 머리줄에 [끝난 세션 지우기](지금 범위의 끝난 세션을 확인 후 기존 DELETE로 하나씩. 보드가 프로젝트별 묶음이 되어 "완료" 묶음 머리줄 대신 여기에 둔다)를 두고, 사이드바 트리의 끝난 세션은 "끝난 N개" 줄로 접는다 | UX 점검: 끝난 세션이 하나씩 [×]로만 지워져 쌓였다. 새 API 없이 기존 지우기를 반복하고, 실수로 지우지 않게 확인 창을 거친다 |
| 2026-12-01 | `Ctrl+K` 단축키로 빠른 이동 창(세션·프로젝트·브랜치 흐린 찾기, 새 API 없음)을 연다. 상단 바에는 자리를 두지 않는다(같은 날 사용자 요청으로 찾기 자리를 없앴다). 터미널·입력칸에 포커스가 있으면 `Ctrl+K`를 가로채지 않는다 | UX 점검: 세션이 많을 때 이동이 느렸다. M6.4(CLI) 뒤로 미뤘던 것을 앱 안 이동만으로 줄여 먼저 넣는다. 터미널의 `Ctrl+K`는 Claude Code "줄 끝까지 지우기"라 양보한다 (→ 2026-12-01 앱 단축키 없앰) |
| 2026-12-01 | 앱 자체 단축키를 모두 없앤다: 새 세션 `N`, `Ctrl+K` 빠른 이동(창도 같이 없앰), 크게 보기 `Alt+←/→`·`j`/`k`·`Ctrl+Alt+J/K`, 나누기 `Ctrl+\`/`Ctrl+Shift+\`, 오른쪽 패널 `Ctrl+Shift+E`. 버튼·메뉴·답한 뒤 칩은 그대로 두고 툴팁·메뉴의 키 표기를 뺀다. 터미널 입력을 돕는 키(복사·붙여넣기·이미지 `Alt+V`), 메모리 편집기 `Ctrl+S`, 입력칸 `Esc`, 키보드 접근성(Tab/Enter/Space)은 남긴다. 웹 보드 단축키(M3 `j`/`k`/`a`/`d`)는 바꾸지 않는다 | 사용자 요청("단축키 너무 불편한데 걍 없애자 claude code 단축키만 냅둬"). 앱 단축키가 터미널보다 먼저 키를 받아 Claude Code 키와 겹치거나 헷갈렸다. 키는 모두 Claude Code로 보낸다 |
| 2026-12-01 | DESIGN.md 안의 어긋난 문장을 결정 기록에 맞춘다: 크게 보기 머리줄(없앰), M6.0 상단 바 [+ 새 세션](없앰, `N`만), M6.0 대기 카드 남은 시간 막대(넣지 않음), M6.0·M6.1 완료 기준(상단 바 버튼, 트레이·단축키 제외) | 문서 점검: 같은 화면을 두 곳에서 다르게 적어 구현 기준이 흔들렸다. 결정 기록(2026-11-30, 2026-12-01)이 맞고 본문을 고친다 |
| 2026-12-01 | 보드 "전체 세션"을 다시 프로젝트별로 묶는다(프로젝트 → 상태). 대기가 있는 프로젝트 먼저, 미분류는 끝. 상태 필터·카드/목록 전환은 그대로 | 사용자 요청("전체 세션에서 지금 각각 보여주는데 프로젝트별로 좀 묶어서"). 세 가지 안(프로젝트→상태 / 상태·프로젝트 전환 / 상태→프로젝트) 중 사용자가 프로젝트→상태를 골랐다. 대기가 있는 프로젝트를 위로 올려 급한 것이 먼저 보이는 장점은 남긴다 |
| 2026-12-01 | 펫 위치 선택([사이드바 아래]·[오른쪽 아래]·[직접 놓기])을 없애고 끌어서 놓기 하나로 한다. 가장자리 여백을 0으로, 기본 자리는 오른쪽 아래 구석. 펫 위 커서는 앱이 그리는 손바닥, 빠른 패널을 연 채로도 펫을 끈다. 펫 그림 흐리게(0~80%)를 더한다 | 사용자 요청("사이드바 아래, 오른쪽 아래 이거 없애도 될 것 같아 그냥 직접 놓으면 되잖아", "왼쪽 화면 끝까지 못 놔", "펫 설정 열면 펫은 못 움직이네", "마우스를 손바닥으로", "svg 흐림도 설정"). Windows에는 손바닥 시스템 커서가 없어 직접 그린다. 패널은 대화상자 막이 펫을 덮으므로 펫 자리에 손잡이를 두어 끌기를 넘긴다(비모달 오버레이로 바꾸면 이름 바꾸기·삭제 확인 창과 Esc 처리를 다시 만들어야 한다). 기본 자리는 왼쪽 아래가 사이드바 아래쪽 줄을 가려서 오른쪽 아래로 |
| 2026-12-02 | 펫 흐리게는 0이어도 `Opacity`를 늘 둔다 | 사용자 보고("흐리게 옵션 하면 svg가 이동해, 위치가 바껴"). 0일 때만 `Opacity`를 빼서 흐리게를 켜고 끌 때마다 `PetFigure` 상태가 새로 만들어졌다(테스트로 재현). 움직임 시계·구운 비트맵이 처음으로 돌아가 층 그림이 시작 자세로 튀었다. 불투명도 1이면 따로 합성하지 않아 비용이 없다 |
| 2026-12-01 | 펫 위 커서는 앱이 그리던 손바닥 대신 Windows 기본 손(`click`). 펫 빠른 패널을 작게: 폭 300px, 켜기·말풍선 설명과 [SVG 가져오기…] 안내·상태별 그림 파일 이름은 툴팁, 썸네일 28px, 슬라이더·스위치 줄 높이와 간격을 줄인다 | 사용자 요청("마우스 모양이랑 색깔 왜 저래, 그냥 window에서 기본으로 하는 손으로", "펫 설정 화면 너무 크다, 좀 줄일 수 있을까"). 직접 그린 손바닥은 시스템 커서와 모양·색이 달라 어색했다. 설명 문구는 처음 한 번 읽으면 되는 것이라 툴팁으로 충분하다 |
| 2026-12-01 | M6.9 worktree 정리는 새 지우기 API·함수를 두지 않고 M6.1의 `git::remove_worktree`와 `POST /api/projects/:id/worktrees/remove`를 쓴다. "합쳐짐" 기준을 `origin/HEAD`의 `branch --merged`에서 메인 폴더 HEAD(`merge-base --is-ancestor`)로 바꾸고 "브랜치도 지우기" 체크박스를 뺀다 | M6.1(#71)에서 사용자가 "정리 로직은 하나로, 합쳐진 브랜치만 자동 삭제, 체크박스 없음"을 골랐다. M6.9 설계는 그 전에 써서 규칙이 달랐다. 표시 기준과 실제 삭제 기준이 같아야 "합쳐짐인데 브랜치가 남았다" 같은 혼란이 없다 |
| 2026-12-01 | M6.9 대시보드를 다시 짠다: 세션 수 타일과 worktree 패널을 빼고, 큰 숫자 타일 4개(지울 수 있음·디스크 사용·메모리·터미널) + 항목별 막대가 있는 디스크 패널로 둔다. 세션 수는 상단 바 숫자 칩(대기·작업·완료, 대기 칩은 받은편지함을 연다)으로, worktree는 "전체 세션" 보드의 오른쪽 worktree 패널로 옮긴다. 상단 바·오른쪽 패널 변경은 `feat/ui-layout-tidy`가 develop에 들어간 뒤 넣는다 | 사용자 피드백(앱을 띄워 보고): "나를 기다림 작업중 완료 이거 안볼꺼같아 … 맨위 header 쪽에 바로 보이게", "dashboard 느낌이 좀 없다", "worktree는 dashboard에서 있는게 아니라 전체 세션 누르면 보여야". 화면 목업 세 쌍 중 모두 A안을 골랐다. 상단 바와 오른쪽 패널은 다른 브랜치가 고치는 중이라 겹치지 않게 순서를 둔다 |
| 2026-12-02 | 좁은 창에서 오른쪽 패널을 겹쳐 펴면 머리줄 [접기 ›]를 숨기고 오른쪽 줄 화살표를 ›(접기)로 바꾼다 | 사용자 요청: 머리줄 [새로고침] [›] 바로 옆에 줄의 [‹]가 붙어 겹쳐 보였다. 둘 다 같은 접기/펴기이고 펴진 상태의 ‹는 방향도 반대였다. 줄을 빼면 칸·터미널 폭이 28px 바뀌어 다시 그려지므로 줄을 남기고 버튼을 하나로 만든다. 넓은 창은 그대로(머리줄 › 하나) |
| 2026-12-01 | M6.9 디스크 정리 기간을 7/14/30일에서 1/3/5일로 바꾸고 기본을 1일로 한다 | 사용자 결정(앱으로 확인하고): "30일 14일 7일 너무 길어 1일 3일 5일로 해줘". 이 PC의 `%TEMP%`는 모두 최근 이틀 안 파일이라 7일 기준으로는 지울 것이 0이었다. Claude Code는 스스로 30일(`cleanupPeriodDays` 기본)이 지나면 지우므로 그보다 짧게 비우는 것이 이 기능의 쓸모다. 열려 있는 파일은 건너뛰고, 실행 중 세션의 기록·되돌리기 백업은 기간과 상관없이 남긴다 |
| 2026-12-02 | M6.9 디스크 재기를 가볍게: 파일 정보는 `DirEntry::metadata`(Windows는 폴더 목록 값, 파일을 열지 않음)로 얻고, 한 번 돌아 1/3/5일 셈을 `by_days`로 함께 보낸다. 앱은 기간을 바꿀 때 서버를 부르지 않는다 | 사용자 요청("디스크 용량 불러오느라 app 멈추거나 느려지면 안 된다"). 이 PC(`%TEMP%` 파일 1.2만 개, 캐시가 찬 상태)에서 한 번 재기 0.73초 → 0.26초, 기간을 바꿀 때마다 하던 다시 재기가 없어진다. 앱은 원래도 응답을 기다리기만 해서 멈추지 않는다. 쓰는 중인 파일은 목록 값 크기가 조금 늦을 수 있지만 지울 때는 그 자리에서 다시 잰다 |
| 2026-12-01 | 상단 바의 [보드] [대시보드] 전환을 없애고 [대시보드] 버튼 하나만 둔다. 보드로는 사이드바 "전체 세션"이나 프로젝트를 눌러 돌아간다. PR #78(상단 바 정리)이 develop에 들어간 뒤 그 위에서 상단 바 숫자 칩·전체 세션 worktree 패널과 함께 넣는다 | 사용자 결정: "전체 세션 = 보드면 꼭 두개 다 둬야하나? 대시보드 하나만 있어도될꺼같은데", "대시보드 하나만 두자". 사이드바 "전체 세션"이 이미 보드를 연다. 상단 바 위치는 header에 두는 것을 유지한다. #78과 같은 파일이라 #78을 먼저 merge하고 이어서 한다 |
| 2026-12-02 | 서버가 링버퍼에서 밀려나는 출력의 DEC 사설 모드(`CSI ? … h/l`)를 기억했다가 attach 때 링버퍼 앞에 되살려 보낸다 | 사용자 피드백: "내용 길어져서 위로 올리려고 스크롤 하려하는데 스크롤 안돼서 위에 내용 못보냐"(길어진 뒤에만). fullscreen 렌더러는 시작할 때만 대체 화면(`1049`)·마우스 보고(`1000`대·`1006`)를 켜는데, 256KB를 넘으면 그 시퀀스가 밀려나 다시 붙은 터미널(탭 전환 5초 뒤 detach, 밀림 `reset`)에서 휠이 Claude Code로 가지 않았다. 현재 상태가 아니라 링버퍼 맨 앞 시점 상태를 쓰는 것은, 링버퍼 안에서 모드를 끄고 켜는 출력이 그대로 다시 재생되기 때문이다. 링버퍼를 키우는 방법은 언젠가 다시 밀려나므로 쓰지 않는다 |
| 2026-12-02 | 분할 배치는 프로젝트마다 둔다. 다른 프로젝트 세션을 열면 지금 배치(칸 둘 이상)를 그 프로젝트 몫으로 남기고 연 세션 프로젝트의 배치(없으면 한 칸)로 바꾼다. 크게 보기를 닫으면 모두 버린다 | 사용자 피드백: a 프로젝트를 a-1 \| a-2로 나눈 채 b로 가면 활성 칸만 b-1로 바뀌어 "b-1 \| a-2"가 됐다. "split는 해당 프로젝트 내에서만 되게 해야지". 탭 줄·고르기 칸이 이미 같은 프로젝트만 보이므로 배치도 프로젝트 단위로 맞춘다. 남겨 둔 배치는 칸 key뿐이라 가볍고, 보이지 않는 배치에는 터미널이 붙지 않는다 |
| 2026-12-02 | 앱 성능 3차: 펫 구운 층은 `Opacity` 대신 `RawImage` 불투명도로 그리고(idle 0.9도 층마다 곱한다), 1.25배로 굽고, 캐시는 3벌. `inactive` 유예 10초 → 3초. 작업 중 고리 12단계 → 6단계. 1분 미만 `AgoText`는 1초 시계 하나. `IndexedStack`의 숨은 탭은 `TickerMode`를 끈다 | 사용자 보고("메모리랑 gpu 왜 이렇게 많이 먹어", "pet 켤 때 gpu 튐") 뒤 설치본 0.3.0 실측(`docs/perf/2026-12-02-app-gpu-memory.md`): 앱이 앞 창이면 손대지 않아도 CPU 1.3~1.4코어·GPU 3D 40~50%, 펫을 끄면 0.87코어·28%. 사용자 펫은 층 32장(상한)을 432px로 구워 60fps로 합성했다. 숨은 탭 고리·초 단위 글자·작업 중 고리가 창 전체 다시 그리기를 계속 요청했다. 메모리 1.27GB는 펫을 꺼도 그대로라 이번 변경의 대상이 아니다(따로 잰다). 층 불투명도를 층마다 곱하면 겹친 층끼리 0.9 차이만큼 비쳐 보일 수 있으나 눈에 띄지 않는다 |
| 2026-12-02 | 펫 층 상한 32 → 16. 층·정지 그림 굽기는 한 프레임에 한 장. 펫 프레임 상한(성능 보고서 4장 4번)은 하지 않는다 | docs/perf/2026-12-02-app-gpu-memory.md 4장 3·4·9번, 사용자 결정(상한 16, 프레임 상한 빼기, 프레임마다 한 장). 이어지는 정적 그림은 이미 한 층이라 "인접한 정적 층 합치기"는 할 것이 없고, 상한은 합성 장수를 절반 이하로 줄인다. 프레임 상한의 [확인 필요](건너뛴 vsync에 합성을 생략하는가)는 Flutter 3.50 소스로 확인했다: `Ticker`가 돌면 vsync마다 `drawFrame` → `compositeFrame` → `view.render`라 `Ticker` 안에서 건너뛰어도 합성은 그대로다. 진짜로 건너뛰려면 Timer가 필요한데 이 PC에서 튀었다. 굽기를 나누면 켤 때 한 프레임에 굽기가 몰리지 않고, 다 구울 때까지는 전 그림을 그리므로 보이는 차이는 선명한 비트맵이 몇 프레임 늦게 뜨는 것뿐이다 |
| 2026-12-02 | 바로 위 행의 "펫 프레임 상한은 하지 않는다"를 바꾼다: 펫은 `Ticker`·`AnimationController` 대신 `Timer` 시계 하나로 끊어 그린다. 움직이는 SVG·`working`/`waiting`/`done`은 125ms(8fps), 움직이는 SVG 없는 `idle`은 500ms(2fps). 위치는 `Stopwatch` 경과 시간으로 계산한다 | 사용자 보고("svg 띄울때 아직도 gpu 엄청 잡아먹거든", 노트북 측정)와 사용자 결정("orca랑 똑같이가"). 설치된 Orca를 풀어 보니 펫 SVG는 `<img>` 한 장, 기본 펫은 8fps 스프라이트(`step-end`), idle 프레임은 0.66~1.9초씩이었다. Chromium은 펫 영역만 다시 그리지만 Flutter Windows는 프레임마다 창 전체를 그리므로(docs/perf/2026-12-02 3.1), 같은 비용으로 가려면 그리는 장수를 줄일 수밖에 없다. 예전에 버린 이유(33ms Timer가 46~113ms로 튐)는 30fps를 노려 간격이 짧았고, 이번에는 간격이 4~15배 길고 위치를 실제 시각으로 계산해 늦은 장도 제자리에 그린다. 움직임이 뚝뚝 끊겨 보이는 것은 Orca와 같은 모습으로 받아들인다. 설치본에서 개선 전후 GPU를 다시 잰다(성능 보고서 5장) |
| 2026-12-02 | 펫 끊어 그리기 간격을 8fps·2fps에서 15fps(약 67ms)·4fps(250ms, 움직이는 SVG 없는 idle)로 올린다 | 사용자 피드백("pet 움직이는 거 버벅거리는 것 같다", 설치본 abe7371)과 사용자 선택("15fps로"). 창 전체를 다시 그리는 횟수는 fps에 거의 비례해 60fps의 약 1/4이다(추정, 실측 전). 30fps는 예전 Timer 튐 기록이 있고 GPU 절감이 절반뿐이라 고르지 않았다 |
| 2026-12-02 | 앱 렌더러를 Skia로 고정한다(`DartProject::set_impeller_switch(Disabled)`). flutter_svg 전역 캐시 상한을 32MB에서 4MB로, 아직 모르는 id의 PTY 출력 대기열에 1MB 바이트 상한을 둔다 | 사용자 요청("herdr보다 무겁다, 메모리 많이 안 썼으면"). 실측(docs/perf/2026-12-02-renderer-memory.md, release, 세션 0개, 매번 새로 실행): Impeller(기본값과 같음)는 working set 123~127MB·private 230~233MB·GPU 전용 114~117MB, Skia는 106~108MB·142~151MB·48~55MB. 같은 화면에서 private 약 85MB, GPU 약 60MB가 준다. 펫을 켜도 차이는 2~8MB였다. 위험: Skia는 래스터 캐시가 있어 내용이 많은 화면(터미널 4칸, 세션 많음)에서는 차이가 줄 수 있고(아직 측정 전), Flutter가 Windows Skia 백엔드를 언제까지 둘지는 [확인 필요]. 되돌리려면 그 한 줄을 지운다 |
| 2026-12-02 | 앱 업데이트를 준비(내려받기·검증·풀기)와 적용(서버 끄고 교체·다시 켜기)으로 나눈다. [업데이트]는 확인창 없이 백그라운드로 준비만 하고, 준비되면 [다시 시작해서 업데이트]를 눌러 확인창을 거쳐 적용한다. 미리 자동으로 받지 않고, 앱을 닫을 때 적용하지도 않는다 | 사용자 질문("업데이트 pitwall에서 받을 때 background로 받을 수 있나?")과 결정("누를 때만 받고, 버튼 누를 때 적용"). 예전에는 내려받기가 끝나는 순간 앱이 꺼져 owned 세션이 사용자가 고르지 않은 때에 끝났다. 내려받기는 지금처럼 사용자가 누를 때만 해서 7장 7항(외부 접속)을 바꾸지 않는다. 세션을 끝내는 것은 적용뿐이라 확인창을 적용으로 옮긴다. 준비한 작업 폴더는 다음 실행 때 지금처럼 치운다(남은 준비를 이어 쓰는 길을 새로 만들지 않는다) |
