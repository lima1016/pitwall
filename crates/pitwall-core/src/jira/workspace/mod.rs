//! Jira 작업 공간 (DESIGN.md M6.5-J2, spec `2026-12-02-jira-workspace-design.md` 5장).
//!
//! 앱이 보는 타입과 Jira JSON → 타입 변환, 본문 변환([`html`]), 멘션 표기([`mention`]).
//! 요청은 사용자가 고르거나 누를 때만 서버가 부른다. 이 모듈은 스스로 돌지 않는다.

pub mod html;
pub mod mention;
pub mod ops;
pub mod team;

use serde::Serialize;
use serde_json::Value;

pub use html::html_to_text;
pub use mention::{Part, PartError, build_comment};

/// JQL 최대 길이(글자).
pub const MAX_JQL: usize = 4000;
/// 한 페이지 최대 이슈 수.
pub const MAX_PAGE: u32 = 50;
/// 설명·댓글 본문 최대 글자 수.
pub const MAX_TEXT: usize = 4000;
/// 상세에 싣는 최근 댓글 수.
pub const DETAIL_COMMENTS: u32 = 20;
/// 멘션 후보 사람 수.
pub const MAX_USERS: usize = 10;

/// 이슈 키 검사: `^[A-Z][A-Z0-9_]*-[0-9]+$` (경로에 그대로 넣기 때문).
pub fn is_issue_key(key: &str) -> bool {
    let Some((project, num)) = key.split_once('-') else {
        return false;
    };
    let mut p = project.bytes();
    p.next().is_some_and(|b| b.is_ascii_uppercase())
        && p.all(|b| b.is_ascii_uppercase() || b.is_ascii_digit() || b == b'_')
        && !num.is_empty()
        && num.len() <= 18
        && num.bytes().all(|b| b.is_ascii_digit())
}

/// 상태 범주. Jira statusCategory key `new`/`indeterminate`/`done`을 바꾼다. 모르는 값은 할 일.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Category {
    Todo,
    InProgress,
    Done,
}

impl Category {
    pub fn from_key(key: Option<&str>) -> Self {
        match key {
            Some("indeterminate") => Category::InProgress,
            Some("done") => Category::Done,
            _ => Category::Todo,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct StatusRef {
    pub name: String,
    pub category: Category,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct IdName {
    pub id: String,
    pub name: String,
}

/// 사람. `id`는 Cloud accountId, Server/DC name.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct User {
    pub id: String,
    pub name: String,
}

/// 목록의 한 줄.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct IssueRow {
    pub key: String,
    pub summary: String,
    pub status: StatusRef,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub priority: Option<IdName>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub issue_type: Option<IdName>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub assignee: Option<User>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reporter: Option<User>,
    /// RFC 3339 UTC. 못 읽으면 Jira 원문.
    pub updated: String,
    /// `YYYY-MM-DD`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub due: Option<String>,
    /// Cloud `parent`(에픽 등, 목록 에픽별 묶기). Server/DC Epic Link는 [확인 필요]라 비워 둔다.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub parent: Option<ParentRef>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ParentRef {
    pub key: String,
    pub summary: String,
}

#[derive(Clone, PartialEq, Eq, Serialize)]
pub struct Comment {
    pub id: String,
    pub author: User,
    pub created: String,
    /// 일반 글자로 바꾼 본문. 로그에 넣지 않는다.
    pub text: String,
    pub mentions_me: bool,
}

impl std::fmt::Debug for Comment {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Comment")
            .field("id", &self.id)
            .field("mentions_me", &self.mentions_me)
            .finish_non_exhaustive()
    }
}

/// 이슈 상세. 줄 필드가 평평하게 펼쳐진다.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct IssueDetail {
    /// `parent`는 줄([`IssueRow::parent`])에 있다.
    #[serde(flatten)]
    pub row: IssueRow,
    pub description: String,
    /// 오래된 순, 최근 [`DETAIL_COMMENTS`]개.
    pub comments: Vec<Comment>,
    pub comment_total: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Transition {
    pub id: String,
    pub name: String,
    pub to: StatusRef,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ProjectRef {
    pub key: String,
    pub name: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct StatusItem {
    pub id: String,
    pub name: String,
    pub category: Category,
}

/// 필터 칩 값 목록.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct Fields {
    pub projects: Vec<ProjectRef>,
    pub statuses: Vec<StatusItem>,
    pub issue_types: Vec<IdName>,
    pub priorities: Vec<IdName>,
}

/// Jira 즐겨찾기 필터.
#[derive(Clone, PartialEq, Eq, Serialize)]
pub struct Filter {
    pub id: String,
    pub name: String,
    pub jql: String,
}

impl std::fmt::Debug for Filter {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        // JQL은 로그에 남기지 않는다.
        f.debug_struct("Filter")
            .field("id", &self.id)
            .finish_non_exhaustive()
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct SearchPage {
    pub issues: Vec<IssueRow>,
    /// 없으면 마지막 페이지. Server/DC는 다음 `startAt` 숫자 문자열.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub next_page_token: Option<String>,
    /// Server/DC만. Cloud 검색은 전체 개수를 주지 않는다.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub total: Option<u64>,
}

/// 내 이슈 개수. 모르면 빠진다.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct Counts {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub assigned: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reported: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub watching: Option<u64>,
}

// ---- Jira JSON → 타입 ----

fn s<'a>(v: &'a Value, key: &str) -> Option<&'a str> {
    v.get(key).and_then(Value::as_str)
}

