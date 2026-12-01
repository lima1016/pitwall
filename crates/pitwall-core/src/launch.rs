//! owned 세션 만들기와 다루기 (DESIGN.md 4.5, 4.6).
//! 작업 위치를 정하고(필요하면 worktree 생성) PTY로 claude를 띄운 뒤 보드에 등록한다.

use std::path::{Path, PathBuf};
use std::sync::Arc;

use chrono::Utc;
use serde::Deserialize;
use uuid::Uuid;

use crate::git::{self, BranchError, GitError};
use crate::paths;
use crate::project::Project;
use crate::pty::{self, Attachment, PtyError, PtyManager, SpawnSpec};
use crate::session::Session;
use crate::session::registry::{Board, DismissError, StopError};

/// 처음 띄울 때 터미널 크기. 브라우저가 붙으면 resize로 맞춘다.
const INITIAL_COLS: u16 = 120;
const INITIAL_ROWS: u16 = 30;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Location {
    NewWorktree,
    ExistingWorktree,
    MainFolder,
}

/// `POST /api/sessions` 본문.
#[derive(Debug, Clone, Deserialize)]
pub struct LaunchRequest {
    pub project_id: String,
    pub location: Location,
    #[serde(default)]
    pub branch: Option<String>,
    #[serde(default)]
    pub worktree: Option<PathBuf>,
    #[serde(default)]
    pub prompt: Option<String>,
}

#[derive(Debug, thiserror::Error)]
pub enum LaunchError {
    #[error("project not found")]
    ProjectNotFound,
    #[error(transparent)]
    Branch(#[from] BranchError),
    #[error("worktree path is required")]
    MissingWorktree,
    #[error("not a worktree of this project: {0}")]
    UnknownWorktree(PathBuf),
    #[error(
        "the first prompt contains characters that cmd.exe would interpret (\" % ^ & | < > ! ( ) or a newline); start without a prompt and type it in the terminal"
    )]
    UnsafePrompt,
    #[error(transparent)]
    Git(#[from] GitError),
    #[error("'{0}' was not found in PATH")]
    ProgramNotFound(String),
    #[error(transparent)]
    Spawn(PtyError),
}

#[derive(Debug, thiserror::Error)]
pub enum PtyAccessError {
    #[error("session not found or not started by pitwall")]
    NotOwned,
    #[error(transparent)]
    Pty(#[from] PtyError),
}

/// owned 세션 관리자. 보드와 PTY를 함께 다룬다.
pub struct Launcher {
    board: Arc<Board>,
    ptys: PtyManager,
    /// 실행할 프로그램 이름이나 경로. 기본 `claude`. 테스트에서 셸로 바꾼다.
    program: String,
}

impl Launcher {
    pub fn new(board: Arc<Board>) -> Self {
        Launcher::with_program(board, "claude")
    }

    pub fn with_program(board: Arc<Board>, program: impl Into<String>) -> Self {
        Launcher {
            board,
            ptys: PtyManager::default(),
            program: program.into(),
        }
    }

    /// 세션을 만든다. 실패하면 세션을 남기지 않는다. 블로킹(git, 프로세스 실행).
    pub fn launch(&self, req: &LaunchRequest) -> Result<Session, LaunchError> {
        let project = self
            .board
            .project(&req.project_id)
            .ok_or(LaunchError::ProjectNotFound)?;
        // worktree를 만들기 전에 실패할 수 있는 것을 먼저 검사한다.
        let program = pty::find_program(&self.program)
            .ok_or_else(|| LaunchError::ProgramNotFound(self.program.clone()))?;
        let prompt = req
            .prompt
            .as_deref()
            .map(str::trim)
            .filter(|p| !p.is_empty());
        if let Some(p) = prompt {
            check_prompt(&program, p)?;
        }
        let (workspace, branch) = resolve_workspace(&project, req)?;
        self.spawn_owned(program, workspace, branch, spawn_spec_args(prompt))
    }

    /// 이미 정해진 작업 폴더에서 주어진 인자로 claude를 owned로 띄운다 (M6.3 세션 복원).
    /// 폴더 검사와 인자 검사는 호출한 쪽이 한다. 브랜치는 그 폴더의 지금 브랜치. 블로킹.
    pub fn launch_in(&self, workspace: PathBuf, args: Vec<String>) -> Result<Session, LaunchError> {
        let program = pty::find_program(&self.program)
            .ok_or_else(|| LaunchError::ProgramNotFound(self.program.clone()))?;
        let branch = git::current_branch(&workspace);
        self.spawn_owned(program, workspace, branch, args)
    }

    /// 보드에 등록하고 PTY로 띄운다. 실패하면 세션을 남기지 않는다.
    fn spawn_owned(
        &self,
        program: PathBuf,
        workspace: PathBuf,
        branch: Option<String>,
        args: Vec<String>,
    ) -> Result<Session, LaunchError> {
        let tag = Uuid::new_v4();
        let session = self
            .board
            .register_owned(tag, workspace.clone(), branch, Utc::now());
        let board = self.board.clone();
        let spec = SpawnSpec {
            program,
            args,
            cwd: workspace,
            cols: INITIAL_COLS,
            rows: INITIAL_ROWS,
        };
        let spawned = self.ptys.spawn(
            tag,
            spec,
            Box::new(move |success| board.process_exited(tag, success, Utc::now())),
        );
        if let Err(e) = spawned {
            self.board.discard_owned(tag);
            return Err(LaunchError::Spawn(e));
        }
        Ok(session)
    }

