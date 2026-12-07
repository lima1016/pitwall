//! Jira 작업 공간 연산 (spec 5.7). 모두 블로킹이다. 서버가 `spawn_blocking`에서 부른다.
//!
//! 쓰기는 [`do_transition`]·[`add_comment`]·[`assign`] 셋뿐이고, 각각 POST·PUT을 정확히 한 번 보낸다.
//! 결과를 모르면(시간 초과·연결 끊김) [`OpError::UnknownResult`]를 돌려주고 다시 보내지 않는다.

use std::collections::HashMap;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use chrono::{DateTime, NaiveDate, Utc};
use serde_json::{Value, json};
use uuid::Uuid;

use super::mention::is_mention_id;
use super::team::{
    Board, StalledRule, TEAM_FIELDS, TEAM_MAX, TEAM_PAGE, TEAM_PAGES, Team, TeamScope,
    assignee_body, check_status_ids, count_team, find_flagged_field, flag_cf, parse_board,
    parse_board_filter, parse_boards, parse_team_issues, pick_active_sprint,
};
use super::{
    Counts, Fields, Filter, IdName, IssueDetail, IssueRow, MAX_JQL, MAX_PAGE, MAX_USERS, Part,
    SearchPage, Transition, User, build_comment, is_issue_key, items, parse_detail, parse_filters,
    parse_id_names, parse_projects, parse_rows, parse_search, parse_statuses, parse_transitions,
    parse_users,
};
use crate::accounts::probe::{CheckError, ErrorText};
use crate::accounts::{Account, Secret};
use crate::jira::{Deadline, JiraHttp, encode, is_cloud, is_me, mentions_me};

/// 목록 줄에 받는 필드.
pub const ROW_FIELDS: &str =
    "summary,status,priority,issuetype,assignee,reporter,updated,duedate,parent";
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
/// 요청을 여러 번 잇는 읽기 작업(상세·값 목록·개수·멘션·팀 현황) 하나의 전체 시간.
/// 앱이 15초에 포기하므로 그 안에 끝낸다. 넘으면 남은 요청을 보내지 않는다.
pub const OP_DEADLINE: Duration = Duration::from_secs(12);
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
    /// 팀 현황 범위가 500개를 넘는다(M6.5-J3).
    TooMany,
    /// 스크럼 보드에 진행 중 스프린트가 없다(M6.5-J3).
    NoActiveSprint,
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
            OpError::TooMany => "too_many",
            OpError::NoActiveSprint => "no_active_sprint",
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
    let res = search_raw(
        http,
        account,
        secret,
        jql,
        page_token,
        max.clamp(1, MAX_PAGE),
        ROW_FIELDS,
    )?;
    Ok(parse_search(&res, is_cloud(account)))
}

