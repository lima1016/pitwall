//! 세션 복원 (DESIGN.md 5장 `sessions.json`, 6.1 세션 복원 API, M6.3).
//! owned 세션의 위치와 Claude `session_id`만 기록해 두고, 서버를 다시 켠 뒤
//! 같은 폴더에서 `claude --resume <session_id>`로 이어서 띄운다.
//! 프롬프트·출력·도구 입력은 기록하지 않는다.

use std::collections::HashSet;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};
use std::time::Duration;

use jiff::Timestamp;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::agent::Agent;
use crate::events::BoardEvent;
use crate::git;
use crate::launch::{LaunchError, Launcher, is_cmd_special};
use crate::paths;
use crate::project::ProjectId;
use crate::session::registry::{Board, RenameError, SessionPatch};
use crate::session::{Session, Status};

mod codex_history;
mod history;
mod transcript;

pub use history::HistoryEntry;

#[cfg(test)]
mod tests;

/// `pitwall_home()` 안의 파일 이름.
pub const FILE_NAME: &str = "sessions.json";
/// 남기는 기록 수 상한. 넘으면 `last_at`이 오래된 것부터 버린다.
pub const MAX_RECORDS: usize = 50;
const VERSION: u64 = 1;
const MAX_ID_LEN: usize = 128;

/// 기본 위치: `pitwall_home()/sessions.json` (`PITWALL_HOME`을 따른다).
pub fn default_path() -> PathBuf {
    paths::pitwall_home().join(FILE_NAME)
}

/// `claude --resume`에 넘겨도 안전한 id인가.
/// 1~128자, ASCII 영문·숫자·`-`·`_`, 첫 글자는 영문·숫자(플래그로 읽히지 않게).
pub fn is_safe_session_id(id: &str) -> bool {
    let mut chars = id.chars();
    let Some(first) = chars.next() else {
        return false;
    };
    id.len() <= MAX_ID_LEN
        && first.is_ascii_alphanumeric()
        && chars.all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
}

/// API와 같은 상태 이름 (DESIGN.md 2.1).
pub fn status_name(status: Status) -> &'static str {
    match status {
        Status::Starting => "starting",
        Status::Working => "working",
        Status::NeedsPermission => "needs_permission",
        Status::NeedsInput => "needs_input",
        Status::Idle => "idle",
        Status::Ended => "ended",
        Status::Failed => "failed",
        Status::Stopped => "stopped",
    }
}

fn is_terminal_name(name: &str) -> bool {
    matches!(name, "ended" | "failed" | "stopped")
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum LocationKind {
    /// 작업 폴더가 프로젝트 루트.
    MainFolder,
    Worktree,
}

/// `sessions.json`의 기록 하나. 프롬프트·출력·도구 입력은 넣지 않는다.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SessionRecord {
    /// owned 세션 tag. 기록의 키.
    pub tag: Uuid,
    /// hook이 준 Claude `session_id`. 아직 묶이지 않았으면 None.
    #[serde(default)]
    pub session_id: Option<String>,
    #[serde(default)]
    pub project_id: Option<ProjectId>,
    pub workspace: PathBuf,
    pub location: LocationKind,
    #[serde(default)]
    pub branch: Option<String>,
    pub started_at: Timestamp,
    pub last_at: Timestamp,
    pub last_status: String,
    /// [이어서 하기]로 띄운 세션이면 이어 받은 `session_id`.
    #[serde(default)]
    pub resumed_from: Option<String>,
    /// 지시를 한 번이라도 받았는가. 아니면 대화 기록이 없어 이어 열 수 없다 (DESIGN.md 5장).
    #[serde(default)]
    pub prompted: bool,
    /// 사용자가 붙인 세션 이름(탭 이름 바꾸기). [이어서 하기]로 띄운 세션이 이어 받는다.
    #[serde(default)]
    pub name: Option<String>,
    /// 세션을 돌린 에이전트. Claude Code면 쓰지 않는다(옛 파일과 같은 모양).
    #[serde(default, skip_serializing_if = "Agent::is_claude")]
    pub agent: Agent,
    // 세션 그룹은 두지 않는다. 예전 파일의
    // `group` 키는 serde가 무시하고, 다음에 쓸 때 사라진다.
}

impl SessionRecord {
    /// 파일에 다시 쓸 만한 차이인가. 살아 있는 상태끼리의 변화와 시각은 세지 않는다.
    fn differs_meaningfully(&self, other: &SessionRecord) -> bool {
        let terminal_changed = is_terminal_name(&self.last_status)
            != is_terminal_name(&other.last_status)
            || (is_terminal_name(&other.last_status) && self.last_status != other.last_status);
        self.session_id != other.session_id
            || self.project_id != other.project_id
            || paths::compare_key(&self.workspace) != paths::compare_key(&other.workspace)
            || self.location != other.location
            || self.branch != other.branch
            || self.resumed_from != other.resumed_from
            || self.prompted != other.prompted
            || self.name != other.name
            || terminal_changed
    }
}

/// 파일을 읽은 결과.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LoadOutcome {
    Missing,
    Loaded,
    /// 지금은 읽을 수 없다(다른 프로그램이 잠금 등). 파일은 그대로 두고 쓰지 않는다. [`Restore::flush`]가 다시 읽는다.
    Unreadable,
    /// 깨진 파일. 덮어쓰지 않고 이름을 바꿔 두었다. 이름을 못 바꿨으면 None이고, 옮길 때까지 쓰지 않는다.
    Broken {
        backup: Option<PathBuf>,
    },
}

#[derive(Serialize)]
struct FileOut<'a> {
    version: u64,
    sessions: &'a [SessionRecord],
}

/// `sessions.json` 내용. 최근 순으로 둔다.
#[derive(Debug)]
pub struct SessionStore {
    path: PathBuf,
    records: Vec<SessionRecord>,
    /// 파일을 읽었다(없었거나 깨진 것은 옮겼다). 거짓이면 덮어쓰지 않으려고 저장하지 않는다.
    loaded: bool,
    /// 파일에 아직 쓰지 못한 변경이 있다.
    dirty: bool,
}

