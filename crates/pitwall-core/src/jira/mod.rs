//! Jira 알림 (DESIGN.md M6.5-J1, 7.3 "주기 확인 예외").
//!
//! [`check_once`]는 한 사이트에 한 번 묻는다: 최근 N분 동안 나에게 할당된 이슈와 댓글 멘션.
//! 중복 거르기는 [`seen`]이, 주기·조건은 서버 폴러가 맡는다. 이 모듈은 스스로 돌지 않는다.

pub mod client;
pub mod seen;
pub mod workspace;

use serde::Serialize;
use serde_json::Value;
use uuid::Uuid;

use crate::accounts::probe::CheckError;
use crate::accounts::{Account, JiraKind, Secret};
pub use client::{Deadline, JiraHttp, UreqJira};

/// 한 번에 받는 할당 이슈 수. 이슈마다 변경 이력(`expand=changelog`)이 붙어 응답이 크므로
/// 256 KiB 상한 안에 들도록 작게 둔다.
pub const MAX_ASSIGNED: u32 = 20;
/// 멘션 후보 이슈 수.
pub const MAX_MENTION_CANDIDATES: u32 = 20;
/// 후보마다 읽는 최신 댓글 수.
pub const MAX_COMMENTS: u32 = 10;
/// 한 사이트 확인([`check_once`]) 전체 시간. 넘으면 남은 요청을 보내지 않는다.
pub const CHECK_DEADLINE: std::time::Duration = std::time::Duration::from_secs(30);
/// 알림에 붙이는 댓글 앞부분 길이(글자).
pub const EXCERPT_CHARS: usize = 80;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum NoticeKind {
    Assigned,
    Mentioned,
}

/// 알릴 일 하나.
#[derive(Clone, PartialEq, Eq, Serialize)]
pub struct Notice {
    pub site_id: Uuid,
    /// Jira 사이트가 여럿일 때 알림 앞에 붙일 사이트 이름. 하나면 없다(서버가 채운다).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub site: Option<String>,
    pub kind: NoticeKind,
    pub issue_key: String,
    pub summary: String,
    /// 한 사람(할당한 사람, 댓글 쓴 사람)의 표시 이름.
    pub actor: String,
    /// 멘션 댓글 앞부분. 로그에 넣지 않는다.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub excerpt: Option<String>,
    pub url: String,
    /// 본 것 기록 키: `assigned:<key>:<시각>`, `mentioned:<comment id>`.
    pub key: String,
    /// 그 일이 Jira에서 일어난 시각(할당 변경·댓글·이슈 생성). 못 읽으면 없다 (M6.5-J2).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub at: Option<jiff::Timestamp>,
    /// 확인할 때의 이슈 상태 (M6.5-J2).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub status: Option<workspace::StatusRef>,
}

/// Jira 시각(`2026-12-02T10:00:00.000+0900`) 또는 RFC 3339 → UTC.
pub fn parse_jira_time(raw: &str) -> Option<jiff::Timestamp> {
    raw.parse().ok()
}

fn issue_status(issue: &Value) -> Option<workspace::StatusRef> {
    issue
        .pointer("/fields/status")
        .filter(|v| v.is_object())
        .map(workspace::parse_status)
}

impl std::fmt::Debug for Notice {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Notice")
            .field("kind", &self.kind)
            .field("issue_key", &self.issue_key)
            .field("key", &self.key)
            .finish_non_exhaustive()
    }
}

pub(crate) fn is_cloud(account: &Account) -> bool {
    account.kind == Some(JiraKind::Cloud)
}

/// JQL 검색 경로. Cloud는 새 `/search/jql`(예전 `/search`는 제거 중), Server/DC는 `/search`.
fn search_path(account: &Account, jql: &str, fields: &str, max: u32, changelog: bool) -> String {
    let base = if is_cloud(account) {
        "/rest/api/2/search/jql"
    } else {
        "/rest/api/2/search"
    };
    let mut q = format!(
        "{base}?jql={}&fields={}&maxResults={max}",
        encode(jql),
        encode(fields)
    );
    if changelog {
        q.push_str("&expand=changelog");
    }
    q
}

