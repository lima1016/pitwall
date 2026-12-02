//! 팀 현황과 담당자 바꾸기의 순수 함수 (M6.5-J3, spec `2026-12-02-jira-easy-design.md` 5·7·8장).
//!
//! 보드·스프린트·보드 설정·필드 목록 JSON 읽기, 범위 JQL, "멈춘 이슈" 규칙, 팀 세기, 담당자 본문.
//! 요청은 [`super::ops`]가 한다. 여기는 받은 JSON과 오늘 날짜만 본다.

use std::collections::HashMap;

use chrono::{DateTime, NaiveDate, Utc};
use serde::Serialize;
use serde_json::{Value, json};

use super::{Category, IdName, IssueRow, User, parse_row, to_rfc3339};
use crate::jira::parse_jira_time;

/// 보드 목록 상한.
pub const MAX_BOARDS: usize = 50;
/// 팀 현황 검색 한 페이지.
pub const TEAM_PAGE: u32 = 100;
/// 팀 현황 검색 최대 페이지 수.
pub const TEAM_PAGES: usize = 5;
/// 팀 현황으로 세는 최대 이슈 수. 넘으면 `too_many`.
pub const TEAM_MAX: usize = 500;
/// 팀원 줄마다 싣는 이슈 수.
pub const PERSON_ISSUES: usize = 30;
/// 먼저 챙길 이슈 수.
pub const ATTENTION_MAX: usize = 20;
/// "오래 안 움직임" 기준(일).
pub const STALE_DAYS: i64 = 14;
/// 앱이 보내는 "멈춤으로 볼 상태" 최대 개수.
pub const MAX_STALLED_STATUSES: usize = 50;
/// 팀 현황 검색 필드(플래그 필드 id가 있으면 뒤에 붙인다).
pub const TEAM_FIELDS: &str = "summary,status,priority,issuetype,assignee,updated,duedate";
/// Jira Software "Flagged" 필드의 사용자 정의 유형.
pub const FLAGGED_TYPE: &str = "com.atlassian.jira.plugin.system.customfieldtypes:multicheckboxes";
/// "Flagged" 필드 이름.
pub const FLAGGED_NAME: &str = "Flagged";

fn s<'a>(v: &'a Value, key: &str) -> Option<&'a str> {
    v.get(key).and_then(Value::as_str)
}

/// 숫자 또는 숫자 문자열 → `u64`.
fn num(v: Option<&Value>) -> Option<u64> {
    match v? {
        Value::Number(n) => n.as_u64(),
        Value::String(t) => t.parse().ok(),
        _ => None,
    }
}

// ---- 보드·스프린트 ----

/// 보드 하나. `type`은 Jira 값 그대로(`scrum`·`kanban`·`simple`…).
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Board {
    pub id: u64,
    pub name: String,
    #[serde(rename = "type")]
    pub kind: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub project_key: Option<String>,
}

impl Board {
    pub fn is_scrum(&self) -> bool {
        self.kind == "scrum"
    }
}

/// 보드 JSON 하나(`/rest/agile/1.0/board/{id}` 또는 목록의 항목) → [`Board`].
pub fn parse_board(v: &Value) -> Option<Board> {
    Some(Board {
        id: num(v.get("id"))?,
        name: s(v, "name").unwrap_or("").to_owned(),
        kind: s(v, "type").unwrap_or("").to_owned(),
        project_key: v
            .pointer("/location/projectKey")
            .and_then(Value::as_str)
            .filter(|k| !k.is_empty())
            .map(str::to_owned),
    })
}

/// `{ values: [...] }` → 보드 최대 [`MAX_BOARDS`]개, 이름순.
pub fn parse_boards(res: &Value) -> Vec<Board> {
    let mut out: Vec<Board> = super::items(res)
        .iter()
        .filter_map(parse_board)
        .take(MAX_BOARDS)
        .collect();
    out.sort_by_key(|b| b.name.to_lowercase());
    out
}

/// 진행 중 스프린트.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Sprint {
    pub id: u64,
    pub name: String,
    /// RFC 3339 UTC.
    pub start: Option<String>,
    pub end: Option<String>,
}

