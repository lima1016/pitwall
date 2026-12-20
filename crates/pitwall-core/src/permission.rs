//! 대기 중인 권한 요청과 응답 대기 (DESIGN.md 4.4).
//!
//! 요청마다 oneshot 채널을 만들고, 사용자(리더 팀 팀원이면 리더도)가 답하거나 시간이 다 될 때까지 기다린다.
//! 결정(`Decision`)은 사용자 또는 리더의 응답(`Board::respond`)에서만 만들어진다. 타임아웃, 정리, 연결 끊김은
//! 모두 "결정 없음"이다. pitwall이 스스로 허용하는 경로는 없다.

use std::sync::Arc;
use std::time::Duration;

use jiff::Timestamp;
use serde::Serialize;
use serde_json::{Value, json};
use tokio::sync::oneshot;
use uuid::Uuid;

use crate::session::registry::Board;

/// 서버가 응답을 기다리는 최대 시간. Claude Code hook 타임아웃(command 기본 600초)보다 짧다.
pub const WAIT_TIMEOUT: Duration = Duration::from_secs(50);

/// 리더 있는 팀의 팀원 요청을 기다리는 시간. 리더가 일하는 중이면 알림을 늦게 읽는다(DESIGN.md 4.4).
pub const LEADER_WAIT_TIMEOUT: Duration = Duration::from_secs(300);

/// 거부 사유가 없을 때 Claude에게 전할 문구.
pub const DEFAULT_DENY_MESSAGE: &str = "Denied by the user in pitwall.";

/// 사용자의 결정.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Decision {
    Allow,
    Deny { message: Option<String> },
}

impl Decision {
    /// `pitwall hook PermissionRequest`가 stdout으로 낼 JSON (공식 문서 2026-11-14 확인).
    pub fn hook_output(&self) -> Value {
        let decision = match self {
            Decision::Allow => json!({ "behavior": "allow" }),
            Decision::Deny { message } => {
                let message = message
                    .as_deref()
                    .map(str::trim)
                    .filter(|m| !m.is_empty())
                    .unwrap_or(DEFAULT_DENY_MESSAGE);
                json!({ "behavior": "deny", "message": message })
            }
        };
        json!({
            "hookSpecificOutput": {
                "hookEventName": "PermissionRequest",
                "decision": decision,
            }
        })
    }

    pub fn resolution(&self) -> Resolution {
        match self {
            Decision::Allow => Resolution::Allow,
            Decision::Deny { .. } => Resolution::Deny,
        }
    }
}

/// 대기 요청이 끝난 이유 (`request.resolved`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Resolution {
    Allow,
    Deny,
    /// 터미널 응답, 중지, 종료, 같은 세션의 새 요청으로 정리됨.
    Cleared,
    /// hook이 더 기다리지 않음 (타임아웃, 연결 끊김). 터미널이 계속 묻는다.
    TimedOut,
}

/// 응답을 기다리는 쪽이 쥐는 핸들. 버려지면(타임아웃, hook 연결 끊김) 요청을 만료시킨다.
pub struct PermissionWait {
    board: Arc<Board>,
    request_id: Uuid,
    rx: Option<oneshot::Receiver<Decision>>,
}

impl PermissionWait {
    pub(crate) fn new(
        board: Arc<Board>,
        request_id: Uuid,
        rx: oneshot::Receiver<Decision>,
    ) -> Self {
        PermissionWait {
            board,
            request_id,
            rx: Some(rx),
        }
    }

    pub fn request_id(&self) -> Uuid {
        self.request_id
    }

    /// 결정이 이미 와 있는지(꺼내지 않고 본다). 정리돼 닫힌 요청은 false.
    pub fn answered(&self) -> bool {
        self.rx.as_ref().is_some_and(|rx| !rx.is_empty())
    }

    /// 사용자 결정을 기다린다. 시간이 다 되거나 요청이 정리되면 None.
    pub async fn wait(mut self, timeout: Duration) -> Option<Decision> {
        let rx = self.rx.take()?;
        match tokio::time::timeout(timeout, rx).await {
            Ok(Ok(decision)) => Some(decision),
            // 채널이 닫힘(정리됨) 또는 시간 초과: 결정 없음.
            Ok(Err(_)) | Err(_) => None,
        }
        // 여기서 self가 버려지며 아직 대기 중이면 만료된다.
    }
}

impl Drop for PermissionWait {
    fn drop(&mut self) {
        self.board
            .expire_permission(self.request_id, Timestamp::now());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn allow_output_matches_hook_format() {
        assert_eq!(
            Decision::Allow.hook_output(),
            json!({"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}})
        );
    }

    #[test]
    fn deny_output_always_has_a_message() {
        let with = Decision::Deny {
            message: Some("use npm ci".into()),
        };
        assert_eq!(
            with.hook_output(),
            json!({"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"use npm ci"}}})
        );
        for message in [None, Some("   ".to_owned())] {
            let v = Decision::Deny { message }.hook_output();
            assert_eq!(v["hookSpecificOutput"]["decision"]["behavior"], "deny");
            assert_eq!(
                v["hookSpecificOutput"]["decision"]["message"],
                DEFAULT_DENY_MESSAGE
            );
        }
    }

    #[test]
    fn wait_timeout_is_shorter_than_claude_hook_default() {
        assert_eq!(WAIT_TIMEOUT, Duration::from_secs(50));
        assert!(WAIT_TIMEOUT < Duration::from_secs(600));
    }

    #[test]
    fn leader_wait_is_five_minutes_and_under_the_hook_limit() {
        assert_eq!(LEADER_WAIT_TIMEOUT, Duration::from_secs(300));
        assert!(LEADER_WAIT_TIMEOUT > WAIT_TIMEOUT);
        assert!(LEADER_WAIT_TIMEOUT < Duration::from_secs(600));
    }

    #[test]
    fn resolution_serializes_snake_case() {
        assert_eq!(
            serde_json::to_value(Resolution::TimedOut).unwrap(),
            "timed_out"
        );
        assert_eq!(Decision::Allow.resolution(), Resolution::Allow);
        assert_eq!(
            Decision::Deny { message: None }.resolution(),
            Resolution::Deny
        );
    }
}