/// 쿼리 값 인코딩 (영숫자와 `-._~` 외에는 `%XX`).
pub(crate) fn encode(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for b in text.bytes() {
        if b.is_ascii_alphanumeric() || b"-._~".contains(&b) {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

/// 사용자 식별: Cloud는 accountId, Server는 name. 표시 이름은 displayName.
fn user_id(v: &Value, cloud: bool) -> Option<&str> {
    let k = if cloud { "accountId" } else { "name" };
    v.get(k).and_then(Value::as_str)
}

fn display(v: &Value, cloud: bool) -> String {
    v.get("displayName")
        .and_then(Value::as_str)
        .or_else(|| user_id(v, cloud))
        .unwrap_or("?")
        .to_owned()
}

/// 댓글 본문에 내 멘션 표시가 있는지. Cloud `[~accountid:<id>]`, Server `[~<name>]`.
pub fn mentions_me(body: &str, me: &str, cloud: bool) -> bool {
    let mark = if cloud {
        format!("[~accountid:{me}]")
    } else {
        format!("[~{me}]")
    };
    body.contains(&mark)
}

fn excerpt(body: &str) -> String {
    let flat: String = body.split_whitespace().collect::<Vec<_>>().join(" ");
    let mut out: String = flat.chars().take(EXCERPT_CHARS).collect();
    if flat.chars().count() > EXCERPT_CHARS {
        out.push('…');
    }
    out
}

/// Jira 시각 문자열 → 그대로 비교·키로 쓴다(같은 서버가 같은 형식으로 준다).
fn str_field<'a>(v: &'a Value, path: &[&str]) -> Option<&'a str> {
    let mut cur = v;
    for p in path {
        cur = cur.get(*p)?;
    }
    cur.as_str()
}

/// [`check_once`] 결과.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CheckResult {
    pub notices: Vec<Notice>,
    /// 일부 요청(멘션 후보의 댓글)이 실패했다. 서버는 이때 기준 시각을 넘기지 않아 다음에 다시 묻는다.
    pub complete: bool,
}

/// 멘션 댓글 시각을 거를 때 Jira 서버와 이 PC의 시계 차이를 봐주는 여유(분). 중복은 본 것 기록이 막는다.
const CLOCK_SLACK_MINUTES: i64 = 5;

/// "나"를 가리킬 수 있는 값들: Cloud는 accountId, Server/DC는 name과 key(Jira 8+ 사용자는 `JIRAUSER…` key).
pub(crate) fn my_ids(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
) -> Result<Vec<String>, CheckError> {
    let me = http.get(account, secret, "/rest/api/2/myself")?;
    let mut ids: Vec<String> = ["accountId", "name", "key"]
        .iter()
        .filter_map(|k| me.get(*k).and_then(Value::as_str).map(str::to_owned))
        .collect();
    if let Some(login) = &account.login {
        ids.push(login.clone());
    }
    ids.sort();
    ids.dedup();
    Ok(ids)
}

pub(crate) fn is_me(user: &Value, ids: &[String]) -> bool {
    ["accountId", "name", "key"].iter().any(|k| {
        user.get(*k)
            .and_then(Value::as_str)
            .is_some_and(|v| ids.iter().any(|id| id == v))
    })
}

/// 한 사이트에 최근 `since_minutes`분 동안의 할당·멘션을 묻는다. 중복 거르기는 하지 않는다.
/// [`CHECK_DEADLINE`] 안에 끝낸다: 검색 전에 넘으면 `unreachable`, 댓글을 읽다 넘으면 읽은 데까지(`complete: false`).
pub fn check_once(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
    since_minutes: u32,
) -> Result<CheckResult, CheckError> {
    check_until(http, account, secret, since_minutes, CHECK_DEADLINE)
}

