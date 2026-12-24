//! owned 세션 PTY (DESIGN.md 4.5). 출력은 바이트 그대로 넘긴다.
//! 다시 붙는 터미널을 위해 서버도 화면을 그려 둔다 ([`crate::term_screen`]). 출력 원본은 보관하지 않는다.
//! 세션 상태는 여기서 판단하지 않는다. 상태는 hook으로만 받는다.

use std::collections::{HashMap, VecDeque};
use std::ffi::OsStr;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::mpsc::{SyncSender, TrySendError, sync_channel};
use std::sync::{Arc, Mutex, MutexGuard};

use portable_pty::{ChildKiller, CommandBuilder, MasterPty, PtySize, native_pty_system};
use tokio::sync::broadcast;
use uuid::Uuid;

use crate::agent::Agent;
use crate::conpty::{CodexStartup, DSR_REPLY, MODE_REPLY, StartupQueries};
use crate::term_screen::TermScreen;

/// spawn한 프로세스에 심는 환경 변수. `pitwall hook`이 읽어서 서버로 보낸다.
pub const SESSION_TAG_ENV: &str = "PITWALL_SESSION_TAG";
/// 세션 hook 비밀값 (DESIGN.md 4.5). 물려받은 값은 빼고 세션 hook을 켠 Claude 세션에만 새로 넣는다.
pub const HOOK_KEY_ENV: &str = "PITWALL_HOOK_KEY";
/// 세션 hook(`claude --settings`)으로 띄웠을 때만 `1`로 심는 환경 변수 (DESIGN.md 4.5 "세션 hook").
/// 전역 hook으로 실행된 `pitwall hook`은 이 값과 tag가 있으면 서버가 어차피 버릴 이벤트이므로
/// 아무것도 보내지 않고 끝낸다. 부모 환경에서 물려받은 값은 spawn 때 늘 지운다.
pub const SESSION_HOOKS_ENV: &str = "PITWALL_SESSION_HOOKS";
/// 한 연결이 못 보낸 출력이 이보다 많으면 버리고 그려 둔 화면을 다시 보낸다 (DESIGN.md 6.2).
pub const RESYNC_BEHIND: usize = 256 * 1024;
/// 끝난 PTY(마지막 화면)를 몇 개까지 남길지 (DESIGN.md M6.7). 오래된 것부터 지운다.
pub const KEEP_EXITED: usize = 16;
/// 터미널 크기 상한 (DESIGN.md 4.5). 8K 화면(7680×4320)을 8×9 px 글자로 채워도 960×480이다.
/// 넘는 크기는 앱 버그다. 그대로 받으면 화면 칸(cols × rows)을 잡다가 할당 실패로 서버가 죽는다.
pub const MAX_COLS: u16 = 1000;
pub const MAX_ROWS: u16 = 500;

/// 크기를 1..=상한으로 맞춘다.
fn capped(cols: u16, rows: u16) -> (u16, u16) {
    (cols.clamp(1, MAX_COLS), rows.clamp(1, MAX_ROWS))
}
/// 실시간 출력 채널 크기 (조각 수). 이보다 밀린 구독자는 중간 출력을 놓친다.
const LIVE_CAPACITY: usize = 1024;
const READ_CHUNK: usize = 8 * 1024;
/// 쓰기 스레드로 넘어가기 전에 쌓아 두는 입력 조각 수. 넘치면 [`PtyError::InputBusy`].
const INPUT_QUEUE: usize = 256;
/// 아직 쓰지 않은 입력 바이트 합의 상한. 넘치면 [`PtyError::InputBusy`]. 가장 큰 메시지(8 MiB 붙여넣기) 둘이 들어간다.
const INPUT_QUEUE_BYTES: usize = 16 * 1024 * 1024;

/// Claude Code가 자기가 띄우는 자식 프로세스(Bash 도구, hook 등)에 넣는 세션 표시 (공식 문서
/// code.claude.com/docs/en/env-vars). pitwall 서버나 앱이 Claude Code 세션 안에서 켜졌으면 이 값이
/// 남아 있고, 그대로 넘기면 띄운 claude가 자기를 중첩 세션으로 보고 대화 기록을 저장하지 않는다
/// (docs/en/errors "Transcript saving is off — inherited CLAUDE_CODE_CHILD_SESSION marker").
/// 사용자가 정하는 변수는 넣지 않는다 (DESIGN.md 4.5).
const PARENT_SESSION_ENV: [&str; 7] = [
    "CLAUDECODE",
    "CLAUDE_CODE_CHILD_SESSION",
    "CLAUDE_CODE_SESSION_ID",
    "CLAUDE_PID",
    "CLAUDE_EFFORT",
    "CLAUDE_CODE_MESSAGING_SOCKET",
    "CLAUDE_CODE_MESSAGING_TOKEN",
];

/// 부모 Claude Code 세션 표시를 뺀다. pitwall이 띄우는 claude는 늘 독립 세션이다.
fn scrub_parent_session(cmd: &mut CommandBuilder) {
    for name in PARENT_SESSION_ENV {
        cmd.env_remove(name);
    }
}

/// 띄울 명령과 환경. 부모 Claude 세션 표시와 물려받은 [`SESSION_HOOKS_ENV`]는 빼고,
/// tag와 `spec.env`를 넣는다.
fn command(tag: Uuid, spec: &SpawnSpec) -> CommandBuilder {
    let mut cmd = CommandBuilder::new(spec.program.as_os_str());
    cmd.args(&spec.args);
    cmd.cwd(spec.cwd.as_os_str());
    scrub_parent_session(&mut cmd);
    cmd.env_remove(SESSION_HOOKS_ENV);
    cmd.env_remove(HOOK_KEY_ENV);
    cmd.env(SESSION_TAG_ENV, tag.to_string());
    // 클라이언트(앱) 터미널은 xterm2다.
    cmd.env("TERM", "xterm-256color");
    cmd.env("COLORTERM", "truecolor");
    // macOS: Finder로 띄운 서버의 짧은 PATH 대신 로그인 셸 PATH (claude 안의 Bash 도구도 이것을 쓴다).
    #[cfg(target_os = "macos")]
    if let Some(path) = crate::process::search_path() {
        cmd.env("PATH", path);
    }
    for (k, v) in &spec.env {
        cmd.env(k, v);
    }
    default_python_utf8(&mut cmd);
    cmd
}

/// Bash 도구가 띄우는 Python의 출력을 UTF-8로. 한국어 Windows에서 Python은 파이프 출력을 cp949로 써서
/// UTF-8로 읽는 Claude Code에서 한글이 깨진다. 사용자가 `PYTHONUTF8`이나 `PYTHONIOENCODING`을 정했으면 둔다.
fn default_python_utf8(cmd: &mut CommandBuilder) {
    if cmd.get_env("PYTHONUTF8").is_none() && cmd.get_env("PYTHONIOENCODING").is_none() {
        cmd.env("PYTHONUTF8", "1");
    }
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// 다시 그릴 출력 안에서 터미널 크기가 바뀐 곳.
/// `offset` 바이트부터는 `cols`×`rows` 터미널에 그린 출력이다.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize)]
pub struct SizeMark {
    pub offset: usize,
    pub cols: u16,
    pub rows: u16,
}

/// 다시 붙는 터미널에 그려 줄 화면. 프로세스가 끝나고 출력이 다 오면 바이트로 굳힌다.
enum Screen {
    Live(Box<TermScreen>),
    Done {
        snapshot: Vec<u8>,
        cols: u16,
        rows: u16,
    },
}

impl Screen {
    /// 다시 그릴 바이트와 그 크기 표시(맨 앞 하나).
    fn snapshot(&self) -> (Vec<u8>, Vec<SizeMark>) {
        let (bytes, cols, rows) = match self {
            Screen::Live(s) => {
                let (cols, rows) = s.size();
                (s.snapshot(), cols, rows)
            }
            Screen::Done {
                snapshot,
                cols,
                rows,
            } => (snapshot.clone(), *cols, *rows),
        };
        (
            bytes,
            vec![SizeMark {
                offset: 0,
                cols,
                rows,
            }],
        )
    }

    /// 보관 중인 바이트(대략): 남긴 줄 + 화면 칸 수, 또는 굳힌 바이트.
    fn kept_bytes(&self) -> usize {
        match self {
            Screen::Live(s) => {
                let (cols, rows) = s.size();
                s.history_bytes() + usize::from(cols) * usize::from(rows)
            }
            Screen::Done { snapshot, .. } => snapshot.len(),
        }
    }

    /// 해석기를 버리고 지금 화면을 바이트로 굳힌다.
    fn freeze(&mut self) {
        if let Screen::Live(s) = self {
            let (cols, rows) = s.size();
            *self = Screen::Done {
                snapshot: s.snapshot(),
                cols,
                rows,
            };
        }
    }
}

/// 실행할 명령.
#[derive(Clone)]
pub struct SpawnSpec {
    pub agent: Agent,
    pub program: PathBuf,
    pub args: Vec<String>,
    pub cwd: PathBuf,
    pub cols: u16,
    pub rows: u16,
    /// 더 넣을 환경 변수 (예: [`SESSION_HOOKS_ENV`]).
    pub env: Vec<(String, String)>,
}

// 환경에는 리더 비밀값 같은 것이 있어 값은 찍지 않는다(이름만).
impl std::fmt::Debug for SpawnSpec {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let keys: Vec<&str> = self.env.iter().map(|(k, _)| k.as_str()).collect();
        f.debug_struct("SpawnSpec")
            .field("agent", &self.agent)
            .field("program", &self.program)
            .field("args", &self.args)
            .field("cwd", &self.cwd)
            .field("cols", &self.cols)
            .field("rows", &self.rows)
            .field("env_keys", &keys)
            .finish()
    }
}

#[cfg(test)]
mod spec_debug_tests {
    use super::*;

    #[test]
    fn spawn_spec_debug_hides_env_values() {
        let spec = SpawnSpec {
            agent: Agent::Claude,
            program: "claude".into(),
            args: vec![],
            cwd: "/w".into(),
            cols: 80,
            rows: 24,
            env: vec![("PITWALL_LEADER_KEY".into(), "s3cr3t-value".into())],
        };
        let dbg = format!("{spec:?}");
        assert!(dbg.contains("PITWALL_LEADER_KEY"), "{dbg}");
        assert!(!dbg.contains("s3cr3t-value"), "{dbg}");
    }
}

#[derive(Debug, thiserror::Error)]
pub enum PtyError {
    #[error("failed to start process: {0}")]
    Spawn(String),
    #[error("no terminal for this session")]
    NotFound,
    #[error("the process has exited")]
    Exited,
    #[error("terminal I/O failed: {0}")]
    Io(String),
    /// 프로세스가 입력을 읽지 않아 입력 큐가 찼다.
    #[error("terminal input is not being read")]
    InputBusy,
}

/// 프로세스가 끝나면 한 번 불린다. 인자는 exit code 0 여부.
pub type ExitCallback = Box<dyn FnOnce(bool) + Send>;

/// 터미널 제목으로 컨텍스트 사용률(%)이 오고 직전과 다르면 불린다. 출력 펌프 스레드에서, 잠금 없이.
pub type ContextCallback = Box<dyn Fn(u8) + Send>;

/// attach 결과: 지금까지 그려 둔 화면과, 그 뒤 출력을 받을 구독. 둘 사이에 빠지거나 겹치는 출력이 없다.
pub struct Attachment {
    /// 새 터미널에 그리면 지금 화면이 되는 바이트 ([`TermScreen::snapshot`]).
    pub backlog: Vec<u8>,
    /// `backlog`를 그릴 크기. 맨 앞(0) 하나다.
    pub sizes: Vec<SizeMark>,
    pub live: broadcast::Receiver<Arc<[u8]>>,
}

struct Output {
    screen: Screen,
    /// 실시간 출력. 출력이 다 오면 None으로 닫아 구독(전달 작업)이 `Closed`로 끝나게 한다.
    tx: Option<broadcast::Sender<Arc<[u8]>>>,
}

/// 잠금을 따로 둔다: 프로세스가 입력을 읽지 않아 쓰기가 막혀도 resize·kill·종료 처리는 기다리지 않는다.
struct Pty {
    output: Mutex<Output>,
    /// 살아 있는 동안만 있다. resize에 쓰고, None이면 끝난 PTY다.
    master: Mutex<Option<Box<dyn MasterPty + Send>>>,
    /// 쓰기 스레드([`start_writer`])로 가는 입력 큐. 살아 있는 동안만 있다.
    input: Mutex<Option<InputQueue>>,
    killer: Mutex<Box<dyn ChildKiller + Send + Sync>>,
    /// 프로세스 트리를 담은 Job Object ([`crate::job_tree`]). 중지하면 창 없는 것을 끝내고, 스스로 끝나면 닫기만 한다.
    #[cfg(windows)]
    tree: Mutex<Option<win32job::Job>>,
    /// 살아 있는 세션 Job 수. `tree`를 꺼낼 때 줄인다.
    #[cfg(windows)]
    live_jobs: Arc<LiveJobs>,
    /// 띄운 프로세스 id (진단·테스트용).
    pid: Option<u32>,
}

impl Pty {
    fn exited(&self) -> bool {
        lock(&self.master).is_none()
    }

