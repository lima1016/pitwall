//! Jira 작업 공간 연산 (spec 5.7). 모두 블로킹이다. 서버가 `spawn_blocking`에서 부른다.
//!
//! 쓰기는 [`do_transition`]과 [`add_comment`] 둘뿐이고, 각각 POST를 정확히 한 번 보낸다.
//! 결과를 모르면(시간 초과·연결 끊김) [`OpError::UnknownResult`]를 돌려주고 다시 보내지 않는다.

use std::collections::HashMap;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use uuid::Uuid;

use super::{
    Counts, Fields, Filter, IssueDetail, IssueRow, MAX_JQL, MAX_PAGE, MAX_USERS, Part, SearchPage,
    Transition, User, build_comment, is_issue_key, items, parse_detail, parse_filters,
    parse_id_names, parse_projects, parse_rows, parse_search, parse_statuses, parse_transitions,
    parse_users,
};
use crate::accounts::probe::{CheckError, ErrorText};
use crate::accounts::{Account, Secret};
use crate::jira::{JiraHttp, encode, is_cloud, is_me, mentions_me};

/// 목록 줄에 받는 필드.
pub const ROW_FIELDS: &str = "summary,status,priority,issuetype,assignee,reporter,updated,duedate";
/// 상세에 받는 필드.
pub const DETAIL_FIELDS: &str =
    "summary,status,priority,issuetype,assignee,reporter,updated,duedate,description,parent";
/// 값 목록 캐시 시간.
pub const FIELDS_TTL: Duration = Duration::from_secs(30 * 60);
/// Cloud 프로젝트 목록 상한.
pub const MAX_PROJECTS: usize = 1000;
/// "나를 멘션" 후보 이슈 수와 이슈마다 읽는 댓글 수.
pub const MENTION_CANDIDATES: u32 = 20;
pub const MENTION_COMMENTS: u32 = 10;
/// 사람 검색어 최대 글자 수.
pub const MAX_USER_QUERY: usize = 100;

/// 작업 공간 연산 실패. 서버가 7.3 코드와 HTTP 상태로 바꾼다.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum OpError {
    /// 입력이 틀렸다. `"jql"`(길이·빈 값) 또는 `"bad_request"`(키·토큰·조각·id).
    Invalid(&'static str),
    /// Jira가 JQL을 거절했다(400). 문구 첫 줄.
    Jql(ErrorText),
    /// 상태 전환에 화면(필수 입력)이 있다(400). 브라우저로 보낸다.
    NeedsScreen,
    /// 쓰기를 보냈지만 답을 못 받았다. 다시 보내지 않는다.
    UnknownResult,
    /// 그 밖의 Jira·연결 오류.
    Jira(CheckError),
}

impl From<CheckError> for OpError {
    fn from(e: CheckError) -> Self {
        match e {
            CheckError::UnknownResult => OpError::UnknownResult,
            e => OpError::Jira(e),
        }
    }
}

impl OpError {
    /// API 오류 코드 (DESIGN.md 7.3, spec 5.7).
    pub fn code(&self) -> &'static str {
        match self {
            OpError::Invalid(c) => c,
            OpError::Jql(_) => "jql",
            OpError::NeedsScreen => "needs_screen",
            OpError::UnknownResult => "unknown_result",
            OpError::Jira(e) => e.code(),
        }
    }
}

fn check_key(key: &str) -> Result<(), OpError> {
    if is_issue_key(key) {
        Ok(())
    } else {
        Err(OpError::Invalid("bad_request"))
    }
}

/// JQL 검사: 비어 있지 않고 [`MAX_JQL`]자 이하.
pub fn check_jql(jql: &str) -> Result<(), OpError> {
    if jql.trim().is_empty() || jql.chars().count() > MAX_JQL {
        Err(OpError::Invalid("jql"))
    } else {
        Ok(())
    }
}

