//! 자식 프로세스 만들기 (DESIGN.md 7.2 "자식 프로세스 창").
//!
//! 앱이 띄운 서버는 콘솔이 없다(`DETACHED_PROCESS`). 콘솔 없는 프로세스가 `git.exe`·`cmd.exe` 같은
//! 콘솔 프로그램을 그냥 실행하면 Windows가 새 콘솔 창을 만들어 잠깐 보였다 사라진다.
//! 그래서 자식 프로세스는 `Command::new` 대신 항상 [`command`]로 만든다.
//! claude PTY는 `portable_pty`(ConPTY)로 띄우므로 해당 없다.

use std::ffi::{OsStr, OsString};
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};
use std::sync::mpsc;
use std::time::{Duration, Instant};

/// Windows `CREATE_NO_WINDOW`: 콘솔 프로그램을 창 없는 콘솔에 붙여 실행한다.
#[cfg(windows)]
pub const CREATE_NO_WINDOW: u32 = 0x0800_0000;

/// [`command`]가 거는 프로세스 생성 플래그. Windows가 아니면 0.
pub fn creation_flags() -> u32 {
    #[cfg(windows)]
    {
        CREATE_NO_WINDOW
    }
    #[cfg(not(windows))]
    {
        0
    }
}

/// `Command::new(program)`과 같되 Windows에서는 콘솔 창을 띄우지 않고, macOS에서는 [`search_path`]를 `PATH`로 준다.
pub fn command(program: impl AsRef<OsStr>) -> Command {
    #[allow(unused_mut)]
    let mut cmd = Command::new(program);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(creation_flags());
    }
    #[cfg(target_os = "macos")]
    if let Some(path) = search_path() {
        // 자식의 PATH를 바꾸면 프로그램도 그 PATH에서 찾는다(`gh` 등).
        cmd.env("PATH", path);
    }
    cmd
}

/// 프로그램을 찾고 자식에게 줄 `PATH` (DESIGN.md 4.5).
/// macOS에서 Finder·Dock으로 띄운 앱과 그 앱이 띄운 서버는 launchd의 짧은 `PATH`
/// (`/usr/bin:/bin:/usr/sbin:/sbin`)만 받아 `claude`·`gh`를 못 찾는다. 그래서 로그인 셸의 `PATH`를 한 번
/// 물어(3초 제한) 앞에 두고, 지금 `PATH`와 흔한 설치 폴더를 뒤에 붙인다. 다른 OS는 환경의 `PATH` 그대로.
pub fn search_path() -> Option<OsString> {
    #[cfg(target_os = "macos")]
    {
        static PATH: std::sync::OnceLock<Option<OsString>> = std::sync::OnceLock::new();
        PATH.get_or_init(mac::resolve).clone()
    }
    #[cfg(not(target_os = "macos"))]
    {
        std::env::var_os("PATH")
    }
}

#[cfg(target_os = "macos")]
mod mac {
    use std::ffi::OsString;
    use std::path::PathBuf;
    use std::process::Command;
    use std::time::Duration;

    pub fn resolve() -> Option<OsString> {
        let home = std::env::var_os("HOME").map(PathBuf::from);
        let login = login_shell_path();
        let current = std::env::var_os("PATH");
        super::merge_paths(
            &[login.as_deref(), current.as_deref()],
            &super::extra_dirs(home.as_deref()),
        )
    }

    /// 사용자 로그인 셸(`$SHELL`, 없으면 zsh)에 `-ilc`로 환경을 물어 `PATH`만 꺼낸다. `.zshrc`의 설정(nvm 등)도
    /// 들어온다. 셸이 출력을 더 내도 표시 사이만 읽는다. fish도 `env`는 `:`로 이은 값을 낸다.
    /// [`super::command`]는 이 함수를 다시 부르므로 쓰지 않는다.
    fn login_shell_path() -> Option<OsString> {
        let shell = std::env::var_os("SHELL")
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "/bin/zsh".into());
        let script = format!("echo {MARK}; /usr/bin/env; echo {MARK}");
        let mut cmd = Command::new(shell);
        cmd.args(["-ilc", &script]);
        let out = super::output_with_timeout(&mut cmd, Duration::from_secs(3)).ok()?;
        super::path_from_env_dump(&String::from_utf8_lossy(&out.stdout), MARK).map(OsString::from)
    }

    const MARK: &str = "__PITWALL_ENV__";
}