/// 파일을 한 번 읽은 결과.
enum ReadResult {
    Missing,
    Records(Vec<SessionRecord>),
    /// 읽기 실패(잠김, 권한 등). 내용이 깨졌는지 모른다.
    Unreadable,
    /// 읽었지만 형식이 틀렸다.
    Corrupt,
}

fn read_file(path: &Path) -> ReadResult {
    let bytes = match std::fs::read(path) {
        Ok(b) => b,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return ReadResult::Missing,
        Err(_) => return ReadResult::Unreadable,
    };
    let Some(entries) = std::str::from_utf8(&bytes).ok().and_then(parse_entries) else {
        return ReadResult::Corrupt;
    };
    // 기록 하나가 깨졌으면 그 기록만 건너뛴다.
    ReadResult::Records(
        entries
            .into_iter()
            .filter_map(|e| serde_json::from_value::<SessionRecord>(e).ok())
            .collect(),
    )
}

impl SessionStore {
    /// 읽는다. 실패해도 빈 목록으로 시작한다.
    pub fn load(path: PathBuf) -> (SessionStore, LoadOutcome) {
        let mut store = SessionStore {
            path,
            records: Vec::new(),
            loaded: false,
            dirty: false,
        };
        let outcome = store.try_load();
        (store, outcome)
    }

    /// 파일을 읽는다. 지금까지 모은 기록은 읽은 기록 위에 다시 넣는다(같은 tag면 지금 것).
    /// 못 읽었거나(`Unreadable`) 깨진 파일을 못 옮겼으면(`Broken { backup: None }`) 파일은 건드리지 않고
    /// 읽지 않은 채로 둔다.
    fn try_load(&mut self) -> LoadOutcome {
        let outcome = match read_file(&self.path) {
            ReadResult::Missing => LoadOutcome::Missing,
            ReadResult::Records(records) => {
                let mine = std::mem::replace(&mut self.records, records);
                self.normalize();
                for r in mine {
                    self.upsert(r);
                    self.dirty = true;
                }
                LoadOutcome::Loaded
            }
            ReadResult::Unreadable => return LoadOutcome::Unreadable,
            ReadResult::Corrupt => {
                let Some(backup) = self.back_up_broken() else {
                    return LoadOutcome::Broken { backup: None };
                };
                LoadOutcome::Broken {
                    backup: Some(backup),
                }
            }
        };
        self.loaded = true;
        outcome
    }

    /// 못 읽었던 파일을 다시 읽고, 못 쓴 변경을 다시 쓴다. 썼으면 true. 할 일이 없으면 파일을 건드리지 않는다.
    pub fn flush(&mut self) -> io::Result<bool> {
        if !self.loaded {
            match self.try_load() {
                LoadOutcome::Unreadable => {
                    return Err(io::Error::other("sessions.json cannot be read now"));
                }
                LoadOutcome::Broken { backup: None } => {
                    return Err(io::Error::other(
                        "sessions.json is broken and cannot be moved aside",
                    ));
                }
                _ => {}
            }
        }
        if !self.dirty {
            return Ok(false);
        }
        self.save()?;
        Ok(true)
    }

    /// 파일을 읽었는가(못 읽었으면 쓰지 않는다).
    pub fn is_loaded(&self) -> bool {
        self.loaded
    }

    /// 깨진 파일을 `sessions.broken-<UTC 시각>.json`으로 옮긴다. 이런 백업은 최근 3개만 남긴다.
    fn back_up_broken(&self) -> Option<PathBuf> {
        let stamp = Timestamp::now().strftime("%Y%m%dT%H%M%S%.3fZ");
        let dir = self
            .path
            .parent()
            .map(Path::to_path_buf)
            .unwrap_or_default();
        let mut backup = dir.join(format!("sessions.broken-{stamp}.json"));
        let mut n = 1;
        while backup.exists() {
            backup = dir.join(format!("sessions.broken-{stamp}-{n}.json"));
            n += 1;
        }
        match std::fs::rename(&self.path, &backup) {
            Ok(()) => {
                prune_broken(&dir);
                Some(backup)
            }
            Err(_) => None,
        }
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn records(&self) -> &[SessionRecord] {
        &self.records
    }

    pub fn find_tag(&self, tag: Uuid) -> Option<&SessionRecord> {
        self.records.iter().find(|r| r.tag == tag)
    }

    /// 넣거나 바꾼다. 파일에 다시 쓸 만한 변화면 true.
    pub fn upsert(&mut self, record: SessionRecord) -> bool {
        let mut changed = match self.records.iter_mut().find(|r| r.tag == record.tag) {
            Some(old) => {
                let changed = old.differs_meaningfully(&record);
                *old = record.clone();
                changed
            }
            None => {
                self.records.push(record.clone());
                true
            }
        };
        if let Some(sid) = &record.session_id {
            // 같은 id는 한 줄만. 이어서 띄운 세션이 id를 받으면 원래 기록도 지운다.
            let before = self.records.len();
            self.records.retain(|r| {
                r.tag == record.tag
                    || (r.session_id.as_ref() != Some(sid)
                        && (record.resumed_from.is_none() || r.session_id != record.resumed_from))
            });
            changed |= self.records.len() != before;
        }
        self.normalize();
        changed
    }

    /// 그 tag의 기록을 지운다. 지운 것이 있으면 true.
    pub fn remove_tag(&mut self, tag: Uuid) -> bool {
        let before = self.records.len();
        self.records.retain(|r| r.tag != tag);
        self.records.len() != before
    }

    /// 그 `session_id`의 기록을 모두 지운다. 지운 것이 있으면 true.
    pub fn remove_session_id(&mut self, session_id: &str) -> bool {
        let before = self.records.len();
        self.records
            .retain(|r| r.session_id.as_deref() != Some(session_id));
        self.records.len() != before
    }

    /// 최근 순 정렬, 같은 id는 가장 최근 하나, 상한.
    fn normalize(&mut self) {
        self.records
            .sort_by(|a, b| b.last_at.cmp(&a.last_at).then(a.tag.cmp(&b.tag)));
        let mut seen = HashSet::new();
        self.records.retain(|r| match &r.session_id {
            Some(sid) => seen.insert(sid.clone()),
            None => true,
        });
        self.records.truncate(MAX_RECORDS);
    }

    /// 같은 폴더의 임시 파일에 쓰고 이름을 바꿔 끼운다(원자적). 폴더가 없으면 만든다.
    /// 파일을 아직 못 읽었으면 쓰지 않고 남겨 둔다. 실패해도 남겨 두고 [`SessionStore::flush`]가 다시 쓴다.
    pub fn save(&mut self) -> io::Result<()> {
        self.dirty = true;
        if !self.loaded {
            return Ok(());
        }
        let body = serde_json::to_vec_pretty(&FileOut {
            version: VERSION,
            sessions: &self.records,
        })
        .map_err(io::Error::other)?;
        crate::atomic_file::write_atomic(&self.path, &body)?;
        self.dirty = false;
        Ok(())
    }
}

/// `{ "version": 1, "sessions": [...] }`의 기록 배열. 형식이 다르면 None.
fn parse_entries(text: &str) -> Option<Vec<serde_json::Value>> {
    let mut v: serde_json::Value = serde_json::from_str(text).ok()?;
    let obj = v.as_object_mut()?;
    if obj.get("version")?.as_u64()? != VERSION {
        return None;
    }
    match obj.remove("sessions")? {
        serde_json::Value::Array(a) => Some(a),
        _ => None,
    }
}

/// `GET /api/sessions/resumable` 항목.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Resumable {
    pub session_id: String,
    /// 끊긴 owned 세션의 tag. 앱 분할 배치의 탭 key다 (DESIGN.md M6.3 잠든 탭).
    pub tag: Uuid,
    pub project_id: ProjectId,
    pub workspace: PathBuf,
    pub location: LocationKind,
    pub branch: Option<String>,
    pub started_at: Timestamp,
    pub last_at: Timestamp,
    pub last_status: String,
    /// 사용자가 붙인 이름. 없으면 화면이 자동 이름을 쓴다.
    pub name: Option<String>,
    pub agent: Agent,
}

