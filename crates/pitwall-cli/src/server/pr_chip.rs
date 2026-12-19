//! `GET /api/sessions/{id}/pr` (DESIGN.md M6.5-3). 세션마다 1분 메모리 캐시, `?refresh=1`이면 다시 묻는다.
//! 지운 세션과 지난 결과는 새 조회를 시작할 때 버린다.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use axum::Json;
use axum::extract::{Path, Query, State};
use axum::response::{IntoResponse, Response};
use pitwall_core::accounts::probe::CheckError;
use pitwall_core::accounts::{Account, Secret, SecretStore};
use pitwall_core::gitlab::{self, GitlabHttp};
use pitwall_core::pr::{self, GhPr, PrChip};
use serde::Deserialize;
use serde_json::{Value, json};
use tokio::sync::OnceCell;

use super::AppState;

pub(crate) const TTL: Duration = Duration::from_secs(60);

/// 테스트 빌드 기본값: `gh`를 부르지 않는다.
pub(crate) struct NoGh;

impl GhPr for NoGh {
    fn pr_list(&self, _dir: &std::path::Path, _branch: &str) -> Option<String> {
        None
    }
}

/// 테스트 빌드 기본값: GitLab에 접속하지 않는다.
pub(crate) struct NoGitlab;

impl GitlabHttp for NoGitlab {
    fn get(&self, _: &Account, _: &Secret, _: &str, _: Duration) -> Result<Value, CheckError> {
        Err(CheckError::Unreachable)
    }

    fn post(
        &self,
        _: &Account,
        _: &Secret,
        _: &str,
        _: &Value,
    ) -> Result<(u16, Value), CheckError> {
        Err(CheckError::Unreachable)
    }
}

/// `origin`이 연결된 GitLab이면 그 MR, 아니면 `gh`. 블로킹이다.
pub(crate) fn lookup(
    gh: &dyn GhPr,
    gitlab: &dyn GitlabHttp,
    accounts: &[Account],
    secrets: &dyn SecretStore,
    dir: &std::path::Path,
    branch: &str,
) -> Option<PrChip> {
    if let Some(remote) = pitwall_core::git::origin_url(dir)
        && let Some((account, project)) = gitlab::match_account(&remote, accounts)
    {
        let secret = secrets.get(account.id).ok().flatten()?;
        return gitlab::find_mr(gitlab, account, &secret, &project, branch)
            .map_err(|e| tracing::info!(error = e.code(), "gitlab mr lookup failed"))
            .ok()
            .flatten();
    }
    pr::lookup(gh, dir, branch)
}

type Slot = Arc<OnceCell<(Instant, Option<PrChip>)>>;

struct Entry {
    branch: String,
    slot: Slot,
}

impl Entry {
    fn usable(&self, now: Instant) -> bool {
        self.slot
            .get()
            .is_none_or(|(at, _)| now.saturating_duration_since(*at) < TTL)
    }
}

#[derive(Default)]
pub struct PrCache {
    entries: Mutex<HashMap<String, Entry>>,
}

impl PrCache {
    fn slot(
        &self,
        id: &str,
        branch: &str,
        refresh: bool,
        now: Instant,
        alive: impl Fn(&str) -> bool,
    ) -> Slot {
        let Ok(mut map) = self.entries.lock() else {
            return Slot::default();
        };
        if !refresh
            && let Some(e) = map.get(id)
            && e.branch == branch
            && e.usable(now)
        {
            return e.slot.clone();
        }
        // 새로고침이나 브랜치 전환 뒤에 이전 조회가 끝나도 새 결과를 덮지 않는다.
        map.retain(|k, e| e.usable(now) && alive(k));
        let slot = Slot::default();
        map.insert(
            id.to_owned(),
            Entry {
                branch: branch.to_owned(),
                slot: slot.clone(),
            },
        );
        slot
    }
}

#[derive(Deserialize)]
pub struct PrQuery {
    #[serde(default)]
    refresh: Option<String>,
}

pub async fn get_session_pr(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Query(q): Query<PrQuery>,
) -> Response {
    let sessions = st.board.sessions(None);
    let Some(session) = sessions.iter().find(|s| s.id == id) else {
        return super::api::error(axum::http::StatusCode::NOT_FOUND, "session not found");
    };
    let Some(branch) = session.branch.clone() else {
        return Json(json!({ "pr": null })).into_response();
    };
    let slot = st
        .pr_cache
        .slot(&id, &branch, q.refresh.is_some(), Instant::now(), |k| {
            sessions.iter().any(|s| s.id == k)
        });
    let dir = session.workspace.clone();
    drop(sessions);
    let gh = st.gh_pr.clone();
    let http = st.gitlab.clone();
    let accounts = st.accounts.gitlab_accounts();
    let secrets = st.accounts.secret_store();
    let (_, chip) = slot
        .get_or_init(|| async {
            let chip = tokio::task::spawn_blocking(move || {
                lookup(
                    gh.as_ref(),
                    http.as_ref(),
                    &accounts,
                    secrets.as_ref(),
                    &dir,
                    &branch,
                )
            })
            .await
            .ok()
            .flatten();
            (Instant::now(), chip)
        })
        .await;
    Json(json!({ "pr": chip })).into_response()
}

#[cfg(test)]
mod tests {
    use super::*;
    use pitwall_core::pr::PrState;

    fn chip(n: u64) -> PrChip {
        PrChip {
            number: n,
            title: String::new(),
            url: format!("https://github.com/o/r/pull/{n}"),
            state: PrState::Open,
            ci: None,
            failed: 0,
            gitlab: false,
        }
    }

    #[test]
    fn serves_within_ttl_for_same_branch() {
        let c = PrCache::default();
        let t0 = Instant::now();
        let slot = |branch, now| c.slot("s", branch, false, now, |_| true);
        let first = slot("a", t0);
        first.set((t0, Some(chip(1)))).unwrap();
        assert_eq!(slot("a", t0 + TTL / 2).get(), Some(&(t0, Some(chip(1)))));
        let expired = slot("a", t0 + TTL);
        assert!(expired.get().is_none());
        expired.set((t0 + TTL, None)).unwrap();
        assert_eq!(
            slot("a", t0 + TTL).get(),
            Some(&(t0 + TTL, None)),
            "PR 없음도 담는다"
        );
        assert!(
            slot("b", t0 + TTL).get().is_none(),
            "브랜치가 바뀌면 다시 묻는다"
        );
    }

    #[test]
    fn refresh_survives_late_completion() {
        let c = PrCache::default();
        let now = Instant::now();
        let slot = |refresh| c.slot("s", "a", refresh, now, |_| true);
        let old = slot(false);
        slot(true).set((now, Some(chip(2)))).unwrap();
        old.set((now, Some(chip(1)))).unwrap();
        assert_eq!(slot(false).get(), Some(&(now, Some(chip(2)))));
    }

    #[test]
    fn drops_expired_and_removed_sessions() {
        let c = PrCache::default();
        let t0 = Instant::now();
        c.slot("old", "a", false, t0, |_| true)
            .set((t0, None))
            .unwrap();
        c.slot("gone", "a", false, t0, |_| true);
        c.slot("s", "a", false, t0 + TTL, |k| k != "gone");
        assert_eq!(c.entries.lock().unwrap().len(), 1);
    }
}
