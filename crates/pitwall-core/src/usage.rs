//! 사용 한도 (DESIGN.md 4.5 "사용 한도", 4.8, 6.1 `/api/usage-limits`).
//!
//! - Claude: owned 세션 statusLine 입력의 `rate_limits`. 숫자만 받고 나머지는 버린다.
//! - Codex: `codex app-server`의 `account/rateLimits/read`. `primary`·`secondary` 창의 숫자만 쓴다.
//!
//! 계정 id 같은 다른 값은 꺼내지 않고 로그에도 남기지 않는다.

use std::path::Path;
use std::time::Duration;

use serde::Serialize;
use serde_json::Value;

/// 사용률과 초기화 시각(Unix 초)이 있는 창 하나 (`five_hour`, `seven_day`).
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Window {
    pub used_percentage: f64,
    pub resets_at: i64,
}

/// 게이트웨이 지출 한도 (`spend_limit`). 사용률은 한도를 넘으면 100보다 클 수 있다.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Spend {
    pub used_percentage: f64,
    pub resets_at: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub used_usd: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub limit_usd: Option<f64>,
    /// `daily`·`weekly`·`monthly`만. 그 밖이면 None.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub period: Option<String>,
}

/// Claude Code 한도. 칸마다 따로 없을 수 있다.
#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct ClaudeLimits {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub five_hour: Option<Window>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub seven_day: Option<Window>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub spend_limit: Option<Spend>,
}

fn percent(v: Option<&Value>) -> Option<f64> {
    v?.as_f64().filter(|p| p.is_finite() && *p >= 0.0)
}

fn epoch(v: Option<&Value>) -> Option<i64> {
    v?.as_i64().filter(|s| *s > 0)
}

fn usd(v: Option<&Value>) -> Option<f64> {
    v?.as_f64().filter(|d| d.is_finite() && *d >= 0.0)
}

fn window(v: Option<&Value>) -> Option<Window> {
    let v = v?;
    Some(Window {
        used_percentage: percent(v.get("used_percentage"))?,
        resets_at: epoch(v.get("resets_at"))?,
    })
}

fn spend(v: Option<&Value>) -> Option<Spend> {
    let v = v?;
    Some(Spend {
        used_percentage: percent(v.get("used_percentage"))?,
        resets_at: epoch(v.get("resets_at"))?,
        used_usd: usd(v.get("used_usd")),
        limit_usd: usd(v.get("limit_usd")),
        period: v
            .get("period")
            .and_then(Value::as_str)
            .filter(|p| matches!(*p, "daily" | "weekly" | "monthly"))
            .map(str::to_owned),
    })
}

impl ClaudeLimits {
    /// statusLine 입력의 `rate_limits` 객체. 칸마다 틀리면 그 칸만 버린다. 하나도 없으면 None.
    pub fn from_value(v: &Value) -> Option<Self> {
        let limits = ClaudeLimits {
            five_hour: window(v.get("five_hour")),
            seven_day: window(v.get("seven_day")),
            spend_limit: spend(v.get("spend_limit")),
        };
        (!limits.is_empty()).then_some(limits)
    }

    fn is_empty(&self) -> bool {
        self.five_hour.is_none() && self.seven_day.is_none() && self.spend_limit.is_none()
    }

    /// `now`(Unix 초) 기준 초기화 시각이 지난 칸을 뺀다. 남는 칸이 없으면 None.
    pub fn live(&self, now: i64) -> Option<Self> {
        let limits = ClaudeLimits {
            five_hour: self.five_hour.clone().filter(|w| w.resets_at > now),
            seven_day: self.seven_day.clone().filter(|w| w.resets_at > now),
            spend_limit: self.spend_limit.clone().filter(|s| s.resets_at > now),
        };
        (!limits.is_empty()).then_some(limits)
    }
}

/// Codex 한도 창 하나 (`primary`·`secondary`).
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct CodexWindow {
    pub used_percent: f64,
    /// 창 길이(분). 300이면 5시간, 10080이면 주간.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub window_mins: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub resets_at: Option<i64>,
}