    /// 프로세스가 끝났다: 의사 콘솔과 입력 큐를 닫는다. Windows ConPTY는 콘솔을 닫아야 reader가 끝난다.
    /// master는 잠금을 놓은 뒤 버린다. 콘솔 닫기(ClosePseudoConsole)는 출력이 다 빠질 때까지 막힐 수 있고,
    /// 그동안 `exited()`를 보는 `stats`·`remove`가 PTY 목록 잠금을 쥔 채 기다리면 모든 입력·attach가 멈춘다.
    fn close(&self) {
        let master = lock(&self.master).take();
        drop(master);
        // 입력 큐를 닫으면 쓰기 스레드는 하던 쓰기가 끝나는 대로(콘솔이 닫혀 실패해도) 끝난다.
        let input = lock(&self.input).take();
        drop(input);
        // 스스로 끝났다: 따로 띄운 프로세스는 남긴다. Job에 한도가 없어 닫아도 아무것도 끝나지 않는다.
        #[cfg(windows)]
        drop(self.take_tree());
    }

    /// Job을 꺼낸다(한 번만 Some). 살아 있는 세션 Job 수를 줄인다.
    #[cfg(windows)]
    fn take_tree(&self) -> Option<win32job::Job> {
        let tree = lock(&self.tree).take();
        if tree.is_some() {
            self.live_jobs.add(-1);
        }
        tree
    }
}

/// 살아 있는 세션 Job 수. `jobs.json` 기록 스레드는 0이면 아무것도 하지 않고 기다린다.
#[cfg(windows)]
#[derive(Default)]
struct LiveJobs {
    /// (수, 관리자가 없어짐)
    state: Mutex<(usize, bool)>,
    changed: std::sync::Condvar,
}

#[cfg(windows)]
impl LiveJobs {
    fn add(&self, delta: isize) {
        let mut st = lock(&self.state);
        st.0 = st.0.saturating_add_signed(delta);
        self.changed.notify_all();
    }

    fn count(&self) -> usize {
        lock(&self.state).0
    }

    fn close(&self) {
        lock(&self.state).1 = true;
        self.changed.notify_all();
    }

    /// 살아 있는 세션 Job이 생길 때까지 기다린다. 관리자가 없어졌으면 false.
    fn wait_for_jobs(&self) -> bool {
        let mut st = lock(&self.state);
        while st.0 == 0 && !st.1 {
            st = self.changed.wait(st).unwrap_or_else(|e| e.into_inner());
        }
        !st.1
    }
}

/// [`PtyManager::stats`] 결과.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq, serde::Serialize)]
pub struct PtyStats {
    pub live: usize,
    pub exited: usize,
    /// 보관 중인 화면 바이트 합계(남긴 줄 + 화면 칸 수, 끝난 것은 굳힌 바이트). 이름은 API 호환으로 둔다.
    pub ring_bytes: usize,
}

/// tag별 PTY 목록. 끝난 프로세스도 마지막 화면은 남겨 둔다.
/// 끝난 것은 최근 `keep_exited`개까지만 두고, 세션을 지우면 같이 지운다 (DESIGN.md M6.7).
pub struct PtyManager {
    shared: Arc<Shared>,
}

struct Shared {
    ptys: Mutex<HashMap<Uuid, Arc<Pty>>>,
    /// 끝난 PTY의 tag. 끝난 순서.
    exited: Mutex<VecDeque<Uuid>>,
    keep_exited: usize,
    /// 서버가 죽은 뒤 남은 프로세스를 다음 시작 때 끝내려고 적어 두는 목록 ([`crate::job_ledger`]).
    #[cfg(windows)]
    ledger: std::sync::OnceLock<crate::job_ledger::Ledger>,
    #[cfg(windows)]
    live_jobs: Arc<LiveJobs>,
}

#[cfg(windows)]
impl Drop for Shared {
    fn drop(&mut self) {
        // 기다리는 기록 스레드를 끝낸다.
        self.live_jobs.close();
    }
}

impl Shared {
    /// 프로세스가 끝났다. 상한을 넘으면 가장 먼저 끝난 PTY부터 지운다.
    fn note_exited(&self, tag: Uuid) {
        let dropped: Vec<Uuid> = {
            let mut exited = lock(&self.exited);
            exited.push_back(tag);
            let over = exited.len().saturating_sub(self.keep_exited);
            exited.drain(..over).collect()
        };
        if dropped.is_empty() {
            return;
        }
        // 지운 PTY는 목록 잠금을 놓은 뒤 버린다.
        let removed: Vec<Arc<Pty>> = {
            let mut ptys = lock(&self.ptys);
            dropped.iter().filter_map(|old| ptys.remove(old)).collect()
        };
        drop(removed);
    }

    /// 세션이 끝났다: 남은 프로세스 목록에서 뺀다.
    #[cfg(windows)]
    fn forget_job(&self, tag: Uuid) {
        if let Some(ledger) = self.ledger.get() {
            ledger.forget(tag);
        }
    }

    /// 살아 있는 세션 Job 안 프로세스를 읽어 남은 프로세스 목록에 알린다.
    /// 목록을 쓰지 않으면 아무것도 읽지 않는다.
    #[cfg(windows)]
    fn record_jobs(&self) {
        let Some(ledger) = self.ledger.get() else {
            return;
        };
        let live: Vec<(Uuid, Arc<Pty>)> = lock(&self.ptys)
            .iter()
            .filter(|(_, p)| !p.exited())
            .map(|(t, p)| (*t, p.clone()))
            .collect();
        let mut now = HashMap::new();
        for (tag, pty) in live {
            let ids = lock(&pty.tree)
                .as_ref()
                .and_then(|job| job.query_process_id_list().ok());
            let Some(ids) = ids else { continue };
            let procs = ids
                .into_iter()
                .filter_map(|p| u32::try_from(p).ok())
                .filter_map(|pid| Some((pid, crate::process::birth_time(pid)?)))
                .collect();
            now.insert(tag, procs);
        }
        ledger.observe(now);
    }
}

impl Default for PtyManager {
    fn default() -> Self {
        PtyManager::with_exited_limit(KEEP_EXITED)
    }
}

impl PtyManager {
    /// 끝난 PTY를 `keep`개까지만 남기는 관리자. 기본은 [`KEEP_EXITED`].
    pub fn with_exited_limit(keep: usize) -> Self {
        PtyManager {
            shared: Arc::new(Shared {
                ptys: Mutex::new(HashMap::new()),
                exited: Mutex::new(VecDeque::new()),
                keep_exited: keep,
                #[cfg(windows)]
                ledger: std::sync::OnceLock::new(),
                #[cfg(windows)]
                live_jobs: Arc::default(),
            }),
        }
    }

    /// 살아 있는 세션 Job 안 프로세스를 `path`(`<PITWALL_HOME>/jobs.json`)에 적어 둔다 (DESIGN.md 5장).
    /// 살아 있는 세션 Job이 있는 동안만 [`crate::job_ledger::TICK`]마다 읽는 스레드를 하나 띄운다(없으면 잠들어
    /// 기다린다). 관리자가 없어지면 끝난다. 두 번째 부르기는 무시한다.
    #[cfg(windows)]
    pub fn set_job_ledger(&self, path: PathBuf) {
        if self
            .shared
            .ledger
            .set(crate::job_ledger::Ledger::new(path))
            .is_err()
        {
            return;
        }
        let weak = Arc::downgrade(&self.shared);
        let live = self.shared.live_jobs.clone();
        std::thread::spawn(move || {
            while live.wait_for_jobs() {
                std::thread::sleep(crate::job_ledger::TICK);
                if live.count() == 0 {
                    continue;
                }
                let Some(shared) = weak.upgrade() else { return };
                shared.record_jobs();
            }
        });
    }

    /// 테스트용: 세션 Job 안 프로세스를 지금 한 번 읽는다.
    #[cfg(all(windows, test))]
    pub(crate) fn record_jobs(&self) {
        self.shared.record_jobs();
    }

    /// 프로세스를 띄운다. `SESSION_TAG_ENV=<tag>`를 넣고 부모 Claude 세션 표시([`PARENT_SESSION_ENV`])는 뺀다.
    /// 그 밖의 환경은 서버 것을 물려준다.
    pub fn spawn(&self, tag: Uuid, spec: SpawnSpec, on_exit: ExitCallback) -> Result<(), PtyError> {
        self.spawn_with_context(tag, spec, Box::new(move |ok, _| on_exit(ok)), None)
    }

    /// [`spawn`](Self::spawn)과 같고, `on_context`가 있으면 제목의 컨텍스트 사용률을 알린다 (DESIGN.md 4.8).
    pub fn spawn_with_context(
        &self,
        tag: Uuid,
        spec: SpawnSpec,
        on_exit: Box<dyn FnOnce(bool, i64) + Send>,
        on_context: Option<ContextCallback>,
    ) -> Result<(), PtyError> {
        let spawn_err = |e: &dyn std::fmt::Display| PtyError::Spawn(e.to_string());
        let (cols, rows) = capped(spec.cols, spec.rows);
        let pair = native_pty_system()
            .openpty(PtySize {
                rows,
                cols,
                pixel_width: 0,
                pixel_height: 0,
            })
            .map_err(|e| spawn_err(&e))?;

        let cmd = command(tag, &spec);
        let mut child = pair.slave.spawn_command(cmd).map_err(|e| spawn_err(&e))?;
        #[cfg(windows)]
        crate::conpty::log_loaded_once();
        #[cfg(windows)]
        let tree = crate::job_tree::job_for(&*child);
        // slave를 닫아야 프로세스가 끝났을 때 reader가 EOF를 받는다.
        drop(pair.slave);

        let handles = pair
            .master
            .try_clone_reader()
            .and_then(|r| Ok((r, pair.master.take_writer()?)));
        let (reader, writer) = match handles {
            Ok(h) => h,
            Err(e) => {
                // 입출력을 못 잡았으면 띄운 프로세스를 남기지 않는다.
                let _ = child.kill();
                return Err(spawn_err(&e));
            }
        };
        // 입출력을 잡은 뒤에 센다(실패하면 Job을 그냥 버린다).
        #[cfg(windows)]
        if tree.is_some() {
            self.shared.live_jobs.add(1);
        }
        let (tx, _) = broadcast::channel(LIVE_CAPACITY);
        let screen = Screen::Live(Box::new(TermScreen::new(cols, rows)));
        let pty = Arc::new(Pty {
            output: Mutex::new(Output {
                screen,
                tx: Some(tx),
            }),
            master: Mutex::new(Some(pair.master)),
            input: Mutex::new(Some(start_writer(writer))),
            killer: Mutex::new(child.clone_killer()),
            #[cfg(windows)]
            tree: Mutex::new(tree),
            #[cfg(windows)]
            live_jobs: self.shared.live_jobs.clone(),
            pid: child.process_id(),
        });
        lock(&self.shared.ptys).insert(tag, pty.clone());

        let out = pty.clone();
        let shared = self.shared.clone();
        std::thread::spawn(move || pump_output(reader, &out, spec.agent, on_context));
        std::thread::spawn(move || {
            let (success, code) = match child.wait() {
                Ok(status) => (status.success(), i64::from(status.exit_code())),
                Err(_) => (false, -1),
            };
            pty.close();
            drop(pty);
            #[cfg(windows)]
            shared.forget_job(tag);
            shared.note_exited(tag);
            on_exit(success, code);
        });
        Ok(())
    }

    fn get(&self, tag: Uuid) -> Result<Arc<Pty>, PtyError> {
        lock(&self.shared.ptys)
            .get(&tag)
            .cloned()
            .ok_or(PtyError::NotFound)
    }

    /// 테스트용: 그 tag의 PTY를 보관 중인지.
    #[cfg(test)]
    pub(crate) fn contains(&self, tag: Uuid) -> bool {
        lock(&self.shared.ptys).contains_key(&tag)
    }

    /// 테스트용: 보관 중인 PTY 수 (살아 있는 것 + 끝난 것).
    #[cfg(test)]
    pub(crate) fn terminal_count(&self) -> usize {
        lock(&self.shared.ptys).len()
    }

    /// 살아 있는/끝난 PTY 수와 보관 화면 바이트 합계 (대시보드 pitwall 상태, M6.9).
    /// 끝난 것은 `Pty::exited`(master가 닫힘)로 센다(`remove`와 같은 기준).
    /// PTY 목록 잠금은 목록을 복사하는 동안만 쥔다(PTY마다 잠금을 잡는 동안 입력·attach를 막지 않는다).
    pub fn stats(&self) -> PtyStats {
        let ptys: Vec<Arc<Pty>> = lock(&self.shared.ptys).values().cloned().collect();
        let mut s = PtyStats::default();
        for pty in &ptys {
            if pty.exited() {
                s.exited += 1;
            } else {
                s.live += 1;
            }
            s.ring_bytes += lock(&pty.output).screen.kept_bytes();
        }
        s
    }

    /// 끝난 PTY를 지운다(세션을 보드에서 지울 때). 살아 있으면 지우지 않고 false.
    /// 그런 PTY는 끝날 때 끝난 목록에 들어가 상한에 따라 지워진다.
    pub fn remove(&self, tag: Uuid) -> bool {
        // 지운 PTY는 목록 잠금을 놓은 뒤 버린다.
        let removed = {
            let mut ptys = lock(&self.shared.ptys);
            let exited = ptys.get(&tag).is_some_and(|pty| pty.exited());
            if exited { ptys.remove(&tag) } else { None }
        };
        if removed.is_some() {
            lock(&self.shared.exited).retain(|t| *t != tag);
        }
        removed.is_some()
    }

    pub fn attach(&self, tag: Uuid) -> Result<Attachment, PtyError> {
        let pty = self.get(tag)?;
        let out = lock(&pty.output);
        let (backlog, sizes) = out.screen.snapshot();
        let live = match &out.tx {
            Some(tx) => tx.subscribe(),
            // 끝난 PTY: 이미 닫힌 구독을 준다.
            None => broadcast::channel(1).1,
        };
        Ok(Attachment {
            backlog,
            sizes,
            live,
        })
    }

