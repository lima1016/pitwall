//! `pitwall statusline`: owned 세션의 statusLine 명령.
//!
//! Claude Code가 상태 줄을 그릴 때 이 명령을 실행하고 stdin으로 JSON을 준다.
//! 1. 그중 `session_id`, `context_window.used_percentage`, `rate_limits`(사용 한도)만
//!    서버에 보낸다(짧은 타임아웃, 실패는 무시). 한도 칸은 서버가 숫자만 골라 쓴다.
//! 2. 사용자가 원래 쓰던 statusLine 명령이 있으면 같은 stdin으로 실행하고 그 출력을 그대로 내보낸다.
//!    `--settings`의 statusLine이 사용자 설정을 덮으므로, 이어 실행하지 않으면 사용자 상태 줄이 사라진다.
//!
//! 어떤 경우에도 Claude Code를 막지 않는다: 오류는 삼키고, 출력이 없으면 상태 줄이 빌 뿐이다.

use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::time::{Duration, Instant};

use serde_json::Value;

use crate::TAG_HEADER;
use crate::runtime::{self, Runtime};

/// stdin 최대 크기. statusLine 입력은 작다.
const MAX_INPUT: u64 = 1024 * 1024;
/// 서버 전송 타임아웃. 상태 줄을 늦추지 않게 짧게.
const SEND_TIMEOUT: Duration = Duration::from_millis(300);
/// 사용자 statusLine 실행 한도. 넘으면 끊고 아무것도 내보내지 않는다.
pub const CHAIN_TIMEOUT: Duration = Duration::from_secs(5);
/// 사용자 statusLine 출력 최대 크기.
const MAX_OUTPUT: usize = 64 * 1024;

/// statusLine 입력에서 쓰는 것만.
#[derive(Debug, Clone, PartialEq)]
pub struct Input {
    pub session_id: String,
    /// 0~100. 아직 모르면 None (문서: 세션 초기에는 `null`일 수 있다).
    pub used_percentage: Option<f64>,
    /// 사용자 statusLine을 찾을 프로젝트 폴더: `workspace.project_dir`, 없으면 `cwd`.
    pub project_dir: Option<PathBuf>,
    /// 사용 한도 객체 그대로 (DESIGN.md 4.5 "사용 한도"). 구독·게이트웨이가 아니면 없다.
    pub rate_limits: Option<Value>,
}

pub fn parse(body: &[u8]) -> Option<Input> {
    let v: Value = serde_json::from_slice(body).ok()?;
    let session_id = v.get("session_id")?.as_str()?.to_owned();
    if session_id.is_empty() {
        return None;
    }
    let used_percentage = v
        .get("context_window")
        .and_then(|c| c.get("used_percentage"))
        .and_then(Value::as_f64);
    let project_dir = v
        .get("workspace")
        .and_then(|w| w.get("project_dir"))
        .or_else(|| v.get("cwd"))
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .map(PathBuf::from);
    let rate_limits = v.get("rate_limits").filter(|r| r.is_object()).cloned();
    Some(Input {
        session_id,
        used_percentage,
        project_dir,
        rate_limits,
    })
}

/// pitwall 자신의 statusline 명령인지 (재귀 방지).
fn is_self(cmd: &str) -> bool {
    let lower = cmd.to_ascii_lowercase();
    lower.contains("pitwall") && lower.trim_end().ends_with(" statusline")
}

/// 설정 파일 하나에서 statusLine 명령. `type`이 `command`이고 비어 있지 않고 pitwall 자신이 아닐 때만.
fn command_in(file: &Path) -> Option<String> {
    let text = std::fs::read_to_string(file).ok()?;
    let v: Value = serde_json::from_str(&text).ok()?;
    let sl = v.get("statusLine")?;
    if sl.get("type").and_then(Value::as_str) != Some("command") {
        return None;
    }
    let cmd = sl.get("command")?.as_str()?.trim();
    (!cmd.is_empty() && !is_self(cmd)).then(|| cmd.to_owned())
}