#[derive(Debug, thiserror::Error)]
pub enum ForgetError {
    #[error("invalid session id")]
    InvalidId,
    #[error("no resumable session with this id")]
    NotFound,
    #[error("failed to write sessions.json: {0}")]
    Io(#[from] io::Error),
}

#[derive(Debug, thiserror::Error)]
pub enum ResumeError {
    #[error("invalid session id")]
    InvalidId,
    #[error("no resumable session with this id")]
    NotFound,
    #[error("a session with this id is already running")]
    Running,
    /// 새 버전 적용: 지금은 다시 켤 때가 아니다(쓰는 중이거나 같은 세션을 이미 다루는 중). 나중에 다시 고를 수 있다.
    #[error("session is busy; try later")]
    NotReady,
    /// 새 버전 적용: 서버가 끝나는 중이라 다시 띄우지 않았다.
    #[error("server is shutting down")]
    ShuttingDown,
    #[error("not the project folder or one of its worktrees: {0}")]
    UnknownWorktree(PathBuf),
    #[error(transparent)]
    Launch(#[from] LaunchError),
}

impl ResumeError {
    /// 로그용 고정 이름. 경로가 들어갈 수 있는 `Display` 대신 이것만 로그에 남긴다.
    pub fn kind(&self) -> &'static str {
        match self {
            ResumeError::InvalidId => "invalid id",
            ResumeError::NotFound => "not found",
            ResumeError::Running => "already running",
            ResumeError::NotReady => "not ready",
            ResumeError::ShuttingDown => "shutting down",
            ResumeError::UnknownWorktree(_) => "unknown worktree",
            ResumeError::Launch(_) => "launch failed",
        }
    }
}

struct Inner {
    store: SessionStore,
    /// 서버가 켜질 때 읽은, `session_id`가 있는 기록. 최근 순.
    candidates: Vec<SessionRecord>,
    /// 지금 [이어서 하기]가 진행 중인 id. 같은 항목을 두 번 띄우지 않는다.
    in_flight: HashSet<String>,
    /// 새 버전 적용이 끈 옛 tag. 사용자가 끝낸 것이 아니라서 기록에 `stopped`를 쓰지 않는다.
    /// 그래서 새 세션이 묶이기 전에 서버가 끝나거나 다시 띄우기가 실패해도 [이어서 하기]에 남는다.
    restart_stops: HashSet<Uuid>,
}

/// 기록과 "이어서 할 수 있는 세션" 목록.
pub struct Restore {
    inner: Mutex<Inner>,
    /// Claude Code `projects` 폴더. 있으면 대화 기록 파일이 있는 세션만 이어서 할 수 있다 (조건 4).
    transcripts: Option<PathBuf>,
    /// 세션 기록(M6.3-2)을 읽은 결과. 바뀐 파일만 다시 읽는다.
    history: history::Cache,
    /// Codex `sessions` 폴더(`$CODEX_HOME/sessions`). 있으면 기록에 Codex 대화도 넣는다 (예외 4).
    codex_sessions: Option<PathBuf>,
    codex_history: history::Cache,
}

impl Restore {
    /// 파일을 읽어 시작한다. 블로킹.
    pub fn open(path: PathBuf) -> (Restore, LoadOutcome) {
        let (store, outcome) = SessionStore::load(path);
        let candidates = store
            .records()
            .iter()
            .filter(|r| is_candidate(r))
            .cloned()
            .collect();
        let restore = Restore {
            inner: Mutex::new(Inner {
                store,
                candidates,
                in_flight: HashSet::new(),
                restart_stops: HashSet::new(),
            }),
            transcripts: None,
            history: history::Cache::default(),
            codex_sessions: None,
            codex_history: history::Cache::default(),
        };
        (restore, outcome)
    }

    /// Claude Code `projects` 폴더를 알려 준다. 대화 기록 파일이 없는 세션은 목록·[이어서]에서 뺀다.
    pub fn with_transcripts(mut self, projects: PathBuf) -> Self {
        self.transcripts = Some(projects);
        self
    }

    /// Codex `sessions` 폴더를 알려 준다. 세션 기록에 Codex 대화도 나온다.
    pub fn with_codex_sessions(mut self, sessions: PathBuf) -> Self {
        self.codex_sessions = Some(sessions);
        self
    }

    /// 조건 4: 대화 기록 파일이 없다고 확인된 경우만 거짓. 모르면 참.
    fn has_conversation(&self, session_id: &str) -> bool {
        self.transcripts
            .as_deref()
            .and_then(|dir| transcript::has_transcript(dir, session_id))
            .unwrap_or(true)
    }