/// 검색 한 페이지의 Jira 응답 그대로. `max`·`fields`는 부른 쪽이 정한다.
fn search_raw(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
    jql: &str,
    page_token: Option<&str>,
    max: u32,
    fields: &str,
) -> Result<Value, OpError> {
    check_jql(jql)?;
    let cloud = is_cloud(account);
    let mut path = format!(
        "{}?jql={}&fields={}&maxResults={max}",
        search_base(account),
        encode(jql),
        encode(fields)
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
        Ok(res) => Ok(res),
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
    let http = &Deadline::after(http, OP_DEADLINE);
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
    let http = &Deadline::after(http, OP_DEADLINE);
    let projects = if is_cloud(account) {
        Value::Array(cloud_paged(
            http,
            account,
            secret,
            "/rest/api/2/project/search",
            MAX_PROJECTS,
        )?)
    } else {
        http.get(account, secret, "/rest/api/2/project")?
    };
    let priorities = priorities(http, account, secret)?;
    let statuses = http.get(account, secret, "/rest/api/2/status")?;
    let types = http.get(account, secret, "/rest/api/2/issuetype")?;
    let mut projects = parse_projects(&projects);
    projects.truncate(MAX_PROJECTS);
    Ok(Fields {
        projects,
        statuses: parse_statuses(&statuses),
        issue_types: parse_id_names(&types),
        priorities,
    })
}

/// 우선순위 목록(Jira가 준 순서, 높은 것 먼저). Cloud `/priority/search`, Server/DC `/priority`.
pub fn priorities(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
) -> Result<Vec<IdName>, OpError> {
    let res = if is_cloud(account) {
        Value::Array(cloud_paged(
            http,
            account,
            secret,
            "/rest/api/2/priority/search",
            1000,
        )?)
    } else {
        http.get(account, secret, "/rest/api/2/priority")?
    };
    Ok(parse_id_names(&res))
}

// ---- M6.5-J3: 보드·팀 현황·담당자 ----

/// 보드 목록(최대 50, 이름순).
pub fn boards(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
) -> Result<Vec<Board>, OpError> {
    let res = http.get(account, secret, "/rest/agile/1.0/board?maxResults=50")?;
    Ok(parse_boards(&res))
}

/// "Flagged" 필드 id(`/rest/api/2/field`에서 찾는다). 없으면 `None`.
pub fn flagged_field(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
) -> Result<Option<String>, OpError> {
    let res = http.get(account, secret, "/rest/api/2/field")?;
    Ok(find_flagged_field(&res))
}

/// 팀 현황 요청.
#[derive(Debug, Clone)]
pub struct TeamRequest<'a> {
    pub board_id: u64,
    /// 보드 캐시에서 찾았으면 보드 요청을 건너뛴다.
    pub board: Option<Board>,
    pub rule: StalledRule,
    /// Jira 우선순위 순서(높은 것 먼저). 비어 있으면 이름순.
    pub priorities: &'a [IdName],
    /// 서버의 오늘(지역 날짜).
    pub today: NaiveDate,
    pub now: DateTime<Utc>,
}

/// 팀 현황(spec 7장). 스크럼은 진행 중 스프린트, 그 밖은 보드 필터의 열린 이슈 + 최근 2주 완료.
/// 100개씩 최대 5페이지만 받고, 넘으면 [`OpError::TooMany`].
pub fn team(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
    req: &TeamRequest<'_>,
) -> Result<Team, OpError> {
    team_until(http, account, secret, req, OP_DEADLINE)
}

/// [`team`] 본체. `limit`을 넘기면 남은 요청을 보내지 않고 `unreachable`(일부만 센 결과는 내지 않는다).
fn team_until(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
    req: &TeamRequest<'_>,
    limit: Duration,
) -> Result<Team, OpError> {
    if !check_status_ids(&req.rule.statuses) {
        return Err(OpError::Invalid("bad_request"));
    }
    let http = &Deadline::after(http, limit);
    let board = match &req.board {
        Some(b) => b.clone(),
        None => {
            let res = http.get(
                account,
                secret,
                &format!("/rest/agile/1.0/board/{}", req.board_id),
            )?;
            parse_board(&res).ok_or(OpError::Jira(CheckError::Other(200)))?
        }
    };
    let (scope, jql) = if board.is_scrum() {
        let res = http.get(
            account,
            secret,
            &format!("/rest/agile/1.0/board/{}/sprint?state=active", board.id),
        )?;
        let sprint = pick_active_sprint(&res).ok_or(OpError::NoActiveSprint)?;
        let scope = TeamScope::sprint(&sprint);
        let jql = scope.jql.clone();
        (scope, jql)
    } else {
        let res = http.get(
            account,
            secret,
            &format!("/rest/agile/1.0/board/{}/configuration", board.id),
        )?;
        let filter = parse_board_filter(&res).ok_or(OpError::Jira(CheckError::Other(200)))?;
        let scope = TeamScope::board_filter(&board, filter);
        let jql = scope.jql.clone();
        (scope, jql)
    };
    let cloud = is_cloud(account);
    let flag = req
        .rule
        .flag_field
        .as_deref()
        .filter(|id| flag_cf(id).is_some());
    let fields = match flag {
        Some(id) => format!("{TEAM_FIELDS},{id}"),
        None => TEAM_FIELDS.to_owned(),
    };
    let mut issues = Vec::new();
    let mut token: Option<String> = None;
    for page in 0..TEAM_PAGES {
        let res = search_raw(
            http,
            account,
            secret,
            &jql,
            token.as_deref(),
            TEAM_PAGE,
            &fields,
        )?;
        let p = parse_search(&res, cloud);
        if p.total.is_some_and(|t| t > TEAM_MAX as u64) {
            return Err(OpError::TooMany);
        }
        issues.extend(parse_team_issues(&res, cloud, flag));
        token = p.next_page_token;
        if token.is_none() {
            break;
        }
        if page + 1 == TEAM_PAGES {
            return Err(OpError::TooMany);
        }
    }
    if issues.len() > TEAM_MAX {
        return Err(OpError::TooMany);
    }
    Ok(count_team(
        scope,
        &issues,
        &req.rule,
        req.priorities,
        req.today,
        req.now,
    ))
}

