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

// ---- worktree 합치기·정리 (DESIGN.md M6.1 "worktree 동작") ----
// 사용자가 누를 때만 부른다. 막히는 조건이면 아무것도 바꾸지 않고 돌려준다.

/// worktree 합치기·정리 실패.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum WorktreeOpError {
    /// 그 프로젝트의 `git worktree list`에 없는 경로.
    #[error("not a worktree of this project")]
    NotWorktree,
    /// 메인 폴더(프로젝트 경로)는 합치거나 지울 수 없다.
    #[error("the main folder cannot be merged or removed")]
    MainFolder,
    /// detached HEAD나 bare worktree.
    #[error("this worktree has no branch")]
    NoBranch,
    /// 지금 상태로는 할 수 없다(커밋 안 된 변경, 살아 있는 세션 등). 아무것도 바꾸지 않았다.
    #[error("{0}")]
    Blocked(String),
    /// 합치기 충돌. 충돌 파일 목록. 합치기는 `merge --abort`로 되돌렸다.
    #[error("merge conflict in {} file(s); the merge was undone", .0.len())]
    Conflict(Vec<String>),
    #[error(transparent)]
    Git(#[from] GitError),
}

/// 합치기·정리 대상: 메인 폴더, worktree 경로(git이 준 그대로), 브랜치.
struct Target {
    main: PathBuf,
    path: PathBuf,
    branch: String,
}

fn target(project: &Path, path: &Path) -> Result<Target, WorktreeOpError> {
    let list = parse_worktrees(&git_readonly(
        project,
        &["worktree", "list", "--porcelain"],
    )?);
    // git은 메인 worktree를 맨 앞에 준다.
    let main = list
        .iter()
        .find(|w| !w.bare)
        .map(|w| w.path.clone())
        .ok_or(WorktreeOpError::NotWorktree)?;
    let key = crate::paths::compare_key(path);
    if key == crate::paths::compare_key(project) || key == crate::paths::compare_key(&main) {
        return Err(WorktreeOpError::MainFolder);
    }
    let w = list
        .into_iter()
        .find(|w| crate::paths::compare_key(&w.path) == key)
        .ok_or(WorktreeOpError::NotWorktree)?;
    match (w.bare, w.branch) {
        (false, Some(branch)) => Ok(Target {
            main,
            path: w.path,
            branch,
        }),
        _ => Err(WorktreeOpError::NoBranch),
    }
}

/// 커밋 안 된 변경이 있는지. `untracked`면 추적 안 된 파일도 센다.
fn has_changes(dir: &Path, untracked: bool) -> Result<bool, GitError> {
    let flag = if untracked {
        "--untracked-files=normal"
    } else {
        "--untracked-files=no"
    };
    Ok(git_readonly(dir, &["status", "--porcelain", flag])?
        .lines()
        .any(|l| !l.trim().is_empty()))
}

/// `a`가 `b`의 조상(또는 같음)인지. 판단할 수 없으면 false.
fn is_ancestor(dir: &Path, a: &str, b: &str) -> bool {
    git(dir, &["merge-base", "--is-ancestor", a, b]).is_some()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum MergeResult {
    /// merge commit을 만들었다.
    Merged,
    /// 이미 합쳐져 있어 아무것도 하지 않았다.
    UpToDate,
}

/// [`merge_worktree`] 결과.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Merged {
    pub result: MergeResult,
    /// 합친 worktree 브랜치.
    pub branch: String,
    /// 합쳐 넣은 메인 폴더 브랜치.
    pub into: String,
}

