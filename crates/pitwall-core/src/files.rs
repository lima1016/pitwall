//! 읽기 전용 파일 API: worktree 하나의 파일 목록과 텍스트 파일 내용 (DESIGN.md 6.1 "파일 API 세부", 7장 4번).
//!
//! 쓰기·지우기·이름 바꾸기는 없다. 내주는 범위는 "그 worktree 안, `.git` 밖, git이 무시하지 않는 텍스트 파일"이다.
//! 경로 모양 검사와 텍스트 읽기는 메모리 API(`crate::memory`)와 같은 코드를 쓴다.

use std::path::{Path, PathBuf};

use serde::Serialize;

use crate::git::{self, GitError};
use crate::memory::{self, PathError, SkipReason};
use crate::paths;

/// 목록 최대 개수. 넘으면 앞에서 자르고 `truncated`.
pub const MAX_FILES: usize = 20_000;

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum FilesError {
    #[error(transparent)]
    Path(#[from] PathError),
    #[error("paths inside .git are not allowed")]
    GitDir,
    #[error("root is not a worktree of this project")]
    NotWorktree,
    #[error("path leaves the worktree through a link")]
    Escapes,
    #[error("path is not a regular file")]
    NotAFile,
    #[error("file does not exist")]
    NotFound,
    #[error("file is ignored by git")]
    Ignored,
    #[error(transparent)]
    Git(#[from] GitError),
    #[error("{0}")]
    Io(String),
}

impl From<std::io::Error> for FilesError {
    fn from(e: std::io::Error) -> Self {
        FilesError::Io(e.to_string())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct FileListing {
    /// 서버가 고른 worktree 경로. 목록의 경로는 모두 이 기준이다.
    pub root: PathBuf,
    /// root 기준 상대 경로, `/` 구분, 정렬·중복 제거.
    pub files: Vec<String>,
    pub truncated: bool,
}

/// 파일 하나. 텍스트면 `content`, 아니면 `skipped`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct FileContent {
    pub path: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub content: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub skipped: Option<SkipReason>,
}

fn is_git_segment(s: &str) -> bool {
    s.eq_ignore_ascii_case(".git")
}

/// 요청한 `requested`(절대 경로)가 들어 있는 그 프로젝트의 worktree. 여럿이면 가장 깊은 것.
/// bare는 빼고 메인 폴더는 넣는다. 아니면 `NotWorktree`, git 실패는 `Git`.
pub fn find_worktree(project: &Path, requested: &Path) -> Result<PathBuf, FilesError> {
    if !requested.is_absolute() {
        return Err(FilesError::NotWorktree);
    }
    // 돌려주는 값은 요청 문자열이 아니라 정규화한 worktree 경로다.
    git::worktrees(project)?
        .into_iter()
        .filter(|w| !w.bare)
        .map(|w| paths::normalize(&w.path))
        .filter(|wt| paths::is_within(requested, wt))
        .max_by_key(|wt| paths::compare_key(wt).len())
        .ok_or(FilesError::NotWorktree)
}

/// worktree `root`의 파일 목록 (`git ls-files`, 무시 파일 제외).
pub fn list(root: &Path) -> Result<FileListing, FilesError> {
    list_with_limit(root, MAX_FILES)
}

fn list_with_limit(root: &Path, limit: usize) -> Result<FileListing, FilesError> {
    let out = git::ls_files(root)?;
    let mut files: Vec<String> = out
        .split('\0')
        // 끝이 `/`인 것은 안쪽 저장소(디렉터리)다. 파일이 아니므로 뺀다.
        .filter(|p| !p.is_empty() && !p.ends_with('/'))
        .filter(|p| !p.split('/').any(is_git_segment))
        .map(str::to_owned)
        .collect();
    files.sort();
    files.dedup();
    let truncated = files.len() > limit;
    files.truncate(limit);
    Ok(FileListing {
        root: root.to_path_buf(),
        files,
        truncated,
    })
}

/// worktree `root` 안의 텍스트 파일 하나. 링크를 푼 실제 경로도 root 안, `.git` 밖이어야 하고
/// git 무시 대상이 아니어야 한다.
pub fn read(root: &Path, rel: &str) -> Result<FileContent, FilesError> {
    let segments = memory::check_rel_segments(rel)?;
    if segments.iter().any(|s| is_git_segment(s)) {
        return Err(FilesError::GitDir);
    }
    let real_root = dunce::canonicalize(root)?;
    let logical = segments.iter().fold(real_root.clone(), |p, s| p.join(s));
    match std::fs::symlink_metadata(&logical) {
        Ok(_) => {}
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Err(FilesError::NotFound),
        Err(e) => return Err(e.into()),
    }
    // 끊긴 링크는 canonicalize가 실패한다.
    let real = dunce::canonicalize(&logical).map_err(|_| FilesError::Escapes)?;
    let real_rel = paths::relative_to(&real, &real_root).ok_or(FilesError::Escapes)?;
    if real_rel.is_empty() {
        return Err(FilesError::NotAFile);
    }
    let real_segments = memory::check_rel_segments(&real_rel).map_err(|_| FilesError::Escapes)?;
    if real_segments.iter().any(|s| is_git_segment(s)) {
        return Err(FilesError::Escapes);
    }
    if !real.is_file() {
        return Err(FilesError::NotAFile);
    }
    // 목록에 안 나오는 파일(`.env` 등)은 경로를 알아도 꺼내지 못한다. 링크면 실제 위치도 본다.
    if git::is_ignored(&real_root, rel)?
        || (real_rel != rel && git::is_ignored(&real_root, &real_rel)?)
    {
        return Err(FilesError::Ignored);
    }
    let text = memory::read_text(&real).map_err(|e| FilesError::Io(e.to_string()))?;
    Ok(match text {
        Ok(content) => FileContent {
            path: rel.to_owned(),
            content: Some(content),
            skipped: None,
        },
        Err(reason) => FileContent {
            path: rel.to_owned(),
            content: None,
            skipped: Some(reason),
        },
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::git::tests::init_repo;
    use crate::memory::tests::{dir_link, file_link};
    use crate::process::command;
    use std::fs;

    fn git(repo: &Path, args: &[&str]) {
        let ok = command("git")
            .arg("-C")
            .arg(repo)
            .args(args)
            .status()
            .unwrap()
            .success();
        assert!(ok, "git {args:?}");
    }

    /// `<tmp>/app` 저장소: 추적 파일, 새 파일, 무시 파일(`.env`, `target/`). 그 옆 `<tmp>/outside`.
    fn setup() -> (tempfile::TempDir, PathBuf, PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let repo = init_repo(dir.path());
        fs::create_dir_all(repo.join("src")).unwrap();
        fs::create_dir_all(repo.join("target")).unwrap();
        fs::write(repo.join(".gitignore"), ".env\ntarget/\n").unwrap();
        fs::write(repo.join("src").join("main.rs"), "fn main() {}\n").unwrap();
        fs::write(repo.join("README.md"), "hello").unwrap();
        git(&repo, &["-c", "core.autocrlf=false", "add", "."]);
        fs::write(repo.join("new.txt"), "untracked").unwrap();
        fs::write(repo.join(".env"), "SECRET=1").unwrap();
        fs::write(repo.join("target").join("out.bin"), [0u8, 1, 2]).unwrap();
        let outside = dir.path().join("outside");
        fs::create_dir_all(&outside).unwrap();
        fs::write(outside.join("secret.md"), "top secret").unwrap();
        (dir, repo, outside)
    }

    #[test]
    fn list_has_tracked_and_untracked_but_not_ignored() {
        let (_d, repo, _) = setup();
        let l = list(&repo).unwrap();
        assert_eq!(
            l.files,
            vec![".gitignore", "README.md", "new.txt", "src/main.rs"]
        );
        assert!(!l.truncated);
        assert_eq!(l.root, repo);
    }

    #[test]
    fn list_is_truncated_at_limit() {
        let (_d, repo, _) = setup();
        let l = list_with_limit(&repo, 2).unwrap();
        assert_eq!(l.files, vec![".gitignore", "README.md"]);
        assert!(l.truncated);
    }

    #[test]
    fn list_outside_git_is_git_error() {
        let dir = tempfile::tempdir().unwrap();
        assert!(matches!(list(dir.path()), Err(FilesError::Git(_))));
    }

    #[test]
    fn reads_tracked_and_untracked_text() {
        let (_d, repo, _) = setup();
        let f = read(&repo, "src/main.rs").unwrap();
        assert_eq!(f.content.as_deref(), Some("fn main() {}\n"));
        assert_eq!(f.skipped, None);
        assert_eq!(
            read(&repo, "new.txt").unwrap().content.as_deref(),
            Some("untracked")
        );
    }

    #[test]
    fn binary_and_large_files_are_skipped() {
        let (_d, repo, _) = setup();
        fs::write(repo.join("img.bin"), [0u8, 159, 146, 150]).unwrap();
        fs::write(repo.join("big.txt"), vec![b'a'; 1024 * 1024 + 1]).unwrap();
        let bin = read(&repo, "img.bin").unwrap();
        assert_eq!((bin.content, bin.skipped), (None, Some(SkipReason::Binary)));
        let big = read(&repo, "big.txt").unwrap();
        assert_eq!(big.skipped, Some(SkipReason::TooLarge));
    }

    #[test]
    fn ignored_files_cannot_be_read() {
        let (_d, repo, _) = setup();
        assert_eq!(read(&repo, ".env"), Err(FilesError::Ignored));
        assert_eq!(read(&repo, "target/out.bin"), Err(FilesError::Ignored));
    }

    #[test]
    fn bad_paths_are_rejected() {
        let (_d, repo, _) = setup();
        for (rel, want) in [
            ("", FilesError::Path(PathError::Empty)),
            ("/etc/passwd", FilesError::Path(PathError::Absolute)),
            ("../outside/secret.md", FilesError::Path(PathError::Invalid)),
            (
                "src/../../outside/secret.md",
                FilesError::Path(PathError::Invalid),
            ),
            (r"src\main.rs", FilesError::Path(PathError::Invalid)),
            ("C:/Windows/win.ini", FilesError::Path(PathError::Invalid)),
            ("NUL", FilesError::Path(PathError::Invalid)),
            (".git/config", FilesError::GitDir),
            (".GIT/HEAD", FilesError::GitDir),
            ("src/.git/x", FilesError::GitDir),
        ] {
            assert_eq!(read(&repo, rel), Err(want), "{rel}");
        }
    }

    #[test]
    fn missing_and_directory() {
        let (_d, repo, _) = setup();
        assert_eq!(read(&repo, "nope.txt"), Err(FilesError::NotFound));
        assert_eq!(read(&repo, "src"), Err(FilesError::NotAFile));
    }

    #[test]
    fn file_link_to_outside_is_rejected() {
        let (_d, repo, outside) = setup();
        if file_link(&outside.join("secret.md"), &repo.join("evil.md")).is_none() {
            return;
        }
        assert_eq!(read(&repo, "evil.md"), Err(FilesError::Escapes));
    }

    #[test]
    fn file_link_to_ignored_file_is_rejected() {
        let (_d, repo, _) = setup();
        if file_link(&repo.join(".env"), &repo.join("env.txt")).is_none() {
            return;
        }
        assert_eq!(read(&repo, "env.txt"), Err(FilesError::Ignored));
    }

    #[test]
    fn dir_link_to_outside_is_rejected() {
        let (_d, repo, outside) = setup();
        dir_link(&outside, &repo.join("ext"));
        assert_eq!(read(&repo, "ext/secret.md"), Err(FilesError::Escapes));
    }

    #[test]
    fn finds_deepest_worktree_containing_the_path() {
        let (d, repo, outside) = setup();
        git(
            &repo,
            &[
                "-c",
                "user.name=t",
                "-c",
                "user.email=t@example.com",
                "-c",
                "commit.gpgsign=false",
                "commit",
                "-q",
                "-m",
                "files",
            ],
        );
        let wt = d.path().join("app-feat");
        git::add_worktree(&repo, &wt, "feat").unwrap();
        let norm = |p: &Path| paths::compare_key(p);

        let got = find_worktree(&repo, &repo).unwrap();
        assert_eq!(norm(&got), norm(&repo));
        let got = find_worktree(&repo, &repo.join("src")).unwrap();
        assert_eq!(norm(&got), norm(&repo));
        let got = find_worktree(&repo, &wt).unwrap();
        assert_eq!(norm(&got), norm(&wt));

        assert_eq!(find_worktree(&repo, &outside), Err(FilesError::NotWorktree));
        assert_eq!(
            find_worktree(&repo, Path::new("relative/path")),
            Err(FilesError::NotWorktree)
        );
    }
}