    fn lock(&self) -> MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// 시작 때 못 읽은 파일을 다시 읽고(읽으면 그 기록도 목록 후보가 된다), 못 쓴 변경을 다시 쓴다.
    /// 썼으면 true. 할 일이 없으면 파일을 건드리지 않는다. 서버가 주기적으로 부른다. 블로킹.
    pub fn flush(&self) -> io::Result<bool> {
        let mut inner = self.lock();
        if inner.store.is_loaded() {
            return inner.store.flush();
        }
        let mine: HashSet<Uuid> = inner.store.records().iter().map(|r| r.tag).collect();
        let result = inner.store.flush();
        if inner.store.is_loaded() {
            let listed: HashSet<&str> = inner
                .candidates
                .iter()
                .filter_map(|r| r.session_id.as_deref())
                .collect();
            let from_file: Vec<SessionRecord> = inner
                .store
                .records()
                .iter()
                .filter(|r| !mine.contains(&r.tag) && is_candidate(r))
                .filter(|r| r.session_id.as_deref().is_none_or(|s| !listed.contains(s)))
                .cloned()
                .collect();
            inner.candidates.extend(from_file);
        }
        result
    }

    /// 보드 세션 하나를 기록에 반영한다. 파일에 쓸 변화였으면 true. 블로킹.
    pub fn observe(&self, session: &Session, board: &Board) -> io::Result<bool> {
        let tag = session.origin.tag();
        let location = location_of(session.project_id.as_deref(), &session.workspace, board);
        let mut inner = self.lock();
        if session.status == Status::Stopped && inner.restart_stops.contains(&tag) {
            return Ok(false);
        }
        // 같은 터미널에서 /clear 등으로 대화가 바뀌면 이전 지시·복원 여부를 물려받지 않는다.
        let old = inner
            .store
            .find_tag(tag)
            .filter(|r| r.session_id.as_deref().is_none_or(|id| id == session.id));
        let resumed_from = old.and_then(|r| r.resumed_from.clone());
        let prompted = old.is_some_and(|r| r.prompted) || session.last_prompt.is_some();
        let mut record = record_of(session, tag, location, resumed_from, prompted);
        let first_binding =
            record.session_id.is_some() && old.and_then(|r| r.session_id.as_ref()).is_none();
        // 대화 고르기로 연 지난 대화는 지시 전에도 이어 열 수 있다. 새 id를 얻는 순간 한 번만 본다
        // (DESIGN.md 5장 `prompted`, CLAUDE.md 예외 2: 파일이 있는지만).
        if !record.prompted
            && let Some(sid) = record.session_id.as_deref()
            && first_binding
            && is_safe_session_id(sid)
            && let Some(dir) = self.transcripts.as_deref()
            && transcript::has_transcript(dir, sid) == Some(true)
        {
            record.prompted = true;
        }
        // [이어서 하기]로 띄웠는데 hook 하나 없이 실패로 끝났으면 그 대화는 이어 열 수 없다
        // (Claude가 대화 기록을 지웠거나 `--resume`이 거절). 원래 기록과 이 기록을 함께 지운다.
        if let (Some(origin), None, Status::Failed) =
            (&record.resumed_from, &record.session_id, session.status)
        {
            let origin = origin.clone();
            inner
                .candidates
                .retain(|r| r.session_id.as_deref() != Some(origin.as_str()));
            let removed = inner.store.remove_session_id(&origin) | inner.store.remove_tag(tag);
            if removed {
                inner.store.save()?;
            }
            return Ok(removed);
        }
        // 이어서(또는 새 버전 적용으로) 띄운 탭을 묶이기 전에 사용자가 끝냈다: 원래 대화도 끝낸 것으로 기록한다.
        // 아니면 원래 기록이 다음 실행의 [이어서 하기]에 다시 나온다.
        let mut ended_origin = false;
        if let (Some(origin), None) = (&record.resumed_from, &record.session_id)
            && ended_by_user(&record.last_status)
        {
            inner
                .candidates
                .retain(|r| r.session_id.as_deref() != Some(origin.as_str()));
            for r in inner.store.records.iter_mut() {
                if r.session_id.as_deref() == Some(origin.as_str())
                    && r.last_status != record.last_status
                {
                    r.last_status = record.last_status.clone();
                    ended_origin = true;
                }
            }
        }
        // 기록에서 직접 복원한 대화도 처음 연결되면 이전 실패를 지운다. 다시 실패하면 새 기록을 넣는다
        // (DESIGN.md 2026-12-02).
        if (first_binding || session.status.is_terminal())
            && let Some(sid) = record.session_id.clone()
        {
            inner
                .candidates
                .retain(|r| r.session_id.as_deref() != Some(sid.as_str()));
            if session.status == Status::Failed && record.prompted {
                inner.candidates.insert(0, record.clone());
            }
        }
        if inner.store.upsert(record) || ended_origin {
            inner.store.save()?;
            return Ok(true);
        }
        Ok(false)
    }

    /// 이어서 할 수 있는 세션 목록. 조건은 부를 때마다 다시 본다. 블로킹(폴더 확인).
    pub fn list(&self, board: &Board) -> Vec<Resumable> {
        let live = live_ids(board);
        let candidates: Vec<SessionRecord> = {
            let inner = self.lock();
            inner
                .candidates
                .iter()
                .filter(|r| {
                    r.session_id
                        .as_ref()
                        .is_some_and(|sid| !inner.in_flight.contains(sid))
                })
                .cloned()
                .collect()
        };
        let candidates: Vec<Resumable> = candidates
            .into_iter()
            .filter(|r| r.session_id.as_ref().is_some_and(|sid| !live.contains(sid)))
            .filter_map(|r| resumable(&r, board))
            .collect();
        if candidates.is_empty() {
            return candidates;
        }
        // `projects` 폴더는 한 번만 읽고 후보를 모두 확인한다. 못 읽으면 모름 → 빼지 않는다 (조건 4).
        let Some(folders) = self
            .transcripts
            .as_deref()
            .and_then(transcript::Folders::read)
        else {
            return candidates;
        };
        candidates
            .into_iter()
            .filter(|r| r.agent == Agent::Codex || folders.has(&r.session_id))
            .collect()
    }

