//! 사용 한도 (DESIGN.md 4.5 "사용 한도", 4.8, 6.1 `GET /api/usage-limits`).
//!
//! Claude 값은 `POST /statusline`이 넣은 마지막 값(메모리만), Codex 값은 부를 때 `codex app-server`로 읽고 잠깐 둔다.

use std::sync::Mutex;
use std::time::{Duration, Instant};

use axum::Json;
use axum::extract::{Query, State};
use axum::response::{IntoResponse, Response};
use pitwall_core::usage::{ClaudeLimits, CodexWindow, live_codex};
use serde::Deserialize;
use serde_json::json;

use super::AppState;

/// Codex 결과를 다시 읽지 않고 쓰는 시간. `refresh=1`이면 무시한다.
const CODEX_FRESH: Duration = Duration::from_secs(45);

type CodexCache = Option<(Instant, Option<Vec<CodexWindow>>)>;

#[derive(Default)]
pub struct UsageLimits {
    claude: Mutex<Option<ClaudeLimits>>,
    /// 읽는 동안 잠가 둔다: 동시에 불러도 app-server는 하나만 띄운다.
    codex: tokio::sync::Mutex<CodexCache>,
}

impl UsageLimits {
    /// owned 세션 statusLine에서 온 값. 마지막 값 하나만 둔다.
    pub fn set_claude(&self, limits: ClaudeLimits) {
        *self.claude.lock().unwrap_or_else(|e| e.into_inner()) = Some(limits);
    }

    fn claude(&self) -> Option<ClaudeLimits> {
        self.claude
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }

    #[cfg(test)]
    pub(crate) async fn age_codex_by(&self, by: Duration) {
        if let Some((at, _)) = self.codex.lock().await.as_mut() {
            *at -= by;
        }
    }
}

/// 실제 `codex app-server`로 읽는다. Codex 홈이나 CLI가 없으면 띄우지 않는다. 블로킹.
pub fn read_codex(st: &AppState) -> Option<Vec<CodexWindow>> {
    let home = st.codex_home.as_ref()?;
    let cli = st.launcher.codex_cli()?;
    pitwall_core::usage::read_codex(&cli, home)
}

#[derive(Deserialize)]
pub struct UsageQuery {
    refresh: Option<u8>,
}

fn now_secs() -> i64 {
    jiff::Timestamp::now().as_second()
}

pub async fn usage_limits(State(st): State<AppState>, Query(q): Query<UsageQuery>) -> Response {
    let now = now_secs();
    let claude = st.usage.claude().and_then(|l| l.live(now));
    let codex = {
        let mut cache = st.usage.codex.lock().await;
        let fresh = q.refresh != Some(1)
            && cache
                .as_ref()
                .is_some_and(|(at, _)| at.elapsed() < CODEX_FRESH);
        if !fresh {
            let reader = st.clone();
            let read = tokio::task::spawn_blocking(move || (reader.codex_limits)(&reader))
                .await
                .ok()
                .flatten();
            *cache = Some((Instant::now(), read));
        }
        cache
            .as_ref()
            .and_then(|(_, w)| w.as_deref())
            .and_then(|w| live_codex(w, now))
    };
    Json(json!({
        "claude": claude,
        "codex": codex.map(|windows| json!({ "windows": windows })),
    }))
    .into_response()
}
