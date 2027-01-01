//! Jira 알림 폴러와 API (DESIGN.md M6.5-J1, 6.1 `/api/jira/*`, 7.3 "주기 확인 예외").
//!
//! - (Jira 계정 ≥1) ∧ (알림 켬) ∧ (`/ws` 클라이언트 ≥1)일 때만 사이트마다 한 번씩 묻는다.
//! - 처음 확인은 기준 시각만 적는다. 그 뒤로는 "지난 확인 이후 + 1분"을 묻고 본 것 기록으로 거른다.
//! - 429면 그 사이트는 두 주기 건너뛴다. 실패는 재시도 루프 없이 다음 주기를 기다리고, 이어지면 15분에 한 번만 묻는다.

use std::collections::{HashMap, HashSet, VecDeque};
use std::path::PathBuf;
use std::sync::atomic::Ordering;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;

use axum::Json;
use axum::extract::State;
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use jiff::Timestamp;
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
/// 실패가 [`FAILING_AFTER`]번 이어진 사이트를 묻는 간격(분). 회사 밖이라 닿지 않는 Jira를 1분마다 묻지 않는다.
const FAILING_EVERY_MINUTES: u32 = 15;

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
    next_check_at: Option<Timestamp>,
}

/// 들고 있는 알림 하나와 그 일련번호.
struct Stored {
    seq: u64,
    notice: Notice,
}

#[derive(Default)]
struct Inner {
    seen: Option<SeenFile>,
    /// 마지막으로 `jira_seen.json`에 쓴(또는 읽은) 내용. 바뀌지 않았으면 다시 쓰지 않는다.
    saved_seen: Option<SeenFile>,
    /// 최신이 앞. 숨긴 알림은 빠진다.
    notices: VecDeque<Stored>,
    /// 이번 서버 실행에서 받은 알림 수(일련번호).
    received: u64,
    /// 앱이 "여기까지 봤다"고 알려 온 번호. 그 뒤에 온 알림은 읽음 요청이 지우지 않는다.
    read_upto: u64,
    /// `read_upto`보다 뒤인데 하나씩 읽음(또는 숨기기)한 번호 (M6.5-J2).
    /// 안 읽은 수 = `received - read_upto - read_one.len()`.
    read_one: HashSet<u64>,
    sites: HashMap<Uuid, SiteState>,
}

impl SiteState {
    /// 실패 하나를 적고 건너뛸 주기를 정한다. 오류가 앞과 달라졌으면 `true`(그때만 로그를 남긴다).
    fn fail(&mut self, e: &CheckError, interval_minutes: u32) -> bool {
        self.failures += 1;
        if *e == CheckError::Other(429) {
            self.skip = RATE_LIMIT_SKIP;
        }
        if self.failures >= FAILING_AFTER {
            let slow = (FAILING_EVERY_MINUTES / interval_minutes.max(1)).saturating_sub(1);
            self.skip = self.skip.max(slow);
        }
        self.error.replace(e.code()) != Some(e.code())
    }
}

impl Inner {
    fn unread(&self) -> u64 {
        self.received - self.read_upto - self.read_one.len() as u64
    }

    fn is_read(&self, seq: u64) -> bool {
        seq <= self.read_upto || self.read_one.contains(&seq)
    }

    /// 앱에 보이는 목록: 알림마다 `read`를 붙인다.
    fn notices_json(&self) -> Value {
        Value::Array(
            self.notices
                .iter()
                .map(|s| {
                    let mut v = serde_json::to_value(&s.notice).unwrap_or(Value::Null);
                    if let Some(o) = v.as_object_mut() {
                        o.insert("read".into(), Value::Bool(self.is_read(s.seq)));
                    }
                    v
                })
                .collect(),
        )
    }

