//! 팀별 메시지 기록: 팀당 최근 300개, 메모리만 (DESIGN.md 4.9).

use std::collections::{BTreeMap, VecDeque};

use jiff::Timestamp;
use serde::Serialize;

use super::TeamId;
use crate::session::SessionId;

/// 팀당 보관 개수.
pub const MAX_PER_TEAM: usize = 300;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum DeliveryState {
    Pasted,
    Cancelled,
    Delivered,
    Queued,
    Held,
    Dropped,
}

/// 채널 메시지 종류. `reply`는 세션이 시킨 일을 마치고 올린 답이다 (DESIGN.md 4.9).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum MessageKind {
    #[default]
    Message,
    Reply,
    /// 팀원이 들어왔다(`from`·`from_name` = 그 팀원, 본문 없음).
    Join,
    /// 들어왔던 팀원이 빠졌다(`text` = `removed` 사용자가 뺌 | `ended` 끝남).
    Leave,
    /// 리더가 낸 계획(본문 = 작업 수·새 팀원 수 요약 한 줄, 아무에게도 전달 안 함).
    Plan,
    /// 리더가 사용자에게 묻는 질문.
    Ask,
    /// 리더 팀 팀원의 권한 요청과 그 결정 한 줄.
    Permission,
    /// 작업 배정·보고.
    Task,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct TeamMessage {
    pub id: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reply_to: Option<u64>,
    pub team_id: TeamId,
    pub at: Timestamp,
    pub kind: MessageKind,
    /// `ask`의 선택지.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub options: Option<Vec<String>>,
    /// 관련 작업 번호.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub task: Option<u32>,
    /// None = 사용자.
    pub from: Option<SessionId>,
    pub from_name: Option<String>,
    pub to: Vec<SessionId>,
    pub text: String,
    /// `ask`에 사용자가 한 답. 답하기 전엔 없다.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub answer: Option<String>,
    pub deliveries: BTreeMap<SessionId, DeliveryState>,
}

#[derive(Debug, Default)]
pub struct MessageLog {
    next: u64,
    teams: BTreeMap<TeamId, VecDeque<TeamMessage>>,
}

impl MessageLog {
    pub fn new() -> Self {
        Self::default()
    }

    /// 다음 메시지 id. 프로세스 안에서 1부터 늘어난다.
    pub fn next_id(&mut self) -> u64 {
        self.next += 1;
        self.next
    }

    pub fn push(&mut self, m: TeamMessage) {
        let q = self.teams.entry(m.team_id.clone()).or_default();
        q.push_back(m);
        while q.len() > MAX_PER_TEAM {
            q.pop_front();
        }
    }

    pub fn update(
        &mut self,
        team: &str,
        id: u64,
        session: &str,
        state: DeliveryState,
    ) -> Option<&TeamMessage> {
        let m = self.teams.get_mut(team)?.iter_mut().find(|m| m.id == id)?;
        m.deliveries.insert(session.to_string(), state);
        Some(&*m)
    }

    /// 질문 메시지에 답을 적는다.
    pub fn set_answer(&mut self, team: &str, id: u64, text: String) -> Option<&TeamMessage> {
        let m = self.teams.get_mut(team)?.iter_mut().find(|m| m.id == id)?;
        m.answer = Some(text);
        Some(&*m)
    }

    pub fn get(&self, team: &str, id: u64) -> Option<&TeamMessage> {
        self.teams.get(team)?.iter().find(|m| m.id == id)
    }

    /// `id`보다 뒤에 기록된 그 팀 메시지.
    pub fn after(&self, team: &str, id: u64) -> impl Iterator<Item = &TeamMessage> {
        self.teams
            .get(team)
            .into_iter()
            .flatten()
            .filter(move |m| m.id > id)
    }

    pub fn recent(&self, team: &str) -> Vec<TeamMessage> {
        self.teams
            .get(team)
            .map(|q| q.iter().cloned().collect())
            .unwrap_or_default()
    }

    pub fn drop_team(&mut self, team: &str) {
        self.teams.remove(team);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn msg(id: u64, team: &str) -> TeamMessage {
        TeamMessage {
            id,
            reply_to: None,
            team_id: team.to_string(),
            at: Timestamp::now(),
            kind: MessageKind::Message,
            options: None,
            task: None,
            from: None,
            from_name: None,
            to: vec!["a".into()],
            text: format!("m{id}"),
            answer: None,
            deliveries: BTreeMap::from([("a".to_string(), DeliveryState::Queued)]),
        }
    }

    #[test]
    fn log_keeps_300_per_team() {
        let mut log = MessageLog::new();
        for _ in 0..305 {
            let id = log.next_id();
            log.push(msg(id, "t1"));
        }
        log.push(msg(999, "t2"));
        let r = log.recent("t1");
        assert_eq!(r.len(), 300);
        assert_eq!(r.first().unwrap().id, 6);
        assert_eq!(r.last().unwrap().id, 305);
        assert_eq!(log.recent("t2").len(), 1);
    }

    #[test]
    fn ids_start_at_one_and_grow() {
        let mut log = MessageLog::new();
        assert_eq!(log.next_id(), 1);
        assert_eq!(log.next_id(), 2);
    }

    #[test]
    fn update_changes_state_and_drop_team_clears() {
        let mut log = MessageLog::new();
        log.push(msg(1, "t1"));
        let m = log.update("t1", 1, "a", DeliveryState::Delivered).unwrap();
        assert_eq!(m.deliveries["a"], DeliveryState::Delivered);
        assert!(log.update("t1", 2, "a", DeliveryState::Held).is_none());
        assert!(log.update("t9", 1, "a", DeliveryState::Held).is_none());
        log.drop_team("t1");
        assert!(log.recent("t1").is_empty());
    }

    #[test]
    fn delivery_state_serializes_snake_case() {
        assert_eq!(
            serde_json::to_string(&DeliveryState::Delivered).unwrap(),
            "\"delivered\""
        );
    }
}
