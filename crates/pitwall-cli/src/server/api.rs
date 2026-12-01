//! REST 핸들러와 hook 수신.

use std::collections::HashSet;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::SystemTime;

use axum::Json;
use axum::body::Bytes;
use axum::extract::{Path, Query, State};
use axum::http::{HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use pitwall_core::discover;
use pitwall_core::files::{self, FilesError};
use pitwall_core::git;
use pitwall_core::hooks::{HookKind, HookPayload};
use pitwall_core::launch::{LaunchError, LaunchRequest};
use pitwall_core::maintenance;
use pitwall_core::memory::{self, MemoryError};
use pitwall_core::paths;
use pitwall_core::permission::Decision;
use pitwall_core::project::AddProjectError;
use pitwall_core::session::registry::{BoardError, DismissError, RespondError, StopError};
use pitwall_core::usage;
use serde::Deserialize;
use serde_json::json;
use uuid::Uuid;

use super::{AppState, TAG_HEADER};
use crate::init::{self, InitError};

fn error(status: StatusCode, message: impl ToString) -> Response {
    (status, Json(json!({ "error": message.to_string() }))).into_response()
}

fn board_error(e: BoardError) -> Response {
    let status = match &e {
        BoardError::Add(AddProjectError::NotFound(_)) => StatusCode::BAD_REQUEST,
        BoardError::Add(AddProjectError::Duplicate(_)) => StatusCode::CONFLICT,
        BoardError::Config(_) => StatusCode::INTERNAL_SERVER_ERROR,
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

// ---- Claude Code hook 설치 (DESIGN.md 4.1 "앱에서 연결하기", 6.1) ----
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

pub async fn hooks_status(State(st): State<AppState>) -> Response {
    let Some((settings, exe)) = hooks_target(&st) else {
        return unknown_paths();
    };
    let path = settings.clone();
    match blocking(move || init::status(&settings, &exe)).await {
        Some(Ok(state)) => Json(json!({ "state": state, "settings_path": path })).into_response(),
        Some(Err(e)) => init_error(e),
        None => internal(),
    }
}

pub async fn hooks_preview(State(st): State<AppState>) -> Response {
    let Some((settings, exe)) = hooks_target(&st) else {
        return unknown_paths();
    };
    match blocking(move || init::preview(&settings, &exe)).await {
        Some(Ok(p)) => Json(p).into_response(),
        Some(Err(e)) => init_error(e),
        None => internal(),
    }
}

async fn hooks_apply(st: AppState, remove: bool) -> Response {
    let Some((settings, exe)) = hooks_target(&st) else {
        return unknown_paths();
    };
    let path = settings.clone();
    let done = blocking(move || {
        let applied = init::apply(&settings, &exe, remove)?;
        Ok::<_, InitError>((applied, init::status(&settings, &exe)?))
    })
    .await;
    match done {
        Some(Ok((applied, state))) => Json(json!({
            "state": state,
            "settings_path": path,
            "changed": applied.changed,
            "backup_path": applied.backup,
        }))
        .into_response(),
        Some(Err(e)) => init_error(e),
        None => internal(),
    }
}

/// 사용자가 앱 미리 보기에서 [추가]를 눌렀을 때만 부른다.
pub async fn hooks_install(State(st): State<AppState>) -> Response {
    hooks_apply(st, false).await
}

pub async fn hooks_uninstall(State(st): State<AppState>) -> Response {
    hooks_apply(st, true).await
}

/// 살아 있는 서버인지 확인 (DESIGN.md 6.1, 7.2). 토큰 검사는 `auth::guard`가 한다.
pub async fn health() -> Response {
    Json(json!({ "pid": std::process::id(), "version": pitwall_core::VERSION })).into_response()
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
    let s = st.clone();
    let result = blocking(move || {
        let r = s.board.remove_project(&id);
        if matches!(r, Ok(true)) {
            s.sync_memory_watch();
        }
        r
    })
    .await;
    match result {
        Some(Ok(true)) => StatusCode::NO_CONTENT.into_response(),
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
            tracing::info!(project = %id, path = %path, "memory file saved");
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
    match blocking(move || git::summary(&project.path)).await {
        Some(Ok(summary)) => Json(summary).into_response(),
        Some(Err(e)) => error(StatusCode::UNPROCESSABLE_ENTITY, e),
        None => internal(),
    }
}

// ---- worktree 합치기·정리 (DESIGN.md M6.1 "worktree 동작", 6.1) ----
// 사용자가 앱 확인 창에서 누를 때만 온다. 경로 검증·막힘 판단은 `git::merge_worktree`·`git::remove_worktree`가 한다.

#[derive(Deserialize)]
pub struct WorktreeTarget {
    path: PathBuf,
}

fn worktree_error(e: git::WorktreeOpError) -> Response {
    use git::WorktreeOpError as E;
    match e {
        E::Conflict(files) => {
            let message = E::Conflict(files.clone()).to_string();
            let body = json!({ "error": message, "conflicts": files });
            (StatusCode::CONFLICT, Json(body)).into_response()
        }
        e @ E::Blocked(_) => error(StatusCode::CONFLICT, e),
        e @ (E::NotWorktree | E::MainFolder | E::NoBranch) => error(StatusCode::BAD_REQUEST, e),
        e @ E::Git(_) => error(StatusCode::UNPROCESSABLE_ENTITY, e),
    }
}

/// worktree 브랜치를 메인 폴더 브랜치에 `--no-ff`로 합친다. 충돌이면 되돌리고 409 `{ error, conflicts }`.
pub async fn merge_worktree(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Json(body): Json<WorktreeTarget>,
) -> Response {
    let Some(project) = st.board.project(&id) else {
        return project_not_found();
    };
    match blocking(move || git::merge_worktree(&project.path, &body.path)).await {
        Some(Ok(merged)) => Json(merged).into_response(),
        Some(Err(e)) => worktree_error(e),
        None => internal(),
    }
}

/// worktree를 지우고, 합쳐진 브랜치면 브랜치도 지운다. 그 경로 안에 끝나지 않은 세션이 있으면 409.
pub async fn remove_worktree(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Json(body): Json<WorktreeTarget>,
) -> Response {
    let Some(project) = st.board.project(&id) else {
        return project_not_found();
    };
    let live = st
        .board
        .sessions(None)
        .iter()
        .any(|s| !s.status.is_terminal() && paths::is_within(&s.workspace, &body.path));
    match blocking(move || git::remove_worktree(&project.path, &body.path, live)).await {
        Some(Ok(removed)) => Json(removed).into_response(),
        Some(Err(e)) => worktree_error(e),
        None => internal(),
    }
}

// ---- 읽기 전용 파일 API (DESIGN.md 6.1 "파일 API 세부") ----
// 파일 경로와 내용은 로그에 남기지 않는다(오류도 종류만).

fn files_error(e: FilesError) -> Response {
    let status = match &e {
        FilesError::NotFound => StatusCode::NOT_FOUND,
        FilesError::Git(_) => StatusCode::UNPROCESSABLE_ENTITY,
        FilesError::Io(_) => StatusCode::INTERNAL_SERVER_ERROR,
        FilesError::Path(_)
        | FilesError::GitDir
        | FilesError::NotWorktree
        | FilesError::Escapes
        | FilesError::NotAFile
        | FilesError::Ignored => StatusCode::BAD_REQUEST,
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

/// 프로젝트(루트 + 모든 worktree)의 토큰 사용량과 비용 (DESIGN.md 3.3).
/// 트랜스크립트가 없거나 못 읽으면 오류가 아니라 빈 결과다. 없는 프로젝트만 404.
pub async fn get_usage(State(st): State<AppState>, Path(id): Path<String>) -> Response {
    let Some(project) = st.board.project(&id) else {
        return project_not_found();
    };
    let home = st.claude_projects_dir.clone();
    let usage = blocking(move || match home {
        Some(home) => usage::project_usage(&home, &project.path),
        None => usage::ProjectUsage::default(),
    })
    .await;
    match usage {
        Some(usage) => Json(usage).into_response(),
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
        LaunchError::Branch(_)
        | LaunchError::MissingWorktree
        | LaunchError::UnknownWorktree(_)
        | LaunchError::UnsafePrompt => StatusCode::BAD_REQUEST,
        LaunchError::Git(_) => StatusCode::UNPROCESSABLE_ENTITY,
        LaunchError::ProgramNotFound(_) | LaunchError::Spawn(_) => {
            StatusCode::INTERNAL_SERVER_ERROR
        }
    };
    error(status, e)
}

/// owned 세션 생성 (DESIGN.md 4.6). 실패하면 세션을 만들지 않는다.
/// 첫 지시는 로그에 남기지 않는다.
pub async fn create_session(
    State(st): State<AppState>,
    Json(body): Json<LaunchRequest>,
) -> Response {
    let launcher = st.launcher.clone();
    match blocking(move || launcher.launch(&body)).await {
        Some(Ok(session)) => {
            tracing::info!(session = %session.id, "owned session started");
            (StatusCode::CREATED, Json(session)).into_response()
        }
        Some(Err(e)) => launch_error(e),
        None => internal(),
    }
}

/// owned 세션 중지. observed는 400.
pub async fn stop_session(State(st): State<AppState>, Path(id): Path<String>) -> Response {
    let launcher = st.launcher.clone();
    match blocking(move || launcher.stop(&id)).await {
        Some(Ok(())) => StatusCode::NO_CONTENT.into_response(),
        Some(Err(e @ StopError::NotFound)) => error(StatusCode::NOT_FOUND, e),
        Some(Err(e @ StopError::NotOwned)) => error(StatusCode::BAD_REQUEST, e),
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
    let payload = match HookPayload::parse(&body) {
        Ok(p) => p,
        Err(e) => return error(StatusCode::BAD_REQUEST, e),
    };
    // owned 세션 tag. uuid가 아니면 없는 것으로 본다.
    let tag = headers
        .get(TAG_HEADER)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| Uuid::parse_str(v.trim()).ok());
    tracing::debug!(event = kind.as_str(), session = %payload.session_id, owned = tag.is_some(), "hook");
    if kind == HookKind::PermissionRequest {
        return wait_for_permission(st, payload, tag).await;
    }
    let board = st.board.clone();
    match blocking(move || board.handle_hook_tagged(kind, &payload, tag, chrono::Utc::now())).await
    {
        Some(_) => StatusCode::NO_CONTENT.into_response(),
        None => internal(),
    }
}

/// `PermissionRequest`: 사용자가 보드에서 답할 때까지 기다린다 (DESIGN.md 4.4).
/// - 결정이 오면 200 + hook 출력 JSON. `pitwall hook`이 그대로 stdout에 쓴다.
/// - 타임아웃, 정리됨, 끝난 세션이면 204 빈 본문 → Claude Code가 터미널에서 묻는다.
///
/// 결정은 `answer_permission`(사용자 응답)에서만 온다. 여기서 결정을 만들지 않는다.
async fn wait_for_permission(st: AppState, payload: HookPayload, tag: Option<Uuid>) -> Response {
    let board = st.board.clone();
    let wait =
        match blocking(move || board.request_permission(&payload, tag, chrono::Utc::now())).await {
            Some(Some(wait)) => wait,
            Some(None) => return StatusCode::NO_CONTENT.into_response(),
            None => return internal(),
        };
    // hook 연결이 끊기면 이 future가 버려지고, wait의 Drop이 요청을 만료시킨다.
    match wait.wait(st.permission_timeout).await {
        Some(decision) => (StatusCode::OK, Json(decision.hook_output())).into_response(),
        None => StatusCode::NO_CONTENT.into_response(),
    }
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
    match st
        .board
        .respond(&id, body.request_id, decision, chrono::Utc::now())
    {
        Ok(()) => {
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
    error(StatusCode::BAD_REQUEST, "days must be 7, 14 or 30")
}

fn disk_roots(st: &AppState) -> maintenance::DiskRoots {
    maintenance::DiskRoots {
        claude_home: st.claude_home.clone(),
        temp: st.temp_dir.clone(),
    }
}

/// 기간과 상관없이 남길 세션 id: 보드에서 끝나지 않은 세션.
fn protected_sessions(st: &AppState) -> HashSet<String> {
    // M6.3: 이어서 하기 목록도 여기에 더한다.
    st.board
        .sessions(None)
        .into_iter()
        .filter(|s| !s.status.is_terminal())
        .map(|s| s.id)
        .collect()
}

#[derive(Deserialize)]
pub struct DiskQuery {
    days: Option<u32>,
}

pub async fn disk_scan(State(st): State<AppState>, Query(q): Query<DiskQuery>) -> Response {
    let days = q.days.unwrap_or(7);
    if !days_ok(days) {
        return bad_days();
    }
    let Some(guard) = BusyGuard::take(&st.maintenance_busy) else {
        return busy();
    };
    let roots = disk_roots(&st);
    let keep = protected_sessions(&st);
    let items = blocking(move || {
        let _guard = guard;
        maintenance::scan(&roots, days, &keep, SystemTime::now())
    })
    .await;
    match items {
        Some(items) => Json(json!({ "days": days, "items": items })).into_response(),
        None => internal(),
    }
}

#[derive(Deserialize)]
pub struct DiskClean {
    ids: Vec<maintenance::DiskItemId>,
    days: u32,
}

pub async fn disk_clean(State(st): State<AppState>, Json(body): Json<DiskClean>) -> Response {
    let days = body.days;
    if !days_ok(days) {
        return bad_days();
    }
    let Some(guard) = BusyGuard::take(&st.maintenance_busy) else {
        return busy();
    };
    let roots = disk_roots(&st);
    let keep = protected_sessions(&st);
    let report = blocking(move || {
        let _guard = guard;
        maintenance::clean(&roots, &body.ids, days, &keep, SystemTime::now())
    })
    .await;
    match report {
        Some(report) => Json(report).into_response(),
        None => internal(),
    }
}

/// 등록된 프로젝트마다 메인이 아닌 worktree (보드 순서). 지우기는 M6.1의 `worktrees/remove`.
pub async fn maintenance_worktrees(State(st): State<AppState>) -> Response {
    let live: Vec<PathBuf> = st
        .board
        .sessions(None)
        .into_iter()
        .filter(|s| !s.status.is_terminal())
        .map(|s| s.workspace)
        .collect();
    let projects: Vec<_> = st.board.projects().into_iter().map(|p| p.project).collect();
    let out = blocking(move || {
        projects
            .into_iter()
            .map(|p| {
                json!({
                    "project_id": p.id,
                    "worktrees": git::worktree_report(&p.path, &live),
                })
            })
            .collect::<Vec<_>>()
    })
    .await;
    match out {
        Some(projects) => Json(json!({ "projects": projects })).into_response(),
        None => internal(),
    }
}

/// pitwall 자신의 상태. 서버 메모리는 앱이 runner 채널로 잰다(이 API에는 없다).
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
