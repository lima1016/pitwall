//! git 명령 실행. `git2`는 쓰지 않는다 (DESIGN.md 3.2).

use std::path::{Path, PathBuf};

use crate::process::command;

use serde::Serialize;

fn git(dir: &Path, args: &[&str]) -> Option<String> {
    let out = command("git").arg("-C").arg(dir).args(args).output().ok()?;
    out.status
        .success()
        .then(|| String::from_utf8_lossy(&out.stdout).into_owned())
}

/// `git worktree list --porcelain` 결과의 worktree 경로들. git 저장소가 아니면 빈 목록.
pub fn worktree_paths(repo: &Path) -> Vec<PathBuf> {
    git(repo, &["worktree", "list", "--porcelain"])
        .map(|s| parse_worktree_paths(&s))
        .unwrap_or_default()
}

fn parse_worktree_paths(porcelain: &str) -> Vec<PathBuf> {
    parse_worktrees(porcelain)
        .into_iter()
        .map(|w| w.path)
        .collect()
}

/// `git worktree list --porcelain`의 worktree 하나.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Worktree {
    pub path: PathBuf,
    /// 커밋 해시. 커밋이 없는 저장소면 없음.
    pub head: Option<String>,
    /// `refs/heads/`를 뗀 브랜치 이름. detached면 없음.
    pub branch: Option<String>,
    pub detached: bool,
    pub bare: bool,
}

fn parse_worktrees(porcelain: &str) -> Vec<Worktree> {
    let mut out: Vec<Worktree> = Vec::new();
    for line in porcelain.lines() {
        if let Some(path) = line.strip_prefix("worktree ") {
            out.push(Worktree {
                path: PathBuf::from(path),
                head: None,
                branch: None,
                detached: false,
                bare: false,
            });
            continue;
        }
        let Some(w) = out.last_mut() else { continue };
        if let Some(head) = line.strip_prefix("HEAD ") {
            w.head = Some(head.to_owned()).filter(|h| !h.trim_matches('0').is_empty());
        } else if let Some(r) = line.strip_prefix("branch ") {
            w.branch = Some(r.strip_prefix("refs/heads/").unwrap_or(r).to_owned());
        } else if line == "detached" {
            w.detached = true;
        } else if line == "bare" {
            w.bare = true;
        }
    }
    out
}

/// 최근 커밋 하나.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Commit {
    pub hash: String,
    pub short_hash: String,
    pub author: String,
    /// 작성 시각, ISO 8601 (`%aI`).
    pub date: String,
    pub subject: String,
}

/// 프로젝트 git 패널 요약 (DESIGN.md 6.1).
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct GitSummary {
    /// 현재 브랜치. detached HEAD면 없음.
    pub branch: Option<String>,
    pub worktrees: Vec<Worktree>,
    /// `git status --porcelain` 줄 수 (추적 안 된 파일 포함).
    pub changed_files: usize,
    pub recent_commits: Vec<Commit>,
}

pub const RECENT_COMMITS: usize = 10;

/// 필드 구분자 (US, 0x1f). 커밋 제목에 나올 일이 없다.
const SEP: char = '\u{1f}';

fn parse_log(out: &str) -> Vec<Commit> {
    out.lines()
        .filter_map(|line| {
            let mut f = line.splitn(5, SEP);
            Some(Commit {
                hash: f.next()?.to_owned(),
                short_hash: f.next()?.to_owned(),
                author: f.next()?.to_owned(),
                date: f.next()?.to_owned(),
                subject: f.next()?.to_owned(),
            })
        })
        .collect()
}

/// 상태 조회용 실행: 다른 세션의 git 작업과 index 잠금으로 부딪히지 않게 한다.
fn git_readonly(dir: &Path, args: &[&str]) -> Result<String, GitError> {
    let mut all: Vec<&std::ffi::OsStr> = vec!["--no-optional-locks".as_ref()];
    all.extend(args.iter().map(|a| std::ffi::OsStr::new(*a)));
    git_checked(dir, &all)
}