/// `/board/{id}/sprint?state=active` → 가장 먼저 시작한 스프린트. 시작일이 없는 것은 뒤로.
pub fn pick_active_sprint(res: &Value) -> Option<Sprint> {
    super::items(res)
        .iter()
        .filter(|v| s(v, "state").is_none_or(|st| st == "active"))
        .filter_map(|v| {
            let id = num(v.get("id"))?;
            let started = s(v, "startDate").and_then(parse_jira_time);
            Some((started, id, v))
        })
        .min_by_key(|(started, id, _)| (started.is_none(), *started, *id))
        .map(|(_, id, v)| Sprint {
            id,
            name: s(v, "name").unwrap_or("").to_owned(),
            start: s(v, "startDate").map(to_rfc3339),
            end: s(v, "endDate").map(to_rfc3339),
        })
}

/// `/board/{id}/configuration` → `filter.id`.
pub fn parse_board_filter(res: &Value) -> Option<u64> {
    num(res.pointer("/filter/id"))
}

/// 스크럼 범위 JQL.
pub fn sprint_jql(sprint_id: u64) -> String {
    format!("sprint = {sprint_id}")
}

/// 칸반 범위 JQL: 보드 필터의 열린 이슈 + 최근 2주 완료.
pub fn board_filter_jql(filter_id: u64) -> String {
    format!("filter = {filter_id} AND (statusCategory != Done OR resolved >= -14d)")
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum ScopeKind {
    Sprint,
    BoardFilter,
}

/// 팀 현황 범위(머리에 보이는 것).
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct TeamScope {
    pub kind: ScopeKind,
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub start: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub end: Option<String>,
    /// 범위 JQL. 앱이 숫자 칸·팀원을 눌러 목록을 열 때 이 JQL에 조건을 붙인다.
    pub jql: String,
}

impl TeamScope {
    pub fn sprint(sp: &Sprint) -> Self {
        TeamScope {
            kind: ScopeKind::Sprint,
            name: sp.name.clone(),
            start: sp.start.clone(),
            end: sp.end.clone(),
            jql: sprint_jql(sp.id),
        }
    }

    pub fn board_filter(board: &Board, filter_id: u64) -> Self {
        TeamScope {
            kind: ScopeKind::BoardFilter,
            name: board.name.clone(),
            start: None,
            end: None,
            jql: board_filter_jql(filter_id),
        }
    }
}

// ---- 멈춘 이슈 ----

/// `/rest/api/2/field` → "Flagged" 체크박스 필드 id(`customfield_10021`). 이름이 다르면 없음.
pub fn find_flagged_field(res: &Value) -> Option<String> {
    res.as_array()?
        .iter()
        .find(|f| {
            f.get("custom").and_then(Value::as_bool) != Some(false)
                && f.pointer("/schema/custom").and_then(Value::as_str) == Some(FLAGGED_TYPE)
                && s(f, "name") == Some(FLAGGED_NAME)
        })
        .and_then(|f| s(f, "id"))
        .filter(|id| flag_cf(id).is_some())
        .map(str::to_owned)
}

/// `customfield_10021` → JQL `cf[10021]`. 형식이 다르면 없음.
pub fn flag_cf(field_id: &str) -> Option<String> {
    let n = field_id.strip_prefix("customfield_")?;
    (!n.is_empty() && n.len() <= 18 && n.bytes().all(|b| b.is_ascii_digit()))
        .then(|| format!("cf[{n}]"))
}

/// 상태 id 목록 검사: 숫자만, 최대 [`MAX_STALLED_STATUSES`]개.
pub fn check_status_ids(ids: &[String]) -> bool {
    ids.len() <= MAX_STALLED_STATUSES
        && ids
            .iter()
            .all(|id| !id.is_empty() && id.len() <= 18 && id.bytes().all(|b| b.is_ascii_digit()))
}

/// "멈춘 이슈" 규칙(spec 5장): 플래그 필드가 비어 있지 않음 OR 상태가 고른 것 중 하나.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct StalledRule {
    /// `customfield_<n>`.
    pub flag_field: Option<String>,
    /// 상태 id(숫자).
    pub statuses: Vec<String>,
}

impl StalledRule {
    pub fn available(&self) -> bool {
        self.flag_cf().is_some() || !self.statuses.is_empty()
    }

    fn flag_cf(&self) -> Option<String> {
        self.flag_field.as_deref().and_then(flag_cf)
    }

    /// JQL 조각. 둘 다 없으면 `None`.
    pub fn jql(&self) -> Option<String> {
        let mut parts = Vec::new();
        if let Some(cf) = self.flag_cf() {
            parts.push(format!("{cf} is not EMPTY"));
        }
        if !self.statuses.is_empty() && check_status_ids(&self.statuses) {
            parts.push(format!("status in ({})", self.statuses.join(",")));
        }
        (!parts.is_empty()).then(|| parts.join(" OR "))
    }