fn search_base(account: &Account) -> &'static str {
    if is_cloud(account) {
        "/rest/api/2/search/jql"
    } else {
        "/rest/api/2/search"
    }
}

/// "나"를 가리킬 수 있는 id들(`/myself` 한 번). 서버가 사이트마다 캐시한다.
pub fn my_ids(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
) -> Result<Vec<String>, OpError> {
    Ok(crate::jira::my_ids(http, account, secret)?)
}

/// JQL 검색 한 페이지. Cloud는 `nextPageToken`, Server/DC는 `startAt`(숫자 문자열 토큰).
pub fn search(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
    jql: &str,
    page_token: Option<&str>,
    max: u32,
) -> Result<SearchPage, OpError> {
    check_jql(jql)?;
    let cloud = is_cloud(account);
    let max = max.clamp(1, MAX_PAGE);
    let mut path = format!(
        "{}?jql={}&fields={}&maxResults={max}",
        search_base(account),
        encode(jql),
        encode(ROW_FIELDS)
    );
    match page_token.filter(|t| !t.is_empty()) {
        None if !cloud => path.push_str("&startAt=0"),
        None => {}
        Some(t) if cloud => {
            if t.len() > 2048 {
                return Err(OpError::Invalid("bad_request"));
            }
            path.push_str(&format!("&nextPageToken={}", encode(t)));
        }
        Some(t) => {
            let start: u32 = t.parse().map_err(|_| OpError::Invalid("bad_request"))?;
            path.push_str(&format!("&startAt={start}"));
        }
    }
    match http.get(account, secret, &path) {
        Ok(res) => Ok(parse_search(&res, cloud)),
        Err(CheckError::BadRequest(msg)) => Err(OpError::Jql(msg)),
        Err(e) => Err(e.into()),
    }
}

/// 이슈 상세: 이슈 하나 + 최근 댓글 20개. `me`는 [`my_ids`] 결과.
pub fn issue_detail(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
    key: &str,
    me: &[String],
) -> Result<IssueDetail, OpError> {
    check_key(key)?;
    let cloud = is_cloud(account);
    let issue = http.get(
        account,
        secret,
        &format!(
            "/rest/api/2/issue/{key}?fields={}&expand=renderedFields",
            encode(DETAIL_FIELDS)
        ),
    )?;
    let comments = http.get(
        account,
        secret,
        &format!(
            "/rest/api/2/issue/{key}/comment?orderBy=-created&maxResults={}&expand=renderedBody",
            super::DETAIL_COMMENTS
        ),
    )?;
    parse_detail(&issue, &comments, cloud, me).ok_or(OpError::Jira(CheckError::Other(200)))
}

/// 가능한 상태 전환.
pub fn transitions(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
    key: &str,
) -> Result<Vec<Transition>, OpError> {
    check_key(key)?;
    let res = http.get(
        account,
        secret,
        &format!("/rest/api/2/issue/{key}/transitions"),
    )?;
    Ok(parse_transitions(&res))
}

fn is_transition_id(id: &str) -> bool {
    !id.is_empty() && id.len() <= 64 && id.bytes().all(|b| b.is_ascii_alphanumeric())
}

/// **쓰기.** 상태를 바꾼다. POST 한 번. Jira 400이면 [`OpError::NeedsScreen`].
pub fn do_transition(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
    key: &str,
    id: &str,
) -> Result<(), OpError> {
    check_key(key)?;
    if !is_transition_id(id) {
        return Err(OpError::Invalid("bad_request"));
    }
    match http.post(
        account,
        secret,
        &format!("/rest/api/2/issue/{key}/transitions"),
        &json!({ "transition": { "id": id } }),
    ) {
        Ok(_) => Ok(()),
        Err(CheckError::BadRequest(_)) => Err(OpError::NeedsScreen),
        Err(e) => Err(e.into()),
    }
}

