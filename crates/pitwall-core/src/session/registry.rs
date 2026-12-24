//! 보드: 세션 레지스트리 + 등록 프로젝트 + 이벤트 버스.
//! 상태 전환 자체는 `state` 모듈이 하고, 여기서는 세션을 찾고 만들고 알리기만 한다.

use std::collections::{HashMap, HashSet, VecDeque};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};

use jiff::Timestamp;
use serde::Serialize;
use tokio::sync::oneshot;
use uuid::Uuid;

use super::{PendingRequest, Session, SessionEvent, SessionId, state};
use crate::agent::Agent;
use crate::events::{BoardEvent, EventBus};
use crate::git;
use crate::hooks::{HookKind, HookPayload};
use crate::names;
use crate::permission::{Decision, PermissionWait, Resolution};
use crate::project::{
    AddProjectError, Config, ConfigError, GroupError, Project, ProjectRoots, SessionGroup,
    match_project,
};

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ProjectSummary {
    #[serde(flatten)]
    pub project: Project,
    pub session_count: usize,
    pub waiting_count: usize,
    /// 세션 그룹. 만든 순서.
    pub groups: Vec<SessionGroup>,
}

#[derive(Debug, thiserror::Error)]
pub enum BoardError {
    #[error(transparent)]
    Add(#[from] AddProjectError),
    #[error(transparent)]
    Config(#[from] ConfigError),
    #[error(transparent)]
    Group(#[from] GroupError),
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum StopError {
    #[error("session not found")]
    NotFound,
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum DismissError {
    #[error("session not found")]
    NotFound,
    #[error("only ended, failed or stopped sessions can be dismissed")]
    NotTerminal,
}

/// 세션 이름 글자 수 상한 (DESIGN.md 6.1 `PATCH /api/sessions/:id`).
pub const NAME_MAX_CHARS: usize = 40;

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum RenameError {
    #[error("session not found")]
    NotFound,
    #[error("name is longer than 40 characters")]
    TooLong,
    #[error("name contains control characters")]
    Invalid,
    /// 세션 프로젝트에 없는 그룹이거나 미분류 세션.
    #[error("group not found in this session's project")]
    UnknownGroup,
}

/// `PATCH /api/sessions/:id`의 바꿀 값. 바깥 `None`은 그대로, `Some(None)`은 지우기.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SessionPatch {
    pub name: Option<Option<String>>,
    pub group: Option<Option<String>>,
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum RespondError {
    /// 없는 세션, 없거나 이미 정리된 요청, 다른 세션의 요청.
    #[error("permission request not found")]
    NotFound,
}

struct Inner {
    config: Config,
    /// `config`의 프로젝트 목록. id는 경로를 정규화해서 만들어 디스크를 보므로 바뀔 때만 만든다.
    /// `config`를 바꾸면 항상 함께 바꾼다([`Board::edit_config`]).
    projects: Vec<Project>,
    roots: Vec<ProjectRoots>,
    /// 모든 프로젝트의 worktree 목록을 마지막으로 읽은 때. [`ROOTS_TTL`]이 지나야 다시 읽는다.
    roots_at: Option<std::time::Instant>,
    sessions: HashMap<SessionId, Session>,
    /// 아직 UI로 보내지 않은 변경. `flush`가 모아서 보낸다 (PreToolUse 디바운스).
    dirty: Dirty,
    /// 보드 응답을 기다리는 권한 요청. 키는 request_id.
    /// 항상 어떤 세션의 `pending` request_id와 짝이다. `pending`에서 빠지면 함께 버린다.
    waiters: HashMap<Uuid, oneshot::Sender<Decision>>,
    /// 보드에서 지운 owned 세션의 tag (#72). 이 tag의 늦은 hook은 버린다. 최근 [`RETIRED_TAGS`]개.
    retired: VecDeque<Uuid>,
    /// owned 세션이 다른 id로 옮겨 가며 놓은 옛 Claude `session_id`. 이 id의 늦은 hook은 버린다.
    /// 최근 [`RELEASED_IDS`]개.
    released: VecDeque<SessionId>,
    /// 보드의 답을 무시하고 터미널이 다시 물은 MCP 도구(`requiresUserInteraction`). 메모리에만 둔다 (DESIGN.md 4.4).
    terminal_tools: HashSet<String>,
}

/// 보낼 변경 목록. 넣을 때마다 flush 쪽을 깨운다([`Board::changes`]).
#[derive(Default)]
struct Dirty {
    ids: HashSet<SessionId>,
    wake: Arc<tokio::sync::Notify>,
}

impl Dirty {
    fn insert(&mut self, id: SessionId) {
        self.ids.insert(id);
        self.wake.notify_one();
    }

    fn remove(&mut self, id: &str) {
        self.ids.remove(id);
    }

    fn drain(&mut self) -> impl Iterator<Item = SessionId> + '_ {
        self.ids.drain()
    }
}

/// 기억하는 지운 tag 개수.
const RETIRED_TAGS: usize = 64;

/// 기억하는 옛 owned 세션 id 개수.
const RELEASED_IDS: usize = 64;

/// 기억하는 터미널 전용 MCP 도구 개수.
const TERMINAL_TOOLS: usize = 64;

/// 묶인 owned 세션이 살아 있어도 새 `session_id`로 옮기는 경우 (DESIGN.md 4.5).
#[derive(Clone, Copy)]
struct Rebind {
    starting: bool,
    /// `/clear`의 SessionStart.
    clearing: bool,
    /// `resume` SessionStart. 아직 지시를 받지 않은 세션만(대화 고르기).
    resuming: bool,
    /// 그 터미널의 claude가 세션 hook으로 보낸 SessionStart. source·지시 여부와 상관없이 탭이 따라간다.
    terminal: bool,
}

pub struct Board {
    config_path: PathBuf,
    /// 시작할 때 설정 파일이 깨져 옮겨 둔 곳. 서버가 경고 로그로 알린다.
    config_backup: Option<PathBuf>,
    /// 보드 전체 잠금. git 하위 프로세스는 이 잠금을 잡은 채로 부르지 않는다
    /// (Windows에서 한 번에 50~150ms라 그동안 hook 수신이 멈춘다).
    inner: Mutex<Inner>,
    /// 설정을 바꾸는 쪽의 줄. 디스크 저장(fsync)은 보드 잠금 밖에서 하므로, 이 잠금으로 한 번에 하나만 바꿔
    /// 늦게 끝난 옛 저장이 새 설정을 덮지 않게 한다. 잡는 순서는 항상 이것 → `inner`.
    config_write: Mutex<()>,
    bus: EventBus,
    git: Git,
    save: Box<SaveFn>,
}

type SaveFn = dyn Fn(&Config, &Path) -> Result<(), ConfigError> + Send + Sync;

type WorktreesFn = dyn Fn(&Path) -> Vec<PathBuf> + Send + Sync;

/// 보드가 쓰는 git 질의. 테스트에서 바꿔 끼워 잠금 밖에서 도는지 확인한다.
struct Git {
    worktree_paths: Box<WorktreesFn>,
}

impl Default for Git {
    fn default() -> Self {
        Git {
            worktree_paths: Box::new(git::worktree_paths),
        }
    }
}

/// 어느 프로젝트의 worktree인지 모를 때 모든 프로젝트의 worktree 목록을 다시 읽는 최소 간격.
/// pitwall이 만든 worktree와 `.git` 파일로 어느 프로젝트 것인지 알 수 있는 worktree는 기다리지 않는다.
pub const ROOTS_TTL: std::time::Duration = std::time::Duration::from_secs(30);

/// 맞는 프로젝트가 없는 `cwd`에 대해 worktree 목록을 어떻게 다시 읽을지.
enum Refresh {
    No,
    Project(String),
    All,
}

/// worktree 목록을 한 번에 몇 개까지 함께 읽을지. 프로젝트가 많아도 git 프로세스가 너무 많이 뜨지 않게.
const ROOTS_PARALLEL: usize = 8;

impl Git {
    /// 프로젝트마다 `git worktree list`를 부른다. hook 응답 경로에서도 불리므로 차례로 부르지 않고
    /// [`ROOTS_PARALLEL`]개씩 함께 부른다 (프로젝트 20개를 차례로 부르면 hook 타임아웃 1초에 가깝다).
    /// 결과 순서는 `projects` 순서 그대로다.
    fn roots_for(&self, projects: Vec<Project>) -> Vec<ProjectRoots> {
        let mut out = Vec::with_capacity(projects.len());
        for chunk in projects.chunks(ROOTS_PARALLEL) {
            let found: Vec<Vec<PathBuf>> = std::thread::scope(|scope| {
                let handles: Vec<_> = chunk
                    .iter()
                    .map(|project| scope.spawn(|| (self.worktree_paths)(&project.path)))
                    .collect();
                handles
                    .into_iter()
                    // git 질의가 패닉하면 그 프로젝트는 worktree 없이 본다.
                    .map(|h| h.join().unwrap_or_default())
                    .collect()
            });
            for (project, mut roots) in chunk.iter().cloned().zip(found) {
                roots.push(project.path.clone());
                out.push(ProjectRoots { project, roots });
            }
        }
        out
    }
}

impl Board {
    pub fn load(config_path: PathBuf) -> Result<Board, ConfigError> {
        Self::load_with(config_path, Git::default())
    }

    fn load_with(config_path: PathBuf, git: Git) -> Result<Board, ConfigError> {
        // 깨진 설정 파일 때문에 서버가 못 뜨는 일이 없게 옆으로 옮기고 기본값으로 시작한다.
        let (config, config_backup) = Config::load_or_recover(&config_path)?;
        let projects = config.projects();
        let roots = git.roots_for(projects.clone());
        Ok(Board {
            config_path,
            config_backup,
            git,
            save: Box::new(|config, path| config.save(path)),
            config_write: Mutex::new(()),
            inner: Mutex::new(Inner {
                config,
                projects,
                roots,
                roots_at: Some(std::time::Instant::now()),
                sessions: HashMap::new(),
                dirty: Dirty::default(),
                waiters: HashMap::new(),
                retired: VecDeque::new(),
                released: VecDeque::new(),
                terminal_tools: HashSet::new(),
            }),
            bus: EventBus::default(),
        })
    }

    fn lock(&self) -> MutexGuard<'_, Inner> {
        // 다른 스레드가 패닉해도 데이터는 단순한 맵이라 계속 쓴다.
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// 시작할 때 깨진 설정 파일을 옮겨 둔 경로. 멀쩡했으면 None.
    pub fn config_backup(&self) -> Option<&Path> {
        self.config_backup.as_deref()
    }

    pub fn port(&self) -> u16 {
        self.lock().config.port
    }

    pub fn subscribe(&self) -> tokio::sync::broadcast::Receiver<BoardEvent> {
        self.bus.subscribe()
    }

    /// 보드 이벤트 버스. 세션 밖의 이벤트(메모리 감시)도 같은 버스로 UI에 보낸다.
    pub fn events(&self) -> EventBus {
        self.bus.clone()
    }

    /// hook 하나를 반영한다. 반영한 세션 id를 돌려준다 (DESIGN.md 4.5).
    /// - 보드의 세션은 모두 owned다. 보드에 없는 `session_id`는 `tag`의 owned 세션을 그 id로 옮길 수 있을 때만
    ///   받는다(아직 안 묶였거나(id가 tag) 끝났거나, 다시 묶는 시작). 그 밖(tag 없음, 모르는 tag, 살아 있는
    ///   탭 안의 하위 claude 등)은 버리고 None.
    /// - 세션 hook에서 온 것은 [`Board::handle_terminal_hook`]을 쓴다.
    pub fn handle_hook_tagged(
        &self,
        kind: HookKind,
        payload: &HookPayload,
        tag: Option<Uuid>,
        now: Timestamp,
    ) -> Option<SessionId> {
        self.ingest(kind, payload, tag, payload.to_event(kind), None, false, now)
    }

    /// owned 터미널의 claude가 세션 hook(`--session`)으로 보낸 hook. 새 id의
    /// `SessionStart`는 지시 여부와 상관없이 그 탭을 옮긴다(`resume`·`fork`·`clear`). `startup`은 첫 대화만 묶는다.
    /// 터미널이 세션의 기준이고 대화 id는 따라 바뀐다 (DESIGN.md 4.5).
    pub fn handle_terminal_hook(
        &self,
        kind: HookKind,
        payload: &HookPayload,
        tag: Uuid,
        now: Timestamp,
    ) -> Option<SessionId> {
        let terminal = kind == HookKind::SessionStart;
        self.ingest(
            kind,
            payload,
            Some(tag),
            payload.to_event(kind),
            None,
            terminal,
            now,
        )
    }

    /// 상태 줄이 알려 준 대화 id로 아직 묶이지 않은 Claude 탭을 묶는다. `SessionStart` hook이 사라져도
    /// 첫 지시 전에 "준비됨"이 되게 한다 (DESIGN.md 4.5). 이미 묶인 탭은 그대로 둔다. 묶었으면 true.
    pub fn bind_from_statusline(&self, session_id: &str, tag: Uuid, now: Timestamp) -> bool {
        let workspace = {
            let inner = self.lock();
            let Some(s) = inner.sessions.values().find(|s| s.origin.tag() == tag) else {
                return false;
            };
            let unbound = s.agent == Agent::Claude
                && s.id == tag.to_string()
                && !s.status.is_terminal()
                && s.resuming.as_deref().is_none_or(|id| id == session_id);
            if !unbound {
                return false;
            }
            s.workspace.clone()
        };
        let payload = HookPayload {
            session_id: session_id.to_owned(),
            cwd: Some(workspace),
            ..Default::default()
        };
        self.handle_terminal_hook(HookKind::SessionStart, &payload, tag, now)
            .is_some()
    }

    /// [`Board::handle_hook_tagged`]와 같고, tag 없는 Codex hook이면 묶을 탭을 짐작한다 (DESIGN.md 4.8).
    /// 에이전트는 띄울 때 정한 것을 그대로 둔다.
    pub fn handle_hook_agent(
        &self,
        kind: HookKind,
        payload: &HookPayload,
        tag: Option<Uuid>,
        agent: Agent,
        now: Timestamp,
    ) -> Option<SessionId> {
        let tag = tag.or_else(|| self.guess_codex_tag(payload, agent));
        self.handle_hook_tagged(kind, payload, tag, now)
    }

    /// Codex는 hook에 tag 환경 변수를 넘기지 않는다(DESIGN.md 4.8).
    /// 같은 폴더에서 그 id를 복원 중인 탭을 우선한다. 그 밖에는 새 탭이 하나일 때만 추정한다.
    fn guess_codex_tag(&self, payload: &HookPayload, agent: Agent) -> Option<Uuid> {
        if agent != Agent::Codex {
            return None;
        }
        let id = payload.session_id.as_str();
        let key = crate::paths::compare_key(payload.cwd.as_deref()?);
        let inner = self.lock();
        // 이전 카드 삭제보다 첫 resume hook이 빠를 수 있다. 그때는 정확한 복원 대상만 찾는다.
        let existing = inner.sessions.get(id);
        if existing
            .is_some_and(|s| !s.status.is_terminal() || payload.source.as_deref() != Some("resume"))
        {
            return None;
        }
        let mut fresh = None;
        let mut ambiguous = false;
        for (tag, session) in inner.sessions.values().filter_map(|s| {
            let tag = s.origin.tag();
            (s.agent == Agent::Codex
                && !s.status.is_terminal()
                && s.id == tag.to_string()
                && crate::paths::compare_key(&s.workspace) == key)
                .then_some((tag, s))
        }) {
            match session.resuming.as_deref() {
                Some(expected) if expected == id => return Some(tag),
                Some(_) => continue,
                None => ambiguous |= fresh.replace(tag).is_some(),
            }
        }
        fresh.filter(|_| existing.is_none() && !ambiguous)
    }

    /// 본문 없이 tag만 온 hook: 그 owned 세션에 이벤트만 반영한다(한글 프롬프트에서 Codex가 빈 본문을 보낸 적이 있다,
    /// DESIGN.md 4.8). 모르는 tag면 None.
    pub fn handle_tag_only(&self, kind: HookKind, tag: Uuid, now: Timestamp) -> Option<SessionId> {
        let (id, workspace) = {
            let inner = self.lock();
            let s = inner.sessions.values().find(|s| s.origin.tag() == tag)?;
            (s.id.clone(), s.workspace.clone())
        };
        let payload = HookPayload {
            session_id: id,
            cwd: Some(workspace),
            ..Default::default()
        };
        self.handle_hook_tagged(kind, &payload, Some(tag), now)
    }

    /// [`Board::request_permission`]과 같고, tag 없는 Codex hook이면 묶을 탭을 짐작한다 (DESIGN.md 4.8).
    pub fn request_permission_agent(
        self: &Arc<Self>,
        payload: &HookPayload,
        tag: Option<Uuid>,
        agent: Agent,
        now: Timestamp,
    ) -> Option<PermissionWait> {
        let tag = tag.or_else(|| self.guess_codex_tag(payload, agent));
        self.request_permission(payload, tag, now)
    }

    /// `PermissionRequest` hook: 대기 요청을 만들고 사용자 응답을 기다릴 핸들을 돌려준다
    /// (DESIGN.md 4.4). session_id가 없거나 owned 세션에 묶이지 않는 hook이면 None(기다리지 않고 터미널로).
    /// 끝난 세션이면 곧바로 "결정 없음"으로 끝나는 핸들.
    pub fn request_permission(
        self: &Arc<Self>,
        payload: &HookPayload,
        tag: Option<Uuid>,
        now: Timestamp,
    ) -> Option<PermissionWait> {
        let request_id = Uuid::new_v4();
        let (tx, rx) = oneshot::channel();
        let mut event = payload.to_event(HookKind::PermissionRequest);
        // 보드의 답이 먹지 않는 도구면 기다리지 않는다. 요청은 터미널에서 답할 대기로만 보인다.
        let terminal = payload
            .tool_name
            .as_ref()
            .is_some_and(|t| self.lock().terminal_tools.contains(t));
        if !terminal
            && let Some(SessionEvent::PermissionRequested { request_id: id, .. }) = &mut event
        {
            *id = Some(request_id);
        }
        self.ingest(
            HookKind::PermissionRequest,
            payload,
            tag,
            event,
            (!terminal).then_some((request_id, tx)),
            false,
            now,
        )?;
        (!terminal).then(|| PermissionWait::new(self.clone(), request_id, rx))
    }

    /// 세션의 이번 차례 기록 (DESIGN.md 4.10). id 또는 tag. 없으면 None.
    pub fn turn_log(&self, id_or_tag: &str) -> Option<super::turn::TurnLog> {
        let inner = self.lock();
        let key = Self::find_key(&inner, id_or_tag)?;
        Some(inner.sessions.get(&key)?.turn_log.clone())
    }

    /// 보드에서 받은 사용자 결정을 기다리는 hook에 보낸다. 결정은 한 번만 전달된다.
    pub fn respond(
        &self,
        id_or_tag: &str,
        request_id: Uuid,
        decision: Decision,
        now: Timestamp,
    ) -> Result<(), RespondError> {
        let event = {
            let mut inner = self.lock();
            let key = Self::find_key(&inner, id_or_tag).ok_or(RespondError::NotFound)?;
            let session = inner.sessions.get(&key).ok_or(RespondError::NotFound)?;
            if state::pending_request_id(session) != Some(request_id) {
                return Err(RespondError::NotFound);
            }
            let tx = inner
                .waiters
                .remove(&request_id)
                .ok_or(RespondError::NotFound)?;
            let resolution = decision.resolution();
            if tx.send(decision).is_err() {
                // 기다리던 쪽이 막 떠났다. 그쪽 Drop이 만료 처리한다.
                return Err(RespondError::NotFound);
            }
            Self::apply_event(
                &mut inner,
                &key,
                &SessionEvent::PermissionAnswered { request_id },
                now,
            );
            inner.dirty.insert(key.clone());
            BoardEvent::RequestResolved {
                session_id: key,
                request_id,
                resolution,
            }
        };
        self.bus.publish(event);
        Ok(())
    }

    /// 기다리던 hook이 떠났다 (타임아웃, 연결 끊김). 아직 대기 중이면 터미널로 넘긴다.
    pub fn expire_permission(&self, request_id: Uuid, now: Timestamp) {
        let event = {
            let mut inner = self.lock();
            let Some(key) = inner
                .sessions
                .values()
                .find(|s| state::pending_request_id(s) == Some(request_id))
                .map(|s| s.id.clone())
            else {
                return;
            };
            let gone = Self::apply_event(
                &mut inner,
                &key,
                &SessionEvent::PermissionExpired { request_id },
                now,
            );
            inner.dirty.insert(key.clone());
            gone.map(|request_id| BoardEvent::RequestResolved {
                session_id: key,
                request_id,
                resolution: Resolution::TimedOut,
            })
        };
        if let Some(event) = event {
            self.bus.publish(event);
        }
    }

    /// 보드에서 답을 기다리는 권한 요청을 모두 만료시킨다 (DESIGN.md 4.4 "보드가 없을 때").
    /// 마지막 UI 클라이언트가 떠나면 부른다: 답할 사람이 없으니 기다리던 hook은 결정 없이 끝나고
    /// Claude Code가 터미널에서 묻는다. 결정을 만들지 않는다. 만료시킨 개수를 돌려준다.
    /// `keep`이 true인 요청(리더가 답할 수 있는 팀원 요청, 4.9)은 그대로 둔다.
    pub fn expire_waiting_permissions(&self, now: Timestamp, keep: impl Fn(Uuid) -> bool) -> usize {
        let ids: Vec<Uuid> = self
            .lock()
            .waiters
            .keys()
            .copied()
            .filter(|id| !keep(*id))
            .collect();
        for id in &ids {
            self.expire_permission(*id, now);
        }
        ids.len()
    }

    /// 상태 머신에 이벤트를 반영하고, `pending`에서 빠진 권한 요청의 waiter를 버린다
    /// (버리면 기다리던 쪽은 결정 없이 끝난다). 빠진 요청 id를 돌려준다.
    /// 세션 상태를 바꾸는 곳은 모두 이 함수를 거친다.
    fn apply_event(
        inner: &mut Inner,
        key: &str,
        event: &SessionEvent,
        now: Timestamp,
    ) -> Option<Uuid> {
        let session = inner.sessions.get_mut(key)?;
        let ignored = state::ignored_answer(session, event)
            .filter(|t| t.starts_with("mcp__"))
            .map(str::to_owned);
        let before = state::pending_request_id(session);
        state::apply(session, event, now);
        if let Some(tool) = ignored
            && inner.terminal_tools.len() < TERMINAL_TOOLS
        {
            tracing::info!(tool = %tool, "permission answer ignored by terminal; answering there from now on");
            inner.terminal_tools.insert(tool);
        }
        let session = inner.sessions.get_mut(key)?;
        let after = state::pending_request_id(session);
        let gone = before.filter(|b| after != Some(*b))?;
        inner.waiters.remove(&gone);
        Some(gone)
    }

    fn publish_cleared(&self, session_id: SessionId, gone: Option<Uuid>) {
        if let Some(request_id) = gone {
            self.bus.publish(BoardEvent::RequestResolved {
                session_id,
                request_id,
                resolution: Resolution::Cleared,
            });
        }
    }

    /// hook 하나를 반영한다. `waiter`는 그 요청이 실제로 대기 중이 됐을 때만 등록한다.
    #[allow(clippy::too_many_arguments)]
    fn ingest(
        &self,
        kind: HookKind,
        payload: &HookPayload,
        tag: Option<Uuid>,
        event: Option<SessionEvent>,
        waiter: Option<(Uuid, oneshot::Sender<Decision>)>,
        terminal: bool,
        now: Timestamp,
    ) -> Option<SessionId> {
        if payload.session_id.is_empty() {
            return None;
        }
        let id = payload.session_id.clone();
        let mut events = Vec::new();
        // `/clear`의 새 SessionStart는 앞 세션의 SessionEnd보다 먼저 올 수 있다 (DESIGN.md 4.5).
        let clearing = kind == HookKind::SessionStart && payload.source.as_deref() == Some("clear");
        // 대화 고르기(`claude --resume`, id 없이)로 고른 대화. Codex `fork`도 같다 (DESIGN.md 4.8).
        let resuming = kind == HookKind::SessionStart
            && matches!(payload.source.as_deref(), Some("resume" | "fork"));
        let rebind_when = Rebind {
            starting: kind == HookKind::SessionStart,
            clearing,
            resuming,
            terminal,
        };
        // 고른 id의 끝난 세션을 보드에서 뺐으면 그 id. 새 카드보다 먼저 removed를 보낸다.
        let mut replaced: Option<SessionId> = None;

        let mut inner = self.lock();
        // 지운 owned 세션의 늦은 hook (#72).
        if let Some(tag) = tag
            && inner.retired.contains(&tag)
        {
            return None;
        }
        // 끝난 것으로 보이지만 프로세스가 살아 있는 Claude 탭에 다른 대화의 hook이 왔다: 세션 안에서 띄운
        // claude가 탭을 가져갔다 끝났거나 새 대화의 SessionStart가 사라졌다. 탭을 그 대화로 되돌린다.
        let reviving = !matches!(kind, HookKind::SessionStart | HookKind::SessionEnd)
            && tag.is_some_and(|tag| {
                inner.sessions.values().any(|s| {
                    s.origin.tag() == tag
                        && s.agent == Agent::Claude
                        && s.id != id
                        && s.status == state::Status::Ended
                        && s.exit_code.is_none()
                })
            });
        // owned 세션이 다른 id로 옮겨 간 뒤 옛 id로 늦게 온 hook (`/clear` 앞 세션의 SessionEnd 등).
        // SessionStart는 `/resume`으로 돌아온 것일 수 있어 받는다.
        if tag.is_some()
            && kind != HookKind::SessionStart
            && !reviving
            && inner.released.contains(&id)
        {
            return None;
        }
        // `startup`은 프로세스마다 처음 한 번이다. 이미 대화가 묶인 탭에 다른 id로 또 오면 그 세션 안에서
        // 세션 hook 파일로 따로 띄운 claude다(tag를 물려받는다). 탭을 넘기지 않는다 (DESIGN.md 4.5).
        if terminal
            && payload.source.as_deref() == Some("startup")
            && let Some(tag) = tag
            && inner.sessions.values().any(|s| {
                s.origin.tag() == tag
                    && s.id != id
                    && s.id != tag.to_string()
                    && !s.status.is_terminal()
                    && !s.conversation_ended
            })
        {
            return None;
        }
        // 끝난 프로세스의 늦은 시작은 같은 탭을 되살리거나 다른 대화로 옮길 수 없다.
        if kind == HookKind::SessionStart
            && let Some(tag) = tag
            && inner
                .sessions
                .values()
                .any(|s| s.origin.tag() == tag && Self::dead_terminal(s))
        {
            return None;
        }
        // 대화만 끝나고 터미널은 남는 끝: Codex는 늘, Claude는 `/clear`·`/resume`.
        let switching = matches!(payload.reason.as_deref(), Some("clear" | "resume"));
        if kind == HookKind::SessionEnd
            && let Some(s) = inner.sessions.get_mut(&id)
            && (s.agent == Agent::Codex || switching)
        {
            if !s.status.is_terminal() && tag.is_none_or(|t| t == s.origin.tag()) {
                s.conversation_ended = true;
                let gone =
                    Self::apply_event(&mut inner, &id, &SessionEvent::ConversationEnded, now);
                inner.dirty.insert(id.clone());
                drop(inner);
                self.publish_cleared(id, gone);
            }
            return None;
        }
        // 다른 대화의 종료만으로 아직 연결되지 않은 Codex 탭을 차지할 수 없다.
        if kind == HookKind::SessionEnd
            && !inner.sessions.contains_key(&id)
            && let Some(tag) = tag
            && inner
                .sessions
                .values()
                .any(|s| s.agent == Agent::Codex && s.origin.tag() == tag)
        {
            return None;
        }
        if (resuming || terminal)
            && let Some(tag) = tag
            && Self::take_ended_for_resume(&mut inner, tag, &id, rebind_when)
        {
            replaced = Some(id.clone());
        }
        if let Some(s) = inner.sessions.get(&id) {
            // 다른 탭의 대화 id로 온 요청은 어느 쪽에도 반영하지 않는다.
            if tag.is_some_and(|t| t != s.origin.tag())
                || (kind == HookKind::SessionStart && Self::dead_terminal(s))
            {
                return None;
            }
            // 늦게 도착한 도구 결과가 다음 대화로 넘어갈 수 있는 상태를 취소하지 않게 한다.
            if s.conversation_ended
                && !matches!(kind, HookKind::SessionStart | HookKind::UserPromptSubmit)
            {
                return None;
            }
        }
        // 보드에 없는 id: tag의 owned 세션을 그 id로 옮길 수 있을 때만 받는다. 그 밖은 pitwall이 띄우지 않은
        // 세션이거나(tag 없음, 모르는 tag) 살아 있는 탭 안의 다른 대화(하위 claude, 묶인 Codex 탭의 다른 id)라
        // 버린다 (DESIGN.md 2장). 보드에 없는 대화의 끝(SessionEnd)도 여기서 버린다.
        let rebound = if inner.sessions.contains_key(&id) {
            None
        } else {
            Some(Self::rebind(&mut inner, tag?, &id, rebind_when)?)
        };

        inner.sessions.get_mut(&id)?.conversation_ended = false;
        if reviving {
            Self::apply_event(&mut inner, &id, &SessionEvent::Started, now);
        }
        // 늦게 온 도구 hook은 상태에서는 무시돼도 차례 기록에는 넣는다 (DESIGN.md 4.10).
        turn_record(inner.sessions.get_mut(&id)?, kind, payload);
        match &event {
            // 터미널에서 먼저 답했거나 같은 세션에 새 요청이 오면 앞 요청은 여기서 정리된다.
            Some(event) => {
                if let Some(request_id) = Self::apply_event(&mut inner, &id, event, now) {
                    events.push(BoardEvent::RequestResolved {
                        session_id: id.clone(),
                        request_id,
                        resolution: Resolution::Cleared,
                    });
                }
            }
            None => {
                inner.sessions.get_mut(&id)?.updated_at = now;
            }
        }

        let session = inner.sessions.get_mut(&id)?;
        session.turn = turn_summary(session);

        // 끝난 세션처럼 요청이 대기 상태가 되지 못했으면 tx를 버린다 → 바로 "결정 없음".
        if let Some((request_id, tx)) = waiter
            && let Some(PendingRequest::Permission {
                request_id: Some(pending),
                tool_name,
                summary,
                ..
            }) = &inner.sessions.get(&id)?.pending
            && *pending == request_id
        {
            events.push(BoardEvent::RequestCreated {
                session_id: id.clone(),
                request_id,
                tool_name: tool_name.clone(),
                summary: summary.clone(),
            });
            inner.waiters.insert(request_id, tx);
        }

        match rebound {
            // id가 바뀌었으면 기다리지 않고 바로 알린다. 그래야 카드가 잠깐 사라지지 않는다.
            Some(old) => {
                let snapshot = inner.sessions.get(&id)?.clone();
                inner.dirty.remove(&id);
                drop(inner);
                if let Some(session_id) = replaced {
                    self.bus.publish(BoardEvent::SessionRemoved { session_id });
                }
                self.bus
                    .publish(BoardEvent::SessionRemoved { session_id: old });
                self.bus.publish(BoardEvent::SessionUpserted {
                    session: Box::new(snapshot),
                });
            }
            None => {
                inner.dirty.insert(id.clone());
                drop(inner);
            }
        }
        for event in events {
            self.bus.publish(event);
        }
        Some(id)
    }

    fn dead_terminal(s: &Session) -> bool {
        s.exit_code.is_some()
            || matches!(s.status, state::Status::Stopped | state::Status::Failed)
            || (s.agent == Agent::Codex && s.status.is_terminal())
    }

    /// 프로세스가 살아 있고 새 대화로 옮길 수 있는 세션의 id.
    fn rebind_source(inner: &Inner, tag: Uuid, when: Rebind, new_id: &str) -> Option<SessionId> {
        let unbound = tag.to_string();
        inner
            .sessions
            .values()
            .find(|s| s.origin.tag() == tag)
            .filter(|s| !Self::dead_terminal(s))
            .filter(|s| {
                s.agent != Agent::Codex || s.resuming.as_deref().is_none_or(|id| id == new_id)
            })
            .filter(|s| {
                when.clearing
                    || when.terminal
                    || (s.conversation_ended && (when.starting || s.agent == Agent::Claude))
                    || s.id == unbound
                    || s.status.is_terminal()
                    || (when.resuming && s.last_prompt.is_none())
            })
            .map(|s| s.id.clone())
    }

    /// 대화 고르기로 고른 id가 보드에 다른 **끝난** 세션으로 있고 tag의 세션이 그 id로 옮겨 갈 수 있으면
    /// 그 세션을 보드에서 뺀다([지우기]처럼 tag 은퇴). 뺐으면 true. removed는 부른 쪽이 보낸다.
    fn take_ended_for_resume(inner: &mut Inner, tag: Uuid, id: &str, when: Rebind) -> bool {
        let Some(existing) = inner.sessions.get(id) else {
            return false;
        };
        let other_tag = existing.origin.tag();
        if !existing.status.is_terminal() || other_tag == tag {
            return false;
        }
        if Self::rebind_source(inner, tag, when, id).is_none() {
            return false;
        }
        if inner.retired.len() >= RETIRED_TAGS {
            inner.retired.pop_front();
        }
        inner.retired.push_back(other_tag);
        inner.sessions.remove(id);
        inner.dirty.remove(id);
        true
    }

    /// tag의 owned 세션을 `new_id`로 옮긴다. 옮겼으면 옛 id.
    fn rebind(inner: &mut Inner, tag: Uuid, new_id: &str, when: Rebind) -> Option<SessionId> {
        let old = Self::rebind_source(inner, tag, when, new_id)?;
        let mut session = inner.sessions.remove(&old)?;
        if old == tag.to_string() && crate::launch::timing_log() {
            // 띄운 세션의 첫 hook(보통 SessionStart): 등록부터 Claude Code가 hook을 부를 때까지 (세션 시작 시간, 숫자만).
            let ms = (Timestamp::now() - session.launched_at())
                .as_millis()
                .max(0);
            tracing::info!(%tag, ms, "owned session first hook");
        }
        if old != tag.to_string() {
            session.last_prompt = None;
            session.context_percent = None;
            session.late_guard_at = None;
        }
        session.resuming = None;
        session.id = new_id.to_owned();
        inner.dirty.remove(&old);
        inner.sessions.insert(new_id.to_owned(), session);
        // 옛 Claude session_id의 늦은 hook은 버린다. 돌아온 id는 다시 받는다.
        inner.released.retain(|id| id != new_id);
        if old != tag.to_string() {
            if inner.released.len() >= RELEASED_IDS {
                inner.released.pop_front();
            }
            inner.released.push_back(old.clone());
        }
        Some(old)
    }

    /// pitwall이 띄운 세션을 등록한다. 첫 hook 전까지 id는 tag 문자열이다.
    /// 어느 프로젝트로 띄우는지 모르면 모든 프로젝트의 worktree 목록을 다시 읽는다.
    pub fn register_owned(
        &self,
        tag: Uuid,
        workspace: PathBuf,
        branch: Option<String>,
        now: Timestamp,
    ) -> Session {
        self.register_owned_as(tag, workspace, branch, Agent::Claude, now)
    }

    /// [`Board::register_owned`]와 같고 에이전트를 정한다(Codex [이어서]).
    pub fn register_owned_as(
        &self,
        tag: Uuid,
        workspace: PathBuf,
        branch: Option<String>,
        agent: Agent,
        now: Timestamp,
    ) -> Session {
        self.register_owned_with(None, tag, workspace, branch, None, agent, now, None)
            .expect("프로젝트 지정 없이 등록")
    }

    /// [`Board::register_owned`]와 같되, `workspace`가 아는 경로가 아니면(새 worktree)
    /// `project_id` 프로젝트의 worktree 목록만 다시 읽는다. 세션을 띄울 때마다 모든 프로젝트에
    /// `git worktree list`를 부르지 않게 한다. `name`은 처음부터 붙일 세션 이름(메인 폴더 세션의 서킷 이름).
    /// 등록하기 전에 프로젝트가 해제됐으면 None.
    #[allow(clippy::too_many_arguments)]
    pub fn register_owned_in(
        &self,
        project_id: &str,
        tag: Uuid,
        workspace: PathBuf,
        branch: Option<String>,
        name: Option<String>,
        agent: Agent,
        now: Timestamp,
    ) -> Option<Session> {
        self.register_owned_with(
            Some(project_id),
            tag,
            workspace,
            branch,
            name,
            agent,
            now,
            None,
        )
    }

    #[allow(clippy::too_many_arguments)]
    pub(crate) fn register_owned_with(
        &self,
        project_id: Option<&str>,
        tag: Uuid,
        workspace: PathBuf,
        branch: Option<String>,
        name: Option<String>,
        agent: Agent,
        now: Timestamp,
        resuming: Option<&str>,
    ) -> Option<Session> {
        let mut inner = self.lock();
        if Self::needs_refresh(&inner, &workspace) {
            drop(inner);
            inner = match project_id {
                Some(id) => self.refresh_project_roots(id),
                None => self.refresh_roots(),
            };
        }
        // worktree 조회로 잠금을 놓은 사이에 해제됐을 수도 있다.
        if project_id.is_some_and(|id| !inner.projects.iter().any(|p| p.id == id)) {
            return None;
        }
        let id = tag.to_string();
        let mut session = Session::new(id.clone(), workspace.clone(), tag, now);
        session.resuming = resuming.map(str::to_owned);
        session.branch = branch;
        session.name = name;
        session.agent = agent;
        session.project_id = match_project(&workspace, &inner.roots).map(|p| p.id.clone());
        inner.sessions.insert(id.clone(), session.clone());
        inner.dirty.insert(id);
        Some(session)
    }

    /// owned 세션의 컨텍스트 사용률을 넣는다 (statusLine에서 온다).
    /// `session_id`로 찾고, 없으면 `tag`로 찾는다(첫 hook 전이면 id가 아직 tag다).
    /// 0~100으로 자른 정수 %. 바뀌었을 때만 변경 목록에 넣고 true. `updated_at`은 건드리지 않는다
    /// (목록 순서가 사용률 때문에 흔들리지 않게).
    pub fn set_context(&self, session_id: &str, tag: Option<Uuid>, percent: Option<f64>) -> bool {
        let mut inner = self.lock();
        if inner.released.iter().any(|id| id == session_id) {
            return false;
        }
        let key = if inner.sessions.contains_key(session_id) {
            Some(session_id.to_owned())
        } else {
            tag.and_then(|t| {
                inner
                    .sessions
                    .values()
                    .find(|s| s.origin.tag() == t)
                    .map(|s| s.id.clone())
            })
        };
        let Some(key) = key else {
            return false;
        };
        let Some(session) = inner.sessions.get_mut(&key) else {
            return false;
        };
        if tag.is_some_and(|t| session.origin.tag() != t) {
            return false;
        }
        let value = percent
            .filter(|p| p.is_finite())
            .map(|p| p.round().clamp(0.0, 100.0) as u8);
        if session.context_percent == value {
            return false;
        }
        session.context_percent = value;
        inner.dirty.insert(key);
        true
    }

    /// 다시 띄운 세션에 옛 세션의 시작 시각을 물려준다(새 버전 적용). 목록 순서가 바뀌지 않는다.
    /// 실제로 띄운 시각은 첫 hook 시간 로그용으로 따로 둔다. 상태 전환이 아니다.
    pub fn carry_started_at(&self, id_or_tag: &str, started_at: Timestamp) {
        let mut inner = self.lock();
        let Some(key) = Self::find_key(&inner, id_or_tag) else {
            return;
        };
        let Some(session) = inner.sessions.get_mut(&key) else {
            return;
        };
        if session.started_at == started_at {
            return;
        }
        session.launched_at.get_or_insert(session.started_at);
        session.started_at = started_at;
        inner.dirty.insert(key);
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
            .find(|s| s.origin.tag() == tag)
            .map(|s| s.id.clone())
    }

    /// 세션의 tag. 현재 id나 tag 문자열 둘 다 받는다. 없으면 None.
    pub fn owned_tag(&self, id_or_tag: &str) -> Option<Uuid> {
        let inner = self.lock();
        let key = Self::find_key(&inner, id_or_tag)?;
        Some(inner.sessions.get(&key)?.origin.tag())
    }

    /// 종료된 탭의 대화를 새 프로세스에서 열 때는 이전 tag를 재사용하지 않는다.
    pub fn live_owned_tag(&self, id: &str) -> Option<Uuid> {
        let inner = self.lock();
        let session = inner.sessions.get(id)?;
        if session.status.is_terminal() {
            return None;
        }
        Some(session.origin.tag())
    }

    /// 선택한 대화가 그대로이고 메뉴가 없을 때만 입력을 넣는다.
    /// 검사와 큐 등록 사이에 다른 대화나 권한 대기로 바뀌지 않도록 잠금을 유지한다.
    pub(crate) fn with_review_target(
        &self,
        id: &str,
        tag: Uuid,
        enqueue: impl FnOnce() -> bool,
    ) -> bool {
        let inner = self.lock();
        inner.sessions.get(id).is_some_and(|s| {
            s.origin.tag() == tag
                && !s.conversation_ended
                && !s.status.is_terminal()
                && !s.status.is_waiting()
                && (s.status != state::Status::Starting || id != tag.to_string())
                && enqueue()
        })
    }

    /// tag가 지금 묶인 세션 id.
    pub fn session_id_for_tag(&self, tag: Uuid) -> Option<SessionId> {
        let inner = self.lock();
        inner
            .sessions
            .values()
            .find(|s| s.origin.tag() == tag)
            .map(|s| s.id.clone())
    }

    /// 중지 API. 상태를 먼저 `stopped`로 바꾸고 tag를 돌려준다. 프로세스는 호출한 쪽이 죽인다.
    pub fn stop(&self, id_or_tag: &str, now: Timestamp) -> Result<Uuid, StopError> {
        let mut inner = self.lock();
        let key = Self::find_key(&inner, id_or_tag).ok_or(StopError::NotFound)?;
        let session = inner.sessions.get(&key).ok_or(StopError::NotFound)?;
        let tag = session.origin.tag();
        let gone = Self::apply_event(&mut inner, &key, &SessionEvent::StopRequested, now);
        inner.dirty.insert(key.clone());
        drop(inner);
        self.publish_cleared(key, gone);
        Ok(tag)
    }

    /// 세션 이름을 바꾼다(탭 이름 바꾸기). 현재 id 또는 tag 문자열을 받는다. 앞뒤 공백을 자르고,
    /// 비었거나 None이면 자동 이름으로 돌린다. 상태 전환이 아니고 `updated_at`도 건드리지 않는다.
    /// 바로 알리고 바꾼 세션을 돌려준다.
    pub fn rename(&self, id_or_tag: &str, name: Option<&str>) -> Result<Session, RenameError> {
        self.update_session(
            id_or_tag,
            SessionPatch {
                name: Some(name.map(str::to_owned)),
                group: None,
            },
        )
    }

    /// 세션을 그 프로젝트의 그룹으로 옮긴다(None이면 "그룹 없음"). 나머지는 [`Board::rename`]과 같다.
    pub fn set_group(&self, id_or_tag: &str, group: Option<&str>) -> Result<Session, RenameError> {
        self.update_session(
            id_or_tag,
            SessionPatch {
                name: None,
                group: Some(group.map(str::to_owned)),
            },
        )
    }

    /// owned 세션의 팀을 정한다 (DESIGN.md 4.9). 이름이 없으면 같은 팀 안에서 겹치지 않는 서킷 이름을 붙인다.
    /// 상태 전환이 아니고 `updated_at`도 건드리지 않는다. 팀이나 이름이 바뀌었을 때만 바로 알린다.
    /// tag의 세션이 없으면 None.
    pub fn set_team(&self, tag: Uuid, team: Option<&str>) -> Option<Session> {
        let (snapshot, changed) = {
            let mut inner = self.lock();
            let key = inner
                .sessions
                .values()
                .find(|s| s.origin.tag() == tag)
                .map(|s| s.id.clone())?;
            let name = match (team, &inner.sessions[&key].name) {
                (Some(t), None) => {
                    let taken: HashSet<&str> = inner
                        .sessions
                        .values()
                        .filter(|s| s.id != key && s.team.as_deref() == Some(t))
                        .filter_map(|s| s.name.as_deref())
                        .collect();
                    Some(names::pick(tag.as_u128() as u64, |n| taken.contains(n)))
                }
                _ => None,
            };
            let session = inner.sessions.get_mut(&key)?;
            let mut changed = false;
            if session.team.as_deref() != team {
                session.team = team.map(str::to_owned);
                changed = true;
            }
            if let Some(name) = name {
                session.name = Some(name);
                changed = true;
            }
            let snapshot = session.clone();
            if changed {
                inner.dirty.remove(&key);
            }
            (snapshot, changed)
        };
        if changed {
            self.bus.publish(BoardEvent::SessionUpserted {
                session: Box::new(snapshot.clone()),
            });
        }
        Some(snapshot)
    }

    /// 이름·그룹을 한꺼번에 바꾼다 (DESIGN.md 6.1 `PATCH /api/sessions/:id`). 검사가 하나라도 실패하면
    /// 아무것도 바꾸지 않는다. 상태 전환이 아니고 `updated_at`도 건드리지 않는다. 바로 알린다.
    pub fn update_session(
        &self,
        id_or_tag: &str,
        patch: SessionPatch,
    ) -> Result<Session, RenameError> {
        let name = patch
            .name
            .map(|n| n.map(|n| n.trim().to_owned()).filter(|n| !n.is_empty()));
        if let Some(Some(n)) = &name {
            if n.chars().any(char::is_control) {
                return Err(RenameError::Invalid);
            }
            if n.chars().count() > NAME_MAX_CHARS {
                return Err(RenameError::TooLong);
            }
        }
        let snapshot = {
            let mut inner = self.lock();
            let key = Self::find_key(&inner, id_or_tag).ok_or(RenameError::NotFound)?;
            let project = inner
                .sessions
                .get(&key)
                .ok_or(RenameError::NotFound)?
                .project_id
                .clone();
            if let Some(Some(g)) = &patch.group {
                let known = project
                    .as_deref()
                    .is_some_and(|p| inner.config.has_group(p, g));
                if !known {
                    return Err(RenameError::UnknownGroup);
                }
            }
            let session = inner.sessions.get_mut(&key).ok_or(RenameError::NotFound)?;
            if let Some(name) = name {
                session.name = name;
            }
            if let Some(group) = patch.group {
                session.group = group;
            }
            let snapshot = session.clone();
            inner.dirty.remove(&key);
            snapshot
        };
        self.bus.publish(BoardEvent::SessionUpserted {
            session: Box::new(snapshot.clone()),
        });
        Ok(snapshot)
    }

    /// 끝난 세션(`ended`/`failed`/`stopped`)을 보드에서 지운다. 상태 전환이 아니라 목록에서 빼기.
    /// 파일이나 git은 건드리지 않는다. 현재 id 또는 tag 문자열을 받는다.
    pub fn dismiss(&self, id_or_tag: &str) -> Result<(), DismissError> {
        let key = {
            let mut inner = self.lock();
            let key = Self::find_key(&inner, id_or_tag).ok_or(DismissError::NotFound)?;
            let session = inner.sessions.get(&key).ok_or(DismissError::NotFound)?;
            if !session.status.is_terminal() {
                return Err(DismissError::NotTerminal);
            }
            let pending = state::pending_request_id(session);
            let tag = session.origin.tag();
            // 남은 권한 대기가 있으면 버린다 → 기다리던 hook은 결정 없이 끝난다.
            if let Some(request_id) = pending {
                inner.waiters.remove(&request_id);
            }
            if inner.retired.len() >= RETIRED_TAGS {
                inner.retired.pop_front();
            }
            inner.retired.push_back(tag);
            inner.sessions.remove(&key);
            inner.dirty.remove(&key);
            key
        };
        self.bus
            .publish(BoardEvent::SessionRemoved { session_id: key });
        Ok(())
    }

    /// owned 프로세스가 끝났다.
    pub fn process_exited(&self, tag: Uuid, success: bool, now: Timestamp) {
        self.process_exited_with_code(tag, success, Some(if success { 0 } else { -1 }), now);
    }

    pub(crate) fn process_exited_with_code(
        &self,
        tag: Uuid,
        success: bool,
        code: Option<i64>,
        now: Timestamp,
    ) {
        let mut inner = self.lock();
        let Some(key) = inner
            .sessions
            .values()
            .find(|s| s.origin.tag() == tag)
            .map(|s| s.id.clone())
        else {
            return;
        };
        if let Some(s) = inner.sessions.get_mut(&key) {
            s.exit_code = code;
        }
        let event = SessionEvent::ProcessExited { success };
        let gone = Self::apply_event(&mut inner, &key, &event, now);
        inner.dirty.insert(key.clone());
        drop(inner);
        self.publish_cleared(key, gone);
    }

    /// 등록된 프로젝트 하나. REST 요청마다, 세션 복원 기록마다 불리므로 만들어 둔 목록에서 찾는다.
    pub fn project(&self, id: &str) -> Option<Project> {
        self.lock().projects.iter().find(|p| p.id == id).cloned()
    }

    /// `cwd`가 어느 프로젝트에도 안 맞으면 새로 만든 worktree일 수 있어 worktree 목록을 다시 읽어야 한다.
    /// 등록된 프로젝트가 없으면 다시 읽을 것도 없다.
    fn needs_refresh(inner: &Inner, cwd: &Path) -> bool {
        !inner.roots.is_empty() && match_project(cwd, &inner.roots).is_none()
    }

    /// 경로 비교(정규화, 디스크를 본다)는 보드 잠금 밖에서 한다.
    fn refresh_plan(&self, owner: git::WorktreeOwner) -> Refresh {
        let (main, common) = match owner {
            git::WorktreeOwner::NotLinked => return Refresh::No,
            git::WorktreeOwner::Linked { main, common } => (
                Some(crate::paths::compare_key(&main)),
                Some(crate::paths::compare_key(&common)),
            ),
            git::WorktreeOwner::Unknown => (None, None),
        };
        let (roots, roots_at) = {
            let inner = self.lock();
            (inner.roots.clone(), inner.roots_at)
        };
        // 메인 폴더가 프로젝트이거나 그 worktree 목록에 있으면 그 프로젝트만 읽는다
        // (정규화한 키라 정션·8.3 짧은 이름으로 등록해도 맞는다).
        if let Some(main) = &main
            && let Some(r) = roots.iter().find(|r| {
                r.roots
                    .iter()
                    .any(|p| crate::paths::compare_key(p) == *main)
            })
        {
            return Refresh::Project(r.project.id.clone());
        }
        // `--separate-git-dir`: 메인 폴더를 모른다. 프로젝트의 `.git` 파일이 같은 저장소를 가리키면 그 프로젝트.
        if let Some(common) = &common
            && let Some(r) = roots.iter().find(|r| {
                git::gitdir_file_target(&r.project.path)
                    .is_some_and(|g| crate::paths::compare_key(&g) == *common)
            })
        {
            return Refresh::Project(r.project.id.clone());
        }
        let fresh = roots_at.is_some_and(|at| at.elapsed() < ROOTS_TTL);
        if fresh { Refresh::No } else { Refresh::All }
    }

    /// 프로젝트 worktree 목록을 다시 읽어 넣고 잡은 잠금을 돌려준다. git은 잠금 밖에서 부른다.
    /// 읽는 사이 프로젝트 목록이 바뀌었으면 바뀐 목록으로 다시 읽는다.
    fn refresh_roots(&self) -> MutexGuard<'_, Inner> {
        loop {
            let projects = self.lock().projects.clone();
            let roots = self.git.roots_for(projects.clone());
            let mut inner = self.lock();
            if inner.projects == projects {
                inner.roots = roots;
                inner.roots_at = Some(std::time::Instant::now());
                return inner;
            }
        }
    }

    /// pitwall이 그 프로젝트의 worktree를 바꿨다(정리 등): 그 프로젝트의 목록만 다시 읽는다. 블로킹.
    pub fn refresh_project(&self, id: &str) {
        drop(self.refresh_project_roots(id));
    }

    /// 프로젝트별 루트(프로젝트 경로와 worktree들, 보드가 들고 있는 것). 세션 기록처럼 여러 `cwd`를
    /// 프로젝트에 맞출 때 쓴다. `cwds` 중 안 맞는 것은 hook과 같은 규칙으로 필요한 만큼만 다시 읽는다. 블로킹.
    pub fn project_roots_for<'a>(
        &self,
        cwds: impl IntoIterator<Item = &'a Path>,
    ) -> Vec<ProjectRoots> {
        let mut done: HashSet<String> = HashSet::new();
        let mut all = false;
        for cwd in cwds {
            if !Self::needs_refresh(&self.lock(), cwd) {
                continue;
            }
            let owner = git::worktree_owner(cwd);
            match self.refresh_plan(owner) {
                Refresh::No => {}
                Refresh::Project(id) => {
                    if done.insert(id.clone()) && !all {
                        self.refresh_project(&id);
                    }
                }
                Refresh::All if !all => {
                    all = true;
                    drop(self.refresh_roots());
                }
                Refresh::All => {}
            }
        }
        self.lock().roots.clone()
    }

    /// 프로젝트 하나의 worktree 목록만 다시 읽어 넣고 잡은 잠금을 돌려준다. git은 잠금 밖에서 부른다.
    /// 읽는 사이 그 프로젝트가 바뀌었으면 다시 읽고, 빠졌으면 넣지 않는다.
    fn refresh_project_roots(&self, id: &str) -> MutexGuard<'_, Inner> {
        loop {
            let Some(project) = self.lock().projects.iter().find(|p| p.id == id).cloned() else {
                return self.lock();
            };
            let fresh = self.git.roots_for(vec![project.clone()]).pop();
            let mut inner = self.lock();
            match inner.projects.iter().find(|p| p.id == id) {
                Some(p) if *p == project => {
                    if let Some(fresh) = fresh {
                        match inner.roots.iter_mut().find(|r| r.project.id == id) {
                            Some(r) => *r = fresh,
                            // 결과는 순서와 상관없이 맞춘다 (`match_project`는 가장 긴 루트를 고른다).
                            None => inner.roots.push(fresh),
                        }
                    }
                    return inner;
                }
                Some(_) => continue,
                None => return inner,
            }
        }
    }

    /// 보낼 변경이 생기면 깨는 신호. 서버는 이것을 기다렸다가 잠깐 모은 뒤 [`Board::flush`]한다.
    /// 기다리는 쪽이 없을 때 생긴 변경도 한 번 남아 있다가 깨운다.
    pub fn changes(&self) -> Arc<tokio::sync::Notify> {
        self.lock().dirty.wake.clone()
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
            .projects
            .iter()
            .cloned()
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
                    groups: inner.config.groups(&project.id).to_vec(),
                    project,
                }
            })
            .collect()
    }

    pub fn add_project(&self, path: &Path) -> Result<Project, BoardError> {
        let (project, inner) = self.edit_config(|c| c.add_project(path).map(Some))?;
        let project = project.expect("add_project always edits");
        drop(inner);
        let mut inner = self.refresh_roots();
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
        self.remove_project_with_owned(id)
            .map(|owned| owned.is_some())
    }

    /// 등록 해제와 같은 잠금에서 종료 대상을 모은다. 대화가 바뀌어도 태그는 유지된다.
    pub fn remove_project_with_owned(&self, id: &str) -> Result<Option<Vec<String>>, BoardError> {
        let (removed, mut inner) =
            self.edit_config(|c| Ok::<_, BoardError>(c.remove_project(id).then_some(())))?;
        if removed.is_none() {
            return Ok(None);
        }
        let mut owned = Vec::new();
        inner.roots.retain(|r| r.project.id != id);
        let Inner {
            sessions, dirty, ..
        } = &mut *inner;
        for (sid, s) in sessions.iter_mut() {
            if s.project_id.as_deref() == Some(id) {
                owned.push(s.origin.tag().to_string());
                s.project_id = None;
                // 그룹은 프로젝트 항목과 함께 사라졌다.
                s.group = None;
                dirty.insert(sid.clone());
            }
        }
        Ok(Some(owned))
    }

    /// 그 프로젝트에 그 그룹이 있는가.
    pub fn has_group(&self, project_id: &str, group_id: &str) -> bool {
        self.lock().config.has_group(project_id, group_id)
    }

    /// 설정을 바꿔 저장하고 나서야 메모리에 반영한다(저장 실패면 그대로). `f`가 `None`이면 바뀐 것이 없어
    /// 저장하지 않는다. 반영한 뒤 보드 잠금을 돌려줘, 세션 정리까지 같은 잠금 안에서 하게 한다.
    ///
    /// 저장(fsync)은 보드 잠금 밖에서 한다. 디스크가 느리면 그동안 키 입력·hook이 모두 멈추기 때문이다.
    /// 설정을 바꾸는 쪽은 `config_write`로 줄을 서므로, 읽은 설정이 반영할 때까지 그대로이고 저장 순서도 같다.
    fn edit_config<T, E>(
        &self,
        f: impl FnOnce(&mut Config) -> Result<Option<T>, E>,
    ) -> Result<(Option<T>, MutexGuard<'_, Inner>), BoardError>
    where
        BoardError: From<E>,
    {
        let _write = self.config_write.lock().unwrap_or_else(|e| e.into_inner());
        let mut config = self.lock().config.clone();
        let Some(out) = f(&mut config)? else {
            return Ok((None, self.lock()));
        };
        (self.save)(&config, &self.config_path)?;
        // 프로젝트 id는 경로를 정규화해 만들어 디스크를 볼 수 있으니 잠금 밖에서 만든다.
        let projects = config.projects();
        let mut inner = self.lock();
        inner.projects = projects;
        inner.config = config;
        Ok((Some(out), inner))
    }

    /// 세션 그룹 만들기 (DESIGN.md 6.1 `POST /api/projects/:id/groups`).
    pub fn create_group(&self, project_id: &str, name: &str) -> Result<SessionGroup, BoardError> {
        let (group, _inner) = self.edit_config(|c| c.create_group(project_id, name).map(Some))?;
        Ok(group.expect("create_group always edits"))
    }

    /// 그룹 이름 바꾸기·순서 옮기기를 한 번에 (`PATCH /api/projects/:id/groups/:group_id`). 하나라도 실패하면
    /// 아무것도 저장하지 않는다. 둘 다 없으면 `GroupNotFound`(API가 먼저 400으로 막는다).
    pub fn update_group(
        &self,
        project_id: &str,
        group_id: &str,
        name: Option<&str>,
        position: Option<usize>,
    ) -> Result<SessionGroup, BoardError> {
        let (group, _inner) = self.edit_config(|c| {
            let mut group = None;
            if let Some(name) = name {
                group = Some(c.rename_group(project_id, group_id, name)?);
            }
            if let Some(position) = position {
                group = Some(c.move_group(project_id, group_id, position)?);
            }
            group.ok_or(GroupError::GroupNotFound).map(Some)
        })?;
        Ok(group.expect("update_group always edits"))
    }

    /// 그룹 풀기. 그 그룹의 세션은 "그룹 없음"이 되고 바로 알린다. 세션은 멈추지 않는다.
    pub fn delete_group(&self, project_id: &str, group_id: &str) -> Result<(), BoardError> {
        let changed: Vec<Session> = {
            let (_, mut inner) =
                self.edit_config(|c| c.delete_group(project_id, group_id).map(Some))?;
            let Inner {
                sessions, dirty, ..
            } = &mut *inner;
            sessions
                .iter_mut()
                .filter(|(_, s)| {
                    s.project_id.as_deref() == Some(project_id)
                        && s.group.as_deref() == Some(group_id)
                })
                .map(|(key, s)| {
                    s.group = None;
                    dirty.remove(key);
                    s.clone()
                })
                .collect()
        };
        for session in changed {
            self.bus.publish(BoardEvent::SessionUpserted {
                session: Box::new(session),
            });
        }
        Ok(())
    }
}