    /// 기록 중 아직 이어서 열 수 있는(`resumable`: 폴더가 있고 프로젝트가 등록됨) `session_id`.
    /// 디스크 정리(M6.9)가 이 대화를 지우지 않게 쓴다. worktree를 지운 기록은 보통 후보가 된다. 블로킹(폴더 확인).
    /// 폴더 확인(네트워크 드라이브면 느리다)은 기록을 복사해 잠금을 놓은 뒤에 한다(기록하기가 멈추지 않게).
    /// 이어서 띄웠는데 아직 묶이지 않은(보드 id가 tag인) 살아 있는 세션의 원래 id도 넣는다(정리가 지우지 않게).
    pub fn resumable_session_ids(&self, board: &Board) -> HashSet<String> {
        let records = self.lock().store.records().to_vec();
        let live = live_tags(board);
        records
            .iter()
            .filter_map(|r| resumable(r, board).map(|x| x.session_id))
            .chain(
                records
                    .iter()
                    .filter(|r| r.session_id.is_none() && live.contains(&r.tag))
                    .filter_map(|r| r.resumed_from.clone()),
            )
            .collect()
    }

    /// 목록과 파일에서 그 id를 지운다. git과 폴더는 건드리지 않는다. 블로킹.
    pub fn forget(&self, session_id: &str) -> Result<(), ForgetError> {
        if !is_safe_session_id(session_id) {
            return Err(ForgetError::InvalidId);
        }
        let mut inner = self.lock();
        let before = inner.candidates.len();
        inner
            .candidates
            .retain(|r| r.session_id.as_deref() != Some(session_id));
        let in_list = inner.candidates.len() != before;
        let in_file = inner.store.remove_session_id(session_id);
        if !in_list && !in_file {
            return Err(ForgetError::NotFound);
        }
        if in_file {
            inner.store.save()?;
        }
        Ok(())
    }

    /// 같은 폴더에서 `claude --resume <session_id>`를 owned로 띄운다. 블로킹.
    pub fn resume(&self, launcher: &Launcher, session_id: &str) -> Result<Session, ResumeError> {
        if !is_safe_session_id(session_id) {
            return Err(ResumeError::InvalidId);
        }
        let board = launcher.board().clone();
        let record = {
            let mut inner = self.lock();
            let record = inner
                .candidates
                .iter()
                .find(|r| r.session_id.as_deref() == Some(session_id))
                .cloned()
                .filter(|_| !inner.in_flight.contains(session_id))
                .ok_or(ResumeError::NotFound)?;
            // 같은 항목에 대한 동시 요청은 하나만 실행한다.
            inner.in_flight.insert(session_id.to_owned());
            record
        };
        // resume_record가 패닉해도 진행 중 표시는 풀린다.
        let _guard = InFlight(self, session_id);
        let session = self.resume_record(launcher, &board, &record, session_id)?;
        // 후보에서 먼저 뺀 뒤 진행 중 표시를 푼다. 그 사이에 온 같은 요청이 한 번 더 띄우지 못한다.
        self.lock()
            .candidates
            .retain(|r| r.session_id.as_deref() != Some(session_id));
        let session = carry_name(&board, session, record.name.as_deref());
        let mut inner = self.lock();
        let tag = session.origin.tag();
        let location = location_of(session.project_id.as_deref(), &session.workspace, &board);
        let record = record_of(
            &session,
            tag,
            location,
            Some(session_id.to_owned()),
            record.prompted,
        );
        inner.store.upsert(record);
        // 기록을 못 써도 세션은 이미 떴다. 다음 변화 때 다시 쓴다.
        let _ = inner.store.save();
        Ok(session)
    }

    fn resume_record(
        &self,
        launcher: &Launcher,
        board: &Board,
        record: &SessionRecord,
        session_id: &str,
    ) -> Result<Session, ResumeError> {
        if live_ids(board).contains(session_id) {
            return Err(ResumeError::Running);
        }
        // Codex 기록은 Claude 대화 기록 파일을 보지 않는다 (DESIGN.md 4.8).
        let known = record.agent == Agent::Codex || self.has_conversation(session_id);
        if resumable(record, board).is_none() || !known {
            return Err(ResumeError::NotFound);
        }
        launch_resume(
            launcher,
            board,
            record.project_id.as_deref(),
            &record.workspace,
            session_id,
            record.agent,
            |_| {},
        )
    }
}

/// `GET /api/history`의 범위 오류.
#[derive(Debug, thiserror::Error)]
pub enum HistoryError {
    #[error("project not found")]
    ProjectNotFound,
}

impl Restore {
    /// 세션 기록(DESIGN.md M6.3-2): 등록된 프로젝트(또는 `project` 하나) 안에서 시작한 Claude 대화, 최근 순.
    /// `within`이 있으면 그 폴더 안만. 살아 있는 같은 id는 뺀다. 기록 폴더가 없으면 빈 목록. 블로킹.
    pub fn history(
        &self,
        board: &Board,
        project: Option<&str>,
        within: Option<&Path>,
    ) -> Result<Vec<HistoryEntry>, HistoryError> {
        let projects: Vec<crate::project::Project> = match project {
            Some(id) => vec![board.project(id).ok_or(HistoryError::ProjectNotFound)?],
            None => board.projects().into_iter().map(|p| p.project).collect(),
        };
        let mut found: Vec<history::Scanned> = self
            .transcripts
            .as_deref()
            .map(|dir| history::scan(dir, &self.history))
            .unwrap_or_default();
        if let Some(dir) = self.codex_sessions.as_deref() {
            found.extend(codex_history::scan(dir, &self.codex_history));
            found.sort_by_key(|s| std::cmp::Reverse(s.last_at));
        }
        // 보드가 들고 있는 worktree 목록을 쓴다. 안 맞는 cwd만 hook과 같은 규칙으로 필요한 만큼 다시 읽는다
        // (프로젝트마다 `git worktree list`를 차례로 부르지 않는다).
        let mut cwds: Vec<&Path> = found.iter().map(|s| s.cwd.as_path()).collect();
        cwds.sort();
        cwds.dedup();
        let ids: HashSet<&str> = projects.iter().map(|p| p.id.as_str()).collect();
        // (루트 비교 키, 프로젝트 id). 깊은 루트(worktree가 프로젝트 안에 있을 때)부터 맞춘다.
        let mut roots: Vec<(String, String)> = board
            .project_roots_for(cwds)
            .into_iter()
            .filter(|r| ids.contains(r.project.id.as_str()))
            .flat_map(|r| {
                let id = r.project.id;
                r.roots
                    .iter()
                    .map(|w| (paths::compare_key(w), id.clone()))
                    .collect::<Vec<_>>()
            })
            .collect();
        roots.sort_by_key(|r| std::cmp::Reverse(r.0.len()));
        roots.dedup_by(|a, b| a.0 == b.0);
        let within = within.map(paths::compare_key);
        let live = live_ids(board);
        let busy = self.lock().in_flight.clone();
        Ok(found
            .into_iter()
            .filter(|s| !live.contains(&s.session_id) && !busy.contains(&s.session_id))
            .filter_map(|s| {
                let cwd = paths::compare_key(&s.cwd);
                if within
                    .as_deref()
                    .is_some_and(|w| !paths::is_within_key(&cwd, w))
                {
                    return None;
                }
                let (_, project_id) = roots.iter().find(|(r, _)| paths::is_within_key(&cwd, r))?;
                // 루트·worktree 안이면 그 폴더 그대로 이어서 연다(orca). 폴더가 없으면 명령 복사만.
                Some(HistoryEntry {
                    resumable: s.cwd.is_dir(),
                    project_id: project_id.clone(),
                    session_id: s.session_id,
                    cwd: s.cwd,
                    branch: s.branch,
                    title: s.title,
                    first_prompt: s.first_prompt,
                    last_at: s.last_at,
                    agent: s.agent,
                })
            })
            .collect())
    }