/// worktree 브랜치를 메인 폴더의 지금 브랜치에 `git merge --no-ff`로 합친다.
/// 충돌이면 `merge --abort`로 되돌리고 충돌 파일 목록을 돌려준다(메인 폴더를 충돌 상태로 두지 않는다).
pub fn merge_worktree(project: &Path, path: &Path) -> Result<Merged, WorktreeOpError> {
    let t = target(project, path)?;
    let into = git_readonly(&t.main, &["symbolic-ref", "-q", "--short", "HEAD"])
        .ok()
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| WorktreeOpError::Blocked("the main folder is on a detached HEAD".into()))?;
    if into == t.branch {
        return Err(WorktreeOpError::Blocked(format!(
            "the main folder is already on '{into}'"
        )));
    }
    if has_changes(&t.main, false)? {
        return Err(WorktreeOpError::Blocked(
            "the main folder has uncommitted changes. Commit or stash them first.".into(),
        ));
    }
    if has_changes(&t.path, true)? {
        return Err(WorktreeOpError::Blocked(format!(
            "'{}' has uncommitted changes. Commit them first.",
            t.branch
        )));
    }
    let source = format!("refs/heads/{}", t.branch);
    let done = |result| Merged {
        result,
        branch: t.branch.clone(),
        into: into.clone(),
    };
    if is_ancestor(&t.main, &source, "HEAD") {
        return Ok(done(MergeResult::UpToDate));
    }
    match git_checked(
        &t.main,
        &[
            "merge".as_ref(),
            "--no-ff".as_ref(),
            "--no-edit".as_ref(),
            source.as_ref(),
        ],
    ) {
        Ok(_) => Ok(done(MergeResult::Merged)),
        Err(e) => {
            let listed = git_readonly(&t.main, &["diff", "--name-only", "--diff-filter=U"]);
            let conflicts: Vec<String> = listed
                .unwrap_or_default()
                .lines()
                .map(str::trim)
                .filter(|l| !l.is_empty())
                .map(str::to_owned)
                .collect();
            // 합치는 중 상태가 남았으면 되돌린다. 되돌리기도 실패하면 충돌 목록과 함께 그대로 알린다.
            if git(&t.main, &["rev-parse", "-q", "--verify", "MERGE_HEAD"]).is_some()
                && let Err(GitError(abort)) =
                    git_checked(&t.main, &["merge".as_ref(), "--abort".as_ref()])
            {
                return Err(WorktreeOpError::Blocked(format!(
                    "the merge failed ({}) and `git merge --abort` also failed: {}. \
                     Finish or abort the merge in the main folder.",
                    if conflicts.is_empty() {
                        "no conflicting files listed".to_owned()
                    } else {
                        format!("conflicts: {}", conflicts.join(", "))
                    },
                    abort.trim()
                )));
            }
            if conflicts.is_empty() {
                Err(e.into())
            } else {
                Err(WorktreeOpError::Conflict(conflicts))
            }
        }
    }
}

/// [`remove_worktree`] 결과.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Removed {
    pub branch: String,
    /// 메인 폴더 HEAD에 이미 합쳐진 브랜치라 지웠다. false면 브랜치는 남아 있다.
    pub branch_deleted: bool,
}

/// worktree를 지운다(`--force` 없음). 브랜치는 메인 폴더 HEAD에 합쳐졌을 때만 `branch -d`로 지운다.
/// `live_session`이면(그 경로에서 끝나지 않은 세션이 있음) 막는다. 확인은 부르는 쪽이 받는다.
pub fn remove_worktree(
    project: &Path,
    path: &Path,
    live_session: bool,
) -> Result<Removed, WorktreeOpError> {
    let t = target(project, path)?;
    if live_session {
        return Err(WorktreeOpError::Blocked(
            "a session is still running in this worktree. Stop it first.".into(),
        ));
    }
    if has_changes(&t.path, true)? {
        return Err(WorktreeOpError::Blocked(format!(
            "'{}' has uncommitted changes. Commit or discard them first.",
            t.branch
        )));
    }
    git_checked(
        &t.main,
        &["worktree".as_ref(), "remove".as_ref(), t.path.as_os_str()],
    )?;
    let source = format!("refs/heads/{}", t.branch);
    let merged = is_ancestor(&t.main, &source, "HEAD");
    // 합쳐진 브랜치를 못 지웠으면 "안 합쳐서 남김"과 섞지 않고 오류로 알린다. worktree는 이미 지워졌다.
    if merged {
        let deleted = git_checked(
            &t.main,
            &["branch".as_ref(), "-d".as_ref(), t.branch.as_ref()],
        );
        if let Err(GitError(why)) = deleted {
            return Err(WorktreeOpError::Blocked(format!(
                "the worktree was removed, but deleting the merged branch '{}' failed: {}",
                t.branch,
                why.trim()
            )));
        }
    }
    Ok(Removed {
        branch: t.branch,
        branch_deleted: merged,
    })
}