/// **쓰기.** 댓글을 단다. POST 한 번. 201이면 새 댓글 id(못 읽으면 빈 글자).
pub fn add_comment(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
    key: &str,
    parts: &[Part],
) -> Result<String, OpError> {
    check_key(key)?;
    let body =
        build_comment(parts, is_cloud(account)).map_err(|_| OpError::Invalid("bad_request"))?;
    let (_, res) = http.post(
        account,
        secret,
        &format!("/rest/api/2/issue/{key}/comment"),
        &json!({ "body": body }),
    )?;
    Ok(match res.get("id") {
        Some(Value::String(s)) => s.clone(),
        Some(Value::Number(n)) => n.to_string(),
        _ => String::new(),
    })
}

/// 그 이슈를 볼 수 있는 사람 중 `q`로 찾은 최대 10명. `q`가 비면 요청하지 않는다.
pub fn users(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
    key: &str,
    q: &str,
) -> Result<Vec<User>, OpError> {
    check_key(key)?;
    let q = q.trim();
    if q.is_empty() {
        return Ok(Vec::new());
    }
    if q.chars().count() > MAX_USER_QUERY {
        return Err(OpError::Invalid("bad_request"));
    }
    let cloud = is_cloud(account);
    let param = if cloud { "query" } else { "username" };
    let res = http.get(
        account,
        secret,
        &format!(
            "/rest/api/2/user/viewissue/search?issueKey={key}&{param}={}&maxResults={MAX_USERS}",
            encode(q)
        ),
    )?;
    Ok(parse_users(&res, cloud))
}

/// Jira 즐겨찾기 필터.
pub fn favourite_filters(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
) -> Result<Vec<Filter>, OpError> {
    let res = http.get(account, secret, "/rest/api/2/filter/favourite")?;
    Ok(parse_filters(&res))
}

/// Cloud 페이지 목록(`{ values, isLast }`)을 100개씩 `limit`까지 받는다.
fn cloud_paged(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
    path: &str,
    limit: usize,
) -> Result<Vec<Value>, OpError> {
    let mut out = Vec::new();
    let mut start = 0usize;
    loop {
        let res = http.get(
            account,
            secret,
            &format!("{path}?startAt={start}&maxResults=100"),
        )?;
        let page = items(&res);
        out.extend(page.iter().cloned());
        let last = res.get("isLast").and_then(Value::as_bool).unwrap_or(true);
        if last || page.is_empty() || out.len() >= limit {
            break;
        }
        start += page.len();
    }
    out.truncate(limit);
    Ok(out)
}

/// 필터 칩 값 목록. Cloud `/project/search`(100개씩, 1000까지)·`/priority/search`,
/// Server/DC `/project`·`/priority`, 둘 다 `/status`·`/issuetype`.
pub fn fields(http: &dyn JiraHttp, account: &Account, secret: &Secret) -> Result<Fields, OpError> {
    let (projects, priorities) = if is_cloud(account) {
        let p = cloud_paged(
            http,
            account,
            secret,
            "/rest/api/2/project/search",
            MAX_PROJECTS,
        )?;
        let pr = cloud_paged(http, account, secret, "/rest/api/2/priority/search", 1000)?;
        (Value::Array(p), Value::Array(pr))
    } else {
        (
            http.get(account, secret, "/rest/api/2/project")?,
            http.get(account, secret, "/rest/api/2/priority")?,
        )
    };
    let statuses = http.get(account, secret, "/rest/api/2/status")?;
    let types = http.get(account, secret, "/rest/api/2/issuetype")?;
    let mut projects = parse_projects(&projects);
    projects.truncate(MAX_PROJECTS);
    Ok(Fields {
        projects,
        statuses: parse_statuses(&statuses),
        issue_types: parse_id_names(&types),
        priorities: parse_id_names(&priorities),
    })
}

