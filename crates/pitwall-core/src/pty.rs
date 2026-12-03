//! owned 세션 PTY (DESIGN.md 4.5). 출력은 해석하지 않고 바이트 그대로 넘긴다.
//! 예외: 링버퍼에서 밀려나는 출력의 터미널 모드 시퀀스만 훑어 다시 붙을 때 되살린다 ([`crate::term_modes`]).
//! 세션 상태는 여기서 판단하지 않는다. 상태는 hook으로만 받는다.

use std::collections::{HashMap, VecDeque};
use std::ffi::OsStr;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::mpsc::{SyncSender, TrySendError, sync_channel};
use std::sync::{Arc, Mutex, MutexGuard};

use portable_pty::{ChildKiller, CommandBuilder, MasterPty, PtySize, native_pty_system};
use tokio::sync::broadcast;
use uuid::Uuid;

use crate::term_modes::ModeTracker;

/// spawn한 프로세스에 심는 환경 변수. `pitwall hook`이 읽어서 서버로 보낸다.
pub const SESSION_TAG_ENV: &str = "PITWALL_SESSION_TAG";
/// 세션 hook(`claude --settings`)으로 띄웠을 때만 `1`로 심는 환경 변수 (DESIGN.md 4.5 "세션 hook").
/// 전역 hook으로 실행된 `pitwall hook`은 이 값과 tag가 있으면 서버가 어차피 버릴 이벤트이므로
/// 아무것도 보내지 않고 끝낸다. 부모 환경에서 물려받은 값은 spawn 때 늘 지운다.
pub const SESSION_HOOKS_ENV: &str = "PITWALL_SESSION_HOOKS";
/// 세션마다 보관하는 최근 출력 크기.
pub const RING_CAPACITY: usize = 256 * 1024;
/// 끝난 PTY(마지막 화면용 링버퍼)를 몇 개까지 남길지 (DESIGN.md M6.7). 오래된 것부터 지운다.
pub const KEEP_EXITED: usize = 16;
/// 실시간 출력 채널 크기 (조각 수). 이보다 밀린 구독자는 중간 출력을 놓친다.
const LIVE_CAPACITY: usize = 1024;
const READ_CHUNK: usize = 8 * 1024;
/// 쓰기 스레드로 넘어가기 전에 쌓아 두는 입력 조각 수. 넘치면 [`PtyError::InputBusy`].
const INPUT_QUEUE: usize = 256;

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
    cmd.env(SESSION_TAG_ENV, tag.to_string());
    // 클라이언트(앱) 터미널은 xterm2다.
    cmd.env("TERM", "xterm-256color");
    for (k, v) in &spec.env {
        cmd.env(k, v);
    }
    cmd
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// 다시 그릴 출력 안에서 터미널 크기가 바뀐 곳 (DESIGN.md 4.5 "크기 기록").
/// `offset` 바이트부터는 `cols`×`rows` 터미널에 그린 출력이다.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize)]
pub struct SizeMark {
    pub offset: usize,
    pub cols: u16,
    pub rows: u16,
}

/// 최근 `cap` 바이트만 남기는 버퍼.
#[derive(Debug)]
pub struct RingBuffer {
    buf: VecDeque<u8>,
    cap: usize,
    /// 밀려난 출력으로 본 "버퍼 맨 앞 시점"의 터미널 모드 (DESIGN.md 4.5 "터미널 모드 복원").
    start_modes: ModeTracker,
    /// 지금까지 넣은 바이트 수. 버퍼 맨 앞의 절대 위치는 `end - buf.len()`.
    end: u64,
    /// 크기가 바뀐 절대 위치와 크기. 버퍼 맨 앞보다 앞선 것은 맨 마지막 하나만 남긴다.
    sizes: VecDeque<(u64, u16, u16)>,
}

impl RingBuffer {
    pub fn new(cap: usize) -> Self {
        RingBuffer {
            buf: VecDeque::with_capacity(cap.min(64 * 1024)),
            cap,
            start_modes: ModeTracker::default(),
            end: 0,
            sizes: VecDeque::new(),
        }
    }

