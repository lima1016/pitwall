//! 팀 목록과 멤버 배정. 세션 owned 태그(`Uuid`)만 다루고, 소유·종료 검사는 호출자가 한다.

use std::collections::BTreeMap;

use jiff::Timestamp;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::delivery::is_invisible;
use crate::project::{ProjectId, group_name, short_id};

pub type TeamId = String;

/// 프로젝트당 팀 수 상한.
pub const MAX_TEAMS_PER_PROJECT: usize = 20;
/// 팀 메시지 본문 바이트 상한.
pub const TEXT_MAX_BYTES: usize = 8192;

/// 팀원 얼굴 그림 수. 앱의 테마별 팀원 그림 수와 같다.
pub const FACES: u8 = 12;
/// 맡은 일 글자 수 상한.
pub const DUTY_MAX_CHARS: usize = 500;

/// 팀원 소개: 얼굴 번호와 맡은 일. 이름은 세션 이름이다.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Profile {
    pub face: u8,
    pub duty: Option<String>,
    /// 팀에서 띄운 세션. 팀을 지우면 같이 끝낸다(끌어다 넣은 세션은 아니다).
    pub spawned: bool,
}

/// 새 팀원으로 띄울 때 사용자가 정한 것 (`POST /api/sessions`의 `member`).
#[derive(Debug, Default, Clone, PartialEq, Eq, Deserialize)]
pub struct MemberSpec {
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub duty: Option<String>,
    #[serde(default)]
    pub face: Option<u8>,
    /// 이 세션을 팀 리더로 띄운다(Claude 팀만, 한 팀에 한 명). 서버가 확인하고 비밀값을 만든다.
    #[serde(default)]
    pub leader: bool,
    /// 요청으로는 못 정한다. [`TeamHub::join_spawned`](super::TeamHub::join_spawned)가 켠다.
    #[serde(skip)]
    pub spawned: bool,
}

