//! 읽기 전용 파일 API: worktree 하나의 파일 목록과 텍스트 파일 내용 (DESIGN.md 7장 4번).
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
    #[error("file type is not supported")]
    Unsupported,
    #[error("file is too large")]
    TooLarge,
    #[error("base is not a commit")]
    BadBase,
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
    /// `files` 중 커밋 안 된 변경이 있는 것. 같은 모양, 정렬.
    pub changed: Vec<String>,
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
    // 보통은 git 한 번으로 끝낸다. 실패했거나 bare가 섞였으면 git 작업 폴더인지 따로 본다.
    let found = git::worktrees(project);
    let sure = found.as_ref().is_ok_and(|l| l.iter().all(|w| !w.bare));
    // git 아닌 프로젝트는 그 폴더 하나가 worktree다.
    if !sure && !git::is_repo(project) {
        let root = paths::normalize(project);
        return match paths::is_within(requested, &root) {
            true => Ok(root),
            false => Err(FilesError::NotWorktree),
        };
    }
    // 돌려주는 값은 요청 문자열이 아니라 정규화한 worktree 경로다.
    found?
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
    let repo = git::is_repo(root);
    let mut files: Vec<String> = if repo {
        git::ls_files(root)?
            .split('\0')
            // 끝이 `/`인 것은 안쪽 저장소(디렉터리)다. 파일이 아니므로 뺀다.
            .filter(|p| !p.is_empty() && !p.ends_with('/'))
            .filter(|p| !p.split('/').any(is_git_segment))
            .map(str::to_owned)
            .collect()
    } else {
        walk(root, limit + 1)?
    };
    files.sort();
    files.dedup();
    let truncated = files.len() > limit;
    files.truncate(limit);
    // 변경 표시는 덤이다: git status가 실패해도 목록은 준다.
    let mut changed: Vec<String> = match repo {
        true => git::changed_paths(root).unwrap_or_default(),
        false => Vec::new(),
    };
    changed.retain(|p| files.binary_search(p).is_ok());
    changed.sort();
    changed.dedup();
    Ok(FileListing {
        root: root.to_path_buf(),
        files,
        truncated,
        changed,
    })
}

/// git 아닌 폴더의 파일(`/` 구분 상대 경로)을 `max`개까지. `.`로 시작하는 폴더, `node_modules`, 링크는 건너뛴다.
fn walk(root: &Path, max: usize) -> std::io::Result<Vec<String>> {
    let mut out = Vec::new();
    let mut dirs = vec![(root.to_path_buf(), String::new())];
    while let Some((dir, prefix)) = dirs.pop() {
        let mut entries: Vec<_> = std::fs::read_dir(&dir)?.filter_map(Result::ok).collect();
        entries.sort_by_key(std::fs::DirEntry::file_name);
        for e in entries {
            let Ok(ty) = e.file_type() else { continue };
            let name = e.file_name().to_string_lossy().into_owned();
            let rel = format!("{prefix}{name}");
            if ty.is_file() {
                out.push(rel);
                if out.len() >= max {
                    return Ok(out);
                }
            } else if ty.is_dir() && !name.starts_with('.') && name != "node_modules" {
                dirs.push((e.path(), format!("{rel}/")));
            }
        }
    }
    Ok(out)
}

/// worktree `root` 안의 파일 `rel`을 내줘도 되는지 보고 실제 경로를 돌려준다. 링크를 푼 실제 경로도
/// root 안, `.git` 밖이어야 하고 git 무시 대상이 아니어야 한다. `read`와 `read_raw`가 같이 쓴다.
fn resolve(root: &Path, rel: &str) -> Result<PathBuf, FilesError> {
    let Inside {
        real_root,
        real,
        real_rel,
    } = resolve_inside(root, rel)?;
    // 목록에 안 나오는 파일(`.env` 등)은 경로를 알아도 꺼내지 못한다. 링크면 실제 위치도 본다.
    // git 아닌 폴더에는 무시 규칙이 없다.
    if git::is_repo(&real_root)
        && (git::is_ignored(&real_root, rel)?
            || (real_rel != rel && git::is_ignored(&real_root, &real_rel)?))
    {
        return Err(FilesError::Ignored);
    }
    Ok(real)
}

/// 링크를 푼 실제 위치.
struct Inside {
    real_root: PathBuf,
    real: PathBuf,
    /// `real_root` 기준 상대 경로. 링크를 거쳤으면 요청한 경로와 다르다.
    real_rel: String,
}

/// [`resolve`]에서 git 무시 검사를 뺀 것. git을 띄우지 않는다.
fn resolve_inside(root: &Path, rel: &str) -> Result<Inside, FilesError> {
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
    Ok(Inside {
        real_root,
        real,
        real_rel,
    })
}

/// worktree `root` 안의 텍스트 파일 하나.
pub fn read(root: &Path, rel: &str) -> Result<FileContent, FilesError> {
    read_at(&resolve(root, rel)?, rel)
}