/// 내 이슈 개수 JQL (spec 5.2).
pub const ASSIGNED_JQL: &str = "assignee = currentUser() AND statusCategory != Done";
pub const REPORTED_JQL: &str = "reporter = currentUser() AND statusCategory != Done";
pub const WATCHING_JQL: &str = "watcher = currentUser() AND statusCategory != Done";
/// "나를 멘션" 후보 JQL.
pub const MENTION_JQL: &str = "comment ~ currentUser() AND updated >= -14d ORDER BY updated DESC";

/// 내 이슈 개수. Server/DC는 `maxResults=0` 검색의 `total`.
/// Cloud는 approximate-count 응답 필드가 [확인 필요]라 요청하지 않고 모두 비운다.
/// 한 JQL이 400이면(예: `watcher` 미지원) 그 개수만 비운다.
pub fn counts(http: &dyn JiraHttp, account: &Account, secret: &Secret) -> Result<Counts, OpError> {
    if is_cloud(account) {
        return Ok(Counts::default());
    }
    let count = |jql: &str| -> Result<Option<u64>, OpError> {
        match http.get(
            account,
            secret,
            &format!(
                "/rest/api/2/search?jql={}&fields=key&maxResults=0",
                encode(jql)
            ),
        ) {
            Ok(v) => Ok(v.get("total").and_then(Value::as_u64)),
            Err(CheckError::BadRequest(_)) => Ok(None),
            Err(e) => Err(e.into()),
        }
    };
    Ok(Counts {
        assigned: count(ASSIGNED_JQL)?,
        reported: count(REPORTED_JQL)?,
        watching: count(WATCHING_JQL)?,
    })
}

/// "나를 멘션" 목록(최대 20). 최근 14일 후보의 최신 댓글 10개 중 남이 쓴 댓글에
/// 내 멘션 표시가 있는 이슈만(1단계 판별과 같다). 이슈 하나의 댓글을 못 읽으면 그 이슈는 뺀다.
pub fn mentions(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
    me: &[String],
) -> Result<Vec<IssueRow>, OpError> {
    let cloud = is_cloud(account);
    let mut path = format!(
        "{}?jql={}&fields={}&maxResults={MENTION_CANDIDATES}",
        search_base(account),
        encode(MENTION_JQL),
        encode(ROW_FIELDS)
    );
    if !cloud {
        path.push_str("&startAt=0");
    }
    let res = http.get(account, secret, &path)?;
    let mut out = Vec::new();
    for row in parse_rows(&res, cloud) {
        let Ok(comments) = http.get(
            account,
            secret,
            &format!(
                "/rest/api/2/issue/{}/comment?orderBy=-created&maxResults={MENTION_COMMENTS}",
                row.key
            ),
        ) else {
            continue;
        };
        let hit = comments
            .get("comments")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
            .any(|c| {
                let body = c.get("body").and_then(Value::as_str).unwrap_or("");
                let author = c.get("author").unwrap_or(&Value::Null);
                !is_me(author, me) && me.iter().any(|id| mentions_me(body, id, cloud))
            });
        if hit {
            out.push(row);
        }
    }
    Ok(out)
}

/// 사이트마다 값을 잠깐 들고 있는 캐시(값 목록·즐겨찾기 필터·내 id). `now`를 받아 테스트할 수 있다.
pub struct TtlCache<T> {
    ttl: Duration,
    map: Mutex<HashMap<Uuid, (Instant, T)>>,
}

