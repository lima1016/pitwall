# M6.5-1 연결된 계정 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 설정 → 연결된 계정에서 GitHub(`gh`)·GitLab·Jira(Cloud/Server)를 연결·확인·해제한다.

**Architecture:** `pitwall-core::accounts`가 저장(`accounts.json` + 자격 증명 관리자), 확인(GitLab·Jira는 ureq HTTPS, GitHub은 `gh` 하위 프로세스)을 맡는다. 서버 `server/accounts.rs`가 REST와 캐시·동시 실행 제한을 맡고, 앱은 설정 창에서 이 API만 부른다.

**Tech Stack:** Rust(axum, ureq 3 `native-tls-no-default`, windows-sys `Win32_Security_Credentials`), Flutter(Windows).

**Spec:** `docs/superpowers/specs/2026-12-01-m6-5-connected-accounts-design.md`

## Global Constraints

- 토큰은 파일·로그·tracing·API 응답·오류 문자열에 나오지 않는다. 토큰 타입 `Secret`의 `Debug`는 `Secret(***)`.
- 서버 시작 시 외부 요청·`gh` 실행·자격 증명 읽기 0번. 타이머·폴링 없음.
- 외부 요청: 연결 5초, 전체 10초, 리디렉트 0, 응답 본문 최대 256 KiB, 동시 확인 최대 4개, 같은 계정 확인 중복 없음.
- `http://`는 `allow_insecure: true`일 때만. 요청 대상은 등록된 `base_url` 호스트뿐.
- 프록시는 `HTTPS_PROXY`/`HTTP_PROXY`/`NO_PROXY`(ureq `Proxy::try_from_env`). 인증서는 Windows 저장소(native-tls, SChannel).
- 자격 증명 대상 이름 `pitwall:account:<uuid>`. 비 Windows는 `SecretError::Unsupported`.
- 상태 캐시 신선도 10분. GitHub `gh` 실행은 `gh auth status --json hosts --active`(절대 `--show-token` 없이), 5초 제한.
- `pitwall-core`는 axum에 의존하지 않는다. 앱은 `127.0.0.1`만. 새 Flutter 패키지 없음.
- hook 실행 시간 증가 5ms 이하(Task 8에서 측정).

## Review Focus

- `base_url` 끝 `/`·경로 포함(`https://corp/jira/`) → 정규화 후 `https://corp/jira` + API 경로. Task 2 테스트 `normalizes_base_url`.
- 응답 없는 사내 서버 → 10초 안에 `unreachable`, 다른 확인은 계속 돈다. Task 3 `silent_server_times_out_as_unreachable`.
- 302로 SSO 로그인 페이지로 보내는 서버 → 따라가지 않고 `redirect`. Task 3 `redirect_is_not_followed`.
- 같은 계정을 두 번 추가 → 새 항목 없이 토큰만 바뀜. Task 2 `same_account_updates_in_place`.
- 깨진 `accounts.json` → `.bak`로 옮기고 빈 목록, 서버는 뜬다. Task 2 `broken_file_is_backed_up`.

---

### Task 1: DESIGN.md를 설계에 맞춘다

**Files:** Modify `docs/DESIGN.md` (M6.5 항목, 6.1 API 표, 7장 새 항목 "7.3 연결된 계정의 외부 접속", 13장 결정 기록, 5장 저장 파일 목록에 `accounts.json`), `CLAUDE.md` 구조 규칙의 앱 외부 접속 예외 문장 옆에 "서버는 연결된 계정 주소로만 외부 요청(DESIGN.md 7.3)" 한 줄.

- [ ] M6.5 첫 항목을 "연결된 계정(#37): GitHub(`gh`)·GitLab·Jira" 로 바꾸고 spec 4~6장 요약 + 완료 기준(연결·확인·해제, 연결 없으면 요청 0).
- [ ] 7.3: spec 4.4 전체를 옮긴다(엔드포인트 표 4.3 포함, 출처: GitLab REST `GET /user`, Jira Cloud REST v3 `GET /rest/api/3/myself`, Jira DC `GET /rest/api/2/myself` + PAT Bearer(Jira 8.14+), `gh auth status --json hosts`).
- [ ] 결정 기록 한 줄: 접근 A 선택 이유, 사용자 원문("성능에 문제없게 … 메모리나 cpu도 항상 염두").
- [ ] 커밋 `docs(design): M6.5 연결된 계정을 GitHub·GitLab·Jira로 넓히고 외부 접속 규칙을 적는다`

