//! REST 핸들러와 hook 수신.

use std::collections::HashSet;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant, SystemTime};

use axum::Json;
use axum::body::Bytes;
use axum::extract::{Path, Query, State};
use axum::http::{HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use pitwall_core::agent::Agent;
use pitwall_core::diff;
use pitwall_core::discover;
use pitwall_core::files::{self, FilesError};
use pitwall_core::git;
use pitwall_core::hooks::{HookKind, HookPayload};
use pitwall_core::launch::{LaunchError, LaunchRequest};
use pitwall_core::maintenance;
use pitwall_core::memory::{self, MemoryError};
use pitwall_core::paths;
use pitwall_core::permission::Decision;
use pitwall_core::project::{AddProjectError, GroupError};
use pitwall_core::session::registry::{
    BoardError, DismissError, RenameError, RespondError, SessionPatch, StopError,
};
use pitwall_core::ship;
use pitwall_core::worktree_include;
use serde::{Deserialize, Serialize};
use serde_json::json;
use uuid::Uuid;

use super::git_cache::Summary;
use super::{AGENT_HEADER, AppState, PID_HEADER, SOURCE_HEADER, SOURCE_SESSION, TAG_HEADER};
use crate::init::{self, InitError};

pub(super) fn error(status: StatusCode, message: impl ToString) -> Response {
    (status, Json(json!({ "error": message.to_string() }))).into_response()
}

fn board_error(e: BoardError) -> Response {
    let status = match &e {
        BoardError::Add(AddProjectError::NotFound(_)) => StatusCode::BAD_REQUEST,
        BoardError::Add(AddProjectError::Duplicate(_)) => StatusCode::CONFLICT,
        BoardError::Config(_) => StatusCode::INTERNAL_SERVER_ERROR,
        BoardError::Group(GroupError::ProjectNotFound | GroupError::GroupNotFound) => {
            StatusCode::NOT_FOUND
        }
        BoardError::Group(_) => StatusCode::BAD_REQUEST,
    };
    error(status, e)
}

/// 블로킹 작업(git 명령, 파일 쓰기)은 런타임 스레드를 막지 않게 넘긴다.
async fn blocking<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> Option<T> {
    tokio::task::spawn_blocking(f).await.ok()
}

fn internal() -> Response {
    error(StatusCode::INTERNAL_SERVER_ERROR, "internal error")
}

// ---- Claude Code hook 설치 (DESIGN.md 6.1) ----
// 병합·백업 규칙은 `crate::init` 한 곳을 CLI와 같이 쓴다. 요청 본문은 받지 않는다(경로·명령은 서버가 정한다).

/// 대상 설정 파일과 hook 명령에 넣을 실행 파일. 모르면 None(→ [`unknown_paths`] 503).
fn hooks_target(st: &AppState) -> Option<(PathBuf, PathBuf)> {
    Some((st.claude_settings.clone()?, st.hook_exe.clone()?))
}

fn unknown_paths() -> Response {
    error(
        StatusCode::SERVICE_UNAVAILABLE,
        "the Claude Code settings path or the pitwall executable path is unknown",
    )
}

fn init_error(e: InitError) -> Response {
    let status = match &e {
        InitError::Io { .. } => StatusCode::INTERNAL_SERVER_ERROR,
        InitError::BadJson { .. } | InitError::BadShape(_) => StatusCode::UNPROCESSABLE_ENTITY,
    };
    error(status, e)
}

/// `/api/hooks/*?agent=codex` (DESIGN.md 6.1). 없거나 다른 값이면 Claude Code.
#[derive(Deserialize, Default)]
pub struct HooksQuery {
    agent: Option<String>,
}

impl HooksQuery {
    fn agent(&self) -> Agent {
        match self.agent.as_deref() {
            Some("codex") => Agent::Codex,
            _ => Agent::Claude,
        }
    }
}

/// 에이전트별 hook 파일과 실행 파일. Codex 폴더가 없으면(설치 안 됨) `Err(None)`, 경로를 모르면 `Err(Some(503))`.
fn hooks_target_for(st: &AppState, agent: Agent) -> Result<(PathBuf, PathBuf), Box<Response>> {
    match agent {
        Agent::Claude => hooks_target(st).ok_or_else(|| Box::new(unknown_paths())),
        Agent::Codex => {
            let exe = st
                .hook_exe
                .clone()
                .ok_or_else(|| Box::new(unknown_paths()))?;
            let file = init::codex_hooks_target(st.codex_home.clone())
                .ok_or_else(|| Box::new(error(StatusCode::CONFLICT, "Codex is not installed")))?;
            Ok((file, exe))
        }
    }
}

/// Codex 상태에 붙이는 `needs_trust`: pitwall hook이 있는데 Codex에서 아직 승인하지 않았다.
fn codex_needs_trust(file: &std::path::Path, state: init::HookState) -> bool {
    if state == init::HookState::Missing {
        return false;
    }
    let Ok(root) = init::read_root(file) else {
        return true;
    };
    let config = file
        .parent()
        .and_then(|d| std::fs::read_to_string(d.join("config.toml")).ok());
    init::codex_needs_trust(config.as_deref(), &root, file)
}

/// CLI가 관리하는 인증 정보는 열지 않는다. 표준 출력과 오류도 받지 않는다.
pub(super) fn check_codex(st: &AppState) -> &'static str {
    let Some(home) = &st.codex_home else {
        return "missing";
    };
    #[cfg(windows)]
    if let (Ok(root), Ok(tmp)) = (home.canonicalize(), std::env::temp_dir().canonicalize())
        && root.starts_with(tmp)
    {
        return "temp_home";
    }
    let Ok(_usage) = st.launcher.acquire_codex() else {
        return "updating";
    };
    let Some(cli) = st.launcher.codex_cli() else {
        return "missing";
    };
    let mut cmd = pitwall_core::process::command(&cli.program);
    cmd.args(cli.pre)
        .args(["login", "status"])
        .env("CODEX_HOME", home);
    match pitwall_core::process::status_with_timeout_tree(&mut cmd, Duration::from_secs(4)) {
        Some(s) if s.success() => (),
        Some(s) if s.code() == Some(1) => return "login",
        _ => return "unknown",
    }
    let Ok((file, exe)) = hooks_target_for(st, Agent::Codex) else {
        return "hooks";
    };
    match init::status_for(&file, &exe, Agent::Codex) {
        Ok(state @ init::HookState::Installed) if codex_needs_trust(&file, state) => "trust",
        Ok(init::HookState::Installed) => "ready",
        _ => "hooks",
    }
}

async fn readiness(st: &AppState) -> &'static str {
    let st = st.clone();
    blocking(move || (st.codex_check)(&st))
        .await
        .unwrap_or("unknown")
}

pub async fn codex_readiness(State(st): State<AppState>) -> Response {
    Json(json!({"state": readiness(&st).await})).into_response()
}

pub(super) async fn team_blocker(st: &AppState, agent: Agent) -> Option<Response> {
    if agent != Agent::Codex {
        return None;
    }
    let state = readiness(st).await;
    (state != "ready").then(|| error(StatusCode::CONFLICT, format!("codex_{state}")))
}

fn status_body(
    agent: Agent,
    path: &std::path::Path,
    (state, other_copy): (init::HookState, bool),
) -> serde_json::Value {
    let mut v = json!({ "state": state, "settings_path": path });
    if other_copy {
        v["other_copy"] = json!(true);
    }
    if agent == Agent::Codex {
        v["needs_trust"] = json!(codex_needs_trust(path, state));
    }
    v
}

pub async fn hooks_status(State(st): State<AppState>, Query(q): Query<HooksQuery>) -> Response {
    let agent = q.agent();
    if agent == Agent::Codex && init::codex_hooks_target(st.codex_home.clone()).is_none() {
        return Json(json!({ "state": "unavailable" })).into_response();
    }
    let (settings, exe) = match hooks_target_for(&st, agent) {
        Ok(t) => t,
        Err(r) => return *r,
    };
    match blocking(move || {
        let status = init::status_detail_for(&settings, &exe, agent)?;
        Ok::<_, InitError>(status_body(agent, &settings, status))
    })
    .await
    {
        Some(Ok(body)) => Json(body).into_response(),
        Some(Err(e)) => init_error(e),
        None => internal(),
    }
}

pub async fn hooks_preview(State(st): State<AppState>, Query(q): Query<HooksQuery>) -> Response {
    let agent = q.agent();
    let (settings, exe) = match hooks_target_for(&st, agent) {
        Ok(t) => t,
        Err(r) => return *r,
    };
    match blocking(move || init::preview_for(&settings, &exe, agent)).await {
        Some(Ok(p)) => Json(p).into_response(),
        Some(Err(e)) => init_error(e),
        None => internal(),
    }
}