    /// 입력을 PTY의 쓰기 스레드 큐에 넣는다. 기다리지 않는다 (순서는 지킨다).
    /// 프로세스가 입력을 읽지 않아 큐가 찼으면 [`PtyError::InputBusy`].
    pub fn write(&self, tag: Uuid, data: &[u8]) -> Result<(), PtyError> {
        let pty = self.get(tag)?;
        let input = lock(&pty.input).clone().ok_or(PtyError::Exited)?;
        input.send(data)
    }

    /// 터미널 크기를 바꾼다. 쓰기와 잠금을 나눠 막힌 입력을 기다리지 않는다.
    /// 서버가 그려 둔 화면도 같은 크기로 바꾼다. 크기는 [`MAX_COLS`]×[`MAX_ROWS`]까지만.
    pub fn resize(&self, tag: Uuid, cols: u16, rows: u16) -> Result<(), PtyError> {
        let (cols, rows) = capped(cols, rows);
        let pty = self.get(tag)?;
        {
            let master = lock(&pty.master);
            master
                .as_ref()
                .ok_or(PtyError::Exited)?
                .resize(PtySize {
                    rows,
                    cols,
                    pixel_width: 0,
                    pixel_height: 0,
                })
                .map_err(|e| PtyError::Io(e.to_string()))?;
        }
        // master 잠금을 놓은 뒤 출력 잠금을 잡는다 (두 잠금을 겹쳐 잡지 않는다).
        if let Screen::Live(screen) = &mut lock(&pty.output).screen {
            screen.resize(cols, rows);
        }
        Ok(())
    }

    /// 띄운 프로세스 id.
    pub fn pid(&self, tag: Uuid) -> Option<u32> {
        self.get(tag).ok()?.pid
    }

    /// `pid` 프로세스나 그 조상이 띄운 프로세스인 살아 있는 세션 tag (DESIGN.md 4.8, Codex hook 묶기).
    /// 끝난 PTY의 pid는 다른 프로세스가 다시 쓸 수 있어 보지 않는다.
    /// 띄운 것이 없으면 프로세스 목록을 읽지 않는다.
    pub fn tag_of_process(&self, pid: u32) -> Option<Uuid> {
        let owners: HashMap<u32, Uuid> = lock(&self.shared.ptys)
            .iter()
            .filter(|(_, p)| !p.exited())
            .filter_map(|(tag, p)| Some((p.pid?, *tag)))
            .collect();
        if owners.is_empty() {
            return None;
        }
        owner_in_ancestry(
            pid,
            &crate::process::parent_map(),
            &owners,
            &crate::process::birth_time,
        )
    }

    /// 살아 있는 프로세스가 하나라도 있는지.
    pub fn any_live(&self) -> bool {
        lock(&self.shared.ptys).values().any(|p| !p.exited())
    }

    /// `pid`가 든 살아 있는 세션의 tag (DESIGN.md 7장 12, 세션 안에서 온 요청).
    /// 세션 프로세스나 그 자손, Windows는 세션 Job 안(부모가 끝난 프로세스 포함)이면 그 세션.
    /// 살아 있는 세션이 없으면 프로세스 목록을 읽지 않는다.
    pub fn session_of_process(&self, pid: u32) -> Option<Uuid> {
        let live: Vec<(Uuid, Arc<Pty>)> = lock(&self.shared.ptys)
            .iter()
            .filter(|(_, p)| !p.exited())
            .map(|(t, p)| (*t, p.clone()))
            .collect();
        if live.is_empty() {
            return None;
        }
        #[cfg(windows)]
        for (tag, p) in &live {
            let in_job = lock(&p.tree).as_ref().is_some_and(|job| {
                job.query_process_id_list()
                    .is_ok_and(|ids| ids.contains(&(pid as usize)))
            });
            if in_job {
                return Some(*tag);
            }
        }
        let owners: HashMap<u32, Uuid> = live
            .iter()
            .filter_map(|(t, p)| Some((p.pid?, *t)))
            .collect();
        if let Some(tag) = owners.get(&pid) {
            return Some(*tag);
        }
        owner_in_ancestry(
            pid,
            &crate::process::parent_map(),
            &owners,
            &crate::process::birth_time,
        )
    }

    /// 프로세스를 죽인다. Windows는 그 아래 창 없는 프로세스(MCP 서버, 셸, dev 서버)도 끝내고,
    /// 화면에 창이 있는 프로세스(브라우저, 편집기)와 그 자식은 남긴다 (DESIGN.md 4.5).
    /// 이미 끝났으면 아무 일도 하지 않는다.
    pub fn kill(&self, tag: Uuid) -> Result<(), PtyError> {
        let pty = self.get(tag)?;
        if pty.exited() {
            return Ok(());
        }
        #[cfg(windows)]
        {
            kill_pty(&pty, &crate::job_tree::Desktop::now());
            self.shared.forget_job(tag);
        }
        #[cfg(not(windows))]
        kill_pty(&pty);
        Ok(())
    }

    /// 살아 있는 프로세스를 모두 [`Self::kill`]처럼 끝낸다. 서버를 정상 종료할 때 부른다
    /// (그냥 끝나면 창 없는 손자가 남는다). 창·부모 판정은 세션 수와 상관없이 한 번만 한다.
    pub fn kill_all(&self) {
        let ptys: Vec<Arc<Pty>> = lock(&self.shared.ptys)
            .values()
            .filter(|pty| !pty.exited())
            .cloned()
            .collect();
        #[cfg(windows)]
        let desk = crate::job_tree::Desktop::now();
        for pty in &ptys {
            #[cfg(windows)]
            kill_pty(pty, &desk);
            #[cfg(not(windows))]
            kill_pty(pty);
        }
        // 정상 종료: 남은 프로세스 목록 파일을 지운다(창 있는 것만 남았고 다음 시작 때 끝낼 것이 없다).
        #[cfg(windows)]
        if let Some(ledger) = self.shared.ledger.get() {
            ledger.clear();
        }
    }

    /// 테스트용: 화면 상태(창 판정)를 바꿔 끼운 [`Self::kill`].
    #[cfg(all(windows, test))]
    fn kill_with(&self, tag: Uuid, desk: &crate::job_tree::Desktop) {
        kill_pty(&self.get(tag).unwrap(), desk);
    }
}

/// 직접 자식을 끝내고, Windows는 Job 안의 창 없는 프로세스도 끝낸다. `windowed`: 보이는 창을 가진 pid인지.
/// unix는 SIGHUP을 보내고(portable-pty), [`KILL_GRACE`] 뒤에도 살아 있으면 SIGKILL로 끝낸다.
fn kill_pty(pty: &Arc<Pty>, #[cfg(windows)] desk: &crate::job_tree::Desktop) {
    // Job을 먼저 꺼낸다: 직접 자식이 먼저 끝나면 종료 처리(`close`)가 Job을 닫아 버린다.
    #[cfg(windows)]
    let tree = pty.take_tree();
    // 직접 자식은 실패 코드로 끝낸다. 이미 끝나는 중이면 실패할 수 있다. 결과는 종료 콜백이 알려 준다.
    let _ = lock(&pty.killer).kill();
    #[cfg(windows)]
    if let Some(job) = tree {
        crate::job_tree::end_windowless(&job, pty.pid, desk);
    }
    #[cfg(not(windows))]
    kill_after_grace(pty.clone());
}

/// unix: SIGHUP 뒤 이만큼 기다려도 끝나지 않으면 SIGKILL.
#[cfg(not(windows))]
const KILL_GRACE: std::time::Duration = std::time::Duration::from_secs(2);

/// SIGHUP은 무시하거나 처리기에서 멈출 수 있다(셸, Node 프로그램). Windows처럼 끝내기는 끝까지 끝낸다.
/// 기다리는 동안 자식은 아직 거둬지지 않았으므로(`exited`가 거짓) pid가 다른 프로세스로 재사용되지 않는다.
#[cfg(not(windows))]
fn kill_after_grace(pty: Arc<Pty>) {
    let Some(pid) = pty.pid else { return };
    std::thread::spawn(move || {
        let step = std::time::Duration::from_millis(50);
        let mut waited = std::time::Duration::ZERO;
        while waited < KILL_GRACE {
            if pty.exited() {
                return;
            }
            std::thread::sleep(step);
            waited += step;
        }
        if !pty.exited() {
            let _ = std::process::Command::new("kill")
                .args(["-KILL", &pid.to_string()])
                .stdin(std::process::Stdio::null())
                .stdout(std::process::Stdio::null())
                .stderr(std::process::Stdio::null())
                .status();
        }
    });
}

fn pump_output(
    mut reader: Box<dyn Read + Send>,
    pty: &Pty,
    agent: Agent,
    on_context: Option<ContextCallback>,
) {
    let mut last_context = None;
    let mut buf = vec![0u8; READ_CHUNK];
    // 앱이 붙기 전이나 출력을 모으는 동안에도 시작 질의에 바로 답한다 (DESIGN.md 4.5, 4.8).
    let mut startup = StartupQueries::new(cfg!(windows));
    let mut modes = CodexStartup::new(cfg!(windows) && agent == Agent::Codex);
    let reply = |data| {
        if let Some(input) = lock(&pty.input).as_ref() {
            let _ = input.send(data);
        }
    };
    loop {
        let n = match reader.read(&mut buf) {
            Ok(0) | Err(_) => {
                // 출력이 다 왔다(프로세스가 끝났다). 마지막 화면만 바이트로 남기고 해석기는 버린다.
                // 실시간 채널을 닫아 구독(전달 작업)이 끝나게 한다.
                let mut held = startup.flush();
                held.append(&mut modes.flush());
                let mut out = lock(&pty.output);
                if let Screen::Live(screen) = &mut out.screen
                    && !held.is_empty()
                {
                    screen.feed(&held);
                }
                out.screen.freeze();
                out.tx = None;
                return;
            }
            Ok(n) => n,
        };
        let fed = startup.feed(&buf[..n]);
        if fed.reply {
            reply(DSR_REPLY);
        }
        let fed = modes.feed(&fed.out);
        if fed.reply {
            reply(MODE_REPLY);
        }
        let chunk = &*fed.out;
        if chunk.is_empty() {
            continue;
        }
        let mut context = None;
        let mut out = lock(&pty.output);
        if let Screen::Live(screen) = &mut out.screen {
            screen.feed(chunk);
            if on_context.is_some() {
                context = screen.take_context();
            }
        }
        // attach도 같은 잠금 안에서 구독과 스냅샷을 묶으므로 첫 구독 전에는 전송용 복사가 필요 없다.
        if let Some(tx) = &out.tx
            && tx.receiver_count() != 0
        {
            let _ = tx.send(Arc::from(chunk));
        }
        drop(out);
        if let (Some(percent), Some(notify)) = (context, &on_context)
            && last_context != context
        {
            last_context = context;
            notify(percent);
        }
    }
}

/// 쓰기 스레드로 가는 입력 큐. 조각 수([`INPUT_QUEUE`])와 아직 쓰지 않은 바이트 합([`INPUT_QUEUE_BYTES`])으로 막는다.
#[derive(Clone)]
struct InputQueue {
    tx: SyncSender<(std::time::Instant, Vec<u8>)>,
    /// 큐에 넣었지만 아직 다 쓰지 않은 바이트 합. 쓰기 스레드가 쓴 뒤 줄인다.
    queued: Arc<AtomicUsize>,
}

impl InputQueue {
    /// 기다리지 않고 넣는다. 넘치면 [`PtyError::InputBusy`].
    fn send(&self, data: &[u8]) -> Result<(), PtyError> {
        let len = data.len();
        let reserved = self
            .queued
            .try_update(Ordering::SeqCst, Ordering::SeqCst, |q| {
                (q + len <= INPUT_QUEUE_BYTES).then_some(q + len)
            });
        if reserved.is_err() {
            return Err(PtyError::InputBusy);
        }
        self.tx
            .try_send((std::time::Instant::now(), data.to_vec()))
            .map_err(|e| {
                self.queued.fetch_sub(len, Ordering::SeqCst);
                match e {
                    TrySendError::Full(_) => PtyError::InputBusy,
                    TrySendError::Disconnected(_) => PtyError::Exited,
                }
            })
    }
}

static WRITES: AtomicU64 = AtomicU64::new(0);
static QUEUE_US: AtomicU64 = AtomicU64::new(0);
static WRITE_US: AtomicU64 = AtomicU64::new(0);
static WRITE_ERRORS: AtomicU64 = AtomicU64::new(0);

/// 모든 PTY의 쓰기 시도, 큐 대기 시간과 쓰기 시간(마이크로초), 실패 누계.
pub fn writer_metrics() -> (u64, u64, u64, u64) {
    (
        WRITES.load(Ordering::Relaxed),
        QUEUE_US.load(Ordering::Relaxed),
        WRITE_US.load(Ordering::Relaxed),
        WRITE_ERRORS.load(Ordering::Relaxed),
    )
}