/// `<mark>`와 `<mark>` 사이 `env` 출력에서 `PATH=` 줄의 값. 없거나 비면 None.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
fn path_from_env_dump(out: &str, mark: &str) -> Option<String> {
    let mut parts = out.split(mark);
    parts.next()?;
    let body = parts.next()?;
    parts.next()?;
    body.lines()
        .find_map(|l| l.strip_prefix("PATH="))
        .map(str::trim)
        .filter(|p| !p.is_empty())
        .map(str::to_owned)
}

/// macOS에서 `claude`·`gh`가 흔히 설치되는 폴더 (네이티브 설치, Homebrew, npm·bun·volta 전역).
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
fn extra_dirs(home: Option<&Path>) -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    if let Some(h) = home {
        dirs.push(h.join(".local").join("bin"));
        dirs.push(h.join(".claude").join("local"));
    }
    dirs.push(PathBuf::from("/opt/homebrew/bin"));
    dirs.push(PathBuf::from("/usr/local/bin"));
    if let Some(h) = home {
        for d in [".npm-global/bin", ".bun/bin", ".volta/bin"] {
            dirs.push(h.join(d));
        }
    }
    dirs
}

/// 앞에서부터 `PATH` 목록들과 `extra`를 잇고, 빈 항목과 겹친 항목을 뺀다. 남는 게 없으면 None.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
fn merge_paths(lists: &[Option<&OsStr>], extra: &[PathBuf]) -> Option<OsString> {
    let mut seen = std::collections::HashSet::new();
    let dirs: Vec<PathBuf> = lists
        .iter()
        .flatten()
        .flat_map(|l| std::env::split_paths(l).collect::<Vec<_>>())
        .chain(extra.iter().cloned())
        .filter(|d| !d.as_os_str().is_empty() && seen.insert(d.clone()))
        .collect();
    if dirs.is_empty() {
        return None;
    }
    std::env::join_paths(dirs).ok()
}

/// 끝나기를 기다리며 상태를 다시 보는 간격.
const POLL_EVERY: Duration = Duration::from_millis(20);

/// `cmd.output()`과 같되 `timeout`이 지나면 프로세스를 죽이고 `TimedOut` 오류를 돌려준다.
/// 멈춘 git(네트워크 드라이브, 끝나지 않는 hook)이 blocking 스레드를 영영 잡지 않게 한다.
/// stdout/stderr는 따로 스레드에서 읽는다(파이프가 차서 서로 기다리는 일이 없게).
/// 죽인 프로세스의 손자가 파이프를 쥐고 있어도 기다리지 않는다(읽는 스레드는 그냥 놓아 둔다).
/// 시간이 지나면 그 아래 프로세스까지 끝낸다([`Tree`], 멈춘 네트워크 git의 ssh·git-remote-https).
pub fn output_with_timeout(cmd: &mut Command, timeout: Duration) -> io::Result<Output> {
    output_with_timeout_input(cmd, timeout, None)
}

