//! 보드: 세션 레지스트리 + 등록 프로젝트 + 이벤트 버스.
//! 상태 전환 자체는 `state` 모듈이 하고, 여기서는 세션을 찾고 만들고 알리기만 한다.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};

use chrono::{DateTime, Utc};
use serde::Serialize;
use uuid::Uuid;

use super::{Origin, Session, SessionEvent, SessionId, state};
use crate::events::{BoardEvent, EventBus};
use crate::git;
use crate::hooks::{HookKind, HookPayload};
use crate::project::{
    AddProjectError, Config, ConfigError, Project, ProjectId, ProjectRoots, match_project,
};

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ProjectSummary {
    #[serde(flatten)]
    pub project: Project,
    pub session_count: usize,
    pub waiting_count: usize,
}

#[derive(Debug, thiserror::Error)]
pub enum BoardError {
    #[error(transparent)]
    Add(#[from] AddProjectError),
    #[error(transparent)]
    Config(#[from] ConfigError),
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum StopError {
    #[error("session not found")]
    NotFound,
    #[error("only sessions started by pitwall can be stopped")]
    NotOwned,
}

struct Inner {
    config: Config,
    roots: Vec<ProjectRoots>,
    sessions: HashMap<SessionId, Session>,
    /// 아직 UI로 보내지 않은 변경. `flush`가 모아서 보낸다 (PreToolUse 디바운스).
    dirty: HashSet<SessionId>,
}

pub struct Board {
    config_path: PathBuf,
    inner: Mutex<Inner>,
    bus: EventBus,
}

fn roots_for(projects: Vec<Project>) -> Vec<ProjectRoots> {
    projects
        .into_iter()
        .map(|project| {
            let mut roots = git::worktree_paths(&project.path);
            roots.push(project.path.clone());
            ProjectRoots { project, roots }
        })
        .collect()
}

impl Board {
    pub fn load(config_path: PathBuf) -> Result<Board, ConfigError> {
        let config = Config::load(&config_path)?;
        let roots = roots_for(config.projects());
        Ok(Board {
            config_path,
            inner: Mutex::new(Inner {
                config,
                roots,
                sessions: HashMap::new(),
                dirty: HashSet::new(),
            }),
            bus: EventBus::default(),
        })
    }

    fn lock(&self) -> MutexGuard<'_, Inner> {
        // 다른 스레드가 패닉해도 데이터는 단순한 맵이라 계속 쓴다.
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub fn port(&self) -> u16 {
        self.lock().config.port
    }

    pub fn subscribe(&self) -> tokio::sync::broadcast::Receiver<BoardEvent> {
        self.bus.subscribe()
    }

    /// hook 하나를 반영한다. 반영한 세션 id를 돌려준다. session_id가 없으면 무시.
    pub fn handle_hook(
        &self,
        kind: HookKind,
        payload: &HookPayload,
        now: DateTime<Utc>,
    ) -> Option<SessionId> {
        self.handle_hook_tagged(kind, payload, None, now)
    }

    /// `tag`가 있으면 owned 세션과 묶는다 (DESIGN.md 4.5).
    /// - 그 tag의 세션이 아직 안 묶였거나(id가 tag) 끝난 상태면 id를 `session_id`로 바꾼다.
    /// - 살아 있는 세션에 이미 묶였거나 모르는 tag면 observed로 처리한다.
    pub fn handle_hook_tagged(
        &self,
        kind: HookKind,
        payload: &HookPayload,
        tag: Option<Uuid>,
        now: DateTime<Utc>,
    ) -> Option<SessionId> {
        if payload.session_id.is_empty() {
            return None;
        }
        let id = payload.session_id.clone();
        let mut inner = self.lock();

        let rebound = match tag {
            Some(tag) if !inner.sessions.contains_key(&id) => Self::rebind(&mut inner, tag, &id),
            _ => None,
        };

        if !inner.sessions.contains_key(&id) {
            // 서버가 세션 도중에 켜진 경우에도 어떤 hook이든 세션을 만든다.
            let workspace = payload.cwd.clone().unwrap_or_else(|| PathBuf::from("."));
            let mut session = Session::new(id.clone(), workspace.clone(), now);
            session.branch = git::current_branch(&workspace);
            session.project_id = Self::match_or_refresh(&mut inner, &workspace);
            if kind != HookKind::SessionStart {
                // SessionStart를 못 본 세션은 일단 작업 중으로 본다. 아래 이벤트가 덮어쓴다.
                session.status = state::Status::Working;
            }
            inner.sessions.insert(id.clone(), session);
        }

        let session = inner.sessions.get_mut(&id)?;
        if let Some(event) = payload.to_event(kind) {
            state::apply(session, &event, now);
        } else {
            session.updated_at = now;
            session.stale = false;
        }
        match rebound {
            // id가 바뀌었으면 기다리지 않고 바로 알린다. 그래야 카드가 잠깐 사라지지 않는다.
            Some(old) => {
                let snapshot = session.clone();
                inner.dirty.remove(&id);
                drop(inner);
                self.bus
                    .publish(BoardEvent::SessionRemoved { session_id: old });
                self.bus.publish(BoardEvent::SessionUpserted {
                    session: Box::new(snapshot),
                });
            }
            None => {
                inner.dirty.insert(id.clone());
            }
        }
        Some(id)
    }

    /// tag의 owned 세션을 `new_id`로 옮긴다. 옮겼으면 옛 id.
    fn rebind(inner: &mut Inner, tag: Uuid, new_id: &str) -> Option<SessionId> {
        let unbound = tag.to_string();
        let old = inner
            .sessions
            .values()
            .find(|s| s.origin.tag() == Some(tag))
            .filter(|s| s.id == unbound || s.status.is_terminal())
            .map(|s| s.id.clone())?;
        let mut session = inner.sessions.remove(&old)?;
        session.id = new_id.to_owned();
        inner.dirty.remove(&old);
        inner.sessions.insert(new_id.to_owned(), session);
        Some(old)
    }

    /// pitwall이 띄운 세션을 등록한다. 첫 hook 전까지 id는 tag 문자열이다.
    pub fn register_owned(
        &self,
        tag: Uuid,
        workspace: PathBuf,
        branch: Option<String>,
        now: DateTime<Utc>,
    ) -> Session {
        let mut inner = self.lock();
        let id = tag.to_string();
        let mut session = Session::new(id.clone(), workspace.clone(), now);
        session.origin = Origin::Owned { tag };
        session.branch = branch;
        session.project_id = Self::match_or_refresh(&mut inner, &workspace);
        inner.sessions.insert(id.clone(), session.clone());
        inner.dirty.insert(id);
        session
    }

    /// 현재 id 또는 tag 문자열로 세션 키를 찾는다 (id가 바뀌는 사이의 경합 대비).
    fn find_key(inner: &Inner, id_or_tag: &str) -> Option<SessionId> {
        if inner.sessions.contains_key(id_or_tag) {
            return Some(id_or_tag.to_owned());
        }
        let tag = Uuid::parse_str(id_or_tag).ok()?;
        inner
            .sessions
            .values()
            .find(|s| s.origin.tag() == Some(tag))
            .map(|s| s.id.clone())
    }

    /// owned 세션이면 tag. 현재 id나 tag 문자열 둘 다 받는다.
    pub fn owned_tag(&self, id_or_tag: &str) -> Option<Uuid> {
        let inner = self.lock();
        let key = Self::find_key(&inner, id_or_tag)?;
        inner.sessions.get(&key)?.origin.tag()
    }

    /// tag가 지금 묶인 세션 id.
    pub fn session_id_for_tag(&self, tag: Uuid) -> Option<SessionId> {
        let inner = self.lock();
        inner
            .sessions
            .values()
            .find(|s| s.origin.tag() == Some(tag))
            .map(|s| s.id.clone())
    }

    /// 중지 API. 상태를 먼저 `stopped`로 바꾸고 tag를 돌려준다. 프로세스는 호출한 쪽이 죽인다.
    pub fn stop(&self, id_or_tag: &str, now: DateTime<Utc>) -> Result<Uuid, StopError> {
        let mut inner = self.lock();
        let key = Self::find_key(&inner, id_or_tag).ok_or(StopError::NotFound)?;
        let session = inner.sessions.get_mut(&key).ok_or(StopError::NotFound)?;
        let tag = session.origin.tag().ok_or(StopError::NotOwned)?;
        state::apply(session, &SessionEvent::StopRequested, now);
        inner.dirty.insert(key);
        Ok(tag)
    }

    /// spawn에 실패한 owned 세션을 없던 일로 한다. 이미 UI로 나갔을 수 있으니 removed를 보낸다.
    pub fn discard_owned(&self, tag: Uuid) {
        let removed = {
            let mut inner = self.lock();
            let key = inner
                .sessions
                .values()
                .find(|s| s.origin.tag() == Some(tag))
                .map(|s| s.id.clone());
            if let Some(key) = &key {
                inner.sessions.remove(key);
                inner.dirty.remove(key);
            }
            key
        };
        if let Some(session_id) = removed {
            self.bus.publish(BoardEvent::SessionRemoved { session_id });
        }
    }

    /// owned 프로세스가 끝났다.
    pub fn process_exited(&self, tag: Uuid, success: bool, now: DateTime<Utc>) {
        let mut inner = self.lock();
        let Inner {
            sessions, dirty, ..
        } = &mut *inner;
        if let Some(s) = sessions.values_mut().find(|s| s.origin.tag() == Some(tag)) {
            state::apply(s, &SessionEvent::ProcessExited { success }, now);
            dirty.insert(s.id.clone());
        }
    }

    pub fn project(&self, id: &str) -> Option<Project> {
        self.lock()
            .config
            .projects()
            .into_iter()
            .find(|p| p.id == id)
    }

    fn match_or_refresh(inner: &mut Inner, cwd: &Path) -> Option<ProjectId> {
        if let Some(p) = match_project(cwd, &inner.roots) {
            return Some(p.id.clone());
        }
        // 새로 만든 worktree일 수 있으니 한 번 다시 읽는다.
        if inner.roots.is_empty() {
            return None;
        }
        inner.roots = roots_for(inner.config.projects());
        match_project(cwd, &inner.roots).map(|p| p.id.clone())
    }

    /// 모아 둔 변경을 이벤트로 보낸다. 보낸 개수를 돌려준다.
    pub fn flush(&self) -> usize {
        let sessions: Vec<Session> = {
            let mut inner = self.lock();
            let dirty: Vec<SessionId> = inner.dirty.drain().collect();
            dirty
                .iter()
                .filter_map(|id| inner.sessions.get(id).cloned())
                .collect()
        };
        let n = sessions.len();
        for session in sessions {
            self.bus.publish(BoardEvent::SessionUpserted {
                session: Box::new(session),
            });
        }
        n
    }

    /// stale 플래그를 다시 계산하고 바뀐 세션을 변경 목록에 넣는다.
    pub fn tick_stale(&self, now: DateTime<Utc>) {
        let mut inner = self.lock();
        let Inner {
            sessions, dirty, ..
        } = &mut *inner;
        for (id, s) in sessions.iter_mut() {
            if state::refresh_stale(s, now) {
                dirty.insert(id.clone());
            }
        }
    }

    /// 세션 목록. 최근 갱신 순. `project`가 있으면 그 프로젝트만.
    pub fn sessions(&self, project: Option<&str>) -> Vec<Session> {
        let inner = self.lock();
        let mut list: Vec<Session> = inner
            .sessions
            .values()
            .filter(|s| project.is_none_or(|p| s.project_id.as_deref() == Some(p)))
            .cloned()
            .collect();
        list.sort_by(|a, b| b.updated_at.cmp(&a.updated_at).then(a.id.cmp(&b.id)));
        list
    }

    pub fn projects(&self) -> Vec<ProjectSummary> {
        let inner = self.lock();
        inner
            .config
            .projects()
            .into_iter()
            .map(|project| {
                let mine = || {
                    inner
                        .sessions
                        .values()
                        .filter(|s| s.project_id.as_deref() == Some(project.id.as_str()))
                };
                ProjectSummary {
                    session_count: mine().filter(|s| !s.status.is_terminal()).count(),
                    waiting_count: mine().filter(|s| s.status.is_waiting()).count(),
                    project,
                }
            })
            .collect()
    }

    pub fn add_project(&self, path: &Path) -> Result<Project, BoardError> {
        let mut inner = self.lock();
        let mut config = inner.config.clone();
        let project = config.add_project(path)?;
        config.save(&self.config_path)?;
        inner.config = config;
        inner.roots = roots_for(inner.config.projects());
        // 미분류 세션 중 새 프로젝트에 속하는 것을 옮긴다.
        let Inner {
            sessions,
            roots,
            dirty,
            ..
        } = &mut *inner;
        for (id, s) in sessions.iter_mut().filter(|(_, s)| s.project_id.is_none()) {
            if let Some(p) = match_project(&s.workspace, roots) {
                s.project_id = Some(p.id.clone());
                dirty.insert(id.clone());
            }
        }
        Ok(project)
    }

    /// 등록 해제. 파일은 건드리지 않는다. 있었으면 true.
    pub fn remove_project(&self, id: &str) -> Result<bool, BoardError> {
        let mut inner = self.lock();
        let mut config = inner.config.clone();
        if !config.remove_project(id) {
            return Ok(false);
        }
        config.save(&self.config_path)?;
        inner.config = config;
        inner.roots.retain(|r| r.project.id != id);
        let Inner {
            sessions, dirty, ..
        } = &mut *inner;
        for (sid, s) in sessions.iter_mut() {
            if s.project_id.as_deref() == Some(id) {
                s.project_id = None;
                dirty.insert(sid.clone());
            }
        }
        Ok(true)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::session::{Origin, PendingRequest, Status};

    fn board(dir: &Path) -> Board {
        Board::load(dir.join("config.toml")).unwrap()
    }

    fn payload(session: &str, cwd: &Path) -> HookPayload {
        HookPayload {
            session_id: session.into(),
            cwd: Some(cwd.to_owned()),
            ..Default::default()
        }
    }

    #[test]
    fn hook_creates_session_matched_to_project() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        std::fs::create_dir_all(proj.join("src")).unwrap();
        let b = board(dir.path());
        let p = b.add_project(&proj).unwrap();

        let now = Utc::now();
        b.handle_hook(
            HookKind::SessionStart,
            &payload("s1", &proj.join("src")),
            now,
        );
        let s = &b.sessions(None)[0];
        assert_eq!(s.project_id.as_deref(), Some(p.id.as_str()));
        assert_eq!(s.status, Status::Starting);
        assert_eq!(b.sessions(Some(&p.id)).len(), 1);
        assert_eq!(b.sessions(Some("other")).len(), 0);
    }

    #[test]
    fn unknown_cwd_is_unclassified_until_project_added() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        std::fs::create_dir_all(&proj).unwrap();
        let b = board(dir.path());
        b.handle_hook(HookKind::SessionStart, &payload("s1", &proj), Utc::now());
        assert_eq!(b.sessions(None)[0].project_id, None);

        let p = b.add_project(&proj).unwrap();
        assert_eq!(
            b.sessions(None)[0].project_id.as_deref(),
            Some(p.id.as_str())
        );

        assert!(b.remove_project(&p.id).unwrap());
        assert_eq!(b.sessions(None)[0].project_id, None);
        assert!(!b.remove_project(&p.id).unwrap());
    }

    #[test]
    fn mid_session_hook_without_session_start_still_registers() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let mut p = payload("s1", dir.path());
        p.tool_name = Some("Bash".into());
        p.tool_input = Some(serde_json::json!({"command": "ls"}));
        p.notification_type = None;
        b.handle_hook(HookKind::PermissionRequest, &p, Utc::now());
        let s = &b.sessions(None)[0];
        assert_eq!(s.status, Status::NeedsPermission);
        assert!(matches!(s.pending, Some(PendingRequest::Permission { .. })));
    }

    #[test]
    fn empty_session_id_is_ignored() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let p = HookPayload::default();
        assert_eq!(b.handle_hook(HookKind::Stop, &p, Utc::now()), None);
        assert!(b.sessions(None).is_empty());
    }