/// [`read`]와 같되, git이 방금 무시 파일을 빼고 내준 경로(`ls-files --exclude-standard`)에만 쓴다.
/// 무시 검사를 다시 하지 않아 git을 띄우지 않는다. 링크는 가리키는 곳이 무시 대상일 수 있어 [`read`]로 읽는다.
pub(crate) fn read_listed(root: &Path, rel: &str) -> Result<FileContent, FilesError> {
    let inside = resolve_inside(root, rel)?;
    if inside.real_rel != rel {
        return read(root, rel);
    }
    read_at(&inside.real, rel)
}

fn read_at(real: &Path, rel: &str) -> Result<FileContent, FilesError> {
    let text = memory::read_text(real).map_err(|e| FilesError::Io(e.to_string()))?;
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

/// 그림 원본 최대 크기.
pub const MAX_RAW_BYTES: u64 = 10 * 1024 * 1024;

/// 그림 파일 원본.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawFile {
    pub content_type: &'static str,
    pub bytes: Vec<u8>,
}

/// 앞 바이트가 그 그림 종류인지.
type MagicCheck = fn(&[u8]) -> bool;

/// 확장자로 고른 그림 종류(`Content-Type`)와 그 앞 바이트 검사.
fn image_type(rel: &str) -> Option<(&'static str, MagicCheck)> {
    let ext = rel.rsplit_once('.')?.1.to_ascii_lowercase();
    Some(match ext.as_str() {
        "png" => ("image/png", |b| b.starts_with(b"\x89PNG\r\n\x1a\n")),
        "jpg" | "jpeg" => ("image/jpeg", |b| b.starts_with(&[0xFF, 0xD8, 0xFF])),
        "gif" => ("image/gif", |b| {
            b.starts_with(b"GIF87a") || b.starts_with(b"GIF89a")
        }),
        "webp" => ("image/webp", |b| {
            b.len() >= 12 && b.starts_with(b"RIFF") && &b[8..12] == b"WEBP"
        }),
        "bmp" => ("image/bmp", |b| b.starts_with(b"BM")),
        _ => return None,
    })
}