async fn hooks_apply(st: AppState, agent: Agent, remove: bool) -> Response {
    let (settings, exe) = match hooks_target_for(&st, agent) {
        Ok(t) => t,
        Err(r) => return *r,
    };
    let done = blocking(move || {
        let applied = init::apply_for(&settings, &exe, remove, agent)?;
        let status = init::status_detail_for(&settings, &exe, agent)?;
        let mut body = status_body(agent, &settings, status);
        body["changed"] = json!(applied.changed);
        body["backup_path"] = json!(applied.backup);
        Ok::<_, InitError>(body)
    })
    .await;
    match done {
        Some(Ok(body)) => Json(body).into_response(),
        Some(Err(e)) => init_error(e),
        None => internal(),
    }
}

/// 사용자가 앱 미리 보기에서 [추가]를 눌렀을 때만 부른다.
pub async fn hooks_install(State(st): State<AppState>, Query(q): Query<HooksQuery>) -> Response {
    hooks_apply(st, q.agent(), false).await
}

pub async fn hooks_uninstall(State(st): State<AppState>, Query(q): Query<HooksQuery>) -> Response {
    hooks_apply(st, q.agent(), true).await
}

/// 살아 있는 서버인지 확인 (DESIGN.md 6.1, 7.2). 토큰 검사는 `auth::guard`가 한다.
pub async fn health() -> Response {
    Json(json!({ "pid": std::process::id(), "version": pitwall_core::VERSION })).into_response()
}

/// 서버를 끈다 (DESIGN.md 6.1, 7.2). 응답을 보낸 뒤 종료 신호와 같은 길로 끝난다.
pub async fn shutdown(State(st): State<AppState>) -> Response {
    st.shutdown.notify_one();
    StatusCode::ACCEPTED.into_response()
}

pub async fn list_projects(State(st): State<AppState>) -> Response {
    Json(st.board.projects()).into_response()
}

#[derive(Deserialize)]
pub struct AddProject {
    path: PathBuf,
}

pub async fn add_project(State(st): State<AppState>, Json(body): Json<AddProject>) -> Response {
    let s = st.clone();
    let result = blocking(move || {
        let r = s.board.add_project(&body.path);
        if r.is_ok() {
            s.sync_memory_watch();
        }
        r
    })
    .await;
    match result {
        Some(Ok(project)) => (StatusCode::CREATED, Json(project)).into_response(),
        Some(Err(e)) => board_error(e),
        None => internal(),
    }
}

/// 프로젝트 추가 후보 (DESIGN.md 6.1). 파일 시스템을 훑으므로 블로킹 스레드에서 돌린다.
/// 홈을 못 찾으면 빈 목록이다. 등록된 프로젝트와 지금 보드에 있는 세션의 작업 폴더를 힌트로 넘겨
/// 사용자가 실제로 쓰는 폴더 구조에서도 찾게 한다.
pub async fn discover_projects(State(st): State<AppState>) -> Response {
    let Some(home) = st.home_dir.clone() else {
        return Json(Vec::<discover::Candidate>::new()).into_response();
    };
    let registered: Vec<PathBuf> = st
        .board
        .projects()
        .into_iter()
        .map(|s| s.project.path)
        .collect();
    let workspaces: Vec<PathBuf> = st
        .board
        .sessions(None)
        .into_iter()
        .map(|s| s.workspace)
        .collect();
    match blocking(move || discover::discover(&home, &registered, &workspaces)).await {
        Some(found) => Json(found).into_response(),
        None => internal(),
    }
}

pub async fn remove_project(State(st): State<AppState>, Path(id): Path<String>) -> Response {
    let project_id = id.clone();
    let s = st.clone();
    let result = blocking(move || {
        let owned = s.board.remove_project_with_owned(&id)?;
        if let Some(tags) = &owned {
            s.launcher.end_and_dismiss(tags);
            s.sync_memory_watch();
        }
        Ok::<_, BoardError>(owned.is_some())
    })
    .await;
    match result {
        Some(Ok(true)) => {
            // 프로젝트 해제는 그 팀을 지운다 (DESIGN.md 4.9).
            st.teams.remove_project(&project_id);
            StatusCode::NO_CONTENT.into_response()
        }
        Some(Ok(false)) => error(StatusCode::NOT_FOUND, "project not found"),
        Some(Err(e)) => board_error(e),
        None => internal(),
    }
}

fn project_not_found() -> Response {
    error(StatusCode::NOT_FOUND, "project not found")
}

fn memory_error(e: MemoryError) -> Response {
    match e {
        MemoryError::Conflict { ref current_hash } => (
            StatusCode::CONFLICT,
            Json(json!({ "error": e.to_string(), "current_hash": current_hash })),
        )
            .into_response(),
        MemoryError::Path(_)
        | MemoryError::NotText(_)
        | MemoryError::TooLarge
        | MemoryError::MissingParent => error(StatusCode::BAD_REQUEST, e),
        MemoryError::Io(_) => error(StatusCode::INTERNAL_SERVER_ERROR, e),
    }
}

/// 메모리 파일 목록과 내용 (DESIGN.md 6.1). 내용은 로그에 남기지 않는다.
pub async fn get_memory(State(st): State<AppState>, Path(id): Path<String>) -> Response {
    let Some(project) = st.board.project(&id) else {
        return project_not_found();
    };
    match blocking(move || memory::list(&project.path)).await {
        Some(Ok(listing)) => Json(listing).into_response(),
        Some(Err(e)) => memory_error(e),
        None => internal(),
    }
}

#[derive(Deserialize)]
pub struct PutMemory {
    path: String,
    content: String,
    /// 읽었을 때의 해시. null이면 새 파일 만들기.
    base_hash: Option<String>,
}

/// 메모리 파일 저장. 해시가 다르면 409, 허용 안 된 경로 400, 없는 프로젝트 404.
pub async fn put_memory(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Json(body): Json<PutMemory>,
) -> Response {
    let Some(project) = st.board.project(&id) else {
        return project_not_found();
    };
    let PutMemory {
        path,
        content,
        base_hash,
    } = body;
    let rel = path.clone();
    let result =
        blocking(move || memory::write(&project.path, &rel, &content, base_hash.as_deref())).await;
    match result {
        Some(Ok(hash)) => {
            tracing::info!(project = %id, "memory file saved");
            Json(json!({ "path": path, "hash": hash })).into_response()
        }
        Some(Err(e)) => memory_error(e),
        None => internal(),
    }
}

/// git 패널 요약. git 저장소가 아니거나 git이 실패하면 422 (git 메시지 그대로).
pub async fn get_git(State(st): State<AppState>, Path(id): Path<String>) -> Response {
    let Some(project) = st.board.project(&id) else {
        return project_not_found();
    };
    // 2초 안에 다시 오면 지난 결과(오류 포함)를 주고, 읽는 중이면 함께 기다린다 (#199).
    let repo = project.path.clone();
    let load = || async move {
        blocking(move || match git::summary(&repo) {
            Ok(summary) => Summary::Ok(summary),
            Err(_) if !git::is_repo(&repo) => Summary::NotGit,
            Err(e) => Summary::Failed(e.to_string()),
        })
        .await
        .unwrap_or(Summary::Internal)
    };
    match st
        .git_cache
        .summary(project.path, std::time::Instant::now(), load)
        .await
    {
        Summary::Ok(summary) => Json(summary).into_response(),
        // git 아닌 폴더도 프로젝트가 된다. 앱은 오류 대신 "git 저장소 아님"을 보인다.
        Summary::NotGit => error(StatusCode::UNPROCESSABLE_ENTITY, "not_git"),
        Summary::Failed(e) => error(StatusCode::UNPROCESSABLE_ENTITY, e),
        Summary::Internal => internal(),
    }
}

// ---- worktree 정리 (DESIGN.md 6.1) ----
// 사용자가 앱 확인 창에서 누를 때만 온다. 경로 검증·막힘 판단은 `git::remove_worktree`가 한다.

#[derive(Deserialize)]
pub struct WorktreeTarget {
    path: PathBuf,
    /// git이 무시하는 파일도 지워도 된다고 사용자가 확인했다 (DESIGN.md 6장 `worktrees/remove`).
    #[serde(default)]
    ignored_ok: bool,
    /// 안의 링크·정션(링크 자체만)을 지워도 된다고 사용자가 확인했다.
    #[serde(default)]
    links_ok: bool,
    /// 커밋 안 된 변경도 지워도 된다고 사용자가 확인했다.
    #[serde(default)]
    force: bool,
    /// 기준에 합치지 않은 브랜치도 지운다고 사용자가 골랐다.
    #[serde(default)]
    delete_branch: bool,
}