/// 도구·지시 hook을 차례 기록에 반영한다 (DESIGN.md 4.10). 상태 전환이 아니다.
fn turn_record(session: &mut Session, kind: HookKind, payload: &HookPayload) {
    use super::turn::{self, Outcome};
    let outcome = match kind {
        HookKind::SessionStart | HookKind::UserPromptSubmit => {
            let prompt = payload.prompt.as_deref().unwrap_or_default();
            if kind == HookKind::SessionStart || !session.turn_log.background_notice(prompt) {
                session.turn_log.clear();
            }
            return;
        }
        // Codex는 실패 이벤트가 없어 결과를 모른다(`turn_id`는 Codex만 보낸다).
        _ if session.agent == Agent::Codex || payload.turn_id.is_some() => Outcome::Ran,
        HookKind::PostToolUse => Outcome::Pass,
        HookKind::PostToolUseFailure if payload.is_interrupt == Some(true) => Outcome::Ran,
        HookKind::PostToolUseFailure => Outcome::Fail,
        _ => return,
    };
    if !matches!(kind, HookKind::PostToolUse | HookKind::PostToolUseFailure) {
        return;
    }
    let tool = payload.tool_name.as_deref().unwrap_or_default();
    let response = payload.tool_response.as_ref();
    let field = |key: &str| response.and_then(|r| r.get(key)).and_then(|v| v.as_str());
    let output = match payload.error.as_deref() {
        Some(error) => error.to_owned(),
        None => format!(
            "{}\n{}",
            field("stdout").unwrap_or_default(),
            field("stderr").unwrap_or_default()
        ),
    };
    for record in turn::tool_records(
        tool,
        payload.tool_input.as_ref(),
        response,
        &output,
        outcome,
        &session.workspace,
    ) {
        session.turn_log.record(record);
    }
}

