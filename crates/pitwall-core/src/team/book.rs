//! 팀 목록과 멤버 배정. 세션 owned 태그(`Uuid`)만 다루고, 소유·종료 검사는 호출자가 한다.

use chrono::{DateTime, Utc};
use serde::Serialize;
use uuid::Uuid;

use crate::project::{ProjectId, group_name, short_id};

pub type TeamId = String;

/// 프로젝트당 팀 수 상한.
pub const MAX_TEAMS_PER_PROJECT: usize = 20;
/// 팀 메시지 본문 바이트 상한.
pub const TEXT_MAX_BYTES: usize = 8192;

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Team {
    pub id: TeamId,
    pub project_id: ProjectId,
    pub name: String,
    /// 멤버 세션의 owned 태그. 앱은 `Session.team`으로 소속을 안다.
    pub members: Vec<Uuid>,
    pub paused: bool,
    pub created_at: DateTime<Utc>,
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
    #[error("session is not owned by pitwall")]
    NotOwned,
    #[error("only Claude Code sessions can join a team")]
    NotClaude,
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
}

fn team_name(name: &str) -> Result<&str, TeamError> {
    group_name(name).map_err(|_| TeamError::InvalidName)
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
        now: DateTime<Utc>,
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
            name: name.to_owned(),
            members: Vec::new(),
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

    pub fn add_member(&mut self, id: &str, tag: Uuid) -> Result<(), TeamError> {
        let idx = self.index(id)?;
        if let Some(other) = self.team_of(tag) {
            if other.id != id {
                return Err(TeamError::InOtherTeam);
            }
            return Ok(());
        }
        self.teams[idx].members.push(tag);
        Ok(())
    }

    /// 멤버를 팀에서 빼고 그 팀 id를 돌려준다. 팀이 없으면 `None`.
    pub fn remove_member(&mut self, tag: Uuid) -> Option<TeamId> {
        let team = self.teams.iter_mut().find(|t| t.members.contains(&tag))?;
        team.members.retain(|m| *m != tag);
        Some(team.id.clone())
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
            .map(|n| book.create("p1", n, Utc::now()).unwrap())
            .collect();
        (book, teams)
    }

    #[test]
    fn create_validates_name_and_limits() {
        let mut book = TeamBook::new();
        let now = Utc::now();
        assert_eq!(book.create("p1", "", now), Err(TeamError::InvalidName));
        assert_eq!(
            book.create("p1", &"가".repeat(41), now),
            Err(TeamError::InvalidName)
        );
        assert_eq!(
            book.create("p1", "a\u{7}", now),
            Err(TeamError::InvalidName)
        );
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
        book.add_member(&t[0].id, tag).unwrap();
        assert_eq!(book.team_of(tag).unwrap().id, t[0].id);
        assert_eq!(book.add_member(&t[1].id, tag), Err(TeamError::InOtherTeam));
        assert_eq!(book.remove_member(tag), Some(t[0].id.clone()));
        assert_eq!(book.remove_member(tag), None);
        book.add_member(&t[1].id, tag).unwrap();
        assert_eq!(book.get(&t[1].id).unwrap().members, vec![tag]);
    }

    #[test]
    fn delete_and_remove_project_free_members() {
        let (mut book, t) = book_with(&["a", "b"]);
        let (x, y) = (Uuid::new_v4(), Uuid::new_v4());
        book.add_member(&t[0].id, x).unwrap();
        book.add_member(&t[1].id, y).unwrap();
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
        book.create("p2", "z", Utc::now()).unwrap();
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