fn worktree_error(e: git::WorktreeOpError) -> Response {
    use git::WorktreeOpError as E;
    match e {
        e @ E::Blocked(_) => error(StatusCode::CONFLICT, e),
        // 앱이 코드로 알아보고 자기 말로 보인다(git 출력은 보이지 않는다).
        E::Locked => error(StatusCode::CONFLICT, "locked"),
        E::Ignored(files) => (
            StatusCode::CONFLICT,
            Json(json!({ "error": E::Ignored(files.clone()).to_string(), "ignored": files })),
        )
            .into_response(),
        E::Changes(lines) => (
            StatusCode::CONFLICT,
            Json(json!({ "error": E::Changes(lines.clone()).to_string(), "changes": lines })),
        )
            .into_response(),
        E::Links(links) => (
            StatusCode::CONFLICT,
            Json(json!({ "error": E::Links(links.clone()).to_string(), "links": links })),
        )
            .into_response(),
        e @ (E::NotWorktree | E::MainFolder | E::NoBranch | E::NoSuchBranch) => {
            error(StatusCode::BAD_REQUEST, e)
        }
        e @ E::Git(_) => error(StatusCode::UNPROCESSABLE_ENTITY, e),
    }
}

/// worktree를 지우고, 합쳐졌거나 `delete_branch`면 브랜치도 지운다. 그 경로 안에 끝나지 않은 세션이 있으면 409.
pub async fn remove_worktree(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Json(body): Json<WorktreeTarget>,
) -> Response {
    let Some(project) = st.board.project(&id) else {
        return project_not_found();
    };
    let live = live_workspaces(&st)
        .iter()
        .any(|w| paths::is_within(w, &body.path));
    let board = st.board.clone();
    let result = blocking(move || {
        let r = git::remove_worktree(
            &project.path,
            &body.path,
            live,
            git::RemoveOptions {
                ignored_ok: body.ignored_ok,
                links_ok: body.links_ok,
                force: body.force,
                delete_branch: body.delete_branch,
            },
        );
        // 실패했어도 일부 지웠을 수 있다. 보드의 worktree 목록(cwd 매칭)도 그 프로젝트만 다시 읽는다.
        board.refresh_project(&project.id);
        r
    })
    .await;
    st.git_cache.clear();
    match result {
        Some(Ok(removed)) => Json(removed).into_response(),
        Some(Err(e)) => worktree_error(e),
        None => internal(),
    }
}

#[derive(Deserialize)]
pub struct RestoreTarget {
    branch: String,
}

#[derive(Serialize)]
struct Restored {
    path: PathBuf,
    branch: String,
    /// `.worktreeinclude`에서 복사하지 못한 항목 수(0이면 키 없음, DESIGN.md 4.6).
    #[serde(skip_serializing_if = "is_zero")]
    include_skipped: u32,
}

fn is_zero(n: &u32) -> bool {
    *n == 0
}

/// 보관된 브랜치를 worktree로 되살린다 (DESIGN.md 6장 `worktrees/restore`).
pub async fn restore_worktree(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Json(body): Json<RestoreTarget>,
) -> Response {
    let Some(project) = st.board.project(&id) else {
        return project_not_found();
    };
    let board = st.board.clone();
    let branch = body.branch.clone();
    let result = blocking(move || {
        let r = git::restore_worktree(&project.path, &branch).map(|path| {
            let skipped = worktree_include::copy_included(&project.path, &path).skipped;
            (path, skipped)
        });
        // 보드의 worktree 목록(cwd 매칭)도 그 프로젝트만 다시 읽는다.
        board.refresh_project(&project.id);
        r
    })
    .await;
    st.git_cache.clear();
    match result {
        Some(Ok((path, include_skipped))) => (
            StatusCode::CREATED,
            Json(Restored {
                path,
                branch: body.branch,
                include_skipped,
            }),
        )
            .into_response(),
        Some(Err(e)) => worktree_error(e),
        None => internal(),
    }
}

/// 끝나지 않은 세션의 작업 폴더. 정리와 정리 가능 판단이 같은 기준을 쓴다.
fn live_workspaces(st: &AppState) -> Vec<PathBuf> {
    st.board
        .sessions(None)
        .into_iter()
        .filter(|s| !s.status.is_terminal())
        .map(|s| s.workspace)
        .collect()
}

/// 지워도 잃을 게 없는 worktree 경로. 읽기만 한다.
pub async fn cleanable_worktrees(State(st): State<AppState>, Path(id): Path<String>) -> Response {
    let Some(project) = st.board.project(&id) else {
        return project_not_found();
    };
    let live = live_workspaces(&st);
    // 살아 있는 세션이 그대로면 잠깐 지난 결과를 준다. worktree를 바꾸는 요청이 비운다.
    let mut live_keys: Vec<String> = live.iter().map(|w| paths::compare_key(w)).collect();
    live_keys.sort();
    let repo = project.path.clone();
    let load = || async move {
        blocking(move || {
            git::cleanable_worktrees(&repo, |wt| live.iter().any(|w| paths::is_within(w, wt)))
                .map_err(|e| e.to_string())
        })
        .await
        .unwrap_or_else(|| Err(String::new()))
    };
    let found = st
        .git_cache
        .cleanable((project.path, live_keys), std::time::Instant::now(), load)
        .await;
    match found {
        Ok(report) => Json(report).into_response(),
        Err(e) if e.is_empty() => internal(),
        Err(e) => error(StatusCode::UNPROCESSABLE_ENTITY, e),
    }
}

// ---- 읽기 전용 파일 API ----
// 파일 경로와 내용은 로그에 남기지 않는다(오류도 종류만).

fn files_error(e: FilesError) -> Response {
    let status = match &e {
        FilesError::NotFound => StatusCode::NOT_FOUND,
        FilesError::Git(_) => StatusCode::UNPROCESSABLE_ENTITY,
        FilesError::Io(_) => StatusCode::INTERNAL_SERVER_ERROR,
        FilesError::Unsupported => StatusCode::UNSUPPORTED_MEDIA_TYPE,
        FilesError::TooLarge => StatusCode::PAYLOAD_TOO_LARGE,
        FilesError::Path(_)
        | FilesError::GitDir
        | FilesError::NotWorktree
        | FilesError::Escapes
        | FilesError::NotAFile
        | FilesError::Ignored
        | FilesError::BadBase => StatusCode::BAD_REQUEST,
    };
    error(status, e)
}

#[derive(Deserialize)]
pub struct FilesQuery {
    root: PathBuf,
}

#[derive(Deserialize)]
pub struct FileContentQuery {
    root: PathBuf,
    path: String,
}

/// worktree 하나의 파일 목록. root가 그 프로젝트 worktree가 아니면 400, git 실패 422.
pub async fn get_files(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Query(q): Query<FilesQuery>,
) -> Response {
    let Some(project) = st.board.project(&id) else {
        return project_not_found();
    };
    let result = blocking(move || {
        let root = files::find_worktree(&project.path, &q.root)?;
        files::list(&root)
    })
    .await;
    match result {
        Some(Ok(listing)) => Json(listing).into_response(),
        Some(Err(e)) => files_error(e),
        None => internal(),
    }
}

/// worktree 안 텍스트 파일 하나. 바이너리·1 MiB 초과는 200 + `skipped`.
pub async fn get_file_content(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Query(q): Query<FileContentQuery>,
) -> Response {
    let Some(project) = st.board.project(&id) else {
        return project_not_found();
    };
    let result = blocking(move || {
        let root = files::find_worktree(&project.path, &q.root)?;
        files::read(&root, &q.path)
    })
    .await;
    match result {
        Some(Ok(file)) => Json(file).into_response(),
        Some(Err(e)) => files_error(e),
        None => internal(),
    }
}

#[derive(Deserialize)]
pub struct DiffQuery {
    root: PathBuf,
    base: Option<String>,
}

#[derive(Deserialize)]
pub struct FileDiffQuery {
    root: PathBuf,
    path: String,
    base: Option<String>,
    /// 이름이 바뀐 파일의 옛 경로(목록의 `old_path`).
    old_path: Option<String>,
}

/// 도는 중인 diff 목록 읽기. 키는 프로젝트 id, 요청한 root, 기준.
pub type Diffs =
    super::git_cache::Latest<(String, PathBuf, Option<String>), Result<diff::DiffList, FilesError>>;

/// 기준 대비 바뀐 파일 (DESIGN.md M6.2). 읽기 전용, 경로 검사는 파일 API와 같다.
pub async fn get_diff(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Query(q): Query<DiffQuery>,
) -> Response {
    let Some(project) = st.board.project(&id) else {
        return project_not_found();
    };
    let key = (id, q.root.clone(), q.base.clone());
    let load = move || {
        let root = files::find_worktree(&project.path, &q.root)?;
        let base = diff::choose_base(&root, q.base.as_deref())?;
        diff::list(&root, &base)
    };
    let result = st.diffs.get(key, load).await;
    match result {
        Some(Ok(list)) => Json(list).into_response(),
        Some(Err(e)) => files_error(e),
        None => internal(),
    }
}