/// 현재 브랜치, worktree 목록, 변경 파일 수, 최근 커밋 10개.
/// git 저장소가 아니면 git 오류를 그대로 돌려준다.
pub fn summary(repo: &Path) -> Result<GitSummary, GitError> {
    let status = git_readonly(repo, &["status", "--porcelain"])?;
    let worktrees = parse_worktrees(&git_readonly(repo, &["worktree", "list", "--porcelain"])?);
    let format = format!("--format=%H{SEP}%h{SEP}%an{SEP}%aI{SEP}%s");
    let count = format!("-n{RECENT_COMMITS}");
    // 커밋이 없는 저장소에서는 log가 실패한다. 빈 목록으로 본다.
    let recent_commits = git_readonly(repo, &["log", &count, &format])
        .map(|s| parse_log(&s))
        .unwrap_or_default();
    // symbolic-ref는 커밋이 없는 브랜치도 이름을 주고, detached면 실패한다.
    let branch = git_readonly(repo, &["symbolic-ref", "-q", "--short", "HEAD"])
        .ok()
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty());
    Ok(GitSummary {
        branch,
        worktrees,
        changed_files: status.lines().filter(|l| !l.trim().is_empty()).count(),
        recent_commits,
    })
}

/// `git worktree list --porcelain`. 저장소가 아니면 git 오류.
pub fn worktrees(repo: &Path) -> Result<Vec<Worktree>, GitError> {
    git_readonly(repo, &["worktree", "list", "--porcelain"]).map(|s| parse_worktrees(&s))
}

/// 추적 파일과 무시되지 않은 새 파일 (`ls-files -z`, NUL 구분 원문). 파일 API용 (DESIGN.md 6.1).
pub fn ls_files(dir: &Path) -> Result<String, GitError> {
    git_readonly(
        dir,
        &[
            "ls-files",
            "-z",
            "--cached",
            "--others",
            "--exclude-standard",
        ],
    )
}

/// `rel`(`dir` 기준 상대 경로)이 git 무시 대상인지. 추적 중인 파일은 무시 대상이 아니다.
pub fn is_ignored(dir: &Path, rel: &str) -> Result<bool, GitError> {
    let out = command("git")
        .arg("--no-optional-locks")
        .arg("-C")
        .arg(dir)
        .args(["check-ignore", "-q", "--", rel])
        .output()
        .map_err(|e| GitError(format!("failed to run git: {e}")))?;
    match out.status.code() {
        Some(0) => Ok(true),
        Some(1) => Ok(false),
        _ => {
            let msg = String::from_utf8_lossy(&out.stderr).trim().to_owned();
            Err(GitError(if msg.is_empty() {
                format!("git exited with {}", out.status)
            } else {
                msg
            }))
        }
    }
}

/// git 명령 실패. 메시지는 git stderr 그대로 (DESIGN.md 4.6).
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
#[error("{0}")]
pub struct GitError(pub String);

