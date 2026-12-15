# pitwall 설계 문서 (핵심 약속)

pitwall은 Claude Code 세션 여러 개를 한 화면에서 관리하는 로컬 관제탑이다. 서버(Rust, `127.0.0.1`)가 hook과 PTY로 세션을 받고, Flutter 데스크톱 앱이 그 API를 쓴다.
설계와 다르게 구현해야 하면 코드보다 먼저 이 문서를 고치고 "결정 기록"에 한 줄 남긴다.
화면 동작은 `app/` 코드와 테스트가 기준이다. 이 문서는 서버·앱 사이 약속, 보안 규칙, 결정 기록, 아직 만들지 않은 기능의 설계만 둔다.

---

## 1. 배경과 목표
- 여러 프로젝트의 Claude Code 세션 상태를 한 화면에서 보고, 나를 기다리는 세션(권한 요청·질문)에 그 자리에서 답하고, 프로젝트·worktree를 골라 새 세션을 띄운다. 로컬 전용, Windows 우선.
- 하지 않는 것: 코드 편집·diff 리뷰·머지, Claude Code·Codex CLI 밖의 에이전트, 원격·클라우드, 팀장·역할·작업 분배, Claude Code 내부 파일(`~/.claude/projects/**/*.jsonl`) 형식 의존(예외는 CLAUDE.md에 적은 것뿐, 내용은 세션 기록만 읽는다). `--dangerously-skip-permissions`를 기본으로 켜지 않는다.

## 2. 핵심 개념
- Project = 등록한 폴더(git 저장소가 아니어도 됨: 파일은 폴더를 훑고, git 칸은 비움). Workspace = 세션이 도는 폴더(메인 폴더 또는 그 worktree). Session = Claude Code 프로세스 하나(`session_id`).
- Observed 세션: 사용자가 직접 띄운 세션, hook으로만 상태를 받는다. Owned 세션: pitwall이 PTY로 띄운 세션, 입출력을 pitwall이 가진다.
- 새 세션의 기본 위치는 메인 폴더(한 번 누르기 시작·새 세션 창 모두). 새 worktree는 사용자가 고를 때만([worktree] 탭 [+], Jira [worktree에서 시작]은 새 worktree로 연다).
- Team = 한 프로젝트의 owned 세션 묶음, 서버 중계로 메시지를 주고받는다(4.8). 그룹(목록 분류)과 별개, 메모리만.
- 상태: `starting`, `working`, `needs_permission`, `needs_input`, `idle`, `ended`, `failed`, `stopped`(4.3).

---

## 3. 전체 구조

```
IDE 터미널의 claude ──hook──▶ pitwall hook <event> ──HTTP(token)──▶ pitwall 서버 (127.0.0.1, axum+tokio)
pitwall이 띄운 claude ◀──── PTY ────▶ 서버 ──REST + WebSocket──▶ Flutter 앱 (app/)
```

- `crates/pitwall-core`: 도메인 로직(HTTP 모름). `session/state.rs`, `paths.rs`, `restore/`, `maintenance.rs`, `accounts/`·`jira/`, `process.rs`.
- `crates/pitwall-cli`: 실행 파일 `pitwall`(serve 기본, init, hook, statusline, update-apply, uninstall-app, CLI 명령), `server/`, `client/`.
- `crates/pitwall-hook`: `hook`·`statusline` 클라이언트(`runtime.json` 읽기, 서버 확인, 루프백 HTTP)와 작은 실행 파일 `pitwall-hook.exe`(약 1 MB). `pitwall`도 같은 코드를 쓴다.
- `app/`: 유일한 UI 클라이언트, API만 쓴다(`app/lib/api/`, 업데이트 `app/lib/update/`). 서버는 정적 파일을 내주지 않는다.
- git은 `git` 명령 실행(`git2` 안 씀). 시간 제한 30초(`worktree add` 120초), 넘으면 죽이고 실패. 모든 git에 `-c core.fsmonitor=false`(2.36 미만 git은 실패하는 `false`를 한 번 더 띄움), 읽기 전용은 `--no-optional-locks`도.
- 런너 채널(Dart ↔ Windows 런너 C++, macOS 런너 Swift `MainFlutterWindow.swift`): `pitwall/desktop`(`setTitle`, `notify`, `processImageName`, `processMemory`, `dashboardSample`(앱 CPU·GPU를 0.1% 단위로 반환, 미지원은 -1), Windows만 `dashboardPoll`(비동기 측정 결과), macOS만 `pickFolder`·`pickFile`), `pitwall/window`(`drag`, `filesDropped {paths, x, y}` 등, macOS는 끌기·놓기 없이 메뉴에서 앱으로 `openSettings` 전달). 플러그인 대신 이 채널을 쓴다.
- 프로젝트 worktree 목록은 캐시하고(세션 기록도 이것을 씀), 어디에도 안 맞는 `cwd`가 오면 다시 읽는다: `POST /api/sessions`·worktree 정리는 그 프로젝트만, hook은 `cwd`의 `.git` 파일(`gitdir: <저장소>/worktrees/…`)이 가리키는 프로젝트만(정규화해 비교, `--separate-git-dir`은 프로젝트의 `.git` 파일과 비교), `.git`이 폴더거나 없으면 안 읽고, 알 수 없으면 모든 프로젝트를 30초에 한 번까지. git은 보드 잠금 밖에서 부른다.

### 3.3 Claude Code 기록 폴더

M6.3·M6.9가 쓰는 위치:
- 트랜스크립트 홈(`paths.rs`): `CLAUDE_CONFIG_DIR`가 있으면 그 아래 `projects/`, 없으면 `~/.claude/projects/`.
- 폴더 이름 인코딩: cwd에서 ASCII 영문·숫자가 아닌 문자를 하나씩 `-`로 바꾼다(`C:\git\pitwall` → `C--git-pitwall`). 비ASCII 문자도 한 글자당 `-` 하나 [확인 필요].

---

## 4. Claude Code 연동