/// 파일 하나의 diff (DESIGN.md M6.2).
pub async fn get_file_diff(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Query(q): Query<FileDiffQuery>,
) -> Response {
    let Some(project) = st.board.project(&id) else {
        return project_not_found();
    };
    let result = blocking(move || {
        let root = files::find_worktree(&project.path, &q.root)?;
        let base = diff::file_base(&root, q.base.as_deref())?;
        diff::file(&root, &base, &q.path, q.old_path.as_deref())
    })
    .await;
    match result {
        Some(Ok(f)) => Json(f).into_response(),
        Some(Err(e)) => files_error(e),
        None => internal(),
    }
}

// ---- 내보내기 (DESIGN.md M6.2-2) ----
// 사용자가 누를 때만 온다. 메시지·본문·git 출력은 로그에 남기지 않는다.

fn ship_error(e: ship::ShipError) -> Response {
    use ship::ShipError as E;
    let status = match &e {
        E::Invalid | E::NotChanged => StatusCode::BAD_REQUEST,
        E::InProgress
        | E::Nothing
        | E::Busy
        | E::Detached
        | E::NoRemote
        | E::Behind
        | E::NoGh
        | E::NotGithub
        | E::Exists
        | E::NotPushed => StatusCode::CONFLICT,
        E::Auth | E::Network | E::Failed(_) | E::Git(_) | E::UnknownResult => {
            StatusCode::UNPROCESSABLE_ENTITY
        }
    };
    let mut body = json!({ "error": e.code() });
    if let Some(d) = e.detail() {
        body["detail"] = json!(d);
    }
    (status, Json(body)).into_response()
}

/// worktree를 찾은 뒤 `f`를 블로킹 스레드에서. 경로 검사는 파일 API와 같다.
async fn in_worktree<T: Serialize + Send + 'static>(
    st: &AppState,
    id: &str,
    root: PathBuf,
    created: bool,
    f: impl FnOnce(&std::path::Path) -> Result<T, ship::ShipError> + Send + 'static,
) -> Response {
    let Some(project) = st.board.project(id) else {
        return project_not_found();
    };
    let result = blocking(move || match files::find_worktree(&project.path, &root) {
        Ok(root) => Ok(f(&root)),
        Err(e) => Err(e),
    })
    .await;
    match result {
        Some(Ok(Ok(v))) if created => (StatusCode::CREATED, Json(v)).into_response(),
        Some(Ok(Ok(v))) => Json(v).into_response(),
        Some(Ok(Err(e))) => ship_error(e),
        Some(Err(e)) => files_error(e),
        None => internal(),
    }
}

/// 내보내기 상태: 브랜치, 올릴 원격, 앞섬·뒤처짐, 진행 중인 merge·rebase와 충돌 파일.
pub async fn get_ship(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Query(q): Query<FilesQuery>,
) -> Response {
    let gitlab = st.accounts.gitlab_accounts();
    in_worktree(&st, &id, q.root, false, move |root| {
        if !git::is_repo(root) {
            return Err(ship::ShipError::Git(git::GitError(
                "not a git repository".into(),
            )));
        }
        let mut s = ship::state(root)?;
        s.gitlab = git::origin_url(root)
            .is_some_and(|u| pitwall_core::gitlab::match_account(&u, &gitlab).is_some());
        Ok(s)
    })
    .await
}

#[derive(Deserialize)]
pub struct CommitBody {
    root: PathBuf,
    paths: Vec<String>,
    message: String,
}

pub async fn post_commit(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Json(b): Json<CommitBody>,
) -> Response {
    let r = in_worktree(&st, &id, b.root, true, move |root| {
        ship::commit(root, &b.paths, &b.message)
    })
    .await;
    st.git_cache.clear();
    r
}

#[derive(Deserialize)]
pub struct PushBody {
    root: PathBuf,
}

pub async fn post_push(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Json(b): Json<PushBody>,
) -> Response {
    let r = in_worktree(&st, &id, b.root, false, ship::push).await;
    st.git_cache.clear();
    r
}

#[derive(Deserialize)]
pub struct PrBody {
    root: PathBuf,
    base: String,
    title: String,
    #[serde(default)]
    body: String,
    #[serde(default)]
    draft: bool,
}

pub async fn post_pr(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Json(b): Json<PrBody>,
) -> Response {
    let gitlab = st.accounts.gitlab_accounts();
    let secrets = st.accounts.secret_store();
    let http = st.gitlab.clone();
    in_worktree(&st, &id, b.root, true, move |root| {
        let req = ship::PrRequest {
            base: &b.base,
            title: &b.title,
            body: &b.body,
            draft: b.draft,
        };
        // 연결된 GitLab이면 서버가 MR을 만든다(7.3). 아니면 `gh`.
        if let Some(remote) = git::origin_url(root)
            && let Some((account, project)) = pitwall_core::gitlab::match_account(&remote, &gitlab)
        {
            let branch = git::current_branch(root).ok_or(ship::ShipError::Detached)?;
            let secret = secrets
                .get(account.id)
                .ok()
                .flatten()
                .ok_or(ship::ShipError::Auth)?;
            return pitwall_core::gitlab::create_mr(
                http.as_ref(),
                account,
                &secret,
                &project,
                &branch,
                &req,
            )
            .map(|url| json!({ "url": url }));
        }
        ship::create_pr(root, &req).map(|url| json!({ "url": url }))
    })
    .await
}

/// worktree 안 그림 파일 하나의 원본 바이트. 다른 종류 415, 10 MiB 초과 413.
pub async fn get_file_raw(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Query(q): Query<FileContentQuery>,
) -> Response {
    let Some(project) = st.board.project(&id) else {
        return project_not_found();
    };
    let result = blocking(move || {
        let root = files::find_worktree(&project.path, &q.root)?;
        files::read_raw(&root, &q.path)
    })
    .await;
    match result {
        Some(Ok(raw)) => (
            [
                (axum::http::header::CONTENT_TYPE, raw.content_type),
                (axum::http::header::X_CONTENT_TYPE_OPTIONS, "nosniff"),
                (axum::http::header::CACHE_CONTROL, "no-store"),
            ],
            raw.bytes,
        )
            .into_response(),
        Some(Err(e)) => files_error(e),
        None => internal(),
    }
}

#[derive(Deserialize)]
pub struct SessionFilter {
    project: Option<String>,
}

pub async fn list_sessions(State(st): State<AppState>, Query(q): Query<SessionFilter>) -> Response {
    Json(st.board.sessions(q.project.as_deref())).into_response()
}

fn launch_error(e: LaunchError) -> Response {
    let status = match &e {
        LaunchError::ProjectNotFound => StatusCode::NOT_FOUND,
        LaunchError::CodexUpdating => StatusCode::CONFLICT,
        LaunchError::Branch(_)
        | LaunchError::MissingWorktree
        | LaunchError::UnknownWorktree(_)
        | LaunchError::InvalidBase(_)
        | LaunchError::UnsafePrompt
        | LaunchError::InvalidResume => StatusCode::BAD_REQUEST,
        LaunchError::Git(_) => StatusCode::UNPROCESSABLE_ENTITY,
        LaunchError::ProgramNotFound(_) | LaunchError::Spawn(_) => {
            StatusCode::INTERNAL_SERVER_ERROR
        }
    };
    error(status, e)
}

#[derive(Serialize)]
struct CreatedSession {
    #[serde(flatten)]
    session: pitwall_core::session::Session,
    launch_ms: serde_json::Value,
    #[serde(skip_serializing_if = "is_zero")]
    include_skipped: u32,
}

/// owned 세션 생성 (DESIGN.md 4.6). 실패하면 세션을 만들지 않는다.
/// 첫 지시는 로그에 남기지 않는다.
pub async fn create_session(
    State(st): State<AppState>,
    Json(body): Json<LaunchRequest>,
) -> Response {
    // 팀은 띄우기 전에 확인한다: 틀리면 worktree를 만들지 않는다 (DESIGN.md 4.9).
    let team = match super::team::team_for_launch(&st, &body) {
        Ok(team) => team,
        Err(e) => return e.into_response(),
    };
    if team.is_some()
        && let Some(r) = team_blocker(&st, body.agent).await
    {
        return r;
    }
    let launcher = st.launcher.clone();
    let t = team.clone();
    let result = blocking(move || launcher.launch_with_team(&body, t.as_ref())).await;
    st.git_cache.clear(); // 새 worktree를 만들었을 수 있다 (#199).
    let launched = match result {
        Some(Ok(launched)) => launched,
        Some(Err(e)) => return launch_error(e),
        None => return internal(),
    };
    let t = &launched.timing;
    let mut launch_ms = serde_json::json!({
        "path": t.path_ms, "git": t.git_ms, "spawn": t.spawn_ms, "total": t.total_ms,
    });
    if let Some(ms) = t.worktree_add_ms {
        launch_ms["worktree"] = ms.into();
    }
    if let Some(ms) = t.include_ms {
        launch_ms["include"] = ms.into();
    }
    let include_skipped = t.include_skipped;
    let session = match &team {
        Some(team) => match super::team::join_launched(&st, team, launched).await {
            Ok(s) => s,
            Err(e) => return super::team::team_error(e),
        },
        None => launched.session,
    };
    tracing::info!(session = %session.id, "owned session started");
    let created = CreatedSession {
        session,
        launch_ms,
        include_skipped,
    };
    (StatusCode::CREATED, Json(created)).into_response()
}