    /// 세션 기록에서 [이어서 하기]: `cwd`(프로젝트 루트·worktree나 그 안 폴더)에서 `claude --resume <id>`를 owned로.
    /// 대화 기록의 폴더가 `cwd`와 같아야 한다. 블로킹. (DESIGN.md 6.1 `POST /api/history/:session_id/resume`)
    pub fn resume_history(
        &self,
        launcher: &Launcher,
        session_id: &str,
        cwd: &Path,
    ) -> Result<Session, ResumeError> {
        if !is_safe_session_id(session_id) {
            return Err(ResumeError::InvalidId);
        }
        let board = launcher.board().clone();
        let key = paths::compare_key(cwd);
        // 보드에 남은 끝난 Codex 세션은 Claude 대화 기록을 보지 않고 `codex resume <id>`로 띄운다 (DESIGN.md 4.8).
        let codex = board.sessions(None).into_iter().any(|s| {
            s.id == session_id
                && s.agent == Agent::Codex
                && s.status.is_terminal()
                && paths::compare_key(&s.workspace) == key
        });
        // 보드에 없으면 기록에서 찾는다: Claude 대화 기록, 없으면 Codex 기록.
        let codex = codex
            || match self
                .transcripts
                .as_deref()
                .and_then(|dir| history::find(dir, session_id))
            {
                Some(scanned) => {
                    if paths::compare_key(&scanned.cwd) != key {
                        return Err(ResumeError::UnknownWorktree(cwd.to_path_buf()));
                    }
                    false
                }
                None => {
                    let scanned = self
                        .codex_sessions
                        .as_deref()
                        .and_then(|dir| codex_history::find(dir, session_id))
                        .ok_or(ResumeError::NotFound)?;
                    if paths::compare_key(&scanned.cwd) != key {
                        return Err(ResumeError::UnknownWorktree(cwd.to_path_buf()));
                    }
                    true
                }
            };
        // cwd를 담은 가장 깊은 루트·worktree의 프로젝트.
        let project_id = board
            .projects()
            .into_iter()
            .map(|p| p.project)
            .filter_map(|p| {
                let depth = roots_of(&p.path)
                    .iter()
                    .map(|r| paths::compare_key(r))
                    .filter(|r| paths::is_within_key(&key, r))
                    .map(|r| r.len())
                    .max()?;
                Some((depth, p.id))
            })
            .max_by_key(|(depth, _)| *depth)
            .map(|(_, id)| id)
            .ok_or_else(|| ResumeError::UnknownWorktree(cwd.to_path_buf()))?;
        if !self.lock().in_flight.insert(session_id.to_owned()) {
            return Err(ResumeError::Running);
        }
        let _guard = InFlight(self, session_id);
        if live_ids(&board).contains(session_id) {
            return Err(ResumeError::Running);
        }
        // 보드에 남은 끝난 세션의 이름. 새 세션이 그 id로 묶이면 옛 세션은 보드에서 빠진다.
        let name = board
            .sessions(None)
            .into_iter()
            .find(|s| s.id == session_id)
            .and_then(|s| s.name);
        let result = launch_resume(
            launcher,
            &board,
            Some(&project_id),
            cwd,
            session_id,
            if codex { Agent::Codex } else { Agent::Claude },
            |_| {},
        );
        let session = carry_name(&board, result?, name.as_deref());
        let tag = session.origin.tag();
        let location = location_of(session.project_id.as_deref(), &session.workspace, &board);
        let record = record_of(&session, tag, location, Some(session_id.to_owned()), true);
        let mut inner = self.lock();
        inner.store.upsert(record);
        // 기록을 못 써도 세션은 이미 떴다. 다음 변화 때 다시 쓴다.
        let _ = inner.store.save();
        Ok(session)
    }
}

/// 새 버전 적용에서 옛 프로세스가 끝나기를 기다리는 시간.
const RESTART_STOP_WAIT: Duration = Duration::from_secs(5);

impl Restore {
    /// 새 버전 적용(DESIGN.md 4.5): 살아 있는 쉬는 owned Claude 세션을 끄고 같은 폴더에서 `claude --resume <id>`로
    /// 다시 띄운다. 새 세션 `session.upserted` 뒤 `session.restarted`, 그 뒤 옛 세션 `session.removed`가 간다.
    /// 끄기 직전에 [`Launcher::restart_ready`]를 다시 보고 아니면 건드리지 않는다(그 tag는 다음에 다시 고를 수 있다).
    /// 그 밖의 실패는 그 tag를 다시 고르지 않게 한다. 블로킹.
    pub fn restart(
        &self,
        launcher: &Launcher,
        session_id: &str,
        quiet: Duration,
    ) -> Result<Session, ResumeError> {
        self.restart_with(launcher, session_id, quiet, RESTART_STOP_WAIT)
    }