/// 사용자가 원래 쓰던 statusLine 명령. Claude Code 우선순위대로
/// `<project>/.claude/settings.local.json` → `<project>/.claude/settings.json` → 사용자 설정.
pub fn user_command(project_dir: Option<&Path>, claude_home: Option<&Path>) -> Option<String> {
    let mut files = Vec::new();
    if let Some(p) = project_dir {
        files.push(p.join(".claude").join("settings.local.json"));
        files.push(p.join(".claude").join("settings.json"));
    }
    if let Some(h) = claude_home {
        files.push(h.join("settings.json"));
    }
    files.iter().find_map(|f| command_in(f))
}

/// Claude Code와 같은 셸: Windows는 Git Bash(없으면 PowerShell), 그 밖은 `sh`.
fn shell(cmd: &str) -> std::process::Command {
    if cfg!(windows) {
        match git_bash() {
            Some(bash) => {
                let mut c = pitwall_core::process::command(bash);
                c.arg("-c").arg(cmd);
                c
            }
            None => {
                let mut c = pitwall_core::process::command("powershell");
                c.args(["-NoProfile", "-NonInteractive", "-Command", cmd]);
                c
            }
        }
    } else {
        let mut c = pitwall_core::process::command("sh");
        c.arg("-c").arg(cmd);
        c
    }
}

/// Git Bash 찾기.
fn git_bash() -> Option<PathBuf> {
    git_bash_from(
        std::env::var_os("CLAUDE_CODE_GIT_BASH_PATH").map(PathBuf::from),
        &std::env::var_os("PATH").unwrap_or_default(),
    )
}

/// `CLAUDE_CODE_GIT_BASH_PATH` → PATH의 `bash.exe` 중 WSL(`System32`, `WindowsApps`)이 아닌 것 →
/// PATH의 `git.exe`가 든 Git 설치 폴더의 `bin\bash.exe`. Git 기본 설치는 PATH에 `Git\cmd`만 넣으므로
/// 마지막 단계가 없으면 WSL `bash`만 보이고 Git Bash를 놓친다.
fn git_bash_from(env: Option<PathBuf>, path: &std::ffi::OsStr) -> Option<PathBuf> {
    if let Some(p) = env.filter(|p| p.is_file()) {
        return Some(p);
    }
    let dirs: Vec<PathBuf> = std::env::split_paths(path).collect();
    let is_wsl = |p: &Path| {
        let lower = p.to_string_lossy().to_ascii_lowercase().replace('/', "\\");
        lower.contains("\\system32\\") || lower.contains("\\windowsapps\\")
    };
    if let Some(bash) = dirs
        .iter()
        .map(|d| d.join("bash.exe"))
        .find(|p| p.is_file() && !is_wsl(p))
    {
        return Some(bash);
    }
    // `Git\cmd\git.exe`, `Git\bin\git.exe`, `Git\mingw64\bin\git.exe` → `Git\bin\bash.exe`.
    dirs.iter()
        .map(|d| d.join("git.exe"))
        .filter(|g| g.is_file())
        .find_map(|g| {
            g.ancestors()
                .skip(2)
                .take(2)
                .map(|root| root.join("bin").join("bash.exe"))
                .find(|b| b.is_file())
        })
}

