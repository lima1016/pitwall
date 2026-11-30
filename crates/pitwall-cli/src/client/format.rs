//! CLI 출력과 인자 해석 (DESIGN.md 4.7): 시간 표기, 경과 시간, 세션 표.

use std::time::Duration;

use chrono::{DateTime, Utc};
use serde_json::Value;

/// `500ms`, `30s`, `5m`, `2h`, 단위 없는 숫자는 초. 0과 모르는 단위는 오류.
pub fn parse_duration(text: &str) -> Result<Duration, String> {
    let t = text.trim();
    let split = t.find(|c: char| !c.is_ascii_digit()).unwrap_or(t.len());
    let (num, unit) = t.split_at(split);
    let n: u64 = num
        .parse()
        .map_err(|_| format!("invalid duration {text:?} (examples: 500ms, 30s, 5m, 2h)"))?;
    let d = match unit {
        "ms" => Duration::from_millis(n),
        "" | "s" => Duration::from_secs(n),
        "m" => Duration::from_secs(n.saturating_mul(60)),
        "h" => Duration::from_secs(n.saturating_mul(3600)),
        _ => {
            return Err(format!(
                "invalid duration {text:?} (examples: 500ms, 30s, 5m, 2h)"
            ));
        }
    };
    if d.is_zero() {
        return Err(format!("duration must be greater than zero: {text:?}"));
    }
    Ok(d)
}

/// 지난 시간을 짧게: `45s`, `12m`, `3h`, `2d`. 미래(시계 차이)는 `0s`.
pub fn format_age(secs: i64) -> String {
    let s = secs.max(0);
    match s {
        0..60 => format!("{s}s"),
        60..3600 => format!("{}m", s / 60),
        3600..86400 => format!("{}h", s / 3600),
        _ => format!("{}d", s / 86400),
    }
}

/// `wait --until` 조건.
#[derive(Debug, Clone, Copy, PartialEq, Eq, clap::ValueEnum)]
pub enum Until {
    /// needs_permission or needs_input
    Waiting,
    /// idle (finished a turn)
    Idle,
    /// ended, failed or stopped (process ended)
    Done,
    /// any of the above
    Any,
}

pub fn is_waiting(status: &str) -> bool {
    matches!(status, "needs_permission" | "needs_input")
}

pub fn is_terminal(status: &str) -> bool {
    matches!(status, "ended" | "failed" | "stopped")
}

impl Until {
    pub fn matches(self, status: &str) -> bool {
        match self {
            Until::Waiting => is_waiting(status),
            Until::Idle => status == "idle",
            Until::Done => is_terminal(status),
            Until::Any => is_waiting(status) || status == "idle" || is_terminal(status),
        }
    }
}

pub fn str_field<'a>(v: &'a Value, key: &str) -> Option<&'a str> {
    v.get(key).and_then(Value::as_str)
}

/// 세션의 owned tag. observed면 None.
pub fn tag_of(session: &Value) -> Option<&str> {
    session.get("origin").and_then(|o| str_field(o, "tag"))
}

fn folder_name(path: &str) -> &str {
    path.trim_end_matches(['/', '\\'])
        .rsplit(['/', '\\'])
        .next()
        .unwrap_or(path)
}

