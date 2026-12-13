//! 연결된 계정 API (DESIGN.md M6.5, 6.1 `/api/accounts*`, 7.3).
//!
//! - 서버 시작 때는 `accounts.json`만 읽는다. 외부 요청·`gh` 실행·자격 증명 읽기는 API를 부를 때만.
//! - 확인은 `spawn_blocking`에서 하고, 동시에 [`MAX_CONCURRENT`]개까지(블로킹 작업이 permit을 쥔다),
//!   같은 계정은 한 번만 돈다.
//! - 토큰은 요청 본문에서 받아 자격 증명 관리자에 먼저 쓰고, 그다음 목록에 넣는다. 응답·로그에 넣지 않는다.
//! - `accounts.json`은 [`Accounts::persist`] 하나로만 쓴다. 저장 락 안에서 그때의 목록을 쓰므로
//!   동시 저장이 섞이거나 오래된 목록으로 덮이지 않는다.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use axum::Json;
use axum::extract::{Path, Query, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use jiff::Timestamp;
use pitwall_core::accounts::github::{GhRun, GhRunner, GhStatus, github_status};
use pitwall_core::accounts::probe::{CheckError, Identity};
use pitwall_core::accounts::{
    Account, AccountStore, JiraKind, Provider, Secret, SecretError, SecretStore, UrlError,
    existing_id, normalize_base_url, upsert,
};
use serde::Deserialize;
use serde_json::{Value, json};
use tokio::sync::{OnceCell, Semaphore};
use uuid::Uuid;

use super::AppState;

/// 동시에 도는 외부 확인 수.
pub const MAX_CONCURRENT: usize = 4;
/// `if_stale`일 때 이보다 새 결과는 다시 확인하지 않는다.
pub const FRESH_FOR: Duration = Duration::from_secs(10 * 60);

pub type VerifyFn = Arc<dyn Fn(&Account, &Secret) -> Result<Identity, CheckError> + Send + Sync>;
type Outcome = Result<Identity, CheckError>;

#[derive(Clone)]
struct Checked {
    result: Result<(), CheckError>,
    at: Instant,
    at_utc: Timestamp,
}

pub struct Accounts {
    store: AccountStore,
    read_failed: bool,
    secrets: Arc<dyn SecretStore>,
    gh: Arc<dyn GhRunner>,
    verify: VerifyFn,
    list: Mutex<Vec<Account>>,
    status: Mutex<HashMap<Uuid, Checked>>,
    /// 토큰을 바꿀 때마다 올린다. 옛 토큰으로 시작한 확인 결과가 새 결과를 덮지 않게 한다.
    generation: Mutex<HashMap<Uuid, u64>>,
    github: Mutex<Option<GhStatus>>,
    gate: Arc<Semaphore>,
    inflight: Mutex<HashMap<Uuid, Arc<OnceCell<Outcome>>>>,
    save_lock: Mutex<()>,
    // 외부 검증은 병렬로 하되 같은 계정의 토큰 쓰기와 목록 변경이 엇갈리지 않게 한다.
    mutation: tokio::sync::Mutex<()>,
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// 테스트 빌드 기본값: `gh`를 실행하지 않는다.
struct NoGh;
impl GhRunner for NoGh {
    fn auth_status(&self) -> GhRun {
        GhRun::NotInstalled
    }
}

impl Accounts {
    /// `accounts.json`만 읽는다. 없앤 GitLab 항목이 있으면 그 토큰을 지우고 파일을 고쳐 쓴다.
    pub fn new(
        store: AccountStore,
        secrets: Arc<dyn SecretStore>,
        gh: Arc<dyn GhRunner>,
        verify: VerifyFn,
    ) -> Self {
        let result = store.try_load_all();
        let read_failed = result.is_err();
        if read_failed {
            tracing::warn!("계정 목록을 읽지 못해 계정 변경을 중단합니다");
        }
        let loaded = result.unwrap_or_default();
        let list = loaded.accounts;
        if !loaded.dropped.is_empty() {
            for id in &loaded.dropped {
                if let Err(e) = secrets.delete(*id) {
                    tracing::warn!("could not delete a removed account token: {e}");
                }
            }
            if let Err(e) = store.save(&list) {
                tracing::warn!("could not save accounts.json: {e}");
            }
        }
        Accounts {
            store,
            read_failed,
            secrets,
            gh,
            verify,
            list: Mutex::new(list),
            status: Mutex::new(HashMap::new()),
            generation: Mutex::new(HashMap::new()),
            github: Mutex::new(None),
            gate: Arc::new(Semaphore::new(MAX_CONCURRENT)),
            inflight: Mutex::new(HashMap::new()),
            save_lock: Mutex::new(()),
            mutation: tokio::sync::Mutex::new(()),
        }
    }

    /// 실제 서버: `~/.pitwall/accounts.json`, 자격 증명 관리자, PATH의 `gh`, ureq 확인.
    pub fn system() -> Self {
        Accounts::new(
            AccountStore::new(pitwall_core::accounts::accounts_path()),
            pitwall_core::accounts::system_secrets(),
            Arc::new(pitwall_core::accounts::github::SystemGh),
            Arc::new(pitwall_core::accounts::probe::verify),
        )
    }

    /// 테스트 빌드 기본값: 임시 파일, 메모리 저장, `gh` 없음, 외부 요청 없음(늘 unreachable).
    pub fn for_tests() -> Self {
        Accounts::new(
            AccountStore::new(
                std::env::temp_dir().join(format!("pitwall-test-accounts-{}.json", Uuid::new_v4())),
            ),
            Arc::new(pitwall_core::accounts::MemorySecrets::default()),
            Arc::new(NoGh),
            Arc::new(|_, _| Err(CheckError::Unreachable)),
        )
    }

    /// 지금 목록을 `accounts.json`에 쓴다. 저장은 한 번에 하나씩, 늘 최신 목록으로.
    fn persist(&self) -> bool {
        let _guard = lock(&self.save_lock);
        let snapshot = lock(&self.list).clone();
        match self.store.save(&snapshot) {
            Ok(()) => true,
            Err(e) => {
                tracing::warn!("could not save accounts.json: {e}");
                false
            }
        }
    }

    /// 현재 목록을 바탕으로 저장하고 성공한 스냅샷만 공개한다.
    fn commit_list(&self, change: impl FnOnce(&mut Vec<Account>)) -> bool {
        let _guard = lock(&self.save_lock);
        let mut list = lock(&self.list);
        let mut next = list.clone();
        change(&mut next);
        if self.read_failed || self.store.save(&next).is_err() {
            return false;
        }
        *list = next;
        true
    }

    async fn rollback_secret(&self, id: Uuid, previous: Option<Secret>) -> Response {
        let result = self
            .blocking_secrets(move |s| match previous {
                Some(token) => s.set(id, &token),
                None => s.delete(id),
            })
            .await;
        if result.is_err() {
            tracing::error!("계정 변경 실패 후 자격 증명을 복구하지 못했습니다");
        }
        secret_error(SecretError::Store)
    }

    fn generation(&self, id: Uuid) -> u64 {
        lock(&self.generation).get(&id).copied().unwrap_or(0)
    }

    fn bump(&self, id: Uuid) {
        *lock(&self.generation).entry(id).or_default() += 1;
    }

    /// 확인된 Jira 계정과 토큰 (Jira 알림 폴러용). 토큰을 못 읽는 계정은 뺀다.
    pub(crate) async fn jira_sites(&self) -> Vec<(Account, Secret)> {
        let list: Vec<Account> = lock(&self.list)
            .iter()
            .filter(|a| a.provider == Provider::Jira && a.login.is_some())
            .cloned()
            .collect();
        let mut out = Vec::new();
        for a in list {
            let id = a.id;
            if let Ok(Some(secret)) = self.blocking_secrets(move |s| s.get(id)).await {
                out.push((a, secret));
            }
        }
        out
    }

    /// 확인된 Jira 계정 목록(토큰은 읽지 않는다). Jira 작업 공간 `/api/jira/sites`용.
    pub(crate) fn jira_accounts(&self) -> Vec<Account> {
        lock(&self.list)
            .iter()
            .filter(|a| a.provider == Provider::Jira && a.login.is_some())
            .cloned()
            .collect()
    }

    /// 확인된 Jira 계정 하나와 그 토큰. 계정이 없으면 `None`, 토큰은 요청마다 읽는다.
    pub(crate) async fn jira_site(
        &self,
        id: Uuid,
    ) -> Option<(Account, Result<Option<Secret>, SecretError>)> {
        let account = self.jira_accounts().into_iter().find(|a| a.id == id)?;
        let secret = self.blocking_secrets(move |s| s.get(id)).await;
        Some((account, secret))
    }

    /// 외부 요청 동시 제한(연결된 계정 확인과 Jira 알림이 같이 쓴다).
    pub(crate) fn gate(&self) -> Arc<Semaphore> {
        self.gate.clone()
    }

    #[cfg(test)]
    pub(crate) fn insert_for_tests(&self, account: Account, secret: Secret) {
        let id = account.id;
        self.secrets.set(id, &secret).unwrap();
        lock(&self.list).push(account);
    }

    pub(crate) fn contains(&self, id: Uuid) -> bool {
        lock(&self.list).iter().any(|a| a.id == id)
    }

    /// 블로킹 확인. permit은 블로킹 작업이 끝날 때까지 쥔다(요청이 취소돼도 4개를 넘지 않는다).
    async fn run_verify(&self, account: Account, secret: Secret) -> Outcome {
        let Ok(permit) = self.gate.clone().acquire_owned().await else {
            return Err(CheckError::Other(0));
        };
        let verify = self.verify.clone();
        tokio::task::spawn_blocking(move || {
            let _permit = permit;
            verify(&account, &secret)
        })
        .await
        .unwrap_or(Err(CheckError::Other(0)))
    }

    async fn blocking_secrets<T: Send + 'static>(
        &self,
        f: impl FnOnce(&dyn SecretStore) -> Result<T, SecretError> + Send + 'static,
    ) -> Result<T, SecretError> {
        let secrets = self.secrets.clone();
        tokio::task::spawn_blocking(move || f(secrets.as_ref()))
            .await
            .unwrap_or(Err(SecretError::Store))
    }

    /// 저장된 토큰으로 확인한다. 같은 계정 확인이 돌고 있으면 그 결과를 기다린다.
    async fn check(&self, id: Uuid) -> Option<Result<(), CheckError>> {
        let account = lock(&self.list).iter().find(|a| a.id == id).cloned()?;
        let started = self.generation(id);
        let cell = lock(&self.inflight).entry(id).or_default().clone();
        let outcome = cell
            .get_or_init(|| async {
                match self.blocking_secrets(move |s| s.get(id)).await {
                    Ok(Some(secret)) => self.run_verify(account, secret).await,
                    Ok(None) => Err(CheckError::Unauthorized),
                    Err(SecretError::Unsupported) => Err(CheckError::Unsupported),
                    Err(SecretError::Store) => Err(CheckError::Other(0)),
                }
            })
            .await
            .clone();
        {
            let mut inflight = lock(&self.inflight);
            if inflight.get(&id).is_some_and(|c| Arc::ptr_eq(c, &cell)) {
                inflight.remove(&id);
            }
        }
        // 그 사이 토큰이 바뀌었으면 옛 토큰의 결과는 버린다.
        if self.generation(id) == started {
            self.record(id, &outcome);
        }
        Some(outcome.map(|_| ()))
    }

    /// 결과를 캐시하고, 성공이면 표시 이름·확인 시각을 목록에 적는다.
    fn record(&self, id: Uuid, outcome: &Outcome) {
        let now = Timestamp::now();
        if let Ok(identity) = outcome {
            let changed = {
                let mut list = lock(&self.list);
                match list.iter_mut().find(|a| a.id == id) {
                    Some(a) => {
                        if a.login.is_none() {
                            a.login = Some(identity.login.clone());
                        }
                        a.display_name = Some(identity.display.clone());
                        a.verified_at = Some(now);
                        true
                    }
                    None => false,
                }
            };
            if changed {
                self.persist();
            }
        }
        self.cache_result(id, outcome);
    }

    fn cache_result(&self, id: Uuid, outcome: &Outcome) {
        let now = Timestamp::now();
        lock(&self.status).insert(
            id,
            Checked {
                result: outcome.as_ref().map(|_| ()).map_err(Clone::clone),
                at: Instant::now(),
                at_utc: now,
            },
        );
    }

    fn fresh(&self, id: Uuid) -> bool {
        lock(&self.status)
            .get(&id)
            .is_some_and(|c| c.at.elapsed() < FRESH_FOR)
    }

    fn account_json(&self, id: Uuid) -> Option<Value> {
        let account = lock(&self.list).iter().find(|a| a.id == id).cloned()?;
        let checked = lock(&self.status).get(&id).cloned();
        Some(with_status(&account, checked.as_ref()))
    }

    fn overview(&self) -> Value {
        let list = lock(&self.list).clone();
        let status = lock(&self.status).clone();
        let accounts: Vec<Value> = list
            .iter()
            .map(|a| with_status(a, status.get(&a.id)))
            .collect();
        let github = lock(&self.github).as_ref().map(github_json);
        json!({ "github": github, "accounts": accounts })
    }

    async fn check_github(&self) -> GhStatus {
        let gh = self.gh.clone();
        let status = match self.gate.clone().acquire_owned().await {
            Ok(permit) => tokio::task::spawn_blocking(move || {
                let _permit = permit;
                github_status(gh.as_ref())
            })
            .await
            .unwrap_or(GhStatus::LoggedOut),
            Err(_) => GhStatus::LoggedOut,
        };
        *lock(&self.github) = Some(status.clone());
        status
    }
}

fn with_status(account: &Account, checked: Option<&Checked>) -> Value {
    let mut v = serde_json::to_value(account).unwrap_or(Value::Null);
    if let Value::Object(map) = &mut v {
        let (status, at) = match checked {
            Some(c) => (
                Value::from(match &c.result {
                    Ok(()) => "ok",
                    Err(e) => e.code(),
                }),
                Value::from(c.at_utc.to_string()),
            ),
            None => (Value::Null, Value::Null),
        };
        map.insert("status".into(), status);
        map.insert("checked_at".into(), at);
    }
    v
}

fn github_json(status: &GhStatus) -> Value {
    match status {
        GhStatus::NotInstalled => json!({ "state": "not_installed", "hosts": [] }),
        GhStatus::LoggedOut => json!({ "state": "logged_out", "hosts": [] }),
        GhStatus::Hosts(hosts) => json!({ "state": "hosts", "hosts": hosts }),
    }
}

fn code_error(status: StatusCode, code: &str) -> Response {
    (status, Json(json!({ "error": code }))).into_response()
}

fn check_error(e: CheckError) -> Response {
    code_error(StatusCode::UNPROCESSABLE_ENTITY, e.code())
}

fn secret_error(e: SecretError) -> Response {
    match e {
        SecretError::Unsupported => check_error(CheckError::Unsupported),
        SecretError::Store => code_error(StatusCode::INTERNAL_SERVER_ERROR, "credential_store"),
    }
}

fn not_found() -> Response {
    code_error(StatusCode::NOT_FOUND, "not_found")
}

fn parse_id(raw: &str) -> Option<Uuid> {
    Uuid::parse_str(raw).ok()
}

// ---- 핸들러 ----

pub async fn list(State(st): State<AppState>) -> Response {
    if st.accounts.read_failed {
        return secret_error(SecretError::Store);
    }
    Json(st.accounts.overview()).into_response()
}

pub async fn check_github(State(st): State<AppState>) -> Response {
    let status = st.accounts.check_github().await;
    Json(github_json(&status)).into_response()
}

/// `POST /api/accounts` 본문. 토큰이 들어 있어 `Debug`를 두지 않는다.
#[derive(Deserialize)]
pub struct NewAccount {
    provider: Provider,
    #[serde(default)]
    kind: Option<JiraKind>,
    base_url: String,
    #[serde(default)]
    email: Option<String>,
    token: Secret,
    #[serde(default)]
    label: Option<String>,
    #[serde(default)]
    allow_insecure: bool,
}

fn blank_to_none(v: Option<String>) -> Option<String> {
    v.map(|s| s.trim().to_owned()).filter(|s| !s.is_empty())
}

pub async fn add(State(st): State<AppState>, Json(body): Json<NewAccount>) -> Response {
    let accounts = &st.accounts;
    if accounts.read_failed {
        return secret_error(SecretError::Store);
    }
    let base_url = match normalize_base_url(&body.base_url, body.allow_insecure) {
        Ok(u) => u,
        Err(UrlError::Invalid) => return code_error(StatusCode::BAD_REQUEST, "invalid_url"),
        Err(UrlError::Insecure) => return code_error(StatusCode::BAD_REQUEST, "http_insecure"),
    };
    let email = blank_to_none(body.email);
    let kind = match body.provider {
        Provider::Jira => match body.kind {
            Some(k) => Some(k),
            None => return code_error(StatusCode::BAD_REQUEST, "invalid_input"),
        },
    };
    if body.token.is_empty() || (kind == Some(JiraKind::Cloud) && email.is_none()) {
        return code_error(StatusCode::BAD_REQUEST, "invalid_input");
    }
    let mut account = Account {
        id: Uuid::new_v4(),
        provider: body.provider,
        kind,
        base_url,
        email,
        label: blank_to_none(body.label),
        allow_insecure: body.allow_insecure,
        login: None,
        display_name: None,
        verified_at: None,
    };
    let identity = match accounts
        .run_verify(account.clone(), body.token.clone())
        .await
    {
        Ok(i) => i,
        Err(e) => {
            tracing::info!(provider = ?account.provider, error = e.code(), "account check failed");
            return check_error(e);
        }
    };
    account.login = Some(identity.login.clone());
    account.display_name = Some(identity.display.clone());
    account.verified_at = Some(Timestamp::now());
    // 같은 계정이면 그 id에 토큰을 덮어쓴다. 토큰을 먼저 쓰고, 성공해야 목록에 넣는다.
    let _mutation = accounts.mutation.lock().await;
    let found = existing_id(&lock(&accounts.list), &account);
    if let Some(id) = found {
        account.id = id;
    }
    let id = account.id;
    let token = body.token;
    let previous = match accounts
        .blocking_secrets(move |s| {
            let old = s.get(id)?;
            s.set(id, &token)?;
            Ok(old)
        })
        .await
    {
        Ok(old) => old,
        Err(e) => return secret_error(e),
    };
    accounts.bump(id);
    if !accounts.commit_list(|list| {
        upsert(list, account);
    }) {
        return accounts.rollback_secret(id, previous).await;
    }
    accounts.cache_result(id, &Ok(identity));
    tracing::info!(provider = ?body.provider, "account connected");
    (
        StatusCode::CREATED,
        Json(accounts.account_json(id).unwrap_or(Value::Null)),
    )
        .into_response()
}

#[derive(Deserialize)]
pub struct CheckQuery {
    #[serde(default)]
    if_stale: Option<u8>,
}

pub async fn check(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Query(q): Query<CheckQuery>,
) -> Response {
    let Some(id) = parse_id(&id) else {
        return not_found();
    };
    let accounts = &st.accounts;
    if !(q.if_stale == Some(1) && accounts.fresh(id)) && accounts.check(id).await.is_none() {
        return not_found();
    }
    match accounts.account_json(id) {
        Some(v) => Json(v).into_response(),
        None => not_found(),
    }
}

#[derive(Deserialize)]
pub struct NewToken {
    token: Secret,
}

pub async fn replace_token(
    State(st): State<AppState>,
    Path(id): Path<String>,
    Json(body): Json<NewToken>,
) -> Response {
    let Some(id) = parse_id(&id) else {
        return not_found();
    };
    let accounts = &st.accounts;
    let Some(account) = lock(&accounts.list).iter().find(|a| a.id == id).cloned() else {
        return not_found();
    };
    if body.token.is_empty() {
        return code_error(StatusCode::BAD_REQUEST, "invalid_input");
    }
    let identity = match accounts
        .run_verify(account.clone(), body.token.clone())
        .await
    {
        Ok(i) => i,
        Err(e) => return check_error(e),
    };
    if account
        .login
        .as_ref()
        .is_some_and(|old| old != &identity.login)
    {
        return check_error(CheckError::LoginMismatch);
    }
    // 확인하는 동안 연결이 해제됐다면 자격 증명을 다시 쓰지 않는다.
    let _mutation = accounts.mutation.lock().await;
    if !accounts.contains(id) {
        return not_found();
    }
    let token = body.token;
    let previous = match accounts
        .blocking_secrets(move |s| {
            let old = s.get(id)?;
            s.set(id, &token)?;
            Ok(old)
        })
        .await
    {
        Ok(old) => old,
        Err(e) => return secret_error(e),
    };
    accounts.bump(id);
    if !accounts.commit_list(|list| {
        if let Some(a) = list.iter_mut().find(|a| a.id == id) {
            a.login = Some(identity.login.clone());
            a.display_name = Some(identity.display.clone());
            a.verified_at = Some(Timestamp::now());
        }
    }) {
        return accounts.rollback_secret(id, previous).await;
    }
    accounts.cache_result(id, &Ok(identity));
    match accounts.account_json(id) {
        Some(v) => Json(v).into_response(),
        None => not_found(),
    }
}

pub async fn remove(State(st): State<AppState>, Path(id): Path<String>) -> Response {
    let Some(id) = parse_id(&id) else {
        return not_found();
    };
    let accounts = &st.accounts;
    let mutation = accounts.mutation.lock().await;
    if !accounts.contains(id) {
        return not_found();
    }
    let previous = match accounts
        .blocking_secrets(move |s| {
            let old = s.get(id)?;
            s.delete(id)?;
            Ok(old)
        })
        .await
    {
        Ok(old) => old,
        Err(SecretError::Unsupported) => None,
        Err(e) => return secret_error(e),
    };
    if !accounts.commit_list(|list| list.retain(|a| a.id != id)) {
        return accounts.rollback_secret(id, previous).await;
    }
    lock(&accounts.status).remove(&id);
    accounts.bump(id);
    drop(mutation);
    // 목록에서 뺀 뒤에 지운다: 돌고 있던 확인이 그 사이트 기록을 다시 쓰지 않는다.
    super::jira::forget_site(&st, id).await;
    StatusCode::NO_CONTENT.into_response()
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};

    use super::*;
    use pitwall_core::accounts::MemorySecrets;

    struct CountGh(AtomicUsize);
    impl GhRunner for CountGh {
        fn auth_status(&self) -> GhRun {
            self.0.fetch_add(1, Ordering::SeqCst);
            GhRun::Output(r#"{"hosts":{"github.com":[{"state":"success","login":"octo"}]}}"#.into())
        }
    }

    struct Fixture {
        accounts: Arc<Accounts>,
        calls: Arc<AtomicUsize>,
        gh: Arc<CountGh>,
        secrets: Arc<MemorySecrets>,
        _dir: tempfile::TempDir,
    }

    /// verify: 토큰 "good-<login>"이면 성공(잠깐 쉰다), 그 밖은 unauthorized.
    fn fixture() -> Fixture {
        let dir = tempfile::tempdir().unwrap();
        let calls = Arc::new(AtomicUsize::new(0));
        let c = calls.clone();
        let gh = Arc::new(CountGh(AtomicUsize::new(0)));
        let secrets = Arc::new(MemorySecrets::default());
        let accounts = Accounts::new(
            AccountStore::new(dir.path().join("accounts.json")),
            secrets.clone(),
            gh.clone(),
            Arc::new(move |_, s| {
                c.fetch_add(1, Ordering::SeqCst);
                std::thread::sleep(Duration::from_millis(50));
                s.expose()
                    .strip_prefix("good-")
                    .map(|l| Identity {
                        login: l.to_owned(),
                        display: l.to_uppercase(),
                    })
                    .ok_or(CheckError::Unauthorized)
            }),
        );
        Fixture {
            accounts: Arc::new(accounts),
            calls,
            gh,
            secrets,
            _dir: dir,
        }
    }

    fn app(f: &Fixture, dir: &std::path::Path) -> AppState {
        let board = Arc::new(
            pitwall_core::session::registry::Board::load(dir.join("config.toml")).unwrap(),
        );
        let launcher = pitwall_core::launch::Launcher::with_program(board.clone(), "cmd");
        let mut st = AppState::new(board, launcher, "t".into(), 7311);
        st.accounts = f.accounts.clone();
        st
    }

    async fn call(
        st: &AppState,
        method: &str,
        path: &str,
        body: Option<Value>,
    ) -> (StatusCode, Value) {
        use axum::body::Body;
        use axum::http::{Request, header};
        use http_body_util::BodyExt;
        use tower::ServiceExt;
        let mut r = Request::builder()
            .method(method)
            .uri(path)
            .header(header::HOST, "127.0.0.1:7311")
            .header(header::AUTHORIZATION, "Bearer t");
        let body = match body {
            Some(v) => {
                r = r.header(header::CONTENT_TYPE, "application/json");
                Body::from(v.to_string())
            }
            None => Body::empty(),
        };
        let res = super::super::router(st.clone())
            .oneshot(r.body(body).unwrap())
            .await
            .unwrap();
        let status = res.status();
        let bytes = res.into_body().collect().await.unwrap().to_bytes();
        let text = String::from_utf8_lossy(&bytes).into_owned();
        assert!(!text.contains("good-"), "token leaked: {text}");
        (status, serde_json::from_str(&text).unwrap_or(Value::Null))
    }

    fn jira(token: &str) -> Value {
        json!({ "provider": "jira", "kind": "server", "base_url": "https://jira.corp/", "token": token })
    }

    /// GitLab 연결을 없앴다(2026-12-08). 켤 때 옛 항목과 그 토큰을 지우고, Jira 계정은 그대로 둔다.
    #[test]
    fn old_gitlab_accounts_and_tokens_are_removed_on_start() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("accounts.json");
        let (gitlab_id, jira_id) = (Uuid::new_v4(), Uuid::new_v4());
        let file = json!([
            { "id": gitlab_id, "provider": "gitlab", "base_url": "https://g", "allow_insecure": false },
            { "id": jira_id, "provider": "jira", "kind": "server", "base_url": "https://j", "allow_insecure": false },
        ]);
        std::fs::write(&path, file.to_string()).unwrap();
        let secrets = Arc::new(MemorySecrets::default());
        secrets.set(gitlab_id, &Secret::new("old".into())).unwrap();
        secrets.set(jira_id, &Secret::new("keep".into())).unwrap();

        let a = Accounts::new(
            AccountStore::new(path.clone()),
            secrets.clone(),
            Arc::new(NoGh),
            Arc::new(|_, _| Err(CheckError::Unreachable)),
        );

        assert!(secrets.get(gitlab_id).unwrap().is_none());
        assert_eq!(secrets.get(jira_id).unwrap().unwrap().expose(), "keep");
        let ids: Vec<Uuid> = lock(&a.list).iter().map(|x| x.id).collect();
        assert_eq!(ids, vec![jira_id]);
        let saved = std::fs::read_to_string(&path).unwrap();
        assert!(!saved.contains("gitlab"), "{saved}");
    }

    #[tokio::test]
    async fn accounts_start_with_no_outbound_calls() {
        let f = fixture();
        let dir = tempfile::tempdir().unwrap();
        let st = app(&f, dir.path());
        let (s, v) = call(&st, "GET", "/api/accounts", None).await;
        assert_eq!(s, StatusCode::OK);
        assert_eq!(v, json!({ "github": null, "accounts": [] }));
        assert_eq!(f.calls.load(Ordering::SeqCst), 0);
        assert_eq!(f.gh.0.load(Ordering::SeqCst), 0);
    }

    #[tokio::test]
    async fn storage_failure_does_not_publish_or_forget_an_account() {
        let f = fixture();
        let dir = tempfile::tempdir().unwrap();
        let st = app(&f, dir.path());
        let path = f.accounts.store.path();
        std::fs::create_dir(path).unwrap();
        let (s, _) = call(&st, "POST", "/api/accounts", Some(jira("good-kim"))).await;
        assert_eq!(s, StatusCode::INTERNAL_SERVER_ERROR);
        assert!(lock(&f.accounts.list).is_empty());
        std::fs::remove_dir(path).unwrap();
        let (_, value) = call(&st, "POST", "/api/accounts", Some(jira("good-kim"))).await;
        let id = Uuid::parse_str(value["id"].as_str().unwrap()).unwrap();
        std::fs::rename(path, path.with_extension("saved")).unwrap();
        std::fs::create_dir(path).unwrap();
        let (s, _) = call(&st, "DELETE", &format!("/api/accounts/{id}"), None).await;
        assert_eq!(s, StatusCode::INTERNAL_SERVER_ERROR);
        assert!(f.accounts.contains(id));
        assert_eq!(f.secrets.get(id).unwrap().unwrap().expose(), "good-kim");
    }

    #[tokio::test]
    async fn add_account_stores_secret_and_hides_token() {
        let f = fixture();
        let dir = tempfile::tempdir().unwrap();
        let st = app(&f, dir.path());
        let (s, v) = call(&st, "POST", "/api/accounts", Some(jira("good-kim"))).await;
        assert_eq!(s, StatusCode::CREATED, "{v}");
        assert_eq!(v["login"], "kim");
        assert_eq!(v["display_name"], "KIM");
        assert_eq!(v["status"], "ok");
        assert_eq!(v["base_url"], "https://jira.corp");
        assert!(v.get("token").is_none());
        let id = Uuid::parse_str(v["id"].as_str().unwrap()).unwrap();
        assert_eq!(f.secrets.get(id).unwrap().unwrap().expose(), "good-kim");
        let saved = std::fs::read_to_string(f.accounts.store.path()).unwrap();
        assert!(!saved.contains("good-kim"));

        // 같은 사용자를 다시 넣으면 새 항목 없이 토큰만 바뀐다.
        let (s, v2) = call(&st, "POST", "/api/accounts", Some(jira("good-kim"))).await;
        assert_eq!(s, StatusCode::CREATED);
        assert_eq!(v2["id"], v["id"]);
        let (_, all) = call(&st, "GET", "/api/accounts", None).await;
        assert_eq!(all["accounts"].as_array().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn add_failure_saves_nothing() {
        let f = fixture();
        let dir = tempfile::tempdir().unwrap();
        let st = app(&f, dir.path());
        let (s, v) = call(&st, "POST", "/api/accounts", Some(jira("bad"))).await;
        assert_eq!(s, StatusCode::UNPROCESSABLE_ENTITY);
        assert_eq!(v["error"], "unauthorized");
        assert!(!f.accounts.store.path().exists());

        let mut http = jira("good-kim");
        http["base_url"] = json!("http://git.local");
        let (s, v) = call(&st, "POST", "/api/accounts", Some(http.clone())).await;
        assert_eq!(
            (s, v["error"].clone()),
            (StatusCode::BAD_REQUEST, json!("http_insecure"))
        );
        http["allow_insecure"] = json!(true);
        let (s, v) = call(&st, "POST", "/api/accounts", Some(http)).await;
        assert_eq!(s, StatusCode::CREATED);
        assert_eq!(v["allow_insecure"], true);

        let cloud = json!({ "provider": "jira", "kind": "cloud", "base_url": "https://x.atlassian.net", "token": "good-k" });
        let (s, v) = call(&st, "POST", "/api/accounts", Some(cloud)).await;
        assert_eq!(
            (s, v["error"].clone()),
            (StatusCode::BAD_REQUEST, json!("invalid_input"))
        );
        assert_eq!(f.calls.load(Ordering::SeqCst), 2);
    }

    #[tokio::test]
    async fn put_token_rejects_other_login() {
        let f = fixture();
        let dir = tempfile::tempdir().unwrap();
        let st = app(&f, dir.path());
        let (_, v) = call(&st, "POST", "/api/accounts", Some(jira("good-kim"))).await;
        let id = v["id"].as_str().unwrap().to_owned();
        let path = format!("/api/accounts/{id}/token");
        let (s, v) = call(&st, "PUT", &path, Some(json!({ "token": "good-lee" }))).await;
        assert_eq!(
            (s, v["error"].clone()),
            (StatusCode::UNPROCESSABLE_ENTITY, json!("login_mismatch"))
        );
        let uid = Uuid::parse_str(&id).unwrap();
        assert_eq!(f.secrets.get(uid).unwrap().unwrap().expose(), "good-kim");
        let (s, _) = call(&st, "PUT", &path, Some(json!({ "token": "good-kim" }))).await;
        assert_eq!(s, StatusCode::OK);
    }

    #[tokio::test]
    async fn delete_removes_secret() {
        let f = fixture();
        let dir = tempfile::tempdir().unwrap();
        let st = app(&f, dir.path());
        let (_, v) = call(&st, "POST", "/api/accounts", Some(jira("good-kim"))).await;
        let id = v["id"].as_str().unwrap().to_owned();
        let (s, _) = call(&st, "DELETE", &format!("/api/accounts/{id}"), None).await;
        assert_eq!(s, StatusCode::NO_CONTENT);
        assert!(
            f.secrets
                .get(Uuid::parse_str(&id).unwrap())
                .unwrap()
                .is_none()
        );
        assert!(!f.accounts.store.path().exists());
        let (s, _) = call(&st, "DELETE", &format!("/api/accounts/{id}"), None).await;
        assert_eq!(s, StatusCode::NOT_FOUND);
    }

    #[tokio::test]
    async fn if_stale_uses_cache_within_10_minutes() {
        let f = fixture();
        let dir = tempfile::tempdir().unwrap();
        let st = app(&f, dir.path());
        let (_, v) = call(&st, "POST", "/api/accounts", Some(jira("good-kim"))).await;
        let id = v["id"].as_str().unwrap().to_owned();
        let before = f.calls.load(Ordering::SeqCst);
        let (s, v) = call(
            &st,
            "POST",
            &format!("/api/accounts/{id}/check?if_stale=1"),
            None,
        )
        .await;
        assert_eq!((s, v["status"].clone()), (StatusCode::OK, json!("ok")));
        assert_eq!(f.calls.load(Ordering::SeqCst), before);
        call(&st, "POST", &format!("/api/accounts/{id}/check"), None).await;
        assert_eq!(f.calls.load(Ordering::SeqCst), before + 1);
    }

    #[tokio::test]
    async fn concurrent_checks_of_same_account_run_once() {
        let f = fixture();
        let dir = tempfile::tempdir().unwrap();
        let st = app(&f, dir.path());
        let (_, v) = call(&st, "POST", "/api/accounts", Some(jira("good-kim"))).await;
        let id = Uuid::parse_str(v["id"].as_str().unwrap()).unwrap();
        let before = f.calls.load(Ordering::SeqCst);
        let a = f.accounts.clone();
        let b = f.accounts.clone();
        let (x, y) = tokio::join!(a.check(id), b.check(id));
        assert_eq!(x, Some(Ok(())));
        assert_eq!(y, Some(Ok(())));
        assert_eq!(f.calls.load(Ordering::SeqCst), before + 1);
    }

    #[tokio::test]
    async fn github_check_runs_gh_once_and_caches() {
        let f = fixture();
        let dir = tempfile::tempdir().unwrap();
        let st = app(&f, dir.path());
        let (s, v) = call(&st, "POST", "/api/accounts/github/check", None).await;
        assert_eq!(s, StatusCode::OK);
        assert_eq!(v["state"], "hosts");
        assert_eq!(v["hosts"][0]["login"], "octo");
        let (_, all) = call(&st, "GET", "/api/accounts", None).await;
        assert_eq!(all["github"]["state"], "hosts");
        assert_eq!(f.gh.0.load(Ordering::SeqCst), 1);
    }

    #[tokio::test]
    async fn requires_token() {
        use axum::body::Body;
        use axum::http::{Request, header};
        use tower::ServiceExt;
        let f = fixture();
        let dir = tempfile::tempdir().unwrap();
        let st = app(&f, dir.path());
        let r = Request::builder()
            .uri("/api/accounts")
            .header(header::HOST, "127.0.0.1:7311")
            .body(Body::empty())
            .unwrap();
        let res = super::super::router(st).oneshot(r).await.unwrap();
        assert_eq!(res.status(), StatusCode::UNAUTHORIZED);
    }

    /// 화면을 열면 확인이 동시에 여러 개 끝나며 저장한다. 파일이 섞이거나 계정이 빠지면 안 된다.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn concurrent_adds_keep_every_account_on_disk() {
        let f = fixture();
        let dir = tempfile::tempdir().unwrap();
        let st = app(&f, dir.path());
        let mut jobs = Vec::new();
        for n in 0..6 {
            let st = st.clone();
            jobs.push(tokio::spawn(async move {
                let body = json!({
                    "provider": "jira",
                    "kind": "server",
                    "base_url": format!("https://g{n}.corp"),
                    "token": format!("good-u{n}"),
                });
                call(&st, "POST", "/api/accounts", Some(body)).await.0
            }));
        }
        for j in jobs {
            assert_eq!(j.await.unwrap(), StatusCode::CREATED);
        }
        let saved = AccountStore::new(f.accounts.store.path().to_owned()).load();
        assert_eq!(saved.len(), 6);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn simultaneous_connections_share_one_credential() {
        let f = fixture();
        let dir = tempfile::tempdir().unwrap();
        let st = app(&f, dir.path());
        let connect = || call(&st, "POST", "/api/accounts", Some(jira("good-kim")));
        let (first, second, third) = tokio::join!(connect(), connect(), connect());
        assert_eq!(first.0, StatusCode::CREATED);
        assert_eq!(second.0, StatusCode::CREATED);
        assert_eq!(third.0, StatusCode::CREATED);
        assert_eq!(first.1["id"], second.1["id"]);
        assert_eq!(first.1["id"], third.1["id"]);
        assert_eq!(lock(&f.accounts.list).len(), 1);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn old_token_check_does_not_overwrite_new_token_result() {
        let f = fixture();
        let dir = tempfile::tempdir().unwrap();
        let st = app(&f, dir.path());
        let (_, v) = call(&st, "POST", "/api/accounts", Some(jira("good-kim"))).await;
        let id = Uuid::parse_str(v["id"].as_str().unwrap()).unwrap();
        // 틀린 토큰이 저장된 상태로 확인을 시작하고(50ms 걸린다), 그 사이 올바른 토큰으로 바꾼다.
        f.secrets.set(id, &Secret::new("bad".into())).unwrap();
        let a = f.accounts.clone();
        let old = tokio::spawn(async move { a.check(id).await });
        tokio::time::sleep(Duration::from_millis(10)).await;
        let path = format!("/api/accounts/{id}/token");
        let (s, _) = call(&st, "PUT", &path, Some(json!({ "token": "good-kim" }))).await;
        assert_eq!(s, StatusCode::OK);
        assert_eq!(old.await.unwrap(), Some(Err(CheckError::Unauthorized)));
        let (_, all) = call(&st, "GET", "/api/accounts", None).await;
        assert_eq!(all["accounts"][0]["status"], "ok");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn token_replaced_during_remove_is_not_left_behind() {
        let f = fixture();
        let dir = tempfile::tempdir().unwrap();
        let st = app(&f, dir.path());
        let (_, v) = call(&st, "POST", "/api/accounts", Some(jira("good-kim"))).await;
        let id = v["id"].as_str().unwrap().to_owned();
        let uid = Uuid::parse_str(&id).unwrap();
        let st2 = st.clone();
        let path = format!("/api/accounts/{id}/token");
        // PUT은 확인에 50ms 걸린다. 그 사이 연결을 해제한다.
        let put = tokio::spawn(async move {
            call(&st2, "PUT", &path, Some(json!({ "token": "good-kim" })))
                .await
                .0
        });
        tokio::time::sleep(Duration::from_millis(10)).await;
        let (s, _) = call(&st, "DELETE", &format!("/api/accounts/{id}"), None).await;
        assert_eq!(s, StatusCode::NO_CONTENT);
        assert_eq!(put.await.unwrap(), StatusCode::NOT_FOUND);
        assert!(f.secrets.get(uid).unwrap().is_none());
        assert!(!f.accounts.contains(uid));
    }
}