/// [`output_with_timeout`]에 stdin으로 `input`을 넣는다(따로 스레드에서 쓰고 닫는다).
/// 커밋 메시지·PR 본문처럼 명령줄에 싣지 않을 값에 쓴다.
pub fn output_with_timeout_input(
    cmd: &mut Command,
    timeout: Duration,
    input: Option<Vec<u8>>,
) -> io::Result<Output> {
    let deadline = Instant::now() + timeout;
    Tree::prepare(cmd);
    let mut child = cmd
        .stdin(if input.is_some() {
            Stdio::piped()
        } else {
            Stdio::null()
        })
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    let tree = Tree::attach(&child);
    if let (Some(bytes), Some(mut stdin)) = (input, child.stdin.take()) {
        std::thread::spawn(move || {
            use std::io::Write;
            let _ = stdin.write_all(&bytes);
        });
    }
    let read_all = |pipe: Option<Box<dyn Read + Send>>| {
        let (tx, rx) = mpsc::channel();
        if let Some(mut pipe) = pipe {
            std::thread::spawn(move || {
                let mut buf = Vec::new();
                let _ = pipe.read_to_end(&mut buf);
                let _ = tx.send(buf);
            });
        } else {
            let _ = tx.send(Vec::new());
        }
        rx
    };
    let stdout = read_all(
        child
            .stdout
            .take()
            .map(|p| Box::new(p) as Box<dyn Read + Send>),
    );
    let stderr = read_all(
        child
            .stderr
            .take()
            .map(|p| Box::new(p) as Box<dyn Read + Send>),
    );
    let timed_out = || io::Error::new(io::ErrorKind::TimedOut, "command timed out");
    let status = loop {
        if let Some(status) = child.try_wait()? {
            break status;
        }
        let now = Instant::now();
        if now >= deadline {
            tree.kill(&mut child);
            return Err(timed_out());
        }
        std::thread::sleep(POLL_EVERY.min(deadline - now));
    };
    // 끝났어도 손자 프로세스가 파이프를 쥐고 있을 수 있다. 남은 시간만 기다린다.
    let collect = |rx: mpsc::Receiver<Vec<u8>>| {
        rx.recv_timeout(deadline.saturating_duration_since(Instant::now()))
            .map_err(|_| timed_out())
    };
    Ok(Output {
        status,
        stdout: collect(stdout)?,
        stderr: collect(stderr)?,
    })
}

/// 직접 띄운 프로세스와 그 아래 프로세스. 시간이 지났을 때만 함께 끝낸다([`Tree::kill`]).
/// 제때 끝나면 아무것도 끝내지 않는다: git이 뒤에 남기는 작업(`gc --auto` 등)은 그대로 둔다.
/// Windows는 Job(`BREAKAWAY_OK`만)에 넣었다가 끝낼 때 `KILL_ON_JOB_CLOSE`를 켜고 닫는다. 띄운 뒤에 넣으므로
/// 그 사이 만든 손자는 빠질 수 있고, Job에 못 넣으면 직접 자식만 끝낸다. unix는 새 프로세스 그룹째 끝낸다.
struct Tree {
    #[cfg(windows)]
    job: Option<win32job::Job>,
}

impl Tree {
    /// 띄우기 전에: unix는 새 프로세스 그룹으로 띄운다.
    fn prepare(cmd: &mut Command) {
        #[cfg(unix)]
        {
            use std::os::unix::process::CommandExt;
            cmd.process_group(0);
        }
        #[cfg(not(unix))]
        let _ = cmd;
    }

    fn attach(child: &std::process::Child) -> Self {
        #[cfg(windows)]
        {
            use std::os::windows::io::AsRawHandle;
            let mut info = win32job::ExtendedLimitInfo::new();
            info.limit_breakaway_ok();
            let job = win32job::Job::create_with_limit_info(&info)
                .ok()
                .filter(|job| job.assign_process(child.as_raw_handle() as isize).is_ok());
            Tree { job }
        }
        #[cfg(not(windows))]
        {
            let _ = child;
            Tree {}
        }
    }

    /// 직접 자식과 그 아래를 끝내고 직접 자식을 거둔다.
    fn kill(self, child: &mut std::process::Child) {
        #[cfg(windows)]
        if let Some(job) = self.job {
            let mut info = win32job::ExtendedLimitInfo::new();
            info.limit_breakaway_ok().limit_kill_on_job_close();
            let _ = job.set_extended_limit_info(&info);
            drop(job);
        }
        #[cfg(unix)]
        {
            let _ = command("kill")
                .args(["-KILL", "--", &format!("-{}", child.id())])
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .status();
        }
        let _ = child.kill();
        let _ = child.wait();
    }
}