/// 문자열이나 숫자 id를 문자열로.
fn id_of(v: &Value) -> Option<String> {
    match v.get("id")? {
        Value::String(s) => Some(s.clone()),
        Value::Number(n) => Some(n.to_string()),
        _ => None,
    }
}

/// Jira 시각(`2026-12-02T10:00:00.000+0900`) 또는 RFC 3339 → RFC 3339 UTC. 못 읽으면 원문.
pub fn to_rfc3339(raw: &str) -> String {
    chrono::DateTime::parse_from_str(raw, "%Y-%m-%dT%H:%M:%S%.f%z")
        .or_else(|_| chrono::DateTime::parse_from_rfc3339(raw))
        .map(|t| {
            t.with_timezone(&chrono::Utc)
                .to_rfc3339_opts(chrono::SecondsFormat::Secs, true)
        })
        .unwrap_or_else(|_| raw.to_owned())
}

/// Jira 사람 JSON → [`User`]. Cloud는 accountId, Server/DC는 name.
pub fn parse_user(v: &Value, cloud: bool) -> Option<User> {
    let id = s(v, if cloud { "accountId" } else { "name" })?.to_owned();
    let name = s(v, "displayName")
        .filter(|n| !n.is_empty())
        .map_or_else(|| id.clone(), str::to_owned);
    Some(User { id, name })
}

/// `{ name, statusCategory: { key } }` → [`StatusRef`].
pub fn parse_status(v: &Value) -> StatusRef {
    StatusRef {
        name: s(v, "name").unwrap_or("").to_owned(),
        category: Category::from_key(v.pointer("/statusCategory/key").and_then(Value::as_str)),
    }
}

fn parse_id_name(v: &Value) -> Option<IdName> {
    Some(IdName {
        id: id_of(v).unwrap_or_default(),
        name: s(v, "name")?.to_owned(),
    })
}

/// 검색 결과의 이슈 하나 → [`IssueRow`]. 키가 없으면 `None`.
pub fn parse_row(issue: &Value, cloud: bool) -> Option<IssueRow> {
    let key = s(issue, "key").filter(|k| is_issue_key(k))?.to_owned();
    let f = issue.get("fields").unwrap_or(&Value::Null);
    let obj = |k: &str| f.get(k).filter(|v| v.is_object());
    Some(IssueRow {
        key,
        summary: s(f, "summary").unwrap_or("").to_owned(),
        status: obj("status").map(parse_status).unwrap_or(StatusRef {
            name: String::new(),
            category: Category::Todo,
        }),
        priority: obj("priority").and_then(parse_id_name),
        issue_type: obj("issuetype").and_then(parse_id_name),
        assignee: obj("assignee").and_then(|u| parse_user(u, cloud)),
        reporter: obj("reporter").and_then(|u| parse_user(u, cloud)),
        updated: s(f, "updated").map(to_rfc3339).unwrap_or_default(),
        due: s(f, "duedate").map(str::to_owned),
        parent: parse_parent(f, cloud),
    })
}

