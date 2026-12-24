//! owned 세션 만들기와 다루기 (DESIGN.md 4.5, 4.6).
//! 작업 위치를 정하고(필요하면 worktree 생성) PTY로 claude를 띄운 뒤 보드에 등록한다.

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use jiff::Timestamp;
use serde::Deserialize;
use tokio::sync::{OwnedRwLockReadGuard, RwLock};
use uuid::Uuid;

pub mod codex_update;

use crate::agent::Agent;
use crate::git::{self, BranchError, GitError};
use crate::names;
use crate::paths;
use crate::project::Project;
use crate::pty::{self, Attachment, PtyError, PtyManager, SpawnSpec};
use crate::session::Session;
use crate::session::registry::{Board, DismissError, StopError};
use crate::team::{Via, leader_brief_via, team_brief, team_brief_via};

/// 처음 띄울 때 터미널 크기. 클라이언트가 붙으면 resize로 맞춘다.
const INITIAL_COLS: u16 = 120;
const INITIAL_ROWS: u16 = 30;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Location {
    NewWorktree,
    ExistingWorktree,
    MainFolder,
}

impl Location {
    /// 로그에 쓰는 이름(요청 JSON과 같다).
    fn label(self) -> &'static str {
        match self {
            Location::NewWorktree => "new_worktree",
            Location::ExistingWorktree => "existing_worktree",
            Location::MainFolder => "main_folder",
        }
    }
}

/// Codex가 승인 요청을 검토할 주체. 생략하면 CLI 설정을 유지한다.
#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CodexReviewer {
    User,
    AutoReview,
}

/// 새 Claude 세션의 권한 모드. 생략하면 Claude 설정을 따른다 (DESIGN.md 4.5 "Claude Code 권한 모드").
/// 허용 판단은 Claude Code가 한다. pitwall은 실행 인자만 넘긴다.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ClaudePermission {
    AcceptEdits,
    Auto,
    Bypass,
}

/// `POST /api/sessions` 본문.
#[derive(Debug, Clone, Deserialize)]
pub struct LaunchRequest {
    pub project_id: String,
    pub location: Location,
    /// 새 worktree 브랜치. 없거나 공백뿐이면 서버가 짓는다 (DESIGN.md 4.6).
    #[serde(default)]
    pub branch: Option<String>,
    /// 새 worktree가 갈라질 기준. 없으면 [`git::default_base`].
    #[serde(default)]
    pub base: Option<String>,
    #[serde(default)]
    pub worktree: Option<PathBuf>,
    #[serde(default)]
    pub prompt: Option<String>,
    /// 이전 대화 열기: id 없이 `claude --resume`(대화 고르기). DESIGN.md 6.1 "`resume: true`".
    #[serde(default)]
    pub resume: bool,
    /// 합류할 팀 id (DESIGN.md 4.9). core는 검사하지 않는다. 서버가 허브에서 확인해 [`TeamLaunch`]로 넘긴다.
    #[serde(default)]
    pub team: Option<String>,
    /// 팀원 이름·맡은 일·얼굴. `team`이 있을 때만 쓴다 (DESIGN.md 4.9).
    #[serde(default)]
    pub member: Option<crate::team::MemberSpec>,
    /// 띄울 에이전트 CLI. 없으면 Claude Code (DESIGN.md 4.8).
    #[serde(default)]
    pub agent: crate::agent::Agent,
    #[serde(default)]
    pub codex_reviewer: Option<CodexReviewer>,
    /// Claude에만 쓴다. Codex면 무시한다.
    #[serde(default)]
    pub claude_permission: Option<ClaudePermission>,
}

/// 서버가 확인한 팀. 새 세션을 팀원으로 띄울 때 [`Launcher::launch_with_team`]에 넘긴다.
#[derive(Clone, PartialEq, Eq)]
pub struct TeamLaunch {
    pub id: String,
    pub name: String,
    pub member: crate::team::MemberSpec,
    /// 이미 있는 팀원. 안내에 넣는다.
    pub mates: Vec<crate::team::Mate>,
    /// 리더로 띄울 때만: 서버가 만든 비밀값. 리더 세션 환경(`PITWALL_LEADER_KEY`)에만 간다.
    pub leader_key: Option<String>,
}

// 비밀값이 로그에 새지 않게 값은 찍지 않는다.
impl std::fmt::Debug for TeamLaunch {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TeamLaunch")
            .field("id", &self.id)
            .field("name", &self.name)
            .field("member", &self.member)
            .field("mates", &self.mates)
            .field("leader", &self.leader_key.is_some())
            .finish()
    }
}

/// [`Launcher::launch_with_team`] 결과.
#[derive(Debug, Clone)]
pub struct Launched {
    pub timing: LaunchTiming,
    pub session: Session,
    /// 팀 안내를 실행 인자로 넘겼는지. 배치 파일이면 허브에서 안내를 따로 보낸다.
    pub brief_in_args: bool,
}

#[derive(Debug, thiserror::Error)]
pub enum LaunchError {
    #[error("project not found")]
    ProjectNotFound,
    #[error(transparent)]
    Branch(#[from] BranchError),
    #[error("invalid base: {0}")]
    InvalidBase(String),
    #[error("worktree path is required")]
    MissingWorktree,
    #[error("not a worktree of this project: {0}")]
    UnknownWorktree(PathBuf),
    #[error(
        "the first prompt contains characters that cmd.exe would interpret (\" % ^ & | < > ! ( ) or a newline); start without a prompt and type it in the terminal"
    )]
    UnsafePrompt,
    #[error("opening a past conversation needs an existing folder and no first prompt")]
    InvalidResume,
    #[error(transparent)]
    Git(#[from] GitError),
    #[error("'{0}' was not found in PATH")]
    ProgramNotFound(String),
    #[error("codex_updating")]
    CodexUpdating,
    #[error(transparent)]
    Spawn(PtyError),
}

#[derive(Debug, thiserror::Error)]
pub enum PtyAccessError {
    #[error("session not found")]
    NotFound,
    #[error(transparent)]
    Pty(#[from] PtyError),
}

/// owned 세션 관리자. 보드와 PTY를 함께 다룬다.
pub struct Launcher {
    board: Arc<Board>,
    ptys: PtyManager,
    /// 실행할 프로그램 이름이나 경로. 기본 `claude`. 테스트에서 셸로 바꾼다.
    program: String,
    /// Codex 세션에 띄울 프로그램. 기본 `codex` (DESIGN.md 4.8).
    codex_program: String,
    /// 시작 직전부터 프로세스 종료까지 공유한다. 업데이트 때만 배타적으로 잡는다.
    codex_use: Arc<RwLock<()>>,
    /// codex가 [`CODEX_CONTEXT_TITLE`]을 받는지. 첫 Codex 세션에서 한 번 물어보고 기억한다.
    codex_context: Arc<Mutex<Option<bool>>>,
    /// 세션 hook 설정 파일 (DESIGN.md 4.5 "세션 hook"). 있으면 `claude --settings <이 파일>`로 띄운다.
    session_settings: Option<PathBuf>,
    /// 고른 뒤 아직 보드에 등록하지 않은 서킷 이름(소문자). 이름 고르기만 이 잠금 안에서 하고
    /// git·`worktree add`·띄우기는 잠금 밖에서 해서 여러 세션이 함께 시작된다 (DESIGN.md 4.6).
    reserved: Mutex<HashSet<String>>,
    /// `git worktree add`는 한 번에 하나: 기준이 원격 브랜치면 git이 `.git/config`에 추적 설정을 쓰는데
    /// 동시에 쓰면 `config.lock`에 막혀 실패한다. 메인 폴더·기존 worktree 시작은 기다리지 않는다.
    worktree_add: Mutex<()>,
    /// 서버 정상 종료 중([`Launcher::end_all`]). 그 뒤 끝난 세션은 보드에 알리지 않는다.
    shutting_down: Arc<AtomicBool>,
    /// 팀원에게 `PITWALL_EXE`로 알려 줄 이 서버의 exe. 없으면 `current_exe()`.
    exe: Option<PathBuf>,
    /// 세션 hook 비밀값의 바탕(256비트, 메모리만). tag와 섞어 [`Launcher::hook_key`]를 만든다 (DESIGN.md 4.5).
    hook_secret: [u8; 32],
    /// 띄운 claude exe·입력 상태(tag별). 새 버전 적용 때 다시 켤 세션을 고른다 ([`crate::claude_update`]).
    pub(crate) restart: Mutex<std::collections::HashMap<Uuid, crate::claude_update::Tracked>>,
    /// exe 경로마다 지난번 본 모습. 두 번 잇달아 같은 새 모습이어야 바뀐 것으로 본다(쓰는 중인 파일 거르기).
    pub(crate) restart_seen:
        Mutex<std::collections::HashMap<PathBuf, Option<crate::claude_update::ExeStamp>>>,
    /// 테스트용: [`Self::stop_and_wait`]가 끝나자마자 서버가 끝나기 시작한 것처럼 한다.
    #[cfg(test)]
    shut_after_stop: AtomicBool,
}

impl Launcher {
    pub fn new(board: Arc<Board>) -> Self {
        Launcher::with_programs(board, "claude", "codex")
    }

    /// 두 에이전트 모두 `program`으로 띄운다(테스트).
    pub fn with_program(board: Arc<Board>, program: impl Into<String>) -> Self {
        let program = program.into();
        Launcher::with_programs(board, program.clone(), program)
    }

    pub fn with_programs(
        board: Arc<Board>,
        claude: impl Into<String>,
        codex: impl Into<String>,
    ) -> Self {
        Launcher {
            board,
            ptys: PtyManager::default(),
            program: claude.into(),
            codex_program: codex.into(),
            codex_use: Arc::default(),
            codex_context: Arc::default(),
            session_settings: None,
            reserved: Mutex::new(HashSet::new()),
            worktree_add: Mutex::new(()),
            shutting_down: Arc::new(AtomicBool::new(false)),
            exe: None,
            hook_secret: new_hook_secret(),
            restart: Mutex::default(),
            restart_seen: Mutex::default(),
            #[cfg(test)]
            shut_after_stop: AtomicBool::new(false),
        }
    }

    /// tag의 세션 hook 비밀값(`PITWALL_HOOK_KEY`, 64자 hex). 그 tag의 `/hooks/*`에만 통한다.
    pub fn hook_key(&self, tag: Uuid) -> String {
        use sha2::{Digest, Sha256};
        let mut h = Sha256::new();
        h.update(self.hook_secret);
        h.update(tag.as_bytes());
        h.finalize().iter().map(|b| format!("{b:02x}")).collect()
    }

    /// `key`가 tag의 세션 hook 비밀값인지. 맞는 앞부분의 길이를 시간으로 알리지 않는다.
    pub fn is_hook_key(&self, tag: Uuid, key: &str) -> bool {
        let want = self.hook_key(tag);
        want.len() == key.len()
            && want
                .bytes()
                .zip(key.bytes())
                .fold(0u8, |acc, (x, y)| acc | (x ^ y))
                == 0
    }

    /// 팀원 안내·환경에 쓸 exe 경로를 정한다(테스트용). 기본은 `std::env::current_exe()`.
    pub fn with_exe(mut self, exe: PathBuf) -> Self {
        self.exe = Some(exe);
        self
    }

    fn pitwall_exe(&self) -> PathBuf {
        self.exe
            .clone()
            .or_else(|| std::env::current_exe().ok())
            .unwrap_or_else(|| PathBuf::from("pitwall"))
    }

    /// 세션 hook을 켠다. 경로에 cmd가 다시 해석하는 문자가 있으면 켜지 않는다
    /// (`claude.cmd`로 띄우면 인자가 cmd를 거친다. 4.5 첫 지시 규칙과 같다).
    /// 켜졌는지는 [`Launcher::uses_session_hooks`]로 본다(로그는 부르는 쪽이 남긴다).
    pub fn with_session_settings(mut self, path: PathBuf) -> Self {
        if !path.to_string_lossy().chars().any(is_cmd_special) {
            self.session_settings = Some(path);
        }
        self
    }

    /// 살아 있는 세션 Job 안 프로세스를 `path`(`<PITWALL_HOME>/jobs.json`)에 적어 둔다.
    /// 서버가 죽은 뒤 다음 시작이 [`crate::job_ledger::end_leftovers`]로 끝낸다 (DESIGN.md 4.5). Windows만.
    #[cfg(windows)]
    pub fn with_job_ledger(self, path: PathBuf) -> Self {
        self.ptys.set_job_ledger(path);
        self
    }

    /// owned 세션을 세션 hook으로 띄우는지. 켜져 있으면 서버는 owned 세션의 전역 hook 이벤트를 버린다.
    pub fn uses_session_hooks(&self) -> bool {
        self.session_settings.is_some()
    }

    /// 띄울 프로그램과 앞붙이 인자. claude는 npm 심(`claude.cmd`)이면 안의 exe를 바로 띄운다 (DESIGN.md 4.5).
    /// codex는 npm 심(`codex.cmd`)이면 node로 `codex.js`를 띄운다 (4.8). 못 풀면 심 그대로.
    fn find_program(&self, agent: Agent) -> Result<(PathBuf, Vec<String>), LaunchError> {
        let name = match agent {
            Agent::Claude => &self.program,
            Agent::Codex => &self.codex_program,
        };
        let found =
            pty::find_program(name).ok_or_else(|| LaunchError::ProgramNotFound(name.clone()))?;
        Ok(match agent {
            Agent::Claude => (pty::unwrap_npm_shim(found), Vec::new()),
            Agent::Codex => {
                pty::unwrap_node_shim(&found, pty::CODEX_NPM_SCRIPT).unwrap_or((found, Vec::new()))
            }
        })
    }

    /// 세션 hook 파일. 세션 hook을 쓰지 않으면 None.
    pub fn session_settings_file(&self) -> Option<&Path> {
        self.session_settings.as_deref()
    }

    /// 지금 띄우게 될 claude exe. 없으면 None.
    pub fn claude_exe(&self) -> Option<PathBuf> {
        self.find_program(Agent::Claude).ok().map(|(exe, _)| exe)
    }

    fn reserve_codex(&self, agent: Agent) -> Result<Option<OwnedRwLockReadGuard<()>>, LaunchError> {
        (agent == Agent::Codex)
            .then(|| self.acquire_codex())
            .transpose()
    }

    /// 로그인 확인과 기록 정리도 CLI를 쓰는 동안 설치와 겹치지 않게 한다.
    pub fn acquire_codex(&self) -> Result<OwnedRwLockReadGuard<()>, LaunchError> {
        self.codex_use
            .clone()
            .try_read_owned()
            .map_err(|_| LaunchError::CodexUpdating)
    }

    /// 디스크 정리와 업데이트에 쓸 프로그램. PATH에 codex가 없으면 None.
    /// 배치 파일(풀지 못한 npm 심)은 인자를 cmd가 다시 읽으므로 쓰지 않는다.
    pub fn codex_cli(&self) -> Option<crate::maintenance::CodexCli> {
        let (program, pre) = self.find_program(Agent::Codex).ok()?;
        (!is_batch(&program)).then_some(crate::maintenance::CodexCli { program, pre })
    }