### Task 2: core 저장소 (`accounts.json` + 비밀 저장)

**Files:** Create `crates/pitwall-core/src/accounts/mod.rs`, `accounts/store.rs`, `accounts/secret.rs`; Modify `crates/pitwall-core/src/lib.rs`, `crates/pitwall-core/Cargo.toml`(`[target.'cfg(windows)'.dependencies] windows-sys = { version = "0.61", features = ["Win32_Security_Credentials", "Win32_Foundation"] }`).

**Interfaces (Produces):**
- `pub enum Provider { Gitlab, Jira }` (serde `"gitlab"|"jira"`), `pub enum JiraKind { Cloud, Server }`.
- `pub struct Account { id: Uuid, provider: Provider, kind: Option<JiraKind>, base_url: String, email: Option<String>, label: Option<String>, allow_insecure: bool, login: Option<String>, verified_at: Option<DateTime<Utc>> }` (Serialize/Deserialize/Clone).
- `pub struct Secret(String)`: `Secret::new(String)`, `expose(&self) -> &str`, `Debug` → `Secret(***)`, `Deserialize` 투명, `Serialize` 없음.
- `pub trait SecretStore: Send + Sync { fn get(&self, id: Uuid) -> Result<Option<Secret>, SecretError>; fn set(&self, id: Uuid, s: &Secret) -> Result<(), SecretError>; fn delete(&self, id: Uuid) -> Result<(), SecretError>; }`, `pub struct MemorySecrets`(테스트·비 Windows 테스트용), `pub struct WindowsCredentials`(cfg(windows), CredReadW/CredWriteW/CredDeleteW, `CRED_TYPE_GENERIC`, `CRED_PERSIST_LOCAL_MACHINE`, 대상 `pitwall:account:<id>`), `pub fn system_secrets() -> Arc<dyn SecretStore>`(Windows는 `WindowsCredentials`, 그 밖은 늘 `Unsupported`를 내는 구현).
- `pub enum SecretError { Unsupported, Os(String) }` (thiserror; 메시지에 비밀 없음).
- `pub fn normalize_base_url(raw: &str, allow_insecure: bool) -> Result<String, UrlError>`; `UrlError { Invalid, Insecure }`.
- `pub struct AccountStore { path: PathBuf }`: `load(&self) -> Vec<Account>`, `save(&self, &[Account]) -> io::Result<()>` (임시 파일 → rename, 빈 목록이면 파일 삭제), `pub fn accounts_path() -> PathBuf` = `paths::pitwall_home().join("accounts.json")`.
- `pub fn upsert(list: &mut Vec<Account>, new: Account) -> Uuid`: provider·base_url·login이 같은 항목이 있으면 그 id를 돌려주고 메타만 갱신.

- [ ] 실패하는 테스트: `normalizes_base_url`(`"https://corp/jira/"`→`"https://corp/jira"`, `"corp"`→`Invalid`, `"http://x"`+false→`Insecure`, +true→`"http://x"`, 쿼리·프래그먼트 있으면 `Invalid`), `secret_debug_is_masked`(`format!("{:?}", Secret::new("abc".into()))`에 `abc` 없음), `same_account_updates_in_place`, `broken_file_is_backed_up`(`{`만 쓴 파일 → `load()` 빈 목록 + `accounts.json.bak` 존재), `save_then_load_roundtrip`, `memory_secrets_set_get_delete`, `#[cfg(windows)] windows_credentials_roundtrip`(대상 id 무작위, 끝에 delete; 실제 사용자 자격 증명을 건드리지 않게 테스트 전용 접두사 `pitwall-test:` — `WindowsCredentials::with_prefix`).
- [ ] `cargo test -p pitwall-core accounts` 실패 확인 → 구현 → 통과.
- [ ] 커밋 `feat(core): 연결된 계정 목록과 자격 증명 저장을 둔다`