fn check_until(
    http: &dyn JiraHttp,
    account: &Account,
    secret: &Secret,
    since_minutes: u32,
    limit: std::time::Duration,
) -> Result<CheckResult, CheckError> {
    let http = &Deadline::after(http, limit);
    let cloud = is_cloud(account);
    let ids = my_ids(http, account, secret)?;
    let n = since_minutes.clamp(2, 1440);
    let browse = |key: &str| format!("{}/browse/{key}", account.base_url);
    let mut out = Vec::new();
    let mut complete = true;

    // 1. 할당: 담당자가 나로 바뀐 것 + 나에게 할당된 채 만들어진 것.
    let jql = format!(
        "(assignee CHANGED TO currentUser() AFTER -{n}m) OR (assignee = currentUser() AND created >= -{n}m) ORDER BY updated DESC"
    );
    let res = http.get(
        account,
        secret,
        &search_path(
            account,
            &jql,
            "summary,assignee,reporter,created,status",
            MAX_ASSIGNED,
            true,
        ),
    )?;
    for issue in res
        .get("issues")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
    {
        // 키는 경로·링크에 그대로 들어간다. 모양이 다르면 건너뛴다.
        let Some(key) = issue
            .get("key")
            .and_then(Value::as_str)
            .filter(|k| workspace::is_issue_key(k))
        else {
            continue;
        };
        let fields = issue.get("fields").cloned().unwrap_or(Value::Null);
        let summary = str_field(&fields, &["summary"]).unwrap_or("").to_owned();
        // 담당자가 나로 바뀐 변경 중 가장 최근 것 (histories 순서는 믿지 않고 시각으로 고른다).
        // Server/DC의 `to`는 user key라 name·key를 모두 본다.
        let change = issue
            .pointer("/changelog/histories")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
            .filter(|h| {
                h.get("items")
                    .and_then(Value::as_array)
                    .into_iter()
                    .flatten()
                    .any(|it| {
                        it.get("field").and_then(Value::as_str) == Some("assignee")
                            && it
                                .get("to")
                                .and_then(Value::as_str)
                                .is_some_and(|to| ids.iter().any(|id| id == to))
                    })
            })
            .max_by_key(|h| h.get("created").and_then(Value::as_str).unwrap_or(""));
        let (actor, at, actor_is_me) = match change {
            Some(h) => {
                let author = h.get("author").cloned().unwrap_or(Value::Null);
                (
                    display(&author, cloud),
                    h.get("created").and_then(Value::as_str).unwrap_or(""),
                    is_me(&author, &ids),
                )
            }
            None => {
                let reporter = fields.get("reporter").cloned().unwrap_or(Value::Null);
                (
                    display(&reporter, cloud),
                    str_field(&fields, &["created"]).unwrap_or(""),
                    is_me(&reporter, &ids),
                )
            }
        };
        if actor_is_me || at.is_empty() {
            continue;
        }
        out.push(Notice {
            site_id: account.id,
            site: None,
            kind: NoticeKind::Assigned,
            issue_key: key.to_owned(),
            summary,
            actor,
            excerpt: None,
            url: browse(key),
            key: format!("assigned:{key}:{at}"),
            at: parse_jira_time(at),
            status: issue_status(issue),
        });
    }

    // 2. 멘션 후보 → 최신 댓글에서 실제 멘션 확인.
    let jql = format!("comment ~ currentUser() AND updated >= -{n}m ORDER BY updated DESC");
    let res = http.get(
        account,
        secret,
        &search_path(
            account,
            &jql,
            "summary,updated,status",
            MAX_MENTION_CANDIDATES,
            false,
        ),
    )?;
    let since = jiff::Timestamp::now()
        - jiff::SignedDuration::from_mins(i64::from(n) + CLOCK_SLACK_MINUTES);
    for issue in res
        .get("issues")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
    {
        // 키는 경로·링크에 그대로 들어간다. 모양이 다르면 건너뛴다.
        let Some(key) = issue
            .get("key")
            .and_then(Value::as_str)
            .filter(|k| workspace::is_issue_key(k))
        else {
            continue;
        };
        let summary = str_field(issue, &["fields", "summary"])
            .unwrap_or("")
            .to_owned();
        // 이슈 하나의 댓글을 못 읽어도 다른 결과는 살린다. 기준 시각은 넘기지 않는다.
        let Ok(comments) = http.get(
            account,
            secret,
            &format!(
                "/rest/api/2/issue/{}/comment?orderBy=-created&maxResults={MAX_COMMENTS}",
                encode(key)
            ),
        ) else {
            complete = false;
            continue;
        };
        for c in comments
            .get("comments")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
        {
            let created = c.get("created").and_then(Value::as_str).unwrap_or("");
            // Jira 형식(`2026-12-02T01:00:00.000+0900`), 안 되면 RFC 3339. 시각을 못 읽으면 예전 댓글로 보고 건너뛴다.
            let at = parse_jira_time(created);
            let recent = at.is_some_and(|t| t >= since);
            let body = c.get("body").and_then(Value::as_str).unwrap_or("");
            let author = c.get("author").cloned().unwrap_or(Value::Null);
            if !recent || is_me(&author, &ids) || !ids.iter().any(|id| mentions_me(body, id, cloud))
            {
                continue;
            }
            let Some(id) = c.get("id").and_then(Value::as_str) else {
                continue;
            };
            out.push(Notice {
                site_id: account.id,
                site: None,
                kind: NoticeKind::Mentioned,
                issue_key: key.to_owned(),
                summary: summary.clone(),
                actor: display(&author, cloud),
                excerpt: Some(excerpt(body)),
                url: browse(key),
                key: format!("mentioned:{id}"),
                at,
                status: issue_status(issue),
            });
        }
    }
    Ok(CheckResult {
        notices: out,
        complete,
    })
}

