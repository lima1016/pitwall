//! GitHub·GitLab PR/MR과 CI (DESIGN.md 9장 M6.5-3, 7.3).
//!
//! - 세션 작업 폴더의 브랜치 상태(앞선 커밋, 푸시 여부)와 `origin` 주소는 git으로 읽는다.
//! - GitHub은 `gh`([`github`]), GitLab은 등록된 주소와 토큰([`gitlab`])으로만 묻는다.
//! - 이 모듈은 스스로 접속하지 않는다. 서버가 사용자가 탭을 열거나 누를 때만 부른다.
//! - PR 본문·로그는 로그에 남기지 않는다.

pub mod github;
pub mod gitlab;

use std::io::{Read, Write};
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use serde::Serialize;

use crate::git;

/// 로그 끝에서 남기는 줄 수와 글자 수 (DESIGN.md M6.5-3 "CI 실패 상자").
pub const LOG_LINES: usize = 80;
pub const LOG_CHARS: usize = 4000;
/// 커밋 제목을 읽는 최대 개수.
pub const MAX_COMMITS: usize = 50;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum PrState {
    Open,
    Closed,
    Merged,
}

/// PR(GitHub) 또는 MR(GitLab).
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Pr {
    /// GitHub `number`, GitLab `iid`.
    pub number: u64,
    pub title: String,
    pub state: PrState,
    pub draft: bool,
    pub url: String,
}

/// CI job 하나의 결과 분류 (`gh pr checks`의 `bucket`과 같은 이름).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Bucket {
    Pass,
    Fail,
    Pending,
    Skipping,
    Cancel,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Job {
    /// 로그를 받을 때 쓰는 id (GitHub Actions job id, GitLab job id). 로그를 못 받으면 빈 문자열.
    pub id: String,
    pub name: String,
    pub bucket: Bucket,
    pub url: Option<String>,
    pub has_log: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum ChecksState {
    /// CI 없음(체크·파이프라인 0개).
    None,
    Pending,
    Pass,
    Fail,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Checks {
    pub state: ChecksState,
    /// 실패 먼저, 그다음 진행 중, 나머지. 같은 분류 안은 받은 순서.
    pub jobs: Vec<Job>,
}

impl Checks {
    pub fn none() -> Self {
        Checks {
            state: ChecksState::None,
            jobs: Vec::new(),
        }
    }

    /// job 목록에서 전체 상태를 정하고 실패 먼저 늘어놓는다.
    pub fn from_jobs(mut jobs: Vec<Job>) -> Self {
        let state = if jobs.is_empty() {
            ChecksState::None
        } else if jobs.iter().any(|j| j.bucket == Bucket::Fail) {
            ChecksState::Fail
        } else if jobs.iter().any(|j| j.bucket == Bucket::Pending) {
            ChecksState::Pending
        } else {
            ChecksState::Pass
        };
        let rank = |b: Bucket| match b {
            Bucket::Fail => 0,
            Bucket::Pending => 1,
            _ => 2,
        };
        jobs.sort_by_key(|j| rank(j.bucket));
        Checks { state, jobs }
    }
}

/// 외부 요청·`gh` 실행 오류. 메시지에 토큰·본문을 넣지 않는다.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum ForgeError {
    #[error("gh is not installed")]
    NotInstalled,
    #[error("not signed in")]
    Unauthorized,
    #[error("cannot reach the server")]
    Unreachable,
    #[error("TLS error")]
    Tls,
    #[error("redirected")]
    Redirect,
    #[error("not found")]
    NotFound,
    #[error("timed out")]
    Timeout,
    /// 첫 줄 200자까지.
    #[error("{0}")]
    Other(String),
}

impl ForgeError {
    pub fn code(&self) -> &'static str {
        match self {
            ForgeError::NotInstalled => "not_installed",
            ForgeError::Unauthorized => "unauthorized",
            ForgeError::Unreachable => "unreachable",
            ForgeError::Tls => "tls",
            ForgeError::Redirect => "redirect",
            ForgeError::NotFound => "not_found",
            ForgeError::Timeout => "unknown_result",
            ForgeError::Other(_) => "other",
        }
    }
}