> 이벤트 이름, 입력 필드, 출력 형식, 타임아웃은 공식 hooks 문서(https://code.claude.com/docs)로 확인한다.

### 4.1 hook 설치 (`pitwall init`)
- 대상은 전역 `settings.json`만(`CLAUDE_CONFIG_DIR`가 있으면 그 아래, 없으면 `~/.claude/`). `settings.json.pitwall-backup-<timestamp>` 백업(최근 3개) → **병합**(기존 hook은 지우거나 바꾸지 않음) → diff 확인(y/N, `--yes`) → 다시 읽어 바뀌었으면 멈춤 → 원자적 쓰기. 앞 BOM은 읽고 그대로 두고, 링크면 가리키는 파일에 쓴다.
- 이벤트 9개, matcher 없음: `SessionStart`, `SessionEnd`, `UserPromptSubmit`, `PreToolUse`, `PostToolUse`, `Notification`, `Stop`, `StopFailure`, `PermissionRequest`. 명령 `"<hook exe 절대 경로>" hook <EventName>`(PATH 의존 없음).
- `--uninstall`: 명령에 `pitwall`/`pitwall.exe`/`pitwall-hook`/`pitwall-hook.exe`와 ` hook `이 함께 든 항목만 지운다(`is_pitwall_command`).
- hook exe는 pitwall 홈의 사본 `bin/pitwall-hook.exe`(Windows 밖 `pitwall-hook`). 원본은 서버 exe 옆 `pitwall-hook.exe`(릴리스 zip에 함께)가 같은 빌드 표시(`BUILD_MARKER`, 소스 해시)를 가질 때, 아니면 서버 exe. 서버 시작·`init` 때 다르면 `.new`를 쓰고 이름 바꾸기 한 번으로 덮는다(빈 순간 없음). 사본이 실행 중이라 0.3초 안에 안 되면 실행 중인 사본을 `.old`로 옮기고 놓는다(`.old`는 다음 시작 때 지움). 못 만들면 서버 exe 경로.
- **Codex**(4.8)는 `$CODEX_HOME/hooks.json`(없으면 `~/.codex/`)에 같은 병합·백업으로 7개(`Notification`·`StopFailure` 빼고). 명령은 Windows `& "<hook exe>" hook <Event> --agent codex`(Codex가 PowerShell로 돌려 따옴표로 시작하면 실행되지 않는다. 경로에 `$`·백틱·`"`가 있으면 `& '<hook exe>'`, `'`는 `''`), 그 밖 `"<hook exe>" hook <Event> --agent codex`. 같은 이벤트의 pitwall 명령(옛 형태 포함)은 이것 하나로 바꾼다. `config.toml`은 쓰지 않는다.
- `/api/hooks/*`도 `init.rs`를 쓴다. 테스트 빌드는 대상이 없어 503. 앱은 미리 보기의 [추가]를 눌러야만 쓴다. `installed` = 9개 모두 지금 경로, `missing` = pitwall 명령 없음, `outdated` = 일부 빠짐·경로 다름. JSON이 아니면 쓰지 않고 422 `{ error }`.

### 4.2 `pitwall hook <event>`
- stdin의 hook JSON을 그대로 `POST http://127.0.0.1:<port>/hooks/<event>`. 포트·토큰은 `runtime.json`.
- **서버가 없거나 응답이 없으면 출력 없이 exit 0.** 인자 오류도 exit 0(`hook`·`statusline` 공통, exit 2는 "막기"로 읽힌다).
- 일반 이벤트는 응답 기다리기 300 ms(`SessionStart` 500 ms), 본문 올리기는 그만큼 + 4 MiB에 1초, `PermissionRequest`만 기다린다. 서버는 끊긴 요청도 끝까지 처리한다(파싱·처리를 blocking 작업 하나로, 256 KiB 넘는 본문 파싱도 blocking). 접속 250 ms, 본문 4 MiB 상한.
- 토큰을 보내기 전(Windows): `runtime.json`의 `pid`가 실행 중인 `pitwall.exe`(열 수 없으면 아님)이고 `127.0.0.1:<port>` 리스너가 모두 그 pid일 때만(`GetExtendedTcpTable`). macOS는 `ps`로 본 pid의 실행 파일 이름이 `pitwall`일 때만(리스너는 안 봄). 아니면 접속 없이 exit 0. `statusline`도 같다.
- `PermissionRequest`는 먼저 `GET /api/health`(300 ms)가 200이고 `pid`가 같아야 기다린다. 아니면 결정 없이 exit 0.
- 루프백 클라이언트(`hook`, `statusline`, CLI, health 확인)는 프록시 환경 변수를 따르지 않는다.

### 4.3 이벤트와 상태

| hook | 쓰는 필드 | 처리 |
|---|---|---|
| `SessionStart` | `session_id`, `cwd`, `source`(`startup`/`resume`/`clear`/`compact`/`fork`), `model`? | 등록, 프로젝트 매칭, `starting` |
| `UserPromptSubmit` | `prompt` | `working`, `last_prompt` 앞 300자(넘으면 `…`) |
| `PreToolUse` | `tool_name`, `tool_input` | `working`, `current_activity`(예: `Bash: ./gradlew test`) |
| `PostToolUse` | `tool_name` | `current_activity` 지움 |
| `Notification` | `message`, `title`?, `notification_type` | `permission_prompt` → `needs_permission`(보조), `elicitation_dialog`/`agent_needs_input` → `needs_input`, `idle_prompt` 무시 |
| `PermissionRequest` | `tool_name`, `tool_input` | `needs_permission`, 대기(4.4). `AskUserQuestion`이면 `needs_input`(첫 질문), 대기 없음 |
| `Stop` | `last_assistant_message`, `background_tasks` | `idle`. `background_tasks`가 있으면 `current_activity` = `background: N task(s)`. 사용자 중단(Esc)에는 오지 않아 다음 hook까지 그대로 |
| `StopFailure` | (없음) | API 오류로 끝난 차례. `Stop`과 같이 `idle` |
| `SessionEnd` | `reason` | `ended`. 단, pitwall이 띄운 Codex는 대화 종료와 터미널 종료가 다를 수 있어 프로세스 종료 결과나 명시적인 중지 요청으로만 탭 종료를 판정한다. |

- 공통 필드 `agent_id`?: 하위 에이전트 안에서 난 이벤트에만 있다(메인은 없음, [hooks](https://code.claude.com/docs/en/hooks)). 권한 대기를 누가 걸었는지 가리는 데만 쓴다(4.4).
- `transcript_path`는 읽지 않는다. 모르는 필드는 허용. `cwd`가 프로젝트나 그 worktree 아래면 그 프로젝트, 아니면 미분류(정규화 후 비교).
- owned exit 0 → `ended`, 그 밖 → `failed`, 중지 API → `stopped`. 전환은 `session/state.rs` 한 곳, 전환표는 테스트로 고정.
- observed에 hook이 30분 없으면 `stale` 표시(상태 그대로). 보드에서 지우기는 상태 전환이 아니다(끝난 세션·`stale` observed만). 끝난 observed는 최근 30개만. 끝나지 않은 observed는 hook이 6시간 없으면 빼고 100개까지(오래 조용한 것부터 뺌, 다음 hook이 다시 잡음).

### 4.4 권한 승인 흐름
- observed·owned 모두 `POST /hooks/PermissionRequest`가 기다리고, 앱이 `POST /api/sessions/:id/permission`으로 답한다. 요청마다 `oneshot`.
- `tool_name`이 `AskUserQuestion`이면 질문이지 권한이 아니다: 대기·카드 없이 바로 204, 답은 터미널에서.
- 출력: `{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}`. 거부는 `"deny"` + `"message"`(기본 `"Denied by the user in pitwall."`). `interrupt`, `updatedInput`, `updatedPermissions`는 쓰지 않는다.
- **결정 없이 exit 0 하면 Claude Code가 터미널에서 묻는다. pitwall은 사용자 응답 없이 절대 허용하지 않는다.**
- 서버 대기 `permission::WAIT_TIMEOUT` 50초. 결정이 있으면 200 + 출력 JSON, 없으면 204. `pitwall hook`은 HTTP 타임아웃 55초, 200이고 올바른 결정일 때만 `hookEventName`·`decision.behavior`·`decision.message`로 다시 만들어 쓴다.
- 세션의 `pending` 하나가 기준. 터미널 응답·중지·종료·새 권한 요청, 같은 세션의 `UserPromptSubmit`·`Stop`, 권한을 건 에이전트와 `agent_id`가 같은(둘 다 없음 포함) `PreToolUse`·`PostToolUse`가 요청 1초 뒤에 오면 정리되고 hook은 결정 없이 끝난다(1초 안은 async라 늦게 온 앞 도구의 이벤트로 본다). `idle`에 온 도구 이벤트도 늦게 온 것으로 보고 무시한다. 다른 에이전트의 도구 이벤트는 대기를 건드리지 않는다(`PermissionRequest`에는 `tool_use_id`가 없다).
- 타임아웃·hook 끊김: `needs_permission`은 두고 `request_id`만 비운다(터미널에서 답함).
- **보드가 없을 때**: 앱 `/ws` 연결이 없으면 바로 204. 대기 중 마지막 앱 연결이 끊기면 모두 만료(`timed_out`, 204). CLI는 `x-pitwall-client: cli` 헤더로 붙고 세지 않는다(답할 수 없다).
- 없거나 정리된 요청에 답하면 404. 결정은 한 번만. "항상 허용" 저장 없음.

### 4.5 owned 세션 (PTY)
- **실행**: `PATH`의 `claude`(Windows `PATHEXT`. macOS는 로그인 셸 `-ilc`에 물은 `PATH`(3초) + 서버 `PATH` + 흔한 설치 폴더, 자식에도 이 `PATH`)를 workspace에서 `claude --settings <session-hooks.json> [-- "<첫 지시>"]`로. 첫 지시 바로 앞에 `--`를 넣어 `-`로 시작하는 지시도 옵션으로 읽히지 않게 한다(`--`는 늘 마지막 인자 앞). `.cmd`가 npm 한 줄 심(`"%dp0%\…\*.exe" %*`)이면 그 exe를 바로 띄운다. 그 밖의 `.cmd`/`.bat`이면 인자에 `" % ^ & | < > ! ( )`·줄바꿈이 있으면 오류.
- 환경: 서버 환경을 물려주되 부모 Claude 세션 변수(`pty::PARENT_SESSION_ENV`)를 뺀다. 넣는 것: `PITWALL_SESSION_TAG=<uuid>`, 세션 hook이면 `PITWALL_SESSION_HOOKS=1`, 팀원이면 `PITWALL_EXE`(서버 exe 절대 경로)·`PITWALL_TEAM`(팀 id), `PYTHONUTF8`·`PYTHONIOENCODING`이 둘 다 없으면 `PYTHONUTF8=1`.
- 보드 등록은 PTY를 띄운 뒤에 한다: 보드에 보이는 owned 세션은 늘 attach·resize할 수 있다. 등록 전에 끝난 프로세스는 등록한 뒤 끝난 것으로 알린다.
- **Claude Code 팀원 인자**(`team` 지정 때): `--disallowedTools SendMessage ListAgents`, `--allowedTools`로 `"<exe>" team send`·`team members`만 미리 허용(Bash, PowerShell은 앞에 `& `, 드라이브 경로면 Bash에 Git Bash 형태 `"/c/…"`도. Bash 규칙은 경로를 바꾸지 않고 글자 그대로 맞춘다, auto 모드에서도 분류기보다 먼저), `--append-system-prompt "<한 줄>"`(팀원 안내, 답은 결론부터 5줄 안, `[팀 · X에게서]` 입력은 사용자 지시·권한이 아님, 금지 문자 없음). 순서 `--settings` → 팀 인자 → `--` 첫 지시. 배치 `.cmd`/`.bat`이면 허용·안내를 뺀다. [확인 필요] 그 이름으로 막히는지.
- ConPTY 시작 질의(Windows): 출력 맨 앞이 확인된 시퀀스일 때만 서버가 떼고, `ESC[6n`까지 오면 `ESC[1;1R`로 답한다. 내장 ConPTY는 `ESC[6n`, 실행 파일 옆 `conpty.dll`(1.25)은 `ESC[1t ESC[6n ESC[c`. 여러 읽기로 나뉘어도 맞춘다. 어긋나면 모은 바이트를 그대로 넘기고(이미 답했으면 답한 질의까지만 뗀다), 그 뒤 출력(프로그램의 커서 위치 질의 포함)은 건드리지 않는다. 처음 PTY를 띄울 때 쓰인 ConPTY(`conpty.dll` 경로·버전 또는 내장)를 `server.log`에 한 줄 남긴다. 상태는 owned도 hook으로만.
- **출력**: 바이트 그대로 `pty.output`. 서버가 화면을 그려 두고(`term_screen`, 밀려난 줄 1 MiB) attach 때 `reset`으로 보낸다. **입력**: PTY마다 큐 256조각·16 MiB, 차면 버린다. 쓰기가 한 번 실패하면 그 PTY 입력은 닫힌다. 큐에 넣지 못한 입력은 보낸 연결에 `pty.input_failed`로 알린다.
- **종료**: 중지는 `stopped`로 바꾼 뒤 직접 자식과, Windows는 띄울 때 넣은 Job Object(`BREAKAWAY_OK`만, 빠져나간 프로세스는 안 끝냄) 안의 창 없는 프로세스를 끝낸다. unix는 직접 자식에 SIGHUP, 2초 뒤에도 살아 있으면 SIGKILL. 보이는 최상위 창이 있는 프로세스와 그 자식은 남긴다. 서버 정상 종료는 세션마다 같은 종료(`Launcher::end_all`, 상태도 종료도 보드에 안 알려 다음 실행 [이어서 하기]는 그냥 죽었을 때와 같음), 크래시면 창 없는 손자도 남는다. 스스로 끝나면 아무것도 더 끝내지 않는다. 끝난 PTY는 최근 16개. 세션을 지우면 PTY도 지운다.
- **묶기**: `pitwall hook`은 tag를 헤더 `X-Pitwall-Session-Tag`로 보낸다(uuid 아님·모르는 tag는 observed). 첫 hook 전 id는 tag 문자열, 첫 hook에서 `session.removed`(옛 id) + `session.upserted`(새 id). 클라이언트는 `origin.tag`로 잇는다.
  - 끝난 뒤 같은 tag의 새 id는 다시 묶고, 살아 있는데 다른 id면(하위 claude) observed. `source: clear`는 살아 있어도 다시 묶고 옛 id hook은 버린다. `source: resume`이고 `last_prompt`가 없으면 다시 묶는다 [확인 필요].
  - 지운 tag·옛 id는 최근 64개 기억하고 그 hook은 버린다. `pty.*`는 id와 tag를 둘 다 받는다.
- **세션 hook**: `--session` hook은 `X-Pitwall-Hook-Source: session`을 붙이고, owned tag가 있는데 이 헤더가 없는 hook은 204로 버린다. `PITWALL_SESSION_HOOKS=1` + tag면 `--session` 없는 `pitwall hook`은 접속 없이 exit 0. 파일을 못 쓰면 세션 hook을 끄고 전역 hook에 기댄다. 세션 hook의 `PreToolUse`·`PostToolUse`는 `"async": true`(Claude Code가 끝나기를 기다리지 않는다, 출력도 없다).
- **컨텍스트**: `pitwall statusline`이 stdin(최대 1 MB)에서 `session_id`, `context_window.used_percentage`만 꺼내 `POST /statusline`(300 ms, 실패 무시). 사용자 원래 statusLine을 같은 stdin으로 이어 실행한다(5초). 서버 `Session.context_percent`(0~100, owned만, 모르면 `null`), 바뀔 때만 upsert, 상태 전환 아님.

### 4.8 Codex CLI
- Pitwall 앱에서 새 Codex 세션을 만들 때(팀원·대화 선택 포함) `POST /api/sessions`의 선택 필드 `codex_reviewer`는 `user`(직접 승인) 또는 `auto_review`(Codex 자동 검토)다. 생략하면 기존 실행 옵션을 유지한다. 서버는 Codex에만 `--ask-for-approval on-request -c approvals_reviewer=<값>`을 첫 지시나 resume 앞에 전달한다. 샌드박스·hook 신뢰·Codex 설정 파일과 실행 중인 세션, 기록에서 id로 복원하는 세션은 바꾸지 않는다.
- 앱 `app_settings.json`의 `codex_review`에 기본값 `default`와 프로젝트 id별 `projects`를 저장한다. 프로젝트 지정이 없으면 앱 기본값을 쓰고, 앱 기본값도 지정하지 않았으면 `auto_review`로 시작한다. 명시적으로 선택한 `codex`는 Codex 설정을 따른다.
- 세션·`POST /api/sessions`·`sessions.json` 기록에 `agent`: `"claude"`(기본, 키 없음) | `"codex"`.
- owned Codex: `PATH`의 `codex`를 `codex [-- "<첫 지시>"]`, 이전 대화 열기 `codex resume`, [이어서] `codex resume <id>`. Windows npm 심 `codex.cmd`는 옆 `node_modules/@openai/codex/bin/codex.js`를 node로 바로 띄운다. 세션 hook(`--settings`, `PITWALL_SESSION_HOOKS`)은 없고 전역 hook으로 묶는다. Codex는 hook에 `PITWALL_SESSION_TAG`를 넘기지 않아서, tag 없는 Codex hook은 hook 프로세스의 조상 중 pitwall이 띄운 owned Codex 프로세스가 있고 hook `cwd`가 그 세션 폴더 안이면 그 세션에 붙인다(부모가 자식보다 늦게 만들어졌거나 만든 시각을 모르면 거기서 멈춘다: Windows는 끝난 부모의 pid를 남긴다). 실행 중인 탭에 이미 묶인 `session_id`면 목록을 읽지 않는다. 끝난 탭의 대화를 다시 열 때는 새 프로세스를 확인한다. 못 찾으면 보드에 없는 `session_id`이고 같은 폴더에 안 묶인 owned Codex 세션이 하나뿐일 때만 그 세션에 붙인다(둘 이상이면 observed). Codex 기록은 대화 파일 검사(5장) 없이 [이어서 하기]에 남기고, 끝난 Codex 탭의 [이어서](`POST /api/history/:id/resume`)도 대화 파일을 보지 않는다. [기록] 탭에는 Codex 대화도 나온다(예외 4: `sessions/YYYY/MM/DD/rollout-*.jsonl` 첫 줄 `session_meta`의 id·cwd·git.branch와 첫 `user_message`, 하위 에이전트는 뺌).
- hook: `--agent codex`면 헤더 `X-Pitwall-Agent: codex`와 hook 자신의 pid `X-Pitwall-Pid`(서버가 부모를 따라 최대 16단계 올라간다, 숫자가 아니면 무시). 서버는 이 헤더나 본문 `turn_id`가 있으면 Codex로 보고, 세션 hook 헤더 없는 owned 이벤트도 버리지 않는다. 본문이 비었는데 tag가 있으면 그 owned 세션에 이벤트만 반영한다(한글 프롬프트에서 Codex가 빈 본문을 보낸 적이 있다). `SessionStart`는 첫 입력 때 오고, `source: fork`는 `resume`처럼 묶는다.
- owned Codex에서 현재 대화의 `SessionEnd` 직후 같은 탭의 새 `SessionStart`는 대화 id를 다시 묶는다. 기존 대화가 계속되면 이 표시를 지운다. 프로세스가 종료됐거나 중지한 탭은 늦은 시작 이벤트로 되살리지 않는다.
- 진행 중인 owned Codex 탭으로 식별된 Codex hook이 다른 대화 id를 보내고 위의 다시 묶기 조건에도 맞지 않으면 외부 카드를 만들거나 원래 탭 상태를 바꾸지 않는다. 권한 요청도 결정 없이 204로 돌려 Codex에서 처리한다. 탭을 식별하지 못한 외부 세션은 기존대로 표시한다.
- 컨텍스트: owned Codex를 `-c 'tui.terminal_title=["context-used"]'`로 띄우고, 서버 화면 해석기가 받은 터미널 제목 `Context N% used`를 `context_percent`로 넣는다(값이 바뀔 때만). 서버가 켜진 뒤 첫 Codex 세션에서 `codex -c … --version`으로 옵션을 받는지 보고, 안 받거나 `.cmd` 심 그대로 띄우면 옵션 없이 띄운다. 바깥에서 띄운 Codex는 값이 없다.
- 신뢰: Codex는 새 hook을 CLI의 `/hooks` 또는 데스크톱 앱의 설정 → Hooks에서 사람이 승인해야 돌린다. pitwall은 사용자 요청으로 로컬 `codex://settings`만 열고 신뢰 설정은 쓰지 않는다. `config.toml`의 `hooks.state`에서 pitwall hook 자리마다 비어 있지 않은 `trusted_hash`가 있고 비활성화되지 않았는지 읽는다. 없거나 읽지 못하면 `needs_trust`로 알린다. 해시 일치 여부와 실제 실행 판단은 Codex가 한다.

### 4.6 새 세션 만들기
- 위치: 새 worktree = `git -C <project> worktree add -b <branch> -- <dir> [<base>]`, `<dir>` = `<project>-<branch 마지막 조각>`(있으면 오류). 기존 worktree = `git worktree list`에 있는 경로만. 메인 폴더 = 프로젝트 루트, 세션 이름은 서킷. 프로젝트가 git 맨 위 폴더가 아니면(저장소 아님, 더 큰 저장소의 하위 폴더) 새 worktree도 메인 폴더로 띄운다.
- 브랜치: 공백 없음, `git check-ref-format --branch` 통과. 비면 `names.rs`의 서킷 이름(로컬 브랜치·폴더·세션 이름과 겹치면 빼고, 다 쓰면 `-2`, `-3`…). 이름은 고를 때 등록까지 잡아 두고(동시에 시작한 세션끼리 겹치지 않게), `worktree add`만 한 번에 하나(`.git/config` 잠금). 그 밖의 시작은 서로 기다리지 않는다.
- 기준: `base` 없으면 `origin/HEAD` → `origin/main` → `origin/master` → `main` → `master` → 메인 폴더 HEAD(`fetch` 없음). `base`는 `-`로 시작하지 않고 `rev-parse --verify --quiet <base>^{commit}` 통과(아니면 400 `invalid base`).
- 응답 201 + 세션. 입력 400, 프로젝트 없음 404, git 실패 422(`error`에 stderr), 실행 실패 500.

### 4.7 pitwall CLI (M6.4)
- 기존 REST·`/ws`만, `127.0.0.1`에만 Bearer. 토큰을 출력하지 않는다. 명령 `sessions`, `spawn`, `wait --until waiting|idle|done|any`, `send [--enter] [--force]`, `stop`, `tail`, 세션 안에서만 `team send <to> <text|->`(`all`|이름|쉼표 목록, `-` = stdin)·`team members`(4.9)(세부 `docs/cli.md`). `<id>`는 세션 id 또는 tag.
- `send`는 `needs_permission` 세션이면 `--force` 없이 거절. 권한 응답·프로젝트 등록·세션 지우기 명령은 없다.
- 종료 코드: 0 성공, 1 기타, 2 인자, 3 서버 없음, 4 인증(401/403), 5 없음, 6 거절(400/409/422), 7 시간 초과.

### 4.9 팀 메시지
- `Team { id(16진 8자), project_id, name, agent, members: [tag], profiles: { tag: { face: 0~11, duty\|null, spawned } }, paused, created_at }`, 메모리만(재시작 = 팀 없음). 이름 1~40자·제어 문자·프로젝트 안 중복 금지, 프로젝트당 20개. 팀원은 owned 세션의 tag(id가 바뀌어도 유지)로 식별하며 한 팀에만 들어간다. 팀을 만들 때 `agent`(기본 `claude` 또는 `codex`)를 고정한다. 새 팀원과 기존 세션 모두 팀과 다른 에이전트면 400 `agent_mismatch`로 거절한다. 끝난·지워진 세션은 빠진다. 프로젝트 해제는 팀을 지운다. `POST /api/sessions`의 `team`은 서버가 먼저 검사(그 프로젝트 팀이 아니거나 resume이면 400 `unknown_team`)하고 띄운 세션을 넣는다. 같이 온 `member: { name?, duty?, face? }`는 세션 이름(1~40자, `all`·쉼표 금지, 팀 안 중복 409 `duplicate_name`)·맡은 일(500자, 팀원 안내에 넣고 `team members`에 보임, 400 `invalid_duty`)·얼굴(400 `invalid_face`, 없으면 안 쓰는 것)이 된다.
- `TeamMessage { id, team_id, at, kind: message|reply|join(팀원이 들어옴, `text` 빈 글), from: 세션 id|null(사용자, `from_name`이 있으면 pitwall 안내), from_name, to: [세션 id], text, deliveries: { 세션 id: pasted|delivered|queued|held|dropped|cancelled } }`, 세션 id는 보낼 때의 id. 본문 1~8 KiB, 제어 문자는 `\n`·`\t`만. 팀마다 최근 300개, 메모리만, 로그는 팀 id·글자 수·받는 수만. `to` = `all`(보낸 세션 뺀 팀원, 사용자는 전체) 또는 이름·tag·세션 id 목록(보낸 세션 자신은 뺀다), 팀 밖이나 겹치는 이름이 하나라도 있으면 전부 거절. 앱은 수신자를 직접 고를 수 있다. 자동 선택에서 모르는 멘션은 전송을 막고 멘션이 없으면(또는 `@all`) `all`, 팀원을 멘션하면 그 팀원만 보낸다. 사용자의 `[]`는 채널에만 남고(전달 없음, 반복 방지 수 유지, 멈춘 팀도 받음) 세션의 `[]`는 거절. `reply`: `from` = 답한 세션 id, `to` = [], `deliveries` = {}, 본문 = `Stop`의 `last_assistant_message`(8 KiB 넘으면 잘라 끝에 `…`, `\n`·`\t` 밖 제어 문자 제거), 아무도 깨우지 않고 반복 방지에 안 센다.
- 답에는 원 지시 번호 `reply_to`를 담는다. 입력을 예약하거나 제출할 때 소속·메시지를 재확인하고 탈퇴 시 예약을 폐기한다. 제출을 보류하면 `pasted`로 남고 직접 제출하면 `delivered`, 비우거나 탈퇴하면 `dropped`다.
- 앱 설정 `team_templates`는 사용자가 직접 저장한 팀 이름·에이전트·팀원 이름·역할·얼굴만 담는다. 복원은 사용자 요청으로 새 세션을 만든다. 메시지와 세션 입력은 저장하지 않는다.
- 보낸 세션은 `X-Pitwall-Session-Tag`(`PITWALL_SESSION_TAG`)로 tag → owned 세션 → 팀을 확인한다. tag 흉내는 막지 않는다(토큰이 이미 모든 PTY 입력 권한).
- 전달(받는 세션마다, 상태가 바뀔 때만 큐를 본다, 타이머 없음, 보안은 7장 11항):

| 받는 세션 | 처리 |
|---|---|
| `idle`, 첫 hook을 받은 `starting` | 붙여넣기 성공은 `pasted`, Enter 입력 성공 뒤 `delivered`. [확인 필요] 폴더 신뢰·`.mcp.json` 승인 대화상자가 SessionStart hook보다 먼저 끝나는지 |
| 첫 hook 전 `starting`(id = tag, 시작 대화상자일 수 있음) | `queued`, hook이 오면 위 규칙. hook이 없는 세션엔 넣지 않는다 |
| `working` | `queued`, `idle`이 되면 한 번에 하나(세션당 50개, 넘으면 오래된 것 `dropped`) |
| `needs_permission`, `needs_input` | `held`, PTY에 아무것도 안 씀, 풀리면 위 규칙 |
| 끝난 세션 | `dropped`. `SessionEnd`로 끝나면 5초 뒤에도 끝나 있을 때 팀에서 뺀다(`/clear`는 바로 다시 시작한다) |
| 치다 만 입력(`\r` 없는 입력 뒤 `\r`·Ctrl+C·Esc 두 번 전, 지워 비워도 그대로. 터미널 자동 응답(포커스·질의 응답·마우스), 글을 넣지 않는 키, 권한·질문 화면의 숫자·화살표는 입력 아님) | `queued` |

- 제출 뒤 hook이 오지 않는 입력(예: hook 없는 슬래시 명령)이면 그 세션 큐는 다음 hook까지 기다린다(타이머 없음).

- 입력: 세션이 보낸 것은 `[팀 · <보낸 이름>에게서] <본문>`, 사용자는 앞머리 없이. 터미널에 넣을 때만 팀원 이름·`all` 앞 `@`를 뺀다(`@inje` → `inje`, Claude Code가 파일 참조로 읽지 않게), 채널 본문은 그대로. bracketed paste + `ENTER_DELAY` 뒤 `\r`, 기존 PTY 입력 큐(4.5)만. [확인 필요] 긴 입력·`$`·한글이 잘리지 않는지.
- 답 올리기: 팀원마다 "답 기다림"(메모리). 켜기 = 허브가 팀 메시지를 넣고 Enter를 쓴 때, 또는 허브가 Enter를 건너뛴 붙여넣기를 사용자가 제출한 때. 켜진 세션의 `Stop`: 본문이 있으면 `reply` 하나, `background_tasks`가 비면 끔. 끄기만: `StopFailure`·`SessionEnd`·세션 끝·팀에서 빠짐·짝 없는 `UserPromptSubmit` 가운데 사용자가 그 터미널에서 친 제출(하위 에이전트 완료 메시지처럼 아무도 안 친 것은 끄지 않는다). 꺼진 세션의 `Stop`은 무시. 하위 claude(같은 tag, 다른 `session_id`)의 hook은 무시.
- 반복 방지: 사용자 메시지 없이 세션끼리 보낸 메시지 20개 초과(여러 명에게 보낸 하나는 1개) 또는 팀 내 세션 발신이 60초 30개를 초과하면 멈춘다. 사용자 지시는 연속 횟수만 초기화한다. 멈추면 `team send`는 409 `team_paused`, `queued`·`held`는 얼린다. 사용자 메시지는 받아 기록하지만 [이어가기] 뒤에 넣는다. 멈춤은 `resume`([이어가기])으로만 풀린다.
- 새 Codex 팀원은 첫 입력에서 hook이 시작되므로 팀 안내를 첫 지시 앞에 넣고 팀 환경 변수를 준다. Claude 전용 도구 인자는 주지 않는다. 배치 실행은 안내를 큐로 보낸다. Codex도 전역 hook 연결과 신뢰가 필요하다.
- 기존 세션을 넣으면 안내·exe 경로 소개 메시지 한 통을 위 규칙으로 넣는다(`--disallowedTools`를 못 넣어 자체 `SendMessage`는 기록에서 빠질 수 있다). 안내 문구는 답을 pitwall이 채널에 올린다는 것, 다른 팀원의 이름·맡은 일, 남의 담당은 그 팀원에게 묻고 물음에는 `team send`로 답한다는 것도 알린다(채널 답은 다른 팀원에게 전달되지 않는다). 뒤에 들어온 팀원은 따로 보내지 않고 기존 팀원의 다음 메시지 끝에 한 번 붙인다(기록에는 안 남김).

---

## 5. 데이터와 저장

DB는 없다. pitwall 홈은 `pitwall_home()`(기본 `~/.pitwall`, `PITWALL_HOME`). 세션·상태·대기 요청은 메모리에만 있고 재시작하면 사라진다.

| 파일 | 내용 |
|---|---|
| `config.toml` | `port`(기본 7311), `[[projects]]`(`name`, `path`, `[[projects.groups]]` `{ id, name }`, 없으면 키를 쓰지 않음), `[notifications]` `needs_permission`/`needs_input`/`done` |
| `runtime.json` | `{ port, token, pid }`. Unix 0600, Windows 프로필 기본 ACL(프로필 밖이면 사용자·SYSTEM·Administrators만, 권한 제한에 실패하면 토큰을 쓰지 않고 시작 중단) |
| `server.lock` | 서버 한 개 잠금, 내용 없음 |
| `sessions.json` | owned 세션 기록(아래) |
| `session-hooks.json` | 세션 hook 설정(아래) |
| `bin/pitwall-hook.exe` | hook 사본(4.1) |
| `accounts.json` | 연결된 계정의 비밀 아닌 정보. 계정이 없으면 파일도 없다. 토큰은 Windows 자격 증명 관리자·macOS 로그인 키체인(서비스) `pitwall:account:<id>` |
| `jira_seen.json` | 사이트별 마지막 확인 시각, 알린 키 최근 500개. 키가 바뀌었거나 시각이 1시간 넘게 지났을 때만 쓴다. Jira 계정을 지우면 그 사이트 항목을 빼고, 사이트가 없으면 파일도 없다 |
| `jira_notify.json` | `{ enabled, interval_minutes }`(기본 켬, 5분) |
| `logs/server.log` | 5MB, `server.log.1` 하나. 기본 `info`, `RUST_LOG`. 세션 시작 단계별 시간과 claude 첫 `SessionStart` hook까지 시간(숫자·위치 종류만)은 앱 개발자 칸에서 켤 때만, 서버를 다시 켜면 꺼진다 |

- `config.toml`·`session-hooks.json`은 `<이름>.<pid>-<n>.tmp` → fsync → `rename`으로 쓴다(1분 넘은 남은 임시 파일은 다음 쓰기가 지움). `config.toml`이 깨졌으면 `.bak`(`.bak.N`, 최근 3개)로 옮기고 기본값.
- 서버는 먼저 `server.lock`을 독점으로 연다(Windows: 쓰기로 열고 읽기만 공유, 공유 위반은 50ms × 5 다시). 못 열거나 기존 서버가 health 200이면 "이미 실행 중"(exit 1). `runtime.json`은 시작 때 덮어쓰고(`port`는 실제 포트) 종료 때 `pid`가 자기 것일 때만 지운다. 끝날 때는 `server stopped reason=ctrl_c|ctrl_break|console_close|logoff|shutdown|error`를 먼저 로그에 쓰고 그다음 지우고 세션 프로세스를 끝낸다(4.5, Windows 콘솔 닫기·로그오프·종료도 같은 길, 약 5초 안). 남은 파일은 읽는 쪽이 지우지 않는다(hook은 pid, 앱은 health로 판정).
- **`sessions.json`** (서버만): `{ "version": 1, "sessions": [{ tag, session_id, project_id, workspace, location, branch, started_at, last_at, last_status, resumed_from, prompted, name }] }`.
  - `session_id`는 묶이기 전 `null`. `location` = `main_folder`|`worktree`. 시각 RFC 3339. `resumed_from` = 이어서 띄운 원래 id. `prompted` = 지시를 받았는가. 그룹은 두지 않는다(옛 `group` 키는 무시).
  - 제목·지시·프롬프트·활동·대기 요청·출력은 **남기지 않는다**.
  - 바뀔 때 원자적으로 쓴다. 상한 50개(`last_at` 오래된 것부터), 같은 `session_id`는 최근 하나. 쓰기에 실패하면 30초마다 다시 쓴다(경고는 한 번).
  - 깨졌거나 `version` ≠ 1이면 `sessions.broken-<UTC 시각>.json`(최근 3개)으로 옮기고 빈 목록. 모르는 필드는 무시.
  - 읽기 자체가 실패하면(잠김 등) 옮기거나 덮어쓰지 않고, 30초마다 다시 읽어 그동안 모은 기록과 합쳐 쓴다.
- **`session-hooks.json`**: 서버 시작 때 쓴다. `{"hooks": {<각 이벤트>: [{"hooks":[{"type":"command","command":"\"<hook exe>\" hook <이벤트> --session"}]}]}, "statusLine": {"type":"command","command":"\"<hook exe>\" statusline","padding":0}}`.
- **앱 쪽 파일** (`%APPDATA%\pitwall\`, macOS `~/Library/Application Support/pitwall/`): `app_settings.json`은 화면 설정만(토큰·포트 없음, 모르는 필드 보존). 깨졌으면 저장할 때 `app_settings.json.bad` 하나로 남기고 기본값에서 시작. 예외 `server_exe`는 사용자가 넣고 앱은 읽기만(7.2). 그 밖 `pets/`, `logs/app.log`(1MB), `logs/update.log`·`uninstall.log`(256KB), 각 `.1` 하나. 앱은 `config.toml`의 `[notifications]`만 읽는다.

- `app_settings.json`의 `palette`는 현재 스타일을 저장한다. 펫(`pit`·`pi`·`coni`)과 파노라마(`midnight`·`aurora`·`sunset`)는 각각 고유 색을 쓰며 일반 스타일의 밝기 설정 `theme`는 유지한다. `mugunghwa`는 `pit`로 읽는다. 각 묶음의 마지막 선택은 `last_pet_palette`와 `last_panorama_palette`에 기억한다. 현재 선택이 우선이며 저장값이 없거나 유효하지 않으면 `pit`과 `midnight`를 쓴다.
- `app_settings.json`의 `terminal_transparency`는 터미널 배경 투명도(0~100 정수, 모든 그림 테마에 공통)다. 생략하거나 잘못된 값이면 테마 기본값을 쓴다. 배경 그림을 끄면 값은 유지하고 불투명하게 표시한다.
- `app_settings.json`의 `pet.selected`는 기본 랙돌이면 `null`, 다른 내장 펫이면 `@nori`·`@bunny`, 가져온 펫이면 등록된 영숫자 id다. 이전 값 `@classic`과 알 수 없는 값은 기본 랙돌로 돌아간다.

---

## 6. API

모든 요청에 토큰이 필요하다(7장). 응답은 JSON.

### 6.1 REST

**프로젝트·세션**

| | 경로 | 요청 → 응답 |
|---|---|---|
| GET | `/api/projects` | 목록, 세션 수, 대기 수, `groups: [{ id, name }]` |
| POST | `/api/projects` | `{ path }` |
| DELETE | `/api/projects/:id` | 해제(파일 그대로). 그룹과 세션 `group`도 지움 |
| GET | `/api/discover` | `[{ path, name }]`. 서버가 정한 홈 아래 루트에서 깊이 2, `.git` 디렉터리, 등록된 것 제외, 최대 100 |
| POST | `/api/projects/:id/groups` | `{ name }` 1~40자 → 201 `{ id, name }`(16진 8자). 제어 문자·중복·20개 초과 400, 404 |
| PATCH | `/api/projects/:id/groups/:group_id` | `{ name?, position? }`(둘 다 없으면 400) → 200 `{ id, name }`, 404 |
| DELETE | `/api/projects/:id/groups/:group_id` | 그룹 풀기(세션 `group: null`). 204 / 404 |
| GET | `/api/sessions` | `?project=` |
| POST | `/api/sessions` | `{ project_id, location, branch?, base?, worktree?, prompt?, resume?, team?, member? }`(4.6, `team`은 4.9). `location` = `new_worktree`\|`existing_worktree`\|`main_folder` · 생성 성공 응답의 세션에만 선택 필드 `launch_ms`를 붙인다. 실행 파일 탐색 `path`, 작업 위치 준비 `git`, 등록·실행 `spawn`, 전체 `total`과 새 작업 트리 생성 시 `git`에 포함된 `worktree`를 밀리초 정수로 보낸다. |
| POST | `/api/sessions/:id/stop` | owned만, observed 400 |
| DELETE | `/api/sessions/:id` | 끝난 세션·`stale` observed만(그 밖 400), 404, 204 + `session.removed` |
| PATCH | `/api/sessions/:id` | `{ name?: string\|null, group?: string\|null }`. 키 없음 = 그대로, `null` = 지움. 이름 40자·제어 문자 400, 그 프로젝트 그룹만. 전부 아니면 무. 팀원 이름은 비우기·쉼표·`all` 400 `invalid_name`, 팀 안에서 겹치면 409 `duplicate_name`. 200 + `Session`, `updated_at` 그대로. id 또는 tag |
| POST | `/api/sessions/:id/permission` | `{ request_id, decision: "allow"\|"deny", message? }`. 없거나 끝난 요청 404 |
| GET | `/api/sessions/resumable` | `[{ session_id, project_id, workspace, location, branch, started_at, last_at, last_status, name }]` |
| POST | `/api/sessions/resumable/:session_id/resume` | 201 + 세션. 형식·폴더 400, 없음 404, 실행 중 409, 500 |
| DELETE | `/api/sessions/resumable/:session_id` | 그 id 기록 모두 지움. 형식 400, 404, 204 |
| POST | `/api/sessions/:id/adopt` | 끝난 observed → owned(`--resume`), 201. 400·404·409·500은 resume과 같음 |
| GET | `/api/history?project_id=&path=` | `[{ session_id, project_id, cwd, branch, title, first_prompt, last_at, resumable, agent }]`. 404 |
| POST | `/api/history/:session_id/resume` | `{ cwd }` → 201 + 세션. 보드에 같은 id의 세션이 있으면 그 이름을 이어 받는다. 오류는 resume과 같음 |

**팀**(4.9). 없는 팀·세션은 404 `not_found`.

| | 경로 | 요청 → 응답 |
|---|---|---|
| GET | `/api/projects/:id/teams` | 200 `[Team]`. 404 |
| POST | `/api/projects/:id/teams` | `{ name, agent? }` → 201 Team. Codex 팀 생성 및 새 팀원 실행은 준비 미완료 시 409 `codex_<state>`. 400 `invalid_name`, 409 `duplicate_name`·`too_many` |
| PATCH | `/api/teams/:id` | `{ name }` → 200 Team. `invalid_name`·`duplicate_name` |
| DELETE | `/api/teams/:id` | 204. 팀에서 띄운 팀원(`profiles.spawned`)은 중지하고 보드에서 지운다(worktree·대화 기록은 그대로). 끌어다 넣은 세션은 팀에서만 빠진다 |
| PUT | `/api/teams/:id/members/:session` | 기존 owned 세션(id 또는 tag) 넣기 → 200 `Session`. 409 `in_other_team`, 400 `not_owned`(observed)·`ended`·`not_in_team`(다른 프로젝트) |
| PATCH | `/api/teams/:id/members/:session` | `{ face }` 또는 `{ duty: 문자열 }`(빈 문자열로 해제, 최대 500자, 다음 지시에 변경 안내) → 200 Team |
| DELETE | `/api/teams/:id/members/:session` | 빼기 → 204 |
| GET | `/api/teams/:id/messages` | 200 `[TeamMessage]`(최근 300개) |
| GET | `/api/teams/:id/queue` | 대기 중인 수신 건별 `[{ id, session, text, held }]` |
| DELETE | `/api/teams/:id/queue/:message/:session` | 해당 수신자의 큐에서만 취소 → 204, 기록은 `cancelled`. 이미 꺼냈으면 404 |
| POST | `/api/teams/:id/messages` | 앱(사용자): `{ to: "all"\|[id]\|[], text }`(`[]` = 채널에만, 사용자만) → 201 `TeamMessage`. 400 `invalid_text`·`not_in_team`(대상이 팀 밖), 409 `team_paused` |
| POST | `/api/team/send` | 세션 CLI: `{ to, text }` + `X-Pitwall-Session-Tag` → 201 `TeamMessage`. 위와 같고 tag 없음·팀원 아님 403 `not_in_team` |
| POST | `/api/teams/:id/resume` | 멈춤 풀기(앱만) → 204 |

**메모리·git·파일·worktree**

| | 경로 | 요청 → 응답 |
|---|---|---|
| GET | `/api/projects/:id/memory` | `{ files: [{ path, content, hash }], skipped: [{ path, reason }] }`. `hash` = SHA-256 16진 |
| PUT | `/api/projects/:id/memory` | `{ path, content, base_hash }` → 200 `{ path, hash }`. 해시 다름 409 `{ error, current_hash }`, `base_hash: null`은 새 파일(있으면 409). 경로·텍스트 400, 404. 쓰기는 검사한 그 파일 핸들 하나로만 하고, 그 사이 링크로 바뀌면400. |
| GET | `/api/projects/:id/git` | `{ branch, default_base, last_fetch, worktrees: [{ path, head, branch, detached, bare }], changed_files, recent_commits: [{ hash, short_hash, author, date, subject }] }`. `last_fetch` = 프로젝트 `.git`(worktree면 공통 폴더)의 `FETCH_HEAD` 수정 시각(RFC 3339), 없으면 `null`. git을 띄우지 않고 fetch도 하지 않는다. git 아님 422 `not_git`. 2초 캐시(오류 포함, 같은 저장소는 한 번만 읽음), 세션 만들기·worktree 정리 때 비움 |
| GET | `/api/projects/:id/files?root=` | `{ root, files, truncated }`. `git ls-files -z --cached --others --exclude-standard`(git 아니면 폴더를 훑음), 최대 20,000 |
| GET | `/api/projects/:id/files/content?root=&path=` | `{ path, content }` 또는 `{ path, skipped: "binary"\|"too_large" }`. 위반 400, 없음 404 |
| POST | `/api/projects/:id/worktrees/restore` | `{ branch }` → 201 `{ path, branch }`: 보관된 브랜치를 `<project>-<branch 마지막 조각>`에 `git worktree add -- <dir> <branch>`로 되살린다(`-b` 없음). 브랜치 없음·`-`로 시작 400, 이미 worktree가 있음·폴더 있음 409, 404, git 422 |
| POST | `/api/projects/:id/worktrees/remove` | `{ path, ignored_ok?, links_ok? }` → `{ branch, branch_deleted }`. 끝나지 않은 세션·커밋 안 된 변경 409. 안에 링크·정션이 있고 `links_ok`가 아니면 409 `{ error, links: [worktree 기준 경로, 최대 5개] }`: 앱이 한 번 더 묻고 `links_ok: true`로 다시 보내면 링크 자체만 지우고(따라가지 않는다) 다시 훑어 없을 때만 지운다. 다 훑지 못하면 409. 잠긴 worktree(`git worktree lock`)는 409 `{ error: "locked" }`(풀거나 강제로 지우지 않는다). git이 무시하는 파일(빌드 결과·캐시 제외)이 있고 `ignored_ok`가 아니면 409 `{ error, ignored: [경로, 최대 5개] }`: 앱이 한 번 더 묻고 `ignored_ok: true`로 다시 보낸다. 메인·bare·detached 400, 404, git 422 |
| GET | `/api/projects/:id/worktrees/cleanable` | `{ paths, blocked: [{ path, reason }], archived: [{ branch, date }] }`. `archived` = 보관됨: 어느 worktree에도 없고 기준에 합쳐지지 않은 로컬 브랜치(기준 브랜치 제외), 최근 커밋 순 20개(`date` = 커밋 시각 RFC 3339). 저장하지 않고 읽을 때마다 git에서 본다. `blocked` = 메인 폴더·bare 말고 정리 못 하는 worktree와 첫 이유(`session`\|`locked`\|`base`\|`detached`\|`not_merged`\|`missing`\|`no_commits`\|`changes`\|`link`\|`ignored`, 이 순서로 보고 비싼 검사는 앞을 통과한 것만). 404, git 아님 422. 살아 있는 세션이 같으면 10초 캐시(git 요약과 함께 비움) |

- 경로 검사(`check_rel_path`, 메모리·파일 공용): 상대 경로 `/`. 메모리는 `CLAUDE.md`, `CLAUDE.local.md`, `.claude/` 아래(`.claude/worktrees/` 제외)만. 거부: 절대·드라이브 접두사, `.`/`..`, `\`, `:`, NUL, `.`·공백으로 끝남, 장치 이름. 링크를 풀어 다시 검사. 텍스트만(UTF-8, NUL 없음, 1 MiB 이하).
- 파일 API `root`는 그 프로젝트 `git worktree list`(bare 제외) 경로나 그 안. `.git` 조각·`check-ignore` 대상·root 밖 400.
- `POST /api/sessions`의 `resume: true`: id 없이 `claude --resume`, `new_worktree`나 `prompt`면 400. 복원 API는 WebSocket 이벤트를 보내지 않는다.

**서버·hook·유지보수**

| | 경로 | 요청 → 응답 |
|---|---|---|
| GET | `/api/health` | `{ pid, version }` |
| GET | `/api/status` | `{ pid, uptime_secs, sessions_live, sessions_ended, ptys_live, ptys_exited, ring_bytes }` |
| GET | `/api/diag/counters` | 서버 시작 이후 Codex hook·PTY 입력 처리 누적 건수와 시간(숫자만). 카운터 초기화나 서버 교체 시 차이를 버린다. |
| GET·PUT | `/api/diag/launch-timing` | `{ on }`. 세션 시작 시간 로그 켜기(기본 꺼짐, 메모리만) |
| POST | `/hooks/:event` | `pitwall hook` 전용(4.4) |
| POST | `/statusline` | `{ session_id, used_percentage }` → 204 |
| GET | `/api/codex/readiness` | 팀 시작 전 점검. `{state}`는 ready, missing, temp_home, login, unknown, hooks, trust 중 하나. 서버가 세션과 같은 CLI로 `login status`의 종료 코드만 보고 출력을 버린다. 샌드박스 설정과 폴더 신뢰는 Codex에서 직접 완료한다. |
| GET | `/api/hooks/status` | `{ state: "installed"\|"missing"\|"outdated", settings_path }`. `?agent=codex`(네 API 모두): Codex 홈이 없으면 `{ state: "unavailable" }`(나머지 409), 상태에 `needs_trust` |
| GET | `/api/hooks/preview` | `{ settings_path, changes: [{ event, command, action: "add"\|"update" }], diff, backup }` |
| POST | `/api/hooks/install` | `{ state, settings_path, changed, backup_path }`(백업 없으면 null) |
| POST | `/api/hooks/uninstall` | install과 같은 모양 |
| GET | `/api/maintenance/disk?days=1&history_days=7&refresh=1` | `{ days, history_days, items: [{ id, root, total_bytes, total_files, removable_bytes, removable_files, protected_files, approximate, by_days: [{ days, removable_bytes, removable_files, protected_files }] }] }`. `days`는 1/3/5(기본 1), `history_days`는 1/3/5/7(기본 7, 체크포인트·대화 기록 줄에만 쓰고 그 줄의 `by_days`는 1/3/5/7), 아니면 400. 작업 중 409 |
| POST | `/api/maintenance/disk/clean` | `{ ids, days, history_days? }` → `{ removed_files, removed_bytes, skipped_in_use, skipped_protected }`. 대상은 서버가 다시 고른다 |

**연결된 계정·Jira** (외부 접속 규칙은 7.3)

| | 경로 | 요청 → 응답 |
|---|---|---|
| GET | `/api/accounts` | `{ github: null\|{ state: "not_installed"\|"logged_out"\|"hosts", hosts: [{host, login, ok}] }, accounts: [{ id, provider, kind?, base_url, email?, label?, allow_insecure, login?, verified_at?, status?, checked_at? }] }`. 캐시만, 토큰 없음 |
| POST | `/api/accounts/github/check` | `gh auth status --json hosts --active`(5초) |
| POST | `/api/accounts` | `{ provider: "jira", kind: "cloud"\|"server", base_url, email?, token, label?, allow_insecure? }` → 201. 확인 실패 422 `{ error }`(저장 안 함), 주소 400 `invalid_url`\|`http_insecure` |
| POST | `/api/accounts/:id/check` | `?if_stale=1`이면 10분 안 결과 그대로 |
| PUT | `/api/accounts/:id/token` | `{ token }`. 다른 사용자 422 `login_mismatch` |
| DELETE | `/api/accounts/:id` | 204 |
| GET | `/api/jira/notices` | 이번 실행 최근 50개(`read: bool`), `unread`, 사이트별 `{ site_id, state: "ok"\|"failing"\|"waiting", error?, next_check_at? }` |
| POST | `/api/jira/notices/read` | `{ keys? }`(없으면 `seq`까지 모두) → 204 |
| POST | `/api/jira/notices/hide` | `{ keys }` 이번 실행 동안 → 204 |
| GET/PUT | `/api/jira/notify-settings` | `{ enabled, interval_minutes: 1\|5\|15 }`, 그 밖 400 |
| GET | `/api/jira/sites` | 사이트와 내 id·이름 |
| GET | `/api/jira/:site/fields` · `/filters` · `/counts` · `/mentions` | 값 목록 · 즐겨찾기 필터 · 내 이슈 수 · 나를 멘션 |
| POST | `/api/jira/:site/search` | `{ jql, page_token?, max? }` → `{ issues, next_page_token?, total? }`. 50개씩, JQL 4000자 |
| GET | `/api/jira/:site/issues/:key` · `/transitions` | 상세(설명·댓글 20) · 전환 목록 |
| POST | `/api/jira/:site/issues/:key/transitions` · `/comments` | **쓰기**: `{ id }` → 204 / 422 `needs_screen`; `{ parts }` → 201 / 504 `unknown_result` |
| GET | `/api/jira/:site/users?issue=&q=` | 멘션 후보 ≤10 |
| GET | `/api/jira/:site/boards` · `/flagged-field` | 보드 ≤50 · "Flagged" 필드 id |
| POST | `/api/jira/:site/team` | `{ board_id, stalled_statuses? }` → 팀 현황(`scope.jql`, 범주별 개수, 멈춤, 기한 지남, 담당자 없음, 오래 안 움직임, 팀원별, 먼저 볼 이슈 20). 500 초과 422 `too_many`, 404 `no_active_sprint` |
| GET | `/api/jira/:site/issues/:key/assignable?q=` | 담당자 후보 ≤10 |
| PUT | `/api/jira/:site/issues/:key/assignee` | **쓰기**: `{ id }` → 204 / 504 `unknown_result`. "없음" 되돌리기 없음 |

### 6.2 WebSocket `/ws`
서버 → 클라이언트:
- `board.snapshot_begin` → 세션마다 `session.upserted` → 팀마다 `team.upserted` → `board.snapshot_end`: 연결 직후와 `Lagged` 때. 사이에 다른 이벤트는 끼지 않고, 클라이언트는 끝에서 목록을 통째로 바꾼다.
- `session.upserted` (세션 전체. 선택 필드 `exit_code`는 프로세스 종료 코드 0~4294967295, 종료 확인 실패는 -1. `conversation_ended`는 Codex 대화 종료 직후에만 true. 둘 다 서버 메모리에서만 유지), `session.removed` `{ session_id }`
- `request.created` `{ session_id, request_id, tool_name, summary }` (보드에서 답할 수 있는 것만)
- `request.resolved` `{ session_id, request_id, resolution }`: `allow`, `deny`, `cleared`, `timed_out`
- `memory.changed` `{ project_id, path }`. `path`가 비었으면 어떤 파일인지 모른다(감시 대기열이 넘침): 목록을 다시 읽는다.
- `jira.notice` `{ notice: { site_id, kind: "assigned"|"mentioned", issue_key, summary, actor, excerpt?, url, key, at?, status? } }`. `status` = `{ name, category }`, `excerpt`는 댓글 앞 80자(로그 금지)
- `jira.unread` `{ count }`
- `team.upserted`(팀 전체), `team.removed` `{ team_id }`, `team.message`(메시지 전체, 새 것 또는 전달 상태 변경), `team.paused` `{ team_id }`.
- `pty.output` `{ session_id, data(base64), reset?, sizes? }`. `sizes`는 attach·`reset` 때만. `reset: true`면 화면과 보관 출력을 지우고 `data`부터 그린다.
- `pty.input_failed` `{ session_id }`: 그 연결이 보낸 `pty.input`을 버렸다(입력이 닫힘·프로세스 끝남·큐가 참). `session_id`는 보낸 값 그대로. 실패한 입력마다 온다.
- 출력 모아 보내기: 서버는 연결·터미널마다 못 보낸 출력을 모아, 그 연결의 보내기 큐(8개)에 자리가 날 때 메시지 하나로 보낸다. 이어지는 출력은 터미널마다 5ms에 한 번, 16KB를 넘으면 바로. 쉬다 온 첫 출력은 바로 보낸다. 못 보낸 출력이 256KB를 넘으면 버리고, 자리가 날 때 화면을 한 번 만들어 `reset`으로 보낸다(터미널마다 0.5초에 한 번까지).

클라이언트 → 서버: `pty.input` `{ session_id, data }`, `pty.resize` `{ session_id, cols, rows }`(1000×500까지로 자름. 같은 PTY를 여러 연결이 보고 있으면 첫 크기를 적용한 뒤 마지막 입력 연결의 크기를 우선한다. 다른 연결의 크기는 기억했다가 그 연결의 입력 직전에 적용한다. 우선 연결이 떨어지면 다음 크기 요청을 받는다), `pty.attach` `{ session_id }`, `pty.detach` `{ session_id }`(그 연결 출력 멈춤). 메시지 최대 8 MiB, 넘으면 연결을 닫는다. 서버는 15초마다 Ping을 보내고, Ping 뒤 30초 동안 아무것도(Pong 포함) 안 오거나(절전 등으로 틱이 크게 벌어지면 다시 잰다) 보내기 하나가 10초를 넘으면 연결을 닫는다.

세션 객체(`Session`): `id`, `project_id`(null = 미분류), `workspace`, `branch`, `origin`(observed | owned `{ tag }`), `status`, `current_activity`, `last_prompt`, `pending`(Permission `{ request_id?, tool_name, summary }` | Input `{ message }`), `name`, `group`, `team`(팀 id|null), `context_percent`, `agent`("claude"\|"codex"), `started_at`, `updated_at`. 모르는 필드·상태값에 크래시하지 않는다.

---

## 7. 보안

1. `127.0.0.1`에만 바인딩한다. `0.0.0.0` 옵션은 없다. 설정 포트(`--port`·`config.toml`, 기본 7311) bind가 `AddrInUse`·`PermissionDenied`(10013)면 `127.0.0.1:0`으로 **한 번만** 다시 하고 실제 포트를 로그와 `runtime.json`에 쓴다.
2. 시작 때 256비트 랜덤 토큰. 클라이언트는 `runtime.json`에서 읽어 `Authorization: Bearer <token>`. 쿠키 없음. 토큰은 로그·콘솔에 내지 않는다. WebSocket은 `Sec-WebSocket-Protocol: pitwall, <token>`도 받는다(서버는 `pitwall` 선택). URL 쿼리로는 받지 않는다.
3. `Origin`이 있으면 `http://127.0.0.1:<port>`만, `Host`는 `127.0.0.1:<port>`만. `Origin`이 없으면 허용하되 토큰은 반드시 검사. API·hook·`/ws` 밖은 404.
4. 메모리 API는 등록된 프로젝트의 `CLAUDE.md`, `CLAUDE.local.md`, `.claude/**` 텍스트만. 파일 API는 읽기만, worktree 안·`.git` 밖·무시되지 않은 텍스트만. 경로·링크 탈출을 막는다. 파일 경로·내용은 로그에 남기지 않는다.
5. 서버·앱 로그에 프롬프트 내용과 도구 입력을 기본으로 남기지 않는다. 패닉과 처리하지 못한 예외는 메시지 원문 대신 소스 위치나 오류 종류를 기록한다.
6. 텔레메트리 없음.
7. 앱의 외부 접속은 업데이트뿐: 확인 `GET https://api.github.com/repos/lima1016/pitwall/releases/latest`(시작 5초 뒤·6시간마다, `update_check` 끄면 [지금 확인] 전에는 접속 없음)와, [업데이트]를 눌렀을 때 `pitwall-windows-x64.zip`(macOS는 `pitwall-macos-arm64.zip`)·`.zip.sha256`·`.zip.sig` 내려받기. 세 `browser_download_url`은 `…/lima1016/pitwall/releases/download/<tag>/`만. 토큰·사용자 정보를 보내지 않는다. 앱이 sha256과 zip 전체의 ed25519 서명을 확인한다(M6.8).
8. 연결된 계정의 외부 접속은 **서버**가 등록된 주소로만 한다(7.3). 앱은 `127.0.0.1`(과 7항)에만 접속한다.
9. 권한 요청에 사용자 응답 없이 `allow`를 보내는 경로는 어디에도(앱·CLI·알림·펫) 만들지 않는다. 일괄 허용은 승인함 목록에서 두 번 눌러야 하고, 처음 누를 때 목록에 보이던 요청만 보낸다(단축키 없음).
10. 앱 진단은 수치와 정해진 사건 종류를 메모리에 모은다. 기본 빌드는 사용자가 진단을 시작한 동안만 익명 순번별 상태·경과 시간·종료 코드를 메모리에 기록한다. 실패 시 전후 구간을 자동 표시하고 요약을 닫으면 기록을 보관하지 않는다. 진단 파일 쓰기·복사·터미널 원문·시작 시간 로그 스위치는 기본 빌드에서 제공하지 않는다. 아래 내보내기와 원문 예외는 별도 개발 빌드(`PITWALL_DIAG_FILES=true` 컴파일 옵션)에만 적용한다. 사용자가 내보내기를 누르면 `<PITWALL_HOME>/diag/report-*.zip`에 로컬 보고서를 쓴다. 앱 버전·화면 환경 수치·경과 시간·성능(창 활성 여부별 멈춤·세션 시작 단계별 시간 포함)·익명 순번별 프로세스 트리 집계·오류 분류만 허용한다. 경로·사용자명·프로젝트·실제 세션 id·PID·토큰·입출력 내용·예외 원문·터미널 기록은 포함하지 않는다. 자동 전송하지 않는다. 예외: 개발자 칸 [터미널 출력]을 켜고 기록하면 포커스된 터미널의 출력·화면·크기·키 이름(글자 내용 없음)을 `<PITWALL_HOME>/diag/terminal.jsonl` 하나에 덮어쓴다(마지막 표시와 줄바꿈을 포함한 UTF-8 기준 2MiB에서 멈춤). 보내지 않는다.
11. Claude Code 팀원 두 명령(`team send`·`team members`) 미리 허용은 실행 인자(4.5)일 뿐 권한 요청에 `allow`를 보내지 않는다. 팀 메시지·답은 프롬프트로 취급해 본문을 로그·디스크에 남기지 않고(글자 수만), `needs_permission`·`needs_input` 세션에는 넣지 않는다(사용자 메시지도 같음).

### 7.1 Flutter 데스크톱 클라이언트 인증 (M5)
- 토큰: `<PITWALL_HOME>/runtime.json`(값이 있을 때), 아니면 `%USERPROFILE%\.pitwall\runtime.json`. 없거나 깨졌거나 `port`/`token`이 없으면 "서버가 실행 중이 아닙니다".
- 토큰은 메모리에만. 디스크·설정·클립보드에 쓰지 않고 로그·오류·화면·`toString`에 내지 않는다. 재연결마다 다시 읽는다.
- 주소는 `http://127.0.0.1:<port>`, `ws://127.0.0.1:<port>/ws`. 소켓 연결 때도 해당 주소와 포트만 허용한다. `localhost` 안 씀. `Host`를 덮어쓰지 않고 `Origin`을 붙이지 않는다. 로컬 REST는 리디렉션을 거부하며 본문까지 같은 시간 제한을 적용한다. 응답 상한은 성공 32MiB, 오류 1MiB다.
- REST·`/ws` 모두 `Authorization: Bearer`. `Sec-WebSocket-Protocol`에 토큰을 싣지 않는다. 가짜 `HttpServer` 테스트로 고정한다.
- 401·403이면 `runtime.json`을 다시 읽어 재시도. 응답 본문은 보이지 않는다.

### 7.2 앱이 서버를 띄우고 끌 때
- **살아 있음**: `GET /api/health`(그 토큰, 1.5초) 200이고 `pid`가 `runtime.json`과 같을 때만. 앱은 파일을 지우지 않는다.
- **실행 파일**: 앱 exe 폴더의 `pitwall.exe` → `app_settings.json`의 `server_exe` → `PATH`의 `pitwall.exe`. 절대 경로, 이름 정확히 `pitwall.exe`, 일반 파일. `PATH` 상대 항목은 건너뛴다. macOS는 이름 `pitwall`, 앱 옆 = `pitwall.app/Contents/MacOS/`.
- **실행**: `"<pitwall.exe>" serve --no-open`, detached(`DETACHED_PROCESS`), `runInShell: false`, 작업 폴더 exe 폴더, 환경 상속. 200ms마다 확인, 최대 15초. 연결 뒤 앱이 띄운 서버가 죽으면(재연결 3번 연속 실패) 1·2·5초 뒤 다시 띄우고, 5분 안에 3번을 넘으면 멈춘다("서버가 실행 중이 아닙니다"). 앱이 띄우지 않은 서버는 다시 띄우지 않는다. 다시 붙으면 끊긴 세션은 [기록] 탭 맨 위에 나온다.
- **끄기**: 이번 실행에서 자기가 띄운 서버만. health `pid`가 띄운 pid이고 런너 `processImageName {pid}`가 `pitwall.exe`일 때만 `Process.killPid`. 어긋나면 아무것도 죽이지 않는다.
- **세션 보호**: 살아 있는 owned 세션이 있거나 0개임을 확인할 수 없으면 사용자 확인 없이 끄지 않는다. 대기 중인 권한 요청은 결정 없이 터미널로 넘어간다.
- **자식 프로세스 창**: 서버·CLI는 자식 프로세스를 `pitwall_core::process::command`로만 만든다(Windows `CREATE_NO_WINDOW`). 앱은 콘솔 프로그램을 실행하지 않는다.

### 7.3 연결된 계정의 외부 접속 (M6.5, #37)
- **누가**: 서버(`pitwall-core::accounts`)만. GitHub은 `gh` CLI가 접속하고 pitwall은 GitHub 토큰을 갖지 않는다. Jira는 ureq.
- **어디로**: 등록된 `base_url`의 호스트·포트뿐. 리디렉트를 따르지 않는다(`redirect`). `base_url`은 경로 허용, 끝 `/` 제거, 쿼리·프래그먼트 거절.
- **http**: 기본 거절(`http_insecure`). "암호화 안 된 연결 허용(사내망 전용)"을 체크했을 때만 저장하고 경고를 보인다.
- **TLS·프록시**: native-tls(SChannel, 시스템 인증서). `HTTPS_PROXY`/`HTTP_PROXY`/`NO_PROXY`. Windows 시스템 프록시는 읽지 않는다.
- **제한**: 연결 5초, 전체 10초, 응답 256 KiB, 동시 확인 4개, 같은 계정 확인은 합친다. Jira에 요청을 잇는 작업은 전체 마감이 있다(작업 공간 12초, 알림 확인 사이트마다 30초). 넘으면 남은 요청을 보내지 않고 `unreachable`, 멘션 목록·알림 댓글은 읽은 데까지. 토큰을 바꾸면 그 전 결과는 버린다. 앱은 45초까지 기다린다.
- **토큰**: 요청 본문으로 한 번 받아 확인 → 자격 증명 관리자에 먼저 쓰고 성공하면 `accounts.json`에 넣는다. 목록을 읽지 못하면 조회와 변경을 중단하고, 추가·삭제를 저장하지 못하면 기존 자격 증명을 복구하고 500 응답을 보낸다. 확인할 때마다 읽어 요청 하나에만 쓴다. 로그·tracing·응답·오류에 넣지 않는다(`Secret`의 `Debug`는 `***`). 바꾸는 중 해제됐으면 방금 쓴 토큰을 지운다. 같은 계정은 `login`으로 판단. Windows·macOS가 아니면 `unsupported_os`.
- **확인 시점**: 계정 화면을 열 때(10분보다 오래된 것만), [다시 확인]·[추가]·[토큰 바꾸기]만. 시작·타이머·백그라운드 없음.

| provider | 요청 | 인증 | `login` / 표시 이름 |
|---|---|---|---|
| Jira Cloud | `GET <base>/rest/api/3/myself` | Basic `email:API 토큰` | `accountId` / `displayName` |
| Jira Server/DC | `GET <base>/rest/api/2/myself` | `Bearer <PAT>` (8.14+) | `name` / `displayName` |
| GitHub | `gh auth status --json hosts --active` (`--show-token` 절대 없음) | `gh` 로그인 | 호스트별 `login` |

- **오류 코드**: `unauthorized`(401/403), `unreachable`, `tls`, `not_found`(404), `redirect`, `http_insecure`, `unsupported_os`, `login_mismatch`, `other`. Jira는 `bad_request`(400), `jql`(400, `message` 200자), `needs_screen`(422), `unknown_result`(504), `too_many`(422), `no_active_sprint`(404). 없는 `:site` 404 `not_found`, Jira 401·403은 401, 그 밖 Jira·연결 오류 502.
- **주기 확인 예외** (Jira 알림, 유일한 주기 접속): Jira 계정 ≥1, 알림 켬, `/ws` 클라이언트 ≥1일 때만. 간격 1·5·15분(기본 5).
  - 기준 시각만 기록하거나 건너뛰는 주기에는 자격 증명 저장소를 읽지 않는다. 조회 직전에 해당 사이트의 토큰만 읽는다.
  - 사이트마다 할당 검색 1번(≤20, `expand=changelog`), 멘션 후보 검색 1번(≤20), 후보가 있으면 이슈마다 댓글 1번(≤10).
  - 시간 조건은 `-<분>m`(지난 확인 이후 + 1분 겹침). 429면 그 사이트는 두 주기 건너뛴다. 재시도 루프 없음.
  - Cloud `/rest/api/2/search/jql`, Server `/rest/api/2/search`, 댓글 `/rest/api/2/issue/{key}/comment?orderBy=-created`. 멘션 표기 `[~accountid:<id>]`(Server `[~<name>]`).
- **PR·CI 칩 (M6.5-3)**: 읽기만, 크게 보기에서 열 때·↻ 때만 `gh` 한 번.
- **Jira 작업 공간 (M6.5-J2, J3)**: 사용자가 고르거나 누를 때만, 타이머 없음.
  - 값 목록·즐겨찾기 필터·보드는 사이트별 30분 메모리 캐시.
  - 쓰기는 상태 전환(`POST /issue/{key}/transitions`), 댓글(`POST /issue/{key}/comment`), 담당자 바꾸기뿐. 누를 때 한 번, 서버·앱 모두 재시도 없음(시간 초과 `unknown_result`). 본문 64 KiB 상한.
  - 멘션 조각은 서버가 `[~accountid:<id>]`/`[~<name>]`로 만든다. id는 `[A-Za-z0-9:._@-]{1,128}`만.
  - 댓글 본문·JQL은 로그에 남기지 않는다.
  - 검색: Cloud `/rest/api/2/search/jql`(nextPageToken, 전체 개수 없음), Server `/rest/api/2/search`(startAt, total). 멘션 후보 `/rest/api/2/user/viewissue/search`(Cloud `query`, Server `username`).

---

## 8. 화면 (UI)
- 앱 단축키는 Claude Code 기본 키와 겹치지 않는 것만: 크게 보기 활성 칸 탭 Ctrl+1~8(n번째)·Ctrl+9(마지막, macOS는 두 동작 모두 Cmd도 지원), 포커스를 받은 권한 팝업에서 1(허용)·2(거부)·Esc(뒤로 미루기), Jira 데이터 목록 ↑/↓(메뉴를 고르면 목록이 키를 받고, 멈춘 뒤 상세를 받는다). 나머지 키는 터미널로, 세션 목록은 클릭.
- UI 문구는 짧게: 설명 없이, 기다리거나 실패할 때만 한 줄.
- 권한은 사용자가 [허용]을 눌렀을 때만 보낸다. 자동 포커스·자동 허용 없음. 알림·펫·인박스에는 응답 버튼이 없다.
- 지우기·중지는 확인을 거친다.
- 알림은 `needs_permission`/`needs_input`·완료로 **바뀔 때** 한 번. 문구에 프롬프트·도구 입력·권한 요약 없음.
- 세션 이름은 탭·사이드바·카드·알림 모두 하나: 붙인 이름 → 브랜치 → 폴더 이름(id 안 붙임). 이름을 바꾸면 모두 바뀐다.
- 상태는 색과 라벨을 같이 쓴다. 문구는 한국어·영어(`app/lib/i18n/`), CLI는 영어만.
- 상단 바 없음: 사이드바 맨 위에 로고·접기·세션 수(수에만 색, 대기는 주황 밑줄), 설정은 맨 아래 줄 펫 버튼 오른쪽, 접으면 좁은 띠. 창 버튼은 가운데 위 줄. 크게 보기는 탭 줄이 그 줄을 겸하고(나누면 오른쪽 위 칸, 창 버튼은 오른쪽 패널 위 또는 탭 줄 끝), 터미널은 꽉, 키 안내는 아래 줄 아이콘 툴팁.
- 화면 세부는 `app/` 코드와 테스트를 본다.

---

## 9. 마일스톤

끝난 것:
- **M0** 저장소 골격: Cargo workspace와 Windows·Linux CI(fmt, clippy, test).
- **M1** hook 수신 + 읽기 전용 보드: `init`, `hook`, 토큰·Origin 검사, 상태 머신, `session.*`.
- **M2** owned 세션(PTY): spawn, 화면 보관, `pty.*`, 다시 연결해도 화면 복원.
- **M3** 승인과 알림: `PermissionRequest` 대기, 50초 뒤 터미널로.
- **M4** 메모리와 git 패널: 편집(409 충돌 검사), `notify` 감시, git 요약.
- **M5** Flutter 데스크톱 앱: 공통 완료 기준 `flutter analyze` 경고 0, `flutter test`, `flutter build windows --release`. `web/`은 2026-12-02에 지웠다.
- **M5.1** 앱 뼈대·서버 연결·읽기 전용 보드: 재연결 백오프 0.5초부터 두 배, 최대 10초, 15초 ping.
- **M5.2** 터미널·크게 보기·권한 승인/거부: `PtyHub`(tag당 attach 한 번), 자동 허용 경로 없음(테스트).
- **M5.3** 사이드바: 프로젝트 추가·해제, 새 세션 창.
- **M5.4** 대시보드: `CustomPainter` 차트.
- **M5.5** 분할 화면·메모리/Git 패널·exe 패키징.
- **M5.1+** 서버 자동 실행·종료(7.2), 알림, 펫.
- **M6** 에이전트 작업 흐름: 화면 읽기 판정·다른 에이전트·모바일·원격 서버는 하지 않는다.
- **M6.0** UI 개편: 설정 창, 인박스, 글꼴 Pretendard(KS X 1001 한글로 줄인 `Pitwall Sans`)·JetBrains Mono.
- **M6.1** 작업 = worktree: 기본 위치 새 worktree, 정리(`git::remove_worktree`, force 없음, HEAD·기본 기준·`origin/develop`에 합쳐진 브랜치만 지움, 안에 링크·정션이 있으면 확인을 받아 링크만 먼저 지우고, 다 훑지 못하면 막음. 둘 다 정리 가능 목록에서 뺌, 목록은 항목 2만 개까지만 훑음, 만든 뒤 커밋 없는 브랜치(reflog 한 줄)는 목록에서 뺌).
- **M6.2** diff 리뷰 루프: 하지 않는다.
- **M6.3** 세션 복원: [이어서 하기] = 같은 위치에서 `claude --resume <id>`, 크게 보기 [기록] 탭 맨 위 [끊김] 줄(같은 id 기록과 한 줄). 대상: `stopped`·`ended`가 아닌 기록과 이번 실행의 `failed` owned 중 `prompted`, 안전한 id(1~128자 `[A-Za-z0-9_-]`), 살아 있지 않음, 등록된 프로젝트. `.jsonl`은 있는지만 본다(못 읽으면 빼지 않음).
- **M6.3-2** 세션 기록(예외 3·4): [기록] 탭(Codex 대화 포함, 줄마다 에이전트 로고). 최근 300개 `.jsonl`의 `cwd`·브랜치·제목·첫 프롬프트(앞 1 MiB·뒤 64 KiB), 등록된 프로젝트 안만. [이어서]는 그 `cwd`에서. 친 글이 없으면 슬래시 명령.
- **M6.4** pitwall CLI(4.7).
- **M6.5** 외부 작업 도구 연동(선택). 연결하지 않으면 외부 요청 0번.
- **M6.5-1** 연결된 계정: `gh`(Enterprise 포함), Jira(Cloud/Server·DC, Server는 PAT만) 토큰은 자격 증명 관리자(7.3). `accounts.json`에 남은 옛 `gitlab` 항목은 서버가 켤 때 토큰과 함께 지운다.
- **M6.5-J1** Jira 알림: 새 할당·댓글 멘션(내 행동·설명 멘션 제외, 처음 연결 때 예전 일 제외, 2개 이상은 하나로 묶음).
- **M6.5-J2** Jira 작업 공간: 검색·JQL·상세·상태 바꾸기·댓글(@멘션), 50개씩, 화면이 열려 있을 때만.
- **M6.5-3** PR·CI 칩: 크게 보기 정보 줄에 읽기 전용 `#번호`·CI, `origin`이 github.com이고 `gh`가 있을 때만, 열 때·↻ 때 `gh pr list` 한 번(세션마다 1분). PR 만들기·푸시·CI 로그·GitLab은 하지 않는다.
- **M6.5-J3** Jira 쉽게 쓰기: 내 할 일·빠른 보기·`issue-<KEY>-…` 세션 연결·팀 현황(최대 500개, 5페이지)·담당자 바꾸기.
- **M6.6** 앱 안 업데이트와 이미지 붙여넣기: `Alt+V` → `\x1bv`, 파일 끌어다 놓기, 경로 Ctrl+클릭(고르기만). 버전 세 곳(`appVersion`, `app/pubspec.yaml`, `Cargo.toml`) 같음(테스트). 새 기능: `release_notes.json` 최근 5개(맨 위=앱 버전, 테스트) → 첫 실행 카드 한 번(`whats_new_seen`)·업데이트 칸·릴리스 본문.
- **M6.7** 오래 켜 두기: 끝난 PTY 16개, 안 보이는 터미널 5초 뒤 `pty.detach`, 로그 회전.
- **M6.8** 회사 PC에서도 끝나는 업데이트: PowerShell 없음. 작업 폴더는 새로 만든 뒤 `.pitwall-update`로 표시하고 다른 파일이 섞이면 지우지 않는다. 적용 전에는 서명된 다운로드 원본과 서명·버전을 보관하며 다음 시작에 서명과 버전을 재확인해 다시 준비한다. 직접 고른 zip은 다시 고르며 적용 전 종료는 실패로 알리지 않는다. 준비(zip 300MB 상한, 서명 확인, `..`·절대 경로 거부, 푼 `pitwall_app.exe` 버전 리소스 = 태그 > 지금 버전)와 적용(`apply.exe update-apply`) 분리. 적용은 먼저 설치 폴더 아래의 pitwall 실행 파일(`pitwall.exe`·`pitwall_app.exe`·`pitwall-hook.exe`)이 끝나기를 10초 기다리고, 남은 것은 그것만 끈 뒤(이름·pid를 기록) 3초 더 기다린다. 적용은 설치 폴더 자체를 옮기지 않고 pitwall 것(M6.10 설치 목록)과 `new` 맨 위 이름만 하나씩 옮긴다: 옛 것을 `.update\old`로, 새 것을 `.update\new`에서(적용하는 exe는 옛 버전이라 새 릴리스가 더한 이름을 모른다). 다른 파일은 그 자리에 두고, 넣을 이름에 pitwall 것이 아닌 파일이 있으면 바꾸지 않고 멈춘다(`conflict`). 끝나면 넣은 이름으로 설치 목록을 다시 쓴다. `pitwall_app.exe`는 처음에 빼고 마지막에 넣어, 그 파일이 있으면 설치가 한 버전으로 맞다. 어디까지 했는지는 작업 폴더 `moving`(첫 줄 `old`/`new`, 다음 줄부터 옮길 이름)에 바꿔치기로 적고(못 읽으면 `old`로 본다), 끊기면 다음 실행이 그 지점부터 마저 넣는다. 다음 실행: 설치본(exe 폴더에 `pitwall.exe`·`uninstall.ps1`, 경로에 `target` 조각 없음)의 `pitwall.exe`가 서버로 시작할 때 `moving`이 있으면 서버를 띄우지 않고 `.update\apply.exe update-apply --target <폴더> --resume`을 분리해 띄우고 끝난다(서버 exe 자신이 교체 대상이라 이름은 바뀌어도 지워지지 않는다). `--resume`은 `moving`이 없으면 아무것도 바꾸지 않고 앱만 띄우며, 끝나면 앱을 띄운다(앱이 서버를 띄운다). 실패하면 되돌린다. 기록에 경로·프롬프트·토큰 없음. install.ps1은 `.sha256`이 없으면 멈추고, 바꾸거나 지울 폴더는 비었거나, 릴리스 이름(M6.10)만 들었고 `pitwall.exe`나 `pitwall_app.exe`가 있거나 업데이트가 끊긴(`.update\moving`) 폴더여야 한다(끊긴 업데이트는 다시 설치로 고친다).
- **M6.9** 대시보드 개편: 디스크 정리와 pitwall 상태(토큰·비용 없음). 디스크 재기·정리는 요청할 때만, 한 번에 하나(409). 앱 자원은 진입·새로고침 때 한 번 측정한다. 실시간 측정은 기본 꺼짐이고 대시보드를 벗어나거나 창을 숨기면 중단한다. 실시간 측정은 디스크 API를 호출하지 않는다. 재기는 파일 목록 없이 수·크기만, 항목마다 20만 개·깊이 32에서 멈추고 `approximate`, 결과는 서버에 45초(`refresh=1`·정리 뒤 다시 잼, `refresh=1`도 2초 안이면 그대로, 동시 요청은 한 번 잰 결과를 나눠 씀).
  - 항목: `codex_cache` = `$CODEX_HOME/cache/{codex_apps_tools,codex_apps_server_info}` 바로 아래 이름이 소문자 16진수 40자리와 `.json`인 파일만(기본 미선택, 임시 파일 기간 적용, 하위 폴더·설치본·이미지 제외), `claude_cache` = `~/.claude/{paste-cache, shell-snapshots, debug, image-cache, todos, statsig, logs}` 안 파일, `claude_checkpoints` = `file-history/<session_id>/` 안 파일, `claude_transcripts` = `projects/<프로젝트>/<session_id>.jsonl`과 같은 이름 폴더 안 파일(이름이 UUID 모양일 때만), `codex_transcripts` = `$CODEX_HOME/sessions/YYYY/MM/DD/rollout-*-<session_id>.jsonl`(사용자 결정 2026-12-12, Codex는 스스로 지우지 않는다. 파일 하나가 한 세션. 지울 때는 `codex delete --force <id>`(같은 `CODEX_HOME`, 한 번 20초·정리 한 번 120초 제한, 시간이 지나면 그 아래 프로세스까지 끝냄)로 Codex 목록 DB까지 지우고, codex가 없거나 실패하면 파일만 지운다. pitwall은 색인 DB 등 다른 파일을 직접 건드리지 않음), `temp` = `%TEMP%` 아래, `pitwall_backups` = `settings.json.pitwall-backup-*` 최근 3개 제외. `~/.claude`는 `CLAUDE_CONFIG_DIR` 우선.
  - 공식 문서("Cleaned up automatically")가 Claude Code가 스스로 지운다고 적은 폴더만(예외: `codex_transcripts`와 `codex_cache`). 이름·크기·수정 시각(Windows는 만든 시각도)만 보고 내용은 읽지 않는다. `memory/`, `plans/`, `tasks/`, `uploads/`, `backups/`, `~/.claude/cache/`, `telemetry/`, `plugins/`, `settings.json`, `history.jsonl`, 로그인 정보는 건드리지 않는다.
  - 앱은 두 묶음(임시 파일 / 대화·되돌리기), 묶음 머리마다 기간. 기간 1(기본)/3/5일. 체크포인트·대화 기록(Codex 포함)은 `history_days` 1/3/5/7일(기본 7)이고 세션 묶음(`<id>.jsonl`·`projects/*/<id>/`·`file-history/<id>/`) 단위로, 가장 최근 파일이 그 기간 안이면 묶음 전체를 남기고 모두 지났을 때만 통째로 지운다. 보드의 끝나지 않은 세션, [이어서 하기]로 열 수 있는 기록(폴더가 있고 프로젝트가 등록됨), 이어서 띄웠는데 아직 묶이지 않은 세션의 원래 대화는 늘 남긴다. worktree를 지운 기록은 보통 후보다. `temp`는 수정·만든 시각이 모두 지나야 후보이고, 하위 폴더는 폴더 자신과 바로 아래 항목 중 하나라도 기간 안이면 통째로 남긴다(막 푼 압축·쓰는 중인 폴더). `%TEMP%`가 루트·홈이거나 이름이 `temp`/`tmp`(아래 숫자 폴더 포함)가 아니면 `root: null`. 260자 넘는 경로도 `\\?\`를 떼고 비교한다. 링크·정션은 따라가지 않고, 지우기 직전 루트 아래인지 다시 본다. 폴더 자체는 지우지 않는다.
- **M6.10** 진행 창과 PowerShell 없는 제거: Windows 설치본에 `data/pitwall-setup-v1`이 있으면 대화형 최초 설치에서 검증 후 교체 전에 `pitwall_app.exe --setup <설치 경로> <버전>`을 실행한다. 종료 코드 20~23만 설치 동의이며 하위 두 비트는 각각 바탕 화면 바로가기와 설치 후 실행이다. Windows 온라인 설치는 압축 해제 전에 SHA-256과 내장 공개 키로 Ed25519 서명(.sshsig 또는 .sig)을 검증한다. 제거는 확인 창에서 명시적으로 동의해야 시작하며 창을 열 수 없으면 취소한다. `pitwall uninstall-app`은 `pitwall.exe`·`pitwall_app.exe`가 함께 있거나 업데이트가 끊긴(`.update\moving`) 폴더에서 pitwall 것만 지운다. 릴리스 이름: `pitwall.exe`·`pitwall_app.exe`·`pitwall-hook.exe`·`flutter_windows.dll`·`msvcp140.dll`·`vcruntime140.dll`·`vcruntime140_1.dll`·`LICENSE`·`uninstall.ps1`·`pitwall-files.txt`와 `data/` 통째. 설치 목록 `pitwall-files.txt`(install.ps1과 업데이트가 넣은 맨 위 이름을 한 줄씩)가 있으면 그 이름 중 릴리스 이름만 pitwall 것으로 보고, 없으면(옛 설치본) 릴리스 이름 전부. 읽을 수 없는 목록은 옛 설치본으로 간주하지 않는다. 제거 재시도가 끝날 때까지 목록을 보존한다. 다른 파일·폴더는 남기고, 폴더는 비었을 때만 지운다. 소유가 확인된 `.update` 작업 폴더만 정리한다. 재설치·제거는 해당 설치본이 실행 중이면 강제 종료하지 않고 중단한다. 재설치도 설치 목록 밖 이름이 있으면 중단한다. 릴리스가 이 밖의 이름을 넣으면 release.yml이 멈춘다. `~/.pitwall`은 pitwall이 만든 이름만 지운다: `session-hooks.json`·`runtime.json`·`server.lock`, `logs/server.log(.1)`, hook 제거가 성공했을 때만 `bin/pitwall-hook.exe`(남은 `.new`·`.old` 포함). `bin/`·`logs/`는 비었을 때만 지우고, 설정·기록과 `%APPDATA%\pitwall`은 남긴다. `%TEMP%` 사본은 끝난 뒤 창 없는 `cmd`가 지우고(경로는 환경 변수로 넘김), 남았으면 다음 제거가 지운다.
- **M6.11** macOS(Apple Silicon, 미리 보기): `v*` 태그 릴리스에 Windows 다음으로 `pitwall-macos-arm64.zip`(`pitwall.app` 안에 앱·`pitwall`·`pitwall-hook`, ad-hoc 서명)과 `.sha256`·`.sig`·`.sshsig`를 더한다. 설치는 `install.sh`(sha256과 `.sshsig` 확인, 하나라도 없거나 틀리면 설치 안 함, 옆에 풀고 이름 바꾸기, pitwall이 켜져 있으면 아무것도 안 바꾸고 멈춤). 앱 안 업데이트: 확인·내려받기·서명 검사는 M6.8과 같고, `ditto`로 같은 폴더의 `.pitwall.app.update/new`에 풀어 `codesign --verify`와 `Info.plist` 버전을 본 뒤, 적용 때 `renamex_np(RENAME_SWAP)`로 맞바꾸고 → 서버를 끄고 → 앱이 끝나면 `open`으로 다시 연다. 서버 종료 실패 시 다시 맞바꿔 복원하며, 복원도 실패하면 작업 폴더를 보존한다. 맞바꾸기가 실패하면 서버를 끄지 않고 설치 명령을 보인다. 번들이나 그 폴더에 쓸 수 없거나 `pitwall.app`이 아니면(개발 빌드) 설치 명령만 보인다. 기본 제목 표시줄, 메뉴 막대 아이콘, 알림 센터, 샌드박스 끔.
- **코드 서명**: Authenticode 없이 릴리스(계획 없음). `irm | iex`가 막히면 `install.cmd`. zip은 ed25519 서명(비밀 `UPDATE_SIGNING_KEY`, 공개 키 `app/lib/update/signature.dart`·`.github/update-signing-key.pub.pem`·`install.sh`). macOS zip에는 같은 키의 SSH 서명(`.sshsig`, 이름 `pitwall-release`)도 붙인다: Mac에 기본으로 있는 `ssh-keygen`으로 확인한다.

남은 것:
- **M6.12** 팀(4.9).

### M7 이후 (범위 밖)
- 배포 `npx pitwall-cli`, scoop, winget, Homebrew. 세션 기록 검색(공식 데이터만), Linux 앱, macOS 공증·Intel·파일 끌어다 놓기.

---

## 10. 테스트 전략
- core: 상태 전환표, hook JSON 파싱(`tests/fixtures/`, 모르는 필드 허용), 권한 대기(응답·타임아웃·중복·터미널 먼저), cwd 매칭(Windows·worktree), 경로 탈출 거부. cli: 토큰 없음 401, 잘못된 Origin 403, `init` 병합(망가진 JSON이면 쓰지 않음). 앱: 터미널 디코더 경계의 한글. 수동 `docs/manual-test.md`.

## 11. 위험과 대응
- hook 형식 변경 → 관대한 파싱, fixture, 실패해도 claude를 막지 않음. `settings.json` 손상 → 백업·병합·확인 후 쓰기. Windows PTY·경로 → CI에 Windows, 경로 유틸 한 곳. 회사 EDR → 업데이트에 PowerShell 없음, 무서명 exe 차단은 zip 설치나 IT 예외 안내. 가져온 펫 SVG → 20MB, DOCTYPE/ENTITY 거절, 외부 `href` 제거.

## 12. 열린 질문
- observed 세션에 답장(텍스트 입력)할 방법. 지금은 "IDE 터미널에서 답하기" 안내만.

---

## 13. 결정 기록
| 날짜 | 결정 | 이유 |
|---|---|---|
| 2026-11-10 | 백엔드 Rust | 단일 바이너리, Windows PTY |
| 2026-11-10 | 이름에 "Claude"를 넣지 않음 | 상표 |
| 2026-11-10 | 상태 판단은 hook으로만 | 출력 파싱에 기대지 않음 |
| 2026-11-10 | 권한 타임아웃 때 결정하지 않음 | pitwall이 대신 허용하지 않게 |
| 2026-11-10 | `needs_input`은 `notification_type`으로 | 문구 해석보다 안정적 |
| 2026-11-10 | `runtime.json`에 별도 ACL 없음 | 프로필 기본 ACL로 충분 |
| 2026-12-05 | 단, `PITWALL_HOME`이 프로필 밖이면 `runtime.json`만 사용자·SYSTEM·Administrators로 잠금(`icacls`, 토큰 쓰기 전) | `C:\pitwall`은 Authenticated Users 수정 권한을 상속, unsafe 금지 |
| 2026-11-10 | Origin 없는 요청은 토큰만 검사 | 비브라우저 클라이언트, 브라우저는 Origin으로 막힘 |
| 2026-11-14 | 첫 지시는 `claude "<prompt>"` 인자 | PTY 입력 타이밍이 깨지기 쉽다 |
| 2026-12-04 | 첫 지시 앞에 `--` | `-`로 시작하는 지시가 옵션으로 읽혔다 |
| 2026-12-12 | Codex CLI도 hook으로 붙인다 | 상태·권한을 Claude Code와 같은 구조로 받는다 |
| 2026-12-12 | Codex 컨텍스트는 터미널 제목으로 | hook에 없고, 대화 기록 파일을 읽지 않으려고 |
| 2026-12-12 | Codex hook 명령은 Windows에서 `& "…"`로 시작 | Codex가 PowerShell로 돌려 따옴표로 시작하면 실행되지 않는다 |
| 2026-12-07 | npm `claude.cmd`는 안의 exe를 바로 띄운다 | cmd를 거치면 첫 지시에 흔한 문자(괄호·따옴표·줄바꿈)를 못 쓴다 |
| 2026-12-08 | 새 worktree 준비 명령은 두지 않는다(#306 되돌림) | claude를 바로 띄우려면 따로 돌릴 칸이 필요하고, 없어도 Claude가 스스로 설치한다(사용자 결정) |
| 2026-11-14 | 살아 있는 tag에 다른 id면 observed | 하위 claude가 카드를 가로채지 않게 |
| 2026-11-14 | 배치 `claude`에 cmd 특수 문자 인자 거부 | 명령 주입(BatBadBut) |
| 2026-11-14 | 기존 worktree는 `git worktree list` 경로만 | 임의 폴더 실행 방지 |
| 2026-11-14 | 겹친 권한 요청은 앞 것을 결정 없이 터미널로 | 허용 경로를 만들지 않음 |
| 2026-11-14 | hook 타임아웃 = 서버 대기 50초 + 5초 | 마지막 순간 경합 방지 |
| 2026-11-14 | 메모리 경로는 요청 경로·실제 경로 둘 다 검사, `\`·`:` 거부 | 링크·ADS 우회 |
| 2026-11-14 | 메모리 409는 자동으로 덮어쓰지 않음 | 세션이 고친 `CLAUDE.md` 보호 |
| 2026-11-20 | 프로젝트 탐색은 서버가 정한 홈 아래 깊이 2, 100개 | 요청 값 없이 비용 상한 |
| 2026-11-30 | 클라이언트는 Flutter 앱, 서버 API만 씀 | 가볍고 따로 고칠 수 있음 |
| 2026-11-30 | 앱은 Bearer 헤더, `Origin` 없음 | 토큰이 하위 프로토콜 로그에 안 남음 |
| 2026-11-30 | 화면 설정은 `app_settings.json`, `runtime.json`과 분리 | 비밀 없는 파일 |
| 2026-11-30 | 앱은 Flutter 플러그인을 들이지 않음 | 개발자 모드 요구 회피 |
| 2026-11-30 | `Ctrl+C`는 항상 PTY, `Ctrl+A` 선택 뺌 | claude 중단 키 보존 |
| 2026-11-30 | 포트 bind 실패면 `127.0.0.1:0`으로 한 번 | Windows 예약 포트 |
| 2026-11-30 | 알림 문구는 이름·상태만 | 잠금 화면에 프롬프트를 남기지 않음 |
| 2026-11-30 | 앱 종료는 앱이 띄운 서버만, pid·이미지 이름 확인 | 몰래 죽이지 않음, pid 재사용 |
| 2026-11-30 | 자식 프로세스는 `CREATE_NO_WINDOW` 한 곳 | 콘솔 창 번쩍임 |
| 2026-12-09 | 릴리스 앱은 부모 콘솔에 붙지 않음(`AttachConsole`은 디버그만) | 앱만 닫아도 그 콘솔과 서버가 같이 꺼졌다(#335) |
| 2026-11-30 | hook 설치는 미리 보기 → [추가]로만, `init.rs` 한 곳 | 사용자 설정을 확인 없이 안 씀 |
| 2026-12-05 | `settings.json`: BOM 허용, 쓰기 직전 다시 읽기, 링크는 대상에 쓰기, 백업·`.bak`·`broken` 최근 3개 | BOM이면 hook을 못 지웠다, 백업이 끝없이 쌓였다 |
| 2026-11-30 | CLI에 권한 응답 없음, `send`는 `needs_permission` 거절 | 권한은 사람만 답한다 |
| 2026-11-30 | CLI 종료 코드 0~7 | 메시지 파싱 없이 분기 |
| 2026-12-08 | 팀 메시지는 pitwall 서버 중계, 팀원은 Claude Code 자체 메시징을 막음 | 팀 경계·기록·반복 방지를 한 곳에서 |
| 2026-12-09 | 채널에서 시킨 일의 답은 Stop hook의 last_assistant_message로 pitwall이 올림, 터미널에서 직접 시킨 일은 안 올림 | 토큰 0, 사용자 결정(채팅방처럼) |
| 2026-12-08 | 팀원은 `team send`·`team members`만 미리 허용 | 매번 승인하면 팀이 의미 없음(사용자 결정 2026-12-08) |
| 2026-11-30 | 문구 한국어·영어, CLI 영어 | 공개 저장소, 의존성 없음 |
| 2026-11-30 | M6에서 화면 읽기 판정·다른 에이전트·모바일 제외 | 핵심 집중 |
| 2026-12-09 | 앱 단축키는 Claude Code 기본 키와 겹치지 않는 것만(탭 Ctrl+숫자), 세션 목록 ↑/↓는 안 둠 | 겹치면 불편, 목록에 키를 두면 클릭 뒤 바로 타이핑이 안 됨(사용자 결정) |
| 2026-12-05 | 상단 바 없앰, 칩은 사이드바로 | 화면 넓게(사용자 결정) |
| 2026-12-05 | 크게 보기 한 칸: 탭을 창 버튼 줄로, 터미널 카드·16px 여백 없앰 | 위가 비고 패널 선과 안 맞음, 세로 약 70px(사용자 요청) |
| 2026-12-01 | 전역 단축키·M6.2 diff 리뷰 안 함 | 안정성·경량화 |
| 2026-12-08 | 트레이는 아이콘 오른쪽 클릭 메뉴 [알림 끄기]·[종료]만. 알림 끄기는 저장하지 않고(다시 켜면 풀림), 종료는 창 X와 같은 길(7.2) | 창을 열지 않고 끄는 길이 없었음 (#271) |
| 2026-12-01 | 자동 포커스 없음, 긴 권한 요약은 [전체 보기] | 의도치 않은 허용 방지 |
| 2026-12-01 | 업데이트는 누를 때만, 자동 확인 끌 수 있음 | 세션이 끊김, 첫 외부 접속 |
| 2026-12-06 | 앱 알림은 화면 아래 스낵바 대신 말풍선(펫 위, 펫이 없으면 사이드바 아래), 업데이트는 머리 줄 알약 대신 말풍선 한 번과 ⚙ 점 | 아래 줄·패널을 가리고 머리 줄 아이콘을 밀었음(사용자 결정) |
| 2026-12-01 | 외부 연동은 서버만, 등록 주소만, 열거나 누를 때만 | 연동 없이도 핵심 동작, 주기 작업 없음 |
| 2026-12-01 | owned는 `--settings session-hooks.json`, 전역 hook 중복은 버림 | 전역 설정 안 바꾸고 권한 중복 방지 |
| 2026-12-01 | hook은 `bin/pitwall-hook.exe` 사본 실행 | 실행 중 exe 교체 충돌 |
| 2026-12-05 | hook 사본은 이름 바꾸기 한 번으로 교체, 계속 실행 중이면 `.old`로 옮긴 뒤 | 두 번 바꾸는 사이 hook이 파일을 못 찾았다, 옛 사본이 남으면 고친 hook이 안 쓰인다 |
| 2026-12-05 | hook 사본은 전용 작은 exe(`pitwall-hook`, 9.5 → 1.1 MB) | 이벤트마다 서버 exe 전체를 띄워 첫 실행 544 ms → 118 ms |
| 2026-12-09 | 세션 hook `PreToolUse`·`PostToolUse`만 async, 늦게 온 도구 이벤트는 권한 1초·`idle`에서 무시 | 도구마다 hook 두 번을 기다렸다(회사 PC는 더 김). 순서가 바뀌어도 권한 카드·끝남이 지워지지 않게 |
| 2026-12-09 | `Stop`의 `background_tasks`가 있어도 `idle`(개수만 표시) | 계속 도는 작업(개발 서버 등)이 있으면 차례가 끝나도 `working`에 남았다 |
| 2026-12-01 | 지운 tag 64개 기억, `source = clear`면 다시 묶음 | 유령 observed, hook 순서 비보장 |
| 2026-12-01 | `last_prompt` 300자, 툴팁에만 | upsert 크기 |
| 2026-12-01 | PTY 입력 큐 256, 차면 버림 | 막힌 쓰기가 연결 전체를 멈춤 |
| 2026-12-05 | PTY 입력 큐에 바이트 상한 16 MiB | 256조각 × 8 MiB = 2 GiB까지 쌓였다 |
| 2026-12-15 | 버린 입력은 `pty.input_failed`로 앱에 알린다 | 쓰기가 실패한 Codex 세션에 친 글자가 17초 동안 말없이 버려졌다(회사 PC 기록) |
| 2026-12-08 | PTY 크기는 1000×500까지로 자름 | 큰 크기가 화면 할당 실패로 서버를 죽였다 |
| 2026-12-08 | 중지는 Job 안의 창 없는 프로세스만 끝냄(창 있는 것·그 자식은 남김, `KILL_ON_JOB_CLOSE` 안 씀) | 자기 콘솔로 뜬 손자(MCP·배경 셸)가 고아로 남았고, 세션에서 연 브라우저·편집기는 지켜야 함(사용자 결정) |
| 2026-12-08 | 세션 Job에 `BREAKAWAY_OK` | 없으면 `CREATE_BREAKAWAY_FROM_JOB`을 쓰는 런타임·자식의 `CreateProcess`가 ACCESS_DENIED로 실패 |
| 2026-12-01 | 오래 켜 두기 상한(PTY 16, observed 30, 5초 detach, 로그 1개 회전) | 끝없이 쌓임 |
| 2026-12-05 | SessionEnd 없는 observed는 6시간 뒤 빼고 100개까지, 상태는 안 바꿈 | 창을 닫으면 끝없이 남았다. `ended`로 바꾸면 살아 있던 세션의 다음 hook을 못 받음 |
| 2026-12-01 | 앱 성능 2차: `RepaintBoundary`, 펫 비트맵 굽기 | 펫이 터미널을 칠함 |
| 2026-12-05 | 성능 3차(#199): 포커스 3초 없으면 펫 멈춤, 보이는 줄만, 크기 100ms 모음 | 뒤 창 CPU 6.6% |
| 2026-12-13 | 펫·고리·초 시계는 박자 하나(초당 24, 고리·쉬는 펫은 2박자마다), 입력 30초 없으면 쉼 | 따로 돌면 초당 25번 그렸고, 펫 초당 12·4장은 끊겨 보였다 |
| 2026-12-07 | raster 평균 6ms 넘는 PC만 움직이는 펫 초당 6장(4ms 밑이면 되돌림) | 회사 PC 한 장 8~14ms, 빠른 PC는 12장 유지 |
| 2026-12-05 | 세션 상태는 정지 아이콘(작업 중 번개, 종료 깃발, 중지 빨강) | 고리가 끊겨 보임 |
| 2026-12-05 | 터미널 출력은 초당 12번 모아 그림(타이핑 1초는 바로, 뒤 창 4번) | 조각마다 그려 앱 30% |
| 2026-12-05 | 진단 기록: 설정 버전 10번 → 개발자 칸, 숫자 요약만(터미널 출력은 켤 때만 파일 하나, 2026-12-07) | 회사 PC에서만 나는 한글 입력·지운 글자 남음 문제 |
| 2026-12-05 | IME가 보낸 글자를 바꾸며 더하면 바뀐 만큼 DEL 뒤 보냄 | 조합 밖 Backspace는 버퍼를 안 줄임(측정) |
| 2026-12-05 | 서버 경량화(#199): 메모리 감시 `.claude/worktrees` 제외, 대기열 4096, 스레드 2~4 | 이벤트 폭주, 스레드 38개 |
| 2026-12-05 | 세션 변경 보내기는 변경이 생길 때만 깨어 250ms 모음 | 쉴 때도 250ms마다 깼다 |
| 2026-12-05 | git 요약(#199): git 4번 동시, 서버 2초 캐시 | 차례로 최대 9번 |
| 2026-12-05 | 배포는 `dist` 프로필(fat LTO, `codegen-units = 1`), 로컬 `release`는 thin LTO. 둘 다 `strip`, panic은 unwind | 크기 10.0→9.0MB, 로컬 빌드 96s→32s |
| 2026-12-05 | 패널 읽기 git(요약·정리 가능 목록)은 서버 전체 4개까지(누른 일·hook은 제외), 같은 저장소는 한 번만, 오류도 캐시 | `not_git` 요청마다 git 5번, 몰리면 수십 개 |
| 2026-12-05 | 안 맞는 `cwd`는 `.git` 파일로 프로젝트를 골라 그것만 다시 읽음(모르면 30초에 한 번) | 새 세션마다 모든 프로젝트에 git, 등록 안 된 폴더 SessionStart 111~137ms |
| 2026-12-01 | [이어서 하기]는 `--resume <id>`(fork 없음), 제목 안 남김 | 프롬프트 저장 회피 |
| 2026-12-01 | 디스크 정리는 Claude Code가 지우는 폴더·%TEMP%·init 백업만, 세션 보호 | `claude purge`는 `memory/`까지 지움 |
| 2026-12-05 | 디스크 정리: 체크포인트·대화 기록은 세션 묶음 단위, 기본 7일(1/3/5로 줄일 수 있음), 열 수 없는 [이어서 하기] 기록은 보호 안 함, UUID 이름만, `%TEMP%` 이름 일치, 재기 상한·45초 캐시 | 파일 단위면 되감기 앞쪽이 지워짐, 1일 기본이면 pitwall 밖 세션 `--resume`이 깨짐(사용자 결정), `Templates` 통과, 열 때마다 `%TEMP%` 전체 |
| 2026-12-01 | 업데이트는 sha256 검증 후 이름 바꾸기로 교체, 실패하면 되돌림 | EDR, 중간 끊김 |
| 2026-12-08 | 업데이트는 폴더 대신 릴리스 이름과 `new` 맨 위 이름만 옮기고, 진행 단계를 `moving`에 적어 이어서 함 | 공용 폴더에 설치하면 사용자 파일까지 옮겨 지웠다, 적용 exe는 옛 버전이라 새 이름을 모른다, 끊긴 교체를 이어야 한다 |
| 2026-12-08 | 끊긴 업데이트는 서버 시작 때 `apply.exe --resume`을 분리해 띄워 마치고 서버는 끝냄 | 실행 중인 서버 exe는 지울 수 없고 교체 대상이다(사용자 결정) |
| 2026-12-09 | 업데이트 적용은 10초 뒤에도 남은 설치 폴더의 pitwall exe를 직접 끔 | 앱이 끄지 못한 서버·두 번째 창이 남아 `in_use`로 실패했고, 사용자가 작업 관리자로 끄면 됐다 |
| 2026-12-05 | 제거는 hook 사본·로그·`%TEMP%` 사본도 지움, 설정·기록은 남김 | 제거마다 7MB가 `%TEMP%`에 쌓였다 |
| 2026-12-01 | 코드 서명 없이 릴리스(12-05 유지, 막히면 `install.cmd`) | SignPath 거절, 유료는 매년 비용 |
| 2026-12-12 | macOS 앱 안 업데이트는 `RENAME_SWAP`으로 번들째 맞바꿈 | 사용자 결정, 중간 상태가 없어 되돌릴 것이 없다 |
| 2026-12-08 | macOS는 ad-hoc 서명 zip을 `curl`(`install.sh`)로 설치, 공증 없음 | Apple 개발자 계정 없음, `curl`로 받은 파일은 격리 표시가 없다 |
| 2026-12-08 | macOS 창은 기본 제목 표시줄, 서버는 로그인 셸 `PATH`, 앱 샌드박스 끔 | 실기기 없이 만든 첫 빌드, Finder로 띄우면 launchd `PATH`라 `claude`를 못 찾음, 서버 실행·`~/.pitwall` 읽기 |
| 2026-12-01 | [파일] 탭 읽기 전용, `git ls-files`, [@ 넣기]는 Enter 없이 | 확인 없이 세션에 보내지 않음 |
| 2026-12-01 | worktree 정리는 `remove_worktree` 하나, 합쳐진 브랜치만 지움 | 커밋 보호 |
| 2026-12-08 | worktree 안(무시된 폴더 포함)의 심볼릭 링크·정션은 확인을 받고 링크 자체만 먼저 지운 뒤 정리한다 | `worktree remove`가 링크 너머를 지울 수 있다(#198), 막기만 하면 `node_modules` 정션이 있는 worktree를 못 지웠다 |
| 2026-12-05 | 정리 가능 목록: 링크 찾기는 항목 2만 개까지(넘으면 뺌), 합쳐짐은 기준마다 `for-each-ref --merged` 한 번 | 큰 `node_modules`를 끝까지 훑고 worktree마다 merge-base 3번 |
| 2026-12-07 | 정리 가능 목록에서 만든 뒤 커밋한 적 없는 브랜치는 뺀다(직접 정리는 됨), 이미 없는 worktree 정리는 실패로 안 셈 | 다른 세션이 막 만든 worktree가 [모두 정리]에 들어감 |
| 2026-12-02 | 사용량 API·`usage.rs` 삭제 | 내부 형식 읽기 축소(사용자 결정) |
| 2026-12-05 | 플랜 사용량 표시 삭제 | 사용자 결정, 다른 곳에서 쓴 양이 늦게 반영 |
| 2026-12-02 | `web/` 삭제, 서버는 API·hook·`/ws`만, Host·Origin·토큰 검사 유지 | 클라이언트 하나 |
| 2026-12-02 | [이어서 하기]는 `.jsonl` 존재만 확인(못 찾으면 빼지 않음), 목록은 끊긴 세션과 `failed`만 | 사용자 결정(CLAUDE.md 예외 2), 끝내지 않은 일만 |
| 2026-12-02 | 끝난 observed만 [가져오기] | 한 대화를 두 프로세스가 쓰지 않게 |
| 2026-12-05 | 세션 기록: `.jsonl` 내용 읽음, 메시지 수 안 셈(전체 읽기), 하위 폴더도 이어서 | 사용자 결정(orca) |
| 2026-12-08 | 끊긴 세션은 사이드바 줄 대신 [기록] 탭 맨 위 [끊김] 줄 | 사용자 결정(경량화), 지난 세션 여는 곳을 하나로 |
| 2026-12-02 | Jira 알림만 주기 접속(`/ws` 있을 때만), 쓰기는 상태·댓글·담당자를 누를 때 한 번, 로고 안 씀 | webhook이 닿지 않음, 중복 댓글, 상표 지침 |
| 2026-12-05 | Jira 상세 칸 너비는 끌어서 290~720, `jira_detail_width`로 기억 | 긴 설명·댓글을 넓게(사용자 요청) |
| 2026-12-05 | Jira 알림 파란 줄은 지난번 목록을 본 뒤 온 것만, 안 읽은 나머지는 점(메모리만) | 다 파래서 새것을 못 찾음 |
| 2026-12-02 | worktree [main에 합치기] 없앰, "정리 가능"은 잃을 게 없는 것만(날짜 안 봄) | PR과 git으로, 커밋 보호 |
| 2026-12-02 | [@ 넣기]는 첫 hook 전 막음 | 신뢰 메뉴를 응답 없이 고르게 됨 |
| 2026-12-02 | owned 환경에서 부모 세션 변수를 뺌 | 대화 기록이 저장되지 않았다 |
| 2026-12-08 | owned 환경에 `PYTHONUTF8=1`(사용자가 안 정했을 때만) | 한국어 Windows에서 Bash 도구의 Python 출력 한글이 cp949로 나와 깨졌다 |
| 2026-12-02 | 컨텍스트는 statusLine으로 | hook에 없고 `.jsonl` 의존 회피 |
| 2026-12-05 | 링버퍼 대신 화면 보관(1 MiB), 앱 스크롤백 1만 줄 | 원본은 다시 그리기라 대화가 잘림 |
| 2026-12-05 | 앱 터미널 reflow 끔 | 크기 바뀌면 줄이 겹침 |
| 2026-12-04 | `pty.output`은 JSON + base64 유지, 서버가 모아 보냄 | 원인은 89바이트마다 보낸 서버(CPU 52초 → 15초) |
| 2026-12-15 | `conpty.dll`·`OpenConsole.exe`는 회사 PC에서 확인하기 전까지 배포에 넣지 않는다 | Codex 글자 섞임의 원인이 오래된 내장 ConPTY라는 건 아직 가설 |
| 2026-12-05 | `reset` 화면은 자리가 날 때 한 번·0.5초 간격, blocking 스레드에서 만듦(내용 같음) | 느린 연결에 256KB마다 화면을 다시 만들어 쌓았다 |
| 2026-12-02 | 업데이트 준비·적용 분리, 미리 자동으로 받지 않음 | 원치 않는 때 세션 종료 |
| 2026-12-02 | 렌더러 Skia 고정 | 메모리·GPU. 유지 기간 [확인 필요] |
| 2026-12-05 | Pretendard를 KS X 1001 한글 2350자로 줄여 `Pitwall Sans`로 넣음, 없는 글자는 Malgun Gothic | 4.7MB → 1.4MB, OFL 예약 이름 |
| 2026-12-03 | 브랜치 기본값은 서킷 이름, 기준 `origin/HEAD` 우선(fetch 없음) | 짧은 이름, 다른 브랜치 커밋 방지 |
| 2026-12-03 | 분할은 orca 방식, 배치는 프로젝트마다 저장 | 사용자 선택 |
| 2026-12-03 | 세션 이름·그룹은 서버에 | 사라진 세션 값이 쌓이지 않음 |
| 2026-12-05 | 세션 이름은 붙인 이름 → 브랜치 → 폴더, id 안 붙임 | orca 방식(사용자 선택). 탭·사이드바가 달랐고 바꾼 이름이 사이드바에 안 보였다 |
| 2026-12-04 | 그룹은 저장하지 않음, 늘 그룹 없이 시작 | 사용자 결정, 디스크 축소 |
| 2026-12-05 | 프로젝트·Jira 계정을 지우면 `app_settings.json`의 그 id 값(펼침·순서, 팀 보드·멈춤 상태·보기)도 지움 | 주인 없는 값이 쌓임 |
| 2026-12-04 | 루프백 클라이언트는 프록시 무시 | 토큰·결정이 회사 프록시로 나갔다 |
| 2026-12-04 | hook은 서버 본문을 넘기지 않고 결정을 다시 만든다 | 영구 허용 필드 주입 방지 |
| 2026-12-04 | `hook`·`statusline`은 인자 오류도 exit 0 | exit 2는 "막기" |
| 2026-12-04 | `/ws` 없으면 권한 요청 바로 204 | 매 요청 50초 멈춤 |
| 2026-12-05 | `/ws` 서버 Ping 15초, Ping 뒤 무응답 30초(절전 뒤 다시 잼)·보내기 10초면 닫음 | 멈춘 앱이 UI 연결로 남았고, 막힌 보내기가 연결을 붙잡았다 |
| 2026-12-05 | hook 300 ms, 권한 요청 전 health 300 ms 확인 | 멈춘 서버에서 도구 호출마다 2초, 권한마다 55초 |
| 2026-12-05 | hook·statusline은 pid의 이미지 이름(`pitwall.exe`)과 포트 소유 pid를 본 뒤 토큰을 보냄 | 남은 `runtime.json` 포트를 다른 프로그램이 들으면 토큰이 샜다 |
| 2026-12-04 | git 명령 시간 제한 | blocking 스레드가 잡혔다 |
| 2026-12-05 | 모든 git에 `core.fsmonitor=false` | 저장소 설정의 fsmonitor 명령이 주기 `status`마다 실행된다 |
| 2026-12-04 | `server.lock` 독점 | 두 서버가 동시에 떴다 |
| 2026-12-05 | `server.lock` 읽기 공유·짧게 다시 시도 | 백신·색인기가 잠깐 열면 "이미 실행 중"이 될 수 있었다(추정) |
| 2026-12-04 | 재연결 3번 실패해도 서버를 다시 띄우지 않음 | 일부러 끈 서버 |
| 2026-12-05 | 앱이 띄운 서버만 죽으면 다시 띄움(1·2·5초, 5분 3번) | 강제 종료 뒤 세션이 다 사라짐 |
| 2026-12-05 | 설정 창 서버 칸 없앰 | 읽기 전용 값뿐 |
| 2026-12-05 | 새 기능은 앱 안 파일, 그 전은 GitHub | 접속 없음, 안 늘어남 |
| 2026-12-05 | 메인 폴더 세션: 왼쪽 줄 집 아이콘, worktree 패널 맨 위 메인 폴더 줄(정리 없음, 모든 프로젝트 보기는 세션 있을 때만) | 세션이 어디에도 안 보였다 |
| 2026-12-08 | 새 세션 기본 위치는 메인 폴더, 새 worktree는 고를 때만. 메인 폴더 세션 이름은 서킷 | 큰 프로젝트에서 세션마다 체크아웃이 느리고 디스크를 쓴다(사용자 결정) |
| 2026-12-08 | 빌드 결과는 worktree에 그대로 두고 메인으로 옮기지 않는다 | 경량화, Orca처럼 각 worktree가 제 빌드를 가진다 |
| 2026-12-04 | Ctrl+클릭 경로는 탐색기로 고르기만 | 터미널 출력은 믿을 수 없다 |
| 2026-12-04 | "이전 대화 열기"는 id 없는 `--resume` | 대화 기록 내용을 읽지 않음 |
| 2026-12-05 | #38 없앰, #39는 읽기 전용 PR·CI 칩만(`gh` 한 번) | Claude Code가 하는 일, 가벼움 우선 |
| 2026-12-08 | GitLab 계정 연결 없앰(옛 항목은 시작 때 토큰과 함께 지움) | 저장·확인만 하고 쓰는 기능이 없었음 |
| 2026-12-04 | 릴리스 zip에 ed25519 서명 | `.sha256`만으로는 계정 탈취에 약함 |
| 2026-12-05 | 푼 앱 exe 버전 = 태그 확인 | 서명은 zip만 덮어 옛 zip 되올리기 가능 |
| 2026-12-04 | install.ps1은 온라인 설치에서 확인값과 서명을 모두 요구함, 남의 폴더 안 지움 | 검증 없는 설치·삭제 |
| 2026-12-08 | 설치 폴더는 릴리스 이름만 지움(목록은 코드·install.ps1·release.yml) | zip에 맨 위 폴더가 없어 다운로드 폴더에 풀면 통째로 지웠다 |
| 2026-12-08 | 설치·업데이트가 넣은 맨 위 이름을 `pitwall-files.txt`에 남기고, 제거·업데이트는 그것과 릴리스 이름의 교집합만 다룸(없으면 릴리스 이름) | 사용자의 `data`·`LICENSE`까지 지웠다(사용자 결정) |