impl<T: Clone> TtlCache<T> {
    pub fn new(ttl: Duration) -> Self {
        TtlCache {
            ttl,
            map: Mutex::new(HashMap::new()),
        }
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<Uuid, (Instant, T)>> {
        self.map.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// `now` 기준으로 아직 새 값이면 돌려준다.
    pub fn get(&self, site: Uuid, now: Instant) -> Option<T> {
        let map = self.lock();
        let (at, v) = map.get(&site)?;
        (now.saturating_duration_since(*at) < self.ttl).then(|| v.clone())
    }

    pub fn put(&self, site: Uuid, value: T, now: Instant) {
        self.lock().insert(site, (now, value));
    }

    /// 계정을 지우거나 토큰을 바꿨을 때.
    pub fn forget(&self, site: Uuid) {
        self.lock().remove(&site);
    }
}

/// 값 목록 캐시(30분).
pub type FieldsCache = TtlCache<Fields>;

impl Default for TtlCache<Fields> {
    fn default() -> Self {
        TtlCache::new(FIELDS_TTL)
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};

    use super::*;
    use crate::accounts::JiraKind;
    use crate::jira::tests::jira;

    /// 경로 일부로 GET 응답을 고르고, POST는 정해 둔 결과를 돌려주는 가짜. 요청을 센다.
    struct Fake {
        gets: Vec<(&'static str, Result<Value, CheckError>)>,
        post_reply: Result<(u16, Value), CheckError>,
        calls: Mutex<Vec<String>>,
        posts: AtomicUsize,
        bodies: Mutex<Vec<Value>>,
    }

    impl Fake {
        fn new(gets: Vec<(&'static str, Result<Value, CheckError>)>) -> Self {
            Fake {
                gets,
                post_reply: Ok((204, Value::Null)),
                calls: Mutex::default(),
                posts: AtomicUsize::new(0),
                bodies: Mutex::default(),
            }
        }

        fn calls(&self) -> Vec<String> {
            self.calls.lock().unwrap().clone()
        }
    }

    impl JiraHttp for Fake {
        fn get(&self, _: &Account, _: &Secret, path: &str) -> Result<Value, CheckError> {
            self.calls.lock().unwrap().push(format!("GET {path}"));
            for (p, r) in &self.gets {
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
            self.post_reply.clone()
        }
    }

    fn sec() -> Secret {
        Secret::new("t".into())
    }

    fn cloud() -> Account {
        jira(JiraKind::Cloud, "acc-me")
    }

    fn server() -> Account {
        jira(JiraKind::Server, "me")
    }

    fn issue(key: &str) -> Value {
        json!({ "key": key, "fields": { "summary": "s", "status": { "name": "To Do", "statusCategory": { "key": "new" } }, "updated": "2026-12-02T00:00:00.000+0000" } })
    }

    #[test]
    fn search_pages_cloud_token_and_server_start_at() {
        let f = Fake::new(vec![(
            "/search/jql?",
            Ok(json!({ "issues": [issue("PW-1")], "nextPageToken": "n&2", "isLast": false })),
        )]);
        let p = search(&f, &cloud(), &sec(), "project = PW", Some("t 1"), 999).unwrap();
        assert_eq!(p.next_page_token.as_deref(), Some("n&2"));
        let c = &f.calls()[0];
        assert!(
            c.starts_with(
                "GET /rest/api/2/search/jql?jql=project%20%3D%20PW&fields=summary%2Cstatus"
            ),
            "{c}"
        );
        assert!(c.contains("&maxResults=50"), "상한 50: {c}");
        assert!(c.ends_with("&nextPageToken=t%201"), "{c}");

        let f = Fake::new(vec![(
            "/search?",
            Ok(json!({ "startAt": 50, "total": 120, "issues": [issue("PW-2")] })),
        )]);
        let p = search(&f, &server(), &sec(), "x", Some("50"), 50).unwrap();
        assert_eq!(
            (p.next_page_token.as_deref(), p.total),
            (Some("51"), Some(120))
        );
        assert!(f.calls()[0].ends_with("&startAt=50"), "{:?}", f.calls());
        search(&f, &server(), &sec(), "x", None, 10).unwrap();
        assert!(f.calls()[1].ends_with("&maxResults=10&startAt=0"));
        // Server 토큰은 숫자만.
        assert_eq!(
            search(&f, &server(), &sec(), "x", Some("abc"), 50),
            Err(OpError::Invalid("bad_request"))
        );
        assert_eq!(f.calls().len(), 2);
    }

    #[test]
    fn search_checks_jql_and_maps_400() {
        let f = Fake::new(vec![(
            "/search",
            Err(CheckError::BadRequest(ErrorText::new(
                "Field 'x' does not exist",
            ))),
        )]);
        assert_eq!(
            search(&f, &cloud(), &sec(), &"a".repeat(MAX_JQL + 1), None, 50),
            Err(OpError::Invalid("jql"))
        );
        assert_eq!(
            search(&f, &cloud(), &sec(), "  ", None, 50),
            Err(OpError::Invalid("jql"))
        );
        assert!(f.calls().is_empty(), "검사에 걸리면 요청하지 않는다");
        let e = search(&f, &cloud(), &sec(), "x = 1", None, 50).unwrap_err();
        assert_eq!(e, OpError::Jql(ErrorText::new("Field 'x' does not exist")));
        assert_eq!(e.code(), "jql");
    }

    #[test]
    fn detail_requests_issue_and_comments() {
        let f = Fake::new(vec![
            ("/comment?", Ok(json!({ "total": 0, "comments": [] }))),
            ("/issue/PW-3?", Ok(issue("PW-3"))),
        ]);
        let d = issue_detail(&f, &cloud(), &sec(), "PW-3", &[]).unwrap();
        assert_eq!(d.row.key, "PW-3");
        let c = f.calls();
        assert_eq!(
            c[0],
            "GET /rest/api/2/issue/PW-3?fields=summary%2Cstatus%2Cpriority%2Cissuetype%2Cassignee%2Creporter%2Cupdated%2Cduedate%2Cdescription%2Cparent&expand=renderedFields"
        );
        assert_eq!(
            c[1],
            "GET /rest/api/2/issue/PW-3/comment?orderBy=-created&maxResults=20&expand=renderedBody"
        );
        assert_eq!(
            issue_detail(&f, &cloud(), &sec(), "PW-3/../x", &[]),
            Err(OpError::Invalid("bad_request"))
        );
        assert_eq!(f.calls().len(), 2);
    }

    #[test]
    fn transition_204_and_400_needs_screen() {
        let mut f = Fake::new(vec![]);
        do_transition(&f, &server(), &sec(), "PW-1", "21").unwrap();
        assert_eq!(f.calls(), vec!["POST /rest/api/2/issue/PW-1/transitions"]);
        assert_eq!(
            f.bodies.lock().unwrap()[0],
            json!({ "transition": { "id": "21" } })
        );
        f.post_reply = Err(CheckError::BadRequest(ErrorText::new(
            "Resolution is required",
        )));
        assert_eq!(
            do_transition(&f, &server(), &sec(), "PW-1", "21"),
            Err(OpError::NeedsScreen)
        );
        assert_eq!(
            do_transition(&f, &server(), &sec(), "PW-1", "2\"1"),
            Err(OpError::Invalid("bad_request"))
        );
        assert_eq!(f.posts.load(Ordering::SeqCst), 2);
    }

    #[test]
    fn comment_201_returns_id_with_wiki_body() {
        let mut f = Fake::new(vec![]);
        f.post_reply = Ok((201, json!({ "id": "10002", "body": "..." })));
        let parts = [
            Part::Text("봐 주세요 ".into()),
            Part::Mention {
                id: "kim".into(),
                name: "Kim".into(),
            },
        ];
        assert_eq!(
            add_comment(&f, &server(), &sec(), "PW-1", &parts).unwrap(),
            "10002"
        );
        assert_eq!(
            f.bodies.lock().unwrap()[0],
            json!({ "body": "봐 주세요 [~kim]" })
        );
        assert_eq!(f.calls(), vec!["POST /rest/api/2/issue/PW-1/comment"]);
        assert_eq!(
            add_comment(&f, &server(), &sec(), "PW-1", &[]),
            Err(OpError::Invalid("bad_request"))
        );
        assert_eq!(f.posts.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn comment_timeout_is_not_retried() {
        let mut f = Fake::new(vec![]);
        f.post_reply = Err(CheckError::UnknownResult);
        let r = add_comment(&f, &cloud(), &sec(), "PW-1", &[Part::Text("x".into())]);
        assert_eq!(r, Err(OpError::UnknownResult));
        assert_eq!(r.unwrap_err().code(), "unknown_result");
        assert_eq!(f.posts.load(Ordering::SeqCst), 1, "POST는 정확히 한 번");
        assert_eq!(f.calls().len(), 1);

        // 상태 전환도 같다.
        let r = do_transition(&f, &cloud(), &sec(), "PW-1", "21");
        assert_eq!(r, Err(OpError::UnknownResult));
        assert_eq!(f.posts.load(Ordering::SeqCst), 2);
    }

    #[test]
    fn users_query_param_and_empty_q() {
        let f = Fake::new(vec![(
            "/user/viewissue/search",
            Ok(json!([{ "accountId": "a1", "displayName": "Kim" }])),
        )]);
        assert!(users(&f, &cloud(), &sec(), "PW-1", " ").unwrap().is_empty());
        assert!(f.calls().is_empty(), "빈 검색어는 요청하지 않는다");
        let u = users(&f, &cloud(), &sec(), "PW-1", "ki m").unwrap();
        assert_eq!(u[0].id, "a1");
        assert_eq!(
            f.calls()[0],
            "GET /rest/api/2/user/viewissue/search?issueKey=PW-1&query=ki%20m&maxResults=10"
        );
        let f = Fake::new(vec![]);
        users(&f, &server(), &sec(), "PW-1", "kim").ok();
        assert_eq!(
            f.calls()[0],
            "GET /rest/api/2/user/viewissue/search?issueKey=PW-1&username=kim&maxResults=10"
        );
    }

    #[test]
    fn fields_cloud_pages_and_server_lists() {
        struct Paged(Mutex<Vec<String>>);
        impl JiraHttp for Paged {
            fn get(&self, _: &Account, _: &Secret, path: &str) -> Result<Value, CheckError> {
                self.0.lock().unwrap().push(path.to_owned());
                if path.starts_with("/rest/api/2/project/search?startAt=0&") {
                    let v: Vec<Value> = (0..100)
                        .map(|i| json!({ "key": format!("P{i}"), "name": "n" }))
                        .collect();
                    return Ok(json!({ "values": v, "isLast": false }));
                }
                if path.starts_with("/rest/api/2/project/search?startAt=100&") {
                    return Ok(
                        json!({ "values": [{ "key": "LAST", "name": "n" }], "isLast": true }),
                    );
                }
                if path.starts_with("/rest/api/2/priority/search") {
                    return Ok(
                        json!({ "values": [{ "id": "3", "name": "Medium" }], "isLast": true }),
                    );
                }
                if path == "/rest/api/2/status" {
                    return Ok(
                        json!([{ "id": "1", "name": "To Do", "statusCategory": { "key": "new" } }]),
                    );
                }
                if path == "/rest/api/2/issuetype" {
                    return Ok(json!([{ "id": "1", "name": "Bug" }]));
                }
                Ok(json!([{ "key": "S", "name": "server", "id": "9" }]))
            }
        }
        let f = Paged(Mutex::default());
        let got = fields(&f, &cloud(), &sec()).unwrap();
        assert_eq!(got.projects.len(), 101);
        assert_eq!(got.priorities[0].name, "Medium");
        assert_eq!(got.statuses[0].name, "To Do");
        assert_eq!(f.0.lock().unwrap().len(), 5);

        let f = Paged(Mutex::default());
        let got = fields(&f, &server(), &sec()).unwrap();
        assert_eq!(got.projects[0].key, "S");
        assert_eq!(
            *f.0.lock().unwrap(),
            vec![
                "/rest/api/2/project",
                "/rest/api/2/priority",
                "/rest/api/2/status",
                "/rest/api/2/issuetype"
            ]
        );
    }

    #[test]
    fn counts_server_totals_and_cloud_hidden() {
        let f = Fake::new(vec![
            ("assignee%20%3D", Ok(json!({ "total": 3, "issues": [] }))),
            ("reporter%20%3D", Ok(json!({ "total": 5, "issues": [] }))),
            (
                "watcher%20%3D",
                Err(CheckError::BadRequest(ErrorText::default())),
            ),
        ]);
        let c = counts(&f, &server(), &sec()).unwrap();
        assert_eq!(
            c,
            Counts {
                assigned: Some(3),
                reported: Some(5),
                watching: None
            }
        );
        assert!(f.calls().iter().all(|c| c.contains("&maxResults=0")));
        assert_eq!(
            serde_json::to_value(&c).unwrap(),
            json!({ "assigned": 3, "reported": 5 })
        );

        let f = Fake::new(vec![]);
        assert_eq!(counts(&f, &cloud(), &sec()).unwrap(), Counts::default());
        assert!(f.calls().is_empty(), "Cloud는 [확인 필요]라 묻지 않는다");

        let f = Fake::new(vec![("/search", Err(CheckError::Unauthorized))]);
        assert_eq!(
            counts(&f, &server(), &sec()),
            Err(OpError::Jira(CheckError::Unauthorized))
        );
    }

    #[test]
    fn mentions_keep_only_real_mentions_from_others() {
        let f = Fake::new(vec![
            (
                "/search/jql?",
                Ok(
                    json!({ "issues": [issue("PW-1"), issue("PW-2"), issue("PW-3"), issue("PW-4")], "isLast": true }),
                ),
            ),
            (
                "/issue/PW-1/comment",
                Ok(
                    json!({ "comments": [{ "id": "1", "author": { "accountId": "a2" }, "body": "[~accountid:acc-me] 봐 주세요" }] }),
                ),
            ),
            (
                "/issue/PW-2/comment",
                Ok(
                    json!({ "comments": [{ "id": "2", "author": { "accountId": "acc-me" }, "body": "[~accountid:acc-me] 메모" }] }),
                ),
            ),
            (
                "/issue/PW-3/comment",
                Ok(
                    json!({ "comments": [{ "id": "3", "author": { "accountId": "a2" }, "body": "멘션 없음" }] }),
                ),
            ),
            ("/issue/PW-4/comment", Err(CheckError::Unreachable)),
        ]);
        let rows = mentions(&f, &cloud(), &sec(), &["acc-me".into()]).unwrap();
        assert_eq!(
            rows.iter().map(|r| r.key.as_str()).collect::<Vec<_>>(),
            vec!["PW-1"]
        );
        let c = f.calls();
        assert!(
            c[0].contains("comment%20~%20currentUser%28%29%20AND%20updated%20%3E%3D%20-14d"),
            "{}",
            c[0]
        );
        assert!(c[0].contains("&maxResults=20"));
        assert!(c[1].ends_with("/issue/PW-1/comment?orderBy=-created&maxResults=10"));
    }

    #[test]
    fn filters_parse() {
        let f = Fake::new(vec![(
            "/filter/favourite",
            Ok(json!([{ "id": 10000, "name": "팀", "jql": "project = PW" }])),
        )]);
        let got = favourite_filters(&f, &server(), &sec()).unwrap();
        assert_eq!(got[0].id, "10000");
    }

    #[test]
    fn ttl_cache_expires_after_30_minutes() {
        let cache = FieldsCache::default();
        let site = Uuid::new_v4();
        let t0 = Instant::now();
        assert!(cache.get(site, t0).is_none());
        cache.put(site, Fields::default(), t0);
        assert!(cache.get(site, t0 + Duration::from_secs(29 * 60)).is_some());
        assert!(cache.get(site, t0 + FIELDS_TTL).is_none());
        cache.put(site, Fields::default(), t0);
        cache.forget(site);
        assert!(cache.get(site, t0).is_none());
    }
}