impl MemberSpec {
    /// 빈 값은 없음으로, 맡은 일의 줄바꿈은 공백으로 맞추고 검사한다. 이름 `all`과 쉼표는 `team send`의
    /// 받는 사람 표기와 겹쳐 안 된다.
    pub fn checked(&self) -> Result<MemberSpec, TeamError> {
        let name = match self.name.as_deref().map(str::trim) {
            None | Some("") => None,
            Some(n) => Some(team_name(n)?.to_owned()),
        };
        if let Some(n) = &name {
            check_member_name(n)?;
        }
        let duty = self.duty.as_deref().unwrap_or_default();
        let duty = duty.split_whitespace().collect::<Vec<_>>().join(" ");
        if duty.chars().count() > DUTY_MAX_CHARS
            || duty.chars().any(|c| c.is_control() || is_invisible(c))
        {
            return Err(TeamError::InvalidDuty);
        }
        if self.face.is_some_and(|f| f >= FACES) {
            return Err(TeamError::InvalidFace);
        }
        Ok(MemberSpec {
            name,
            duty: (!duty.is_empty()).then_some(duty),
            face: self.face,
            leader: self.leader,
            spawned: false,
        })
    }
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Team {
    pub id: TeamId,
    pub project_id: ProjectId,
    pub agent: crate::agent::Agent,
    pub name: String,
    /// 멤버 세션의 owned 태그. 앱은 `Session.team`으로 소속을 안다.
    pub members: Vec<Uuid>,
    /// 멤버 tag마다 하나.
    pub profiles: BTreeMap<Uuid, Profile>,
    /// 리더 팀원의 tag. 비밀값은 여기 없다(허브 메모리에만).
    pub leader: Option<Uuid>,
    /// 열린 계획과 작업 장부. 없으면 `null`.
    pub plan: Option<super::plan::Plan>,
    pub paused: bool,
    pub created_at: Timestamp,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum TeamError {
    #[error("team not found")]
    NotFound,
    #[error("team name must be 1 to 40 characters without control characters")]
    InvalidName,
    #[error("a team with this name already exists in the project")]
    DuplicateName,
    #[error("a project can have at most 20 teams")]
    TooMany,
    #[error("session agent does not match team")]
    AgentMismatch,
    #[error("session has ended")]
    Ended,
    #[error("session is already in another team")]
    InOtherTeam,
    #[error("session is not in a team")]
    NotInTeam,
    #[error("team is paused")]
    Paused,
    #[error("text must be 1 to 8192 bytes without control characters")]
    InvalidText,
    #[error("duty must be at most 500 characters without control characters")]
    InvalidDuty,
    #[error("unknown face")]
    InvalidFace,
    #[error("leaders are only supported for Claude teams")]
    LeaderUnsupported,
    #[error("team already has a leader")]
    LeaderTaken,
    #[error("only the team leader can do this")]
    NotLeader,
    #[error("leader approvals are off")]
    ApprovalsOff,
    #[error("team has no plan")]
    NoPlan,
    #[error("unknown task")]
    UnknownTask,
    #[error("task is not running")]
    TaskNotRunning,
    #[error("task is not ready")]
    TaskNotReady,
    #[error("question is already answered")]
    AlreadyAnswered,
    #[error("invalid plan: {0}")]
    InvalidPlan(&'static str),
    #[error("request body is too large")]
    TooLarge,
    #[error("wrong approval code")]
    BadCode,
}

/// 이름 `all`과 쉼표는 `team send`의 받는 사람 표기와 겹쳐 안 된다. 이름은 다른 팀원 터미널에 들어가니
/// 보이지 않는 글자와 보통 공백이 아닌 공백(줄 바꿈 글자 포함)도 안 된다(가짜 `[팀 · …]` 줄 막기).
pub fn check_member_name(name: &str) -> Result<(), TeamError> {
    let odd = |c: char| c.is_control() || is_invisible(c) || (c.is_whitespace() && c != ' ');
    if name == "all" || name.contains(',') || name.chars().any(odd) {
        return Err(TeamError::InvalidName);
    }
    Ok(())
}

fn team_name(name: &str) -> Result<&str, TeamError> {
    let name = group_name(name).map_err(|_| TeamError::InvalidName)?;
    if name.chars().any(is_invisible) {
        return Err(TeamError::InvalidName);
    }
    Ok(name)
}

/// 팀 메시지 본문 검사: 1~8192바이트, 제어 문자는 `\n`·`\t`만.
pub fn validate_text(text: &str) -> Result<(), TeamError> {
    if text.is_empty()
        || text.len() > TEXT_MAX_BYTES
        || text
            .chars()
            .any(|c| c.is_control() && c != '\n' && c != '\t')
    {
        return Err(TeamError::InvalidText);
    }
    Ok(())
}

#[derive(Debug, Default)]
pub struct TeamBook {
    teams: Vec<Team>,
}

impl TeamBook {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn create(
        &mut self,
        project_id: &str,
        name: &str,
        now: Timestamp,
    ) -> Result<Team, TeamError> {
        self.create_for_agent(project_id, name, Default::default(), now)
    }

    pub fn create_for_agent(
        &mut self,
        project_id: &str,
        name: &str,
        agent: crate::agent::Agent,
        now: Timestamp,
    ) -> Result<Team, TeamError> {
        let name = team_name(name)?;
        let in_project = || self.teams.iter().filter(|t| t.project_id == project_id);
        if in_project().any(|t| t.name == name) {
            return Err(TeamError::DuplicateName);
        }
        if in_project().count() >= MAX_TEAMS_PER_PROJECT {
            return Err(TeamError::TooMany);
        }
        let id = short_id(|id| self.teams.iter().any(|t| t.id == id));
        let team = Team {
            id,
            project_id: project_id.to_owned(),
            agent,
            name: name.to_owned(),
            members: Vec::new(),
            profiles: BTreeMap::new(),
            leader: None,
            plan: None,
            paused: false,
            created_at: now,
        };
        self.teams.push(team.clone());
        Ok(team)
    }

    pub fn rename(&mut self, id: &str, name: &str) -> Result<Team, TeamError> {
        let name = team_name(name)?;
        let idx = self.index(id)?;
        let project = &self.teams[idx].project_id;
        if self
            .teams
            .iter()
            .any(|t| t.project_id == *project && t.name == name && t.id != id)
        {
            return Err(TeamError::DuplicateName);
        }
        self.teams[idx].name = name.to_owned();
        Ok(self.teams[idx].clone())
    }

    pub fn delete(&mut self, id: &str) -> Result<Team, TeamError> {
        let idx = self.index(id)?;
        Ok(self.teams.remove(idx))
    }

    /// 프로젝트의 팀을 모두 지우고 지운 팀 id를 돌려준다.
    pub fn remove_project(&mut self, project_id: &str) -> Vec<TeamId> {
        let mut removed = Vec::new();
        self.teams.retain(|t| {
            let hit = t.project_id == project_id;
            if hit {
                removed.push(t.id.clone());
            }
            !hit
        });
        removed
    }

    /// 얼굴을 안 정했으면 팀에서 아직 안 쓰는 것 가운데 첫 번째(다 쓰면 순서대로).
    pub fn add_member(&mut self, id: &str, tag: Uuid, spec: &MemberSpec) -> Result<(), TeamError> {
        let idx = self.index(id)?;
        if let Some(other) = self.team_of(tag) {
            if other.id != id {
                return Err(TeamError::InOtherTeam);
            }
            return Ok(());
        }
        let team = &mut self.teams[idx];
        let face = spec.face.unwrap_or_else(|| {
            (0..FACES)
                .find(|f| team.profiles.values().all(|p| p.face != *f))
                .unwrap_or((team.members.len() % usize::from(FACES)) as u8)
        });
        team.members.push(tag);
        team.profiles.insert(
            tag,
            Profile {
                face,
                duty: spec.duty.clone(),
                spawned: spec.spawned,
            },
        );
        Ok(())
    }

    /// 멤버를 팀에서 빼고 그 팀 id를 돌려준다. 팀이 없으면 `None`.
    pub fn remove_member(&mut self, tag: Uuid) -> Option<TeamId> {
        let team = self.teams.iter_mut().find(|t| t.members.contains(&tag))?;
        team.members.retain(|m| *m != tag);
        team.profiles.remove(&tag);
        if team.leader == Some(tag) {
            team.leader = None;
        }
        Some(team.id.clone())
    }

    /// 팀 리더 자리에 앉힌다. 팀원이어야 하고 자리가 비어 있어야 한다.
    pub fn set_leader(&mut self, id: &str, tag: Uuid) -> Result<(), TeamError> {
        let idx = self.index(id)?;
        let team = &mut self.teams[idx];
        if !team.members.contains(&tag) {
            return Err(TeamError::NotInTeam);
        }
        if team.leader.is_some() {
            return Err(TeamError::LeaderTaken);
        }
        team.leader = Some(tag);
        Ok(())
    }

    /// 팀원 얼굴을 바꾼다.
    pub fn set_face(&mut self, id: &str, tag: Uuid, face: u8) -> Result<Team, TeamError> {
        if face >= FACES {
            return Err(TeamError::InvalidFace);
        }
        let idx = self.index(id)?;
        let team = &mut self.teams[idx];
        team.profiles
            .get_mut(&tag)
            .ok_or(TeamError::NotInTeam)?
            .face = face;
        Ok(team.clone())
    }

    pub fn team_of(&self, tag: Uuid) -> Option<&Team> {
        self.teams.iter().find(|t| t.members.contains(&tag))
    }

    pub fn teams(&self, project_id: Option<&str>) -> Vec<Team> {
        self.teams
            .iter()
            .filter(|t| project_id.is_none_or(|p| t.project_id == p))
            .cloned()
            .collect()
    }

    pub fn get(&self, id: &str) -> Option<&Team> {
        self.teams.iter().find(|t| t.id == id)
    }

    pub fn get_mut(&mut self, id: &str) -> Option<&mut Team> {
        self.teams.iter_mut().find(|t| t.id == id)
    }

    fn index(&self, id: &str) -> Result<usize, TeamError> {
        self.teams
            .iter()
            .position(|t| t.id == id)
            .ok_or(TeamError::NotFound)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn book_with(names: &[&str]) -> (TeamBook, Vec<Team>) {
        let mut book = TeamBook::new();
        let teams = names
            .iter()
            .map(|n| book.create("p1", n, Timestamp::now()).unwrap())
            .collect();
        (book, teams)
    }

    #[test]
    fn create_validates_name_and_limits() {
        let mut book = TeamBook::new();
        let now = Timestamp::now();
        assert_eq!(book.create("p1", "", now), Err(TeamError::InvalidName));
        assert_eq!(
            book.create("p1", &"가".repeat(41), now),
            Err(TeamError::InvalidName)
        );
        for bad in ["a\u{7}", "a\u{2028}b", "a\u{202E}b"] {
            assert_eq!(
                book.create("p1", bad, now),
                Err(TeamError::InvalidName),
                "{bad:?}"
            );
        }
        let t = book.create("p1", "  리뷰 ", now).unwrap();
        assert_eq!(t.name, "리뷰");
        assert_eq!(t.id.len(), 8);
        assert!(t.id.chars().all(|c| c.is_ascii_hexdigit()));
        assert_eq!(
            book.create("p1", "리뷰", now),
            Err(TeamError::DuplicateName)
        );
        assert!(book.create("p2", "리뷰", now).is_ok());
        for i in 1..20 {
            book.create("p1", &format!("t{i}"), now).unwrap();
        }
        assert_eq!(book.create("p1", "extra", now), Err(TeamError::TooMany));
    }

    #[test]
    fn rename_checks_duplicates() {
        let (mut book, t) = book_with(&["a", "b"]);
        assert_eq!(book.rename(&t[0].id, "b"), Err(TeamError::DuplicateName));
        assert_eq!(book.rename(&t[0].id, "a").unwrap().name, "a");
        assert_eq!(book.rename(&t[0].id, "c").unwrap().name, "c");
        assert_eq!(book.rename("nope", "x"), Err(TeamError::NotFound));
    }

    #[test]
    fn member_is_in_one_team_only() {
        let (mut book, t) = book_with(&["a", "b"]);
        let tag = Uuid::new_v4();
        book.add_member(&t[0].id, tag, &MemberSpec::default())
            .unwrap();
        assert_eq!(book.team_of(tag).unwrap().id, t[0].id);
        assert_eq!(
            book.add_member(&t[1].id, tag, &MemberSpec::default()),
            Err(TeamError::InOtherTeam)
        );
        assert_eq!(book.remove_member(tag), Some(t[0].id.clone()));
        assert_eq!(book.remove_member(tag), None);
        book.add_member(&t[1].id, tag, &MemberSpec::default())
            .unwrap();
        assert_eq!(book.get(&t[1].id).unwrap().members, vec![tag]);
    }

    #[test]
    fn faces_are_unique_until_all_are_used() {
        let (mut book, t) = book_with(&["a"]);
        let none = MemberSpec::default();
        let first = Uuid::new_v4();
        let picked = MemberSpec {
            face: Some(1),
            duty: Some("서버".into()),
            ..none.clone()
        };
        book.add_member(&t[0].id, first, &picked).unwrap();
        for _ in 1..FACES {
            book.add_member(&t[0].id, Uuid::new_v4(), &none).unwrap();
        }
        let team = book.get(&t[0].id).unwrap();
        let mut faces: Vec<u8> = team.profiles.values().map(|p| p.face).collect();
        faces.sort();
        assert_eq!(faces, (0..FACES).collect::<Vec<_>>());
        assert_eq!(team.profiles[&first].duty.as_deref(), Some("서버"));
        book.add_member(&t[0].id, Uuid::new_v4(), &none).unwrap();
        assert_eq!(
            book.set_face(&t[0].id, first, 3).unwrap().profiles[&first].face,
            3
        );
        assert_eq!(
            book.set_face(&t[0].id, first, FACES),
            Err(TeamError::InvalidFace)
        );
        assert_eq!(
            book.set_face(&t[0].id, Uuid::new_v4(), 0),
            Err(TeamError::NotInTeam)
        );
        book.remove_member(first);
        assert!(!book.get(&t[0].id).unwrap().profiles.contains_key(&first));
    }

    #[test]
    fn member_spec_is_trimmed_and_checked() {
        let spec = |name: &str, duty: &str, face| MemberSpec {
            name: Some(name.into()),
            duty: Some(duty.into()),
            face,
            leader: false,
            spawned: false,
        };
        let ok = spec(" 프론트 ", "화면만\n 고친다", Some(2))
            .checked()
            .unwrap();
        assert_eq!(ok.name.as_deref(), Some("프론트"));
        assert_eq!(ok.duty.as_deref(), Some("화면만 고친다"));
        assert_eq!(spec(" ", " ", None).checked(), Ok(MemberSpec::default()));
        assert_eq!(
            spec("a b", "", None).checked().unwrap().name.as_deref(),
            Some("a b")
        );
        // 다른 팀원 터미널에서 줄을 바꾸거나 글 방향을 뒤집어 가짜 `[팀 · …]` 줄을 만들 수 있는 글자.
        for bad in [
            "all",
            "a,b",
            "a\u{7}",
            "a\u{85}[팀 · x] y",
            "a\u{2028}[팀 · x] y",
            "a\u{2029}b",
            "a\u{202E}b",
            "a\u{2067}b",
            "a\u{200F}b",
            "a\u{3000}b",
            "a\u{A0}b",
        ] {
            assert_eq!(
                spec(bad, "", None).checked(),
                Err(TeamError::InvalidName),
                "{bad:?}"
            );
        }
        assert_eq!(
            spec("a", &"가".repeat(501), None).checked(),
            Err(TeamError::InvalidDuty)
        );
        assert_eq!(
            spec("a", "화면\u{202E}만", None).checked(),
            Err(TeamError::InvalidDuty)
        );
        assert_eq!(
            spec("a", "", Some(FACES)).checked(),
            Err(TeamError::InvalidFace)
        );
    }

    #[test]
    fn delete_and_remove_project_free_members() {
        let (mut book, t) = book_with(&["a", "b"]);
        let (x, y) = (Uuid::new_v4(), Uuid::new_v4());
        book.add_member(&t[0].id, x, &MemberSpec::default())
            .unwrap();
        book.add_member(&t[1].id, y, &MemberSpec::default())
            .unwrap();
        book.delete(&t[0].id).unwrap();
        assert!(book.team_of(x).is_none());
        assert_eq!(book.delete(&t[0].id), Err(TeamError::NotFound));
        assert_eq!(book.remove_project("p1"), vec![t[1].id.clone()]);
        assert!(book.team_of(y).is_none());
        assert!(book.teams(None).is_empty());
    }

    #[test]
    fn get_mut_and_list_filter() {
        let (mut book, t) = book_with(&["a"]);
        book.create("p2", "z", Timestamp::now()).unwrap();
        book.get_mut(&t[0].id).unwrap().paused = true;
        assert!(book.get(&t[0].id).unwrap().paused);
        assert_eq!(book.teams(Some("p1")).len(), 1);
        assert_eq!(book.teams(None).len(), 2);
    }

    #[test]
    fn validate_text_bounds() {
        assert!(validate_text("").is_err());
        assert!(validate_text(&"a".repeat(8193)).is_err());
        assert!(validate_text("\u{1b}").is_err());
        assert!(validate_text("한글\n\t$x").is_ok());
        assert!(validate_text(&"a".repeat(8192)).is_ok());
    }
}
