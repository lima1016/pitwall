//! 연결된 계정 API (DESIGN.md M6.5, 6.1 `/api/accounts*`, 7.3).
//!
//! - 서버 시작 때는 `accounts.json`만 읽는다. 외부 요청·`gh` 실행·자격 증명 읽기는 API를 부를 때만.
//! - 확인은 `spawn_blocking`에서 하고, 동시에 [`MAX_CONCURRENT`]개까지, 같은 계정은 한 번만 돈다.
//! - 토큰은 요청 본문에서 받아 저장하고 버린다. 응답·로그에 넣지 않는다.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use axum::Json;
use axum::extract::{Path, Query, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use chrono::{DateTime, Utc};
use pitwall_core::accounts::github::{GhRun, GhRunner, GhStatus, github_status};
use pitwall_core::accounts::probe::CheckError;
use pitwall_core::accounts::{
    Account, AccountStore, JiraKind, Provider, Secret, SecretError, SecretStore, UrlError,
    normalize_base_url, upsert,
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

pub type VerifyFn = Arc<dyn Fn(&Account, &Secret) -> Result<String, CheckError> + Send + Sync>;
type Outcome = Result<String, CheckError>;

#[derive(Clone)]
struct Checked {
    result: Outcome,
    at: Instant,
    at_utc: DateTime<Utc>,
}

pub struct Accounts {
    store: AccountStore,
    secrets: Arc<dyn SecretStore>,
    gh: Arc<dyn GhRunner>,
    verify: VerifyFn,
    list: Mutex<Vec<Account>>,
    status: Mutex<HashMap<Uuid, Checked>>,
    github: Mutex<Option<GhStatus>>,
    gate: Semaphore,
    inflight: Mutex<HashMap<Uuid, Arc<OnceCell<Outcome>>>>,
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
    /// `accounts.json`만 읽는다.
    pub fn new(
        store: AccountStore,
        secrets: Arc<dyn SecretStore>,
        gh: Arc<dyn GhRunner>,
        verify: VerifyFn,
    ) -> Self {
        let list = store.load();
        Accounts {
            store,
            secrets,
            gh,
            verify,
            list: Mutex::new(list),
            status: Mutex::new(HashMap::new()),
            github: Mutex::new(None),
            gate: Semaphore::new(MAX_CONCURRENT),
            inflight: Mutex::new(HashMap::new()),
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

    fn save(&self, list: &[Account]) -> bool {
        match self.store.save(list) {
            Ok(()) => true,
            Err(e) => {
                tracing::warn!("could not save accounts.json: {e}");
                false
            }
        }
    }

    async fn run_verify(&self, account: Account, secret: Secret) -> Outcome {
        let _permit = self.gate.acquire().await;
        let verify = self.verify.clone();
        tokio::task::spawn_blocking(move || verify(&account, &secret))
            .await
            .unwrap_or(Err(CheckError::Other(0)))
    }

    async fn secret(&self, id: Uuid) -> Result<Option<Secret>, SecretError> {
        let secrets = self.secrets.clone();
        tokio::task::spawn_blocking(move || secrets.get(id))
            .await
            .unwrap_or(Err(SecretError::Store))
    }

    /// 저장된 토큰으로 확인한다. 같은 계정 확인이 돌고 있으면 그 결과를 기다린다.
    async fn check(&self, id: Uuid) -> Option<Outcome> {
        let account = lock(&self.list).iter().find(|a| a.id == id).cloned()?;
        let cell = lock(&self.inflight).entry(id).or_default().clone();
        let outcome = cell
            .get_or_init(|| async {
                match self.secret(id).await {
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
        self.record(id, outcome.clone());
        Some(outcome)
    }

    /// 결과를 캐시하고, 성공이면 확인된 사용자 이름·시각을 목록에 적는다.
    fn record(&self, id: Uuid, outcome: Outcome) {
        let now = Utc::now();
        if let Ok(login) = &outcome {
            let mut list = lock(&self.list);
            if let Some(a) = list.iter_mut().find(|a| a.id == id) {
                a.login = Some(login.clone());
                a.verified_at = Some(now);
                let snapshot = list.clone();
                drop(list);
                self.save(&snapshot);
            }
        }
        lock(&self.status).insert(
            id,
            Checked {
                result: outcome,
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
        let _permit = self.gate.acquire().await;
        let gh = self.gh.clone();
        let status = tokio::task::spawn_blocking(move || github_status(gh.as_ref()))
            .await
            .unwrap_or(GhStatus::LoggedOut);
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
                    Ok(_) => "ok",
                    Err(e) => e.code(),
                }),
                Value::from(c.at_utc.to_rfc3339()),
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

fn parse_id(raw: &str) -> Option<Uuid> {
    Uuid::parse_str(raw).ok()
}

// ---- 핸들러 ----

pub async fn list(State(st): State<AppState>) -> Response {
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
    let base_url = match normalize_base_url(&body.base_url, body.allow_insecure) {
        Ok(u) => u,
        Err(UrlError::Invalid) => return code_error(StatusCode::BAD_REQUEST, "invalid_url"),
        Err(UrlError::Insecure) => return code_error(StatusCode::BAD_REQUEST, "http_insecure"),
    };
    let email = blank_to_none(body.email);
    let kind = match body.provider {
        Provider::Gitlab => None,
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
        verified_at: None,
    };
    let login = match accounts
        .run_verify(account.clone(), body.token.clone())
        .await
    {
        Ok(l) => l,
        Err(e) => {
            tracing::info!(provider = ?account.provider, error = e.code(), "account check failed");
            return check_error(e);
        }
    };
    account.login = Some(login.clone());
    account.verified_at = Some(Utc::now());
    let fresh_id = account.id;
    let (id, snapshot) = {
        let mut list = lock(&accounts.list);
        let id = upsert(&mut list, account);
        (id, list.clone())
    };
    let secrets = accounts.secrets.clone();
    let token = body.token;
    let stored = tokio::task::spawn_blocking(move || secrets.set(id, &token))
        .await
        .unwrap_or(Err(SecretError::Store));
    if let Err(e) = stored {
        // 새 항목이면 목록에서도 뺀다. 같은 계정 덮어쓰기면 원래 토큰이 남아 있어 그대로 둔다.
        if id == fresh_id {
            lock(&accounts.list).retain(|a| a.id != id);
        }
        return secret_error(e);
    }
    accounts.save(&snapshot);
    accounts.record(id, Ok(login));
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
        return code_error(StatusCode::NOT_FOUND, "not_found");
    };
    let accounts = &st.accounts;
    if !(q.if_stale == Some(1) && accounts.fresh(id)) && accounts.check(id).await.is_none() {
        return code_error(StatusCode::NOT_FOUND, "not_found");
    }
    match accounts.account_json(id) {
        Some(v) => Json(v).into_response(),
        None => code_error(StatusCode::NOT_FOUND, "not_found"),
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
        return code_error(StatusCode::NOT_FOUND, "not_found");
    };
    let accounts = &st.accounts;
    let Some(account) = lock(&accounts.list).iter().find(|a| a.id == id).cloned() else {
        return code_error(StatusCode::NOT_FOUND, "not_found");
    };
    if body.token.is_empty() {
        return code_error(StatusCode::BAD_REQUEST, "invalid_input");
    }
    let login = match accounts
        .run_verify(account.clone(), body.token.clone())
        .await
    {
        Ok(l) => l,
        Err(e) => return check_error(e),
    };
    if account.login.as_ref().is_some_and(|old| old != &login) {
        return check_error(CheckError::LoginMismatch);
    }
    let secrets = accounts.secrets.clone();
    let token = body.token;
    if let Err(e) = tokio::task::spawn_blocking(move || secrets.set(id, &token))
        .await
        .unwrap_or(Err(SecretError::Store))
    {
        return secret_error(e);
    }
    accounts.record(id, Ok(login));
    Json(accounts.account_json(id).unwrap_or(Value::Null)).into_response()
}

pub async fn remove(State(st): State<AppState>, Path(id): Path<String>) -> Response {
    let Some(id) = parse_id(&id) else {
        return code_error(StatusCode::NOT_FOUND, "not_found");
    };
    let accounts = &st.accounts;
    if !lock(&accounts.list).iter().any(|a| a.id == id) {
        return code_error(StatusCode::NOT_FOUND, "not_found");
    }
    let secrets = accounts.secrets.clone();
    match tokio::task::spawn_blocking(move || secrets.delete(id))
        .await
        .unwrap_or(Err(SecretError::Store))
    {
        Ok(()) | Err(SecretError::Unsupported) => {}
        Err(e) => return secret_error(e),
    }
    let snapshot = {
        let mut list = lock(&accounts.list);
        list.retain(|a| a.id != id);
        list.clone()
    };
    lock(&accounts.status).remove(&id);
    accounts.save(&snapshot);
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
                    .map(str::to_owned)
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

    fn gitlab(token: &str) -> Value {
        json!({ "provider": "gitlab", "base_url": "https://gitlab.corp/", "token": token })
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
    async fn add_account_stores_secret_and_hides_token() {
        let f = fixture();
        let dir = tempfile::tempdir().unwrap();
        let st = app(&f, dir.path());
        let (s, v) = call(&st, "POST", "/api/accounts", Some(gitlab("good-kim"))).await;
        assert_eq!(s, StatusCode::CREATED, "{v}");
        assert_eq!(v["login"], "kim");
        assert_eq!(v["status"], "ok");
        assert_eq!(v["base_url"], "https://gitlab.corp");
        assert!(v.get("token").is_none());
        let id = Uuid::parse_str(v["id"].as_str().unwrap()).unwrap();
        assert_eq!(f.secrets.get(id).unwrap().unwrap().expose(), "good-kim");
        let saved = std::fs::read_to_string(f.accounts.store.path()).unwrap();
        assert!(!saved.contains("good-kim"));

        // 같은 사용자를 다시 넣으면 새 항목 없이 토큰만 바뀐다.
        let (s, v2) = call(&st, "POST", "/api/accounts", Some(gitlab("good-kim"))).await;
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
        let (s, v) = call(&st, "POST", "/api/accounts", Some(gitlab("bad"))).await;
        assert_eq!(s, StatusCode::UNPROCESSABLE_ENTITY);
        assert_eq!(v["error"], "unauthorized");
        assert!(!f.accounts.store.path().exists());

        let mut http = gitlab("good-kim");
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
        let (_, v) = call(&st, "POST", "/api/accounts", Some(gitlab("good-kim"))).await;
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
        let (_, v) = call(&st, "POST", "/api/accounts", Some(gitlab("good-kim"))).await;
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
        let (_, v) = call(&st, "POST", "/api/accounts", Some(gitlab("good-kim"))).await;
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
        let (_, v) = call(&st, "POST", "/api/accounts", Some(gitlab("good-kim"))).await;
        let id = Uuid::parse_str(v["id"].as_str().unwrap()).unwrap();
        let before = f.calls.load(Ordering::SeqCst);
        let a = f.accounts.clone();
        let b = f.accounts.clone();
        let (x, y) = tokio::join!(a.check(id), b.check(id));
        assert_eq!(x, Some(Ok("kim".into())));
        assert_eq!(y, Some(Ok("kim".into())));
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
}
