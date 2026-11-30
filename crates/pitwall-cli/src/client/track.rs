//! 세션 하나를 WebSocket 이벤트로 따라간다 (DESIGN.md 4.7 "id 따라가기").
//! owned 세션은 첫 hook에서 id가 tag에서 Claude `session_id`로 바뀐다 (4.5).

use std::time::Instant;

use chrono::{DateTime, FixedOffset};
use serde_json::Value;

use super::format::{str_field, tag_of};

pub struct Tracked {
    /// 가장 최근에 본 세션 객체 (서버 모양 그대로).
    pub session: Value,
    /// `session.removed`를 받은 때. 같은 tag의 세션이 다시 오면 지운다.
    pub removed_at: Option<Instant>,
}

fn updated_at(session: &Value) -> Option<DateTime<FixedOffset>> {
    str_field(session, "updated_at").and_then(|t| DateTime::parse_from_rfc3339(t).ok())
}

impl Tracked {
    pub fn new(session: Value) -> Self {
        Tracked {
            session,
            removed_at: None,
        }
    }

    pub fn id(&self) -> &str {
        str_field(&self.session, "id").unwrap_or_default()
    }

    pub fn tag(&self) -> Option<&str> {
        tag_of(&self.session)
    }

    pub fn status(&self) -> &str {
        str_field(&self.session, "status").unwrap_or_default()
    }

    /// 서버 메시지 하나를 반영한다. 이 세션의 것이 아니면 무시한다.
    pub fn apply(&mut self, event: &Value, now: Instant) {
        match str_field(event, "type") {
            Some("session.upserted") => {
                let Some(s) = event.get("session") else {
                    return;
                };
                let same_id = str_field(s, "id") == Some(self.id());
                let same_tag = self.tag().is_some() && tag_of(s) == self.tag();
                if !same_id && !same_tag {
                    return;
                }
                // 연결 직후의 스냅샷은 REST로 읽은 것보다 오래됐을 수 있다. 옛 상태로 되돌리지 않는다.
                if let (Some(new), Some(old)) = (updated_at(s), updated_at(&self.session))
                    && new < old
                {
                    return;
                }
                self.session = s.clone();
                self.removed_at = None;
            }
            Some("session.removed") if str_field(event, "session_id") == Some(self.id()) => {
                self.removed_at = Some(now);
            }
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const TAG: &str = "3f0c1c4e-0000-4000-8000-000000000001";

    fn owned(id: &str, status: &str, at: &str) -> Value {
        json!({"id": id, "status": status, "origin": {"kind": "owned", "tag": TAG},
               "updated_at": at})
    }

    fn upsert(session: Value) -> Value {
        json!({"type": "session.upserted", "session": session})
    }

    #[test]
    fn follows_the_id_change_by_tag() {
        let now = Instant::now();
        let mut t = Tracked::new(owned(TAG, "starting", "2026-11-30T10:00:00Z"));
        t.apply(&json!({"type": "session.removed", "session_id": TAG}), now);
        assert!(t.removed_at.is_some());
        t.apply(
            &upsert(owned("claude-1", "working", "2026-11-30T10:00:01Z")),
            now,
        );
        assert_eq!(t.id(), "claude-1");
        assert_eq!(t.status(), "working");
        assert!(t.removed_at.is_none());

        // 옛 id가 지워졌다는 이벤트가 늦게 와도 지금 세션과는 상관없다.
        t.apply(&json!({"type": "session.removed", "session_id": TAG}), now);
        assert!(t.removed_at.is_none());
        t.apply(
            &json!({"type": "session.removed", "session_id": "claude-1"}),
            now,
        );
        assert!(t.removed_at.is_some());
    }

    #[test]
    fn ignores_other_sessions_and_older_snapshots() {
        let now = Instant::now();
        let mut t = Tracked::new(owned("claude-1", "working", "2026-11-30T10:00:05Z"));
        t.apply(
            &upsert(
                json!({"id": "other", "status": "idle", "origin": {"kind": "observed"},
                           "updated_at": "2026-11-30T10:00:09Z"}),
            ),
            now,
        );
        assert_eq!(t.status(), "working");
        t.apply(
            &upsert(owned("claude-1", "idle", "2026-11-30T10:00:01Z")),
            now,
        );
        assert_eq!(t.status(), "working", "오래된 스냅샷은 무시한다");
        t.apply(
            &upsert(owned("claude-1", "idle", "2026-11-30T10:00:05Z")),
            now,
        );
        assert_eq!(t.status(), "idle");
        t.apply(
            &json!({"type": "pty.output", "session_id": "claude-1", "data": ""}),
            now,
        );
        t.apply(
            &json!({"type": "session.removed", "session_id": "other"}),
            now,
        );
        assert!(t.removed_at.is_none());
    }

    #[test]
    fn observed_sessions_match_by_id_only() {
        let now = Instant::now();
        let mut t = Tracked::new(json!({"id": "obs", "status": "working",
            "origin": {"kind": "observed"}, "updated_at": "2026-11-30T10:00:00Z"}));
        assert_eq!(t.tag(), None);
        t.apply(
            &upsert(
                json!({"id": "obs2", "status": "idle", "origin": {"kind": "observed"},
                           "updated_at": "2026-11-30T10:00:01Z"}),
            ),
            now,
        );
        assert_eq!(t.id(), "obs");
        assert_eq!(t.status(), "working");
    }
}