### Task 3: core HTTP 확인 (GitLab·Jira)

**Files:** Create `crates/pitwall-core/src/accounts/probe.rs`; Modify `crates/pitwall-core/Cargo.toml`(`ureq = { version = "3.5.1", default-features = false, features = ["native-tls-no-default"] }`).

**Interfaces (Produces):**
- `pub enum CheckError { Unauthorized, Unreachable, Tls, NotFound, Redirect, Insecure, Unsupported, LoginMismatch, Other(u16) }` + `pub fn code(&self) -> &'static str` (`"unauthorized"|"unreachable"|"tls"|"not_found"|"redirect"|"http_insecure"|"unsupported_os"|"login_mismatch"|"other"`).
- `pub fn verify(account: &Account, secret: &Secret) -> Result<String /*login*/, CheckError>`: 엔드포인트·헤더는 spec 4.3 표. 로그인 이름: GitLab `username`, Jira Cloud `displayName`(없으면 `accountId`), Jira Server `name`.
- 내부 `fn agent() -> ureq::Agent`: `timeout_connect 5s`, `timeout_global 10s`, `max_redirects 0`, `http_status_as_error false`, `proxy Proxy::try_from_env()`, TLS `TlsProvider::NativeTls` + `RootCerts::PlatformVerifier`. 본문 `with_config().limit(256 * 1024)`.

- [ ] 실패하는 테스트(로컬 `std::net::TcpListener`로 만든 가짜 HTTP 서버, `http://127.0.0.1:<port>` + `allow_insecure: true`): `gitlab_ok_returns_username`(요청 헤더에 `PRIVATE-TOKEN: t` 확인), `jira_cloud_uses_basic_auth`(`Authorization: Basic base64("me@x:t")`), `jira_server_uses_bearer`, `status_401_is_unauthorized`, `status_404_is_not_found`, `redirect_is_not_followed`(302 → `Redirect`), `silent_server_times_out_as_unreachable`(받고 응답 안 함 → 11초 안에 `Unreachable`), `closed_port_is_unreachable`, `huge_body_is_other`(300 KiB → `Other`), `error_text_has_no_token`(모든 실패의 `Debug`/`Display`에 토큰 문자열 없음).
- [ ] 실패 확인 → 구현 → 통과. ubuntu CI에서도 빌드되는지 `cargo build -p pitwall-core` (native-tls는 Linux에서 openssl).
- [ ] 커밋 `feat(core): GitLab·Jira 토큰을 사용자 조회로 확인한다`

### Task 4: core GitHub(`gh`) 상태

**Files:** Create `crates/pitwall-core/src/accounts/github.rs`.

**Interfaces (Produces):**
- `pub enum GhStatus { NotInstalled, LoggedOut, Hosts(Vec<GhHost>) }`, `pub struct GhHost { host: String, login: String, ok: bool }` (Serialize).
- `pub trait GhRunner: Send + Sync { fn auth_status(&self) -> Result<Option<String /*stdout*/>, ()> }` — `Ok(None)` = `gh` 없음. `pub struct SystemGh` (PATH에서 `gh` 찾기는 `pitwall_core::process`의 기존 PATH/PATHEXT 탐색 재사용, `gh auth status --json hosts --active`, 5초 넘으면 kill → `Err`).
- `pub fn github_status(r: &dyn GhRunner) -> GhStatus`: JSON `hosts.<host>[].{state, login}` → `state == "success"`면 `ok`. 호스트 0개면 `LoggedOut`.

- [ ] 실패하는 테스트(가짜 runner): `no_gh_is_not_installed`, `empty_hosts_is_logged_out`, `parses_hosts_and_logins`(github.com + `ghe.corp` 두 호스트, 하나는 `state: "error"` → `ok: false`), `garbage_output_is_logged_out`.
- [ ] 실패 확인 → 구현 → 통과 → 커밋 `feat(core): gh 로그인 상태로 GitHub 연결을 읽는다`

### Task 5: 서버 서비스 (캐시·동시 제한·중복 방지)

