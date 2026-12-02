//! Jira 작업 공간 API (DESIGN.md M6.5-J2, 6.1 `/api/jira/...`, 7.3 "Jira 작업 공간",
//! spec `2026-12-02-jira-workspace-design.md` 5.7).
//!
//! - 요청마다: `:site`로 Jira 계정을 찾고(없으면 404), `:key`를 검사하고(틀리면 400), 토큰을 읽고,
//!   외부 요청 동시 제한(4)을 얻고, core를 `spawn_blocking`에서 부른다.
//! - 쓰기(상태 전환·댓글)는 사용자가 누를 때 한 번만 보낸다. 서버는 다시 보내지 않는다.
//! - 댓글 본문·JQL·토큰은 로그에 남기지 않는다. 실패 로그에는 경로 이름과 오류 코드만.

use std::sync::Arc;
use std::time::{Duration, Instant};

use axum::Json;
use axum::extract::{Path, Query, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use pitwall_core::accounts::probe::CheckError;
use pitwall_core::accounts::{Account, JiraKind, Secret, SecretError};
use pitwall_core::jira::JiraHttp;
use pitwall_core::jira::workspace::ops::{self, FIELDS_TTL, FieldsCache, OpError, TtlCache};
use pitwall_core::jira::workspace::{Filter, Part, is_issue_key};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use uuid::Uuid;

use super::AppState;

/// 쓰기 요청 본문 상한.
pub const MAX_WRITE_BODY: usize = 64 * 1024;
/// 내 id 캐시 시간.
const ME_TTL: Duration = Duration::from_secs(30 * 60);

pub struct JiraWorkspace {
    http: Arc<dyn JiraHttp>,
    fields: FieldsCache,
    filters: TtlCache<Vec<Filter>>,
    me: TtlCache<Vec<String>>,
}

/// 테스트 빌드 기본값: 외부 요청을 하지 않는다.
struct NoJira;
impl JiraHttp for NoJira {
    fn get(&self, _: &Account, _: &Secret, _: &str) -> Result<Value, CheckError> {
        Err(CheckError::Unreachable)
    }
}

impl JiraWorkspace {
    pub fn new(http: Arc<dyn JiraHttp>) -> Self {
        JiraWorkspace {
            http,
            fields: FieldsCache::default(),
            filters: TtlCache::new(FIELDS_TTL),
            me: TtlCache::new(ME_TTL),
        }
    }

    pub fn system() -> Self {
        JiraWorkspace::new(Arc::new(pitwall_core::jira::UreqJira))
    }

    pub fn for_tests() -> Self {
        JiraWorkspace::new(Arc::new(NoJira))
    }

    /// 내 id들(캐시, 없으면 `/myself` 한 번). 블로킹.
    fn my_ids(&self, account: &Account, secret: &Secret) -> Result<Vec<String>, OpError> {
        if let Some(ids) = self.me.get(account.id, Instant::now()) {
            return Ok(ids);
        }
        let ids = ops::my_ids(self.http.as_ref(), account, secret)?;
        self.me.put(account.id, ids.clone(), Instant::now());
        Ok(ids)
    }
}

// ---- 오류 ----

fn error(status: StatusCode, code: &str) -> Response {
    (status, Json(json!({ "error": code }))).into_response()
}

fn op_error(route: &'static str, e: OpError) -> Response {
    // 경로 이름과 코드만 남긴다(JQL·본문·키 없음).
    tracing::info!(route, error = e.code(), "jira workspace request failed");
    match e {
        OpError::Invalid(code) => error(StatusCode::BAD_REQUEST, code),
        OpError::Jql(msg) if msg.as_str().is_empty() => error(StatusCode::BAD_REQUEST, "jql"),
        OpError::Jql(msg) => (
            StatusCode::BAD_REQUEST,
            Json(json!({ "error": "jql", "message": msg.as_str() })),
        )
            .into_response(),
        OpError::NeedsScreen => error(StatusCode::UNPROCESSABLE_ENTITY, "needs_screen"),
        OpError::UnknownResult => error(StatusCode::GATEWAY_TIMEOUT, "unknown_result"),
        OpError::Jira(CheckError::Unauthorized) => error(StatusCode::UNAUTHORIZED, "unauthorized"),
        OpError::Jira(CheckError::NotFound) => error(StatusCode::NOT_FOUND, "not_found"),
        OpError::Jira(e) => error(StatusCode::BAD_GATEWAY, e.code()),
    }
}

// ---- 공통 흐름 ----

/// 사이트를 찾고 토큰을 읽고 permit을 얻어 `f`를 블로킹 스레드에서 부른다.
async fn run<T, F>(
    st: &AppState,
    route: &'static str,
    site: &str,
    key: Option<&str>,
    f: F,
) -> Result<T, Box<Response>>
where
    T: Send + 'static,
    F: FnOnce(&JiraWorkspace, &Account, &Secret) -> Result<T, OpError> + Send + 'static,
{
    let Ok(id) = Uuid::parse_str(site) else {
        return Err(Box::new(error(StatusCode::NOT_FOUND, "not_found")));
    };
    let Some((account, secret)) = st.accounts.jira_site(id).await else {
        return Err(Box::new(error(StatusCode::NOT_FOUND, "not_found")));
    };
    if key.is_some_and(|k| !is_issue_key(k)) {
        return Err(Box::new(error(StatusCode::BAD_REQUEST, "bad_request")));
    }
    let secret = match secret {
        Ok(Some(s)) => s,
        Ok(None) => return Err(Box::new(error(StatusCode::UNAUTHORIZED, "unauthorized"))),
        Err(SecretError::Unsupported) => {
            return Err(Box::new(error(StatusCode::BAD_GATEWAY, "unsupported_os")));
        }
        Err(SecretError::Store) => return Err(Box::new(error(StatusCode::BAD_GATEWAY, "other"))),
    };
    let Ok(permit) = st.accounts.gate().acquire_owned().await else {
        return Err(Box::new(error(StatusCode::BAD_GATEWAY, "other")));
    };
    let ws = st.jira_ws.clone();
    let joined = tokio::task::spawn_blocking(move || {
        let _permit = permit;
        f(&ws, &account, &secret)
    })
    .await;
    match joined {
        Ok(Ok(v)) => Ok(v),
        Ok(Err(e)) => Err(Box::new(op_error(route, e))),
        Err(_) => Err(Box::new(error(StatusCode::BAD_GATEWAY, "other"))),
    }
}

fn ok_json<T: Serialize>(r: Result<T, Box<Response>>) -> Response {
    match r {
        Ok(v) => Json(v).into_response(),
        Err(resp) => *resp,
    }
}

// ---- 핸들러 ----

#[derive(Serialize)]
struct SiteJson {
    site_id: Uuid,
    #[serde(skip_serializing_if = "Option::is_none")]
    label: Option<String>,
    kind: JiraKind,
    base_url: String,
    me: Value,
}

/// `GET /api/jira/sites`: 확인된 Jira 사이트와 내 id·이름. 외부 요청 없음.
pub async fn sites(State(st): State<AppState>) -> Response {
    let list: Vec<SiteJson> = st
        .accounts
        .jira_accounts()
        .into_iter()
        .map(|a| {
            let login = a.login.clone().unwrap_or_default();
            let name = a.display_name.clone().unwrap_or_else(|| login.clone());
            SiteJson {
                site_id: a.id,
                label: a.label.clone(),
                kind: a.kind.unwrap_or(JiraKind::Server),
                base_url: a.base_url.clone(),
                me: json!({ "id": login, "name": name }),
            }
        })
        .collect();
    Json(list).into_response()
}

#[derive(Debug, Default, Deserialize)]
pub struct FieldsQuery {
    #[serde(default)]
    refresh: Option<String>,
}

/// `GET /api/jira/{site}/fields`: 값 목록(30분 캐시, `?refresh=1`이면 다시 받는다).
pub async fn fields(
    State(st): State<AppState>,
    Path(site): Path<String>,
    Query(q): Query<FieldsQuery>,
) -> Response {
    let refresh = q.refresh.as_deref() == Some("1");
    let r = run(&st, "fields", &site, None, move |ws, a, s| {
        if !refresh && let Some(f) = ws.fields.get(a.id, Instant::now()) {
            return Ok(f);
        }
        let f = ops::fields(ws.http.as_ref(), a, s)?;
        ws.fields.put(a.id, f.clone(), Instant::now());
        Ok(f)
    })
    .await;
    ok_json(r)
}

/// `GET /api/jira/{site}/filters`: 즐겨찾기 필터(30분 캐시).
pub async fn filters(State(st): State<AppState>, Path(site): Path<String>) -> Response {
    let r = run(&st, "filters", &site, None, |ws, a, s| {
        if let Some(f) = ws.filters.get(a.id, Instant::now()) {
            return Ok(f);
        }
        let f = ops::favourite_filters(ws.http.as_ref(), a, s)?;
        ws.filters.put(a.id, f.clone(), Instant::now());
        Ok(f)
    })
    .await;
    ok_json(r)
}

/// `GET /api/jira/{site}/counts`.
pub async fn counts(State(st): State<AppState>, Path(site): Path<String>) -> Response {
    let r = run(&st, "counts", &site, None, |ws, a, s| {
        ops::counts(ws.http.as_ref(), a, s)
    })
    .await;
    ok_json(r)
}

/// `GET /api/jira/{site}/mentions`: "나를 멘션" 목록(최대 20).
pub async fn mentions(State(st): State<AppState>, Path(site): Path<String>) -> Response {
    let r = run(&st, "mentions", &site, None, |ws, a, s| {
        let me = ws.my_ids(a, s)?;
        ops::mentions(ws.http.as_ref(), a, s, &me)
    })
    .await;
    ok_json(r.map(|issues| json!({ "issues": issues })))
}

#[derive(Deserialize)]
pub struct SearchBody {
    jql: String,
    #[serde(default)]
    page_token: Option<String>,
    #[serde(default)]
    max: Option<u32>,
}

/// `POST /api/jira/{site}/search`.
pub async fn search(
    State(st): State<AppState>,
    Path(site): Path<String>,
    Json(body): Json<SearchBody>,
) -> Response {
    // 요청을 보내기 전에 길이를 본다(계정·토큰보다 먼저 걸러도 된다).
    if let Err(e) = ops::check_jql(&body.jql) {
        return op_error("search", e);
    }
    let r = run(&st, "search", &site, None, move |ws, a, s| {
        ops::search(
            ws.http.as_ref(),
            a,
            s,
            &body.jql,
            body.page_token.as_deref(),
            body.max.unwrap_or(ops_max()),
        )
    })
    .await;
    ok_json(r)
}

fn ops_max() -> u32 {
    pitwall_core::jira::workspace::MAX_PAGE
}

/// `GET /api/jira/{site}/issues/{key}`.
pub async fn issue(
    State(st): State<AppState>,
    Path((site, key)): Path<(String, String)>,
) -> Response {
    let k = key.clone();
    let r = run(&st, "issue", &site, Some(&key), move |ws, a, s| {
        let me = ws.my_ids(a, s)?;
        ops::issue_detail(ws.http.as_ref(), a, s, &k, &me)
    })
    .await;
    ok_json(r)
}

/// `GET /api/jira/{site}/issues/{key}/transitions`.
pub async fn transitions(
    State(st): State<AppState>,
    Path((site, key)): Path<(String, String)>,
) -> Response {
    let k = key.clone();
    let r = run(&st, "transitions", &site, Some(&key), move |ws, a, s| {
        ops::transitions(ws.http.as_ref(), a, s, &k)
    })
    .await;
    ok_json(r)
}

#[derive(Deserialize)]
pub struct TransitionBody {
    id: String,
}

/// `POST /api/jira/{site}/issues/{key}/transitions`: **쓰기**. 한 번만 보낸다.
pub async fn do_transition(
    State(st): State<AppState>,
    Path((site, key)): Path<(String, String)>,
    Json(body): Json<TransitionBody>,
) -> Response {
    let k = key.clone();
    let r = run(&st, "do_transition", &site, Some(&key), move |ws, a, s| {
        ops::do_transition(ws.http.as_ref(), a, s, &k, &body.id)
    })
    .await;
    match r {
        Ok(()) => {
            tracing::info!(issue = %key, "jira transition sent");
            StatusCode::NO_CONTENT.into_response()
        }
        Err(resp) => *resp,
    }
}

#[derive(Deserialize)]
pub struct CommentBody {
    parts: Vec<Part>,
}

/// `POST /api/jira/{site}/issues/{key}/comments`: **쓰기**. 한 번만 보낸다. 본문은 로그에 남기지 않는다.
pub async fn add_comment(
    State(st): State<AppState>,
    Path((site, key)): Path<(String, String)>,
    Json(body): Json<CommentBody>,
) -> Response {
    let k = key.clone();
    let r = run(&st, "add_comment", &site, Some(&key), move |ws, a, s| {
        ops::add_comment(ws.http.as_ref(), a, s, &k, &body.parts)
    })
    .await;
    match r {
        Ok(id) => {
            tracing::info!(issue = %key, "jira comment sent");
            (StatusCode::CREATED, Json(json!({ "id": id }))).into_response()
        }
        Err(resp) => *resp,
    }
}

#[derive(Debug, Default, Deserialize)]
pub struct UsersQuery {
    #[serde(default)]
    issue: String,
    #[serde(default)]
    q: String,
}

/// `GET /api/jira/{site}/users?issue=<key>&q=<글자>`: 멘션 후보 최대 10명. `q`가 비면 요청하지 않는다.
pub async fn users(
    State(st): State<AppState>,
    Path(site): Path<String>,
    Query(q): Query<UsersQuery>,
) -> Response {
    let key = q.issue.clone();
    let r = run(&st, "users", &site, Some(&key), move |ws, a, s| {
        ops::users(ws.http.as_ref(), a, s, &q.issue, &q.q)
    })
    .await;
    ok_json(r)
}

#[cfg(test)]
mod tests {
    use std::sync::Mutex;
    use std::sync::atomic::{AtomicUsize, Ordering};

    use axum::body::Body;
    use axum::http::{Request, header};
    use pitwall_core::accounts::Provider;
    use pitwall_core::accounts::probe::ErrorText;
    use tower::ServiceExt;

    use super::*;

    /// 경로 일부로 GET 응답을 고르고, POST는 정해 둔 결과를 돌려주는 가짜 Jira. 요청을 센다.
    #[derive(Default)]
    struct Fake {
        gets: Mutex<Vec<(&'static str, Result<Value, CheckError>)>>,
        post_reply: Mutex<Option<Result<(u16, Value), CheckError>>>,
        calls: Mutex<Vec<String>>,
        posts: AtomicUsize,
        bodies: Mutex<Vec<Value>>,
    }

    impl JiraHttp for Fake {
        fn get(&self, _: &Account, _: &Secret, path: &str) -> Result<Value, CheckError> {
            self.calls.lock().unwrap().push(format!("GET {path}"));
            for (p, r) in self.gets.lock().unwrap().iter() {
                if path.contains(p) {
                    return r.clone();
                }
            }
            Ok(json!({}))
        }

        fn post(
            &self,
            _: &Account,
            _: &Secret,
            path: &str,
            body: &Value,
        ) -> Result<(u16, Value), CheckError> {
            self.posts.fetch_add(1, Ordering::SeqCst);
            self.calls.lock().unwrap().push(format!("POST {path}"));
            self.bodies.lock().unwrap().push(body.clone());
            self.post_reply
                .lock()
                .unwrap()
                .clone()
                .unwrap_or(Ok((204, Value::Null)))
        }
    }

    struct Fixture {
        st: AppState,
        fake: Arc<Fake>,
        site: Uuid,
        _dir: tempfile::TempDir,
    }

    async fn fixture(kind: JiraKind) -> Fixture {
        let dir = tempfile::tempdir().unwrap();
        let board = Arc::new(
            pitwall_core::session::registry::Board::load(dir.path().join("config.toml")).unwrap(),
        );
        let launcher = pitwall_core::launch::Launcher::with_program(board.clone(), "cmd");
        let mut st = AppState::new(board, launcher, "t".into(), 7311);
        let fake = Arc::new(Fake::default());
        st.jira_ws = Arc::new(JiraWorkspace::new(fake.clone()));
        let site = Uuid::new_v4();
        st.accounts.insert_for_tests(
            Account {
                id: site,
                provider: Provider::Jira,
                kind: Some(kind),
                base_url: "https://jira.corp".into(),
                email: Some("me@corp".into()),
                label: Some("회사".into()),
                allow_insecure: false,
                login: Some("me".into()),
                display_name: Some("Me".into()),
                verified_at: None,
            },
            Secret::new("jira-token".into()),
        );
        Fixture {
            st,
            fake,
            site,
            _dir: dir,
        }
    }

    async fn call(
        f: &Fixture,
        method: &str,
        uri: &str,
        body: Option<String>,
        auth: bool,
    ) -> (StatusCode, Value) {
        let mut r = Request::builder()
            .method(method)
            .uri(uri)
            .header(header::HOST, "127.0.0.1:7311");
        if auth {
            r = r.header(header::AUTHORIZATION, "Bearer t");
        }
        let b = match body {
            Some(text) => {
                r = r.header(header::CONTENT_TYPE, "application/json");
                Body::from(text)
            }
            None => Body::empty(),
        };
        let res = super::super::router(f.st.clone())
            .oneshot(r.body(b).unwrap())
            .await
            .unwrap();
        let status = res.status();
        let bytes = axum::body::to_bytes(res.into_body(), usize::MAX)
            .await
            .unwrap();
        (
            status,
            serde_json::from_slice(&bytes).unwrap_or(Value::Null),
        )
    }

    async fn get(f: &Fixture, uri: &str) -> (StatusCode, Value) {
        call(f, "GET", uri, None, true).await
    }

    async fn post(f: &Fixture, uri: &str, body: Value) -> (StatusCode, Value) {
        call(f, "POST", uri, Some(body.to_string()), true).await
    }

    fn issue(key: &str) -> Value {
        json!({ "key": key, "fields": { "summary": "s", "status": { "name": "To Do", "statusCategory": { "key": "new" } }, "updated": "2026-12-02T00:00:00.000+0000" } })
    }

    #[tokio::test]
    async fn routes_require_token() {
        let f = fixture(JiraKind::Cloud).await;
        let site = f.site;
        for (m, uri) in [
            ("GET", "/api/jira/sites".to_owned()),
            ("GET", format!("/api/jira/{site}/fields")),
            ("POST", format!("/api/jira/{site}/search")),
            ("POST", format!("/api/jira/{site}/issues/PW-1/comments")),
            ("POST", format!("/api/jira/{site}/issues/PW-1/transitions")),
        ] {
            let (s, _) = call(&f, m, &uri, Some("{}".into()), false).await;
            assert_eq!(s, StatusCode::UNAUTHORIZED, "{m} {uri}");
        }
        assert!(f.fake.calls.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn sites_lists_verified_jira_without_requests() {
        let f = fixture(JiraKind::Cloud).await;
        let (s, v) = get(&f, "/api/jira/sites").await;
        assert_eq!(s, StatusCode::OK);
        assert_eq!(
            v,
            json!([{ "site_id": f.site, "label": "회사", "kind": "cloud", "base_url": "https://jira.corp", "me": { "id": "me", "name": "Me" } }])
        );
        assert!(f.fake.calls.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn bad_key_400_and_unknown_site_404() {
        let f = fixture(JiraKind::Server).await;
        let site = f.site;
        for uri in [
            format!("/api/jira/{site}/issues/pw-1"),
            format!("/api/jira/{site}/issues/PW-1x/transitions"),
            format!("/api/jira/{site}/users?issue=PW&q=kim"),
        ] {
            let (s, v) = get(&f, &uri).await;
            assert_eq!(
                (s, v),
                (StatusCode::BAD_REQUEST, json!({ "error": "bad_request" })),
                "{uri}"
            );
        }
        let (s, v) = post(
            &f,
            &format!("/api/jira/{site}/issues/PW-1%2F..%2Fx/comments"),
            json!({ "parts": [{ "text": "x" }] }),
        )
        .await;
        assert_eq!(
            (s, v["error"].clone()),
            (StatusCode::BAD_REQUEST, json!("bad_request"))
        );
        for uri in [
            format!("/api/jira/{}/fields", Uuid::new_v4()),
            "/api/jira/not-a-uuid/fields".to_owned(),
        ] {
            let (s, v) = get(&f, &uri).await;
            assert_eq!(
                (s, v),
                (StatusCode::NOT_FOUND, json!({ "error": "not_found" })),
                "{uri}"
            );
        }
        assert!(f.fake.calls.lock().unwrap().is_empty());
        assert_eq!(f.fake.posts.load(Ordering::SeqCst), 0);
    }

    #[tokio::test]
    async fn jql_limits_and_jira_400_message() {
        let f = fixture(JiraKind::Cloud).await;
        let uri = format!("/api/jira/{}/search", f.site);
        let (s, v) = post(&f, &uri, json!({ "jql": "a".repeat(4001) })).await;
        assert_eq!((s, v), (StatusCode::BAD_REQUEST, json!({ "error": "jql" })));
        assert!(f.fake.calls.lock().unwrap().is_empty());
        f.fake.gets.lock().unwrap().push((
            "/search/jql",
            Err(CheckError::BadRequest(ErrorText::new(
                "Field 'foo' does not exist.",
            ))),
        ));
        let (s, v) = post(&f, &uri, json!({ "jql": "foo = 1" })).await;
        assert_eq!(
            (s, v),
            (
                StatusCode::BAD_REQUEST,
                json!({ "error": "jql", "message": "Field 'foo' does not exist." })
            )
        );
    }

    #[tokio::test]
    async fn write_body_over_64k_is_413() {
        let f = fixture(JiraKind::Cloud).await;
        let big = json!({ "parts": [{ "text": "a".repeat(MAX_WRITE_BODY) }] }).to_string();
        let (s, _) = call(
            &f,
            "POST",
            &format!("/api/jira/{}/issues/PW-1/comments", f.site),
            Some(big),
            true,
        )
        .await;
        assert_eq!(s, StatusCode::PAYLOAD_TOO_LARGE);
        let big = json!({ "jql": "a".repeat(MAX_WRITE_BODY) }).to_string();
        let (s, _) = call(
            &f,
            "POST",
            &format!("/api/jira/{}/search", f.site),
            Some(big),
            true,
        )
        .await;
        assert_eq!(s, StatusCode::PAYLOAD_TOO_LARGE);
        assert_eq!(f.fake.posts.load(Ordering::SeqCst), 0);
    }

    #[tokio::test]
    async fn search_transition_comment_end_to_end() {
        let f = fixture(JiraKind::Server).await;
        let site = f.site;
        f.fake.gets.lock().unwrap().push((
            "/rest/api/2/search?",
            Ok(json!({ "startAt": 0, "total": 2, "issues": [issue("PW-1")] })),
        ));
        let (s, v) = post(
            &f,
            &format!("/api/jira/{site}/search"),
            json!({ "jql": "project = PW", "max": 1 }),
        )
        .await;
        assert_eq!(s, StatusCode::OK);
        assert_eq!(v["issues"][0]["key"], "PW-1");
        assert_eq!(v["next_page_token"], "1");
        assert_eq!(v["total"], 2);

        // 전환: 204, 그다음 400 → 422 needs_screen.
        let uri = format!("/api/jira/{site}/issues/PW-1/transitions");
        let (s, _) = post(&f, &uri, json!({ "id": "21" })).await;
        assert_eq!(s, StatusCode::NO_CONTENT);
        *f.fake.post_reply.lock().unwrap() =
            Some(Err(CheckError::BadRequest(ErrorText::new("x is required"))));
        let (s, v) = post(&f, &uri, json!({ "id": "41" })).await;
        assert_eq!(
            (s, v),
            (
                StatusCode::UNPROCESSABLE_ENTITY,
                json!({ "error": "needs_screen" })
            )
        );

        // 댓글: 201 { id }, 멘션은 Server 표기.
        *f.fake.post_reply.lock().unwrap() = Some(Ok((201, json!({ "id": "10002" }))));
        let uri = format!("/api/jira/{site}/issues/PW-1/comments");
        let (s, v) = post(
            &f,
            &uri,
            json!({ "parts": [{ "text": "봐 주세요 " }, { "mention": { "id": "kim", "name": "Kim" } }] }),
        )
        .await;
        assert_eq!((s, v), (StatusCode::CREATED, json!({ "id": "10002" })));
        assert_eq!(
            f.fake.bodies.lock().unwrap().last().unwrap(),
            &json!({ "body": "봐 주세요 [~kim]" })
        );

        // 결과 모름: 504, POST는 그 한 번뿐.
        *f.fake.post_reply.lock().unwrap() = Some(Err(CheckError::UnknownResult));
        let before = f.fake.posts.load(Ordering::SeqCst);
        let (s, v) = post(&f, &uri, json!({ "parts": [{ "text": "x" }] })).await;
        assert_eq!(
            (s, v),
            (
                StatusCode::GATEWAY_TIMEOUT,
                json!({ "error": "unknown_result" })
            )
        );
        assert_eq!(f.fake.posts.load(Ordering::SeqCst), before + 1);

        // 잘못된 조각(나쁜 mention id)은 보내지 않는다.
        let (s, _) = post(
            &f,
            &uri,
            json!({ "parts": [{ "mention": { "id": "a]b", "name": "x" } }] }),
        )
        .await;
        assert_eq!(s, StatusCode::BAD_REQUEST);
        assert_eq!(f.fake.posts.load(Ordering::SeqCst), before + 1);
    }

    #[tokio::test]
    async fn detail_users_fields_cache_and_errors() {
        let f = fixture(JiraKind::Cloud).await;
        let site = f.site;
        f.fake.gets.lock().unwrap().extend([
            ("/myself", Ok(json!({ "accountId": "me", "displayName": "Me" }))),
            ("/comment?", Ok(json!({ "total": 1, "comments": [{ "id": "5", "author": { "accountId": "a2" }, "body": "[~accountid:me] hi", "renderedBody": "<p>@Me hi</p>" }] }))),
            ("/issue/PW-1?", Ok(issue("PW-1"))),
            ("/user/viewissue/search", Ok(json!([{ "accountId": "a2", "displayName": "Kim" }]))),
            ("/status", Ok(json!([]))),
        ]);
        let (s, v) = get(&f, &format!("/api/jira/{site}/issues/PW-1")).await;
        assert_eq!(s, StatusCode::OK);
        assert_eq!(v["comments"][0]["mentions_me"], true);
        assert_eq!(v["comments"][0]["text"], "@Me hi");
        // 두 번째 상세는 내 id를 다시 묻지 않는다.
        get(&f, &format!("/api/jira/{site}/issues/PW-1")).await;
        let myself = f
            .fake
            .calls
            .lock()
            .unwrap()
            .iter()
            .filter(|c| c.contains("/myself"))
            .count();
        assert_eq!(myself, 1);

        let (s, v) = get(&f, &format!("/api/jira/{site}/users?issue=PW-1&q=ki")).await;
        assert_eq!(
            (s, v),
            (StatusCode::OK, json!([{ "id": "a2", "name": "Kim" }]))
        );
        let n = f.fake.calls.lock().unwrap().len();
        let (s, v) = get(&f, &format!("/api/jira/{site}/users?issue=PW-1&q=")).await;
        assert_eq!((s, v), (StatusCode::OK, json!([])));
        assert_eq!(f.fake.calls.lock().unwrap().len(), n, "빈 q는 요청 없음");

        // 값 목록: 두 번째는 캐시, refresh=1이면 다시.
        let count = |f: &Fixture| {
            f.fake
                .calls
                .lock()
                .unwrap()
                .iter()
                .filter(|c| c.contains("/issuetype"))
                .count()
        };
        get(&f, &format!("/api/jira/{site}/fields")).await;
        get(&f, &format!("/api/jira/{site}/fields")).await;
        assert_eq!(count(&f), 1);
        let (s, v) = get(&f, &format!("/api/jira/{site}/fields?refresh=1")).await;
        assert_eq!(count(&f), 2);
        assert_eq!(s, StatusCode::OK);
        assert_eq!(
            v,
            json!({ "projects": [], "statuses": [], "issue_types": [], "priorities": [] })
        );

        // Jira 오류 코드.
        f.fake
            .gets
            .lock()
            .unwrap()
            .insert(0, ("/transitions", Err(CheckError::Unauthorized)));
        let (s, v) = get(&f, &format!("/api/jira/{site}/issues/PW-1/transitions")).await;
        assert_eq!(
            (s, v),
            (StatusCode::UNAUTHORIZED, json!({ "error": "unauthorized" }))
        );
        f.fake
            .gets
            .lock()
            .unwrap()
            .insert(0, ("/filter/favourite", Err(CheckError::Unreachable)));
        let (s, v) = get(&f, &format!("/api/jira/{site}/filters")).await;
        assert_eq!(
            (s, v),
            (StatusCode::BAD_GATEWAY, json!({ "error": "unreachable" }))
        );
        let (s, v) = get(&f, &format!("/api/jira/{site}/counts")).await;
        assert_eq!(
            (s, v),
            (StatusCode::OK, json!({})),
            "Cloud 개수는 [확인 필요]라 숨긴다"
        );
    }

    /// tracing 출력을 모으는 쓰개.
    #[derive(Clone, Default)]
    struct Capture(Arc<Mutex<Vec<u8>>>);
    impl std::io::Write for Capture {
        fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
            self.0.lock().unwrap().extend_from_slice(buf);
            Ok(buf.len())
        }
        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }
    impl<'a> tracing_subscriber::fmt::MakeWriter<'a> for Capture {
        type Writer = Capture;
        fn make_writer(&'a self) -> Capture {
            self.clone()
        }
    }

    #[test]
    fn logs_have_no_comment_text_jql_or_token() {
        let cap = Capture::default();
        let sub = tracing_subscriber::fmt()
            .with_max_level(tracing::Level::TRACE)
            .with_writer(cap.clone())
            .with_ansi(false)
            .finish();
        let _guard = tracing::subscriber::set_default(sub);
        // 다른 테스트가 구독자 없이 먼저 지나간 로그 지점은 "안 봄"으로 캐시돼 있다. 다시 계산한다.
        tracing::callsite::rebuild_interest_cache();
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        rt.block_on(async {
            let f = fixture(JiraKind::Cloud).await;
            let site = f.site;
            *f.fake.post_reply.lock().unwrap() = Some(Ok((201, json!({ "id": "1" }))));
            post(
                &f,
                &format!("/api/jira/{site}/issues/PW-1/comments"),
                json!({ "parts": [{ "text": "비밀댓글본문" }] }),
            )
            .await;
            *f.fake.post_reply.lock().unwrap() = Some(Err(CheckError::UnknownResult));
            post(
                &f,
                &format!("/api/jira/{site}/issues/PW-1/comments"),
                json!({ "parts": [{ "text": "비밀댓글본문" }] }),
            )
            .await;
            f.fake.gets.lock().unwrap().push((
                "/search",
                Err(CheckError::BadRequest(ErrorText::new("bad secretfield"))),
            ));
            post(
                &f,
                &format!("/api/jira/{site}/search"),
                json!({ "jql": "secretfield = 1" }),
            )
            .await;
            tracing::info!("capture-check");
        });
        let text = String::from_utf8(cap.0.lock().unwrap().clone()).unwrap();
        // 다른 테스트와 같이 돌면 공유 로그 지점의 관심 캐시가 경합해 몇 줄은 빠질 수 있다.
        // 이 테스트만의 지점으로 모으기가 동작하는지만 확인하고, 비밀이 없는지를 본다.
        assert!(
            text.contains("capture-check"),
            "로그가 실제로 모였다: {text}"
        );
        for secret in ["비밀댓글본문", "secretfield", "jira-token"] {
            assert!(!text.contains(secret), "{secret} in logs: {text}");
        }
    }
}