/// 그 이슈의 담당자로 지정할 수 있는 사람 중 `q`로 찾은 최대 10명.
pub fn assignable(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
    key: &str,
    q: &str,
) -> Result<Vec<User>, OpError> {
    check_key(key)?;
    let q = q.trim();
    if q.chars().count() > MAX_USER_QUERY {
        return Err(OpError::Invalid("bad_request"));
    }
    let cloud = is_cloud(account);
    let param = if cloud { "query" } else { "username" };
    let res = http.get(
        account,
        secret,
        &format!(
            "/rest/api/2/user/assignable/search?issueKey={key}&{param}={}&maxResults={MAX_USERS}",
            encode(q)
        ),
    )?;
    Ok(parse_users(&res, cloud))
}

/// **쓰기.** 담당자를 바꾼다. PUT 한 번, 다시 보내지 않는다.
pub fn assign(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
    key: &str,
    id: &str,
) -> Result<(), OpError> {
    check_key(key)?;
    if !is_mention_id(id) {
        return Err(OpError::Invalid("bad_request"));
    }
    http.put(
        account,
        secret,
        &format!("/rest/api/2/issue/{key}/assignee"),
        &assignee_body(id, is_cloud(account)),
    )?;
    Ok(())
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
    let http = &Deadline::after(http, OP_DEADLINE);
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
/// [`OP_DEADLINE`]을 넘기면 남은 후보는 묻지 않고 읽은 데까지 돌려준다.
pub fn mentions(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
    me: &[String],
) -> Result<Vec<IssueRow>, OpError> {
    mentions_until(http, account, secret, me, OP_DEADLINE)
}

fn mentions_until(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
    me: &[String],
    limit: Duration,
) -> Result<Vec<IssueRow>, OpError> {
    let http = &Deadline::after(http, limit);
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
    use crate::jira::workspace::team;

    #[test]
    fn row_fields_include_parent_for_epic_grouping() {
        assert!(ROW_FIELDS.split(',').any(|f| f == "parent"));
    }

    /// 경로 일부로 GET 응답을 고르고, POST는 정해 둔 결과를 돌려주는 가짜. 요청을 센다.
    struct Fake {
        gets: Vec<(&'static str, Result<Value, CheckError>)>,
        post_reply: Result<(u16, Value), CheckError>,
        put_reply: Result<(u16, Value), CheckError>,
        calls: Mutex<Vec<String>>,
        posts: AtomicUsize,
        puts: AtomicUsize,
        bodies: Mutex<Vec<Value>>,
    }

    impl Fake {
        fn new(gets: Vec<(&'static str, Result<Value, CheckError>)>) -> Self {
            Fake {
                gets,
                post_reply: Ok((204, Value::Null)),
                put_reply: Ok((204, Value::Null)),
                calls: Mutex::default(),
                posts: AtomicUsize::new(0),
                puts: AtomicUsize::new(0),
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

        fn put(
            &self,
            _: &Account,
            _: &Secret,
            path: &str,
            body: &Value,
        ) -> Result<(u16, Value), CheckError> {
            self.puts.fetch_add(1, Ordering::SeqCst);
            self.calls.lock().unwrap().push(format!("PUT {path}"));
            self.bodies.lock().unwrap().push(body.clone());
            self.put_reply.clone()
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
    fn mentions_stop_asking_after_the_deadline() {
        // 후보 20개, 요청마다 30ms, 마감 250ms: 남은 후보는 묻지 않고 읽은 데까지 돌려준다.
        let rows: Vec<Value> = (1..=20).map(|i| issue(&format!("PW-{i}"))).collect();
        let f = Fake::new(vec![
            ("/search/jql", Ok(json!({ "issues": rows }))),
            (
                "/comment?",
                Ok(
                    json!({ "comments": [ { "author": { "accountId": "acc-lee" }, "body": "[~accountid:acc-me]" } ] }),
                ),
            ),
        ]);
        let slow = crate::jira::tests::Slow::new(&f, 30);
        let started = std::time::Instant::now();
        let got = mentions_until(
            &slow,
            &cloud(),
            &sec(),
            &["acc-me".into()],
            Duration::from_millis(250),
        )
        .unwrap();
        assert!(!got.is_empty() && got.len() < 20, "{}", got.len());
        assert!(slow.count() < 21, "{} 요청", slow.count());
        assert!(started.elapsed() < Duration::from_secs(1));
        // 검색 전에 마감이 지나면 unreachable.
        assert_eq!(
            mentions_until(&f, &cloud(), &sec(), &["acc-me".into()], Duration::ZERO),
            Err(OpError::Jira(CheckError::Unreachable))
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

    // ---- M6.5-J3 ----

    #[test]
    fn boards_and_flagged_field() {
        let f = Fake::new(vec![
            (
                "/rest/agile/1.0/board?",
                Ok(
                    json!({ "values": [{ "id": 1, "name": "PW board", "type": "scrum", "location": { "projectKey": "PW" } }] }),
                ),
            ),
            (
                "/rest/api/2/field",
                Ok(
                    json!([{ "id": "customfield_10021", "name": "Flagged", "custom": true, "schema": { "custom": team::FLAGGED_TYPE } }]),
                ),
            ),
        ]);
        let b = boards(&f, &cloud(), &sec()).unwrap();
        assert_eq!(b[0].project_key.as_deref(), Some("PW"));
        assert_eq!(
            flagged_field(&f, &cloud(), &sec()).unwrap().as_deref(),
            Some("customfield_10021")
        );
        assert_eq!(
            f.calls(),
            vec![
                "GET /rest/agile/1.0/board?maxResults=50",
                "GET /rest/api/2/field"
            ]
        );
    }

    fn team_req(board: Option<Board>, statuses: &[&str]) -> TeamRequest<'static> {
        TeamRequest {
            board_id: 5,
            board,
            rule: StalledRule {
                flag_field: Some("customfield_10021".into()),
                statuses: statuses.iter().map(|s| (*s).to_owned()).collect(),
            },
            priorities: &[],
            today: NaiveDate::from_ymd_opt(2026, 12, 10).unwrap(),
            now: "2026-12-10T00:00:00Z".parse().unwrap(),
        }
    }

    #[test]
    fn team_scrum_uses_earliest_active_sprint() {
        let f = Fake::new(vec![
            (
                "/sprint?state=active",
                Ok(json!({ "values": [
                { "id": 31, "state": "active", "name": "B", "startDate": "2026-12-03T00:00:00.000Z" },
                { "id": 30, "state": "active", "name": "Sprint 24", "startDate": "2026-12-02T00:00:00.000Z", "endDate": "2026-12-13T00:00:00.000Z" }
            ] })),
            ),
            (
                "/rest/agile/1.0/board/5",
                Ok(json!({ "id": 5, "name": "PW board", "type": "scrum" })),
            ),
            (
                "/search/jql?",
                Ok(json!({ "issues": [
                { "key": "PW-1", "fields": { "summary": "a", "status": { "id": "3", "name": "Doing", "statusCategory": { "key": "indeterminate" } },
                  "customfield_10021": [{ "value": "Impediment" }], "updated": "2026-12-09T00:00:00.000+0000" } },
                issue("PW-2")
            ], "isLast": true })),
            ),
        ]);
        let t = team(&f, &cloud(), &sec(), &team_req(None, &[])).unwrap();
        assert_eq!(t.scope.name, "Sprint 24");
        assert_eq!(t.total, 2);
        assert_eq!((t.counts.stalled, t.counts.in_progress), (1, 1));
        let c = f.calls();
        assert_eq!(c[0], "GET /rest/agile/1.0/board/5");
        assert_eq!(c[1], "GET /rest/agile/1.0/board/5/sprint?state=active");
        assert!(
            c[2].starts_with("GET /rest/api/2/search/jql?jql=sprint%20%3D%2030&fields=summary%2Cstatus%2Cpriority%2Cissuetype%2Cassignee%2Cupdated%2Cduedate%2Ccustomfield_10021&maxResults=100"),
            "{}",
            c[2]
        );
        assert_eq!(c.len(), 3);
    }

    #[test]
    fn team_kanban_uses_board_filter_and_cached_board() {
        let f = Fake::new(vec![
            ("/configuration", Ok(json!({ "filter": { "id": "10100" } }))),
            (
                "/rest/api/2/search?",
                Ok(json!({ "startAt": 0, "total": 1, "issues": [issue("OPS-1")] })),
            ),
        ]);
        let board = Board {
            id: 5,
            name: "Ops".into(),
            kind: "kanban".into(),
            project_key: None,
        };
        let t = team(&f, &server(), &sec(), &team_req(Some(board), &["10001"])).unwrap();
        assert_eq!(
            serde_json::to_value(&t.scope).unwrap(),
            json!({ "kind": "board_filter", "name": "Ops", "jql": "filter = 10100 AND (statusCategory != Done OR resolved >= -14d)" })
        );
        let c = f.calls();
        assert_eq!(c[0], "GET /rest/agile/1.0/board/5/configuration");
        assert!(
            c[1].starts_with(&format!(
                "GET /rest/api/2/search?jql={}&",
                crate::jira::encode(
                    "filter = 10100 AND (statusCategory != Done OR resolved >= -14d)"
                )
            )),
            "{}",
            c[1]
        );
        assert!(c[1].ends_with("&maxResults=100&startAt=0"), "{}", c[1]);
        assert_eq!(c.len(), 2, "캐시에 보드가 있으면 보드를 묻지 않는다");
    }

    #[test]
    fn team_stops_paging_after_the_deadline() {
        // 페이지가 끝나지 않고 요청마다 40ms, 마감 150ms: 5페이지를 다 묻지 않고 unreachable.
        let f = Fake::new(vec![
            ("/configuration", Ok(json!({ "filter": { "id": "10100" } }))),
            (
                "/search/jql?",
                Ok(json!({ "issues": [issue("PW-1")], "nextPageToken": "t", "isLast": false })),
            ),
        ]);
        let board = Board {
            id: 5,
            name: "Ops".into(),
            kind: "kanban".into(),
            project_key: None,
        };
        let slow = crate::jira::tests::Slow::new(&f, 40);
        let started = std::time::Instant::now();
        let r = team_until(
            &slow,
            &cloud(),
            &sec(),
            &team_req(Some(board), &[]),
            Duration::from_millis(150),
        );
        assert_eq!(r, Err(OpError::Jira(CheckError::Unreachable)));
        assert!(slow.count() < 1 + TEAM_PAGES, "{} 요청", slow.count());
        assert!(started.elapsed() < Duration::from_secs(1));
    }

    #[test]
    fn team_no_active_sprint_and_bad_status_ids() {
        let f = Fake::new(vec![
            ("/sprint?state=active", Ok(json!({ "values": [] }))),
            (
                "/rest/agile/1.0/board/5",
                Ok(json!({ "id": 5, "name": "PW", "type": "scrum" })),
            ),
        ]);
        let e = team(&f, &cloud(), &sec(), &team_req(None, &[])).unwrap_err();
        assert_eq!(
            (e.clone(), e.code()),
            (OpError::NoActiveSprint, "no_active_sprint")
        );
        let n = f.calls().len();
        assert_eq!(
            team(&f, &cloud(), &sec(), &team_req(None, &["1 OR 1=1"])),
            Err(OpError::Invalid("bad_request"))
        );
        assert_eq!(f.calls().len(), n, "검사에 걸리면 요청하지 않는다");
    }

    #[test]
    fn team_too_many_server_total_and_cloud_pages() {
        let kanban = || {
            Some(Board {
                id: 5,
                name: "Ops".into(),
                kind: "kanban".into(),
                project_key: None,
            })
        };
        let f = Fake::new(vec![
            ("/configuration", Ok(json!({ "filter": { "id": 1 } }))),
            (
                "/rest/api/2/search?",
                Ok(json!({ "startAt": 0, "total": 501, "issues": [issue("OPS-1")] })),
            ),
        ]);
        let e = team(&f, &server(), &sec(), &team_req(kanban(), &[])).unwrap_err();
        assert_eq!((e.clone(), e.code()), (OpError::TooMany, "too_many"));
        assert_eq!(f.calls().len(), 2, "첫 페이지 total로 바로 멈춘다");

        let page: Vec<Value> = (0..100).map(|n| issue(&format!("PW-{n}"))).collect();
        let f = Fake::new(vec![
            ("/configuration", Ok(json!({ "filter": { "id": 1 } }))),
            (
                "/search/jql?",
                Ok(json!({ "issues": page, "nextPageToken": "more", "isLast": false })),
            ),
        ]);
        assert_eq!(
            team(&f, &cloud(), &sec(), &team_req(kanban(), &[])),
            Err(OpError::TooMany)
        );
        let searches = f
            .calls()
            .iter()
            .filter(|c| c.contains("/search/jql?"))
            .count();
        assert_eq!(searches, team::TEAM_PAGES, "최대 5페이지만 받는다");
        assert!(f.calls()[2].ends_with("&nextPageToken=more"));
    }

    #[test]
    fn assignable_query_param() {
        let f = Fake::new(vec![(
            "/user/assignable/search",
            Ok(json!([{ "accountId": "a1", "displayName": "Kim" }])),
        )]);
        let u = assignable(&f, &cloud(), &sec(), "PW-1", "ki m").unwrap();
        assert_eq!(u[0].id, "a1");
        assert_eq!(
            f.calls()[0],
            "GET /rest/api/2/user/assignable/search?issueKey=PW-1&query=ki%20m&maxResults=10"
        );
        let f = Fake::new(vec![]);
        assignable(&f, &server(), &sec(), "PW-1", "kim").ok();
        assert_eq!(
            f.calls()[0],
            "GET /rest/api/2/user/assignable/search?issueKey=PW-1&username=kim&maxResults=10"
        );
        assert_eq!(
            assignable(
                &f,
                &server(),
                &sec(),
                "PW-1",
                &"a".repeat(MAX_USER_QUERY + 1)
            ),
            Err(OpError::Invalid("bad_request"))
        );
        assert_eq!(
            assignable(&f, &server(), &sec(), "pw-1", "k"),
            Err(OpError::Invalid("bad_request"))
        );
        assert_eq!(f.calls().len(), 1);
    }

    #[test]
    fn assign_put_once_with_cloud_and_server_body() {
        let mut f = Fake::new(vec![]);
        assign(&f, &cloud(), &sec(), "PW-1", "557058:abc").unwrap();
        assign(&f, &server(), &sec(), "PW-1", "kim").unwrap();
        assert_eq!(
            f.calls(),
            vec![
                "PUT /rest/api/2/issue/PW-1/assignee",
                "PUT /rest/api/2/issue/PW-1/assignee"
            ]
        );
        assert_eq!(
            *f.bodies.lock().unwrap(),
            vec![
                json!({ "accountId": "557058:abc" }),
                json!({ "name": "kim" })
            ]
        );
        assert_eq!(
            assign(&f, &cloud(), &sec(), "PW-1", "a]b"),
            Err(OpError::Invalid("bad_request"))
        );
        assert_eq!(
            assign(&f, &cloud(), &sec(), "PW-1", ""),
            Err(OpError::Invalid("bad_request"))
        );
        assert_eq!(f.puts.load(Ordering::SeqCst), 2);

        f.put_reply = Err(CheckError::UnknownResult);
        assert_eq!(
            assign(&f, &cloud(), &sec(), "PW-1", "a1"),
            Err(OpError::UnknownResult)
        );
        assert_eq!(f.puts.load(Ordering::SeqCst), 3, "PUT은 정확히 한 번");
        f.put_reply = Err(CheckError::Unauthorized);
        assert_eq!(
            assign(&f, &cloud(), &sec(), "PW-1", "a1"),
            Err(OpError::Jira(CheckError::Unauthorized))
        );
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