**Files:** Create `crates/pitwall-cli/src/server/accounts.rs`; Modify `crates/pitwall-cli/src/server/mod.rs`(`AppState.accounts: Arc<accounts::Accounts>`, 라우트).

**Interfaces (Produces):**
- `pub struct Accounts { store: AccountStore, secrets: Arc<dyn SecretStore>, gh: Arc<dyn GhRunner>, verify: Arc<dyn Fn(&Account,&Secret)->Result<String,CheckError> + Send + Sync>, list: Mutex<Vec<Account>>, status: Mutex<HashMap<Uuid, Cached>>, gh_cache: Mutex<Option<(Instant, GhStatus)>>, gate: Semaphore(4), inflight: Mutex<HashMap<Uuid, Shared<…>>> }`. `Accounts::new(store, secrets, gh)`는 `store.load()`만 한다. 테스트용 `Accounts::with_verify(...)`.
- 라우트(spec 4.2): `GET /api/accounts` → `{ github: GhStatusJson|null(캐시 없음), accounts: [Account + { status: "ok"|<code>|null, checked_at }] }`; `POST /api/accounts/github/check`; `POST /api/accounts` body `{provider, kind?, base_url, email?, token, label?, allow_insecure?}` → 201 `Account`, 실패 422 `{ error: <code> }`, URL 오류 400 `{ error: "invalid_url"|"http_insecure" }`; `POST /api/accounts/{id}/check`(오래된 것만 = `?if_stale=1`이면 10분 안 캐시는 그대로); `PUT /api/accounts/{id}/token` body `{token}`; `DELETE /api/accounts/{id}` 204.
- 블로킹 작업은 기존 `api::blocking`과 같은 `spawn_blocking`. `inflight`는 같은 id 확인이 돌면 그 결과를 기다린다(`tokio::sync::broadcast` 또는 `futures::Shared` 대신 `Mutex<HashMap<Uuid, Arc<tokio::sync::OnceCell<..>>>>`).
- tracing에는 id·provider·오류 코드만. 요청 본문 타입 `NewAccount`는 `Debug` 미구현.

- [ ] 실패하는 테스트(`server/mod.rs` 기존 `send` 헬퍼 패턴, `MemorySecrets` + 가짜 verify/gh): `accounts_start_with_no_outbound_calls`(서버 생성 후 verify·gh 호출 수 0, `GET /api/accounts`도 0), `add_account_stores_secret_and_hides_token`(응답 본문에 `"token"` 키·토큰 문자열 없음, MemorySecrets에 저장됨), `add_failure_saves_nothing`, `put_token_rejects_other_login`(`login_mismatch`, 기존 토큰 유지), `delete_removes_secret`, `if_stale_uses_cache_within_10_minutes`(두 번 불러도 verify 1번), `concurrent_checks_of_same_account_run_once`, `requires_token`(Bearer 없으면 401).
- [ ] 실패 확인 → 구현 → 통과 → 커밋 `feat(cli): 연결된 계정 API를 둔다`

### Task 6: 앱 API 타입과 클라이언트

**Files:** Create `app/lib/api/accounts_types.dart`; Modify `app/lib/api/client.dart`, `web/src/api/types.ts`(타입만, 같은 모양 유지); Test `app/test/api/accounts_types_test.dart`.

**Interfaces (Produces):** `AccountProvider { gitlab, jira }`, `JiraKind { cloud, server }`, `AccountCheck`(enum: `ok, unauthorized, unreachable, tls, notFound, redirect, httpInsecure, unsupportedOs, loginMismatch, other`, `parse(String?)`), `ConnectedAccount { id, provider, kind, baseUrl, email, label, allowInsecure, login, status: AccountCheck?, checkedAt }`, `GhHost { host, login, ok }`, `GithubState`(sealed: `unknown | notInstalled | loggedOut | hosts(List<GhHost>)`), `AccountsOverview { github, accounts }`. 클라이언트: `accounts()`, `checkGithub()`, `addAccount({provider, kind, baseUrl, email, token, label, allowInsecure})`, `checkAccount(id, {ifStale})`, `replaceToken(id, token)`, `removeAccount(id)`. 422/400의 `error` 코드는 `AccountCheck.parse(ApiException.body['error'])`.