    /// 키가 맞는 알림을 읽음으로. 바뀐 게 있으면 `true`.
    fn read_keys(&mut self, keys: &HashSet<&str>) -> bool {
        let seqs: Vec<u64> = self
            .notices
            .iter()
            .filter(|s| keys.contains(s.notice.key.as_str()))
            .map(|s| s.seq)
            .collect();
        let mut changed = false;
        for seq in seqs {
            if !self.is_read(seq) {
                self.read_one.insert(seq);
                changed = true;
            }
        }
        changed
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

/// 저장한 확인 시각이 이보다 오래됐으면 다른 것이 같아도 다시 쓴다. 서버를 다시 켜면 그만큼 더 넓게
/// 묻지만(최대 하루) 중복은 키가 거른다.
const SEEN_SAVE_EVERY: jiff::SignedDuration = jiff::SignedDuration::from_hours(1);

/// `jira_seen.json`을 다시 써야 하는지. 사이트·키가 바뀌었거나, 확인 시각이 저장한 것보다 1시간 넘게
/// 지났을 때만. 5분마다 같은 내용을 쓰지 않게 한다.
fn seen_needs_save(saved: Option<&SeenFile>, now: &SeenFile) -> bool {
    let Some(saved) = saved else {
        return true;
    };
    if saved.sites.len() != now.sites.len() {
        return true;
    }
    now.sites.iter().any(|(id, site)| {
        let Some(old) = saved.sites.get(id) else {
            return true;
        };
        if old.keys != site.keys {
            return true;
        }
        match (old.last_checked, site.last_checked) {
            (_, None) => false,
            (None, Some(_)) => true,
            (Some(a), Some(b)) => b - a >= SEEN_SAVE_EVERY,
        }
    })
}

pub struct JiraNotify {
    seen_store: SeenStore,
    settings_path: PathBuf,
    http: Arc<dyn JiraHttp>,
    settings: Mutex<NotifySettings>,
    inner: Mutex<Inner>,
    /// `jira_seen.json` 쓰기를 한 번에 하나씩. 계정을 지우는 쪽과 확인이 같은 파일을 번갈아 덮지 않게.
    save_lock: Arc<Mutex<()>>,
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
            save_lock: Arc::new(Mutex::new(())),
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
        let sites = st.accounts.jira_accounts();
        if sites.is_empty() {
            return 0;
        }
        let Ok(permit) = st.accounts.gate().acquire_owned().await else {
            return 0;
        };
        let now = Timestamp::now();
        let interval = settings.interval_minutes;
        // 건너뛰는 주기까지 넣은 다음 확인 시각.
        let next = move |skip: u32| {
            now + jiff::SignedDuration::from_mins(i64::from(interval) * (i64::from(skip) + 1))
        };
        let previous = lock(&self.inner).seen.clone();
        let mut seen = previous.clone().unwrap_or_else(|| self.seen_store.load());
        let saved = if previous.is_none() {
            Some(seen.clone())
        } else {
            lock(&self.inner).saved_seen.clone()
        };
        let mut states: HashMap<Uuid, SiteState> = lock(&self.inner).sites.clone();
        let http = self.http.clone();
        let store = self.seen_store.clone();
        let save_lock = self.save_lock.clone();
        let accounts = st.accounts.clone();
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
            sites.iter().map(|a| (a.id, label(a))).collect();
        let joined = tokio::task::spawn_blocking(move || {
            let _permit = permit;
            let mut fresh = Vec::new();
            let mut asked = 0;
            for account in &sites {
                let state = states.entry(account.id).or_default();
                state.next_check_at = Some(next(0));
                if state.skip > 0 {
                    state.skip -= 1;
                    state.next_check_at = Some(next(state.skip));
                    continue;
                }
                let site = seen.sites.entry(account.id).or_default();
                let Some(since) = site.since_minutes(now) else {
                    site.last_checked = Some(now);
                    continue;
                };
                let Some(secret) = accounts.jira_notify_secret_blocking(account.id) else {
                    continue;
                };
                asked += 1;
                match check_once(http.as_ref(), account, &secret, since) {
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
                        if state.error.take().is_some() {
                            tracing::info!(
                                failures = state.failures,
                                "jira notify check recovered"
                            );
                        }
                        state.failures = 0;
                    }
                    Err(e) => {
                        let changed = state.fail(&e, interval);
                        state.next_check_at = Some(next(state.skip));
                        if changed {
                            // 응답이 256 KiB를 넘은 것은 코드가 `other`라 따로 남긴다(내용 없음).
                            let too_large = e == CheckError::TooLarge;
                            tracing::info!(error = e.code(), too_large, "jira notify check failed");
                        }
                    }
                }
            }
            let mut saved = saved;
            {
                let _save = lock(&save_lock);
                // 확인하는 사이 지운 계정(과 전에 남은 주인 없는 기록)은 다시 쓰지 않는다.
                seen.sites.retain(|id, _| accounts.contains(*id));
                if seen_needs_save(saved.as_ref(), &seen) {
                    match store.save(&seen) {
                        Ok(()) => saved = Some(seen.clone()),
                        Err(e) => tracing::warn!("could not save jira_seen.json: {e}"),
                    }
                }
            }
            (seen, saved, states, fresh, asked)
        })
        .await;
        // 확인 작업이 패닉하면 기록을 비우지 않는다(이전 기록 그대로, 저장도 하지 않았다).
        let Ok((mut seen, saved, mut states, mut fresh, asked)) = joined else {
            lock(&self.inner).seen = previous;
            return 0;
        };
        let (unread, seq, sites) = {
            let mut inner = lock(&self.inner);
            // 확인하는 사이 지운 계정 것은 들이지 않는다. 지우기는 목록에서 뺀 뒤 이 잠금을 잡고 지우므로
            // 여기서 아직 있으면 지우기가 뒤에 와서 치운다.
            let live = |id: &Uuid| st.accounts.contains(*id);
            seen.sites.retain(|id, _| live(id));
            states.retain(|id, _| live(id));
            fresh.retain(|n| live(&n.site_id));
            inner.seen = Some(seen);
            inner.saved_seen = saved;
            inner.sites = states;
            for n in &fresh {
                inner.received += 1;
                let seq = inner.received;
                inner.notices.push_front(Stored {
                    seq,
                    notice: n.clone(),
                });
            }
            inner.notices.truncate(KEEP_NOTICES);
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
        json!({ "notices": inner.notices_json(), "unread": inner.unread(), "seq": inner.received, "sites": inner.sites_json() })
    }

    /// 계정을 지웠다: 그 사이트의 본 것 기록(`jira_seen.json`)·확인 상태·알림을 지운다.
    /// 사이트가 남지 않으면 파일도 지운다. 바뀌었으면 (안 읽은 수, 번호, 사이트 상태).
    fn forget_site(&self, id: Uuid) -> Option<(u64, u64, Value)> {
        let _save = lock(&self.save_lock);
        let changed = {
            let mut inner = lock(&self.inner);
            let mut changed = inner.sites.remove(&id).is_some();
            let gone: Vec<u64> = inner
                .notices
                .iter()
                .filter(|s| s.notice.site_id == id)
                .map(|s| s.seq)
                .collect();
            for seq in gone {
                // 숨기기와 같이: 안 읽은 수에서 빼고 목록에서 뺀다.
                if !inner.is_read(seq) {
                    inner.read_one.insert(seq);
                }
                changed = true;
            }
            inner.notices.retain(|s| s.notice.site_id != id);
            if let Some(seen) = inner.seen.as_mut() {
                seen.sites.remove(&id);
            }
            if let Some(saved) = inner.saved_seen.as_mut() {
                saved.sites.remove(&id);
            }
            changed.then(|| (inner.unread(), inner.received, inner.sites_json()))
        };
        // 파일은 마지막으로 쓴 내용에서 그 사이트만 뺀다.
        let mut file = self.seen_store.load();
        if file.sites.remove(&id).is_some()
            && let Err(e) = self.seen_store.save(&file)
        {
            tracing::warn!("could not save jira_seen.json: {e}");
        }
        changed
    }

    /// `upto`번까지 읽음. 없으면 전부. 바뀌었으면 (안 읽은 수, 번호, 사이트 상태).
    fn mark_read(&self, upto: Option<u64>) -> Option<(u64, u64, Value)> {
        let mut inner = lock(&self.inner);
        let upto = upto.unwrap_or(inner.received).min(inner.received);
        if upto <= inner.read_upto {
            return None;
        }
        inner.read_upto = upto;
        inner.read_one.retain(|s| *s > upto);
        Some((inner.unread(), inner.received, inner.sites_json()))
    }

    /// 그 키의 알림만 읽음. 바뀌었으면 (안 읽은 수, 번호, 사이트 상태).
    fn mark_read_keys(&self, keys: &[String]) -> Option<(u64, u64, Value)> {
        let keys: HashSet<&str> = keys.iter().map(String::as_str).collect();
        let mut inner = lock(&self.inner);
        inner
            .read_keys(&keys)
            .then(|| (inner.unread(), inner.received, inner.sites_json()))
    }

    /// 그 키의 알림을 이번 서버 실행 동안 목록에서 뺀다(읽음 포함). 본 것 기록은 그대로.
    fn hide(&self, keys: &[String]) -> Option<(u64, u64, Value)> {
        let keys: HashSet<&str> = keys.iter().map(String::as_str).collect();
        let mut inner = lock(&self.inner);
        let read = inner.read_keys(&keys);
        let before = inner.notices.len();
        inner
            .notices
            .retain(|s| !keys.contains(s.notice.key.as_str()));
        (read || inner.notices.len() != before)
            .then(|| (inner.unread(), inner.received, inner.sites_json()))
    }
}

/// 읽음·숨기기 요청에 받는 키 수 상한.
pub const MAX_KEYS: usize = 500;

// ---- 핸들러 ----

/// 계정을 지울 때 부른다(목록에서 뺀 뒤). 그 사이트의 기록을 지우고 안 읽은 수가 바뀌면 알린다.
pub(crate) async fn forget_site(st: &AppState, id: Uuid) {
    let jira = st.jira.clone();
    if let Ok(changed) = tokio::task::spawn_blocking(move || jira.forget_site(id)).await {
        publish_unread(st, changed);
    }
}

pub async fn notices(State(st): State<AppState>) -> Response {
    Json(st.jira.overview()).into_response()
}

#[derive(Debug, Default, Deserialize)]
pub struct ReadBody {
    /// 앱이 본 마지막 알림 번호(`jira.unread`의 `seq`). 그 뒤에 온 알림은 남는다.
    #[serde(default)]
    seq: Option<u64>,
    /// 이 키(알림의 `key`)만 읽음 (M6.5-J2). 있으면 `seq`는 보지 않는다.
    #[serde(default)]
    keys: Option<Vec<String>>,
}

#[derive(Debug, Deserialize)]
pub struct KeysBody {
    keys: Vec<String>,
}

fn publish_unread(st: &AppState, changed: Option<(u64, u64, Value)>) {
    if let Some((count, seq, sites)) = changed {
        st.board.events().publish(BoardEvent::JiraUnread {
            count: count as usize,
            seq,
            sites,
        });
    }
}

fn too_many_keys() -> Response {
    (
        StatusCode::BAD_REQUEST,
        Json(json!({ "error": "bad_request" })),
    )
        .into_response()
}

pub async fn read(State(st): State<AppState>, body: Option<Json<ReadBody>>) -> Response {
    let body = body.map(|Json(b)| b).unwrap_or_default();
    let changed = match &body.keys {
        Some(keys) if keys.len() > MAX_KEYS => return too_many_keys(),
        Some(keys) => st.jira.mark_read_keys(keys),
        None => st.jira.mark_read(body.seq),
    };
    publish_unread(&st, changed);
    StatusCode::NO_CONTENT.into_response()
}

pub async fn hide(State(st): State<AppState>, Json(body): Json<KeysBody>) -> Response {
    if body.keys.len() > MAX_KEYS {
        return too_many_keys();
    }
    let changed = st.jira.hide(&body.keys);
    publish_unread(&st, changed);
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
    // 실패로 늦춘 사이트는 설정을 저장하면 바로 다시 묻는다.
    for site in lock(&st.jira.inner).sites.values_mut() {
        if site.failures >= FAILING_AFTER {
            site.skip = 0;
        }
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
        let script = Arc::new(Script {
            calls: AtomicUsize::new(0),
            reply: Mutex::new(Ok(json!({ "issues": [] }))),
        });
        let (st, dir) = app_with(script.clone());
        add_site(&st, "https://jira.corp");
        Fixture {
            st,
            script,
            _dir: dir,
        }
    }

    /// 임시 폴더에 `jira_seen.json`을 두는 서버 상태. 계정은 없다.
    fn app_with(http: Arc<dyn JiraHttp>) -> (AppState, tempfile::TempDir) {
        let dir = tempfile::tempdir().unwrap();
        let board = Arc::new(
            pitwall_core::session::registry::Board::load(dir.path().join("config.toml")).unwrap(),
        );
        let launcher = pitwall_core::launch::Launcher::with_program(board.clone(), "cmd");
        let mut st = AppState::new(board, launcher, "t".into(), 7311);
        st.jira = Arc::new(JiraNotify::new(
            SeenStore::new(dir.path().join("jira_seen.json")),
            dir.path().join("jira_notify.json"),
            http,
        ));
        (st, dir)
    }

    /// 확인된 Jira 계정을 하나 더한다.
    fn add_site(st: &AppState, base_url: &str) -> Uuid {
        let account = Account {
            id: Uuid::new_v4(),
            provider: Provider::Jira,
            kind: Some(JiraKind::Server),
            base_url: base_url.into(),
            email: None,
            label: None,
            allow_insecure: false,
            login: Some("me".into()),
            display_name: None,
            verified_at: None,
        };
        let id = account.id;
        st.accounts
            .insert_for_tests(account, Secret::new("t".into()));
        id
    }

    async fn remove_account(st: &AppState, id: Uuid) -> StatusCode {
        super::super::accounts::remove(State(st.clone()), axum::extract::Path(id.to_string()))
            .await
            .status()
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
    async fn jira_credentials_are_not_read_on_baseline_or_two_rate_limited_ticks() {
        use pitwall_core::accounts::{SecretError, SecretStore};

        #[derive(Default)]
        struct Reads(AtomicUsize);
        impl SecretStore for Reads {
            fn get(&self, _: Uuid) -> Result<Option<Secret>, SecretError> {
                self.0.fetch_add(1, Ordering::SeqCst);
                Ok(Some(Secret::new("t".into())))
            }
            fn set(&self, _: Uuid, _: &Secret) -> Result<(), SecretError> {
                Ok(())
            }
            fn delete(&self, _: Uuid) -> Result<(), SecretError> {
                Ok(())
            }
        }
        let mut f = fixture().await;
        let reads = Arc::new(Reads::default());
        f.st.accounts = Arc::new(super::super::accounts::Accounts::for_tests_with_secrets(
            reads.clone(),
        ));
        add_site(&f.st, "https://jira.corp");
        connect(&f);
        f.st.jira.tick(&f.st).await;
        assert_eq!(reads.0.load(Ordering::SeqCst), 0, "기준 시각만 저장한다");
        *lock(&f.script.reply) = Err(CheckError::Other(429));
        assert_eq!(f.st.jira.tick(&f.st).await, 1);
        assert_eq!(f.st.jira.tick(&f.st).await, 0);
        assert_eq!(f.st.jira.tick(&f.st).await, 0);
        assert_eq!(
            reads.0.load(Ordering::SeqCst),
            1,
            "건너뛸 때 키체인을 읽지 않는다"
        );
        assert_eq!(f.st.jira.tick(&f.st).await, 1);
        assert_eq!(reads.0.load(Ordering::SeqCst), 2);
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

    #[test]
    fn repeated_failures_slow_down_to_15_minutes_and_log_once() {
        for (interval, skip) in [(1, 14), (5, 2), (15, 0)] {
            let mut s = SiteState::default();
            assert!(
                s.fail(&CheckError::Unreachable, interval),
                "첫 실패는 남긴다"
            );
            assert!(!s.fail(&CheckError::Unreachable, interval));
            assert_eq!(s.skip, 0, "3번 전에는 원래 간격");
            assert!(!s.fail(&CheckError::Unreachable, interval));
            assert_eq!(s.skip, skip, "{interval}분");
            assert!(
                s.fail(&CheckError::Unauthorized, interval),
                "오류가 바뀌면 남긴다"
            );
        }
    }

    #[tokio::test]
    async fn failing_site_is_asked_rarely_until_settings_are_saved_or_it_recovers() {
        let f = fixture().await; // 기본 5분
        connect(&f);
        f.st.jira.tick(&f.st).await;
        *lock(&f.script.reply) = Err(CheckError::Unreachable);
        let mut asked = Vec::new();
        for _ in 0..7 {
            asked.push(f.st.jira.tick(&f.st).await);
        }
        assert_eq!(asked, [1, 1, 1, 0, 0, 1, 0]);
        assert_eq!(f.st.jira.overview()["sites"][0]["state"], "failing");

        let saved = put_settings(State(f.st.clone()), Json(NotifySettings::default())).await;
        assert_eq!(saved.status(), StatusCode::OK);
        *lock(&f.script.reply) = Ok(json!({ "issues": [] }));
        assert_eq!(f.st.jira.tick(&f.st).await, 1, "저장하면 바로 묻는다");
        assert_eq!(f.st.jira.overview()["sites"][0]["state"], "ok");
        assert_eq!(f.st.jira.tick(&f.st).await, 1, "성공하면 원래 간격");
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

    /// 알림 두 개(PW-1, PW-2)를 받은 상태.
    async fn two_notices() -> Fixture {
        let f = fixture().await;
        connect(&f);
        f.st.jira.tick(&f.st).await;
        *lock(&f.script.reply) = Ok(assigned("PW-1"));
        f.st.jira.tick(&f.st).await;
        *lock(&f.script.reply) = Ok(assigned("PW-2"));
        f.st.jira.tick(&f.st).await;
        f
    }

    fn key_of(f: &Fixture, issue: &str) -> String {
        let o = f.st.jira.overview();
        o["notices"]
            .as_array()
            .unwrap()
            .iter()
            .find(|n| n["issue_key"] == issue)
            .unwrap()["key"]
            .as_str()
            .unwrap()
            .to_owned()
    }

    async fn post_json(f: &Fixture, uri: &str, body: Value) -> StatusCode {
        use axum::body::Body;
        use axum::http::{Request, header};
        use tower::ServiceExt;
        let req = Request::builder()
            .method("POST")
            .uri(uri)
            .header(header::HOST, "127.0.0.1:7311")
            .header(header::AUTHORIZATION, "Bearer t")
            .header(header::CONTENT_TYPE, "application/json")
            .body(Body::from(body.to_string()))
            .unwrap();
        super::super::router(f.st.clone())
            .oneshot(req)
            .await
            .unwrap()
            .status()
    }

    #[tokio::test]
    async fn read_by_keys_keeps_others_unread() {
        let f = two_notices().await;
        let k1 = key_of(&f, "PW-1");
        let mut rx = f.st.board.subscribe();
        assert_eq!(
            post_json(&f, "/api/jira/notices/read", json!({ "keys": [k1] })).await,
            StatusCode::NO_CONTENT
        );
        let o = f.st.jira.overview();
        assert_eq!(o["unread"], 1);
        let read: Vec<(Value, Value)> = o["notices"]
            .as_array()
            .unwrap()
            .iter()
            .map(|n| (n["issue_key"].clone(), n["read"].clone()))
            .collect();
        assert_eq!(
            read,
            vec![(json!("PW-2"), json!(false)), (json!("PW-1"), json!(true))]
        );
        let e = serde_json::to_value(rx.try_recv().unwrap()).unwrap();
        assert_eq!(
            (e["type"].clone(), e["count"].clone()),
            (json!("jira.unread"), json!(1))
        );
        // 같은 키를 또 읽어도 바뀌지 않는다(이벤트 없음). 모르는 키도.
        post_json(
            &f,
            "/api/jira/notices/read",
            json!({ "keys": [key_of(&f, "PW-1"), "x"] }),
        )
        .await;
        assert!(rx.try_recv().is_err());
        // 그 뒤 "모두"는 나머지를 읽는다. 하나씩 읽은 수와 겹쳐 세지 않는다.
        post_json(&f, "/api/jira/notices/read", json!({})).await;
        assert_eq!(f.st.jira.overview()["unread"], 0);
    }

    #[tokio::test]
    async fn hide_removes_and_decrements_without_touching_seen_file() {
        let f = two_notices().await;
        let seen_path = f._dir.path().join("jira_seen.json");
        let before = std::fs::read(&seen_path).unwrap();
        let k2 = key_of(&f, "PW-2");
        assert_eq!(
            post_json(&f, "/api/jira/notices/hide", json!({ "keys": [k2] })).await,
            StatusCode::NO_CONTENT
        );
        let o = f.st.jira.overview();
        assert_eq!(o["unread"], 1);
        assert_eq!(o["notices"].as_array().unwrap().len(), 1);
        assert_eq!(o["notices"][0]["issue_key"], "PW-1");
        assert_eq!(std::fs::read(&seen_path).unwrap(), before);
        // 이미 읽은 것을 숨기면 수는 그대로.
        let k1 = key_of(&f, "PW-1");
        post_json(
            &f,
            "/api/jira/notices/read",
            json!({ "keys": [k1.clone()] }),
        )
        .await;
        post_json(&f, "/api/jira/notices/hide", json!({ "keys": [k1] })).await;
        let o = f.st.jira.overview();
        assert_eq!(
            (o["unread"].clone(), o["notices"].as_array().unwrap().len()),
            (json!(0), 0)
        );
        // 키 목록이 없으면 400대(본문 오류), 너무 많으면 400.
        assert!(
            post_json(&f, "/api/jira/notices/hide", json!({}))
                .await
                .is_client_error()
        );
        let many: Vec<String> = (0..=MAX_KEYS).map(|i| i.to_string()).collect();
        assert_eq!(
            post_json(&f, "/api/jira/notices/hide", json!({ "keys": many })).await,
            StatusCode::BAD_REQUEST
        );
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

    /// 바뀐 것이 없으면 `jira_seen.json`을 다시 쓰지 않는다. 새 키가 생기면 쓴다.
    #[tokio::test]
    async fn seen_file_is_written_only_when_changed() {
        let f = fixture().await;
        let path = f._dir.path().join("jira_seen.json");
        connect(&f);
        f.st.jira.tick(&f.st).await; // 기준: 처음이라 쓴다
        let first = std::fs::read_to_string(&path).unwrap();
        f.st.jira.tick(&f.st).await;
        f.st.jira.tick(&f.st).await;
        assert_eq!(std::fs::read_to_string(&path).unwrap(), first);
        *lock(&f.script.reply) = Ok(assigned("PW-1"));
        f.st.jira.tick(&f.st).await;
        assert!(std::fs::read_to_string(&path).unwrap().contains("PW-1"));
    }

    #[test]
    fn seen_save_rules() {
        let id = Uuid::new_v4();
        let now = Timestamp::now();
        let file = |checked: Timestamp, keys: &[&str]| {
            let mut f = SeenFile::default();
            f.sites.insert(
                id,
                pitwall_core::jira::seen::SiteSeen {
                    last_checked: Some(checked),
                    keys: keys.iter().map(|k| k.to_string()).collect(),
                },
            );
            f
        };
        let saved = file(now, &["a"]);
        assert!(seen_needs_save(None, &saved));
        assert!(!seen_needs_save(
            Some(&saved),
            &file(now + jiff::SignedDuration::from_mins(5), &["a"])
        ));
        assert!(seen_needs_save(
            Some(&saved),
            &file(now + jiff::SignedDuration::from_mins(61), &["a"])
        ));
        assert!(seen_needs_save(Some(&saved), &file(now, &["a", "b"])));
        assert!(seen_needs_save(Some(&saved), &SeenFile::default()));
    }

    /// 계정을 지우면 그 사이트의 본 것 기록·확인 상태·알림만 지운다. 마지막 사이트면 파일도 지운다.
    #[tokio::test]
    async fn removing_account_forgets_only_its_site() {
        let f = fixture().await;
        let a = f.st.accounts.jira_accounts()[0].id;
        let b = add_site(&f.st, "https://jira2.corp");
        let path = f._dir.path().join("jira_seen.json");
        let store = SeenStore::new(path.clone());
        connect(&f);
        f.st.jira.tick(&f.st).await; // 기준
        *lock(&f.script.reply) = Ok(assigned("PW-1"));
        f.st.jira.tick(&f.st).await;
        assert_eq!(f.st.jira.overview()["unread"], 2);
        assert_eq!(store.load().sites.len(), 2);

        assert_eq!(remove_account(&f.st, a).await, StatusCode::NO_CONTENT);
        let on_disk: Vec<Uuid> = store.load().sites.keys().copied().collect();
        assert_eq!(on_disk, vec![b]);
        let v = f.st.jira.overview();
        assert_eq!(v["unread"], 1);
        let notices = v["notices"].as_array().unwrap();
        assert_eq!(notices.len(), 1);
        assert_eq!(notices[0]["site_id"], b.to_string());
        let sites = v["sites"].as_array().unwrap();
        assert_eq!(sites.len(), 1);
        assert_eq!(sites[0]["site_id"], b.to_string());
        {
            let inner = lock(&f.st.jira.inner);
            assert!(!inner.seen.as_ref().unwrap().sites.contains_key(&a));
            assert!(!inner.saved_seen.as_ref().unwrap().sites.contains_key(&a));
        }
        // 다음 확인도 지운 사이트를 되살리지 않는다.
        f.st.jira.tick(&f.st).await;
        assert!(!store.load().sites.contains_key(&a));

        assert_eq!(remove_account(&f.st, b).await, StatusCode::NO_CONTENT);
        assert!(!path.exists());
        assert_eq!(f.st.jira.overview()["unread"], 0);
    }

    /// 확인하는 도중에 계정을 지워도 그 확인이 지운 사이트 기록·알림을 다시 쓰지 않는다.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn removal_during_check_is_not_written_back() {
        /// 처음 묻는 순간 그 계정을 지우고, 새 알림을 돌려준다.
        struct RemoveDuring {
            st: std::sync::OnceLock<AppState>,
            armed: std::sync::atomic::AtomicBool,
        }
        impl JiraHttp for RemoveDuring {
            fn get(&self, account: &Account, _: &Secret, path: &str) -> Result<Value, CheckError> {
                if self.armed.swap(false, Ordering::SeqCst) {
                    let st = self.st.get().unwrap().clone();
                    let id = account.id;
                    tokio::runtime::Handle::current()
                        .block_on(async move { remove_account(&st, id).await });
                }
                if path.contains("assignee%20CHANGED") {
                    Ok(assigned("PW-9"))
                } else {
                    Ok(json!({ "issues": [] }))
                }
            }
        }
        let http = Arc::new(RemoveDuring {
            st: std::sync::OnceLock::new(),
            armed: std::sync::atomic::AtomicBool::new(false),
        });
        let (st, dir) = app_with(http.clone());
        let _ = http.st.set(st.clone());
        let a = add_site(&st, "https://jira.corp");
        let path = dir.path().join("jira_seen.json");
        st.ws_clients.fetch_add(1, Ordering::SeqCst);
        st.jira.tick(&st).await; // 기준: 파일에 a가 생긴다
        assert!(SeenStore::new(path.clone()).load().sites.contains_key(&a));

        http.armed.store(true, Ordering::SeqCst);
        st.jira.tick(&st).await;
        assert!(!st.accounts.contains(a));
        assert!(!path.exists(), "removed site was written back");
        let v = st.jira.overview();
        assert_eq!(v["unread"], 0);
        assert!(v["notices"].as_array().unwrap().is_empty());
        assert!(v["sites"].as_array().unwrap().is_empty());
        assert!(lock(&st.jira.inner).seen.as_ref().unwrap().sites.is_empty());
    }
}