/// 첫 줄 200자.
pub(crate) fn first_line(text: &str) -> String {
    text.lines()
        .map(str::trim)
        .find(|l| !l.is_empty())
        .unwrap_or("")
        .chars()
        .take(200)
        .collect()
}

// ---- 원격 주소 ----

/// `origin` 주소에서 읽은 호스트와 저장소 경로(`owner/repo`, `group/sub/project`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Remote {
    /// 소문자 호스트. 포트는 뺀다(ssh 포트는 웹 주소와 다르다).
    pub host: String,
    pub path: String,
}

/// `https://host/owner/repo(.git)`, `git@host:owner/repo(.git)`, `ssh://[user@]host[:port]/owner/repo(.git)`.
pub fn parse_remote(url: &str) -> Option<Remote> {
    let url = url.trim();
    let (host, path) = if let Some(rest) = url
        .strip_prefix("https://")
        .or_else(|| url.strip_prefix("http://"))
        .or_else(|| url.strip_prefix("ssh://"))
    {
        let (authority, path) = rest.split_once('/')?;
        let host = authority.rsplit_once('@').map_or(authority, |(_, h)| h);
        let host = host.split_once(':').map_or(host, |(h, _)| h);
        (host, path)
    } else {
        // scp 모양: [user@]host:path. 윈도 경로(`C:\…`)는 호스트가 한 글자라 거른다.
        let (left, path) = url.split_once(':')?;
        let host = left.rsplit_once('@').map_or(left, |(_, h)| h);
        if host.len() < 2 || path.starts_with('\\') {
            return None;
        }
        (host, path)
    };
    let path = path.trim_matches('/');
    let path = path.strip_suffix(".git").unwrap_or(path).trim_matches('/');
    if host.is_empty() || path.is_empty() || !path.contains('/') {
        return None;
    }
    Some(Remote {
        host: host.to_ascii_lowercase(),
        path: path.to_owned(),
    })
}

/// 작업 폴더의 `origin` 주소.
pub fn origin(dir: &Path) -> Option<Remote> {
    let url = git::readonly(dir, &["remote", "get-url", "origin"]).ok()?;
    parse_remote(&url)
}

// ---- 브랜치 상태 ----

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct BranchState {
    pub branch: String,
    /// 대상 기본값: 저장소 기본 브랜치 이름(`origin/` 없이).
    pub base: String,
    /// 기본 브랜치보다 앞선 커밋 수. 브랜치가 기본 브랜치면 0.
    pub ahead: u32,
    /// `origin/<브랜치>`가 있고 그보다 앞선 커밋이 없다.
    pub pushed: bool,
    /// 앞선 커밋 제목, 오래된 것부터 (최대 [`MAX_COMMITS`]).
    pub commits: Vec<String>,
}

/// 작업 폴더의 브랜치 상태. detached HEAD거나 기본 브랜치를 모르면 None.
pub fn branch_state(dir: &Path) -> Option<BranchState> {
    let branch = git::current_branch(dir)?;
    let base_ref = git::default_base(dir)?;
    let base = base_ref
        .strip_prefix("origin/")
        .unwrap_or(&base_ref)
        .to_owned();
    if branch == base {
        return Some(BranchState {
            branch,
            base,
            ahead: 0,
            pushed: true,
            commits: Vec::new(),
        });
    }
    let range = format!("{base_ref}..HEAD");
    let ahead = git::readonly(dir, &["rev-list", "--count", &range])
        .ok()
        .and_then(|s| s.trim().parse().ok())
        .unwrap_or(0);
    let max = format!("-n{MAX_COMMITS}");
    let mut commits: Vec<String> = git::readonly(dir, &["log", &max, "--format=%s", &range])
        .map(|s| s.lines().map(str::to_owned).collect())
        .unwrap_or_default();
    commits.reverse();
    let remote = format!("refs/remotes/origin/{branch}");
    let pushed = git::readonly(dir, &["show-ref", "--verify", "--quiet", &remote]).is_ok()
        && git::readonly(
            dir,
            &["rev-list", "--count", &format!("origin/{branch}..HEAD")],
        )
        .ok()
        .is_some_and(|s| s.trim() == "0");
    Some(BranchState {
        branch,
        base,
        ahead,
        pushed,
        commits,
    })
}