#[cfg(test)]
pub(crate) mod tests {
    use std::sync::Mutex;

    use serde_json::json;

    use super::*;
    use crate::accounts::Provider;

    #[test]
    fn legacy_offsets_preserve_the_same_instant_and_fraction() {
        let utc = parse_jira_time("2026-12-01T15:15:00.123456789Z").unwrap();
        for raw in [
            "2026-12-02T00:15:00.123456789+0900",
            "2026-12-01T10:15:00.123456789-05:00",
        ] {
            assert_eq!(parse_jira_time(raw), Some(utc));
        }
        assert_eq!(
            serde_json::to_string(&utc).unwrap(),
            r#""2026-12-01T15:15:00.123456789Z""#
        );
        assert_eq!(parse_jira_time("2026-12-02T00:15:00"), None);
    }

    /// 경로 앞부분으로 응답을 고르는 가짜 Jira. 받은 경로를 기록한다.
    pub(crate) struct FakeJira {
        pub routes: Vec<(&'static str, Value)>,
        pub calls: Mutex<Vec<String>>,
    }

    impl JiraHttp for FakeJira {
        fn get(&self, _: &Account, _: &Secret, path: &str) -> Result<Value, CheckError> {
            self.calls.lock().unwrap().push(path.to_owned());
            for (prefix, v) in &self.routes {
                if path.contains(prefix) {
                    return Ok(v.clone());
                }
            }
            Ok(json!({ "issues": [], "comments": [] }))
        }
    }

    /// 요청마다 `delay`만큼 늦게 답하는 가짜(마감 테스트용). 받은 경로 수를 센다.
    pub(crate) struct Slow<'a> {
        pub inner: &'a dyn JiraHttp,
        pub delay: std::time::Duration,
        pub calls: std::sync::atomic::AtomicUsize,
    }

    impl<'a> Slow<'a> {
        pub(crate) fn new(inner: &'a dyn JiraHttp, delay_ms: u64) -> Self {
            Slow {
                inner,
                delay: std::time::Duration::from_millis(delay_ms),
                calls: Default::default(),
            }
        }

        pub(crate) fn count(&self) -> usize {
            self.calls.load(std::sync::atomic::Ordering::SeqCst)
        }
    }