/// PTY 입력을 쓰는 스레드를 띄우고 그 큐를 돌려준다. 큐가 닫히거나 쓰기가 실패하면 끝난다.
/// 쓰기를 이 스레드 하나로 모아서, 막힌 쓰기가 부르는 쪽(WebSocket 연결)이나 다른 잠금을 붙잡지 않는다.
fn start_writer(mut writer: Box<dyn Write + Send>) -> InputQueue {
    let (tx, rx) = sync_channel::<(std::time::Instant, Vec<u8>)>(INPUT_QUEUE);
    let queued = Arc::new(AtomicUsize::new(0));
    let written = queued.clone();
    std::thread::spawn(move || {
        for (at, data) in rx {
            let start = std::time::Instant::now();
            QUEUE_US.fetch_add(
                start.duration_since(at).as_micros() as u64,
                Ordering::Relaxed,
            );
            let result = writer.write_all(&data).and_then(|()| writer.flush());
            let ok = result.is_ok();
            WRITE_US.fetch_add(start.elapsed().as_micros() as u64, Ordering::Relaxed);
            WRITES.fetch_add(1, Ordering::Relaxed);
            if let Err(e) = result {
                WRITE_ERRORS.fetch_add(1, Ordering::Relaxed);
                // 이 PTY 입력은 여기서 닫힌다. 왜 실패했는지만 남긴다(내용은 남기지 않는다).
                tracing::info!(kind = ?e.kind(), "pty input write failed, input closed: {e}");
            }
            written.fetch_sub(data.len(), Ordering::SeqCst);
            if !ok {
                return;
            }
        }
    });
    InputQueue { tx, queued }
}

/// `PATH`([`crate::process::search_path`])에서 실행 파일을 찾는다. Windows는 `PATHEXT` 확장자를 붙여 본다.
pub fn find_program(name: &str) -> Option<PathBuf> {
    let path = crate::process::search_path()?;
    let exts = if cfg!(windows) {
        std::env::var("PATHEXT")
            .unwrap_or_else(|_| ".COM;.EXE;.BAT;.CMD".into())
            .split(';')
            .filter(|e| !e.is_empty())
            .map(str::to_owned)
            .collect()
    } else {
        vec![String::new()]
    };
    find_in(name, &path, &exts)
}

/// npm 한 줄 심(`claude.cmd`)이면 그 안의 exe, 아니면 `program` 그대로 (DESIGN.md 4.5).
/// `.cmd`는 cmd.exe가 인자를 다시 읽으므로 첫 지시에 특수 문자를 못 쓴다. exe를 바로 띄우면 그대로 넘어간다.
/// 아는 줄만 있는 심일 때만 바꾼다. 모르는 모양이면 지금처럼 `.cmd`로 띄운다.
pub fn unwrap_npm_shim(program: PathBuf) -> PathBuf {
    let is_cmd = program
        .extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| e.eq_ignore_ascii_case("cmd"));
    if !cfg!(windows) || !is_cmd {
        return program;
    }
    npm_shim_exe(&program).unwrap_or(program)
}

/// npm 전역 설치 `codex.cmd` 옆에서 실제로 도는 스크립트 (DESIGN.md 4.8).
pub const CODEX_NPM_SCRIPT: &str = "node_modules/@openai/codex/bin/codex.js";

/// node 스크립트를 띄우는 npm 심(`codex.cmd`)이면 `(node, [스크립트])`. 심 옆 `script_rel`이 파일이어야 한다.
/// node는 심 옆 `node.exe`, 없으면 `PATH`의 `node`. `.cmd`를 거치지 않으니 인자가 cmd에 다시 읽히지 않는다.
pub fn unwrap_node_shim(program: &Path, script_rel: &str) -> Option<(PathBuf, Vec<String>)> {
    let is_cmd = program
        .extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| e.eq_ignore_ascii_case("cmd"));
    if !cfg!(windows) || !is_cmd {
        return None;
    }
    let dir = program.parent()?;
    let script = dir.join(script_rel);
    if !script.is_file() {
        return None;
    }
    let local = dir.join("node.exe");
    let node = if local.is_file() {
        local
    } else {
        find_program("node")?
    };
    Some((node, vec![script.to_string_lossy().into_owned()]))
}

/// npm 심은 수백 바이트다. 이보다 크면 심이 아니다.
const SHIM_MAX_BYTES: u64 = 4096;

fn npm_shim_exe(shim: &Path) -> Option<PathBuf> {
    if std::fs::metadata(shim).ok()?.len() > SHIM_MAX_BYTES {
        return None;
    }
    let rel = npm_shim_target(&std::fs::read_to_string(shim).ok()?)?;
    let exe = shim.parent()?.join(rel);
    exe.is_file().then_some(exe)
}

/// 아는 줄과 실행 줄(`"%dp0%\<상대 경로>.exe" %*`) 하나로만 된 심이면 그 상대 경로.
fn npm_shim_target(text: &str) -> Option<PathBuf> {
    const KNOWN: [&str; 8] = [
        "@echo off",
        "goto start",
        ":find_dp0",
        "set dp0=%~dp0",
        "exit /b",
        ":start",
        "setlocal",
        "call :find_dp0",
    ];
    let mut target = None;
    for line in text.lines().map(str::trim).filter(|l| !l.is_empty()) {
        if KNOWN.iter().any(|k| line.eq_ignore_ascii_case(k)) {
            continue;
        }
        let rel = shim_exec_target(line)?;
        if target.replace(rel).is_some() {
            return None;
        }
    }
    target
}

/// 심 폴더 안쪽의 `.exe`만 받는다: `..`·드라이브·cmd 특수 문자가 든 경로는 버린다.
fn shim_exec_target(line: &str) -> Option<PathBuf> {
    let rest = line.strip_prefix("\"%dp0%\\")?;
    let (rel, tail) = rest.split_once('"')?;
    if tail.trim() != "%*" {
        return None;
    }
    let bad = |c: char| c.is_control() || "\"%!^&|<>():*?/".contains(c);
    if !rel.to_ascii_lowercase().ends_with(".exe") || rel.chars().any(bad) {
        return None;
    }
    let mut path = PathBuf::new();
    for part in rel.split('\\') {
        if part.is_empty() || part == "." || part == ".." {
            return None;
        }
        path.push(part);
    }
    Some(path)
}

fn find_in(name: &str, path: &OsStr, exts: &[String]) -> Option<PathBuf> {
    if Path::new(name).components().count() > 1 {
        return Path::new(name).is_file().then(|| PathBuf::from(name));
    }
    std::env::split_paths(path)
        .flat_map(|dir| exts.iter().map(move |ext| dir.join(format!("{name}{ext}"))))
        .find(|p| p.is_file())
}

/// 조상을 따라 올라가는 최대 단계 (hook ← PowerShell ← codex ← node 정도면 충분하다).
const MAX_ANCESTRY: usize = 16;

