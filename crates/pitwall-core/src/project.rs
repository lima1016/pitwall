//! 프로젝트 등록과 설정 파일(`~/.pitwall/config.toml`).

use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::paths;

/// 프로젝트 식별자. 정규화한 경로에서 만든 고정 해시라 설정 파일에 따로 저장하지 않는다.
pub type ProjectId = String;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Project {
    pub id: ProjectId,
    pub name: String,
    pub path: PathBuf,
}

impl Project {
    pub fn new(name: String, path: PathBuf) -> Self {
        Project {
            id: project_id(&path),
            name,
            path,
        }
    }
}

/// FNV-1a 64비트. 빌드마다 바뀌지 않는 해시가 필요해서 직접 구현한다.
pub fn project_id(path: &Path) -> ProjectId {
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for b in paths::compare_key(path).bytes() {
        hash ^= u64::from(b);
        hash = hash.wrapping_mul(0x0100_0000_01b3);
    }
    format!("{hash:016x}")
}

pub const DEFAULT_PORT: u16 = 7311;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Config {
    pub port: u16,
    pub projects: Vec<ProjectEntry>,
    pub notifications: Notifications,
}

impl Default for Config {
    fn default() -> Self {
        Config {
            port: DEFAULT_PORT,
            projects: Vec::new(),
            notifications: Notifications::default(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProjectEntry {
    pub name: String,
    pub path: PathBuf,
    /// 새 worktree 준비 명령 (DESIGN.md 4.5). 없으면 파일에 쓰지 않는다.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub setup: Option<String>,
    /// 세션 그룹. 비었으면 파일에 쓰지 않는다.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub groups: Vec<SessionGroup>,
}

/// 프로젝트 안에서 사용자가 이름을 붙인 세션 묶음. 세션 쪽에는 `id`만 남는다.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SessionGroup {
    pub id: String,
    pub name: String,
}

/// 그룹 이름 글자 수 상한.
pub const GROUP_NAME_MAX_CHARS: usize = 40;
/// 프로젝트당 그룹 수 상한.
pub const MAX_GROUPS: usize = 20;

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum GroupError {
    #[error("project not found")]
    ProjectNotFound,
    #[error("group not found")]
    GroupNotFound,
    #[error("group name is empty")]
    Empty,
    #[error("group name is longer than 40 characters")]
    TooLong,
    #[error("group name contains control characters")]
    Invalid,
    #[error("a group with this name already exists")]
    Duplicate,
    #[error("a project can have at most 20 groups")]
    TooMany,
}

/// 준비 명령 글자 수 상한.
pub const SETUP_MAX_CHARS: usize = 1000;

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum SetupError {
    #[error("setup command must be one line without control characters")]
    Invalid,
    #[error("setup command is longer than 1000 characters")]
    TooLong,
}

/// 앞뒤 공백을 자르고 검사한 준비 명령. 비면 None(지움).
pub fn setup_command(text: &str) -> Result<Option<String>, SetupError> {
    let text = text.trim();
    if text.is_empty() {
        return Ok(None);
    }
    if text.chars().any(char::is_control) {
        return Err(SetupError::Invalid);
    }
    if text.chars().count() > SETUP_MAX_CHARS {
        return Err(SetupError::TooLong);
    }
    Ok(Some(text.to_owned()))
}

/// 앞뒤 공백을 자르고 검사한 그룹 이름.
fn group_name(name: &str) -> Result<&str, GroupError> {
    let name = name.trim();
    if name.is_empty() {
        return Err(GroupError::Empty);
    }
    if name.chars().any(char::is_control) {
        return Err(GroupError::Invalid);
    }
    if name.chars().count() > GROUP_NAME_MAX_CHARS {
        return Err(GroupError::TooLong);
    }
    Ok(name)
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Notifications {
    pub needs_permission: bool,
    pub needs_input: bool,
    pub done: bool,
}

impl Default for Notifications {
    fn default() -> Self {
        Notifications {
            needs_permission: true,
            needs_input: true,
            done: true,
        }
    }
}

#[derive(Debug, thiserror::Error)]
pub enum ConfigError {
    #[error("failed to read or write {path}: {source}")]
    Io {
        path: PathBuf,
        source: std::io::Error,
    },
    #[error("invalid config file {path}: {source}")]
    Parse {
        path: PathBuf,
        source: toml::de::Error,
    },
    #[error("failed to serialize config: {0}")]
    Serialize(#[from] toml::ser::Error),
}

impl Config {
    pub fn default_path() -> PathBuf {
        paths::pitwall_home().join("config.toml")
    }

    /// 파일이 없으면 기본값. 깨진 파일은 오류 (서버 시작은 [`Config::load_or_recover`]).
    pub fn load(path: &Path) -> Result<Config, ConfigError> {
        match std::fs::read_to_string(path) {
            Ok(text) => toml::from_str(&text).map_err(|source| ConfigError::Parse {
                path: path.to_owned(),
                source,
            }),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(Config::default()),
            Err(source) => Err(ConfigError::Io {
                path: path.to_owned(),
                source,
            }),
        }
    }

    /// [`Config::load`]와 같되 깨진 파일은 옆으로 옮기고(`config.toml.bak`) 기본값으로 시작한다.
    /// 옮긴 경로를 함께 돌려준다. 옮기지 못하면 덮어쓰지 않으려고 원래 오류를 돌려준다.
    pub fn load_or_recover(path: &Path) -> Result<(Config, Option<PathBuf>), ConfigError> {
        match Config::load(path) {
            Ok(config) => Ok((config, None)),
            Err(err @ ConfigError::Parse { .. }) => match back_up_broken(path) {
                Some(backup) => Ok((Config::default(), Some(backup))),
                None => Err(err),
            },
            Err(err) => Err(err),
        }
    }

    /// 원자적으로 쓴다(임시 파일 + 이름 바꾸기). 중간에 끊겨도 반쯤 쓴 설정이 남지 않는다.
    pub fn save(&self, path: &Path) -> Result<(), ConfigError> {
        crate::atomic_file::write_atomic(path, toml::to_string_pretty(self)?.as_bytes()).map_err(
            |source| ConfigError::Io {
                path: path.to_owned(),
                source,
            },
        )
    }

    pub fn projects(&self) -> Vec<Project> {
        self.projects
            .iter()
            .map(|p| Project::new(p.name.clone(), p.path.clone()))
            .collect()
    }
}

/// 깨진 설정 백업을 이만큼만 남긴다.
const KEEP_BROKEN: usize = 3;

/// 깨진 설정 파일을 `<이름>.bak`(있으면 가장 큰 번호 다음 `.bak.N`)으로 옮긴다. 옮긴 경로.
/// 옮긴 뒤 번호가 큰 `KEEP_BROKEN`개만 남긴다.
fn back_up_broken(path: &Path) -> Option<PathBuf> {
    let dir = path.parent()?;
    let prefix = format!("{}.bak", path.file_name()?.to_string_lossy());
    let numbered = |name: &str| -> Option<u32> {
        let rest = name.strip_prefix(&prefix)?;
        if rest.is_empty() {
            return Some(0);
        }
        rest.strip_prefix('.')?.parse().ok()
    };
    let mut existing: Vec<(u32, PathBuf)> = std::fs::read_dir(dir)
        .map(|it| {
            it.flatten()
                .filter_map(|e| Some((numbered(&e.file_name().to_string_lossy())?, e.path())))
                .collect()
        })
        .unwrap_or_default();
    let n = existing.iter().map(|(n, _)| n + 1).max().unwrap_or(0);
    let backup = dir.join(if n == 0 {
        prefix.clone()
    } else {
        format!("{prefix}.{n}")
    });
    std::fs::rename(path, &backup).ok()?;
    existing.sort_by_key(|e| std::cmp::Reverse(e.0));
    for (_, old) in existing.into_iter().skip(KEEP_BROKEN - 1) {
        let _ = std::fs::remove_file(old);
    }
    Some(backup)
}

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum AddProjectError {
    #[error("folder does not exist: {0}")]
    NotFound(PathBuf),
    #[error("project already registered: {0}")]
    Duplicate(PathBuf),
}

impl Config {
    /// 프로젝트를 등록한다. 경로는 정규화해서 저장한다.
    pub fn add_project(&mut self, path: &Path) -> Result<Project, AddProjectError> {
        if !path.is_dir() {
            return Err(AddProjectError::NotFound(path.to_owned()));
        }
        let path = paths::normalize(path);
        let key = paths::compare_key(&path);
        if self
            .projects
            .iter()
            .any(|p| paths::compare_key(&p.path) == key)
        {
            return Err(AddProjectError::Duplicate(path));
        }
        let entry = ProjectEntry {
            name: paths::display_name(&path),
            path,
            setup: None,
            groups: Vec::new(),
        };
        self.projects.push(entry.clone());
        Ok(Project::new(entry.name, entry.path))
    }

    /// 등록 해제. 파일은 건드리지 않는다. 있었으면 true.
    pub fn remove_project(&mut self, id: &str) -> bool {
        let before = self.projects.len();
        self.projects.retain(|p| project_id(&p.path) != id);
        self.projects.len() != before
    }
}

impl Config {
    fn entry_mut(&mut self, project_id: &str) -> Result<&mut ProjectEntry, GroupError> {
        self.projects
            .iter_mut()
            .find(|p| project_id_of(p) == project_id)
            .ok_or(GroupError::ProjectNotFound)
    }

    /// 그 프로젝트의 준비 명령. 없는 프로젝트면 None.
    pub fn setup(&self, project_id: &str) -> Option<&str> {
        self.projects
            .iter()
            .find(|p| project_id_of(p) == project_id)
            .and_then(|p| p.setup.as_deref())
    }

    /// 준비 명령을 바꾼다. `command`는 [`setup_command`]로 검사한 값.
    pub fn set_setup(
        &mut self,
        project_id: &str,
        command: Option<String>,
    ) -> Result<(), GroupError> {
        self.entry_mut(project_id)?.setup = command;
        Ok(())
    }

    /// 그 프로젝트의 그룹(만든 순서). 없는 프로젝트면 빈 목록.
    pub fn groups(&self, project_id: &str) -> &[SessionGroup] {
        self.projects
            .iter()
            .find(|p| project_id_of(p) == project_id)
            .map_or(&[], |p| p.groups.as_slice())
    }

    pub fn has_group(&self, project_id: &str, group_id: &str) -> bool {
        self.groups(project_id).iter().any(|g| g.id == group_id)
    }

    /// 그룹을 만든다. id는 16진수 8자(프로젝트 안에서 겹치지 않게).
    pub fn create_group(
        &mut self,
        project_id: &str,
        name: &str,
    ) -> Result<SessionGroup, GroupError> {
        let name = group_name(name)?;
        let entry = self.entry_mut(project_id)?;
        if entry.groups.iter().any(|g| g.name == name) {
            return Err(GroupError::Duplicate);
        }
        if entry.groups.len() >= MAX_GROUPS {
            return Err(GroupError::TooMany);
        }
        let id = loop {
            let id = uuid::Uuid::new_v4().simple().to_string()[..8].to_owned();
            if !entry.groups.iter().any(|g| g.id == id) {
                break id;
            }
        };
        let group = SessionGroup {
            id,
            name: name.to_owned(),
        };
        entry.groups.push(group.clone());
        Ok(group)
    }

    pub fn rename_group(
        &mut self,
        project_id: &str,
        group_id: &str,
        name: &str,
    ) -> Result<SessionGroup, GroupError> {
        let name = group_name(name)?;
        let entry = self.entry_mut(project_id)?;
        if entry
            .groups
            .iter()
            .any(|g| g.name == name && g.id != group_id)
        {
            return Err(GroupError::Duplicate);
        }
        let group = entry
            .groups
            .iter_mut()
            .find(|g| g.id == group_id)
            .ok_or(GroupError::GroupNotFound)?;
        group.name = name.to_owned();
        Ok(group.clone())
    }

    /// 그룹을 목록의 [position] 자리(옮긴 뒤 기준, 0부터)로 옮긴다. 끝을 넘으면 맨 끝.
    pub fn move_group(
        &mut self,
        project_id: &str,
        group_id: &str,
        position: usize,
    ) -> Result<SessionGroup, GroupError> {
        let entry = self.entry_mut(project_id)?;
        let from = entry
            .groups
            .iter()
            .position(|g| g.id == group_id)
            .ok_or(GroupError::GroupNotFound)?;
        let group = entry.groups.remove(from);
        let to = position.min(entry.groups.len());
        entry.groups.insert(to, group.clone());
        Ok(group)
    }

    pub fn delete_group(&mut self, project_id: &str, group_id: &str) -> Result<(), GroupError> {
        let entry = self.entry_mut(project_id)?;
        let before = entry.groups.len();
        entry.groups.retain(|g| g.id != group_id);
        if entry.groups.len() == before {
            return Err(GroupError::GroupNotFound);
        }
        Ok(())
    }
}

fn project_id_of(entry: &ProjectEntry) -> ProjectId {
    project_id(&entry.path)
}

/// 프로젝트와 그 worktree 경로들. cwd 매칭에 쓴다.
#[derive(Debug, Clone)]
pub struct ProjectRoots {
    pub project: Project,
    pub roots: Vec<PathBuf>,
}

/// `cwd`가 속한 프로젝트를 찾는다. 여러 개가 맞으면 가장 깊은(구체적인) 경로가 이긴다.
pub fn match_project<'a>(cwd: &Path, candidates: &'a [ProjectRoots]) -> Option<&'a Project> {
    let cwd_key = paths::compare_key(cwd);
    candidates
        .iter()
        .flat_map(|c| c.roots.iter().map(move |r| (c, paths::compare_key(r))))
        .filter(|(_, root)| {
            cwd_key == *root
                || cwd_key
                    .strip_prefix(root.as_str())
                    .is_some_and(|rest| rest.starts_with('/') || root.ends_with('/'))
        })
        .max_by_key(|(_, root)| root.len())
        .map(|(c, _)| &c.project)
}

#[cfg(test)]
mod tests {
    /// 준비 명령: 한 줄·제어 문자 없음·1000자 이하. 비면 지운다. 없으면 config.toml에 키도 없다.
    #[test]
    fn setup_command_is_checked_and_stored_only_when_set() {
        assert_eq!(
            super::setup_command("  npm ci  "),
            Ok(Some("npm ci".into()))
        );
        assert_eq!(super::setup_command("   "), Ok(None));
        assert_eq!(
            super::setup_command("a\nb"),
            Err(super::SetupError::Invalid)
        );
        assert_eq!(
            super::setup_command(&"x".repeat(1001)),
            Err(super::SetupError::TooLong)
        );
        assert!(super::setup_command(&"가".repeat(1000)).is_ok());

        let dir = tempfile::tempdir().unwrap();
        let mut c = super::Config::default();
        let p = c.add_project(dir.path()).unwrap();
        assert!(!toml::to_string(&c).unwrap().contains("setup"));
        c.set_setup(&p.id, Some(r"copy ..\app\.env .env".into()))
            .unwrap();
        let text = toml::to_string(&c).unwrap();
        let back: super::Config = toml::from_str(&text).unwrap();
        assert_eq!(back.setup(&p.id), Some(r"copy ..\app\.env .env"));
        c.set_setup(&p.id, None).unwrap();
        assert_eq!(c.setup(&p.id), None);
        assert!(c.set_setup("nope", None).is_err());
    }

    use super::*;

    #[test]
    fn config_round_trip_and_defaults() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("config.toml");
        let cfg = Config::load(&path).unwrap();
        assert_eq!(cfg, Config::default());
        assert_eq!(cfg.port, 7311);

        let mut cfg = cfg;
        cfg.add_project(dir.path()).unwrap();
        cfg.save(&path).unwrap();
        assert_eq!(Config::load(&path).unwrap(), cfg);
    }

    #[test]
    fn config_example_from_design_parses() {
        let cfg: Config = toml::from_str(
            r#"
port = 7311

[[projects]]
name = "cdp-backend"
path = "C:/work/cdp-backend"

[notifications]
needs_permission = true
needs_input = true
done = false
"#,
        )
        .unwrap();
        assert_eq!(cfg.projects[0].name, "cdp-backend");
    }

    #[test]
    fn broken_config_is_an_error() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("config.toml");
        std::fs::write(&path, "port = [").unwrap();
        assert!(matches!(
            Config::load(&path),
            Err(ConfigError::Parse { .. })
        ));
    }

    /// 깨진 설정은 `.bak`으로 옮기고 기본값으로 시작한다. 다음 저장은 새 파일에 한다.
    #[test]
    fn broken_config_is_backed_up_and_defaults_are_used() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("config.toml");
        std::fs::write(&path, "port = [").unwrap();
        let (cfg, backup) = Config::load_or_recover(&path).unwrap();
        assert_eq!(cfg, Config::default());
        let backup = backup.unwrap();
        assert_eq!(backup, dir.path().join("config.toml.bak"));
        assert_eq!(std::fs::read_to_string(&backup).unwrap(), "port = [");
        assert!(!path.exists());

        // 한 번 더 깨지면 앞 백업을 덮지 않는다.
        std::fs::write(&path, "port = {").unwrap();
        let (_, again) = Config::load_or_recover(&path).unwrap();
        assert_eq!(again.unwrap(), dir.path().join("config.toml.bak.1"));
        assert_eq!(std::fs::read_to_string(&backup).unwrap(), "port = [");

        // 멀쩡한 파일·없는 파일은 백업하지 않는다.
        cfg.save(&path).unwrap();
        assert_eq!(Config::load_or_recover(&path).unwrap(), (cfg, None));
    }

