# pitwall 설계 문서 (핵심 약속)

pitwall은 Claude Code 세션 여러 개를 한 화면에서 관리하는 로컬 관제탑이다. 서버(Rust, `127.0.0.1`)가 hook과 PTY로 세션을 받고, Flutter 데스크톱 앱이 그 API를 쓴다.
설계와 다르게 구현해야 하면 코드보다 먼저 이 문서를 고치고 "결정 기록"에 한 줄 남긴다.
화면 동작은 `app/` 코드와 테스트가 기준이다. 이 문서는 서버·앱 사이 약속, 보안 규칙, 결정 기록, 아직 만들지 않은 기능의 설계만 둔다.

---

## 1. 배경과 목표
- 여러 프로젝트의 Claude Code 세션 상태를 한 화면에서 보고, 나를 기다리는 세션(권한 요청·질문)에 그 자리에서 답하고, 프로젝트·worktree를 골라 새 세션을 띄운다. 로컬 전용, Windows 우선.
- 하지 않는 것: 코드 편집·diff 리뷰·머지, 다른 에이전트 CLI, 원격·팀·클라우드, Claude Code 내부 파일(`~/.claude/projects/**/*.jsonl`) 형식 의존(예외는 CLAUDE.md에 적은 것뿐, 내용은 읽지 않는다). `--dangerously-skip-permissions`를 기본으로 켜지 않는다.

## 2. 핵심 개념
- Project = 등록한 git 저장소 루트. Workspace = 세션이 도는 폴더(메인 폴더 또는 그 worktree). Session = Claude Code 프로세스 하나(`session_id`).
- Observed 세션: 사용자가 직접 띄운 세션, hook으로만 상태를 받는다. Owned 세션: pitwall이 PTY로 띄운 세션, 입출력을 pitwall이 가진다.
- 작업 = worktree = 세션 = 브랜치. 새 세션 창의 기본 위치는 새 worktree, 한 번 누르기 시작은 메인 폴더.
- 상태: `starting`, `working`, `needs_permission`, `needs_input`, `idle`, `ended`, `failed`, `stopped`(4.3).

---

## 3. 전체 구조

```
IDE 터미널의 claude ──hook──▶ pitwall hook <event> ──HTTP(token)──▶ pitwall 서버 (127.0.0.1, axum+tokio)
pitwall이 띄운 claude ◀──── PTY ────▶ 서버 ──REST + WebSocket──▶ Flutter 앱 (app/)
```

- `crates/pitwall-core`: 도메인 로직(HTTP 모름). `session/state.rs`, `paths.rs`, `restore/`, `maintenance.rs`, `accounts/`·`jira/`, `process.rs`.
- `crates/pitwall-cli`: 실행 파일 `pitwall`(serve 기본, init, hook, statusline, update-apply, uninstall-app, CLI 명령), `server/`, `client/`.
- `app/`: 유일한 UI 클라이언트, API만 쓴다(`app/lib/api/`, 업데이트 `app/lib/update/`). 서버는 정적 파일을 내주지 않는다.
- git은 `git` 명령 실행(`git2` 안 씀). 시간 제한 30초(`worktree add` 120초), 넘으면 죽이고 실패.
- 런너 채널(Dart ↔ Windows 런너 C++): `pitwall/desktop`(`setTitle`, `notify`, `processImageName`, `processMemory`), `pitwall/window`(`drag`, `filesDropped {paths, x, y}` 등). 플러그인 대신 이 채널을 쓴다.
- 프로젝트 worktree 목록은 캐시하고, 어디에도 안 맞는 `cwd`가 오면 다시 읽는다(hook은 모든 프로젝트, `POST /api/sessions`는 그 프로젝트만). git은 보드 잠금 밖에서 부른다.

### 3.3 Claude Code 기록 폴더

사용량·비용 집계 기능(`usage.rs`, API, 화면)은 지웠다. 세션 복원(M6.3)·세션 기록(M6.3-2)과 디스크 정리(M6.9)가 아래 위치 규칙을 쓴다:
- 트랜스크립트 홈(`paths.rs`): `CLAUDE_CONFIG_DIR`가 있으면 그 아래 `projects/`, 없으면 `~/.claude/projects/`.
- 폴더 이름 인코딩: cwd에서 ASCII 영문·숫자가 아닌 문자를 하나씩 `-`로 바꾼다(`C:\git\pitwall` → `C--git-pitwall`). 비ASCII 문자도 한 글자당 `-` 하나 [확인 필요].

---

## 4. Claude Code 연동