    pub(crate) fn restart_with(
        &self,
        launcher: &Launcher,
        session_id: &str,
        quiet: Duration,
        stop_wait: Duration,
    ) -> Result<Session, ResumeError> {
        if !is_safe_session_id(session_id) {
            return Err(ResumeError::InvalidId);
        }
        let board = launcher.board().clone();
        let old = board
            .sessions(None)
            .into_iter()
            .find(|s| s.id == session_id && !s.status.is_terminal() && s.agent == Agent::Claude)
            .ok_or(ResumeError::NotFound)?;
        let old_tag = old.origin.tag();
        if !self.lock().in_flight.insert(session_id.to_owned()) {
            return Err(ResumeError::NotReady);
        }
        let _guard = InFlight(self, session_id);
        if !self.has_conversation(session_id) {
            launcher.skip_restart(old_tag);
            return Err(ResumeError::NotFound);
        }
        if !launcher.restart_ready(session_id, quiet) {
            return Err(ResumeError::NotReady);
        }
        let result = self.restart_now(launcher, &board, &old, stop_wait);
        if result.is_err() {
            launcher.skip_restart(old_tag);
            self.keep_after_failed_restart(&board, &old);
        }
        result
    }

    /// 끈 뒤 다시 띄우지 못했다: 옛 기록을 [이어서 하기]에 남긴다(실패한 세션과 같이). 끄지도 못했으면 그대로 둔다.
    fn keep_after_failed_restart(&self, board: &Board, old: &Session) {
        let tag = old.origin.tag();
        let stopped = board
            .sessions(None)
            .iter()
            .find(|s| s.origin.tag() == tag)
            .is_none_or(|s| s.status.is_terminal());
        let mut inner = self.lock();
        if !stopped {
            inner.restart_stops.remove(&tag);
            return;
        }
        let record = match inner.store.find_tag(tag) {
            Some(r) if r.session_id.as_deref() == Some(old.id.as_str()) => r.clone(),
            _ => {
                let location = location_of(old.project_id.as_deref(), &old.workspace, board);
                let record = record_of(old, tag, location, None, old.last_prompt.is_some());
                inner.store.upsert(record.clone());
                let _ = inner.store.save();
                record
            }
        };
        if !record.prompted {
            return;
        }
        inner
            .candidates
            .retain(|r| r.session_id.as_deref() != Some(old.id.as_str()));
        inner.candidates.insert(0, record);
    }

    fn restart_now(
        &self,
        launcher: &Launcher,
        board: &Board,
        old: &Session,
        stop_wait: Duration,
    ) -> Result<Session, ResumeError> {
        let old_tag = old.origin.tag();
        self.lock().restart_stops.insert(old_tag);
        if !launcher.stop_and_wait(&old.id, stop_wait) {
            return Err(ResumeError::Running);
        }
        // 기다리는 사이 서버가 끝나기 시작했으면 새로 띄우지 않는다.
        if launcher.is_shutting_down() {
            return Err(ResumeError::ShuttingDown);
        }
        let session = launch_resume(
            launcher,
            board,
            old.project_id.as_deref(),
            &old.workspace,
            &old.id,
            Agent::Claude,
            |new| {
                // 이름·그룹·시작 시각을 먼저 붙인다: 앱이 옮긴 탭의 이름·자리·순서가 잠깐도 바뀌지 않는다.
                // 시작 시각을 먼저 바꾼다: 이름·그룹 반영이 그 upsert를 바로 보낸다.
                board.carry_started_at(&new.id, old.started_at);
                carry_name_group(board, &new.id, old.name.clone(), old.group.clone());
                // 앱이 새 탭을 먼저 알아야 옛 탭을 옮길 수 있다 (DESIGN.md 6.2).
                // 드물게 첫 hook이 `launch_in`과 이 콜백 사이에 와서 묶으면 옛 id의 `session.removed`가 먼저 간다.
                // 그래도 앱은 tag로 옮긴다.
                board.flush();
                board.events().publish(BoardEvent::SessionRestarted {
                    old_tag,
                    new_tag: new.origin.tag(),
                });
            },
        )?;
        launcher.drop_leftover(old_tag);
        let tag = session.origin.tag();
        let session = board
            .sessions(None)
            .into_iter()
            .find(|s| s.origin.tag() == tag)
            .unwrap_or(session);
        let location = location_of(session.project_id.as_deref(), &session.workspace, board);
        let record = record_of(&session, tag, location, Some(old.id.clone()), true);
        let mut inner = self.lock();
        inner.store.upsert(record);
        // 기록을 못 써도 세션은 이미 떴다. 다음 변화 때 다시 쓴다.
        let _ = inner.store.save();
        Ok(session)
    }
}

/// 이름·그룹을 붙인다. 그사이 그룹이 지워졌으면 이름만 붙인다. 그 밖의 실패는 그대로 둔다.
pub(crate) fn carry_name_group(
    board: &Board,
    id: &str,
    name: Option<String>,
    group: Option<String>,
) {
    let result = board.update_session(
        id,
        SessionPatch {
            name: Some(name.clone()),
            group: Some(group),
        },
    );
    if matches!(result, Err(RenameError::UnknownGroup)) {
        let _ = board.update_session(
            id,
            SessionPatch {
                name: Some(name),
                group: None,
            },
        );
    }
}

/// 프로젝트 루트나 그 worktree에서 `claude --resume <id>`를 owned로 띄운다. [이어서]와 가져오기가 같이 쓴다.
fn launch_resume(
    launcher: &Launcher,
    board: &Board,
    project_id: Option<&str>,
    workspace: &Path,
    session_id: &str,
    agent: Agent,
    on_spawned: impl FnOnce(&Session),
) -> Result<Session, ResumeError> {
    let project = project_id
        .and_then(|id| board.project(id))
        .ok_or(ResumeError::NotFound)?;
    // 4.6 "임의 폴더 실행 방지": 프로젝트 루트·worktree나 그 안의 있는 폴더에서만 띄운다.
    // 비교 키는 실제 경로(링크·`..` 풀림)라 밖으로 빠져나가지 못한다.
    let key = paths::compare_key(workspace);
    let inside = roots_of(&project.path)
        .iter()
        .any(|r| paths::is_within_key(&key, &paths::compare_key(r)));
    if !inside || !workspace.is_dir() {
        return Err(ResumeError::UnknownWorktree(workspace.to_path_buf()));
    }
    let workspace = paths::normalize(workspace);
    let args = match agent {
        Agent::Claude => vec!["--resume".to_owned(), session_id.to_owned()],
        Agent::Codex => vec!["resume".to_owned(), session_id.to_owned()],
    };
    // Windows `.cmd` 규칙(4.5): 형식 검사로 이미 막히지만 실행 인자 전체를 한 번 더 본다.
    if args.iter().any(|a| a.chars().any(is_cmd_special)) {
        return Err(ResumeError::InvalidId);
    }
    let session = launcher.launch_in(&project.id, Some(session_id), workspace, agent, args)?;
    on_spawned(&session);
    // 같은 id의 끝난 세션은 띄운 뒤에 지운다. 먼저 지우면 띄우기가 실패하거나 느릴 때 마지막 화면과 탭이 사라진다.
    // 첫 hook이 이보다 먼저 와도 된다: `resume` SessionStart가 끝난 세션을 빼고 묶이며, 그때 아래는 할 일이 없다.
    if board
        .sessions(None)
        .iter()
        .any(|s| s.id == session_id && s.status.is_terminal())
    {
        let _ = board.dismiss(session_id);
    }
    Ok(session)
}

/// 프로젝트 루트와 그 worktree들.
fn roots_of(project: &Path) -> Vec<PathBuf> {
    let mut roots = vec![project.to_path_buf()];
    roots.extend(git::worktree_paths(project));
    roots
}

/// 이어 받은 세션에 원래 이름을 붙인다. 붙이지 못하면 그대로 둔다. 그룹은 이어 받지 않는다
///.
fn carry_name(board: &Board, session: Session, name: Option<&str>) -> Session {
    match name {
        Some(name) => board.rename(&session.id, Some(name)).unwrap_or(session),
        None => session,
    }
}

/// 놓을 때 `in_flight`에서 그 id를 뺀다.
struct InFlight<'a>(&'a Restore, &'a str);

impl Drop for InFlight<'_> {
    fn drop(&mut self) {
        self.0.lock().in_flight.remove(self.1);
    }
}