    /// 깨진 설정 백업은 번호가 큰(최근) 3개만 남긴다. 새 백업은 가장 큰 번호 다음이다.
    #[test]
    fn broken_config_backups_keep_newest_three() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("config.toml");
        for i in 0..5 {
            std::fs::write(&path, format!("broken = [{i}")).unwrap();
            Config::load_or_recover(&path).unwrap();
        }
        let mut names: Vec<String> = std::fs::read_dir(dir.path())
            .unwrap()
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect();
        names.sort();
        assert_eq!(
            names,
            [
                "config.toml.bak.2",
                "config.toml.bak.3",
                "config.toml.bak.4"
            ]
        );
        let last = dir.path().join("config.toml.bak.4");
        assert_eq!(std::fs::read_to_string(last).unwrap(), "broken = [4");
        std::fs::write(&path, "broken = [5").unwrap();
        let (_, b) = Config::load_or_recover(&path).unwrap();
        assert_eq!(b.unwrap(), dir.path().join("config.toml.bak.5"));
    }

    /// 저장은 임시 파일을 거쳐 바꿔 끼운다: 폴더에 설정 파일만 남는다.
    #[test]
    fn save_replaces_file_atomically() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("nested").join("config.toml");
        let mut cfg = Config::default();
        cfg.save(&path).unwrap();
        cfg.port = 7400;
        cfg.save(&path).unwrap();
        assert_eq!(Config::load(&path).unwrap().port, 7400);
        let names: Vec<_> = std::fs::read_dir(path.parent().unwrap())
            .unwrap()
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect();
        assert_eq!(names, vec!["config.toml"]);
    }

    #[test]
    fn add_project_rejects_missing_and_duplicate() {
        let dir = tempfile::tempdir().unwrap();
        let mut cfg = Config::default();
        assert!(matches!(
            cfg.add_project(&dir.path().join("nope")),
            Err(AddProjectError::NotFound(_))
        ));
        let p = cfg.add_project(dir.path()).unwrap();
        assert!(matches!(
            cfg.add_project(dir.path()),
            Err(AddProjectError::Duplicate(_))
        ));
        assert!(cfg.remove_project(&p.id));
        assert!(!cfg.remove_project(&p.id));
    }

    /// 세션 그룹: 만들기·이름 바꾸기·지우기, 검사, 비었으면 파일에 `groups` 키가 없다.
    #[test]
    fn groups_create_rename_delete_and_validate() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("config.toml");
        let mut cfg = Config::default();
        let p = cfg.add_project(dir.path()).unwrap();
        cfg.save(&path).unwrap();
        assert!(!std::fs::read_to_string(&path).unwrap().contains("groups"));

        let a = cfg.create_group(&p.id, "  대응 ").unwrap();
        assert_eq!(a.name, "대응");
        assert_eq!(a.id.len(), 8);
        assert!(a.id.chars().all(|c| c.is_ascii_hexdigit()));
        let b = cfg.create_group(&p.id, "개발").unwrap();
        assert_ne!(a.id, b.id);
        assert_eq!(cfg.groups(&p.id), [a.clone(), b.clone()]);
        assert!(cfg.has_group(&p.id, &a.id));

        assert_eq!(cfg.create_group(&p.id, "대응"), Err(GroupError::Duplicate));
        assert_eq!(cfg.create_group(&p.id, "  "), Err(GroupError::Empty));
        assert_eq!(cfg.create_group(&p.id, "a\tb"), Err(GroupError::Invalid));
        let max = "가".repeat(GROUP_NAME_MAX_CHARS);
        assert_eq!(
            cfg.create_group(&p.id, &format!("{max}가")),
            Err(GroupError::TooLong)
        );
        assert_eq!(
            cfg.create_group("nope", "x"),
            Err(GroupError::ProjectNotFound)
        );

        // 이름 바꾸기: 자기 이름 그대로는 된다, 다른 그룹 이름은 안 된다.
        assert_eq!(cfg.rename_group(&p.id, &a.id, "대응").unwrap().name, "대응");
        assert_eq!(
            cfg.rename_group(&p.id, &a.id, "개발"),
            Err(GroupError::Duplicate)
        );
        assert_eq!(cfg.rename_group(&p.id, &a.id, "CS").unwrap().name, "CS");
        assert_eq!(
            cfg.rename_group(&p.id, "nope", "x"),
            Err(GroupError::GroupNotFound)
        );

        // 순서 옮기기 (v2): 자리는 옮긴 뒤 목록에서의 위치, 끝을 넘으면 맨 끝.
        let c = cfg.create_group(&p.id, "리뷰").unwrap();
        let order = |cfg: &Config| -> Vec<String> {
            cfg.groups(&p.id).iter().map(|g| g.id.clone()).collect()
        };
        cfg.move_group(&p.id, &c.id, 0).unwrap();
        assert_eq!(order(&cfg), [c.id.clone(), a.id.clone(), b.id.clone()]);
        cfg.move_group(&p.id, &c.id, 99).unwrap();
        assert_eq!(order(&cfg), [a.id.clone(), b.id.clone(), c.id.clone()]);
        cfg.move_group(&p.id, &a.id, 1).unwrap();
        assert_eq!(order(&cfg), [b.id.clone(), a.id.clone(), c.id.clone()]);
        assert_eq!(
            cfg.move_group(&p.id, "nope", 0),
            Err(GroupError::GroupNotFound)
        );
        cfg.delete_group(&p.id, &c.id).unwrap();

        cfg.save(&path).unwrap();
        assert_eq!(Config::load(&path).unwrap(), cfg);

        cfg.delete_group(&p.id, &a.id).unwrap();
        assert_eq!(
            cfg.delete_group(&p.id, &a.id),
            Err(GroupError::GroupNotFound)
        );
        cfg.delete_group(&p.id, &b.id).unwrap();
        cfg.save(&path).unwrap();
        assert!(
            !std::fs::read_to_string(&path).unwrap().contains("groups"),
            "다 지우면 키도 남지 않는다"
        );

        // 상한.
        for i in 0..MAX_GROUPS {
            cfg.create_group(&p.id, &format!("g{i}")).unwrap();
        }
        assert_eq!(cfg.create_group(&p.id, "more"), Err(GroupError::TooMany));
    }

    #[test]
    fn project_id_is_stable_for_same_location() {
        let dir = tempfile::tempdir().unwrap();
        let a = project_id(dir.path());
        let b = project_id(&dir.path().join("."));
        assert_eq!(a, b);
        assert_eq!(a.len(), 16);
    }

    #[test]
    fn match_prefers_deepest_root() {
        let dir = tempfile::tempdir().unwrap();
        let main = dir.path().join("app");
        let wt = dir.path().join("app-feature");
        let nested = main.join("libs").join("inner");
        for d in [&main, &wt, &nested] {
            std::fs::create_dir_all(d).unwrap();
        }
        let app = Project::new("app".into(), main.clone());
        let inner = Project::new("inner".into(), nested.clone());
        let candidates = vec![
            ProjectRoots {
                project: app.clone(),
                roots: vec![main.clone(), wt.clone()],
            },
            ProjectRoots {
                project: inner.clone(),
                roots: vec![nested.clone()],
            },
        ];
        assert_eq!(match_project(&main.join("src"), &candidates), Some(&app));
        assert_eq!(match_project(&wt, &candidates), Some(&app));
        assert_eq!(match_project(&nested, &candidates), Some(&inner));
        assert_eq!(match_project(dir.path(), &candidates), None);
    }
}
