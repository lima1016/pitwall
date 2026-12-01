//! Jira 알림 폴러와 API (DESIGN.md M6.5-J1, 6.1 `/api/jira/*`, 7.3 "주기 확인 예외").
//!
//! - (Jira 계정 ≥1) ∧ (알림 켬) ∧ (`/ws` 클라이언트 ≥1)일 때만 사이트마다 한 번씩 묻는다.
//! - 처음 확인은 기준 시각만 적는다. 그 뒤로는 "지난 확인 이후 + 1분"을 묻고 본 것 기록으로 거른다.
//! - 429면 그 사이트는 두 주기 건너뛴다. 실패는 재시도 루프 없이 다음 주기를 기다린다.

use std::collections::{HashMap, VecDeque};
use std::path::PathBuf;
use std::sync::atomic::Ordering;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;

use axum::Json;
use axum::extract::State;
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use chrono::{DateTime, Utc};
use pitwall_core::accounts::probe::CheckError;
use pitwall_core::accounts::{Account, Secret};
use pitwall_core::events::BoardEvent;
use pitwall_core::jira::seen::{SeenFile, SeenStore};
use pitwall_core::jira::{JiraHttp, Notice, check_once};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tokio::sync::Notify;
use uuid::Uuid;

use super::AppState;

/// 서버 실행 동안 들고 있는 최근 알림 수.
pub const KEEP_NOTICES: usize = 50;
/// 실패가 이만큼 이어지면 상태를 `failing`으로 보인다.
pub const FAILING_AFTER: u32 = 3;
/// 요청 제한(429)이면 건너뛰는 주기 수.
pub const RATE_LIMIT_SKIP: u32 = 2;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct NotifySettings {
    pub enabled: bool,
    pub interval_minutes: u32,
}

impl Default for NotifySettings {
    fn default() -> Self {
        NotifySettings {
            enabled: true,
            interval_minutes: 5,
        }
    }
}

impl NotifySettings {
    fn valid(&self) -> bool {
        matches!(self.interval_minutes, 1 | 5 | 15)
    }
}

#[derive(Debug, Clone, Default)]
struct SiteState {
    failures: u32,
    skip: u32,
    error: Option<&'static str>,
    next_check_at: Option<DateTime<Utc>>,
}

#[derive(Default)]
struct Inner {
    seen: Option<SeenFile>,
    notices: VecDeque<Notice>,
    /// 이번 서버 실행에서 받은 알림 수(일련번호). 안 읽은 수 = `received - read_upto`.
    received: u64,
    /// 앱이 "여기까지 봤다"고 알려 온 번호. 그 뒤에 온 알림은 읽음 요청이 지우지 않는다.
    read_upto: u64,
    sites: HashMap<Uuid, SiteState>,
}

impl Inner {
    fn unread(&self) -> u64 {
        self.received - self.read_upto
    }

    fn sites_json(&self) -> Value {
        Value::Array(
            self.sites
                .iter()
                .map(|(id, s)| {
                    let state = if s.failures >= FAILING_AFTER {
                        "failing"
                    } else if s.skip > 0 {
                        "waiting"
                    } else {
                        "ok"
                    };
                    json!({ "site_id": id, "state": state, "error": s.error, "next_check_at": s.next_check_at })
                })
                .collect(),
        )
    }
}

pub struct JiraNotify {
    seen_store: SeenStore,
    settings_path: PathBuf,
    http: Arc<dyn JiraHttp>,
    settings: Mutex<NotifySettings>,
    inner: Mutex<Inner>,
    wake: Notify,
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// 테스트 빌드 기본값: 외부 요청을 하지 않는다.
struct NoJira;
impl JiraHttp for NoJira {
    fn get(&self, _: &Account, _: &Secret, _: &str) -> Result<Value, CheckError> {
        Err(CheckError::Unreachable)
    }
}

impl JiraNotify {
    pub fn new(seen_store: SeenStore, settings_path: PathBuf, http: Arc<dyn JiraHttp>) -> Self {
        let settings = std::fs::read_to_string(&settings_path)
            .ok()
            .and_then(|t| serde_json::from_str::<NotifySettings>(&t).ok())
            .filter(NotifySettings::valid)
            .unwrap_or_default();
        JiraNotify {
            seen_store,
            settings_path,
            http,
            settings: Mutex::new(settings),
            inner: Mutex::new(Inner::default()),
            wake: Notify::new(),
        }
    }

