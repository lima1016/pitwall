//! 내보내기 (DESIGN.md M6.2-2): diff 리뷰에서 커밋·푸시·PR 만들기.
//! 사용자가 누를 때만 부른다. force·hook 건너뛰기·설정 바꾸기는 없다(푸시의 첫 `-u`만 예외).
//! 커밋 메시지·PR 본문·git 출력은 로그에 남기지 않는다.

use std::collections::BTreeSet;
use std::path::Path;
use std::process::Output;
use std::time::Duration;

use serde::Serialize;

use crate::git::{self, GitError};

/// 커밋(hook 포함)·푸시의 시간 제한.
const WRITE_TIMEOUT: Duration = Duration::from_secs(120);
/// `gh pr create`의 시간 제한.
const GH_CREATE_TIMEOUT: Duration = Duration::from_secs(30);
pub const MAX_PATHS: usize = 2_000;
pub const MAX_MESSAGE: usize = 64 * 1024;
const MAX_TITLE: usize = 1_024;
/// 실패 응답에 싣는 git·gh 출력 끝부분(글자 수).
const DETAIL_MAX: usize = 400;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Operation {
    Merge,
    Rebase,
    CherryPick,
    Revert,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ShipState {
    /// detached면 None.
    pub branch: Option<String>,
    /// 올릴 원격. 같은 이름 upstream의 원격 → `origin` → None.
    pub remote: Option<String>,
    /// `<remote>/<branch>`가 있다.
    pub pushed: bool,
    pub ahead: u32,
    pub behind: u32,
    pub operation: Option<Operation>,
    /// 충돌 파일(root 기준 `/` 경로).
    pub conflicts: Vec<String>,
    /// `origin`이 github.com.
    pub github: bool,
    /// `origin`이 연결된 GitLab 계정 주소. 계정 목록을 아는 서버가 채운다.
    pub gitlab: bool,
    /// 커밋 안 된 변경이 있는 경로(지움·옛 이름 포함, 정렬). 앱이 커밋할 파일을 고르는 목록이다.
    pub changed: Vec<String>,
    /// 올릴 커밋(새 것부터 [`MAX_COMMITS`]개).
    pub commits: Vec<ShipCommit>,
    /// HEAD 커밋 제목(PR 제목 기본값). 커밋이 없으면 None.
    pub subject: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ShipCommit {
    pub short_hash: String,
    pub subject: String,
}

/// 상태에 싣는 올릴 커밋 수.
const MAX_COMMITS: usize = 20;
const SEP: char = '\u{1f}';

fn parse_commits(out: &str) -> Vec<ShipCommit> {
    out.lines()
        .filter_map(|l| l.split_once(SEP))
        .map(|(h, s)| ShipCommit {
            short_hash: h.to_owned(),
            subject: s.to_owned(),
        })
        .collect()
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Committed {
    pub hash: String,
    pub short_hash: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Pushed {
    pub remote: String,
    pub branch: String,
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum ShipError {
    #[error("invalid request")]
    Invalid,
    #[error("path has no uncommitted change")]
    NotChanged,
    #[error("merge or rebase in progress")]
    InProgress,
    #[error("nothing to commit")]
    Nothing,
    #[error("repository is busy")]
    Busy,
    #[error("HEAD is detached")]
    Detached,
    #[error("no remote to push to")]
    NoRemote,
    #[error("remote has commits this branch does not")]
    Behind,
    #[error("authentication failed")]
    Auth,
    #[error("network error")]
    Network,
    #[error("gh is not installed")]
    NoGh,
    #[error("origin is not github.com")]
    NotGithub,
    #[error("pull request already exists")]
    Exists,
    #[error("branch is not pushed")]
    NotPushed,
    /// GitLab에 보낸 뒤 답을 못 받았다. 만들었는지 모른다. 다시 보내지 않는다.
    #[error("no answer after the request was sent")]
    UnknownResult,
    /// git·gh 출력 끝부분. 응답에만 싣고 로그에는 남기지 않는다.
    #[error("command failed")]
    Failed(String),
    #[error(transparent)]
    Git(#[from] GitError),
}

impl ShipError {
    /// API 오류 코드 (DESIGN.md 6장 `ship/*`).
    pub fn code(&self) -> &'static str {
        match self {
            ShipError::Invalid => "invalid",
            ShipError::NotChanged => "not_changed",
            ShipError::InProgress => "in_progress",
            ShipError::Nothing => "nothing",
            ShipError::Busy => "busy",
            ShipError::Detached => "detached",
            ShipError::NoRemote => "no_remote",
            ShipError::Behind => "behind",
            ShipError::Auth => "auth",
            ShipError::Network => "network",
            ShipError::NoGh => "no_gh",
            ShipError::NotGithub => "not_github",
            ShipError::Exists => "exists",
            ShipError::NotPushed => "not_pushed",
            ShipError::UnknownResult => "unknown_result",
            ShipError::Failed(_) => "failed",
            ShipError::Git(_) => "not_git",
        }
    }

    pub fn detail(&self) -> Option<&str> {
        match self {
            ShipError::Failed(d) => Some(d),
            _ => None,
        }
    }
}

// ---- 상태 ----

/// `status --porcelain=v2 --branch -z`에서 쓰는 것.
#[derive(Debug, Default, PartialEq, Eq)]
struct Status {
    head: Option<String>,
    /// 커밋 안 된 변경이 있는 경로. 지운 것·이름 바뀐 것의 옛 경로도 넣는다(커밋에 함께 들어가야 한다).
    changed: BTreeSet<String>,
    conflicts: Vec<String>,
}

fn parse_status(out: &str) -> Status {
    let mut st = Status::default();
    let mut tokens = out.split('\0');
    while let Some(t) = tokens.next() {
        if let Some(head) = t.strip_prefix("# branch.head ") {
            if head != "(detached)" && !head.is_empty() {
                st.head = Some(head.to_owned());
            }
            continue;
        }
        let fields = match t.as_bytes().first() {
            Some(b'1') => 9,
            Some(b'2') => {
                if let Some(old) = tokens.next().filter(|o| !o.is_empty()) {
                    st.changed.insert(old.to_owned());
                }
                10
            }
            Some(b'u') => 11,
            Some(b'?') => 2,
            _ => continue,
        };
        let Some(path) = t
            .splitn(fields, ' ')
            .nth(fields - 1)
            .filter(|p| !p.is_empty())
        else {
            continue;
        };
        if t.starts_with('u') {
            st.conflicts.push(path.to_owned());
        }
        st.changed.insert(path.to_owned());
    }
    st
}

fn status(root: &Path) -> Result<Status, GitError> {
    let out = git::git_readonly(
        root,
        &[
            "status",
            "--porcelain=v2",
            "--branch",
            "-z",
            "--untracked-files=all",
        ],
    )?;
    Ok(parse_status(&out))
}

/// 진행 중인 merge·rebase 등. `--git-path`가 가리키는 표시 파일이 있는지만 본다.
fn operation(root: &Path) -> Result<Option<Operation>, GitError> {
    const MARKS: [(&str, Operation); 5] = [
        ("rebase-merge", Operation::Rebase),
        ("rebase-apply", Operation::Rebase),
        ("MERGE_HEAD", Operation::Merge),
        ("CHERRY_PICK_HEAD", Operation::CherryPick),
        ("REVERT_HEAD", Operation::Revert),
    ];
    let mut args = vec!["rev-parse"];
    for (mark, _) in MARKS {
        args.extend(["--git-path", mark]);
    }
    let out = git::git_readonly(root, &args)?;
    Ok(out
        .lines()
        .zip(MARKS)
        .find(|(line, _)| {
            let p = Path::new(line.trim());
            let p = if p.is_absolute() {
                p.to_path_buf()
            } else {
                root.join(p)
            };
            p.exists()
        })
        .map(|(_, (_, op))| op))
}

/// `for-each-ref`: 이 브랜치 upstream의 원격 이름과 원격 ref. upstream이 없으면 None.
fn upstream(root: &Path, branch: &str) -> Option<(String, String)> {
    let out = git::git_readonly(
        root,
        &[
            "for-each-ref",
            "--format=%(upstream:remotename)%00%(upstream:remoteref)",
            &format!("refs/heads/{branch}"),
        ],
    )
    .ok()?;
    let (remote, rref) = out.trim_end_matches(['\r', '\n']).split_once('\0')?;
    (!remote.is_empty()).then(|| (remote.to_owned(), rref.to_owned()))
}

fn remotes(root: &Path) -> Vec<String> {
    git::git_readonly(root, &["remote"])
        .map(|o| {
            o.lines()
                .map(|l| l.trim().to_owned())
                .filter(|l| !l.is_empty())
                .collect()
        })
        .unwrap_or_default()
}

/// 올릴 원격: 같은 이름 upstream이면 그 원격, 아니면 `origin`.
/// worktree를 `origin/develop`에서 따면 upstream이 `origin/develop`이 되므로 이름이 다르면 쓰지 않는다.
fn push_remote(branch: &str, up: Option<&(String, String)>, remotes: &[String]) -> Option<String> {
    if let Some((remote, rref)) = up
        && rref.strip_prefix("refs/heads/") == Some(branch)
    {
        return Some(remote.clone());
    }
    remotes
        .iter()
        .any(|r| r == "origin")
        .then(|| "origin".to_owned())
}

fn count(root: &Path, args: &[&str]) -> Option<String> {
    git::git_readonly(root, args).ok()
}

pub fn state(root: &Path) -> Result<ShipState, GitError> {
    let (st, op, remotes) = std::thread::scope(|s| {
        let st = s.spawn(|| status(root));
        let op = s.spawn(|| operation(root));
        let remotes = s.spawn(|| remotes(root));
        (
            st.join()
                .unwrap_or_else(|_| Err(GitError("git thread panicked".into()))),
            op.join()
                .unwrap_or_else(|_| Err(GitError("git thread panicked".into()))),
            remotes.join().unwrap_or_default(),
        )
    });
    let st = st?;
    let github = remotes.iter().any(|r| r == "origin")
        && git::origin_url(root).is_some_and(|u| crate::pr::is_github_com(&u));
    let mut state = ShipState {
        branch: st.head.clone(),
        remote: None,
        pushed: false,
        ahead: 0,
        behind: 0,
        operation: op?,
        conflicts: st.conflicts,
        github,
        gitlab: false,
        changed: st.changed.into_iter().collect(),
        commits: Vec::new(),
        subject: count(root, &["log", "-1", "--format=%s"])
            .map(|s| s.trim_end_matches(['\r', '\n']).to_owned())
            .filter(|s| !s.is_empty()),
    };
    let Some(branch) = st.head else {
        return Ok(state);
    };
    let up = upstream(root, &branch);
    state.remote = push_remote(&branch, up.as_ref(), &remotes);
    let format = format!("--format=%h{SEP}%s");
    let max = format!("-n{MAX_COMMITS}");
    if let Some(remote) = &state.remote
        && let Some(out) = count(
            root,
            &[
                "rev-list",
                "--left-right",
                "--count",
                &format!("refs/remotes/{remote}/{branch}...HEAD"),
            ],
        )
    {
        let mut n = out
            .split_whitespace()
            .map(|n| n.parse::<u32>().unwrap_or(0));
        state.behind = n.next().unwrap_or(0);
        state.ahead = n.next().unwrap_or(0);
        state.pushed = true;
        if state.ahead > 0 {
            let range = format!("refs/remotes/{remote}/{branch}..HEAD");
            state.commits = count(root, &["log", &max, &format, &range])
                .map(|o| parse_commits(&o))
                .unwrap_or_default();
        }
    } else {
        // 아직 안 올렸다: 어느 원격에도 없는 커밋 수. 커밋이 없는 저장소면 0.
        state.ahead = count(root, &["rev-list", "--count", "HEAD", "--not", "--remotes"])
            .and_then(|o| o.trim().parse().ok())
            .unwrap_or(0);
        if state.ahead > 0 {
            state.commits = count(root, &["log", &max, &format, "HEAD", "--not", "--remotes"])
                .map(|o| parse_commits(&o))
                .unwrap_or_default();
        }
    }
    Ok(state)
}

// ---- 커밋 ----

fn tail(bytes: &[u8]) -> String {
    let s = String::from_utf8_lossy(bytes);
    let s = s.trim();
    let start = s
        .char_indices()
        .rev()
        .nth(DETAIL_MAX - 1)
        .map_or(0, |(i, _)| i);
    s[start..].to_owned()
}

fn run_failed(e: std::io::Error) -> ShipError {
    ShipError::Failed(e.to_string())
}

fn is_lock_error(stderr: &str) -> bool {
    stderr.contains("index.lock") || stderr.contains("Unable to create") && stderr.contains(".lock")
}

/// 커밋 안 된 변경 중 고른 `paths`만 커밋한다. 미리 스테이지된 다른 파일은 그대로 둔다.
pub fn commit(root: &Path, paths: &[String], message: &str) -> Result<Committed, ShipError> {
    let message = message.trim();
    if message.is_empty()
        || message.len() > MAX_MESSAGE
        || paths.is_empty()
        || paths.len() > MAX_PATHS
        || paths.iter().any(|p| p.is_empty() || p.contains('\0'))
    {
        return Err(ShipError::Invalid);
    }
    if operation(root)?.is_some() {
        return Err(ShipError::InProgress);
    }
    let st = status(root)?;
    if !paths.iter().all(|p| st.changed.contains(p)) {
        return Err(ShipError::NotChanged);
    }
    // 경로가 많으면 명령줄(Windows 32K)을 넘으므로 stdin으로 넘긴다. 와일드카드로 읽지 않는다.
    let spec: Vec<u8> = paths.iter().flat_map(|p| p.bytes().chain([0])).collect();
    // `git rm`으로 이미 스테이지된 삭제는 index에도 폴더에도 없어 `add`가 pathspec 오류를 낸다.
    // `add`에서만 빼고, 커밋 pathspec에는 남긴다.
    let staged_gone = git::git_readonly(
        root,
        &["diff", "--cached", "--name-only", "--diff-filter=D", "-z"],
    )?;
    let staged_gone: std::collections::HashSet<&str> =
        staged_gone.split('\0').filter(|p| !p.is_empty()).collect();
    let to_add: Vec<u8> = paths
        .iter()
        .filter(|p| !staged_gone.contains(p.as_str()))
        .flat_map(|p| p.bytes().chain([0]))
        .collect();
    if !to_add.is_empty() {
        let add = git::git_write(
            root,
            &[
                "--literal-pathspecs",
                "add",
                "-A",
                "--pathspec-from-file=-",
                "--pathspec-file-nul",
            ],
            Some(to_add),
            WRITE_TIMEOUT,
        )
        .map_err(run_failed)?;
        check(&add)?;
    }
    // 메시지는 stdin을 pathspec이 쓰므로 임시 파일로. 끝나면 지운다.
    let msg_file =
        std::env::temp_dir().join(format!("pitwall-commit-{}.txt", uuid::Uuid::new_v4()));
    std::fs::write(&msg_file, message).map_err(run_failed)?;
    let _cleanup = RemoveOnDrop(&msg_file);
    let file_arg = format!("--file={}", msg_file.display());
    let out = git::git_write(
        root,
        &[
            "--literal-pathspecs",
            "commit",
            "--quiet",
            &file_arg,
            "--pathspec-from-file=-",
            "--pathspec-file-nul",
        ],
        Some(spec),
        WRITE_TIMEOUT,
    )
    .map_err(run_failed)?;
    if !out.status.success() {
        let text = String::from_utf8_lossy(&out.stdout).to_string()
            + &String::from_utf8_lossy(&out.stderr);
        if text.contains("nothing to commit") || text.contains("no changes added") {
            return Err(ShipError::Nothing);
        }
    }
    check(&out)?;
    let hash = git::git_readonly(root, &["rev-parse", "HEAD"])?
        .trim()
        .to_owned();
    let short_hash = hash.chars().take(7).collect();
    Ok(Committed { hash, short_hash })
}

struct RemoveOnDrop<'a>(&'a Path);
impl Drop for RemoveOnDrop<'_> {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(self.0);
    }
}

fn check(out: &Output) -> Result<(), ShipError> {
    if out.status.success() {
        return Ok(());
    }
    let stderr = String::from_utf8_lossy(&out.stderr);
    if is_lock_error(&stderr) {
        return Err(ShipError::Busy);
    }
    let mut all = out.stdout.clone();
    all.extend_from_slice(&out.stderr);
    Err(ShipError::Failed(tail(&all)))
}

// ---- 푸시 ----

/// 푸시 실패 stderr를 종류로. 못 알아보면 `Failed`.
fn classify_push(stderr: &str) -> ShipError {
    let s = stderr.to_ascii_lowercase();
    if s.contains("[rejected]") || s.contains("non-fast-forward") || s.contains("fetch first") {
        ShipError::Behind
    } else if s.contains("authentication failed")
        || s.contains("permission denied")
        || s.contains("could not read username")
        || s.contains("terminal prompts disabled")
        || s.contains("403")
    {
        ShipError::Auth
    } else if s.contains("could not resolve host")
        || s.contains("unable to access")
        || s.contains("connection timed out")
        || s.contains("could not read from remote repository")
    {
        ShipError::Network
    } else {
        ShipError::Failed(tail(stderr.as_bytes()))
    }
}

/// 지금 브랜치를 같은 이름으로 올린다. upstream이 없을 때만 `-u`(다른 이름 upstream은 그대로 둔다).
pub fn push(root: &Path) -> Result<Pushed, ShipError> {
    let st = status(root)?;
    let branch = st.head.ok_or(ShipError::Detached)?;
    let up = upstream(root, &branch);
    let remote = push_remote(&branch, up.as_ref(), &remotes(root)).ok_or(ShipError::NoRemote)?;
    if remote.starts_with('-') || branch.starts_with('-') {
        return Err(ShipError::Invalid);
    }
    let refspec = format!("HEAD:refs/heads/{branch}");
    let mut args = vec!["push"];
    if up.is_none() {
        args.push("-u");
    }
    args.extend([remote.as_str(), refspec.as_str()]);
    let out = git::git_write(root, &args, None, WRITE_TIMEOUT).map_err(run_failed)?;
    if !out.status.success() {
        return Err(classify_push(&String::from_utf8_lossy(&out.stderr)));
    }
    Ok(Pushed { remote, branch })
}

// ---- PR ----

pub struct PrRequest<'a> {
    pub base: &'a str,
    pub title: &'a str,
    pub body: &'a str,
    pub draft: bool,
}

/// 비교 기준(`origin/develop`)을 PR 기준 브랜치 이름(`develop`)으로.
fn pr_base(base: &str) -> Option<&str> {
    let b = base.trim();
    let b = b.strip_prefix("refs/heads/").unwrap_or(b);
    let b = b.strip_prefix("origin/").unwrap_or(b);
    (!b.is_empty() && !b.starts_with('-') && !b.contains(['\0', ' ', '\n', '\r'])).then_some(b)
}

fn pr_args<'a>(base: &'a str, branch: &'a str, title: &'a str, draft: bool) -> Vec<&'a str> {
    let mut args = vec![
        "pr",
        "create",
        "--base",
        base,
        "--head",
        branch,
        "--title",
        title,
        "--body-file",
        "-",
    ];
    if draft {
        args.push("--draft");
    }
    args
}