    #[test]
    fn flush_coalesces_and_publishes_upserts() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let mut rx = b.subscribe();
        let now = Utc::now();
        for _ in 0..5 {
            b.handle_hook(HookKind::PreToolUse, &payload("s1", dir.path()), now);
        }
        assert_eq!(b.flush(), 1, "같은 세션의 연속 변경은 한 번만 보낸다");
        assert_eq!(b.flush(), 0);
        match rx.try_recv().unwrap() {
            BoardEvent::SessionUpserted { session } => assert_eq!(session.id, "s1"),
            e => panic!("unexpected {e:?}"),
        }
    }

    #[test]
    fn project_summary_counts_live_and_waiting() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        std::fs::create_dir_all(&proj).unwrap();
        let b = board(dir.path());
        b.add_project(&proj).unwrap();
        let now = Utc::now();
        b.handle_hook(HookKind::PermissionRequest, &payload("a", &proj), now);
        b.handle_hook(HookKind::UserPromptSubmit, &payload("b", &proj), now);
        b.handle_hook(HookKind::SessionEnd, &payload("c", &proj), now);
        let s = &b.projects()[0];
        assert_eq!(s.session_count, 2);
        assert_eq!(s.waiting_count, 1);
    }

    #[test]
    fn tick_marks_stale_sessions_dirty() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let now = Utc::now();
        b.handle_hook(HookKind::SessionStart, &payload("s1", dir.path()), now);
        b.flush();
        b.tick_stale(now + chrono::Duration::minutes(31));
        assert_eq!(b.flush(), 1);
        assert!(b.sessions(None)[0].stale);
    }

    fn tagged(b: &Board, kind: HookKind, session: &str, cwd: &Path, tag: Uuid) {
        b.handle_hook_tagged(kind, &payload(session, cwd), Some(tag), Utc::now());
    }

    #[test]
    fn register_owned_uses_tag_as_id_until_first_hook() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        std::fs::create_dir_all(&proj).unwrap();
        let b = board(dir.path());
        let p = b.add_project(&proj).unwrap();
        b.flush();
        let tag = Uuid::new_v4();
        let s = b.register_owned(tag, proj.clone(), Some("feat".into()), Utc::now());
        assert_eq!(s.id, tag.to_string());
        assert_eq!(s.origin, Origin::Owned { tag });
        assert_eq!(s.status, Status::Starting);
        assert_eq!(s.project_id.as_deref(), Some(p.id.as_str()));
        assert_eq!(s.branch.as_deref(), Some("feat"));
        assert_eq!(b.flush(), 1);
        assert_eq!(b.owned_tag(&s.id), Some(tag));
        assert_eq!(b.session_id_for_tag(tag), Some(s.id));
    }

    #[test]
    fn first_tagged_hook_rekeys_owned_session() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Utc::now());
        b.flush();
        let mut rx = b.subscribe();

        tagged(&b, HookKind::SessionStart, "claude-1", dir.path(), tag);
        let list = b.sessions(None);
        assert_eq!(list.len(), 1, "새 세션을 만들지 않고 owned 세션을 묶는다");
        assert_eq!(list[0].id, "claude-1");
        assert_eq!(list[0].origin, Origin::Owned { tag });

        match rx.try_recv().unwrap() {
            BoardEvent::SessionRemoved { session_id } => assert_eq!(session_id, tag.to_string()),
            e => panic!("unexpected {e:?}"),
        }
        match rx.try_recv().unwrap() {
            BoardEvent::SessionUpserted { session } => assert_eq!(session.id, "claude-1"),
            e => panic!("unexpected {e:?}"),
        }
        // 옛 id(tag)로도, 새 id로도 찾을 수 있다.
        assert_eq!(b.owned_tag("claude-1"), Some(tag));
        assert_eq!(b.owned_tag(&tag.to_string()), Some(tag));
        assert_eq!(b.session_id_for_tag(tag).as_deref(), Some("claude-1"));

        // 이후 hook은 그대로 같은 세션에 반영된다.
        tagged(&b, HookKind::UserPromptSubmit, "claude-1", dir.path(), tag);
        assert_eq!(b.sessions(None)[0].status, Status::Working);
        assert_eq!(b.sessions(None).len(), 1);
    }

    #[test]
    fn unknown_tag_is_treated_as_observed() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        tagged(&b, HookKind::SessionStart, "s1", dir.path(), Uuid::new_v4());
        let s = &b.sessions(None)[0];
        assert_eq!(s.origin, Origin::Observed);
        assert_eq!(b.owned_tag("s1"), None);
    }

    #[test]
    fn nested_claude_with_inherited_tag_does_not_steal_live_session() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Utc::now());
        tagged(&b, HookKind::SessionStart, "outer", dir.path(), tag);
        tagged(&b, HookKind::SessionStart, "inner", dir.path(), tag);
        let inner = b
            .sessions(None)
            .into_iter()
            .find(|s| s.id == "inner")
            .unwrap();
        assert_eq!(inner.origin, Origin::Observed);
        assert_eq!(b.session_id_for_tag(tag).as_deref(), Some("outer"));
    }

    #[test]
    fn clear_rebinds_tag_to_new_session_id() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Utc::now());
        tagged(&b, HookKind::SessionStart, "first", dir.path(), tag);
        tagged(&b, HookKind::SessionEnd, "first", dir.path(), tag);
        tagged(&b, HookKind::SessionStart, "second", dir.path(), tag);
        let list = b.sessions(None);
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].id, "second");
        assert_eq!(list[0].status, Status::Starting);
        assert_eq!(list[0].origin, Origin::Owned { tag });
    }

    #[test]
    fn stop_only_owned_sessions() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let now = Utc::now();
        b.handle_hook(HookKind::SessionStart, &payload("obs", dir.path()), now);
        assert_eq!(b.stop("obs", now), Err(StopError::NotOwned));
        assert_eq!(b.stop("nope", now), Err(StopError::NotFound));

        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, now);
        b.flush();
        assert_eq!(b.stop(&tag.to_string(), now), Ok(tag));
        let s = b
            .sessions(None)
            .into_iter()
            .find(|s| s.id != "obs")
            .unwrap();
        assert_eq!(s.status, Status::Stopped);
        assert_eq!(b.flush(), 1);

        // 죽인 프로세스의 종료 코드가 stopped를 덮어쓰지 않는다.
        b.process_exited(tag, false, now);
        let s = b
            .sessions(None)
            .into_iter()
            .find(|s| s.id != "obs")
            .unwrap();
        assert_eq!(s.status, Status::Stopped);
    }

    #[test]
    fn process_exit_marks_ended_or_failed() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let now = Utc::now();
        let ok = Uuid::new_v4();
        let bad = Uuid::new_v4();
        b.register_owned(ok, dir.path().to_owned(), None, now);
        b.register_owned(bad, dir.path().to_owned(), None, now);
        b.flush();
        b.process_exited(ok, true, now);
        b.process_exited(bad, false, now);
        b.process_exited(Uuid::new_v4(), false, now);
        assert_eq!(b.flush(), 2);
        let status = |t: Uuid| {
            b.sessions(None)
                .into_iter()
                .find(|s| s.origin.tag() == Some(t))
                .unwrap()
                .status
        };
        assert_eq!(status(ok), Status::Ended);
        assert_eq!(status(bad), Status::Failed);
    }

    #[test]
    fn projects_persist_in_config() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        std::fs::create_dir_all(&proj).unwrap();
        board(dir.path()).add_project(&proj).unwrap();
        assert_eq!(board(dir.path()).projects().len(), 1);
    }
}