/// 대시보드 worktree 정리 줄 하나 (M6.9).
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct WorktreeInfo {
    pub path: PathBuf,
    /// detached·bare면 없음.
    pub branch: Option<String>,
    /// 브랜치가 메인 폴더 HEAD에 합쳐졌는지. [`remove_worktree`]가 브랜치를 지우는 기준과 같다.
    pub merged: bool,
    /// 커밋 안 된 변경(추적 안 된 파일 포함).
    pub dirty: bool,
    /// 이 경로 안에서 끝나지 않은 세션이 있는지.
    pub live_session: bool,
}

/// 메인이 아닌 worktree 목록과 정리 판단에 쓰는 표시. 읽기만 하고 fetch하지 않는다.
/// git 저장소가 아니면 빈 목록. worktree 하나의 git이 실패하면 그 줄의 표시만 false로 둔다.
/// `live_workspaces`는 끝나지 않은 세션의 작업 폴더들.
pub fn worktree_report(repo: &Path, live_workspaces: &[PathBuf]) -> Vec<WorktreeInfo> {
    let Ok(out) = git_readonly(repo, &["worktree", "list", "--porcelain"]) else {
        return Vec::new();
    };
    let mut list = parse_worktrees(&out).into_iter();
    // git은 메인 worktree를 맨 앞에 준다.
    let Some(main) = list.next() else {
        return Vec::new();
    };
    list.map(|w| {
        let merged = w.branch.as_ref().is_some_and(|b| {
            !w.bare && is_ancestor(&main.path, &format!("refs/heads/{b}"), "HEAD")
        });
        let dirty = !w.bare && has_changes(&w.path, true).unwrap_or(false);
        let live_session = live_workspaces
            .iter()
            .any(|ws| crate::paths::is_within(ws, &w.path));
        WorktreeInfo {
            branch: if w.bare { None } else { w.branch },
            path: w.path,
            merged,
            dirty,
            live_session,
        }
    })
    .collect()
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

    // ---- worktree 합치기·정리 (DESIGN.md M6.1) ----

    fn run(dir: &Path, args: &[&str]) {
        let ok = command("git")
            .arg("-C")
            .arg(dir)
            .args(args)
            .status()
            .unwrap()
            .success();
        assert!(ok, "git {args:?}");
    }

    /// merge commit을 만들 수 있게 저장소에 사용자 설정을 둔다. worktree도 같은 설정을 쓴다.
    fn repo_with_identity(tmp: &Path) -> PathBuf {
        let repo = init_repo(tmp);
        run(&repo, &["config", "user.name", "t"]);
        run(&repo, &["config", "user.email", "t@example.com"]);
        run(&repo, &["config", "commit.gpgsign", "false"]);
        repo
    }

    fn commit_file(dir: &Path, name: &str, content: &str) {
        std::fs::write(dir.join(name), content).unwrap();
        run(dir, &["add", name]);
        run(dir, &["commit", "-q", "-m", name]);
    }

    fn head(dir: &Path) -> String {
        git(dir, &["rev-parse", "HEAD"]).unwrap().trim().to_owned()
    }

    fn branch_exists(repo: &Path, b: &str) -> bool {
        git(repo, &["rev-parse", "--verify", &format!("refs/heads/{b}")]).is_some()
    }

    #[test]
    fn merge_worktree_makes_a_merge_commit_then_is_up_to_date() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        let main = current_branch(&repo).unwrap();
        let wt = dir.path().join("app-feat");
        add_worktree(&repo, &wt, "feat").unwrap();
        commit_file(&wt, "a.txt", "from feat");

        let m = merge_worktree(&repo, &wt).unwrap();
        assert_eq!(m.result, MergeResult::Merged);
        assert_eq!(m.branch, "feat");
        assert_eq!(m.into, main);
        assert_eq!(
            std::fs::read_to_string(repo.join("a.txt")).unwrap(),
            "from feat"
        );
        // --no-ff: 부모가 둘인 merge commit.
        let parents = git(&repo, &["rev-list", "--parents", "-n1", "HEAD"]).unwrap();
        assert_eq!(parents.split_whitespace().count(), 3, "{parents}");

        let before = head(&repo);
        let again = merge_worktree(&repo, &wt).unwrap();
        assert_eq!(again.result, MergeResult::UpToDate);
        assert_eq!(head(&repo), before, "no new commit");
    }

    #[test]
    fn merge_conflict_is_undone_and_lists_files() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        let wt = dir.path().join("app-feat");
        add_worktree(&repo, &wt, "feat").unwrap();
        commit_file(&wt, "a.txt", "feat side\n");
        commit_file(&repo, "a.txt", "main side\n");
        let before = head(&repo);

        let err = merge_worktree(&repo, &wt).unwrap_err();
        assert_eq!(err, WorktreeOpError::Conflict(vec!["a.txt".into()]));
        assert_eq!(head(&repo), before);
        assert!(
            git(&repo, &["rev-parse", "-q", "--verify", "MERGE_HEAD"]).is_none(),
            "합치는 중 상태를 남기지 않는다"
        );
        assert!(!has_changes(&repo, true).unwrap());
        // merge --abort가 core.autocrlf에 따라 CRLF로 다시 쓸 수 있으니 줄끝은 보지 않는다.
        assert_eq!(
            std::fs::read_to_string(repo.join("a.txt"))
                .unwrap()
                .replace("\r\n", "\n"),
            "main side\n"
        );
    }

    #[test]
    fn merge_is_blocked_by_uncommitted_changes_and_changes_nothing() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        commit_file(&repo, "tracked.txt", "1");
        let wt = dir.path().join("app-feat");
        add_worktree(&repo, &wt, "feat").unwrap();
        commit_file(&wt, "a.txt", "x");
        let before = head(&repo);

        // worktree에 추적 안 된 파일.
        std::fs::write(wt.join("new.txt"), "n").unwrap();
        assert!(matches!(
            merge_worktree(&repo, &wt),
            Err(WorktreeOpError::Blocked(_))
        ));
        std::fs::remove_file(wt.join("new.txt")).unwrap();

        // 메인 폴더의 추적 파일 변경.
        std::fs::write(repo.join("tracked.txt"), "2").unwrap();
        assert!(matches!(
            merge_worktree(&repo, &wt),
            Err(WorktreeOpError::Blocked(_))
        ));
        assert_eq!(head(&repo), before);
    }

    #[test]
    fn merge_and_remove_reject_main_unknown_and_detached() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        assert_eq!(
            merge_worktree(&repo, &repo).unwrap_err(),
            WorktreeOpError::MainFolder
        );
        assert_eq!(
            remove_worktree(&repo, &repo, false).unwrap_err(),
            WorktreeOpError::MainFolder
        );
        let elsewhere = dir.path().join("not-a-worktree");
        std::fs::create_dir(&elsewhere).unwrap();
        assert_eq!(
            merge_worktree(&repo, &elsewhere).unwrap_err(),
            WorktreeOpError::NotWorktree
        );
        let detached = dir.path().join("app-detached");
        run(
            &repo,
            &[
                "worktree",
                "add",
                "-q",
                "--detach",
                detached.to_str().unwrap(),
            ],
        );
        assert_eq!(
            remove_worktree(&repo, &detached, false).unwrap_err(),
            WorktreeOpError::NoBranch
        );
        assert!(detached.is_dir());
    }

    #[test]
    fn remove_is_blocked_by_live_session_and_changes() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        let wt = dir.path().join("app-feat");
        add_worktree(&repo, &wt, "feat").unwrap();

        assert!(matches!(
            remove_worktree(&repo, &wt, true),
            Err(WorktreeOpError::Blocked(_))
        ));
        std::fs::write(wt.join("scratch.txt"), "s").unwrap();
        assert!(matches!(
            remove_worktree(&repo, &wt, false),
            Err(WorktreeOpError::Blocked(_))
        ));
        assert!(wt.join("scratch.txt").exists());
        assert!(branch_exists(&repo, "feat"));
    }

    #[test]
    fn remove_deletes_merged_branch_and_keeps_unmerged_one() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());

        let done = dir.path().join("app-done");
        add_worktree(&repo, &done, "done").unwrap();
        commit_file(&done, "d.txt", "d");
        merge_worktree(&repo, &done).unwrap();
        let r = remove_worktree(&repo, &done, false).unwrap();
        assert_eq!(
            r,
            Removed {
                branch: "done".into(),
                branch_deleted: true
            }
        );
        assert!(!done.exists());
        assert!(!branch_exists(&repo, "done"));

        let wip = dir.path().join("app-wip");
        add_worktree(&repo, &wip, "wip").unwrap();
        commit_file(&wip, "w.txt", "w");
        let r = remove_worktree(&repo, &wip, false).unwrap();
        assert!(!r.branch_deleted, "unmerged branch is kept");
        assert!(!wip.exists());
        assert!(branch_exists(&repo, "wip"));
    }

    fn info<'a>(report: &'a [WorktreeInfo], path: &Path) -> &'a WorktreeInfo {
        let key = crate::paths::compare_key(path);
        report
            .iter()
            .find(|w| crate::paths::compare_key(&w.path) == key)
            .unwrap_or_else(|| panic!("{} not in {report:?}", path.display()))
    }

    #[test]
    fn report_lists_non_main_with_flags() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        let done = dir.path().join("app-done");
        add_worktree(&repo, &done, "done").unwrap();
        let dirty = dir.path().join("app-dirty");
        add_worktree(&repo, &dirty, "dirty").unwrap();
        std::fs::write(dirty.join("new.txt"), "n").unwrap();
        let ahead = dir.path().join("app-ahead");
        add_worktree(&repo, &ahead, "ahead").unwrap();
        commit_file(&ahead, "a.txt", "a");
        let detached = dir.path().join("app-detached");
        run(
            &repo,
            &[
                "worktree",
                "add",
                "-q",
                "--detach",
                detached.to_str().unwrap(),
            ],
        );

        let report = worktree_report(&repo, &[]);
        assert_eq!(report.len(), 4, "main is not listed: {report:?}");
        let d = info(&report, &done);
        assert_eq!(d.branch.as_deref(), Some("done"));
        assert!(d.merged && !d.dirty && !d.live_session, "{d:?}");
        let x = info(&report, &dirty);
        assert!(x.merged && x.dirty, "{x:?}");
        let a = info(&report, &ahead);
        assert!(!a.merged && !a.dirty, "{a:?}");
        let h = info(&report, &detached);
        assert!(h.branch.is_none() && !h.merged, "{h:?}");
    }

    #[test]
    fn report_marks_live_session() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        let wt = dir.path().join("app-feat");
        add_worktree(&repo, &wt, "feat").unwrap();
        let other = dir.path().join("app-other");
        add_worktree(&repo, &other, "other").unwrap();
        let report = worktree_report(&repo, &[wt.join("sub"), repo.clone()]);
        assert!(info(&report, &wt).live_session);
        assert!(!info(&report, &other).live_session);
    }

    #[test]
    fn report_empty_for_non_repo() {
        let dir = tempfile::tempdir().unwrap();
        assert!(worktree_report(dir.path(), &[]).is_empty());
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