/// stdin에 `input`을 쓰고 열어 둔 채, stdout에서 `done`이 참인 줄이 나올 때까지 읽는다. 그 줄을 돌려주고
/// 프로세스 트리째 끝낸다. 대화형 서버(`codex app-server`)처럼 stdin이 닫히면 답하기 전에 끝나는 프로그램에 쓴다.
/// 시간이 지나거나, 출력이 끝나거나, 읽은 양이 `max_bytes`를 넘으면 None. stderr는 버린다.
pub fn read_line_until(
    cmd: &mut Command,
    input: &[u8],
    timeout: Duration,
    max_bytes: usize,
    done: impl Fn(&str) -> bool,
) -> Option<String> {
    use std::io::{BufRead, Write};
    let deadline = Instant::now() + timeout;
    Tree::prepare(cmd);
    let mut child = cmd
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let tree = Tree::attach(&child);
    // stdin은 이 함수가 끝날 때까지 쥐고 있는다(닫으면 상대가 끝난다).
    let mut stdin = child.stdin.take();
    let wrote = stdin
        .as_mut()
        .is_some_and(|s| s.write_all(input).and_then(|_| s.flush()).is_ok());
    let (tx, rx) = mpsc::channel::<String>();
    if let Some(out) = child.stdout.take() {
        std::thread::spawn(move || {
            let mut reader = io::BufReader::new(out);
            let mut total = 0usize;
            let mut buf = Vec::new();
            loop {
                buf.clear();
                match reader.read_until(b'\n', &mut buf) {
                    Ok(0) | Err(_) => break,
                    Ok(n) => total += n,
                }
                if total > max_bytes {
                    break;
                }
                if tx.send(String::from_utf8_lossy(&buf).into_owned()).is_err() {
                    break;
                }
            }
        });
    }
    let mut found = None;
    if wrote {
        loop {
            let left = deadline.saturating_duration_since(Instant::now());
            match rx.recv_timeout(left) {
                Ok(line) if done(&line) => {
                    found = Some(line);
                    break;
                }
                Ok(_) => {}
                Err(_) => break,
            }
        }
    }
    drop(stdin);
    tree.kill(&mut child);
    found
}

/// 출력은 버리고 끝날 때까지 기다린다. `timeout`이 지나면 None. Windows는 Job(`KILL_ON_JOB_CLOSE`)에 넣어
/// 끝나거나 시간이 지나면 그 아래 프로세스까지 끝낸다(node가 띄운 codex.exe 등). Job에 못 넣으면 직접 자식만.
pub fn status_with_timeout_tree(
    cmd: &mut Command,
    timeout: Duration,
) -> Option<std::process::ExitStatus> {
    let deadline = Instant::now() + timeout;
    let mut child = cmd
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    #[cfg(windows)]
    let _job = {
        use std::os::windows::io::AsRawHandle;
        let mut info = win32job::ExtendedLimitInfo::new();
        info.limit_kill_on_job_close();
        win32job::Job::create_with_limit_info(&info)
            .ok()
            .filter(|job| job.assign_process(child.as_raw_handle() as isize).is_ok())
    };
    loop {
        match child.try_wait() {
            Ok(Some(status)) => return Some(status),
            Ok(None) => {}
            Err(_) => break,
        }
        let now = Instant::now();
        if now >= deadline {
            break;
        }
        std::thread::sleep(POLL_EVERY.min(deadline - now));
    }
    let _ = child.kill();
    let _ = child.wait();
    None
}

