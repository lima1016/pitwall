//! HTTP 서버. 항상 127.0.0.1에만 바인딩한다.

mod accounts;
mod api;
pub mod auth;
mod git_cache;
mod instance;
mod jira;
mod jira_workspace;
mod pr_chip;
mod restore;
pub(crate) mod stop;
mod team;
mod usage_limits;
mod ws;

use std::net::{Ipv4Addr, SocketAddr};
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use axum::Router;
use axum::extract::DefaultBodyLimit;
use axum::middleware;
use axum::routing::{delete, get, patch, post, put};
use pitwall_core::launch::Launcher;
use pitwall_core::memory::watch::MemoryWatcher;
use pitwall_core::restore::Restore;
use pitwall_core::session::registry::Board;
use pitwall_core::team::TeamHub;

use crate::runtime::{self, Runtime, RuntimeFile};

/// 첫 변경 뒤 모아서 UI로 보내기까지 기다리는 시간 (PreToolUse 디바운스).
const FLUSH_EVERY: Duration = Duration::from_millis(250);

/// `pitwall hook`이 보내는 헤더: owned 세션 tag, 세션 hook 표시 (DESIGN.md 4.5). 값은 hook과 같은 것 하나.
pub use pitwall_hook::{AGENT_HEADER, PID_HEADER, SOURCE_HEADER, SOURCE_SESSION, TAG_HEADER};
/// 리더 명령이 함께 보내는 리더 비밀값 헤더 (DESIGN.md 4.9). 값은 로그·응답에 내지 않는다.
pub const LEADER_HEADER: &str = "X-Pitwall-Leader-Key";

/// 커밋 메시지·PR 본문(64 KiB) + 경로 2,000개가 들어가는 내보내기 요청 상한.
const SHIP_MAX_BODY: usize = 1024 * 1024;
/// 세션 hook 설정 파일 이름. `runtime.json`과 같은 폴더에 둔다.
const SESSION_HOOKS_FILE: &str = "session-hooks.json";

/// 세션 hook을 켠 Launcher. 파일을 못 쓰거나 exe를 모르면 끈 채로 돌려준다(전역 hook에만 기댄다).
fn session_hooked(
    launcher: Launcher,
    dir: Option<&std::path::Path>,
    exe: Option<&std::path::Path>,
    port: u16,
) -> Launcher {
    let (Some(dir), Some(exe)) = (dir, exe) else {
        return launcher;
    };
    let path = dir.join(SESSION_HOOKS_FILE);
    if let Err(e) = crate::init::write_session_settings(&path, exe, port) {
        tracing::warn!("session hooks are disabled: {e}");
        return launcher;
    }
    let launcher = launcher.with_session_settings(path);
    if !launcher.uses_session_hooks() {
        tracing::warn!("session hooks are disabled: the settings path has cmd special characters");
    }
    launcher
}

#[derive(Clone)]
pub struct AppState {
    size_owners: Arc<ws::SizeOwners>,
    pub board: Arc<Board>,
    pub launcher: Arc<Launcher>,
    /// 팀과 팀 메시지 (DESIGN.md 4.9). 메모리만. Board 이벤트는 `serve`가 띄우는 [`TeamHub::follow`]로 받는다.
    pub teams: Arc<TeamHub>,
    /// 리더 승인 설정 파일 `team_settings.json` (DESIGN.md 5장). 테스트 빌드 기본값은 None이라 디스크에 쓰지 않는다.
    pub team_settings: Option<PathBuf>,
    pub token: String,
    pub port: u16,
    /// 권한 요청에 대한 사용자 응답을 기다리는 최대 시간. 테스트에서만 줄인다.
    pub permission_timeout: Duration,
    /// 리더 있는 팀의 리더 아닌 팀원 요청을 기다리는 최대 시간(DESIGN.md 4.4). 테스트에서만 줄인다.
    pub leader_permission_timeout: Duration,
    /// 메모리 파일 감시. 프로젝트 등록·해제 때 감시 대상을 맞춘다. 없으면 감시하지 않는다.
    pub memory_watch: Option<Arc<MemoryWatcher>>,
    /// Claude Code 트랜스크립트 홈 (사용량 집계, DESIGN.md 3.3). 못 찾으면 None이고 사용량은 빈 결과다.
    pub claude_projects_dir: Option<PathBuf>,
    /// 프로젝트 자동 탐색의 기준이 되는 사용자 홈 (DESIGN.md 6.1). 못 찾으면 None이고 후보는 빈 목록이다.
    pub home_dir: Option<PathBuf>,
    /// 세션 복원 (M6.3, DESIGN.md 5장 `sessions.json`). None이면 꺼짐: 목록은 비고 기록하지 않는다.
    pub restore: Option<Arc<Restore>>,
    /// hook을 설치할 Claude Code 사용자 설정 파일.
    /// 테스트 빌드의 기본값은 None이라 실제 `~/.claude/settings.json`을 건드릴 수 없다. 테스트는 임시 경로를 넣는다.
    pub claude_settings: Option<PathBuf>,
    /// Codex 사용자 폴더(`CODEX_HOME`, `~/.codex`). 폴더가 없으면 Codex hook API는 "없음" (DESIGN.md 4.8).
    /// 테스트 빌드의 기본값은 None이라 실제 `~/.codex`를 건드릴 수 없다.
    pub codex_home: Option<PathBuf>,
    pub codex_check: fn(&AppState) -> &'static str,
    /// 사용 한도 (DESIGN.md 4.5, 4.8). Claude는 statusLine 값, Codex는 부를 때 읽는다.
    pub(crate) usage: Arc<usage_limits::UsageLimits>,
    /// Codex 한도 읽기. 테스트에서만 바꾼다(테스트 빌드는 Codex 홈이 없어 띄우지 않는다).
    pub codex_limits: fn(&AppState) -> Option<Vec<pitwall_core::usage::CodexWindow>>,
    /// 연결한 프로세스가 든 세션의 tag (DESIGN.md 7장 12). 테스트에서만 바꾼다.
    pub caller_in_session: fn(&AppState, std::net::SocketAddr) -> Option<uuid::Uuid>,
    pub(crate) caller_cache: Arc<auth::CallerCache>,
    /// hook 명령에 넣는 pitwall 실행 파일. 기본은 지금 서버 실행 파일. 테스트 빌드 기본값은 None.
    pub hook_exe: Option<PathBuf>,
    /// 디스크 정리 대상 `~/.claude` (M6.9). 테스트 빌드 기본값은 None이라 실제 폴더를 건드릴 수 없다.
    pub claude_home: Option<PathBuf>,
    /// 디스크 정리 대상 `%TEMP%` (M6.9). 테스트 빌드 기본값은 없는 폴더다.
    pub temp_dir: PathBuf,
    /// 서버 시작 시각 (`/api/status`의 가동 시간).
    pub started_at: std::time::Instant,
    /// 디스크 재기·정리가 도는 중이면 true. 한 번에 하나만 돈다(겹치면 409).
    pub maintenance_busy: Arc<std::sync::atomic::AtomicBool>,
    /// 마지막 디스크 재기 결과 (잠깐만 쓴다).
    pub(crate) disk_cache: Arc<api::DiskCacheState>,
    /// 보드 이벤트를 한 번만 직렬화해서 WebSocket 연결들에 나눠 준다.
    pub(crate) ws_feed: Arc<ws::Feed>,
    /// 연결된 계정 (DESIGN.md M6.5, 7.3). 테스트 빌드 기본값은 임시 파일·메모리 저장·외부 요청 없음.
    pub accounts: Arc<accounts::Accounts>,
    /// Jira 알림 폴러 (DESIGN.md M6.5-J1). 테스트 빌드 기본값은 임시 파일·외부 요청 없음.
    pub jira: Arc<jira::JiraNotify>,
    /// Jira 작업 공간 API (DESIGN.md M6.5-J2). 테스트 빌드 기본값은 외부 요청 없음.
    pub jira_ws: Arc<jira_workspace::JiraWorkspace>,
    /// 지금 붙어 있는 앱(`/ws`, CLI 제외) 연결 수. 0이면 권한 요청은 기다리지 않고 Jira 알림은 묻지 않는다.
    pub ws_clients: Arc<std::sync::atomic::AtomicUsize>,
    /// git 패널 요약 캐시 (#199). worktree를 만들거나 지우면 비운다.
    pub git_cache: Arc<git_cache::GitCache>,
    /// PR·CI 칩 (M6.5-3). 테스트 빌드 기본값은 `gh`를 부르지 않는다.
    pub gh_pr: Arc<dyn pitwall_core::pr::GhPr>,
    pub pr_cache: Arc<pr_chip::PrCache>,
    /// GitLab MR·칩 (M6.2-2, M6.5-3). 테스트 빌드 기본값은 외부 요청 없음.
    pub gitlab: Arc<dyn pitwall_core::gitlab::GitlabHttp>,
    /// `POST /api/shutdown`이 울린다. 서버는 종료 신호처럼 끝난다 (DESIGN.md 7.2).
    pub shutdown: Arc<tokio::sync::Notify>,
}

impl AppState {
    pub fn new(board: Arc<Board>, launcher: Launcher, token: String, port: u16) -> Self {
        let launcher = Arc::new(launcher);
        let teams = TeamHub::new(board.clone(), launcher.clone());
        let team_settings =
            (!cfg!(test)).then(|| pitwall_core::paths::pitwall_home().join("team_settings.json"));
        if let Some(path) = &team_settings {
            teams.set_leader_approvals(team::load_leader_approvals(path));
        }
        AppState {
            teams,
            team_settings,
            board,
            launcher,
            token,
            port,
            permission_timeout: pitwall_core::permission::WAIT_TIMEOUT,
            leader_permission_timeout: pitwall_core::permission::LEADER_WAIT_TIMEOUT,
            memory_watch: None,
            claude_projects_dir: pitwall_core::paths::claude_projects_dir(),
            home_dir: pitwall_core::paths::home_dir(),
            restore: None,
            claude_settings: if cfg!(test) {
                None
            } else {
                pitwall_core::paths::claude_user_settings()
            },
            codex_check: api::check_codex,
            usage: Arc::default(),
            codex_limits: usage_limits::read_codex,
            caller_in_session: auth::session_caller,
            caller_cache: Default::default(),
            codex_home: if cfg!(test) {
                None
            } else {
                pitwall_core::paths::codex_home()
            },
            hook_exe: if cfg!(test) {
                None
            } else {
                std::env::current_exe()
                    .ok()
                    .map(|p| pitwall_core::paths::normalize(&p))
            },
            claude_home: if cfg!(test) {
                None
            } else {
                pitwall_core::paths::claude_home()
            },
            temp_dir: if cfg!(test) {
                std::env::temp_dir().join("pitwall-test-no-such-temp-dir")
            } else {
                std::env::temp_dir()
            },
            started_at: std::time::Instant::now(),
            size_owners: Arc::default(),
            maintenance_busy: Arc::default(),
            disk_cache: Arc::default(),
            ws_feed: Arc::default(),
            accounts: Arc::new(if cfg!(test) {
                accounts::Accounts::for_tests()
            } else {
                accounts::Accounts::system()
            }),
            jira: Arc::new(if cfg!(test) {
                jira::JiraNotify::for_tests()
            } else {
                jira::JiraNotify::system()
            }),
            jira_ws: Arc::new(if cfg!(test) {
                jira_workspace::JiraWorkspace::for_tests()
            } else {
                jira_workspace::JiraWorkspace::system()
            }),
            ws_clients: Arc::default(),
            git_cache: Arc::default(),
            gh_pr: if cfg!(test) {
                Arc::new(pr_chip::NoGh)
            } else {
                Arc::new(pitwall_core::pr::SystemGhPr)
            },
            pr_cache: Arc::default(),
            gitlab: if cfg!(test) {
                Arc::new(pr_chip::NoGitlab)
            } else {
                Arc::new(pitwall_core::gitlab::UreqGitlab)
            },
            shutdown: Arc::default(),
        }
    }

    /// 감시 대상을 등록된 프로젝트에 맞춘다. 블로킹이다 (감시 등록이 파일 시스템을 본다).
    pub fn sync_memory_watch(&self) {
        let Some(watch) = &self.memory_watch else {
            return;
        };
        let projects: Vec<_> = self
            .board
            .projects()
            .into_iter()
            .map(|s| s.project)
            .collect();
        for (project, e) in watch.sync(&projects) {
            tracing::warn!(%project, "cannot watch memory files: {e}");
        }
    }
}

/// 바인딩 주소. 127.0.0.1 외 주소는 만들 수 없게 포트만 받는다.
pub fn bind_addr(port: u16) -> SocketAddr {
    SocketAddr::from((Ipv4Addr::LOCALHOST, port))
}

/// 설정 포트 bind가 이 이유로 실패하면 OS가 정하는 포트로 한 번 다시 한다 (DESIGN.md 7장 1항).
/// Windows 예약 포트 범위(os error 10013)는 `PermissionDenied`로 온다.
fn should_fallback(kind: std::io::ErrorKind) -> bool {
    matches!(
        kind,
        std::io::ErrorKind::AddrInUse | std::io::ErrorKind::PermissionDenied
    )
}

/// `127.0.0.1:<port>`에 바인딩한다. 사용 중이거나 막힌 포트면 `127.0.0.1:0`으로 한 번 폴백한다.
pub async fn bind_loopback(port: u16) -> std::io::Result<tokio::net::TcpListener> {
    match tokio::net::TcpListener::bind(bind_addr(port)).await {
        Ok(listener) => Ok(listener),
        Err(e) if port != 0 && should_fallback(e.kind()) => {
            tracing::warn!("port {port} is unavailable ({e}); using a port chosen by the OS");
            tokio::net::TcpListener::bind(bind_addr(0)).await
        }
        Err(e) => Err(e),
    }
}

/// Jira 작업 공간 라우트 (M6.5-J2·J3). 쓰기·검색·팀 현황(POST·PUT)은 본문 64 KiB 상한.
fn jira_workspace_routes() -> Router<AppState> {
    use jira_workspace as jw;
    let limit = || DefaultBodyLimit::max(jw::MAX_WRITE_BODY);
    Router::new()
        .route("/api/jira/sites", get(jw::sites))
        .route("/api/jira/{site}/fields", get(jw::fields))
        .route("/api/jira/{site}/filters", get(jw::filters))
        .route("/api/jira/{site}/counts", get(jw::counts))
        .route("/api/jira/{site}/mentions", get(jw::mentions))
        .route("/api/jira/{site}/users", get(jw::users))
        .route("/api/jira/{site}/search", post(jw::search).layer(limit()))
        .route("/api/jira/{site}/issues/{key}", get(jw::issue))
        .route(
            "/api/jira/{site}/issues/{key}/transitions",
            get(jw::transitions).merge(post(jw::do_transition).layer(limit())),
        )
        .route(
            "/api/jira/{site}/issues/{key}/comments",
            post(jw::add_comment).layer(limit()),
        )
        .route("/api/jira/{site}/boards", get(jw::boards))
        .route("/api/jira/{site}/flagged-field", get(jw::flagged_field))
        .route("/api/jira/{site}/team", post(jw::team).layer(limit()))
        .route(
            "/api/jira/{site}/issues/{key}/assignable",
            get(jw::assignable),
        )
        .route(
            "/api/jira/{site}/issues/{key}/assignee",
            put(jw::assign).layer(limit()),
        )
}

pub fn router(state: AppState) -> Router {
    Router::new()
        .route("/api/health", get(api::health))
        .route("/api/shutdown", post(api::shutdown))
        .route(
            "/api/projects",
            get(api::list_projects).post(api::add_project),
        )
        .route("/api/discover", get(api::discover_projects))
        .route("/api/projects/{id}", delete(api::remove_project))
        .route("/api/projects/{id}/groups", post(api::create_group))
        .route(
            "/api/projects/{id}/teams",
            get(team::list).post(team::create),
        )
        .route("/api/teams/{id}", patch(team::rename).delete(team::delete))
        .route(
            "/api/teams/{id}/members/{session}",
            put(team::add_member)
                .delete(team::remove_member)
                .patch(team::patch_member),
        )
        .route(
            "/api/teams/{id}/messages",
            get(team::messages).post(team::send_user),
        )
        .route("/api/teams/{id}/queue", get(team::queue))
        .route(
            "/api/teams/{id}/queue/{message}/{session}",
            axum::routing::delete(team::cancel),
        )
        .route("/api/teams/{id}/resume", post(team::resume))
        .route("/api/teams/{id}/plan/start", post(team::start_plan))
        .route("/api/teams/{id}/plan/cancel", post(team::cancel_plan))
        .route("/api/teams/{id}/asks/{msg}", post(team::answer_ask))
        .route(
            "/api/team-settings",
            get(team::get_settings).put(team::put_settings),
        )
        .route("/api/team/send", post(team::send_session))
        .route("/api/team/ask", post(team::ask))
        .route("/api/team/plan", post(team::submit_plan))
        .route("/api/team/permission", post(team::permission))
        .route("/api/team/tasks", get(team::tasks))
        .route("/api/team/task", post(team::report_task))
        .route(
            "/api/projects/{id}/groups/{group}",
            patch(api::update_group).delete(api::delete_group),
        )
        .route(
            "/api/projects/{id}/memory",
            get(api::get_memory).put(api::put_memory),
        )
        .route("/api/projects/{id}/git", get(api::get_git))
        .route(
            "/api/projects/{id}/worktrees/remove",
            post(api::remove_worktree),
        )
        .route(
            "/api/projects/{id}/worktrees/restore",
            post(api::restore_worktree),
        )
        .route(
            "/api/projects/{id}/worktrees/cleanable",
            get(api::cleanable_worktrees),
        )
        .route("/api/projects/{id}/files", get(api::get_files))
        .route(
            "/api/projects/{id}/files/content",
            get(api::get_file_content),
        )
        .route("/api/projects/{id}/files/raw", get(api::get_file_raw))
        .route("/api/projects/{id}/diff", get(api::get_diff))
        .route("/api/projects/{id}/diff/file", get(api::get_file_diff))
        .route("/api/projects/{id}/ship", get(api::get_ship))
        .route(
            "/api/projects/{id}/ship/commit",
            post(api::post_commit).layer(DefaultBodyLimit::max(SHIP_MAX_BODY)),
        )
        .route("/api/projects/{id}/ship/push", post(api::post_push))
        .route(
            "/api/projects/{id}/ship/pr",
            post(api::post_pr).layer(DefaultBodyLimit::max(SHIP_MAX_BODY)),
        )
        .route(
            "/api/sessions",
            get(api::list_sessions).post(api::create_session),
        )
        .route(
            "/api/sessions/{id}",
            delete(api::dismiss_session).patch(api::update_session),
        )
        .route("/api/sessions/{id}/stop", post(api::stop_session))
        .route("/api/sessions/{id}/pr", get(pr_chip::get_session_pr))
        .route(
            "/api/sessions/{id}/permission",
            post(api::answer_permission),
        )
        .route("/api/sessions/resumable", get(restore::list))
        .route(
            "/api/sessions/resumable/{session_id}",
            delete(restore::forget),
        )
        .route(
            "/api/sessions/resumable/{session_id}/resume",
            post(restore::resume),
        )
        .route("/api/history", get(restore::history))
        .route(
            "/api/history/{session_id}/resume",
            post(restore::resume_history),
        )
        .route("/api/maintenance/disk", get(api::disk_scan))
        .route("/api/maintenance/disk/clean", post(api::disk_clean))
        .route("/api/status", get(api::server_status))
        .route("/api/diag/counters", get(api::diag_counters))
        .route(
            "/api/diag/launch-timing",
            get(api::get_launch_timing).put(api::put_launch_timing),
        )
        .route("/api/accounts", get(accounts::list).post(accounts::add))
        .route("/api/accounts/github/check", post(accounts::check_github))
        .route("/api/accounts/{id}", delete(accounts::remove))
        .route("/api/accounts/{id}/check", post(accounts::check))
        .route("/api/accounts/{id}/token", put(accounts::replace_token))
        .route("/api/jira/notices", get(jira::notices))
        .route("/api/jira/notices/read", post(jira::read))
        .route("/api/jira/notices/hide", post(jira::hide))
        .merge(jira_workspace_routes())
        .route(
            "/api/jira/notify-settings",
            get(jira::get_settings).put(jira::put_settings),
        )
        .route("/api/codex/readiness", get(api::codex_readiness))
        .route("/api/usage-limits", get(usage_limits::usage_limits))
        .route("/api/hooks/status", get(api::hooks_status))
        .route("/api/hooks/preview", get(api::hooks_preview))
        .route("/api/hooks/install", post(api::hooks_install))
        .route("/api/hooks/uninstall", post(api::hooks_uninstall))
        .route(
            "/hooks/{event}",
            // `pitwall hook`이 보내는 한도와 같게 둔다. axum 기본(2MB)이면 2~4MB 권한 요청이 413으로 사라진다.
            post(api::receive_hook)
                .layer(DefaultBodyLimit::max(crate::hook::MAX_HOOK_BODY as usize)),
        )
        .route("/statusline", post(api::receive_statusline))
        .route("/ws", get(ws::handler))
        .layer(middleware::from_fn_with_state(state.clone(), auth::guard))
        .with_state(state)
}

pub struct ServeOptions {
    pub config_path: PathBuf,
    pub port: Option<u16>,
}

/// 서버를 띄우고 Ctrl+C가 올 때까지 실행한다.
pub async fn serve(opts: ServeOptions) -> anyhow::Result<()> {
    // 서버는 하나만. 잠금은 프로세스가 끝날 때까지 쥔다(강제 종료여도 OS가 푼다).
    let runtime_path = runtime::path();
    let lock_path = instance::lock_path(&runtime_path);
    let _instance = match instance::acquire(&lock_path)? {
        Some(lock) => lock,
        None => anyhow::bail!("{}", already_running(Runtime::read(&runtime_path).as_ref())),
    };

    let config_path = opts.config_path.clone();
    let board = tokio::task::spawn_blocking(move || Board::load(config_path)).await??;
    // macOS는 로그인 셸에 PATH를 묻는다(최대 3초). 첫 세션을 띄울 때 기다리지 않게 미리 해 둔다.
    tokio::task::spawn_blocking(pitwall_core::process::search_path);
    let board = Arc::new(board);
    if let Some(backup) = board.config_backup() {
        // 내용은 찍지 않는다. 옮긴 위치만 알린다.
        tracing::warn!(
            backup = %backup.display(),
            "config.toml could not be parsed; moved it aside and started with default settings"
        );
    }

    // 잠금이 없던 예전 버전 서버가 떠 있을 수 있다. runtime.json이 살아 있는 서버를 가리키면
    // 시작하지 않는다. 죽은 파일이면 아래에서 덮어쓴다.
    if let Some(old) = Runtime::read(&runtime_path) {
        let message = already_running(Some(&old));
        if tokio::task::spawn_blocking(move || runtime::server_alive(&old)).await? {
            anyhow::bail!("{message}");
        }
    }

    // 지난 서버가 죽으며 남긴 세션 프로세스(DESIGN.md 4.5, Windows만). `server.lock`을 잡은 뒤라 살아 있는
    // 다른 서버의 것이 아니다. 파일만 먼저 읽고 지우고, 끝내기는 시작을 기다리게 하지 않는다.
    #[cfg(windows)]
    let job_ledger = runtime_path
        .parent()
        .map(|home| home.join(pitwall_core::job_ledger::FILE));
    #[cfg(windows)]
    if let Some(path) = job_ledger.clone() {
        let left =
            tokio::task::spawn_blocking(move || pitwall_core::job_ledger::take(&path)).await?;
        if !left.is_empty() {
            tokio::task::spawn_blocking(move || {
                let ended = pitwall_core::job_ledger::end_leftovers(&left);
                tracing::info!(
                    listed = left.len(),
                    ended,
                    "ended session processes left by a server that did not stop cleanly"
                );
            });
        }
    }

    let listener = bind_loopback(opts.port.unwrap_or_else(|| board.port())).await?;
    let port = listener.local_addr()?.port();
    let addr = bind_addr(port);

    let token = runtime::new_token();
    Runtime {
        port,
        token: token.clone(),
        pid: std::process::id(),
    }
    .write(&runtime_path)?;

    spawn_background(board.clone());

    // 토큰은 찍지 않는다. 클라이언트(앱, hook, CLI)는 runtime.json에서 읽는다 (DESIGN.md 7장 2항).
    tracing::info!("pitwall listening on http://{addr}/");
    println!("pitwall: listening on http://{addr}/");

    // hook은 서버 exe가 아니라 pitwall 홈의 사본을 실행한다. 빌드·업데이트가 실행 중인 exe와 부딪히지 않게
    //. 세션 hook과 전역 hook 설치 둘 다 이 경로를 쓴다.
    let home = runtime_path.parent().map(std::path::Path::to_path_buf);
    let exe = std::env::current_exe()
        .ok()
        .map(|p| pitwall_core::paths::normalize(&p));
    let hook_exe = match (exe, home.clone()) {
        (Some(exe), Some(home)) => {
            Some(tokio::task::spawn_blocking(move || crate::hook_exe::for_hooks(exe, &home)).await?)
        }
        (exe, _) => exe,
    };
    let launcher = Launcher::new(board.clone());
    #[cfg(windows)]
    let launcher = match job_ledger {
        Some(path) => launcher.with_job_ledger(path),
        None => launcher,
    };
    let launcher = session_hooked(launcher, home.as_deref(), hook_exe.as_deref(), port);
    let mut state = AppState::new(board.clone(), launcher, token, port);
    state.hook_exe = hook_exe;
    tokio::spawn(state.teams.clone().follow());
    // 감시를 못 붙여도 서버는 뜬다. 패널은 새로 고침으로 볼 수 있다.
    match MemoryWatcher::new(board.events()) {
        Ok(watch) => {
            state.memory_watch = Some(Arc::new(watch));
            let st = state.clone();
            tokio::task::spawn_blocking(move || st.sync_memory_watch()).await?;
        }
        Err(e) => tracing::warn!("memory file watching is disabled: {e}"),
    }
    // 세션 복원 (M6.3): 켜질 때 sessions.json을 읽고, 보드 이벤트를 따라 기록한다.
    let path = pitwall_core::restore::default_path();
    let projects = state.claude_projects_dir.clone();
    let codex_sessions = state.codex_home.as_ref().map(|h| h.join("sessions"));
    let restore = Arc::new(
        tokio::task::spawn_blocking(move || restore::open(path, projects, codex_sessions)).await?,
    );
    restore::spawn_recorder(board.clone(), restore.clone());
    state.restore = Some(restore);
    state.jira.clone().spawn(state.clone());
    // 신호가 오면 로그 → runtime.json 지우기 → 세션 프로세스 끝내기를 먼저 하고 연결 정리는 그 뒤
    // (콘솔 닫기는 약 5초만 준다).
    let launcher = state.launcher.clone();
    let shutdown = state.shutdown.clone();
    let signal = async move {
        tokio::select! {
            r = stop::signal() => r,
            () = shutdown.notified() => stop::StopReason::Request,
        }
    };
    let stopped = stop::on_stop(
        signal,
        runtime_path.clone(),
        std::process::id(),
        move || launcher.end_all(),
    );
    // 연결한 프로세스를 찾으려면 상대 주소가 있어야 한다 (DESIGN.md 7장 12).
    let app = router(state).into_make_service_with_connect_info::<std::net::SocketAddr>();
    let result = axum::serve(listener, app)
        .with_graceful_shutdown(async {
            stopped.await;
        })
        .await;
    remove_runtime_if_ours(&runtime_path, std::process::id());
    Ok(result?)
}