/// Cloud `fields.parent` → [`ParentRef`]. Server/DC는 `None` (Epic Link는 [확인 필요]).
fn parse_parent(f: &Value, cloud: bool) -> Option<ParentRef> {
    if !cloud {
        return None;
    }
    let p = f.get("parent")?;
    Some(ParentRef {
        key: s(p, "key")?.to_owned(),
        summary: p
            .pointer("/fields/summary")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_owned(),
    })
}

/// `{ issues: [...] }` → 줄 목록.
pub fn parse_rows(res: &Value, cloud: bool) -> Vec<IssueRow> {
    res.get("issues")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|i| parse_row(i, cloud))
        .collect()
}

/// 검색 응답 → [`SearchPage`]. Cloud `nextPageToken`·`isLast`, Server/DC `startAt`·`total`.
pub fn parse_search(res: &Value, cloud: bool) -> SearchPage {
    let issues = parse_rows(res, cloud);
    if cloud {
        let last = res.get("isLast").and_then(Value::as_bool).unwrap_or(true);
        let next = s(res, "nextPageToken")
            .filter(|t| !last && !t.is_empty())
            .map(str::to_owned);
        return SearchPage {
            issues,
            next_page_token: next,
            total: None,
        };
    }
    let start = res.get("startAt").and_then(Value::as_u64).unwrap_or(0);
    let total = res.get("total").and_then(Value::as_u64);
    let raw_count = res
        .get("issues")
        .and_then(Value::as_array)
        .map_or(0, Vec::len) as u64;
    let end = start + raw_count;
    let next = match total {
        Some(t) if raw_count > 0 && end < t => Some(end.to_string()),
        _ => None,
    };
    SearchPage {
        issues,
        next_page_token: next,
        total,
    }
}

/// 이슈(`expand=renderedFields`)와 댓글(`orderBy=-created&expand=renderedBody`) → 상세.
/// `me`는 나를 가리킬 수 있는 id들(멘션 표시용).
pub fn parse_detail(
    issue: &Value,
    comments: &Value,
    cloud: bool,
    me: &[String],
) -> Option<IssueDetail> {
    let row = parse_row(issue, cloud)?;
    let f = issue.get("fields").unwrap_or(&Value::Null);
    let description = match issue
        .pointer("/renderedFields/description")
        .and_then(Value::as_str)
    {
        Some(h) => html_to_text(h, MAX_TEXT),
        None => plain(s(f, "description").unwrap_or("")),
    };
    let list = comments
        .get("comments")
        .and_then(Value::as_array)
        .map(Vec::as_slice)
        .unwrap_or_default();
    let mut out: Vec<Comment> = list
        .iter()
        .filter_map(|c| {
            let id = id_of(c)?;
            let raw = s(c, "body").unwrap_or("");
            let text = match s(c, "renderedBody") {
                Some(h) => html_to_text(h, MAX_TEXT),
                None => plain(raw),
            };
            let author = c
                .get("author")
                .and_then(|a| parse_user(a, cloud))
                .unwrap_or(User {
                    id: String::new(),
                    name: "?".into(),
                });
            Some(Comment {
                id,
                mentions_me: me.iter().any(|m| super::mentions_me(raw, m, cloud)),
                author,
                created: s(c, "created").map(to_rfc3339).unwrap_or_default(),
                text,
            })
        })
        .take(DETAIL_COMMENTS as usize)
        .collect();
    // 최신순으로 받았으니 뒤집어 오래된 순으로.
    out.reverse();
    let total = comments
        .get("total")
        .and_then(Value::as_u64)
        .unwrap_or(out.len() as u64);
    Some(IssueDetail {
        row,
        description,
        comments: out,
        comment_total: total,
    })
}

/// 그린 HTML이 없을 때: wiki 원문을 그대로 자른다.
fn plain(raw: &str) -> String {
    let mut t: String = raw.trim().chars().take(MAX_TEXT).collect();
    if raw.trim().chars().count() > MAX_TEXT {
        t.push('…');
    }
    t
}