// ---- 푸시 ----

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum PushError {
    /// 원격이 앞서 있다(force 하지 않는다).
    #[error("push rejected: {0}")]
    Rejected(String),
    #[error("push authentication failed: {0}")]
    Auth(String),
    #[error("push failed: {0}")]
    Failed(String),
    #[error("push timed out")]
    Timeout,
}

impl PushError {
    pub fn code(&self) -> &'static str {
        match self {
            PushError::Rejected(_) => "push_rejected",
            PushError::Auth(_) => "push_auth",
            PushError::Failed(_) => "push_failed",
            PushError::Timeout => "unknown_result",
        }
    }
}

/// 푸시 제한 시간. 자격 증명 창이 뜰 수 있어 넉넉히 둔다.
pub const PUSH_TIMEOUT: Duration = Duration::from_secs(120);

/// `git push -u origin refs/heads/<b>:refs/heads/<b>`. `--force`류는 쓰지 않는다.
/// 터미널 입력을 묻지 않게 하고(`GIT_TERMINAL_PROMPT=0`), 인증은 사용자 git 설정에 맡긴다.
pub fn push(dir: &Path, branch: &str) -> Result<(), PushError> {
    if branch.is_empty() || branch.starts_with('-') || branch.chars().any(char::is_whitespace) {
        return Err(PushError::Failed("invalid branch".into()));
    }
    let spec = format!("refs/heads/{branch}:refs/heads/{branch}");
    let mut cmd = crate::process::command("git");
    cmd.arg("-C")
        .arg(dir)
        .args(["push", "-u", "origin", &spec])
        .env("GIT_TERMINAL_PROMPT", "0");
    let out = match run(cmd, None, PUSH_TIMEOUT) {
        Ok(out) => out,
        Err(RunError::Timeout) => return Err(PushError::Timeout),
        Err(RunError::Spawn) => return Err(PushError::Failed("git not found".into())),
    };
    if out.code == Some(0) {
        return Ok(());
    }
    Err(classify_push(&out.stderr))
}

pub(crate) fn classify_push(stderr: &str) -> PushError {
    let lower = stderr.to_ascii_lowercase();
    let line = first_line(
        stderr
            .lines()
            .find(|l| {
                let l = l.trim_start();
                l.starts_with("!") || l.starts_with("error:") || l.starts_with("fatal:")
            })
            .unwrap_or(stderr),
    );
    if lower.contains("[rejected]")
        || lower.contains("non-fast-forward")
        || lower.contains("fetch first")
    {
        PushError::Rejected(line)
    } else if lower.contains("authentication failed")
        || lower.contains("could not read username")
        || lower.contains("permission denied")
        || lower.contains("403")
    {
        PushError::Auth(line)
    } else {
        PushError::Failed(line)
    }
}

// ---- 하위 프로세스 ----

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RunOut {
    pub code: Option<i32>,
    pub stdout: String,
    pub stderr: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RunError {
    Spawn,
    Timeout,
}

/// 출력 상한 (로그를 받는 `gh run view`가 가장 크다).
const MAX_OUTPUT: u64 = 1024 * 1024;

/// 명령을 실행하고 제한 시간 안에 끝나기를 기다린다. 넘으면 죽인다. stdout·stderr는 1 MiB까지.
pub(crate) fn run(
    mut cmd: Command,
    stdin: Option<&str>,
    timeout: Duration,
) -> Result<RunOut, RunError> {
    cmd.stdin(if stdin.is_some() {
        Stdio::piped()
    } else {
        Stdio::null()
    })
    .stdout(Stdio::piped())
    .stderr(Stdio::piped());
    let mut child = cmd.spawn().map_err(|_| RunError::Spawn)?;
    if let (Some(text), Some(mut pipe)) = (stdin, child.stdin.take()) {
        let text = text.to_owned();
        std::thread::spawn(move || {
            let _ = pipe.write_all(text.as_bytes());
        });
    }
    let read = |pipe: Option<Box<dyn Read + Send>>| {
        let (tx, rx) = std::sync::mpsc::channel();
        if let Some(pipe) = pipe {
            std::thread::spawn(move || {
                let mut buf = Vec::new();
                let _ = pipe.take(MAX_OUTPUT).read_to_end(&mut buf);
                let _ = tx.send(String::from_utf8_lossy(&buf).into_owned());
            });
        }
        rx
    };
    let out_rx = read(
        child
            .stdout
            .take()
            .map(|p| Box::new(p) as Box<dyn Read + Send>),
    );
    let err_rx = read(
        child
            .stderr
            .take()
            .map(|p| Box::new(p) as Box<dyn Read + Send>),
    );
    let started = Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) if started.elapsed() < timeout => {
                std::thread::sleep(Duration::from_millis(20))
            }
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(RunError::Timeout);
            }
        }
    };
    let wait = Duration::from_millis(500);
    Ok(RunOut {
        code: status.code(),
        stdout: out_rx.recv_timeout(wait).unwrap_or_default(),
        stderr: err_rx.recv_timeout(wait).unwrap_or_default(),
    })
}

