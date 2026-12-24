//! 내부 이벤트 버스. UI로 보낼 변경 사항을 broadcast로 흘린다.

use serde::Serialize;
use tokio::sync::broadcast;
use uuid::Uuid;

use crate::permission::Resolution;
use crate::project::ProjectId;
use crate::session::{Session, SessionId};
use crate::team::{Team, TeamId, TeamMessage};

/// WebSocket으로 그대로 직렬화되는 이벤트 (DESIGN.md 6.2).
#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(tag = "type")]
pub enum BoardEvent {
    #[serde(rename = "session.upserted")]
    SessionUpserted { session: Box<Session> },
    #[serde(rename = "session.removed")]
    SessionRemoved { session_id: SessionId },
    /// 새 버전 적용(DESIGN.md 4.5)으로 세션을 다시 띄웠다. 앱이 옛 tag 탭을 새 tag로 옮긴다.
    #[serde(rename = "session.restarted")]
    SessionRestarted { old_tag: Uuid, new_tag: Uuid },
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
    /// Jira 알림 하나 (DESIGN.md M6.5-J1).
    #[serde(rename = "jira.notice")]
    JiraNotice { notice: Box<crate::jira::Notice> },
    /// 안 읽은 Jira 알림 수와 사이트 상태. 확인할 때마다·읽음 처리 때 온다.
    /// `seq`는 이번 서버 실행에서 받은 알림 번호(앱이 읽음 요청에 돌려준다).
    #[serde(rename = "jira.unread")]
    JiraUnread {
        count: usize,
        seq: u64,
        sites: serde_json::Value,
    },
    /// 팀 전체 (DESIGN.md 4.9). 만들기·이름·팀원·멈춤이 바뀔 때.
    #[serde(rename = "team.upserted")]
    TeamUpserted { team: Box<Team> },
    #[serde(rename = "team.removed")]
    TeamRemoved { team_id: TeamId },
    /// 새 메시지 또는 전달 상태가 바뀐 메시지 전체.
    #[serde(rename = "team.message")]
    TeamMessage { message: Box<TeamMessage> },
    #[serde(rename = "team.paused")]
    TeamPaused { team_id: TeamId },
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn restarted_event_serializes_with_type_tag() {
        let (old_tag, new_tag) = (Uuid::nil(), Uuid::max());
        let v = serde_json::to_value(BoardEvent::SessionRestarted { old_tag, new_tag }).unwrap();
        assert_eq!(
            v,
            serde_json::json!({"type": "session.restarted",
                "old_tag": old_tag.to_string(), "new_tag": new_tag.to_string()})
        );
    }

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
    fn team_events_serialize_with_type_tag() {
        let v = serde_json::to_value(BoardEvent::TeamRemoved {
            team_id: "ab12cd34".into(),
        })
        .unwrap();
        assert_eq!(
            v,
            serde_json::json!({"type": "team.removed", "team_id": "ab12cd34"})
        );
        let v = serde_json::to_value(BoardEvent::TeamPaused {
            team_id: "ab12cd34".into(),
        })
        .unwrap();
        assert_eq!(
            v,
            serde_json::json!({"type": "team.paused", "team_id": "ab12cd34"})
        );
        let team = Team {
            agent: Default::default(),
            id: "ab12cd34".into(),
            project_id: "p1".into(),
            name: "리뷰".into(),
            members: vec![Uuid::nil()],
            profiles: Default::default(),
            leader: None,
            plan: None,
            paused: false,
            created_at: jiff::Timestamp::UNIX_EPOCH,
        };
        let v = serde_json::to_value(BoardEvent::TeamUpserted {
            team: Box::new(team),
        })
        .unwrap();
        assert_eq!(v["type"], "team.upserted");
        assert_eq!(v["team"]["id"], "ab12cd34");
        assert_eq!(v["team"]["members"][0], Uuid::nil().to_string());
        let message = TeamMessage {
            reply_to: None,
            id: 1,
            team_id: "ab12cd34".into(),
            at: jiff::Timestamp::UNIX_EPOCH,
            kind: crate::team::MessageKind::Message,
            options: None,
            task: None,
            from: None,
            from_name: None,
            to: vec!["s1".into()],
            text: "hi".into(),
            answer: None,
            deliveries: [("s1".to_string(), crate::team::DeliveryState::Queued)].into(),
        };
        let v = serde_json::to_value(BoardEvent::TeamMessage {
            message: Box::new(message),
        })
        .unwrap();
        assert_eq!(v["type"], "team.message");
        assert_eq!(v["message"]["deliveries"]["s1"], "queued");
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