fn codex_window(v: Option<&Value>) -> Option<CodexWindow> {
    let v = v?;
    Some(CodexWindow {
        used_percent: percent(v.get("usedPercent"))?,
        window_mins: v
            .get("windowDurationMins")
            .and_then(Value::as_i64)
            .filter(|m| *m > 0),
        resets_at: epoch(v.get("resetsAt")),
    })
}

/// 한도를 읽는 요청의 JSON-RPC id.
const READ_ID: i64 = 2;

/// `account/rateLimits/read` 응답 한 줄에서 창들. 다른 줄·오류 응답·창이 없으면 None.
pub fn parse_codex_response(line: &str) -> Option<Vec<CodexWindow>> {
    let v: Value = serde_json::from_str(line.trim()).ok()?;
    if v.get("id").and_then(Value::as_i64) != Some(READ_ID) {
        return None;
    }
    let limits = v.get("result")?.get("rateLimits")?;
    let windows: Vec<CodexWindow> = [limits.get("primary"), limits.get("secondary")]
        .into_iter()
        .filter_map(codex_window)
        .collect();
    (!windows.is_empty()).then_some(windows)
}

/// `now` 기준 초기화 시각이 지난 창을 뺀다(초기화 시각을 모르면 남긴다). 남는 창이 없으면 None.
pub fn live_codex(windows: &[CodexWindow], now: i64) -> Option<Vec<CodexWindow>> {
    let left: Vec<CodexWindow> = windows
        .iter()
        .filter(|w| w.resets_at.is_none_or(|r| r > now))
        .cloned()
        .collect();
    (!left.is_empty()).then_some(left)
}

/// app-server에 보내는 줄: 초기화 → 초기화 끝 알림 → 한도 읽기.
fn codex_request() -> Vec<u8> {
    let lines = [
        serde_json::json!({
            "id": 1,
            "method": "initialize",
            "params": { "clientInfo": { "name": "pitwall", "version": env!("CARGO_PKG_VERSION") } },
        }),
        serde_json::json!({ "method": "initialized" }),
        serde_json::json!({ "id": READ_ID, "method": "account/rateLimits/read" }),
    ];
    lines
        .iter()
        .map(|l| format!("{l}\n"))
        .collect::<String>()
        .into_bytes()
}

/// app-server 한 번의 시간 제한.
const CODEX_TIMEOUT: Duration = Duration::from_secs(5);
/// app-server 출력을 이만큼까지만 읽는다.
const CODEX_MAX_OUTPUT: usize = 1024 * 1024;

