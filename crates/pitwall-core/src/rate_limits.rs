//! Claude 플랜 사용량 (DESIGN.md 4.x "사용량"). owned 세션의 statusLine 입력 `rate_limits`에서 온다.
//!
//! Claude Code 문서(statusline): `rate_limits.five_hour`·`seven_day`의 `used_percentage`(0~100)와
//! `resets_at`(Unix 초). Pro·Max·Ultra 구독자와 사용 한도가 있는 gateway 뒤에서만, 첫 응답 뒤부터 온다.
//! 계정 단위인지 세션 단위인지는 문서에 없어 가장 최근 값 하나만 둔다. 디스크에 쓰지 않는다.
//!
//! [`fields`]는 진단용: statusLine 입력의 키 이름만(값 없음) 모은다. 회사 계정에서 무엇이 오는지 보려고.

use std::sync::Mutex;

use serde::{Deserialize, Serialize};
use serde_json::Value;

/// 창 하나 (5시간 또는 7일).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Window {
    /// 0~100 정수.
    pub used_percent: u8,
    /// 초기화 시각 (Unix 초). 없으면 None.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub resets_at: Option<i64>,
}

/// 마지막으로 받은 사용량과 진단용 키 이름.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct RateLimits {
    #[serde(default)]
    pub five_hour: Option<Window>,
    #[serde(default)]
    pub seven_day: Option<Window>,
    /// statusLine 입력의 키 경로(깊이 3까지, 이름만, [`MAX_FIELDS`]개까지). 예: `rate_limits.five_hour.resets_at`.
    #[serde(default)]
    pub fields: Vec<String>,
}

/// 진단용 키 이름 상한.
pub const MAX_FIELDS: usize = 80;
/// 키 이름 하나 상한 (이상한 입력이 커지지 않게).
const MAX_KEY: usize = 64;

fn window(v: Option<&Value>) -> Option<Window> {
    let w = v?;
    let p = w
        .get("used_percentage")?
        .as_f64()
        .filter(|p| p.is_finite())?;
    Some(Window {
        used_percent: p.round().clamp(0.0, 100.0) as u8,
        resets_at: w
            .get("resets_at")
            .and_then(|r| r.as_i64().or_else(|| r.as_f64().map(|f| f as i64))),
    })
}

/// 키 경로 이름만. 객체만 내려가고 배열·값은 이름에서 멈춘다.
pub fn fields(v: &Value) -> Vec<String> {
    fn walk(v: &Value, prefix: &str, depth: usize, out: &mut Vec<String>) {
        let Value::Object(m) = v else { return };
        let mut keys: Vec<&String> = m.keys().collect();
        keys.sort();
        for key in keys {
            if out.len() >= MAX_FIELDS {
                return;
            }
            let k: String = key.chars().take(MAX_KEY).collect();
            let path = if prefix.is_empty() {
                k
            } else {
                format!("{prefix}.{k}")
            };
            out.push(path.clone());
            if depth < 3 {
                walk(&m[key], &path, depth + 1, out);
            }
        }
    }
    let mut out = Vec::new();
    walk(v, "", 1, &mut out);
    out
}

/// statusLine 입력 전체에서 사용량과 키 이름을 꺼낸다.
pub fn from_status_line(v: &Value) -> RateLimits {
    let r = v.get("rate_limits");
    RateLimits {
        five_hour: window(r.and_then(|r| r.get("five_hour"))),
        seven_day: window(r.and_then(|r| r.get("seven_day"))),
        fields: fields(v),
    }
}

/// 서버가 들고 있는 마지막 값. 바뀌었을 때만 알린다.
#[derive(Default)]
pub struct Latest(Mutex<Option<RateLimits>>);