    /// 여기부터의 출력은 `cols`×`rows`로 그린 것이다. 마지막 크기와 같으면 남기지 않는다.
    pub fn mark_size(&mut self, cols: u16, rows: u16) {
        if self
            .sizes
            .back()
            .is_some_and(|&(_, c, r)| (c, r) == (cols, rows))
        {
            return;
        }
        // 같은 위치에서 또 바뀌었으면 앞의 것은 그린 출력이 없다.
        if self.sizes.back().is_some_and(|&(at, _, _)| at == self.end) {
            self.sizes.pop_back();
        }
        self.sizes.push_back((self.end, cols, rows));
    }

    fn start(&self) -> u64 {
        self.end - self.buf.len() as u64
    }

    /// 버퍼 맨 앞보다 앞선 크기는 맨 마지막 하나만 남긴다 (그게 맨 앞 시점의 크기다).
    fn prune_sizes(&mut self) {
        let start = self.start();
        while self.sizes.len() > 1 && self.sizes[1].0 <= start {
            self.sizes.pop_front();
        }
    }

    pub fn push(&mut self, data: &[u8]) {
        self.end += data.len() as u64;
        self.push_bytes(data);
        self.prune_sizes();
    }

    fn push_bytes(&mut self, data: &[u8]) {
        let (dropped_new, data) = data.split_at(data.len().saturating_sub(self.cap));
        let overflow = (self.buf.len() + data.len()).saturating_sub(self.cap);
        if overflow > 0 {
            // 밀려나는 순서대로: 있던 바이트의 앞쪽, 그다음 이번 조각에서 바로 버려지는 앞쪽.
            let (a, b) = self.buf.as_slices();
            let from_a = overflow.min(a.len());
            self.start_modes.feed(&a[..from_a]);
            self.start_modes.feed(&b[..overflow - from_a]);
        }
        self.buf.drain(..overflow);
        self.start_modes.feed(dropped_new);
        self.buf.extend(data);
    }

    pub fn snapshot(&self) -> Vec<u8> {
        self.buf.iter().copied().collect()
    }

    /// 다시 붙는 터미널에 보낼 내용: 버퍼 맨 앞 시점의 모드를 되살리는 시퀀스 + [`snapshot`](Self::snapshot).
    /// 대체 화면·마우스 보고를 켠 시퀀스가 밀려나도 다시 붙은 터미널이 같은 모드로 그린다.
    pub fn replay(&self) -> Vec<u8> {
        self.replay_with_sizes().0
    }

    /// [`replay`](Self::replay)와 그 안에서 크기가 바뀐 곳. 첫 표시는 맨 앞(0) 시점의 크기다.
    /// 다시 붙는 터미널이 지난 출력을 그때 크기로 그리게 한다. 지금 크기로만 그리면 크기가 바뀔 때마다
    /// 다시 그린 화면이 스크롤백에 겹쳐 쌓인다 (DESIGN.md 4.5 "크기 기록").
    pub fn replay_with_sizes(&self) -> (Vec<u8>, Vec<SizeMark>) {
        let mut out = self.start_modes.restore_sequence();
        let prefix = out.len();
        out.extend(self.buf.iter().copied());
        let start = self.start();
        let sizes = self
            .sizes
            .iter()
            .map(|&(at, cols, rows)| {
                let offset = if at <= start {
                    0
                } else {
                    prefix + (at - start) as usize
                };
                SizeMark { offset, cols, rows }
            })
            .collect();
        (out, sizes)
    }

    pub fn len(&self) -> usize {
        self.buf.len()
    }

    pub fn is_empty(&self) -> bool {
        self.buf.is_empty()
    }
}