fn classify_gh(stderr: &str) -> ShipError {
    let s = stderr.to_ascii_lowercase();
    if s.contains("already exists") {
        ShipError::Exists
    } else if s.contains("must first push")
        || s.contains("no commits between")
        || s.contains("could not find any commits")
    {
        ShipError::NotPushed
    } else if s.contains("gh auth login")
        || s.contains("authentication")
        || s.contains("not logged")
    {
        ShipError::Auth
    } else {
        ShipError::Failed(tail(stderr.as_bytes()))
    }
}

/// `gh pr create` 출력의 마지막 github.com 주소.
fn parse_pr_url(stdout: &str) -> Option<String> {
    stdout
        .lines()
        .rev()
        .map(str::trim)
        .find(|l| l.starts_with("https://github.com/"))
        .map(str::to_owned)
}

/// 기준 브랜치 이름과 다듬은 제목. GitHub·GitLab이 같이 쓴다.
pub fn check_pr<'a>(req: &PrRequest<'a>) -> Result<(&'a str, &'a str), ShipError> {
    let base = pr_base(req.base).ok_or(ShipError::Invalid)?;
    let title = req.title.trim();
    if title.is_empty()
        || title.len() > MAX_TITLE
        || title.starts_with('-')
        || req.body.len() > MAX_MESSAGE
    {
        return Err(ShipError::Invalid);
    }
    Ok((base, title))
}