    /// 중지: 상태를 `stopped`로 바꾸고 프로세스를 죽인다.
    pub fn stop(&self, id: &str) -> Result<(), StopError> {
        let tag = self.board.stop(id, Utc::now())?;
        // PTY가 없거나 이미 끝났으면 죽일 것이 없다. 종료 결과는 종료 콜백이 반영한다.
        let _ = self.ptys.kill(tag);
        Ok(())
    }

    /// 끝난 세션을 보드에서 지운다. owned면 마지막 화면용 PTY도 같이 지운다 (DESIGN.md M6.7).
    pub fn dismiss(&self, id: &str) -> Result<(), DismissError> {
        let tag = self.board.owned_tag(id);
        self.board.dismiss(id)?;
        if let Some(tag) = tag {
            self.ptys.remove(tag);
        }
        Ok(())
    }

    fn tag(&self, id: &str) -> Result<Uuid, PtyAccessError> {
        self.board.owned_tag(id).ok_or(PtyAccessError::NotOwned)
    }

    pub fn attach(&self, id: &str) -> Result<(Uuid, Attachment), PtyAccessError> {
        let tag = self.tag(id)?;
        Ok((tag, self.ptys.attach(tag)?))
    }

    /// 입력을 그대로 쓴다. 블로킹.
    pub fn input(&self, id: &str, data: &[u8]) -> Result<(), PtyAccessError> {
        let tag = self.tag(id)?;
        Ok(self.ptys.write(tag, data)?)
    }

    pub fn resize(&self, id: &str, cols: u16, rows: u16) -> Result<(), PtyAccessError> {
        let tag = self.tag(id)?;
        Ok(self.ptys.resize(tag, cols, rows)?)
    }

    pub fn board(&self) -> &Arc<Board> {
        &self.board
    }
}

/// 첫 지시는 `claude "<prompt>"` 실행 인자로 넘긴다 (13장).
fn spawn_spec_args(prompt: Option<&str>) -> Vec<String> {
    prompt.map(|p| vec![p.to_owned()]).unwrap_or_default()
}

#[cfg(test)]
fn spawn_spec(program: PathBuf, cwd: PathBuf, prompt: Option<&str>) -> SpawnSpec {
    SpawnSpec {
        program,
        args: spawn_spec_args(prompt),
        cwd,
        cols: INITIAL_COLS,
        rows: INITIAL_ROWS,
    }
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

/// 작업 위치와 브랜치를 정한다. 새 worktree면 여기서 만든다.
fn resolve_workspace(
    project: &Project,
    req: &LaunchRequest,
) -> Result<(PathBuf, Option<String>), LaunchError> {
    match req.location {
        Location::NewWorktree => {
            let branch = req.branch.as_deref().unwrap_or("");
            git::validate_branch(&project.path, branch)?;
            let dir = git::default_worktree_dir(&project.path, branch);
            git::add_worktree(&project.path, &dir, branch)?;
            Ok((paths::normalize(&dir), Some(branch.to_owned())))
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
        Location::MainFolder => {
            let branch = git::current_branch(&project.path);
            Ok((project.path.clone(), branch))
        }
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
            worktree: None,
            prompt: None,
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
                .find(|s| s.origin.tag() == Some(tag))
                .unwrap();
            if s.status == want {
                return;
            }
            assert!(start.elapsed() < Duration::from_secs(15), "{:?}", s.status);
            std::thread::sleep(Duration::from_millis(20));
        }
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
        let Origin::Owned { tag } = s.origin else {
            panic!("owned여야 한다")
        };
        assert_eq!(s.id, tag.to_string());

        // 입력이 셸에 닿는다: exit을 보내면 정상 종료 → ended.
        f.launcher.input(&s.id, b"exit\r").unwrap();
        wait_status(&f, tag, Status::Ended);
    }

    #[test]
    fn invalid_branch_creates_nothing() {
        let f = fixture(shell());
        for (branch, want) in [
            (None, BranchError::Empty),
            (Some("has space"), BranchError::Whitespace),
        ] {
            let mut r = req(&f, Location::NewWorktree);
            r.branch = branch.map(Into::into);
            match f.launcher.launch(&r) {
                Err(LaunchError::Branch(e)) => assert_eq!(e, want),
                other => panic!("{other:?}"),
            }
        }
        let mut r = req(&f, Location::NewWorktree);
        r.branch = Some("a..b".into());
        assert!(matches!(
            f.launcher.launch(&r),
            Err(LaunchError::Branch(BranchError::Invalid(_)))
        ));
        assert!(f.launcher.board().sessions(None).is_empty());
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

    #[test]
    fn main_folder_session_and_stop() {
        let f = fixture(shell());
        let s = f.launcher.launch(&req(&f, Location::MainFolder)).unwrap();
        assert_eq!(
            paths::compare_key(&s.workspace),
            paths::compare_key(&f.repo)
        );
        let tag = s.origin.tag().unwrap();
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
            Err(PtyAccessError::NotOwned)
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
        assert!(matches!(
            rx.try_recv(),
            Ok(crate::events::BoardEvent::SessionRemoved { .. })
        ));
    }

    #[test]
    fn pty_access_requires_owned_session() {
        let f = fixture(shell());
        assert!(matches!(
            f.launcher.input("nope", b"x"),
            Err(PtyAccessError::NotOwned)
        ));
        assert!(matches!(
            f.launcher.attach("nope"),
            Err(PtyAccessError::NotOwned)
        ));
        assert_eq!(f.launcher.stop("nope"), Err(StopError::NotFound));
    }

    #[test]
    fn prompt_is_passed_as_single_argument() {
        let spec = spawn_spec("claude".into(), "/w".into(), Some("fix the \"bug\" now"));
        assert_eq!(spec.args, vec!["fix the \"bug\" now".to_owned()]);
        assert!(
            spawn_spec("claude".into(), "/w".into(), None)
                .args
                .is_empty()
        );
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
