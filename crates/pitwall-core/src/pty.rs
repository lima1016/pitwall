//! owned 세션 PTY (DESIGN.md 4.5). 출력은 해석하지 않고 바이트 그대로 넘긴다.
//! 세션 상태는 여기서 판단하지 않는다. 상태는 hook으로만 받는다.

use std::collections::{HashMap, VecDeque};
use std::ffi::OsStr;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};

use portable_pty::{ChildKiller, CommandBuilder, MasterPty, PtySize, native_pty_system};
use tokio::sync::broadcast;
use uuid::Uuid;

/// spawn한 프로세스에 심는 환경 변수. `pitwall hook`이 읽어서 서버로 보낸다.
pub const SESSION_TAG_ENV: &str = "PITWALL_SESSION_TAG";
/// 세션마다 보관하는 최근 출력 크기.
pub const RING_CAPACITY: usize = 256 * 1024;
/// 실시간 출력 채널 크기 (조각 수). 이보다 밀린 구독자는 중간 출력을 놓친다.
const LIVE_CAPACITY: usize = 1024;
const READ_CHUNK: usize = 8 * 1024;

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// 최근 `cap` 바이트만 남기는 버퍼.
#[derive(Debug)]
pub struct RingBuffer {
    buf: VecDeque<u8>,
    cap: usize,
}

impl RingBuffer {
    pub fn new(cap: usize) -> Self {
        RingBuffer {
            buf: VecDeque::with_capacity(cap.min(64 * 1024)),
            cap,
        }
    }

    pub fn push(&mut self, data: &[u8]) {
        let data = &data[data.len().saturating_sub(self.cap)..];
        let overflow = (self.buf.len() + data.len()).saturating_sub(self.cap);
        self.buf.drain(..overflow);
        self.buf.extend(data);
    }

    pub fn snapshot(&self) -> Vec<u8> {
        self.buf.iter().copied().collect()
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
}

/// 프로세스가 끝나면 한 번 불린다. 인자는 exit code 0 여부.
pub type ExitCallback = Box<dyn FnOnce(bool) + Send>;

/// attach 결과: 지금까지의 출력과, 그 뒤 출력을 받을 구독. 둘 사이에 빠지거나 겹치는 바이트가 없다.
pub struct Attachment {
    pub backlog: Vec<u8>,
    pub live: broadcast::Receiver<Arc<[u8]>>,
}

struct Output {
    ring: RingBuffer,
    tx: broadcast::Sender<Arc<[u8]>>,
}

/// 살아 있는 동안만 있는 입력 쪽 핸들.
struct Io {
    writer: Box<dyn Write + Send>,
    master: Box<dyn MasterPty + Send>,
}

struct Pty {
    output: Mutex<Output>,
    io: Mutex<Option<Io>>,
    killer: Mutex<Box<dyn ChildKiller + Send + Sync>>,
}

/// tag별 PTY 목록. 끝난 프로세스도 링버퍼는 남겨 둔다 (마지막 화면 복원용).
#[derive(Default)]
pub struct PtyManager {
    ptys: Mutex<HashMap<Uuid, Arc<Pty>>>,
}

impl PtyManager {
    /// 프로세스를 띄운다. `SESSION_TAG_ENV=<tag>`를 넣는다.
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

        let mut cmd = CommandBuilder::new(spec.program.as_os_str());
        cmd.args(&spec.args);
        cmd.cwd(spec.cwd.as_os_str());
        cmd.env(SESSION_TAG_ENV, tag.to_string());
        // 브라우저 쪽은 xterm.js다.
        cmd.env("TERM", "xterm-256color");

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
        let pty = Arc::new(Pty {
            output: Mutex::new(Output {
                ring: RingBuffer::new(RING_CAPACITY),
                tx,
            }),
            io: Mutex::new(Some(Io {
                writer,
                master: pair.master,
            })),
            killer: Mutex::new(child.clone_killer()),
        });
        lock(&self.ptys).insert(tag, pty.clone());

        let out = pty.clone();
        std::thread::spawn(move || pump_output(reader, &out));
        std::thread::spawn(move || {
            let success = child.wait().map(|s| s.success()).unwrap_or(false);
            // 입력 쪽을 닫는다. Windows ConPTY는 이걸 닫아야 reader가 끝난다.
            lock(&pty.io).take();
            on_exit(success);
        });
        Ok(())
    }

    fn get(&self, tag: Uuid) -> Result<Arc<Pty>, PtyError> {
        lock(&self.ptys)
            .get(&tag)
            .cloned()
            .ok_or(PtyError::NotFound)
    }

    pub fn contains(&self, tag: Uuid) -> bool {
        lock(&self.ptys).contains_key(&tag)
    }

    pub fn attach(&self, tag: Uuid) -> Result<Attachment, PtyError> {
        let pty = self.get(tag)?;
        let out = lock(&pty.output);
        Ok(Attachment {
            backlog: out.ring.snapshot(),
            live: out.tx.subscribe(),
        })
    }

    /// 입력을 그대로 쓴다. 블로킹이므로 비동기 코드에서는 blocking 스레드에서 부른다.
    pub fn write(&self, tag: Uuid, data: &[u8]) -> Result<(), PtyError> {
        let pty = self.get(tag)?;
        let mut io = lock(&pty.io);
        let io = io.as_mut().ok_or(PtyError::Exited)?;
        io.writer
            .write_all(data)
            .and_then(|()| io.writer.flush())
            .map_err(|e| PtyError::Io(e.to_string()))
    }

    pub fn resize(&self, tag: Uuid, cols: u16, rows: u16) -> Result<(), PtyError> {
        let pty = self.get(tag)?;
        let io = lock(&pty.io);
        let io = io.as_ref().ok_or(PtyError::Exited)?;
        io.master
            .resize(PtySize {
                rows,
                cols,
                pixel_width: 0,
                pixel_height: 0,
            })
            .map_err(|e| PtyError::Io(e.to_string()))
    }

    /// 프로세스를 죽인다. 이미 끝났으면 아무 일도 하지 않는다.
    pub fn kill(&self, tag: Uuid) -> Result<(), PtyError> {
        let pty = self.get(tag)?;
        if lock(&pty.io).is_none() {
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
            // 브라우저가 붙기 전에도 프로세스가 시작되도록 서버가 답한다 (DESIGN.md 4.5).
            if let Some(io) = lock(&pty.io).as_mut() {
                let _ = io
                    .writer
                    .write_all(CONPTY_DSR_REPLY)
                    .and_then(|()| io.writer.flush());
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