/// 실패하면 stderr를 오류로 돌려준다.
fn git_checked(dir: &Path, args: &[&std::ffi::OsStr]) -> Result<String, GitError> {
    let out = command("git")
        .arg("-C")
        .arg(dir)
        .args(args)
        .output()
        .map_err(|e| GitError(format!("failed to run git: {e}")))?;
    if out.status.success() {
        Ok(String::from_utf8_lossy(&out.stdout).into_owned())
    } else {
        let msg = String::from_utf8_lossy(&out.stderr).trim().to_owned();
        Err(GitError(if msg.is_empty() {
            format!("git exited with {}", out.status)
        } else {
            msg
        }))
    }
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum BranchError {
    #[error("branch name is empty")]
    Empty,
    #[error("branch name must not contain whitespace")]
    Whitespace,
    #[error("invalid branch name: {0}")]
    Invalid(String),
}

/// 브랜치 이름 검증: 비어 있지 않고, 공백이 없고, `git check-ref-format --branch`를 통과 (DESIGN.md 4.6).
/// `repo`는 git이 실행될 폴더 (`@{-1}` 같은 확장을 걸러 내려고 저장소 안에서 실행한다).
pub fn validate_branch(repo: &Path, name: &str) -> Result<(), BranchError> {
    if name.trim().is_empty() {
        return Err(BranchError::Empty);
    }
    if name.chars().any(char::is_whitespace) {
        return Err(BranchError::Whitespace);
    }
    // 옵션으로 해석되거나 특수 이름으로 확장되는 값은 git에 넘기기 전에 막는다.
    if name.starts_with('-') || name == "HEAD" || name.contains("@{") {
        return Err(BranchError::Invalid(name.to_owned()));
    }
    let out = git_checked(
        repo,
        &[
            "check-ref-format".as_ref(),
            "--branch".as_ref(),
            name.as_ref(),
        ],
    )
    .map_err(|_| BranchError::Invalid(name.to_owned()))?;
    // --branch는 이름을 확장해서 출력한다. 입력과 같아야 그대로 쓸 수 있는 이름이다.
    if out.trim_end_matches(['\r', '\n']) != name {
        return Err(BranchError::Invalid(name.to_owned()));
    }
    Ok(())
}

/// 새 worktree 기본 위치: 프로젝트 옆 `<project>-<branch 마지막 조각>` (DESIGN.md 4.6).
pub fn default_worktree_dir(project: &Path, branch: &str) -> PathBuf {
    let name = project
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| "worktree".into());
    let last = branch.rsplit('/').next().unwrap_or(branch);
    let dir = format!("{name}-{last}");
    match project.parent() {
        Some(parent) => parent.join(dir),
        None => PathBuf::from(dir),
    }
}

/// `git -C <project> worktree add -b <branch> <dir>`. `dir`이 이미 있으면 git을 부르지 않고 오류.
/// 브랜치 이름은 먼저 `validate_branch`로 검사해야 한다.
pub fn add_worktree(project: &Path, dir: &Path, branch: &str) -> Result<(), GitError> {
    if dir.exists() {
        return Err(GitError(format!("'{}' already exists", dir.display())));
    }
    git_checked(
        project,
        &[
            "worktree".as_ref(),
            "add".as_ref(),
            "-b".as_ref(),
            branch.as_ref(),
            "--".as_ref(),
            dir.as_os_str(),
        ],
    )
    .map(|_| ())
}