// ---- 로그 ----

/// 로그 끝 [`LOG_LINES`]줄, [`LOG_CHARS`]자. ANSI 색 코드와 줄 안의 `\r` 앞부분(진행 표시)을 지운다.
pub fn log_tail(raw: &str) -> String {
    let lines: Vec<String> = raw
        .lines()
        .map(|l| strip_ansi(l.rsplit('\r').next().unwrap_or(l)))
        .collect();
    let start = lines.len().saturating_sub(LOG_LINES);
    let text = lines[start..].join("\n");
    let count = text.chars().count();
    if count <= LOG_CHARS {
        return text;
    }
    text.chars().skip(count - LOG_CHARS).collect()
}

fn strip_ansi(line: &str) -> String {
    let mut out = String::with_capacity(line.len());
    let mut chars = line.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '\u{1b}' {
            if chars.peek() == Some(&'[') {
                chars.next();
                for d in chars.by_ref() {
                    if d.is_ascii_alphabetic() {
                        break;
                    }
                }
            }
            continue;
        }
        out.push(c);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn remote_urls() {
        let r = |u: &str| parse_remote(u).map(|r| (r.host, r.path));
        let gh = Some(("github.com".to_owned(), "lima1016/pitwall".to_owned()));
        assert_eq!(r("https://github.com/lima1016/pitwall.git"), gh);
        assert_eq!(r("https://github.com/lima1016/pitwall"), gh);
        assert_eq!(r("https://user@GitHub.com/lima1016/pitwall/"), gh);
        assert_eq!(r("git@github.com:lima1016/pitwall.git"), gh);
        assert_eq!(r("ssh://git@github.com/lima1016/pitwall.git"), gh);
        assert_eq!(
            r("ssh://git@gitlab.corp.example:2222/group/sub/project.git"),
            Some(("gitlab.corp.example".into(), "group/sub/project".into()))
        );
        assert_eq!(
            r("https://gitlab.corp.example:8443/group/project.git"),
            Some(("gitlab.corp.example".into(), "group/project".into()))
        );
        // 로컬 경로·저장소 경로 없음은 모른다.
        assert_eq!(r(r"C:\git\other"), None);
        assert_eq!(r("/srv/git/repo.git"), None);
        assert_eq!(r("https://github.com/"), None);
        assert_eq!(r("https://github.com/only-owner"), None);
    }

    #[test]
    fn checks_state_and_order() {
        let job = |name: &str, bucket| Job {
            id: String::new(),
            name: name.into(),
            bucket,
            url: None,
            has_log: false,
        };
        assert_eq!(Checks::from_jobs(vec![]).state, ChecksState::None);
        let c = Checks::from_jobs(vec![
            job("a", Bucket::Pass),
            job("b", Bucket::Pending),
            job("c", Bucket::Fail),
            job("d", Bucket::Skipping),
        ]);
        assert_eq!(c.state, ChecksState::Fail);
        let names: Vec<_> = c.jobs.iter().map(|j| j.name.as_str()).collect();
        assert_eq!(names, ["c", "b", "a", "d"]);
        let c = Checks::from_jobs(vec![job("a", Bucket::Pass), job("b", Bucket::Pending)]);
        assert_eq!(c.state, ChecksState::Pending);
        let c = Checks::from_jobs(vec![job("a", Bucket::Pass), job("b", Bucket::Skipping)]);
        assert_eq!(c.state, ChecksState::Pass);
    }

    #[test]
    fn log_tail_keeps_end_without_colors() {
        let raw: String = (1..=100)
            .map(|i| format!("\u{1b}[31mline {i}\u{1b}[0m\n"))
            .collect();
        let t = log_tail(&raw);
        assert_eq!(t.lines().count(), LOG_LINES);
        assert!(t.starts_with("line 21"));
        assert!(t.ends_with("line 100"));
        assert!(!t.contains('\u{1b}'));
        // 진행 표시(\r 앞)는 지운다.
        assert_eq!(log_tail("50%\r100% done"), "100% done");
        // 글자 수 상한.
        let long = "가".repeat(LOG_CHARS + 10);
        assert_eq!(log_tail(&long).chars().count(), LOG_CHARS);
    }

    #[test]
    fn push_errors_are_classified() {
        let rejected = "To github.com:a/b.git\n ! [rejected]        x -> x (fetch first)\nerror: failed to push some refs";
        assert!(
            matches!(classify_push(rejected), PushError::Rejected(l) if l.contains("[rejected]"))
        );
        assert!(matches!(
            classify_push("fatal: Authentication failed for 'https://github.com/a/b.git/'"),
            PushError::Auth(_)
        ));
        assert!(matches!(
            classify_push(
                "remote: error: GH006: Protected branch hook declined\nerror: failed to push"
            ),
            PushError::Failed(_)
        ));
    }

    /// 임시 저장소 두 개(원격·작업)로 브랜치 상태와 푸시를 끝까지 본다.
    #[test]
    fn branch_state_and_push_against_a_local_remote() {
        let tmp = tempfile::tempdir().unwrap();
        let root = crate::paths::normalize(tmp.path());
        let g = |dir: &Path, args: &[&str]| {
            let ok = crate::process::command("git")
                .arg("-C")
                .arg(dir)
                .args([
                    "-c",
                    "user.name=t",
                    "-c",
                    "user.email=t@example.com",
                    "-c",
                    "commit.gpgsign=false",
                ])
                .args(args)
                .output()
                .unwrap();
            assert!(
                ok.status.success(),
                "git {args:?}: {}",
                String::from_utf8_lossy(&ok.stderr)
            );
        };
        let bare = root.join("remote.git");
        std::fs::create_dir_all(&bare).unwrap();
        g(&bare, &["init", "-q", "--bare", "-b", "main"]);
        let repo = root.join("app");
        std::fs::create_dir_all(&repo).unwrap();
        g(&repo, &["init", "-q", "-b", "main"]);
        g(&repo, &["commit", "-q", "--allow-empty", "-m", "init"]);
        g(&repo, &["remote", "add", "origin", bare.to_str().unwrap()]);
        g(&repo, &["push", "-q", "-u", "origin", "main"]);
        g(&repo, &["remote", "set-head", "origin", "main"]);

        let s = branch_state(&repo).unwrap();
        assert_eq!(
            (s.branch.as_str(), s.base.as_str(), s.ahead),
            ("main", "main", 0)
        );

        g(&repo, &["checkout", "-q", "-b", "issue-142-login"]);
        g(&repo, &["commit", "-q", "--allow-empty", "-m", "fix: one"]);
        g(&repo, &["commit", "-q", "--allow-empty", "-m", "test: two"]);
        let s = branch_state(&repo).unwrap();
        assert_eq!(s.ahead, 2);
        assert!(!s.pushed);
        assert_eq!(s.commits, ["fix: one", "test: two"]);

        push(&repo, "issue-142-login").unwrap();
        assert!(branch_state(&repo).unwrap().pushed);
        assert!(matches!(push(&repo, "-x"), Err(PushError::Failed(_))));
        // origin 주소가 로컬 경로면 forge를 모른다.
        assert_eq!(origin(&repo), None);
    }
}
