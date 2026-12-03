//! 세션의 PR/MR과 CI (DESIGN.md 9장 M6.5-3 "API", 7.3).
//! 앱이 크게 보기 탭을 열 때·↻·초안 창에서 누를 때만 부른다. 타이머 없음.
//! PR 본문·로그는 로그에 남기지 않는다.

use std::path::{Path as FsPath, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use axum::Json;
use axum::extract::{Path, Query, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use pitwall_core::accounts::Secret;
use pitwall_core::forge::github::{self, GhCli};
use pitwall_core::forge::gitlab::GitLab;
use pitwall_core::forge::{self, BranchState, Checks, ForgeError, Pr, PushError, RunOut};
use serde::Deserialize;
use serde_json::{Value, json};

use super::AppState;

/// 테스트 빌드 기본값: `gh` 없음.
pub struct NoGhCli;

impl GhCli for NoGhCli {
    fn run(
        &self,
        _: &FsPath,
        _: &[&str],
        _: Option<&str>,
        _: Duration,
    ) -> Result<RunOut, ForgeError> {
        Err(ForgeError::NotInstalled)
    }
}

fn err(status: StatusCode, code: &str, message: impl ToString) -> Response {
    (
        status,
        Json(json!({ "error": message.to_string(), "code": code })),
    )
        .into_response()
}

fn forge_err(e: ForgeError) -> Response {
    let status = match e {
        ForgeError::Timeout => StatusCode::GATEWAY_TIMEOUT,
        ForgeError::NotFound => StatusCode::NOT_FOUND,
        _ => StatusCode::BAD_GATEWAY,
    };
    err(status, e.code(), e)
}

/// 세션이 붙은 저장소의 서비스.
enum Target {
    GitHub,
    GitLab {
        base: String,
        token: Secret,
        path: String,
    },
}

impl Target {
    fn name(&self) -> &'static str {
        match self {
            Target::GitHub => "github",
            Target::GitLab { .. } => "gitlab",
        }
    }

    fn find(&self, gh: &dyn GhCli, dir: &FsPath, branch: &str) -> Result<Option<Pr>, ForgeError> {
        match self {
            Target::GitHub => github::find_pr(gh, dir, branch),
            Target::GitLab { base, token, path } => GitLab::new(base, token, path).find_mr(branch),
        }
    }

    fn checks(
        &self,
        gh: &dyn GhCli,
        dir: &FsPath,
        branch: &str,
        pr: &Pr,
    ) -> Result<Checks, ForgeError> {
        match self {
            Target::GitHub => github::checks(gh, dir, pr.number),
            Target::GitLab { base, token, path } => GitLab::new(base, token, path).checks(branch),
        }
    }
}

/// 세션 작업 폴더(id 또는 owned tag).
fn workspace(st: &AppState, id: &str) -> Option<PathBuf> {
    st.board
        .sessions(None)
        .into_iter()
        .find(|s| s.id == id || s.origin.tag().is_some_and(|t| t.to_string() == id))
        .map(|s| s.workspace)
}

/// 작업 폴더의 `origin`에 맞는 연결된 계정. GitLab 계정이 먼저(같은 호스트에 둘 다 있을 일은 드물다).
async fn target(st: &AppState, dir: &FsPath) -> Option<(Target, String)> {
    let d = dir.to_path_buf();
    let remote = tokio::task::spawn_blocking(move || forge::origin(&d))
        .await
        .ok()??;
    if let Some((account, token)) = st.accounts.gitlab_for_host(&remote.host).await {
        let t = Target::GitLab {
            base: account.base_url,
            token,
            path: remote.path,
        };
        return Some((t, remote.host));
    }
    if st.accounts.github_has_host(&remote.host).await {
        return Some((Target::GitHub, remote.host));
    }
    None
}

/// `GET /api/sessions/:id/pr` 응답을 만든다. 블로킹.
fn snapshot(gh: &dyn GhCli, dir: &FsPath, t: &Target, host: &str) -> Result<Value, ForgeError> {
    let state = forge::branch_state(dir);
    let (pr, checks) = match &state {
        Some(s) if s.branch != s.base => {
            let pr = t.find(gh, dir, &s.branch)?;
            let checks = match &pr {
                Some(p) => Some(t.checks(gh, dir, &s.branch, p)?),
                None => None,
            };
            (pr, checks)
        }
        _ => (None, None),
    };
    Ok(body(
        t.name(),
        host,
        state.as_ref(),
        pr.as_ref(),
        checks.as_ref(),
    ))
}

fn body(
    forge: &str,
    host: &str,
    s: Option<&BranchState>,
    pr: Option<&Pr>,
    checks: Option<&Checks>,
) -> Value {
    json!({
        "forge": forge,
        "host": host,
        "branch": s.map(|s| &s.branch),
        "base": s.map(|s| &s.base),
        "ahead": s.map_or(0, |s| s.ahead),
        "pushed": s.is_some_and(|s| s.pushed),
        "commits": s.map(|s| s.commits.clone()).unwrap_or_default(),
        "pr": pr,
        "checks": checks,
    })
}

pub async fn get_pr(State(st): State<AppState>, Path(id): Path<String>) -> Response {
    let Some(dir) = workspace(&st, &id) else {
        return err(StatusCode::NOT_FOUND, "not_found", "session not found");
    };
    let Some((t, host)) = target(&st, &dir).await else {
        return Json(json!({ "forge": null })).into_response();
    };
    let gh = st.forge_gh.clone();
    match tokio::task::spawn_blocking(move || snapshot(gh.as_ref(), &dir, &t, &host)).await {
        Ok(Ok(v)) => Json(v).into_response(),
        Ok(Err(e)) => forge_err(e),
        Err(_) => err(StatusCode::INTERNAL_SERVER_ERROR, "other", "internal error"),
    }
}

#[derive(Deserialize)]
pub struct NewPr {
    base: String,
    title: String,
    #[serde(default)]
    body: String,
    #[serde(default)]
    draft: bool,
}

/// 제목 상한(글자). 본문은 64 KiB.
const MAX_TITLE: usize = 256;
const MAX_PR_BODY: usize = 64 * 1024;

/// `POST /api/sessions/:id/pr`: 필요하면 푸시하고 PR/MR을 만든다. 쓰기는 각각 한 번만.
pub async fn create_pr(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Json(req): Json<NewPr>,
) -> Response {
    let title = req.title.trim().to_owned();
    let base = req.base.trim().to_owned();
    if title.is_empty() || title.chars().count() > MAX_TITLE || title.contains('\n') {
        return err(StatusCode::BAD_REQUEST, "bad_request", "invalid title");
    }
    if base.is_empty()
        || base.starts_with('-')
        || base.chars().any(|c| c.is_whitespace() || c.is_control())
    {
        return err(
            StatusCode::BAD_REQUEST,
            "bad_request",
            "invalid base branch",
        );
    }
    if req.body.len() > MAX_PR_BODY {
        return err(StatusCode::BAD_REQUEST, "bad_request", "body too long");
    }
    let Some(dir) = workspace(&st, &id) else {
        return err(StatusCode::NOT_FOUND, "not_found", "session not found");
    };
    let Some((t, host)) = target(&st, &dir).await else {
        return err(
            StatusCode::BAD_REQUEST,
            "no_forge",
            "no connected GitHub or GitLab for this repository",
        );
    };
    let gh: Arc<dyn GhCli> = st.forge_gh.clone();
    let (body_text, draft) = (req.body, req.draft);
    let done = tokio::task::spawn_blocking(move || -> Result<Value, Box<Response>> {
        let Some(state) = forge::branch_state(&dir) else {
            return Err(Box::new(err(
                StatusCode::CONFLICT,
                "no_branch",
                "not on a branch",
            )));
        };
        if state.branch == state.base || state.ahead == 0 {
            return Err(Box::new(err(
                StatusCode::CONFLICT,
                "no_commits",
                "no commits to propose",
            )));
        }
        if let Some(pr) = t
            .find(gh.as_ref(), &dir, &state.branch)
            .map_err(|e| Box::new(forge_err(e)))?
            && pr.state == forge::PrState::Open
        {
            return Err(Box::new(err(
                StatusCode::CONFLICT,
                "exists",
                "a pull request already exists",
            )));
        }
        if !state.pushed {
            forge::push(&dir, &state.branch).map_err(|e| {
                let status = match e {
                    PushError::Rejected(_) => StatusCode::CONFLICT,
                    PushError::Timeout => StatusCode::GATEWAY_TIMEOUT,
                    _ => StatusCode::BAD_GATEWAY,
                };
                Box::new(err(status, e.code(), e))
            })?;
        }
        match &t {
            Target::GitHub => github::create_pr(
                gh.as_ref(),
                &dir,
                &state.branch,
                &base,
                &title,
                &body_text,
                draft,
            ),
            Target::GitLab {
                base: url,
                token,
                path,
            } => GitLab::new(url, token, path)
                .create_mr(&state.branch, &base, &title, &body_text, draft)
                .map(|_| ()),
        }
        .map_err(|e| Box::new(forge_err(e)))?;
        snapshot(gh.as_ref(), &dir, &t, &host).map_err(|e| Box::new(forge_err(e)))
    })
    .await;
    match done {
        Ok(Ok(v)) => (StatusCode::CREATED, Json(v)).into_response(),
        Ok(Err(resp)) => *resp,
        Err(_) => err(StatusCode::INTERNAL_SERVER_ERROR, "other", "internal error"),
    }
}

#[derive(Deserialize)]
pub struct LogQuery {
    job: String,
}

/// `GET /api/sessions/:id/pr/log?job=<id>` → `{ text }` (끝 80줄).
pub async fn job_log(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Query(q): Query<LogQuery>,
) -> Response {
    let Some(dir) = workspace(&st, &id) else {
        return err(StatusCode::NOT_FOUND, "not_found", "session not found");
    };
    let Some((t, _)) = target(&st, &dir).await else {
        return err(
            StatusCode::BAD_REQUEST,
            "no_forge",
            "no connected GitHub or GitLab for this repository",
        );
    };
    let gh = st.forge_gh.clone();
    let job = q.job;
    let out = tokio::task::spawn_blocking(move || match &t {
        Target::GitHub => github::job_log(gh.as_ref(), &dir, &job),
        Target::GitLab { base, token, path } => GitLab::new(base, token, path).job_log(&job),
    })
    .await;
    match out {
        Ok(Ok(text)) => Json(json!({ "text": text })).into_response(),
        Ok(Err(e)) => forge_err(e),
        Err(_) => err(StatusCode::INTERNAL_SERVER_ERROR, "other", "internal error"),
    }
}