    pub fn system() -> Self {
        JiraNotify::new(
            SeenStore::new(pitwall_core::jira::seen::seen_path()),
            pitwall_core::paths::pitwall_home().join("jira_notify.json"),
            Arc::new(pitwall_core::jira::UreqJira),
        )
    }

    pub fn for_tests() -> Self {
        let dir = std::env::temp_dir();
        let id = Uuid::new_v4();
        JiraNotify::new(
            SeenStore::new(dir.join(format!("pitwall-test-jira-seen-{id}.json"))),
            dir.join(format!("pitwall-test-jira-notify-{id}.json")),
            Arc::new(NoJira),
        )
    }

    pub fn settings(&self) -> NotifySettings {
        *lock(&self.settings)
    }

    /// 주기 루프. 간격마다(설정이 바뀌면 바로) [`JiraNotify::tick`]을 부른다.
    pub fn spawn(self: Arc<Self>, st: AppState) {
        tokio::spawn(async move {
            loop {
                let wait = Duration::from_secs(u64::from(self.settings().interval_minutes) * 60);
                tokio::select! {
                    _ = tokio::time::sleep(wait) => {}
                    _ = self.wake.notified() => {}
                }
                self.tick(&st).await;
            }
        });
    }

    /// 한 번 확인한다. 실제로 물은 사이트 수를 돌려준다(기준만 적은 사이트는 세지 않는다).
    pub async fn tick(&self, st: &AppState) -> usize {
        let settings = self.settings();
        if !settings.enabled || st.ws_clients.load(Ordering::SeqCst) == 0 {
            return 0;
        }
        let sites = st.accounts.jira_sites().await;
        if sites.is_empty() {
            return 0;
        }
        let Ok(permit) = st.accounts.gate().acquire_owned().await else {
            return 0;
        };
        let now = Utc::now();
        let next = now + chrono::Duration::minutes(i64::from(settings.interval_minutes));
        let previous = lock(&self.inner).seen.clone();
        let mut seen = previous.clone().unwrap_or_else(|| self.seen_store.load());
        let mut states: HashMap<Uuid, SiteState> = lock(&self.inner).sites.clone();
        let http = self.http.clone();
        let store = self.seen_store.clone();
        // 사이트가 여럿이면 알림 앞에 붙일 이름 (이름이 있으면 이름, 없으면 호스트).
        let label = |a: &Account| -> Option<String> {
            (sites.len() > 1).then(|| {
                a.label.clone().unwrap_or_else(|| {
                    a.base_url
                        .split("://")
                        .nth(1)
                        .unwrap_or(&a.base_url)
                        .to_owned()
                })
            })
        };
        let labels: HashMap<Uuid, Option<String>> =
            sites.iter().map(|(a, _)| (a.id, label(a))).collect();
        let joined = tokio::task::spawn_blocking(move || {
            let _permit = permit;
            let mut fresh = Vec::new();
            let mut asked = 0;
            for (account, secret) in &sites {
                let state = states.entry(account.id).or_default();
                state.next_check_at = Some(next);
                if state.skip > 0 {
                    state.skip -= 1;
                    continue;
                }
                let site = seen.sites.entry(account.id).or_default();
                let Some(since) = site.since_minutes(now) else {
                    site.last_checked = Some(now);
                    continue;
                };
                asked += 1;
                match check_once(http.as_ref(), account, secret, since) {
                    Ok(found) => {
                        let mut new = site.filter_new(found.notices);
                        for n in &mut new {
                            n.site = labels.get(&account.id).cloned().flatten();
                        }
                        fresh.extend(new);
                        // 일부(댓글)를 못 읽었으면 기준 시각을 넘기지 않는다: 다음에 다시 묻고 키가 중복을 거른다.
                        if found.complete {
                            site.last_checked = Some(now);
                        }
                        state.failures = 0;
                        state.error = None;
                    }
                    Err(e) => {
                        if e == CheckError::Other(429) {
                            state.skip = RATE_LIMIT_SKIP;
                        }
                        state.failures += 1;
                        state.error = Some(e.code());
                        tracing::info!(error = e.code(), "jira notify check failed");
                    }
                }
            }
            if let Err(e) = store.save(&seen) {
                tracing::warn!("could not save jira_seen.json: {e}");
            }
            (seen, states, fresh, asked)
        })
        .await;
        // 확인 작업이 패닉하면 기록을 비우지 않는다(이전 기록 그대로, 저장도 하지 않았다).
        let Ok((seen, states, fresh, asked)) = joined else {
            lock(&self.inner).seen = previous;
            return 0;
        };
        let (unread, seq, sites) = {
            let mut inner = lock(&self.inner);
            inner.seen = Some(seen);
            inner.sites = states;
            for n in &fresh {
                inner.notices.push_front(n.clone());
            }
            inner.notices.truncate(KEEP_NOTICES);
            inner.received += fresh.len() as u64;
            (inner.unread(), inner.received, inner.sites_json())
        };
        let bus = st.board.events();
        for n in fresh.iter().rev() {
            bus.publish(BoardEvent::JiraNotice {
                notice: Box::new(n.clone()),
            });
        }
        // 새 알림이 없어도 사이트 상태(실패·다음 확인)가 바뀌었을 수 있어 매번 보낸다. 5분에 한 번 정도다.
        bus.publish(BoardEvent::JiraUnread {
            count: unread as usize,
            seq,
            sites,
        });
        asked
    }