    /// codex가 컨텍스트 제목 옵션을 받는지 (DESIGN.md 4.8). 모르는 옵션이면 codex가 바로 끝나므로 먼저 본다.
    fn codex_takes_context_title(&self, program: &Path, pre: &[String]) -> bool {
        // 배치 파일은 cmd가 인자의 따옴표를 다시 읽는다.
        if is_batch(program) {
            return false;
        }
        let mut known = self.codex_context.lock().unwrap_or_else(|e| e.into_inner());
        *known.get_or_insert_with(|| {
            let mut cmd = crate::process::command(program);
            cmd.args(pre)
                .args(CODEX_CONTEXT_TITLE)
                .arg("--version")
                .stdin(std::process::Stdio::null());
            crate::process::output_with_timeout(&mut cmd, CODEX_CHECK_TIMEOUT)
                .is_ok_and(|o| o.status.success() && o.stdout.starts_with(b"codex"))
        })
    }

    /// 세션을 만든다. 실패하면 세션을 남기지 않는다. 블로킹(git, 프로세스 실행).
    /// [`timing_log`]가 켜져 있으면 단계별 시간을 로그에 남긴다(숫자와 위치 종류만, 경로·브랜치·첫 지시 없음).
    pub fn launch(&self, req: &LaunchRequest) -> Result<Session, LaunchError> {
        Ok(self.launch_with_team(req, None)?.session)
    }

    /// [`Self::launch`]에 팀 합류를 더한다. `team`이 있고 이전 대화 열기(`resume`)가 아니면 팀원으로 띄운다
    /// (DESIGN.md 4.5, 4.9): 팀 인자와 `PITWALL_EXE`·`PITWALL_TEAM` 환경. 팀 확인은 부르는 쪽 몫이다.
    pub fn launch_with_team(
        &self,
        req: &LaunchRequest,
        team: Option<&TeamLaunch>,
    ) -> Result<Launched, LaunchError> {
        let (session, t, brief_in_args) = self.launch_inner(req, team)?;
        let launched = Launched {
            timing: t,
            session,
            brief_in_args,
        };
        if !timing_log() {
            return Ok(launched);
        }
        let t = &launched.timing;
        tracing::info!(
            session = %launched.session.id,
            location = t.location,
            path_ms = t.path_ms,
            git_ms = t.git_ms,
            git_calls = t.git_calls,
            worktree_add_ms = t.worktree_add_ms,
            include_ms = t.include_ms,
            include_skipped = t.include_skipped,
            spawn_ms = t.spawn_ms,
            total_ms = t.total_ms,
            "session launch timing"
        );
        Ok(launched)
    }

    /// [`Self::launch`]와 같고 단계별 시간을 돌려준다.
    #[cfg(test)]
    pub(crate) fn launch_timed(
        &self,
        req: &LaunchRequest,
    ) -> Result<(Session, LaunchTiming), LaunchError> {
        let (session, t, _) = self.launch_inner(req, None)?;
        Ok((session, t))
    }

    fn launch_inner(
        &self,
        req: &LaunchRequest,
        team: Option<&TeamLaunch>,
    ) -> Result<(Session, LaunchTiming, bool), LaunchError> {
        let started = Instant::now();
        let calls = git::calls_on_this_thread();
        let mut t = LaunchTiming::default();
        let project = self
            .board
            .project(&req.project_id)
            .ok_or(LaunchError::ProjectNotFound)?;
        // worktree를 만들기 전에 실패할 수 있는 것을 먼저 검사한다.
        let usage = self.reserve_codex(req.agent)?;
        let (program, pre) = self.find_program(req.agent)?;
        t.path_ms = ms(started);
        let git_started = Instant::now();
        let prompt = req
            .prompt
            .as_deref()
            .map(str::trim)
            .filter(|p| !p.is_empty());
        if req.resume && (prompt.is_some() || req.location == Location::NewWorktree) {
            return Err(LaunchError::InvalidResume);
        }
        // 프로젝트가 git 맨 위 폴더가 아니면(저장소 아님, 더 큰 저장소의 하위 폴더) worktree를 만들지 않고
        // 메인 폴더에서 띄운다 (DESIGN.md 4.6).
        let location = if req.location == Location::NewWorktree && !git::is_repo_root(&project.path)
        {
            Location::MainFolder
        } else {
            req.location
        };
        if let Some(p) = prompt {
            check_prompt(&program, p)?;
        }
        // 서킷 이름이 필요한 위치(이름 없는 새 worktree, 메인 폴더)는 이름을 등록까지 잡아 둔다:
        // 함께 시작한 두 세션이 같은 이름을 갖지 않게. 잡아 둔 이름은 이 함수를 나가면 놓는다.
        let explicit = req.branch.as_deref().is_some_and(|b| !b.trim().is_empty());
        let auto = match location {
            Location::NewWorktree if !explicit => Some(self.reserve_name(&project)),
            Location::MainFolder => Some(self.reserve_name(&project)),
            _ => None,
        };
        let auto_name = auto.as_ref().map(|r| r.name().to_owned());
        let (workspace, branch) = resolve_workspace(
            &project,
            location,
            req,
            auto_name.clone(),
            auto.as_ref().and_then(|r| r.current.clone()),
            &self.worktree_add,
            &mut t,
        )?;
        // 메인 폴더 세션은 브랜치가 모두 같으니 서킷 이름을 세션 이름으로 붙인다 (DESIGN.md 4.6).
        // 사용자가 정한 팀원 이름이 있으면 그것을 쓴다.
        let name = team
            .and_then(|t| t.member.name.clone())
            .or_else(|| auto_name.filter(|_| location == Location::MainFolder));
        t.git_ms = ms(git_started);
        let spawn_started = Instant::now();
        // 이전 대화 열기는 팀원이 아니다(서버가 team+resume을 거절한다). 여기서는 팀 인자를 붙이지 않는다.
        let member = team.filter(|_| !req.resume);
        let exe = self.pitwall_exe();
        let (mut args, mut env, mut brief_in_args) = (Vec::new(), Vec::new(), false);
        let mut first = None;
        if let Some(team) = member {
            env = team_env(&exe, &team.id, team.leader_key.as_deref());
            match req.agent {
                Agent::Claude => {
                    (args, brief_in_args) = team_launch_args(&program, &exe, team, name.as_deref());
                }
                Agent::Codex if !is_batch(&program) => {
                    first = Some(codex_team_prompt(&exe, team, name.as_deref(), prompt));
                    brief_in_args = true;
                }
                Agent::Codex => {}
            }
        }
        let args = match req.agent {
            Agent::Claude => claude_launch_args(req.claude_permission, args, prompt, req.resume),
            Agent::Codex => {
                args.extend(codex_args(
                    first.as_deref().or(prompt),
                    req.resume,
                    req.codex_reviewer,
                ));
                args
            }
        };
        let session = self.spawn_owned(
            &project.id,
            None,
            req.agent,
            usage,
            (program, pre),
            workspace,
            branch,
            name,
            args,
            env,
            req.claude_permission == Some(ClaudePermission::Bypass),
        )?;
        t.spawn_ms = ms(spawn_started);
        t.location = location.label();
        t.git_calls = git::calls_on_this_thread().wrapping_sub(calls);
        t.total_ms = ms(started);
        Ok((session, t, brief_in_args))
    }

    /// 지정한 프로젝트의 작업 폴더에서 에이전트를 띄운다. 복원할 때는 첫 훅까지 원래 대화 id를 보관한다.
    /// 폴더 검사와 인자 검사는 호출한 쪽이 한다. 브랜치는 그 폴더의 지금 브랜치. 블로킹.
    pub fn launch_in(
        &self,
        project_id: &str,
        resuming: Option<&str>,
        workspace: PathBuf,
        agent: Agent,
        args: Vec<String>,
    ) -> Result<Session, LaunchError> {
        let usage = self.reserve_codex(agent)?;
        let program = self.find_program(agent)?;
        let branch = git::current_branch(&workspace);
        self.spawn_owned(
            project_id,
            resuming,
            agent,
            usage,
            program,
            workspace,
            branch,
            None,
            args,
            Vec::new(),
            false,
        )
    }

    /// PTY로 띄우고 보드에 등록한다. 띄우기가 실패하면 등록하지 않는다.
    /// 등록은 띄운 뒤에 한다: 보드에 보이면 앱이 바로 칸을 열어 attach·resize를 보내는데, 그때 PTY가 없으면
    /// 서버가 버려 화면이 빈 채로 남았다(띄우기가 느린 PC에서 프로젝트의 첫 세션). claude의 첫 hook은 그보다 한참 늦다.
    /// 새 worktree를 찾을 때 그 프로젝트의 worktree 목록만 다시 읽는다.
    /// `name`이 있으면 등록하면서 세션 이름으로 붙인다(탭 이름 바꾸기와 같은 값).
    #[allow(clippy::too_many_arguments)]
    fn spawn_owned(
        &self,
        project_id: &str,
        resuming: Option<&str>,
        agent: Agent,
        usage: Option<OwnedRwLockReadGuard<()>>,
        (program, pre): (PathBuf, Vec<String>),
        workspace: PathBuf,
        branch: Option<String>,
        name: Option<String>,
        args: Vec<String>,
        env: Vec<(String, String)>,
        bypass: bool,
    ) -> Result<Session, LaunchError> {
        if self.board.project(project_id).is_none() {
            return Err(LaunchError::ProjectNotFound);
        }
        let tag = Uuid::new_v4();
        let gate = Arc::new(ExitGate::default());
        let board = self.board.clone();
        let shutting_down = self.shutting_down.clone();
        let mut pre = pre;
        let mut on_context: Option<pty::ContextCallback> = None;
        let mut codex_context = None;
        if agent == Agent::Codex && self.codex_takes_context_title(&program, &pre) {
            pre.extend(CODEX_CONTEXT_TITLE.map(str::to_owned));
            let board = self.board.clone();
            let id = tag.to_string();
            on_context = Some(Box::new(move |percent| {
                board.set_context(&id, Some(tag), Some(f64::from(percent)));
            }));
            codex_context = Some(self.codex_context.clone());
        }
        let started = Instant::now();
        // 띄우기 전에 exe 모습을 기억한다: 그 사이 업데이트돼도 옛 버전으로 뜬 것으로 본다.
        let tracked = (agent == Agent::Claude)
            .then(|| crate::claude_update::Tracked::new(program.clone(), bypass, started));
        let mut spec = agent_spec(
            agent,
            program,
            pre,
            workspace.clone(),
            self.session_settings.as_deref(),
            args,
            env,
        );
        add_hook_key(&mut spec, self.hook_key(tag));
        let exit_gate = gate.clone();
        self.ptys
            .spawn_with_context(
                tag,
                spec,
                Box::new(move |success, code| {
                    let _usage = usage;
                    // 바로 실패했으면 그사이 codex가 바뀌었을 수 있다. 다음 세션에서 다시 물어본다.
                    if let Some(known) = codex_context
                        && !success
                        && started.elapsed() < CODEX_CHECK_TIMEOUT
                    {
                        *known.lock().unwrap_or_else(|e| e.into_inner()) = None;
                    }
                    if exit_gate.exited((success, code)) {
                        report_exit(&board, &shutting_down, tag, (success, code));
                    }
                }),
                on_context,
            )
            .map_err(LaunchError::Spawn)?;
        let now = Timestamp::now();
        let Some(session) = self.board.register_owned_with(
            Some(project_id),
            tag,
            workspace,
            branch,
            name,
            agent,
            now,
            resuming,
        ) else {
            // 프로세스를 띄우는 동안 등록 해제됐으면 보드에 올리지 않고 바로 정리한다.
            let _ = self.ptys.kill(tag);
            self.ptys.remove(tag);
            return Err(LaunchError::ProjectNotFound);
        };
        if let Some(t) = tracked {
            self.restart
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .insert(tag, t);
        }
        if let Some(success) = gate.registered() {
            report_exit(&self.board, &self.shutting_down, tag, success);
        }
        Ok(session)
    }
}

/// owned 프로세스가 끝났음을 보드에 알린다. 서버가 끝내서 끝난 세션은 서버가 그냥 죽었을 때처럼 상태를 두어
/// 다음 실행의 [이어서 하기]에 끊긴 세션으로 나오게 한다(`failed`면 기록이 지워질 수 있다).
fn report_exit(board: &Board, shutting_down: &AtomicBool, tag: Uuid, (success, code): (bool, i64)) {
    if !shutting_down.load(Ordering::SeqCst) {
        board.process_exited_with_code(tag, success, Some(code), Timestamp::now());
    }
}

/// 띄운 프로세스가 보드 등록보다 먼저 끝났을 때를 위한 자리. 종료는 등록한 뒤 꼭 한 번 알린다.
#[derive(Default)]
struct ExitGate(Mutex<GateState>);

#[derive(Default)]
enum GateState {
    #[default]
    Waiting,
    Registered,
    Exited((bool, i64)),
}

impl ExitGate {
    /// 프로세스가 끝났다. 이미 등록했으면 true(지금 알린다), 아니면 등록 때까지 미룬다.
    fn exited(&self, success: (bool, i64)) -> bool {
        let mut g = self.0.lock().unwrap_or_else(|e| e.into_inner());
        match *g {
            GateState::Registered => true,
            _ => {
                *g = GateState::Exited(success);
                false
            }
        }
    }

    /// 보드에 등록했다. 그 전에 끝났으면 그 결과(지금 알린다).
    fn registered(&self) -> Option<(bool, i64)> {
        let mut g = self.0.lock().unwrap_or_else(|e| e.into_inner());
        match std::mem::replace(&mut *g, GateState::Registered) {
            GateState::Exited(success) => Some(success),
            _ => None,
        }
    }
}

impl Launcher {
    /// 중지: 상태를 `stopped`로 바꾸고 프로세스를 죽인다.
    pub fn stop(&self, id: &str) -> Result<(), StopError> {
        let tag = self.board.stop(id, Timestamp::now())?;
        // PTY가 없거나 이미 끝났으면 죽일 것이 없다. 종료 결과는 종료 콜백이 반영한다.
        let _ = self.ptys.kill(tag);
        Ok(())
    }

    /// [`Self::stop`] 뒤 프로세스가 끝나 보드에 반영될 때까지 50ms 간격으로 기다린다. 블로킹.
    /// 시간 안에 끝났으면 true. 중지할 세션이 없으면 false.
    pub fn stop_and_wait(&self, id: &str, timeout: Duration) -> bool {
        let Some(tag) = self.board.owned_tag(id) else {
            return false;
        };
        if self.stop(&tag.to_string()).is_err() {
            return false;
        }
        let deadline = Instant::now() + timeout;
        loop {
            let exited = self
                .board
                .sessions(None)
                .iter()
                .find(|s| s.origin.tag() == tag)
                .map_or_else(
                    // 그사이 보드에서 지웠으면 끝난 PTY만 지워지므로 PTY가 없을 때만 끝난 것으로 본다.
                    || self.ptys.pid(tag).is_none(),
                    |s| s.exit_code.is_some(),
                );
            if exited {
                #[cfg(test)]
                if self.shut_after_stop.load(Ordering::SeqCst) {
                    self.shutting_down.store(true, Ordering::SeqCst);
                }
                return true;
            }
            let now = Instant::now();
            if now >= deadline {
                return false;
            }
            std::thread::sleep((deadline - now).min(Duration::from_millis(50)));
        }
    }

    /// 보드에서 빠진 세션의 남은 PTY(마지막 화면)와 재시작 기억을 지운다.
    pub(crate) fn drop_leftover(&self, tag: Uuid) {
        self.ptys.remove(tag);
        self.forget_restart(tag);
    }

    /// 테스트용: 프로세스가 끝나도 보드에 알리지 않는다(끝나지 않는 프로세스 흉내).
    #[cfg(test)]
    pub(crate) fn hold_exit_reports(&self) {
        self.shutting_down.store(true, Ordering::SeqCst);
    }