pub fn create_pr(root: &Path, req: &PrRequest) -> Result<String, ShipError> {
    let (base, title) = check_pr(req)?;
    let remote = git::origin_url(root).ok_or(ShipError::NotGithub)?;
    if !crate::pr::is_github_com(&remote) {
        return Err(ShipError::NotGithub);
    }
    let branch = git::current_branch(root).ok_or(ShipError::Detached)?;
    let gh = crate::pty::find_program("gh").ok_or(ShipError::NoGh)?;
    let mut cmd = crate::process::command(gh);
    cmd.current_dir(root)
        .args(pr_args(base, &branch, title, req.draft))
        .env("GH_PROMPT_DISABLED", "1");
    let out = crate::process::output_with_timeout_input(
        &mut cmd,
        GH_CREATE_TIMEOUT,
        Some(req.body.as_bytes().to_vec()),
    )
    .map_err(run_failed)?;
    let stdout = String::from_utf8_lossy(&out.stdout);
    if !out.status.success() {
        return Err(classify_gh(
            &(String::from_utf8_lossy(&out.stderr).to_string() + &stdout),
        ));
    }
    parse_pr_url(&stdout).ok_or_else(|| ShipError::Failed(tail(&out.stdout)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::process::command;
    use std::path::PathBuf;

    fn run(dir: &Path, args: &[&str]) -> String {
        let out = command("git")
            .arg("-C")
            .arg(dir)
            .args(args)
            .output()
            .unwrap();
        assert!(
            out.status.success(),
            "git {args:?}: {}",
            String::from_utf8_lossy(&out.stderr)
        );
        String::from_utf8_lossy(&out.stdout).into_owned()
    }

    fn identity(dir: &Path) {
        run(dir, &["config", "user.name", "t"]);
        run(dir, &["config", "user.email", "t@example.com"]);
        run(dir, &["config", "commit.gpgsign", "false"]);
        run(dir, &["config", "core.autocrlf", "false"]);
    }

    /// `<tmp>/remote.git`(bare)과 그것을 `origin`으로 둔 `<tmp>/app`(main에 커밋 하나, 푸시됨).
    fn setup(tmp: &Path) -> PathBuf {
        let bare = tmp.join("remote.git");
        std::fs::create_dir_all(&bare).unwrap();
        run(&bare, &["init", "-q", "--bare", "-b", "main"]);
        let app = tmp.join("app");
        std::fs::create_dir_all(&app).unwrap();
        run(&app, &["init", "-q", "-b", "main"]);
        identity(&app);
        std::fs::write(app.join("a.txt"), "a\n").unwrap();
        run(&app, &["add", "."]);
        run(&app, &["commit", "-q", "-m", "init"]);
        run(&app, &["remote", "add", "origin", bare.to_str().unwrap()]);
        run(&app, &["push", "-q", "-u", "origin", "main"]);
        app
    }

    #[test]
    fn parses_status_with_renames_deletes_and_conflicts() {
        let out = "# branch.oid abc\0# branch.head feat\0\
            1 .M N... 100644 100644 100644 a a src/a.rs\0\
            1 D. N... 100644 000000 000000 a 0 gone.rs\0\
            2 R. N... 100644 100644 100644 a a R100 new name.rs\0old name.rs\0\
            u UU N... 100644 100644 100644 100644 a b c both.rs\0\
            ? fresh.txt\0";
        let st = parse_status(out);
        assert_eq!(st.head.as_deref(), Some("feat"));
        assert_eq!(st.conflicts, vec!["both.rs"]);
        let changed: Vec<_> = st.changed.iter().map(String::as_str).collect();
        assert_eq!(
            changed,
            [
                "both.rs",
                "fresh.txt",
                "gone.rs",
                "new name.rs",
                "old name.rs",
                "src/a.rs"
            ]
        );
    }

    #[test]
    fn detached_head_has_no_branch() {
        assert_eq!(parse_status("# branch.head (detached)\0").head, None);
    }

    #[test]
    fn push_remote_skips_upstream_with_other_name() {
        let remotes = vec!["origin".to_owned(), "fork".to_owned()];
        let same = ("fork".to_owned(), "refs/heads/feat".to_owned());
        let other = ("origin".to_owned(), "refs/heads/develop".to_owned());
        assert_eq!(
            push_remote("feat", Some(&same), &remotes).as_deref(),
            Some("fork")
        );
        assert_eq!(
            push_remote("feat", Some(&other), &remotes).as_deref(),
            Some("origin")
        );
        assert_eq!(push_remote("feat", None, &[]), None);
    }

    #[test]
    fn commits_only_chosen_paths() {
        let tmp = tempfile::tempdir().unwrap();
        let app = setup(tmp.path());
        std::fs::write(app.join("a.txt"), "changed\n").unwrap();
        std::fs::write(app.join("b.txt"), "new\n").unwrap();
        std::fs::write(app.join("c.txt"), "other\n").unwrap();
        run(&app, &["add", "c.txt"]); // 미리 스테이지된 다른 파일은 커밋에 들어가지 않는다
        let c = commit(
            &app,
            &["a.txt".into(), "b.txt".into()],
            "feat: 둘만\n\n본문",
        )
        .unwrap();
        assert_eq!(c.short_hash.len(), 7);
        let files = run(&app, &["show", "--name-only", "--format=", "HEAD"]);
        assert_eq!(files.lines().collect::<Vec<_>>(), ["a.txt", "b.txt"]);
        assert_eq!(
            run(&app, &["log", "-1", "--format=%B"]).trim(),
            "feat: 둘만\n\n본문"
        );
        assert_eq!(run(&app, &["status", "--porcelain"]).trim(), "A  c.txt");
    }

    #[test]
    fn commits_deletions_and_odd_names_literally() {
        let tmp = tempfile::tempdir().unwrap();
        let app = setup(tmp.path());
        std::fs::write(app.join("[a].txt"), "star\n").unwrap();
        std::fs::remove_file(app.join("a.txt")).unwrap();
        commit(&app, &["a.txt".into(), "[a].txt".into()], "chore: 지움").unwrap();
        let files = run(&app, &["show", "--name-status", "--format=", "HEAD"]);
        assert_eq!(
            files.lines().collect::<Vec<_>>(),
            ["A\t[a].txt", "D\ta.txt"]
        );
    }

    #[test]
    fn commits_a_deletion_already_staged_with_git_rm() {
        let tmp = tempfile::tempdir().unwrap();
        let app = setup(tmp.path());
        std::fs::write(app.join("b.txt"), "new\n").unwrap();
        run(&app, &["rm", "-q", "a.txt"]);
        commit(&app, &["a.txt".into(), "b.txt".into()], "chore: 지움").unwrap();
        let files = run(&app, &["show", "--name-status", "--format=", "HEAD"]);
        assert_eq!(files.lines().collect::<Vec<_>>(), ["D\ta.txt", "A\tb.txt"]);
    }

    #[test]
    fn refuses_paths_without_changes_and_bad_requests() {
        let tmp = tempfile::tempdir().unwrap();
        let app = setup(tmp.path());
        std::fs::write(app.join("b.txt"), "new\n").unwrap();
        assert_eq!(
            commit(&app, &["a.txt".into()], "m"),
            Err(ShipError::NotChanged)
        );
        assert_eq!(
            commit(&app, &["../x".into()], "m"),
            Err(ShipError::NotChanged)
        );
        assert_eq!(
            commit(&app, &["b.txt".into()], "  \n"),
            Err(ShipError::Invalid)
        );
        assert_eq!(commit(&app, &[], "m"), Err(ShipError::Invalid));
    }

    #[test]
    fn refuses_commit_during_merge() {
        let tmp = tempfile::tempdir().unwrap();
        let app = setup(tmp.path());
        run(&app, &["checkout", "-q", "-b", "side"]);
        std::fs::write(app.join("a.txt"), "side\n").unwrap();
        run(&app, &["commit", "-q", "-am", "side"]);
        run(&app, &["checkout", "-q", "main"]);
        std::fs::write(app.join("a.txt"), "main\n").unwrap();
        run(&app, &["commit", "-q", "-am", "main"]);
        let merge = command("git")
            .arg("-C")
            .arg(&app)
            .args(["merge", "-q", "side"])
            .output()
            .unwrap();
        assert!(!merge.status.success());
        let s = state(&app).unwrap();
        assert_eq!(s.operation, Some(Operation::Merge));
        assert_eq!(s.conflicts, vec!["a.txt"]);
        assert_eq!(s.changed, vec!["a.txt"]);
        assert_eq!(
            commit(&app, &["a.txt".into()], "m"),
            Err(ShipError::InProgress)
        );
    }

    #[test]
    fn pushes_new_branch_and_counts_ahead() {
        let tmp = tempfile::tempdir().unwrap();
        let app = setup(tmp.path());
        // origin/main에서 딴 브랜치: upstream은 다른 이름(origin/main)이다.
        run(
            &app,
            &["checkout", "-q", "-b", "feat", "--track", "origin/main"],
        );
        std::fs::write(app.join("b.txt"), "b\n").unwrap();
        commit(&app, &["b.txt".into()], "feat: b").unwrap();
        let s = state(&app).unwrap();
        assert_eq!(
            (s.branch.as_deref(), s.remote.as_deref(), s.pushed, s.ahead),
            (Some("feat"), Some("origin"), false, 1)
        );
        assert!(!s.github);
        let subjects: Vec<_> = s.commits.iter().map(|c| c.subject.as_str()).collect();
        assert_eq!(subjects, ["feat: b"]);
        assert_eq!(s.subject.as_deref(), Some("feat: b"));
        let p = push(&app).unwrap();
        assert_eq!((p.remote.as_str(), p.branch.as_str()), ("origin", "feat"));
        let s = state(&app).unwrap();
        assert_eq!((s.pushed, s.ahead, s.behind), (true, 0, 0));
        assert!(s.commits.is_empty());
        // 다른 이름 upstream은 건드리지 않는다.
        assert_eq!(
            run(&app, &["rev-parse", "--abbrev-ref", "feat@{u}"]).trim(),
            "origin/main"
        );
    }

    #[test]
    fn first_push_without_upstream_sets_it() {
        let tmp = tempfile::tempdir().unwrap();
        let app = setup(tmp.path());
        run(&app, &["checkout", "-q", "-b", "solo"]);
        push(&app).unwrap();
        assert_eq!(
            run(&app, &["rev-parse", "--abbrev-ref", "solo@{u}"]).trim(),
            "origin/solo"
        );
    }

    #[test]
    fn push_reports_behind_when_remote_moved() {
        let tmp = tempfile::tempdir().unwrap();
        let app = setup(tmp.path());
        let other = tmp.path().join("other");
        run(
            tmp.path(),
            &[
                "clone",
                "-q",
                tmp.path().join("remote.git").to_str().unwrap(),
                "other",
            ],
        );
        identity(&other);
        std::fs::write(other.join("o.txt"), "o\n").unwrap();
        run(&other, &["add", "."]);
        run(&other, &["commit", "-q", "-m", "o"]);
        run(&other, &["push", "-q"]);
        std::fs::write(app.join("b.txt"), "b\n").unwrap();
        commit(&app, &["b.txt".into()], "b").unwrap();
        assert_eq!(push(&app), Err(ShipError::Behind));
        run(&app, &["fetch", "-q"]);
        let s = state(&app).unwrap();
        assert_eq!((s.ahead, s.behind), (1, 1));
    }

    #[test]
    fn push_needs_a_branch_and_a_remote() {
        let tmp = tempfile::tempdir().unwrap();
        let app = setup(tmp.path());
        run(&app, &["remote", "remove", "origin"]);
        assert_eq!(push(&app), Err(ShipError::NoRemote));
        run(&app, &["checkout", "-q", "--detach"]);
        assert_eq!(push(&app), Err(ShipError::Detached));
    }

    #[test]
    fn classifies_push_errors() {
        assert_eq!(
            classify_push(" ! [rejected]        feat -> feat (fetch first)"),
            ShipError::Behind
        );
        assert_eq!(
            classify_push("fatal: Authentication failed for 'https://x'"),
            ShipError::Auth
        );
        assert_eq!(
            classify_push("fatal: unable to access 'https://x/': Could not resolve host: x"),
            ShipError::Network
        );
        assert!(
            matches!(classify_push("remote: hook declined"), ShipError::Failed(d) if d == "remote: hook declined")
        );
    }

    #[test]
    fn builds_pr_arguments() {
        assert_eq!(pr_base("origin/develop"), Some("develop"));
        assert_eq!(pr_base("main"), Some("main"));
        assert_eq!(pr_base("-x"), None);
        assert_eq!(pr_base(""), None);
        assert_eq!(
            pr_args("develop", "feat", "t", true),
            [
                "pr",
                "create",
                "--base",
                "develop",
                "--head",
                "feat",
                "--title",
                "t",
                "--body-file",
                "-",
                "--draft"
            ]
        );
    }

    #[test]
    fn classifies_gh_output() {
        assert_eq!(
            classify_gh(
                "a pull request for branch \"feat\" into branch \"develop\" already exists:"
            ),
            ShipError::Exists
        );
        assert_eq!(
            classify_gh("aborted: you must first push the current branch to a remote"),
            ShipError::NotPushed
        );
        assert_eq!(
            classify_gh("To get started with GitHub CLI, please run:  gh auth login"),
            ShipError::Auth
        );
        assert_eq!(
            parse_pr_url(
                "Creating pull request for feat into develop\n\nhttps://github.com/o/r/pull/12\n"
            )
            .as_deref(),
            Some("https://github.com/o/r/pull/12")
        );
        assert_eq!(parse_pr_url("nothing"), None);
    }

    #[test]
    fn pr_needs_github_origin() {
        let tmp = tempfile::tempdir().unwrap();
        let app = setup(tmp.path());
        let req = PrRequest {
            base: "main",
            title: "t",
            body: "",
            draft: false,
        };
        assert_eq!(create_pr(&app, &req), Err(ShipError::NotGithub));
        let bad = PrRequest { base: "-x", ..req };
        assert_eq!(create_pr(&app, &bad), Err(ShipError::Invalid));
    }

    #[test]
    fn detail_is_cut_to_the_end() {
        let long = "x".repeat(1000) + "끝";
        let d = tail(long.as_bytes());
        assert_eq!(d.chars().count(), DETAIL_MAX);
        assert!(d.ends_with('끝'));
    }
}