/// `cmd`를 셸로 실행하고 `input`을 stdin으로 준다. 정상 종료면 stdout, 아니면(실패·시간 초과) None.
pub fn run_chain(cmd: &str, input: &[u8], timeout: Duration) -> Option<Vec<u8>> {
    let mut child = shell(cmd)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let mut stdin = child.stdin.take()?;
    let data = input.to_vec();
    // 명령이 stdin을 다 읽지 않아도 막히지 않게 따로 쓴다.
    let writer = std::thread::spawn(move || {
        let _ = stdin.write_all(&data);
    });
    let mut stdout = child.stdout.take()?;
    let reader = std::thread::spawn(move || {
        let mut out = Vec::new();
        let _ = (&mut stdout).take(MAX_OUTPUT as u64).read_to_end(&mut out);
        out
    });
    let start = Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(s)) => break Some(s),
            Ok(None) if start.elapsed() < timeout => std::thread::sleep(Duration::from_millis(10)),
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                break None;
            }
        }
    };
    // 실패·시간 초과면 출력을 기다리지 않는다: 셸을 끊어도 그 자식(예: sleep)이 출력 통로를 쥐고 있을 수 있다.
    // 남은 스레드는 프로세스가 끝날 때 함께 끝난다(`pitwall statusline`은 곧 끝나는 짧은 프로세스다).
    if !status.is_some_and(|s| s.success()) {
        return None;
    }
    let _ = writer.join();
    reader.join().ok()
}

/// 서버로 보내는 클라이언트. 프록시를 쓰지 않는다 ([`runtime::loopback_config`]).
fn agent() -> ureq::Agent {
    runtime::loopback_config()
        .timeout_connect(Some(runtime::EVENT_CONNECT_TIMEOUT))
        .timeout_global(Some(SEND_TIMEOUT))
        .build()
        .into()
}

/// `POST /statusline` 본문. 한도는 있을 때만 싣는다.
fn report_body(input: &Input) -> Value {
    let mut body = serde_json::json!({
        "session_id": input.session_id,
        "used_percentage": input.used_percentage,
    });
    if let Some(limits) = &input.rate_limits {
        body["rate_limits"] = limits.clone();
    }
    body
}

/// 서버에 사용률과 사용 한도를 알린다. 실패는 무시한다.
fn report(rt: &Runtime, input: &Input, tag: Option<&str>) {
    let body = report_body(input);
    let mut req = agent()
        .post(format!("http://127.0.0.1:{}/statusline", rt.port))
        .header("Authorization", format!("Bearer {}", rt.token))
        .content_type("application/json");
    if let Some(tag) = tag {
        req = req.header(TAG_HEADER, tag);
    }
    let _ = req.send(body.to_string());
}

pub fn run() {
    let mut body = Vec::new();
    if std::io::stdin()
        .take(MAX_INPUT + 1)
        .read_to_end(&mut body)
        .is_err()
        || body.len() as u64 > MAX_INPUT
    {
        return;
    }
    let input = parse(&body);
    // 강제 종료된 서버가 남긴 파일이거나 다른 프로그램이 그 포트를 들으면 보내지 않는다 (hook과 같다).
    let rt = Runtime::read(&runtime::path()).filter(Runtime::server_trusted);
    let to_report = input.clone().zip(rt);
    let tag = std::env::var(pitwall_core::pty::SESSION_TAG_ENV)
        .ok()
        .map(|t| t.trim().to_owned())
        .filter(|t| !t.is_empty());
    let project = input.as_ref().and_then(|i| i.project_dir.clone());
    let mut stdout = std::io::stdout().lock();
    report_and_chain(
        move || {
            if let Some((input, rt)) = to_report {
                report(&rt, &input, tag.as_deref());
            }
        },
        || {
            let home = pitwall_core::paths::claude_home();
            let cmd = user_command(project.as_deref(), home.as_deref())?;
            run_chain(&cmd, &body, CHAIN_TIMEOUT)
        },
        &mut stdout,
    );
}