    impl JiraHttp for Slow<'_> {
        fn get(&self, a: &Account, s: &Secret, path: &str) -> Result<Value, CheckError> {
            self.calls.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            std::thread::sleep(self.delay);
            self.inner.get(a, s, path)
        }
    }

    pub(crate) fn jira(kind: JiraKind, me: &str) -> Account {
        Account {
            id: Uuid::nil(),
            provider: Provider::Jira,
            kind: Some(kind),
            base_url: "https://jira.corp".into(),
            email: None,
            label: None,
            allow_insecure: false,
            login: Some(me.into()),
            display_name: None,
            verified_at: None,
        }
    }

    fn secret() -> Secret {
        Secret::new("t".into())
    }

    fn now_iso() -> String {
        jiff::Timestamp::now()
            .strftime("%Y-%m-%dT%H:%M:%S%.3f+0000")
            .to_string()
    }

    fn assigned_issue(key: &str, author: &str, to: &str) -> Value {
        json!({ "key": key, "fields": { "summary": "로그인 버그", "reporter": { "name": "lee", "displayName": "Lee" }, "created": "2026-11-01T00:00:00.000+0000",
                "status": { "name": "In Progress", "statusCategory": { "key": "indeterminate" } } },
            "changelog": { "histories": [
                { "author": { "name": author, "displayName": author.to_uppercase() }, "created": "2026-12-02T01:00:00.000+0000",
                  "items": [ { "field": "assignee", "to": to } ] } ] } })
    }

    #[test]
    fn assigned_change_is_notified_with_actor() {
        let f = FakeJira {
            routes: vec![(
                "assignee%20CHANGED",
                json!({ "issues": [assigned_issue("PW-45", "kim", "me")] }),
            )],
            calls: Mutex::default(),
        };
        let n = check_once(&f, &jira(JiraKind::Server, "me"), &secret(), 6)
            .unwrap()
            .notices;
        assert_eq!(n.len(), 1);
        assert_eq!(n[0].kind, NoticeKind::Assigned);
        assert_eq!(n[0].actor, "KIM");
        assert_eq!(n[0].url, "https://jira.corp/browse/PW-45");
        assert_eq!(n[0].key, "assigned:PW-45:2026-12-02T01:00:00.000+0000");
        let v = serde_json::to_value(&n[0]).unwrap();
        assert_eq!(v["at"], "2026-12-02T01:00:00Z", "할당 변경 시각");
        assert_eq!(
            v["status"],
            json!({ "name": "In Progress", "category": "in_progress" })
        );
        assert!(
            f.calls.lock().unwrap()[1]
                .contains("fields=summary%2Cassignee%2Creporter%2Ccreated%2Cstatus")
        );
    }

    #[test]
    fn created_and_mention_times_are_kept() {
        let created = json!({ "key": "PW-50", "fields": { "summary": "s", "reporter": { "name": "park" }, "created": "2026-12-02T11:00:00.000+0900" }, "changelog": { "histories": [] } });
        let comment_at = jiff::Timestamp::now() - jiff::SignedDuration::from_mins(1);
        let f = FakeJira {
            routes: vec![
                ("assignee%20CHANGED", json!({ "issues": [created] })),
                (
                    "comment%20~",
                    json!({ "issues": [ { "key": "PW-12", "fields": { "summary": "s" } } ] }),
                ),
                (
                    "/comment?",
                    json!({ "comments": [ { "id": "77", "created": comment_at.strftime("%Y-%m-%dT%H:%M:%S%.3f+0000").to_string(), "author": { "name": "lee" }, "body": "[~me]" } ] }),
                ),
            ],
            calls: Mutex::default(),
        };
        let n = check_once(&f, &jira(JiraKind::Server, "me"), &secret(), 6)
            .unwrap()
            .notices;
        assert_eq!(
            n[0].at.map(|t| t.to_string()),
            Some("2026-12-02T02:00:00Z".into()),
            "만들 때 할당은 이슈 생성 시각"
        );
        assert_eq!(n[0].status, None, "상태가 없으면 비운다");
        assert_eq!(
            n[1].at.map(|t| t.as_millisecond()),
            Some(comment_at.as_millisecond()),
            "멘션은 댓글 시각"
        );
    }

    #[test]
    fn created_assigned_to_me_is_notified() {
        let issue = json!({ "key": "PW-50", "fields": { "summary": "새 이슈", "reporter": { "name": "park", "displayName": "Park" }, "created": "2026-12-02T02:00:00.000+0000" }, "changelog": { "histories": [] } });
        let f = FakeJira {
            routes: vec![("assignee%20CHANGED", json!({ "issues": [issue] }))],
            calls: Mutex::default(),
        };
        let n = check_once(&f, &jira(JiraKind::Server, "me"), &secret(), 6)
            .unwrap()
            .notices;
        assert_eq!(n[0].actor, "Park");
        assert_eq!(n[0].key, "assigned:PW-50:2026-12-02T02:00:00.000+0000");
    }

    #[test]
    fn own_actions_are_not_notified() {
        let mine_created = json!({ "key": "PW-1", "fields": { "summary": "s", "reporter": { "name": "me" }, "created": "2026-12-02T02:00:00.000+0000" }, "changelog": { "histories": [] } });
        let f = FakeJira {
            routes: vec![
                (
                    "assignee%20CHANGED",
                    json!({ "issues": [assigned_issue("PW-2", "me", "me"), mine_created] }),
                ),
                (
                    "comment%20~",
                    json!({ "issues": [ { "key": "PW-3", "fields": { "summary": "s" } } ] }),
                ),
                (
                    "/comment?",
                    json!({ "comments": [ { "id": "9", "created": now_iso(), "author": { "name": "me" }, "body": "[~me] 메모" } ] }),
                ),
            ],
            calls: Mutex::default(),
        };
        assert!(
            check_once(&f, &jira(JiraKind::Server, "me"), &secret(), 6)
                .unwrap()
                .notices
                .is_empty()
        );
    }

    #[test]
    fn mention_markup_cloud_and_server() {
        assert!(mentions_me(
            "hi [~accountid:557058:abc] ok",
            "557058:abc",
            true
        ));
        assert!(!mentions_me("hi [~557058:abc]", "557058:abc", true));
        assert!(mentions_me("hi [~kim]", "kim", false));
        assert!(!mentions_me("hi [~kimchi]", "kim", false));

        let body = format!("[~accountid:acc1] 이것 좀 봐 주세요 {}", "길게 ".repeat(40));
        let f = FakeJira {
            routes: vec![
                (
                    "comment%20~",
                    json!({ "issues": [ { "key": "PW-12", "fields": { "summary": "s" } } ] }),
                ),
                (
                    "/comment?",
                    json!({ "comments": [ { "id": "77", "created": now_iso(), "author": { "accountId": "acc2", "displayName": "Lee" }, "body": body } ] }),
                ),
            ],
            calls: Mutex::default(),
        };
        let n = check_once(&f, &jira(JiraKind::Cloud, "acc1"), &secret(), 6)
            .unwrap()
            .notices;
        assert_eq!(n.len(), 1);
        assert_eq!(n[0].kind, NoticeKind::Mentioned);
        assert_eq!(n[0].actor, "Lee");
        assert_eq!(n[0].key, "mentioned:77");
        let ex = n[0].excerpt.as_deref().unwrap();
        assert!(ex.chars().count() <= EXCERPT_CHARS + 1 && ex.ends_with('…'));
    }

    #[test]
    fn comment_older_than_window_is_ignored() {
        let f = FakeJira {
            routes: vec![
                (
                    "comment%20~",
                    json!({ "issues": [ { "key": "PW-12", "fields": { "summary": "s" } } ] }),
                ),
                (
                    "/comment?",
                    json!({ "comments": [ { "id": "1", "created": "2020-01-01T00:00:00.000+0000", "author": { "name": "lee" }, "body": "[~me]" } ] }),
                ),
            ],
            calls: Mutex::default(),
        };
        assert!(
            check_once(&f, &jira(JiraKind::Server, "me"), &secret(), 6)
                .unwrap()
                .notices
                .is_empty()
        );
    }

    #[test]
    fn cloud_uses_search_jql_server_uses_search() {
        for (kind, want) in [
            (JiraKind::Cloud, "/rest/api/2/search/jql?"),
            (JiraKind::Server, "/rest/api/2/search?"),
        ] {
            let f = FakeJira {
                routes: vec![],
                calls: Mutex::default(),
            };
            check_once(&f, &jira(kind, "me"), &secret(), 1).unwrap();
            let calls = f.calls.lock().unwrap();
            assert_eq!(
                calls.len(),
                3,
                "myself + 검색 2번, 후보가 없으면 댓글 요청 없음"
            );
            assert_eq!(calls[0], "/rest/api/2/myself");
            assert!(calls[1..].iter().all(|c| c.starts_with(want)), "{calls:?}");
            assert!(calls[1].contains("expand=changelog"));
            assert!(calls[1].contains("-2m"), "최소 2분: {}", calls[1]);
        }
    }

    #[test]
    fn excerpt_not_in_debug() {
        let n = Notice {
            site_id: Uuid::nil(),
            kind: NoticeKind::Mentioned,
            issue_key: "PW-1".into(),
            summary: "s".into(),
            actor: "a".into(),
            site: None,
            excerpt: Some("비밀스러운 댓글".into()),
            url: "u".into(),
            key: "mentioned:1".into(),
            at: None,
            status: None,
        };
        assert!(!format!("{n:?}").contains("비밀스러운"));
    }

    #[test]
    fn server_changelog_uses_user_key_and_latest_change() {
        // 예전에 김이 나에게 할당 → 풀림 → 오늘 박이 다시 할당. histories는 오래된 것부터 온다.
        let issue = json!({ "key": "PW-9", "fields": { "summary": "s", "reporter": { "name": "me", "key": "JIRAUSER100" }, "created": "2026-01-01T00:00:00.000+0000" },
            "changelog": { "histories": [
                { "author": { "name": "kim", "key": "JIRAUSER1", "displayName": "Kim" }, "created": "2026-03-01T00:00:00.000+0000", "items": [ { "field": "assignee", "to": "JIRAUSER100" } ] },
                { "author": { "name": "kim", "key": "JIRAUSER1" }, "created": "2026-04-01T00:00:00.000+0000", "items": [ { "field": "assignee", "to": null } ] },
                { "author": { "name": "park", "key": "JIRAUSER2", "displayName": "Park" }, "created": "2026-12-02T01:00:00.000+0000", "items": [ { "field": "assignee", "to": "JIRAUSER100" } ] } ] } });
        let f = FakeJira {
            routes: vec![
                (
                    "/myself",
                    json!({ "name": "me", "key": "JIRAUSER100", "displayName": "Me" }),
                ),
                ("assignee%20CHANGED", json!({ "issues": [issue] })),
            ],
            calls: Mutex::default(),
        };
        let n = check_once(&f, &jira(JiraKind::Server, "me"), &secret(), 6)
            .unwrap()
            .notices;
        assert_eq!(n.len(), 1, "내가 보고한 이슈여도 남이 할당하면 알린다");
        assert_eq!(n[0].actor, "Park");
        assert_eq!(n[0].key, "assigned:PW-9:2026-12-02T01:00:00.000+0000");
    }

    #[test]
    fn failed_comment_fetch_keeps_other_results_but_is_incomplete() {
        struct Flaky;
        impl JiraHttp for Flaky {
            fn get(&self, _: &Account, _: &Secret, path: &str) -> Result<Value, CheckError> {
                if path.contains("/comment?") {
                    return Err(CheckError::Unreachable);
                }
                if path.contains("assignee%20CHANGED") {
                    return Ok(json!({ "issues": [assigned_issue("PW-1", "kim", "me")] }));
                }
                if path.contains("comment%20~") {
                    return Ok(
                        json!({ "issues": [ { "key": "PW-2", "fields": { "summary": "s" } } ] }),
                    );
                }
                Ok(json!({}))
            }
        }
        let r = check_once(&Flaky, &jira(JiraKind::Server, "me"), &secret(), 6).unwrap();
        assert_eq!(r.notices.len(), 1);
        assert!(!r.complete);
    }

    #[test]
    fn unreadable_comment_time_is_skipped() {
        let f = FakeJira {
            routes: vec![
                (
                    "comment%20~",
                    json!({ "issues": [ { "key": "PW-12", "fields": { "summary": "s" } } ] }),
                ),
                (
                    "/comment?",
                    json!({ "comments": [ { "id": "1", "created": "어제", "author": { "name": "lee" }, "body": "[~me]" } ] }),
                ),
            ],
            calls: Mutex::default(),
        };
        let r = check_once(&f, &jira(JiraKind::Server, "me"), &secret(), 6).unwrap();
        assert!(r.notices.is_empty());
    }

    #[test]
    fn check_stops_asking_after_the_deadline() {
        // 후보 100개, 요청마다 30ms(다 읽으면 3초 넘게 걸린다). 마감 1.5초면 댓글을 다 읽기 전에 멈추고,
        // 기준 시각은 넘기지 않는다. 마감 전 필수 요청(나·할당·댓글 검색)이 여유 있게 끝나도록 넉넉히 잡는다:
        // macOS CI는 sleep이 길게 늘어나 250ms 마감이 필수 요청 중에 지나 Unreachable이 난 적이 있다.
        let candidates: Vec<Value> = (1..=100)
            .map(|i| json!({ "key": format!("PW-{i}"), "fields": { "summary": "s" } }))
            .collect();
        let f = FakeJira {
            routes: vec![("comment%20~", json!({ "issues": candidates }))],
            calls: Mutex::default(),
        };
        let slow = Slow::new(&f, 30);
        let started = std::time::Instant::now();
        let r = check_until(
            &slow,
            &jira(JiraKind::Server, "me"),
            &secret(),
            6,
            std::time::Duration::from_millis(1500),
        )
        .unwrap();
        assert!(!r.complete, "다 읽지 못했다");
        assert!(slow.count() < 100, "{} 요청", slow.count());
        assert!(started.elapsed() < std::time::Duration::from_secs(5));
    }

    #[test]
    fn check_past_deadline_is_unreachable() {
        let f = FakeJira {
            routes: vec![],
            calls: Mutex::default(),
        };
        let r = check_until(
            &f,
            &jira(JiraKind::Server, "me"),
            &secret(),
            6,
            std::time::Duration::ZERO,
        );
        assert_eq!(r, Err(CheckError::Unreachable));
        assert!(f.calls.lock().unwrap().is_empty());
    }

    #[test]
    fn invalid_issue_keys_are_skipped() {
        let comment_at = jiff::Timestamp::now() - jiff::SignedDuration::from_mins(1);
        let f = FakeJira {
            routes: vec![
                (
                    "assignee%20CHANGED",
                    json!({ "issues": [assigned_issue("../x", "kim", "me"), assigned_issue("PW-1/../2", "kim", "me"), assigned_issue("PW-45", "kim", "me")] }),
                ),
                (
                    "comment%20~",
                    json!({ "issues": [ { "key": "pw-12", "fields": { "summary": "s" } }, { "key": "PW-12?x", "fields": {} } ] }),
                ),
                (
                    "/comment?",
                    json!({ "comments": [ { "id": "77", "created": comment_at.strftime("%Y-%m-%dT%H:%M:%S%.3f+0000").to_string(), "author": { "name": "lee" }, "body": "[~me]" } ] }),
                ),
            ],
            calls: Mutex::default(),
        };
        let n = check_once(&f, &jira(JiraKind::Server, "me"), &secret(), 6)
            .unwrap()
            .notices;
        assert_eq!(n.len(), 1, "{n:?}");
        assert_eq!(n[0].issue_key, "PW-45");
        assert!(
            !f.calls
                .lock()
                .unwrap()
                .iter()
                .any(|c| c.contains("/issue/")),
            "잘못된 키로 댓글을 묻지 않는다"
        );
    }
}