    /// 완료가 아닌 이슈가 멈췄으면 이유.
    fn reason(&self, i: &TeamIssue) -> Option<Reason> {
        if i.row.status.category == Category::Done {
            return None;
        }
        if i.flagged && self.flag_cf().is_some() {
            return Some(Reason::Flagged);
        }
        i.status_id
            .as_ref()
            .filter(|id| self.statuses.contains(id))
            .map(|_| Reason::StalledStatus)
    }
}

// ---- 팀 세기 ----

/// 팀 현황 검색 결과의 이슈 하나: 줄 + 세기에 필요한 것.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TeamIssue {
    pub row: IssueRow,
    pub status_id: Option<String>,
    /// 플래그 필드에 값이 있다.
    pub flagged: bool,
}

/// 검색 응답 `{ issues: [...] }` → [`TeamIssue`] 목록.
pub fn parse_team_issues(res: &Value, cloud: bool, flag_field: Option<&str>) -> Vec<TeamIssue> {
    res.get("issues")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|v| {
            let row = parse_row(v, cloud)?;
            let f = v.get("fields").unwrap_or(&Value::Null);
            let status_id = f.get("status").and_then(|st| match st.get("id")? {
                Value::String(t) => Some(t.clone()),
                Value::Number(n) => Some(n.to_string()),
                _ => None,
            });
            let flagged = flag_field
                .and_then(|id| f.get(id))
                .is_some_and(|x| match x {
                    Value::Null => false,
                    Value::Array(a) => !a.is_empty(),
                    Value::String(t) => !t.is_empty(),
                    _ => true,
                });
            Some(TeamIssue {
                row,
                status_id,
                flagged,
            })
        })
        .collect()
}