/// worktree `root` 안의 그림 파일 하나(png·jpg·gif·webp·bmp). 경로 검사는 `read`와 같다.
/// 다른 종류·앞 바이트가 안 맞으면 `Unsupported`, `MAX_RAW_BYTES` 초과는 `TooLarge`.
pub fn read_raw(root: &Path, rel: &str) -> Result<RawFile, FilesError> {
    use std::io::Read;
    // 종류부터 본다: 그림이 아닌 경로는 파일 시스템을 건드리지 않는다.
    let (content_type, magic_ok) = image_type(rel).ok_or(FilesError::Unsupported)?;
    let real = resolve(root, rel)?;
    let file = std::fs::File::open(&real)?;
    if file.metadata()?.len() > MAX_RAW_BYTES {
        return Err(FilesError::TooLarge);
    }
    let mut bytes = Vec::new();
    file.take(MAX_RAW_BYTES + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 > MAX_RAW_BYTES {
        return Err(FilesError::TooLarge);
    }
    if !magic_ok(&bytes) {
        return Err(FilesError::Unsupported);
    }
    Ok(RawFile {
        content_type,
        bytes,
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
    fn list_marks_changed_files_only() {
        let (_d, repo, _) = setup();
        commit(&repo);
        fs::write(repo.join("README.md"), "changed").unwrap();
        fs::write(repo.join("new.txt"), "untracked").unwrap();
        fs::create_dir_all(repo.join("docs")).unwrap();
        fs::write(repo.join("docs").join("deep.md"), "x").unwrap();
        fs::remove_file(repo.join("src").join("main.rs")).unwrap();
        let l = list(&repo).unwrap();
        // 무시 파일(.env)·지운 파일은 없다.
        assert_eq!(l.changed, vec!["README.md", "docs/deep.md", "new.txt"]);
    }

    #[test]
    fn list_marks_changed_files_in_a_repo_subfolder() {
        // 프로젝트가 저장소 하위 폴더면 git status 경로(저장소 기준)를 그 폴더 기준으로 맞춘다.
        let (_d, repo, _) = setup();
        commit(&repo);
        fs::write(repo.join("README.md"), "changed").unwrap();
        fs::write(repo.join("src").join("main.rs"), "fn main() { }\n").unwrap();
        fs::write(repo.join("src").join("lib.rs"), "").unwrap();
        let l = list(&repo.join("src")).unwrap();
        assert_eq!(l.files, vec!["lib.rs", "main.rs"]);
        assert_eq!(l.changed, vec!["lib.rs", "main.rs"]);
    }

    #[test]
    fn list_changed_is_empty_for_plain_folder() {
        let (_d, root, _) = plain();
        assert!(list(&root).unwrap().changed.is_empty());
    }

    #[test]
    fn list_is_truncated_at_limit() {
        let (_d, repo, _) = setup();
        let l = list_with_limit(&repo, 2).unwrap();
        assert_eq!(l.files, vec![".gitignore", "README.md"]);
        assert!(l.truncated);
    }

    /// git 아닌 `<tmp>/plain`: 파일, 하위 폴더, `.`로 시작하는 폴더, `node_modules`. 그 옆 `<tmp>/outside`.
    fn plain() -> (tempfile::TempDir, PathBuf, PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("plain");
        for d in ["docs", ".cache", "node_modules/m"] {
            fs::create_dir_all(root.join(d)).unwrap();
        }
        fs::write(root.join("a.txt"), "a").unwrap();
        fs::write(root.join("docs").join("b.md"), "b").unwrap();
        fs::write(root.join(".cache").join("c"), "c").unwrap();
        fs::write(root.join("node_modules").join("m").join("i.js"), "i").unwrap();
        let outside = dir.path().join("outside");
        fs::create_dir_all(&outside).unwrap();
        (dir, root, outside)
    }

    #[test]
    fn list_plain_folder_walks_files_without_dot_dirs_and_node_modules() {
        let (_d, root, _) = plain();
        let l = list(&root).unwrap();
        assert_eq!(l.files, vec!["a.txt", "docs/b.md"]);
        assert!(!l.truncated);
    }

    #[test]
    fn list_plain_folder_is_truncated_at_limit() {
        let (_d, root, _) = plain();
        let l = list_with_limit(&root, 1).unwrap();
        assert_eq!(l.files.len(), 1);
        assert!(l.truncated);
    }

    #[test]
    fn reads_plain_folder_file() {
        let (_d, root, _) = plain();
        assert_eq!(
            read(&root, "docs/b.md").unwrap().content.as_deref(),
            Some("b")
        );
    }

    #[test]
    fn plain_folder_is_its_own_only_worktree() {
        let (_d, root, outside) = plain();
        let norm = |p: &Path| paths::compare_key(p);
        let got = find_worktree(&root, &root.join("docs")).unwrap();
        assert_eq!(norm(&got), norm(&root));
        assert_eq!(find_worktree(&root, &outside), Err(FilesError::NotWorktree));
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

    const PNG: &[u8] = b"\x89PNG\r\n\x1a\nrest";

    #[test]
    fn raw_reads_images_with_matching_magic() {
        let (_d, repo, _) = setup();
        fs::write(repo.join("a.png"), PNG).unwrap();
        fs::write(repo.join("b.JPG"), [0xFF, 0xD8, 0xFF, 0xE0]).unwrap();
        fs::write(repo.join("c.gif"), b"GIF89a..").unwrap();
        fs::write(repo.join("d.webp"), b"RIFF\0\0\0\0WEBPVP8 ").unwrap();
        fs::write(repo.join("e.bmp"), b"BM....").unwrap();
        let r = read_raw(&repo, "a.png").unwrap();
        assert_eq!((r.content_type, r.bytes.as_slice()), ("image/png", PNG));
        for (rel, ty) in [
            ("b.JPG", "image/jpeg"),
            ("c.gif", "image/gif"),
            ("d.webp", "image/webp"),
            ("e.bmp", "image/bmp"),
        ] {
            assert_eq!(read_raw(&repo, rel).unwrap().content_type, ty, "{rel}");
        }
    }

    #[test]
    fn raw_rejects_other_types_and_wrong_magic() {
        let (_d, repo, _) = setup();
        fs::write(repo.join("fake.png"), "not a png").unwrap();
        fs::write(repo.join("x.svg"), "<svg/>").unwrap();
        for rel in ["fake.png", "x.svg", "README.md", "noext"] {
            assert_eq!(read_raw(&repo, rel), Err(FilesError::Unsupported), "{rel}");
        }
    }

    #[test]
    fn raw_rejects_too_large() {
        let (_d, repo, _) = setup();
        let mut big = PNG.to_vec();
        big.resize(MAX_RAW_BYTES as usize + 1, 0);
        fs::write(repo.join("big.png"), big).unwrap();
        assert_eq!(read_raw(&repo, "big.png"), Err(FilesError::TooLarge));
    }

    #[test]
    fn raw_uses_the_same_path_checks() {
        let (_d, repo, outside) = setup();
        fs::write(repo.join(".git").join("x.png"), PNG).unwrap();
        fs::write(outside.join("s.png"), PNG).unwrap();
        fs::create_dir_all(repo.join("target")).unwrap();
        fs::write(repo.join("target").join("t.png"), PNG).unwrap();
        assert_eq!(read_raw(&repo, ".git/x.png"), Err(FilesError::GitDir));
        assert_eq!(
            read_raw(&repo, "../outside/s.png"),
            Err(FilesError::Path(PathError::Invalid))
        );
        assert_eq!(read_raw(&repo, "target/t.png"), Err(FilesError::Ignored));
        assert_eq!(read_raw(&repo, "nope.png"), Err(FilesError::NotFound));
        dir_link(&outside, &repo.join("ext"));
        assert_eq!(read_raw(&repo, "ext/s.png"), Err(FilesError::Escapes));
    }

    fn commit(repo: &Path) {
        git(
            repo,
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
    }

    #[test]
    fn finds_deepest_worktree_containing_the_path() {
        let (d, repo, outside) = setup();
        commit(&repo);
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