    fn overview(&self) -> Value {
        let inner = lock(&self.inner);
        json!({ "notices": inner.notices, "unread": inner.unread(), "seq": inner.received, "sites": inner.sites_json() })
    }

    /// `upto`번까지 읽음. 없으면 전부. 바뀌었으면 (안 읽은 수, 번호, 사이트 상태).
    fn mark_read(&self, upto: Option<u64>) -> Option<(u64, u64, Value)> {
        let mut inner = lock(&self.inner);
        let upto = upto.unwrap_or(inner.received).min(inner.received);
        if upto <= inner.read_upto {
            return None;
        }
        inner.read_upto = upto;
        Some((inner.unread(), inner.received, inner.sites_json()))
    }
}

// ---- 핸들러 ----

pub async fn notices(State(st): State<AppState>) -> Response {
    Json(st.jira.overview()).into_response()
}

#[derive(Debug, Default, Deserialize)]
pub struct ReadBody {
    /// 앱이 본 마지막 알림 번호(`jira.unread`의 `seq`). 그 뒤에 온 알림은 남는다.
    #[serde(default)]
    seq: Option<u64>,
}

pub async fn read(State(st): State<AppState>, body: Option<Json<ReadBody>>) -> Response {
    let seq = body.and_then(|Json(b)| b.seq);
    if let Some((count, seq, sites)) = st.jira.mark_read(seq) {
        st.board.events().publish(BoardEvent::JiraUnread {
            count: count as usize,
            seq,
            sites,
        });
    }
    StatusCode::NO_CONTENT.into_response()
}

pub async fn get_settings(State(st): State<AppState>) -> Response {
    Json(st.jira.settings()).into_response()
}

pub async fn put_settings(
    State(st): State<AppState>,
    Json(body): Json<NotifySettings>,
) -> Response {
    if !body.valid() {
        return (
            StatusCode::BAD_REQUEST,
            Json(json!({ "error": "interval_minutes must be 1, 5 or 15" })),
        )
            .into_response();
    }
    *lock(&st.jira.settings) = body;
    let path = st.jira.settings_path.clone();
    let text = serde_json::to_string(&body).unwrap_or_default();
    let saved = tokio::task::spawn_blocking(move || {
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        std::fs::write(path, text)
    })
    .await;
    if !matches!(saved, Ok(Ok(()))) {
        tracing::warn!("could not save jira_notify.json");
    }
    st.jira.wake.notify_one();
    Json(body).into_response()
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::AtomicUsize;

    use super::*;
    use pitwall_core::accounts::{JiraKind, Provider};

    /// 부를 때마다 정해 둔 결과를 돌려주는 가짜 Jira. 호출 수를 센다.
    struct Script {
        calls: AtomicUsize,
        reply: Mutex<Result<Value, CheckError>>,
    }
    impl JiraHttp for Script {
        fn get(&self, _: &Account, _: &Secret, path: &str) -> Result<Value, CheckError> {
            self.calls.fetch_add(1, Ordering::SeqCst);
            let r = lock(&self.reply).clone()?;
            // 할당 검색에만 이슈를 준다.
            if path.contains("assignee%20CHANGED") {
                Ok(r)
            } else {
                Ok(json!({ "issues": [] }))
            }
        }
    }

    fn assigned(key: &str) -> Value {
        json!({ "issues": [ { "key": key, "fields": { "summary": "s", "reporter": { "name": "lee" }, "created": "2026-12-02T00:00:00.000+0000" },
            "changelog": { "histories": [ { "author": { "name": "kim", "displayName": "Kim" }, "created": "2026-12-02T01:00:00.000+0000", "items": [ { "field": "assignee", "to": "me" } ] } ] } } ] })
    }

    struct Fixture {
        st: AppState,
        script: Arc<Script>,
        _dir: tempfile::TempDir,
    }

    async fn fixture() -> Fixture {
        let dir = tempfile::tempdir().unwrap();
        let board = Arc::new(
            pitwall_core::session::registry::Board::load(dir.path().join("config.toml")).unwrap(),
        );
        let launcher = pitwall_core::launch::Launcher::with_program(board.clone(), "cmd");
        let mut st = AppState::new(board, launcher, "t".into(), 7311);
        let script = Arc::new(Script {
            calls: AtomicUsize::new(0),
            reply: Mutex::new(Ok(json!({ "issues": [] }))),
        });
        st.jira = Arc::new(JiraNotify::new(
            SeenStore::new(dir.path().join("jira_seen.json")),
            dir.path().join("jira_notify.json"),
            script.clone(),
        ));
        let account = Account {
            id: Uuid::new_v4(),
            provider: Provider::Jira,
            kind: Some(JiraKind::Server),
            base_url: "https://jira.corp".into(),
            email: None,
            label: None,
            allow_insecure: false,
            login: Some("me".into()),
            display_name: None,
            verified_at: None,
        };
        st.accounts
            .insert_for_tests(account, Secret::new("t".into()));
        Fixture {
            st,
            script,
            _dir: dir,
        }
    }

    fn connect(f: &Fixture) {
        f.st.ws_clients.fetch_add(1, Ordering::SeqCst);
    }

    #[tokio::test]
    async fn poller_idles_without_clients() {
        let f = fixture().await;
        assert_eq!(f.st.jira.tick(&f.st).await, 0);
        assert_eq!(f.script.calls.load(Ordering::SeqCst), 0);
        connect(&f);
        f.st.jira.tick(&f.st).await; // 기준
        assert_eq!(f.st.jira.tick(&f.st).await, 1);
        assert!(f.script.calls.load(Ordering::SeqCst) > 0);
    }

    #[tokio::test]
    async fn first_tick_only_sets_baseline() {
        let f = fixture().await;
        connect(&f);
        *lock(&f.script.reply) = Ok(assigned("PW-1"));
        assert_eq!(f.st.jira.tick(&f.st).await, 0);
        assert_eq!(f.script.calls.load(Ordering::SeqCst), 0);
        assert_eq!(f.st.jira.overview()["unread"], 0);
    }

    #[tokio::test]
    async fn notice_publishes_events_and_unread_once() {
        let f = fixture().await;
        connect(&f);
        let mut rx = f.st.board.subscribe();
        f.st.jira.tick(&f.st).await;
        *lock(&f.script.reply) = Ok(assigned("PW-1"));
        f.st.jira.tick(&f.st).await;
        f.st.jira.tick(&f.st).await; // 같은 결과: 다시 알리지 않는다
        let mut got = Vec::new();
        while let Ok(e) = rx.try_recv() {
            got.push(serde_json::to_value(e).unwrap()["type"].clone());
        }
        assert_eq!(
            got,
            vec![
                json!("jira.unread"),
                json!("jira.notice"),
                json!("jira.unread"),
                json!("jira.unread")
            ],
            "확인마다 상태를 보내고, 알림은 한 번만"
        );
        let o = f.st.jira.overview();
        assert_eq!(o["unread"], 1);
        assert_eq!(o["notices"][0]["issue_key"], "PW-1");
    }

    #[tokio::test]
    async fn read_resets_unread() {
        let f = fixture().await;
        connect(&f);
        f.st.jira.tick(&f.st).await;
        *lock(&f.script.reply) = Ok(assigned("PW-1"));
        f.st.jira.tick(&f.st).await;
        assert!(f.st.jira.mark_read(None).is_some());
        assert_eq!(f.st.jira.overview()["unread"], 0);
        assert!(f.st.jira.mark_read(None).is_none());
    }

    #[tokio::test]
    async fn rate_limited_site_skips_two_ticks() {
        let f = fixture().await;
        connect(&f);
        f.st.jira.tick(&f.st).await;
        *lock(&f.script.reply) = Err(CheckError::Other(429));
        assert_eq!(f.st.jira.tick(&f.st).await, 1);
        assert_eq!(f.st.jira.tick(&f.st).await, 0);
        assert_eq!(f.st.jira.tick(&f.st).await, 0);
        assert_eq!(f.st.jira.tick(&f.st).await, 1);
    }

    #[tokio::test]
    async fn three_failures_mark_failing() {
        let f = fixture().await;
        connect(&f);
        f.st.jira.tick(&f.st).await;
        *lock(&f.script.reply) = Err(CheckError::Unauthorized);
        for _ in 0..3 {
            f.st.jira.tick(&f.st).await;
        }
        let o = f.st.jira.overview();
        assert_eq!(o["sites"][0]["state"], "failing");
        assert_eq!(o["sites"][0]["error"], "unauthorized");
    }

    #[tokio::test]
    async fn settings_put_validates_interval_and_routes_require_token() {
        use axum::body::Body;
        use axum::http::{Request, header};
        use tower::ServiceExt;
        let f = fixture().await;
        let call = |method: &str, body: Option<Value>, auth: bool| {
            let mut r = Request::builder()
                .method(method)
                .uri("/api/jira/notify-settings")
                .header(header::HOST, "127.0.0.1:7311");
            if auth {
                r = r.header(header::AUTHORIZATION, "Bearer t");
            }
            let b = match body {
                Some(v) => {
                    r = r.header(header::CONTENT_TYPE, "application/json");
                    Body::from(v.to_string())
                }
                None => Body::empty(),
            };
            r.body(b).unwrap()
        };
        let router = super::super::router(f.st.clone());
        let res = router
            .clone()
            .oneshot(call("GET", None, false))
            .await
            .unwrap();
        assert_eq!(res.status(), StatusCode::UNAUTHORIZED);
        let res = router
            .clone()
            .oneshot(call(
                "PUT",
                Some(json!({"enabled": true, "interval_minutes": 3})),
                true,
            ))
            .await
            .unwrap();
        assert_eq!(res.status(), StatusCode::BAD_REQUEST);
        let res = router
            .clone()
            .oneshot(call(
                "PUT",
                Some(json!({"enabled": false, "interval_minutes": 15})),
                true,
            ))
            .await
            .unwrap();
        assert_eq!(res.status(), StatusCode::OK);
        assert_eq!(
            f.st.jira.settings(),
            NotifySettings {
                enabled: false,
                interval_minutes: 15
            }
        );
        connect(&f);
        assert_eq!(f.st.jira.tick(&f.st).await, 0, "끄면 묻지 않는다");
    }

    #[tokio::test]
    async fn read_upto_keeps_notices_that_arrived_after() {
        let f = fixture().await;
        connect(&f);
        f.st.jira.tick(&f.st).await;
        *lock(&f.script.reply) = Ok(assigned("PW-1"));
        f.st.jira.tick(&f.st).await; // seq 1
        *lock(&f.script.reply) = Ok(assigned("PW-2"));
        f.st.jira.tick(&f.st).await; // seq 2
        // 앱은 1번까지만 보고 읽음을 보냈다. 그 사이 온 2번은 남아야 한다.
        assert_eq!(f.st.jira.mark_read(Some(1)).map(|r| r.0), Some(1));
        assert_eq!(f.st.jira.overview()["unread"], 1);
    }

    #[tokio::test]
    async fn incomplete_check_does_not_advance_window() {
        struct Flaky;
        impl JiraHttp for Flaky {
            fn get(&self, _: &Account, _: &Secret, path: &str) -> Result<Value, CheckError> {
                if path.contains("/comment?") {
                    return Err(CheckError::Unreachable);
                }
                if path.contains("comment%20~") {
                    return Ok(
                        json!({ "issues": [ { "key": "PW-2", "fields": { "summary": "s" } } ] }),
                    );
                }
                Ok(json!({ "issues": [] }))
            }
        }
        let mut f = fixture().await;
        let dir = tempfile::tempdir().unwrap();
        let jira = Arc::new(JiraNotify::new(
            SeenStore::new(dir.path().join("s.json")),
            dir.path().join("n.json"),
            Arc::new(Flaky),
        ));
        f.st.jira = jira.clone();
        connect(&f);
        jira.tick(&f.st).await;
        let first = lock(&jira.inner).seen.clone().unwrap();
        let base = first.sites.values().next().unwrap().last_checked;
        jira.tick(&f.st).await;
        let after = lock(&jira.inner).seen.clone().unwrap();
        assert_eq!(after.sites.values().next().unwrap().last_checked, base);
    }
}