/// `{ transitions: [{ id, name, to: { name, statusCategory } }] }`.
pub fn parse_transitions(res: &Value) -> Vec<Transition> {
    res.get("transitions")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|t| {
            Some(Transition {
                id: id_of(t)?,
                name: s(t, "name").unwrap_or("").to_owned(),
                to: t.get("to").map(parse_status).unwrap_or(StatusRef {
                    name: String::new(),
                    category: Category::Todo,
                }),
            })
        })
        .collect()
}

/// 사람 검색 응답(배열) → 최대 [`MAX_USERS`]명.
pub fn parse_users(res: &Value, cloud: bool) -> Vec<User> {
    res.as_array()
        .into_iter()
        .flatten()
        .filter_map(|u| parse_user(u, cloud))
        .take(MAX_USERS)
        .collect()
}

/// `/filter/favourite` 배열 → 필터. JQL이 없는 필터는 뺀다.
pub fn parse_filters(res: &Value) -> Vec<Filter> {
    res.as_array()
        .into_iter()
        .flatten()
        .filter_map(|f| {
            Some(Filter {
                id: id_of(f)?,
                name: s(f, "name").unwrap_or("").to_owned(),
                jql: s(f, "jql")?.to_owned(),
            })
        })
        .collect()
}

/// 배열 또는 `{ values: [...] }`(Cloud 페이지 응답)의 항목들.
pub fn items(res: &Value) -> &[Value] {
    res.as_array()
        .or_else(|| res.get("values").and_then(Value::as_array))
        .map(Vec::as_slice)
        .unwrap_or_default()
}

pub fn parse_projects(res: &Value) -> Vec<ProjectRef> {
    items(res)
        .iter()
        .filter_map(|p| {
            Some(ProjectRef {
                key: s(p, "key")?.to_owned(),
                name: s(p, "name").unwrap_or("").to_owned(),
            })
        })
        .collect()
}

/// 이름이 같은 상태는 하나만(Cloud는 프로젝트마다 같은 이름의 상태가 따로 있다. 칩은 이름으로 거른다).
pub fn parse_statuses(res: &Value) -> Vec<StatusItem> {
    let mut out: Vec<StatusItem> = Vec::new();
    for v in items(res) {
        let Some(id) = id_of(v) else { continue };
        let st = parse_status(v);
        if st.name.is_empty() || out.iter().any(|o| o.name == st.name) {
            continue;
        }
        out.push(StatusItem {
            id,
            name: st.name,
            category: st.category,
        });
    }
    out
}