    /// 테스트용: 옛 프로세스가 끝난 직후 서버가 끝나기 시작한다.
    #[cfg(test)]
    pub(crate) fn shut_down_after_stop(&self) {
        self.shut_after_stop.store(true, Ordering::SeqCst);
    }

    /// 서버를 정상 종료할 때: 살아 있는 세션 프로세스를 [`PtyManager::kill_all`]로 끝낸다.
    /// 상태는 바꾸지 않고, 끝난 세션의 종료도 보드에 알리지 않는다. 서버가 그냥 죽었을 때와 같이
    /// 다음 실행의 [이어서 하기]에 끊긴 세션으로 나온다(`stopped`·`failed`로 바꾸면 빠지거나 지워진다).
    pub fn end_all(&self) {
        self.shutting_down.store(true, Ordering::SeqCst);
        self.ptys.kill_all();
    }

    /// owned 세션들을 중지하고 보드에서 지운다(프로젝트 해제, DESIGN.md 6.1). 이미 끝났거나 없는 세션은 지우기만 한다.
    pub fn end_and_dismiss(&self, ids: &[String]) {
        for id in ids {
            if self.board.owned_tag(id).is_none() {
                continue;
            }
            let _ = self.stop(id);
            let _ = self.dismiss(id);
        }
    }

    /// 끝난 세션을 보드에서 지운다. owned면 마지막 화면용 PTY도 같이 지운다 (DESIGN.md M6.7).
    pub fn dismiss(&self, id: &str) -> Result<(), DismissError> {
        let tag = self.board.owned_tag(id);
        self.board.dismiss(id)?;
        if let Some(tag) = tag {
            self.ptys.remove(tag);
            self.forget_restart(tag);
        }
        Ok(())
    }

    /// owned 세션이 띄운 프로세스 id.
    pub fn pid(&self, id: &str) -> Option<u32> {
        self.ptys.pid(self.tag(id).ok()?)
    }

    /// `pid` 프로세스나 그 조상을 띄운 owned 세션 tag (DESIGN.md 4.8, Codex hook 묶기).
    pub fn tag_of_process(&self, pid: u32) -> Option<Uuid> {
        self.ptys.tag_of_process(pid)
    }

    /// 살아 있는 세션 프로세스가 있는지. 없으면 세션 안에서 온 요청도 없다.
    pub fn any_live(&self) -> bool {
        self.ptys.any_live()
    }

    /// `pid`가 든 살아 있는 세션의 tag (DESIGN.md 7장 12).
    pub fn session_of_process(&self, pid: u32) -> Option<Uuid> {
        self.ptys.session_of_process(pid)
    }

    fn tag(&self, id: &str) -> Result<Uuid, PtyAccessError> {
        self.board.owned_tag(id).ok_or(PtyAccessError::NotFound)
    }

    pub fn attach(&self, id: &str) -> Result<(Uuid, Attachment), PtyAccessError> {
        let tag = self.tag(id)?;
        Ok((tag, self.ptys.attach(tag)?))
    }

    /// 서버가 끝나는 중이다(`end_all` 이후). 새로 띄우지 않는다.
    pub fn is_shutting_down(&self) -> bool {
        self.shutting_down.load(Ordering::SeqCst)
    }

    /// 입력을 그대로 PTY 입력 큐에 넣는다. 기다리지 않는다 ([`PtyManager::write`]).
    pub fn input(&self, id: &str, data: &[u8]) -> Result<(), PtyAccessError> {
        let tag = self.tag(id)?;
        self.note_input(tag, data);
        Ok(self.ptys.write(tag, data)?)
    }

    /// 리뷰 입력은 선택한 터미널과 대화를 모두 확인하고 큐에 들어갔을 때만 성공한다.
    pub fn review_input(&self, tag: &str, conversation: &str, data: &[u8]) -> bool {
        let Ok(tag) = Uuid::parse_str(tag) else {
            return false;
        };
        self.board.with_review_target(conversation, tag, || {
            let ok = self.ptys.write(tag, data).is_ok();
            if ok {
                self.note_input(tag, data);
            }
            ok
        })
    }

    pub fn resize(&self, id: &str, cols: u16, rows: u16) -> Result<(), PtyAccessError> {
        let tag = self.tag(id)?;
        Ok(self.ptys.resize(tag, cols, rows)?)
    }

    /// PTY 수와 보관 화면 바이트 합계 (M6.9 pitwall 상태).
    pub fn pty_stats(&self) -> crate::pty::PtyStats {
        self.ptys.stats()
    }

    pub fn board(&self) -> &Arc<Board> {
        &self.board
    }
}

/// 새 세션의 claude 인자(세션 hook 앞붙이기 전). 첫 지시는 `--` 뒤 한 인자로, 이전 대화 열기는 id 없는 `--resume`.
/// `--`가 있어야 `-`로 시작하는 첫 지시가 claude 옵션으로 읽히지 않는다 (DESIGN.md 4.5).
/// 첫 지시는 늘 맨 끝이다. [`with_settings`]는 앞에만 붙인다.
fn claude_args(prompt: Option<&str>, resume: bool) -> Vec<String> {
    if resume {
        return vec!["--resume".to_owned()];
    }
    match prompt {
        Some(p) => vec!["--".to_owned(), p.to_owned()],
        None => Vec::new(),
    }
}

/// 권한 모드 인자. 없으면 아무것도 붙이지 않는다(Claude 설정 그대로).
fn permission_args(mode: Option<ClaudePermission>) -> Vec<String> {
    let Some(mode) = mode else {
        return Vec::new();
    };
    let value = match mode {
        ClaudePermission::AcceptEdits => "acceptEdits",
        ClaudePermission::Auto => "auto",
        ClaudePermission::Bypass => "bypassPermissions",
    };
    vec!["--permission-mode".to_owned(), value.to_owned()]
}

/// 새 Claude 세션 인자(세션 hook 앞붙이기 전): 권한 모드 → 팀 인자 → `--resume` 또는 `--` 첫 지시.
fn claude_launch_args(
    mode: Option<ClaudePermission>,
    team: Vec<String>,
    prompt: Option<&str>,
    resume: bool,
) -> Vec<String> {
    let mut args = permission_args(mode);
    args.extend(team);
    args.extend(claude_args(prompt, resume));
    args
}

// Codex는 첫 지시를 제출해야 전역 hook이 세션과 연결된다.
fn codex_team_prompt(
    exe: &Path,
    team: &TeamLaunch,
    name: Option<&str>,
    prompt: Option<&str>,
) -> String {
    let mut text = team_brief(
        exe,
        &team.name,
        name,
        team.member.duty.as_deref(),
        &team.mates,
    );
    if let Some(prompt) = prompt {
        text.push('\n');
        text.push_str(prompt);
    }
    text
}

/// 팀원 실행 인자와, 팀 안내(`--append-system-prompt`)까지 인자로 넘겼는지 (DESIGN.md 4.5).
/// claude가 `.cmd`/`.bat`이면 cmd가 `" ( )`를 다시 해석하므로 안전한 `--disallowedTools`만 주고
/// 허용 규칙과 안내는 뺀다(`false`). 그때 안내는 부르는 쪽이 첫 입력으로 보낸다.
fn team_launch_args(
    program: &Path,
    exe: &Path,
    team: &TeamLaunch,
    name: Option<&str>,
) -> (Vec<String>, bool) {
    let allow_rules = !is_batch(program);
    let leader = team.leader_key.is_some();
    let brief = match (allow_rules, leader) {
        (false, _) => String::new(),
        (true, true) => leader_brief_via(Via::Tools, exe, &team.name, name, &team.mates),
        (true, false) => team_brief_via(
            Via::Tools,
            exe,
            &team.name,
            name,
            team.member.duty.as_deref(),
            &team.mates,
        ),
    };
    (team_args(exe, &brief, allow_rules, leader), allow_rules)
}

/// 팀원이 미리 허용받는 팀 명령. 리더는 `LEADER_ONLY`도 받는다.
const MEMBER_CMDS: [&str; 5] = ["send:*", "members", "tasks", "done:*", "failed:*"];
const LEADER_ONLY: [&str; 5] = ["plan:*", "task:*", "ask:*", "approve:*", "deny:*"];

/// 팀원 세션에만 붙이는 MCP 서버 (`pitwall mcp`, DESIGN.md 4.5). 비밀값은 싣지 않고 환경 변수 이름만
/// `${…}`로 적는다(Claude Code가 세션 환경에서 채운다). 리더만 리더 키 자리를 받는다.
fn team_mcp_config(exe: &Path, leader: bool) -> String {
    let mut env = serde_json::json!({
        "PITWALL_SESSION_TAG": format!("${{{}}}", crate::pty::SESSION_TAG_ENV),
        "PITWALL_HOME": "${PITWALL_HOME:-}",
    });
    if leader {
        env["PITWALL_LEADER_KEY"] = "${PITWALL_LEADER_KEY}".into();
    }
    serde_json::json!({
        "mcpServers": {
            "pitwall": {
                "type": "stdio",
                "command": exe.display().to_string(),
                "args": ["mcp"],
                "env": env,
                "alwaysLoad": true,
            }
        }
    })
    .to_string()
}

/// 팀원 인자: 기본 팀 도구 막기, pitwall MCP 도구와 허용 규칙(팀 명령만), 안내 덧붙이기.
/// 셸 규칙은 MCP 서버가 뜨지 않았을 때를 위한 Bash 것만 둔다. PowerShell `& "<exe>"`에는
/// 와일드카드 허용 규칙이 맞지 않는다(DESIGN.md 결정 기록 2026-12-19).
fn team_args(exe: &Path, brief: &str, allow_rules: bool, leader: bool) -> Vec<String> {
    let mut args = vec![
        "--disallowedTools".to_owned(),
        "SendMessage".to_owned(),
        "ListAgents".to_owned(),
    ];
    if allow_rules {
        args.push("--mcp-config".to_owned());
        args.push(team_mcp_config(exe, leader));
        let posix = paths::git_bash_form(exe);
        let exe = exe.display();
        let cmds: Vec<&str> = MEMBER_CMDS
            .into_iter()
            .chain(LEADER_ONLY.into_iter().filter(|_| leader))
            .collect();
        args.push("--allowedTools".to_owned());
        args.push("mcp__pitwall__*".to_owned());
        for cmd in &cmds {
            args.push(format!("Bash(\"{exe}\" team {cmd})"));
        }
        // Git Bash에서는 `/c/…`로 바꿔 쓴다. Bash 규칙은 글자 그대로 맞춘다 (DESIGN.md 4.5).
        if let Some(posix) = posix {
            for cmd in &cmds {
                args.push(format!("Bash(\"{posix}\" team {cmd})"));
            }
        }
        args.push("--append-system-prompt".to_owned());
        args.push(brief.to_owned());
    }
    args
}

/// 팀원에게만 심는 환경. 리더에게는 비밀값이 더해진다.
fn team_env(exe: &Path, team_id: &str, leader_key: Option<&str>) -> Vec<(String, String)> {
    let mut env = vec![
        ("PITWALL_EXE".to_owned(), exe.to_string_lossy().into_owned()),
        ("PITWALL_TEAM".to_owned(), team_id.to_owned()),
    ];
    if let Some(key) = leader_key {
        env.push(("PITWALL_LEADER_KEY".to_owned(), key.to_owned()));
    }
    env
}

/// Codex가 터미널 제목에 컨텍스트 사용률(`Context N% used`)만 쓰게 하는 인자 (DESIGN.md 4.8).
/// 이 세션에만 적용되고 사용자의 `config.toml`은 바뀌지 않는다. 다른 인자(`resume`, `--`)보다 앞에 둔다.
const CODEX_CONTEXT_TITLE: [&str; 2] = ["-c", r#"tui.terminal_title=["context-used"]"#];
/// 옵션을 받는지 묻는 실행의 제한 시간(보통 0.1초).
const CODEX_CHECK_TIMEOUT: Duration = Duration::from_secs(3);

/// 새 세션의 codex 인자. 첫 지시는 `--` 뒤 한 인자, 이전 대화 열기는 `resume`(고르기 화면) (DESIGN.md 4.8).
fn codex_args(prompt: Option<&str>, resume: bool, reviewer: Option<CodexReviewer>) -> Vec<String> {
    let mut args = Vec::new();
    if let Some(reviewer) = reviewer {
        let setting = match reviewer {
            CodexReviewer::User => "approvals_reviewer=user",
            CodexReviewer::AutoReview => "approvals_reviewer=auto_review",
        };
        args.extend(["--ask-for-approval", "on-request", "-c", setting].map(str::to_owned));
    }
    if resume {
        args.push("resume".to_owned());
    } else if let Some(p) = prompt {
        args.extend(["--".to_owned(), p.to_owned()]);
    }
    args
}

/// 에이전트별 실행 명령. Codex는 세션 hook이 없어 `settings`를 쓰지 않는다(전역 hook + tag로 묶는다).
/// `pre`(npm 심을 푼 스크립트)는 맨 앞에 둔다.
/// 서버마다 새 256비트 비밀값. 운영체제 난수로 만드는 UUID v4 세 개(무작위 366비트)를 섞는다.
fn new_hook_secret() -> [u8; 32] {
    use sha2::{Digest, Sha256};
    let mut h = Sha256::new();
    h.update(Uuid::new_v4().as_bytes());
    h.update(Uuid::new_v4().as_bytes());
    h.update(Uuid::new_v4().as_bytes());
    h.finalize().into()
}

/// 세션 hook을 켠 Claude 세션([`pty::SESSION_HOOKS_ENV`]가 있는 것)에만 hook 비밀값을 넣는다.
fn add_hook_key(spec: &mut SpawnSpec, key: String) {
    if spec.env.iter().any(|(k, _)| k == pty::SESSION_HOOKS_ENV) {
        spec.env.push((pty::HOOK_KEY_ENV.to_owned(), key));
    }
}

fn agent_spec(
    agent: Agent,
    program: PathBuf,
    pre: Vec<String>,
    cwd: PathBuf,
    settings: Option<&Path>,
    args: Vec<String>,
    env: Vec<(String, String)>,
) -> SpawnSpec {
    let settings = settings.filter(|_| agent == Agent::Claude);
    let mut spec = owned_spec(agent, program, cwd, settings, args, env);
    if !pre.is_empty() {
        spec.args.splice(0..0, pre);
    }
    spec
}

/// 세션 hook: `--settings <파일>`을 다른 인자(첫 지시, `--resume <id>`)보다 앞에 둔다 (DESIGN.md 4.5 "세션 hook").
/// 새 세션과 [이어서 하기](M6.3) 둘 다 이 길로 띄운다. 빠지면 서버가 그 세션의 hook을 버린다.
fn with_settings(settings: Option<&Path>, rest: Vec<String>) -> Vec<String> {
    let mut args = Vec::new();
    if let Some(s) = settings {
        args.push("--settings".to_owned());
        args.push(s.to_string_lossy().into_owned());
    }
    args.extend(rest);
    args
}

/// owned 세션 실행 명령. 세션 hook이 켜져 있으면 `--settings <파일>`을 붙이고
/// [`pty::SESSION_HOOKS_ENV`]`=1`을 심는다. 전역 hook은 이 값을 보고 바로 끝난다
/// (DESIGN.md 4.5 "세션 hook"). 둘은 늘 함께 간다.
fn owned_spec(
    agent: Agent,
    program: PathBuf,
    cwd: PathBuf,
    settings: Option<&Path>,
    args: Vec<String>,
    extra_env: Vec<(String, String)>,
) -> SpawnSpec {
    let mut env = if settings.is_some() {
        vec![(pty::SESSION_HOOKS_ENV.to_owned(), "1".to_owned())]
    } else {
        Vec::new()
    };
    env.extend(extra_env);
    SpawnSpec {
        agent,
        program,
        args: with_settings(settings, args),
        cwd,
        cols: INITIAL_COLS,
        rows: INITIAL_ROWS,
        env,
    }
}

#[cfg(test)]
fn spawn_spec(
    program: PathBuf,
    cwd: PathBuf,
    settings: Option<&Path>,
    prompt: Option<&str>,
) -> SpawnSpec {
    // 첫 지시는 `claude -- "<prompt>"` 실행 인자로 넘긴다 (13장).
    owned_spec(
        Agent::Claude,
        program,
        cwd,
        settings,
        claude_args(prompt, false),
        Vec::new(),
    )
}

/// Windows 배치 파일은 인자를 cmd.exe가 다시 해석한다 (DESIGN.md 4.5, 13장).
fn check_prompt(program: &Path, prompt: &str) -> Result<(), LaunchError> {
    if is_batch(program) && prompt.chars().any(is_cmd_special) {
        return Err(LaunchError::UnsafePrompt);
    }
    Ok(())
}

fn is_batch(program: &Path) -> bool {
    cfg!(windows)
        && program
            .extension()
            .and_then(|e| e.to_str())
            .is_some_and(|e| e.eq_ignore_ascii_case("cmd") || e.eq_ignore_ascii_case("bat"))
}

pub(crate) fn is_cmd_special(c: char) -> bool {
    matches!(
        c,
        '"' | '%' | '^' | '&' | '|' | '<' | '>' | '!' | '(' | ')' | '\r' | '\n'
    )
}

/// 그 프로젝트 세션이 화면에 쓰는 이름(붙인 이름, 없으면 브랜치), 소문자.
fn session_names(board: &Board, project_id: &str) -> HashSet<String> {
    board
        .sessions(Some(project_id))
        .into_iter()
        .filter_map(|s| s.name.or(s.branch))
        .map(|n| n.to_lowercase())
        .collect()
}

/// 잡아 둔 서킷 이름. 버리면 놓는다. 그때쯤엔 세션이 보드에 있어 그 이름은 [`session_names`]가 피한다.
pub(crate) struct ReservedName<'a> {
    set: &'a Mutex<HashSet<String>>,
    name: String,
    /// 이름을 고르며 함께 읽은 프로젝트 폴더의 지금 브랜치.
    current: Option<String>,
}

impl ReservedName<'_> {
    pub(crate) fn name(&self) -> &str {
        &self.name
    }
}