/// 프로세스 id → 부모 id. 읽지 못하면 빈 표. Windows는 Toolhelp 스냅숏, 그 밖은 `ps -A -o pid=,ppid=`.
pub fn parent_map() -> std::collections::HashMap<u32, u32> {
    #[cfg(windows)]
    {
        crate::job_tree::parents()
    }
    #[cfg(not(windows))]
    {
        let mut cmd = command("ps");
        cmd.args(["-A", "-o", "pid=,ppid="]);
        let Ok(out) = output_with_timeout(&mut cmd, Duration::from_secs(5)) else {
            return Default::default();
        };
        parse_ps_parents(&String::from_utf8_lossy(&out.stdout))
    }
}

/// 이 서버(`127.0.0.1:<server_port>`)로 붙은 루프백 연결 중 상대 포트가 `peer_port`인 것을 연 프로세스 id
/// (DESIGN.md 7장 12). TCP 표를 못 읽거나 없으면 None. Windows만 본다(그 밖은 늘 None = 세션 밖).
#[cfg(windows)]
pub fn loopback_peer_pid(peer_port: u16, server_port: u16) -> Option<u32> {
    use netstat_esr::{AddressFamilyFlags, ProtocolFlags, ProtocolSocketInfo};
    let sockets =
        netstat_esr::get_sockets_info(AddressFamilyFlags::IPV4, ProtocolFlags::TCP).ok()?;
    sockets.iter().find_map(|s| match &s.protocol_socket_info {
        ProtocolSocketInfo::Tcp(t)
            if t.local_port == peer_port
                && t.remote_port == server_port
                && t.local_addr.is_loopback() =>
        {
            // 닫히는 중(TIME_WAIT)인 연결은 주인이 0이다: 모름.
            s.associated_pids.first().copied().filter(|pid| *pid != 0)
        }
        _ => None,
    })
}

/// Windows 밖은 아직 판정하지 않는다(macOS에서 netstat-esr가 연결을 찾지 못함, Linux는 빌드 안 됨).
#[cfg(not(windows))]
pub fn loopback_peer_pid(_peer_port: u16, _server_port: u16) -> Option<u32> {
    None
}

/// 프로세스를 만든 시각(비교용 값). Windows는 `GetProcessTimes`의 만든 시각, 열 수 없으면 None.
/// 그 밖은 부모가 끝나면 init이 새 부모가 되어(ppid가 바뀜) 비교할 필요가 없으므로 늘 `Some(0)`.
pub fn birth_time(pid: u32) -> Option<u64> {
    #[cfg(windows)]
    {
        use winsafe::{self as w, co};
        let process =
            w::HPROCESS::OpenProcess(co::PROCESS::QUERY_LIMITED_INFORMATION, false, pid).ok()?;
        let (created, ..) = process.GetProcessTimes().ok()?;
        Some(((created.dwHighDateTime as u64) << 32) | created.dwLowDateTime as u64)
    }
    #[cfg(not(windows))]
    {
        let _ = pid;
        Some(0)
    }
}