/// 유형·우선순위. 이름이 같은 것은 하나만.
pub fn parse_id_names(res: &Value) -> Vec<IdName> {
    let mut out: Vec<IdName> = Vec::new();
    for v in items(res) {
        if let Some(x) = parse_id_name(v)
            && !out.iter().any(|o| o.name == x.name)
        {
            out.push(x);
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    #[test]
    fn issue_keys() {
        for ok in ["PW-1", "A-0", "AB_2C-123"] {
            assert!(is_issue_key(ok), "{ok}");
        }
        for bad in [
            "",
            "pw-1",
            "PW",
            "PW-",
            "-1",
            "1PW-1",
            "PW-1a",
            "PW-1/../x",
            "PW-1-2",
            "P W-1",
            "PW-%31",
        ] {
            assert!(!is_issue_key(bad), "{bad}");
        }
    }

    #[test]
    fn times_become_rfc3339_utc() {
        assert_eq!(
            to_rfc3339("2026-12-02T10:00:00.000+0900"),
            "2026-12-02T01:00:00Z"
        );
        assert_eq!(to_rfc3339("2026-12-02T01:00:00Z"), "2026-12-02T01:00:00Z");
        assert_eq!(to_rfc3339("어제"), "어제");
    }

    /// Cloud 검색 응답(`GET /rest/api/2/search/jql`, spec 9장 모양).
    fn cloud_search() -> Value {
        json!({
            "issues": [{
                "id": "10010", "key": "PW-12",
                "fields": {
                    "summary": "로그인 버그",
                    "status": { "id": "3", "name": "In Progress", "statusCategory": { "id": 4, "key": "indeterminate" } },
                    "priority": { "id": "3", "name": "Medium" },
                    "issuetype": { "id": "10001", "name": "Bug" },
                    "assignee": { "accountId": "557058:abc", "displayName": "Kim" },
                    "reporter": { "accountId": "557058:def", "displayName": "Lee" },
                    "updated": "2026-12-02T10:00:00.000+0900",
                    "duedate": "2026-12-10",
                    "parent": { "key": "PW-1", "fields": { "summary": "에픽" } }
                }
            }, { "key": "bad key" }],
            "nextPageToken": "tok-2",
            "isLast": false
        })
    }

    /// Server/DC 검색 응답(`GET /rest/api/2/search`).
    fn server_search() -> Value {
        json!({
            "startAt": 50, "maxResults": 50, "total": 101,
            "issues": [{
                "key": "OPS-7",
                "fields": {
                    "summary": "배포",
                    "status": { "name": "Done", "statusCategory": { "key": "done" } },
                    "priority": null,
                    "issuetype": { "id": 3, "name": "Task" },
                    "assignee": null,
                    "reporter": { "name": "lee", "key": "JIRAUSER2", "displayName": "Lee" },
                    "updated": "2026-12-01T09:00:00.000+0000",
                    "duedate": null
                }
            }]
        })
    }

    #[test]
    fn parses_cloud_rows_and_token() {
        let page = parse_search(&cloud_search(), true);
        assert_eq!(page.issues.len(), 1, "키가 이상한 줄은 버린다");
        assert_eq!(page.next_page_token.as_deref(), Some("tok-2"));
        assert_eq!(page.total, None);
        let v = serde_json::to_value(&page.issues[0]).unwrap();
        assert_eq!(
            v,
            json!({
                "key": "PW-12", "summary": "로그인 버그",
                "status": { "name": "In Progress", "category": "in_progress" },
                "priority": { "id": "3", "name": "Medium" },
                "issue_type": { "id": "10001", "name": "Bug" },
                "assignee": { "id": "557058:abc", "name": "Kim" },
                "reporter": { "id": "557058:def", "name": "Lee" },
                "updated": "2026-12-02T01:00:00Z",
                "due": "2026-12-10",
                "parent": { "key": "PW-1", "summary": "에픽" }
            })
        );
        let mut last = cloud_search();
        last["isLast"] = json!(true);
        assert_eq!(parse_search(&last, true).next_page_token, None);
    }

    #[test]
    fn parses_server_rows_and_start_at() {
        let page = parse_search(&server_search(), false);
        assert_eq!(page.total, Some(101));
        assert_eq!(page.next_page_token.as_deref(), Some("51"));
        let v = serde_json::to_value(&page.issues[0]).unwrap();
        assert_eq!(
            v,
            json!({
                "key": "OPS-7", "summary": "배포",
                "status": { "name": "Done", "category": "done" },
                "issue_type": { "id": "3", "name": "Task" },
                "reporter": { "id": "lee", "name": "Lee" },
                "updated": "2026-12-01T09:00:00Z"
            })
        );
        let mut end = server_search();
        end["startAt"] = json!(100);
        assert_eq!(parse_search(&end, false).next_page_token, None);
    }

    #[test]
    fn parses_detail_with_comments_oldest_first() {
        let mut issue = cloud_search()["issues"][0].clone();
        issue["fields"]["description"] = json!("h1. raw");
        issue["renderedFields"] = json!({ "description": "<h1>제목</h1><p>본문 &amp; 끝</p>" });
        let comments = json!({
            "total": 25,
            "comments": [
                { "id": "2", "author": { "accountId": "a2", "displayName": "Park" }, "created": "2026-12-02T02:00:00.000+0000",
                  "body": "[~accountid:557058:abc] 봐 주세요", "renderedBody": "<p><a href=\"#\">@Kim</a> 봐 주세요</p>" },
                { "id": 1, "author": { "accountId": "a1", "displayName": "Lee" }, "created": "2026-12-02T01:00:00.000+0000",
                  "body": "첫 댓글" }
            ]
        });
        let d = parse_detail(&issue, &comments, true, &["557058:abc".into()]).unwrap();
        assert_eq!(d.description, "## 제목\n\n본문 & 끝");
        assert_eq!(
            d.row.parent,
            Some(ParentRef {
                key: "PW-1".into(),
                summary: "에픽".into()
            })
        );
        assert_eq!(d.comment_total, 25);
        assert_eq!(d.comments[0].id, "1");
        assert_eq!(d.comments[0].text, "첫 댓글");
        assert!(!d.comments[0].mentions_me);
        assert_eq!(d.comments[1].text, "@Kim 봐 주세요");
        assert!(d.comments[1].mentions_me);
        let v = serde_json::to_value(&d).unwrap();
        assert_eq!(v["key"], "PW-12", "줄 필드가 평평하게 펼쳐진다");
        assert_eq!(v["parent"], json!({ "key": "PW-1", "summary": "에픽" }));
        assert_eq!(
            serde_json::to_string(&d)
                .unwrap()
                .matches("\"parent\"")
                .count(),
            1,
            "parent는 한 번만"
        );
        assert_eq!(
            v["comments"][1]["author"],
            json!({ "id": "a2", "name": "Park" })
        );
        assert_eq!(v["comments"][1]["created"], "2026-12-02T02:00:00Z");

        // Server: parent·에픽은 숨긴다, 그린 HTML이 없으면 원문.
        let mut s_issue = server_search()["issues"][0].clone();
        s_issue["fields"]["parent"] = json!({ "key": "OPS-1" });
        s_issue["fields"]["description"] = json!("그냥 글");
        let d = parse_detail(&s_issue, &json!({ "comments": [] }), false, &[]).unwrap();
        assert_eq!(d.row.parent, None);
        assert_eq!(d.description, "그냥 글");
        assert_eq!(d.comment_total, 0);
    }

    #[test]
    fn parses_transitions_users_filters_fields() {
        let t = parse_transitions(&json!({ "transitions": [
            { "id": "21", "name": "Start", "to": { "name": "In Progress", "statusCategory": { "key": "indeterminate" } } },
            { "name": "no id" }
        ] }));
        assert_eq!(
            serde_json::to_value(&t).unwrap(),
            json!([{ "id": "21", "name": "Start", "to": { "name": "In Progress", "category": "in_progress" } }])
        );

        let many: Vec<Value> = (0..15)
            .map(|i| json!({ "accountId": format!("a{i}"), "displayName": format!("U{i}") }))
            .collect();
        let users = parse_users(&Value::Array(many), true);
        assert_eq!(users.len(), MAX_USERS);
        assert_eq!(
            parse_users(&json!([{ "name": "kim", "displayName": "Kim" }]), false),
            vec![User {
                id: "kim".into(),
                name: "Kim".into()
            }]
        );

        let f = parse_filters(&json!([
            { "id": "10000", "name": "우리 팀", "jql": "project = PW" },
            { "id": "10001", "name": "jql 없음" }
        ]));
        assert_eq!(f.len(), 1);
        assert_eq!(f[0].jql, "project = PW");
        assert!(!format!("{f:?}").contains("project"));

        // Cloud `/project/search`는 `values`, Server `/project`는 배열.
        assert_eq!(
            parse_projects(
                &json!({ "values": [{ "key": "PW", "name": "Pitwall" }], "isLast": true })
            ),
            parse_projects(&json!([{ "key": "PW", "name": "Pitwall" }]))
        );
        let st = parse_statuses(&json!([
            { "id": "1", "name": "To Do", "statusCategory": { "key": "new" } },
            { "id": "10001", "name": "To Do", "statusCategory": { "key": "new" } },
            { "id": "3", "name": "Done", "statusCategory": { "key": "done" } }
        ]));
        assert_eq!(st.len(), 2);
        assert_eq!(st[1].category, Category::Done);
        assert_eq!(
            parse_id_names(&json!({ "values": [{ "id": "3", "name": "Medium" }, { "id": "4", "name": "Medium" }] })).len(),
            1
        );
    }
}