/// 실행할 명령.
#[derive(Debug, Clone)]
pub struct SpawnSpec {
    pub program: PathBuf,
    pub args: Vec<String>,
    pub cwd: PathBuf,
    pub cols: u16,
    pub rows: u16,
    /// 더 넣을 환경 변수 (예: [`SESSION_HOOKS_ENV`]).
    pub env: Vec<(String, String)>,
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

/// attach 결과: 지금까지의 출력과, 그 뒤 출력을 받을 구독. 둘 사이에 빠지거나 겹치는 바이트가 없다.
pub struct Attachment {
    pub backlog: Vec<u8>,
    /// `backlog` 안에서 터미널 크기가 바뀐 곳 (DESIGN.md 4.5 "크기 기록").
    pub sizes: Vec<SizeMark>,
    pub live: broadcast::Receiver<Arc<[u8]>>,
}

struct Output {
    ring: RingBuffer,
    tx: broadcast::Sender<Arc<[u8]>>,
}

/// 잠금을 따로 둔다: 프로세스가 입력을 읽지 않아 쓰기가 막혀도 resize·kill·종료 처리는 기다리지 않는다.
struct Pty {
    output: Mutex<Output>,
    /// 살아 있는 동안만 있다. resize에 쓰고, None이면 끝난 PTY다.
    master: Mutex<Option<Box<dyn MasterPty + Send>>>,
    /// 쓰기 스레드([`start_writer`])로 가는 입력 큐. 살아 있는 동안만 있다.
    input: Mutex<Option<SyncSender<Vec<u8>>>>,
    killer: Mutex<Box<dyn ChildKiller + Send + Sync>>,
    /// 띄운 프로세스 id (진단·테스트용).
    pid: Option<u32>,
}

impl Pty {
    fn exited(&self) -> bool {
        lock(&self.master).is_none()
    }
}

/// [`PtyManager::stats`] 결과.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq, serde::Serialize)]
pub struct PtyStats {
    pub live: usize,
    pub exited: usize,
    /// 보관 중인 링버퍼 바이트 합계.
    pub ring_bytes: usize,
}

/// tag별 PTY 목록. 끝난 프로세스도 링버퍼는 남겨 둔다 (마지막 화면 복원용).
/// 끝난 것은 최근 `keep_exited`개까지만 두고, 세션을 지우면 같이 지운다 (DESIGN.md M6.7).
pub struct PtyManager {
    shared: Arc<Shared>,
}

struct Shared {
    ptys: Mutex<HashMap<Uuid, Arc<Pty>>>,
    /// 끝난 PTY의 tag. 끝난 순서.
    exited: Mutex<VecDeque<Uuid>>,
    keep_exited: usize,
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
        let mut ptys = lock(&self.ptys);
        for old in dropped {
            ptys.remove(&old);
        }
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
            }),
        }
    }

    /// 프로세스를 띄운다. `SESSION_TAG_ENV=<tag>`를 넣고 부모 Claude 세션 표시([`PARENT_SESSION_ENV`])는 뺀다.
    /// 그 밖의 환경은 서버 것을 물려준다.
    pub fn spawn(&self, tag: Uuid, spec: SpawnSpec, on_exit: ExitCallback) -> Result<(), PtyError> {
        let spawn_err = |e: &dyn std::fmt::Display| PtyError::Spawn(e.to_string());
        let pair = native_pty_system()
            .openpty(PtySize {
                rows: spec.rows,
                cols: spec.cols,
                pixel_width: 0,
                pixel_height: 0,
            })
            .map_err(|e| spawn_err(&e))?;

        let cmd = command(tag, &spec);
        let mut child = pair.slave.spawn_command(cmd).map_err(|e| spawn_err(&e))?;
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
        let (tx, _) = broadcast::channel(LIVE_CAPACITY);
        let mut ring = RingBuffer::new(RING_CAPACITY);
        ring.mark_size(spec.cols, spec.rows);
        let pty = Arc::new(Pty {
            output: Mutex::new(Output { ring, tx }),
            master: Mutex::new(Some(pair.master)),
            input: Mutex::new(Some(start_writer(writer))),
            killer: Mutex::new(child.clone_killer()),
            pid: child.process_id(),
        });
        lock(&self.shared.ptys).insert(tag, pty.clone());

        let out = pty.clone();
        let shared = self.shared.clone();
        std::thread::spawn(move || pump_output(reader, &out));
        std::thread::spawn(move || {
            let success = child.wait().map(|s| s.success()).unwrap_or(false);
            // 의사 콘솔을 닫는다. Windows ConPTY는 이걸 닫아야 reader가 끝난다.
            // 입력 큐를 닫으면 쓰기 스레드는 하던 쓰기가 끝나는 대로(콘솔이 닫혀 실패해도) 끝난다.
            lock(&pty.master).take();
            lock(&pty.input).take();
            drop(pty);
            shared.note_exited(tag);
            on_exit(success);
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

    /// 살아 있는/끝난 PTY 수와 링버퍼 합계 (대시보드 pitwall 상태, M6.9).
    /// 끝난 것은 `Pty::exited`(master가 닫힘)로 센다(`remove`와 같은 기준).
    pub fn stats(&self) -> PtyStats {
        let ptys = lock(&self.shared.ptys);
        let mut s = PtyStats::default();
        for pty in ptys.values() {
            if pty.exited() {
                s.exited += 1;
            } else {
                s.live += 1;
            }
            s.ring_bytes += lock(&pty.output).ring.len();
        }
        s
    }

    /// 끝난 PTY를 지운다(세션을 보드에서 지울 때). 살아 있으면 지우지 않고 false.
    /// 그런 PTY는 끝날 때 끝난 목록에 들어가 상한에 따라 지워진다.
    pub fn remove(&self, tag: Uuid) -> bool {
        let removed = {
            let mut ptys = lock(&self.shared.ptys);
            let exited = ptys.get(&tag).is_some_and(|pty| pty.exited());
            if exited {
                ptys.remove(&tag);
            }
            exited
        };
        if removed {
            lock(&self.shared.exited).retain(|t| *t != tag);
        }
        removed
    }

    pub fn attach(&self, tag: Uuid) -> Result<Attachment, PtyError> {
        let pty = self.get(tag)?;
        let out = lock(&pty.output);
        let (backlog, sizes) = out.ring.replay_with_sizes();
        Ok(Attachment {
            backlog,
            sizes,
            live: out.tx.subscribe(),
        })
    }

    /// 입력을 PTY의 쓰기 스레드 큐에 넣는다. 기다리지 않는다 (순서는 지킨다).
    /// 프로세스가 입력을 읽지 않아 큐가 찼으면 [`PtyError::InputBusy`].
    pub fn write(&self, tag: Uuid, data: &[u8]) -> Result<(), PtyError> {
        let pty = self.get(tag)?;
        let input = lock(&pty.input).clone().ok_or(PtyError::Exited)?;
        input.try_send(data.to_vec()).map_err(|e| match e {
            TrySendError::Full(_) => PtyError::InputBusy,
            TrySendError::Disconnected(_) => PtyError::Exited,
        })
    }

    /// 터미널 크기를 바꾼다. 쓰기와 잠금을 나눠 막힌 입력을 기다리지 않는다.
    /// 바꾼 크기는 링버퍼에 표시해 다시 붙는 터미널이 그 뒤 출력을 이 크기로 그리게 한다 (DESIGN.md 4.5 "크기 기록").
    pub fn resize(&self, tag: Uuid, cols: u16, rows: u16) -> Result<(), PtyError> {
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
        lock(&pty.output).ring.mark_size(cols, rows);
        Ok(())
    }

    /// 띄운 프로세스 id.
    pub fn pid(&self, tag: Uuid) -> Option<u32> {
        self.get(tag).ok()?.pid
    }

    /// 프로세스를 죽인다. 이미 끝났으면 아무 일도 하지 않는다.
    pub fn kill(&self, tag: Uuid) -> Result<(), PtyError> {
        let pty = self.get(tag)?;
        if pty.exited() {
            return Ok(());
        }
        // 이미 끝나는 중이면 실패할 수 있다. 결과는 종료 콜백이 알려 준다.
        let _ = lock(&pty.killer).kill();
        Ok(())
    }
}

/// Windows ConPTY는 시작할 때 커서 위치를 묻고(DSR) 답이 올 때까지 프로세스를 멈춘다.
const CONPTY_DSR: &[u8] = b"\x1b[6n";
const CONPTY_DSR_REPLY: &[u8] = b"\x1b[1;1R";

/// 첫 출력이 ConPTY 시작 질의로 시작하면 그 뒤 나머지를 돌려준다. 그 밖의 출력은 해석하지 않는다.
fn strip_startup_dsr(chunk: &[u8]) -> Option<&[u8]> {
    chunk.strip_prefix(CONPTY_DSR)
}

fn pump_output(mut reader: Box<dyn Read + Send>, pty: &Pty) {
    let mut buf = vec![0u8; READ_CHUNK];
    let mut first = cfg!(windows);
    loop {
        let n = match reader.read(&mut buf) {
            Ok(0) | Err(_) => return,
            Ok(n) => n,
        };
        let mut chunk = &buf[..n];
        if std::mem::take(&mut first)
            && let Some(rest) = strip_startup_dsr(chunk)
        {
            // 클라이언트가 붙기 전에도 프로세스가 시작되도록 서버가 답한다 (DESIGN.md 4.5).
            if let Some(input) = lock(&pty.input).as_ref() {
                let _ = input.try_send(CONPTY_DSR_REPLY.to_vec());
            }
            chunk = rest;
        }
        if chunk.is_empty() {
            continue;
        }
        let mut out = lock(&pty.output);
        out.ring.push(chunk);
        // 구독자가 없어도 오류가 아니다.
        let _ = out.tx.send(Arc::from(chunk));
    }
}

/// PTY 입력을 쓰는 스레드를 띄우고 그 큐를 돌려준다. 큐가 닫히거나 쓰기가 실패하면 끝난다.
/// 쓰기를 이 스레드 하나로 모아서, 막힌 쓰기가 부르는 쪽(WebSocket 연결)이나 다른 잠금을 붙잡지 않는다.
fn start_writer(mut writer: Box<dyn Write + Send>) -> SyncSender<Vec<u8>> {
    let (tx, rx) = sync_channel::<Vec<u8>>(INPUT_QUEUE);
    std::thread::spawn(move || {
        for data in rx {
            if writer
                .write_all(&data)
                .and_then(|()| writer.flush())
                .is_err()
            {
                return;
            }
        }
    });
    tx
}

/// `PATH`에서 실행 파일을 찾는다. Windows는 `PATHEXT` 확장자를 붙여 본다.
pub fn find_program(name: &str) -> Option<PathBuf> {
    let path = std::env::var_os("PATH")?;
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

fn find_in(name: &str, path: &OsStr, exts: &[String]) -> Option<PathBuf> {
    if Path::new(name).components().count() > 1 {
        return Path::new(name).is_file().then(|| PathBuf::from(name));
    }
    std::env::split_paths(path)
        .flat_map(|dir| exts.iter().map(move |ext| dir.join(format!("{name}{ext}"))))
        .find(|p| p.is_file())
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

    #[test]
    fn ring_keeps_only_latest_bytes() {
        let mut r = RingBuffer::new(5);
        assert!(r.is_empty());
        r.push(b"abc");
        r.push(b"defg");
        assert_eq!(r.snapshot(), b"cdefg");
        r.push(b"0123456789");
        assert_eq!(r.snapshot(), b"56789");
        assert_eq!(r.len(), 5);
        r.push(b"");
        assert_eq!(r.snapshot(), b"56789");
    }

    #[test]
    fn replay_restores_modes_pushed_out_of_the_ring() {
        // 대체 화면 시작 시퀀스(사용자가 켠 fullscreen 등)가 길어진 출력에 밀려나도 다시 붙으면 대체 화면·마우스 보고가 켜진다.
        let mut r = RingBuffer::new(8);
        r.push(b"\x1b[?1049h\x1b[?1006h");
        r.push(b"\x1b[?10");
        r.push(b"00h0123456789");
        assert_eq!(r.snapshot(), b"23456789");
        assert_eq!(r.replay(), b"\x1b[?1049h\x1b[?1000h\x1b[?1006h23456789");
    }

    #[test]
    fn replay_uses_mode_at_ring_start_not_latest() {
        // 링버퍼 안에서 켠 모드는 링버퍼가 다시 켜므로 앞에 붙이지 않는다. 안에서 끈 것도 그대로 재생된다.
        let mut r = RingBuffer::new(16);
        r.push(b"\x1b[?1049h");
        assert_eq!(r.replay(), b"\x1b[?1049h", "아직 밀려나지 않았다");
        r.push(b"abcdefgh\x1b[?1049l");
        let snapshot = r.snapshot();
        assert_eq!(
            r.replay(),
            [&b"\x1b[?1049h"[..], snapshot.as_slice()].concat()
        );
        assert!(r.snapshot().ends_with(b"\x1b[?1049l"));
    }

    /// 크기 표시 (DESIGN.md 4.5 "크기 기록"): 다시 그릴 때 그 크기로 그리도록 바이트 위치와 함께 준다.
    #[test]
    fn sizes_are_marked_at_byte_positions() {
        let mut r = RingBuffer::new(64);
        r.mark_size(120, 30);
        r.push(b"aaaa");
        r.mark_size(120, 41);
        r.mark_size(120, 41); // 같은 크기는 한 번만
        r.push(b"bb");
        r.mark_size(100, 50);
        let (bytes, sizes) = r.replay_with_sizes();
        assert_eq!(bytes, b"aaaabb");
        assert_eq!(
            sizes,
            vec![
                SizeMark {
                    offset: 0,
                    cols: 120,
                    rows: 30
                },
                SizeMark {
                    offset: 4,
                    cols: 120,
                    rows: 41
                },
                SizeMark {
                    offset: 6,
                    cols: 100,
                    rows: 50
                },
            ]
        );
    }

    /// 밀려난 구간의 크기는 버리되, 버퍼 맨 앞 시점의 크기는 0 위치로 남긴다. 모드 복원 시퀀스만큼 민다.
    #[test]
    fn sizes_follow_the_ring_start_and_mode_prefix() {
        let mut r = RingBuffer::new(8);
        r.mark_size(80, 24);
        r.push(b"\x1b[?1049h");
        r.mark_size(80, 40);
        r.push(b"0123");
        r.mark_size(80, 60);
        r.push(b"4567");
        let (bytes, sizes) = r.replay_with_sizes();
        let prefix = b"\x1b[?1049h".len();
        assert_eq!(&bytes[..prefix], b"\x1b[?1049h");
        assert_eq!(&bytes[prefix..], b"01234567");
        assert_eq!(
            sizes,
            vec![
                SizeMark {
                    offset: 0,
                    cols: 80,
                    rows: 40
                },
                SizeMark {
                    offset: prefix + 4,
                    cols: 80,
                    rows: 60
                },
            ]
        );
        assert_eq!(r.replay(), bytes, "replay는 같은 바이트");
    }

    #[test]
    fn replay_without_dropped_modes_is_snapshot() {
        let mut r = RingBuffer::new(4);
        r.push(b"\x1b[31mhello");
        assert_eq!(r.replay(), r.snapshot());
    }

    #[test]
    fn only_leading_dsr_is_stripped() {
        assert_eq!(strip_startup_dsr(b"\x1b[6nhello"), Some(&b"hello"[..]));
        assert_eq!(strip_startup_dsr(b"\x1b[6n"), Some(&b""[..]));
        assert_eq!(strip_startup_dsr(b"hi\x1b[6n"), None);
    }

    #[test]
    fn ring_default_capacity_is_256k() {
        let mut r = RingBuffer::new(RING_CAPACITY);
        r.push(&vec![b'x'; RING_CAPACITY + 10]);
        assert_eq!(r.len(), 256 * 1024);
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

    /// attach는 띄울 때 크기와 resize한 크기를 바이트 위치와 함께 준다.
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
        let last = again.sizes.last().unwrap();
        assert_eq!((last.cols, last.rows), (120, 40));
        assert!(last.offset <= again.backlog.len());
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
        // Unix에서는 원래 writer를 바꿔 끼우면 portable-pty가 writer를 닫으며 EOF(VEOF)를 보내
        // 대화형 셸이 resize·kill 전에 끝날 수 있다. 입력을 읽지 않고 EOF로 끝나지 않는
        // `sleep`을 띄워 resize·kill이 살아 있는 프로세스를 상대하게 한다. Windows는 EOF를 보내지 않는다.
        let (program, args) = if cfg!(windows) {
            (interactive_shell(), vec![])
        } else {
            ("sleep".into(), vec!["30".into()])
        };
        let (tag, exited) = spawn(&m, spec(program, args, dir.path()));
        let (entered_tx, entered) = mpsc::channel();
        let (release, release_rx) = mpsc::channel::<()>();
        let pty = m.get(tag).unwrap();
        *lock(&pty.input) = Some(start_writer(Box::new(StuckWriter {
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

        m.kill(live).unwrap();
        assert!(!live_exit.recv_timeout(WAIT).unwrap());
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
}