fn already_running(rt: Option<&Runtime>) -> String {
    match rt {
        Some(rt) => format!(
            "pitwall is already running on port {} (pid {}).",
            rt.port, rt.pid
        ),
        None => "pitwall is already running.".to_owned(),
    }
}

/// 끝날 때 `runtime.json`을 지운다. 다른 서버가 쓴 파일(다른 pid)이면 건드리지 않는다.
fn remove_runtime_if_ours(path: &std::path::Path, pid: u32) -> bool {
    match Runtime::read(path) {
        Some(rt) if rt.pid == pid => std::fs::remove_file(path).is_ok(),
        _ => false,
    }
}

fn spawn_background(b: Arc<Board>) {
    tokio::spawn(async move {
        // 보낼 변경이 생길 때만 깨고, [`FLUSH_EVERY`] 모았다가 한 번에 보낸다(쉴 때는 돌지 않는다).
        let changes = b.changes();
        loop {
            changes.notified().await;
            tokio::time::sleep(FLUSH_EVERY).await;
            b.flush();
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::body::Body;
    use axum::http::{Request, StatusCode, header};
    use http_body_util::BodyExt;
    use tower::ServiceExt;

    pub(super) const TOKEN: &str = "test-token";
    const HOST: &str = "127.0.0.1:7311";

    /// 테스트에서는 claude 대신 셸을 띄운다.
    const TEST_PROGRAM: &str = if cfg!(windows) { "cmd" } else { "sh" };

    pub(super) fn state(dir: &std::path::Path) -> AppState {
        let board = Arc::new(Board::load(dir.join("config.toml")).unwrap());
        let launcher = Launcher::with_program(board.clone(), TEST_PROGRAM);
        AppState::new(board, launcher, TOKEN.into(), 7311)
    }

    pub(super) fn req(method: &str, path: &str) -> axum::http::request::Builder {
        Request::builder()
            .method(method)
            .uri(path)
            .header(header::HOST, HOST)
    }

    pub(super) fn authed(method: &str, path: &str) -> axum::http::request::Builder {
        req(method, path).header(header::AUTHORIZATION, format!("Bearer {TOKEN}"))
    }

    /// 세션 안에서 온 요청은 hook·상태 줄·팀 명령·조회만 받고 나머지는 403 `from_session` (DESIGN.md 7장 12).
    #[tokio::test]
    async fn requests_from_a_session_are_read_and_team_only() {
        const OWN: &str = "6f9619ff-8b86-4d01-b42d-00cf4fc964ff";
        const OTHER: &str = "00000000-0000-4000-8000-000000000001";
        let dir = tempfile::tempdir().unwrap();
        let mut st = state(dir.path());
        st.caller_in_session =
            |_, _| Some(uuid::Uuid::parse_str("6f9619ff-8b86-4d01-b42d-00cf4fc964ff").unwrap());
        async fn call(
            st: &AppState,
            method: &str,
            path: &str,
            with_peer: bool,
        ) -> (StatusCode, String, String) {
            let peer: std::net::SocketAddr = "127.0.0.1:50000".parse().unwrap();
            let mut r = authed(method, path)
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from("{}"))
                .unwrap();
            if with_peer {
                r.extensions_mut().insert(axum::extract::ConnectInfo(peer));
            }
            send(st, r).await
        }
        for (method, path) in [
            ("GET", "/api/sessions"),
            ("GET", "/api/projects"),
            ("GET", "/api/health"),
        ] {
            let (status, ..) = call(&st, method, path, true).await;
            assert_eq!(status, StatusCode::OK, "{method} {path}");
        }
        for (method, path) in [
            ("POST", "/hooks/Stop"),
            ("POST", "/statusline"),
            ("GET", "/api/projects/p1/teams"),
        ] {
            // 팀 밖이라 핸들러가 거절할 수는 있지만 세션이라서 막지는 않는다.
            let (_, _, body) = call(&st, method, path, true).await;
            assert!(!body.contains("from_session"), "{method} {path}: {body}");
        }
        for (method, path) in [
            ("POST", "/api/sessions"),
            ("POST", "/api/sessions/x/stop"),
            ("GET", "/api/accounts"),
            ("POST", "/api/hooks/install"),
            ("POST", "/api/teams/abcd1234/plan/start"),
            ("GET", "/api/sessions/resumable"),
        ] {
            let (status, _, body) = call(&st, method, path, true).await;
            assert_eq!(status, StatusCode::FORBIDDEN, "{method} {path}");
            assert!(body.contains("from_session"), "{body}");
        }
        // 팀 명령은 보낸 세션의 tag로만: 다른 tag를 흉내 내면 403 `tag_mismatch`.
        for (claimed, refused) in [(Some(OWN), false), (Some(OTHER), true), (None, true)] {
            for (method, path) in [("POST", "/api/team/send"), ("GET", "/api/team/tasks")] {
                let mut b = authed(method, path).header(header::CONTENT_TYPE, "application/json");
                if let Some(t) = claimed {
                    b = b.header("X-Pitwall-Session-Tag", t);
                }
                let mut r = b.body(Body::from("{}")).unwrap();
                r.extensions_mut().insert(axum::extract::ConnectInfo(
                    "127.0.0.1:50000".parse::<std::net::SocketAddr>().unwrap(),
                ));
                let (status, _, body) = send(&st, r).await;
                assert_eq!(
                    body.contains("tag_mismatch"),
                    refused,
                    "{method} {path} {claimed:?}: {status} {body}"
                );
                assert!(!body.contains("from_session"), "{body}");
            }
        }
        // 상대를 모르면(연결 정보 없음) 세션 밖으로 본다.
        let (status, ..) = call(&st, "GET", "/api/accounts", false).await;
        assert_eq!(status, StatusCode::OK);
        // 세션 밖 프로세스는 그대로.
        st.caller_in_session = |_, _| None;
        st.caller_cache = Default::default(); // 같은 상대 주소의 앞 판정을 잊는다
        let (status, ..) = call(&st, "GET", "/api/accounts", true).await;
        assert_eq!(status, StatusCode::OK);
    }

    /// 세션 안에서 온 `/ws` 연결은 받되, 권한에 답할 앱 연결로 세지 않는다 (DESIGN.md 7장 12).
    #[tokio::test]
    async fn ws_from_a_session_is_not_counted_as_the_app() {
        use tokio_tungstenite::tungstenite::client::IntoClientRequest;
        for (inside, expected) in [(true, 0), (false, 1)] {
            let dir = tempfile::tempdir().unwrap();
            let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let port = listener.local_addr().unwrap().port();
            let mut st = state(dir.path());
            st.port = port;
            st.caller_in_session = if inside {
                |_, _| Some(uuid::Uuid::new_v4())
            } else {
                |_, _| None
            };
            let app =
                router(st.clone()).into_make_service_with_connect_info::<std::net::SocketAddr>();
            tokio::spawn(async move { axum::serve(listener, app).await });
            let mut request = format!("ws://127.0.0.1:{port}/ws")
                .into_client_request()
                .unwrap();
            request.headers_mut().insert(
                header::AUTHORIZATION,
                format!("Bearer {TOKEN}").parse().unwrap(),
            );
            let (mut ws, _) = tokio_tungstenite::connect_async(request).await.unwrap();
            read_snapshot(&mut ws).await;
            assert_eq!(
                st.ws_clients.load(std::sync::atomic::Ordering::SeqCst),
                expected,
                "inside={inside}"
            );
            if inside {
                // 입력은 버리고 보낸 연결에 알린다(`pitwall send`가 성공으로 보이지 않게).
                ws_send(
                    &mut ws,
                    serde_json::json!({"type": "pty.input", "session_id": "x", "data": "ls\r"}),
                )
                .await;
                let v = next_skipping_removed(&mut ws).await;
                assert_eq!(v["type"], "pty.input_failed");
                assert_eq!(v["error"], "from_session");
            }
        }
    }

    /// pitwall이 띄운 세션의 hook. 보드에 없는 `id`면 그 폴더에 owned 세션을 먼저 등록하고 그 tag로 보낸다
    /// (첫 hook이 id를 묶는다). 보드에 없는 대화의 `SessionEnd`는 등록하지 않는다. tag를 돌려준다.
    pub(super) fn owned_hook(
        board: &Board,
        kind: pitwall_core::hooks::HookKind,
        id: &str,
        cwd: &std::path::Path,
        now: jiff::Timestamp,
    ) -> Option<uuid::Uuid> {
        let payload = pitwall_core::hooks::HookPayload {
            session_id: id.into(),
            cwd: Some(cwd.to_owned()),
            ..Default::default()
        };
        let tag = match board.owned_tag(id) {
            Some(tag) => tag,
            None if kind == pitwall_core::hooks::HookKind::SessionEnd => return None,
            None => {
                let tag = uuid::Uuid::new_v4();
                board.register_owned(tag, cwd.to_owned(), None, now);
                tag
            }
        };
        board.handle_hook_tagged(kind, &payload, Some(tag), now);
        Some(tag)
    }

    /// 테스트의 tag 없는 hook이 닿을 세션: pitwall이 띄워 `id`로 묶인 owned 세션을 만든다.
    pub(super) fn owned_as(st: &AppState, id: &str, cwd: &std::path::Path) -> uuid::Uuid {
        owned_hook(
            &st.board,
            pitwall_core::hooks::HookKind::SessionStart,
            id,
            cwd,
            jiff::Timestamp::now(),
        )
        .expect("SessionStart는 세션을 만든다")
    }

    pub(super) async fn send(st: &AppState, r: Request<Body>) -> (StatusCode, String, String) {
        let res = router(st.clone()).oneshot(r).await.unwrap();
        let status = res.status();
        let ct = res
            .headers()
            .get(header::CONTENT_TYPE)
            .map(|v| v.to_str().unwrap().to_owned())
            .unwrap_or_default();
        let body = res.into_body().collect().await.unwrap().to_bytes();
        (status, ct, String::from_utf8_lossy(&body).into_owned())
    }

    fn json_body(v: serde_json::Value) -> Body {
        Body::from(v.to_string())
    }

    /// 끝날 때는 자기 pid의 runtime.json만 지운다.
    #[test]
    fn shutdown_removes_only_own_runtime_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("runtime.json");
        let rt = |pid| Runtime {
            port: 7311,
            token: "t".into(),
            pid,
        };
        rt(42).write(&path).unwrap();
        assert!(!remove_runtime_if_ours(&path, 7));
        assert_eq!(Runtime::read(&path), Some(rt(42)));
        assert!(remove_runtime_if_ours(&path, 42));
        assert!(!path.exists());
        assert!(!remove_runtime_if_ours(&path, 42), "없는 파일");
    }

    #[test]
    fn already_running_message_names_port_and_pid() {
        let rt = Runtime {
            port: 7400,
            token: "secret-token".into(),
            pid: 99,
        };
        let msg = already_running(Some(&rt));
        assert_eq!(msg, "pitwall is already running on port 7400 (pid 99).");
        assert!(!msg.contains("secret-token"));
        assert_eq!(already_running(None), "pitwall is already running.");
    }

    #[test]
    fn binds_to_loopback_only() {
        let addr = bind_addr(pitwall_core::project::DEFAULT_PORT);
        assert_eq!(addr.ip().to_string(), "127.0.0.1");
        assert_eq!(addr.port(), 7311);
    }

    /// 웹 UI를 내주지 않는다 (DESIGN.md 13장 2026-12-02). API 밖의 경로는 404.
    #[tokio::test]
    async fn non_api_paths_are_404() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        for path in ["/", "/index.html", "/projects/x", "/assets/app.js"] {
            let (s, _, body) = send(&st, req("GET", path).body(Body::empty()).unwrap()).await;
            assert_eq!(s, StatusCode::NOT_FOUND, "{path}");
            assert!(!body.contains(TOKEN), "{path}");
        }
    }

    /// 404 경로도 Host·Origin 검사를 먼저 거친다.
    #[tokio::test]
    async fn non_api_paths_still_check_host_and_origin() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let r = req("GET", "/")
            .header(header::ORIGIN, "http://evil.example")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::FORBIDDEN);
        let r = Request::builder()
            .uri("/")
            .header(header::HOST, "evil.example")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::FORBIDDEN);
    }

    #[tokio::test]
    async fn api_without_token_is_401() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        for path in ["/api/projects", "/api/sessions"] {
            let (s, _, _) = send(&st, req("GET", path).body(Body::empty()).unwrap()).await;
            assert_eq!(s, StatusCode::UNAUTHORIZED, "{path}");
        }
        let r = req("GET", "/api/sessions")
            .header(header::AUTHORIZATION, "Bearer wrong")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::UNAUTHORIZED);
        let r = req("POST", "/hooks/Stop").body(Body::from("{}")).unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::UNAUTHORIZED);
    }

    #[tokio::test]
    async fn wrong_origin_or_host_is_403() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let r = authed("GET", "/api/sessions")
            .header(header::ORIGIN, "http://evil.example")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::FORBIDDEN);

        // DNS rebinding: 다른 이름으로 들어온 요청
        let r = Request::get("/")
            .header(header::HOST, "evil.example:7311")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::FORBIDDEN);

        let r = authed("GET", "/api/sessions")
            .header(header::ORIGIN, "http://127.0.0.1:7311")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::OK);
    }

    #[tokio::test]
    async fn hook_then_sessions_api_shows_session() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        owned_as(&st, "s1", dir.path());
        let hook = json!({"session_id": "s1", "cwd": dir.path(), "prompt": "hi"});
        let r = authed("POST", "/hooks/UserPromptSubmit")
            .body(json_body(hook))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::NO_CONTENT);

        let (s, _, body) = send(
            &st,
            authed("GET", "/api/sessions").body(Body::empty()).unwrap(),
        )
        .await;
        assert_eq!(s, StatusCode::OK);
        let v: serde_json::Value = serde_json::from_str(&body).unwrap();
        assert_eq!(v[0]["id"], "s1");
        assert_eq!(v[0]["status"], "working");
        assert_eq!(v[0]["last_prompt"], "hi");
        assert!(v[0].get("last_reply").is_none());

        let hook = json!({"session_id": "s1", "cwd": dir.path(),
            "last_assistant_message": "## 끝\n자세히", "background_tasks": []});
        let r = authed("POST", "/hooks/Stop").body(json_body(hook)).unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::NO_CONTENT);
        let (_, _, body) = send(
            &st,
            authed("GET", "/api/sessions").body(Body::empty()).unwrap(),
        )
        .await;
        let v: serde_json::Value = serde_json::from_str(&body).unwrap();
        assert_eq!(v[0]["status"], "idle");
        assert_eq!(v[0]["last_reply"], "끝");
    }

    /// `pitwall hook`이 보내는 한도(`MAX_HOOK_BODY`)까지는 서버도 받는다.
    /// axum 기본 한도(2MB)에 걸리면 큰 권한 요청이 413으로 사라진다.
    #[tokio::test]
    async fn hook_accepts_body_up_to_client_limit() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let big = "x".repeat(3 * 1024 * 1024);
        let hook = json!({"session_id": "s1", "cwd": dir.path(), "prompt": big});
        let r = authed("POST", "/hooks/UserPromptSubmit")
            .body(json_body(hook))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::NO_CONTENT);

        let too_big = vec![b' '; crate::hook::MAX_HOOK_BODY as usize + 1];
        let r = authed("POST", "/hooks/UserPromptSubmit")
            .body(Body::from(too_big))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::PAYLOAD_TOO_LARGE);
    }

    /// 세션 hook을 켜면 owned 세션 이벤트는 세션 hook(헤더 있음)으로만 받고, 전역 hook에서 온 같은 이벤트는 버린다.
    /// tag 없는 바깥 세션 이벤트는 버린다 (DESIGN.md 2장, 4.5 "세션 hook").
    #[tokio::test]
    async fn session_hooks_drop_duplicate_global_events_for_owned_sessions() {
        let dir = tempfile::tempdir().unwrap();
        let board = Arc::new(Board::load(dir.path().join("config.toml")).unwrap());
        let launcher = session_hooked(
            Launcher::with_program(board.clone(), TEST_PROGRAM),
            Some(dir.path()),
            Some(std::path::Path::new(r"C:\tools\pitwall.exe")),
            7311,
        );
        assert!(launcher.uses_session_hooks());
        let written = std::fs::read_to_string(dir.path().join(SESSION_HOOKS_FILE)).unwrap();
        assert!(written.contains("hook SessionStart --session"), "{written}");
        assert!(
            written.contains("http://127.0.0.1:7311/hooks/Stop"),
            "{written}"
        );
        let st = AppState::new(board, launcher, TOKEN.into(), 7311);
        let tag = uuid::Uuid::new_v4();
        st.board
            .register_owned(tag, dir.path().to_owned(), None, jiff::Timestamp::now());

        let prompt = |session: Option<&str>, tag: Option<String>| {
            let mut r = authed("POST", "/hooks/UserPromptSubmit");
            if let Some(t) = tag {
                r = r.header(TAG_HEADER, t);
            }
            if let Some(src) = session {
                r = r.header(SOURCE_HEADER, src);
            }
            r.body(json_body(
                json!({"session_id": "c1", "cwd": dir.path(), "prompt": "hi"}),
            ))
            .unwrap()
        };
        let status_of = |st: AppState| async move {
            let (_, _, body) = send(
                &st,
                authed("GET", "/api/sessions").body(Body::empty()).unwrap(),
            )
            .await;
            serde_json::from_str::<serde_json::Value>(&body).unwrap()
        };

        // 전역 hook(헤더 없음): 버린다. 세션은 여전히 starting.
        assert_eq!(
            send(&st, prompt(None, Some(tag.to_string()))).await.0,
            StatusCode::NO_CONTENT
        );
        let v = status_of(st.clone()).await;
        assert_eq!(v.as_array().unwrap().len(), 1);
        assert_eq!(v[0]["status"], "starting");

        // 세션 hook(헤더 있음): 받는다.
        send(&st, prompt(Some(SOURCE_SESSION), Some(tag.to_string()))).await;
        let v = status_of(st.clone()).await;
        assert_eq!(v[0]["id"], "c1");
        assert_eq!(v[0]["status"], "working");

        // pitwall이 띄우지 않은 세션(tag 없음)은 버린다.
        let other = authed("POST", "/hooks/UserPromptSubmit")
            .body(json_body(
                json!({"session_id": "outside", "cwd": dir.path(), "prompt": "x"}),
            ))
            .unwrap();
        assert_eq!(send(&st, other).await.0, StatusCode::NO_CONTENT);
        let v = status_of(st).await;
        assert_eq!(v.as_array().unwrap().len(), 1);
    }

    /// http 세션 hook은 서버 토큰 대신 tag의 hook 비밀값으로 들어온다. 그 tag의 `/hooks/*`에만 통한다 (DESIGN.md 4.5, 7장 2).
    #[tokio::test]
    async fn hook_key_opens_only_hooks_of_its_tag() {
        let dir = tempfile::tempdir().unwrap();
        let board = Arc::new(Board::load(dir.path().join("config.toml")).unwrap());
        let launcher = Launcher::with_program(board.clone(), TEST_PROGRAM);
        let st = AppState::new(board, launcher, TOKEN.into(), 7311);
        let tag = uuid::Uuid::new_v4();
        let other = uuid::Uuid::new_v4();
        st.board
            .register_owned(tag, dir.path().to_owned(), None, jiff::Timestamp::now());
        let key = st.launcher.hook_key(tag);
        let hook = |path: &str, bearer: &str, claimed: uuid::Uuid| {
            req("POST", path)
                .header(header::AUTHORIZATION, format!("Bearer {bearer}"))
                .header(TAG_HEADER, claimed.to_string())
                .header(SOURCE_HEADER, SOURCE_SESSION)
                .body(json_body(
                    json!({"session_id": "c1", "cwd": dir.path(), "prompt": "hi"}),
                ))
                .unwrap()
        };
        assert_eq!(
            send(&st, hook("/hooks/UserPromptSubmit", &key, tag))
                .await
                .0,
            StatusCode::NO_CONTENT
        );
        let (_, _, body) = send(
            &st,
            authed("GET", "/api/sessions").body(Body::empty()).unwrap(),
        )
        .await;
        let v: serde_json::Value = serde_json::from_str(&body).unwrap();
        assert_eq!(v[0]["status"], "working", "{v}");
        // 다른 tag라고 하거나, 틀린 값이거나, hook 밖의 경로면 401.
        for r in [
            hook("/hooks/UserPromptSubmit", &key, other),
            hook("/hooks/UserPromptSubmit", &"0".repeat(64), tag),
            hook("/statusline", &key, tag),
            hook("/api/sessions", &key, tag),
        ] {
            assert_eq!(send(&st, r).await.0, StatusCode::UNAUTHORIZED);
        }
    }

    /// 지시를 받은 owned 탭에서 `/resume`으로 다른 대화를 고르면(세션 hook) 탭이 새 id를 따라간다.
    /// 카드를 새로 만들지 않는다 (DESIGN.md 4.5).
    #[tokio::test]
    async fn session_hook_resume_after_prompt_keeps_the_owned_tab() {
        let dir = tempfile::tempdir().unwrap();
        let board = Arc::new(Board::load(dir.path().join("config.toml")).unwrap());
        let launcher = session_hooked(
            Launcher::with_program(board.clone(), TEST_PROGRAM),
            Some(dir.path()),
            Some(std::path::Path::new(r"C:\tools\pitwall.exe")),
            7311,
        );
        let st = AppState::new(board, launcher, TOKEN.into(), 7311);
        let tag = uuid::Uuid::new_v4();
        st.board
            .register_owned(tag, dir.path().to_owned(), None, jiff::Timestamp::now());
        let hook = |event: &str, body: serde_json::Value| {
            authed("POST", &format!("/hooks/{event}"))
                .header(TAG_HEADER, tag.to_string())
                .header(SOURCE_HEADER, SOURCE_SESSION)
                .body(json_body(body))
                .unwrap()
        };
        let cwd = dir.path();
        send(
            &st,
            hook(
                "SessionStart",
                json!({"session_id": "c1", "cwd": cwd, "source": "startup"}),
            ),
        )
        .await;
        send(
            &st,
            hook(
                "UserPromptSubmit",
                json!({"session_id": "c1", "cwd": cwd, "prompt": "hi"}),
            ),
        )
        .await;
        send(
            &st,
            hook(
                "SessionStart",
                json!({"session_id": "c2", "cwd": cwd, "source": "resume"}),
            ),
        )
        .await;

        let (_, _, body) = send(
            &st,
            authed("GET", "/api/sessions").body(Body::empty()).unwrap(),
        )
        .await;
        let v: serde_json::Value = serde_json::from_str(&body).unwrap();
        assert_eq!(v.as_array().unwrap().len(), 1, "{v}");
        assert_eq!(v[0]["id"], "c2");
        assert_eq!(v[0]["origin"]["kind"], "owned");
    }

    #[test]
    fn session_hooks_stay_off_without_exe_or_writable_dir() {
        let dir = tempfile::tempdir().unwrap();
        let board = Arc::new(Board::load(dir.path().join("config.toml")).unwrap());
        let off = session_hooked(
            Launcher::with_program(board.clone(), TEST_PROGRAM),
            Some(dir.path()),
            None,
            7311,
        );
        assert!(!off.uses_session_hooks());
        let off = session_hooked(
            Launcher::with_program(board.clone(), TEST_PROGRAM),
            None,
            Some(dir.path()),
            7311,
        );
        assert!(!off.uses_session_hooks());
        // 폴더 자리에 파일이 있으면 쓸 수 없다.
        let blocker = dir.path().join("blocker");
        std::fs::write(&blocker, "x").unwrap();
        let off = session_hooked(
            Launcher::with_program(board, TEST_PROGRAM),
            Some(&blocker),
            Some(std::path::Path::new("pitwall.exe")),
            7311,
        );
        assert!(!off.uses_session_hooks());
    }

    /// `pitwall hook`이 짧은 타임아웃으로 먼저 끊어도(핸들러 future가 버려져도) 이벤트는 처리된다.
    /// 큰 본문(파싱을 blocking 스레드에서 한다)도 같다 (DESIGN.md 4.2).
    #[tokio::test]
    async fn hook_is_processed_even_if_the_client_hangs_up() {
        use futures_util::FutureExt;
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        owned_as(&st, "small", dir.path());
        owned_as(&st, "big", dir.path());
        let big = "x".repeat(1024 * 1024);
        for (id, body) in [
            ("small", json!({"session_id": "small", "cwd": dir.path()})),
            (
                "big",
                json!({"session_id": "big", "cwd": dir.path(), "tool_name": "Write",
                       "tool_input": {"file_path": "a.txt", "content": big}}),
            ),
        ] {
            let r = authed("POST", "/hooks/PreToolUse")
                .body(json_body(body))
                .unwrap();
            // 한 번만 돌리고 버린다: 클라이언트가 끊긴 것과 같다.
            assert!(router(st.clone()).oneshot(r).now_or_never().is_none());
            let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
            let working = |s: &pitwall_core::session::Session| {
                s.id == id && s.status == pitwall_core::session::Status::Working
            };
            while !st.board.sessions(None).iter().any(working) {
                assert!(std::time::Instant::now() < deadline, "{id} 처리 안 됨");
                tokio::time::sleep(std::time::Duration::from_millis(10)).await;
            }
        }
    }

    /// owned 세션: tag 헤더가 있는 첫 hook이 Claude session_id와 묶는다.
    #[tokio::test]
    async fn tagged_hook_binds_owned_session() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let tag = uuid::Uuid::new_v4();
        st.board
            .register_owned(tag, dir.path().to_owned(), None, jiff::Timestamp::now());

        let hook = |session: &str, tag_value: &str| {
            authed("POST", "/hooks/SessionStart")
                .header(TAG_HEADER, tag_value)
                .body(json_body(json!({"session_id": session, "cwd": dir.path()})))
                .unwrap()
        };
        assert_eq!(
            send(&st, hook("claude-1", &tag.to_string())).await.0,
            StatusCode::NO_CONTENT
        );
        // uuid가 아닌 tag·모르는 tag는 버린다.
        for bad in ["not-a-uuid".to_owned(), uuid::Uuid::new_v4().to_string()] {
            assert_eq!(
                send(&st, hook("other", &bad)).await.0,
                StatusCode::NO_CONTENT
            );
        }

        let (_, _, body) = send(
            &st,
            authed("GET", "/api/sessions").body(Body::empty()).unwrap(),
        )
        .await;
        let v: serde_json::Value = serde_json::from_str(&body).unwrap();
        let find = |id: &str| {
            v.as_array()
                .unwrap()
                .iter()
                .find(|s| s["id"] == id)
                .cloned()
                .unwrap()
        };
        assert_eq!(v.as_array().unwrap().len(), 1);
        assert_eq!(find("claude-1")["origin"]["kind"], "owned");
        assert_eq!(find("claude-1")["origin"]["tag"], tag.to_string());
    }

    /// 커밋 하나가 있는 git 저장소 `<dir>/app`을 만들고 프로젝트로 등록한다.
    pub(super) fn repo_project(
        st: &AppState,
        dir: &std::path::Path,
    ) -> (std::path::PathBuf, String) {
        let repo = pitwall_core::paths::normalize(dir).join("app");
        std::fs::create_dir_all(&repo).unwrap();
        for args in [
            &["init", "-q"][..],
            &[
                "-c",
                "user.name=t",
                "-c",
                "user.email=t@example.com",
                "-c",
                "commit.gpgsign=false",
                "commit",
                "-q",
                "--allow-empty",
                "-m",
                "init",
            ][..],
        ] {
            let ok = pitwall_core::process::command("git")
                .arg("-C")
                .arg(&repo)
                .args(args)
                .status()
                .unwrap()
                .success();
            assert!(ok);
        }
        let id = st.board.add_project(&repo).unwrap().id;
        (repo, id)
    }

    pub(super) fn create(body: serde_json::Value) -> Request<Body> {
        authed("POST", "/api/sessions")
            .header(header::CONTENT_TYPE, "application/json")
            .body(json_body(body))
            .unwrap()
    }

    pub(super) fn parse(body: &str) -> serde_json::Value {
        serde_json::from_str(body).unwrap()
    }

    #[tokio::test]
    async fn session_routes_require_token() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let r = req("POST", "/api/sessions")
            .header(header::CONTENT_TYPE, "application/json")
            .body(json_body(
                json!({"project_id": "x", "location": "main_folder"}),
            ))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::UNAUTHORIZED);
        let r = req("POST", "/api/sessions/x/stop")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::UNAUTHORIZED);
    }

    /// `.worktreeinclude`에서 복사하지 못한 항목(여기서는 링크)은 `include_skipped`로 알린다.
    #[tokio::test]
    async fn create_session_reports_skipped_include_items() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (repo, project_id) = repo_project(&st, dir.path());
        let outside = dir.path().join("outside");
        std::fs::create_dir_all(&outside).unwrap();
        #[cfg(unix)]
        std::os::unix::fs::symlink(&outside, repo.join("linked")).unwrap();
        #[cfg(windows)]
        assert!(
            std::process::Command::new("cmd")
                .args(["/C", "mklink", "/J"])
                .arg(repo.join("linked"))
                .arg(&outside)
                .output()
                .unwrap()
                .status
                .success()
        );
        std::fs::write(repo.join(".git").join("info").join("exclude"), "linked\n").unwrap();
        std::fs::write(repo.join(".worktreeinclude"), "linked\n").unwrap();
        let (s, _, body) = send(
            &st,
            create(
                json!({"project_id": project_id, "location": "new_worktree", "branch": "feat/inc"}),
            ),
        )
        .await;
        assert_eq!(s, StatusCode::CREATED, "{body}");
        assert_eq!(parse(&body)["include_skipped"], 1);
    }

    #[tokio::test]
    async fn create_owned_session_then_stop() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (_, project_id) = repo_project(&st, dir.path());

        let (s, _, body) = send(
            &st,
            create(
                json!({"project_id": project_id, "location": "new_worktree", "branch": "feat/a"}),
            ),
        )
        .await;
        assert_eq!(s, StatusCode::CREATED, "{body}");
        let v = parse(&body);

        for stage in ["path", "git", "spawn", "total", "worktree", "include"] {
            assert!(v["launch_ms"][stage].is_u64(), "{stage}");
        }
        assert!(
            v.get("include_skipped").is_none(),
            "건너뛴 게 없으면 키도 없다"
        );
        assert_eq!(v["origin"]["kind"], "owned");
        assert_eq!(v["status"], "starting");
        assert_eq!(v["branch"], "feat/a");
        assert_eq!(v["project_id"], project_id.as_str());
        let id = v["id"].as_str().unwrap().to_owned();
        assert_eq!(v["origin"]["tag"], id.as_str(), "첫 hook 전 id는 tag");
        assert!(
            pitwall_core::paths::normalize(dir.path())
                .join("app-a")
                .is_dir()
        );

        let stop = |id: &str| {
            authed("POST", &format!("/api/sessions/{id}/stop"))
                .body(Body::empty())
                .unwrap()
        };
        assert_eq!(send(&st, stop(&id)).await.0, StatusCode::NO_CONTENT);
        let (_, _, body) = send(
            &st,
            authed("GET", "/api/sessions").body(Body::empty()).unwrap(),
        )
        .await;
        assert_eq!(parse(&body)[0]["status"], "stopped");

        // 이미 끝난 세션은 그대로 204(누르는 사이 끝날 수 있다), 없는 세션은 404.
        assert_eq!(send(&st, stop(&id)).await.0, StatusCode::NO_CONTENT);
        assert_eq!(send(&st, stop("nope")).await.0, StatusCode::NOT_FOUND);
    }

    struct CountingGh(std::sync::atomic::AtomicUsize);

    impl pitwall_core::pr::GhPr for CountingGh {
        fn pr_list(&self, _dir: &std::path::Path, branch: &str) -> Option<String> {
            assert_eq!(branch, "feat/a");
            self.0.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            Some(r#"[{"number":7,"title":"t","state":"OPEN","isDraft":false,"url":"https://github.com/o/r/pull/7","statusCheckRollup":[{"__typename":"CheckRun","status":"COMPLETED","conclusion":"FAILURE"}]}]"#.into())
        }
    }

    /// GitLab 가짜: 요청을 적고 MR 하나를 준다.
    #[derive(Default)]
    struct FakeGitlab {
        calls: std::sync::Mutex<Vec<String>>,
    }

    impl pitwall_core::gitlab::GitlabHttp for FakeGitlab {
        fn get(
            &self,
            _: &pitwall_core::accounts::Account,
            secret: &pitwall_core::accounts::Secret,
            path: &str,
            _: std::time::Duration,
        ) -> Result<serde_json::Value, pitwall_core::accounts::probe::CheckError> {
            assert_eq!(secret.expose(), "glpat-1");
            self.calls.lock().unwrap().push(format!("GET {path}"));
            Ok(if path.contains("source_branch=") {
                json!([{ "iid": 5, "title": "mr", "state": "opened",
                         "web_url": "https://gitlab.corp/g/app/-/merge_requests/5" }])
            } else {
                json!({ "head_pipeline": { "status": "success" } })
            })
        }

        fn post(
            &self,
            _: &pitwall_core::accounts::Account,
            _: &pitwall_core::accounts::Secret,
            path: &str,
            body: &serde_json::Value,
        ) -> Result<(u16, serde_json::Value), pitwall_core::accounts::probe::CheckError> {
            self.calls
                .lock()
                .unwrap()
                .push(format!("POST {path} {}", body["target_branch"]));
            Ok((
                201,
                json!({ "web_url": "https://gitlab.corp/g/app/-/merge_requests/6" }),
            ))
        }
    }

    /// origin이 연결된 GitLab이면 내보내기 상태에 `gitlab`, PR 만들기는 MR, 칩은 MR과 파이프라인.
    #[tokio::test]
    async fn connected_gitlab_drives_ship_and_chip() {
        let dir = tempfile::tempdir().unwrap();
        let mut st = state(dir.path());
        let http = Arc::new(FakeGitlab::default());
        st.gitlab = http.clone();
        let mut account = pitwall_core::accounts::Account {
            id: uuid::Uuid::new_v4(),
            provider: pitwall_core::accounts::Provider::Gitlab,
            kind: None,
            base_url: "https://gitlab.corp".into(),
            email: None,
            label: None,
            allow_insecure: false,
            login: Some("kim".into()),
            display_name: None,
            verified_at: None,
        };
        st.accounts.insert_for_tests(
            account.clone(),
            pitwall_core::accounts::Secret::new("glpat-1".into()),
        );
        let (repo, id) = repo_project(&st, dir.path());
        let ok = pitwall_core::process::command("git")
            .arg("-C")
            .arg(&repo)
            .args(["remote", "add", "origin", "git@gitlab.corp:g/app.git"])
            .status()
            .unwrap()
            .success();
        assert!(ok);

        let (s, _, body) = send(&st, get(&ship_url(&id, &repo))).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert_eq!(
            (
                parse(&body)["gitlab"].clone(),
                parse(&body)["github"].clone()
            ),
            (json!(true), json!(false))
        );

        let root = repo.to_string_lossy().to_string();
        let pr = json!({ "root": root, "base": "origin/develop", "title": "t" });
        let (s, _, body) = send(
            &st,
            json_req("POST", &format!("/api/projects/{id}/ship/pr"), pr),
        )
        .await;
        assert_eq!(s, StatusCode::CREATED, "{body}");
        assert_eq!(
            parse(&body)["url"],
            "https://gitlab.corp/g/app/-/merge_requests/6"
        );
        assert_eq!(
            http.calls.lock().unwrap().last().unwrap(),
            "POST /api/v4/projects/g%2Fapp/merge_requests \"develop\""
        );

        let tag = uuid::Uuid::new_v4();
        let sid = st
            .board
            .register_owned(
                tag,
                repo.clone(),
                Some("feat/a".into()),
                jiff::Timestamp::now(),
            )
            .id;
        let (s, _, body) = send(&st, get(&format!("/api/sessions/{sid}/pr"))).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        let v = parse(&body);
        assert_eq!(
            (
                v["pr"]["number"].clone(),
                v["pr"]["ci"].clone(),
                v["pr"]["gitlab"].clone()
            ),
            (json!(5), json!("pass"), json!(true))
        );

        // 계정 주소가 다르면 GitLab으로 보지 않는다.
        account.base_url = "https://other".into();
        let dir2 = tempfile::tempdir().unwrap();
        let mut st2 = state(dir2.path());
        st2.gitlab = http.clone();
        st2.accounts.insert_for_tests(
            account,
            pitwall_core::accounts::Secret::new("glpat-1".into()),
        );
        let (repo2, id2) = repo_project(&st2, dir2.path());
        let _ = pitwall_core::process::command("git")
            .arg("-C")
            .arg(&repo2)
            .args(["remote", "add", "origin", "git@gitlab.corp:g/app.git"])
            .status();
        let (_, _, body) = send(&st2, get(&ship_url(&id2, &repo2))).await;
        assert_eq!(parse(&body)["gitlab"], json!(false));
    }

    /// PR 칩: github.com origin이면 `gh` 한 번, 1분 안엔 캐시, `refresh`면 다시. 없는 세션 404.
    #[tokio::test]
    async fn session_pr_chip_caches_and_refreshes() {
        let dir = tempfile::tempdir().unwrap();
        let mut st = state(dir.path());
        let gh = Arc::new(CountingGh(Default::default()));
        st.gh_pr = gh.clone();
        let (repo, _) = repo_project(&st, dir.path());
        let ok = pitwall_core::process::command("git")
            .arg("-C")
            .arg(&repo)
            .args(["remote", "add", "origin", "https://github.com/o/r.git"])
            .status()
            .unwrap()
            .success();
        assert!(ok);
        let tag = uuid::Uuid::new_v4();
        let id = st
            .board
            .register_owned(tag, repo, Some("feat/a".into()), jiff::Timestamp::now())
            .id;
        let calls = || gh.0.load(std::sync::atomic::Ordering::SeqCst);

        // 처음 열리는 동안 같은 세션을 다시 열어도 조회는 한 번만 한다.
        let url = format!("/api/sessions/{id}/pr");
        let ((s, _, body), (_, _, second)) =
            tokio::join!(send(&st, get(&url)), send(&st, get(&url)));
        assert_eq!(body, second);
        assert_eq!(calls(), 1, "동시 요청이 같은 조회를 기다린다");
        assert_eq!(s, StatusCode::OK, "{body}");
        let v = parse(&body);
        assert_eq!(v["pr"]["number"], 7);
        assert_eq!(v["pr"]["state"], "open");
        assert_eq!(v["pr"]["ci"], "fail");
        assert_eq!(v["pr"]["failed"], 1);
        send(&st, get(&format!("/api/sessions/{id}/pr"))).await;
        assert_eq!(calls(), 1, "1분 안엔 다시 묻지 않는다");
        send(&st, get(&format!("/api/sessions/{id}/pr?refresh=1"))).await;
        assert_eq!(calls(), 2);

        let (s, _, _) = send(&st, get("/api/sessions/nope/pr")).await;
        assert_eq!(s, StatusCode::NOT_FOUND);
    }

    fn session_hook(st: &AppState, kind: pitwall_core::hooks::HookKind, id: &str) {
        owned_hook(
            &st.board,
            kind,
            id,
            &std::env::temp_dir(),
            jiff::Timestamp::now(),
        );
    }

    fn dismiss(id: &str) -> Request<Body> {
        authed("DELETE", &format!("/api/sessions/{id}"))
            .body(Body::empty())
            .unwrap()
    }

    /// 끝-끝: 끝난 세션을 지우면 204, 목록에서 빠지고 WebSocket으로 session.removed가 온다.
    #[tokio::test]
    async fn dismiss_ended_session_streams_removed() {
        use futures_util::StreamExt;
        use pitwall_core::hooks::HookKind;
        let dir = tempfile::tempdir().unwrap();
        let (st, port) = serve_on_random_port(dir.path()).await;
        let mut local = st.clone();
        local.port = 7311;
        session_hook(&st, HookKind::SessionStart, "done");
        session_hook(&st, HookKind::SessionEnd, "done");
        st.board.flush();
        let mut ws = connect_ws(port).await;

        let (s, _, body) = send(&local, dismiss("done")).await;
        assert_eq!(s, StatusCode::NO_CONTENT, "{body}");
        assert!(body.is_empty());
        let (_, _, body) = send(
            &local,
            authed("GET", "/api/sessions").body(Body::empty()).unwrap(),
        )
        .await;
        assert_eq!(parse(&body), json!([]));

        let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
        loop {
            let msg = tokio::time::timeout_at(deadline, ws.next())
                .await
                .expect("session.removed가 와야 한다")
                .unwrap()
                .unwrap();
            let v: serde_json::Value = serde_json::from_str(msg.to_text().unwrap()).unwrap();
            if v["type"] == "session.removed" {
                assert_eq!(v, json!({"type": "session.removed", "session_id": "done"}));
                break;
            }
        }
    }

    fn rename(id: &str, body: serde_json::Value) -> Request<Body> {
        authed("PATCH", &format!("/api/sessions/{id}"))
            .header("content-type", "application/json")
            .body(Body::from(body.to_string()))
            .unwrap()
    }

    /// 탭 이름 바꾸기: 200과 바뀐 세션, 비우면 자동 이름(null), 오류는 400/404, 토큰 필요.
    #[tokio::test]
    async fn rename_session_sets_clears_and_validates() {
        use pitwall_core::hooks::HookKind;
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        session_hook(&st, HookKind::UserPromptSubmit, "live");

        let (s, _, body) = send(&st, rename("live", json!({"name": " 로그인 "}))).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert_eq!(parse(&body)["name"], "로그인");
        assert_eq!(st.board.sessions(None)[0].name.as_deref(), Some("로그인"));

        let (s, _, body) = send(&st, rename("live", json!({"name": null}))).await;
        assert_eq!(s, StatusCode::OK);
        assert_eq!(parse(&body)["name"], serde_json::Value::Null);

        let (s, _, body) = send(&st, rename("live", json!({"name": "a".repeat(41)}))).await;
        assert_eq!(s, StatusCode::BAD_REQUEST);
        assert!(parse(&body)["error"].is_string());
        assert_eq!(
            send(&st, rename("nope", json!({"name": "a"}))).await.0,
            StatusCode::NOT_FOUND
        );
        let r = req("PATCH", "/api/sessions/live")
            .header("content-type", "application/json")
            .body(Body::from(r#"{"name":"a"}"#))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::UNAUTHORIZED);
        assert_eq!(st.board.sessions(None)[0].name, None);
    }

    pub(super) fn json_req(method: &str, path: &str, body: serde_json::Value) -> Request<Body> {
        authed(method, path)
            .header("content-type", "application/json")
            .body(Body::from(body.to_string()))
            .unwrap()
    }

    /// 세션 그: 만들기·이름 바꾸기·풀기, PATCH로 옮기기(이름은 그대로),
    /// 풀면 그 그룹의 세션은 "그룹 없음"이 된다. 토큰 필요.
    #[tokio::test]
    async fn session_groups_api() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        std::fs::create_dir_all(&proj).unwrap();
        let st = state(dir.path());
        let id = st.board.add_project(&proj).unwrap().id;
        owned_hook(
            &st.board,
            pitwall_core::hooks::HookKind::SessionStart,
            "live",
            &proj,
            jiff::Timestamp::now(),
        );
        st.board.rename("live", Some("로그인")).unwrap();

        let groups = format!("/api/projects/{id}/groups");
        let (s, _, body) = send(&st, json_req("POST", &groups, json!({"name": " 대응 "}))).await;
        assert_eq!(s, StatusCode::CREATED, "{body}");
        let g = parse(&body)["id"].as_str().unwrap().to_owned();
        assert_eq!(parse(&body)["name"], "대응");
        let (s, _, body) = send(&st, json_req("POST", &groups, json!({"name": "대응"}))).await;
        assert_eq!(s, StatusCode::BAD_REQUEST, "같은 이름 {body}");
        let (s, _, _) = send(
            &st,
            json_req("POST", "/api/projects/nope/groups", json!({"name": "x"})),
        )
        .await;
        assert_eq!(s, StatusCode::NOT_FOUND);
        let (_, _, body) = send(
            &st,
            authed("GET", "/api/projects").body(Body::empty()).unwrap(),
        )
        .await;
        assert_eq!(
            parse(&body)[0]["groups"],
            json!([{"id": g, "name": "대응"}])
        );

        let (s, _, body) = send(
            &st,
            json_req("PATCH", &format!("{groups}/{g}"), json!({"name": "CS"})),
        )
        .await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert_eq!(parse(&body)["name"], "CS");
        let (s, _, _) = send(
            &st,
            json_req("PATCH", &format!("{groups}/nope"), json!({"name": "x"})),
        )
        .await;
        assert_eq!(s, StatusCode::NOT_FOUND);

        // 순서 옮기기: position만 보내면 이름은 그대로. 둘 다 없으면 400.
        let (s, _, body) = send(&st, json_req("POST", &groups, json!({"name": "개발"}))).await;
        assert_eq!(s, StatusCode::CREATED, "{body}");
        let g2 = parse(&body)["id"].as_str().unwrap().to_owned();
        let (s, _, body) = send(
            &st,
            json_req("PATCH", &format!("{groups}/{g2}"), json!({"position": 0})),
        )
        .await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert_eq!(parse(&body)["name"], "개발");
        let (_, _, body) = send(
            &st,
            authed("GET", "/api/projects").body(Body::empty()).unwrap(),
        )
        .await;
        assert_eq!(
            parse(&body)[0]["groups"],
            json!([{"id": g2, "name": "개발"}, {"id": g, "name": "CS"}])
        );
        let (s, _, _) = send(&st, json_req("PATCH", &format!("{groups}/{g2}"), json!({}))).await;
        assert_eq!(s, StatusCode::BAD_REQUEST);
        let (s, _, _) = send(
            &st,
            json_req("DELETE", &format!("{groups}/{g2}"), json!({})),
        )
        .await;
        assert_eq!(s, StatusCode::NO_CONTENT);

        // 옮기기: 그룹만 보내면 이름은 그대로. 빈 본문은 아무것도 바꾸지 않는다.
        let (s, _, body) = send(
            &st,
            json_req("PATCH", "/api/sessions/live", json!({"group": g})),
        )
        .await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert_eq!(parse(&body)["group"], g.as_str());
        assert_eq!(parse(&body)["name"], "로그인");
        let (_, _, body) = send(&st, json_req("PATCH", "/api/sessions/live", json!({}))).await;
        assert_eq!(parse(&body)["name"], "로그인");
        assert_eq!(parse(&body)["group"], g.as_str());
        let (s, _, _) = send(
            &st,
            json_req("PATCH", "/api/sessions/live", json!({"group": "nope"})),
        )
        .await;
        assert_eq!(s, StatusCode::BAD_REQUEST);
        // 이름만 바꾸면 그룹은 그대로.
        let (_, _, body) = send(
            &st,
            json_req("PATCH", "/api/sessions/live", json!({"name": null})),
        )
        .await;
        assert_eq!(parse(&body)["name"], serde_json::Value::Null);
        assert_eq!(parse(&body)["group"], g.as_str());

        // 풀기: 세션에서 지운다(기록에는 그룹이 없다, 8.1 "세션 그룹" 2026-12-04).
        let r = req("DELETE", &format!("{groups}/{g}"))
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::UNAUTHORIZED);
        let r = authed("DELETE", &format!("{groups}/{g}"))
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::NO_CONTENT);
        assert_eq!(st.board.sessions(None)[0].group, None);
        let r = authed("DELETE", &format!("{groups}/{g}"))
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::NOT_FOUND);
        let config = std::fs::read_to_string(dir.path().join("config.toml")).unwrap();
        assert!(!config.contains("groups"), "{config}");
    }

    #[tokio::test]
    async fn dismiss_errors_and_requires_token() {
        use pitwall_core::hooks::HookKind;
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        session_hook(&st, HookKind::SessionStart, "done");
        session_hook(&st, HookKind::SessionEnd, "done");
        session_hook(&st, HookKind::UserPromptSubmit, "live");

        let r = req("DELETE", "/api/sessions/done")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::UNAUTHORIZED);

        let (s, _, body) = send(&st, dismiss("live")).await;
        assert_eq!(s, StatusCode::BAD_REQUEST);
        assert!(parse(&body)["error"].is_string());
        assert_eq!(send(&st, dismiss("nope")).await.0, StatusCode::NOT_FOUND);
        assert_eq!(
            st.board.sessions(None).len(),
            2,
            "실패한 요청은 아무것도 지우지 않는다"
        );
    }

    #[tokio::test]
    async fn create_session_errors() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (repo, project_id) = repo_project(&st, dir.path());

        let (s, _, _) = send(
            &st,
            create(json!({"project_id": "nope", "location": "main_folder"})),
        )
        .await;
        assert_eq!(s, StatusCode::NOT_FOUND);

        let (s, _, body) = send(
            &st,
            create(json!({"project_id": project_id, "location": "new_worktree", "branch": "a b"})),
        )
        .await;
        assert_eq!(s, StatusCode::BAD_REQUEST, "{body}");
        assert!(
            parse(&body)["error"]
                .as_str()
                .unwrap()
                .contains("whitespace")
        );

        let (s, _, _) = send(
            &st,
            create(json!({"project_id": project_id, "location": "existing_worktree", "worktree": dir.path()})),
        )
        .await;
        assert_eq!(s, StatusCode::BAD_REQUEST);

        // git 실패: 이미 있는 브랜치. git 오류 메시지를 그대로 돌려준다.
        let ok = pitwall_core::process::command("git")
            .arg("-C")
            .arg(&repo)
            .args(["branch", "taken"])
            .status()
            .unwrap()
            .success();
        assert!(ok);
        let (s, _, body) = send(
            &st,
            create(
                json!({"project_id": project_id, "location": "new_worktree", "branch": "taken"}),
            ),
        )
        .await;
        assert_eq!(s, StatusCode::UNPROCESSABLE_ENTITY, "{body}");
        assert!(parse(&body)["error"].as_str().unwrap().contains("taken"));

        let (s, _, _) = send(
            &st,
            create(json!({"project_id": project_id, "location": "somewhere"})),
        )
        .await;
        assert!(s.is_client_error());
        assert!(
            st.board.sessions(None).is_empty(),
            "실패하면 세션을 만들지 않는다"
        );
    }

    #[tokio::test]
    async fn unknown_hook_404_and_bad_json_400() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let r = authed("POST", "/hooks/Bogus")
            .body(Body::from("{}"))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::NOT_FOUND);
        let r = authed("POST", "/hooks/Stop")
            .body(Body::from("not json"))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::BAD_REQUEST);
    }

    #[tokio::test]
    async fn project_crud() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        std::fs::create_dir_all(&proj).unwrap();
        let st = state(dir.path());

        let add = |p: &std::path::Path| {
            authed("POST", "/api/projects")
                .header(header::CONTENT_TYPE, "application/json")
                .body(json_body(json!({ "path": p })))
                .unwrap()
        };
        let (s, _, body) = send(&st, add(&proj)).await;
        assert_eq!(s, StatusCode::CREATED);
        let id = serde_json::from_str::<serde_json::Value>(&body).unwrap()["id"]
            .as_str()
            .unwrap()
            .to_owned();
        assert_eq!(send(&st, add(&proj)).await.0, StatusCode::CONFLICT);
        assert_eq!(
            send(&st, add(&proj.join("nope"))).await.0,
            StatusCode::BAD_REQUEST
        );

        let (_, _, body) = send(
            &st,
            authed("GET", "/api/projects").body(Body::empty()).unwrap(),
        )
        .await;
        let v: serde_json::Value = serde_json::from_str(&body).unwrap();
        assert_eq!(v[0]["name"], "app");
        assert_eq!(v[0]["session_count"], 0);

        let del = || {
            authed("DELETE", &format!("/api/projects/{id}"))
                .body(Body::empty())
                .unwrap()
        };
        assert_eq!(send(&st, del()).await.0, StatusCode::NO_CONTENT);
        assert_eq!(send(&st, del()).await.0, StatusCode::NOT_FOUND);
    }

    /// 프로젝트 해제: 그 프로젝트의 세션은 중지하고 보드에서 지운다(끝난 것 포함, DESIGN.md 6.1).
    #[tokio::test]
    async fn removing_project_ends_its_owned_sessions() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        std::fs::create_dir_all(&proj).unwrap();
        let st = state(dir.path());
        let p = st.board.add_project(&proj).unwrap();
        let now = jiff::Timestamp::now();
        let live = st
            .board
            .register_owned_in(
                &p.id,
                uuid::Uuid::new_v4(),
                proj.clone(),
                None,
                None,
                pitwall_core::agent::Agent::Claude,
                now,
            )
            .unwrap();
        let done = st
            .board
            .register_owned_in(
                &p.id,
                uuid::Uuid::new_v4(),
                proj.clone(),
                None,
                None,
                pitwall_core::agent::Agent::Claude,
                now,
            )
            .unwrap();
        st.launcher.stop(&done.id).unwrap();
        assert_eq!(st.board.sessions(Some(&p.id)).len(), 2);

        let del = authed("DELETE", &format!("/api/projects/{}", p.id))
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, del).await.0, StatusCode::NO_CONTENT);
        let left = st.board.sessions(None);
        assert!(left.is_empty(), "{left:?}");
        assert!(st.board.owned_tag(&live.id).is_none());
    }

    /// 실제 소켓으로 WebSocket 연결: 토큰 프로토콜, 스냅샷, 실시간 upsert.
    #[tokio::test]
    async fn websocket_streams_session_upserts() {
        use tokio_tungstenite::tungstenite::client::IntoClientRequest;

        let dir = tempfile::tempdir().unwrap();
        let listener = tokio::net::TcpListener::bind(bind_addr(0)).await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let mut st = state(dir.path());
        st.port = port;
        let board = st.board.clone();
        tokio::spawn(async move { axum::serve(listener, router(st)).await });

        // 토큰 없이 연결하면 거절
        let url = format!("ws://127.0.0.1:{port}/ws");
        assert!(
            tokio_tungstenite::connect_async(url.as_str())
                .await
                .is_err()
        );

        let mut request = url.as_str().into_client_request().unwrap();
        request.headers_mut().insert(
            header::SEC_WEBSOCKET_PROTOCOL,
            format!("pitwall, {TOKEN}").parse().unwrap(),
        );
        let (mut ws, resp) = tokio_tungstenite::connect_async(request).await.unwrap();
        assert_eq!(
            resp.headers().get(header::SEC_WEBSOCKET_PROTOCOL).unwrap(),
            "pitwall"
        );
        assert!(read_snapshot(&mut ws).await.is_empty());

        let payload = pitwall_core::hooks::HookPayload {
            session_id: "s1".into(),
            cwd: Some(dir.path().to_owned()),
            ..Default::default()
        };
        owned_hook(
            &board,
            pitwall_core::hooks::HookKind::Stop,
            &payload.session_id,
            dir.path(),
            jiff::Timestamp::now(),
        );
        board.flush();

        let v = next_skipping_removed(&mut ws).await;
        assert_eq!(v["type"], "session.upserted");
        assert_eq!(v["session"]["id"], "s1");
        assert_eq!(v["session"]["status"], "idle");
    }

    pub(super) type Ws = tokio_tungstenite::WebSocketStream<
        tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>,
    >;

    /// 다음 메시지. 새로 묶인 owned 세션의 옛 id(tag) `session.removed`는 건너뛴다.
    async fn next_skipping_removed(ws: &mut Ws) -> serde_json::Value {
        use futures_util::StreamExt;
        loop {
            let msg = tokio::time::timeout(Duration::from_secs(5), ws.next())
                .await
                .unwrap()
                .unwrap()
                .unwrap();
            let v: serde_json::Value = serde_json::from_str(msg.to_text().unwrap()).unwrap();
            if v["type"] != "session.removed" {
                return v;
            }
        }
    }

    pub(super) async fn serve_on_random_port(dir: &std::path::Path) -> (AppState, u16) {
        let listener = tokio::net::TcpListener::bind(bind_addr(0)).await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let mut st = state(dir);
        st.port = port;
        let app = router(st.clone());
        tokio::spawn(async move { axum::serve(listener, app).await });
        (st, port)
    }

    pub(super) async fn connect_ws(port: u16) -> Ws {
        use tokio_tungstenite::tungstenite::client::IntoClientRequest;
        let mut request = format!("ws://127.0.0.1:{port}/ws")
            .into_client_request()
            .unwrap();
        request.headers_mut().insert(
            header::SEC_WEBSOCKET_PROTOCOL,
            format!("pitwall, {TOKEN}").parse().unwrap(),
        );
        tokio_tungstenite::connect_async(request).await.unwrap().0
    }

    /// 연결 직후 스냅샷(`board.snapshot_begin` … `board.snapshot_end`)을 읽고 그 사이 세션 id를 돌려준다.
    pub(super) async fn read_snapshot(ws: &mut Ws) -> Vec<String> {
        use futures_util::StreamExt;
        let mut next = async || -> serde_json::Value {
            let msg = tokio::time::timeout(Duration::from_secs(5), ws.next())
                .await
                .unwrap()
                .unwrap()
                .unwrap();
            serde_json::from_str(msg.to_text().unwrap()).unwrap()
        };
        assert_eq!(next().await, json!({"type": "board.snapshot_begin"}));
        let mut ids = Vec::new();
        loop {
            let v = next().await;
            if v == json!({"type": "board.snapshot_end"}) {
                return ids;
            }
            // 팀은 세션 뒤에 온다(DESIGN.md 6.2). 세션 id만 모은다.
            if v["type"] == "team.upserted" {
                continue;
            }
            assert_eq!(v["type"], "session.upserted", "{v}");
            ids.push(v["session"]["id"].as_str().unwrap().to_owned());
        }
    }

    /// 큰 붙여넣기(한도 안)는 받고, 한도를 넘는 메시지는 그 연결을 닫는다.
    #[tokio::test]
    async fn websocket_limits_client_message_size() {
        use futures_util::StreamExt;
        let dir = tempfile::tempdir().unwrap();
        let (st, port) = serve_on_random_port(dir.path()).await;
        let mut ws = connect_ws(port).await;
        read_snapshot(&mut ws).await;

        let paste = "x".repeat(2 * 1024 * 1024);
        ws_send(
            &mut ws,
            json!({"type": "pty.input", "session_id": "nope", "data": paste}),
        )
        .await;
        owned_hook(
            &st.board,
            pitwall_core::hooks::HookKind::Stop,
            "s1",
            dir.path(),
            jiff::Timestamp::now(),
        );
        st.board.flush();
        let v = next_skipping_removed(&mut ws).await;
        assert_eq!(
            v["type"], "session.upserted",
            "2 MiB 붙여넣기 뒤에도 연결은 살아 있다"
        );

        let too_big = "x".repeat(ws::MAX_CLIENT_MESSAGE + 1);
        let _ = futures_util::SinkExt::send(
            &mut ws,
            tokio_tungstenite::tungstenite::Message::text(too_big),
        )
        .await;
        let closed = tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                match ws.next().await {
                    None | Some(Err(_)) => return true,
                    Some(Ok(m)) if m.is_close() => return true,
                    Some(Ok(_)) => {}
                }
            }
        })
        .await
        .expect("한도를 넘으면 연결이 닫혀야 한다");
        assert!(closed);
    }

    /// 연결하면 지금 세션을 틀에 감싼 스냅샷으로 받는다 (DESIGN.md 6.2).
    #[tokio::test]
    async fn websocket_sends_framed_snapshot_on_connect() {
        let dir = tempfile::tempdir().unwrap();
        let (st, port) = serve_on_random_port(dir.path()).await;
        owned_hook(
            &st.board,
            pitwall_core::hooks::HookKind::Stop,
            "s1",
            dir.path(),
            jiff::Timestamp::now(),
        );
        let mut ws = connect_ws(port).await;
        assert_eq!(read_snapshot(&mut ws).await, vec!["s1".to_owned()]);
    }

    /// 서버가 `/ws` 연결을 셀 때까지 기다린다 (연결 직후에는 아직 안 셌을 수 있다).
    async fn wait_for_ws_clients(st: &AppState, n: usize) {
        for _ in 0..500 {
            if st.ws_clients.load(std::sync::atomic::Ordering::SeqCst) == n {
                return;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        panic!("ws client count never reached {n}");
    }

    pub(super) async fn ws_send(ws: &mut Ws, v: serde_json::Value) {
        use futures_util::SinkExt;
        use tokio_tungstenite::tungstenite::Message;
        ws.send(Message::text(v.to_string())).await.unwrap();
    }

    /// `session_id`의 pty.output을 모아 `needle`이 나올 때까지 읽는다. 다른 메시지는 건너뛴다.
    async fn read_output_until(ws: &mut Ws, session_id: &str, needle: &str) -> String {
        use base64::Engine;
        use futures_util::StreamExt;
        let mut seen = Vec::new();
        let deadline = tokio::time::Instant::now() + Duration::from_secs(15);
        loop {
            let text = String::from_utf8_lossy(&seen).into_owned();
            if text.contains(needle) {
                return text;
            }
            let msg = tokio::time::timeout_at(deadline, ws.next())
                .await
                .unwrap_or_else(|_| panic!("timeout waiting for {needle:?}: {text:?}"))
                .unwrap()
                .unwrap();
            let Ok(text) = msg.to_text() else { continue };
            let v: serde_json::Value = serde_json::from_str(text).unwrap();
            // id가 바뀌기 전에 나온 출력이 버퍼에 남아 있을 수 있다. 찾는 id의 출력만 모은다.
            if v["type"] == "pty.output" && v["session_id"] == session_id {
                let data = base64::engine::general_purpose::STANDARD
                    .decode(v["data"].as_str().unwrap())
                    .unwrap();
                seen.extend_from_slice(&data);
            }
        }
    }

    /// 그 세션의 첫 `pty.output` 메시지.
    async fn first_output(ws: &mut Ws, session_id: &str) -> serde_json::Value {
        use futures_util::StreamExt;
        let deadline = tokio::time::Instant::now() + Duration::from_secs(15);
        loop {
            let msg = tokio::time::timeout_at(deadline, ws.next())
                .await
                .expect("timeout waiting for pty.output")
                .unwrap()
                .unwrap();
            let Ok(text) = msg.to_text() else { continue };
            let v: serde_json::Value = serde_json::from_str(text).unwrap();
            if v["type"] == "pty.output" && v["session_id"] == session_id {
                return v;
            }
        }
    }

    /// WebSocket 터미널: attach → 입력 → 출력, 새로 연결하면 그려 둔 화면으로 복원.
    #[tokio::test]
    async fn websocket_pty_attach_input_and_restore() {
        let dir = tempfile::tempdir().unwrap();
        let (st, port) = serve_on_random_port(dir.path()).await;
        let (_, project_id) = repo_project(&st, dir.path());
        let launcher = st.launcher.clone();
        let session = tokio::task::spawn_blocking(move || {
            launcher.launch(&pitwall_core::launch::LaunchRequest {
                project_id,
                location: pitwall_core::launch::Location::MainFolder,
                branch: None,
                base: None,
                worktree: None,
                prompt: None,
                resume: false,
                team: None,
                member: None,
                codex_reviewer: None,
                claude_permission: None,
                agent: Default::default(),
            })
        })
        .await
        .unwrap()
        .unwrap();
        let id = session.id.clone();

        let mut ws = connect_ws(port).await;
        ws_send(&mut ws, json!({"type": "pty.attach", "session_id": id})).await;
        ws_send(
            &mut ws,
            json!({"type": "pty.resize", "session_id": id, "cols": 100, "rows": 40}),
        )
        .await;
        let line = if cfg!(windows) {
            "set /a 6000+1234\r\n"
        } else {
            "echo $((6000+1234))\n"
        };
        ws_send(
            &mut ws,
            json!({"type": "pty.input", "session_id": id, "data": line}),
        )
        .await;
        read_output_until(&mut ws, &id, "7234").await;

        // 새로고침: 새 연결에서 attach하면 그려 둔 화면이 먼저, `reset`으로 한 메시지에 온다.
        let mut ws2 = connect_ws(port).await;
        ws_send(&mut ws2, json!({"type": "pty.attach", "session_id": id})).await;
        let first = first_output(&mut ws2, &id).await;
        assert_eq!(first["reset"], true);
        assert_eq!(first["sizes"][0]["offset"], 0);
        let data = {
            use base64::Engine;
            base64::engine::general_purpose::STANDARD
                .decode(first["data"].as_str().unwrap())
                .unwrap()
        };
        assert!(String::from_utf8_lossy(&data).contains("7234"));

        // 첫 hook으로 id가 바뀌어도 같은 터미널이 이어진다. 출력에는 새 id를 쓴다.
        let tag = session.origin.tag();
        st.board.handle_hook_tagged(
            pitwall_core::hooks::HookKind::SessionStart,
            &pitwall_core::hooks::HookPayload {
                session_id: "claude-1".into(),
                cwd: Some(dir.path().to_owned()),
                ..Default::default()
            },
            Some(tag),
            jiff::Timestamp::now(),
        );
        let line = if cfg!(windows) {
            "set /a 1000+2345\r\n"
        } else {
            "echo $((1000+2345))\n"
        };
        // 옛 id(tag)로 보낸 입력도 받는다.
        ws_send(
            &mut ws,
            json!({"type": "pty.input", "session_id": id, "data": line}),
        )
        .await;
        read_output_until(&mut ws, "claude-1", "3345").await;

        st.launcher.stop("claude-1").unwrap();
    }

    #[tokio::test]
    async fn websocket_confirms_review_only_for_the_selected_live_conversation() {
        use futures_util::StreamExt;
        use pitwall_core::hooks::{HookKind, HookPayload};
        let dir = tempfile::tempdir().unwrap();
        let (st, port) = serve_on_random_port(dir.path()).await;
        let (repo, project_id) = repo_project(&st, dir.path());
        let launcher = st.launcher.clone();
        let session = tokio::task::spawn_blocking(move || {
            launcher.launch_in(&project_id, None, repo, Default::default(), vec![])
        })
        .await
        .unwrap()
        .unwrap();
        let tag = session.origin.tag();
        let payload = HookPayload {
            session_id: "review".into(),
            ..Default::default()
        };
        st.board.handle_hook_tagged(
            HookKind::UserPromptSubmit,
            &payload,
            Some(tag),
            jiff::Timestamp::now(),
        );
        let mut ws = connect_ws(port).await;
        read_snapshot(&mut ws).await;
        for (input_id, conversation, accepted) in [
            (1, "other", false),
            (2, "review", true),
            (3, "review", false),
            (4, "review", false),
        ] {
            if input_id == 3 {
                st.board.handle_hook_tagged(
                    HookKind::PermissionRequest,
                    &payload,
                    Some(tag),
                    jiff::Timestamp::now(),
                );
            } else if input_id == 4 {
                st.launcher.stop(&session.id).unwrap();
            }
            ws_send(&mut ws, json!({"type":"pty.review_input", "session_id":session.id, "conversation_id":conversation, "input_id":input_id, "data":"\u{1b}[200~test\u{1b}[201~"})).await;
            let response = tokio::time::timeout(Duration::from_secs(3), async {
                loop {
                    let msg = ws.next().await.unwrap().unwrap();
                    let v: serde_json::Value =
                        serde_json::from_str(msg.to_text().unwrap()).unwrap();
                    if v["type"] == "pty.review_result" {
                        break v;
                    }
                }
            })
            .await
            .unwrap();
            assert_eq!(
                response,
                json!({"type":"pty.review_result","session_id":session.id,"input_id":input_id,"accepted":accepted})
            );
        }
    }

    /// 버린 입력은 보낸 연결에 `pty.input_failed`로 알린다 (DESIGN.md 6.2). 보드에 없는 id는 지금처럼 무시한다.
    #[tokio::test]
    async fn websocket_reports_input_the_pty_did_not_take() {
        use futures_util::StreamExt;
        let dir = tempfile::tempdir().unwrap();
        let (st, port) = serve_on_random_port(dir.path()).await;
        let (_, project_id) = repo_project(&st, dir.path());
        let launcher = st.launcher.clone();
        let session = tokio::task::spawn_blocking(move || {
            launcher.launch(&pitwall_core::launch::LaunchRequest {
                project_id,
                location: pitwall_core::launch::Location::MainFolder,
                branch: None,
                base: None,
                worktree: None,
                prompt: None,
                resume: false,
                team: None,
                member: None,
                codex_reviewer: None,
                claude_permission: None,
                agent: Default::default(),
            })
        })
        .await
        .unwrap()
        .unwrap();
        let id = session.id.clone();
        let mut ws = connect_ws(port).await;
        read_snapshot(&mut ws).await;
        st.launcher.stop(&id).unwrap();

        // 프로세스가 끝나 입력이 닫힐 때까지 입력을 다시 보낸다.
        let deadline = tokio::time::Instant::now() + Duration::from_secs(15);
        'outer: loop {
            ws_send(
                &mut ws,
                json!({"type": "pty.input", "session_id": id, "data": "x", "input_id": 17}),
            )
            .await;
            let tick = tokio::time::Instant::now() + Duration::from_millis(200);
            loop {
                assert!(
                    tokio::time::Instant::now() < deadline,
                    "pty.input_failed never came"
                );
                let Ok(msg) = tokio::time::timeout_at(tick, ws.next()).await else {
                    continue 'outer;
                };
                let msg = msg.unwrap().unwrap();
                let Ok(v) = serde_json::from_str::<serde_json::Value>(msg.to_text().unwrap_or(""))
                else {
                    continue;
                };
                if v["type"] == "pty.input_failed" {
                    assert_eq!(v["session_id"], id.as_str());
                    assert_eq!(v["input_id"], 17);
                    break 'outer;
                }
            }
        }

        // 보드에 없는 id는 알리지 않는다: 다음 메시지는 보드 이벤트다.
        ws_send(
            &mut ws,
            json!({"type": "pty.input", "session_id": "nope", "data": "x"}),
        )
        .await;
        owned_hook(
            &st.board,
            pitwall_core::hooks::HookKind::Stop,
            "s-other",
            dir.path(),
            jiff::Timestamp::now(),
        );
        st.board.flush();
        loop {
            let msg = tokio::time::timeout(Duration::from_secs(5), ws.next())
                .await
                .unwrap()
                .unwrap()
                .unwrap();
            let v: serde_json::Value = serde_json::from_str(msg.to_text().unwrap()).unwrap();
            assert_ne!(v["session_id"], "nope", "{v}");
            if v["type"] == "session.upserted" && v["session"]["id"] == "s-other" {
                break;
            }
        }
    }

    /// 오래 켜 두기 (DESIGN.md M6.7): detach 뒤에는 그 터미널 출력이 오지 않고,
    /// 다시 attach하면 그 사이 출력까지 그려 둔 화면으로 온다.
    #[tokio::test]
    async fn websocket_pty_detach_stops_output_until_attach() {
        use futures_util::StreamExt;
        let dir = tempfile::tempdir().unwrap();
        let (st, port) = serve_on_random_port(dir.path()).await;
        let (_, project_id) = repo_project(&st, dir.path());
        let launcher = st.launcher.clone();
        let session = tokio::task::spawn_blocking(move || {
            launcher.launch(&pitwall_core::launch::LaunchRequest {
                project_id,
                location: pitwall_core::launch::Location::MainFolder,
                branch: None,
                base: None,
                worktree: None,
                prompt: None,
                resume: false,
                team: None,
                member: None,
                codex_reviewer: None,
                claude_permission: None,
                agent: Default::default(),
            })
        })
        .await
        .unwrap()
        .unwrap();
        let id = session.id.clone();

        let mut ws = connect_ws(port).await;
        ws_send(&mut ws, json!({"type": "pty.attach", "session_id": id})).await;
        let line = if cfg!(windows) {
            "set /a 6000+1234\r\n"
        } else {
            "echo $((6000+1234))\n"
        };
        ws_send(
            &mut ws,
            json!({"type": "pty.input", "session_id": id, "data": line}),
        )
        .await;
        read_output_until(&mut ws, &id, "7234").await;

        ws_send(&mut ws, json!({"type": "pty.detach", "session_id": id})).await;
        let line = if cfg!(windows) {
            "set /a 1000+2345\r\n"
        } else {
            "echo $((1000+2345))\n"
        };
        ws_send(
            &mut ws,
            json!({"type": "pty.input", "session_id": id, "data": line}),
        )
        .await;
        // 다른 연결로 보면 출력은 나왔다.
        let mut watcher = connect_ws(port).await;
        ws_send(
            &mut watcher,
            json!({"type": "pty.attach", "session_id": id}),
        )
        .await;
        read_output_until(&mut watcher, &id, "3345").await;

        // detach한 연결에는 detach 뒤에 친 명령의 출력이 오지 않는다.
        // detach 전에 이미 큐에 들어간 출력(예: 7234 뒤 셸 프롬프트 "$ ")은 올 수 있으니
        // 메시지 종류가 아니라 내용으로 본다.
        use base64::Engine;
        let mut after_detach = Vec::new();
        let quiet_until = tokio::time::Instant::now() + Duration::from_millis(1500);
        while let Ok(Some(Ok(msg))) = tokio::time::timeout_at(quiet_until, ws.next()).await {
            let Ok(text) = msg.to_text() else { continue };
            let v: serde_json::Value = serde_json::from_str(text).unwrap();
            if v["type"] == "pty.output" {
                after_detach.extend(
                    base64::engine::general_purpose::STANDARD
                        .decode(v["data"].as_str().unwrap())
                        .unwrap(),
                );
            }
        }
        let after_detach = String::from_utf8_lossy(&after_detach);
        assert!(
            !after_detach.contains("2345") && !after_detach.contains("3345"),
            "detach 뒤 출력: {after_detach:?}"
        );

        // 다시 attach하면 그려 둔 화면부터 온다.
        ws_send(&mut ws, json!({"type": "pty.attach", "session_id": id})).await;
        read_output_until(&mut ws, &id, "3345").await;

        // 모르는 id의 detach는 무시하고 연결은 살아 있다.
        ws_send(&mut ws, json!({"type": "pty.detach", "session_id": "nope"})).await;
        ws_send(&mut ws, json!({"type": "pty.detach", "session_id": id})).await;
        ws_send(&mut ws, json!({"type": "pty.attach", "session_id": id})).await;
        read_output_until(&mut ws, &id, "3345").await;

        st.launcher.stop(&id).unwrap();
    }

    /// 잘못된 메시지나 없는 세션 attach는 연결을 끊지 않고 무시한다.
    #[tokio::test]
    async fn websocket_ignores_bad_pty_messages() {
        let dir = tempfile::tempdir().unwrap();
        let (st, port) = serve_on_random_port(dir.path()).await;
        let mut ws = connect_ws(port).await;
        read_snapshot(&mut ws).await;
        ws_send(&mut ws, json!({"type": "pty.attach", "session_id": "nope"})).await;
        ws_send(
            &mut ws,
            json!({"type": "pty.input", "session_id": "nope", "data": "x"}),
        )
        .await;
        ws_send(&mut ws, json!({"type": "bogus"})).await;
        ws_send(
            &mut ws,
            json!({"type": "pty.resize", "session_id": "nope", "cols": 0, "rows": 0}),
        )
        .await;

        // 연결은 살아 있다: 이후 이벤트를 계속 받는다.
        owned_hook(
            &st.board,
            pitwall_core::hooks::HookKind::Stop,
            "s1",
            dir.path(),
            jiff::Timestamp::now(),
        );
        st.board.flush();
        let v = next_skipping_removed(&mut ws).await;
        assert_eq!(v["type"], "session.upserted");
    }

    // ---- 권한 승인 (DESIGN.md 4.4) ----

    fn permission_hook(session: &str, cwd: &std::path::Path) -> Request<Body> {
        authed("POST", "/hooks/PermissionRequest")
            .body(json_body(json!({
                "session_id": session,
                "cwd": cwd,
                "hook_event_name": "PermissionRequest",
                "tool_name": "Bash",
                "tool_input": {"command": "rm -rf node_modules"}
            })))
            .unwrap()
    }

    fn answer(session: &str, body: serde_json::Value) -> Request<Body> {
        authed("POST", &format!("/api/sessions/{session}/permission"))
            .header(header::CONTENT_TYPE, "application/json")
            .body(json_body(body))
            .unwrap()
    }

    /// 앱(`/ws` 클라이언트)이 붙어 있는 것으로 둔다. 권한 요청은 답할 UI가 있을 때만 기다린다.
    fn with_app(st: AppState) -> AppState {
        st.ws_clients
            .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        st
    }

    /// 대기 요청이 생길 때까지 기다렸다가 request_id를 돌려준다.
    pub(super) async fn pending_request_id(st: &AppState, session: &str) -> String {
        for _ in 0..500 {
            let id = st
                .board
                .sessions(None)
                .into_iter()
                .find(|s| s.id == session)
                .and_then(|s| match s.pending {
                    Some(pitwall_core::session::PendingRequest::Permission {
                        request_id: Some(id),
                        ..
                    }) => Some(id),
                    _ => None,
                });
            if let Some(id) = id {
                return id.to_string();
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        panic!("no pending permission request for {session}");
    }

    /// 가장 중요한 보안 규칙: 아무도 답하지 않으면 결정 없이 204, 빈 본문. 대신 허용하지 않는다.
    #[tokio::test]
    async fn permission_timeout_returns_204_without_any_decision() {
        let dir = tempfile::tempdir().unwrap();
        let mut st = with_app(state(dir.path()));
        owned_as(&st, "s1", dir.path());
        st.permission_timeout = Duration::from_millis(50);

        let (s, _, body) = send(&st, permission_hook("s1", dir.path())).await;
        assert_eq!(s, StatusCode::NO_CONTENT);
        assert!(body.is_empty(), "타임아웃이면 본문이 없어야 한다: {body}");
        assert!(!body.contains("allow"));

        // 터미널이 계속 묻는다: needs_permission 그대로, 보드에서는 답할 수 없다.
        let (_, _, body) = send(
            &st,
            authed("GET", "/api/sessions").body(Body::empty()).unwrap(),
        )
        .await;
        let v = parse(&body);
        assert_eq!(v[0]["status"], "needs_permission");
        assert_eq!(v[0]["pending"]["kind"], "permission");
        assert_eq!(v[0]["pending"]["request_id"], serde_json::Value::Null);
    }

    /// `AskUserQuestion`도 `PermissionRequest`로 온다. 허용/거부 카드를 만들지 않고 바로 204,
    /// 세션은 `needs_input`. 질문 답은 Claude Code 터미널에서 고른다.
    #[tokio::test]
    async fn ask_user_question_is_not_a_permission_card() {
        let dir = tempfile::tempdir().unwrap();
        let st = with_app(state(dir.path()));
        owned_as(&st, "s1", dir.path());
        let hook = authed("POST", "/hooks/PermissionRequest")
            .body(json_body(json!({
                "session_id": "s1",
                "cwd": dir.path(),
                "hook_event_name": "PermissionRequest",
                "tool_name": "AskUserQuestion",
                "tool_input": {"questions": [{"question": "어느 쪽으로 할까요?", "options": []}]}
            })))
            .unwrap();
        let (s, _, body) = tokio::time::timeout(Duration::from_secs(5), send(&st, hook))
            .await
            .expect("앱이 있어도 기다리지 않는다");
        assert_eq!(s, StatusCode::NO_CONTENT);
        assert!(body.is_empty(), "{body}");
        let s = st.board.sessions(None).pop().unwrap();
        assert_eq!(s.status, pitwall_core::session::Status::NeedsInput);
        assert!(matches!(
            s.pending,
            Some(pitwall_core::session::PendingRequest::Input { ref message }) if message == "어느 쪽으로 할까요?"
        ));
    }

    /// 앱이 없으면(서버만 켜 둠, `pitwall serve`) 기다리지 않고 바로 204. 터미널이 묻는다.
    #[tokio::test]
    async fn permission_without_any_ui_returns_204_at_once() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        owned_as(&st, "s1", dir.path());
        assert_eq!(st.ws_clients.load(std::sync::atomic::Ordering::SeqCst), 0);
        let (s, _, body) = tokio::time::timeout(
            Duration::from_secs(5),
            send(&st, permission_hook("s1", dir.path())),
        )
        .await
        .expect("50초를 기다리지 않는다");
        assert_eq!(s, StatusCode::NO_CONTENT);
        assert!(body.is_empty(), "{body}");
        // 세션은 권한 대기로 보이지만 보드에서 답할 요청은 없다.
        let s = st.board.sessions(None).pop().unwrap();
        assert_eq!(s.status, pitwall_core::session::Status::NeedsPermission);
        assert!(matches!(
            s.pending,
            Some(pitwall_core::session::PendingRequest::Permission {
                request_id: None,
                ..
            })
        ));
    }

    /// pitwall이 띄우지 않은 세션(tag 없음, 모르는 tag)의 권한 요청은 앱이 있어도 기다리지 않고 바로 204.
    /// 카드도 세션도 만들지 않는다. Claude Code가 터미널에서 묻는다 (DESIGN.md 2장, 4.4).
    #[tokio::test]
    async fn permission_from_outside_session_returns_204_at_once() {
        let dir = tempfile::tempdir().unwrap();
        let st = with_app(state(dir.path()));
        let unknown = uuid::Uuid::new_v4().to_string();
        for tag in [None, Some(unknown.as_str()), Some("not-a-uuid")] {
            let mut r = permission_hook("outside", dir.path());
            if let Some(tag) = tag {
                r.headers_mut().insert(TAG_HEADER, tag.parse().unwrap());
            }
            let (s, _, body) = tokio::time::timeout(Duration::from_secs(5), send(&st, r))
                .await
                .expect("50초를 기다리지 않는다");
            assert_eq!(s, StatusCode::NO_CONTENT, "{tag:?}");
            assert!(body.is_empty(), "{tag:?}: {body}");
        }
        assert!(st.board.sessions(None).is_empty());
    }

    /// 마지막 `/ws` 연결이 끊기면 기다리던 hook은 결정 없이 바로 끝난다.
    #[tokio::test]
    async fn last_ws_disconnect_ends_waiting_permission_without_decision() {
        let dir = tempfile::tempdir().unwrap();
        let (mut st, port) = serve_on_random_port(dir.path()).await;
        owned_as(&st, "s1", dir.path());
        let ws = connect_ws(port).await;
        wait_for_ws_clients(&st, 1).await;
        st.port = 7311;
        let hook = tokio::spawn({
            let st = st.clone();
            let r = permission_hook("s1", dir.path());
            async move { send(&st, r).await }
        });
        pending_request_id(&st, "s1").await;
        drop(ws);
        let (s, _, body) = tokio::time::timeout(Duration::from_secs(5), hook)
            .await
            .expect("연결이 끊기면 50초를 기다리지 않는다")
            .unwrap();
        assert_eq!(s, StatusCode::NO_CONTENT);
        assert!(body.is_empty(), "{body}");
    }

    /// `pitwall tail`·`wait`처럼 CLI라고 밝힌 `/ws` 연결.
    async fn connect_ws_as_cli(port: u16) -> Ws {
        use tokio_tungstenite::tungstenite::client::IntoClientRequest;
        let mut request = format!("ws://127.0.0.1:{port}/ws")
            .into_client_request()
            .unwrap();
        request.headers_mut().insert(
            header::SEC_WEBSOCKET_PROTOCOL,
            format!("pitwall, {TOKEN}").parse().unwrap(),
        );
        request
            .headers_mut()
            .insert(auth::CLIENT_HEADER, auth::CLI_CLIENT.parse().unwrap());
        tokio_tungstenite::connect_async(request).await.unwrap().0
    }

    /// CLI 연결만 있으면 권한에 답할 앱이 없다: 기다리지 않고 바로 204 (터미널이 묻는다).
    #[tokio::test]
    async fn permission_with_only_a_cli_connection_returns_204_at_once() {
        let dir = tempfile::tempdir().unwrap();
        let (mut st, port) = serve_on_random_port(dir.path()).await;
        owned_as(&st, "s1", dir.path());
        let mut cli = connect_ws_as_cli(port).await;
        // 스냅샷을 받았으면 서버는 이미 연결을 셌다(셌다면).
        read_snapshot(&mut cli).await;
        st.port = 7311;
        let (s, _, body) = tokio::time::timeout(
            Duration::from_secs(5),
            send(&st, permission_hook("s1", dir.path())),
        )
        .await
        .expect("CLI만 붙어 있으면 50초를 기다리지 않는다");
        assert_eq!(s, StatusCode::NO_CONTENT);
        assert!(body.is_empty(), "{body}");
        drop(cli);
    }

    /// CLI 연결이 남아 있어도 마지막 앱 연결이 끊기면 기다리던 hook은 결정 없이 끝난다.
    #[tokio::test]
    async fn last_app_disconnect_ends_waiting_permission_even_with_cli_connected() {
        let dir = tempfile::tempdir().unwrap();
        let (mut st, port) = serve_on_random_port(dir.path()).await;
        owned_as(&st, "s1", dir.path());
        let mut cli = connect_ws_as_cli(port).await;
        read_snapshot(&mut cli).await;
        let app = connect_ws(port).await;
        wait_for_ws_clients(&st, 1).await;
        st.port = 7311;
        let hook = tokio::spawn({
            let st = st.clone();
            let r = permission_hook("s1", dir.path());
            async move { send(&st, r).await }
        });
        // 앱이 있으면 기다린다.
        pending_request_id(&st, "s1").await;
        assert!(!hook.is_finished());
        drop(app);
        let (s, _, body) = tokio::time::timeout(Duration::from_secs(5), hook)
            .await
            .expect("앱이 끊기면 CLI가 남아 있어도 50초를 기다리지 않는다")
            .unwrap();
        assert_eq!(s, StatusCode::NO_CONTENT);
        assert!(body.is_empty(), "{body}");
        drop(cli);
    }

    #[test]
    fn default_permission_timeout_is_fifty_seconds() {
        let dir = tempfile::tempdir().unwrap();
        assert_eq!(
            state(dir.path()).permission_timeout,
            Duration::from_secs(50)
        );
    }

    #[tokio::test]
    async fn allow_from_board_is_returned_to_the_hook() {
        let dir = tempfile::tempdir().unwrap();
        let st = with_app(state(dir.path()));
        owned_as(&st, "s1", dir.path());
        let hook = tokio::spawn({
            let st = st.clone();
            let r = permission_hook("s1", dir.path());
            async move { send(&st, r).await }
        });
        let id = pending_request_id(&st, "s1").await;

        let (s, _, _) = send(
            &st,
            answer("s1", json!({"request_id": id, "decision": "allow"})),
        )
        .await;
        assert_eq!(s, StatusCode::NO_CONTENT);

        let (s, ct, body) = hook.await.unwrap();
        assert_eq!(s, StatusCode::OK);
        assert!(ct.starts_with("application/json"), "{ct}");
        assert_eq!(
            parse(&body),
            json!({"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}})
        );

        // 중복 응답은 404.
        let (s, _, _) = send(
            &st,
            answer("s1", json!({"request_id": id, "decision": "allow"})),
        )
        .await;
        assert_eq!(s, StatusCode::NOT_FOUND);
    }

    #[tokio::test]
    async fn deny_with_message_is_returned_to_the_hook() {
        let dir = tempfile::tempdir().unwrap();
        let st = with_app(state(dir.path()));
        owned_as(&st, "s1", dir.path());
        let hook = tokio::spawn({
            let st = st.clone();
            let r = permission_hook("s1", dir.path());
            async move { send(&st, r).await }
        });
        let id = pending_request_id(&st, "s1").await;
        let (s, _, _) = send(
            &st,
            answer(
                "s1",
                json!({"request_id": id, "decision": "deny", "message": "use npm ci"}),
            ),
        )
        .await;
        assert_eq!(s, StatusCode::NO_CONTENT);
        let (s, _, body) = hook.await.unwrap();
        assert_eq!(s, StatusCode::OK);
        let v = parse(&body);
        assert_eq!(v["hookSpecificOutput"]["decision"]["behavior"], "deny");
        assert_eq!(v["hookSpecificOutput"]["decision"]["message"], "use npm ci");
    }

    /// 터미널에서 먼저 답하면(PostToolUse) 기다리던 hook은 결정 없이 끝난다.
    #[tokio::test]
    async fn terminal_answer_ends_waiting_hook_without_decision() {
        let dir = tempfile::tempdir().unwrap();
        let st = with_app(state(dir.path()));
        owned_as(&st, "s1", dir.path());
        let hook = tokio::spawn({
            let st = st.clone();
            let r = permission_hook("s1", dir.path());
            async move { send(&st, r).await }
        });
        let id = pending_request_id(&st, "s1").await;
        // 요청 1초 안의 도구 이벤트는 앞 도구의 늦은 async 이벤트로 본다(state.rs `LATE_TOOL_EVENT`).
        tokio::time::sleep(Duration::from_millis(1100)).await;
        let r = authed("POST", "/hooks/PostToolUse")
            .body(json_body(json!({"session_id": "s1", "cwd": dir.path()})))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::NO_CONTENT);

        let (s, _, body) = tokio::time::timeout(Duration::from_secs(5), hook)
            .await
            .expect("정리되면 50초를 기다리지 않는다")
            .unwrap();
        assert_eq!(s, StatusCode::NO_CONTENT);
        assert!(body.is_empty());
        let (s, _, _) = send(
            &st,
            answer("s1", json!({"request_id": id, "decision": "allow"})),
        )
        .await;
        assert_eq!(s, StatusCode::NOT_FOUND);
    }

    #[tokio::test]
    async fn permission_answer_errors() {
        let dir = tempfile::tempdir().unwrap();
        let st = with_app(state(dir.path()));
        owned_as(&st, "s1", dir.path());
        let _hook = tokio::spawn({
            let st = st.clone();
            let r = permission_hook("s1", dir.path());
            async move { send(&st, r).await }
        });
        let id = pending_request_id(&st, "s1").await;

        // 토큰 없음
        let r = req("POST", "/api/sessions/s1/permission")
            .header(header::CONTENT_TYPE, "application/json")
            .body(json_body(json!({"request_id": id, "decision": "allow"})))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::UNAUTHORIZED);
        // 다른 사이트에서 온 요청
        let r = authed("POST", "/api/sessions/s1/permission")
            .header(header::ORIGIN, "http://evil.example")
            .header(header::CONTENT_TYPE, "application/json")
            .body(json_body(json!({"request_id": id, "decision": "allow"})))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::FORBIDDEN);
        // 없는 세션, 없는 요청
        let (s, _, _) = send(
            &st,
            answer("nope", json!({"request_id": id, "decision": "allow"})),
        )
        .await;
        assert_eq!(s, StatusCode::NOT_FOUND);
        let (s, _, _) = send(
            &st,
            answer(
                "s1",
                json!({"request_id": uuid::Uuid::new_v4(), "decision": "allow"}),
            ),
        )
        .await;
        assert_eq!(s, StatusCode::NOT_FOUND);
        // 모르는 결정 값은 받지 않는다.
        let (s, _, _) = send(
            &st,
            answer("s1", json!({"request_id": id, "decision": "always"})),
        )
        .await;
        assert!(s.is_client_error(), "{s}");
        assert_ne!(s, StatusCode::NOT_FOUND);
        // 거절된 요청들은 대기 요청을 건드리지 않았다.
        assert_eq!(pending_request_id(&st, "s1").await, id);
    }

    #[tokio::test]
    async fn websocket_streams_request_events() {
        use futures_util::StreamExt;
        let dir = tempfile::tempdir().unwrap();
        let (mut st, port) = serve_on_random_port(dir.path()).await;
        owned_as(&st, "s1", dir.path());
        let mut ws = connect_ws(port).await;
        wait_for_ws_clients(&st, 1).await;
        // 같은 보드에 프로세스 안에서 보낼 요청은 테스트 HOST(7311)에 맞춘다.
        st.port = 7311;
        let hook = tokio::spawn({
            let st = st.clone();
            let r = permission_hook("s1", dir.path());
            async move { send(&st, r).await }
        });

        async fn next_request_event(ws: &mut Ws) -> serde_json::Value {
            loop {
                let msg = tokio::time::timeout(Duration::from_secs(5), ws.next())
                    .await
                    .unwrap()
                    .unwrap()
                    .unwrap();
                let v: serde_json::Value = serde_json::from_str(msg.to_text().unwrap()).unwrap();
                if v["type"].as_str().unwrap().starts_with("request.") {
                    return v;
                }
            }
        }

        let created = next_request_event(&mut ws).await;
        assert_eq!(created["type"], "request.created");
        assert_eq!(created["session_id"], "s1");
        assert_eq!(created["tool_name"], "Bash");
        assert_eq!(created["summary"], "Bash: rm -rf node_modules");
        let id = created["request_id"].as_str().unwrap().to_owned();

        let (s, _, _) = send(
            &st,
            answer("s1", json!({"request_id": id, "decision": "deny"})),
        )
        .await;
        assert_eq!(s, StatusCode::NO_CONTENT);
        let resolved = next_request_event(&mut ws).await;
        assert_eq!(resolved["type"], "request.resolved");
        assert_eq!(resolved["request_id"], id.as_str());
        assert_eq!(resolved["resolution"], "deny");
        assert_eq!(hook.await.unwrap().0, StatusCode::OK);
    }

    /// 끝-끝: 실제 서버 + 실제 `pitwall hook` 전송 코드. `run`과 같은 경로로 stdout을 만든다.
    async fn hook_stdout(port: u16, session: &str, cwd: &std::path::Path) -> String {
        let rt = crate::runtime::Runtime {
            port,
            token: TOKEN.into(),
            pid: 0,
        };
        let body = json!({"session_id": session, "cwd": cwd, "tool_name": "Bash",
            "tool_input": {"command": "rm -rf node_modules"}})
        .to_string();
        tokio::task::spawn_blocking(move || {
            let mut out = Vec::new();
            let _ = crate::hook::deliver(
                &rt,
                "PermissionRequest",
                body.as_bytes(),
                None,
                Duration::from_secs(10),
                &mut out,
            );
            String::from_utf8(out).unwrap()
        })
        .await
        .unwrap()
    }

    #[tokio::test]
    async fn end_to_end_hook_prints_board_decision() {
        let dir = tempfile::tempdir().unwrap();
        let (st, port) = serve_on_random_port(dir.path()).await;
        owned_as(&st, "s1", dir.path());
        let st = with_app(st);
        let hook = tokio::spawn({
            let cwd = dir.path().to_owned();
            async move { hook_stdout(port, "s1", &cwd).await }
        });
        let mut local = st.clone();
        local.port = 7311;
        let id = pending_request_id(&local, "s1").await;
        let (s, _, _) = send(
            &local,
            answer("s1", json!({"request_id": id, "decision": "allow"})),
        )
        .await;
        assert_eq!(s, StatusCode::NO_CONTENT);
        assert_eq!(
            parse(&hook.await.unwrap()),
            json!({"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}})
        );
    }

    /// 끝-끝: 아무도 답하지 않으면 hook은 stdout에 아무것도 쓰지 않는다.
    #[tokio::test]
    async fn end_to_end_timeout_prints_nothing() {
        let dir = tempfile::tempdir().unwrap();
        let listener = tokio::net::TcpListener::bind(bind_addr(0)).await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let mut st = state(dir.path());
        owned_as(&st, "s1", dir.path());
        st.port = port;
        st.permission_timeout = Duration::from_millis(100);
        let app = router(st);
        tokio::spawn(async move { axum::serve(listener, app).await });
        assert_eq!(hook_stdout(port, "s1", dir.path()).await, "");
    }

    // ---- Codex hook 받기 (DESIGN.md 4.8) ----

    async fn sessions_json(st: &AppState) -> serde_json::Value {
        let (_, _, body) = send(
            st,
            authed("GET", "/api/sessions").body(Body::empty()).unwrap(),
        )
        .await;
        serde_json::from_str(&body).unwrap()
    }

    /// 세션 hook을 켠 서버에서도 owned Codex 세션 이벤트(세션 hook 헤더 없음)는 버리지 않는다.
    #[tokio::test]
    async fn codex_owned_hook_is_not_dropped_with_session_hooks() {
        let dir = tempfile::tempdir().unwrap();
        let board = Arc::new(Board::load(dir.path().join("config.toml")).unwrap());
        let launcher = session_hooked(
            Launcher::with_program(board.clone(), TEST_PROGRAM),
            Some(dir.path()),
            Some(std::path::Path::new(r"C:\tools\pitwall.exe")),
            7311,
        );
        assert!(launcher.uses_session_hooks());
        let st = AppState::new(board, launcher, TOKEN.into(), 7311);
        let tag = uuid::Uuid::new_v4();
        st.board.register_owned_as(
            tag,
            dir.path().to_owned(),
            None,
            pitwall_core::agent::Agent::Codex,
            jiff::Timestamp::now(),
        );
        let r = authed("POST", "/hooks/UserPromptSubmit")
            .header(TAG_HEADER, tag.to_string())
            .header(AGENT_HEADER, "codex")
            .body(json_body(
                json!({"session_id": "c1", "turn_id": "t1", "cwd": dir.path(), "prompt": "hi"}),
            ))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::NO_CONTENT);
        let v = sessions_json(&st).await;
        assert_eq!(v[0]["id"], "c1");
        assert_eq!(v[0]["status"], "working");
        assert_eq!(v[0]["agent"], "codex");
    }

    /// 같은 폴더에 새 owned Codex 탭이 둘이어도 hook pid의 조상으로 그 탭에 붙인다 (DESIGN.md 4.8).
    #[tokio::test]
    async fn untagged_codex_hook_binds_by_process_ancestry() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (_, project_id) = repo_project(&st, dir.path());
        let mut ids = Vec::new();
        for _ in 0..2 {
            let launcher = st.launcher.clone();
            let project_id = project_id.clone();
            let s = tokio::task::spawn_blocking(move || {
                launcher.launch(&pitwall_core::launch::LaunchRequest {
                    team: None,
                    member: None,
                    codex_reviewer: None,
                    claude_permission: None,
                    project_id,
                    location: pitwall_core::launch::Location::MainFolder,
                    branch: None,
                    base: None,
                    worktree: None,
                    prompt: None,
                    resume: false,
                    agent: pitwall_core::agent::Agent::Codex,
                })
            })
            .await
            .unwrap()
            .unwrap();
            ids.push(s.id);
        }
        let pid = st.launcher.pid(&ids[1]).expect("pid");
        let workspace = sessions_json(&st).await[0]["workspace"]
            .as_str()
            .unwrap()
            .to_owned();
        // 폴더가 탭과 다르면 묶지 않고 버린다(끝난 부모의 pid가 다시 쓰인 경우 대비).
        let r = authed("POST", "/hooks/SessionStart")
            .header(AGENT_HEADER, "codex")
            .header(PID_HEADER, pid.to_string())
            .body(json_body(
                json!({"session_id": "elsewhere", "cwd": dir.path().join("other"), "source": "startup"}),
            ))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::NO_CONTENT);
        let v = sessions_json(&st).await;
        assert_eq!(v.as_array().unwrap().len(), 2, "{v}");
        assert!(
            v.as_array().unwrap().iter().all(|r| r["id"] != "elsewhere"),
            "{v}"
        );
        let r = authed("POST", "/hooks/SessionStart")
            .header(AGENT_HEADER, "codex")
            .header(PID_HEADER, pid.to_string())
            .body(json_body(
                json!({"session_id": "cx2", "cwd": workspace, "source": "startup"}),
            ))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::NO_CONTENT);
        let v = sessions_json(&st).await;
        let rows: Vec<_> = v.as_array().unwrap().iter().collect();
        assert_eq!(rows.len(), 2, "세션이 새로 생기지 않는다: {v}");
        assert!(rows.iter().any(|r| r["id"] == "cx2"), "{v}");
        assert!(
            rows.iter().any(|r| r["id"] == ids[0].as_str()),
            "다른 탭은 그대로: {v}"
        );
        // 같은 프로세스의 다른 대화가 빈 탭을 차지하거나 새 외부 카드로 뜨면 안 된다.
        for (event, id, input) in [
            ("SessionStart", "secondary", String::new()),
            ("PostToolUse", "secondary", "x".repeat(300 * 1024)),
            ("PermissionRequest", "secondary", String::new()),
        ] {
            let r = authed("POST", &format!("/hooks/{event}"))
                .header(AGENT_HEADER, "codex")
                .header(PID_HEADER, pid.to_string())
                .body(json_body(json!({
                    "session_id": id, "cwd": workspace, "source": "startup",
                    "tool_name": "Bash", "tool_input": {"command": input}
                })))
                .unwrap();
            assert_eq!(send(&st, r).await.0, StatusCode::NO_CONTENT);
            let after = sessions_json(&st).await;
            assert_eq!(after.as_array().unwrap().len(), 2);
            assert!(after.as_array().unwrap().iter().all(|row| row["id"] != id));
        }
        st.launcher.end_all();
    }

    /// 표시 없이 복사된 옛 hook으로 와도 `turn_id`가 있으면 Codex로 보고 같은 폴더의 안 묶인 Codex 탭에 붙인다.
    /// `turn_id`가 없으면 Claude hook이라 짐작하지 않고 버린다.
    #[tokio::test]
    async fn turn_id_without_header_is_codex() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let tag = uuid::Uuid::new_v4();
        st.board.register_owned_as(
            tag,
            dir.path().to_owned(),
            None,
            pitwall_core::agent::Agent::Codex,
            jiff::Timestamp::now(),
        );
        let r = authed("POST", "/hooks/UserPromptSubmit")
            .body(json_body(
                json!({"session_id": "c9", "cwd": dir.path(), "prompt": "x"}),
            ))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::NO_CONTENT);
        assert_eq!(st.board.session_id_for_tag(tag), Some(tag.to_string()));
        let r = authed("POST", "/hooks/UserPromptSubmit")
            .body(json_body(
                json!({"session_id": "o2", "turn_id": "t", "cwd": dir.path(), "prompt": "x"}),
            ))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::NO_CONTENT);
        let v = sessions_json(&st).await;
        assert_eq!(v.as_array().unwrap().len(), 1, "{v}");
        assert_eq!(v[0]["id"], "o2");
        assert_eq!(v[0]["agent"], "codex");
        assert_eq!(v[0]["status"], "working");
    }

    #[tokio::test]
    async fn empty_tagged_hook_body_updates_owned_session() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let tag = uuid::Uuid::new_v4();
        st.board.register_owned_as(
            tag,
            dir.path().to_owned(),
            None,
            pitwall_core::agent::Agent::Codex,
            jiff::Timestamp::now(),
        );
        let r = authed("POST", "/hooks/UserPromptSubmit")
            .header(TAG_HEADER, tag.to_string())
            .header(AGENT_HEADER, "codex")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::NO_CONTENT);
        assert_eq!(sessions_json(&st).await[0]["status"], "working");
        let r = authed("POST", "/hooks/UserPromptSubmit")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::BAD_REQUEST);
    }

    /// tag가 있는데 본문이 깨져 왔다(한글 프롬프트·답에서 인코딩이 깨질 수 있다): 400 대신 그 owned 세션에 이벤트만 반영한다.
    #[tokio::test]
    async fn broken_tagged_hook_body_still_updates_owned_session() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let tag = uuid::Uuid::new_v4();
        st.board.register_owned_as(
            tag,
            dir.path().to_owned(),
            None,
            pitwall_core::agent::Agent::Codex,
            jiff::Timestamp::now(),
        );
        let r = authed("POST", "/hooks/UserPromptSubmit")
            .header(TAG_HEADER, tag.to_string())
            .header(AGENT_HEADER, "codex")
            .body(Body::from(vec![b'{', b'"', 0xff, 0xfe, b'x']))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::NO_CONTENT);
        assert_eq!(sessions_json(&st).await[0]["status"], "working");
    }

    /// 끝-끝: Codex hook(`--agent codex`)도 보드 결정을 Claude Code와 같은 모양으로 출력한다.
    #[tokio::test]
    async fn codex_permission_request_returns_claude_shaped_decision() {
        let dir = tempfile::tempdir().unwrap();
        let (st, port) = serve_on_random_port(dir.path()).await;
        let st = with_app(st);
        let cwd = dir.path().to_owned();
        let tag = uuid::Uuid::new_v4();
        st.board.register_owned_as(
            tag,
            cwd.clone(),
            None,
            pitwall_core::agent::Agent::Codex,
            jiff::Timestamp::now(),
        );
        st.board.handle_hook_tagged(
            pitwall_core::hooks::HookKind::SessionStart,
            &pitwall_core::hooks::HookPayload {
                session_id: "cx".into(),
                cwd: Some(cwd.clone()),
                ..Default::default()
            },
            Some(tag),
            jiff::Timestamp::now(),
        );
        let hook = tokio::task::spawn_blocking(move || {
            let rt = crate::runtime::Runtime {
                port,
                token: TOKEN.into(),
                pid: 0,
            };
            let body = json!({"session_id": "cx", "turn_id": "t", "cwd": cwd, "tool_name": "Bash",
                "tool_input": {"command": "curl example.com"}})
            .to_string();
            let mut out = Vec::new();
            let _ = crate::hook::deliver_with(
                &rt,
                "PermissionRequest",
                body.as_bytes(),
                None,
                false,
                true,
                Duration::from_secs(10),
                &mut out,
            );
            String::from_utf8(out).unwrap()
        });
        let mut local = st.clone();
        local.port = 7311;
        let id = pending_request_id(&local, "cx").await;
        let (s, _, _) = send(
            &local,
            answer("cx", json!({"request_id": id, "decision": "allow"})),
        )
        .await;
        assert_eq!(s, StatusCode::NO_CONTENT);
        assert_eq!(
            parse(&hook.await.unwrap()),
            json!({"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}})
        );
        assert_eq!(sessions_json(&local).await[0]["agent"], "codex");
    }

    // ---- Claude Code hook 설치 (#40) ----

    /// 임시 설정 파일과 가짜 실행 파일 경로를 넣은 상태. 실제 `~/.claude/settings.json`은 쓰지 않는다.
    fn hooks_state(dir: &std::path::Path) -> (AppState, std::path::PathBuf) {
        let mut st = state(dir);
        let settings = dir.join(".claude").join("settings.json");
        st.claude_settings = Some(settings.clone());
        st.hook_exe = Some(std::path::PathBuf::from(r"C:\tools\pitwall.exe"));
        (st, settings)
    }

    fn post(path: &str) -> Request<Body> {
        authed("POST", path).body(Body::empty()).unwrap()
    }

    #[test]
    fn test_state_has_no_default_settings_path() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        assert!(st.claude_settings.is_none());
        assert!(st.hook_exe.is_none());
    }

    #[tokio::test]
    async fn hooks_routes_require_token_and_origin_and_known_paths() {
        let dir = tempfile::tempdir().unwrap();
        let (st, settings) = hooks_state(dir.path());
        for (method, path) in [
            ("GET", "/api/hooks/status"),
            ("GET", "/api/hooks/preview"),
            ("POST", "/api/hooks/install"),
            ("POST", "/api/hooks/uninstall"),
        ] {
            let r = req(method, path).body(Body::empty()).unwrap();
            assert_eq!(send(&st, r).await.0, StatusCode::UNAUTHORIZED, "{path}");
            let r = authed(method, path)
                .header(header::ORIGIN, "http://evil.example")
                .body(Body::empty())
                .unwrap();
            assert_eq!(send(&st, r).await.0, StatusCode::FORBIDDEN, "{path}");
            // 경로를 모르면 503 (테스트 빌드 기본 상태).
            let bare = state(dir.path());
            let r = authed(method, path).body(Body::empty()).unwrap();
            assert_eq!(
                send(&bare, r).await.0,
                StatusCode::SERVICE_UNAVAILABLE,
                "{path}"
            );
        }
        assert!(!settings.exists(), "거절된 요청은 아무것도 쓰지 않는다");
    }

    // ---- Codex hook 설치 (DESIGN.md 4.1, 4.8) ----

    #[tokio::test]
    async fn codex_hooks_api_reports_unavailable_without_codex_home() {
        let dir = tempfile::tempdir().unwrap();
        let (mut st, _) = hooks_state(dir.path());
        // 테스트 빌드 기본값(None)도, 없는 폴더도 "없음"이다.
        for home in [None, Some(dir.path().join("no-codex"))] {
            st.codex_home = home;
            let (s, _, body) = send(&st, get("/api/hooks/status?agent=codex")).await;
            assert_eq!(s, StatusCode::OK, "{body}");
            assert_eq!(parse(&body)["state"], "unavailable");
            for path in [
                "/api/hooks/install?agent=codex",
                "/api/hooks/uninstall?agent=codex",
            ] {
                assert_eq!(
                    send(&st, post(path)).await.0,
                    StatusCode::CONFLICT,
                    "{path}"
                );
            }
            let (s, _, _) = send(&st, get("/api/hooks/preview?agent=codex")).await;
            assert_eq!(s, StatusCode::CONFLICT);
        }
        assert!(!dir.path().join("no-codex").exists());
    }

    #[tokio::test]
    async fn codex_hooks_api_installs_and_reports_trust() {
        let dir = tempfile::tempdir().unwrap();
        let (mut st, settings) = hooks_state(dir.path());
        let home = dir.path().join(".codex");
        std::fs::create_dir_all(&home).unwrap();
        st.codex_home = Some(home.clone());

        let (s, _, body) = send(&st, get("/api/hooks/status?agent=codex")).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert_eq!(parse(&body)["state"], "missing");

        let (s, _, body) = send(&st, post("/api/hooks/install?agent=codex")).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        let v = parse(&body);
        assert_eq!(v["state"], "installed");
        assert_eq!(v["needs_trust"], true);
        let hooks: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(home.join("hooks.json")).unwrap())
                .unwrap();
        assert_eq!(hooks["hooks"].as_object().unwrap().len(), 7);
        assert!(!settings.exists(), "Claude Code 설정은 건드리지 않는다");

        // Codex에서 승인하면 config.toml에 자리마다 키가 생긴다.
        let file = home.join("hooks.json");
        let keys: String = [
            "session_start",
            "session_end",
            "user_prompt_submit",
            "pre_tool_use",
            "post_tool_use",
            "permission_request",
            "stop",
        ]
        .iter()
        .map(|e| {
            format!(
                "[hooks.state.'{}:{e}:0:0']
trusted_hash = \"sha256:x\"
",
                file.display()
            )
        })
        .collect();
        std::fs::write(home.join("config.toml"), keys).unwrap();
        let (_, _, body) = send(&st, get("/api/hooks/status?agent=codex")).await;
        assert_eq!(parse(&body)["needs_trust"], false, "{body}");

        let (s, _, body) = send(&st, post("/api/hooks/uninstall?agent=codex")).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert_eq!(parse(&body)["state"], "missing");
    }

    #[tokio::test]
    async fn hooks_status_preview_install_uninstall_round_trip() {
        let dir = tempfile::tempdir().unwrap();
        let (mut st, settings) = hooks_state(dir.path());
        std::fs::create_dir_all(settings.parent().unwrap()).unwrap();
        let original = json!({
            "model": "opus",
            "hooks": { "Stop": [{ "hooks": [{ "type": "command", "command": "notify.sh" }] }] }
        });
        std::fs::write(&settings, original.to_string()).unwrap();

        let (s, _, body) = send(&st, get("/api/hooks/status")).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert_eq!(parse(&body)["state"], "missing");
        assert_eq!(
            parse(&body)["settings_path"],
            settings.to_string_lossy().as_ref()
        );

        let (s, _, body) = send(&st, get("/api/hooks/preview")).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        let p = parse(&body);
        assert_eq!(
            p["changes"].as_array().unwrap().len(),
            pitwall_core::hooks::HookKind::ALL.len()
        );
        assert_eq!(p["changes"][0]["action"], "add");
        assert!(
            p["changes"][0]["command"]
                .as_str()
                .unwrap()
                .contains("C:/tools/pitwall.exe")
        );
        assert_eq!(p["backup"], true);
        assert!(p["diff"].as_str().unwrap().contains('+'));
        assert_eq!(
            parse(&std::fs::read_to_string(&settings).unwrap()),
            original,
            "미리 보기는 쓰지 않는다"
        );

        let (s, _, body) = send(&st, post("/api/hooks/install")).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        let v = parse(&body);
        assert_eq!(v["state"], "installed");
        assert_eq!(v["changed"], true);
        let backup = std::path::PathBuf::from(v["backup_path"].as_str().unwrap());
        assert_eq!(parse(&std::fs::read_to_string(&backup).unwrap()), original);
        let written = parse(&std::fs::read_to_string(&settings).unwrap());
        assert_eq!(written["model"], "opus");
        assert_eq!(
            written["hooks"]["Stop"][0]["hooks"][0]["command"],
            "notify.sh"
        );

        // 실행 파일을 옮기면 outdated, 미리 보기는 경로 변경.
        st.hook_exe = Some(std::path::PathBuf::from("/moved/pitwall"));
        let (_, _, body) = send(&st, get("/api/hooks/status")).await;
        assert_eq!(parse(&body)["state"], "outdated");
        let (_, _, body) = send(&st, get("/api/hooks/preview")).await;
        assert_eq!(parse(&body)["changes"][0]["action"], "update");

        let (s, _, body) = send(&st, post("/api/hooks/uninstall")).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert_eq!(parse(&body)["state"], "missing");
        assert_eq!(
            parse(&std::fs::read_to_string(&settings).unwrap()),
            original
        );
    }

    #[tokio::test]
    async fn hooks_install_on_missing_file_and_broken_json() {
        let dir = tempfile::tempdir().unwrap();
        let (st, settings) = hooks_state(dir.path());
        let (s, _, body) = send(&st, post("/api/hooks/install")).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert_eq!(parse(&body)["backup_path"], serde_json::Value::Null);
        assert_eq!(parse(&body)["state"], "installed");
        assert!(settings.exists());

        std::fs::write(&settings, "{ broken").unwrap();
        for r in [get("/api/hooks/status"), post("/api/hooks/install")] {
            let (s, _, body) = send(&st, r).await;
            assert_eq!(s, StatusCode::UNPROCESSABLE_ENTITY, "{body}");
            assert!(parse(&body)["error"].is_string());
        }
        assert_eq!(std::fs::read_to_string(&settings).unwrap(), "{ broken");
    }

    // ---- 메모리와 git 패널 (DESIGN.md 6.1, M4) ----

    /// `<dir>/app` 폴더를 프로젝트로 등록한다 (git 저장소 아님).
    fn plain_project(st: &AppState, dir: &std::path::Path) -> (std::path::PathBuf, String) {
        let root = pitwall_core::paths::normalize(dir).join("app");
        std::fs::create_dir_all(root.join(".claude")).unwrap();
        std::fs::create_dir_all(root.join("src")).unwrap();
        std::fs::write(root.join("src").join("main.rs"), "fn main() {}").unwrap();
        let id = st.board.add_project(&root).unwrap().id;
        (root, id)
    }

    fn put_memory(project: &str, body: serde_json::Value) -> Request<Body> {
        authed("PUT", &format!("/api/projects/{project}/memory"))
            .header(header::CONTENT_TYPE, "application/json")
            .body(json_body(body))
            .unwrap()
    }

    fn get(path: &str) -> Request<Body> {
        authed("GET", path).body(Body::empty()).unwrap()
    }

    #[tokio::test]
    async fn memory_and_git_routes_require_token_and_origin() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (_, id) = plain_project(&st, dir.path());
        for (method, path) in [
            ("GET", format!("/api/projects/{id}/memory")),
            ("PUT", format!("/api/projects/{id}/memory")),
            ("GET", format!("/api/projects/{id}/git")),
            ("GET", "/api/sessions/x/pr".to_owned()),
            ("GET", format!("/api/projects/{id}/worktrees/cleanable")),
        ] {
            let r = req(method, &path)
                .header(header::CONTENT_TYPE, "application/json")
                .body(json_body(
                    json!({"path": "CLAUDE.md", "content": "x", "base_hash": null}),
                ))
                .unwrap();
            assert_eq!(send(&st, r).await.0, StatusCode::UNAUTHORIZED, "{path}");
            let r = authed(method, &path)
                .header(header::ORIGIN, "http://evil.example")
                .header(header::CONTENT_TYPE, "application/json")
                .body(json_body(
                    json!({"path": "CLAUDE.md", "content": "x", "base_hash": null}),
                ))
                .unwrap();
            assert_eq!(send(&st, r).await.0, StatusCode::FORBIDDEN, "{path}");
        }
        assert!(
            !pitwall_core::paths::normalize(dir.path())
                .join("app")
                .join("CLAUDE.md")
                .exists()
        );
    }

    #[tokio::test]
    async fn memory_list_and_save_with_conflict_check() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (root, id) = plain_project(&st, dir.path());
        std::fs::write(root.join("CLAUDE.md"), "# v1\n").unwrap();
        std::fs::write(root.join(".claude").join("settings.json"), "{}").unwrap();
        std::fs::write(root.join(".claude").join("blob.bin"), [0u8, 1]).unwrap();

        let (s, _, body) = send(&st, get(&format!("/api/projects/{id}/memory"))).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        let v = parse(&body);
        assert_eq!(v["files"][0]["path"], "CLAUDE.md");
        assert_eq!(v["files"][0]["content"], "# v1\n");
        assert_eq!(v["files"][1]["path"], ".claude/settings.json");
        assert_eq!(v["files"].as_array().unwrap().len(), 2);
        assert_eq!(
            v["skipped"],
            json!([{"path": ".claude/blob.bin", "reason": "binary"}])
        );
        let h1 = v["files"][0]["hash"].as_str().unwrap().to_owned();

        // 저장 → 파일에 반영, 새 해시
        let (s, _, body) = send(
            &st,
            put_memory(
                &id,
                json!({"path": "CLAUDE.md", "content": "# v2\n", "base_hash": h1}),
            ),
        )
        .await;
        assert_eq!(s, StatusCode::OK, "{body}");
        let h2 = parse(&body)["hash"].as_str().unwrap().to_owned();
        assert_ne!(h1, h2);
        assert_eq!(parse(&body)["path"], "CLAUDE.md");
        assert_eq!(
            std::fs::read_to_string(root.join("CLAUDE.md")).unwrap(),
            "# v2\n"
        );

        // 옛 해시로 다시 저장 → 409, 현재 해시를 알려 주고 파일은 그대로
        let (s, _, body) = send(
            &st,
            put_memory(
                &id,
                json!({"path": "CLAUDE.md", "content": "# stale\n", "base_hash": h1}),
            ),
        )
        .await;
        assert_eq!(s, StatusCode::CONFLICT, "{body}");
        assert_eq!(parse(&body)["current_hash"], h2.as_str());
        assert_eq!(
            std::fs::read_to_string(root.join("CLAUDE.md")).unwrap(),
            "# v2\n"
        );

        // 새 파일 만들기
        let (s, _, body) = send(
            &st,
            put_memory(
                &id,
                json!({"path": "CLAUDE.local.md", "content": "local", "base_hash": null}),
            ),
        )
        .await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert_eq!(
            std::fs::read_to_string(root.join("CLAUDE.local.md")).unwrap(),
            "local"
        );
    }

    #[tokio::test]
    async fn memory_rejects_paths_outside_allowed_files() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (root, id) = plain_project(&st, dir.path());
        let outside = pitwall_core::paths::normalize(dir.path()).join("secret.md");
        std::fs::write(&outside, "secret").unwrap();
        for path in [
            "../secret.md",
            ".claude/../../secret.md",
            "src/main.rs",
            "/etc/passwd",
            outside.to_str().unwrap(),
            r"..\secret.md",
            "CLAUDE.md:ads",
            ".claude",
            "",
        ] {
            let (s, _, body) = send(
                &st,
                put_memory(
                    &id,
                    json!({"path": path, "content": "pwned", "base_hash": null}),
                ),
            )
            .await;
            assert_eq!(s, StatusCode::BAD_REQUEST, "{path}: {body}");
            assert!(parse(&body)["error"].is_string());
        }
        assert_eq!(std::fs::read_to_string(&outside).unwrap(), "secret");
        assert_eq!(
            std::fs::read_to_string(root.join("src").join("main.rs")).unwrap(),
            "fn main() {}"
        );
        // 부모 폴더가 없으면 만들지 않고 400
        let (s, _, _) = send(
            &st,
            put_memory(
                &id,
                json!({"path": ".claude/agents/a.md", "content": "x", "base_hash": null}),
            ),
        )
        .await;
        assert_eq!(s, StatusCode::BAD_REQUEST);
    }

    #[tokio::test]
    async fn memory_and_git_unknown_project_is_404() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        assert_eq!(
            send(&st, get("/api/projects/nope/memory")).await.0,
            StatusCode::NOT_FOUND
        );
        assert_eq!(
            send(&st, get("/api/projects/nope/git")).await.0,
            StatusCode::NOT_FOUND
        );
        let (s, _, _) = send(
            &st,
            put_memory(
                "nope",
                json!({"path": "CLAUDE.md", "content": "x", "base_hash": null}),
            ),
        )
        .await;
        assert_eq!(s, StatusCode::NOT_FOUND);
    }

    #[tokio::test]
    async fn git_summary_route() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (repo, id) = repo_project(&st, dir.path());
        std::fs::write(repo.join("new.txt"), "x").unwrap();

        let (s, _, body) = send(&st, get(&format!("/api/projects/{id}/git"))).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        let v = parse(&body);
        assert!(v["branch"].is_string());
        assert_eq!(v["changed_files"], 1);
        assert_eq!(v["recent_commits"][0]["subject"], "init");
        assert_eq!(v["worktrees"].as_array().unwrap().len(), 1);
        assert!(v["worktrees"][0]["path"].is_string());

        // 2초 안에는 지난 요약을 준다 (#199). worktree를 지우거나 만들면 비운다.
        std::fs::write(repo.join("new2.txt"), "x").unwrap();
        let (_, _, body) = send(&st, get(&format!("/api/projects/{id}/git"))).await;
        assert_eq!(parse(&body)["changed_files"], 1, "캐시된 요약");
        st.git_cache.clear();
        let (_, _, body) = send(&st, get(&format!("/api/projects/{id}/git"))).await;
        assert_eq!(parse(&body)["changed_files"], 2);

        // git 저장소가 아니면 422 `not_git`(앱은 오류 대신 "git 저장소 아님")
        let plain = tempfile::tempdir().unwrap();
        let other = st.board.add_project(plain.path()).unwrap().id;
        let (s, _, body) = send(&st, get(&format!("/api/projects/{other}/git"))).await;
        assert_eq!(s, StatusCode::UNPROCESSABLE_ENTITY, "{body}");
        assert_eq!(parse(&body)["error"], "not_git");
    }

    // ---- worktree 합치기·정리 ----

    fn git_ok(dir: &std::path::Path, args: &[&str]) {
        let ok = pitwall_core::process::command("git")
            .arg("-C")
            .arg(dir)
            .args(args)
            .status()
            .unwrap()
            .success();
        assert!(ok, "git {args:?}");
    }

    /// 프로젝트 저장소에 `branch` worktree를 만들고 `file`을 커밋한다.
    fn worktree_with_commit(
        repo: &std::path::Path,
        branch: &str,
        file: &str,
        content: &str,
    ) -> std::path::PathBuf {
        let wt = repo.with_file_name(format!("app-{branch}"));
        git_ok(
            repo,
            &["worktree", "add", "-q", "-b", branch, wt.to_str().unwrap()],
        );
        std::fs::write(wt.join(file), content).unwrap();
        git_ok(&wt, &["add", file]);
        git_ok(&wt, &["commit", "-q", "-m", file]);
        wt
    }

    fn worktree_req(id: &str, action: &str, path: &std::path::Path) -> Request<Body> {
        authed("POST", &format!("/api/projects/{id}/worktrees/{action}"))
            .header(header::CONTENT_TYPE, "application/json")
            .body(json_body(json!({ "path": path })))
            .unwrap()
    }

    #[tokio::test]
    async fn worktree_remove_route() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (repo, id) = repo_project(&st, dir.path());
        git_ok(&repo, &["config", "user.name", "t"]);
        git_ok(&repo, &["config", "user.email", "t@example.com"]);
        git_ok(&repo, &["config", "commit.gpgsign", "false"]);
        let done = worktree_with_commit(&repo, "done", "d.txt", "d");

        // 합치기 API는 없다 (2026-12-02): 보내도 메인 폴더에 아무것도 합쳐지지 않는다.
        let (_, _, body) = send(&st, worktree_req(&id, "merge", &done)).await;
        assert!(!body.contains("\"result\""), "{body}");
        assert!(!repo.join("d.txt").exists());

        // 토큰 없음 401, 없는 프로젝트 404, 메인 폴더 400.
        let r = req("POST", &format!("/api/projects/{id}/worktrees/remove"))
            .header(header::CONTENT_TYPE, "application/json")
            .body(json_body(json!({ "path": done })))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::UNAUTHORIZED);
        assert_eq!(
            send(&st, worktree_req("nope", "remove", &done)).await.0,
            StatusCode::NOT_FOUND
        );
        assert_eq!(
            send(&st, worktree_req(&id, "remove", &repo)).await.0,
            StatusCode::BAD_REQUEST
        );

        // 그 worktree에서 끝나지 않은 세션이 있으면 정리 409.
        let tag = uuid::Uuid::new_v4();
        st.board
            .register_owned(tag, done.clone(), None, jiff::Timestamp::now());
        let (s, _, body) = send(&st, worktree_req(&id, "remove", &done)).await;
        assert_eq!(s, StatusCode::CONFLICT, "{body}");
        assert!(done.is_dir());

        // git이 무시하는 파일이 있으면 409와 경로, `ignored_ok`를 보내면 지운다 (#255).
        std::fs::write(
            repo.join(".git/info/exclude"),
            ".env
",
        )
        .unwrap();
        let env = worktree_with_commit(&repo, "env", "e.txt", "e");
        std::fs::write(env.join(".env"), "KEY=1").unwrap();
        let (s, _, body) = send(&st, worktree_req(&id, "remove", &env)).await;
        assert_eq!(s, StatusCode::CONFLICT, "{body}");
        assert_eq!(parse(&body)["ignored"], json!([".env"]));
        assert!(env.join(".env").exists());
        let r = authed("POST", &format!("/api/projects/{id}/worktrees/remove"))
            .header(header::CONTENT_TYPE, "application/json")
            .body(json_body(json!({ "path": env, "ignored_ok": true })))
            .unwrap();
        let (s, _, body) = send(&st, r).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert!(!env.exists());

        // 커밋 안 된 변경은 409와 줄, `force`를 보내면 지운다. 안 합친 브랜치는 `delete_branch`일 때만 지운다.
        let wip = worktree_with_commit(&repo, "wip", "w.txt", "w");
        std::fs::write(wip.join("w.txt"), "edited").unwrap();
        let (s, _, body) = send(&st, worktree_req(&id, "remove", &wip)).await;
        assert_eq!(s, StatusCode::CONFLICT, "{body}");
        assert_eq!(parse(&body)["changes"], json!([" M w.txt"]));
        assert!(wip.join("w.txt").exists());
        let r = authed("POST", &format!("/api/projects/{id}/worktrees/remove"))
            .header(header::CONTENT_TYPE, "application/json")
            .body(json_body(
                json!({ "path": wip, "force": true, "delete_branch": true }),
            ))
            .unwrap();
        let (s, _, body) = send(&st, r).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert_eq!(parse(&body)["branch_deleted"], json!(true));
        assert!(!wip.exists());

        // 안에 링크·정션이 있으면 409와 경로, `links_ok`를 보내면 링크만 지우고 정리한다 (#198).
        let outside = dir.path().join("outside");
        std::fs::create_dir_all(&outside).unwrap();
        std::fs::write(outside.join("keep.txt"), "k").unwrap();
        let linked = worktree_with_commit(&repo, "linked", "l.txt", "l");
        #[cfg(windows)]
        assert!(
            std::process::Command::new("cmd")
                .arg("/C")
                .arg("mklink")
                .arg("/J")
                .arg(linked.join("dep"))
                .arg(&outside)
                .output()
                .unwrap()
                .status
                .success()
        );
        #[cfg(unix)]
        std::os::unix::fs::symlink(&outside, linked.join("dep")).unwrap();
        std::fs::write(repo.join(".git/info/exclude"), "dep\n").unwrap();
        let (s, _, body) = send(&st, worktree_req(&id, "remove", &linked)).await;
        assert_eq!(s, StatusCode::CONFLICT, "{body}");
        assert_eq!(parse(&body)["links"], json!(["dep"]));
        assert!(linked.join("dep").exists());
        let r = authed("POST", &format!("/api/projects/{id}/worktrees/remove"))
            .header(header::CONTENT_TYPE, "application/json")
            .body(json_body(json!({ "path": linked, "links_ok": true })))
            .unwrap();
        let (s, _, body) = send(&st, r).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert!(!linked.exists());
        assert!(outside.join("keep.txt").exists());

        // 세션 없는 worktree: 지우고, 합쳐졌으니 브랜치도 지운다.
        let other = worktree_with_commit(&repo, "other", "o.txt", "o");
        git_ok(&repo, &["merge", "-q", "--no-edit", "other"]);
        let (_, _, body) = send(&st, get(&format!("/api/projects/{id}/git"))).await;
        assert_eq!(parse(&body)["worktrees"].as_array().unwrap().len(), 3);
        let (s, _, body) = send(&st, worktree_req(&id, "remove", &other)).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert_eq!(parse(&body)["branch_deleted"], true);
        assert!(!other.exists());
        // 지운 직후 요약은 캐시가 아니라 새로 읽은 것이다 (#199).
        let (_, _, body) = send(&st, get(&format!("/api/projects/{id}/git"))).await;
        assert_eq!(parse(&body)["worktrees"].as_array().unwrap().len(), 2);
    }

    /// 정리 가능 목: 끝나지 않은 세션이 있는 worktree는 빠진다.
    /// 보관됨 되살리기: 합치지 않아 남은 브랜치가 cleanable의 `archived`에 오고, restore로 다시 만든다.
    #[tokio::test]
    async fn worktree_restore_route() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (repo, id) = repo_project(&st, dir.path());
        git_ok(&repo, &["config", "user.name", "t"]);
        git_ok(&repo, &["config", "user.email", "t@example.com"]);
        git_ok(&repo, &["config", "commit.gpgsign", "false"]);
        let wip = worktree_with_commit(&repo, "wip", "w.txt", "w");
        let (s, _, body) = send(&st, worktree_req(&id, "remove", &wip)).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert_eq!(parse(&body)["branch_deleted"], false);

        let url = format!("/api/projects/{id}/worktrees/cleanable");
        let (_, _, body) = send(&st, get(&url)).await;
        assert_eq!(parse(&body)["archived"][0]["branch"], "wip");

        let restore = |branch: &str| {
            authed("POST", &format!("/api/projects/{id}/worktrees/restore"))
                .header(header::CONTENT_TYPE, "application/json")
                .body(json_body(json!({ "branch": branch })))
                .unwrap()
        };
        // 되살릴 때도 `.worktreeinclude` 무시 파일을 옮긴다 (DESIGN.md 4.6).
        std::fs::write(repo.join(".git").join("info").join("exclude"), ".env\n").unwrap();
        std::fs::write(repo.join(".env"), "K=1").unwrap();
        std::fs::write(repo.join(".worktreeinclude"), ".env\n").unwrap();
        let (s, _, body) = send(&st, restore("wip")).await;
        assert_eq!(s, StatusCode::CREATED, "{body}");
        assert_eq!(parse(&body)["branch"], "wip");
        assert!(parse(&body).get("include_skipped").is_none(), "{body}");
        assert!(wip.join("w.txt").is_file());
        assert_eq!(std::fs::read_to_string(wip.join(".env")).unwrap(), "K=1");
        // 되살린 직후 목록은 캐시가 아니라 새로 읽은 것이다.
        let (_, _, body) = send(&st, get(&url)).await;
        assert!(
            parse(&body)["archived"].as_array().unwrap().is_empty(),
            "{body}"
        );

        assert_eq!(send(&st, restore("wip")).await.0, StatusCode::CONFLICT);
        assert_eq!(send(&st, restore("nope")).await.0, StatusCode::BAD_REQUEST);
        assert_eq!(
            send(&st, restore("--force")).await.0,
            StatusCode::BAD_REQUEST
        );
    }

    /// 잠긴 worktree는 409 `locked`(git 출력 없음)이고 그대로 남는다.
    #[tokio::test]
    async fn remove_locked_worktree_is_conflict_with_code() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (repo, id) = repo_project(&st, dir.path());
        git_ok(&repo, &["config", "user.name", "t"]);
        git_ok(&repo, &["config", "user.email", "t@example.com"]);
        git_ok(&repo, &["config", "commit.gpgsign", "false"]);
        let held = worktree_with_commit(&repo, "held", "h.txt", "h");
        git_ok(&repo, &["merge", "-q", "--no-edit", "held"]);
        git_ok(
            &repo,
            &[
                "worktree",
                "lock",
                "--reason",
                "agent",
                held.to_str().unwrap(),
            ],
        );
        let (s, _, body) = send(&st, worktree_req(&id, "remove", &held)).await;
        assert_eq!(s, StatusCode::CONFLICT, "{body}");
        assert_eq!(parse(&body)["error"], "locked");
        assert!(held.is_dir());
    }

    #[tokio::test]
    async fn worktree_cleanable_route() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (repo, id) = repo_project(&st, dir.path());
        git_ok(&repo, &["config", "user.name", "t"]);
        git_ok(&repo, &["config", "user.email", "t@example.com"]);
        git_ok(&repo, &["config", "commit.gpgsign", "false"]);
        let merged = worktree_with_commit(&repo, "merged", "m.txt", "m");
        git_ok(&repo, &["merge", "-q", "--no-edit", "merged"]);
        let busy = worktree_with_commit(&repo, "busy", "b.txt", "b");
        git_ok(&repo, &["merge", "-q", "--no-edit", "busy"]);
        let wip = worktree_with_commit(&repo, "wip", "w.txt", "w");
        st.board.register_owned(
            uuid::Uuid::new_v4(),
            busy.clone(),
            None,
            jiff::Timestamp::now(),
        );

        let url = format!("/api/projects/{id}/worktrees/cleanable");
        let (s, _, body) = send(&st, get(&url)).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        let keys: Vec<String> = parse(&body)["paths"]
            .as_array()
            .unwrap()
            .iter()
            .map(|p| pitwall_core::paths::compare_key(std::path::Path::new(p.as_str().unwrap())))
            .collect();
        assert_eq!(keys, vec![pitwall_core::paths::compare_key(&merged)]);
        // 정리 못 하는 것은 첫 이유와 함께 `blocked`에 온다.
        let mut why: Vec<(String, String)> = parse(&body)["blocked"]
            .as_array()
            .unwrap()
            .iter()
            .map(|b| {
                let path = std::path::Path::new(b["path"].as_str().unwrap());
                (
                    pitwall_core::paths::compare_key(path),
                    b["reason"].as_str().unwrap().to_owned(),
                )
            })
            .collect();
        why.sort();
        let mut want = vec![
            (
                pitwall_core::paths::compare_key(&busy),
                "session".to_owned(),
            ),
            (
                pitwall_core::paths::compare_key(&wip),
                "not_merged".to_owned(),
            ),
        ];
        want.sort();
        assert_eq!(why, want);
        assert!(busy.is_dir() && wip.is_dir(), "읽기만 한다");

        assert_eq!(
            send(&st, get("/api/projects/nope/worktrees/cleanable"))
                .await
                .0,
            StatusCode::NOT_FOUND
        );
        let (_, plain) = plain_project(&st, &dir.path().join("plain"));
        assert_eq!(
            send(
                &st,
                get(&format!("/api/projects/{plain}/worktrees/cleanable"))
            )
            .await
            .0,
            StatusCode::UNPROCESSABLE_ENTITY
        );
    }

    // ---- 읽기 전용 파일 API ----

    /// 쿼리 값 퍼센트 인코딩 (영숫자와 `-_.~`만 그대로).
    fn enc(s: &str) -> String {
        s.bytes()
            .map(|b| match b {
                b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                    (b as char).to_string()
                }
                _ => format!("%{b:02X}"),
            })
            .collect()
    }

    fn files_url(id: &str, root: &std::path::Path) -> String {
        format!(
            "/api/projects/{id}/files?root={}",
            enc(&root.to_string_lossy())
        )
    }

    fn content_url(id: &str, root: &std::path::Path, path: &str) -> String {
        format!(
            "/api/projects/{id}/files/content?root={}&path={}",
            enc(&root.to_string_lossy()),
            enc(path)
        )
    }

    fn raw_url(id: &str, root: &std::path::Path, path: &str) -> String {
        content_url(id, root, path).replacen("/files/content?", "/files/raw?", 1)
    }

    fn diff_url(id: &str, root: &std::path::Path, extra: &str) -> String {
        format!(
            "/api/projects/{id}/diff?root={}{extra}",
            enc(&root.to_string_lossy())
        )
    }

    #[tokio::test]
    async fn diff_lists_changed_files_and_file_hunks() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (repo, id) = repo_project(&st, dir.path());
        std::fs::write(repo.join("a.rs"), "one\ntwo\n").unwrap();

        let (s, _, body) = send(&st, get(&diff_url(&id, &repo, ""))).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        let v = parse(&body);
        assert_eq!(v["files"][0]["path"], "a.rs");
        assert_eq!(v["files"][0]["status"], "added");
        assert_eq!(v["files"][0]["added"], 2);
        assert_eq!(v["truncated"], false);
        assert!(v.get("auto").is_some() && v.get("candidates").is_some());

        let url = format!(
            "/api/projects/{id}/diff/file?root={}&path=a.rs",
            enc(&repo.to_string_lossy())
        );
        let (s, _, body) = send(&st, get(&url)).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        let v = parse(&body);
        assert_eq!(v["hunks"][0]["lines"][1]["text"], "two");
        assert_eq!(v["hunks"][0]["lines"][1]["kind"], "add");
        let (s, _, _) = send(&st, get(&format!("{url}&old_path=..%2Fx"))).await;
        assert_eq!(s, StatusCode::BAD_REQUEST, "옛 경로도 같은 경로 검사");
    }

    #[tokio::test]
    async fn diff_rejects_bad_root_base_and_non_git() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (repo, id) = repo_project(&st, dir.path());
        let outside = dir.path().join("outside");
        std::fs::create_dir_all(&outside).unwrap();
        let (s, _, _) = send(&st, get(&diff_url(&id, &outside, ""))).await;
        assert_eq!(s, StatusCode::BAD_REQUEST);
        let (s, _, _) = send(&st, get(&diff_url(&id, &repo, "&base=-x"))).await;
        assert_eq!(s, StatusCode::BAD_REQUEST);
        let (s, _, _) = send(&st, get("/api/projects/nope/diff?root=x")).await;
        assert_eq!(s, StatusCode::NOT_FOUND);

        let plain_dir = tempfile::tempdir().unwrap();
        let (root, pid) = plain_project(&st, plain_dir.path());
        let (s, _, _) = send(&st, get(&diff_url(&pid, &root, ""))).await;
        assert_eq!(s, StatusCode::UNPROCESSABLE_ENTITY);
    }

    fn ship_url(id: &str, root: &std::path::Path) -> String {
        format!(
            "/api/projects/{id}/ship?root={}",
            enc(&root.to_string_lossy())
        )
    }

    #[tokio::test]
    async fn ship_commits_chosen_files_and_reports_codes() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (repo, id) = repo_project(&st, dir.path());
        for (k, v) in [
            ("user.name", "t"),
            ("user.email", "t@example.com"),
            ("commit.gpgsign", "false"),
        ] {
            let ok = pitwall_core::process::command("git")
                .arg("-C")
                .arg(&repo)
                .args(["config", k, v])
                .status()
                .unwrap()
                .success();
            assert!(ok);
        }
        std::fs::write(repo.join("a.rs"), "one\n").unwrap();
        let root = repo.to_string_lossy().to_string();

        let (s, _, body) = send(&st, get(&ship_url(&id, &repo))).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        let v = parse(&body);
        assert_eq!(
            (
                v["remote"].clone(),
                v["pushed"].clone(),
                v["operation"].clone()
            ),
            (json!(null), json!(false), json!(null))
        );
        assert_eq!(v["conflicts"], json!([]));

        let commit = |paths: serde_json::Value, message: &str| {
            json_req(
                "POST",
                &format!("/api/projects/{id}/ship/commit"),
                json!({ "root": root, "paths": paths, "message": message }),
            )
        };
        let (s, _, body) = send(&st, commit(json!(["a.rs"]), "feat: a")).await;
        assert_eq!(s, StatusCode::CREATED, "{body}");
        assert_eq!(parse(&body)["short_hash"].as_str().unwrap().len(), 7);
        let (s, _, body) = send(&st, commit(json!(["a.rs"]), "again")).await;
        assert_eq!(
            (s, parse(&body)["error"].clone()),
            (StatusCode::BAD_REQUEST, json!("not_changed"))
        );

        let (s, _, body) = send(
            &st,
            json_req(
                "POST",
                &format!("/api/projects/{id}/ship/push"),
                json!({ "root": root }),
            ),
        )
        .await;
        assert_eq!(
            (s, parse(&body)["error"].clone()),
            (StatusCode::CONFLICT, json!("no_remote"))
        );
        let pr = json!({ "root": root, "base": "main", "title": "t" });
        let (s, _, body) = send(
            &st,
            json_req("POST", &format!("/api/projects/{id}/ship/pr"), pr),
        )
        .await;
        assert_eq!(
            (s, parse(&body)["error"].clone()),
            (StatusCode::CONFLICT, json!("not_github"))
        );
    }

    #[tokio::test]
    async fn ship_rejects_bad_root_and_non_git() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (_repo, id) = repo_project(&st, dir.path());
        let outside = dir.path().join("outside");
        std::fs::create_dir_all(&outside).unwrap();
        let (s, _, _) = send(&st, get(&ship_url(&id, &outside))).await;
        assert_eq!(s, StatusCode::BAD_REQUEST);
        let body = json!({ "root": outside, "paths": ["a"], "message": "m" });
        let (s, _, _) = send(
            &st,
            json_req("POST", &format!("/api/projects/{id}/ship/commit"), body),
        )
        .await;
        assert_eq!(s, StatusCode::BAD_REQUEST);
        let (s, _, _) = send(&st, get("/api/projects/nope/ship?root=x")).await;
        assert_eq!(s, StatusCode::NOT_FOUND);

        let plain_dir = tempfile::tempdir().unwrap();
        let (root, pid) = plain_project(&st, plain_dir.path());
        let (s, _, _) = send(&st, get(&ship_url(&pid, &root))).await;
        assert_eq!(s, StatusCode::UNPROCESSABLE_ENTITY);
    }

    #[tokio::test]
    async fn file_routes_require_token_and_origin() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (repo, id) = repo_project(&st, dir.path());
        for path in [
            files_url(&id, &repo),
            content_url(&id, &repo, "a.txt"),
            raw_url(&id, &repo, "a.png"),
        ] {
            let (s, _, _) = send(&st, req("GET", &path).body(Body::empty()).unwrap()).await;
            assert_eq!(s, StatusCode::UNAUTHORIZED, "{path}");
            let r = authed("GET", &path)
                .header(header::ORIGIN, "http://evil.example")
                .body(Body::empty())
                .unwrap();
            assert_eq!(send(&st, r).await.0, StatusCode::FORBIDDEN, "{path}");
        }
    }

    #[tokio::test]
    async fn file_list_and_content() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (repo, id) = repo_project(&st, dir.path());
        std::fs::create_dir_all(repo.join("src")).unwrap();
        std::fs::write(
            repo.join(".gitignore"),
            ".env
",
        )
        .unwrap();
        std::fs::write(repo.join("src").join("main.rs"), "fn main() {}").unwrap();
        std::fs::write(repo.join(".env"), "SECRET=1").unwrap();
        std::fs::write(repo.join("img.bin"), [0u8, 1, 2]).unwrap();

        // 하위 폴더를 root로 줘도 worktree 루트 기준이다.
        let (s, _, body) = send(&st, get(&files_url(&id, &repo.join("src")))).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        let v = parse(&body);
        assert_eq!(v["files"], json!([".gitignore", "img.bin", "src/main.rs"]));
        assert_eq!(v["truncated"], false);
        // 커밋이 없어 모두 새 파일이다.
        assert_eq!(v["changed"], v["files"]);
        let root = std::path::PathBuf::from(v["root"].as_str().unwrap());
        assert_eq!(
            pitwall_core::paths::compare_key(&root),
            pitwall_core::paths::compare_key(&repo)
        );

        let (s, _, body) = send(&st, get(&content_url(&id, &repo, "src/main.rs"))).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert_eq!(
            parse(&body),
            json!({"path": "src/main.rs", "content": "fn main() {}"})
        );

        let (s, _, body) = send(&st, get(&content_url(&id, &repo, "img.bin"))).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert_eq!(
            parse(&body),
            json!({"path": "img.bin", "skipped": "binary"})
        );

        for path in [".env", "../x", ".git/config", "src"] {
            let (s, _, body) = send(&st, get(&content_url(&id, &repo, path))).await;
            assert_eq!(s, StatusCode::BAD_REQUEST, "{path}: {body}");
            assert!(parse(&body)["error"].is_string());
        }
        let (s, _, _) = send(&st, get(&content_url(&id, &repo, "nope.txt"))).await;
        assert_eq!(s, StatusCode::NOT_FOUND);
    }

    #[tokio::test]
    async fn file_raw_serves_images_only() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (repo, id) = repo_project(&st, dir.path());
        let png = b"\x89PNG\r\n\x1a\nbody".to_vec();
        std::fs::write(repo.join(".gitignore"), "secret.png\n").unwrap();
        std::fs::write(repo.join("a.png"), &png).unwrap();
        std::fs::write(repo.join("secret.png"), &png).unwrap();
        std::fs::write(repo.join("fake.png"), "text").unwrap();
        std::fs::write(repo.join("a.txt"), "text").unwrap();

        let r = authed("GET", &raw_url(&id, &repo, "a.png"))
            .body(Body::empty())
            .unwrap();
        let resp = router(st.clone()).oneshot(r).await.unwrap();
        assert_eq!(resp.status(), StatusCode::OK);
        assert_eq!(resp.headers()[header::CONTENT_TYPE], "image/png");
        let bytes = axum::body::to_bytes(resp.into_body(), usize::MAX)
            .await
            .unwrap();
        assert_eq!(bytes.as_ref(), png.as_slice());

        for (path, want) in [
            ("a.txt", StatusCode::UNSUPPORTED_MEDIA_TYPE),
            ("fake.png", StatusCode::UNSUPPORTED_MEDIA_TYPE),
            ("secret.png", StatusCode::BAD_REQUEST),
            ("../x.png", StatusCode::BAD_REQUEST),
            (".git/x.png", StatusCode::BAD_REQUEST),
            ("nope.png", StatusCode::NOT_FOUND),
        ] {
            let (s, _, body) = send(&st, get(&raw_url(&id, &repo, path))).await;
            assert_eq!(s, want, "{path}: {body}");
        }
    }

    #[tokio::test]
    async fn file_routes_reject_foreign_root_and_unknown_project() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (_, id) = repo_project(&st, dir.path());
        let outside = pitwall_core::paths::normalize(dir.path()).join("outside");
        std::fs::create_dir_all(&outside).unwrap();
        let (s, _, body) = send(&st, get(&files_url(&id, &outside))).await;
        assert_eq!(s, StatusCode::BAD_REQUEST, "{body}");
        let (s, _, _) = send(&st, get(&content_url(&id, &outside, "a.txt"))).await;
        assert_eq!(s, StatusCode::BAD_REQUEST);
        let (s, _, _) = send(&st, get(&files_url("nope", &outside))).await;
        assert_eq!(s, StatusCode::NOT_FOUND);

        // git 저장소가 아닌 프로젝트는 폴더를 훑는다
        let plain = tempfile::tempdir().unwrap();
        std::fs::write(plain.path().join("a.txt"), "a").unwrap();
        let other = st.board.add_project(plain.path()).unwrap().id;
        let (s, _, body) = send(&st, get(&files_url(&other, plain.path()))).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert_eq!(parse(&body)["files"], json!(["a.txt"]));
    }

    // ---- 프로젝트 탐색 (DESIGN.md 6.1) ----

    #[tokio::test]
    async fn discover_route_requires_token_and_origin() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let (s, _, _) = send(
            &st,
            req("GET", "/api/discover").body(Body::empty()).unwrap(),
        )
        .await;
        assert_eq!(s, StatusCode::UNAUTHORIZED);
        let r = authed("GET", "/api/discover")
            .header(header::ORIGIN, "http://evil.example")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::FORBIDDEN);
    }

    #[tokio::test]
    async fn discover_lists_repos_and_skips_registered_ones() {
        let dir = tempfile::tempdir().unwrap();
        let home = pitwall_core::paths::normalize(dir.path()).join("home");
        for name in ["alpha", "beta"] {
            std::fs::create_dir_all(home.join("git").join(name).join(".git")).unwrap();
        }
        let mut st = state(dir.path());
        st.home_dir = Some(home.clone());

        let (s, _, body) = send(&st, get("/api/discover")).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        // Windows에서는 임시 홈이 있는 드라이브 루트(실제 C:\git 등)도 훑으므로 홈 아래 것만 본다.
        let under_home = |v: &serde_json::Value| -> Vec<serde_json::Value> {
            v.as_array()
                .unwrap()
                .iter()
                .filter(|c| std::path::Path::new(c["path"].as_str().unwrap()).starts_with(&home))
                .cloned()
                .collect()
        };
        let v = under_home(&parse(&body));
        assert_eq!(v.len(), 2);
        assert_eq!(v[0]["name"], "alpha");
        assert_eq!(
            v[0]["path"],
            home.join("git").join("alpha").to_str().unwrap()
        );

        // 등록하면 후보에서 빠진다.
        st.board
            .add_project(&home.join("git").join("alpha"))
            .unwrap();
        let (_, _, body) = send(&st, get("/api/discover")).await;
        let v = under_home(&parse(&body));
        assert_eq!(v.len(), 1);
        assert_eq!(v[0]["name"], "beta");
    }

    /// 이름 목록에 없는 폴더라도 보드에 있는 세션의 작업 폴더 옆 저장소는 후보다.
    #[tokio::test]
    async fn discover_follows_session_workspaces() {
        let dir = tempfile::tempdir().unwrap();
        let home = pitwall_core::paths::normalize(dir.path()).join("home");
        let work = home.join("my-work");
        for name in ["seen", "sibling"] {
            std::fs::create_dir_all(work.join(name).join(".git")).unwrap();
        }
        let mut st = state(dir.path());
        st.home_dir = Some(home.clone());
        let names_under_work = |body: &str| -> Vec<String> {
            parse(body)
                .as_array()
                .unwrap()
                .iter()
                .filter(|c| std::path::Path::new(c["path"].as_str().unwrap()).starts_with(&work))
                .map(|c| c["name"].as_str().unwrap().to_owned())
                .collect()
        };

        let (_, _, body) = send(&st, get("/api/discover")).await;
        assert!(names_under_work(&body).is_empty(), "{body}");

        owned_hook(
            &st.board,
            pitwall_core::hooks::HookKind::SessionStart,
            "s1",
            &work.join("seen"),
            jiff::Timestamp::now(),
        );
        let (s, _, body) = send(&st, get("/api/discover")).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert_eq!(names_under_work(&body), ["seen", "sibling"]);
    }

    /// 홈을 못 찾으면 오류가 아니라 빈 목록이다.
    #[tokio::test]
    async fn discover_without_home_is_empty() {
        let dir = tempfile::tempdir().unwrap();
        let mut st = state(dir.path());
        st.home_dir = None;
        let (s, _, body) = send(&st, get("/api/discover")).await;
        assert_eq!(s, StatusCode::OK, "{body}");
        assert_eq!(parse(&body), json!([]));
    }

    /// 끝-끝: API로 등록한 프로젝트의 CLAUDE.md를 바꾸면 WebSocket으로 memory.changed가 온다.
    #[tokio::test]
    async fn websocket_streams_memory_changed() {
        use futures_util::StreamExt;
        let dir = tempfile::tempdir().unwrap();
        let listener = tokio::net::TcpListener::bind(bind_addr(0)).await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let mut st = state(dir.path());
        st.port = port;
        st.memory_watch = Some(Arc::new(
            pitwall_core::memory::watch::MemoryWatcher::new(st.board.events()).unwrap(),
        ));
        let app = router(st.clone());
        tokio::spawn(async move { axum::serve(listener, app).await });
        let mut ws = connect_ws(port).await;

        let root = pitwall_core::paths::normalize(dir.path()).join("app");
        std::fs::create_dir_all(&root).unwrap();
        let mut local = st.clone();
        local.port = 7311;
        let (s, _, body) = send(
            &local,
            authed("POST", "/api/projects")
                .header(header::CONTENT_TYPE, "application/json")
                .body(json_body(json!({ "path": root })))
                .unwrap(),
        )
        .await;
        assert_eq!(s, StatusCode::CREATED);
        let id = parse(&body)["id"].as_str().unwrap().to_owned();
        tokio::time::sleep(Duration::from_millis(300)).await;
        std::fs::write(root.join("CLAUDE.md"), "edited by a session").unwrap();

        let deadline = tokio::time::Instant::now() + Duration::from_secs(10);
        loop {
            let msg = tokio::time::timeout_at(deadline, ws.next())
                .await
                .expect("memory.changed가 와야 한다")
                .unwrap()
                .unwrap();
            let v: serde_json::Value = serde_json::from_str(msg.to_text().unwrap()).unwrap();
            if v["type"] == "memory.changed" {
                assert_eq!(v["project_id"], id.as_str());
                assert_eq!(v["path"], "CLAUDE.md");
                break;
            }
        }
    }

    // ---- 포트 폴백, health, 이중 실행 확인 (DESIGN.md 5장, 6.1, 7장 1항) ----

    #[test]
    fn falls_back_only_for_in_use_or_permission_denied() {
        use std::io::ErrorKind;
        assert!(should_fallback(ErrorKind::AddrInUse));
        // Windows os error 10013 (예약 포트 범위)은 PermissionDenied로 온다.
        assert!(should_fallback(ErrorKind::PermissionDenied));
        assert_eq!(
            std::io::Error::from_raw_os_error(if cfg!(windows) { 10013 } else { 13 }).kind(),
            ErrorKind::PermissionDenied
        );
        assert!(!should_fallback(ErrorKind::AddrNotAvailable));
        assert!(!should_fallback(ErrorKind::Other));
    }

    #[tokio::test]
    async fn busy_port_falls_back_to_os_port_on_loopback() {
        let taken = std::net::TcpListener::bind(bind_addr(0)).unwrap();
        let busy = taken.local_addr().unwrap().port();
        let listener = bind_loopback(busy).await.unwrap();
        let addr = listener.local_addr().unwrap();
        assert_eq!(addr.ip().to_string(), "127.0.0.1");
        assert_ne!(addr.port(), busy);
        assert_ne!(addr.port(), 0);
    }

    #[tokio::test]
    async fn free_port_is_used_as_is() {
        let free = std::net::TcpListener::bind(bind_addr(0)).unwrap();
        let port = free.local_addr().unwrap().port();
        drop(free);
        let listener = bind_loopback(port).await.unwrap();
        assert_eq!(listener.local_addr().unwrap().port(), port);
    }

    #[tokio::test]
    async fn health_requires_token_and_returns_pid_and_version() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let r = req("GET", "/api/health").body(Body::empty()).unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::UNAUTHORIZED);
        let r = authed("GET", "/api/health")
            .header(header::ORIGIN, "http://evil.example")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::FORBIDDEN);

        let (s, ct, body) = send(&st, get("/api/health")).await;
        assert_eq!(s, StatusCode::OK);
        assert!(ct.starts_with("application/json"), "{ct}");
        assert_eq!(
            parse(&body),
            json!({"pid": std::process::id(), "version": pitwall_core::VERSION})
        );
        assert!(!body.contains(TOKEN));
    }

    /// 앱이 서버를 끌 때 쓴다(DESIGN.md 7.2). 토큰이 있어야 하고, 받으면 종료 알림을 울린다.
    #[tokio::test]
    async fn shutdown_requires_token_and_signals_stop() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let r = req("POST", "/api/shutdown").body(Body::empty()).unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::UNAUTHORIZED);
        let r = authed("GET", "/api/shutdown").body(Body::empty()).unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::METHOD_NOT_ALLOWED);

        let r = authed("POST", "/api/shutdown").body(Body::empty()).unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::ACCEPTED);
        tokio::time::timeout(Duration::from_secs(1), st.shutdown.notified())
            .await
            .expect("종료 알림");
    }

    #[tokio::test]
    async fn server_alive_only_for_answering_server_with_same_token() {
        let dir = tempfile::tempdir().unwrap();
        let (_st, port) = serve_on_random_port(dir.path()).await;
        let check = |port: u16, token: &str| {
            let rt = Runtime {
                port,
                token: token.into(),
                pid: 1,
            };
            tokio::task::spawn_blocking(move || runtime::server_alive(&rt))
        };
        assert!(check(port, TOKEN).await.unwrap());
        assert!(!check(port, "other-token").await.unwrap(), "다른 토큰");

        let dead = std::net::TcpListener::bind(bind_addr(0)).unwrap();
        let dead_port = dead.local_addr().unwrap().port();
        drop(dead);
        assert!(!check(dead_port, TOKEN).await.unwrap(), "아무도 없는 포트");
    }

    // ---- M6.9 관리 API ----

    /// 디스크 루트를 임시 폴더로 돌린 상태. `(state, claude_home, temp)`.
    fn maint_state(dir: &std::path::Path) -> (AppState, PathBuf, PathBuf) {
        let mut st = state(dir);
        let home = dir.join("claude");
        let temp = dir.join("temp");
        std::fs::create_dir_all(&home).unwrap();
        std::fs::create_dir_all(&temp).unwrap();
        st.claude_home = Some(home.clone());
        st.temp_dir = temp.clone();
        (st, home, temp)
    }

    fn old_file(path: &std::path::Path) {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, b"0123456789").unwrap();
        let f = std::fs::OpenOptions::new().write(true).open(path).unwrap();
        let at = std::time::SystemTime::now() - Duration::from_secs(40 * 86_400);
        // 정리는 수정 시각과 만든 시각(Windows)이 모두 지나야 지운다.
        let times = std::fs::FileTimes::new().set_modified(at);
        #[cfg(windows)]
        let times = std::os::windows::fs::FileTimesExt::set_created(times, at);
        f.set_times(times).unwrap();
    }

    /// 디스크 정리(M6.9)는 [이어서 하기](M6.3) 기록에 있는 대화를 지우지 않는다.
    #[test]
    fn disk_cleanup_protects_resumable_sessions() {
        use pitwall_core::restore::{LocationKind, SessionRecord, SessionStore};
        let dir = tempfile::tempdir().unwrap();
        let mut st = state(dir.path());
        let proj = dir.path().join("proj");
        std::fs::create_dir_all(&proj).unwrap();
        let project_id = st.board.add_project(&proj).unwrap().id;
        let file = dir.path().join("sessions.json");
        let mut store = SessionStore::load(file.clone()).0;
        let now = jiff::Timestamp::now();
        // worktree 정리로 폴더가 지워진 기록은 다시 열 수 없으니 보호하지 않는다.
        for (sid, workspace) in [("keep-me", proj.clone()), ("gone", proj.join("removed"))] {
            store.upsert(SessionRecord {
                tag: uuid::Uuid::new_v4(),
                session_id: Some(sid.into()),
                project_id: Some(project_id.clone()),
                workspace,
                location: LocationKind::MainFolder,
                branch: None,
                started_at: now,
                last_at: now,
                last_status: "ended".into(),
                resumed_from: None,
                prompted: true,
                name: None,
                agent: Default::default(),
            });
        }
        store.save().unwrap();
        assert!(!api::protected_sessions(&st).contains("keep-me"));
        st.restore = Some(Arc::new(Restore::open(file).0));
        let keep = api::protected_sessions(&st);
        assert!(keep.contains("keep-me"));
        assert!(!keep.contains("gone"));
    }

    #[test]
    fn test_state_has_no_real_disk_roots() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        assert!(st.claude_home.is_none());
        assert!(!st.temp_dir.exists());
    }

    #[tokio::test]
    async fn maintenance_requires_token() {
        let dir = tempfile::tempdir().unwrap();
        let (st, _, _) = maint_state(dir.path());
        for (method, path) in [
            ("GET", "/api/maintenance/disk"),
            ("POST", "/api/maintenance/disk/clean"),
            ("GET", "/api/status"),
            ("GET", "/api/diag/counters"),
            ("GET", "/api/diag/launch-timing"),
            ("PUT", "/api/diag/launch-timing"),
        ] {
            let r = req(method, path).body(Body::empty()).unwrap();
            assert_eq!(send(&st, r).await.0, StatusCode::UNAUTHORIZED, "{path}");
        }
    }

    #[tokio::test]
    async fn disk_scan_returns_every_row() {
        let dir = tempfile::tempdir().unwrap();
        let (st, _, temp) = maint_state(dir.path());
        old_file(&temp.join("a.tmp"));
        let r = authed("GET", "/api/maintenance/disk")
            .body(Body::empty())
            .unwrap();
        let (status, _, body) = send(&st, r).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        let v: serde_json::Value = serde_json::from_str(&body).unwrap();
        assert_eq!(v["days"], 1);
        let items = v["items"].as_array().unwrap();
        assert_eq!(items.len(), 7);
        assert!(items.iter().any(|i| i["id"] == "codex_cache"));
        assert!(items.iter().any(|i| i["id"] == "codex_transcripts"));
        let t = items.iter().find(|i| i["id"] == "temp").unwrap();
        assert_eq!(t["removable_files"], 1);
        // 한 번 재서 1/3/5일을 모두 담는다. 앱은 기간을 바꿀 때 다시 부르지 않는다.
        let days: Vec<u64> = t["by_days"]
            .as_array()
            .unwrap()
            .iter()
            .map(|p| p["days"].as_u64().unwrap())
            .collect();
        assert_eq!(days, [1, 3, 5]);
        assert_eq!(t["by_days"][0]["removable_files"], 1);
    }

    /// 재기 결과는 잠깐 서버에 둔다. `refresh=1`이나 정리 뒤에는 다시 잰다.
    #[tokio::test]
    async fn disk_scan_is_cached_until_refresh_or_clean() {
        let dir = tempfile::tempdir().unwrap();
        let (st, _, temp) = maint_state(dir.path());
        let temp_files = |q: &'static str| {
            let st = st.clone();
            async move {
                let r = authed("GET", q).body(Body::empty()).unwrap();
                let (status, _, body) = send(&st, r).await;
                assert_eq!(status, StatusCode::OK, "{body}");
                let v: serde_json::Value = serde_json::from_str(&body).unwrap();
                let t = v["items"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .find(|i| i["id"] == "temp")
                    .unwrap()
                    .clone();
                assert_eq!(t["approximate"], false);
                t["total_files"].as_u64().unwrap()
            }
        };
        old_file(&temp.join("a.tmp"));
        assert_eq!(temp_files("/api/maintenance/disk").await, 1);
        old_file(&temp.join("b.tmp"));
        assert_eq!(temp_files("/api/maintenance/disk?days=3").await, 1);
        // 방금 잰 결과(2초 안)면 refresh=1이어도 다시 재지 않는다.
        assert_eq!(temp_files("/api/maintenance/disk?refresh=1").await, 1);
        st.disk_cache.age_by(Duration::from_secs(3));
        assert_eq!(temp_files("/api/maintenance/disk?refresh=1").await, 2);
        let r = authed("POST", "/api/maintenance/disk/clean")
            .header(header::CONTENT_TYPE, "application/json")
            .body(json_body(json!({ "ids": ["claude_cache"], "days": 1 })))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::OK);
        old_file(&temp.join("c.tmp"));
        assert_eq!(temp_files("/api/maintenance/disk").await, 3);
    }

    /// 동시에 온 재기 요청은 하나만 재고 나머지는 그 결과를 받는다(409 아님).
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn concurrent_disk_scans_share_one_measure() {
        let dir = tempfile::tempdir().unwrap();
        let (st, _, temp) = maint_state(dir.path());
        for i in 0..200 {
            old_file(&temp.join(format!("{i}.tmp")));
        }
        let mut tasks = Vec::new();
        for _ in 0..4 {
            let st = st.clone();
            tasks.push(tokio::spawn(async move {
                let r = authed("GET", "/api/maintenance/disk?refresh=1")
                    .body(Body::empty())
                    .unwrap();
                send(&st, r).await.0
            }));
        }
        for t in tasks {
            assert_eq!(t.await.unwrap(), StatusCode::OK);
        }
        assert_eq!(
            st.disk_cache.runs.load(std::sync::atomic::Ordering::SeqCst),
            1
        );
    }

    /// 체크포인트·대화 기록은 `history_days`(1/3/5/7, 기본 7)를 따른다. 6일 된 묶음은 기본이면 남고
    /// `history_days=1`을 고르면 지워진다.
    #[tokio::test]
    async fn history_days_defaults_to_seven() {
        let dir = tempfile::tempdir().unwrap();
        let (st, home, _) = maint_state(dir.path());
        const SID: &str = "11111111-aaaa-4bbb-8ccc-00000000000c";
        let jsonl = home.join("projects").join("p").join(format!("{SID}.jsonl"));
        std::fs::create_dir_all(jsonl.parent().unwrap()).unwrap();
        std::fs::write(&jsonl, b"x").unwrap();
        let f = std::fs::OpenOptions::new()
            .write(true)
            .open(&jsonl)
            .unwrap();
        f.set_modified(std::time::SystemTime::now() - Duration::from_secs(6 * 86_400))
            .unwrap();
        drop(f);
        let r = authed("GET", "/api/maintenance/disk")
            .body(Body::empty())
            .unwrap();
        let (status, _, body) = send(&st, r).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        let v: serde_json::Value = serde_json::from_str(&body).unwrap();
        assert_eq!(v["history_days"], 7);
        let t = v["items"]
            .as_array()
            .unwrap()
            .iter()
            .find(|i| i["id"] == "claude_transcripts")
            .unwrap()
            .clone();
        assert_eq!(t["removable_files"], 0);
        let days: Vec<u64> = t["by_days"]
            .as_array()
            .unwrap()
            .iter()
            .map(|p| p["days"].as_u64().unwrap())
            .collect();
        assert_eq!(days, [1, 3, 5, 7]);
        assert_eq!(t["by_days"][0]["removable_files"], 1);
        let clean = |body: serde_json::Value| {
            authed("POST", "/api/maintenance/disk/clean")
                .header(header::CONTENT_TYPE, "application/json")
                .body(json_body(body))
                .unwrap()
        };
        let (_, _, body) = send(
            &st,
            clean(json!({ "ids": ["claude_transcripts"], "days": 1 })),
        )
        .await;
        assert!(body.contains("\"removed_files\":0"), "{body}");
        assert!(jsonl.exists());
        let (_, _, body) = send(
            &st,
            clean(json!({ "ids": ["claude_transcripts"], "days": 1, "history_days": 1 })),
        )
        .await;
        assert!(body.contains("\"removed_files\":1"), "{body}");
        assert!(!jsonl.exists());
        let r = authed("GET", "/api/maintenance/disk?history_days=9")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::BAD_REQUEST);
    }

    #[tokio::test]
    async fn disk_bad_days_is_400() {
        let dir = tempfile::tempdir().unwrap();
        let (st, _, _) = maint_state(dir.path());
        let r = authed("GET", "/api/maintenance/disk?days=7")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::BAD_REQUEST);
        let r = authed("POST", "/api/maintenance/disk/clean")
            .header(header::CONTENT_TYPE, "application/json")
            .body(json_body(json!({ "ids": ["temp"], "days": 0 })))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::BAD_REQUEST);
    }

    #[tokio::test]
    async fn disk_clean_removes_and_protects_live_sessions() {
        let dir = tempfile::tempdir().unwrap();
        let (st, home, temp) = maint_state(dir.path());
        // 새로 만든 하위 폴더는 통째로 남으므로(쓰는 중일 수 있다) 루트 바로 아래에 둔다.
        let tmp_file = temp.join("old.tmp");
        const LIVE: &str = "11111111-aaaa-4bbb-8ccc-00000000000a";
        const GONE: &str = "11111111-aaaa-4bbb-8ccc-00000000000b";
        let live = home
            .join("projects")
            .join("p")
            .join(format!("{LIVE}.jsonl"));
        let gone = home
            .join("projects")
            .join("p")
            .join(format!("{GONE}.jsonl"));
        for f in [&tmp_file, &live, &gone] {
            old_file(f);
        }
        session_hook(&st, pitwall_core::hooks::HookKind::SessionStart, LIVE);
        let r = authed("POST", "/api/maintenance/disk/clean")
            .header(header::CONTENT_TYPE, "application/json")
            .body(json_body(
                json!({ "ids": ["temp", "claude_transcripts"], "days": 1 }),
            ))
            .unwrap();
        let (status, _, body) = send(&st, r).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        let v: serde_json::Value = serde_json::from_str(&body).unwrap();
        assert_eq!(v["removed_files"], 2, "{body}");
        assert_eq!(v["skipped_protected"], 1, "{body}");
        assert!(!tmp_file.exists());
        assert!(!gone.exists());
        assert!(live.exists(), "살아 있는 세션의 기록은 남는다");
        assert!(temp.exists());
    }

    #[tokio::test]
    async fn disk_busy_is_409() {
        let dir = tempfile::tempdir().unwrap();
        let (st, _, _) = maint_state(dir.path());
        st.maintenance_busy
            .store(true, std::sync::atomic::Ordering::SeqCst);
        let r = authed("GET", "/api/maintenance/disk")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::CONFLICT);
        st.maintenance_busy
            .store(false, std::sync::atomic::Ordering::SeqCst);
        let r = authed("GET", "/api/maintenance/disk")
            .body(Body::empty())
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::OK);
        assert!(
            !st.maintenance_busy
                .load(std::sync::atomic::Ordering::SeqCst),
            "끝나면 풀린다"
        );
    }

    #[tokio::test]
    async fn launch_timing_log_is_off_until_turned_on() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let get = || {
            authed("GET", "/api/diag/launch-timing")
                .body(Body::empty())
                .unwrap()
        };
        let put = |on: bool| {
            authed("PUT", "/api/diag/launch-timing")
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(json!({ "on": on }).to_string()))
                .unwrap()
        };
        let (status, _, body) = send(&st, get()).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        assert_eq!(body, r#"{"on":false}"#);

        let (status, _, body) = send(&st, put(true)).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        assert_eq!(send(&st, get()).await.2, r#"{"on":true}"#);

        send(&st, put(false)).await;
        assert!(!pitwall_core::launch::timing_log());
    }

    #[tokio::test]
    async fn status_reports_pid_and_counts() {
        let dir = tempfile::tempdir().unwrap();
        let (st, _, _) = maint_state(dir.path());
        session_hook(&st, pitwall_core::hooks::HookKind::SessionStart, "a1");
        session_hook(&st, pitwall_core::hooks::HookKind::SessionStart, "b1");
        session_hook(&st, pitwall_core::hooks::HookKind::SessionEnd, "b1");
        let r = authed("GET", "/api/status").body(Body::empty()).unwrap();
        let (status, _, body) = send(&st, r).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        let v: serde_json::Value = serde_json::from_str(&body).unwrap();
        assert_eq!(v["pid"], std::process::id());
        assert_eq!(v["sessions_live"], 1, "{body}");
        assert_eq!(v["sessions_ended"], 1, "{body}");
        assert_eq!(v["ptys_live"], 0);
        assert_eq!(v["ptys_exited"], 0);
        assert!(v["uptime_secs"].is_u64());
        assert!(v["ring_bytes"].is_u64());
    }

    use serde_json::json;

    // ---- statusLine 컨텍스트 사용률 ----

    fn statusline_req(tag: Option<&str>, body: serde_json::Value) -> Request<Body> {
        let mut r = authed("POST", "/statusline").header(header::CONTENT_TYPE, "application/json");
        if let Some(t) = tag {
            r = r.header(TAG_HEADER, t);
        }
        r.body(json_body(body)).unwrap()
    }

    #[tokio::test]
    async fn statusline_sets_context_for_owned_sessions_only() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let tag = uuid::Uuid::new_v4();
        st.board
            .register_owned(tag, dir.path().to_owned(), None, jiff::Timestamp::now());

        // 첫 hook 전(id가 아직 tag)이어도 tag로 찾는다.
        let r = statusline_req(
            Some(&tag.to_string()),
            json!({ "session_id": "claude-9", "used_percentage": 72.4 }),
        );
        assert_eq!(send(&st, r).await.0, StatusCode::NO_CONTENT);
        assert_eq!(st.board.sessions(None)[0].context_percent, Some(72));

        // tag가 없으면(바깥 세션) 아무것도 바꾸지 않는다.
        session_hook(&st, pitwall_core::hooks::HookKind::SessionStart, "outside");
        let r = statusline_req(
            None,
            json!({ "session_id": "outside", "used_percentage": 50 }),
        );
        assert_eq!(send(&st, r).await.0, StatusCode::NO_CONTENT);
        let outside = st
            .board
            .sessions(None)
            .into_iter()
            .find(|s| s.id == "outside")
            .unwrap();
        assert_eq!(outside.context_percent, None);

        // 깨진 본문은 400, 토큰 없으면 401.
        let r = authed("POST", "/statusline")
            .header(header::CONTENT_TYPE, "application/json")
            .body(Body::from("nope"))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::BAD_REQUEST);
        let r = req("POST", "/statusline")
            .header(header::CONTENT_TYPE, "application/json")
            .body(json_body(
                json!({ "session_id": "x", "used_percentage": 1 }),
            ))
            .unwrap();
        assert_eq!(send(&st, r).await.0, StatusCode::UNAUTHORIZED);
    }

    async fn usage_limits(st: &AppState, query: &str) -> serde_json::Value {
        let (s, _, body) = send(
            st,
            authed("GET", &format!("/api/usage-limits{query}"))
                .body(Body::empty())
                .unwrap(),
        )
        .await;
        assert_eq!(s, StatusCode::OK);
        serde_json::from_str(&body).unwrap()
    }

    /// 한도는 owned 세션 statusLine에서만 받고, 마지막 값 하나만 둔다. 지난 칸은 읽을 때 뺀다.
    #[tokio::test]
    async fn statusline_rate_limits_reach_usage_limits_for_owned_sessions_only() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        assert_eq!(
            usage_limits(&st, "").await,
            json!({ "claude": null, "codex": null })
        );

        let later = jiff::Timestamp::now().as_second() + 3600;
        // 바깥 세션(tag 없음)의 값은 버린다.
        let r = statusline_req(
            None,
            json!({ "session_id": "outside", "rate_limits": {
                "five_hour": { "used_percentage": 9, "resets_at": later } } }),
        );
        assert_eq!(send(&st, r).await.0, StatusCode::NO_CONTENT);
        assert_eq!(usage_limits(&st, "").await["claude"], json!(null));

        let tag = uuid::Uuid::new_v4();
        st.board
            .register_owned(tag, dir.path().to_owned(), None, jiff::Timestamp::now());
        let r = statusline_req(
            Some(&tag.to_string()),
            json!({ "session_id": "claude-1", "used_percentage": 10, "rate_limits": {
                "five_hour": { "used_percentage": 72, "resets_at": later },
                "seven_day": { "used_percentage": 41, "resets_at": 100 },
                "spend_limit": { "used_percentage": 61, "resets_at": later,
                                 "used_usd": 182, "limit_usd": 300, "period": "monthly" } } }),
        );
        assert_eq!(send(&st, r).await.0, StatusCode::NO_CONTENT);
        let v = usage_limits(&st, "").await;
        assert_eq!(v["claude"]["five_hour"]["used_percentage"], 72.0);
        assert_eq!(v["claude"]["five_hour"]["resets_at"], later);
        assert!(v["claude"].get("seven_day").is_none(), "지난 칸은 뺀다");
        assert_eq!(v["claude"]["spend_limit"]["limit_usd"], 300.0);
        assert_eq!(v["claude"]["spend_limit"]["period"], "monthly");

        // 한도 없는 보고는 이전 값을 지우지 않는다(같은 계정, 한도 칸이 잠깐 빠질 수 있다).
        let r = statusline_req(
            Some(&tag.to_string()),
            json!({ "session_id": "claude-1", "used_percentage": 11 }),
        );
        send(&st, r).await;
        assert_eq!(
            usage_limits(&st, "").await["claude"]["five_hour"]["used_percentage"],
            72.0
        );
    }

    static CODEX_READS: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);

    fn fake_codex(_: &AppState) -> Option<Vec<pitwall_core::usage::CodexWindow>> {
        CODEX_READS.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        Some(vec![pitwall_core::usage::CodexWindow {
            used_percent: 18.0,
            window_mins: Some(300),
            resets_at: Some(jiff::Timestamp::now().as_second() + 600),
        }])
    }

    /// Codex는 부를 때 읽고 45초 동안 다시 읽지 않는다. `refresh=1`이면 다시 읽는다.
    #[tokio::test]
    async fn usage_limits_reads_codex_on_request_and_caches() {
        let dir = tempfile::tempdir().unwrap();
        let mut st = state(dir.path());
        st.codex_limits = fake_codex;
        let before = CODEX_READS.load(std::sync::atomic::Ordering::SeqCst);
        let v = usage_limits(&st, "").await;
        assert_eq!(v["codex"]["windows"][0]["used_percent"], 18.0);
        assert_eq!(v["codex"]["windows"][0]["window_mins"], 300);
        usage_limits(&st, "").await;
        let reads = || CODEX_READS.load(std::sync::atomic::Ordering::SeqCst) - before;
        assert_eq!(reads(), 1, "캐시가 있으면 다시 읽지 않는다");
        usage_limits(&st, "?refresh=1").await;
        assert_eq!(reads(), 2);
        st.usage.age_codex_by(Duration::from_secs(46)).await;
        usage_limits(&st, "").await;
        assert_eq!(reads(), 3);
    }

    /// 테스트 빌드의 기본 Codex 읽기는 Codex 홈이 없어 app-server를 띄우지 않는다.
    #[tokio::test]
    async fn usage_limits_default_codex_reader_needs_codex_home() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        assert_eq!(usage_limits(&st, "?refresh=1").await["codex"], json!(null));
    }

    #[tokio::test]
    async fn context_percent_reaches_the_session_json() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path());
        let tag = uuid::Uuid::new_v4();
        st.board
            .register_owned(tag, dir.path().to_owned(), None, jiff::Timestamp::now());
        st.board
            .set_context(&tag.to_string(), Some(tag), Some(91.0));
        let (s, _, body) = send(
            &st,
            authed("GET", "/api/sessions").body(Body::empty()).unwrap(),
        )
        .await;
        assert_eq!(s, StatusCode::OK);
        let v: serde_json::Value = serde_json::from_str(&body).unwrap();
        assert_eq!(v[0]["context_percent"], 91);
    }
}