/// 지금 보드에서 살아 있는(끝나지 않은) 세션 id.
fn live_ids(board: &Board) -> HashSet<String> {
    board
        .sessions(None)
        .into_iter()
        .filter(|s| !s.status.is_terminal())
        .flat_map(|s| std::iter::once(s.id).chain(s.resuming))
        .collect()
}

fn location_of(project_id: Option<&str>, workspace: &Path, board: &Board) -> LocationKind {
    match project_id.and_then(|id| board.project(id)) {
        Some(p) if paths::compare_key(&p.path) != paths::compare_key(workspace) => {
            LocationKind::Worktree
        }
        _ => LocationKind::MainFolder,
    }
}

fn record_of(
    session: &Session,
    tag: Uuid,
    location: LocationKind,
    resumed_from: Option<String>,
    prompted: bool,
) -> SessionRecord {
    // 첫 hook 전까지 owned 세션 id는 tag 문자열이다.
    let session_id = (session.id != tag.to_string()).then(|| session.id.clone());
    SessionRecord {
        tag,
        session_id,
        project_id: session.project_id.clone(),
        workspace: session.workspace.clone(),
        location,
        branch: session.branch.clone(),
        started_at: session.started_at,
        last_at: session.updated_at,
        last_status: status_name(session.status).to_owned(),
        resumed_from,
        prompted,
        name: session.name.clone(),
        agent: session.agent,
    }
}

/// 사용자가 끝낸 세션의 마지막 상태: pitwall UI로 중지(`stopped`) 또는 Claude 정상 종료(`ended`).
/// 끝난 작업이라 [이어서 하기]에 넣지 않는다 (2026-12-02 사용자 결정).
/// 서버가 켜질 때(또는 늦게 읽은) 파일 기록 중 [이어서 하기] 후보.
fn is_candidate(r: &SessionRecord) -> bool {
    r.session_id.is_some() && r.prompted && !ended_by_user(&r.last_status)
}

fn ended_by_user(last_status: &str) -> bool {
    last_status == status_name(Status::Stopped) || last_status == status_name(Status::Ended)
}

/// 조건 1·3: 안전한 id, 등록된 프로젝트, 남아 있는 폴더.
fn resumable(r: &SessionRecord, board: &Board) -> Option<Resumable> {
    let session_id = r.session_id.clone().filter(|s| is_safe_session_id(s))?;
    let project_id = r.project_id.clone()?;
    board.project(&project_id)?;
    if !r.workspace.is_dir() {
        return None;
    }
    Some(Resumable {
        session_id,
        tag: r.tag,
        project_id,
        workspace: r.workspace.clone(),
        location: r.location,
        branch: r.branch.clone(),
        started_at: r.started_at,
        last_at: r.last_at,
        last_status: r.last_status.clone(),
        name: r.name.clone(),
        agent: r.agent,
    })
}

/// 보드에서 끝나지 않은 owned 세션의 tag.
fn live_tags(board: &Board) -> HashSet<Uuid> {
    board
        .sessions(None)
        .into_iter()
        .filter(|s| !s.status.is_terminal())
        .map(|s| s.origin.tag())
        .collect()
}

/// `sessions.broken-*.json` 중 이름(시각)이 최근인 3개만 남긴다. 실패는 무시한다.
fn prune_broken(dir: &Path) {
    const KEEP: usize = 3;
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    let mut found: Vec<(String, PathBuf)> = entries
        .flatten()
        .map(|e| (e.file_name().to_string_lossy().into_owned(), e.path()))
        .filter(|(n, _)| n.starts_with("sessions.broken-") && n.ends_with(".json"))
        .collect();
    found.sort_by(|a, b| b.0.cmp(&a.0));
    for (_, path) in found.into_iter().skip(KEEP) {
        let _ = std::fs::remove_file(path);
    }
}