impl Latest {
    /// 새 값을 넣는다. 사용량 창이 둘 다 없는 입력은 지난 사용량을 지우지 않는다
    /// (다른 세션은 아직 첫 응답 전일 수 있다). 키 이름은 늘 마지막 입력 것으로 바꾼다.
    /// 바뀌었으면 새 값.
    pub fn set(&self, mut new: RateLimits) -> Option<RateLimits> {
        // 요청으로 온 값이라 다시 자른다.
        new.fields.truncate(MAX_FIELDS);
        for f in &mut new.fields {
            *f = f.chars().take(MAX_KEY * 3 + 2).collect();
        }
        for w in [&mut new.five_hour, &mut new.seven_day]
            .into_iter()
            .flatten()
        {
            w.used_percent = w.used_percent.min(100);
        }
        let mut cur = self.0.lock().unwrap_or_else(|e| e.into_inner());
        let merged = match (&*cur, new.five_hour.is_none() && new.seven_day.is_none()) {
            (Some(old), true) => RateLimits {
                five_hour: old.five_hour,
                seven_day: old.seven_day,
                fields: new.fields,
            },
            _ => new,
        };
        if cur.as_ref() == Some(&merged) {
            return None;
        }
        *cur = Some(merged.clone());
        Some(merged)
    }

    pub fn get(&self) -> Option<RateLimits> {
        self.0.lock().unwrap_or_else(|e| e.into_inner()).clone()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn reads_both_windows_rounded_and_clamped() {
        let v = json!({"session_id":"s","rate_limits":{
            "five_hour":{"used_percentage":41.6,"resets_at":1765000000},
            "seven_day":{"used_percentage":120.0}}});
        let r = from_status_line(&v);
        assert_eq!(
            r.five_hour,
            Some(Window {
                used_percent: 42,
                resets_at: Some(1_765_000_000)
            })
        );
        assert_eq!(
            r.seven_day,
            Some(Window {
                used_percent: 100,
                resets_at: None
            })
        );
    }

    #[test]
    fn missing_or_broken_windows_are_none() {
        let r = from_status_line(&json!({"session_id":"s"}));
        assert_eq!((r.five_hour, r.seven_day), (None, None));
        let r = from_status_line(
            &json!({"rate_limits":{"five_hour":{"used_percentage":"x"},"seven_day":null}}),
        );
        assert_eq!((r.five_hour, r.seven_day), (None, None));
    }

    #[test]
    fn fields_are_names_only_sorted_and_bounded() {
        let v = json!({"session_id":"secret-id","cost":{"total_cost_usd":1.5},
            "rate_limits":{"five_hour":{"used_percentage":1,"resets_at":2}},"list":[{"a":1}]});
        let f = fields(&v);
        assert_eq!(
            f,
            [
                "cost",
                "cost.total_cost_usd",
                "list",
                "rate_limits",
                "rate_limits.five_hour",
                "rate_limits.five_hour.resets_at",
                "rate_limits.five_hour.used_percentage",
                "session_id"
            ]
        );
        assert!(!f.iter().any(|k| k.contains("secret")));
        let mut big = serde_json::Map::new();
        for i in 0..200 {
            big.insert(format!("k{i:03}"), json!(1));
        }
        assert_eq!(fields(&Value::Object(big)).len(), MAX_FIELDS);
    }

    #[test]
    fn latest_keeps_usage_when_a_session_has_none_yet_and_reports_changes_only() {
        let l = Latest::default();
        let with = from_status_line(&json!({"rate_limits":{"five_hour":{"used_percentage":10}}}));
        assert!(l.set(with.clone()).is_some());
        assert!(l.set(with).is_none());
        let none = from_status_line(&json!({"session_id":"s2"}));
        let kept = l.set(none).expect("fields changed");
        assert_eq!(kept.five_hour.map(|w| w.used_percent), Some(10));
        assert_eq!(kept.fields, ["session_id"]);
        let newer = from_status_line(&json!({"rate_limits":{"five_hour":{"used_percentage":11}}}));
        assert_eq!(
            l.set(newer)
                .and_then(|r| r.five_hour)
                .map(|w| w.used_percent),
            Some(11)
        );
    }
}