impl Drop for ReservedName<'_> {
    fn drop(&mut self) {
        self.set
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .remove(&self.name.to_lowercase());
    }
}

impl Launcher {
    /// 쓰이지 않는 서킷 이름을 골라 잡는다 (DESIGN.md 4.6): 로컬 브랜치도, `<project>-<이름>` 폴더도,
    /// 그 프로젝트 세션 이름도, 다른 시작이 잡아 둔 이름도 아닌 것. 대소문자는 무시한다
    /// (Windows에서 브랜치 파일 이름이 겹친다). 브랜치 목록(git)은 잠금 밖에서 한 번만 읽는다.
    /// 세션 이름은 잠금 안에서 읽는다: 먼저 시작한 세션은 이름을 놓기 전에 보드에 등록되므로 둘 중 하나에 늘 보인다.
    pub(crate) fn reserve_name(&self, project: &Project) -> ReservedName<'_> {
        let seed = Uuid::new_v4().as_u128() as u64;
        let (branches, current) = git::branches_and_current(&project.path);
        let used: HashSet<String> = branches.into_iter().map(|b| b.to_lowercase()).collect();
        let mut reserved = self.reserved.lock().unwrap_or_else(|e| e.into_inner());
        let sessions = session_names(&self.board, &project.id);
        let name = names::pick(seed, |name| {
            let key = name.to_lowercase();
            used.contains(&key)
                || sessions.contains(&key)
                || reserved.contains(&key)
                || git::default_worktree_dir(&project.path, name).exists()
        });
        reserved.insert(name.to_lowercase());
        ReservedName {
            set: &self.reserved,
            name,
            current,
        }
    }
}

/// 작업 위치와 브랜치를 정한다. 새 worktree면 여기서 만든다. `taken`은 [`session_names`].
/// `location`은 [`Launcher::launch`]가 고른 실제 위치(`req.location`과 다를 수 있다).
/// 세션 시작 시간 로그를 남기는지. 앱 개발자 칸에서 켠다(기본 꺼짐, 서버를 다시 켜면 꺼진다).
static TIMING_LOG: AtomicBool = AtomicBool::new(false);

/// 세션 시작 시간 로그를 켜고 끈다.
pub fn set_timing_log(on: bool) {
    TIMING_LOG.store(on, Ordering::Relaxed);
}

/// 세션 시작 시간 로그가 켜져 있는지.
pub fn timing_log() -> bool {
    TIMING_LOG.load(Ordering::Relaxed)
}

/// 세션 시작 단계별 시간(ms). 로그에는 이 숫자와 위치 종류만 남긴다.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct LaunchTiming {
    pub location: &'static str,
    /// claude 찾기(PATH, npm 심 풀기).
    pub path_ms: u64,
    /// 작업 위치·브랜치·이름 정하기(git). 새 worktree면 `worktree add`도 들어 있다.
    pub git_ms: u64,
    /// 이 시작에서 띄운 git 수(등록 때 worktree 목록 다시 읽기 포함).
    pub git_calls: u32,
    /// 새 worktree의 `git worktree add`(체크아웃).
    pub worktree_add_ms: Option<u64>,
    /// 새 worktree에 `.worktreeinclude` 무시 파일 복사(목록 파일이 없어도 잰다).
    pub include_ms: Option<u64>,
    /// 복사하지 못하거나 상한을 넘어 건너뛴 항목 수. 앱이 한 줄 알린다.
    pub include_skipped: u32,
    /// 보드 등록과 PTY로 claude 띄우기.
    pub spawn_ms: u64,
    pub total_ms: u64,
}

fn ms(since: Instant) -> u64 {
    since.elapsed().as_millis().try_into().unwrap_or(u64::MAX)
}

fn resolve_workspace(
    project: &Project,
    location: Location,
    req: &LaunchRequest,
    new_branch: Option<String>,
    current: Option<String>,
    add_lock: &Mutex<()>,
    t: &mut LaunchTiming,
) -> Result<(PathBuf, Option<String>), LaunchError> {
    match location {
        Location::NewWorktree => {
            let base = match req.base.as_deref().map(str::trim).filter(|b| !b.is_empty()) {
                Some(b) if git::validate_base(&project.path, b) => Some(b.to_owned()),
                Some(b) => return Err(LaunchError::InvalidBase(b.to_owned())),
                None => git::default_base(&project.path),
            };
            // 사용자가 준 이름만 검사한다. 서킷 이름은 고를 때 이미 쓰이지 않는 것이다.
            let explicit = req.branch.as_deref().filter(|b| !b.trim().is_empty());
            let branch = match (explicit, new_branch) {
                (Some(b), _) => {
                    git::validate_branch(&project.path, b)?;
                    b.to_owned()
                }
                (None, Some(b)) => b,
                // launch_timed가 서킷 이름을 잡아 두므로 오지 않는다.
                (None, None) => return Err(BranchError::Empty.into()),
            };
            let _one = add_lock.lock().unwrap_or_else(|e| e.into_inner());
            // 자리는 잠금 안에서 고른다: 동시에 만드는 두 세션이 같은 빈 자리를 고르지 않게.
            let dir = git::free_worktree_dir(&project.path, &branch);
            let add = Instant::now();
            git::add_worktree_from(&project.path, &dir, &branch, base.as_deref())?;
            t.worktree_add_ms = Some(ms(add));
            drop(_one);
            // claude를 띄우기 전에 `.env` 같은 무시 파일을 옮긴다 (DESIGN.md 4.6). 실패해도 시작은 막지 않는다.
            let copy = Instant::now();
            t.include_skipped = crate::worktree_include::copy_included(&project.path, &dir).skipped;
            t.include_ms = Some(ms(copy));
            Ok((paths::normalize(&dir), Some(branch)))
        }
        Location::ExistingWorktree => {
            let wanted = req.worktree.as_ref().ok_or(LaunchError::MissingWorktree)?;
            let key = paths::compare_key(wanted);
            let dir = git::worktree_paths(&project.path)
                .into_iter()
                .find(|p| paths::compare_key(p) == key)
                .ok_or_else(|| LaunchError::UnknownWorktree(wanted.clone()))?;
            let dir = paths::normalize(&dir);
            let branch = git::current_branch(&dir);
            Ok((dir, branch))
        }
        // 메인 폴더는 늘 이름을 잡으므로 `current`를 그때 읽었다.
        Location::MainFolder => Ok((project.path.clone(), current)),
    }
}