/// 먼저 챙길 이유.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Reason {
    Flagged,
    StalledStatus,
    Overdue,
    Unassigned,
    Stale,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct TeamCounts {
    pub todo: u64,
    pub in_progress: u64,
    pub done: u64,
    pub stalled: u64,
    pub overdue: u64,
    pub unassigned: u64,
    pub stale: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Person {
    pub user: User,
    pub todo: u64,
    pub in_progress: u64,
    pub done: u64,
    pub stalled: u64,
    pub overdue: u64,
    /// 멈춤 → 기한 지남 → 진행 중 → 할 일 → 완료, 최대 [`PERSON_ISSUES`]개.
    pub issues: Vec<IssueRow>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Attention {
    pub issue: IssueRow,
    pub reason: Reason,
    /// 기한이 지난 날 수 또는 마지막 갱신 뒤 지난 날 수.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub days: Option<i64>,
}

/// 팀 현황 응답.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Team {
    pub scope: TeamScope,
    pub total: u64,
    pub counts: TeamCounts,
    pub stalled_available: bool,
    pub people: Vec<Person>,
    pub attention: Vec<Attention>,
}

/// 오늘 기준 기한이 지난 날 수(완료 제외).
fn overdue_days(row: &IssueRow, today: NaiveDate) -> Option<i64> {
    if row.status.category == Category::Done {
        return None;
    }
    let due = NaiveDate::parse_from_str(row.due.as_deref()?, "%Y-%m-%d").ok()?;
    (due < today).then(|| (today - due).num_days())
}

/// 진행 범주이고 마지막 갱신이 14일보다 오래됐으면 지난 날 수.
fn stale_days(row: &IssueRow, now: DateTime<Utc>) -> Option<i64> {
    if row.status.category != Category::InProgress {
        return None;
    }
    let updated = parse_jira_time(&row.updated)?;
    (updated < now - chrono::Duration::days(STALE_DAYS)).then(|| (now - updated).num_days())
}

/// 우선순위 순위: Jira가 준 순서(높은 것 먼저)에서의 자리. 모르면 뒤, 우선순위가 없으면 맨 뒤.
fn priority_rank(p: Option<&IdName>, order: &[IdName]) -> (usize, String) {
    match p {
        None => (usize::MAX, String::new()),
        Some(p) => {
            let at = order
                .iter()
                .position(|o| !p.id.is_empty() && o.id == p.id)
                .or_else(|| order.iter().position(|o| o.name == p.name))
                .unwrap_or(order.len());
            (at, p.name.clone())
        }
    }
}

/// 팀 현황을 센다. `today`는 서버의 오늘(지역 날짜), `now`는 지금.
/// `priorities`는 Jira가 준 우선순위 순서(높은 것 먼저).
pub fn count_team(
    scope: TeamScope,
    issues: &[TeamIssue],
    rule: &StalledRule,
    priorities: &[IdName],
    today: NaiveDate,
    now: DateTime<Utc>,
) -> Team {
    let mut counts = TeamCounts::default();
    let mut people: Vec<Person> = Vec::new();
    let mut at: HashMap<String, usize> = HashMap::new();
    // 사람마다 (정렬 묶음, 원래 순서, 줄).
    let mut person_rows: Vec<Vec<(u8, usize, &IssueRow)>> = Vec::new();
    let mut flagged = Vec::new();
    let mut stalled_status = Vec::new();
    let mut overdue = Vec::new();
    let mut unassigned = Vec::new();
    let mut stale = Vec::new();

    for (n, i) in issues.iter().enumerate() {
        let row = &i.row;
        let cat = row.status.category;
        match cat {
            Category::Todo => counts.todo += 1,
            Category::InProgress => counts.in_progress += 1,
            Category::Done => counts.done += 1,
        }
        let stalled = rule.reason(i);
        let late = overdue_days(row, today);
        let old = stale_days(row, now);
        let no_one = row.assignee.is_none() && cat != Category::Done;
        counts.stalled += u64::from(stalled.is_some());
        counts.overdue += u64::from(late.is_some());
        counts.unassigned += u64::from(no_one);
        counts.stale += u64::from(old.is_some());

        // 한 이슈는 첫 이유 하나로만 먼저 챙길 목록에 든다.
        match (stalled, late, old) {
            (Some(Reason::Flagged), _, _) => flagged.push(n),
            (Some(_), _, _) => stalled_status.push(n),
            (None, Some(d), _) => overdue.push((n, d)),
            (None, None, _) if no_one => unassigned.push(n),
            (None, None, Some(d)) => stale.push((n, d)),
            (None, None, None) => {}
        }

        if let Some(user) = &row.assignee {
            let idx = *at.entry(user.id.clone()).or_insert_with(|| {
                people.push(Person {
                    user: user.clone(),
                    todo: 0,
                    in_progress: 0,
                    done: 0,
                    stalled: 0,
                    overdue: 0,
                    issues: Vec::new(),
                });
                person_rows.push(Vec::new());
                people.len() - 1
            });
            let p = &mut people[idx];
            match cat {
                Category::Todo => p.todo += 1,
                Category::InProgress => p.in_progress += 1,
                Category::Done => p.done += 1,
            }
            p.stalled += u64::from(stalled.is_some());
            p.overdue += u64::from(late.is_some());
            let group = if stalled.is_some() {
                0
            } else if late.is_some() {
                1
            } else {
                match cat {
                    Category::InProgress => 2,
                    Category::Todo => 3,
                    Category::Done => 4,
                }
            };
            person_rows[idx].push((group, n, row));
        }
    }

    for (p, mut rows) in people.iter_mut().zip(person_rows) {
        rows.sort_by_key(|(g, n, _)| (*g, *n));
        p.issues = rows
            .into_iter()
            .take(PERSON_ISSUES)
            .map(|(_, _, r)| r.clone())
            .collect();
    }
    people.sort_by(|a, b| {
        (a.user.name.to_lowercase(), &a.user.id).cmp(&(b.user.name.to_lowercase(), &b.user.id))
    });

    // 많이 지난 것·오래된 것 먼저(같으면 원래 순서).
    overdue.sort_by_key(|(n, d)| (std::cmp::Reverse(*d), *n));
    stale.sort_by_key(|(n, d)| (std::cmp::Reverse(*d), *n));
    unassigned.sort_by_key(|n| {
        (
            priority_rank(issues[*n].row.priority.as_ref(), priorities),
            *n,
        )
    });

    let issue = |n: usize| issues[n].row.clone();
    let attention: Vec<Attention> = flagged
        .into_iter()
        .map(|n| (n, Reason::Flagged, None))
        .chain(
            stalled_status
                .into_iter()
                .map(|n| (n, Reason::StalledStatus, None)),
        )
        .chain(
            overdue
                .into_iter()
                .map(|(n, d)| (n, Reason::Overdue, Some(d))),
        )
        .chain(
            unassigned
                .into_iter()
                .map(|n| (n, Reason::Unassigned, None)),
        )
        .chain(stale.into_iter().map(|(n, d)| (n, Reason::Stale, Some(d))))
        .take(ATTENTION_MAX)
        .map(|(n, reason, days)| Attention {
            issue: issue(n),
            reason,
            days,
        })
        .collect();

    Team {
        scope,
        total: issues.len() as u64,
        counts,
        stalled_available: rule.available(),
        people,
        attention,
    }
}

// ---- 담당자 ----

/// 담당자 바꾸기 본문: Cloud `{ accountId }`, Server/DC `{ name }`.
pub fn assignee_body(id: &str, cloud: bool) -> Value {
    if cloud {
        json!({ "accountId": id })
    } else {
        json!({ "name": id })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::jira::workspace::StatusRef;

    #[test]
    fn boards_parse_sort_and_cap() {
        let res = json!({ "values": [
            { "id": 2, "name": "zeta", "type": "kanban", "location": { "projectKey": "ZT" } },
            { "id": "1", "name": "PW board", "type": "scrum", "location": { "projectKey": "PW" } },
            { "id": 3, "name": "no loc", "type": "simple" },
            { "name": "no id" }
        ], "isLast": true });
        let b = parse_boards(&res);
        assert_eq!(
            serde_json::to_value(&b).unwrap(),
            json!([
                { "id": 3, "name": "no loc", "type": "simple" },
                { "id": 1, "name": "PW board", "type": "scrum", "project_key": "PW" },
                { "id": 2, "name": "zeta", "type": "kanban", "project_key": "ZT" }
            ])
        );
        assert!(b[1].is_scrum() && !b[2].is_scrum());
        let many: Vec<Value> = (0..80)
            .map(|i| json!({ "id": i, "name": format!("b{i:03}"), "type": "scrum" }))
            .collect();
        assert_eq!(parse_boards(&json!({ "values": many })).len(), MAX_BOARDS);
    }

    #[test]
    fn sprint_pick_earliest_start() {
        let res = json!({ "values": [
            { "id": 9, "state": "active", "name": "later", "startDate": "2026-12-05T00:00:00.000Z" },
            { "id": 8, "state": "active", "name": "no start" },
            { "id": 7, "state": "active", "name": "Sprint 24",
              "startDate": "2026-12-02T09:00:00.000+0900", "endDate": "2026-12-13T00:00:00.000Z" }
        ] });
        let sp = pick_active_sprint(&res).unwrap();
        assert_eq!(
            sp,
            Sprint {
                id: 7,
                name: "Sprint 24".into(),
                start: Some("2026-12-02T00:00:00Z".into()),
                end: Some("2026-12-13T00:00:00Z".into()),
            }
        );
        assert_eq!(
            serde_json::to_value(TeamScope::sprint(&sp)).unwrap(),
            json!({ "kind": "sprint", "name": "Sprint 24", "start": "2026-12-02T00:00:00Z", "end": "2026-12-13T00:00:00Z", "jql": "sprint = 7" })
        );
        assert_eq!(
            pick_active_sprint(&json!({ "values": [{ "id": 8, "name": "x" }] })).map(|s| s.id),
            Some(8)
        );
        assert_eq!(pick_active_sprint(&json!({ "values": [] })), None);
        assert_eq!(pick_active_sprint(&json!({})), None);
    }

    #[test]
    fn scope_jql_and_board_filter() {
        assert_eq!(sprint_jql(42), "sprint = 42");
        assert_eq!(
            board_filter_jql(10100),
            "filter = 10100 AND (statusCategory != Done OR resolved >= -14d)"
        );
        assert_eq!(
            parse_board_filter(&json!({ "filter": { "id": "10100" } })),
            Some(10100)
        );
        assert_eq!(
            parse_board_filter(&json!({ "filter": { "id": 7 } })),
            Some(7)
        );
        assert_eq!(parse_board_filter(&json!({ "filter": {} })), None);
        let b = Board {
            id: 1,
            name: "Ops".into(),
            kind: "kanban".into(),
            project_key: None,
        };
        assert_eq!(
            serde_json::to_value(TeamScope::board_filter(&b, 10100)).unwrap(),
            json!({ "kind": "board_filter", "name": "Ops", "jql": "filter = 10100 AND (statusCategory != Done OR resolved >= -14d)" })
        );
    }

    #[test]
    fn flagged_field_found_missing_other_name() {
        let field = |id: &str, name: &str, custom: &str| json!({ "id": id, "name": name, "custom": true, "schema": { "type": "array", "custom": custom } });
        let res = json!([
            { "id": "summary", "name": "Summary", "custom": false },
            field("customfield_10020", "Flagged", "com.pyxis.greenhopper.jira:gh-sprint"),
            field("customfield_10021", "Flagged", FLAGGED_TYPE),
        ]);
        assert_eq!(
            find_flagged_field(&res).as_deref(),
            Some("customfield_10021")
        );
        assert_eq!(flag_cf("customfield_10021").as_deref(), Some("cf[10021]"));
        assert_eq!(flag_cf("summary"), None);
        assert_eq!(flag_cf("customfield_1x"), None);
        // 이름이 다르면(다른 언어 등) 찾지 않는다.
        assert_eq!(
            find_flagged_field(&json!([field("customfield_10021", "플래그", FLAGGED_TYPE)])),
            None
        );
        assert_eq!(find_flagged_field(&json!([])), None);
        assert_eq!(find_flagged_field(&json!({})), None);
    }

    #[test]
    fn stalled_clause_and_status_ids() {
        let both = StalledRule {
            flag_field: Some("customfield_10021".into()),
            statuses: vec!["10001".into(), "10002".into()],
        };
        assert_eq!(
            both.jql().as_deref(),
            Some("cf[10021] is not EMPTY OR status in (10001,10002)")
        );
        let flag = StalledRule {
            flag_field: Some("customfield_10021".into()),
            statuses: vec![],
        };
        assert_eq!(flag.jql().as_deref(), Some("cf[10021] is not EMPTY"));
        let st = StalledRule {
            flag_field: None,
            statuses: vec!["3".into()],
        };
        assert_eq!(st.jql().as_deref(), Some("status in (3)"));
        assert!(st.available());
        let none = StalledRule::default();
        assert_eq!(none.jql(), None);
        assert!(!none.available());

        assert!(check_status_ids(&["1".into(), "10002".into()]));
        assert!(check_status_ids(&[]));
        for bad in ["", "1a", "1)", "1 OR 1=1"] {
            assert!(!check_status_ids(&[bad.into()]), "{bad}");
        }
        let many: Vec<String> = (0..=MAX_STALLED_STATUSES).map(|i| i.to_string()).collect();
        assert!(!check_status_ids(&many));
    }

    #[test]
    fn team_issues_parse_status_id_and_flag() {
        let res = json!({ "issues": [
            { "key": "PW-1", "fields": { "summary": "a",
              "status": { "id": "10001", "name": "Blocked", "statusCategory": { "key": "indeterminate" } },
              "customfield_10021": [{ "value": "Impediment" }], "updated": "2026-12-01T00:00:00.000+0000" } },
            { "key": "PW-2", "fields": { "status": { "id": 3, "name": "Done", "statusCategory": { "key": "done" } },
              "customfield_10021": null } },
            { "key": "PW-3", "fields": { "customfield_10021": [] } }
        ] });
        let got = parse_team_issues(&res, true, Some("customfield_10021"));
        assert_eq!(
            got.iter()
                .map(|i| (i.row.key.as_str(), i.status_id.as_deref(), i.flagged))
                .collect::<Vec<_>>(),
            vec![
                ("PW-1", Some("10001"), true),
                ("PW-2", Some("3"), false),
                ("PW-3", None, false)
            ]
        );
        assert!(!parse_team_issues(&res, true, None)[0].flagged);
    }

    // ---- 세기 ----

    fn today() -> NaiveDate {
        NaiveDate::from_ymd_opt(2026, 12, 10).unwrap()
    }

    fn now() -> DateTime<Utc> {
        "2026-12-10T12:00:00Z".parse().unwrap()
    }

    struct I {
        key: String,
        cat: Category,
        who: Option<(&'static str, &'static str)>,
        due: Option<&'static str>,
        updated: &'static str,
        status_id: &'static str,
        flagged: bool,
        priority: Option<(&'static str, &'static str)>,
    }

    fn i(key: &str, cat: Category) -> I {
        I {
            key: key.into(),
            cat,
            who: Some(("a1", "Kim")),
            due: None,
            updated: "2026-12-09T00:00:00Z",
            status_id: "1",
            flagged: false,
            priority: None,
        }
    }

    impl I {
        fn who(mut self, w: Option<(&'static str, &'static str)>) -> Self {
            self.who = w;
            self
        }
        fn due(mut self, d: &'static str) -> Self {
            self.due = Some(d);
            self
        }
        fn updated(mut self, u: &'static str) -> Self {
            self.updated = u;
            self
        }
        fn status(mut self, id: &'static str) -> Self {
            self.status_id = id;
            self
        }
        fn flag(mut self) -> Self {
            self.flagged = true;
            self
        }
        fn prio(mut self, id: &'static str, name: &'static str) -> Self {
            self.priority = Some((id, name));
            self
        }
        fn build(self) -> TeamIssue {
            TeamIssue {
                row: IssueRow {
                    key: self.key,
                    summary: "s".into(),
                    status: StatusRef {
                        name: "st".into(),
                        category: self.cat,
                    },
                    priority: self.priority.map(|(id, name)| IdName {
                        id: id.into(),
                        name: name.into(),
                    }),
                    issue_type: None,
                    assignee: self.who.map(|(id, name)| User {
                        id: id.into(),
                        name: name.into(),
                    }),
                    reporter: None,
                    updated: self.updated.into(),
                    due: self.due.map(str::to_owned),
                    parent: None,
                },
                status_id: Some(self.status_id.into()),
                flagged: self.flagged,
            }
        }
    }

    fn rule() -> StalledRule {
        StalledRule {
            flag_field: Some("customfield_10021".into()),
            statuses: vec!["10001".into()],
        }
    }

    fn scope() -> TeamScope {
        TeamScope {
            kind: ScopeKind::Sprint,
            name: "S".into(),
            start: None,
            end: None,
            jql: "sprint = 1".into(),
        }
    }

    fn count(issues: Vec<I>, rule: &StalledRule) -> Team {
        let issues: Vec<TeamIssue> = issues.into_iter().map(I::build).collect();
        let order = [
            IdName {
                id: "1".into(),
                name: "Highest".into(),
            },
            IdName {
                id: "2".into(),
                name: "High".into(),
            },
            IdName {
                id: "3".into(),
                name: "Medium".into(),
            },
        ];
        count_team(scope(), &issues, rule, &order, today(), now())
    }

    use Category::{Done, InProgress, Todo};

    #[test]
    fn counts_each_kind() {
        let t = count(
            vec![
                i("PW-1", Todo),
                i("PW-2", InProgress).flag(),
                i("PW-3", InProgress).status("10001"),
                i("PW-4", Done).flag().status("10001").due("2026-12-01"),
                i("PW-5", Todo).due("2026-12-09"),
                i("PW-6", Todo).due("2026-12-10"),
                i("PW-7", Todo).who(None),
                i("PW-8", Done).who(None),
                i("PW-9", InProgress).updated("2026-11-20T00:00:00Z"),
                i("PW-10", Todo).updated("2026-11-01T00:00:00Z"),
                i("PW-11", InProgress).updated("2026-11-26T13:00:00Z"),
            ],
            &rule(),
        );
        assert_eq!(t.total, 11);
        assert_eq!(
            t.counts,
            TeamCounts {
                todo: 5,
                in_progress: 4,
                done: 2,
                stalled: 2,
                overdue: 1,
                unassigned: 1,
                stale: 1,
            },
            "완료는 멈춤·기한·담당자 없음에서 빠지고, 오늘이 기한이면 아직 아니다"
        );
        assert!(t.stalled_available);
        assert_eq!(
            serde_json::to_value(&t.counts).unwrap(),
            json!({ "todo": 5, "in_progress": 4, "done": 2, "stalled": 2, "overdue": 1, "unassigned": 1, "stale": 1 })
        );
    }

    #[test]
    fn stalled_unavailable_counts_zero() {
        let t = count(
            vec![i("PW-1", InProgress).flag().status("10001")],
            &StalledRule::default(),
        );
        assert_eq!(t.counts.stalled, 0);
        assert!(!t.stalled_available);
        let v = serde_json::to_value(&t).unwrap();
        assert_eq!(v["stalled_available"], false);
        assert_eq!(
            v["scope"],
            json!({ "kind": "sprint", "name": "S", "jql": "sprint = 1" })
        );
    }

    #[test]
    fn people_sorted_by_name_with_ordered_issues() {
        let lee = Some(("b2", "lee"));
        let kim = Some(("a1", "Kim"));
        let t = count(
            vec![
                i("PW-1", Done).who(lee),
                i("PW-2", Todo).who(lee),
                i("PW-3", InProgress).who(lee),
                i("PW-4", Todo).who(lee).due("2026-12-01"),
                i("PW-5", InProgress).who(lee).flag(),
                i("PW-6", Todo).who(kim),
                i("PW-7", Todo).who(None),
            ],
            &rule(),
        );
        assert_eq!(
            t.people
                .iter()
                .map(|p| p.user.name.as_str())
                .collect::<Vec<_>>(),
            vec!["Kim", "lee"],
            "이름순, 담당자 없음은 빠진다"
        );
        let lee = &t.people[1];
        assert_eq!(
            (
                lee.todo,
                lee.in_progress,
                lee.done,
                lee.stalled,
                lee.overdue
            ),
            (2, 2, 1, 1, 1)
        );
        assert_eq!(
            lee.issues
                .iter()
                .map(|r| r.key.as_str())
                .collect::<Vec<_>>(),
            vec!["PW-5", "PW-4", "PW-3", "PW-2", "PW-1"]
        );
        let v = serde_json::to_value(&t.people[0]).unwrap();
        assert_eq!(v["user"], json!({ "id": "a1", "name": "Kim" }));
        assert_eq!(v["issues"][0]["key"], "PW-6");
    }

    #[test]
    fn person_issues_capped_at_30() {
        let t = count(
            (0..40).map(|n| i(&format!("PW-{n}"), Todo)).collect(),
            &rule(),
        );
        assert_eq!(t.people[0].todo, 40);
        assert_eq!(t.people[0].issues.len(), PERSON_ISSUES);
    }

    #[test]
    fn attention_order_and_days() {
        let t = count(
            vec![
                i("PW-1", InProgress).updated("2026-11-01T00:00:00Z"),
                i("PW-2", InProgress).updated("2026-11-20T00:00:00Z"),
                i("PW-3", Todo).who(None).prio("3", "Medium"),
                i("PW-4", Todo).who(None).prio("1", "Highest"),
                i("PW-5", Todo).who(None),
                i("PW-6", Todo).who(None).prio("", "High"),
                i("PW-7", Todo).due("2026-12-08"),
                i("PW-8", Todo).due("2026-12-01").who(None),
                i("PW-9", InProgress).status("10001"),
                i("PW-10", Todo).flag().due("2026-11-01"),
                i("PW-11", Done).flag(),
            ],
            &rule(),
        );
        let got: Vec<(&str, Reason, Option<i64>)> = t
            .attention
            .iter()
            .map(|a| (a.issue.key.as_str(), a.reason, a.days))
            .collect();
        assert_eq!(
            got,
            vec![
                ("PW-10", Reason::Flagged, None),
                ("PW-9", Reason::StalledStatus, None),
                ("PW-8", Reason::Overdue, Some(9)),
                ("PW-7", Reason::Overdue, Some(2)),
                ("PW-4", Reason::Unassigned, None),
                ("PW-6", Reason::Unassigned, None),
                ("PW-3", Reason::Unassigned, None),
                ("PW-5", Reason::Unassigned, None),
                ("PW-1", Reason::Stale, Some(39)),
                ("PW-2", Reason::Stale, Some(20)),
            ],
            "한 이슈는 첫 이유로 한 번만, 완료는 빠진다"
        );
        let v = serde_json::to_value(&t.attention[0]).unwrap();
        assert_eq!(v["reason"], "flagged");
        assert!(v.get("days").is_none());
        assert_eq!(v["issue"]["key"], "PW-10");
        assert_eq!(
            serde_json::to_value(&t.attention[2]).unwrap()["days"],
            json!(9)
        );
        assert_eq!(
            serde_json::to_value(&t.attention[1]).unwrap()["reason"],
            "stalled_status"
        );
    }

    #[test]
    fn attention_capped_at_20() {
        let t = count(
            (0..30)
                .map(|n| i(&format!("PW-{n}"), Todo).who(None))
                .collect(),
            &rule(),
        );
        assert_eq!(t.counts.unassigned, 30);
        assert_eq!(t.attention.len(), ATTENTION_MAX);
    }

    #[test]
    fn assignee_body_cloud_and_server() {
        assert_eq!(
            assignee_body("557058:abc", true),
            json!({ "accountId": "557058:abc" })
        );
        assert_eq!(assignee_body("kim", false), json!({ "name": "kim" }));
    }
}
