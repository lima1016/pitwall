# M6.5-1 연결된 계정: GitHub·GitLab·Jira (#37)

작성 2026-12-01. 상태: 사용자 승인 대기. 승인되면 구현 첫 커밋에서 `docs/DESIGN.md` M6.5(범위를 GitLab·Jira로 넓힘)·7장(서버의 외부 접속 규칙, 4.4)·결정 기록을 이 문서에 맞춰 고친다.

## 1. 왜

- 사용자 요청: "37번 github 연결하는김에 jira랑 gitlab도 지원하게 해주자." 참고 대상은 Orca다. Orca는 사내망 Jira(Server/DC)까지 붙는다.
- 회사에서는 사내 GitLab·Jira를 쓰는 경우가 많다. 개인 프로젝트는 GitHub을 쓴다. 셋을 한 곳(설정 → 연결된 계정)에서 연결해 두면 #38(이슈에서 worktree 시작)과 #39(PR/MR 초안, CI 로그)를 그 위에 얹는다.
- 사용자 조건: "성능에 문제없게, pitwall이 버벅거리지 않게 메모리나 CPU를 항상 염두에 두고." M6.7의 원칙("지금 보는 것에 비례")을 그대로 따른다.

## 2. 목표 / 비목표 / 실패 조건

**목표 (이번 단계, #37)**
- 설정 → 연결된 계정에서 GitHub·GitLab·Jira를 연결하고, 상태를 보고, 연결을 해제한다.
- GitLab·Jira는 회사 자체 서버(사내망, 사설 인증서)도 된다.
- 연결하지 않은 사용자에게는 아무것도 달라지지 않는다(네트워크 요청 0, 추가 메모리 거의 0).

**비목표 (이번에 하지 않음)**
- 이슈 목록·검색·worktree 시작(#38), PR/MR 초안·CI 로그(#39). 이 문서 8장에 어떻게 얹을지만 적는다.
- OAuth 로그인, Bitbucket·Linear, `glab` CLI 사용, 백그라운드 동기화·알림.
- 웹(`web/`) 화면. 앱(`app/`)만 바꾼다.

**실패 조건 (동작해도 실패로 본다)**
- 토큰이 파일·로그·화면·API 응답·오류 메시지 어디에든 평문으로 남는다.
- 연결된 계정 때문에 앱이나 서버가 가만히 있을 때 CPU를 쓰거나(주기 요청, 타이머), 시작이 느려진다.
- 사내 서버가 느리거나 응답이 없을 때 앱 화면이 멈춘다.
- 사용자가 등록하지 않은 주소로 요청이 나간다.

## 3. 접근 방식 (사용자 선택: A)

| | 방식 | 장단점 |
|---|---|---|
| **A (선택)** | GitHub = 이미 로그인된 `gh` CLI. GitLab·Jira = 서버 주소 + 토큰을 직접 입력, Windows 자격 증명 관리자에 저장 | pitwall이 GitHub 토큰을 갖지 않는다. 사내 PC엔 `glab`이 없는 경우가 많아 토큰이 덜 막힌다. Orca와 같은 구성 |
| B | 셋 다 토큰 입력 | 방식은 하나지만 GitHub 토큰까지 pitwall이 보관해야 한다 |
| C | 셋 다 CLI | 토큰 보관 0. 하지만 Jira 공식 CLI가 없고 사내 PC에 CLI 설치가 어렵다 |

## 4. 구조

```
앱(설정 창) ──REST(127.0.0.1, Bearer)──▶ 서버(pitwall-cli/server/accounts API)
                                           │
                                           ▼
                              pitwall-core::accounts
                              ├─ store: accounts.json(비밀 아님) + SecretStore(자격 증명 관리자)
                              ├─ github: `gh` 하위 프로세스
                              └─ gitlab / jira: ureq HTTPS 클라이언트
```

- 외부 요청은 **서버(Rust)만** 한다. 앱은 지금처럼 `127.0.0.1`에만 붙는다 (CLAUDE.md 앱 규칙 유지).
- `pitwall-core::accounts`는 axum·HTTP 서버 타입에 의존하지 않는다 (구조 규칙). 외부 HTTP 클라이언트(ureq)는 core에 둔다. [빌더 판단: ureq를 core 의존성으로 옮기는 게 어색하면 `HttpGet` trait을 core에 두고 구현을 cli에 둬도 된다]

### 4.1 저장

- `<pitwall_home>/accounts.json`: 비밀이 아닌 것만. `[{ id, provider: "gitlab"|"jira", kind: "cloud"|"server"(jira만), base_url, email?(jira cloud), label, login?(확인된 사용자 이름), verified_at? }]`. 원자적 쓰기(임시 파일 → rename). 깨졌으면 `.bak`로 옮기고 빈 목록(세션 복원 `sessions.json`과 같은 규칙).
- 토큰: `SecretStore` trait. Windows 구현은 자격 증명 관리자(대상 이름 `pitwall:account:<id>`), `keyring` 크레이트의 Windows 백엔드 [확인 필요: 크레이트 버전·feature 이름, 의존성 크기]. 그 밖의 OS는 "지원 안 함" 오류(앱은 Windows 전용). 테스트는 메모리 구현.
- GitHub은 저장하는 것이 없다. `gh`가 자기 로그인을 관리한다.
- id는 UUID. 같은 provider·base_url·login 조합이 이미 있으면 새로 만들지 않고 토큰만 바꾼다.

### 4.2 API (서버, 기존 토큰 인증 그대로)

| 메서드 | 경로 | 내용 |
|---|---|---|
| GET | `/api/accounts` | 목록(토큰 없음) + GitHub 상태. 외부 요청 없음: GitHub 상태는 캐시만 돌려준다(없으면 `unknown`) |
| POST | `/api/accounts/github/check` | `gh` 존재·로그인 상태를 지금 확인(최대 5초). 결과 캐시 |
| POST | `/api/accounts` | `{ provider, kind?, base_url, email?, token, label? }` → 주소 정규화 → 토큰으로 "나" 조회 → 성공하면 저장. 실패하면 아무것도 저장하지 않고 오류 종류를 돌려준다 |
| POST | `/api/accounts/:id/check` | 저장된 토큰으로 다시 확인 |
| PUT | `/api/accounts/:id/token` | `{ token }` 토큰만 바꾼다. 새 토큰으로 "나"를 조회해 `login`이 기존과 같을 때만 저장, 다르면 `login_mismatch`(아무것도 바꾸지 않음) |
| DELETE | `/api/accounts/:id` | 자격 증명과 목록에서 지운다 |

- 요청 본문의 `token`은 받은 즉시 쓰고 버린다. 로그·tracing 필드·오류 문자열에 넣지 않는다. 응답 어디에도 넣지 않는다. 직렬화 타입에서 토큰은 `Deserialize`만, `Debug`는 `***`로 가린 newtype.
- 오류 종류(앱이 문구를 고른다): `unauthorized`(401/403), `unreachable`(DNS·접속 거부·시간 초과), `tls`(인증서 검증 실패), `not_found`(주소는 닿는데 API가 없음: 주소 경로 오타), `http_insecure`(아래 4.4), `unsupported_os`, `login_mismatch`, `other`(상태 코드만).

### 4.3 확인 요청 (provider별 "나" 조회)

| provider | 요청 | 인증 헤더 |
|---|---|---|
| GitLab | `GET <base>/api/v4/user` | `PRIVATE-TOKEN: <token>` |
| Jira Cloud | `GET <base>/rest/api/3/myself` | Basic `email:token` |
| Jira Server/DC | `GET <base>/rest/api/2/myself` | `Bearer <token>` (PAT) |
| GitHub | `gh auth status`로 로그인된 호스트 목록(github.com과 회사 GitHub Enterprise 모두), 호스트마다 로그인 이름 | `gh`가 처리 |

[확인 필요: 각 엔드포인트·헤더를 공식 문서(GitLab REST `/user`, Jira Cloud REST v3 `myself`, Jira DC PAT Bearer)로 확인하고 DESIGN.md에 출처를 적는다. `gh` 명령은 `gh auth status --help`로 확인한다.]

- Jira Server의 "아이디/비밀번호(Basic)"는 이번에 넣지 않는다. PAT(Jira 8.14+)만 받는다. [빌더 판단 아님: 사용자에게 알린다]
- `base_url`은 경로를 포함할 수 있다(`https://corp.example/jira`). 끝 `/`는 지운다.

### 4.4 네트워크·보안 규칙 (DESIGN.md 7장에 새 항목)

- 요청 대상은 사용자가 등록한 `base_url`의 호스트·포트뿐이다. 리디렉트는 따라가지 않는다(다른 호스트로 토큰이 새지 않게). 3xx는 `other`로 보이고 "주소를 최종 주소로 바꿔 보세요"를 안내한다.
- `https`가 기본이다. `http://`는 거절(`http_insecure`)하고, 사용자가 추가 대화상자에서 "암호화 안 된 연결 허용(사내망 전용)"을 직접 체크했을 때만 저장한다. 목록에 경고 표시를 남긴다.
- 인증서: Windows 인증서 저장소를 쓴다(회사가 배포한 사설 루트 인증서가 그대로 통하도록). ureq의 `native-tls`(SChannel) 또는 `rustls` + `rustls-platform-verifier` 중 하나 [확인 필요: ureq 3에서 쓸 feature와 바이너리 크기 차이. 둘 다 Windows 저장소를 쓰면 작은 쪽].
- 프록시: `HTTPS_PROXY`/`HTTP_PROXY`/`NO_PROXY` 환경 변수를 따른다 [확인 필요: ureq 3의 환경 변수 프록시 지원 방식]. 시스템(WinINET) 프록시 설정 자동 읽기는 하지 않는다.
- 응답 본문은 최대 256KB까지만 읽는다. 넘으면 `other`.

## 5. 성능·자원 규칙 (사용자 조건)

- **시작 비용 0에 가깝게**: 서버 시작 때 `accounts.json`(수 KB)만 읽는다. 자격 증명 관리자·`gh`·네트워크는 건드리지 않는다. 연결이 하나도 없으면 파일도 없다.
- **주기 작업 없음**: 타이머·폴링·백그라운드 재확인이 없다. 확인은 사용자가 설정의 연결된 계정 화면을 열 때 한 번(마지막 확인이 10분보다 오래됐을 때만), 또는 [다시 확인]을 누를 때만 한다.
- **멈추지 않게**: 외부 요청과 `gh` 실행은 `spawn_blocking`에서 하고, 연결 시간 5초·전체 10초 제한. 동시에 도는 확인은 최대 4개(세마포어). 같은 계정 확인이 이미 돌고 있으면 새로 띄우지 않고 그 결과를 기다린다.
- **메모리**: 토큰은 요청 하나 동안만 메모리에 있다(자격 증명 관리자에서 읽고 → 헤더 → 버림). 캐시는 계정마다 상태 한 줄(`ok|오류 종류`, `login`, 시각)뿐. HTTP 에이전트는 확인할 때 만들고 버린다(연결 풀을 상주시키지 않는다). [빌더 판단: #38에서 요청이 잦아지면 에이전트 재사용을 다시 본다]
- **앱**: 연결된 계정 화면은 열려 있을 때만 상태를 들고 있다. 닫으면 버린다. 확인 중에는 카드 안에 작은 진행 표시만, 화면 전체를 막지 않는다. 보드·사이드바 빌드에 영향 없음(별도 `ChangeNotifier`, `BoardController`에 넣지 않는다).
- **의존성**: 새 크레이트는 자격 증명 관리자용 하나와 TLS feature만. Flutter 쪽 새 패키지 없음.
- **`pitwall hook` 비용**: hook도 같은 `pitwall.exe`라 TLS 코드가 들어가면 실행 파일이 커진다. TLS·자격 증명 코드는 계정 확인 경로에서만 불리고 hook 경로에서는 초기화되지 않는다. 계획 첫 단계에서 바꾸기 전후 `pitwall.exe` 크기와 `pitwall hook` 실행 시간(서버 없는 경우 100회 평균)을 재서 13장에 남긴다. 기준: hook 실행 시간 증가 5ms 이하. 넘으면 TLS를 feature로 떼어 낼지 사용자와 다시 본다.
- **테스트로 고정**: 연결이 없으면 서버 시작 시 외부 요청·`gh` 실행이 0번(가짜 runner로 호출 수 세기), 응답이 없는 가짜 서버에 10초 안에 `unreachable`, 256KB 상한.

## 6. 화면 (설정 → 연결된 계정)

```
연결된 계정
┌ GitHub ─────────────────────────────────────────┐
│ ● @octocat (github.com)             [다시 확인] │   gh 로그인 사용. pitwall은 토큰을 보관하지 않음
│   gh가 없으면: "GitHub CLI(gh)를 설치하고 `gh auth login`을 실행하세요" [설치 안내 열기]
│   로그인 안 됨: "`gh auth login`을 실행한 뒤 [다시 확인]"
└─────────────────────────────────────────────────┘
┌ GitLab ─────────────────────────── [+ 추가] ────┐
│ ● gitlab.corp.example  @kim         [다시 확인] [연결 해제] │
│ ⚠ git.dev.local (암호화 안 됨)  토큰 만료         [다시 확인] [연결 해제] │
└─────────────────────────────────────────────────┘
┌ Jira ───────────────────────────── [+ 추가] ────┐
│ ● jira.corp.example (Server)  kim   ...          │
└─────────────────────────────────────────────────┘
```

- [+ 추가] 대화상자: GitLab = 주소, 토큰(가림), 이름(선택). Jira = Cloud/Server 선택 → 주소, (Cloud) 이메일, 토큰. "토큰 만드는 곳" 링크(주소를 넣으면 `<base>/-/user_settings/personal_access_tokens` 등으로 채움) [확인 필요: 각 경로]. [연결]을 누르면 확인 요청 → 성공하면 닫고 목록에 추가, 실패하면 오류 문구를 대화상자 안에 보이고 입력은 유지(토큰 칸은 비운다).
- 권장 토큰 권한 안내: GitLab `read_api`(이번 단계), #39에서 `api`가 필요해지면 그때 다시 안내. Jira는 읽기.
- GitHub 카드는 `gh`에 로그인된 호스트마다 한 줄(github.com, 회사 GHES). pitwall에서 호스트를 추가하지 않는다(`gh auth login --hostname <호스트>` 안내).
- 토큰이 만료되면 카드에 [토큰 바꾸기]: 토큰 칸만 있는 작은 대화상자 → `PUT /api/accounts/:id/token`.
- [연결 해제]는 확인창 하나. 해제하면 자격 증명도 지운다.
- 문구는 `app/lib/i18n`(ko/en)에. 오류 종류 → 문구 매핑: `unreachable` "서버에 닿지 않습니다. 사내망·VPN 연결을 확인하세요", `tls` "인증서를 믿을 수 없습니다. 회사 인증서가 이 PC에 설치돼 있는지 확인하세요", `unauthorized` "토큰이 틀렸거나 만료됐습니다" 등.

## 7. 테스트

- core: 주소 정규화, http 거절/허용, 리디렉트 거절, 오류 분류(가짜 HTTP 서버: 401, 404, 무응답, 큰 본문), 메모리 SecretStore로 추가·덮어쓰기·해제, `accounts.json` 깨짐 복구, 토큰이 `Debug`·오류 문자열에 안 나옴.
- GitHub: `gh` 실행을 trait으로 감싸 가짜 runner로 "없음/로그인 안 됨/로그인됨" 분류. 실제 `gh`는 테스트에서 실행하지 않는다.
- server: 라우트 끝-끝(토큰 없는 요청 401, 응답 JSON에 token 키 없음).
- app: API 타입 파싱, 연결된 계정 화면 위젯 테스트(세 상태, 추가 실패 시 토큰 칸 비움).
- 수동: 이 PC의 `gh` 로그인으로 GitHub 카드 확인. GitLab은 gitlab.com 개인 토큰으로, Jira는 사용자가 가진 사이트로 확인(사용자에게 부탁).

## 8. 다음 단계에 얹는 방법 (이번 범위 아님, 방향만)

- 프로젝트 ↔ 계정 연결: 프로젝트의 `git remote get-url origin` 호스트가 등록된 GitLab `base_url` 호스트나 `gh`의 호스트와 같으면 자동으로 묶는다. Jira는 저장소와 무관하므로 프로젝트 설정에서 "Jira 프로젝트 키"를 고른다.
- #38 이슈 → worktree: GitHub(`gh issue list`), GitLab(`/projects/:id/issues`), Jira(JQL 검색). 화면을 열 때만 한 페이지(최대 50개) 가져온다.
- #39 PR/MR 초안·CI 로그: GitHub(`gh pr create --draft`, `gh run view --log-failed`), GitLab(MR API, job trace 끝부분). Jira 해당 없음.

## 9. 작성자가 정한 것 (사용자 확인용)

- GitHub Enterprise: `gh`에 로그인된 호스트는 모두 보여 준다(추가 비용은 `gh auth status` 한 번).
- 토큰 바꾸기는 같은 사용자 토큰만 받는다. 다른 사용자면 연결 해제 후 새로 추가.
- Jira Server는 PAT만(아이디·비밀번호 로그인 없음).
- `http://`는 기본 거절, 사용자가 체크하면 허용하고 경고 표시.
- 상태 확인은 화면을 열 때(10분 지났을 때만)·버튼을 누를 때만.

## 10. 남은 결정 (빌더 몫)

- `keyring` 대신 `windows` 크레이트의 `CredWriteW`를 직접 부를지(의존성 크기 비교 후).
- ureq TLS 백엔드 선택(4.4의 조건: Windows 인증서 저장소 사용, 작은 쪽).
- 앱 대화상자 세부 레이아웃은 기존 설정 창 카드 스타일을 따른다.