/// 서버 보고(`report`, 자기 타임아웃 300 ms)와 사용자 statusLine(`chain`)을 함께 돌린다.
/// 사용자 출력은 나오는 대로 쓰고, 끝내기 전에 보고를 기다린다. 걸리는 시간은 둘의 합이 아니라 큰 쪽.
fn report_and_chain(
    report: impl FnOnce() + Send + 'static,
    chain: impl FnOnce() -> Option<Vec<u8>>,
    out: &mut impl Write,
) {
    let reporter = std::thread::spawn(report);
    if let Some(bytes) = chain() {
        let _ = out.write_all(&bytes);
        let _ = out.flush();
    }
    let _ = reporter.join();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_keeps_rate_limits_for_the_report() {
        let i = parse(
            br#"{"session_id":"abc","cwd":"/w",
                 "rate_limits":{"five_hour":{"used_percentage":72,"resets_at":1800000000}}}"#,
        )
        .unwrap();
        let body = report_body(&i);
        assert_eq!(body["rate_limits"]["five_hour"]["used_percentage"], 72);
        // 없으면 키를 싣지 않는다. 객체가 아니면 버린다.
        let i = parse(br#"{"session_id":"abc","rate_limits":"x"}"#).unwrap();
        assert_eq!(i.rate_limits, None);
        assert!(report_body(&i).get("rate_limits").is_none());
    }

    #[test]
    fn parse_reads_session_percent_and_project() {
        let i = parse(
            br#"{"session_id":"abc","cwd":"/w/sub","workspace":{"project_dir":"/w"},
                 "context_window":{"used_percentage":71.5,"context_window_size":200000}}"#,
        )
        .unwrap();
        assert_eq!(i.session_id, "abc");
        assert_eq!(i.used_percentage, Some(71.5));
        assert_eq!(i.project_dir, Some(PathBuf::from("/w")));

        // 사용률이 아직 null이거나 없으면 None, project_dir이 없으면 cwd.
        let i =
            parse(br#"{"session_id":"abc","cwd":"/w","context_window":{"used_percentage":null}}"#)
                .unwrap();
        assert_eq!(i.used_percentage, None);
        assert_eq!(i.project_dir, Some(PathBuf::from("/w")));

        assert_eq!(parse(b"not json"), None);
        assert_eq!(
            parse(br#"{"cwd":"/w"}"#),
            None,
            "session_id가 없으면 보내지 않는다"
        );
    }

    fn write(path: &Path, json: &str) {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, json).unwrap();
    }

    #[test]
    fn user_command_follows_claude_precedence_and_skips_self() {
        let dir = tempfile::tempdir().unwrap();
        let project = dir.path().join("app");
        let home = dir.path().join("claude");
        let cmd = |c: &str| format!(r#"{{"statusLine":{{"type":"command","command":"{c}"}}}}"#);

        assert_eq!(user_command(Some(&project), Some(&home)), None);
        write(&home.join("settings.json"), &cmd("user-line"));
        assert_eq!(
            user_command(Some(&project), Some(&home)).as_deref(),
            Some("user-line")
        );
        write(&project.join(".claude/settings.json"), &cmd("project-line"));
        assert_eq!(
            user_command(Some(&project), Some(&home)).as_deref(),
            Some("project-line")
        );
        write(
            &project.join(".claude/settings.local.json"),
            &cmd("local-line"),
        );
        assert_eq!(
            user_command(Some(&project), Some(&home)).as_deref(),
            Some("local-line")
        );

        // pitwall 자신과 command가 아닌 것은 건너뛰고 다음 순서로.
        write(
            &project.join(".claude/settings.local.json"),
            &cmd("\\\"C:/Users/u/.pitwall/pitwall-hook.exe\\\" statusline"),
        );
        write(
            &project.join(".claude/settings.json"),
            r#"{"statusLine":{"type":"static","command":"x"}}"#,
        );
        assert_eq!(
            user_command(Some(&project), Some(&home)).as_deref(),
            Some("user-line")
        );
        // 깨진 파일은 없는 것으로.
        write(&home.join("settings.json"), "{ broken");
        assert_eq!(user_command(Some(&project), Some(&home)), None);
    }

    /// 이 PC처럼 PATH에 `Git\cmd`와 WSL `bash`만 있어도 Git Bash를 찾는다.
    #[test]
    fn git_bash_found_from_git_install_when_only_wsl_bash_is_on_path() {
        let dir = tempfile::tempdir().unwrap();
        let touch = |p: PathBuf| {
            std::fs::create_dir_all(p.parent().unwrap()).unwrap();
            std::fs::write(&p, "").unwrap();
            p
        };
        let sys32 = dir.path().join("Windows").join("System32");
        let apps = dir.path().join("WindowsApps");
        let git = dir.path().join("Git");
        touch(sys32.join("bash.exe"));
        touch(apps.join("bash.exe"));
        touch(git.join("cmd").join("git.exe"));
        let bash = touch(git.join("bin").join("bash.exe"));
        let path = std::env::join_paths([&sys32, &apps, &git.join("cmd")]).unwrap();
        assert_eq!(git_bash_from(None, &path), Some(bash.clone()));

        // PATH에 Git Bash가 있으면 그것.
        let usr = dir.path().join("usr").join("bin");
        let other = touch(usr.join("bash.exe"));
        let path2 = std::env::join_paths([&sys32, &usr]).unwrap();
        assert_eq!(git_bash_from(None, &path2), Some(other));

        // 환경 변수가 먼저, 없는 파일이면 건너뛴다.
        let env = touch(dir.path().join("custom").join("bash.exe"));
        assert_eq!(git_bash_from(Some(env.clone()), &path), Some(env));
        assert_eq!(
            git_bash_from(Some(dir.path().join("missing.exe")), &path),
            Some(bash)
        );

        // WSL뿐이면 없음(PowerShell로 떨어진다).
        let only_wsl = std::env::join_paths([&sys32, &apps]).unwrap();
        assert_eq!(git_bash_from(None, &only_wsl), None);
    }

    #[test]
    fn agent_ignores_proxy_settings() {
        let a = agent();
        assert!(a.config().proxy().is_none());
        assert_eq!(a.config().timeouts().global, Some(SEND_TIMEOUT));
        assert_eq!(
            a.config().timeouts().connect,
            Some(runtime::EVENT_CONNECT_TIMEOUT)
        );
    }

    /// 보고와 사용자 상태 줄은 함께 돈다: 시간이 더해지지 않고 출력은 그대로다.
    #[test]
    fn report_runs_alongside_the_user_status_line() {
        let reported = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
        let flag = reported.clone();
        let start = Instant::now();
        let mut out = Vec::new();
        report_and_chain(
            move || {
                std::thread::sleep(Duration::from_millis(300));
                flag.store(true, std::sync::atomic::Ordering::SeqCst);
            },
            || {
                std::thread::sleep(Duration::from_millis(300));
                Some(b"line".to_vec())
            },
            &mut out,
        );
        assert!(
            start.elapsed() < Duration::from_millis(550),
            "{:?}",
            start.elapsed()
        );
        assert_eq!(out, b"line");
        // 끝나기 전에 보고를 기다린다.
        assert!(reported.load(std::sync::atomic::Ordering::SeqCst));

        let mut out = Vec::new();
        report_and_chain(|| {}, || None, &mut out);
        assert!(out.is_empty());
    }

    #[test]
    fn chain_passes_stdin_and_returns_stdout() {
        let out = run_chain("cat", br#"{"session_id":"abc"}"#, Duration::from_secs(10)).unwrap();
        assert_eq!(String::from_utf8_lossy(&out), r#"{"session_id":"abc"}"#);
        let out = run_chain("echo hello", b"", Duration::from_secs(10)).unwrap();
        assert_eq!(String::from_utf8_lossy(&out).trim(), "hello");
    }

    #[test]
    fn chain_failure_or_timeout_gives_nothing() {
        assert_eq!(run_chain("exit 3", b"", Duration::from_secs(10)), None);
        let start = Instant::now();
        assert_eq!(run_chain("sleep 10", b"", Duration::from_millis(300)), None);
        assert!(
            start.elapsed() < Duration::from_secs(5),
            "{:?}",
            start.elapsed()
        );
    }
}