/// `pid`부터 부모를 따라 [`MAX_ANCESTRY`]단계 안에서 `owners`에 있는 첫 프로세스의 값.
/// 부모가 자식보다 늦게 태어났으면(끝난 부모의 pid를 다른 프로세스가 다시 씀) 멈추고, 만든 시각을 모르면 멈춘다.
fn owner_in_ancestry(
    pid: u32,
    parent: &HashMap<u32, u32>,
    owners: &HashMap<u32, Uuid>,
    born: &dyn Fn(u32) -> Option<u64>,
) -> Option<Uuid> {
    let mut cur = pid;
    for _ in 0..MAX_ANCESTRY {
        if let Some(tag) = owners.get(&cur) {
            return Some(*tag);
        }
        let up = *parent.get(&cur)?;
        if born(up)? > born(cur)? {
            return None;
        }
        cur = up;
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc;
    use std::time::{Duration, Instant};

    const WAIT: Duration = Duration::from_secs(15);

    /// pitwall이 Claude Code 세션 안(Bash 도구 등)에서 켜졌어도 띄우는 claude는 독립 세션이다 (DESIGN.md 4.5).
    /// 부모 세션 표시는 빼고, 사용자가 정하는 변수는 그대로 둔다.
    #[test]
    fn parent_claude_session_markers_are_removed() {
        let mut cmd = CommandBuilder::new("claude");
        for name in PARENT_SESSION_ENV {
            cmd.env(name, "1");
        }
        cmd.env("CLAUDE_CODE_GIT_BASH_PATH", r"C:\Git\bin\bash.exe");
        cmd.env("CLAUDE_CODE_PLUGIN_DIRS", r"C:\plugins");
        scrub_parent_session(&mut cmd);
        for name in PARENT_SESSION_ENV {
            assert_eq!(cmd.get_env(name), None, "{name}");
        }
        assert!(cmd.get_env("CLAUDE_CODE_GIT_BASH_PATH").is_some());
        assert!(cmd.get_env("CLAUDE_CODE_PLUGIN_DIRS").is_some());
        assert!(PARENT_SESSION_ENV.contains(&"CLAUDE_CODE_CHILD_SESSION"));
        assert!(PARENT_SESSION_ENV.contains(&"CLAUDECODE"));
    }

    /// 한국어 Windows에서 Python은 파이프 출력을 cp949로 써서 Claude Code(UTF-8로 읽음)에서 한글이 깨진다.
    /// 사용자가 둘 중 하나라도 정했으면 건드리지 않는다 (DESIGN.md 4.5).
    #[test]
    fn python_utf8_only_when_user_did_not_choose() {
        let fresh = || {
            let mut cmd = CommandBuilder::new("claude");
            cmd.env_remove("PYTHONUTF8");
            cmd.env_remove("PYTHONIOENCODING");
            cmd
        };
        let mut cmd = fresh();
        default_python_utf8(&mut cmd);
        assert_eq!(cmd.get_env("PYTHONUTF8"), Some(std::ffi::OsStr::new("1")));

        let mut cmd = fresh();
        cmd.env("PYTHONUTF8", "0");
        default_python_utf8(&mut cmd);
        assert_eq!(cmd.get_env("PYTHONUTF8"), Some(std::ffi::OsStr::new("0")));

        let mut cmd = fresh();
        cmd.env("PYTHONIOENCODING", "cp949");
        default_python_utf8(&mut cmd);
        assert_eq!(cmd.get_env("PYTHONUTF8"), None);
    }

    fn shell(script: &str) -> (PathBuf, Vec<String>) {
        if cfg!(windows) {
            ("cmd".into(), vec!["/c".into(), script.into()])
        } else {
            ("sh".into(), vec!["-c".into(), script.into()])
        }
    }

    fn interactive_shell() -> PathBuf {
        if cfg!(windows) { "cmd" } else { "sh" }.into()
    }

    fn spec(program: PathBuf, args: Vec<String>, cwd: &Path) -> SpawnSpec {
        SpawnSpec {
            agent: Agent::Claude,
            program,
            args,
            cwd: cwd.to_owned(),
            cols: 100,
            rows: 30,
            env: Vec::new(),
        }
    }

    fn spawn(m: &PtyManager, s: SpawnSpec) -> (Uuid, mpsc::Receiver<bool>) {
        let tag = Uuid::new_v4();
        let (tx, rx) = mpsc::channel();
        m.spawn(
            tag,
            s,
            Box::new(move |ok| {
                let _ = tx.send(ok);
            }),
        )
        .unwrap();
        (tag, rx)
    }

    /// backlog + 실시간 출력을 모아 `needle`이 나올 때까지 기다린다.
    fn wait_for_output(att: &mut Attachment, needle: &str) -> String {
        let start = Instant::now();
        let mut seen = att.backlog.clone();
        loop {
            let text = String::from_utf8_lossy(&seen).into_owned();
            if text.contains(needle) {
                return text;
            }
            assert!(
                start.elapsed() < WAIT,
                "timeout waiting for {needle:?}: {text:?}"
            );
            match att.live.try_recv() {
                Ok(chunk) => seen.extend_from_slice(&chunk),
                Err(_) => std::thread::sleep(Duration::from_millis(20)),
            }
        }
    }

    /// 같은 값이 다시 와도 한 번만 알린다.
    #[test]
    fn context_titles_reach_the_callback_once_per_value() {
        struct Chunks(VecDeque<&'static [u8]>);
        impl Read for Chunks {
            fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
                let Some(c) = self.0.pop_front() else {
                    return Ok(0);
                };
                buf[..c.len()].copy_from_slice(c);
                Ok(c.len())
            }
        }
        let chunks = Chunks(VecDeque::from([
            &b"\x1b]0;Context 0% used\x07"[..],
            b"text",
            b"\x1b]0;Context 0% used\x07",
            b"\x1b]0;Context 8% u",
            b"sed\x07",
        ]));
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        let (program, args) = shell("echo hi");
        let (tag, exited) = spawn(&m, spec(program, args, dir.path()));
        let pty = m.get(tag).unwrap();
        assert!(exited.recv_timeout(WAIT).unwrap());
        // 실제 프로세스의 출력이 끝난 뒤, 살아 있는 화면으로 바꿔 정해진 조각만 넣는다.
        let start = Instant::now();
        while lock(&pty.output).tx.is_some() {
            assert!(start.elapsed() < WAIT);
            std::thread::sleep(Duration::from_millis(5));
        }
        lock(&pty.output).screen = Screen::Live(Box::new(TermScreen::new(80, 24)));
        let (tx, rx) = mpsc::channel();
        pump_output(
            Box::new(chunks),
            &pty,
            Agent::Codex,
            Some(Box::new(move |p| tx.send(p).unwrap())),
        );
        assert_eq!(rx.try_iter().collect::<Vec<_>>(), vec![0, 8]);
    }

    /// Claude Code는 기본 렌더러로 띄운다 (2026-12-02 결정 기록). pitwall은 fullscreen 변수를 넣지 않는다.
    #[test]
    fn fullscreen_env_is_not_injected() {
        // 테스트를 돌리는 환경에 이미 값이 있으면 그대로 물려받으므로 확인할 게 없다.
        if std::env::var_os("CLAUDE_CODE_NO_FLICKER").is_some() {
            return;
        }
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        // cmd는 없는 변수를 `%NAME%` 그대로 출력한다.
        let (script, unset) = if cfg!(windows) {
            (
                "echo fullscreen=%CLAUDE_CODE_NO_FLICKER%.",
                "fullscreen=%CLAUDE_CODE_NO_FLICKER%.",
            )
        } else {
            (
                "printf 'fullscreen=%s.\\n' \"$CLAUDE_CODE_NO_FLICKER\"",
                "fullscreen=.",
            )
        };
        let (program, args) = shell(script);
        let (tag, exited) = spawn(&m, spec(program, args, dir.path()));
        let mut att = m.attach(tag).unwrap();
        let text = wait_for_output(&mut att, unset);
        assert!(text.contains(unset), "{text:?}");
        assert!(exited.recv_timeout(WAIT).unwrap());
    }

    /// 띄운 프로세스에는 부모 세션 표시가 없다. Claude Code 안에서 테스트를 돌리면 부모 환경에 실제로 있다.
    #[test]
    fn spawned_process_has_no_parent_session_marker() {
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        // cmd는 없는 변수를 `%NAME%` 그대로 출력한다.
        let (script, unset) = if cfg!(windows) {
            (
                "echo child=%CLAUDE_CODE_CHILD_SESSION%.",
                "child=%CLAUDE_CODE_CHILD_SESSION%.",
            )
        } else {
            (
                "printf 'child=%s.\\n' \"$CLAUDE_CODE_CHILD_SESSION\"",
                "child=.",
            )
        };
        let (program, args) = shell(script);
        let (tag, exited) = spawn(&m, spec(program, args, dir.path()));
        let mut att = m.attach(tag).unwrap();
        let text = wait_for_output(&mut att, unset);
        assert!(text.contains(unset), "{text:?}");
        assert!(exited.recv_timeout(WAIT).unwrap());
    }

    #[test]
    fn command_sets_tag_and_extra_env_and_drops_inherited_session_hooks_flag() {
        let tag = Uuid::new_v4();
        let mut s = spec(PathBuf::from("prog"), Vec::new(), Path::new("."));
        let cmd = command(tag, &s);
        assert_eq!(
            cmd.get_env(SESSION_TAG_ENV),
            Some(OsStr::new(&tag.to_string()))
        );
        // 물려받은 값이 있어도 넘기지 않는다(세션 hook 없이 띄운 claude의 전역 hook이 꺼지면 안 된다).
        assert_eq!(cmd.get_env("COLORTERM"), Some(OsStr::new("truecolor")));
        assert_eq!(cmd.get_env(SESSION_HOOKS_ENV), None);

        s.env = vec![(SESSION_HOOKS_ENV.to_owned(), "1".to_owned())];
        let cmd = command(tag, &s);
        assert_eq!(cmd.get_env(SESSION_HOOKS_ENV), Some(OsStr::new("1")));
    }

    #[test]
    fn output_tag_env_and_cwd_reach_the_terminal() {
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        let script = if cfg!(windows) {
            "echo tag=%PITWALL_SESSION_TAG% & cd"
        } else {
            "printf 'tag=%s\\n' \"$PITWALL_SESSION_TAG\"; pwd"
        };
        let (program, args) = shell(script);
        let (tag, exited) = spawn(&m, spec(program, args, dir.path()));
        let mut att = m.attach(tag).unwrap();
        let dir_name = dir
            .path()
            .file_name()
            .unwrap()
            .to_string_lossy()
            .into_owned();
        let text = wait_for_output(&mut att, &dir_name);
        assert!(text.contains(&format!("tag={tag}")), "{text:?}");
        assert!(exited.recv_timeout(WAIT).unwrap(), "exit 0이면 success");
    }

    #[test]
    fn nonzero_exit_is_reported_as_failure() {
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        let (program, args) = shell("exit 3");
        let (tag, exited) = spawn(&m, spec(program, args, dir.path()));
        assert!(!exited.recv_timeout(WAIT).unwrap());
        // 끝난 뒤에도 attach는 되고, 입력과 resize는 Exited.
        assert!(m.attach(tag).is_ok());
        assert!(matches!(m.write(tag, b"x"), Err(PtyError::Exited)));
        assert!(matches!(m.resize(tag, 80, 24), Err(PtyError::Exited)));
        assert!(m.kill(tag).is_ok());
    }

    #[test]
    fn input_resize_and_kill() {
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        let (tag, exited) = spawn(&m, spec(interactive_shell(), vec![], dir.path()));
        let mut att = m.attach(tag).unwrap();
        m.resize(tag, 120, 40).unwrap();
        // 입력 메아리에는 결과(7234)가 없고, 실행 결과에만 있다.
        let line = if cfg!(windows) {
            "set /a 6000+1234\r\n"
        } else {
            "echo $((6000+1234))\n"
        };
        m.write(tag, line.as_bytes()).unwrap();
        wait_for_output(&mut att, "7234");

        // 새로 attach하면 backlog에 지금까지 화면이 있다.
        let again = m.attach(tag).unwrap();
        assert!(String::from_utf8_lossy(&again.backlog).contains("7234"));

        m.kill(tag).unwrap();
        assert!(!exited.recv_timeout(WAIT).unwrap(), "죽인 프로세스는 실패");
    }

    /// attach는 지금 크기 하나를 맨 앞(0)에 준다. 띄울 때 크기, resize하면 그 크기.
    #[test]
    fn attach_reports_spawn_and_resize_sizes() {
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        let (tag, exited) = spawn(&m, spec(interactive_shell(), vec![], dir.path()));
        let first = m.attach(tag).unwrap();
        assert_eq!(
            first.sizes.first(),
            Some(&SizeMark {
                offset: 0,
                cols: 100,
                rows: 30
            })
        );
        m.resize(tag, 120, 40).unwrap();
        let again = m.attach(tag).unwrap();
        assert_eq!(
            again.sizes,
            [SizeMark {
                offset: 0,
                cols: 120,
                rows: 40
            }]
        );
        m.kill(tag).unwrap();
        let _ = exited.recv_timeout(WAIT);
    }

    /// 쓰기가 끝나지 않는 writer. `release`가 닫힐 때까지 막힌다.
    struct StuckWriter {
        entered: mpsc::Sender<()>,
        release: mpsc::Receiver<()>,
    }

    impl Write for StuckWriter {
        fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
            let _ = self.entered.send(());
            let _ = self.release.recv();
            Ok(buf.len())
        }
        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }

    /// 막힌 쓰기(프로세스가 입력을 안 읽음)가 write 호출·resize·kill·종료 처리를 붙잡지 않는다.
    #[test]
    fn stuck_write_does_not_block_resize_kill_or_exit() {
        let dir = tempfile::tempdir().unwrap();
        let m = Arc::new(PtyManager::default());
        // 대화형 셸은 입력이 EOF면 끝나므로 Unix는 입력을 읽지 않는 `sleep`을 띄운다.
        let (program, args) = if cfg!(windows) {
            (interactive_shell(), vec![])
        } else {
            ("sleep".into(), vec!["30".into()])
        };
        let (tag, exited) = spawn(&m, spec(program, args, dir.path()));
        let (entered_tx, entered) = mpsc::channel();
        let (release, release_rx) = mpsc::channel::<()>();
        let pty = m.get(tag).unwrap();
        // 원래 입력 큐는 끝까지 쥐고 있는다. 버리면 쓰기 스레드가 원래 writer를 닫아 입력이 끊기고
        // (Unix는 VEOF, Windows는 ConPTY 입력 파이프가 닫혀 의사 콘솔째 끝남) 프로세스가 resize·kill
        // 전에 끝나 CI에서 가끔 `Exited`가 났다.
        let original = lock(&pty.input).replace(start_writer(Box::new(StuckWriter {
            entered: entered_tx,
            release: release_rx,
        })));
        drop(pty);

        // 막히면 테스트가 끝나지 않는 대신 시간 초과로 실패하도록 따로 돌린다.
        let (done_tx, done) = mpsc::channel();
        let worker = m.clone();
        std::thread::spawn(move || {
            let m = worker;
            m.write(tag, b"first").unwrap();
            entered
                .recv_timeout(WAIT)
                .expect("쓰기 스레드가 쓰기를 시작해야 한다");
            // 쓰기가 막힌 동안에도 다음 입력은 큐에 들어가고, 넘치면 바로 InputBusy다.
            let busy = (0..INPUT_QUEUE + 2)
                .any(|_| matches!(m.write(tag, b"x"), Err(PtyError::InputBusy)));
            m.resize(tag, 90, 20).unwrap();
            m.kill(tag).unwrap();
            let _ = done_tx.send(busy);
        });
        let busy = done
            .recv_timeout(WAIT)
            .expect("write·resize·kill이 막힌 쓰기를 기다렸다");
        assert!(busy, "큐가 넘치면 InputBusy");
        // 종료 처리도 막힌 쓰기를 기다리지 않는다. 성공·실패는 보지 않는다 (kill로 끝났다).
        exited
            .recv_timeout(WAIT)
            .expect("종료 처리가 막힌 쓰기를 기다렸다");
        assert!(matches!(m.write(tag, b"x"), Err(PtyError::Exited)));
        drop(release);
        drop(original);
    }

    /// attach(그리고 다시 맞추기, 같은 함수)의 화면에는 많은 출력 뒤에도 앞서 밀려난 줄이 남아 있다.
    /// 긴 대화를 다시 열어도 앞 내용을 올려 볼 수 있어야 한다. 상한(1 MiB, DESIGN.md 4.5)을 넘으면
    /// 가장 오래된 줄만 빠지고 최근 1 MiB는 빈틈없이 남는다.
    #[test]
    fn attach_snapshot_keeps_earlier_scrollback_after_lots_of_output() {
        use crate::term_screen::HISTORY_BYTES;
        const LINES: usize = 80_000;
        let m = PtyManager::default();
        let (tag, pty) = fake_pty(
            &m,
            Box::new(SlowCloseMaster {
                entered: mpsc::channel().0,
                release: Mutex::new(mpsc::channel().1),
            }),
        );
        let line = |i: usize| format!("history line {i:06}\r\n");
        assert!(
            LINES * line(0).len() > HISTORY_BYTES * 3 / 2,
            "상한을 넘긴다"
        );
        if let Screen::Live(screen) = &mut lock(&pty.output).screen {
            for i in 0..LINES {
                screen.feed(line(i).as_bytes());
            }
            assert!(screen.history_bytes() <= HISTORY_BYTES);
            assert!(screen.history_bytes() > HISTORY_BYTES - line(0).len());
        }
        let text = String::from_utf8_lossy(&m.attach(tag).unwrap().backlog).into_owned();
        let first = text.find("history line ").expect("남은 줄");
        let earliest: usize = text[first + "history line ".len()..][..6].parse().unwrap();
        assert!(earliest > 0, "가장 오래된 줄은 빠진다");
        // 남은 가장 오래된 줄부터 마지막 줄까지 빠짐없이 있다(최근 1 MiB 남짓).
        assert_eq!(text.matches("history line ").count(), LINES - earliest);
        assert!(text.contains(&line(earliest)));
        assert!(text.contains(&format!("history line {:06}", LINES - 1)));
        assert!((LINES - earliest) * line(0).len() >= HISTORY_BYTES);
    }

    /// 입력 큐는 조각 수만이 아니라 바이트 합으로도 막는다 (조각 256개 × 8 MiB = 2 GiB가 쌓일 수 있었다).
    /// 쓴 만큼은 다시 들어간다.
    #[test]
    fn input_queue_is_bounded_by_bytes() {
        let m = PtyManager::default();
        let (tag, pty) = fake_pty(
            &m,
            Box::new(SlowCloseMaster {
                entered: mpsc::channel().0,
                release: Mutex::new(mpsc::channel().1),
            }),
        );
        let (entered_tx, entered) = mpsc::channel();
        let (release, release_rx) = mpsc::channel::<()>();
        *lock(&pty.input) = Some(start_writer(Box::new(StuckWriter {
            entered: entered_tx,
            release: release_rx,
        })));
        let initial = writer_metrics().0;
        m.write(tag, b"first").unwrap();
        entered.recv_timeout(WAIT).unwrap();
        let half = vec![b'x'; INPUT_QUEUE_BYTES / 2];
        m.write(tag, &half).unwrap();
        assert!(matches!(m.write(tag, &half), Err(PtyError::InputBusy)));
        m.write(tag, b"small").unwrap();

        drop(release);
        let start = Instant::now();
        while m.write(tag, &half).is_err() {
            assert!(start.elapsed() < WAIT, "쓴 만큼 자리가 나야 한다");
            std::thread::sleep(Duration::from_millis(20));
        }
        assert!(writer_metrics().0 > initial);
    }

    /// 늘 실패하는 writer (깨진 입력 파이프).
    struct BrokenWriter;

    impl Write for BrokenWriter {
        fn write(&mut self, _: &[u8]) -> std::io::Result<usize> {
            Err(std::io::ErrorKind::BrokenPipe.into())
        }
        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }

    /// 쓰기가 한 번 실패하면 그 PTY 입력은 닫힌다: 프로세스가 살아 있어도 다음 입력은 `Exited`다 (DESIGN.md 4.5).
    /// 그래야 서버가 버린 입력을 앱에 알릴 수 있다.
    #[test]
    fn failed_write_closes_input() {
        let m = PtyManager::default();
        let (tag, pty) = fake_pty(
            &m,
            Box::new(SlowCloseMaster {
                entered: mpsc::channel().0,
                release: Mutex::new(mpsc::channel().1),
            }),
        );
        *lock(&pty.input) = Some(start_writer(Box::new(BrokenWriter)));
        m.write(tag, b"first").unwrap();
        let start = Instant::now();
        while !matches!(m.write(tag, b"x"), Err(PtyError::Exited)) {
            assert!(start.elapsed() < WAIT, "실패한 뒤 입력은 닫혀야 한다");
            std::thread::sleep(Duration::from_millis(20));
        }
    }

    /// `parent`의 자식 중 `name` 프로세스 id (PowerShell CIM 조회).
    #[cfg(windows)]
    fn child_pid(parent: u32, name: &str) -> Option<u32> {
        let script = format!(
            "(Get-CimInstance Win32_Process -Filter \"ParentProcessId={parent} and Name='{name}'\").ProcessId"
        );
        let out = crate::process::command("powershell")
            .args(["-NoProfile", "-Command", &script])
            .output()
            .ok()?;
        String::from_utf8_lossy(&out.stdout)
            .trim()
            .lines()
            .next()?
            .trim()
            .parse()
            .ok()
    }

    #[cfg(windows)]
    fn alive(pid: u32) -> bool {
        let out = crate::process::command("tasklist")
            .args(["/FI", &format!("PID eq {pid}"), "/NH", "/FO", "CSV"])
            .output()
            .unwrap();
        // CSV 둘째 칸이 정확히 그 pid인 줄이 있어야 살아 있다 (숫자 일부 일치 방지).
        let field = format!("\"{pid}\"");
        String::from_utf8_lossy(&out.stdout)
            .lines()
            .any(|l| l.split(',').nth(1) == Some(field.as_str()))
    }

    /// Codex hook 묶기(DESIGN.md 4.8): 조상을 따라 올라가 띄운 프로세스를 찾는다. 고리·깊이 제한에서 멈춘다.
    #[test]
    fn owner_in_ancestry_walks_parents() {
        let t = Uuid::new_v4();
        let owners: HashMap<u32, Uuid> = [(10, t)].into();
        let parent: HashMap<u32, u32> =
            [(40, 30), (30, 20), (20, 10), (10, 1), (7, 8), (8, 7)].into();
        let any = |_: u32| Some(0);
        assert_eq!(owner_in_ancestry(40, &parent, &owners, &any), Some(t));
        assert_eq!(
            owner_in_ancestry(10, &parent, &owners, &any),
            Some(t),
            "자기 자신"
        );
        assert_eq!(owner_in_ancestry(7, &parent, &owners, &any), None, "고리");
        assert_eq!(
            owner_in_ancestry(99, &parent, &owners, &any),
            None,
            "모르는 pid"
        );
        let deep: HashMap<u32, u32> = (100..200).map(|p| (p + 1, p)).collect();
        let far: HashMap<u32, Uuid> = [(100, t)].into();
        assert_eq!(
            owner_in_ancestry(200, &deep, &far, &any),
            None,
            "16단계 넘음"
        );
    }

    /// Windows는 끝난 부모의 pid를 그대로 남긴다. 그 pid를 다른 프로세스가 다시 쓰면 부모가 자식보다
    /// 늦게 태어난 것으로 보이므로 거기서 멈춘다. 만든 시각을 모르면 멈춘다(폴더 짐작으로 넘어간다).
    #[test]
    fn owner_in_ancestry_stops_at_reused_parent_pid() {
        let t = Uuid::new_v4();
        let owners: HashMap<u32, Uuid> = [(10, t)].into();
        let parent: HashMap<u32, u32> = [(40, 30), (30, 10)].into();
        let ok = |pid: u32| Some(pid as u64); // 10 → 30 → 40 순으로 태어남
        assert_eq!(owner_in_ancestry(40, &parent, &owners, &ok), Some(t));
        let reused = |pid: u32| Some(if pid == 10 { 99 } else { pid as u64 });
        assert_eq!(owner_in_ancestry(40, &parent, &owners, &reused), None);
        let unknown = |pid: u32| (pid != 30).then_some(pid as u64);
        assert_eq!(owner_in_ancestry(40, &parent, &owners, &unknown), None);
    }

    /// 세션 셸이 띄운 프로그램이 연 연결은 그 세션 것이고, 테스트 프로세스가 연 연결은 아니다.
    #[cfg(target_os = "macos")]
    #[test]
    fn connection_from_a_session_is_traced_to_it() {
        use crate::process::loopback_peer_pid;
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        assert!(!m.any_live());
        let (tag, exited) = spawn(&m, spec(interactive_shell(), vec![], dir.path()));
        assert!(m.any_live());
        let server = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = server.local_addr().unwrap().port();

        let _outside = std::net::TcpStream::connect(("127.0.0.1", port)).unwrap();
        let (_a, peer) = server.accept().unwrap();
        let pid = loopback_peer_pid(peer.port(), port).expect("바깥 연결의 주인");
        assert_eq!(pid, std::process::id());
        assert_eq!(m.session_of_process(pid), None);

        m.write(tag, format!("/usr/bin/nc 127.0.0.1 {port}\n").as_bytes())
            .unwrap();
        server.set_nonblocking(true).unwrap();
        let start = Instant::now();
        let (_b, peer) = loop {
            if let Ok(got) = server.accept() {
                break got;
            }
            assert!(start.elapsed() < WAIT, "nc가 접속하지 않았다");
            std::thread::sleep(Duration::from_millis(50));
        };
        let pid = loopback_peer_pid(peer.port(), port).expect("세션 연결의 주인");
        assert_eq!(m.session_of_process(pid), Some(tag));

        m.kill(tag).unwrap();
        exited.recv_timeout(WAIT).unwrap();
        assert!(!m.any_live());
    }

    /// 세션 셸 아래 손자(ping)는 세션 프로세스, 테스트 프로세스는 아니다. 세션이 끝나면 아무도 아니다.
    #[cfg(windows)]
    #[test]
    fn session_of_process_sees_grandchild_not_outsider() {
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        assert_eq!(m.session_of_process(std::process::id()), None, "세션 없음");
        let (tag, exited) = spawn(&m, spec(interactive_shell(), vec![], dir.path()));
        let shell = m.pid(tag).expect("pid");
        m.write(tag, b"ping -n 120 127.0.0.1 > nul\r\n").unwrap();
        let start = Instant::now();
        let grandchild = loop {
            if let Some(pid) = child_pid(shell, "PING.EXE") {
                break pid;
            }
            assert!(start.elapsed() < WAIT, "ping이 뜨지 않았다");
            std::thread::sleep(Duration::from_millis(200));
        };
        assert_eq!(m.session_of_process(shell), Some(tag));
        assert_eq!(m.session_of_process(grandchild), Some(tag));
        assert_eq!(
            m.session_of_process(std::process::id()),
            None,
            "테스트 프로세스는 세션 밖"
        );
        m.kill(tag).unwrap();
        exited.recv_timeout(WAIT).unwrap();
        assert_eq!(m.session_of_process(shell), None, "끝난 세션");
    }

    /// 띄운 셸 아래 손자 프로세스(ping)의 pid로 그 세션 tag를 찾는다.
    #[cfg(windows)]
    #[test]
    fn tag_of_process_finds_session_of_grandchild() {
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        let (tag, exited) = spawn(&m, spec(interactive_shell(), vec![], dir.path()));
        let shell = m.pid(tag).expect("pid");
        m.write(tag, b"ping -n 120 127.0.0.1 > nul\r\n").unwrap();
        let start = Instant::now();
        let grandchild = loop {
            if let Some(pid) = child_pid(shell, "PING.EXE") {
                break pid;
            }
            assert!(start.elapsed() < WAIT, "ping이 뜨지 않았다");
            std::thread::sleep(Duration::from_millis(200));
        };
        assert_eq!(m.tag_of_process(grandchild), Some(tag));
        assert_eq!(
            m.tag_of_process(std::process::id()),
            None,
            "테스트 프로세스는 세션 밖"
        );
        m.kill(tag).unwrap();
        exited.recv_timeout(WAIT).unwrap();
    }

    /// #72: 중지는 자식(`cmd.exe`, npm의 `claude.cmd`)만이 아니라 그 아래 프로세스까지 죽인다.
    #[cfg(windows)]
    #[test]
    fn kill_takes_down_the_whole_tree() {
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        let (tag, exited) = spawn(&m, spec(interactive_shell(), vec![], dir.path()));
        let shell = m.pid(tag).expect("pid");
        m.write(tag, b"ping -n 120 127.0.0.1 > nul\r\n").unwrap();
        let start = Instant::now();
        let grandchild = loop {
            if let Some(pid) = child_pid(shell, "PING.EXE") {
                break pid;
            }
            assert!(start.elapsed() < WAIT, "ping이 뜨지 않았다");
            std::thread::sleep(Duration::from_millis(200));
        };

        m.kill(tag).unwrap();
        exited.recv_timeout(WAIT).unwrap();
        let start = Instant::now();
        while alive(grandchild) {
            assert!(
                start.elapsed() < WAIT,
                "손자 프로세스 {grandchild}가 살아 있다"
            );
            std::thread::sleep(Duration::from_millis(200));
        }
    }

    /// 살아 있는 세션 Job 안 프로세스를 `jobs.json`에 적고, 중지하면 빼서 빈 파일을 지운다 (DESIGN.md 5장).
    #[cfg(windows)]
    #[test]
    fn job_ledger_lists_session_processes_until_stopped() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(crate::job_ledger::FILE);
        let m = PtyManager::default();
        m.set_job_ledger(path.clone());
        let (tag, exited) = spawn(&m, spec(interactive_shell(), vec![], dir.path()));
        let shell = m.pid(tag).expect("pid");

        m.record_jobs();
        assert!(!path.exists(), "한 번 본 것은 적지 않는다");
        m.record_jobs();
        let listed: Vec<(u32, u64)> =
            serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
        assert!(listed.iter().any(|&(pid, _)| pid == shell), "{listed:?}");

        m.kill(tag).unwrap();
        assert!(!path.exists(), "중지하면 지운다");
        exited.recv_timeout(WAIT).unwrap();
    }

    /// 기록 스레드가 기다릴지 정하는 살아 있는 세션 Job 수: 띄우면 늘고, 중지·스스로 끝나면 준다.
    #[cfg(windows)]
    #[test]
    fn live_job_count_follows_sessions() {
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        let (a, a_exit) = spawn(&m, spec(interactive_shell(), vec![], dir.path()));
        let (b, b_exit) = spawn(&m, spec(interactive_shell(), vec![], dir.path()));
        assert_eq!(m.shared.live_jobs.count(), 2);
        m.kill(a).unwrap();
        a_exit.recv_timeout(WAIT).unwrap();
        assert_eq!(m.shared.live_jobs.count(), 1);
        m.write(b, b"exit\r\n").unwrap();
        b_exit.recv_timeout(WAIT).unwrap();
        assert_eq!(m.shared.live_jobs.count(), 0);
    }

    /// 스스로 끝난 세션과 정상 종료(`kill_all`)도 목록에서 빠진다.
    #[cfg(windows)]
    #[test]
    fn job_ledger_drops_sessions_that_exit_or_shut_down() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(crate::job_ledger::FILE);
        let m = PtyManager::default();
        m.set_job_ledger(path.clone());
        let (quits, quit) = spawn(&m, spec(interactive_shell(), vec![], dir.path()));
        let (_stays, stayed) = spawn(&m, spec(interactive_shell(), vec![], dir.path()));
        let quitter = m.pid(quits).expect("pid");
        m.record_jobs();
        m.record_jobs();

        m.write(quits, b"exit\r\n").unwrap();
        quit.recv_timeout(WAIT).unwrap();
        let listed: Vec<(u32, u64)> =
            serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
        assert!(listed.iter().all(|&(pid, _)| pid != quitter), "{listed:?}");
        assert!(!listed.is_empty());

        m.kill_all();
        assert!(!path.exists(), "정상 종료는 파일을 지운다");
        stayed.recv_timeout(WAIT).unwrap();
    }

    /// 서버가 죽은 뒤(관리자가 정리하지 못함) 다음 시작은 적어 둔 세션 프로세스를 끝낸다.
    #[cfg(windows)]
    #[test]
    fn leftovers_from_a_dead_server_are_ended() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(crate::job_ledger::FILE);
        let m = PtyManager::default();
        m.set_job_ledger(path.clone());
        let (tag, exited) = spawn(&m, spec(interactive_shell(), vec![], dir.path()));
        let shell = m.pid(tag).expect("pid");
        m.record_jobs();
        m.record_jobs();

        let left = crate::job_ledger::take(&path);
        assert!(left.iter().any(|&(pid, _)| pid == shell), "{left:?}");
        assert!(crate::job_ledger::end_leftovers(&left) >= 1);
        exited.recv_timeout(WAIT).unwrap();
    }

    /// 명령줄에 `needle`이 든 PING.EXE의 프로세스 id (PowerShell CIM 조회).
    #[cfg(windows)]
    fn ping_pid(needle: &str) -> Option<u32> {
        let script = format!(
            "(Get-CimInstance Win32_Process -Filter \"Name='PING.EXE' and CommandLine like '%{needle}%'\").ProcessId"
        );
        let out = crate::process::command("powershell")
            .args(["-NoProfile", "-Command", &script])
            .output()
            .ok()?;
        String::from_utf8_lossy(&out.stdout)
            .trim()
            .lines()
            .next()?
            .trim()
            .parse()
            .ok()
    }

    /// 세션 안에서 자기 콘솔로 따로 띄운(부모가 먼저 끝나 고아가 된) ping을 띄우고 pid를 돌려준다.
    /// `-w <wait>`는 이 ping을 찾는 표시다.
    #[cfg(windows)]
    fn spawn_detached_ping(m: &PtyManager, tag: Uuid, wait: u32) -> u32 {
        let line = format!(
            "powershell -NoProfile -Command \"Start-Process -WindowStyle Hidden ping -ArgumentList '-n','120','-w','{wait}','127.0.0.1'\"\r\n"
        );
        m.write(tag, line.as_bytes()).unwrap();
        let needle = format!("-w {wait}");
        let start = Instant::now();
        loop {
            if let Some(pid) = ping_pid(&needle) {
                return pid;
            }
            assert!(start.elapsed() < WAIT * 2, "따로 띄운 ping이 뜨지 않았다");
            std::thread::sleep(Duration::from_millis(300));
        }
    }

    /// 중지는 따로 띄운(자기 콘솔, 부모 없는) 창 없는 손자까지 죽인다 (Job Object, DESIGN.md 4.5).
    #[cfg(windows)]
    #[test]
    fn kill_takes_down_detached_grandchildren() {
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        let (tag, exited) = spawn(&m, spec(interactive_shell(), vec![], dir.path()));
        let orphan = spawn_detached_ping(&m, tag, 1771);

        m.kill(tag).unwrap();
        exited.recv_timeout(WAIT).unwrap();
        let start = Instant::now();
        while alive(orphan) {
            if start.elapsed() > WAIT {
                let _ = crate::process::command("taskkill")
                    .args(["/F", "/PID", &orphan.to_string()])
                    .output();
                panic!("따로 띄운 손자 프로세스 {orphan}가 살아 있다");
            }
            std::thread::sleep(Duration::from_millis(200));
        }
    }

    /// 중지해도 화면에 창이 있는 프로세스는 남긴다. CI에는 데스크톱이 없어 창 판정을 바꿔 끼워
    /// 따로 띄운 ping을 "창 있음"으로 본다.
    #[cfg(windows)]
    #[test]
    fn kill_keeps_windowed_processes() {
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        let (tag, exited) = spawn(&m, spec(interactive_shell(), vec![], dir.path()));
        let windowed = spawn_detached_ping(&m, tag, 1773);

        let desk = crate::job_tree::Desktop {
            windowed: [windowed].into(),
            parent: crate::job_tree::parents(),
        };
        m.kill_with(tag, &desk);
        exited.recv_timeout(WAIT).unwrap();
        std::thread::sleep(Duration::from_millis(500));
        let survived = alive(windowed);
        let _ = crate::process::command("taskkill")
            .args(["/F", "/PID", &windowed.to_string()])
            .output();
        assert!(survived, "창 있는 프로세스까지 죽였다");
    }

    /// 서버를 정상 종료할 때: 살아 있는 세션마다 중지와 같이 끝낸다(따로 띄운 창 없는 손자 포함).
    #[cfg(windows)]
    #[test]
    fn kill_all_ends_every_live_session() {
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        let (a, a_exited) = spawn(&m, spec(interactive_shell(), vec![], dir.path()));
        let (_b, b_exited) = spawn(&m, spec(interactive_shell(), vec![], dir.path()));
        let orphan = spawn_detached_ping(&m, a, 1774);

        m.kill_all();
        a_exited.recv_timeout(WAIT).unwrap();
        b_exited.recv_timeout(WAIT).unwrap();
        let start = Instant::now();
        while alive(orphan) {
            if start.elapsed() > WAIT {
                let _ = crate::process::command("taskkill")
                    .args(["/F", "/PID", &orphan.to_string()])
                    .output();
                panic!("따로 띄운 손자 프로세스 {orphan}가 살아 있다");
            }
            std::thread::sleep(Duration::from_millis(200));
        }
    }

    /// 스스로 끝난 세션이 따로 띄운 프로세스는 지금처럼 남는다(중지할 때만 트리를 죽인다).
    #[cfg(windows)]
    #[test]
    fn natural_exit_leaves_detached_processes_alone() {
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        let (tag, exited) = spawn(&m, spec(interactive_shell(), vec![], dir.path()));
        let orphan = spawn_detached_ping(&m, tag, 1772);

        m.write(tag, b"exit\r\n").unwrap();
        exited.recv_timeout(WAIT).unwrap();
        // 끝난 PTY를 지워도(핸들이 닫혀도) 남는다.
        assert!(m.remove(tag));
        std::thread::sleep(Duration::from_millis(500));
        let survived = alive(orphan);
        let _ = crate::process::command("taskkill")
            .args(["/F", "/PID", &orphan.to_string()])
            .output();
        assert!(survived, "스스로 끝난 세션의 따로 띄운 프로세스까지 죽였다");
    }

    /// resize에 받은 크기를 남기는 master.
    struct SizeMaster(Arc<Mutex<Vec<(u16, u16)>>>);

    impl MasterPty for SizeMaster {
        fn resize(&self, size: PtySize) -> anyhow::Result<()> {
            lock(&self.0).push((size.cols, size.rows));
            Ok(())
        }
        fn get_size(&self) -> anyhow::Result<PtySize> {
            Ok(PtySize::default())
        }
        fn try_clone_reader(&self) -> anyhow::Result<Box<dyn Read + Send>> {
            anyhow::bail!("fake")
        }
        fn take_writer(&self) -> anyhow::Result<Box<dyn Write + Send>> {
            anyhow::bail!("fake")
        }
        #[cfg(unix)]
        fn process_group_leader(&self) -> Option<i32> {
            None
        }
        #[cfg(unix)]
        fn as_raw_fd(&self) -> Option<i32> {
            None
        }
        #[cfg(unix)]
        fn tty_name(&self) -> Option<PathBuf> {
            None
        }
    }

    /// 앱 버그로 터무니없는 크기가 와도 콘솔과 서버 화면은 상한까지만 키운다.
    /// 그대로 두면 화면 칸(cols × rows)을 잡다가 메모리 할당 실패로 서버가 통째로 죽는다.
    #[test]
    fn resize_is_capped() {
        let m = PtyManager::default();
        let got = Arc::new(Mutex::new(Vec::new()));
        let (tag, pty) = fake_pty(&m, Box::new(SizeMaster(got.clone())));
        m.resize(tag, u16::MAX, u16::MAX).unwrap();
        m.resize(tag, 120, 40).unwrap();
        m.resize(tag, MAX_COLS + 1, 7).unwrap();
        assert_eq!(
            *lock(&got),
            [(MAX_COLS, MAX_ROWS), (120, 40), (MAX_COLS, 7)]
        );
        let Screen::Live(screen) = &lock(&pty.output).screen else {
            panic!("살아 있는 화면");
        };
        assert_eq!(screen.size(), (MAX_COLS, 7));
    }

    /// 띄울 때 크기도 같은 상한을 따른다.
    #[test]
    fn spawn_size_is_capped() {
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        let mut s = spec(interactive_shell(), vec![], dir.path());
        s.cols = u16::MAX;
        s.rows = u16::MAX;
        let (tag, exited) = spawn(&m, s);
        let att = m.attach(tag).unwrap();
        assert_eq!(
            att.sizes.first(),
            Some(&SizeMark {
                offset: 0,
                cols: MAX_COLS,
                rows: MAX_ROWS
            })
        );
        m.kill(tag).unwrap();
        let _ = exited.recv_timeout(WAIT);
    }

    /// 버릴 때 `release`가 닫힐 때까지 막히는 master (Windows 24H2 전 ClosePseudoConsole처럼).
    struct SlowCloseMaster {
        entered: mpsc::Sender<()>,
        release: Mutex<mpsc::Receiver<()>>,
    }

    impl Drop for SlowCloseMaster {
        fn drop(&mut self) {
            let _ = self.entered.send(());
            let _ = lock(&self.release).recv();
        }
    }

    impl MasterPty for SlowCloseMaster {
        fn resize(&self, _: PtySize) -> anyhow::Result<()> {
            Ok(())
        }
        fn get_size(&self) -> anyhow::Result<PtySize> {
            Ok(PtySize::default())
        }
        fn try_clone_reader(&self) -> anyhow::Result<Box<dyn Read + Send>> {
            anyhow::bail!("fake")
        }
        fn take_writer(&self) -> anyhow::Result<Box<dyn Write + Send>> {
            anyhow::bail!("fake")
        }
        #[cfg(unix)]
        fn process_group_leader(&self) -> Option<i32> {
            None
        }
        #[cfg(unix)]
        fn as_raw_fd(&self) -> Option<i32> {
            None
        }
        #[cfg(unix)]
        fn tty_name(&self) -> Option<PathBuf> {
            None
        }
    }

    #[derive(Debug)]
    struct NoopKiller;

    impl ChildKiller for NoopKiller {
        fn kill(&mut self) -> std::io::Result<()> {
            Ok(())
        }
        fn clone_killer(&self) -> Box<dyn ChildKiller + Send + Sync> {
            Box::new(NoopKiller)
        }
    }

    /// 프로세스 없이 관리자에 넣은 PTY.
    fn fake_pty(m: &PtyManager, master: Box<dyn MasterPty + Send>) -> (Uuid, Arc<Pty>) {
        let tag = Uuid::new_v4();
        let (tx, _) = broadcast::channel(LIVE_CAPACITY);
        let pty = Arc::new(Pty {
            output: Mutex::new(Output {
                screen: Screen::Live(Box::new(TermScreen::new(80, 24))),
                tx: Some(tx),
            }),
            master: Mutex::new(Some(master)),
            input: Mutex::new(None),
            killer: Mutex::new(Box::new(NoopKiller)),
            #[cfg(windows)]
            tree: Mutex::new(None),
            #[cfg(windows)]
            live_jobs: Arc::default(),
            pid: None,
        });
        lock(&m.shared.ptys).insert(tag, pty.clone());
        (tag, pty)
    }

    /// 새 ConPTY(`conpty.dll`)의 시작 질의가 여러 읽기로 나뉘어 와도 서버가 한 번 답하고 떼어 낸다.
    /// Codex 시작 질의도 서버가 한 번만 답한다. 맨 뒤의 일반 질의는 그대로 넘긴다 (DESIGN.md 4.5, 4.8).
    #[cfg(windows)]
    #[test]
    fn split_startup_queries_are_answered_once_and_later_ones_kept() {
        /// 받은 입력을 모으는 writer.
        struct Recorder(Arc<Mutex<Vec<u8>>>);

        impl Write for Recorder {
            fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
                lock(&self.0).extend_from_slice(buf);
                Ok(buf.len())
            }
            fn flush(&mut self) -> std::io::Result<()> {
                Ok(())
            }
        }

        /// 정해진 조각을 차례로 읽게 하는 reader.
        struct Reads(VecDeque<&'static [u8]>);

        impl Read for Reads {
            fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
                let Some(c) = self.0.pop_front() else {
                    return Ok(0);
                };
                buf[..c.len()].copy_from_slice(c);
                Ok(c.len())
            }
        }

        let m = PtyManager::default();
        let (_, pty) = fake_pty(
            &m,
            Box::new(SlowCloseMaster {
                entered: mpsc::channel().0,
                release: Mutex::new(mpsc::channel().1),
            }),
        );
        let input = Arc::new(Mutex::new(Vec::new()));
        *lock(&pty.input) = Some(start_writer(Box::new(Recorder(input.clone()))));
        let mut rx = lock(&pty.output).tx.as_ref().unwrap().subscribe();

        let reads = Reads(VecDeque::from([
            &b"\x1b[1t"[..],
            b"\x1b[6",
            b"n\x1b[",
            b"chello ",
            b"\x1b[?2004h\x1b[?1004l\x1b[?1004h",
            b"\x1b[?2004$p\x1b[?90",
            b"01$p",
            b"\x1b[6n",
            b"world\x1b[?2004$p\x1b[?9001$p",
        ]));
        pump_output(Box::new(reads), &pty, Agent::Codex, None);

        let mut out = Vec::new();
        while let Ok(chunk) = rx.try_recv() {
            out.extend_from_slice(&chunk);
        }
        assert_eq!(
            out,
            b"hello \x1b[?2004h\x1b[?1004l\x1b[?1004h\x1b[6nworld\x1b[?2004$p\x1b[?9001$p"
        );
        let start = Instant::now();
        let expected = b"\x1b[1;1R\x1b[?2004;1$y\x1b[?9001;0$y";
        while lock(&input).len() < expected.len() {
            assert!(start.elapsed() < WAIT, "서버가 답해야 한다");
            std::thread::sleep(Duration::from_millis(5));
        }
        assert_eq!(
            *lock(&input),
            expected,
            "커서와 두 모드에 순서대로 한 번씩만 답한다"
        );
    }

    /// 의사 콘솔을 닫는 동안(출력이 다 빠질 때까지 막힐 수 있다) master 잠금을 쥐지 않는다.
    /// 쥐면 `stats`·`remove`가 전체 PTY 목록 잠금을 쥔 채 기다려 모든 입력·attach가 멈춘다.
    #[test]
    fn closing_the_console_does_not_hold_locks() {
        let m = Arc::new(PtyManager::default());
        let (entered_tx, entered) = mpsc::channel();
        let (release, release_rx) = mpsc::channel::<()>();
        let (tag, pty) = fake_pty(
            &m,
            Box::new(SlowCloseMaster {
                entered: entered_tx,
                release: Mutex::new(release_rx),
            }),
        );
        std::thread::spawn(move || pty.close());
        entered
            .recv_timeout(WAIT)
            .expect("master를 버리기 시작해야 한다");

        let (done_tx, done) = mpsc::channel();
        let worker = m.clone();
        std::thread::spawn(move || {
            let s = worker.stats();
            let _ = done_tx.send((s.exited, worker.remove(tag)));
        });
        let got = done.recv_timeout(Duration::from_secs(5));
        drop(release);
        assert_eq!(got.expect("stats·remove가 닫기를 기다렸다"), (1, true));
    }

    /// 끝난 PTY의 pid는 주인으로 보지 않는다 (pid가 재사용되면 남의 hook이 끝난 탭에 붙는다).
    #[test]
    fn tag_of_process_skips_exited_pty() {
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        let (program, args) = shell("exit 0");
        let (tag, exited) = spawn(&m, spec(program, args, dir.path()));
        let pid = m.pid(tag).expect("pid");
        assert!(exited.recv_timeout(WAIT).unwrap());
        assert!(m.contains(tag), "끝난 PTY는 목록에 남는다");
        assert_eq!(m.tag_of_process(pid), None);
    }

    /// 오래 켜 두기 (DESIGN.md M6.7): 끝난 PTY는 상한까지만 남고 먼저 끝난 것부터 빠진다.
    #[test]
    fn exited_ptys_are_capped_oldest_first() {
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::with_exited_limit(2);
        let mut tags = Vec::new();
        for _ in 0..4 {
            let (program, args) = shell("exit 0");
            let (tag, exited) = spawn(&m, spec(program, args, dir.path()));
            // 끝난 순서를 정하려고 하나씩 끝나기를 기다린다. 목록 정리는 종료 콜백보다 먼저다.
            assert!(exited.recv_timeout(WAIT).unwrap());
            tags.push(tag);
        }
        assert!(!m.contains(tags[0]));
        assert!(!m.contains(tags[1]));
        assert!(m.contains(tags[2]));
        assert!(m.contains(tags[3]));
        assert_eq!(m.terminal_count(), 2);
        // 남은 것은 마지막 화면을 그대로 볼 수 있다.
        assert!(m.attach(tags[3]).is_ok());
    }

    /// 출력이 다 오면 실시간 채널을 닫는다. 붙어 있던 구독도, 끝난 뒤 attach한 구독도 `Closed`로 끝난다
    /// (전달 작업이 끝난 PTY를 붙잡고 남지 않게).
    #[test]
    fn live_channel_closes_when_output_ends() {
        use tokio::sync::broadcast::error::TryRecvError;
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        let (program, args) = shell("echo bye");
        let (tag, exited) = spawn(&m, spec(program, args, dir.path()));
        let mut att = m.attach(tag).unwrap();
        assert!(exited.recv_timeout(WAIT).unwrap());
        let start = Instant::now();
        loop {
            match att.live.try_recv() {
                Err(TryRecvError::Closed) => break,
                Ok(_) | Err(TryRecvError::Lagged(_)) => {}
                Err(TryRecvError::Empty) => {
                    assert!(start.elapsed() < WAIT, "실시간 채널이 닫히지 않았다");
                    std::thread::sleep(Duration::from_millis(20));
                }
            }
        }
        let mut late = m.attach(tag).unwrap();
        assert!(matches!(late.live.try_recv(), Err(TryRecvError::Closed)));
    }

    /// 테스트용: 그 pid가 살아 있는지(진단 메시지용).
    fn alive_pid(pid: u32) -> bool {
        if cfg!(windows) {
            let out = crate::process::command("tasklist")
                .args(["/FI", &format!("PID eq {pid}"), "/NH", "/FO", "CSV"])
                .output();
            out.is_ok_and(|o| String::from_utf8_lossy(&o.stdout).contains(&format!("\"{pid}\"")))
        } else {
            std::process::Command::new("kill")
                .args(["-0", &pid.to_string()])
                .status()
                .is_ok_and(|s| s.success())
        }
    }

    /// SIGHUP을 무시하는 프로세스도 끝내기로 끝난다(유예 뒤 SIGKILL).
    #[cfg(not(windows))]
    #[test]
    fn kill_ends_a_process_that_ignores_sighup() {
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        let (program, args) =
            shell("trap '' HUP; echo hup-ignored-5512; while :; do sleep 1; done");
        let (tag, exit) = spawn(&m, spec(program, args, dir.path()));
        let mut att = m.attach(tag).unwrap();
        wait_for_output(&mut att, "hup-ignored-5512");
        let started = Instant::now();
        m.kill(tag).unwrap();
        assert!(!exit.recv_timeout(WAIT).unwrap());
        assert!(
            started.elapsed() >= KILL_GRACE,
            "SIGHUP만으로는 끝나지 않는다"
        );
    }

    #[test]
    fn remove_drops_only_exited_ptys() {
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        let (live, live_exit) = spawn(&m, spec(interactive_shell(), vec![], dir.path()));
        assert!(!m.remove(live), "살아 있는 PTY는 지우지 않는다");
        assert!(m.contains(live));

        let (program, args) = shell("exit 0");
        let (done, done_exit) = spawn(&m, spec(program, args, dir.path()));
        assert!(done_exit.recv_timeout(WAIT).unwrap());
        assert!(m.remove(done));
        assert!(!m.contains(done));
        assert!(!m.remove(done), "두 번째는 없다");
        assert!(matches!(m.attach(done), Err(PtyError::NotFound)));

        let live_pid = m.pid(live);
        m.kill(live).unwrap();
        // macOS CI에서 가끔 끝나지 않았다(Timeout): 다시 나면 프로세스가 살아 있었는지(SIGHUP을 견뎠는지,
        // 끝났는데 알림이 안 왔는지) 같이 남긴다.
        let exit = live_exit.recv_timeout(WAIT);
        assert!(
            matches!(exit, Ok(false)),
            "{exit:?}, pid {live_pid:?} alive {:?}, {:?}",
            live_pid.map(alive_pid),
            m.stats()
        );
        assert!(m.remove(live), "끝난 뒤에는 지울 수 있다");
        assert_eq!(m.terminal_count(), 0);
    }

    #[test]
    fn stats_count_live_exited_and_bytes() {
        let dir = tempfile::tempdir().unwrap();
        let m = PtyManager::default();
        assert_eq!(m.stats(), PtyStats::default());

        let (program, args) = shell("echo stats-7781");
        let (done, done_exit) = spawn(&m, spec(program, args, dir.path()));
        let mut att = m.attach(done).unwrap();
        wait_for_output(&mut att, "stats-7781");
        assert!(done_exit.recv_timeout(WAIT).unwrap());
        let (live, live_exit) = spawn(&m, spec(interactive_shell(), vec![], dir.path()));

        let s = m.stats();
        assert_eq!((s.live, s.exited), (1, 1));
        assert!(s.ring_bytes >= "stats-7781".len(), "{s:?}");

        m.kill(live).unwrap();
        assert!(!live_exit.recv_timeout(WAIT).unwrap());
        assert_eq!((m.stats().live, m.stats().exited), (0, 2));
    }

    #[test]
    fn unknown_tag_and_bad_program() {
        let m = PtyManager::default();
        let tag = Uuid::new_v4();
        assert!(matches!(m.attach(tag), Err(PtyError::NotFound)));
        assert!(matches!(m.write(tag, b"x"), Err(PtyError::NotFound)));
        assert!(matches!(m.kill(tag), Err(PtyError::NotFound)));
        assert!(!m.contains(tag));

        let dir = tempfile::tempdir().unwrap();
        let s = spec(
            dir.path().join("definitely-not-a-program"),
            vec![],
            dir.path(),
        );
        let r = m.spawn(tag, s, Box::new(|_| {}));
        assert!(matches!(r, Err(PtyError::Spawn(_))));
        assert!(!m.contains(tag));
    }

    #[test]
    fn find_program_searches_path_with_extensions() {
        let dir = tempfile::tempdir().unwrap();
        let bin = dir.path().join("bin");
        std::fs::create_dir(&bin).unwrap();
        std::fs::write(bin.join("tool.cmd"), "").unwrap();
        let path = std::env::join_paths([dir.path().join("empty"), bin.clone()]).unwrap();
        let exts = vec![".EXE".to_owned(), ".cmd".to_owned()];
        assert_eq!(find_in("tool", &path, &exts), Some(bin.join("tool.cmd")));
        assert_eq!(find_in("nope", &path, &exts), None);
        let full = bin.join("tool.cmd");
        assert_eq!(find_in(full.to_str().unwrap(), &path, &[]), Some(full));
    }

    /// npm이 `claude.cmd`로 쓰는 그대로 (2026-12-07, @anthropic-ai/claude-code 2.1.337).
    const NPM_SHIM: &str = "@ECHO off\r\nGOTO start\r\n:find_dp0\r\nSET dp0=%~dp0\r\nEXIT /b\r\n:start\r\nSETLOCAL\r\nCALL :find_dp0\r\n\"%dp0%\\node_modules\\@anthropic-ai\\claude-code\\bin\\claude.exe\"   %*\r\n";

    fn npm_exe_rel() -> PathBuf {
        [
            "node_modules",
            "@anthropic-ai",
            "claude-code",
            "bin",
            "claude.exe",
        ]
        .iter()
        .collect()
    }

    #[test]
    fn npm_shim_target_reads_the_exe_line() {
        assert_eq!(npm_shim_target(NPM_SHIM), Some(npm_exe_rel()));
        // 줄바꿈 LF만, 대소문자 달라도 같다.
        let lf = NPM_SHIM.replace("\r\n", "\n").to_lowercase();
        assert_eq!(npm_shim_target(&lf), Some(npm_exe_rel()));
    }

    /// 모르는 모양은 모두 None: 지금처럼 `.cmd`로 띄운다.
    #[test]
    fn npm_shim_target_rejects_anything_unknown() {
        let exec = "\"%dp0%\\node_modules\\@anthropic-ai\\claude-code\\bin\\claude.exe\"   %*";
        let swap = |line: &str| NPM_SHIM.replace(exec, line);
        let cases = [
            // node로 js를 띄우는 옛 심
            swap("\"%_prog%\"  \"%dp0%\\node_modules\\@anthropic-ai\\claude-code\\cli.js\" %*"),
            // 폴더 밖, 절대 경로, exe 아님, 인자 더 붙음, 인자 없음, 따옴표 없음
            swap("\"%dp0%\\..\\evil\\claude.exe\" %*"),
            swap("\"%dp0%\\C:\\evil\\claude.exe\" %*"),
            swap("\"%dp0%\\node_modules\\x\\claude.cmd\" %*"),
            swap("\"%dp0%\\bin\\claude.exe\" --flag %*"),
            swap("\"%dp0%\\bin\\claude.exe\""),
            swap("%dp0%\\bin\\claude.exe %*"),
            // 경로에 cmd 특수 문자, 빈 조각, 슬래시
            swap("\"%dp0%\\b&in\\claude.exe\" %*"),
            swap("\"%dp0%\\%X%\\claude.exe\" %*"),
            swap("\"%dp0%\\bin\\\\claude.exe\" %*"),
            swap("\"%dp0%\\bin/claude.exe\" %*"),
            // 실행 줄이 둘, 모르는 줄이 하나 더, 실행 줄 없음
            format!("{NPM_SHIM}{exec}\r\n"),
            format!("SET NODE_PATH=x\r\n{NPM_SHIM}"),
            swap(""),
            String::new(),
        ];
        for text in cases {
            assert_eq!(npm_shim_target(&text), None, "{text:?}");
        }
    }

    #[test]
    fn unwrap_npm_shim_uses_the_exe_only_when_it_exists() {
        let dir = tempfile::tempdir().unwrap();
        let shim = dir.path().join("claude.cmd");
        std::fs::write(&shim, NPM_SHIM).unwrap();
        let exe = dir.path().join(npm_exe_rel());
        // exe가 없으면 심 그대로.
        assert_eq!(unwrap_npm_shim(shim.clone()), shim);
        std::fs::create_dir_all(exe.parent().unwrap()).unwrap();
        std::fs::write(&exe, "").unwrap();
        let want = if cfg!(windows) { exe } else { shim.clone() };
        assert_eq!(unwrap_npm_shim(shim.clone()), want);
        // .cmd가 아니거나 너무 크면 손대지 않는다.
        let other = dir.path().join("claude.bat");
        std::fs::write(&other, NPM_SHIM).unwrap();
        assert_eq!(unwrap_npm_shim(other.clone()), other);
        let big = dir.path().join("big.cmd");
        let padded = format!("{NPM_SHIM}{}", "\r\n".repeat(SHIM_MAX_BYTES as usize));
        std::fs::write(&big, padded).unwrap();
        assert_eq!(unwrap_npm_shim(big.clone()), big);
    }

    #[cfg(windows)]
    #[test]
    fn unwrap_node_shim_finds_codex_js() {
        let dir = tempfile::tempdir().unwrap();
        let shim = dir.path().join("codex.cmd");
        std::fs::write(
            &shim,
            "@ECHO off
",
        )
        .unwrap();
        // codex.js가 없으면 풀지 않는다.
        assert_eq!(unwrap_node_shim(&shim, CODEX_NPM_SCRIPT), None);
        let script = dir.path().join(CODEX_NPM_SCRIPT);
        std::fs::create_dir_all(script.parent().unwrap()).unwrap();
        std::fs::write(&script, "").unwrap();
        let node = dir.path().join("node.exe");
        std::fs::write(&node, "").unwrap();
        assert_eq!(
            unwrap_node_shim(&shim, CODEX_NPM_SCRIPT),
            Some((node, vec![script.to_string_lossy().into_owned()]))
        );
        // .cmd가 아니면 손대지 않는다.
        assert_eq!(
            unwrap_node_shim(&dir.path().join("codex.exe"), CODEX_NPM_SCRIPT),
            None
        );
    }
}