/// 세션 중지. 이미 끝난 세션은 400.
pub async fn stop_session(State(st): State<AppState>, Path(id): Path<String>) -> Response {
    let launcher = st.launcher.clone();
    match blocking(move || launcher.stop(&id)).await {
        Some(Ok(())) => StatusCode::NO_CONTENT.into_response(),
        Some(Err(e @ StopError::NotFound)) => error(StatusCode::NOT_FOUND, e),
        None => internal(),
    }
}

/// 끝난 세션을 보드에서 지운다(owned면 PTY도). 살아 있는 세션 400, 없는 세션 404.
pub async fn dismiss_session(State(st): State<AppState>, Path(id): Path<String>) -> Response {
    match st.launcher.dismiss(&id) {
        Ok(()) => StatusCode::NO_CONTENT.into_response(),
        Err(e @ DismissError::NotFound) => error(StatusCode::NOT_FOUND, e),
        Err(e @ DismissError::NotTerminal) => error(StatusCode::BAD_REQUEST, e),
    }
}

/// 키가 있으면 `Some`(값이 null이면 `Some(None)`), 없으면 `#[serde(default)]`로 `None`.
fn present<'de, D, T>(d: D) -> Result<Option<Option<T>>, D::Error>
where
    D: serde::Deserializer<'de>,
    T: Deserialize<'de>,
{
    Option::<T>::deserialize(d).map(Some)
}

#[derive(Deserialize)]
pub struct UpdateSession {
    /// null이나 빈 문자열이면 자동 이름으로 돌린다. 키가 없으면 그대로.
    #[serde(default, deserialize_with = "present")]
    name: Option<Option<String>>,
    /// 그 세션 프로젝트의 그룹 id. null이면 "그룹 없음". 키가 없으면 그대로.
    #[serde(default, deserialize_with = "present")]
    group: Option<Option<String>>,
}

/// `PATCH /api/sessions/:id` — 세션 이름(탭 이름 바꾸기)과 그룹(세션 그룹). 바뀐 세션을 돌려준다.
pub async fn update_session(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Json(body): Json<UpdateSession>,
) -> Response {
    let patch = SessionPatch {
        name: body.name,
        group: body.group,
    };
    // 팀원 이름은 `team send`가 부르는 이름이다 (DESIGN.md 4.9).
    let member = patch
        .name
        .is_some()
        .then(|| st.board.owned_tag(&id))
        .flatten();
    let mut old = None;
    if let (Some(tag), Some(name)) = (member, &patch.name) {
        match st.teams.check_rename(tag, name.as_deref()) {
            Ok(now) => old = now,
            Err(e) => return super::team::team_error(e),
        }
    }
    match st.board.update_session(&id, patch) {
        Ok(session) => {
            if let (Some(tag), Some(old), Some(new)) = (member, &old, &session.name) {
                st.teams.renamed(tag, old, new);
            }
            Json(session).into_response()
        }
        Err(e @ RenameError::NotFound) => error(StatusCode::NOT_FOUND, e),
        Err(e @ (RenameError::TooLong | RenameError::Invalid | RenameError::UnknownGroup)) => {
            error(StatusCode::BAD_REQUEST, e)
        }
    }
}

#[derive(Deserialize)]
pub struct GroupName {
    name: String,
}

/// `PATCH /api/projects/:id/groups/:group_id` 본문. 둘 다 없으면 400.
#[derive(Deserialize)]
pub struct UpdateGroup {
    name: Option<String>,
    position: Option<usize>,
}

/// `POST /api/projects/:id/groups` — 세션 그룹 만들기.
pub async fn create_group(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Json(body): Json<GroupName>,
) -> Response {
    let s = st.clone();
    match blocking(move || s.board.create_group(&id, &body.name)).await {
        Some(Ok(group)) => (StatusCode::CREATED, Json(group)).into_response(),
        Some(Err(e)) => board_error(e),
        None => internal(),
    }
}

/// `PATCH /api/projects/:id/groups/:group_id` — 그룹 이름 바꾸기·순서 옮기기.
pub async fn update_group(
    State(st): State<AppState>,
    Path((id, group)): Path<(String, String)>,
    Json(body): Json<UpdateGroup>,
) -> Response {
    if body.name.is_none() && body.position.is_none() {
        return error(StatusCode::BAD_REQUEST, "name 또는 position이 필요합니다");
    }
    let s = st.clone();
    match blocking(move || {
        s.board
            .update_group(&id, &group, body.name.as_deref(), body.position)
    })
    .await
    {
        Some(Ok(group)) => Json(group).into_response(),
        Some(Err(e)) => board_error(e),
        None => internal(),
    }
}

/// `DELETE /api/projects/:id/groups/:group_id` — 그룹 풀기. 그 그룹의 세션은 "그룹 없음"이 된다.
pub async fn delete_group(
    State(st): State<AppState>,
    Path((id, group)): Path<(String, String)>,
) -> Response {
    let s = st.clone();
    let result = blocking(move || s.board.delete_group(&id, &group)).await;
    match result {
        Some(Ok(())) => StatusCode::NO_CONTENT.into_response(),
        Some(Err(e)) => board_error(e),
        None => internal(),
    }
}

/// `pitwall hook <event>` 전용. 본문은 Claude Code hook 입력 JSON 그대로.
/// 프롬프트와 도구 입력은 로그에 남기지 않는다.
pub async fn receive_hook(
    State(st): State<AppState>,
    Path(event): Path<String>,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    let Ok(kind) = event.parse::<HookKind>() else {
        return error(StatusCode::NOT_FOUND, "unknown hook event");
    };
    // owned 세션 tag. uuid가 아니면 없는 것으로 본다.
    let tag = headers
        .get(TAG_HEADER)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| Uuid::parse_str(v.trim()).ok());
    // 세션 hook을 켰으면 owned 세션 이벤트는 세션 hook으로만 받는다. 전역 hook에서 온 같은 이벤트는
    // 버린다(두 번 처리하지 않게, PermissionRequest면 결정 없음). DESIGN.md 4.5 "세션 hook".
    let from_session = headers
        .get(SOURCE_HEADER)
        .and_then(|v| v.to_str().ok())
        .is_some_and(|v| v.trim() == SOURCE_SESSION);
    // Codex hook(`--agent codex`). Codex owned 세션에는 세션 hook이 없어 전역 hook으로만 온다 (DESIGN.md 4.8).
    let codex = headers
        .get(AGENT_HEADER)
        .and_then(|v| v.to_str().ok())
        .is_some_and(|v| v.trim() == "codex");
    let tag = match tag {
        None if codex => codex_tag_by_pid(&st, &headers, &body).await,
        tag => tag,
    };
    if codex {
        CODEX_HOOKS.fetch_add(1, COUNT);
        if tag.is_some() {
            TAGGED.fetch_add(1, COUNT);
        }
    }
    if tag.is_some() && !from_session && !codex && st.launcher.uses_session_hooks() {
        return StatusCode::NO_CONTENT.into_response();
    }
    let agent_of = move |p: &HookPayload| {
        if codex || p.turn_id.is_some() {
            Agent::Codex
        } else {
            Agent::Claude
        }
    };
    let large = body_is_large(&body);
    let parse = move || {
        let payload = HookPayload::parse(&body)?;
        tracing::debug!(event = kind.as_str(), session = %payload.session_id, owned = tag.is_some(), agent = agent_of(&payload).as_str(), "hook");
        Ok::<_, serde_json::Error>(payload)
    };
    if kind == HookKind::PermissionRequest {
        // 본문(최대 4 MiB, `Write` 내용 등)이 크면 파싱도 async 워커 밖에서.
        let parsed = if large {
            blocking(parse).await
        } else {
            Some(parse())
        };
        return match parsed {
            // 질문은 허용/거부가 아니다: 기다리지 않고 needs_input만 반영, 답은 터미널에서.
            Some(Ok(payload)) if payload.is_question() => {
                let board = st.board.clone();
                match blocking(move || {
                    let agent = agent_of(&payload);
                    board.handle_hook_agent(kind, &payload, tag, agent, jiff::Timestamp::now())
                })
                .await
                {
                    Some(_) => StatusCode::NO_CONTENT.into_response(),
                    None => internal(),
                }
            }
            Some(Ok(payload)) => {
                let agent = agent_of(&payload);
                wait_for_permission(st, payload, tag, agent).await
            }
            Some(Err(e)) => error(StatusCode::BAD_REQUEST, e),
            None => internal(),
        };
    }
    // 파싱과 처리를 한 blocking 작업으로: `pitwall hook`이 먼저 끊어 이 future가 버려져도
    // 끝까지 처리된다(spawn_blocking은 취소되지 않는다). DESIGN.md 4.2.
    // 본문이 비었거나 깨졌는데 tag가 있다(한글 프롬프트에서 Codex가 빈 본문을 보낸 적이 있다, DESIGN.md 4.8):
    // 그 owned 세션에 이벤트만 반영한다. 권한 요청은 위에서 400(무엇을 허용하는지 모르면 받지 않는다).
    let board = st.board.clone();
    let teams = st.teams.clone();
    match blocking(move || {
        let payload = match parse() {
            Ok(p) => p,
            Err(e) => {
                let Some(tag) = tag else { return Err(e) };
                board.handle_tag_only(kind, tag, jiff::Timestamp::now());
                return Ok(());
            }
        };
        let now = jiff::Timestamp::now();
        let agent = agent_of(&payload);
        // 세션 hook은 그 터미널의 claude만 가진다: 새 대화 id로 시작하면 탭이 따라간다 (DESIGN.md 4.5).
        let id = match tag {
            Some(tag) if from_session && !codex => {
                board.handle_terminal_hook(kind, &payload, tag, now)
            }
            tag => board.handle_hook_agent(kind, &payload, tag, agent, now),
        };
        if codex && id.is_none() {
            IGNORED.fetch_add(1, COUNT);
        }
        if kind == HookKind::SessionStart && tag.is_some() && pitwall_core::launch::timing_log() {
            log_claude_start(&board, id.as_deref(), now);
        }
        // 보드가 반영한 hook만 팀 허브에 넘긴다(답 기다림 갱신, 답 올리기).
        if let (Some(tag), Some(_)) = (tag, id.as_ref()) {
            teams.on_hook(tag, kind, &payload);
        }
        Ok::<(), serde_json::Error>(())
    })
    .await
    {
        Some(Ok(())) => StatusCode::NO_CONTENT.into_response(),
        Some(Err(e)) => error(StatusCode::BAD_REQUEST, e),
        None => internal(),
    }
}

