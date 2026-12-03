//! 자식 프로세스 만들기 (DESIGN.md 7.2 "자식 프로세스 창").
//!
//! 앱이 띄운 서버는 콘솔이 없다(`DETACHED_PROCESS`). 콘솔 없는 프로세스가 `git.exe`·`cmd.exe` 같은
//! 콘솔 프로그램을 그냥 실행하면 Windows가 새 콘솔 창을 만들어 잠깐 보였다 사라진다.
//! 그래서 자식 프로세스는 `Command::new` 대신 항상 [`command`]로 만든다.
//! claude PTY는 `portable_pty`(ConPTY)로 띄우므로 해당 없다.

use std::ffi::OsStr;
use std::io::{self, Read};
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

/// `Command::new(program)`과 같되 Windows에서는 콘솔 창을 띄우지 않는다.
pub fn command(program: impl AsRef<OsStr>) -> Command {
    #[allow(unused_mut)]
    let mut cmd = Command::new(program);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(creation_flags());
    }
    cmd
}

/// 끝나기를 기다리며 상태를 다시 보는 간격.
const POLL_EVERY: Duration = Duration::from_millis(20);

/// `cmd.output()`과 같되 `timeout`이 지나면 프로세스를 죽이고 `TimedOut` 오류를 돌려준다.
/// 멈춘 git(네트워크 드라이브, 끝나지 않는 hook)이 blocking 스레드를 영영 잡지 않게 한다.
/// stdout/stderr는 따로 스레드에서 읽는다(파이프가 차서 서로 기다리는 일이 없게).
/// 죽인 프로세스의 손자가 파이프를 쥐고 있어도 기다리지 않는다(읽는 스레드는 그냥 놓아 둔다).
pub fn output_with_timeout(cmd: &mut Command, timeout: Duration) -> io::Result<Output> {
    let deadline = Instant::now() + timeout;
    let mut child = cmd
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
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
            let _ = child.kill();
            let _ = child.wait();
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

#[cfg(test)]
mod tests {
    use super::*;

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
