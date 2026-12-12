//! 세션 복원 API와 기록 작업 (DESIGN.md 5장 `sessions.json`, M6.3).

use std::sync::Arc;

use axum::Json;
use axum::extract::{Path, Query, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use pitwall_core::events::BoardEvent;
use pitwall_core::launch::LaunchError;
use pitwall_core::restore::{ForgetError, HistoryError, LoadOutcome, Restore, ResumeError};
use pitwall_core::session::registry::Board;
use serde::Deserialize;
use serde_json::json;
use tokio::sync::broadcast::error::RecvError;

use super::AppState;

fn error(status: StatusCode, message: impl ToString) -> Response {
    (status, Json(json!({ "error": message.to_string() }))).into_response()
}

fn internal() -> Response {
    error(StatusCode::INTERNAL_SERVER_ERROR, "internal error")
}

async fn blocking<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> Option<T> {
    tokio::task::spawn_blocking(f).await.ok()
}

/// 서버가 켜질 때 `sessions.json`을 읽는다. 블로킹. 깨진 파일은 백업하고 경고만 남긴다.
/// `projects`가 있으면 대화 기록 파일이 있는 세션만 이어서 할 수 있다 (CLAUDE.md 예외 2).
/// `codex_sessions`가 있으면 세션 기록에 Codex 대화도 넣는다 (CLAUDE.md 예외 4).
pub fn open(
    path: std::path::PathBuf,
    projects: Option<std::path::PathBuf>,
    codex_sessions: Option<std::path::PathBuf>,
) -> Restore {
    let (restore, outcome) = Restore::open(path);
    let restore = match projects {
        Some(dir) => restore.with_transcripts(dir),
        None => restore,
    };
    let restore = match codex_sessions {
        Some(dir) => restore.with_codex_sessions(dir),
        None => restore,
    };
    match outcome {
        LoadOutcome::Missing | LoadOutcome::Loaded => {}
        LoadOutcome::Unreadable => {
            tracing::warn!("sessions.json cannot be read now; left as is, will read it again later")
        }
        LoadOutcome::Broken {
            backup: Some(backup),
        } => tracing::warn!(
            "sessions.json was unreadable; moved it to {} and started empty",
            backup.display()
        ),
        LoadOutcome::Broken { backup: None } => {
            tracing::warn!("sessions.json is broken and could not be moved; will try again later")
        }
    }
    restore
}

/// 못 읽은 `sessions.json`을 다시 읽고 못 쓴 변경을 다시 쓰는 간격. 할 일이 없으면 파일을 건드리지 않는다.
const FLUSH_INTERVAL: std::time::Duration = std::time::Duration::from_secs(30);

/// 보드 이벤트를 따라 owned 세션을 기록한다. 보드 코드는 건드리지 않는다.
/// 이벤트를 놓치면(버스 지연) 보드 전체를 다시 훑는다. 쓰기·읽기 실패는 [`FLUSH_INTERVAL`]마다 다시 하고,
/// 경고는 실패가 시작될 때 한 번만 남긴다.
pub fn spawn_recorder(board: Arc<Board>, restore: Arc<Restore>) {
    let mut rx = board.subscribe();
    tokio::spawn(async move {
        let mut retry = tokio::time::interval(FLUSH_INTERVAL);
        retry.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
        let mut failing = false;
        loop {
            let result = tokio::select! {
                item = rx.recv() => {
                    let sessions = match item {
                        Ok(BoardEvent::SessionUpserted { session })
                            if session.origin.tag().is_some() =>
                        {
                            vec![*session]
                        }
                        Ok(_) => continue,
                        Err(RecvError::Lagged(_)) => board.sessions(None),
                        Err(RecvError::Closed) => return,
                    };
                    let (b, r) = (board.clone(), restore.clone());
                    blocking(move || {
                        sessions
                            .iter()
                            .map(|s| r.observe(s, &b))
                            .find(Result::is_err)
                            .unwrap_or(Ok(false))
                    })
                    .await
                }
                _ = retry.tick() => {
                    let r = restore.clone();
                    let result = blocking(move || r.flush()).await;
                    if let Some(Ok(_)) = result {
                        if failing {
                            tracing::info!("sessions.json is saved again");
                        }
                        failing = false;
                    }
                    result
                }
            };
            if let Some(Err(e)) = result
                && !std::mem::replace(&mut failing, true)
            {
                tracing::warn!("cannot save sessions.json: {e}; will retry");
            }
        }
    });
}

/// `GET /api/sessions/resumable`. 복원이 꺼져 있으면 빈 목록.
pub async fn list(State(st): State<AppState>) -> Response {
    let Some(restore) = st.restore.clone() else {
        return Json(json!([])).into_response();
    };
    let board = st.board.clone();
    match blocking(move || restore.list(&board)).await {
        Some(list) => Json(list).into_response(),
        None => internal(),
    }
}

/// `POST /api/sessions/resumable/:session_id/resume`.
pub async fn resume(State(st): State<AppState>, Path(session_id): Path<String>) -> Response {
    let Some(restore) = st.restore.clone() else {
        return error(StatusCode::NOT_FOUND, ResumeError::NotFound);
    };
    let launcher = st.launcher.clone();
    match blocking(move || restore.resume(&launcher, &session_id)).await {
        Some(Ok(session)) => {
            tracing::info!(session = %session.id, "owned session resumed");
            (StatusCode::CREATED, Json(session)).into_response()
        }
        Some(Err(e)) => error(resume_status(&e), e),
        None => internal(),
    }
}

/// `POST /api/sessions/:id/adopt`: 끝난 observed 세션을 pitwall 안에서 이어서 연다 (DESIGN.md 6.1).
pub async fn adopt(State(st): State<AppState>, Path(session_id): Path<String>) -> Response {
    let Some(restore) = st.restore.clone() else {
        return error(StatusCode::NOT_FOUND, ResumeError::NotFound);
    };
    let launcher = st.launcher.clone();
    match blocking(move || restore.adopt(&launcher, &session_id)).await {
        Some(Ok(session)) => {
            tracing::info!(session = %session.id, "observed session adopted");
            (StatusCode::CREATED, Json(session)).into_response()
        }
        Some(Err(e)) => error(resume_status(&e), e),
        None => internal(),
    }
}

#[derive(Deserialize)]
pub struct HistoryQuery {
    project_id: Option<String>,
    path: Option<std::path::PathBuf>,
}

/// `GET /api/history`: 세션 기록(DESIGN.md M6.3-2). 복원이 꺼져 있으면 빈 목록.
/// 프롬프트가 들어 있으므로 로그에 남기지 않는다.
pub async fn history(State(st): State<AppState>, Query(q): Query<HistoryQuery>) -> Response {
    let Some(restore) = st.restore.clone() else {
        return Json(json!([])).into_response();
    };
    let board = st.board.clone();
    match blocking(move || restore.history(&board, q.project_id.as_deref(), q.path.as_deref()))
        .await
    {
        Some(Ok(list)) => Json(list).into_response(),
        Some(Err(e @ HistoryError::ProjectNotFound)) => error(StatusCode::NOT_FOUND, e),
        None => internal(),
    }
}

#[derive(Deserialize)]
pub struct HistoryResume {
    cwd: std::path::PathBuf,
}

/// `POST /api/history/:session_id/resume`: 기록의 대화를 그 폴더에서 owned로 이어서 연다.
pub async fn resume_history(
    State(st): State<AppState>,
    Path(session_id): Path<String>,
    Json(body): Json<HistoryResume>,
) -> Response {
    let Some(restore) = st.restore.clone() else {
        return error(StatusCode::NOT_FOUND, ResumeError::NotFound);
    };
    let launcher = st.launcher.clone();
    match blocking(move || restore.resume_history(&launcher, &session_id, &body.cwd)).await {
        Some(Ok(session)) => {
            tracing::info!(session = %session.id, "session resumed from history");
            (StatusCode::CREATED, Json(session)).into_response()
        }
        Some(Err(e)) => error(resume_status(&e), e),
        None => internal(),
    }
}

fn resume_status(e: &ResumeError) -> StatusCode {
    match e {
        ResumeError::InvalidId | ResumeError::UnknownWorktree(_) => StatusCode::BAD_REQUEST,
        ResumeError::NotFound => StatusCode::NOT_FOUND,
        ResumeError::Running => StatusCode::CONFLICT,
        ResumeError::Launch(LaunchError::ProjectNotFound) => StatusCode::NOT_FOUND,
        ResumeError::Launch(_) => StatusCode::INTERNAL_SERVER_ERROR,
    }
}

/// `DELETE /api/sessions/resumable/:session_id`. 파일만 고친다(git·폴더는 그대로).
pub async fn forget(State(st): State<AppState>, Path(session_id): Path<String>) -> Response {
    let Some(restore) = st.restore.clone() else {
        return error(StatusCode::NOT_FOUND, ForgetError::NotFound);
    };
    match blocking(move || restore.forget(&session_id)).await {
        Some(Ok(())) => StatusCode::NO_CONTENT.into_response(),
        Some(Err(e @ ForgetError::InvalidId)) => error(StatusCode::BAD_REQUEST, e),
        Some(Err(e @ ForgetError::NotFound)) => error(StatusCode::NOT_FOUND, e),
        Some(Err(e @ ForgetError::Io(_))) => {
            tracing::warn!("{e}");
            internal()
        }
        None => internal(),
    }
}

#[cfg(test)]
mod tests;