/// `ps -o pid=,ppid=` 출력(줄마다 두 숫자)을 표로. 숫자가 아닌 줄은 건너뛴다.
#[cfg_attr(windows, allow(dead_code))]
fn parse_ps_parents(text: &str) -> std::collections::HashMap<u32, u32> {
    text.lines()
        .filter_map(|l| {
            let mut it = l.split_whitespace();
            Some((it.next()?.parse().ok()?, it.next()?.parse().ok()?))
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 같은 프로세스가 연 루프백 연결의 주인은 이 프로세스다. 없는 연결은 None.
    #[cfg(windows)]
    #[test]
    fn loopback_peer_pid_finds_this_process() {
        let server = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let server_port = server.local_addr().unwrap().port();
        let client = std::net::TcpStream::connect(("127.0.0.1", server_port)).unwrap();
        let _accepted = server.accept().unwrap();
        let peer_port = client.local_addr().unwrap().port();
        assert_eq!(
            loopback_peer_pid(peer_port, server_port),
            Some(std::process::id())
        );
        assert_eq!(
            loopback_peer_pid(peer_port, server_port.wrapping_add(1)),
            None
        );
    }

    /// 시간이 지나면 손자 프로세스까지 끝낸다 (`codex delete`: node → codex.exe).
    #[cfg(windows)]
    #[test]
    fn status_with_timeout_tree_kills_grandchildren() {
        let mut ok = command("cmd");
        ok.args(["/c", "exit 0"]);
        assert!(
            status_with_timeout_tree(&mut ok, Duration::from_secs(10)).is_some_and(|s| s.success())
        );

        let mut slow = command("cmd");
        slow.args(["/c", "ping -n 37 127.0.0.1 > nul"]);
        let t = Instant::now();
        assert!(status_with_timeout_tree(&mut slow, Duration::from_millis(800)).is_none());
        assert!(t.elapsed() < Duration::from_secs(5));
        std::thread::sleep(Duration::from_millis(500));
        let out = command("powershell")
            .args([
                "-NoProfile",
                "-Command",
                "@(Get-CimInstance Win32_Process -Filter \"Name='PING.EXE'\" | Where-Object { $_.CommandLine -like '*-n 37 *' }).Count",
            ])
            .output()
            .unwrap();
        assert_eq!(
            String::from_utf8_lossy(&out.stdout).trim(),
            "0",
            "ping이 남았다"
        );
    }

    /// stdin을 열어 둔 채 원하는 줄을 받으면 그 줄을 돌려주고, 아직 도는 프로세스(손자 포함)를 끝낸다.
    #[test]
    fn read_line_until_returns_the_line_and_ends_the_tree() {
        #[cfg(windows)]
        let mut cmd = {
            let mut c = command("cmd");
            c.args([
                "/v:on",
                "/c",
                "set /p x=& echo noise& echo got!x!& ping -n 43 127.0.0.1 > nul",
            ]);
            c
        };
        #[cfg(not(windows))]
        let mut cmd = {
            let mut c = command("sh");
            c.args(["-c", "read x; echo noise; echo \"got$x\"; sleep 39"]);
            c
        };
        let t = Instant::now();
        let line = read_line_until(&mut cmd, b"HELLO\n", Duration::from_secs(20), 4096, |l| {
            l.starts_with("got")
        });
        assert_eq!(line.as_deref().map(str::trim), Some("gotHELLO"));
        assert!(t.elapsed() < Duration::from_secs(10));
        #[cfg(windows)]
        {
            std::thread::sleep(Duration::from_millis(500));
            assert_eq!(pings(43), "0", "ping이 남았다");
        }
    }

    /// 원하는 줄이 오지 않으면 시간이 지나 None.
    #[test]
    fn read_line_until_gives_up_after_timeout() {
        #[cfg(windows)]
        let mut cmd = {
            let mut c = command("cmd");
            c.args(["/c", "echo noise& ping -n 44 127.0.0.1 > nul"]);
            c
        };
        #[cfg(not(windows))]
        let mut cmd = {
            let mut c = command("sh");
            c.args(["-c", "echo noise; sleep 40"]);
            c
        };
        let t = Instant::now();
        let line = read_line_until(&mut cmd, b"", Duration::from_millis(800), 4096, |l| {
            l.starts_with("got")
        });
        assert_eq!(line, None);
        assert!(t.elapsed() < Duration::from_secs(5));
    }

    /// `-n <n>`으로 띄운 ping 수 (Windows). 다른 시험과 겹치지 않게 시험마다 다른 n을 쓴다.
    #[cfg(windows)]
    fn pings(n: u32) -> String {
        let out = command("powershell")
            .args([
                "-NoProfile",
                "-Command",
                &format!(
                    "@(Get-CimInstance Win32_Process -Filter \"Name='PING.EXE'\" | Where-Object {{ $_.CommandLine -like '*-n {n} *' }}).Count"
                ),
            ])
            .output()
            .unwrap();
        String::from_utf8_lossy(&out.stdout).trim().to_owned()
    }

    /// 멈춘 git이 띄운 ssh·git-remote-https처럼, 시간이 지나면 직접 자식 아래 프로세스까지 끝낸다.
    #[cfg(windows)]
    #[test]
    fn output_with_timeout_kills_grandchildren() {
        let mut slow = command("cmd");
        slow.args(["/c", "ping -n 38 127.0.0.1"]);
        let t = Instant::now();
        let err = output_with_timeout(&mut slow, Duration::from_millis(800)).unwrap_err();
        assert_eq!(err.kind(), io::ErrorKind::TimedOut);
        assert!(t.elapsed() < Duration::from_secs(5));
        std::thread::sleep(Duration::from_millis(500));
        assert_eq!(pings(38), "0", "ping이 남았다");
    }

    /// 제때 끝나면 뒤에 남긴 프로세스(git `gc --auto` 등)는 건드리지 않는다.
    #[cfg(windows)]
    #[test]
    fn output_with_timeout_leaves_background_work_on_success() {
        // 파이프를 물려받지 않는 배경 작업(창 없이)을 남기고 끝난다.
        let mut quick = command("powershell");
        quick.args([
            "-NoProfile",
            "-Command",
            "Start-Process -WindowStyle Hidden ping -ArgumentList '-n','39','127.0.0.1'",
        ]);
        let out = output_with_timeout(&mut quick, Duration::from_secs(10)).unwrap();
        assert!(out.status.success());
        std::thread::sleep(Duration::from_millis(500));
        let left = pings(39);
        let _ = command("powershell")
            .args([
                "-NoProfile",
                "-Command",
                "Get-CimInstance Win32_Process -Filter \"Name='PING.EXE'\" | Where-Object { $_.CommandLine -like '*-n 39 *' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }",
            ])
            .output();
        assert_eq!(left, "1", "뒤에 남긴 ping까지 끝냈다");
    }

    /// unix도 시간이 지나면 프로세스 그룹째 끝낸다.
    #[cfg(unix)]
    #[test]
    fn output_with_timeout_kills_process_group() {
        let mut slow = command("sh");
        slow.args(["-c", "sleep 38 & sleep 38; wait"]);
        let err = output_with_timeout(&mut slow, Duration::from_millis(500)).unwrap_err();
        assert_eq!(err.kind(), io::ErrorKind::TimedOut);
        std::thread::sleep(Duration::from_millis(300));
        let left = command("pgrep").args(["-f", "sleep 38"]).output().unwrap();
        assert!(
            String::from_utf8_lossy(&left.stdout).trim().is_empty(),
            "sleep이 남았다"
        );
    }

    #[test]
    fn ps_parents_skip_bad_lines() {
        let m = parse_ps_parents(
            "    1     0
  412   1
PID PPID
 9
",
        );
        assert_eq!(m.len(), 2);
        assert_eq!(m[&412], 1);
    }

    /// 부모는 이 프로세스보다 먼저 태어났다.
    #[test]
    fn parent_is_born_before_this_process() {
        let me = std::process::id();
        let parent = parent_map()[&me];
        assert!(birth_time(parent).unwrap() <= birth_time(me).unwrap());
    }

    /// 이 테스트 프로세스의 부모가 표에 있다(모든 플랫폼에서 읽힌다).
    #[test]
    fn parent_map_knows_this_process() {
        assert!(parent_map().contains_key(&std::process::id()));
    }

    /// 로그인 셸 출력에 다른 글(인사말·프롬프트)이 섞여도 표시 사이 `PATH=` 줄만 읽는다.
    #[test]
    fn path_is_read_between_marks_only() {
        let out = "Welcome!\nPATH=/wrong\n__M__\nHOME=/Users/me\nPATH=/opt/homebrew/bin:/usr/bin\n__M__\nbye\n";
        assert_eq!(
            path_from_env_dump(out, "__M__").as_deref(),
            Some("/opt/homebrew/bin:/usr/bin")
        );
        assert_eq!(path_from_env_dump("PATH=/x\n", "__M__"), None, "표시 없음");
        assert_eq!(
            path_from_env_dump("__M__\nPATH=/x\n", "__M__"),
            None,
            "끝 표시 없음"
        );
        assert_eq!(
            path_from_env_dump("__M__\nPATH=\n__M__", "__M__"),
            None,
            "빈 값"
        );
    }

    /// 로그인 셸 → 지금 PATH → 흔한 폴더 순서, 겹친 것과 빈 것은 뺀다.
    #[test]
    fn paths_merge_in_order_without_duplicates() {
        let a = std::env::join_paths([Path::new("/a"), Path::new("/b")]).unwrap();
        let b = std::env::join_paths([Path::new("/b"), Path::new("/c")]).unwrap();
        let merged = merge_paths(
            &[Some(&a), None, Some(&b)],
            &[PathBuf::from("/a"), PathBuf::from("/d")],
        )
        .unwrap();
        let dirs: Vec<PathBuf> = std::env::split_paths(&merged).collect();
        assert_eq!(dirs, ["/a", "/b", "/c", "/d"].map(PathBuf::from).to_vec());
        assert_eq!(merge_paths(&[None], &[]), None);
    }

    #[test]
    fn extra_dirs_include_native_installer_and_homebrew() {
        let dirs = extra_dirs(Some(Path::new("/Users/me")));
        assert!(dirs.contains(&Path::new("/Users/me").join(".local").join("bin")));
        assert!(dirs.contains(&PathBuf::from("/opt/homebrew/bin")));
        assert!(!extra_dirs(None).is_empty());
    }

    #[cfg(windows)]
    #[test]
    fn windows_children_get_create_no_window() {
        assert_eq!(creation_flags(), 0x0800_0000);
        assert_eq!(creation_flags() & CREATE_NO_WINDOW, CREATE_NO_WINDOW);
    }

    #[cfg(not(windows))]
    #[test]
    fn other_platforms_add_no_flags() {
        assert_eq!(creation_flags(), 0);
    }

    /// 창이 없어도 출력은 그대로 받는다 (git 출력 파싱이 이것에 기댄다).
    #[test]
    fn command_still_captures_output() {
        #[cfg(windows)]
        let out = command("cmd")
            .args(["/C", "echo pitwall"])
            .output()
            .unwrap();
        #[cfg(not(windows))]
        let out = command("sh").args(["-c", "echo pitwall"]).output().unwrap();
        assert!(out.status.success());
        assert_eq!(String::from_utf8_lossy(&out.stdout).trim(), "pitwall");
    }

    #[test]
    fn output_with_timeout_returns_output_of_fast_command() {
        #[cfg(windows)]
        let mut cmd = command("cmd");
        #[cfg(windows)]
        cmd.args(["/C", "echo pitwall& echo oops 1>&2"]);
        #[cfg(not(windows))]
        let mut cmd = command("sh");
        #[cfg(not(windows))]
        cmd.args(["-c", "echo pitwall; echo oops 1>&2"]);
        let out = output_with_timeout(&mut cmd, Duration::from_secs(30)).unwrap();
        assert!(out.status.success());
        assert_eq!(String::from_utf8_lossy(&out.stdout).trim(), "pitwall");
        assert_eq!(String::from_utf8_lossy(&out.stderr).trim(), "oops");
    }

    /// 멈춘 명령은 시간이 다 되면 죽이고 TimedOut. 끝날 때까지 기다리지 않는다.
    #[test]
    fn output_with_timeout_kills_slow_command() {
        #[cfg(windows)]
        let mut cmd = command("ping");
        #[cfg(windows)]
        cmd.args(["-n", "30", "127.0.0.1"]);
        #[cfg(not(windows))]
        let mut cmd = command("sleep");
        #[cfg(not(windows))]
        cmd.arg("30");
        let started = Instant::now();
        let err = output_with_timeout(&mut cmd, Duration::from_millis(300)).unwrap_err();
        assert_eq!(err.kind(), io::ErrorKind::TimedOut);
        assert!(started.elapsed() < Duration::from_secs(10));
    }
}