/// `codex app-server`로 한도를 읽는다. 블로킹(최대 5초). 실패하면 None.
pub fn read_codex(
    cli: &crate::maintenance::CodexCli,
    codex_home: &Path,
) -> Option<Vec<CodexWindow>> {
    let mut cmd = crate::process::command(&cli.program);
    cmd.args(&cli.pre)
        .arg("app-server")
        .env("CODEX_HOME", codex_home);
    let line = crate::process::read_line_until(
        &mut cmd,
        &codex_request(),
        CODEX_TIMEOUT,
        CODEX_MAX_OUTPUT,
        |l| {
            serde_json::from_str::<Value>(l.trim())
                .is_ok_and(|v| v.get("id").and_then(Value::as_i64) == Some(READ_ID))
        },
    )?;
    parse_codex_response(&line)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn claude_limits_take_numbers_only() {
        let v = json!({
            "five_hour": { "used_percentage": 72.5, "resets_at": 1_800_000_000 },
            "seven_day": { "used_percentage": 41, "resets_at": 1_800_100_000, "extra": "x" },
            "spend_limit": {
                "used_percentage": 120, "resets_at": 1_800_200_000,
                "used_usd": 360.5, "limit_usd": 300, "period": "monthly"
            }
        });
        let l = ClaudeLimits::from_value(&v).unwrap();
        assert_eq!(
            l.five_hour,
            Some(Window {
                used_percentage: 72.5,
                resets_at: 1_800_000_000
            })
        );
        assert_eq!(l.seven_day.as_ref().unwrap().used_percentage, 41.0);
        let s = l.spend_limit.unwrap();
        assert_eq!(s.used_percentage, 120.0); // 한도를 넘으면 100보다 클 수 있다
        assert_eq!((s.used_usd, s.limit_usd), (Some(360.5), Some(300.0)));
        assert_eq!(s.period.as_deref(), Some("monthly"));
    }

    /// 틀린 칸은 그 칸만 버리고, 다 틀리면 None. 모르는 기간 이름은 버린다.
    #[test]
    fn claude_limits_drop_bad_fields() {
        let v = json!({
            "five_hour": { "used_percentage": -1, "resets_at": 1_800_000_000 },
            "seven_day": { "used_percentage": 10 },
            "spend_limit": { "used_percentage": 5, "resets_at": 1_800_000_000, "period": "<script>" }
        });
        let l = ClaudeLimits::from_value(&v).unwrap();
        assert_eq!(l.five_hour, None);
        assert_eq!(l.seven_day, None);
        assert_eq!(l.spend_limit.unwrap().period, None);
        assert_eq!(ClaudeLimits::from_value(&json!({})), None);
        assert_eq!(ClaudeLimits::from_value(&json!("x")), None);
    }

    #[test]
    fn claude_limits_drop_windows_past_reset() {
        let l = ClaudeLimits::from_value(&json!({
            "five_hour": { "used_percentage": 1, "resets_at": 100 },
            "seven_day": { "used_percentage": 2, "resets_at": 300 },
        }))
        .unwrap();
        let live = l.live(200).unwrap();
        assert_eq!(live.five_hour, None);
        assert!(live.seven_day.is_some());
        assert_eq!(l.live(300), None);
    }

    #[test]
    fn codex_response_takes_primary_and_secondary() {
        let line = json!({
            "id": 2,
            "result": {
                "accountId": "acct-should-not-be-kept",
                "rateLimits": {
                    "limitId": "codex",
                    "primary": { "usedPercent": 18, "windowDurationMins": 300, "resetsAt": 1_800_000_000 },
                    "secondary": { "usedPercent": 63, "windowDurationMins": 10080, "resetsAt": null },
                    "planType": "pro"
                }
            }
        })
        .to_string();
        let w = parse_codex_response(&line).unwrap();
        assert_eq!(
            w,
            vec![
                CodexWindow {
                    used_percent: 18.0,
                    window_mins: Some(300),
                    resets_at: Some(1_800_000_000)
                },
                CodexWindow {
                    used_percent: 63.0,
                    window_mins: Some(10080),
                    resets_at: None
                },
            ]
        );
        assert!(!serde_json::to_string(&w).unwrap().contains("acct"));
    }

    /// 창이 하나만 있어도 된다(지금 Pro 계정은 primary 주간만 온다).
    #[test]
    fn codex_response_with_one_window() {
        let line = r#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":0,"windowDurationMins":10080,"resetsAt":1798341011},"secondary":null}}}"#;
        assert_eq!(parse_codex_response(line).unwrap().len(), 1);
    }

    #[test]
    fn codex_response_ignores_other_lines() {
        assert_eq!(parse_codex_response(r#"{"id":1,"result":{}}"#), None);
        assert_eq!(parse_codex_response(r#"{"method":"skills/changed"}"#), None);
        assert_eq!(
            parse_codex_response(r#"{"id":2,"error":{"code":-1}}"#),
            None
        );
        assert_eq!(
            parse_codex_response(
                r#"{"id":2,"result":{"rateLimits":{"primary":null,"secondary":null}}}"#
            ),
            None
        );
        assert_eq!(parse_codex_response("not json"), None);
    }

    #[test]
    fn live_codex_drops_past_windows() {
        let w = vec![
            CodexWindow {
                used_percent: 1.0,
                window_mins: Some(300),
                resets_at: Some(100),
            },
            CodexWindow {
                used_percent: 2.0,
                window_mins: None,
                resets_at: None,
            },
        ];
        assert_eq!(live_codex(&w, 200).unwrap().len(), 1);
        assert_eq!(live_codex(&w[..1], 200), None);
    }

    #[test]
    fn codex_request_is_three_lines() {
        let text = String::from_utf8(codex_request()).unwrap();
        let methods: Vec<String> = text
            .lines()
            .map(|l| {
                serde_json::from_str::<Value>(l).unwrap()["method"]
                    .as_str()
                    .unwrap()
                    .to_owned()
            })
            .collect();
        assert_eq!(
            methods,
            ["initialize", "initialized", "account/rateLimits/read"]
        );
    }
}