/// 현재 브랜치 이름. detached HEAD나 git 저장소가 아니면 None.
pub fn current_branch(dir: &Path) -> Option<String> {
    let name = git(dir, &["rev-parse", "--abbrev-ref", "HEAD"])?;
    let name = name.trim();
    (!name.is_empty() && name != "HEAD").then(|| name.to_owned())
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    #[test]
    fn parses_porcelain_output() {
        let out = "worktree C:/work/app\nHEAD abc\nbranch refs/heads/main\n\nworktree C:/work/app-feat\nHEAD def\nbranch refs/heads/feat\n\n";
        assert_eq!(
            parse_worktree_paths(out),
            vec![
                PathBuf::from("C:/work/app"),
                PathBuf::from("C:/work/app-feat")
            ]
        );
    }

    /// 커밋 하나가 있는 임시 저장소. `<tmp>/app`.
    pub(crate) fn init_repo(tmp: &Path) -> PathBuf {
        let repo = tmp.join("app");
        std::fs::create_dir_all(&repo).unwrap();
        for args in [
            &["init", "-q"][..],
            &[
                "-c",
                "user.name=t",
                "-c",
                "user.email=t@example.com",
                "-c",
                "commit.gpgsign=false",
                "commit",
                "-q",
                "--allow-empty",
                "-m",
                "init",
            ][..],
        ] {
            let ok = command("git")
                .arg("-C")
                .arg(&repo)
                .args(args)
                .status()
                .unwrap()
                .success();
            assert!(ok, "git {args:?}");
        }
        repo
    }

    #[test]
    fn branch_validation() {
        let dir = tempfile::tempdir().unwrap();
        let repo = init_repo(dir.path());
        assert_eq!(validate_branch(&repo, ""), Err(BranchError::Empty));
        assert_eq!(validate_branch(&repo, "   "), Err(BranchError::Empty));
        assert_eq!(
            validate_branch(&repo, "feat x"),
            Err(BranchError::Whitespace)
        );
        assert_eq!(
            validate_branch(&repo, "feat\tx"),
            Err(BranchError::Whitespace)
        );
        for bad in ["-x", "a..b", "a~b", "end.lock", "a:b", "@{-1}", "HEAD"] {
            assert!(
                matches!(validate_branch(&repo, bad), Err(BranchError::Invalid(_))),
                "{bad}"
            );
        }
        for good in ["feat/login", "fix-1", "user/kim/ui"] {
            assert_eq!(validate_branch(&repo, good), Ok(()), "{good}");
        }
    }

    #[test]
    fn default_worktree_dir_uses_last_branch_segment() {
        let p = Path::new("/work/app");
        assert_eq!(
            default_worktree_dir(p, "feat/login"),
            PathBuf::from("/work/app-login")
        );
        assert_eq!(
            default_worktree_dir(p, "fix"),
            PathBuf::from("/work/app-fix")
        );
    }

    #[test]
    fn add_worktree_creates_branch_and_lists_it() {
        let dir = tempfile::tempdir().unwrap();
        let repo = init_repo(dir.path());
        let wt = default_worktree_dir(&repo, "feat/one");
        add_worktree(&repo, &wt, "feat/one").unwrap();
        assert!(wt.is_dir());
        assert_eq!(current_branch(&wt).as_deref(), Some("feat/one"));
        let keys: Vec<String> = worktree_paths(&repo)
            .iter()
            .map(|p| crate::paths::compare_key(p))
            .collect();
        assert!(keys.contains(&crate::paths::compare_key(&wt)), "{keys:?}");
    }

    #[test]
    fn add_worktree_fails_with_git_message() {
        let dir = tempfile::tempdir().unwrap();
        let repo = init_repo(dir.path());
        let a = dir.path().join("wt-a");
        add_worktree(&repo, &a, "dup").unwrap();
        // 같은 브랜치 이름: git이 거절하고 그 메시지를 그대로 돌려준다.
        let err = add_worktree(&repo, &dir.path().join("wt-b"), "dup").unwrap_err();
        assert!(err.0.contains("dup"), "{err}");
        assert!(!dir.path().join("wt-b").exists());
    }

    #[test]
    fn add_worktree_refuses_existing_dir() {
        let dir = tempfile::tempdir().unwrap();
        let repo = init_repo(dir.path());
        let wt = dir.path().join("taken");
        std::fs::create_dir(&wt).unwrap();
        let err = add_worktree(&repo, &wt, "new-branch").unwrap_err();
        assert!(err.0.contains("already exists"), "{err}");
        assert_eq!(validate_branch(&repo, "new-branch"), Ok(()));
        // 브랜치도 만들어지지 않았다.
        assert!(git(&repo, &["rev-parse", "--verify", "refs/heads/new-branch"]).is_none());
    }

    #[test]
    fn parses_worktree_details() {
        let out = "worktree /r/bare.git\nbare\n\n\
                   worktree /r/app\nHEAD 1111111111111111111111111111111111111111\nbranch refs/heads/main\n\n\
                   worktree /r/app-x\nHEAD 2222222222222222222222222222222222222222\ndetached\nlocked reason\n\n\
                   worktree /r/new\nHEAD 0000000000000000000000000000000000000000\nbranch refs/heads/fresh\n";
        let w = parse_worktrees(out);
        assert_eq!(w.len(), 4);
        assert!(w[0].bare && w[0].head.is_none() && w[0].branch.is_none());
        assert_eq!(w[1].branch.as_deref(), Some("main"));
        assert_eq!(
            w[1].head.as_deref(),
            Some("1111111111111111111111111111111111111111")
        );
        assert!(!w[1].detached);
        assert!(w[2].detached && w[2].branch.is_none());
        assert_eq!(w[3].head, None, "커밋 없는 브랜치");
        assert_eq!(w[3].branch.as_deref(), Some("fresh"));
    }

    #[test]
    fn parses_log_lines() {
        let out =
            "abc\u{1f}a\u{1f}Kim\u{1f}2026-11-14T10:00:00+09:00\u{1f}feat: x\u{1f}y\nbroken line\n";
        assert_eq!(
            parse_log(out),
            vec![Commit {
                hash: "abc".into(),
                short_hash: "a".into(),
                author: "Kim".into(),
                date: "2026-11-14T10:00:00+09:00".into(),
                subject: "feat: x\u{1f}y".into(),
            }]
        );
    }

    fn commit(repo: &Path, msg: &str) {
        let ok = command("git")
            .arg("-C")
            .arg(repo)
            .args([
                "-c",
                "user.name=t",
                "-c",
                "user.email=t@example.com",
                "-c",
                "commit.gpgsign=false",
                "commit",
                "-q",
                "--allow-empty",
                "-m",
                msg,
            ])
            .status()
            .unwrap()
            .success();
        assert!(ok);
    }

    #[test]
    fn summary_reports_branch_worktrees_changes_and_commits() {
        let dir = tempfile::tempdir().unwrap();
        let repo = init_repo(dir.path());
        for i in 0..12 {
            commit(&repo, &format!("c{i}"));
        }
        std::fs::write(repo.join("a.txt"), "x").unwrap();
        std::fs::write(repo.join("b.txt"), "y").unwrap();
        let wt = dir.path().join("app-feat");
        add_worktree(&repo, &wt, "feat").unwrap();

        let s = summary(&repo).unwrap();
        assert!(s.branch.is_some());
        assert_eq!(s.changed_files, 2);
        assert_eq!(s.recent_commits.len(), RECENT_COMMITS);
        assert_eq!(s.recent_commits[0].subject, "c11");
        assert_eq!(s.recent_commits[0].author, "t");
        assert_eq!(s.recent_commits[0].hash.len(), 40);
        assert!(
            s.recent_commits[0]
                .hash
                .starts_with(&s.recent_commits[0].short_hash)
        );
        assert_eq!(s.worktrees.len(), 2);
        assert_eq!(s.worktrees[1].branch.as_deref(), Some("feat"));

        // worktree에서 보면 그 브랜치가 현재 브랜치다.
        assert_eq!(summary(&wt).unwrap().branch.as_deref(), Some("feat"));
    }

    #[test]
    fn summary_of_repo_without_commits() {
        let dir = tempfile::tempdir().unwrap();
        let ok = command("git")
            .arg("-C")
            .arg(dir.path())
            .args(["init", "-q"])
            .status()
            .unwrap()
            .success();
        assert!(ok);
        let s = summary(dir.path()).unwrap();
        assert!(s.branch.is_some(), "커밋이 없어도 브랜치 이름은 있다");
        assert!(s.recent_commits.is_empty());
        assert_eq!(s.changed_files, 0);
    }

    #[test]
    fn summary_of_detached_head_has_no_branch() {
        let dir = tempfile::tempdir().unwrap();
        let repo = init_repo(dir.path());
        let ok = command("git")
            .arg("-C")
            .arg(&repo)
            .args(["checkout", "-q", "--detach"])
            .status()
            .unwrap()
            .success();
        assert!(ok);
        let s = summary(&repo).unwrap();
        assert_eq!(s.branch, None);
        assert!(s.worktrees[0].detached);
    }

    #[test]
    fn summary_of_non_repo_is_git_error() {
        let dir = tempfile::tempdir().unwrap();
        let err = summary(dir.path()).unwrap_err();
        assert!(!err.0.is_empty());
    }

    #[test]
    fn non_repo_has_no_worktrees_or_branch() {
        let dir = tempfile::tempdir().unwrap();
        assert!(worktree_paths(dir.path()).is_empty());
        assert_eq!(current_branch(dir.path()), None);
    }
}
