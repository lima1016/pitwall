//! `GET /api/sessions/{id}/pr` (DESIGN.md M6.5-3). 세션마다 1분 메모리 캐시, `?refresh=1`이면 다시 묻는다.
//! 지운 세션과 지난 결과는 새 결과를 담을 때 버린다.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use axum::Json;
use axum::extract::{Path, Query, State};
use axum::response::{IntoResponse, Response};
use pitwall_core::pr::{self, GhPr, PrChip};
use serde::Deserialize;
use serde_json::json;

use super::AppState;

pub(crate) const TTL: Duration = Duration::from_secs(60);

/// 테스트 빌드 기본값: `gh`를 부르지 않는다.
pub(crate) struct NoGh;

impl GhPr for NoGh {
    fn pr_list(&self, _dir: &std::path::Path, _branch: &str) -> Option<String> {
        None
    }
}

struct Entry {
    at: Instant,
    branch: String,
    chip: Option<PrChip>,
}

#[derive(Default)]
pub struct PrCache {
    entries: Mutex<HashMap<String, Entry>>,
}

impl PrCache {
    pub(crate) fn get(&self, id: &str, branch: &str, now: Instant) -> Option<Option<PrChip>> {
        let map = self.entries.lock().ok()?;
        let e = map.get(id)?;
        (e.branch == branch && now.saturating_duration_since(e.at) < TTL).then(|| e.chip.clone())
    }

    pub(crate) fn put(
        &self,
        id: &str,
        branch: &str,
        chip: Option<PrChip>,
        now: Instant,
        alive: impl Fn(&str) -> bool,
    ) {
        if let Ok(mut map) = self.entries.lock() {
            map.retain(|k, e| now.saturating_duration_since(e.at) < TTL && alive(k));
            map.insert(
                id.to_owned(),
                Entry {
                    at: now,
                    branch: branch.to_owned(),
                    chip,
                },
            );
        }
    }

    #[cfg(test)]
    pub(crate) fn len(&self) -> usize {
        self.entries.lock().map(|m| m.len()).unwrap_or(0)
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
    let Some(session) = st.board.sessions(None).into_iter().find(|s| s.id == id) else {
        return super::api::error(axum::http::StatusCode::NOT_FOUND, "session not found");
    };
    let Some(branch) = session.branch.clone() else {
        return Json(json!({ "pr": null })).into_response();
    };
    let now = Instant::now();
    if q.refresh.is_none()
        && let Some(chip) = st.pr_cache.get(&id, &branch, now)
    {
        return Json(json!({ "pr": chip })).into_response();
    }
    let gh = st.gh_pr.clone();
    let dir: PathBuf = session.workspace.clone();
    let b = branch.clone();
    let chip = tokio::task::spawn_blocking(move || pr::lookup(gh.as_ref(), &dir, &b))
        .await
        .ok()
        .flatten();
    let alive: Vec<String> = st.board.sessions(None).into_iter().map(|s| s.id).collect();
    st.pr_cache.put(&id, &branch, chip.clone(), now, |k| {
        alive.iter().any(|a| a == k)
    });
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
        }
    }

    #[test]
    fn serves_within_ttl_for_same_branch() {
        let c = PrCache::default();
        let t0 = Instant::now();
        c.put("s", "a", Some(chip(1)), t0, |_| true);
        assert_eq!(c.get("s", "a", t0 + TTL / 2), Some(Some(chip(1))));
        assert_eq!(c.get("s", "b", t0), None, "브랜치가 바뀌면 다시 묻는다");
        assert_eq!(c.get("s", "a", t0 + TTL), None);
        c.put("n", "a", None, t0, |_| true);
        assert_eq!(c.get("n", "a", t0), Some(None), "PR 없음도 담는다");
    }

    #[test]
    fn put_drops_expired_and_removed_sessions() {
        let c = PrCache::default();
        let t0 = Instant::now();
        c.put("old", "a", None, t0, |_| true);
        c.put("gone", "a", None, t0 + TTL, |_| true);
        c.put("s", "a", None, t0 + TTL, |k| k != "gone");
        assert_eq!(c.len(), 1);
    }
}