/// owned 세션 등록부터 claude의 첫 `SessionStart` hook까지(claude가 뜨는 시간). 세션 시작 시간 로그가 켜졌을 때만.
/// 숫자만 남긴다. 다시 시작(`/clear` 등)한 hook도 남지만 세션 시작 시각과 크게 떨어져 구분된다.
fn log_claude_start(
    board: &pitwall_core::session::registry::Board,
    id: Option<&str>,
    now: jiff::Timestamp,
) {
    let Some(s) = id.and_then(|id| board.sessions(None).into_iter().find(|s| s.id == id)) else {
        return;
    };
    // 새 버전 적용으로 다시 띄운 세션은 started_at을 물려받는다. 실제로 띄운 때부터 잰다.
    let ms = (now - s.launched_at()).as_millis().max(0);
    tracing::info!(session = %s.id, first_hook_ms = ms, "claude start timing");
}

/// 이보다 큰 hook 본문은 blocking 스레드에서 파싱한다.
fn body_is_large(body: &Bytes) -> bool {
    body.len() > 256 * 1024
}

#[derive(Deserialize)]
pub struct StatusLineReport {
    session_id: String,
    used_percentage: Option<f64>,
}

/// `pitwall statusline` 전용. owned 세션의 컨텍스트 사용률을 넣고, 아직 묶이지 않은 탭이면 대화 id로 묶는다.
/// tag가 없으면(바깥 세션) 아무것도 하지 않는다. 늘 204: 상태 줄을 늦추지 않는다.
pub async fn receive_statusline(
    State(st): State<AppState>,
    headers: HeaderMap,
    Json(body): Json<StatusLineReport>,
) -> Response {
    let tag = headers
        .get(TAG_HEADER)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| Uuid::parse_str(v.trim()).ok());
    if let Some(t) = tag {
        // 첫 hook이 사라졌으면 여기서 묶는다.
        st.board
            .bind_from_statusline(&body.session_id, t, jiff::Timestamp::now());
        st.board
            .set_context(&body.session_id, tag, body.used_percentage);
    }
    StatusCode::NO_CONTENT.into_response()
}

/// `PermissionRequest`: 사용자가 보드에서 답할 때까지 기다린다 (DESIGN.md 4.4).
/// - 결정이 오면 200 + hook 출력 JSON. `pitwall hook`이 그대로 stdout에 쓴다.
/// - 타임아웃, 정리됨, 끝난 세션이면 204 빈 본문 → Claude Code가 터미널에서 묻는다.
///
/// - `/ws` 클라이언트(앱)가 하나도 없으면 기다리지 않고 바로 204. 보드에서 답할 사람이 없다.
///   세션 상태(`needs_permission`, 보드에서 답할 수 없는 요청)는 그대로 반영한다.
///   리더가 답할 수 있는 팀원 요청은 예외: 앱이 없어도 리더에게 알리고 기다린다(4.9).
///
/// - 리더 있는 팀의 리더 아닌 팀원(Claude)이면 리더 큐 맨 앞에 알리고 [`LEADER_WAIT_TIMEOUT`]까지 기다린다
///   (DESIGN.md 4.4, 4.9). 결정 없이 끝나면 아직 넣지 않은 리더 알림을 취소한다.
///
/// 결정은 `answer_permission`(사용자 응답)이나 `team::permission`(리더 응답)에서만 온다. 여기서 결정을 만들지 않는다.
///
/// [`LEADER_WAIT_TIMEOUT`]: pitwall_core::permission::LEADER_WAIT_TIMEOUT
async fn wait_for_permission(
    st: AppState,
    payload: HookPayload,
    tag: Option<Uuid>,
    agent: Agent,
) -> Response {
    // 리더 알림에 쓴다. 도구 입력은 로그에 남기지 않는다.
    let tool = match (tag, agent) {
        (Some(tag), Agent::Claude) => Some((
            tag,
            payload.tool_name.clone().unwrap_or_default(),
            payload.tool_input.clone().unwrap_or_default(),
        )),
        _ => None,
    };
    let board = st.board.clone();
    let may_ask_leader = match tool {
        Some((tag, ..)) if !has_ui(&st) => {
            let teams = st.teams.clone();
            blocking(move || teams.may_ask_leader(tag))
                .await
                .unwrap_or(false)
        }
        _ => false,
    };
    if !has_ui(&st) && !may_ask_leader {
        return match blocking(move || {
            board.handle_hook_agent(
                HookKind::PermissionRequest,
                &payload,
                tag,
                agent,
                jiff::Timestamp::now(),
            )
        })
        .await
        {
            Some(_) => StatusCode::NO_CONTENT.into_response(),
            None => internal(),
        };
    }
    let wait = match blocking(move || {
        board.request_permission_agent(&payload, tag, agent, jiff::Timestamp::now())
    })
    .await
    {
        Some(Some(wait)) => wait,
        Some(None) => return StatusCode::NO_CONTENT.into_response(),
        None => return internal(),
    };
    // 확인과 등록 사이에 마지막 클라이언트가 떠났으면 그쪽 만료를 놓쳤을 수 있다. 다시 본다.
    // wait가 버려지면 요청은 만료된다(결정 없음).
    if !has_ui(&st) && !may_ask_leader {
        drop(wait);
        return StatusCode::NO_CONTENT.into_response();
    }
    let request_id = wait.request_id();
    // 알림을 넣기 전에 잡는다: 그 사이 hook이 끊겨도 넣은 알림을 취소한다(없으면 아무것도 안 한다).
    let mut notice = tool.is_some().then(|| LeaderNotice {
        teams: st.teams.clone(),
        request_id,
        decided: false,
    });
    let teams = st.teams.clone();
    // 보드에 올린 뒤 알리기 전에 사용자가 답했을 수 있다: 허브가 잠금 안에서 `wait`에 결정이 왔는지 본다.
    let (to_leader, wait) = match tool {
        Some((tag, name, input)) => {
            match blocking(move || {
                let to_leader =
                    teams.permission_requested(tag, request_id, &name, &input, || wait.answered());
                (to_leader, wait)
            })
            .await
            {
                Some(r) => r,
                None => return internal(),
            }
        }
        None => (false, wait),
    };
    // 앱이 없으면 리더만 답한다: 리더가 답할 수 없는 요청(입력이 큼)은 기다리지 않는다.
    if !has_ui(&st) {
        let teams = st.teams.clone();
        let leader_can = to_leader
            && blocking(move || teams.leader_can_answer(request_id))
                .await
                .unwrap_or(false);
        if !leader_can {
            drop(wait);
            return StatusCode::NO_CONTENT.into_response();
        }
    }
    let timeout = if to_leader {
        st.leader_permission_timeout
    } else {
        st.permission_timeout
    };
    // hook 연결이 끊기면 이 future가 버려지고, wait의 Drop이 요청을 만료시킨다(리더 알림은 `LeaderNotice`가 취소).
    match wait.wait(timeout).await {
        Some(decision) => {
            // 답한 쪽(`permission_answered`)이 알림을 정리한다.
            if let Some(n) = notice.as_mut() {
                n.decided = true;
            }
            (StatusCode::OK, Json(decision.hook_output())).into_response()
        }
        None => StatusCode::NO_CONTENT.into_response(),
    }
}