- [ ] 실패하는 테스트: 서버 JSON 예시(Task 5 응답 모양)를 파싱, 모르는 status는 `other`, `toString()`·`==`에 토큰이 들어갈 필드 없음(요청 메서드 인자만).
- [ ] `flutter analyze`(0) + `flutter test test/api/accounts_types_test.dart` → 커밋 `feat(app): 연결된 계정 API 타입과 호출을 더한다`

### Task 7: 앱 설정 → 연결된 계정 화면

**Files:** Create `app/lib/state/accounts_controller.dart`, `app/lib/ui/accounts_section.dart`, `app/lib/ui/account_dialog.dart`; Modify `app/lib/ui/settings_dialog.dart`(`_accounts()`를 `AccountsSection`으로 교체), `app/lib/i18n/strings.dart`·`ko.dart`·`en.dart`; Test `app/test/ui/accounts_section_test.dart`.

**Interfaces:** `AccountsController extends ChangeNotifier`(설정 창이 열릴 때 만들고 닫힐 때 dispose. `BoardController`에 넣지 않는다): `load()`(목록 → 이어서 `checkGithub()` 캐시 없을 때만 + 각 계정 `checkAccount(ifStale: true)` 순차가 아니라 동시, 서버가 4개로 제한), `recheck(id)`, `add(...) → AccountCheck?`(null=성공), `replaceToken`, `remove`. 카드별 `busy` 집합.

- 화면은 spec 6장 스케치 그대로. 오류 문구(ko): `unreachable` "서버에 닿지 않습니다. 사내망·VPN 연결을 확인하세요", `tls` "인증서를 믿을 수 없습니다. 회사 인증서가 이 PC에 설치돼 있는지 확인하세요", `unauthorized` "토큰이 틀렸거나 만료됐습니다", `notFound` "주소에서 API를 찾지 못했습니다. 주소 경로를 확인하세요", `redirect` "다른 주소로 넘어갑니다. 최종 주소를 넣어 보세요", `httpInsecure` "암호화되지 않은 주소입니다. 사내망이면 아래 허용을 체크하세요", `loginMismatch` "다른 사용자의 토큰입니다. 연결을 해제한 뒤 새로 추가하세요", `unsupportedOs` "이 OS에서는 토큰을 안전하게 저장할 수 없습니다", `other` "연결하지 못했습니다 (HTTP {code})". gh 없음: "GitHub CLI(gh)를 설치하고 `gh auth login`을 실행하세요", 로그아웃: "`gh auth login`을 실행한 뒤 [다시 확인]을 누르세요". 토큰 만드는 곳 링크: GitLab `<base>/-/user_settings/personal_access_tokens`, Jira Cloud `https://id.atlassian.com/manage-profile/security/api-tokens`, Jira Server `<base>/secure/ViewProfile.jspa`(PAT 탭).
- 토큰 칸: `obscureText`, 제출 뒤 항상 비운다(성공·실패 모두).

- [ ] 실패하는 위젯 테스트(가짜 API): `shows_gh_states`(세 상태 문구), `add_failure_shows_message_and_clears_token`, `add_success_closes_and_lists`, `remove_asks_confirm`, `insecure_checkbox_only_for_http`.
- [ ] `flutter analyze`(0) + `flutter test` 전체 → 커밋 `feat(app): 설정에서 GitHub·GitLab·Jira를 연결한다`

### Task 8: 측정과 마무리

- [ ] Task 2 시작 전(develop 기준) `cargo build --release -p pitwall-cli`로 `pitwall.exe` 크기와 `pitwall hook` 100회 평균(서버 없음, PITWALL_HOME 임시)을 재 둔다. 끝난 뒤 같은 측정. 증가 5ms 이하 확인, 결과를 DESIGN.md 13장에 한 줄.
- [ ] 수동: 이 PC `gh` 로그인으로 GitHub 카드 확인(서버 띄우고 앱에서).
- [ ] `cargo fmt --all -- --check`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace`, `app/`에서 `flutter analyze`·`flutter test`.
- [ ] push, develop 대상 PR(`Closes #37`), CI 확인.