/// 사람용 세션 표 (DESIGN.md 4.7). `projects`는 `GET /api/projects` 결과.
pub fn session_table(sessions: &[Value], projects: &[Value], now: DateTime<Utc>) -> String {
    if sessions.is_empty() {
        return "no sessions\n".to_owned();
    }
    let project_name = |id: Option<&str>| -> String {
        id.and_then(|id| projects.iter().find(|p| str_field(p, "id") == Some(id)))
            .and_then(|p| str_field(p, "name"))
            .unwrap_or("-")
            .to_owned()
    };
    let mut rows = vec![[
        "ID".to_owned(),
        "PROJECT".to_owned(),
        "STATUS".to_owned(),
        "ORIGIN".to_owned(),
        "WHERE".to_owned(),
        "AGE".to_owned(),
    ]];
    for s in sessions {
        let origin = s
            .get("origin")
            .and_then(|o| str_field(o, "kind"))
            .unwrap_or("-");
        let place = str_field(s, "branch")
            .map(str::to_owned)
            .or_else(|| str_field(s, "workspace").map(|w| folder_name(w).to_owned()))
            .unwrap_or_else(|| "-".to_owned());
        let age = str_field(s, "started_at")
            .and_then(|t| DateTime::parse_from_rfc3339(t).ok())
            .map(|t| format_age((now - t.with_timezone(&Utc)).num_seconds()))
            .unwrap_or_else(|| "-".to_owned());
        rows.push([
            str_field(s, "id").unwrap_or("-").to_owned(),
            project_name(str_field(s, "project_id")),
            str_field(s, "status").unwrap_or("-").to_owned(),
            origin.to_owned(),
            place,
            age,
        ]);
    }
    let mut widths = [0usize; 6];
    for row in &rows {
        for (w, cell) in widths.iter_mut().zip(row) {
            *w = (*w).max(cell.chars().count());
        }
    }
    let mut out = String::new();
    for row in &rows {
        let mut line = String::new();
        for (i, cell) in row.iter().enumerate() {
            if i + 1 == row.len() {
                line.push_str(cell);
            } else {
                line.push_str(cell);
                let pad = widths[i] - cell.chars().count() + 2;
                line.extend(std::iter::repeat_n(' ', pad));
            }
        }
        out.push_str(line.trim_end());
        out.push('\n');
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn durations() {
        assert_eq!(parse_duration("500ms"), Ok(Duration::from_millis(500)));
        assert_eq!(parse_duration("30s"), Ok(Duration::from_secs(30)));
        assert_eq!(parse_duration("45"), Ok(Duration::from_secs(45)));
        assert_eq!(parse_duration("5m"), Ok(Duration::from_secs(300)));
        assert_eq!(parse_duration("2h"), Ok(Duration::from_secs(7200)));
        for bad in ["", "0", "0s", "-1", "1d", "abc", "1.5s", "s"] {
            assert!(parse_duration(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn ages() {
        assert_eq!(format_age(-5), "0s");
        assert_eq!(format_age(45), "45s");
        assert_eq!(format_age(60), "1m");
        assert_eq!(format_age(3599), "59m");
        assert_eq!(format_age(3600 * 3), "3h");
        assert_eq!(format_age(86400 * 2 + 5), "2d");
    }

    #[test]
    fn until_conditions() {
        let all = [
            "starting",
            "working",
            "needs_permission",
            "needs_input",
            "idle",
            "ended",
            "failed",
            "stopped",
        ];
        let hits = |u: Until| -> Vec<&str> { all.into_iter().filter(|s| u.matches(s)).collect() };
        assert_eq!(hits(Until::Waiting), ["needs_permission", "needs_input"]);
        assert_eq!(hits(Until::Idle), ["idle"]);
        assert_eq!(hits(Until::Done), ["ended", "failed", "stopped"]);
        assert_eq!(hits(Until::Any), &all[2..]);
    }

    #[test]
    fn table_has_header_aligned_columns_and_fallbacks() {
        let now = DateTime::parse_from_rfc3339("2026-11-30T10:00:00Z")
            .unwrap()
            .with_timezone(&Utc);
        let sessions = [
            json!({"id": "abc", "project_id": "p1", "status": "working",
                   "origin": {"kind": "owned", "tag": "abc"}, "branch": "feat/x",
                   "workspace": "C:\\w\\app-x", "started_at": "2026-11-30T09:58:00Z"}),
            json!({"id": "s-long-id", "project_id": null, "status": "idle",
                   "origin": {"kind": "observed"}, "branch": null,
                   "workspace": "/home/u/repo/", "started_at": "2026-11-30T09:59:30Z"}),
        ];
        let projects = [json!({"id": "p1", "name": "app", "path": "C:\\w\\app"})];
        let text = session_table(&sessions, &projects, now);
        assert_eq!(
            text,
            "ID         PROJECT  STATUS   ORIGIN    WHERE   AGE\n\
             abc        app      working  owned     feat/x  2m\n\
             s-long-id  -        idle     observed  repo    30s\n"
        );
        assert_eq!(session_table(&[], &projects, now), "no sessions\n");
    }
}
