//! git 명령 실행. `git2`는 쓰지 않는다 (DESIGN.md 3.2).

use std::path::{Path, PathBuf};
use std::process::Command;

fn git(dir: &Path, args: &[&str]) -> Option<String> {
    let out = Command::new("git")
        .arg("-C")
        .arg(dir)
        .args(args)
        .output()
        .ok()?;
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
    porcelain
        .lines()
        .filter_map(|l| l.strip_prefix("worktree "))
        .map(PathBuf::from)
        .collect()
}

/// git 명령 실패. 메시지는 git stderr 그대로 (DESIGN.md 4.6).
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
#[error("{0}")]
pub struct GitError(pub String);

/// 실패하면 stderr를 오류로 돌려준다.
fn git_checked(dir: &Path, args: &[&std::ffi::OsStr]) -> Result<String, GitError> {
    let out = Command::new("git")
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
            let ok = Command::new("git")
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
    fn non_repo_has_no_worktrees_or_branch() {
        let dir = tempfile::tempdir().unwrap();
        assert!(worktree_paths(dir.path()).is_empty());
        assert_eq!(current_branch(dir.path()), None);
    }
}
