//! REST 핸들러와 hook 수신.

use std::path::PathBuf;

use axum::Json;
use axum::body::Bytes;
use axum::extract::{Path, Query, State};
use axum::http::{HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use pitwall_core::hooks::{HookKind, HookPayload};
use pitwall_core::launch::{LaunchError, LaunchRequest};
use pitwall_core::permission::Decision;
use pitwall_core::project::AddProjectError;
use pitwall_core::session::registry::{BoardError, RespondError, StopError};
use serde::Deserialize;
use serde_json::json;
use uuid::Uuid;

use super::{AppState, TAG_HEADER};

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

pub async fn list_projects(State(st): State<AppState>) -> Response {
    Json(st.board.projects()).into_response()
}

#[derive(Deserialize)]
pub struct AddProject {
    path: PathBuf,
}

pub async fn add_project(State(st): State<AppState>, Json(body): Json<AddProject>) -> Response {
    let board = st.board.clone();
    match blocking(move || board.add_project(&body.path)).await {
        Some(Ok(project)) => (StatusCode::CREATED, Json(project)).into_response(),
        Some(Err(e)) => board_error(e),
        None => internal(),
    }
}

pub async fn remove_project(State(st): State<AppState>, Path(id): Path<String>) -> Response {
    let board = st.board.clone();
    match blocking(move || board.remove_project(&id)).await {
        Some(Ok(true)) => StatusCode::NO_CONTENT.into_response(),
        Some(Ok(false)) => error(StatusCode::NOT_FOUND, "project not found"),
        Some(Err(e)) => board_error(e),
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