/// 팀 메시지 넣기 (DESIGN.md 4.9): 사용자 입력과 같은 PTY 입력 큐. 오류는 종류만 돌려준다(허브가 로그에
/// 남기므로 경로·입력 내용을 담지 않는다).
impl crate::team::Input for Launcher {
    fn input(&self, session_id: &str, data: &[u8]) -> Result<(), String> {
        Launcher::input(self, session_id, data).map_err(|e| {
            match e {
                PtyAccessError::NotFound => "not_found",
                PtyAccessError::Pty(PtyError::InputBusy) => "input_busy",
                PtyAccessError::Pty(PtyError::Exited | PtyError::NotFound) => "exited",
                PtyAccessError::Pty(_) => "pty_error",
            }
            .to_owned()
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::session::{Origin, Status};
    use std::time::{Duration, Instant};

    fn shell() -> &'static str {
        if cfg!(windows) { "cmd" } else { "sh" }
    }

    struct Fixture {
        _dir: tempfile::TempDir,
        root: PathBuf,
        repo: PathBuf,
        project: Project,
        launcher: Launcher,
    }

    fn fixture(program: &str) -> Fixture {
        let dir = tempfile::tempdir().unwrap();
        let root = paths::normalize(dir.path());
        let repo = git::tests::init_repo(&root);
        let board = Arc::new(Board::load(root.join("config.toml")).unwrap());
        let project = board.add_project(&repo).unwrap();
        Fixture {
            _dir: dir,
            root,
            repo,
            project,
            launcher: Launcher::with_program(board, program),
        }
    }

    fn req(f: &Fixture, location: Location) -> LaunchRequest {
        LaunchRequest {
            project_id: f.project.id.clone(),
            location,
            branch: None,
            base: None,
            worktree: None,
            prompt: None,
            resume: false,
            team: None,
            member: None,
            codex_reviewer: None,
            claude_permission: None,
            agent: crate::agent::Agent::Claude,
        }
    }

    fn wait_status(f: &Fixture, tag: Uuid, want: Status) {
        let start = Instant::now();
        loop {
            let s = f
                .launcher
                .board()
                .sessions(None)
                .into_iter()
                .find(|s| s.origin.tag() == tag)
                .unwrap();
            if s.status == want {
                return;
            }
            assert!(start.elapsed() < Duration::from_secs(15), "{:?}", s.status);
            std::thread::sleep(Duration::from_millis(20));
        }
    }

    fn team_named(name: &str) -> TeamLaunch {
        TeamLaunch {
            id: "t".into(),
            name: name.into(),
            member: Default::default(),
            mates: Vec::new(),
            leader_key: None,
        }
    }

    #[test]
    fn codex_reviewer_is_explicit_and_precedes_prompt_or_resume() {
        for value in ["user", "auto_review"] {
            let mut json = serde_json::json!({"project_id":"p","location":"main_folder","agent":"codex","codex_reviewer":value});
            let r: LaunchRequest = serde_json::from_value(json.clone()).unwrap();
            let mut expected = vec![
                "--ask-for-approval".to_owned(),
                "on-request".into(),
                "-c".into(),
                format!("approvals_reviewer={value}"),
            ];
            let mut resume = expected.clone();
            resume.push("resume".into());
            expected.extend(["--".to_owned(), "--test".to_owned()]);
            assert_eq!(
                codex_args(Some("--test"), false, r.codex_reviewer),
                expected
            );
            assert_eq!(codex_args(None, true, r.codex_reviewer), resume);
            json["codex_reviewer"] = "--unknown".into();
            assert!(serde_json::from_value::<LaunchRequest>(json).is_err());
        }
    }

    #[test]
    fn codex_args_cover_prompt_resume_and_empty() {
        assert_eq!(codex_args(Some("-x"), false, None), vec!["--", "-x"]);
        assert_eq!(codex_args(None, true, None), vec!["resume"]);
        assert!(codex_args(None, false, None).is_empty());
    }

    /// Codex에는 세션 hook이 없다: `--settings`도 `PITWALL_SESSION_HOOKS`도 넣지 않는다. 앞붙이(codex.js)는 맨 앞.
    #[test]
    fn codex_launch_has_no_session_settings() {
        let settings = Path::new("/s/session-hooks.json");
        let spec = agent_spec(
            crate::agent::Agent::Codex,
            "node".into(),
            vec!["codex.js".into()],
            "/w".into(),
            Some(settings),
            codex_args(Some("go"), false, None),
            Vec::new(),
        );
        assert_eq!(spec.args, vec!["codex.js", "--", "go"]);
        assert_eq!(spec.agent, Agent::Codex);
        assert!(spec.env.is_empty(), "{:?}", spec.env);
        let claude = agent_spec(
            crate::agent::Agent::Claude,
            "claude".into(),
            Vec::new(),
            "/w".into(),
            Some(settings),
            claude_args(Some("go"), false),
            Vec::new(),
        );
        assert_eq!(claude.args[0], "--settings");
        assert_eq!(claude.agent, Agent::Claude);
        assert!(!claude.env.is_empty());
    }

    #[test]
    fn removed_project_cannot_finish_worktree_launch() {
        let f = fixture(shell());
        let request = req(&f, Location::NewWorktree);
        let board = f.launcher.board();
        let wait = f.launcher.worktree_add.lock().unwrap();
        let res = std::thread::scope(|scope| {
            let start = scope.spawn(|| f.launcher.launch(&request));
            let now = Instant::now();
            while f.launcher.reserved.lock().unwrap().is_empty() {
                assert!(now.elapsed() < Duration::from_secs(12));
                std::thread::sleep(Duration::from_millis(5));
            }
            let owned = board
                .remove_project_with_owned(&f.project.id)
                .unwrap()
                .unwrap();
            f.launcher.end_and_dismiss(&owned);
            drop(wait);
            start.join().unwrap()
        });
        let active = board
            .sessions(None)
            .into_iter()
            .filter(|s| !s.status.is_terminal())
            .count();
        f.launcher.end_all();
        assert!(matches!(res, Err(LaunchError::ProjectNotFound)));
        assert_eq!(active, 0);
    }

    #[test]
    fn codex_terminal_accepts_input_after_session_end_until_process_exit() {
        let f = fixture(shell());
        let mut r = req(&f, Location::MainFolder);
        r.agent = crate::agent::Agent::Codex;
        let s = f.launcher.launch(&r).unwrap();
        let tag = s.origin.tag();
        let board = f.launcher.board();
        board.handle_tag_only(crate::hooks::HookKind::SessionEnd, tag, Timestamp::now());
        assert!(!board.sessions(None)[0].status.is_terminal());
        // 입력이 셸까지 닿아야 종료 코드 7로 끝나고 실패로 표시된다.
        f.launcher.input(&s.id, b"exit 7\r").unwrap();
        wait_status(&f, tag, Status::Failed);
        assert_eq!(board.sessions(None)[0].exit_code, Some(7));
    }

    #[test]
    fn codex_session_is_registered_as_codex() {
        let f = fixture(shell());
        let mut r = req(&f, Location::MainFolder);
        r.agent = crate::agent::Agent::Codex;
        let s = f.launcher.launch(&r).unwrap();
        assert_eq!(s.agent, crate::agent::Agent::Codex);
        let tag = s.origin.tag();
        let on_board = f
            .launcher
            .board()
            .sessions(None)
            .into_iter()
            .find(|x| x.origin.tag() == tag)
            .unwrap();
        assert_eq!(on_board.agent, crate::agent::Agent::Codex);
        f.launcher.end_all();
    }

    fn fake_codex() -> (tempfile::TempDir, PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let exe = dir
            .path()
            .join(format!("codex{}", std::env::consts::EXE_SUFFIX));
        std::fs::copy(example_exe("fake_codex"), &exe).unwrap();
        (dir, exe)
    }

    #[test]
    fn codex_update_waits_for_every_process_and_blocks_new_and_restored_sessions() {
        use codex_update::Status as Update;
        let (bin, exe) = fake_codex();
        let f = fixture(&exe.to_string_lossy());
        let l = &f.launcher;
        let mut r = req(&f, Location::MainFolder);
        r.agent = Agent::Codex;
        std::fs::write(bin.path().join("version"), "1.1.9").unwrap();
        std::fs::write(bin.path().join("next"), "1.1.10").unwrap();
        let pending = l.check_codex_with(|| Some("1.1.10".into()));
        assert!(matches!(pending, Update::Waiting { .. }));
        let a = l.launch(&r).unwrap();
        let b = l
            .launch_in(&r.project_id, None, f.repo.clone(), Agent::Codex, vec![])
            .unwrap();
        l.board().handle_tag_only(
            crate::hooks::HookKind::SessionEnd,
            a.origin.tag(),
            Timestamp::now(),
        );
        assert_eq!(l.install_codex_update(&pending, || panic!()), pending);
        l.stop(&a.id).unwrap();
        assert_eq!(l.install_codex_update(&pending, || panic!()), pending);
        assert!(!bin.path().join("updates").exists());
        l.stop(&b.id).unwrap();
        let start = Instant::now();
        while l.codex_use.try_write().is_err() {
            assert!(start.elapsed() < Duration::from_secs(15));
            std::thread::sleep(Duration::from_millis(20));
        }
        let updated = l.install_codex_update(&pending, || {
            assert!(matches!(l.acquire_codex(), Err(LaunchError::CodexUpdating)));
            assert!(matches!(l.launch(&r), Err(LaunchError::CodexUpdating)));
            assert!(matches!(
                l.launch_in(
                    &r.project_id,
                    Some("id"),
                    f.repo.clone(),
                    Agent::Codex,
                    vec![]
                ),
                Err(LaunchError::CodexUpdating)
            ));
            true
        });
        assert_eq!(
            updated,
            Update::Updated {
                current: "1.1.10".into()
            }
        );
        assert_eq!(
            l.install_codex_update(&pending, || true),
            Update::Current {
                current: "1.1.10".into()
            }
        );
        assert_eq!(std::fs::read(bin.path().join("updates")).unwrap(), b"x");
    }

    #[test]
    fn codex_update_rejects_unsupported_and_unverified_installations() {
        use codex_update::Status as Update;
        let (bin, exe) = fake_codex();
        let f = fixture(&exe.to_string_lossy());
        let l = &f.launcher;
        let version = bin.path().join("version");
        for v in ["1.1.1-beta.1", "1.1", "0.0.0", "1.1.1 extra"] {
            std::fs::write(&version, v).unwrap();
            assert_eq!(l.check_codex_with(|| panic!()), Update::Unsupported);
        }
        std::fs::write(&version, "1.1.1").unwrap();
        assert_eq!(l.check_codex_with(|| None), Update::Failed);
        assert_eq!(
            l.check_codex_with(|| Some("1.1.0".into())),
            Update::Current {
                current: "1.1.1".into()
            }
        );
        let pending = l.check_codex_with(|| Some("1.1.2".into()));
        assert_eq!(l.install_codex_update(&pending, || false), Update::Off);
        assert!(!bin.path().join("updates").exists());
        assert_eq!(l.install_codex_update(&pending, || true), Update::Failed);
        std::fs::write(bin.path().join("FAKE_CODEX_OLD"), "").unwrap();
        assert_eq!(
            l.install_codex_update(&pending, || true),
            Update::Unsupported
        );
        assert_eq!(std::fs::read(bin.path().join("updates")).unwrap(), b"x");
    }

    /// Codex가 제목으로 보낸 컨텍스트 사용률이 보드까지 간다. 옵션 확인은 세션이 여럿이어도 한 번.
    #[test]
    fn codex_context_reaches_the_board() {
        let (bin, exe) = fake_codex();
        let f = fixture(&exe.to_string_lossy());
        let mut r = req(&f, Location::MainFolder);
        r.agent = crate::agent::Agent::Codex;
        f.launcher.launch(&r).unwrap();
        f.launcher.launch(&r).unwrap();
        let start = Instant::now();
        while !f
            .launcher
            .board()
            .sessions(None)
            .iter()
            .all(|s| s.context_percent == Some(37))
        {
            assert!(start.elapsed() < Duration::from_secs(20), "no context");
            std::thread::sleep(Duration::from_millis(20));
        }
        assert_eq!(std::fs::read(bin.path().join("checks")).unwrap(), b"x");
        f.launcher.end_all();
    }

    /// 옵션을 모르는 codex는 옵션 없이 띄운다: 세션은 그대로 뜨고 사용률만 없다.
    #[test]
    fn codex_without_the_title_option_still_starts() {
        let (bin, exe) = fake_codex();
        std::fs::write(bin.path().join("FAKE_CODEX_OLD"), "").unwrap();
        let f = fixture(&exe.to_string_lossy());
        let mut r = req(&f, Location::MainFolder);
        r.agent = crate::agent::Agent::Codex;
        let s = f.launcher.launch(&r).unwrap();
        let start = Instant::now();
        loop {
            let (_, att) = f.launcher.attach(&s.id).unwrap();
            if String::from_utf8_lossy(&att.backlog).contains("no-title") {
                break;
            }
            assert!(start.elapsed() < Duration::from_secs(20), "not started");
            std::thread::sleep(Duration::from_millis(20));
        }
        let on_board = f.launcher.board().sessions(None);
        assert_eq!(on_board[0].context_percent, None);
        assert_eq!(on_board[0].status, Status::Starting);
        f.launcher.end_all();
    }

    #[test]
    fn launch_request_agent_defaults_to_claude() {
        let r: LaunchRequest =
            serde_json::from_str(r#"{"project_id":"p","location":"main_folder"}"#).unwrap();
        assert_eq!(r.agent, crate::agent::Agent::Claude);
        let r: LaunchRequest =
            serde_json::from_str(r#"{"project_id":"p","location":"main_folder","agent":"codex"}"#)
                .unwrap();
        assert_eq!(r.agent, crate::agent::Agent::Codex);
    }

    #[test]
    fn launch_timing_counts_git_calls_and_worktree_add_only_for_new_worktree() {
        let f = fixture(shell());
        let mut r = req(&f, Location::NewWorktree);
        r.branch = Some("feat/timing".into());
        let (_, t) = f.launcher.launch_timed(&r).unwrap();
        assert_eq!(t.location, "new_worktree");
        assert!(t.git_calls >= 2, "{}", t.git_calls);
        assert!(t.worktree_add_ms.is_some());

        let (_, t) = f
            .launcher
            .launch_timed(&req(&f, Location::MainFolder))
            .unwrap();
        assert_eq!(t.location, "main_folder");
        assert_eq!(t.git_calls, 1, "메인 폴더 시작은 git을 한 번만 띄운다");
        assert_eq!(t.worktree_add_ms, None);
    }

    #[test]
    fn new_worktree_copies_worktreeinclude_files_before_start() {
        let f = fixture(shell());
        std::fs::write(f.repo.join(".gitignore"), ".env\n").unwrap();
        std::fs::write(f.repo.join(".env"), "KEY=1\n").unwrap();
        std::fs::write(f.repo.join(crate::worktree_include::INCLUDE_FILE), ".env\n").unwrap();
        let mut r = req(&f, Location::NewWorktree);
        r.branch = Some("feat/env".into());
        let (s, t) = f.launcher.launch_timed(&r).unwrap();
        assert_eq!(
            std::fs::read_to_string(std::path::Path::new(&s.workspace).join(".env")).unwrap(),
            "KEY=1\n"
        );
        assert_eq!(t.include_skipped, 0);

        // 메인 폴더·기존 worktree는 복사하지 않는다.
        let (_, t) = f
            .launcher
            .launch_timed(&req(&f, Location::MainFolder))
            .unwrap();
        assert_eq!(t.include_ms, None);
    }

    #[test]
    fn new_worktree_session_runs_in_created_worktree() {
        let f = fixture(shell());
        let mut r = req(&f, Location::NewWorktree);
        r.branch = Some("feat/login".into());
        let s = f.launcher.launch(&r).unwrap();

        let wt = f.root.join("app-login");
        assert!(wt.is_dir());
        assert_eq!(paths::compare_key(&s.workspace), paths::compare_key(&wt));
        assert_eq!(s.branch.as_deref(), Some("feat/login"));
        assert_eq!(s.project_id.as_deref(), Some(f.project.id.as_str()));
        assert_eq!(s.status, Status::Starting);
        let Origin::Owned { tag } = s.origin;
        assert_eq!(s.id, tag.to_string());

        // 입력이 셸에 닿는다: exit을 보내면 정상 종료 → ended.
        f.launcher.input(&s.id, b"exit\r").unwrap();
        wait_status(&f, tag, Status::Ended);
    }

    #[test]
    fn invalid_branch_creates_nothing() {
        let f = fixture(shell());
        let mut r = req(&f, Location::NewWorktree);
        r.branch = Some("has space".into());
        match f.launcher.launch(&r) {
            Err(LaunchError::Branch(e)) => assert_eq!(e, BranchError::Whitespace),
            other => panic!("{other:?}"),
        }
        let mut r = req(&f, Location::NewWorktree);
        r.branch = Some("a..b".into());
        assert!(matches!(
            f.launcher.launch(&r),
            Err(LaunchError::Branch(BranchError::Invalid(_)))
        ));
        assert!(f.launcher.board().sessions(None).is_empty());
    }

    fn git_out(dir: &Path, args: &[&str]) -> String {
        let out = crate::process::command("git")
            .arg("-C")
            .arg(dir)
            .args(["-c", "user.name=t", "-c", "user.email=t@example.com"])
            .args(["-c", "commit.gpgsign=false"])
            .args(args)
            .output()
            .unwrap();
        assert!(
            out.status.success(),
            "{args:?}: {}",
            String::from_utf8_lossy(&out.stderr)
        );
        String::from_utf8_lossy(&out.stdout).trim().to_owned()
    }

    fn git_stdin(dir: &Path, args: &[&str], input: &str) {
        use std::io::Write;
        let mut child = crate::process::command("git")
            .arg("-C")
            .arg(dir)
            .args(args)
            .stdin(std::process::Stdio::piped())
            .spawn()
            .unwrap();
        child
            .stdin
            .take()
            .unwrap()
            .write_all(input.as_bytes())
            .unwrap();
        assert!(child.wait().unwrap().success(), "{args:?}");
    }

    #[test]
    fn empty_branch_gets_an_unused_circuit_name() {
        let f = fixture(shell());
        // 목록 이름 하나만 남기고 모두 쓰인 것으로 만든다: 반은 브랜치, 반은 폴더.
        let free = names::CIRCUITS[7];
        // 브랜치는 `git update-ref --stdin` 한 번으로 만든다(이름마다 git을 띄우면 Windows에서 수십 초).
        let head = git_out(&f.repo, &["rev-parse", "HEAD"]);
        let mut refs = String::new();
        for (i, n) in names::CIRCUITS.iter().enumerate() {
            if *n == free {
                continue;
            }
            if i % 2 == 0 {
                refs.push_str(&format!(
                    "create refs/heads/{n} {head}
"
                ));
            } else {
                std::fs::create_dir(git::default_worktree_dir(&f.repo, n)).unwrap();
            }
        }
        git_stdin(&f.repo, &["update-ref", "--stdin"], &refs);
        // 남은 이름이 먼저, 그다음은 다 쓰였으니 숫자가 붙는다(어느 이름인지는 무작위).
        for (blank, check) in [
            (
                None,
                Box::new(move |b: &str| b == free) as Box<dyn Fn(&str) -> bool>,
            ),
            (Some("   "), Box::new(|b: &str| b.ends_with("-2"))),
        ] {
            let mut r = req(&f, Location::NewWorktree);
            r.branch = blank.map(Into::into);
            let s = f.launcher.launch(&r).unwrap();
            let got = s.branch.clone().unwrap();
            assert!(check(&got), "{got}");
            let wt = git::default_worktree_dir(&f.repo, &got);
            assert_eq!(paths::compare_key(&s.workspace), paths::compare_key(&wt));
            f.launcher.stop(&s.id).unwrap();
        }
    }

    #[test]
    fn new_worktree_branches_off_the_default_base_or_the_given_one() {
        let f = fixture(shell());
        git_out(&f.repo, &["branch", "-M", "main"]);
        let main = git_out(&f.repo, &["rev-parse", "HEAD"]);
        // 메인 폴더는 다른 브랜치에 커밋이 하나 더 있다.
        git_out(&f.repo, &["switch", "-q", "-c", "other"]);
        git_out(&f.repo, &["commit", "-q", "--allow-empty", "-m", "other"]);
        let other = git_out(&f.repo, &["rev-parse", "HEAD"]);

        let mut r = req(&f, Location::NewWorktree);
        r.branch = Some("from-default".into());
        let s = f.launcher.launch(&r).unwrap();
        assert_eq!(git_out(&s.workspace, &["rev-parse", "HEAD"]), main);
        f.launcher.stop(&s.id).unwrap();

        r.branch = Some("from-other".into());
        r.base = Some("other".into());
        let s = f.launcher.launch(&r).unwrap();
        assert_eq!(git_out(&s.workspace, &["rev-parse", "HEAD"]), other);
        f.launcher.stop(&s.id).unwrap();

        for bad in ["nope", "-x"] {
            r.branch = Some("bad-base".into());
            r.base = Some(bad.into());
            assert!(
                matches!(f.launcher.launch(&r), Err(LaunchError::InvalidBase(_))),
                "{bad}"
            );
        }
        assert!(!f.root.join("app-bad-base").exists());
    }

    #[test]
    fn git_failure_returns_git_message_and_no_session() {
        let f = fixture(shell());
        git::add_worktree(&f.repo, &f.root.join("elsewhere"), "taken").unwrap();
        let mut r = req(&f, Location::NewWorktree);
        r.branch = Some("taken".into());
        match f.launcher.launch(&r) {
            Err(LaunchError::Git(GitError(msg))) => assert!(msg.contains("taken"), "{msg}"),
            other => panic!("{other:?}"),
        }
        assert!(f.launcher.board().sessions(None).is_empty());
        assert!(!f.root.join("app-taken").exists());
    }

    #[test]
    fn existing_worktree_must_belong_to_project() {
        let f = fixture(shell());
        let wt = f.root.join("app-x");
        git::add_worktree(&f.repo, &wt, "x").unwrap();

        let mut r = req(&f, Location::ExistingWorktree);
        assert!(matches!(
            f.launcher.launch(&r),
            Err(LaunchError::MissingWorktree)
        ));
        r.worktree = Some(f.root.clone());
        assert!(matches!(
            f.launcher.launch(&r),
            Err(LaunchError::UnknownWorktree(_))
        ));
        assert!(f.launcher.board().sessions(None).is_empty());

        r.worktree = Some(wt.clone());
        let s = f.launcher.launch(&r).unwrap();
        assert_eq!(paths::compare_key(&s.workspace), paths::compare_key(&wt));
        assert_eq!(s.branch.as_deref(), Some("x"));
        f.launcher.stop(&s.id).unwrap();
    }

    /// 메인 폴더 세션도 서킷 이름을 세션 이름으로 받는다. 브랜치는 그대로, 세션끼리 겹치지 않는다.
    #[test]
    fn main_folder_session_gets_a_circuit_name() {
        let f = fixture(shell());
        let branch = git_out(&f.repo, &["symbolic-ref", "--short", "HEAD"]);
        let a = f.launcher.launch(&req(&f, Location::MainFolder)).unwrap();
        let b = f.launcher.launch(&req(&f, Location::MainFolder)).unwrap();
        for s in [&a, &b] {
            assert_eq!(s.branch.as_deref(), Some(branch.as_str()));
            let name = s.name.as_deref().unwrap();
            assert!(names::CIRCUITS.contains(&name), "{name}");
            let on_board = f
                .launcher
                .board()
                .sessions(None)
                .into_iter()
                .find(|x| x.id == s.id)
                .unwrap();
            assert_eq!(on_board.name, s.name);
            f.launcher.stop(&s.id).unwrap();
        }
        assert_ne!(a.name, b.name);
    }

    /// git 저장소가 아닌 프로젝트는 새 worktree를 만들 수 없으니 메인 폴더에서 띄운다 (DESIGN.md 4.6).
    #[test]
    fn new_worktree_in_non_git_project_runs_in_main_folder() {
        let dir = tempfile::tempdir().unwrap();
        let root = paths::normalize(dir.path());
        let plain = root.join("plain");
        std::fs::create_dir(&plain).unwrap();
        let board = Arc::new(Board::load(root.join("config.toml")).unwrap());
        let project = board.add_project(&plain).unwrap();
        let launcher = Launcher::with_program(board, shell());
        let r = LaunchRequest {
            project_id: project.id.clone(),
            location: Location::NewWorktree,
            branch: None,
            base: None,
            worktree: None,
            prompt: None,
            resume: false,
            team: None,
            member: None,
            codex_reviewer: None,
            claude_permission: None,
            agent: crate::agent::Agent::Claude,
        };
        let s = launcher.launch(&r).unwrap();
        assert_eq!(
            paths::compare_key(&s.workspace),
            paths::compare_key(&project.path)
        );
        assert_eq!(s.branch, None);
        assert!(names::CIRCUITS.contains(&s.name.as_deref().unwrap()));
        launcher.stop(&s.id).unwrap();
    }

    /// 더 큰 저장소의 하위 폴더인 프로젝트도 새 worktree 대신 그 폴더에서 띄운다 (DESIGN.md 4.6).
    /// worktree를 만들면 저장소 안쪽에 저장소 전체 복사본이 생기고 등록한 폴더가 아닌 곳에서 뜬다.
    #[test]
    fn new_worktree_in_subfolder_project_runs_in_that_folder() {
        let dir = tempfile::tempdir().unwrap();
        let root = paths::normalize(dir.path());
        let repo = git::tests::init_repo(&root);
        let sub = repo.join("web");
        std::fs::create_dir(&sub).unwrap();
        let board = Arc::new(Board::load(root.join("config.toml")).unwrap());
        let project = board.add_project(&sub).unwrap();
        let launcher = Launcher::with_program(board, shell());
        let r = LaunchRequest {
            project_id: project.id.clone(),
            location: Location::NewWorktree,
            branch: None,
            base: None,
            worktree: None,
            prompt: None,
            resume: false,
            team: None,
            member: None,
            codex_reviewer: None,
            claude_permission: None,
            agent: crate::agent::Agent::Claude,
        };
        let s = launcher.launch(&r).unwrap();
        assert_eq!(
            paths::compare_key(&s.workspace),
            paths::compare_key(&project.path)
        );
        assert_eq!(
            git::worktree_paths(&repo).len(),
            1,
            "worktree를 만들지 않는다"
        );
        assert!(names::CIRCUITS.contains(&s.name.as_deref().unwrap()));
        launcher.stop(&s.id).unwrap();
    }

    /// 새 worktree 브랜치 이름은 메인 폴더 세션이 쓴 이름을 피한다 (사이드바에 같은 이름이 둘 보이지 않게).
    #[test]
    fn auto_branch_skips_names_of_sessions() {
        let f = fixture(shell());
        let (x, y) = (names::CIRCUITS[3], names::CIRCUITS[9]);
        let head = git_out(&f.repo, &["rev-parse", "HEAD"]);
        let refs: String = names::CIRCUITS
            .iter()
            .filter(|n| **n != x && **n != y)
            .map(|n| format!("create refs/heads/{n} {head}\n"))
            .collect();
        git_stdin(&f.repo, &["update-ref", "--stdin"], &refs);
        let main = f.launcher.launch(&req(&f, Location::MainFolder)).unwrap();
        let main_name = main.name.clone().unwrap();
        assert!(main_name == x || main_name == y, "{main_name}");
        let wt = f.launcher.launch(&req(&f, Location::NewWorktree)).unwrap();
        let wt_branch = wt.branch.clone().unwrap();
        assert!(wt_branch == x || wt_branch == y, "{wt_branch}");
        assert_ne!(main_name, wt_branch);
        f.launcher.stop(&main.id).unwrap();
        f.launcher.stop(&wt.id).unwrap();
    }

    /// 고르는 중인 이름은 다른 시작이 피하고, 놓으면 다시 쓸 수 있다.
    /// 이름을 들고 있는 동안에도 다른 세션이 시작된다(git·worktree add를 잠금 밖에서 한다).
    #[test]
    fn reserved_name_is_skipped_until_released_and_does_not_block_launch() {
        let f = fixture(shell());
        let (x, y) = (names::CIRCUITS[3], names::CIRCUITS[9]);
        let head = git_out(&f.repo, &["rev-parse", "HEAD"]);
        let refs: String = names::CIRCUITS
            .iter()
            .filter(|n| **n != x && **n != y)
            .map(|n| format!("create refs/heads/{n} {head}\n"))
            .collect();
        git_stdin(&f.repo, &["update-ref", "--stdin"], &refs);

        let held = f.launcher.reserve_name(&f.project);
        let first = held.name().to_owned();
        assert!(first == x || first == y, "{first}");
        let s = f.launcher.launch(&req(&f, Location::MainFolder)).unwrap();
        let other = s.name.clone().unwrap();
        assert!(other == x || other == y, "{other}");
        assert_ne!(first, other);
        f.launcher.stop(&s.id).unwrap();

        // 놓은 이름은 다시 고를 수 있다(남은 하나는 보드의 세션이 쓰고 있다).
        drop(held);
        let again = f.launcher.reserve_name(&f.project);
        assert_eq!(again.name(), first);
    }

    /// 동시에 시작한 메인 폴더 세션들은 서로 다른 서킷 이름을 받는다.
    #[test]
    fn concurrent_main_folder_launches_get_distinct_names() {
        let f = fixture(shell());
        let sessions: Vec<Session> = std::thread::scope(|sc| {
            let hs: Vec<_> = (0..6)
                .map(|_| sc.spawn(|| f.launcher.launch(&req(&f, Location::MainFolder)).unwrap()))
                .collect();
            hs.into_iter().map(|h| h.join().unwrap()).collect()
        });
        let names: HashSet<String> = sessions
            .iter()
            .map(|s| s.name.clone().unwrap().to_lowercase())
            .collect();
        assert_eq!(names.len(), sessions.len(), "{names:?}");
        for s in &sessions {
            f.launcher.stop(&s.id).unwrap();
        }
    }

    /// 동시에 만든 새 worktree 세션들도 모두 서로 다른 브랜치로 만들어진다.
    #[test]
    fn concurrent_new_worktree_launches_all_succeed() {
        let f = fixture(shell());
        let sessions: Vec<Session> = std::thread::scope(|sc| {
            let hs: Vec<_> = (0..4)
                .map(|_| sc.spawn(|| f.launcher.launch(&req(&f, Location::NewWorktree)).unwrap()))
                .collect();
            hs.into_iter().map(|h| h.join().unwrap()).collect()
        });
        let branches: HashSet<String> =
            sessions.iter().map(|s| s.branch.clone().unwrap()).collect();
        assert_eq!(branches.len(), 4, "{branches:?}");
        assert_eq!(git::worktree_paths(&f.repo).len(), 5);
        for s in &sessions {
            f.launcher.stop(&s.id).unwrap();
        }
    }

    #[test]
    fn main_folder_session_and_stop() {
        let f = fixture(shell());
        let s = f.launcher.launch(&req(&f, Location::MainFolder)).unwrap();
        assert_eq!(
            paths::compare_key(&s.workspace),
            paths::compare_key(&f.repo)
        );
        let tag = s.origin.tag();
        f.launcher.resize(&s.id, 100, 40).unwrap();
        f.launcher.stop(&s.id).unwrap();
        wait_status(&f, tag, Status::Stopped);
        // 끝난 세션도 화면 복원은 된다.
        assert!(f.launcher.attach(&s.id).is_ok());

        // 보드에서 지우면 PTY도 없어진다 (DESIGN.md M6.7).
        // stopped는 프로세스가 끝나기 전에 오므로 끝나길 기다린다.
        let start = Instant::now();
        while !matches!(
            f.launcher.input(&s.id, b""),
            Err(PtyAccessError::Pty(PtyError::Exited))
        ) {
            assert!(
                start.elapsed() < Duration::from_secs(15),
                "프로세스가 끝나야 한다"
            );
            std::thread::sleep(Duration::from_millis(20));
        }
        f.launcher.dismiss(&s.id).unwrap();
        assert!(!f.launcher.ptys.contains(tag));
        assert!(matches!(
            f.launcher.attach(&s.id),
            Err(PtyAccessError::NotFound)
        ));
        assert_eq!(f.launcher.dismiss(&s.id), Err(DismissError::NotFound));
    }

    #[test]
    fn unknown_project_and_missing_program() {
        let f = fixture(shell());
        let mut r = req(&f, Location::MainFolder);
        r.project_id = "nope".into();
        assert!(matches!(
            f.launcher.launch(&r),
            Err(LaunchError::ProjectNotFound)
        ));

        let f = fixture("pitwall-test-no-such-program");
        let mut r = req(&f, Location::NewWorktree);
        r.branch = Some("feat".into());
        assert!(matches!(
            f.launcher.launch(&r),
            Err(LaunchError::ProgramNotFound(_))
        ));
        assert!(
            !f.root.join("app-feat").exists(),
            "worktree를 만들기 전에 실패"
        );
    }

    #[test]
    fn spawn_failure_leaves_no_session() {
        let dir = tempfile::tempdir().unwrap();
        let not_exe = dir.path().join("not-a-program.txt");
        std::fs::write(&not_exe, "hello").unwrap();
        let f = fixture(not_exe.to_str().unwrap());
        let mut rx = f.launcher.board().subscribe();
        assert!(matches!(
            f.launcher.launch(&req(&f, Location::MainFolder)),
            Err(LaunchError::Spawn(_))
        ));
        assert!(f.launcher.board().sessions(None).is_empty());
        assert_eq!(f.launcher.board().flush(), 0);
        // 띄우기 전에는 보드에 올리지 않으므로 알릴 것도 없다.
        assert!(rx.try_recv().is_err());
    }

    /// 보드에 보이는 owned 세션은 언제나 attach할 수 있다. 등록을 띄우기보다 먼저 하면
    /// 그 사이에 앱이 칸을 열어 보낸 attach·resize를 서버가 버려 화면이 빈 채로 남는다.
    #[test]
    fn session_on_board_is_always_attachable() {
        let f = fixture(shell());
        let done = AtomicBool::new(false);
        let mut launched = Vec::new();
        std::thread::scope(|sc| {
            sc.spawn(|| {
                for _ in 0..5 {
                    launched.push(f.launcher.launch(&req(&f, Location::MainFolder)).unwrap());
                }
                done.store(true, Ordering::SeqCst);
            });
            while !done.load(Ordering::SeqCst) {
                for s in f.launcher.board().sessions(None) {
                    assert!(f.launcher.attach(&s.id).is_ok(), "보드에 있는데 PTY가 없다");
                }
            }
        });
        for s in &launched {
            f.launcher.stop(&s.id).unwrap();
        }
    }

    /// 등록 전에 끝난 프로세스도 등록한 뒤 끝난 것으로 한 번만 알린다.
    #[test]
    fn exit_before_registration_is_reported_once_after() {
        let gate = ExitGate::default();
        assert!(!gate.exited((true, 0)), "등록 전에는 미뤄 둔다");
        assert_eq!(gate.registered(), Some((true, 0)));

        let gate = ExitGate::default();
        assert_eq!(gate.registered(), None);
        assert!(gate.exited((false, -1)), "등록 뒤에는 바로 알린다");
    }

    #[test]
    fn pty_access_requires_owned_session() {
        let f = fixture(shell());
        assert!(matches!(
            f.launcher.input("nope", b"x"),
            Err(PtyAccessError::NotFound)
        ));
        assert!(matches!(
            f.launcher.attach("nope"),
            Err(PtyAccessError::NotFound)
        ));
        assert_eq!(f.launcher.stop("nope"), Err(StopError::NotFound));
    }

    /// 팀 허브가 쓰는 입력. 오류는 종류만 말한다(허브가 로그에 남긴다).
    #[test]
    fn team_input_writes_to_the_pty_and_reports_only_the_error_kind() {
        use crate::team::Input;
        let f = fixture(shell());
        let s = f.launcher.launch(&req(&f, Location::MainFolder)).unwrap();
        assert_eq!(Input::input(&f.launcher, &s.id, b"x"), Ok(()));
        assert_eq!(
            Input::input(&f.launcher, "C:\\secret\\path", b"secret text"),
            Err("not_found".to_owned())
        );
        f.launcher.stop(&s.id).unwrap();
    }

    #[test]
    fn prompt_is_passed_as_single_argument() {
        let spec = spawn_spec(
            "claude".into(),
            "/w".into(),
            None,
            Some("fix the \"bug\" now"),
        );
        assert_eq!(
            spec.args,
            vec!["--".to_owned(), "fix the \"bug\" now".to_owned()]
        );
        assert!(
            spawn_spec("claude".into(), "/w".into(), None, None)
                .args
                .is_empty()
        );
    }

    fn team_spec(exe: &Path, settings: Option<&Path>, prompt: Option<&str>) -> SpawnSpec {
        let (mut args, _) = team_launch_args(
            Path::new("claude.exe"),
            exe,
            &team_named("결제(개편)&"),
            None,
        );
        args.extend(claude_args(prompt, false));
        owned_spec(
            Agent::Claude,
            "claude.exe".into(),
            "/w".into(),
            settings,
            args,
            team_env(exe, "t1", None),
        )
    }

    #[test]
    fn codex_team_brief_is_one_prompt_before_user_text() {
        let team = team_named("영상");
        let text = codex_team_prompt(
            Path::new("/x/pitwall"),
            &team,
            Some("기획"),
            Some("첫 지시"),
        );
        let args = codex_args(Some(&text), false, None);
        assert_eq!(args.len(), 2);
        assert_eq!(args[0], "--");
        assert!(args[1].contains("팀 영상"));
        assert!(args[1].contains("기획"));
        assert!(args[1].ends_with("첫 지시"));
    }

    #[test]
    fn team_args_order() {
        let settings = Path::new("/h/s.json");
        let spec = team_spec(Path::new("/x/pitwall"), Some(settings), Some("go"));
        let a = &spec.args;
        assert_eq!(&a[..2], ["--settings", "/h/s.json"]);
        assert_eq!(&a[2..5], ["--disallowedTools", "SendMessage", "ListAgents"]);
        assert_eq!(a[5], "--mcp-config");
        assert_eq!(&a[7..9], ["--allowedTools", "mcp__pitwall__*"]);
        assert_eq!(a[14], "--append-system-prompt");
        assert_eq!(&a[16..], ["--", "go"]);
        assert_eq!(a.len(), 18);
    }

    #[test]
    fn team_brief_arg_follows_append_system_prompt_and_names_tools() {
        let exe = Path::new("/x/pitwall");
        let spec = team_spec(exe, None, None);
        let i = spec
            .args
            .iter()
            .position(|a| a == "--append-system-prompt")
            .unwrap();
        // MCP 도구가 붙는 Claude 팀원은 도구 이름으로 안내한다.
        assert!(
            spec.args[i + 1].contains("team_send 도구"),
            "{}",
            spec.args[i + 1]
        );
        assert!(!spec.args[i + 1].contains("/x/pitwall"));
    }

    #[test]
    fn exe_path_with_space_and_parens_is_quoted_in_both_rules() {
        let exe = Path::new(r"C:\Users\홍 길동\Program Files (x86)\pitwall.exe");
        let args = team_args(exe, "b", true, false);
        let win = r"C:\Users\홍 길동\Program Files (x86)\pitwall.exe";
        let posix = "/c/Users/홍 길동/Program Files (x86)/pitwall.exe";
        let cmds = ["send:*", "members", "tasks", "done:*", "failed:*"];
        assert_eq!(args[3], "--mcp-config");
        let config: serde_json::Value = serde_json::from_str(&args[4]).unwrap();
        assert_eq!(config["mcpServers"]["pitwall"]["command"], win);
        assert_eq!(args[5], "--allowedTools");
        assert_eq!(args[6], "mcp__pitwall__*");
        for (i, cmd) in cmds.iter().enumerate() {
            assert_eq!(args[7 + i], format!(r#"Bash("{win}" team {cmd})"#));
            assert_eq!(args[12 + i], format!(r#"Bash("{posix}" team {cmd})"#));
        }
        assert!(
            !args.iter().any(|a| a.starts_with("PowerShell(")),
            "{args:?}"
        );
        assert_eq!(args[17], "--append-system-prompt");
        assert_eq!(args[18], "b");
    }

    /// MCP 설정에는 비밀값을 싣지 않고 `${…}`로만 적는다. 리더만 리더 키 자리를 받는다.
    #[test]
    fn mcp_config_names_env_without_values() {
        let config = |leader| {
            let args = team_args(Path::new("/x/pitwall"), "b", true, leader);
            let i = args.iter().position(|a| a == "--mcp-config").unwrap();
            serde_json::from_str::<serde_json::Value>(&args[i + 1]).unwrap()
        };
        let member = config(false);
        let server = &member["mcpServers"]["pitwall"];
        assert_eq!(server["type"], "stdio");
        assert_eq!(server["command"], "/x/pitwall");
        assert_eq!(server["args"], serde_json::json!(["mcp"]));
        assert_eq!(server["alwaysLoad"], true);
        assert_eq!(
            server["env"],
            serde_json::json!({
                "PITWALL_SESSION_TAG": "${PITWALL_SESSION_TAG}",
                "PITWALL_HOME": "${PITWALL_HOME:-}",
            })
        );
        let leader = config(true);
        assert_eq!(
            leader["mcpServers"]["pitwall"]["env"]["PITWALL_LEADER_KEY"],
            "${PITWALL_LEADER_KEY}"
        );
    }

    #[test]
    fn without_allow_rules_only_disallowed_tools_remain() {
        let args = team_args(Path::new("/x/pitwall"), "b", false, false);
        assert_eq!(args, ["--disallowedTools", "SendMessage", "ListAgents"]);
    }

    #[cfg(windows)]
    #[test]
    fn batch_program_gets_only_disallowed_tools_and_reports_brief_not_passed() {
        let exe = Path::new(r"C:\Program Files (x86)\pitwall.exe");
        let (args, in_args) =
            team_launch_args(Path::new(r"C:\n\claude.cmd"), exe, &team_named("팀"), None);
        assert!(!in_args);
        assert_eq!(args, ["--disallowedTools", "SendMessage", "ListAgents"]);
        let (args, in_args) =
            team_launch_args(Path::new(r"C:\n\claude.exe"), exe, &team_named("팀"), None);
        assert!(in_args);
        assert!(args.iter().any(|a| a == "--allowedTools"));
    }

    #[test]
    fn leader_args_allow_leader_commands_and_env_has_key() {
        let exe = Path::new("/x/pitwall");
        let key = "k".repeat(64);
        let leader = TeamLaunch {
            leader_key: Some(key.clone()),
            ..team_named("팀")
        };
        let (l, in_args) = team_launch_args(Path::new("claude.exe"), exe, &leader, Some("리더"));
        let (m, _) = team_launch_args(Path::new("claude.exe"), exe, &team_named("팀"), None);
        assert!(in_args);
        for cmd in ["plan:*", "tasks", "task:*", "ask:*", "approve:*", "deny:*"] {
            let form = format!("Bash(\"/x/pitwall\" team {cmd})");
            assert!(l.contains(&form), "{form} missing in {l:?}");
        }
        for cmd in ["approve:*", "deny:*", "plan:*", "task:*", "ask:*"] {
            assert!(!m.iter().any(|a| a.contains(&format!("team {cmd}"))));
        }
        for cmd in ["tasks", "done:*", "failed:*"] {
            assert!(
                m.contains(&format!("Bash(\"/x/pitwall\" team {cmd})")),
                "{cmd}"
            );
        }
        // 안내에도 키가 없다.
        assert!(!l.iter().any(|a| a.contains(&key)));
        let env = team_env(exe, "t1", Some(&key));
        assert!(env.contains(&("PITWALL_LEADER_KEY".to_owned(), key)));
        assert!(
            !team_env(exe, "t1", None)
                .iter()
                .any(|(k, _)| k == "PITWALL_LEADER_KEY")
        );
        let dbg = format!("{leader:?}");
        assert!(!dbg.contains(&"k".repeat(64)), "{dbg}");
    }

    #[test]
    fn team_env_set_only_for_members() {
        let exe = Path::new("/x/pitwall");
        let member = team_spec(exe, None, None);
        assert!(
            member
                .env
                .contains(&("PITWALL_TEAM".to_owned(), "t1".to_owned()))
        );
        assert!(
            member
                .env
                .contains(&("PITWALL_EXE".to_owned(), "/x/pitwall".to_owned()))
        );
        let other = spawn_spec("claude".into(), "/w".into(), None, None);
        assert!(other.env.is_empty());
    }

    #[test]
    fn launch_with_team_ignores_team_when_resuming() {
        let f = fixture(shell());
        let mut r = req(&f, Location::MainFolder);
        r.resume = true;
        let team = TeamLaunch {
            id: "t1".into(),
            name: "팀".into(),
            member: Default::default(),
            mates: Vec::new(),
            leader_key: None,
        };
        let l = f.launcher.launch_with_team(&r, Some(&team)).unwrap();
        assert!(!l.brief_in_args);
    }

    #[test]
    fn session_settings_come_before_the_prompt() {
        let settings = Path::new("/home/me/.pitwall/session-hooks.json");
        let spec = spawn_spec("claude".into(), "/w".into(), Some(settings), Some("go"));
        assert_eq!(
            spec.args,
            vec![
                "--settings".to_owned(),
                settings.to_string_lossy().into_owned(),
                "--".to_owned(),
                "go".to_owned()
            ]
        );
        let spec = spawn_spec("claude".into(), "/w".into(), Some(settings), None);
        assert_eq!(spec.args.len(), 2);
    }

    /// 세션 hook으로 띄울 때만 전역 hook을 건너뛰라는 표시를 심는다.
    #[test]
    fn session_hooks_flag_env_only_with_settings() {
        let settings = Path::new("/home/me/.pitwall/session-hooks.json");
        let on = spawn_spec("claude".into(), "/w".into(), Some(settings), None);
        assert_eq!(
            on.env,
            vec![(pty::SESSION_HOOKS_ENV.to_owned(), "1".to_owned())]
        );
        let off = spawn_spec("claude".into(), "/w".into(), None, Some("go"));
        assert!(off.env.is_empty());
    }

    /// hook 비밀값: tag마다 다르고, 같은 서버에서는 늘 같으며, 다른 서버(비밀값)와는 다르다.
    #[test]
    fn hook_key_is_per_tag_and_per_server() {
        let f = fixture("claude");
        let a = Uuid::new_v4();
        let b = Uuid::new_v4();
        let key = f.launcher.hook_key(a);
        assert_eq!(key.len(), 64);
        assert!(key.bytes().all(|c| c.is_ascii_hexdigit()));
        assert_eq!(f.launcher.hook_key(a), key);
        assert_ne!(f.launcher.hook_key(b), key);
        assert!(f.launcher.is_hook_key(a, &key));
        assert!(!f.launcher.is_hook_key(b, &key));
        assert!(!f.launcher.is_hook_key(a, ""));
        let other = fixture("claude");
        assert!(!other.launcher.is_hook_key(a, &key));
    }

    /// 비밀값은 세션 hook으로 띄우는 Claude 세션에만 간다.
    #[test]
    fn hook_key_env_only_with_session_hooks() {
        let settings = Path::new("/home/me/.pitwall/session-hooks.json");
        let mut on = spawn_spec("claude".into(), "/w".into(), Some(settings), None);
        add_hook_key(&mut on, "k".repeat(64));
        assert!(
            on.env
                .contains(&(pty::HOOK_KEY_ENV.to_owned(), "k".repeat(64)))
        );
        let mut off = spawn_spec("claude".into(), "/w".into(), None, None);
        add_hook_key(&mut off, "k".repeat(64));
        assert!(off.env.is_empty());
    }

    #[test]
    fn session_settings_are_off_by_default_and_turn_on_with_a_safe_path() {
        let f = fixture(shell());
        assert!(!f.launcher.uses_session_hooks());
        let board = f.launcher.board().clone();
        let on = Launcher::with_program(board.clone(), shell())
            .with_session_settings(f.root.join("session-hooks.json"));
        assert!(on.uses_session_hooks());
        // cmd가 다시 해석하는 문자가 든 경로는 켜지 않는다 (배치 파일로 띄울 수 있으므로).
        let bad = Launcher::with_program(board, shell())
            .with_session_settings(f.root.join("a&b").join("session-hooks.json"));
        assert!(!bad.uses_session_hooks());
    }

    /// `examples/argv_echo.rs`(받은 인자를 16진수로 찍는다)의 exe. 위치는 cargo 버전마다 달라서
    /// cargo에 빌드를 맡기고 경로를 받는다(이미 빌드돼 있으면 바로 끝난다).
    #[cfg(windows)]
    fn argv_echo_exe() -> PathBuf {
        example_exe("argv_echo")
    }

    fn example_exe(name: &str) -> PathBuf {
        let cargo = std::env::var_os("CARGO").unwrap_or_else(|| "cargo".into());
        let out = crate::process::command(cargo)
            .current_dir(env!("CARGO_MANIFEST_DIR"))
            .args(["build", "-q", "--example", name])
            .arg("--message-format=json")
            .output()
            .unwrap();
        assert!(
            out.status.success(),
            "{}",
            String::from_utf8_lossy(&out.stderr)
        );
        String::from_utf8_lossy(&out.stdout)
            .lines()
            .filter_map(|l| serde_json::from_str::<serde_json::Value>(l).ok())
            .filter(|m| m["target"]["name"] == name)
            .find_map(|m| m["executable"].as_str().map(PathBuf::from))
            .expect("example exe")
    }

    /// 화면 출력에서 argv_echo가 찍은 인자들을 되살린다. `ARGS-END`가 나올 때까지 기다린다.
    #[cfg(windows)]
    fn echoed_args(launcher: &Launcher, id: &str) -> Vec<String> {
        let (_, mut att) = launcher.attach(id).unwrap();
        let start = Instant::now();
        let mut seen = att.backlog.clone();
        let text = loop {
            let text = String::from_utf8_lossy(&seen).into_owned();
            if text.contains("ARGS-END") {
                break text;
            }
            assert!(start.elapsed() < Duration::from_secs(15), "{text:?}");
            match att.live.try_recv() {
                Ok(chunk) => seen.extend_from_slice(&chunk),
                Err(_) => std::thread::sleep(Duration::from_millis(20)),
            }
        };
        text.split("ARG:")
            .skip(1)
            .map(|s| {
                let hex: String = s.chars().take_while(char::is_ascii_hexdigit).collect();
                let bytes: Vec<u8> = (0..hex.len())
                    .step_by(2)
                    .map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap())
                    .collect();
                String::from_utf8(bytes).unwrap()
            })
            .collect()
    }

    /// npm 심(`claude.cmd`)이면 안의 exe를 바로 띄워서, cmd 특수 문자·줄바꿈이 든 첫 지시가
    /// 한 글자도 바뀌지 않고 그대로 넘어간다 (DESIGN.md 4.5, 2026-12-07).
    #[cfg(windows)]
    #[test]
    fn npm_shim_runs_the_exe_and_passes_the_prompt_unchanged() {
        let bin = tempfile::tempdir().unwrap();
        let shim = bin.path().join("claude.cmd");
        let exe = bin
            .path()
            .join(r"node_modules\@anthropic-ai\claude-code\bin\claude.exe");
        std::fs::create_dir_all(exe.parent().unwrap()).unwrap();
        std::fs::copy(argv_echo_exe(), &exe).unwrap();
        std::fs::write(
            &shim,
            "@ECHO off\r\nGOTO start\r\n:find_dp0\r\nSET dp0=%~dp0\r\nEXIT /b\r\n:start\r\nSETLOCAL\r\nCALL :find_dp0\r\n\"%dp0%\\node_modules\\@anthropic-ai\\claude-code\\bin\\claude.exe\"   %*\r\n",
        )
        .unwrap();
        let f = fixture(shim.to_str().unwrap());

        let prompts = [
            "로그인 버튼(헤더) \"Save\" 100% 멈춤 & a|b <x> ^!",
            "첫 줄\n둘째 줄\r\n셋째 %PATH% !X!",
            r#"끝 역슬래시 \ 와 \"따옴표\" C:\dir\"#,
            "-p --dangerously-skip-permissions",
        ];
        for p in prompts {
            let mut r = req(&f, Location::MainFolder);
            r.prompt = Some(p.into());
            let s = f.launcher.launch(&r).unwrap();
            assert_eq!(
                echoed_args(&f.launcher, &s.id),
                vec!["--".to_owned(), p.to_owned()],
                "{p:?}"
            );
            // 받은 인자를 찍고 바로 끝나는 프로그램이라 이미 끝났을 수 있다.
            f.launcher.stop(&s.id).unwrap();
        }

        // 모르는 모양의 심은 지금처럼 cmd를 거치므로 특수 문자를 거부한다.
        std::fs::write(&shim, "@echo off\r\n\"%~dp0\\other.exe\" %*\r\n").unwrap();
        let mut r = req(&f, Location::MainFolder);
        r.prompt = Some("a & b".into());
        assert!(matches!(
            f.launcher.launch(&r),
            Err(LaunchError::UnsafePrompt)
        ));
    }

    #[test]
    fn batch_program_rejects_cmd_metacharacters() {
        let bat = Path::new(r"C:\npm\claude.cmd");
        let exe = Path::new(r"C:\bin\claude.exe");
        for bad in [
            "a & calc",
            "100%",
            "say \"hi\"",
            "x|y",
            "line\nbreak",
            "a^b",
        ] {
            assert_eq!(check_prompt(bat, bad).is_err(), cfg!(windows), "{bad:?}");
            assert!(check_prompt(exe, bad).is_ok(), "{bad:?}");
        }
        assert!(check_prompt(bat, "fix the login bug, then run tests.").is_ok());
    }

    /// `-`로 시작하는 첫 지시는 `--` 뒤에 둬서 claude 옵션으로 읽히지 않게 한다 (DESIGN.md 4.5).
    #[test]
    fn dash_prompt_comes_after_end_of_options() {
        let settings = Path::new("/s.json");
        for p in ["--dangerously-skip-permissions", "-p foo", "-"] {
            let spec = spawn_spec("claude".into(), "/w".into(), Some(settings), Some(p));
            assert_eq!(
                spec.args,
                vec![
                    "--settings".to_owned(),
                    settings.to_string_lossy().into_owned(),
                    "--".to_owned(),
                    p.to_owned()
                ]
            );
        }
        // `-`로 시작하는 지시도 거부하지 않는다 (배치 파일 규칙은 cmd 특수 문자만 본다).
        assert!(check_prompt(Path::new(r"C:\npm\claude.cmd"), "--help me").is_ok());
    }

    /// 권한 모드는 Claude에만, 팀 인자·`--resume`·첫 지시보다 앞에 넘긴다 (DESIGN.md 4.5 "Claude Code 권한 모드").
    #[test]
    fn claude_permission_mode_precedes_team_resume_and_prompt() {
        for (wire, mode) in [
            ("accept_edits", "acceptEdits"),
            ("auto", "auto"),
            ("bypass", "bypassPermissions"),
        ] {
            let p: ClaudePermission = serde_json::from_value(serde_json::json!(wire)).unwrap();
            let pm = vec!["--permission-mode".to_owned(), mode.to_owned()];
            assert_eq!(permission_args(Some(p)), pm);
            assert_eq!(
                claude_launch_args(Some(p), Vec::new(), Some("go"), false),
                [pm.clone(), vec!["--".into(), "go".into()]].concat()
            );
            assert_eq!(
                claude_launch_args(Some(p), Vec::new(), None, true),
                [pm.clone(), vec!["--resume".into()]].concat()
            );
            let team = vec!["--disallowedTools".to_owned()];
            assert_eq!(
                claude_launch_args(Some(p), team.clone(), Some("go"), false),
                [pm, team, vec!["--".into(), "go".into()]].concat()
            );
        }
        assert!(permission_args(None).is_empty());
        assert_eq!(
            claude_launch_args(None, Vec::new(), Some("go"), false),
            vec!["--", "go"]
        );
        assert!(serde_json::from_value::<ClaudePermission>(serde_json::json!("manual")).is_err());
    }

    /// 이전 대화 열기 (DESIGN.md 6.1 "`resume: true`"): id 없이 `--resume`만 넘긴다.
    #[test]
    fn resume_runs_picker_without_an_id() {
        assert_eq!(claude_args(None, true), vec!["--resume".to_owned()]);
        assert_eq!(
            claude_args(Some("go"), false),
            vec!["--".to_owned(), "go".to_owned()]
        );
        assert!(claude_args(None, false).is_empty());
        let r: LaunchRequest = serde_json::from_value(serde_json::json!({
            "project_id": "p", "location": "main_folder"
        }))
        .unwrap();
        assert!(!r.resume, "기본은 새 대화");
    }

    /// 새 worktree에는 지난 대화가 없고, `--resume` 뒤의 첫 지시는 대화 id로 읽힌다. 아무것도 만들지 않는다.
    #[test]
    fn resume_rejects_new_worktree_and_prompt() {
        let f = fixture(shell());
        let mut r = req(&f, Location::NewWorktree);
        r.branch = Some("feat".into());
        r.resume = true;
        assert!(matches!(
            f.launcher.launch(&r),
            Err(LaunchError::InvalidResume)
        ));
        assert!(!f.root.join("app-feat").exists());
        let mut r = req(&f, Location::MainFolder);
        r.resume = true;
        r.prompt = Some("go".into());
        assert!(matches!(
            f.launcher.launch(&r),
            Err(LaunchError::InvalidResume)
        ));
        assert!(f.launcher.board().sessions(None).is_empty());
        // 빈 첫 지시는 없는 것과 같다.
        r.prompt = Some("  ".into());
        let s = f.launcher.launch(&r).unwrap();
        f.launcher.stop(&s.id).unwrap();
    }

    #[test]
    fn location_deserializes_snake_case() {
        let r: LaunchRequest = serde_json::from_value(serde_json::json!({
            "project_id": "p", "location": "new_worktree", "branch": "b"
        }))
        .unwrap();
        assert_eq!(r.location, Location::NewWorktree);
        for (s, l) in [
            ("existing_worktree", Location::ExistingWorktree),
            ("main_folder", Location::MainFolder),
        ] {
            assert_eq!(serde_json::from_value::<Location>(s.into()).unwrap(), l);
        }
    }
}

#[cfg(test)]
mod restart_tests {
    use super::*;
    use crate::claude_update::RESTART_QUIET;
    use crate::hooks::{HookKind, HookPayload};
    use crate::session::Status;
    use std::time::Instant;

    struct Rig {
        _dir: tempfile::TempDir,
        exe: PathBuf,
        project_id: String,
        launcher: Launcher,
    }

    /// 가짜 claude: 임시 폴더의 스크립트(다시 쓸 수 있다). 인자는 무시하고 오래 산다.
    fn rig() -> Rig {
        let dir = tempfile::tempdir().unwrap();
        let root = paths::normalize(dir.path());
        let repo = git::tests::init_repo(&root);
        let exe = root.join(if cfg!(windows) {
            "fake-claude.cmd"
        } else {
            "fake-claude"
        });
        write_exe(&exe, "v1");
        let board = Arc::new(Board::load(root.join("config.toml")).unwrap());
        let project_id = board.add_project(&repo).unwrap().id;
        let launcher = Launcher::with_program(board, exe.to_string_lossy());
        Rig {
            _dir: dir,
            exe,
            project_id,
            launcher,
        }
    }

    fn write_exe(path: &Path, marker: &str) {
        let body = if cfg!(windows) {
            format!("@echo off\r\nrem {marker}\r\nping -n 120 127.0.0.1 >nul\r\n")
        } else {
            format!("#!/bin/sh\n# {marker}\nsleep 120\n")
        };
        // 실행 중인 파일은 덮어쓰기가 막힐 수 있어 새 파일을 만들어 바꾼다.
        let tmp = path.with_extension("new");
        std::fs::write(&tmp, body).unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o755)).unwrap();
        }
        // Windows: 막 뜬 cmd.exe나 백신이 잠깐 파일을 쥐고 있으면 바꾸기가 거절된다
        // (CI에서 Access is denied). 실제 업데이트처럼 잠시 뒤 다시 한다.
        let mut tries = 0;
        while let Err(e) = std::fs::rename(&tmp, path) {
            tries += 1;
            assert!(tries < 100, "가짜 claude를 바꾸지 못함: {e}");
            std::thread::sleep(std::time::Duration::from_millis(50));
        }
    }

    fn launch(r: &Rig, perm: Option<ClaudePermission>) -> Session {
        r.launcher
            .launch(&LaunchRequest {
                project_id: r.project_id.clone(),
                location: Location::MainFolder,
                branch: None,
                base: None,
                worktree: None,
                prompt: None,
                resume: false,
                team: None,
                member: None,
                codex_reviewer: None,
                claude_permission: perm,
                agent: Agent::Claude,
            })
            .unwrap()
    }

    fn hook(r: &Rig, kind: HookKind, tag: Uuid, sid: &str) {
        let p = HookPayload::parse(
            serde_json::json!({"session_id": sid})
                .to_string()
                .as_bytes(),
        )
        .unwrap();
        r.launcher
            .board()
            .handle_terminal_hook(kind, &p, tag, Timestamp::now());
    }

    /// hook으로 대화 id를 묶고 `Idle`로 만든다. 돌려주는 값은 (tag, 묶인 id).
    fn idle(r: &Rig, perm: Option<ClaudePermission>) -> (Uuid, String) {
        let s = launch(r, perm);
        let tag = s.origin.tag();
        let sid = format!("conv-{tag}");
        hook(r, HookKind::SessionStart, tag, &sid);
        hook(r, HookKind::UserPromptSubmit, tag, &sid);
        hook(r, HookKind::Stop, tag, &sid);
        let got = r
            .launcher
            .board()
            .sessions(None)
            .into_iter()
            .find(|s| s.id == sid)
            .unwrap();
        assert_eq!(got.status, Status::Idle);
        (tag, sid)
    }

    fn later() -> (Timestamp, Instant) {
        (
            Timestamp::now() + std::time::Duration::from_secs(61),
            Instant::now() + std::time::Duration::from_secs(61),
        )
    }

    fn cands(r: &Rig) -> Vec<String> {
        let (n, i) = later();
        r.launcher.candidates_at(n, i, RESTART_QUIET)
    }

    /// 새 exe를 두 번 잇달아 본 뒤의 후보(첫 번째는 아직 쓰는 중일 수 있어 거른다).
    fn settled(r: &Rig) -> Vec<String> {
        let _ = cands(r);
        cands(r)
    }

    #[test]
    fn exe_still_being_written_is_not_a_candidate() {
        let r = rig();
        let (_, sid) = idle(&r, None);
        write_exe(&r.exe, "half");
        assert!(cands(&r).is_empty(), "처음 본 새 모습");
        write_exe(&r.exe, "half and more: still copying");
        assert!(cands(&r).is_empty(), "그사이 또 바뀜");
        assert_eq!(cands(&r), vec![sid], "두 번 잇달아 같음");
        r.launcher.end_all();
    }

    #[test]
    fn idle_session_with_new_exe_is_a_candidate() {
        let r = rig();
        let (_, sid) = idle(&r, None);
        assert!(cands(&r).is_empty(), "exe 그대로");
        write_exe(&r.exe, "version two is longer");
        assert_eq!(settled(&r), vec![sid]);
        r.launcher.end_all();
    }

    #[test]
    fn quiet_zero_makes_a_candidate_immediately() {
        let r = rig();
        let (_, sid) = idle(&r, None);
        write_exe(&r.exe, "version two is longer");
        assert!(
            r.launcher
                .restart_candidates(Timestamp::now(), RESTART_QUIET)
                .is_empty()
        );
        let _ = r
            .launcher
            .restart_candidates(Timestamp::now(), Duration::ZERO);
        assert_eq!(
            r.launcher
                .restart_candidates(Timestamp::now(), Duration::ZERO),
            vec![sid]
        );
        r.launcher.end_all();
    }

    #[test]
    fn working_session_is_not_a_candidate() {
        let r = rig();
        let (tag, sid) = idle(&r, None);
        hook(&r, HookKind::UserPromptSubmit, tag, &sid);
        write_exe(&r.exe, "version two is longer");
        assert!(cands(&r).is_empty());
        r.launcher.end_all();
    }

    #[test]
    fn idle_under_60s_is_not_a_candidate() {
        let r = rig();
        idle(&r, None);
        write_exe(&r.exe, "version two is longer");
        let now = Timestamp::now() + std::time::Duration::from_secs(59);
        let now_i = Instant::now() + std::time::Duration::from_secs(61);
        assert!(
            r.launcher
                .candidates_at(now, now_i, RESTART_QUIET)
                .is_empty()
        );
        r.launcher.end_all();
    }

    #[test]
    fn team_session_is_not_a_candidate() {
        let r = rig();
        let (tag, _) = idle(&r, None);
        r.launcher.board().set_team(tag, Some("t"));
        write_exe(&r.exe, "version two is longer");
        assert!(cands(&r).is_empty());
        r.launcher.end_all();
    }

    #[test]
    fn bypass_session_is_not_a_candidate() {
        let r = rig();
        idle(&r, Some(ClaudePermission::Bypass));
        write_exe(&r.exe, "version two is longer");
        assert!(cands(&r).is_empty());
        r.launcher.end_all();
    }

    #[test]
    fn unbound_session_is_not_a_candidate() {
        let r = rig();
        let s = launch(&r, None);
        assert_eq!(s.id, s.origin.tag().to_string());
        write_exe(&r.exe, "version two is longer");
        assert!(cands(&r).is_empty());
        r.launcher.end_all();
    }

    #[test]
    fn skipped_tag_is_not_a_candidate() {
        let r = rig();
        let (tag, sid) = idle(&r, None);
        write_exe(&r.exe, "version two is longer");
        assert_eq!(settled(&r), vec![sid]);
        r.launcher.skip_restart(tag);
        assert!(cands(&r).is_empty());
        r.launcher.end_all();
    }

    #[test]
    fn typed_text_blocks_restart() {
        let r = rig();
        let (_, sid) = idle(&r, None);
        write_exe(&r.exe, "version two is longer");
        r.launcher.input(&sid, b"abc").unwrap();
        assert!(cands(&r).is_empty());
        r.launcher.input(&sid, b"\r").unwrap();
        assert_eq!(settled(&r), vec![sid]);
        r.launcher.end_all();
    }

    #[test]
    fn escape_sequences_do_not_count_as_typing() {
        let r = rig();
        let (_, sid) = idle(&r, None);
        write_exe(&r.exe, "version two is longer");
        r.launcher.input(&sid, b"\x1b[I").unwrap();
        assert_eq!(settled(&r), vec![sid]);
        r.launcher.end_all();
    }

    #[test]
    fn pasted_text_blocks_restart() {
        let r = rig();
        let (_, sid) = idle(&r, None);
        write_exe(&r.exe, "version two is longer");
        r.launcher
            .input(&sid, b"\x1b[200~unsent prompt\x1b[201~")
            .unwrap();
        assert!(cands(&r).is_empty());
        r.launcher.input(&sid, b"\r").unwrap();
        assert_eq!(settled(&r), vec![sid]);
        r.launcher.end_all();
    }

    #[test]
    fn recent_input_blocks_restart() {
        let r = rig();
        let (_, sid) = idle(&r, None);
        write_exe(&r.exe, "version two is longer");
        r.launcher.input(&sid, b"\r").unwrap();
        let now = Timestamp::now() + std::time::Duration::from_secs(61);
        assert!(
            r.launcher
                .candidates_at(now, Instant::now(), RESTART_QUIET)
                .is_empty()
        );
        r.launcher.end_all();
    }

    #[test]
    fn dismiss_forgets_the_session() {
        let r = rig();
        let (_, sid) = idle(&r, None);
        assert_eq!(r.launcher.restart_tracked(), 1);
        let _ = r.launcher.stop(&sid);
        r.launcher.dismiss(&sid).unwrap();
        assert_eq!(r.launcher.restart_tracked(), 0);
        r.launcher.end_all();
    }
}