> 이벤트 이름, 입력 필드, 출력 형식, 타임아웃은 공식 hooks 문서(https://code.claude.com/docs)로 확인한다.

### 4.1 hook 설치 (`pitwall init`)
- 대상은 전역 `~/.claude/settings.json`만. `settings.json.pitwall-backup-<timestamp>` 백업 → **병합**(기존 hook은 지우거나 바꾸지 않음) → diff 확인(y/N, `--yes`) → 임시 파일에 써서 바꿔 넣기.
- 이벤트 8개, matcher 없음: `SessionStart`, `SessionEnd`, `UserPromptSubmit`, `PreToolUse`, `PostToolUse`, `Notification`, `Stop`, `PermissionRequest`. 명령 `"<hook exe 절대 경로>" hook <EventName>`(PATH 의존 없음).
- `--uninstall`: 명령에 `pitwall`/`pitwall.exe`/`pitwall-hook`/`pitwall-hook.exe`와 ` hook `이 함께 든 항목만 지운다(`is_pitwall_command`).
- hook exe는 pitwall 홈의 사본 `bin/pitwall-hook.exe`(Windows 밖 `pitwall-hook`). 서버 시작·`init` 때 다르면 `.new`/`.old` 이름 바꾸기로 교체한다. 못 만들면 서버 exe 경로.
- `/api/hooks/*`도 `init.rs`를 쓴다. 테스트 빌드는 대상이 없어 503. 앱은 미리 보기의 [추가]를 눌러야만 쓴다. `installed` = 8개 모두 지금 경로, `missing` = pitwall 명령 없음, `outdated` = 일부 빠짐·경로 다름. JSON이 아니면 쓰지 않고 422 `{ error }`.

### 4.2 `pitwall hook <event>`
- stdin의 hook JSON을 그대로 `POST http://127.0.0.1:<port>/hooks/<event>`. 포트·토큰은 `runtime.json`.
- **서버가 없거나 응답이 없으면 출력 없이 exit 0.** 인자 오류도 exit 0(`hook`·`statusline` 공통, exit 2는 "막기"로 읽힌다).
- 일반 이벤트 타임아웃 1초, `PermissionRequest`만 기다린다. `runtime.json`의 `pid`가 확실히 끝났으면 접속하지 않는다. 접속 250 ms, 본문 4 MiB 상한.
- 루프백 클라이언트(`hook`, `statusline`, CLI, health 확인)는 프록시 환경 변수를 따르지 않는다.

### 4.3 이벤트와 상태

| hook | 쓰는 필드 | 처리 |
|---|---|---|
| `SessionStart` | `session_id`, `cwd`, `source`(`startup`/`resume`/`clear`/`compact`/`fork`), `model`? | 등록, 프로젝트 매칭, `starting` |
| `UserPromptSubmit` | `prompt` | `working`, `last_prompt` 앞 300자(넘으면 `…`) |
| `PreToolUse` | `tool_name`, `tool_input` | `working`, `current_activity`(예: `Bash: ./gradlew test`) |
| `PostToolUse` | `tool_name` | `current_activity` 지움 |
| `Notification` | `message`, `title`?, `notification_type` | `permission_prompt` → `needs_permission`(보조), `elicitation_dialog`/`agent_needs_input` → `needs_input`, `idle_prompt` 무시 |
| `PermissionRequest` | `tool_name`, `tool_input` | `needs_permission`, 대기(4.4) |
| `Stop` | `last_assistant_message`, `background_tasks` | `idle`. `background_tasks`가 있으면 `working` + `background: N task(s)` |
| `SessionEnd` | `reason` | `ended` |

- `transcript_path`는 읽지 않는다. 모르는 필드는 허용. `cwd`가 프로젝트나 그 worktree 아래면 그 프로젝트, 아니면 미분류(정규화 후 비교).
- owned exit 0 → `ended`, 그 밖 → `failed`, 중지 API → `stopped`. 전환은 `session/state.rs` 한 곳, 전환표는 테스트로 고정.
- observed에 hook이 30분 없으면 `stale` 표시(상태 그대로). 보드에서 지우기는 상태 전환이 아니다(끝난 세션·`stale` observed만). 끝난 observed는 최근 30개만.

### 4.4 권한 승인 흐름
- observed·owned 모두 `POST /hooks/PermissionRequest`가 기다리고, 앱이 `POST /api/sessions/:id/permission`으로 답한다. 요청마다 `oneshot`.
- 출력: `{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}`. 거부는 `"deny"` + `"message"`(기본 `"Denied by the user in pitwall."`). `interrupt`, `updatedInput`, `updatedPermissions`는 쓰지 않는다.
- **결정 없이 exit 0 하면 Claude Code가 터미널에서 묻는다. pitwall은 사용자 응답 없이 절대 허용하지 않는다.**
- 서버 대기 `permission::WAIT_TIMEOUT` 50초. 결정이 있으면 200 + 출력 JSON, 없으면 204. `pitwall hook`은 HTTP 타임아웃 55초, 200이고 올바른 결정일 때만 `hookEventName`·`decision.behavior`·`decision.message`로 다시 만들어 쓴다.
- 세션의 `pending` 하나가 기준. 터미널 응답·중지·종료·새 권한 요청, 같은 세션의 `PostToolUse`·`UserPromptSubmit`·`Stop`이면 정리되고 hook은 결정 없이 끝난다.
- 타임아웃·hook 끊김: `needs_permission`은 두고 `request_id`만 비운다(터미널에서 답함).
- **보드가 없을 때**: `/ws` 클라이언트가 없으면 바로 204. 대기 중 마지막 `/ws`가 끊기면 모두 만료(`timed_out`, 204).
- 없거나 정리된 요청에 답하면 404. 결정은 한 번만. "항상 허용" 저장 없음.

### 4.5 owned 세션 (PTY)
- **실행**: `PATH`의 `claude`(Windows `PATHEXT`)를 workspace에서 `claude --settings <session-hooks.json> [-- "<첫 지시>"]`로. 첫 지시 바로 앞에 `--`를 넣어 `-`로 시작하는 지시도 옵션으로 읽히지 않게 한다(`--`는 늘 마지막 인자 앞). `.cmd`/`.bat`이면 인자에 `" % ^ & | < > ! ( )`·줄바꿈이 있으면 오류.
- 환경: 서버 환경을 물려주되 `pty::PARENT_SESSION_ENV`(`CLAUDECODE`, `CLAUDE_CODE_CHILD_SESSION`, `CLAUDE_CODE_SESSION_ID`, `CLAUDE_PID`, `CLAUDE_EFFORT`, `CLAUDE_CODE_MESSAGING_SOCKET`, `CLAUDE_CODE_MESSAGING_TOKEN`)를 뺀다. 넣는 것: `PITWALL_SESSION_TAG=<uuid>`, 세션 hook이면 `PITWALL_SESSION_HOOKS=1`.
- 첫 출력 `ESC[6n`은 서버가 떼고 `ESC[1;1R`로 답한다. 상태는 owned도 hook으로만.
- **출력**: 바이트 그대로 `pty.output`. 세션마다 256KB 링버퍼, attach하면 링버퍼부터(밀려난 DEC 사설 모드 복원 시퀀스 + `sizes: [{ offset, cols, rows }]`). **입력**: PTY마다 큐 256조각, 차면 버린다.
- **종료**: 중지는 `stopped`로 바꾼 뒤 직접 자식을 죽인다. 끝난 PTY는 최근 16개. 세션을 지우면 PTY도 지운다.
- **묶기**: `pitwall hook`은 tag를 헤더 `X-Pitwall-Session-Tag`로 보낸다(uuid 아님·모르는 tag는 observed). 첫 hook 전 id는 tag 문자열, 첫 hook에서 `session.removed`(옛 id) + `session.upserted`(새 id). 클라이언트는 `origin.tag`로 잇는다.
  - 끝난 뒤 같은 tag의 새 id는 다시 묶고, 살아 있는데 다른 id면(하위 claude) observed. `source: clear`는 살아 있어도 다시 묶고 옛 id hook은 버린다. `source: resume`이고 `last_prompt`가 없으면 다시 묶는다 [확인 필요].
  - 지운 tag·옛 id는 최근 64개 기억하고 그 hook은 버린다. `pty.*`는 id와 tag를 둘 다 받는다.
- **세션 hook**: `--session` hook은 `X-Pitwall-Hook-Source: session`을 붙이고, owned tag가 있는데 이 헤더가 없는 hook은 204로 버린다. `PITWALL_SESSION_HOOKS=1` + tag면 `--session` 없는 `pitwall hook`은 접속 없이 exit 0. 파일을 못 쓰면 세션 hook을 끄고 전역 hook에 기댄다.
- **컨텍스트**: `pitwall statusline`이 stdin(최대 1 MB)에서 `session_id`, `context_window.used_percentage`만 꺼내 `POST /statusline`(300 ms, 실패 무시). 대화 내용·경로는 보내지 않는다. 사용자 원래 statusLine(`.claude/settings.local.json` → `.claude/settings.json` → 전역)을 같은 stdin으로 이어 실행한다(5초). 서버 `Session.context_percent`(0~100, owned만, 모르면 `null`), 바뀔 때만 upsert, 상태 전환 아님.

### 4.6 새 세션 만들기
- 위치: 새 worktree = `git -C <project> worktree add -b <branch> -- <dir> [<base>]`, `<dir>` = `<project>-<branch 마지막 조각>`(있으면 오류). 기존 worktree = `git worktree list`에 있는 경로만. 메인 폴더 = 프로젝트 루트.
- 브랜치: 공백 없음, `git check-ref-format --branch` 통과. 비면 `names.rs`의 서킷 이름(로컬 브랜치·폴더와 겹치면 빼고, 다 쓰면 `-2`, `-3`…). 고르기와 `worktree add`는 한 번에 하나.
- 기준: `base` 없으면 `origin/HEAD` → `origin/main` → `origin/master` → `main` → `master` → 메인 폴더 HEAD(`fetch` 없음). `base`는 `-`로 시작하지 않고 `rev-parse --verify --quiet <base>^{commit}` 통과(아니면 400 `invalid base`).
- 응답 201 + 세션. 입력 400, 프로젝트 없음 404, git 실패 422(`error`에 stderr), 실행 실패 500.

### 4.7 pitwall CLI (M6.4)
- 기존 REST·`/ws`만, `127.0.0.1`에만 Bearer. 토큰을 출력하지 않는다. 명령 `sessions`, `spawn`, `wait --until waiting|idle|done|any`, `send [--enter] [--force]`, `stop`, `tail`(세부 `docs/cli.md`). `<id>`는 세션 id 또는 tag.
- `send`는 `needs_permission` 세션이면 `--force` 없이 거절. 권한 응답·프로젝트 등록·세션 지우기 명령은 없다.
- 종료 코드: 0 성공, 1 기타, 2 인자, 3 서버 없음, 4 인증(401/403), 5 없음, 6 거절(400/409/422), 7 시간 초과.

---

## 5. 데이터와 저장

DB는 없다. pitwall 홈은 `pitwall_home()`(기본 `~/.pitwall`, `PITWALL_HOME`). 세션·상태·대기 요청은 메모리에만 있고 재시작하면 사라진다.

| 파일 | 내용 |
|---|---|
| `config.toml` | `port`(기본 7311), `[[projects]]`(`name`, `path`, `[[projects.groups]]` `{ id, name }`, 없으면 키를 쓰지 않음), `[notifications]` `needs_permission`/`needs_input`/`done` |
| `runtime.json` | `{ port, token, pid }`. Unix 0600, Windows 프로필 기본 ACL |
| `server.lock` | 서버 한 개 잠금, 내용 없음 |
| `sessions.json` | owned 세션 기록(아래) |
| `session-hooks.json` | 세션 hook 설정(아래) |
| `bin/pitwall-hook.exe` | hook 사본(4.1) |
| `accounts.json` | 연결된 계정의 비밀 아닌 정보. 계정이 없으면 파일도 없다. 토큰은 Windows 자격 증명 관리자 `pitwall:account:<id>` |
| `jira_seen.json` | 사이트별 마지막 확인 시각, 알린 키 최근 500개 |
| `jira_notify.json` | `{ enabled, interval_minutes }`(기본 켬, 5분) |
| `logs/server.log` | 5MB, `server.log.1` 하나. 기본 `info`, `RUST_LOG` |

- `config.toml`·`session-hooks.json`은 `.tmp` → `rename`으로 쓴다. `config.toml`이 깨졌으면 `.bak`(`.bak.1`…)로 옮기고 기본값.
- 서버는 먼저 `server.lock`을 독점으로 연다. 못 열거나 기존 서버가 health 200이면 "이미 실행 중"(exit 1). `runtime.json`은 시작 때 덮어쓰고(`port`는 실제 포트) 종료 때 `pid`가 자기 것일 때만 지운다. 남은 파일은 읽는 쪽이 지우지 않는다(hook은 pid, 앱은 health로 판정).
- **`sessions.json`** (서버만): `{ "version": 1, "sessions": [{ tag, session_id, project_id, workspace, location, branch, started_at, last_at, last_status, resumed_from, prompted, name }] }`.
  - `session_id`는 묶이기 전 `null`. `location` = `main_folder`|`worktree`. 시각 RFC 3339. `resumed_from` = 이어서 띄운 원래 id. `prompted` = 지시를 받았는가. 그룹은 두지 않는다(옛 `group` 키는 무시).
  - 제목·지시·프롬프트·활동·대기 요청·출력은 **남기지 않는다**.
  - 생성, id 바뀜, 이름·브랜치·프로젝트 변경, 끝남·살아남 때 원자적으로 쓴다. 상한 50개(`last_at` 오래된 것부터), 같은 `session_id`는 최근 하나.
  - 깨졌거나 `version` ≠ 1이면 `sessions.broken-<UTC 시각>.json`으로 옮기고 빈 목록. 모르는 필드는 무시.
- **`session-hooks.json`**: 서버 시작 때 쓴다. `{"hooks": {<각 이벤트>: [{"hooks":[{"type":"command","command":"\"<hook exe>\" hook <이벤트> --session"}]}]}, "statusLine": {"type":"command","command":"\"<hook exe>\" statusline","padding":0}}`.
- **앱 쪽 파일** (`%APPDATA%\pitwall\`): `app_settings.json`은 화면 설정만(토큰·포트 없음, 모르는 필드 보존). 예외 `server_exe`는 사용자가 넣고 앱은 읽기만(7.2). 그 밖 `pets/`, `logs/app.log`(1MB), `logs/update.log`·`uninstall.log`(256KB), 각 `.1` 하나. 앱은 `config.toml`의 `[notifications]`만 읽는다.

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
| POST | `/api/sessions` | `{ project_id, location, branch?, base?, worktree?, prompt?, resume? }`(4.6). `location` = `new_worktree`\|`existing_worktree`\|`main_folder` |
| POST | `/api/sessions/:id/stop` | owned만, observed 400 |
| DELETE | `/api/sessions/:id` | 끝난 세션·`stale` observed만(그 밖 400), 404, 204 + `session.removed` |
| PATCH | `/api/sessions/:id` | `{ name?: string\|null, group?: string\|null }`. 키 없음 = 그대로, `null` = 지움. 이름 40자·제어 문자 400, 그 프로젝트 그룹만. 전부 아니면 무. 200 + `Session`, `updated_at` 그대로. id 또는 tag |
| POST | `/api/sessions/:id/permission` | `{ request_id, decision: "allow"\|"deny", message? }`. 없거나 끝난 요청 404 |
| GET | `/api/sessions/resumable` | `[{ session_id, project_id, workspace, location, branch, started_at, last_at, last_status, name }]` |
| POST | `/api/sessions/resumable/:session_id/resume` | 201 + 세션. 형식 400, 목록에 없음 404, 살아 있는 같은 id 409, 폴더 400, 실행 실패 500 |
| DELETE | `/api/sessions/resumable/:session_id` | 그 id 기록 모두 지움. 형식 400, 404, 204 |
| POST | `/api/sessions/:id/adopt` | 끝난 observed → owned(`--resume`). 201. 형식·폴더 400, 없음·owned·미등록·대화 기록 없음 404, 안 끝남·동시 409, 500 |
| GET | `/api/history?project_id=&path=` | `[{ session_id, project_id, cwd, branch, title, first_prompt, last_at, resumable }]` 최근 순(M6.3-2). `project_id` 없음 = 전체, `path` = 그 worktree 안만. 모르는 프로젝트 404, 기록 폴더 없음 빈 목록 |
| POST | `/api/history/:session_id/resume` | `{ cwd }` → 201 + 세션. 형식·폴더 400, 기록에 없음 404, 살아 있는 같은 id·동시 409, 실행 실패 500 |

**메모리·git·파일·worktree**

| | 경로 | 요청 → 응답 |
|---|---|---|
| GET | `/api/projects/:id/memory` | `{ files: [{ path, content, hash }], skipped: [{ path, reason }] }`. `hash` = SHA-256 16진 |
| PUT | `/api/projects/:id/memory` | `{ path, content, base_hash }` → 200 `{ path, hash }`. 해시 다름 409 `{ error, current_hash }`, `base_hash: null`은 새 파일(있으면 409). 경로·텍스트 400, 404. 쓰기는 검사한 그 파일 핸들 하나로만 하고, 그 사이 링크로 바뀌면(Windows `FILE_FLAG_OPEN_REPARSE_POINT`, Unix `lstat`·(dev, inode) 비교) 400. 새 파일은 `create_new` |
| GET | `/api/projects/:id/git` | `{ branch, default_base, worktrees: [{ path, head, branch, detached, bare }], changed_files, recent_commits: [{ hash, short_hash, author, date, subject }] }`. git 아님 422. 2초 캐시, 세션 만들기·worktree 정리 때 비움 |
| GET | `/api/projects/:id/files?root=` | `{ root, files, truncated }`. `git ls-files -z --cached --others --exclude-standard`, 최대 20,000 |
| GET | `/api/projects/:id/files/content?root=&path=` | `{ path, content }` 또는 `{ path, skipped: "binary"\|"too_large" }`. 위반 400, 없음 404 |
| POST | `/api/projects/:id/worktrees/remove` | `{ path }` → `{ branch, branch_deleted }`. 끝나지 않은 세션·커밋 안 된 변경 409, 메인·bare·detached 400, 404, git 422 |
| GET | `/api/projects/:id/worktrees/cleanable` | `{ paths }`. 404, git 아님 422 |

- 경로 검사(`check_rel_path`, 메모리·파일 공용): 상대 경로 `/`. 메모리는 `CLAUDE.md`, `CLAUDE.local.md`, `.claude/` 아래(`.claude/worktrees/` 제외)만. 거부: 절대·드라이브 접두사, `.`/`..`, `\`, `:`, NUL, `.`·공백으로 끝남, 장치 이름. 링크를 풀어 다시 검사. 텍스트만(UTF-8, NUL 없음, 1 MiB 이하).
- 파일 API `root`는 그 프로젝트 `git worktree list`(bare 제외) 경로나 그 안. `.git` 조각·`check-ignore` 대상·root 밖 400.
- `POST /api/sessions`의 `resume: true`: id 없이 `claude --resume`, `new_worktree`나 `prompt`면 400. 복원 API는 WebSocket 이벤트를 보내지 않는다.

**서버·hook·유지보수**

| | 경로 | 요청 → 응답 |
|---|---|---|
| GET | `/api/health` | `{ pid, version }` |
| GET | `/api/status` | `{ pid, uptime_secs, sessions_live, sessions_ended, ptys_live, ptys_exited, ring_bytes }` |
| POST | `/hooks/:event` | `pitwall hook` 전용(4.4) |
| POST | `/statusline` | `{ session_id, used_percentage }` → 204 |
| GET | `/api/hooks/status` | `{ state: "installed"\|"missing"\|"outdated", settings_path }` |
| GET | `/api/hooks/preview` | `{ settings_path, changes: [{ event, command, action: "add"\|"update" }], diff, backup }` |
| POST | `/api/hooks/install` | `{ state, settings_path, changed, backup_path }`(백업 없으면 null) |
| POST | `/api/hooks/uninstall` | install과 같은 모양 |
| GET | `/api/maintenance/disk?days=1` | `{ days, items: [{ id, root, total_bytes, total_files, removable_bytes, removable_files, protected_files, by_days: [{ days, removable_bytes, removable_files, protected_files }] }] }`. `days`는 1/3/5(아니면 400), 작업 중 409 |
| POST | `/api/maintenance/disk/clean` | `{ ids, days }` → `{ removed_files, removed_bytes, skipped_in_use, skipped_protected }`. 대상은 서버가 다시 고른다 |

**연결된 계정·Jira** (외부 접속 규칙은 7.3)

| | 경로 | 요청 → 응답 |
|---|---|---|
| GET | `/api/accounts` | `{ github: null\|{ state: "not_installed"\|"logged_out"\|"hosts", hosts: [{host, login, ok}] }, accounts: [{ id, provider, kind?, base_url, email?, label?, allow_insecure, login?, verified_at?, status?, checked_at? }] }`. 캐시만, 토큰 없음 |
| POST | `/api/accounts/github/check` | `gh auth status --json hosts --active`(5초) |
| POST | `/api/accounts` | `{ provider: "gitlab"\|"jira", kind?: "cloud"\|"server", base_url, email?, token, label?, allow_insecure? }` → 201. 확인 실패 422 `{ error }`(저장 안 함), 주소 400 `invalid_url`\|`http_insecure` |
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
- `board.snapshot_begin` → 세션마다 `session.upserted` → `board.snapshot_end`: 연결 직후와 `Lagged` 때. 사이에 다른 이벤트는 끼지 않고, 클라이언트는 끝에서 목록을 통째로 바꾼다.
- `session.upserted` (세션 전체), `session.removed` `{ session_id }`
- `request.created` `{ session_id, request_id, tool_name, summary }` (보드에서 답할 수 있는 것만)
- `request.resolved` `{ session_id, request_id, resolution }`: `allow`, `deny`, `cleared`, `timed_out`
- `memory.changed` `{ project_id, path }`. `path`가 비었으면 어떤 파일인지 모른다(감시 대기열이 넘침): 목록을 다시 읽는다.
- `artifact.copied` `{ project_id, file, dir, dest, error? }` (`dir` = `build/libs`·`target`)
- `jira.notice` `{ notice: { site_id, kind: "assigned"|"mentioned", issue_key, summary, actor, excerpt?, url, key, at?, status? } }`. `status` = `{ name, category }`, `excerpt`는 댓글 앞 80자(로그 금지)
- `jira.unread` `{ count }`
- `pty.output` `{ session_id, data(base64), reset?, sizes? }`. `sizes`는 attach·`reset` 때만. `reset: true`면 화면과 보관 출력을 지우고 `data`부터 그린다.
- 출력 모아 보내기: 서버는 연결·터미널마다 못 보낸 출력을 모아, 그 연결의 보내기 큐(8개)에 자리가 날 때 메시지 하나로 보낸다. 이어지는 출력은 터미널마다 5ms에 한 번, 16KB를 넘으면 바로. 쉬다 온 첫 출력은 바로 보낸다. 못 보낸 출력이 256KB를 넘으면 버리고 링버퍼 전체를 `reset`으로 보낸다. 형식은 JSON + base64 그대로.

클라이언트 → 서버: `pty.input` `{ session_id, data }`, `pty.resize` `{ session_id, cols, rows }`, `pty.attach` `{ session_id }`, `pty.detach` `{ session_id }`(그 연결 출력 멈춤). 메시지 최대 8 MiB, 넘으면 연결을 닫는다.

세션 객체(`Session`): `id`, `project_id`(null = 미분류), `workspace`, `branch`, `origin`(observed | owned `{ tag }`), `status`, `current_activity`, `last_prompt`, `pending`(Permission `{ request_id?, tool_name, summary }` | Input `{ message }`, `request_id`가 없으면 보드에서 답할 수 없음), `name`, `group`, `context_percent`, `started_at`, `updated_at`. 클라이언트는 모르는 필드·상태값에 크래시하지 않는다.

---

## 7. 보안

1. `127.0.0.1`에만 바인딩한다. `0.0.0.0` 옵션은 없다. 설정 포트(`--port`·`config.toml`, 기본 7311) bind가 `AddrInUse`·`PermissionDenied`(10013)면 `127.0.0.1:0`으로 **한 번만** 다시 하고 실제 포트를 로그와 `runtime.json`에 쓴다.
2. 시작 때 256비트 랜덤 토큰. 클라이언트는 `runtime.json`에서 읽어 `Authorization: Bearer <token>`. 쿠키 없음. 토큰은 로그·콘솔에 내지 않는다. WebSocket은 `Sec-WebSocket-Protocol: pitwall, <token>`도 받는다(서버는 `pitwall` 선택). URL 쿼리로는 받지 않는다.
3. `Origin`이 있으면 `http://127.0.0.1:<port>`만, `Host`는 `127.0.0.1:<port>`만. `Origin`이 없으면 허용하되 토큰은 반드시 검사. API·hook·`/ws` 밖은 404.
4. 메모리 API는 등록된 프로젝트의 `CLAUDE.md`, `CLAUDE.local.md`, `.claude/**` 텍스트만. 파일 API는 읽기만, worktree 안·`.git` 밖·무시되지 않은 텍스트만. 경로·링크 탈출을 막는다. 파일 경로·내용은 로그에 남기지 않는다.
5. 서버 로그에 프롬프트 내용과 도구 입력을 기본으로 남기지 않는다.
6. 텔레메트리 없음.
7. 앱의 외부 접속은 업데이트뿐: 확인 `GET https://api.github.com/repos/lima1016/pitwall/releases/latest`(`User-Agent: pitwall-app`, 10초, 시작 5초 뒤·6시간마다, `update_check` 끄면 [지금 확인] 전에는 접속 없음)와, [업데이트]를 눌렀을 때 `pitwall-windows-x64.zip`·`.zip.sha256`·`.zip.sig` 내려받기. 세 `browser_download_url`이 정확히 `https://github.com/lima1016/pitwall/releases/download/<tag>/<자산 이름>`이어야 한다(리디렉션 허용). 토큰·사용자 정보를 보내지 않는다. 앱이 sha256과 zip 전체의 ed25519 서명을 확인한다(M6.8).
8. 연결된 계정의 외부 접속은 **서버**가 등록된 주소로만 한다(7.3). 앱은 `127.0.0.1`(과 7항)에만 접속한다.
9. 권한 요청에 사용자 응답 없이 `allow`를 보내는 경로는 어디에도(앱·CLI·알림·펫) 만들지 않는다.

### 7.1 Flutter 데스크톱 클라이언트 인증 (M5)
- 토큰: `<PITWALL_HOME>/runtime.json`(값이 있을 때), 아니면 `%USERPROFILE%\.pitwall\runtime.json`. 없거나 깨졌거나 `port`/`token`이 없으면 "서버가 실행 중이 아닙니다".
- 토큰은 메모리에만. 디스크·설정·클립보드에 쓰지 않고 로그·오류·화면·`toString`에 내지 않는다. 재연결마다 다시 읽는다.
- 주소는 `http://127.0.0.1:<port>`, `ws://127.0.0.1:<port>/ws`. `localhost` 안 씀. `Host`를 덮어쓰지 않고 `Origin`을 붙이지 않는다.
- REST·`/ws` 모두 `Authorization: Bearer`. `Sec-WebSocket-Protocol`에 토큰을 싣지 않는다. 가짜 `HttpServer` 테스트로 고정한다.
- 401·403이면 `runtime.json`을 다시 읽어 재시도. 응답 본문은 보이지 않는다.

### 7.2 앱이 서버를 띄우고 끌 때
- **살아 있음**: `GET /api/health`(그 토큰, 1.5초) 200이고 `pid`가 `runtime.json`과 같을 때만. 앱은 파일을 지우지 않는다.
- **실행 파일**: 앱 exe 폴더의 `pitwall.exe` → `app_settings.json`의 `server_exe` → `PATH`의 `pitwall.exe`. 절대 경로, 이름 정확히 `pitwall.exe`, 일반 파일. `PATH` 상대 항목은 건너뛴다.
- **실행**: `"<pitwall.exe>" serve --no-open`, detached(`DETACHED_PROCESS`), `runInShell: false`, 작업 폴더 exe 폴더, 환경 상속. 200ms마다 확인, 최대 15초. 연결 뒤 서버가 죽으면 다시 띄우지 않는다(재연결 3번 연속 실패 → "서버가 실행 중이 아닙니다").
- **끄기**: 이번 실행에서 자기가 띄운 서버만. health `pid`가 띄운 pid이고 런너 `processImageName {pid}`가 `pitwall.exe`일 때만 `Process.killPid`. 어긋나면 아무것도 죽이지 않는다.
- **세션 보호**: 살아 있는 owned 세션이 있거나 0개임을 확인할 수 없으면 사용자 확인 없이 끄지 않는다. 대기 중인 권한 요청은 결정 없이 터미널로 넘어간다.
- **자식 프로세스 창**: 서버·CLI는 자식 프로세스를 `pitwall_core::process::command`로만 만든다(Windows `CREATE_NO_WINDOW`). 앱은 콘솔 프로그램을 실행하지 않는다.

### 7.3 연결된 계정의 외부 접속 (M6.5, #37)
- **누가**: 서버(`pitwall-core::accounts`)만. GitHub은 `gh` CLI가 접속하고 pitwall은 GitHub 토큰을 갖지 않는다. GitLab·Jira는 ureq.
- **어디로**: 등록된 `base_url`의 호스트·포트뿐. 리디렉트를 따르지 않는다(`redirect`). `base_url`은 경로 허용, 끝 `/` 제거, 쿼리·프래그먼트 거절.
- **http**: 기본 거절(`http_insecure`). "암호화 안 된 연결 허용(사내망 전용)"을 체크했을 때만 저장하고 경고를 보인다.
- **TLS·프록시**: native-tls(SChannel, 시스템 인증서). `HTTPS_PROXY`/`HTTP_PROXY`/`NO_PROXY`. Windows 시스템 프록시는 읽지 않는다.
- **제한**: 연결 5초, 전체 10초, 응답 256 KiB, 동시 확인 4개, 같은 계정 확인은 합친다. 토큰을 바꾸면 그 전 결과는 버린다. 앱은 45초까지 기다린다.
- **토큰**: 요청 본문으로 한 번 받아 확인 → 자격 증명 관리자에 먼저 쓰고 성공하면 `accounts.json`에 넣는다. 확인할 때마다 읽어 요청 하나에만 쓴다. 로그·tracing·응답·오류에 넣지 않는다(`Secret`의 `Debug`는 `***`). 바꾸는 중 해제됐으면 방금 쓴 토큰을 지운다. 같은 계정은 `login`으로 판단. Windows가 아니면 `unsupported_os`.
- **확인 시점**: 계정 화면을 열 때(10분보다 오래된 것만), [다시 확인]·[추가]·[토큰 바꾸기]만. 시작·타이머·백그라운드 없음.

| provider | 요청 | 인증 | `login` / 표시 이름 |
|---|---|---|---|
| GitLab | `GET <base>/api/v4/user` | `PRIVATE-TOKEN: <token>` | `username` / 같음 |
| Jira Cloud | `GET <base>/rest/api/3/myself` | Basic `email:API 토큰` | `accountId` / `displayName` |
| Jira Server/DC | `GET <base>/rest/api/2/myself` | `Bearer <PAT>` (8.14+) | `name` / `displayName` |
| GitHub | `gh auth status --json hosts --active` (`--show-token` 절대 없음) | `gh` 로그인 | 호스트별 `login` |

- **오류 코드**: `unauthorized`(401/403), `unreachable`, `tls`, `not_found`(404), `redirect`, `http_insecure`, `unsupported_os`, `login_mismatch`, `other`. Jira는 `bad_request`(400), `jql`(400, `message`는 Jira 문구 첫 줄 200자), `needs_screen`(422), `unknown_result`(504), `too_many`(422), `no_active_sprint`(404). 없는 `:site` 404 `not_found`, Jira 401·403은 401, 그 밖 Jira·연결 오류 502.
- **주기 확인 예외** (Jira 알림, 유일한 주기 접속): Jira 계정 ≥1, 알림 켬, `/ws` 클라이언트 ≥1일 때만. 간격 1·5·15분(기본 5).
  - 사이트마다 할당 검색 1번(≤50, `expand=changelog`), 멘션 후보 검색 1번(≤20), 후보가 있으면 이슈마다 댓글 1번(≤10).
  - 시간 조건은 `-<분>m`(지난 확인 이후 + 1분 겹침). 429면 그 사이트는 두 주기 건너뛴다. 재시도 루프 없음.
  - Cloud `/rest/api/2/search/jql`, Server `/rest/api/2/search`, 댓글 `/rest/api/2/issue/{key}/comment?orderBy=-created`. 멘션 표기 `[~accountid:<id>]`(Server `[~<name>]`).
- **PR/MR·CI·이슈 (M6.5-2, M6.5-3)**: 크게 보기 탭을 열 때(같은 탭 1분 안엔 다시 안 묻음)·↻·새 세션 창 [이슈에서] 때만. 쓰기는 `git push`(사용자 git 인증, `--force` 없음)와 PR/MR 만들기뿐, 누를 때 한 번. 세부는 M6.5-3.
- **Jira 작업 공간 (M6.5-J2, J3)**: 사용자가 고르거나 누를 때만, 타이머 없음.
  - 값 목록·즐겨찾기 필터·보드는 사이트별 30분 메모리 캐시.
  - 쓰기는 상태 전환(`POST /issue/{key}/transitions`), 댓글(`POST /issue/{key}/comment`), 담당자 바꾸기뿐. 누를 때 한 번, 서버·앱 모두 재시도 없음(시간 초과 `unknown_result`). 본문 64 KiB 상한.
  - 멘션 조각은 서버가 `[~accountid:<id>]`/`[~<name>]`로 만든다. id는 `[A-Za-z0-9:._@-]{1,128}`만.
  - 댓글 본문·JQL은 로그에 남기지 않는다.
  - 검색: Cloud `/rest/api/2/search/jql`(nextPageToken, 전체 개수 없음), Server `/rest/api/2/search`(startAt, total). 멘션 후보 `/rest/api/2/user/viewissue/search`(Cloud `query`, Server `username`).

---

## 8. 화면 (UI)
- 앱은 자기 키보드 단축키를 두지 않는다. 키는 모두 터미널(Claude Code)로 간다. 터미널 입력을 돕는 키 매핑(복사·붙여넣기·`Alt+V`·`Shift+Enter`)은 코드에 정의한다. 이동은 버튼으로.
- UI 문구는 짧게. 설명 문장을 붙이지 않고, 기다리거나 실패할 때만 한 줄.
- 권한은 사용자가 [허용]을 눌렀을 때만 보낸다. 자동 포커스·자동 허용 없음. 알림·펫·인박스에는 응답 버튼이 없다.
- 지우기·중지 같은 되돌릴 수 없는 동작은 확인을 거친다.
- 알림은 세션이 `needs_permission`/`needs_input`으로 **바뀔 때** 한 번(그리고 완료로 바뀔 때). 알림 문구에 프롬프트·도구 입력·권한 요약을 넣지 않는다.
- 세션 이름은 탭·사이드바·카드·알림 모두 하나: 붙인 이름 → 브랜치 → 폴더 이름(id 안 붙임). 이름을 바꾸면 모두 바뀐다. 카드는 이름이 브랜치면 브랜치 줄을 뺀다.
- 상태는 색만으로 구분하지 않고 라벨을 같이 쓴다. 문구는 한국어·영어(`app/lib/i18n/`), CLI는 영어만.
- 화면 세부는 `app/` 코드와 테스트를 본다.

---

## 9. 마일스톤

끝난 것:
- **M0** 저장소 골격: Cargo workspace와 Windows·Linux CI(fmt, clippy, test).
- **M1** hook 수신 + 읽기 전용 보드: `init`, `hook`, 토큰·Origin 검사, 상태 머신, `session.*`.
- **M2** owned 세션(PTY): spawn, 링버퍼, `pty.*`, 다시 연결해도 화면 복원.
- **M3** 승인과 알림: `PermissionRequest` 대기, 50초 뒤 터미널로.
- **M4** 메모리와 git 패널: 편집(409 충돌 검사), `notify` 감시, git 요약.
- **M5** Flutter 데스크톱 앱: 공통 완료 기준 `flutter analyze` 경고 0, `flutter test`, `flutter build windows --release`. `web/`은 2026-12-02에 지웠다.
- **M5.1** 앱 뼈대·서버 연결·읽기 전용 보드: 재연결 백오프 0.5초부터 두 배, 최대 10초, 15초 ping.
- **M5.2** 터미널·크게 보기·권한 승인/거부: `PtyHub`(tag당 attach 한 번), 자동 허용 경로 없음(테스트).
- **M5.3** 사이드바: 프로젝트 추가·해제, 새 세션 창.
- **M5.4** 대시보드: `CustomPainter` 차트(내용은 M6.9).
- **M5.5** 분할 화면·메모리/Git 패널·exe 패키징.
- **M5.1+** 서버 자동 실행·종료(7.2), 알림, 펫.
- **M6** 에이전트 작업 흐름: 화면 읽기 판정·다른 에이전트·모바일·원격 서버는 하지 않는다.
- **M6.0** UI 개편: 상단 바가 제목 표시줄, 설정 창, 인박스, 글꼴 Pretendard·JetBrains Mono.
- **M6.1** 작업 = worktree: 기본 위치 새 worktree, worktree 정리(`git::remove_worktree`, force 없음, 합쳐진 브랜치만 `branch -d`), 빌드 결과(`.jar`·`.war`) 메인 복사(1초 확인, 한 방향, junction 없음).
- **M6.2** diff 리뷰 루프: 하지 않는다.
- **M6.3** 세션 복원: [이어서 하기] = 같은 위치에서 `claude --resume <session_id>`. 대상은 `last_status`가 `stopped`·`ended`가 아닌 기록 + 이번 실행의 `failed` owned, `prompted` 참, `session_id` 1~128자 `[A-Za-z0-9_-]`(첫 글자 영문·숫자), 살아 있는 같은 id 없음, 프로젝트 등록됨. `<projects>/*/<session_id>.jsonl`은 **있는지만** 보고, 폴더를 못 읽으면 빼지 않는다.
- **M6.3-2** 세션 기록(Orca "Agent Session History"식, CLAUDE.md 예외 3): pitwall 밖에서 시작한 세션도 오른쪽 패널 [기록] 탭에서 이어서 연다.
  - 읽기(`restore/history.rs`): 수정 시각 최근 300개 `<projects>/*/<id>.jsonl`. 파일 이름이 id(M6.3 형식). 앞부분(최대 1 MiB, 첫 프롬프트를 찾으면 멈춤)에서 `cwd`·`gitBranch`·첫 프롬프트, 뒤 64 KiB에서 제목(`customTitle` > `aiTitle`)과 마지막 `gitBranch`. 시각은 파일 수정 시각. 첫 프롬프트 = `type: "user"`, `isMeta`·`isSidechain` 아님, `origin.kind`가 있으면 `human`, 내용이 문자열이거나 `text` 조각(`tool_result`만이면 아님), `<`로 시작하지 않음. 공백을 한 칸으로 줄여 500자까지. 첫 프롬프트가 없으면 빼고, 못 읽는 줄·파일은 건너뛴다. (경로, 수정 시각, 크기)가 같으면 메모리 캐시를 쓴다.
  - 대상: 등록된 프로젝트 루트나 그 worktree 안의 `cwd`만, 살아 있는 같은 id는 뺀다. 범위 = worktree 하나 / 프로젝트 / 전체. [이어서 하기]는 `cwd`가 루트나 worktree와 같을 때만(`resumable`, 4.6 임의 폴더 실행 방지). 그 밖은 [명령 복사]만.
  - [이어서 하기] = 그 폴더에서 `claude --resume <id>`를 owned로(가져오기와 같은 경로), `sessions.json`에 `prompted: true`로 남긴다. 프롬프트는 로그에 남기지 않는다.
- **M6.4** pitwall CLI(4.7).
- **M6.5** 외부 작업 도구 연동(선택): 연결한 사용자는 이슈 → worktree 세션 → PR/MR 초안까지 앱 안에서. 연결하지 않으면 외부 요청 0번.
- **M6.5-1** 연결된 계정: `gh`(Enterprise 포함), GitLab·Jira(Cloud/Server·DC, Server는 PAT만) 토큰은 자격 증명 관리자(7.3).
- **M6.5-J1** Jira 알림: 새 할당·댓글 멘션(내 행동·설명 멘션 제외, 처음 연결 때 예전 일 제외, 2개 이상은 하나로 묶음).
- **M6.5-J2** Jira 작업 공간: 검색·JQL·상세·상태 바꾸기·댓글(@멘션), 50개씩, 화면이 열려 있을 때만.
- **M6.5-J3** Jira 쉽게 쓰기: 내 할 일·빠른 보기·`issue-<KEY>-…` 세션 연결·팀 현황(최대 500개, 5페이지)·담당자 바꾸기.
- **M6.6** 앱 안 업데이트와 이미지 붙여넣기: `Alt+V` → `\x1bv`, 파일 끌어다 놓기, 경로 Ctrl+클릭(고르기만). 버전 세 곳(`appVersion`, `app/pubspec.yaml`, `Cargo.toml`) 같음(테스트).
- **M6.7** 오래 켜 두기: 끝난 PTY 16개, 안 보이는 터미널 5초 뒤 `pty.detach`, 로그 회전.
- **M6.8** 회사 PC에서도 끝나는 업데이트: PowerShell 없음. 준비(zip 300MB 상한, sha256·ed25519 확인, `..`·절대 경로 항목 거부, `<dest>.update\new\`에 풀기)와 적용(`apply.exe update-apply --target <dest> --version X.Y.Z --lang ko|en`, 폴더 이름 바꾸기 두 번, 실패하면 되돌림) 분리. 기록에 경로·프롬프트·토큰 없음. install.ps1은 `.sha256`이 없으면 멈추고 pitwall 설치가 아닌 폴더는 건드리지 않는다.
- **M6.9** 대시보드 개편: 디스크 정리와 pitwall 상태(토큰·비용 없음). 누를 때만, 타이머·감시 없음, 한 번에 하나(409).
  - 항목: `claude_cache` = `~/.claude/{paste-cache, shell-snapshots, debug, image-cache, todos, statsig, logs}` 안 파일, `claude_checkpoints` = `file-history/<session_id>/` 안 파일, `claude_transcripts` = `projects/<프로젝트>/<session_id>.jsonl`과 같은 이름 폴더 안 파일, `temp` = `%TEMP%` 아래, `pitwall_backups` = `settings.json.pitwall-backup-*` 최근 3개 제외. `~/.claude`는 `CLAUDE_CONFIG_DIR` 우선.
  - 공식 문서("Cleaned up automatically")가 Claude Code가 스스로 지운다고 적은 폴더만. 이름·크기·수정 시각만 보고 내용은 읽지 않는다. `memory/`, `plans/`, `tasks/`, `uploads/`, `backups/`, `cache/`, `telemetry/`, `plugins/`, `settings.json`, `history.jsonl`, 로그인 정보는 건드리지 않는다.
  - 기간 1(기본)/3/5일. 보드의 끝나지 않은 세션·`sessions.json`의 id는 남긴다. 실패 파일은 건너뛴다. `%TEMP%`가 드라이브 루트·홈(상위)이거나 이름에 `temp`/`tmp`가 없으면 `root: null`. 링크·정션은 따라가지도 지우지도 않고, 지우기 직전 루트 아래인지 다시 확인한다. 폴더 자체는 지우지 않는다.
- **M6.10** 진행 창과 PowerShell 없는 제거: `pitwall uninstall-app`은 `pitwall.exe`·`pitwall_app.exe`가 함께 있는 폴더만 지우고 `~/.pitwall`, `%APPDATA%\pitwall`은 남긴다.
- **코드 서명**: Authenticode 없이 릴리스(SignPath 단계는 꺼 둠). zip은 ed25519 서명(비밀 `UPDATE_SIGNING_KEY`, 공개 키 `app/lib/update/signature.dart`·`.github/update-signing-key.pub.pem`).

남은 것:

### M6.5-2 이슈에서 시작 (#38)
- 프로젝트 저장소의 열린 이슈(GitHub `gh issue list`, GitLab `/projects/:id/issues`) → [시작] = 새 worktree + 브랜치 `issue-<번호>-<slug>`(Jira와 같은 slug 규칙), 첫 지시에 이슈 제목·본문. 프로젝트 ↔ 계정은 `origin` 호스트로 자동 연결. Jira는 Jira 화면의 [worktree에서 시작]이 있어 넣지 않는다.
- 화면(목업 `docs/mockups/github-pr.html` ⑤): 따로 화면 없이 **새 세션 창**에 [빈 작업 | 이슈에서] 세그먼트. [이슈에서]는 `origin` 호스트에 맞는 연결된 계정이 있을 때만.
- 거르기 칩 [나에게 할당](기본) [전체 열림], 번호·제목 찾기(받은 50개 안에서), ↻.
- 줄: 번호, 제목, 라벨, 경과·댓글 수. 그 이슈 브랜치(`issue-<번호>-…`)의 세션이 있으면 "세션 있음".
- 고르면 아래에 첫 지시 미리보기(고칠 수 있다): "GitHub 이슈 #<번호>를 해결해 줘: <제목>" + 본문 앞 1000자.
- 목록은 창을 열 때와 ↻ 때만 한 페이지(최대 50개).

### M6.5-3 PR/MR 초안과 CI (#39)
- worktree의 커밋으로 PR(GitHub)·MR(GitLab) 초안(제목·본문 미리보기 후 사용자가 보냄), 실패한 CI job 로그 끝부분을 에이전트에게 보내기(누를 때만). Jira는 해당 없음.
- 화면(목업 `docs/mockups/github-pr.html` ①~④): 크게 보기 **아래 정보 줄 오른쪽 끝**의 PR 칸. 세션 = worktree = 브랜치라 PR은 그 세션에 붙는다. `origin`이 연결된 GitHub·GitLab 계정의 호스트가 아니면 칸이 없다(요청 0번).
- **PR 없음**: 기본 브랜치가 아니고 기본 브랜치보다 앞선 커밋이 있으면 [PR 만들기](GitLab [MR 만들기]). 커밋이 없으면 없음.
- **초안 창**: 브랜치 → 대상 브랜치(기본 저장소 기본 브랜치, 고를 수 있음), 제목(`issue-<번호>-…`면 이슈 제목, 아니면 첫 커밋 제목), 본문(이슈 브랜치면 `Closes #<번호>` + 커밋 제목 목록), "초안으로"(기본 켬). 아래 줄 "커밋 N개 · 푸시 안 됨/됨". [푸시하고 올리기](푸시됐으면 [올리기]). 반드시 이 창을 거친다. 자동으로 만들거나 올리지 않는다.
- **푸시**: 버튼을 눌렀을 때만 서버가 그 worktree에서 `git push -u origin <브랜치>`를 한 번. 인증은 사용자 git 설정(자격 증명 관리자·`gh` 로그인) 그대로, pitwall은 토큰을 넣지 않는다. `--force`류 없음. 거절(원격이 앞섬)·인증 실패·push hook 실패면 창 안 한 줄, PR을 만들지 않고 다시 보내지 않는다.
- **PR 있음**: 칩 `#<번호>`, 초안이면 "초안", CI가 있으면 `CI` 상태(진행 중 / 통과 / 실패, 실패면 빨강). CI 없는 저장소(체크·파이프라인 0개)는 번호만. 닫힌·합쳐진 PR은 "합쳐짐"/"닫힘", [PR 만들기]는 다시 나오지 않는다.
- **새로 확인**: 그 탭을 열 때(같은 탭 1분 안엔 다시 안 묻음)와 칩 옆 ↻만. 타이머·자동 새로고침 없음(CI 진행 중이어도).
- **CI 실패 상자**: 실패 칩을 누르면 정보 줄 위에: PR 제목·번호·브랜치, ↻, [브라우저로 열기], job 목록(상태·이름·걸린 시간, 실패 먼저), 고른 실패 job의 로그 끝 80줄(4,000자까지, ANSI 제거), [세션에 보내기]. [세션에 보내기]는 그 세션 터미널에 "CI가 실패했어. 고쳐 줘 (<job 이름>)" + 로그를 붙여 넣고 Enter까지(이미지 붙여넣기와 같은 PTY 입력 경로). 누를 때만, 한 번.
- **요청** [확인 필요: 구현 전에 `gh` 매뉴얼·GitLab API 문서로 필드 이름을 다시 본다]:
  - GitHub은 `gh`만(7.3). PR 찾기 `gh pr list --head <브랜치> --state all --json number,title,state,isDraft,url --limit 1`, 만들기 `gh pr create --draft --base --head --title --body-file -`, 체크 `gh pr checks <번호> --json name,state,bucket,link`, 로그 `gh run view <run id> --log-failed`.
  - GitLab은 등록된 `base_url`로만. MR 찾기 `GET /projects/:id/merge_requests?source_branch=`, 만들기 `POST /projects/:id/merge_requests`(초안은 제목 앞 `Draft: `), 파이프라인 job `GET /projects/:id/pipelines/:pid/jobs`, 로그 `GET /projects/:id/jobs/:job_id/trace`(끝부분만). 프로젝트 `:id`는 `origin` 경로를 URL 인코딩.
- **제한**: 7.3 제한(연결 5초, 전체 10초, 256 KiB). 로그만 1 MiB까지 받아 끝 80줄만 남긴다. PR 본문·로그는 서버 로그에 남기지 않는다. 쓰기(푸시, PR/MR 만들기)는 누를 때 한 번, 재시도 없음(시간 초과면 "결과를 모름"으로 알리고 PR 찾기만 다시).
- **완료 기준**: 가짜 `gh`·가짜 GitLab으로 PR/MR 찾기·만들기·체크·로그 끝-끝, 연결 없음·`origin`이 다른 호스트면 요청 0번, 탭을 열지 않으면 요청 0번(테스트). CI 없는 저장소에서 칩에 번호만. 사용자 저장소 하나에서 초안 PR을 실제로 한 번 올려 본다(수동).

### M7 이후 (범위 밖)
- 배포 `npx pitwall-cli`, scoop, winget, Homebrew. 세션 기록 검색(공식 데이터만), macOS/Linux 앱.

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
| 2026-11-10 | Origin 없는 요청은 토큰만 검사 | 비브라우저 클라이언트, 브라우저는 Origin으로 막힘 |
| 2026-11-14 | 첫 지시는 `claude "<prompt>"` 인자 | PTY 입력 타이밍이 깨지기 쉽다 |
| 2026-12-04 | 첫 지시 앞에 `--`(`-`로 시작하는 지시를 거부하지 않음) | `--dangerously-skip-permissions` 같은 지시가 옵션으로 읽혔다 |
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
| 2026-11-30 | hook 설치는 미리 보기 → [추가]로만, `init.rs` 한 곳 | 사용자 설정을 확인 없이 안 씀 |
| 2026-11-30 | CLI에 권한 응답 없음, `send`는 `needs_permission` 거절 | 권한은 사람만 답한다 |
| 2026-11-30 | CLI 종료 코드 0~7 | 메시지 파싱 없이 분기 |
| 2026-11-30 | 문구 한국어·영어, CLI 영어 | 공개 저장소, 의존성 없음 |
| 2026-11-30 | M6에서 화면 읽기 판정·다른 에이전트·모바일 제외 | 핵심 집중 |
| 2026-12-01 | 앱 자체 단축키를 모두 없앰 | Claude Code 키와 겹침(사용자 결정) |
| 2026-12-01 | 트레이·전역 단축키·M6.2 diff 리뷰 안 함 | 안정성·경량화 |
| 2026-12-01 | 자동 포커스 없음, 긴 권한 요약은 [전체 보기] | 의도치 않은 허용 방지 |
| 2026-12-01 | 업데이트는 누를 때만, 자동 확인 끌 수 있음 | 세션이 끊김, 첫 외부 접속 |
| 2026-12-01 | 외부 연동은 서버만, 등록 주소만, 열거나 누를 때만 | 연동 없이도 핵심 동작, 주기 작업 없음 |
| 2026-12-01 | owned는 `--settings session-hooks.json`, 전역 hook 중복은 버림 | 전역 설정 안 바꾸고 권한 중복 방지 |
| 2026-12-01 | hook은 `bin/pitwall-hook.exe` 사본 실행 | 실행 중 exe 교체 충돌 |
| 2026-12-01 | `Stop`의 `background_tasks`면 `working` | 공식 필드 |
| 2026-12-01 | 지운 tag 64개 기억, `source = clear`면 다시 묶음 | 유령 observed, hook 순서 비보장 |
| 2026-12-01 | `last_prompt` 300자, 툴팁에만 | upsert 크기 |
| 2026-12-01 | PTY 입력 큐 256, 차면 버림 | 막힌 쓰기가 연결 전체를 멈춤 |
| 2026-12-01 | 오래 켜 두기 상한(PTY 16, observed 30, 5초 detach, 로그 1개 회전) | 끝없이 쌓임 |
| 2026-12-01 | 앱 성능 2차: 고리 시계 하나, `RepaintBoundary`로 영역 분리, 펫 그림 비트맵 굽기, 끈 펫은 메모리에 안 둠 | 펫이 터미널까지 다시 칠했다 |
| 2026-12-05 | 앱 성능 3차(#199): 고리는 창이 숨으면 바로·포커스 잃고 3초면 멈춤, 펫은 쉬는 상태 30초면 멈춤, 보드는 보이는 줄만 만듦, 터미널 크기는 100ms 모아 보냄 | 뒤에 있는 창이 CPU 6.6%를 씀 |
| 2026-12-05 | 서버 경량화(#199): 메모리 감시는 `.claude/worktrees` 빼고, 대기열 4096개 넘치면 프로젝트마다 빈 `path`로 다시 확인. 끝나지 않은 owned 세션이 없으면 빌드 결과 확인 건너뜀. 작업 스레드 2~4개 | worktree 빌드 이벤트가 쏟아짐, 28코어에서 스레드 38개 |
| 2026-12-05 | git 요약(#199): git 4번(`status --porcelain=v2 --branch`, `worktree list`, `log`, `for-each-ref`)을 동시에, 서버 2초 캐시 | 차례로 최대 9번, 패널이 프로젝트마다 읽음 |
| 2026-12-01 | [이어서 하기]는 `--resume <id>`(fork 없음), 제목 안 남김 | 프롬프트 저장 회피 |
| 2026-12-01 | 디스크 정리는 Claude Code가 지우는 폴더·%TEMP%·init 백업만, 세션 보호 | `claude purge`는 `memory/`까지 지움 |
| 2026-12-01 | 업데이트는 sha256 검증 후 폴더 이름 바꾸기, 실패하면 되돌림 | EDR, 중간 끊김 |
| 2026-12-01 | 코드 서명 없이 릴리스 | SignPath 거절 |
| 2026-12-01 | [파일] 탭 읽기 전용, `git ls-files`, [@ 넣기]는 Enter 없이 | 확인 없이 세션에 보내지 않음 |
| 2026-12-01 | worktree 정리는 `remove_worktree` 하나, 합쳐진 브랜치만 `-d` | 커밋 보호 |
| 2026-12-02 | 사용량 API·`usage.rs` 삭제 | 내부 형식 읽기 축소(사용자 결정) |
| 2026-12-02 | `web/` 삭제, 서버는 API·hook·`/ws`만, Host·Origin·토큰 검사 유지 | 클라이언트 하나 |
| 2026-12-02 | [이어서 하기]는 `.jsonl` 존재만 확인(못 찾으면 빼지 않음), 목록은 끊긴 세션과 `failed`만 | 사용자 결정(CLAUDE.md 예외 2), 끝내지 않은 일만 |
| 2026-12-02 | 끝난 observed만 [가져오기] | 한 대화를 두 프로세스가 쓰지 않게 |
| 2026-12-05 | 세션 기록: `.jsonl` 내용(id·폴더·브랜치·제목·첫 프롬프트)을 읽어 pitwall 밖 세션도 [이어서 하기], 등록된 프로젝트 안만, 메시지 수는 안 셈 | 사용자 결정(CLAUDE.md 예외 3, "Claude 기록 전체 (orca식 목록)"). 메시지 수는 파일 전체를 읽어야 해서 뺐다 |
| 2026-12-02 | Jira 알림만 주기 접속(`/ws` 있을 때만), 쓰기는 상태·댓글·담당자를 누를 때 한 번, 로고 안 씀 | webhook이 닿지 않음, 중복 댓글, 상표 지침 |
| 2026-12-02 | worktree [main에 합치기] 없앰, "정리 가능"은 잃을 게 없는 것만(날짜 안 봄) | PR과 git으로, 커밋 보호 |
| 2026-12-02 | [@ 넣기]는 첫 hook 전 막음 | 신뢰 메뉴를 응답 없이 고르게 됨 |
| 2026-12-02 | owned 환경에서 부모 세션 변수를 뺌 | 대화 기록이 저장되지 않았다 |
| 2026-12-02 | 컨텍스트는 statusLine으로 | hook에 없고 `.jsonl` 의존 회피 |
| 2026-12-02 | 링버퍼가 `sizes`·DEC 모드 기억 | 다시 붙은 화면 깨짐 |
| 2026-12-04 | `pty.output`은 JSON + base64 유지, 대신 서버가 출력을 모아 보낸다 | 측정상 바이너리 프레임 이득은 16ms 프레임에 약 1ms. 문제는 ConPTY 89바이트 조각마다 메시지를 만든 서버였다(CPU 52초 → 15초) |
| 2026-12-02 | 업데이트 준비·적용 분리, 미리 자동으로 받지 않음 | 원치 않는 때 세션 종료 |
| 2026-12-02 | 렌더러 Skia 고정 | 메모리·GPU. 유지 기간 [확인 필요] |
| 2026-12-03 | 브랜치 기본값은 서킷 이름, 기준 `origin/HEAD` 우선(fetch 없음) | 짧은 이름, 다른 브랜치 커밋 방지 |
| 2026-12-03 | 분할은 orca 방식, 배치는 프로젝트마다 저장 | 사용자 선택 |
| 2026-12-03 | 세션 이름·그룹은 서버에 | 사라진 세션 값이 쌓이지 않음 |
| 2026-12-05 | 세션 이름은 붙인 이름 → 브랜치 → 폴더, id 안 붙임 | orca 방식(사용자 선택). 탭·사이드바가 달랐고 바꾼 이름이 사이드바에 안 보였다 |
| 2026-12-04 | 그룹은 저장하지 않음, 늘 그룹 없이 시작 | 사용자 결정, 디스크 축소 |
| 2026-12-04 | 루프백 클라이언트는 프록시 무시 | 토큰·결정이 회사 프록시로 나갔다 |
| 2026-12-04 | hook은 서버 본문을 넘기지 않고 결정을 다시 만든다 | 영구 허용 필드 주입 방지 |
| 2026-12-04 | `hook`·`statusline`은 인자 오류도 exit 0 | exit 2는 "막기" |
| 2026-12-04 | `/ws` 없으면 권한 요청 바로 204 | 매 요청 50초 멈춤 |
| 2026-12-04 | git 명령 시간 제한 | blocking 스레드가 잡혔다 |
| 2026-12-04 | `server.lock` 독점 | 두 서버가 동시에 떴다 |
| 2026-12-04 | 재연결 3번 실패해도 서버를 다시 띄우지 않음 | 일부러 끈 서버 |
| 2026-12-04 | 한 번 누르기 시작은 메인 폴더 | worktree가 쌓였다 |
| 2026-12-05 | 메인 폴더 세션: 왼쪽 줄에 `메인` 배지, 오른쪽 worktree 패널 맨 위에 메인 폴더 줄(정리 없음, 모든 프로젝트 보기에서는 세션이 있을 때만) | 한 번 누르기 세션이 어디에도 안 보였다 (12-02 메인 줄 뺌을 되돌림) |
| 2026-12-05 | 한 번 누르기 시작은 다시 새 worktree(브랜치는 서버가 서킷 이름) | orca 방식(사용자 선택). 메인 폴더면 세션 이름이 모두 `main`이었다. 끝난 worktree는 정리로 지운다 |
| 2026-12-04 | 빌드 결과는 복사, junction 안 씀 | `worktree remove`가 메인 jar까지 지웠다 |
| 2026-12-04 | Ctrl+클릭 경로는 탐색기로 고르기만 | 터미널 출력은 믿을 수 없다 |
| 2026-12-04 | "이전 대화 열기"는 id 없는 `--resume` | 대화 기록 내용을 읽지 않음 |
| 2026-12-04 | PR은 정보 줄 PR 칸, 푸시는 누를 때만, CI는 열 때·↻만 | 주기 접속 없음 |
| 2026-12-04 | 릴리스 zip에 ed25519 서명 | `.sha256`만으로는 계정 탈취에 약함 |
| 2026-12-04 | install.ps1은 `.sha256` 없으면 멈춤, 남의 폴더 안 지움 | 검증 없는 설치·삭제 |