/// 세션 카드의 차례 요약. 쉬거나 끝난 세션만.
fn turn_summary(session: &Session) -> Option<super::turn::TurnSummary> {
    (session.status == state::Status::Idle || session.status.is_terminal())
        .then(|| session.turn_log.summary())
        .flatten()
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

    /// pitwall이 띄운 세션의 hook. 보드에 없는 `session_id`면 그 폴더에 owned 세션을 먼저 등록하고
    /// 그 tag로 보낸다(첫 hook이 id를 묶는다). 보드에 없는 대화의 `SessionEnd`는 등록하지 않는다.
    fn hook(b: &Board, kind: HookKind, p: &HookPayload, now: Timestamp) -> Option<SessionId> {
        let tag = match b.owned_tag(&p.session_id) {
            Some(tag) => tag,
            None if kind == HookKind::SessionEnd || p.session_id.is_empty() => {
                return b.handle_hook_tagged(kind, p, None, now);
            }
            None => {
                let tag = Uuid::new_v4();
                let cwd = p.cwd.clone().unwrap_or_else(|| PathBuf::from("."));
                b.register_owned(tag, cwd, None, now);
                tag
            }
        };
        b.handle_hook_tagged(kind, p, Some(tag), now)
    }

    #[test]
    fn turn_log_collects_tools_and_summarizes_when_idle() {
        use crate::session::turn::{TestState, TurnSummary};
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let ws = dir.path().to_owned();
        let now = Timestamp::now();
        let tool = |name: &str, input: serde_json::Value| HookPayload {
            tool_name: Some(name.into()),
            tool_input: Some(input),
            ..payload("s1", &ws)
        };
        hook(&b, HookKind::UserPromptSubmit, &payload("s1", &ws), now);
        let file = ws.join("src").join("a.rs");
        hook(
            &b,
            HookKind::PostToolUse,
            &tool("Edit", serde_json::json!({ "file_path": file })),
            now,
        );
        hook(
            &b,
            HookKind::PostToolUseFailure,
            &tool("Bash", serde_json::json!({ "command": "cargo test" })),
            now,
        );
        assert_eq!(b.sessions(None)[0].turn, None, "작업 중에는 요약 없음");
        hook(&b, HookKind::Stop, &payload("s1", &ws), now);
        assert_eq!(
            b.sessions(None)[0].turn,
            Some(TurnSummary {
                test: Some(TestState::Fail),
                files: 1
            })
        );
        // Stop 뒤 늦게 온 도구 hook도 기록에 들어간다.
        hook(
            &b,
            HookKind::PostToolUse,
            &tool("Bash", serde_json::json!({ "command": "cargo test" })),
            now,
        );
        assert_eq!(
            b.sessions(None)[0].turn.unwrap().test,
            Some(TestState::Pass)
        );
        assert_eq!(
            b.sessions(None)[0].turn_log.files,
            vec!["src/a.rs".to_owned()]
        );
        // 백그라운드 작업이 끝났다는 알림은 새 지시가 아니다.
        let notice = HookPayload {
            prompt: Some("<task-notification>\n<task-id>x</task-id>".into()),
            ..payload("s1", &ws)
        };
        hook(&b, HookKind::UserPromptSubmit, &notice, now);
        assert_eq!(b.sessions(None)[0].turn_log.files.len(), 1);
        // 새 지시는 기록을 비운다.
        hook(&b, HookKind::UserPromptSubmit, &payload("s1", &ws), now);
        assert_eq!(b.sessions(None)[0].turn_log, Default::default());
        assert_eq!(b.sessions(None)[0].turn, None);
    }

    #[test]
    fn codex_tool_results_are_unknown() {
        use crate::session::turn::Outcome;
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let p = HookPayload {
            tool_name: Some("Bash".into()),
            tool_input: Some(serde_json::json!({ "command": "cargo test" })),
            turn_id: Some("t1".into()),
            ..payload("c1", dir.path())
        };
        hook(&b, HookKind::PostToolUse, &p, Timestamp::now());
        assert_eq!(b.sessions(None)[0].turn_log.test, Some(Outcome::Ran));
    }

    #[test]
    fn owned_codex_session_carries_agent() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let p = b.add_project(dir.path()).unwrap();
        let ws = dir.path().to_owned();
        let s = b
            .register_owned_in(
                &p.id,
                Uuid::new_v4(),
                ws.clone(),
                None,
                None,
                Agent::Codex,
                Timestamp::now(),
            )
            .unwrap();
        assert_eq!(s.agent, Agent::Codex);
        let s2 = b.register_owned_as(Uuid::new_v4(), ws, None, Agent::Codex, Timestamp::now());
        assert_eq!(s2.agent, Agent::Codex);
        let all = b.sessions(None);
        assert_eq!(all.len(), 2);
        assert!(all.iter().all(|s| s.agent == Agent::Codex));
    }

    #[test]
    fn hook_creates_session_matched_to_project() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        std::fs::create_dir_all(proj.join("src")).unwrap();
        let b = board(dir.path());
        let p = b.add_project(&proj).unwrap();

        let now = Timestamp::now();
        hook(
            &b,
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
        hook(
            &b,
            HookKind::SessionStart,
            &payload("s1", &proj),
            Timestamp::now(),
        );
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
        hook(&b, HookKind::PermissionRequest, &p, Timestamp::now());
        let s = &b.sessions(None)[0];
        assert_eq!(s.status, Status::NeedsPermission);
        assert!(matches!(s.pending, Some(PendingRequest::Permission { .. })));
    }

    #[test]
    fn empty_session_id_is_ignored() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let p = HookPayload::default();
        assert_eq!(hook(&b, HookKind::Stop, &p, Timestamp::now()), None);
        assert!(b.sessions(None).is_empty());
    }

    #[test]
    fn flush_coalesces_and_publishes_upserts() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let now = Timestamp::now();
        hook(&b, HookKind::SessionStart, &payload("s1", dir.path()), now);
        b.flush();
        let mut rx = b.subscribe();
        for _ in 0..5 {
            hook(&b, HookKind::PreToolUse, &payload("s1", dir.path()), now);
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
        let now = Timestamp::now();
        hook(&b, HookKind::PermissionRequest, &payload("a", &proj), now);
        hook(&b, HookKind::UserPromptSubmit, &payload("b", &proj), now);
        hook(&b, HookKind::SessionEnd, &payload("c", &proj), now);
        let s = &b.projects()[0];
        assert_eq!(s.session_count, 2);
        assert_eq!(s.waiting_count, 1);
    }

    /// 보낼 변경이 생기면 flush 쪽을 깨운다. 변경이 없으면 깨우지 않는다 (서버가 250ms마다 돌지 않게).
    #[tokio::test]
    async fn changes_wake_the_flusher() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let wake = b.changes();
        hook(
            &b,
            HookKind::SessionStart,
            &payload("s1", dir.path()),
            Timestamp::now(),
        );
        b.flush();
        // 등록하며 남은 신호 하나를 먼저 받는다.
        let _ = tokio::time::timeout(Duration::from_millis(50), wake.notified()).await;
        let quiet = tokio::time::timeout(Duration::from_millis(50), wake.notified()).await;
        assert!(quiet.is_err(), "변경이 없는데 깨웠다");
        hook(
            &b,
            HookKind::UserPromptSubmit,
            &payload("s1", dir.path()),
            Timestamp::now(),
        );
        tokio::time::timeout(Duration::from_secs(1), wake.notified())
            .await
            .expect("변경이 있으면 깨운다");
        assert_eq!(b.flush(), 1);
    }

    fn tagged(b: &Board, kind: HookKind, session: &str, cwd: &Path, tag: Uuid) {
        b.handle_hook_tagged(kind, &payload(session, cwd), Some(tag), Timestamp::now());
    }

    #[test]
    fn carried_started_at_keeps_the_real_launch_time() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        std::fs::create_dir_all(&proj).unwrap();
        let b = board(dir.path());
        b.add_project(&proj).unwrap();
        let tag = Uuid::new_v4();
        let now = Timestamp::now();
        let s = b.register_owned(tag, proj, None, now);
        assert_eq!(s.launched_at(), now, "물려받지 않았으면 started_at");
        let old = now - std::time::Duration::from_secs(3600);
        b.carry_started_at(&s.id, old);
        let s = b.sessions(None).into_iter().find(|x| x.id == s.id).unwrap();
        assert_eq!(s.started_at, old);
        assert_eq!(s.launched_at(), now, "첫 hook 시간은 실제로 띄운 때부터");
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
        let s = b.register_owned(tag, proj.clone(), Some("feat".into()), Timestamp::now());
        assert_eq!(s.id, tag.to_string());
        assert_eq!(s.origin, Origin::Owned { tag });
        assert_eq!(s.status, Status::Starting);
        assert_eq!(s.project_id.as_deref(), Some(p.id.as_str()));
        assert_eq!(s.branch.as_deref(), Some("feat"));
        assert_eq!(b.flush(), 1);
        assert_eq!(b.owned_tag(&s.id), Some(tag));
        assert_eq!(b.session_id_for_tag(tag), Some(s.id));
    }

    /// 컨텍스트 사용률(statusLine, 4.5 "세션 컨텍스트"): 정수 %로, 바뀔 때만 알린다.
    #[test]
    fn context_usage_is_rounded_and_notifies_on_change() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        tagged(&b, HookKind::SessionStart, "claude-1", dir.path(), tag);
        b.flush();
        let before = b.sessions(None)[0].updated_at;

        // tag로도 session_id로도 찾는다.
        assert!(b.set_context("claude-1", Some(tag), Some(41.6)));
        assert_eq!(b.sessions(None)[0].context_percent, Some(42));
        assert_eq!(b.flush(), 1);
        assert!(b.set_context("nope", Some(tag), Some(55.0)));
        assert_eq!(b.sessions(None)[0].context_percent, Some(55));
        b.flush();

        // 같은 정수면 바뀐 것이 아니다.
        assert!(!b.set_context("claude-1", Some(tag), Some(55.2)));
        assert_eq!(b.flush(), 0);
        // 범위를 넘으면 자른다. 목록 순서(updated_at)는 바꾸지 않는다.
        b.set_context("claude-1", Some(tag), Some(140.0));
        assert_eq!(b.sessions(None)[0].context_percent, Some(100));
        assert_eq!(b.sessions(None)[0].updated_at, before);
        // null(아직 모름)이면 None으로.
        b.set_context("claude-1", Some(tag), None);
        assert_eq!(b.sessions(None)[0].context_percent, None);

        // 보드에 없는 세션은 받지 않는다.
        assert!(!b.set_context("outside", None, Some(10.0)));
        assert!(!b.set_context("outside", Some(Uuid::new_v4()), Some(10.0)));
    }

    /// 세션 이름(탭 이름 바꾸기): 앞뒤 공백을 자르고, 비우면 자동 이름으로, 길거나 제어 문자면 거절.
    #[test]
    fn rename_sets_trims_clears_and_validates() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        b.flush();
        let mut rx = b.subscribe();
        let before = b.sessions(None)[0].updated_at;

        // 첫 hook 전이면 tag로 찾는다. 바로 알린다.
        let s = b
            .rename(&tag.to_string(), Some("  로그인 고치기 "))
            .unwrap();
        assert_eq!(s.name.as_deref(), Some("로그인 고치기"));
        assert!(matches!(
            rx.try_recv(),
            Ok(BoardEvent::SessionUpserted { session }) if session.name.as_deref() == Some("로그인 고치기")
        ));
        // 목록 순서(updated_at)는 바꾸지 않는다.
        assert_eq!(b.sessions(None)[0].updated_at, before);

        // 이름은 id가 바뀌어도 따라간다.
        tagged(&b, HookKind::SessionStart, "claude-1", dir.path(), tag);
        assert_eq!(b.sessions(None)[0].name.as_deref(), Some("로그인 고치기"));

        // 비우면(공백만, null) 자동 이름.
        assert_eq!(b.rename("claude-1", Some("   ")).unwrap().name, None);
        b.rename("claude-1", Some("x")).unwrap();
        assert_eq!(b.rename("claude-1", None).unwrap().name, None);

        // 글자 수(바이트 아님) 상한, 제어 문자, 없는 세션.
        let max = "가".repeat(NAME_MAX_CHARS);
        assert_eq!(b.rename("claude-1", Some(&max)).unwrap().name, Some(max));
        let long = "가".repeat(NAME_MAX_CHARS + 1);
        assert_eq!(b.rename("claude-1", Some(&long)), Err(RenameError::TooLong));
        assert_eq!(
            b.rename("claude-1", Some("a\nb")),
            Err(RenameError::Invalid)
        );
        assert_eq!(b.rename("nope", Some("a")), Err(RenameError::NotFound));
    }

    /// 세션 그룹: 그 프로젝트 그룹으로만 옮기고, 이름은 그대로 두며, 그룹 풀기·등록 해제는 세션에서 지운다.
    #[test]
    fn session_groups_move_validate_and_clean_up() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        let other = dir.path().join("other");
        std::fs::create_dir_all(&proj).unwrap();
        std::fs::create_dir_all(&other).unwrap();
        let b = board(dir.path());
        let p = b.add_project(&proj).unwrap();
        let q = b.add_project(&other).unwrap();
        let g = b.create_group(&p.id, "대응").unwrap();
        let h = b.create_group(&q.id, "개발").unwrap();
        assert_eq!(b.projects()[0].groups, vec![g.clone()]);
        assert!(matches!(
            b.create_group(&p.id, "대응"),
            Err(BoardError::Group(GroupError::Duplicate))
        ));
        // 설정 파일에 남는다.
        let reloaded = board(dir.path());
        assert_eq!(reloaded.projects()[0].groups, vec![g.clone()]);

        hook(
            &b,
            HookKind::SessionStart,
            &payload("s1", &proj),
            Timestamp::now(),
        );
        hook(
            &b,
            HookKind::SessionStart,
            &payload("loose", dir.path()),
            Timestamp::now(),
        );
        b.flush();
        b.rename("s1", Some("로그인")).unwrap();
        let mut rx = b.subscribe();

        let s = b.set_group("s1", Some(&g.id)).unwrap();
        assert_eq!(s.group.as_deref(), Some(g.id.as_str()));
        assert_eq!(
            s.name.as_deref(),
            Some("로그인"),
            "그룹만 바꾸면 이름은 그대로"
        );
        assert!(matches!(
            rx.try_recv(),
            Ok(BoardEvent::SessionUpserted { .. })
        ));
        // 다른 프로젝트 그룹, 없는 그룹, 미분류 세션은 거절하고 아무것도 바꾸지 않는다.
        assert_eq!(
            b.set_group("s1", Some(&h.id)),
            Err(RenameError::UnknownGroup)
        );
        assert_eq!(
            b.set_group("loose", Some(&g.id)),
            Err(RenameError::UnknownGroup)
        );
        assert_eq!(
            b.update_session(
                "s1",
                SessionPatch {
                    name: Some(Some("새 이름".into())),
                    group: Some(Some("nope".into())),
                }
            ),
            Err(RenameError::UnknownGroup)
        );
        let now = b.sessions(Some(&p.id))[0].clone();
        assert_eq!(now.name.as_deref(), Some("로그인"));
        assert_eq!(now.group.as_deref(), Some(g.id.as_str()));
        // 이름만 바꾸면 그룹은 그대로.
        assert_eq!(
            b.rename("s1", None).unwrap().group.as_deref(),
            Some(g.id.as_str())
        );

        // 그룹 이름 바꾸기는 세션에 영향이 없다.
        assert_eq!(
            b.update_group(&p.id, &g.id, Some("CS"), None).unwrap().name,
            "CS"
        );
        assert!(matches!(
            b.update_group(&p.id, "nope", Some("x"), None),
            Err(BoardError::Group(GroupError::GroupNotFound))
        ));

        // 그룹 풀기: 세션은 "그룹 없음"이 되고 바로 알린다.
        while rx.try_recv().is_ok() {}
        b.delete_group(&p.id, &g.id).unwrap();
        assert!(matches!(
            rx.try_recv(),
            Ok(BoardEvent::SessionUpserted { session }) if session.id == "s1" && session.group.is_none()
        ));
        assert!(b.projects()[0].groups.is_empty());
        assert!(!b.has_group(&p.id, &g.id));

        // 등록 해제: 프로젝트 그룹과 세션의 그룹이 함께 사라진다.
        let g2 = b.create_group(&p.id, "다시").unwrap();
        b.set_group("s1", Some(&g2.id)).unwrap();
        assert!(b.remove_project(&p.id).unwrap());
        assert_eq!(
            b.sessions(None)
                .iter()
                .find(|s| s.id == "s1")
                .unwrap()
                .group,
            None
        );
        let text = std::fs::read_to_string(dir.path().join("config.toml")).unwrap();
        assert!(!text.contains("다시"));
    }

    #[test]
    fn first_tagged_hook_rekeys_owned_session() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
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

    /// pitwall이 띄우지 않은 세션의 hook(tag 없음, 모르는 tag)은 버린다: 카드도 상태도 없다 (DESIGN.md 2장).
    #[test]
    fn hooks_without_owned_session_are_dropped() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let mut rx = b.subscribe();
        let now = Timestamp::now();
        for kind in [
            HookKind::SessionStart,
            HookKind::UserPromptSubmit,
            HookKind::PreToolUse,
            HookKind::Notification,
            HookKind::Stop,
            HookKind::SessionEnd,
        ] {
            let p = payload("outside", dir.path());
            assert_eq!(b.handle_hook_tagged(kind, &p, None, now), None, "{kind:?}");
            assert_eq!(
                b.handle_hook_tagged(kind, &p, Some(Uuid::new_v4()), now),
                None,
                "{kind:?}"
            );
            assert_eq!(
                b.handle_hook_agent(kind, &p, None, Agent::Claude, now),
                None,
                "{kind:?}"
            );
        }
        assert!(b.sessions(None).is_empty());
        assert_eq!(b.flush(), 0);
        assert!(drain(&mut rx).is_empty());
        assert_eq!(b.owned_tag("outside"), None);
    }

    /// 권한 요청도 같다: 기다릴 핸들 없이 바로 터미널로(서버는 204).
    #[test]
    fn permission_request_without_owned_session_does_not_wait() {
        let dir = tempfile::tempdir().unwrap();
        let b = Arc::new(board(dir.path()));
        let mut p = payload("outside", dir.path());
        p.tool_name = Some("Bash".into());
        let now = Timestamp::now();
        assert!(b.request_permission(&p, None, now).is_none());
        assert!(
            b.request_permission(&p, Some(Uuid::new_v4()), now)
                .is_none()
        );
        assert!(b.sessions(None).is_empty());
        assert!(b.lock().waiters.is_empty());
    }

    /// 살아 있는 owned 탭 안의 하위 claude(물려받은 tag, 다른 id)는 탭을 가져가지 않고 카드도 만들지 않는다.
    #[test]
    fn nested_claude_with_inherited_tag_is_dropped() {
        let dir = tempfile::tempdir().unwrap();
        let b = Arc::new(board(dir.path()));
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        tagged(&b, HookKind::SessionStart, "outer", dir.path(), tag);
        tagged(&b, HookKind::UserPromptSubmit, "outer", dir.path(), tag);
        let before = session(&b, "outer");
        let now = Timestamp::now();
        for kind in [
            HookKind::SessionStart,
            HookKind::UserPromptSubmit,
            HookKind::Stop,
        ] {
            assert_eq!(
                b.handle_hook_tagged(kind, &payload("inner", dir.path()), Some(tag), now),
                None,
                "{kind:?}"
            );
        }
        let mut p = payload("inner", dir.path());
        p.tool_name = Some("Bash".into());
        assert!(b.request_permission(&p, Some(tag), now).is_none());
        let list = b.sessions(None);
        assert_eq!(list.len(), 1, "{list:?}");
        assert_eq!(b.session_id_for_tag(tag).as_deref(), Some("outer"));
        assert_eq!(session(&b, "outer").status, before.status);
        assert_eq!(session(&b, "outer").updated_at, before.updated_at);
    }

    #[test]
    fn clear_rebinds_tag_to_new_session_id() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        tagged(&b, HookKind::SessionStart, "first", dir.path(), tag);
        tagged(&b, HookKind::SessionEnd, "first", dir.path(), tag);
        tagged(&b, HookKind::SessionStart, "second", dir.path(), tag);
        let list = b.sessions(None);
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].id, "second");
        assert_eq!(list[0].status, Status::Starting);
        assert_eq!(list[0].origin, Origin::Owned { tag });
    }

    fn tagged_start(b: &Board, session: &str, cwd: &Path, tag: Uuid, source: &str) {
        let mut p = payload(session, cwd);
        p.source = Some(source.into());
        b.handle_hook_tagged(HookKind::SessionStart, &p, Some(tag), Timestamp::now());
    }

    /// `/clear`의 새 SessionStart가 앞 세션의 SessionEnd보다 먼저 와도 owned 카드가 따라간다 (DESIGN.md 4.5).
    #[test]
    fn clear_start_before_old_end_still_rebinds() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        tagged_start(&b, "first", dir.path(), tag, "startup");
        tagged(&b, HookKind::UserPromptSubmit, "first", dir.path(), tag);
        tagged(&b, HookKind::Stop, "first", dir.path(), tag);

        tagged_start(&b, "second", dir.path(), tag, "clear");
        tagged(&b, HookKind::SessionEnd, "first", dir.path(), tag);

        let list = b.sessions(None);
        assert_eq!(list.len(), 1, "{list:?}");
        assert_eq!(list[0].id, "second");
        assert_eq!(list[0].status, Status::Starting);
        assert_eq!(list[0].origin, Origin::Owned { tag });
        assert_eq!(b.session_id_for_tag(tag).as_deref(), Some("second"));
    }

    /// 순서대로 온 `/clear` 뒤에 옛 id의 hook이 늦게 와도 카드가 생기지 않는다.
    #[test]
    fn late_hook_for_old_id_after_rebind_is_dropped() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        tagged_start(&b, "first", dir.path(), tag, "startup");
        tagged(&b, HookKind::SessionEnd, "first", dir.path(), tag);
        tagged_start(&b, "second", dir.path(), tag, "clear");
        tagged(&b, HookKind::Stop, "first", dir.path(), tag);
        let list = b.sessions(None);
        assert_eq!(list.len(), 1, "{list:?}");
        assert_eq!(list[0].id, "second");
    }

    /// `/resume`으로 옛 id에 돌아오면(SessionStart) 버리지 않고 다시 묶는다.
    #[test]
    fn resume_back_to_old_id_rebinds() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        tagged_start(&b, "first", dir.path(), tag, "startup");
        tagged(&b, HookKind::SessionEnd, "first", dir.path(), tag);
        tagged_start(&b, "second", dir.path(), tag, "clear");
        tagged(&b, HookKind::SessionEnd, "second", dir.path(), tag);
        tagged_start(&b, "first", dir.path(), tag, "resume");
        let list = b.sessions(None);
        assert_eq!(list.len(), 1, "{list:?}");
        assert_eq!(list[0].id, "first");
        assert_eq!(list[0].status, Status::Starting);
        assert_eq!(list[0].origin, Origin::Owned { tag });
    }

    /// 대화 고르기(`claude --resume`, id 없이)가 고르기 전에 새 id로 `startup`을 보내도
    /// 고른 대화로 옮겨 간다.
    #[test]
    fn picker_resume_after_startup_rebinds_unprompted_session() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        tagged_start(&b, "fresh", dir.path(), tag, "startup");
        tagged_start(&b, "old", dir.path(), tag, "resume");
        let list = b.sessions(None);
        assert_eq!(list.len(), 1, "{list:?}");
        assert_eq!(list[0].id, "old");
        assert_eq!(list[0].origin, Origin::Owned { tag });
        // 옛 id의 늦은 hook은 버린다.
        tagged(&b, HookKind::SessionEnd, "fresh", dir.path(), tag);
        assert_eq!(b.sessions(None).len(), 1);
    }

    /// Codex `fork`(지난 대화에서 갈라짐)도 `resume`처럼 고른 대화로 옮겨 간다 (DESIGN.md 4.8).
    #[test]
    fn fork_session_start_rebinds_like_resume() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned_as(
            tag,
            dir.path().to_owned(),
            None,
            Agent::Codex,
            Timestamp::now(),
        );
        tagged_start(&b, "fresh", dir.path(), tag, "startup");
        tagged_start(&b, "forked", dir.path(), tag, "fork");
        let list = b.sessions(None);
        assert_eq!(list.len(), 1, "{list:?}");
        assert_eq!(list[0].id, "forked");
        assert_eq!(list[0].agent, Agent::Codex);
    }

    #[test]
    fn early_codex_end_does_not_claim_an_unbound_tab() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned_as(
            tag,
            dir.path().to_owned(),
            None,
            Agent::Codex,
            Timestamp::now(),
        );
        let old = payload("old", dir.path());
        assert_eq!(
            b.handle_hook_agent(
                HookKind::SessionEnd,
                &old,
                None,
                Agent::Codex,
                Timestamp::now()
            ),
            None
        );
        assert_eq!(b.session_id_for_tag(tag), Some(tag.to_string()));
        tagged_start(&b, "main", dir.path(), tag, "startup");
        assert_eq!(b.session_id_for_tag(tag).as_deref(), Some("main"));
        b.handle_hook_agent(
            HookKind::SessionEnd,
            &old,
            None,
            Agent::Codex,
            Timestamp::now(),
        );
        // 보드에 없는 대화의 끝은 카드를 만들지 않는다.
        assert!(b.sessions(None).iter().all(|s| s.id != "old"));
        b.stop("main", Timestamp::now()).unwrap();
        assert_eq!(session(&b, "main").status, Status::Stopped);
    }

    #[test]
    fn codex_switch_after_session_end_keeps_the_terminal() {
        for source in ["resume", "fork", "startup"] {
            let dir = tempfile::tempdir().unwrap();
            let b = board(dir.path());
            let tag = Uuid::new_v4();
            b.register_owned_as(
                tag,
                dir.path().to_owned(),
                None,
                Agent::Codex,
                Timestamp::now(),
            );
            tagged_start(&b, "first", dir.path(), tag, "startup");
            let mut first = payload("first", dir.path());
            first.prompt = Some("작업".into());
            b.handle_hook_tagged(
                HookKind::UserPromptSubmit,
                &first,
                Some(tag),
                Timestamp::now(),
            );
            tagged(&b, HookKind::SessionEnd, "first", dir.path(), tag);
            tagged_start(&b, "second", dir.path(), tag, source);
            assert_eq!(b.session_id_for_tag(tag).as_deref(), Some("second"));
            assert_eq!(session(&b, "second").status, Status::Starting);
            tagged(&b, HookKind::SessionEnd, "first", dir.path(), tag);
            tagged_start(&b, "other", dir.path(), tag, "startup");
            assert_eq!(b.session_id_for_tag(tag).as_deref(), Some("second"));
        }
    }

    #[test]
    fn late_start_cannot_revive_exited_claude_without_exit_code() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        terminal_start(&b, "first", dir.path(), tag, "startup");
        b.process_exited(tag, true, Timestamp::now());
        terminal_start(&b, "second", dir.path(), tag, "clear");
        assert_eq!(b.session_id_for_tag(tag).as_deref(), Some("first"));
        assert_eq!(session(&b, "first").status, Status::Ended);
    }

    #[test]
    fn review_target_is_ready_after_first_hook_until_a_menu_or_switch() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        assert!(!b.with_review_target(&tag.to_string(), tag, || true));
        terminal_start(&b, "first", dir.path(), tag, "startup");
        assert!(b.with_review_target("first", tag, || true));
        assert!(!b.with_review_target("first", tag, || false));
        terminal_start(&b, "second", dir.path(), tag, "clear");
        assert!(!b.with_review_target("first", tag, || true));
        tagged(&b, HookKind::PermissionRequest, "second", dir.path(), tag);
        assert!(!b.with_review_target("second", tag, || true));
    }

    #[test]
    fn late_start_cannot_revive_failed_claude() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        terminal_start(&b, "first", dir.path(), tag, "startup");
        b.process_exited_with_code(tag, false, Some(1), Timestamp::now());
        terminal_start(&b, "first", dir.path(), tag, "startup");
        let s = session(&b, "first");
        assert_eq!((s.status, s.exit_code), (Status::Failed, Some(1)));
    }

    #[tokio::test]
    async fn codex_end_clears_permission_without_a_decision() {
        let dir = tempfile::tempdir().unwrap();
        let b = Arc::new(board(dir.path()));
        let tag = Uuid::new_v4();
        b.register_owned_as(
            tag,
            dir.path().to_owned(),
            None,
            Agent::Codex,
            Timestamp::now(),
        );
        tagged_start(&b, "first", dir.path(), tag, "startup");
        let mut p = payload("first", dir.path());
        p.tool_name = Some("Bash".into());
        let wait = b
            .request_permission(&p, Some(tag), Timestamp::now())
            .unwrap();
        tagged(&b, HookKind::SessionEnd, "first", dir.path(), tag);
        assert_eq!(
            tokio::time::timeout(Duration::from_secs(2), wait.wait(LONG))
                .await
                .unwrap(),
            None
        );
        let s = session(&b, "first");
        assert_eq!(s.status, Status::Idle);
        assert_eq!(
            (
                s.conversation_ended,
                state::pending_request_id(&s).is_some()
            ),
            (true, false)
        );
    }

    #[test]
    fn mismatched_codex_tag_does_not_register_an_external_permission() {
        let dir = tempfile::tempdir().unwrap();
        let b = Arc::new(board(dir.path()));
        let tag = Uuid::new_v4();
        let mut outside = payload("outside", dir.path());
        outside.tool_name = Some("Bash".into());
        b.handle_hook_agent(
            HookKind::SessionStart,
            &outside,
            None,
            Agent::Claude,
            Timestamp::now(),
        );
        b.register_owned_as(
            tag,
            dir.path().to_owned(),
            None,
            Agent::Codex,
            Timestamp::now(),
        );
        tagged_start(&b, "inside", dir.path(), tag, "startup");
        tagged(&b, HookKind::UserPromptSubmit, "inside", dir.path(), tag);
        let wait = b.request_permission_agent(&outside, Some(tag), Agent::Codex, Timestamp::now());
        assert!(wait.is_none());
        assert_eq!(b.sessions(None).len(), 1);
        assert_eq!(session(&b, "inside").status, Status::Working);
    }

    #[test]
    fn mismatched_codex_tag_cannot_create_a_permission_request_on_another_tab() {
        let dir = tempfile::tempdir().unwrap();
        let b = Arc::new(board(dir.path()));
        let a = Uuid::new_v4();
        let z = Uuid::new_v4();
        for (tag, id) in [(a, "a"), (z, "z")] {
            b.register_owned_as(
                tag,
                dir.path().to_owned(),
                None,
                Agent::Codex,
                Timestamp::now(),
            );
            tagged_start(&b, id, dir.path(), tag, "startup");
            tagged(&b, HookKind::UserPromptSubmit, id, dir.path(), tag);
        }
        let mut p = payload("a", dir.path());
        p.tool_name = Some("Bash".into());
        let wait = b.request_permission(&p, Some(z), Timestamp::now());
        let s = session(&b, "a");
        assert_eq!((wait.is_some(), s.status), (false, Status::Working));
        assert_eq!(session(&b, "z").status, Status::Working);
    }

    #[test]
    fn external_permission_does_not_carry_over_to_resumed_tab() {
        let dir = tempfile::tempdir().unwrap();
        let b = Arc::new(board(dir.path()));
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        terminal_start(&b, "first", dir.path(), tag, "startup");
        let mut other = payload("second", dir.path());
        other.tool_name = Some("Bash".into());
        assert!(
            b.request_permission(&other, None, Timestamp::now())
                .is_none()
        );
        terminal_start(&b, "second", dir.path(), tag, "resume");
        assert!(state::pending_request_id(&session(&b, "second")).is_none());
        assert_eq!(b.expire_waiting_permissions(Timestamp::now(), |_| false), 0);
    }

    #[test]
    fn codex_late_start_cannot_revive_a_dead_terminal() {
        for stopped in [true, false] {
            let dir = tempfile::tempdir().unwrap();
            let b = board(dir.path());
            let tag = Uuid::new_v4();
            b.register_owned_as(
                tag,
                dir.path().to_owned(),
                None,
                Agent::Codex,
                Timestamp::now(),
            );
            tagged_start(&b, "first", dir.path(), tag, "startup");
            if stopped {
                b.stop("first", Timestamp::now()).unwrap();
            }
            b.process_exited(tag, false, Timestamp::now());
            tagged_start(&b, "first", dir.path(), tag, "startup");
            tagged_start(&b, "second", dir.path(), tag, "resume");
            assert_eq!(b.session_id_for_tag(tag).as_deref(), Some("first"));
            assert_eq!(
                session(&b, "first").status,
                if stopped {
                    Status::Stopped
                } else {
                    Status::Failed
                }
            );
        }
    }

    #[test]
    fn codex_continued_input_cancels_switch_and_exit_keeps_resume_available() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned_as(
            tag,
            dir.path().to_owned(),
            None,
            Agent::Codex,
            Timestamp::now(),
        );
        tagged_start(&b, "main", dir.path(), tag, "startup");
        tagged(&b, HookKind::SessionEnd, "main", dir.path(), tag);
        let mut p = payload("main", dir.path());
        p.prompt = Some("계속".into());
        b.handle_hook_tagged(HookKind::UserPromptSubmit, &p, Some(tag), Timestamp::now());
        tagged_start(&b, "other", dir.path(), tag, "resume");
        assert_eq!(b.session_id_for_tag(tag).as_deref(), Some("main"));
        assert_eq!(b.live_owned_tag("main"), Some(tag));
        b.process_exited(tag, true, Timestamp::now());
        assert_eq!(b.live_owned_tag("main"), None);
        let new_tag = Uuid::new_v4();
        b.register_owned_as(
            new_tag,
            dir.path().to_owned(),
            None,
            Agent::Codex,
            Timestamp::now(),
        );
        tagged_start(&b, "main", dir.path(), new_tag, "resume");
        assert_eq!(b.live_owned_tag("main"), Some(new_tag));
    }

    #[test]
    fn owned_codex_waits_for_process_exit() {
        for (idle, success) in [(false, false), (true, true)] {
            let dir = tempfile::tempdir().unwrap();
            let b = board(dir.path());
            let tag = Uuid::new_v4();
            b.register_owned_as(
                tag,
                dir.path().to_owned(),
                None,
                Agent::Codex,
                Timestamp::now(),
            );
            tagged_start(&b, "main", dir.path(), tag, "startup");
            tagged(&b, HookKind::UserPromptSubmit, "main", dir.path(), tag);
            if idle {
                tagged(&b, HookKind::Stop, "main", dir.path(), tag);
            }
            let expected = if idle { Status::Idle } else { Status::Working };
            assert_eq!(session(&b, "main").status, expected);
            b.handle_hook_agent(
                HookKind::SessionEnd,
                &payload("main", dir.path()),
                None,
                Agent::Codex,
                Timestamp::now(),
            );
            assert_eq!(session(&b, "main").status, expected);
            b.handle_tag_only(HookKind::SessionEnd, tag, Timestamp::now());
            assert_eq!(session(&b, "main").status, expected);
            tagged(&b, HookKind::UserPromptSubmit, "main", dir.path(), tag);
            assert_eq!(session(&b, "main").status, Status::Working);
            b.process_exited(tag, success, Timestamp::now());
            assert_eq!(
                session(&b, "main").status,
                if success {
                    Status::Ended
                } else {
                    Status::Failed
                }
            );
        }
    }

    #[test]
    fn secondary_codex_hooks_do_not_create_external_cards() {
        let dir = tempfile::tempdir().unwrap();
        let b = Arc::new(board(dir.path()));
        let tag = Uuid::new_v4();
        b.register_owned_as(
            tag,
            dir.path().to_owned(),
            None,
            Agent::Codex,
            Timestamp::now(),
        );
        tagged_start(&b, "main", dir.path(), tag, "startup");
        let mut main = payload("main", dir.path());
        main.prompt = Some("작업".into());
        b.handle_hook_agent(
            HookKind::UserPromptSubmit,
            &main,
            Some(tag),
            Agent::Codex,
            Timestamp::now(),
        );
        let before = session(&b, "main");
        let mut other = payload("old", dir.path());
        other.source = Some("resume".into());
        other.tool_name = Some("Bash".into());
        for kind in [
            HookKind::SessionStart,
            HookKind::PreToolUse,
            HookKind::PermissionRequest,
            HookKind::Stop,
        ] {
            assert_eq!(
                b.handle_hook_agent(kind, &other, Some(tag), Agent::Codex, Timestamp::now()),
                None
            );
        }
        assert!(
            b.request_permission(&other, Some(tag), Timestamp::now())
                .is_none()
        );
        assert_eq!(b.sessions(None).len(), 1);
        assert_eq!(session(&b, "main").updated_at, before.updated_at);
        assert!(
            b.request_permission(&main, Some(tag), Timestamp::now())
                .is_some()
        );
    }

    /// Codex는 hook에 tag 환경 변수를 넘기지 않는다. tag 없는 Codex hook은 같은 폴더의
    /// 아직 안 묶인 owned Codex 세션이 하나뿐이면 그 세션에 붙는다.
    #[test]
    fn untagged_codex_permission_waits_on_single_unbound_owned_codex() {
        let dir = tempfile::tempdir().unwrap();
        let b = Arc::new(board(dir.path()));
        let tag = Uuid::new_v4();
        b.register_owned_as(
            tag,
            dir.path().to_owned(),
            None,
            Agent::Codex,
            Timestamp::now(),
        );
        // 아직 묶이지 않은 Codex 탭의 첫 권한 요청도 그 탭에서 기다린다 (DESIGN.md 4.8).
        let wait = b.request_permission_agent(
            &payload("cx", dir.path()),
            None,
            Agent::Codex,
            Timestamp::now(),
        );
        assert!(wait.is_some());
        assert_eq!(session(&b, "cx").origin.tag(), tag);
        assert_eq!(session(&b, "cx").status, Status::NeedsPermission);
        // Claude는 짐작하지 않는다: tag 없으면 버린다.
        let claude = b.request_permission_agent(
            &payload("cl", dir.path()),
            None,
            Agent::Claude,
            Timestamp::now(),
        );
        assert!(claude.is_none());
    }

    #[test]
    fn untagged_codex_hook_binds_single_unbound_owned_codex() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned_as(
            tag,
            dir.path().to_owned(),
            None,
            Agent::Codex,
            Timestamp::now(),
        );
        let id = b.handle_hook_agent(
            HookKind::SessionStart,
            &payload("cx", dir.path()),
            None,
            Agent::Codex,
            Timestamp::now(),
        );
        assert_eq!(id.as_deref(), Some("cx"));
        let all = b.sessions(None);
        assert_eq!(all.len(), 1);
        assert_eq!(all[0].origin.tag(), tag);
        // 묶인 뒤 같은 폴더에서 따로 켠 Codex는 버린다.
        let other = b.handle_hook_agent(
            HookKind::SessionStart,
            &payload("other", dir.path()),
            None,
            Agent::Codex,
            Timestamp::now(),
        );
        assert_eq!(other, None);
        assert_eq!(b.sessions(None).len(), 1);
    }

    #[test]
    fn codex_resume_takes_priority_over_unbound_tab_even_before_old_card_is_removed() {
        for old_card in [false, true] {
            let dir = tempfile::tempdir().unwrap();
            let b = board(dir.path());
            let cwd = dir.path().to_owned();
            if old_card {
                let old = Uuid::new_v4();
                b.register_owned_as(old, cwd.clone(), None, Agent::Codex, Timestamp::now());
                tagged_start(&b, "wanted", &cwd, old, "startup");
                b.process_exited(old, false, Timestamp::now());
            }
            let tag = Uuid::new_v4();
            let other = Uuid::new_v4();
            b.register_owned_with(
                None,
                tag,
                cwd.clone(),
                None,
                None,
                Agent::Codex,
                Timestamp::now(),
                Some("wanted"),
            )
            .unwrap();
            b.register_owned_as(other, cwd.clone(), None, Agent::Codex, Timestamp::now());
            let mut p = payload("wanted", &cwd);
            p.source = Some("resume".into());
            b.handle_hook_agent(
                HookKind::SessionStart,
                &p,
                None,
                Agent::Codex,
                Timestamp::now(),
            );
            assert_eq!(
                b.session_id_for_tag(tag).as_deref(),
                Some("wanted"),
                "old_card={old_card}"
            );
            assert_eq!(b.session_id_for_tag(other), Some(other.to_string()));
        }
    }

    /// 후보가 둘이면 어느 쪽인지 모르니 붙이지 않고 버린다. Claude hook도 짐작하지 않는다.
    #[test]
    fn untagged_hook_does_not_guess_when_ambiguous_or_claude() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let t1 = Uuid::new_v4();
        b.register_owned_as(
            t1,
            dir.path().to_owned(),
            None,
            Agent::Codex,
            Timestamp::now(),
        );
        b.register_owned(
            Uuid::new_v4(),
            dir.path().to_owned(),
            None,
            Timestamp::now(),
        );
        let cl = b.handle_hook_agent(
            HookKind::SessionStart,
            &payload("cl", dir.path()),
            None,
            Agent::Claude,
            Timestamp::now(),
        );
        assert_eq!(cl, None);
        b.register_owned_as(
            Uuid::new_v4(),
            dir.path().to_owned(),
            None,
            Agent::Codex,
            Timestamp::now(),
        );
        let cx = b.handle_hook_agent(
            HookKind::SessionStart,
            &payload("cx", dir.path()),
            None,
            Agent::Codex,
            Timestamp::now(),
        );
        assert_eq!(cx, None);
        // 어느 탭도 묶이지 않았다.
        assert!(
            b.sessions(None)
                .iter()
                .all(|s| s.id == s.origin.tag().to_string())
        );
    }

    /// 본문 없이 tag만 온 hook(한글 프롬프트에서 Codex가 빈 본문을 보냈다)은 그 owned 세션에 이벤트만 반영한다.
    #[test]
    fn tag_only_hook_updates_owned_session() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned_as(
            tag,
            dir.path().to_owned(),
            None,
            Agent::Codex,
            Timestamp::now(),
        );
        tagged_start(&b, "c1", dir.path(), tag, "startup");
        assert_eq!(
            b.handle_tag_only(HookKind::UserPromptSubmit, tag, Timestamp::now())
                .as_deref(),
            Some("c1")
        );
        assert_eq!(b.sessions(None)[0].status, Status::Working);
        assert_eq!(
            b.handle_tag_only(HookKind::UserPromptSubmit, Uuid::new_v4(), Timestamp::now()),
            None
        );
    }

    /// 고른 대화가 보드에 다른 탭의 끝난 세션으로 있으면 그 카드를 빼고 이 탭이 그 id를 가진다.
    #[test]
    fn picker_resume_replaces_ended_session_with_same_id() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        hook(
            &b,
            HookKind::SessionStart,
            &payload("old", dir.path()),
            Timestamp::now(),
        );
        hook(
            &b,
            HookKind::SessionEnd,
            &payload("old", dir.path()),
            Timestamp::now(),
        );
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        let mut rx = b.subscribe();
        tagged_start(&b, "old", dir.path(), tag, "resume");
        let list = b.sessions(None);
        assert_eq!(list.len(), 1, "{list:?}");
        assert_eq!(list[0].id, "old");
        assert_eq!(list[0].origin, Origin::Owned { tag });
        assert_eq!(list[0].status, Status::Starting);
        // 앱이 옛 카드를 지우고 새 카드를 받는 순서: removed(old) → removed(tag) → upserted(old).
        let mut seen = Vec::new();
        while let Ok(e) = rx.try_recv() {
            match e {
                BoardEvent::SessionRemoved { session_id } => seen.push(format!("-{session_id}")),
                BoardEvent::SessionUpserted { session } => seen.push(format!("+{}", session.id)),
                _ => {}
            }
        }
        assert_eq!(
            seen,
            vec!["-old".to_owned(), format!("-{tag}"), "+old".to_owned()]
        );
    }

    /// 고른 대화가 살아 있는 다른 세션이면 건드리지 않는다.
    #[test]
    fn picker_resume_leaves_live_session_alone() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        hook(
            &b,
            HookKind::SessionStart,
            &payload("old", dir.path()),
            Timestamp::now(),
        );
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        tagged_start(&b, "old", dir.path(), tag, "resume");
        assert_ne!(session(&b, "old").origin, Origin::Owned { tag });
        assert_eq!(b.session_id_for_tag(tag), Some(tag.to_string()));
    }

    /// 상태 줄은 아직 묶이지 않은 탭만 묶는다. 묶인 탭, 다른 대화를 여는 중인 탭은 그대로다.
    #[test]
    fn statusline_binds_only_an_unbound_tab() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let now = Timestamp::now();
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, now);
        assert!(b.bind_from_statusline("first", tag, now));
        assert_eq!(b.session_id_for_tag(tag).as_deref(), Some("first"));
        assert!(!b.bind_from_statusline("inner", tag, now));
        assert_eq!(b.session_id_for_tag(tag).as_deref(), Some("first"));
        // 늦게 온 진짜 SessionStart는 같은 대화라 그대로 받는다.
        tagged_start(&b, "first", dir.path(), tag, "startup");
        assert_eq!(b.sessions(None).len(), 1);

        let resuming = Uuid::new_v4();
        b.register_owned_with(
            None,
            resuming,
            dir.path().to_owned(),
            None,
            None,
            Agent::Claude,
            now,
            Some("old"),
        );
        assert!(!b.bind_from_statusline("other", resuming, now));
        assert!(b.bind_from_statusline("old", resuming, now));
        assert!(!b.bind_from_statusline("x", Uuid::new_v4(), now));
    }

    /// 하위 claude가 물려받은 tag로 `startup`·`resume`하면 살아 있는 owned 세션을 가져가지 않고 버린다.
    /// 하위 claude는 지시를 받은 세션 안에서만 생긴다.
    #[test]
    fn nested_start_without_clear_is_dropped() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        tagged_start(&b, "outer", dir.path(), tag, "startup");
        tagged(&b, HookKind::UserPromptSubmit, "outer", dir.path(), tag);
        tagged_start(&b, "inner", dir.path(), tag, "startup");
        tagged_start(&b, "inner2", dir.path(), tag, "resume");
        assert_eq!(b.session_id_for_tag(tag).as_deref(), Some("outer"));
        assert_eq!(b.sessions(None).len(), 1);
    }

    fn terminal_start(b: &Board, session: &str, cwd: &Path, tag: Uuid, source: &str) {
        let mut p = payload(session, cwd);
        p.source = Some(source.into());
        b.handle_terminal_hook(HookKind::SessionStart, &p, tag, Timestamp::now());
    }

    fn terminal_event(b: &Board, kind: HookKind, session: &str, cwd: &Path, tag: Uuid) {
        b.handle_terminal_hook(kind, &payload(session, cwd), tag, Timestamp::now());
    }

    fn terminal_end(b: &Board, session: &str, cwd: &Path, tag: Uuid, reason: &str) {
        let mut p = payload(session, cwd);
        p.reason = Some(reason.into());
        b.handle_terminal_hook(HookKind::SessionEnd, &p, tag, Timestamp::now());
    }

    /// 세션 안에서 세션 hook 파일로 띄운 claude(`--settings session-hooks.json`)는 tag를 물려받는다.
    /// 그 `startup`이 탭을 가져가거나 그 끝이 탭을 끝내면 안 된다 (DESIGN.md 4.5).
    #[test]
    fn nested_claude_with_session_hooks_does_not_take_the_tab() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        // SessionStart가 사라져 첫 지시로 묶인 탭도 같다.
        terminal_event(&b, HookKind::UserPromptSubmit, "outer", dir.path(), tag);
        terminal_start(&b, "inner", dir.path(), tag, "startup");
        assert_eq!(b.session_id_for_tag(tag).as_deref(), Some("outer"));
        terminal_end(&b, "inner", dir.path(), tag, "other");
        assert_eq!(session(&b, "outer").status, Status::Working);
        terminal_event(&b, HookKind::Stop, "outer", dir.path(), tag);
        assert_eq!(session(&b, "outer").status, Status::Idle);
        assert_eq!(b.sessions(None).len(), 1);
    }

    /// 세션 안에서 띄운 claude가 `resume`으로 탭을 가져갔다 끝나도, 원래 claude의 다음 hook이 탭을 되찾는다.
    #[test]
    fn live_claude_takes_the_tab_back_after_a_nested_resume_ends() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        terminal_start(&b, "outer", dir.path(), tag, "startup");
        terminal_event(&b, HookKind::UserPromptSubmit, "outer", dir.path(), tag);
        terminal_start(&b, "inner", dir.path(), tag, "resume");
        terminal_end(&b, "inner", dir.path(), tag, "other");
        terminal_event(&b, HookKind::PostToolUse, "outer", dir.path(), tag);
        assert_eq!(b.session_id_for_tag(tag).as_deref(), Some("outer"));
        assert_eq!(session(&b, "outer").status, Status::Working);

        // 프로세스가 끝난 탭은 늦은 hook으로 되살리지 않는다.
        b.process_exited(tag, true, Timestamp::now());
        terminal_event(&b, HookKind::PostToolUse, "inner", dir.path(), tag);
        assert_eq!(b.session_id_for_tag(tag).as_deref(), Some("outer"));
        assert_eq!(session(&b, "outer").status, Status::Ended);
    }

    /// `/clear`·`/resume`의 `SessionEnd`는 대화만 끝낸다. 새 `SessionStart`가 사라져도 탭은 살아 있고,
    /// 새 대화의 첫 hook이 탭을 옮긴다 (DESIGN.md 4.5).
    #[test]
    fn conversation_switch_end_keeps_the_tab_alive_without_a_start() {
        for reason in ["clear", "resume"] {
            let dir = tempfile::tempdir().unwrap();
            let b = board(dir.path());
            let tag = Uuid::new_v4();
            b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
            terminal_start(&b, "first", dir.path(), tag, "startup");
            terminal_event(&b, HookKind::UserPromptSubmit, "first", dir.path(), tag);
            terminal_event(&b, HookKind::Stop, "first", dir.path(), tag);
            terminal_end(&b, "first", dir.path(), tag, reason);
            assert_eq!(session(&b, "first").status, Status::Idle, "{reason}");
            terminal_event(&b, HookKind::UserPromptSubmit, "second", dir.path(), tag);
            assert_eq!(b.session_id_for_tag(tag).as_deref(), Some("second"));
            assert_eq!(session(&b, "second").status, Status::Working, "{reason}");
            // 진짜 종료는 그대로 끝난다.
            terminal_end(&b, "second", dir.path(), tag, "prompt_input_exit");
            assert_eq!(session(&b, "second").status, Status::Ended, "{reason}");
        }
    }

    /// 세션 hook(그 터미널의 claude)에서 온 시작은 지시를 받은 뒤의 `/resume`·fork여도 탭이 따라간다.
    /// 터미널이 세션의 기준이다(herdr·orca와 같다, DESIGN.md 4.5).
    #[test]
    fn terminal_resume_after_prompt_follows_new_id() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        terminal_start(&b, "first", dir.path(), tag, "startup");
        tagged(&b, HookKind::UserPromptSubmit, "first", dir.path(), tag);
        terminal_start(&b, "second", dir.path(), tag, "resume");
        let list = b.sessions(None);
        assert_eq!(list.len(), 1, "{list:?}");
        assert_eq!(list[0].id, "second");
        assert_eq!(list[0].origin, Origin::Owned { tag });
        // 옛 id의 늦은 hook은 버린다.
        tagged(&b, HookKind::Stop, "first", dir.path(), tag);
        assert_eq!(b.sessions(None).len(), 1);

        terminal_start(&b, "third", dir.path(), tag, "fork");
        assert_eq!(b.session_id_for_tag(tag).as_deref(), Some("third"));
        assert_eq!(b.sessions(None).len(), 1);
    }

    /// hook 순서는 보장되지 않는다: 새 id의 지시가 `SessionStart`보다 먼저 오면 그 지시는 버리고,
    /// 시작이 오면 탭이 그 id로 옮겨 간다.
    #[test]
    fn terminal_resume_absorbs_early_event_for_new_id() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        terminal_start(&b, "first", dir.path(), tag, "startup");
        tagged(&b, HookKind::UserPromptSubmit, "first", dir.path(), tag);
        let mut p = payload("second", dir.path());
        p.prompt = Some("다음".into());
        let early = b.handle_terminal_hook(HookKind::UserPromptSubmit, &p, tag, Timestamp::now());
        assert_eq!(early, None);
        assert_eq!(b.sessions(None).len(), 1);
        terminal_start(&b, "second", dir.path(), tag, "resume");
        let list = b.sessions(None);
        assert_eq!(list.len(), 1, "{list:?}");
        assert_eq!(list[0].id, "second");
        assert_eq!(list[0].origin, Origin::Owned { tag });
    }

    /// 보드에 없는 대화의 `SessionEnd`(지운 뒤 늦게 온 것, Codex가 30분 뒤 보내는 것)는 끝난 카드를 새로 만들지 않는다.
    #[test]
    fn end_for_unknown_session_does_not_create_a_card() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let now = Timestamp::now();
        hook(
            &b,
            HookKind::SessionStart,
            &payload("gone", dir.path()),
            now,
        );
        hook(&b, HookKind::SessionEnd, &payload("gone", dir.path()), now);
        b.dismiss("gone").unwrap();
        hook(&b, HookKind::SessionEnd, &payload("gone", dir.path()), now);
        hook(&b, HookKind::SessionEnd, &payload("never", dir.path()), now);
        assert!(b.sessions(None).is_empty(), "{:?}", b.sessions(None));
    }

    /// 다른 살아 있는 owned 탭의 대화는 가져가지 않는다.
    #[test]
    fn terminal_resume_leaves_other_live_owned_tab_alone() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let other = Uuid::new_v4();
        b.register_owned(other, dir.path().to_owned(), None, Timestamp::now());
        terminal_start(&b, "theirs", dir.path(), other, "startup");
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        terminal_start(&b, "mine", dir.path(), tag, "startup");
        terminal_start(&b, "theirs", dir.path(), tag, "resume");
        assert_eq!(b.session_id_for_tag(other).as_deref(), Some("theirs"));
        assert_eq!(b.session_id_for_tag(tag).as_deref(), Some("mine"));
    }

    #[test]
    fn stop_live_sessions_only() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let now = Timestamp::now();
        hook(&b, HookKind::SessionStart, &payload("obs", dir.path()), now);
        hook(&b, HookKind::SessionEnd, &payload("obs", dir.path()), now);
        // 막 끝난 세션의 중지는 오류가 아니다(누르는 사이 끝날 수 있다). 상태는 그대로.
        assert!(b.stop("obs", now).is_ok());
        assert_eq!(session(&b, "obs").status, Status::Ended);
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
        let now = Timestamp::now();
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
                .find(|s| s.origin.tag() == t)
                .unwrap()
                .status
        };
        assert_eq!(status(ok), Status::Ended);
        assert_eq!(status(bad), Status::Failed);
    }

    // ---- 끝난 세션 지우기 (DESIGN.md 6.1 DELETE /api/sessions/:id) ----

    #[test]
    fn dismiss_removes_terminal_sessions_and_announces_it() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let now = Timestamp::now();
        // ended (hook), failed/stopped (owned)
        hook(
            &b,
            HookKind::SessionStart,
            &payload("ended", dir.path()),
            now,
        );
        hook(&b, HookKind::SessionEnd, &payload("ended", dir.path()), now);
        let failed = Uuid::new_v4();
        b.register_owned(failed, dir.path().to_owned(), None, now);
        b.process_exited(failed, false, now);
        let stopped = Uuid::new_v4();
        b.register_owned(stopped, dir.path().to_owned(), None, now);
        b.stop(&stopped.to_string(), now).unwrap();
        b.flush();
        let mut rx = b.subscribe();

        for id in ["ended".to_owned(), failed.to_string(), stopped.to_string()] {
            assert_eq!(b.dismiss(&id), Ok(()), "{id}");
            assert_eq!(
                drain(&mut rx),
                vec![BoardEvent::SessionRemoved {
                    session_id: id.clone()
                }],
                "{id}"
            );
        }
        assert!(b.sessions(None).is_empty());
        assert_eq!(b.flush(), 0, "지운 세션의 upsert가 뒤늦게 나가지 않는다");
    }

    #[test]
    fn dismiss_rejects_live_sessions() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let now = Timestamp::now();
        let cases = [
            (HookKind::SessionStart, Status::Starting),
            (HookKind::UserPromptSubmit, Status::Working),
            (HookKind::PermissionRequest, Status::NeedsPermission),
            (HookKind::Stop, Status::Idle),
        ];
        for (kind, status) in cases {
            let id = format!("{status:?}");
            hook(&b, kind, &payload(&id, dir.path()), now);
            assert_eq!(session(&b, &id).status, status);
        }
        let mut p = payload("NeedsInput", dir.path());
        p.notification_type = Some("elicitation_dialog".into());
        hook(&b, HookKind::Notification, &p, now);
        assert_eq!(session(&b, "NeedsInput").status, Status::NeedsInput);
        b.flush();
        let mut rx = b.subscribe();

        for s in b.sessions(None) {
            assert_eq!(b.dismiss(&s.id), Err(DismissError::NotTerminal), "{}", s.id);
        }
        assert_eq!(b.sessions(None).len(), 5);
        assert!(drain(&mut rx).is_empty());
    }

    /// 오래 조용해도 끝나기 전에는 지울 수 없다(PTY가 살아 있다).
    #[test]
    fn live_owned_session_still_cannot_be_dismissed() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let tag = Uuid::new_v4();
        let then = Timestamp::now() - jiff::SignedDuration::from_hours(2);
        b.register_owned(tag, dir.path().to_owned(), None, then);
        assert_eq!(b.dismiss(&tag.to_string()), Err(DismissError::NotTerminal));
    }

    #[test]
    fn dismiss_unknown_session_is_not_found() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        assert_eq!(b.dismiss("nope"), Err(DismissError::NotFound));
    }

    /// 지운 뒤 같은 session_id를 새로 띄운 owned 세션이 쓰면(이어서 하기) 다시 보드에 오른다.
    #[test]
    fn hook_after_dismiss_registers_again() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let now = Timestamp::now();
        hook(&b, HookKind::SessionStart, &payload("s1", dir.path()), now);
        hook(&b, HookKind::SessionEnd, &payload("s1", dir.path()), now);
        b.dismiss("s1").unwrap();
        hook(&b, HookKind::SessionStart, &payload("s1", dir.path()), now);
        assert_eq!(session(&b, "s1").status, Status::Starting);
    }

    /// #72: 중지하고 지운 owned 세션의 늦은 hook은 세션을 새로 만들지 않는다.
    #[test]
    fn tagged_hook_after_owned_dismiss_is_dropped() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let now = Timestamp::now();
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, now);
        tagged(&b, HookKind::SessionStart, "c1", dir.path(), tag);
        b.stop("c1", now).unwrap();
        b.dismiss("c1").unwrap();

        for kind in [HookKind::Stop, HookKind::Notification, HookKind::SessionEnd] {
            tagged(&b, kind, "c1", dir.path(), tag);
        }
        // /clear처럼 새 session_id로 와도 지운 tag면 버린다.
        tagged(&b, HookKind::SessionStart, "c2", dir.path(), tag);
        assert!(b.sessions(None).is_empty(), "{:?}", b.sessions(None));
    }

    // ---- 권한 대기 (DESIGN.md 4.4, 10장: 응답, 타임아웃, 중복 응답, 터미널에서 먼저 답한 경우) ----

    use crate::permission::{Decision, PermissionWait, Resolution};
    use std::sync::Arc;
    use std::time::Duration;

    const SHORT: Duration = Duration::from_millis(50);
    const LONG: Duration = Duration::from_secs(10);

    fn arc_board(dir: &Path) -> Arc<Board> {
        Arc::new(board(dir))
    }

    fn perm_payload(session: &str, cwd: &Path) -> HookPayload {
        let mut p = payload(session, cwd);
        p.tool_name = Some("Bash".into());
        p.tool_input = Some(serde_json::json!({"command": "rm -rf build"}));
        p
    }

    /// [`hook`]처럼 보드에 없는 세션이면 owned 세션을 먼저 등록하고 그 tag로 권한을 묻는다.
    fn request(b: &Arc<Board>, p: &HookPayload, now: Timestamp) -> Option<PermissionWait> {
        let tag = b.owned_tag(&p.session_id).unwrap_or_else(|| {
            let tag = Uuid::new_v4();
            let cwd = p.cwd.clone().unwrap_or_else(|| PathBuf::from("."));
            b.register_owned(tag, cwd, None, now);
            tag
        });
        b.request_permission(p, Some(tag), now)
    }

    fn ask(b: &Arc<Board>, session: &str, cwd: &Path) -> PermissionWait {
        request(b, &perm_payload(session, cwd), Timestamp::now())
            .expect("session_id가 있으면 대기가 생긴다")
    }

    fn session(b: &Board, id: &str) -> Session {
        b.sessions(None).into_iter().find(|s| s.id == id).unwrap()
    }

    fn drain(rx: &mut tokio::sync::broadcast::Receiver<BoardEvent>) -> Vec<BoardEvent> {
        std::iter::from_fn(|| rx.try_recv().ok()).collect()
    }

    fn resolutions(events: &[BoardEvent]) -> Vec<Resolution> {
        events
            .iter()
            .filter_map(|e| match e {
                BoardEvent::RequestResolved { resolution, .. } => Some(*resolution),
                _ => None,
            })
            .collect()
    }

    #[tokio::test]
    async fn request_sets_pending_with_id_and_announces_it() {
        let dir = tempfile::tempdir().unwrap();
        let b = arc_board(dir.path());
        hook(
            &b,
            HookKind::SessionStart,
            &payload("s1", dir.path()),
            Timestamp::now(),
        );
        let mut rx = b.subscribe();
        let wait = ask(&b, "s1", dir.path());
        let s = session(&b, "s1");
        assert_eq!(s.status, Status::NeedsPermission);
        assert_eq!(
            s.pending,
            Some(PendingRequest::Permission {
                request_id: Some(wait.request_id()),
                tool_name: "Bash".into(),
                summary: "Bash: rm -rf build".into(),
                agent_id: None,
            })
        );
        assert_eq!(
            drain(&mut rx),
            vec![BoardEvent::RequestCreated {
                session_id: "s1".into(),
                request_id: wait.request_id(),
                tool_name: "Bash".into(),
                summary: "Bash: rm -rf build".into(),
            }]
        );
    }

    #[tokio::test]
    async fn allow_from_board_reaches_waiter_once() {
        let dir = tempfile::tempdir().unwrap();
        let b = arc_board(dir.path());
        let wait = ask(&b, "s1", dir.path());
        let id = wait.request_id();
        let mut rx = b.subscribe();
        let waiting = tokio::spawn(wait.wait(LONG));

        assert_eq!(
            b.respond("s1", id, Decision::Allow, Timestamp::now()),
            Ok(())
        );
        assert_eq!(waiting.await.unwrap(), Some(Decision::Allow));
        let s = session(&b, "s1");
        assert_eq!(s.status, Status::Working, "응답 직후 working");
        assert_eq!(s.pending, None);
        assert_eq!(resolutions(&drain(&mut rx)), vec![Resolution::Allow]);

        // 중복 응답은 404 (결정은 한 번만 전달된다).
        assert_eq!(
            b.respond("s1", id, Decision::Allow, Timestamp::now()),
            Err(RespondError::NotFound)
        );
        assert!(resolutions(&drain(&mut rx)).is_empty());
    }

    #[tokio::test]
    async fn deny_with_message_reaches_waiter() {
        let dir = tempfile::tempdir().unwrap();
        let b = arc_board(dir.path());
        let wait = ask(&b, "s1", dir.path());
        let id = wait.request_id();
        let waiting = tokio::spawn(wait.wait(LONG));
        let deny = Decision::Deny {
            message: Some("no".into()),
        };
        assert_eq!(b.respond("s1", id, deny.clone(), Timestamp::now()), Ok(()));
        assert_eq!(waiting.await.unwrap(), Some(deny));
    }

    /// 가장 중요한 규칙: 아무도 답하지 않으면 결정이 없다. 대신 허용하지 않는다.
    #[tokio::test]
    async fn timeout_yields_no_decision_and_hands_over_to_terminal() {
        let dir = tempfile::tempdir().unwrap();
        let b = arc_board(dir.path());
        let wait = ask(&b, "s1", dir.path());
        let id = wait.request_id();
        let mut rx = b.subscribe();

        assert_eq!(wait.wait(SHORT).await, None);

        let s = session(&b, "s1");
        assert_eq!(s.status, Status::NeedsPermission, "터미널이 계속 묻는다");
        assert!(matches!(
            s.pending,
            Some(PendingRequest::Permission {
                request_id: None,
                ..
            })
        ));
        assert_eq!(resolutions(&drain(&mut rx)), vec![Resolution::TimedOut]);
        // 늦은 응답은 404.
        assert_eq!(
            b.respond("s1", id, Decision::Allow, Timestamp::now()),
            Err(RespondError::NotFound)
        );
    }

    /// hook 연결이 끊겨 기다리던 쪽이 사라져도 만료된다.
    #[tokio::test]
    async fn dropped_wait_expires_request() {
        let dir = tempfile::tempdir().unwrap();
        let b = arc_board(dir.path());
        let wait = ask(&b, "s1", dir.path());
        let id = wait.request_id();
        drop(wait);
        assert_eq!(state::pending_request_id(&session(&b, "s1")), None);
        assert_eq!(
            b.respond("s1", id, Decision::Allow, Timestamp::now()),
            Err(RespondError::NotFound)
        );
    }

    /// 같은 세션의 다른(하위) 에이전트 도구 이벤트는 대기 중인 권한 요청을 정리하지 않는다.
    #[tokio::test]
    async fn other_agent_tool_hooks_keep_waiter() {
        let dir = tempfile::tempdir().unwrap();
        let b = arc_board(dir.path());
        let wait = ask(&b, "s1", dir.path());
        let id = wait.request_id();
        let mut rx = b.subscribe();
        let mut sub = payload("s1", dir.path());
        sub.agent_id = Some("agent-b".into());
        sub.tool_name = Some("Read".into());
        hook(&b, HookKind::PreToolUse, &sub, Timestamp::now());
        hook(&b, HookKind::PostToolUse, &sub, Timestamp::now());
        let s = session(&b, "s1");
        assert_eq!(s.status, Status::NeedsPermission);
        assert_eq!(state::pending_request_id(&s), Some(id));
        assert!(resolutions(&drain(&mut rx)).is_empty());
        assert_eq!(
            b.respond("s1", id, Decision::Allow, Timestamp::now()),
            Ok(())
        );
        assert_eq!(wait.wait(LONG).await, Some(Decision::Allow));
    }

    /// 터미널에서 먼저 답한 경우: 이후 hook이 대기를 정리하고 기다리던 쪽은 결정 없이 끝난다.
    #[tokio::test]
    async fn terminal_answer_cancels_waiter() {
        for kind in [
            HookKind::PostToolUse,
            HookKind::UserPromptSubmit,
            HookKind::Stop,
        ] {
            let dir = tempfile::tempdir().unwrap();
            let b = arc_board(dir.path());
            let wait = ask(&b, "s1", dir.path());
            let id = wait.request_id();
            let mut rx = b.subscribe();
            // 도구 이벤트는 요청 1초 뒤여야 터미널 응답으로 본다(state.rs `LATE_TOOL_EVENT`).
            let later = Timestamp::now() + state::LATE_TOOL_EVENT;
            hook(&b, kind, &payload("s1", dir.path()), later);

            // 긴 타임아웃이어도 바로 끝난다.
            let got = tokio::time::timeout(Duration::from_secs(5), wait.wait(LONG))
                .await
                .expect("정리되면 바로 끝나야 한다");
            assert_eq!(got, None, "{kind:?}");
            assert_eq!(session(&b, "s1").pending, None, "{kind:?}");
            assert_eq!(
                resolutions(&drain(&mut rx)),
                vec![Resolution::Cleared],
                "{kind:?}"
            );
            assert_eq!(
                b.respond("s1", id, Decision::Allow, Timestamp::now()),
                Err(RespondError::NotFound),
                "{kind:?}"
            );
        }
    }

    #[tokio::test]
    async fn newer_request_in_same_session_supersedes_older() {
        let dir = tempfile::tempdir().unwrap();
        let b = arc_board(dir.path());
        let first = ask(&b, "s1", dir.path());
        let first_id = first.request_id();
        let second = ask(&b, "s1", dir.path());
        assert_eq!(first.wait(LONG).await, None);
        assert_eq!(
            b.respond("s1", first_id, Decision::Allow, Timestamp::now()),
            Err(RespondError::NotFound)
        );
        let id = second.request_id();
        let waiting = tokio::spawn(second.wait(LONG));
        assert_eq!(
            b.respond("s1", id, Decision::Allow, Timestamp::now()),
            Ok(())
        );
        assert_eq!(waiting.await.unwrap(), Some(Decision::Allow));
    }

    /// UI가 모두 떠나면 기다리던 요청은 결정 없이 끝나고 터미널로 넘어간다.
    #[tokio::test]
    async fn expiring_waiting_permissions_hands_over_to_terminal() {
        let dir = tempfile::tempdir().unwrap();
        let b = arc_board(dir.path());
        let w1 = ask(&b, "s1", dir.path());
        let w2 = ask(&b, "s2", dir.path());
        let mut rx = b.subscribe();

        assert_eq!(b.expire_waiting_permissions(Timestamp::now(), |_| false), 2);
        assert_eq!(w1.wait(LONG).await, None);
        assert_eq!(w2.wait(LONG).await, None);
        for id in ["s1", "s2"] {
            let s = session(&b, id);
            assert_eq!(s.status, Status::NeedsPermission);
            assert_eq!(state::pending_request_id(&s), None);
        }
        assert_eq!(
            resolutions(&drain(&mut rx)),
            vec![Resolution::TimedOut, Resolution::TimedOut]
        );
        assert_eq!(b.expire_waiting_permissions(Timestamp::now(), |_| false), 0);
    }

    /// 리더가 답할 요청(`keep`)은 UI가 떠나도 남는다.
    #[tokio::test]
    async fn expiring_keeps_requests_the_leader_can_answer() {
        let dir = tempfile::tempdir().unwrap();
        let b = arc_board(dir.path());
        let w1 = ask(&b, "s1", dir.path());
        let w2 = ask(&b, "s2", dir.path());
        let keep = w2.request_id();
        assert_eq!(
            b.expire_waiting_permissions(Timestamp::now(), |id| id == keep),
            1
        );
        assert_eq!(w1.wait(LONG).await, None);
        assert_eq!(state::pending_request_id(&session(&b, "s2")), Some(keep));
        drop(w2);
    }

    fn prompt_payload(session: &str, cwd: &Path) -> HookPayload {
        let mut p = payload(session, cwd);
        p.notification_type = Some("permission_prompt".into());
        p.message = Some("Claude needs your permission".into());
        p
    }

    /// 허용을 보냈는데 터미널이 다시 물으면(`requiresUserInteraction`) 터미널 대기로 두고,
    /// MCP 도구면 다음 요청부터 보드에서 기다리지 않는다 (DESIGN.md 4.4).
    #[tokio::test]
    async fn ignored_answer_moves_mcp_tool_to_terminal() {
        let dir = tempfile::tempdir().unwrap();
        let b = arc_board(dir.path());
        let mut mcp = perm_payload("s1", dir.path());
        mcp.tool_name = Some("mcp__m365__read_resource".into());

        let wait = request(&b, &mcp, Timestamp::now()).expect("처음에는 보드에서 기다린다");
        b.respond("s1", wait.request_id(), Decision::Allow, Timestamp::now())
            .unwrap();
        assert_eq!(wait.wait(LONG).await, Some(Decision::Allow));
        hook(
            &b,
            HookKind::Notification,
            &prompt_payload("s1", dir.path()),
            Timestamp::now(),
        );
        let s = session(&b, "s1");
        assert_eq!(s.status, Status::NeedsPermission);
        assert!(matches!(
            &s.pending,
            Some(PendingRequest::Permission { request_id: None, tool_name, .. })
                if tool_name == "mcp__m365__read_resource"
        ));

        // 같은 도구의 다음 요청: 대기 없이 터미널로. 세션은 터미널에서 답할 대기를 보인다.
        hook(
            &b,
            HookKind::PostToolUse,
            &payload("s1", dir.path()),
            Timestamp::now(),
        );
        assert!(request(&b, &mcp, Timestamp::now()).is_none());
        let s = session(&b, "s1");
        assert_eq!(s.status, Status::NeedsPermission);
        assert_eq!(state::pending_request_id(&s), None);

        // 다른 세션도 같다. MCP가 아닌 도구는 입력에 따라 다르므로 기억하지 않는다.
        mcp.session_id = "s2".into();
        assert!(request(&b, &mcp, Timestamp::now()).is_none());
        let bash = ask(&b, "s3", dir.path());
        b.respond("s3", bash.request_id(), Decision::Allow, Timestamp::now())
            .unwrap();
        hook(
            &b,
            HookKind::Notification,
            &prompt_payload("s3", dir.path()),
            Timestamp::now(),
        );
        assert!(request(&b, &perm_payload("s4", dir.path()), Timestamp::now()).is_some());
    }

    #[tokio::test]
    async fn respond_requires_matching_session_and_request() {
        let dir = tempfile::tempdir().unwrap();
        let b = arc_board(dir.path());
        let wait = ask(&b, "s1", dir.path());
        let _other = ask(&b, "s2", dir.path());
        let id = wait.request_id();
        let now = Timestamp::now();
        assert_eq!(
            b.respond("nope", id, Decision::Allow, now),
            Err(RespondError::NotFound)
        );
        assert_eq!(
            b.respond("s2", id, Decision::Allow, now),
            Err(RespondError::NotFound),
            "다른 세션의 요청에는 답할 수 없다"
        );
        assert_eq!(
            b.respond("s1", Uuid::new_v4(), Decision::Allow, now),
            Err(RespondError::NotFound)
        );
        assert_eq!(session(&b, "s1").status, Status::NeedsPermission);
    }

    #[tokio::test]
    async fn stopping_owned_session_cancels_waiter() {
        let dir = tempfile::tempdir().unwrap();
        let b = arc_board(dir.path());
        let tag = Uuid::new_v4();
        b.register_owned(tag, dir.path().to_owned(), None, Timestamp::now());
        let wait = b
            .request_permission(
                &perm_payload("claude-1", dir.path()),
                Some(tag),
                Timestamp::now(),
            )
            .unwrap();
        b.stop("claude-1", Timestamp::now()).unwrap();
        assert_eq!(wait.wait(LONG).await, None);
    }

    #[tokio::test]
    async fn ended_session_cannot_be_asked() {
        let dir = tempfile::tempdir().unwrap();
        let b = arc_board(dir.path());
        for kind in [HookKind::SessionStart, HookKind::SessionEnd] {
            hook(&b, kind, &payload("s1", dir.path()), Timestamp::now());
        }
        let wait = ask(&b, "s1", dir.path());
        assert_eq!(wait.wait(LONG).await, None);
        assert_eq!(session(&b, "s1").status, Status::Ended);
    }

    #[test]
    fn empty_session_id_has_nothing_to_wait_for() {
        let dir = tempfile::tempdir().unwrap();
        let b = arc_board(dir.path());
        assert!(
            b.request_permission(&HookPayload::default(), None, Timestamp::now())
                .is_none()
        );
    }

    // ---- git은 보드 잠금 밖에서 (Windows에서 git 한 번이 50~150ms, hook 전송 타임아웃 1초) ----

    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::mpsc;

    /// 켜져 있으면 git 질의가 불릴 때 이름을 알리고, 풀어 줄 때까지 멈춘다.
    struct Gate {
        armed: AtomicBool,
        entered: Mutex<mpsc::Sender<&'static str>>,
        release: Mutex<mpsc::Receiver<()>>,
        worktrees: Mutex<Vec<PathBuf>>,
    }

    impl Gate {
        fn pass(&self, name: &'static str) {
            if self.armed.load(Ordering::SeqCst) {
                self.entered.lock().unwrap().send(name).unwrap();
                self.release.lock().unwrap().recv().unwrap();
            }
        }
    }

    struct Gated {
        board: Arc<Board>,
        gate: Arc<Gate>,
        entered: mpsc::Receiver<&'static str>,
        release: mpsc::Sender<()>,
    }

    fn gated_board(dir: &Path) -> Gated {
        let (entered_tx, entered) = mpsc::channel();
        let (release, release_rx) = mpsc::channel();
        let gate = Arc::new(Gate {
            armed: AtomicBool::new(false),
            entered: Mutex::new(entered_tx),
            release: Mutex::new(release_rx),
            worktrees: Mutex::new(Vec::new()),
        });
        let g = gate.clone();
        let git = Git {
            worktree_paths: Box::new(move |_| {
                g.pass("worktrees");
                g.worktrees.lock().unwrap().clone()
            }),
        };
        let board = Arc::new(Board::load_with(dir.join("config.toml"), git).unwrap());
        Gated {
            board,
            gate,
            entered,
            release,
        }
    }

    impl Gated {
        /// `op`을 돌리면서 git 질의가 멈춰 있는 동안 보드 잠금이 비어 있는지 본다. 불린 git 질의 이름을 돌려준다.
        fn run(&self, op: impl FnOnce(&Board) + Send + 'static) -> Vec<&'static str> {
            self.gate.armed.store(true, Ordering::SeqCst);
            let board = self.board.clone();
            let done = self.gate.entered.lock().unwrap().clone();
            let worker = std::thread::spawn(move || {
                op(&board);
                done.send("done").unwrap();
            });
            let mut called = Vec::new();
            let mut held = Vec::new();
            loop {
                let name = self.entered.recv_timeout(LONG).expect("op이 끝나야 한다");
                if name == "done" {
                    break;
                }
                called.push(name);
                // 다른 스레드가 보드를 읽을 수 있어야 한다 (잠금을 쥔 채 git을 돌면 여기서 막힌다).
                let (tx, rx) = mpsc::channel();
                let board = self.board.clone();
                std::thread::spawn(move || {
                    board.sessions(None);
                    let _ = tx.send(());
                });
                if rx.recv_timeout(Duration::from_secs(2)).is_err() {
                    held.push(name);
                }
                self.release.send(()).unwrap();
            }
            worker.join().unwrap();
            self.gate.armed.store(false, Ordering::SeqCst);
            assert!(held.is_empty(), "잠금을 쥔 채 git을 불렀다: {held:?}");
            called
        }
    }

    /// 어느 프로젝트에도 안 맞는 cwd는 worktree 목록을 다시 읽어 새 worktree를 찾는다 (동작은 그대로).
    #[test]
    fn unmatched_cwd_refreshes_worktrees_outside_the_lock() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        let wt = dir.path().join("app-feat");
        std::fs::create_dir_all(&proj).unwrap();
        std::fs::create_dir_all(&wt).unwrap();
        let g = gated_board(dir.path());
        let p = g.board.add_project(&proj).unwrap();
        // 프로젝트 등록 뒤에 worktree를 만들었다.
        g.gate.worktrees.lock().unwrap().push(wt.clone());
        link_to(&wt, &proj);

        let cwd = wt.clone();
        let called = g.run(move |b| {
            b.project_roots_for([cwd.as_path()]);
        });
        assert_eq!(called, vec!["worktrees"]);
        assert_eq!(project_of(&g.board, &wt).as_deref(), Some(p.id.as_str()));

        // 프로젝트가 없으면 다시 읽지 않는다 (예전과 같다).
        let other = tempfile::tempdir().unwrap();
        let g = gated_board(other.path());
        let cwd = other.path().to_owned();
        let called = g.run(move |b| {
            b.project_roots_for([cwd.as_path()]);
        });
        assert!(called.is_empty(), "{called:?}");
    }

    /// `dir`을 `main` 저장소의 연결된 worktree처럼 보이게 한다 (`.git` 파일).
    fn link_to(dir: &Path, main: &Path) {
        let name = dir.file_name().unwrap().to_string_lossy().into_owned();
        let gitdir = main.join(".git").join("worktrees").join(name);
        std::fs::write(
            dir.join(".git"),
            format!(
                "gitdir: {}
",
                gitdir.display()
            ),
        )
        .unwrap();
    }

    /// 프로젝트·worktree가 아닌 폴더의 새 세션은 git worktree 목록을 다시 읽지 않는다 (S5:
    /// 새 세션마다 모든 프로젝트에 git을 띄웠다). 다른 저장소의 메인 폴더도 같다.
    #[test]
    fn unrelated_cwd_does_not_refresh_worktrees() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        let plain = dir.path().join("notes");
        let other = dir.path().join("other-repo");
        for p in [&proj, &plain, &other] {
            std::fs::create_dir_all(p).unwrap();
        }
        std::fs::create_dir_all(other.join(".git")).unwrap();
        let g = gated_board(dir.path());
        g.board.add_project(&proj).unwrap();
        for (id, cwd) in [("plain", plain), ("other", other.join("src"))] {
            let called = g.run(move |b| {
                b.project_roots_for([cwd.as_path()]);
            });
            assert!(called.is_empty(), "{id}: {called:?}");
        }
    }

    /// 보드가 들고 있는 목록으로 `cwd`가 붙는 프로젝트.
    fn project_of(b: &Board, cwd: &Path) -> Option<String> {
        match_project(cwd, &b.lock().roots).map(|p| p.id.clone())
    }

    /// 새 worktree 폴더 하나를 맞춰 볼 때: git 질의 이름과 붙은 프로젝트.
    fn start_in(g: &Gated, cwd: &Path) -> (Vec<&'static str>, Option<String>) {
        let dir = cwd.to_owned();
        let called = g.run(move |b| {
            b.project_roots_for([dir.as_path()]);
        });
        (called, project_of(&g.board, cwd))
    }

    /// 프로젝트를 정션(별칭) 경로로 등록해도 `.git` 파일의 실제 경로와 맞춰 그 프로젝트만 읽는다.
    #[test]
    fn worktree_of_project_registered_through_a_link_refreshes_that_project() {
        let dir = tempfile::tempdir().unwrap();
        let real = dir.path().join("real");
        let proj = real.join("app");
        let wt = dir.path().join("app-feat");
        std::fs::create_dir_all(&proj).unwrap();
        std::fs::create_dir_all(&wt).unwrap();
        let alias = dir.path().join("alias");
        crate::paths::make_link(&real, &alias);
        let g = gated_board(dir.path());
        let p = g.board.add_project(&alias.join("app")).unwrap();
        g.gate.worktrees.lock().unwrap().push(wt.clone());
        link_to(&wt, &crate::paths::normalize(&proj));
        let (called, project) = start_in(&g, &wt);
        assert_eq!(called, vec!["worktrees"]);
        assert_eq!(project.as_deref(), Some(p.id.as_str()));
    }

    /// `--separate-git-dir` 저장소: 메인 폴더의 `.git`도 파일이고 worktree의 gitdir은 그 저장소 폴더 아래다.
    /// 메인 폴더를 몰라도 프로젝트의 `.git` 파일이 같은 저장소를 가리키면 그 프로젝트만 읽는다.
    #[test]
    fn worktree_of_separate_git_dir_project_refreshes_that_project() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        let sep = dir.path().join("store").join("app.git");
        let wt = dir.path().join("app-feat");
        for p in [&proj, &sep, &wt] {
            std::fs::create_dir_all(p).unwrap();
        }
        std::fs::write(
            proj.join(".git"),
            format!(
                "gitdir: {}
",
                sep.display()
            ),
        )
        .unwrap();
        let gitdir = sep.join("worktrees").join("app-feat");
        std::fs::write(
            wt.join(".git"),
            format!(
                "gitdir: {}
",
                gitdir.display()
            ),
        )
        .unwrap();
        let g = gated_board(dir.path());
        let p = g.board.add_project(&proj).unwrap();
        g.gate.worktrees.lock().unwrap().push(wt.clone());
        let (called, project) = start_in(&g, &wt);
        assert_eq!(called, vec!["worktrees"]);
        assert_eq!(project.as_deref(), Some(p.id.as_str()));
    }

    /// 등록 안 된 저장소의 worktree(알 수 없음)는 모든 프로젝트를 다시 읽되, [`ROOTS_TTL`] 안에는 한 번만.
    #[test]
    fn unknown_worktree_refreshes_all_at_most_once_per_ttl() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        let (x, y) = (dir.path().join("x-wt"), dir.path().join("y-wt"));
        for p in [&proj, &x, &y] {
            std::fs::create_dir_all(p).unwrap();
        }
        link_to(&x, &dir.path().join("x"));
        link_to(&y, &dir.path().join("y"));
        let g = gated_board(dir.path());
        g.board.add_project(&proj).unwrap();
        // 등록 때 읽었으니 아직 새것이다.
        let cwd = x.clone();
        let called = g.run(move |b| {
            b.project_roots_for([cwd.as_path()]);
        });
        assert!(called.is_empty(), "{called:?}");
        // 오래되면 다시 읽는다. 그 뒤 곧바로 온 것은 다시 읽지 않는다.
        g.board.lock().roots_at = None;
        let cwd = x.clone();
        let called = g.run(move |b| {
            b.project_roots_for([cwd.as_path()]);
        });
        assert_eq!(called, vec!["worktrees"]);
        let cwd = y.clone();
        let called = g.run(move |b| {
            b.project_roots_for([cwd.as_path()]);
        });
        assert!(called.is_empty(), "{called:?}");
    }

    #[test]
    fn register_owned_and_add_project_refresh_outside_the_lock() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        let wt = dir.path().join("app-feat");
        std::fs::create_dir_all(&proj).unwrap();
        std::fs::create_dir_all(&wt).unwrap();
        let g = gated_board(dir.path());

        let path = proj.clone();
        let called = g.run(move |b| {
            b.add_project(&path).unwrap();
        });
        assert_eq!(called, vec!["worktrees"]);

        g.gate.worktrees.lock().unwrap().push(wt.clone());
        let tag = Uuid::new_v4();
        let workspace = wt.clone();
        let called = g.run(move |b| {
            b.register_owned(tag, workspace, None, Timestamp::now());
        });
        assert_eq!(called, vec!["worktrees"]);
        let s = g.board.sessions(None).pop().unwrap();
        assert_eq!(s.origin, Origin::Owned { tag });
        assert!(s.project_id.is_some());

        // 프로젝트를 아는 등록도 git을 잠금 밖에서 부른다.
        let wt2 = dir.path().join("app-two");
        std::fs::create_dir_all(&wt2).unwrap();
        g.gate.worktrees.lock().unwrap().push(wt2.clone());
        let id = s.project_id.clone().unwrap();
        let called = g.run(move |b| {
            b.register_owned_in(
                &id,
                Uuid::new_v4(),
                wt2,
                None,
                None,
                Agent::Claude,
                Timestamp::now(),
            )
            .unwrap();
        });
        assert_eq!(called, vec!["worktrees"]);
    }

    /// 세션을 띄울 때는 그 프로젝트의 worktree 목록만 다시 읽는다 (다른 프로젝트의 git은 부르지 않는다).
    #[test]
    fn register_owned_in_refreshes_only_that_project() {
        let dir = tempfile::tempdir().unwrap();
        let (a, b) = (dir.path().join("a"), dir.path().join("b"));
        let wt = dir.path().join("a-feat");
        for p in [&a, &b, &wt] {
            std::fs::create_dir_all(p).unwrap();
        }
        let calls: Arc<Mutex<HashMap<PathBuf, usize>>> = Arc::default();
        let new_worktrees: Arc<Mutex<Vec<PathBuf>>> = Arc::default();
        let (c, w) = (calls.clone(), new_worktrees.clone());
        let a_key = crate::paths::normalize(&a);
        let git = Git {
            worktree_paths: Box::new(move |p| {
                *c.lock().unwrap().entry(p.to_owned()).or_default() += 1;
                if crate::paths::normalize(p) == a_key {
                    w.lock().unwrap().clone()
                } else {
                    Vec::new()
                }
            }),
        };
        let board = Board::load_with(dir.path().join("config.toml"), git).unwrap();
        let pa = board.add_project(&a).unwrap();
        let pb = board.add_project(&b).unwrap();
        // 프로젝트 등록 뒤에 a의 worktree를 만들었다.
        new_worktrees.lock().unwrap().push(wt.clone());
        calls.lock().unwrap().clear();

        let tag = Uuid::new_v4();
        let s = board
            .register_owned_in(
                &pa.id,
                tag,
                wt.clone(),
                None,
                None,
                Agent::Claude,
                Timestamp::now(),
            )
            .unwrap();
        assert_eq!(s.project_id.as_deref(), Some(pa.id.as_str()));
        let calls = calls.lock().unwrap().clone();
        assert_eq!(calls.get(&pa.path), Some(&1), "{calls:?}");
        assert_eq!(calls.get(&pb.path), None, "{calls:?}");
        assert_eq!(calls.len(), 1, "{calls:?}");
        // 다른 프로젝트의 목록은 그대로 남는다.
        let inner = board.lock();
        assert!(inner.roots.iter().any(|r| r.project.id == pb.id));
        assert_eq!(inner.roots.len(), 2);
    }

    /// 프로젝트가 여럿이면 worktree 목록을 함께 읽는다: 걸린 시간은 합이 아니라 가장 느린 하나쯤이다.
    #[test]
    fn roots_for_reads_projects_in_parallel() {
        const DELAY: Duration = Duration::from_millis(200);
        let git = Git {
            worktree_paths: Box::new(|p| {
                std::thread::sleep(DELAY);
                vec![p.join("wt")]
            }),
        };
        let projects: Vec<Project> = (0..ROOTS_PARALLEL)
            .map(|i| Project::new(format!("p{i}"), PathBuf::from(format!("/x/p{i}"))))
            .collect();
        let started = std::time::Instant::now();
        let roots = git.roots_for(projects.clone());
        let took = started.elapsed();
        assert!(took < DELAY * 3, "차례로 읽었다: {took:?} (하나 {DELAY:?})");
        // 순서와 내용은 그대로다.
        assert_eq!(roots.len(), projects.len());
        for (r, p) in roots.iter().zip(&projects) {
            assert_eq!(r.project, *p);
            assert_eq!(r.roots, vec![p.path.join("wt"), p.path.clone()]);
        }
    }

    /// `project(id)`는 등록·해제를 바로 따른다 (만들어 둔 목록이 설정과 어긋나지 않는다).
    #[test]
    fn project_lookup_follows_add_and_remove() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        std::fs::create_dir_all(&proj).unwrap();
        let b = board(dir.path());
        let p = b.add_project(&proj).unwrap();
        assert_eq!(b.project(&p.id), Some(p.clone()));
        assert_eq!(b.project("nope"), None);
        assert_eq!(board(dir.path()).project(&p.id), Some(p.clone()));
        b.remove_project(&p.id).unwrap();
        assert_eq!(b.project(&p.id), None);
    }

    #[test]
    fn broken_config_starts_with_defaults() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("config.toml"), "projects = 3").unwrap();
        let b = board(dir.path());
        assert!(b.projects().is_empty());
        assert_eq!(
            b.config_backup(),
            Some(dir.path().join("config.toml.bak").as_path())
        );
        assert_eq!(board(dir.path()).config_backup(), None);
    }

    #[test]
    fn projects_persist_in_config() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        std::fs::create_dir_all(&proj).unwrap();
        board(dir.path()).add_project(&proj).unwrap();
        assert_eq!(board(dir.path()).projects().len(), 1);
    }

    // ---- 설정 저장(fsync)은 보드 잠금 밖에서, 저장끼리는 차례로 ----

    #[test]
    fn config_save_runs_outside_the_lock_and_edits_stay_ordered() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        std::fs::create_dir_all(&proj).unwrap();
        let mut b = board(dir.path());
        let pid = b.add_project(&proj).unwrap().id;

        // 저장이 불리면 저장할 그룹 이름을 알리고, 풀어 줄 때까지 멈춘다.
        let (entered_tx, entered) = mpsc::channel::<Vec<String>>();
        let (release, release_rx) = mpsc::channel::<()>();
        let (entered_tx, release_rx) = (Mutex::new(entered_tx), Mutex::new(release_rx));
        let gate_pid = pid.clone();
        b.save = Box::new(move |config, path| {
            let names = config
                .groups(&gate_pid)
                .iter()
                .map(|g| g.name.clone())
                .collect();
            entered_tx.lock().unwrap().send(names).unwrap();
            release_rx.lock().unwrap().recv().unwrap();
            config.save(path)
        });
        let b = Arc::new(b);

        let spawn_create = |name: &'static str| {
            let (b, pid) = (b.clone(), pid.clone());
            std::thread::spawn(move || b.create_group(&pid, name).unwrap())
        };
        let first = spawn_create("a");
        assert_eq!(entered.recv_timeout(LONG).unwrap(), vec!["a"]);

        // 저장이 멈춰 있어도 보드는 읽힌다 (키 입력의 owned_tag, hook 수신이 같은 잠금을 쓴다).
        let (tx, rx) = mpsc::channel();
        let reader = b.clone();
        std::thread::spawn(move || {
            reader.owned_tag("none");
            reader.sessions(None);
            let _ = tx.send(());
        });
        rx.recv_timeout(Duration::from_secs(2))
            .expect("설정 저장 중에 보드 잠금을 쥐고 있다");

        // 두 번째 편집은 첫 저장이 끝날 때까지 저장에 들어가지 않는다.
        let second = spawn_create("b");
        assert!(
            entered.recv_timeout(Duration::from_millis(300)).is_err(),
            "앞 저장이 끝나기 전에 다음 저장이 시작됐다"
        );
        release.send(()).unwrap();
        first.join().unwrap();
        // 두 번째는 첫 편집을 포함한 설정을 저장한다.
        assert_eq!(entered.recv_timeout(LONG).unwrap(), vec!["a", "b"]);
        release.send(()).unwrap();
        second.join().unwrap();

        let names = |groups: &[SessionGroup]| -> Vec<String> {
            groups.iter().map(|g| g.name.clone()).collect()
        };
        let on_disk = Config::load(&dir.path().join("config.toml")).unwrap();
        assert_eq!(names(on_disk.groups(&pid)), vec!["a", "b"]);
        let summary = b
            .projects()
            .into_iter()
            .find(|p| p.project.id == pid)
            .unwrap();
        assert_eq!(names(&summary.groups), vec!["a", "b"]);
    }

    #[test]
    fn failed_config_save_leaves_memory_unchanged() {
        let dir = tempfile::tempdir().unwrap();
        let proj = dir.path().join("app");
        std::fs::create_dir_all(&proj).unwrap();
        let mut b = board(dir.path());
        let pid = b.add_project(&proj).unwrap().id;
        b.save = Box::new(|_, path| {
            Err(ConfigError::Io {
                path: path.to_owned(),
                source: std::io::Error::other("disk full"),
            })
        });
        assert!(b.create_group(&pid, "a").is_err());
        assert!(b.remove_project(&pid).is_err());
        let summary = &b.projects()[0];
        assert_eq!(summary.project.id, pid);
        assert!(summary.groups.is_empty());
    }

    // ---- 팀 (DESIGN.md 4.9) ----

    #[test]
    fn set_team_names_unique_in_team_and_publishes_only_on_change() {
        let dir = tempfile::tempdir().unwrap();
        let b = board(dir.path());
        let (t1, t2) = (Uuid::new_v4(), Uuid::new_v4());
        b.register_owned(t1, dir.path().to_owned(), None, Timestamp::now());
        b.register_owned(t2, dir.path().to_owned(), None, Timestamp::now());
        b.flush();
        let mut rx = b.subscribe();
        let s1 = b.set_team(t1, Some("team1")).unwrap();
        let s2 = b.set_team(t2, Some("team1")).unwrap();
        assert_eq!(s1.team.as_deref(), Some("team1"));
        assert!(s1.name.is_some() && s2.name.is_some());
        assert_ne!(s1.name, s2.name);
        assert_eq!(s1.status, Status::Starting);
        assert_eq!(drain(&mut rx).len(), 2);
        // 같은 팀으로 다시: 아무것도 안 바뀌어 알리지 않는다.
        assert_eq!(b.set_team(t1, Some("team1")).unwrap(), s1);
        assert!(drain(&mut rx).is_empty());
        let out = b.set_team(t1, None).unwrap();
        assert_eq!(out.team, None);
        assert_eq!(out.name, s1.name, "이름은 남긴다");
        assert_eq!(drain(&mut rx).len(), 1);
        assert!(b.set_team(Uuid::new_v4(), Some("x")).is_none());
        let v = serde_json::to_value(&out).unwrap();
        assert_eq!(v["team"], serde_json::Value::Null);
    }
}