/// 리더에게 알린 요청이 결정 없이 끝나면(타임아웃·정리·hook 끊김) 아직 넣지 않은 알림을 취소한다.
struct LeaderNotice {
    teams: Arc<pitwall_core::team::TeamHub>,
    request_id: Uuid,
    decided: bool,
}

impl Drop for LeaderNotice {
    fn drop(&mut self) {
        if !self.decided {
            self.teams.permission_closed(self.request_id);
        }
    }
}

/// 보드에서 답할 수 있는 UI(`/ws` 연결)가 하나라도 있는지.
pub(super) fn has_ui(st: &AppState) -> bool {
    st.ws_clients.load(Ordering::SeqCst) > 0
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum DecisionKind {
    Allow,
    Deny,
}

#[derive(Deserialize)]
pub struct PermissionAnswer {
    request_id: Uuid,
    decision: DecisionKind,
    /// 거부 사유. 허용이면 무시한다.
    message: Option<String>,
}

/// 보드의 [허용] / [거부]. 대기 중인 hook에 결정을 보낸다. 없거나 이미 정리된 요청이면 404.
/// 사유(message)는 로그에 남기지 않는다.
pub async fn answer_permission(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Json(body): Json<PermissionAnswer>,
) -> Response {
    let decision = match body.decision {
        DecisionKind::Allow => Decision::Allow,
        DecisionKind::Deny => Decision::Deny {
            message: body.message,
        },
    };
    let resolution = decision.resolution();
    // 리더 팀 팀원의 요청이면 채널 줄에 쓴다(거절 사유만).
    let reason = match &decision {
        Decision::Deny { message } => message.clone(),
        Decision::Allow => None,
    };
    match st
        .board
        .respond(&id, body.request_id, decision, jiff::Timestamp::now())
    {
        Ok(()) => {
            st.teams.permission_answered(
                body.request_id,
                false,
                resolution == pitwall_core::permission::Resolution::Allow,
                reason.as_deref(),
            );
            tracing::info!(session = %id, request = %body.request_id, ?resolution, "permission answered");
            StatusCode::NO_CONTENT.into_response()
        }
        Err(e @ RespondError::NotFound) => error(StatusCode::NOT_FOUND, e),
    }
}

// ---- M6.9 관리 패널 (DESIGN.md 9장 M6.9) ----
// 타이머 없이 요청이 올 때만 잰다. 디스크 재기·정리는 한 번에 하나만 돈다.

/// `maintenance_busy`를 잡고 있는 동안 살아 있는 표시. 떨어질 때 푼다.
/// blocking 작업 안으로 옮겨서, 요청이 끊겨도 작업이 끝날 때까지 다음 요청을 막는다.
struct BusyGuard(Arc<AtomicBool>);

impl BusyGuard {
    fn take(flag: &Arc<AtomicBool>) -> Option<BusyGuard> {
        flag.compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
            .ok()
            .map(|_| BusyGuard(flag.clone()))
    }
}

impl Drop for BusyGuard {
    fn drop(&mut self) {
        self.0.store(false, Ordering::SeqCst);
    }
}

fn busy() -> Response {
    error(
        StatusCode::CONFLICT,
        "another disk scan or cleanup is running",
    )
}

fn days_ok(days: u32) -> bool {
    maintenance::ALLOWED_DAYS.contains(&days)
}

fn bad_days() -> Response {
    error(
        StatusCode::BAD_REQUEST,
        "days must be 1, 3 or 5 and history_days 1, 3, 5 or 7",
    )
}

/// hook 본문에서 Codex 탭을 찾을 때 보는 두 값.
#[derive(serde::Deserialize)]
struct SessionIdOnly {
    session_id: String,
    #[serde(default)]
    cwd: Option<PathBuf>,
}

/// tag 없는 Codex hook: `X-Pitwall-Pid`의 조상 중 pitwall이 띄운 owned Codex 프로세스의 tag (DESIGN.md 4.8).
/// 프로세스 목록을 읽으므로 async 워커 밖에서. 못 찾으면 None(폴더로 짐작하는 쪽으로 넘어간다).
/// 이미 owned 세션에 묶인 `session_id`면 목록을 읽지 않는다(묶을 때 한 번만, 읽기는 hook마다 몇 ms).
async fn codex_tag_by_pid(st: &AppState, headers: &HeaderMap, body: &Bytes) -> Option<Uuid> {
    let pid: u32 = headers
        .get(PID_HEADER)?
        .to_str()
        .ok()?
        .trim()
        .parse()
        .ok()?;
    // 큰 도구 결과도 같은 탭으로 식별해야 외부 카드가 생기지 않는다.
    let head: SessionIdOnly = if body_is_large(body) {
        let body = body.clone();
        blocking(move || serde_json::from_slice(&body).ok()).await??
    } else {
        serde_json::from_slice(body).ok()?
    };
    if let Some(tag) = st.board.live_owned_tag(&head.session_id) {
        return Some(tag);
    }
    let cwd = head.cwd?;
    let launcher = st.launcher.clone();
    let tag = blocking(move || launcher.tag_of_process(pid)).await??;
    // 그 탭의 폴더 안에서 온 hook만 묶는다.
    st.board
        .sessions(None)
        .iter()
        .any(|s| {
            s.origin.tag() == tag && s.agent == Agent::Codex && paths::is_within(&cwd, &s.workspace)
        })
        .then_some(tag)
}

/// 체크포인트·대화 기록 기간. 없으면 기본 7일.
fn history_days_ok(history_days: Option<u32>) -> Option<u32> {
    let d = history_days.unwrap_or(maintenance::DEFAULT_HISTORY_DAYS);
    maintenance::HISTORY_DAYS.contains(&d).then_some(d)
}

fn disk_roots(st: &AppState) -> maintenance::DiskRoots {
    maintenance::DiskRoots {
        claude_home: st.claude_home.clone(),
        temp: st.temp_dir.clone(),
        codex_home: st.codex_home.clone(),
        // PATH를 훑으므로 정리할 때 blocking 스레드에서 채운다 (재기에는 쓰지 않는다).
        codex_cli: None,
    }
}

/// 기간과 상관없이 남길 세션 id: 보드에서 끝나지 않은 세션. 블로킹(기록의 폴더를 확인한다).
pub(crate) fn protected_sessions(st: &AppState) -> HashSet<String> {
    let mut keep: HashSet<String> = st
        .board
        .sessions(None)
        .into_iter()
        .filter(|s| !s.status.is_terminal())
        .map(|s| s.id)
        .collect();
    // M6.3: [이어서 하기]로 열 수 있는 대화는 지우지 않는다(지우면 `claude --resume`이 깨진다).
    // 폴더가 지워진 기록은 다시 열 수 없으니 보호하지 않는다.
    if let Some(restore) = &st.restore {
        keep.extend(restore.resumable_session_ids(&st.board));
    }
    keep
}

#[derive(Deserialize)]
pub struct DiskQuery {
    days: Option<u32>,
    /// 체크포인트·대화 기록 기간(1/3/5/7, 기본 7).
    history_days: Option<u32>,
    /// `1`이면 캐시를 쓰지 않고 다시 잰다.
    refresh: Option<u8>,
}

/// 재기 결과를 이만큼 서버 메모리에 둔다. 대시보드를 열 때마다 `%TEMP%`를 다시 돌지 않게.
/// 회사 PC에서 한 번 재는 데 40초 동안 코어 하나를 썼다(2026-12-23). 새 값은 [다시 재기]와 정리 뒤에 잰다.
const DISK_CACHE_TTL: Duration = Duration::from_secs(10 * 60);

/// `refresh=1`이어도 결과가 이보다 새것이면 다시 재지 않는다(연달아 누름).
const DISK_REFRESH_MIN: Duration = Duration::from_secs(2);

/// 마지막 재기 결과 하나. 루트·보호 세션이 같을 때만 쓴다. 정리하면 비운다.
/// 기간이 다르면 `by_days`에서 위쪽 값을 다시 채운다(`with_days`).
struct DiskCache {
    at: Instant,
    key: DiskKey,
    items: serde_json::Value,
}

/// 디스크 재기 캐시와 재기 차례. 재기는 한 번에 하나만 돌고, 기다린 요청은 그 결과를 받는다.
#[derive(Default)]
pub(crate) struct DiskCacheState {
    cache: std::sync::Mutex<Option<DiskCache>>,
    scanning: tokio::sync::Mutex<()>,
    /// 실제로 잰 횟수 (테스트용).
    pub(crate) runs: std::sync::atomic::AtomicU64,
}

impl DiskCacheState {
    /// `key`가 같고 `max_age`보다 새 결과.
    fn get(&self, key: &DiskKey, max_age: Duration) -> Option<serde_json::Value> {
        let cache = self.cache.lock().unwrap_or_else(|e| e.into_inner());
        cache
            .as_ref()
            .filter(|c| &c.key == key && c.at.elapsed() < max_age)
            .map(|c| c.items.clone())
    }

    /// `key`가 같고 `since` 뒤에 저장된 결과(기다리는 동안 다른 요청이 잰 것).
    fn newer_than(&self, key: &DiskKey, since: Instant) -> Option<serde_json::Value> {
        let cache = self.cache.lock().unwrap_or_else(|e| e.into_inner());
        cache
            .as_ref()
            .filter(|c| &c.key == key && c.at >= since)
            .map(|c| c.items.clone())
    }

    fn set(&self, entry: Option<(DiskKey, serde_json::Value)>) {
        let mut cache = self.cache.lock().unwrap_or_else(|e| e.into_inner());
        *cache = entry.map(|(key, items)| DiskCache {
            at: Instant::now(),
            key,
            items,
        });
    }

    #[cfg(test)]
    pub(crate) fn age_by(&self, d: Duration) {
        let mut cache = self.cache.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(c) = cache.as_mut() {
            c.at = c.at.checked_sub(d).unwrap_or(c.at);
        }
    }
}

type DiskKey = (Option<PathBuf>, PathBuf, Vec<String>);

fn disk_key(roots: &maintenance::DiskRoots, keep: &HashSet<String>) -> DiskKey {
    let mut ids: Vec<String> = keep.iter().cloned().collect();
    ids.sort();
    (roots.claude_home.clone(), roots.temp.clone(), ids)
}

/// 캐시한 `items`의 `removable_*`·`protected_files`를 요청한 기간 값으로 바꾼다
/// (체크포인트·대화 기록은 `history_days`, 나머지는 `days`).
fn with_days(mut items: serde_json::Value, days: u32, history_days: u32) -> serde_json::Value {
    for item in items.as_array_mut().into_iter().flatten() {
        let history = serde_json::from_value::<maintenance::DiskItemId>(item["id"].clone())
            .is_ok_and(|id| id.is_history());
        let days = if history { history_days } else { days };
        let period = item["by_days"]
            .as_array()
            .and_then(|ps| ps.iter().find(|p| p["days"] == days).cloned());
        if let Some(p) = period {
            for f in ["removable_bytes", "removable_files", "protected_files"] {
                item[f] = p[f].clone();
            }
        }
    }
    items
}

pub async fn disk_scan(State(st): State<AppState>, Query(q): Query<DiskQuery>) -> Response {
    let days = q.days.unwrap_or(1);
    let Some(history_days) = history_days_ok(q.history_days).filter(|_| days_ok(days)) else {
        return bad_days();
    };
    let reply = |items| {
        let items = with_days(items, days, history_days);
        Json(json!({ "days": days, "history_days": history_days, "items": items })).into_response()
    };
    let asked = Instant::now();
    let roots = disk_roots(&st);
    let s = st.clone();
    let Some(keep) = blocking(move || protected_sessions(&s)).await else {
        return internal();
    };
    let key = disk_key(&roots, &keep);
    let fresh_for = if q.refresh == Some(1) {
        DISK_REFRESH_MIN
    } else {
        DISK_CACHE_TTL
    };
    if let Some(items) = st.disk_cache.get(&key, fresh_for) {
        return reply(items);
    }
    // 재기가 돌고 있으면 끝나길 기다렸다가 그 결과를 쓴다.
    let _turn = st.disk_cache.scanning.lock().await;
    if let Some(items) = st.disk_cache.newer_than(&key, asked) {
        return reply(items);
    }
    let Some(guard) = BusyGuard::take(&st.maintenance_busy) else {
        return busy();
    };
    let cache = st.disk_cache.clone();
    let items = blocking(move || {
        let _guard = guard;
        cache.runs.fetch_add(1, Ordering::SeqCst);
        let scanned = maintenance::scan(&roots, days, history_days, &keep, SystemTime::now());
        let items = serde_json::to_value(scanned).ok()?;
        // 정리와 겹치지 않게 잠금(`_guard`)을 쥔 채 저장한다.
        cache.set(Some((key, items.clone())));
        Some(items)
    })
    .await
    .flatten();
    match items {
        Some(items) => reply(items),
        None => internal(),
    }
}

#[derive(Deserialize)]
pub struct DiskClean {
    ids: Vec<maintenance::DiskItemId>,
    days: u32,
    /// 체크포인트·대화 기록 기간(1/3/5/7, 기본 7).
    history_days: Option<u32>,
}

pub async fn disk_clean(State(st): State<AppState>, Json(body): Json<DiskClean>) -> Response {
    let days = body.days;
    let Some(history_days) = history_days_ok(body.history_days).filter(|_| days_ok(days)) else {
        return bad_days();
    };
    let Some(guard) = BusyGuard::take(&st.maintenance_busy) else {
        return busy();
    };
    let usage = if body
        .ids
        .contains(&maintenance::DiskItemId::CodexTranscripts)
    {
        match st.launcher.acquire_codex() {
            Ok(usage) => Some(usage),
            Err(e) => return launch_error(e),
        }
    } else {
        None
    };
    let mut roots = disk_roots(&st);
    let cache = st.disk_cache.clone();
    let report = blocking(move || {
        let _guard = guard;
        if usage.is_some() {
            roots.codex_cli = st.launcher.codex_cli();
        }
        let keep = protected_sessions(&st);
        let now = SystemTime::now();
        let report = maintenance::clean(&roots, &body.ids, days, history_days, &keep, now);
        // 잠금을 쥔 채 비운다: 그 사이 재기가 옛 값을 저장하지 못한다.
        cache.set(None);
        report
    })
    .await;
    match report {
        Some(report) => Json(report).into_response(),
        None => internal(),
    }
}

/// pitwall 자신의 상태. 서버 메모리는 앱이 runner 채널로 잰다(이 API에는 없다).
// 서버 수명 동안의 합계만 유지한다. 사용자 입력과 세션 식별자는 저장하지 않는다.
use std::sync::atomic::{AtomicU64 as Counter, Ordering::Relaxed as COUNT};
static CODEX_HOOKS: Counter = Counter::new(0);
static TAGGED: Counter = Counter::new(0);
static IGNORED: Counter = Counter::new(0);
static INPUTS: Counter = Counter::new(0);
static INPUT_US: Counter = Counter::new(0);
static DROPPED: Counter = Counter::new(0);
static FAILED: Counter = Counter::new(0);

pub(super) fn count_input(us: u64, dropped: bool, failed: bool) {
    INPUTS.fetch_add(1, COUNT);
    INPUT_US.fetch_add(us, COUNT);
    if dropped {
        DROPPED.fetch_add(1, COUNT);
    }
    if failed {
        FAILED.fetch_add(1, COUNT);
    }
}

pub async fn diag_counters() -> Json<serde_json::Value> {
    let (writes, queue_us, write_us, write_errors) = pitwall_core::pty::writer_metrics();
    Json(serde_json::json!({
        "codex": CODEX_HOOKS.load(COUNT), "tagged": TAGGED.load(COUNT),
        "ignored": IGNORED.load(COUNT), "inputs": INPUTS.load(COUNT),
        "enqueue_us": INPUT_US.load(COUNT), "dropped": DROPPED.load(COUNT),
        "failed": FAILED.load(COUNT),"writes":writes,"queue_us":queue_us,"write_us":write_us,"write_errors":write_errors
    }))
}

/// `GET /api/diag/launch-timing`: 세션 시작 시간 로그가 켜져 있는지.
pub async fn get_launch_timing() -> Response {
    Json(json!({ "on": pitwall_core::launch::timing_log() })).into_response()
}

#[derive(Deserialize)]
pub struct LaunchTimingBody {
    on: bool,
}

/// `PUT /api/diag/launch-timing`: 앱 개발자 칸에서 켜고 끈다. 메모리만.
pub async fn put_launch_timing(Json(body): Json<LaunchTimingBody>) -> Response {
    pitwall_core::launch::set_timing_log(body.on);
    tracing::info!(on = body.on, "launch timing log");
    Json(json!({ "on": body.on })).into_response()
}

pub async fn server_status(State(st): State<AppState>) -> Response {
    let sessions = st.board.sessions(None);
    let live = sessions.iter().filter(|s| !s.status.is_terminal()).count();
    let pty = st.launcher.pty_stats();
    Json(json!({
        "pid": std::process::id(),
        "uptime_secs": st.started_at.elapsed().as_secs(),
        "sessions_live": live,
        "sessions_ended": sessions.len() - live,
        "ptys_live": pty.live,
        "ptys_exited": pty.exited,
        "ring_bytes": pty.ring_bytes,
    }))
    .into_response()
}
