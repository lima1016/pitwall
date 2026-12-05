//! 내부 이벤트 버스. UI로 보낼 변경 사항을 broadcast로 흘린다.

use serde::Serialize;
use tokio::sync::broadcast;
use uuid::Uuid;

use crate::permission::Resolution;
use crate::project::ProjectId;
use crate::session::{Session, SessionId};

/// WebSocket으로 그대로 직렬화되는 이벤트 (DESIGN.md 6.2).
#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(tag = "type")]
pub enum BoardEvent {
    #[serde(rename = "session.upserted")]
    SessionUpserted { session: Box<Session> },
    #[serde(rename = "session.removed")]
    SessionRemoved { session_id: SessionId },
    /// 보드에서 답할 수 있는 권한 요청이 생겼다.
    #[serde(rename = "request.created")]
    RequestCreated {
        session_id: SessionId,
        request_id: Uuid,
        tool_name: String,
        summary: String,
    },
    #[serde(rename = "request.resolved")]
    RequestResolved {
        session_id: SessionId,
        request_id: Uuid,
        resolution: Resolution,
    },
    /// 허용된 메모리 파일이 바뀌었다 (만들기, 고치기, 지우기). 경로는 프로젝트 기준 `/` 구분.
    #[serde(rename = "memory.changed")]
    MemoryChanged { project_id: ProjectId, path: String },
    /// worktree 빌드 결과를 메인 폴더로 복사했다(또는 못 했다).
    #[serde(rename = "artifact.copied")]
    ArtifactCopied {
        project_id: ProjectId,
        file: String,
        /// 프로젝트 기준 폴더 (`build/libs`, `target`).
        dir: String,
        dest: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        error: Option<String>,
    },
    /// Jira 알림 하나 (DESIGN.md M6.5-J1).
    #[serde(rename = "jira.notice")]
    JiraNotice { notice: Box<crate::jira::Notice> },
    /// Claude 플랜 사용량이 바뀌었다 (owned 세션 statusLine `rate_limits`). 연결 직후에도 한 번 온다.
    #[serde(rename = "usage.changed")]
    UsageChanged {
        usage: crate::rate_limits::RateLimits,
    },
    /// 안 읽은 Jira 알림 수와 사이트 상태. 확인할 때마다·읽음 처리 때 온다.
    /// `seq`는 이번 서버 실행에서 받은 알림 번호(앱이 읽음 요청에 돌려준다).
    #[serde(rename = "jira.unread")]
    JiraUnread {
        count: usize,
        seq: u64,
        sites: serde_json::Value,
    },
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn request_events_serialize_with_type_tag() {
        let id = Uuid::nil();
        let v = serde_json::to_value(BoardEvent::RequestCreated {
            session_id: "s1".into(),
            request_id: id,
            tool_name: "Bash".into(),
            summary: "Bash: ls".into(),
        })
        .unwrap();
        assert_eq!(
            v,
            serde_json::json!({"type": "request.created", "session_id": "s1",
                "request_id": id.to_string(), "tool_name": "Bash", "summary": "Bash: ls"})
        );
        let v = serde_json::to_value(BoardEvent::RequestResolved {
            session_id: "s1".into(),
            request_id: id,
            resolution: Resolution::Cleared,
        })
        .unwrap();
        assert_eq!(
            v,
            serde_json::json!({"type": "request.resolved", "session_id": "s1",
                "request_id": id.to_string(), "resolution": "cleared"})
        );
    }

    #[test]
    fn memory_changed_serializes_with_type_tag() {
        let v = serde_json::to_value(BoardEvent::MemoryChanged {
            project_id: "p1".into(),
            path: ".claude/settings.json".into(),
        })
        .unwrap();
        assert_eq!(
            v,
            serde_json::json!({"type": "memory.changed", "project_id": "p1",
                "path": ".claude/settings.json"})
        );
    }
}

#[derive(Debug, Clone)]
pub struct EventBus {
    tx: broadcast::Sender<BoardEvent>,
}

impl EventBus {
    pub fn new(capacity: usize) -> Self {
        let (tx, _) = broadcast::channel(capacity);
        EventBus { tx }
    }

    /// 구독자가 없어도 오류가 아니다.
    pub fn publish(&self, event: BoardEvent) {
        let _ = self.tx.send(event);
    }

    pub fn subscribe(&self) -> broadcast::Receiver<BoardEvent> {
        self.tx.subscribe()
    }
}

impl Default for EventBus {
    fn default() -> Self {
        EventBus::new(256)
    }
}
