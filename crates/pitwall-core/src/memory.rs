//! 프로젝트 메모리 파일(`CLAUDE.md`, `CLAUDE.local.md`, `.claude/**`) 읽기·쓰기 (DESIGN.md 6.1, 7장 4번).
//!
//! 경로 규칙은 이 모듈 한 곳에만 둔다. REST와 파일 감시가 같은 검사를 쓴다.
//! - 요청 경로: 프로젝트 루트 기준 상대 경로, `/` 구분. [`check_rel_path`]
//! - 실제 경로: 링크를 푼 경로도 프로젝트 안의 허용된 경로여야 한다. [`resolve`]

use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use serde::Serialize;
use sha2::{Digest, Sha256};

use crate::paths;

pub mod watch;

/// 텍스트 파일로 다루는 최대 크기.
pub const MAX_FILE_BYTES: u64 = 1024 * 1024;
/// `.claude/` 아래를 읽을 때의 한도.
const MAX_DEPTH: usize = 8;
/// 테스트에서는 작게: 한도를 넘는 파일을 만드는 테스트가 Windows에서 파일 500개를 쓰지 않게.
const MAX_FILES: usize = if cfg!(test) { 20 } else { 500 };

const ROOT_FILES: [&str; 2] = ["CLAUDE.md", "CLAUDE.local.md"];
const CLAUDE_DIR: &str = ".claude";
/// Claude Code가 worktree 체크아웃을 두는 `.claude/` 아래 폴더. 메모리 파일이 아니다.
const WORKTREES_DIR: &str = "worktrees";

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum PathError {
    #[error("path is empty")]
    Empty,
    #[error("path must be relative to the project")]
    Absolute,
    #[error("path contains an invalid segment or character")]
    Invalid,
    #[error("only CLAUDE.md, CLAUDE.local.md and files under .claude/ are allowed")]
    NotAllowed,
    #[error("path leaves the allowed memory files through a link")]
    Escapes,
    #[error("path is not a regular file")]
    NotAFile,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum SkipReason {
    Binary,
    TooLarge,
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum MemoryError {
    #[error(transparent)]
    Path(#[from] PathError),
    #[error("not a text file ({0:?})")]
    NotText(SkipReason),
    #[error("content is larger than {MAX_FILE_BYTES} bytes")]
    TooLarge,
    #[error("parent folder does not exist")]
    MissingParent,
    /// 파일이 base_hash 이후에 바뀌었다 (또는 새로 만들려는데 이미 있다).
    #[error("file changed since it was read")]
    Conflict { current_hash: Option<String> },
    #[error("{0}")]
    Io(String),
}

impl From<std::io::Error> for MemoryError {
    fn from(e: std::io::Error) -> Self {
        MemoryError::Io(e.to_string())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct MemoryFile {
    pub path: String,
    pub content: String,
    pub hash: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Skipped {
    pub path: String,
    pub reason: SkipReason,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct MemoryListing {
    pub files: Vec<MemoryFile>,
    pub skipped: Vec<Skipped>,
}

/// 내용 해시: SHA-256 16진수.
pub fn content_hash(bytes: &[u8]) -> String {
    Sha256::digest(bytes)
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

fn eq_name(a: &str, b: &str) -> bool {
    if cfg!(windows) {
        a.eq_ignore_ascii_case(b)
    } else {
        a == b
    }
}

/// Windows 예약 장치 이름 (`CON`, `NUL.txt` 등). 어느 OS에서나 거부해서 규칙을 같게 한다.
fn is_device_name(segment: &str) -> bool {
    let stem = segment.split('.').next().unwrap_or("").to_ascii_uppercase();
    matches!(stem.as_str(), "CON" | "PRN" | "AUX" | "NUL")
        || ((stem.starts_with("COM") || stem.starts_with("LPT"))
            && stem.len() == 4
            && stem.as_bytes()[3].is_ascii_digit())
}

/// 요청 경로 검사. 파일 시스템을 보지 않는다 (지워진 파일의 감시 이벤트에도 쓴다).
pub fn check_rel_path(rel: &str) -> Result<(), PathError> {
    let segments = check_rel_segments(rel)?;
    let allowed = match segments.as_slice() {
        [name] => ROOT_FILES.iter().any(|f| eq_name(f, name)),
        // `.claude` + 폴더 (MAX_DEPTH - 1)단계 + 파일: 목록([`walk`])이 읽는 깊이와 같다.
        [dir, first, ..] => {
            eq_name(dir, CLAUDE_DIR)
                && !eq_name(first, WORKTREES_DIR)
                && segments.len() <= MAX_DEPTH + 1
        }
        [] => false,
    };
    if allowed {
        Ok(())
    } else {
        Err(PathError::NotAllowed)
    }
}

/// 허용 목록과 상관없는 상대 경로 모양 검사. 통과하면 `/`로 나눈 조각들.
/// 메모리 API와 파일 API(`crate::files`)가 같이 쓴다.
pub fn check_rel_segments(rel: &str) -> Result<Vec<&str>, PathError> {
    if rel.is_empty() {
        return Err(PathError::Empty);
    }
    if rel.starts_with('/') {
        return Err(PathError::Absolute);
    }
    // `\`(다른 구분자, UNC), `:`(드라이브, 대체 데이터 스트림), NUL
    if rel.contains(['\\', ':', '\0']) {
        return Err(PathError::Invalid);
    }
    let segments: Vec<&str> = rel.split('/').collect();
    for s in &segments {
        // Windows는 끝의 `.`과 공백을 지워서 해석한다. 다른 이름으로 같은 파일에 닿지 않게 막는다.
        if s.is_empty()
            || *s == "."
            || *s == ".."
            || s.ends_with('.')
            || s.ends_with(' ')
            || is_device_name(s)
        {
            return Err(PathError::Invalid);
        }
    }
    Ok(segments)
}

/// 검사를 통과한 실제 위치.
#[derive(Debug)]
struct Target {
    /// 링크를 푼 경로. 새 파일이면 (실제 부모 폴더)/이름.
    real: PathBuf,
    exists: bool,
}

/// 요청 경로를 실제 경로로 푼다. 링크를 따라간 결과도 프로젝트 안의 허용된 경로여야 한다.
fn resolve(root: &Path, rel: &str) -> Result<Target, MemoryError> {
    check_rel_path(rel)?;
    let root = dunce::canonicalize(root)?;
    let logical = rel.split('/').fold(root.clone(), |p, s| p.join(s));
    let target = match std::fs::symlink_metadata(&logical) {
        Ok(_) => {
            // 끊긴 링크는 canonicalize가 실패한다. 쓰면 링크 너머에 파일이 생기므로 거부.
            let real = dunce::canonicalize(&logical).map_err(|_| PathError::Escapes)?;
            if !real.is_file() {
                return Err(PathError::NotAFile.into());
            }
            Target { real, exists: true }
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            let parent = logical.parent().ok_or(PathError::Invalid)?;
            let name = logical.file_name().ok_or(PathError::Invalid)?;
            let parent = match dunce::canonicalize(parent) {
                Ok(p) if p.is_dir() => p,
                _ => return Err(MemoryError::MissingParent),
            };
            Target {
                real: parent.join(name),
                exists: false,
            }
        }
        Err(e) => return Err(e.into()),
    };
    let real_rel = paths::relative_to(&target.real, &root).ok_or(PathError::Escapes)?;
    check_rel_path(&real_rel).map_err(|_| PathError::Escapes)?;
    Ok(target)
}

/// 텍스트면 내용. 아니면 이유. 파일 API도 같이 쓴다.
pub(crate) fn read_text(path: &Path) -> Result<Result<String, SkipReason>, MemoryError> {
    read_text_from(&mut std::fs::File::open(path)?)
}

/// 이미 연 파일에서 텍스트를 읽는다 (쓰기는 검사한 그 핸들로 읽고 쓴다).
fn read_text_from(file: &mut std::fs::File) -> Result<Result<String, SkipReason>, MemoryError> {
    if file.metadata()?.len() > MAX_FILE_BYTES {
        return Ok(Err(SkipReason::TooLarge));
    }
    // 크기를 본 뒤 파일이 커져도 한도 + 1바이트까지만 읽는다.
    let mut bytes = Vec::new();
    Read::by_ref(file)
        .take(MAX_FILE_BYTES + 1)
        .read_to_end(&mut bytes)?;
    if bytes.len() as u64 > MAX_FILE_BYTES {
        return Ok(Err(SkipReason::TooLarge));
    }
    if bytes.contains(&0) {
        return Ok(Err(SkipReason::Binary));
    }
    Ok(String::from_utf8(bytes).map_err(|_| SkipReason::Binary))
}

/// 메모리 파일 하나를 읽는다. 텍스트가 아니면 `NotText`.
pub fn read(root: &Path, rel: &str) -> Result<MemoryFile, MemoryError> {
    let target = resolve(root, rel)?;
    if !target.exists {
        return Err(MemoryError::Io(format!("{rel} does not exist")));
    }
    let content = read_text(&target.real)?.map_err(MemoryError::NotText)?;
    Ok(MemoryFile {
        path: rel.to_owned(),
        hash: content_hash(content.as_bytes()),
        content,
    })
}

/// 허용된 메모리 파일 목록과 내용. 검사에 걸리는 파일(링크 탈출 등)은 조용히 뺀다.
pub fn list(root: &Path) -> Result<MemoryListing, MemoryError> {
    let root = dunce::canonicalize(root)?;
    let mut candidates: Vec<String> = ROOT_FILES.iter().map(|s| (*s).to_owned()).collect();
    let mut found = Vec::new();
    walk(&root.join(CLAUDE_DIR), CLAUDE_DIR, 0, &mut found);
    found.sort();
    candidates.extend(found);

    let mut listing = MemoryListing::default();
    for rel in candidates {
        let Ok(target) = resolve(&root, &rel) else {
            continue;
        };
        if !target.exists {
            continue;
        }
        match read_text(&target.real) {
            Ok(Ok(content)) => listing.files.push(MemoryFile {
                path: rel,
                hash: content_hash(content.as_bytes()),
                content,
            }),
            Ok(Err(reason)) => listing.skipped.push(Skipped { path: rel, reason }),
            // 읽는 사이에 지워졌거나 권한이 없으면 뺀다.
            Err(_) => {}
        }
    }
    Ok(listing)
}

/// `.claude/` 아래 파일의 상대 경로를 모은다. 디렉터리 링크는 따라가지 않는다.
fn walk(dir: &Path, rel: &str, depth: usize, out: &mut Vec<String>) {
    if depth >= MAX_DEPTH || out.len() >= MAX_FILES {
        return;
    }
    // `.claude` 자체가 링크면 실제 경로가 `.claude/` 밖이므로 읽지 않는다.
    match std::fs::symlink_metadata(dir) {
        Ok(m) if m.is_dir() => {}
        _ => return,
    }
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    let mut entries: Vec<_> = entries.flatten().collect();
    entries.sort_by_key(|e| e.file_name());
    for entry in entries {
        if out.len() >= MAX_FILES {
            return;
        }
        let Some(name) = entry.file_name().to_str().map(str::to_owned) else {
            continue;
        };
        // worktree 체크아웃(`.claude/worktrees/`)은 경로 규칙에서 빠지므로 내려가지도 않는다.
        if depth == 0 && eq_name(&name, WORKTREES_DIR) {
            continue;
        }
        let child = format!("{rel}/{name}");
        let Ok(ft) = entry.file_type() else { continue };
        if ft.is_dir() {
            walk(&entry.path(), &child, depth + 1, out);
        } else if ft.is_file() || ft.is_symlink() {
            // 파일 링크는 resolve가 실제 경로로 다시 검사한다.
            out.push(child);
        }
    }
}

/// 같은 프로세스 안의 쓰기를 한 줄로 세워 검사와 쓰기 사이에 끼어들지 않게 한다.
static WRITE_LOCK: Mutex<()> = Mutex::new(());

/// Windows `CreateFileW`의 `FILE_FLAG_OPEN_REPARSE_POINT`: 마지막 조각이 링크·junction이면 따라가지 않고 그것을 연다.
#[cfg(windows)]
const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x0020_0000;

/// 검사를 통과한 실제 파일(`real`)을 읽기·쓰기로 연다. 검사와 쓰기 사이에 그 자리가 링크로
/// 바뀌었으면 링크 너머를 쓰지 않고 `Escapes`.
/// - Windows: 마지막 조각의 링크를 따라가지 않고 열어, 연 핸들이 보통 파일인지 본다.
/// - Unix: 열기 직전 `lstat`이 보통 파일이고, 연 파일이 그것과 같은 파일(dev, inode)이어야 한다.
/// - 둘 다: 연 뒤 실제 경로를 다시 풀어 그대로인지 본다 (부모 폴더가 링크로 바뀐 경우).
fn open_checked(real: &Path) -> Result<std::fs::File, MemoryError> {
    let mut opts = std::fs::OpenOptions::new();
    opts.read(true).write(true);
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        opts.custom_flags(FILE_FLAG_OPEN_REPARSE_POINT);
    }
    #[cfg(unix)]
    let before = {
        let m = std::fs::symlink_metadata(real)?;
        if !m.file_type().is_file() {
            return Err(PathError::Escapes.into());
        }
        m
    };
    let file = opts.open(real)?;
    let meta = file.metadata()?;
    // Windows에서 링크·junction을 연 핸들은 is_file이 아니다.
    if !meta.file_type().is_file() {
        return Err(PathError::Escapes.into());
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if (meta.dev(), meta.ino()) != (before.dev(), before.ino()) {
            return Err(PathError::Escapes.into());
        }
    }
    if dunce::canonicalize(real).ok().as_deref() != Some(real) {
        return Err(PathError::Escapes.into());
    }
    Ok(file)
}

/// 검사를 통과한 실제 파일을 [`open_checked`]로 열어 내용 해시를 낸다. 핸들은 돌려주기 전에 닫는다
/// (열린 핸들이 있으면 Windows에서 바꿔 넣기가 막힐 수 있다).
fn checked_hash(real: &Path) -> Result<String, MemoryError> {
    let mut file = open_checked(real)?;
    let current = read_text_from(&mut file)?.map_err(MemoryError::NotText)?;
    Ok(content_hash(current.as_bytes()))
}

/// 메모리 파일을 쓴다. 새 해시를 돌려준다.
/// - `base_hash`가 현재 내용 해시와 다르면 `Conflict`.
/// - `base_hash`가 None이면 새 파일 만들기. 이미 있으면 `Conflict`. 부모 폴더는 만들지 않는다.
pub fn write(
    root: &Path,
    rel: &str,
    content: &str,
    base_hash: Option<&str>,
) -> Result<String, MemoryError> {
    write_with(root, rel, content, base_hash, |_| {}, |_| {})
}

/// [`write`] 본체. `after_check`는 검사를 마친 뒤 파일을 열기 전에, `before_replace`는 임시 파일을 쓴 뒤
/// 바꿔 넣기 전 확인 바로 앞에 불린다 (테스트가 그 사이에 파일을 바꿔 본다).
fn write_with(
    root: &Path,
    rel: &str,
    content: &str,
    base_hash: Option<&str>,
    after_check: impl FnOnce(&Path),
    before_replace: impl FnOnce(&Path),
) -> Result<String, MemoryError> {
    if content.len() as u64 > MAX_FILE_BYTES {
        return Err(MemoryError::TooLarge);
    }
    let _guard = WRITE_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let target = resolve(root, rel)?;
    after_check(&target.real);
    if target.exists {
        // 해시 비교는 검사한 핸들로 한다. 경로로 다시 열면 그 사이 바뀐 링크를 따라간다.
        let current_hash = checked_hash(&target.real)?;
        if base_hash != Some(current_hash.as_str()) {
            return Err(MemoryError::Conflict {
                current_hash: Some(current_hash),
            });
        }
        // 같은 폴더의 임시 파일에 쓰고 디스크에 내린 뒤 이름을 바꿔 넣는다: 쓰다 끊겨도 원래 파일이 남는다.
        // 바꿔 넣기 바로 전에 같은 검사를 다시 해서, 그 사이 링크로 바뀌었거나 내용이 바뀌었으면 넣지 않는다.
        // 이름 바꾸기는 그 자리의 링크를 따라가지 않고 링크 자체를 바꾼다.
        let mut recheck: Option<MemoryError> = None;
        let result =
            crate::atomic_file::write_atomic_checked(&target.real, content.as_bytes(), || {
                before_replace(&target.real);
                match checked_hash(&target.real) {
                    Ok(h) if h == current_hash => Ok(()),
                    Ok(h) => {
                        recheck = Some(MemoryError::Conflict {
                            current_hash: Some(h),
                        });
                        Err(std::io::Error::other("changed"))
                    }
                    Err(e) => {
                        recheck = Some(e);
                        Err(std::io::Error::other("changed"))
                    }
                }
            });
        if let Err(e) = result {
            return Err(recheck.unwrap_or_else(|| e.into()));
        }
    } else {
        if base_hash.is_some() {
            return Err(MemoryError::Conflict { current_hash: None });
        }
        // create_new: 그 사이 누가 만들었거나 링크를 놓았으면 따라가지 않고 실패한다.
        let mut f = std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&target.real)
            .map_err(|e| match e.kind() {
                std::io::ErrorKind::AlreadyExists => MemoryError::Conflict { current_hash: None },
                _ => e.into(),
            })?;
        f.write_all(content.as_bytes())?;
    }
    Ok(content_hash(content.as_bytes()))
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::fs;

    /// `<tmp>/app` 프로젝트와 그 옆의 `<tmp>/outside` 폴더.
    fn setup() -> (tempfile::TempDir, PathBuf, PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("app");
        let outside = dir.path().join("outside");
        fs::create_dir_all(root.join(".claude").join("commands")).unwrap();
        fs::create_dir_all(root.join("src")).unwrap();
        fs::create_dir_all(&outside).unwrap();
        fs::write(outside.join("secret.md"), "top secret").unwrap();
        fs::write(root.join("src").join("main.rs"), "fn main() {}").unwrap();
        (dir, root, outside)
    }

    fn hash(s: &str) -> String {
        content_hash(s.as_bytes())
    }

    // ---- 요청 경로 검사 ----

    #[test]
    fn allowed_paths() {
        for ok in [
            "CLAUDE.md",
            "CLAUDE.local.md",
            ".claude/settings.json",
            ".claude/commands/fix.md",
            ".claude/a.b/c.md",
        ] {
            assert_eq!(check_rel_path(ok), Ok(()), "{ok}");
        }
    }

    #[test]
    fn escape_attempts_are_rejected() {
        let cases: &[(&str, PathError)] = &[
            ("", PathError::Empty),
            ("/etc/passwd", PathError::Absolute),
            ("/CLAUDE.md", PathError::Absolute),
            ("C:/Windows/win.ini", PathError::Invalid),
            ("C:CLAUDE.md", PathError::Invalid),
            (r"\\server\share\CLAUDE.md", PathError::Invalid),
            (r"..\CLAUDE.md", PathError::Invalid),
            (r".claude\..\..\x.md", PathError::Invalid),
            ("../CLAUDE.md", PathError::Invalid),
            ("../outside/secret.md", PathError::Invalid),
            (".claude/../src/main.rs", PathError::Invalid),
            (".claude/../../outside/secret.md", PathError::Invalid),
            ("./CLAUDE.md", PathError::Invalid),
            (".claude//x.md", PathError::Invalid),
            (".claude/", PathError::Invalid),
            ("CLAUDE.md:stream", PathError::Invalid),
            ("CLAUDE.md::$DATA", PathError::Invalid),
            ("CLAUDE.md.", PathError::Invalid),
            ("CLAUDE.md ", PathError::Invalid),
            (".claude./x.md", PathError::Invalid),
            (".claude/x\0.md", PathError::Invalid),
            (".claude/CON", PathError::Invalid),
            (".claude/nul.txt", PathError::Invalid),
            (".claude/com1.md", PathError::Invalid),
            (".claude", PathError::NotAllowed),
            ("src/main.rs", PathError::NotAllowed),
            ("README.md", PathError::NotAllowed),
            ("sub/CLAUDE.md", PathError::NotAllowed),
            ("sub/.claude/x.md", PathError::NotAllowed),
            ("CLAUDE.mdx", PathError::NotAllowed),
            // Claude Code worktree 체크아웃은 메모리 파일이 아니다.
            (".claude/worktrees", PathError::NotAllowed),
            (".claude/worktrees/feat/CLAUDE.md", PathError::NotAllowed),
            (
                ".claude/worktrees/feat/target/debug/x.d",
                PathError::NotAllowed,
            ),
            // 목록 한도(MAX_DEPTH)보다 깊은 경로
            (".claude/1/2/3/4/5/6/7/8/x.md", PathError::NotAllowed),
        ];
        for (rel, want) in cases {
            assert_eq!(check_rel_path(rel).as_ref(), Err(want), "{rel:?}");
        }
    }

    #[test]
    fn case_rule_follows_platform() {
        assert_eq!(check_rel_path("claude.md").is_ok(), cfg!(windows));
        assert_eq!(check_rel_path(".Claude/x.md").is_ok(), cfg!(windows));
        // 장치 이름 비슷한 일반 이름은 괜찮다.
        assert_eq!(check_rel_path(".claude/console.md"), Ok(()));
        assert_eq!(check_rel_path(".claude/com10.md"), Ok(()));
        // Windows는 대소문자를 무시해 worktree로 막고, 다른 OS는 `.Claude`라서 막는다.
        assert!(check_rel_path(".Claude/WorkTrees/x/CLAUDE.md").is_err());
        assert_eq!(
            check_rel_path(".claude/WorkTrees/x/CLAUDE.md").is_ok(),
            !cfg!(windows)
        );
    }

    #[test]
    fn depth_rule_matches_listing_limit() {
        // `.claude` + 폴더 7단계 + 파일 = 조각 MAX_DEPTH + 1개까지.
        assert_eq!(check_rel_path(".claude/1/2/3/4/5/6/7/x.md"), Ok(()));
        // `.claude/worktrees` 바로 그 폴더만 막는다. 비슷한 이름이나 더 깊은 곳은 괜찮다.
        assert_eq!(check_rel_path(".claude/worktrees.md"), Ok(()));
        assert_eq!(check_rel_path(".claude/commands/worktrees/x.md"), Ok(()));
    }

    // ---- 목록과 읽기 ----

    #[test]
    fn list_reads_allowed_text_files() {
        let (_d, root, _) = setup();
        fs::write(root.join("CLAUDE.md"), "# app\n").unwrap();
        fs::write(root.join(".claude").join("settings.json"), "{}").unwrap();
        fs::write(root.join(".claude").join("commands").join("fix.md"), "fix").unwrap();
        fs::write(root.join("README.md"), "not memory").unwrap();

        let listing = list(&root).unwrap();
        let paths: Vec<&str> = listing.files.iter().map(|f| f.path.as_str()).collect();
        assert_eq!(
            paths,
            vec![
                "CLAUDE.md",
                ".claude/commands/fix.md",
                ".claude/settings.json"
            ]
        );
        assert_eq!(listing.files[0].content, "# app\n");
        assert_eq!(listing.files[0].hash, hash("# app\n"));
        assert!(listing.skipped.is_empty());
        assert_eq!(read(&root, "CLAUDE.md").unwrap(), listing.files[0]);
    }

    #[test]
    fn binary_and_large_files_are_skipped_with_reason() {
        let (_d, root, _) = setup();
        fs::write(root.join(".claude").join("img.png"), [0x89, b'P', 0, 1]).unwrap();
        fs::write(root.join(".claude").join("latin1.txt"), [0xE9, b'a']).unwrap();
        let big = vec![b'a'; MAX_FILE_BYTES as usize + 1];
        fs::write(root.join("CLAUDE.local.md"), &big).unwrap();

        let listing = list(&root).unwrap();
        assert!(listing.files.is_empty());
        let mut skipped = listing.skipped.clone();
        skipped.sort_by(|a, b| a.path.cmp(&b.path));
        assert_eq!(
            skipped,
            vec![
                Skipped {
                    path: ".claude/img.png".into(),
                    reason: SkipReason::Binary
                },
                Skipped {
                    path: ".claude/latin1.txt".into(),
                    reason: SkipReason::Binary
                },
                Skipped {
                    path: "CLAUDE.local.md".into(),
                    reason: SkipReason::TooLarge
                },
            ]
        );
        assert_eq!(
            read(&root, ".claude/img.png"),
            Err(MemoryError::NotText(SkipReason::Binary))
        );
    }

    #[test]
    fn listing_stops_at_limits() {
        let (_d, root, _) = setup();
        let mut deep = root.join(".claude");
        for i in 0..(MAX_DEPTH + 2) {
            deep = deep.join(format!("d{i}"));
        }
        fs::create_dir_all(&deep).unwrap();
        fs::write(deep.join("too-deep.md"), "x").unwrap();
        let many = root.join(".claude").join("many");
        fs::create_dir_all(&many).unwrap();
        for i in 0..(MAX_FILES + 10) {
            fs::write(many.join(format!("{i:04}.md")), "x").unwrap();
        }
        let listing = list(&root).unwrap();
        assert!(listing.files.len() <= MAX_FILES);
        assert!(
            !listing
                .files
                .iter()
                .any(|f| f.path.ends_with("too-deep.md"))
        );
    }

    #[test]
    fn listing_skips_worktree_checkouts() {
        let (_d, root, _) = setup();
        let wt = root.join(".claude").join("worktrees").join("feat");
        fs::create_dir_all(wt.join(".claude")).unwrap();
        fs::write(wt.join("CLAUDE.md"), "x").unwrap();
        fs::write(wt.join(".claude").join("settings.json"), "{}").unwrap();
        let listing = list(&root).unwrap();
        let paths: Vec<_> = listing.files.iter().map(|f| f.path.as_str()).collect();
        assert!(!paths.iter().any(|p| p.contains("worktrees")), "{paths:?}");
    }

    #[test]
    fn empty_project_lists_nothing() {
        let dir = tempfile::tempdir().unwrap();
        assert_eq!(list(dir.path()).unwrap(), MemoryListing::default());
    }

    // ---- 쓰기와 충돌 검사 ----

    #[test]
    fn write_with_matching_hash_updates_file() {
        let (_d, root, _) = setup();
        fs::write(root.join("CLAUDE.md"), "old").unwrap();
        let new_hash = write(&root, "CLAUDE.md", "new", Some(&hash("old"))).unwrap();
        assert_eq!(new_hash, hash("new"));
        assert_eq!(fs::read_to_string(root.join("CLAUDE.md")).unwrap(), "new");
    }

    #[test]
    fn write_with_stale_hash_is_conflict_and_keeps_file() {
        let (_d, root, _) = setup();
        fs::write(root.join("CLAUDE.md"), "changed by a session").unwrap();
        let err = write(&root, "CLAUDE.md", "mine", Some(&hash("what I read"))).unwrap_err();
        assert_eq!(
            err,
            MemoryError::Conflict {
                current_hash: Some(hash("changed by a session"))
            }
        );
        // 기존 파일에 base_hash 없이 쓰는 것도 충돌이다.
        assert!(matches!(
            write(&root, "CLAUDE.md", "mine", None),
            Err(MemoryError::Conflict { .. })
        ));
        assert_eq!(
            fs::read_to_string(root.join("CLAUDE.md")).unwrap(),
            "changed by a session"
        );
    }

    #[test]
    fn create_new_file_with_null_base_hash() {
        let (_d, root, _) = setup();
        write(&root, "CLAUDE.local.md", "local", None).unwrap();
        assert_eq!(
            fs::read_to_string(root.join("CLAUDE.local.md")).unwrap(),
            "local"
        );
        // 지워진 파일에 base_hash를 주면 충돌 (current_hash 없음).
        assert_eq!(
            write(&root, "CLAUDE.md", "x", Some(&hash("gone"))),
            Err(MemoryError::Conflict { current_hash: None })
        );
        assert!(!root.join("CLAUDE.md").exists());
    }

    #[test]
    fn write_does_not_create_folders() {
        let (_d, root, _) = setup();
        assert_eq!(
            write(&root, ".claude/agents/new.md", "x", None),
            Err(MemoryError::MissingParent)
        );
        assert!(!root.join(".claude").join("agents").exists());
    }

    #[test]
    fn write_rejects_bad_targets() {
        let (_d, root, outside) = setup();
        assert_eq!(
            write(
                &root,
                "../outside/secret.md",
                "x",
                Some(&hash("top secret"))
            ),
            Err(PathError::Invalid.into())
        );
        assert_eq!(
            write(&root, "src/main.rs", "x", None),
            Err(PathError::NotAllowed.into())
        );
        assert_eq!(
            write(&root, ".claude/commands", "x", None),
            Err(PathError::NotAFile.into())
        );
        fs::write(root.join(".claude").join("bin.dat"), [0u8, 1, 2]).unwrap();
        assert_eq!(
            write(&root, ".claude/bin.dat", "x", Some(&hash("\0\u{1}\u{2}"))),
            Err(MemoryError::NotText(SkipReason::Binary))
        );
        let big = "a".repeat(MAX_FILE_BYTES as usize + 1);
        assert_eq!(
            write(&root, "CLAUDE.md", &big, None),
            Err(MemoryError::TooLarge)
        );
        let abs = outside.join("secret.md");
        assert_eq!(
            write(&root, abs.to_str().unwrap(), "x", None).map_err(|e| matches!(
                e,
                MemoryError::Path(PathError::Absolute | PathError::Invalid)
            )),
            Err(true)
        );
        assert_eq!(
            fs::read_to_string(outside.join("secret.md")).unwrap(),
            "top secret"
        );
    }

    // ---- 링크로 탈출하기 ----

    /// 파일 심볼릭 링크. Windows에서 권한(개발자 모드)이 없으면 None.
    pub(crate) fn file_link(target: &Path, link: &Path) -> Option<()> {
        #[cfg(unix)]
        let r = std::os::unix::fs::symlink(target, link);
        #[cfg(windows)]
        let r = std::os::windows::fs::symlink_file(target, link);
        match r {
            Ok(()) => Some(()),
            Err(e) => {
                eprintln!("skip: cannot create symlink: {e}");
                None
            }
        }
    }

    /// 디렉터리 링크. Windows는 관리자 권한이 필요 없는 junction을 쓴다.
    pub(crate) fn dir_link(target: &Path, link: &Path) {
        #[cfg(unix)]
        std::os::unix::fs::symlink(target, link).unwrap();
        #[cfg(windows)]
        {
            let ok = crate::process::command("cmd")
                .arg("/C")
                .arg("mklink")
                .arg("/J")
                .arg(link)
                .arg(target)
                .output()
                .unwrap()
                .status
                .success();
            assert!(ok, "mklink /J failed");
        }
    }

    #[test]
    fn file_symlink_to_outside_is_rejected() {
        let (_d, root, outside) = setup();
        let link = root.join(".claude").join("evil.md");
        if file_link(&outside.join("secret.md"), &link).is_none() {
            return;
        }
        let listing = list(&root).unwrap();
        assert!(listing.files.iter().all(|f| f.content != "top secret"));
        assert!(listing.skipped.iter().all(|s| s.path != ".claude/evil.md"));
        assert_eq!(
            read(&root, ".claude/evil.md"),
            Err(PathError::Escapes.into())
        );
        assert_eq!(
            write(&root, ".claude/evil.md", "pwned", Some(&hash("top secret"))),
            Err(PathError::Escapes.into())
        );
        assert_eq!(
            fs::read_to_string(outside.join("secret.md")).unwrap(),
            "top secret"
        );
    }

    #[test]
    fn root_file_symlink_to_disallowed_inside_file_is_rejected() {
        let (_d, root, _) = setup();
        if file_link(&root.join("src").join("main.rs"), &root.join("CLAUDE.md")).is_none() {
            return;
        }
        assert!(list(&root).unwrap().files.is_empty());
        assert_eq!(
            write(&root, "CLAUDE.md", "x", Some(&hash("fn main() {}"))),
            Err(PathError::Escapes.into())
        );
        assert_eq!(
            fs::read_to_string(root.join("src").join("main.rs")).unwrap(),
            "fn main() {}"
        );
    }

    #[test]
    fn symlink_between_allowed_files_is_fine() {
        let (_d, root, _) = setup();
        fs::write(root.join("CLAUDE.md"), "shared").unwrap();
        if file_link(
            &root.join("CLAUDE.md"),
            &root.join(".claude").join("alias.md"),
        )
        .is_none()
        {
            return;
        }
        assert_eq!(read(&root, ".claude/alias.md").unwrap().content, "shared");
    }

    #[test]
    fn dangling_symlink_is_not_followed_on_create() {
        let (_d, root, outside) = setup();
        let target = outside.join("created.md");
        if file_link(&target, &root.join(".claude").join("new.md")).is_none() {
            return;
        }
        assert_eq!(
            write(&root, ".claude/new.md", "x", None),
            Err(PathError::Escapes.into())
        );
        assert!(!target.exists());
    }

    /// `.claude` 폴더 자체가 밖을 가리키는 링크 (Windows는 junction).
    #[test]
    fn claude_dir_link_to_outside_is_rejected() {
        let (_d, root, outside) = setup();
        fs::remove_dir_all(root.join(".claude")).unwrap();
        dir_link(&outside, &root.join(".claude"));
        assert!(root.join(".claude").join("secret.md").exists());

        let listing = list(&root).unwrap();
        assert_eq!(listing, MemoryListing::default());
        assert_eq!(
            read(&root, ".claude/secret.md"),
            Err(PathError::Escapes.into())
        );
        assert_eq!(
            write(
                &root,
                ".claude/secret.md",
                "pwned",
                Some(&hash("top secret"))
            ),
            Err(PathError::Escapes.into())
        );
        assert_eq!(
            write(&root, ".claude/planted.md", "x", None),
            Err(PathError::Escapes.into())
        );
        assert_eq!(
            fs::read_to_string(outside.join("secret.md")).unwrap(),
            "top secret"
        );
        assert!(!outside.join("planted.md").exists());
    }

    /// `.claude` 아래 하위 폴더 링크: 목록에서 따라가지 않고, 직접 경로로도 거부.
    #[test]
    fn nested_dir_link_to_outside_is_rejected() {
        let (_d, root, outside) = setup();
        dir_link(&outside, &root.join(".claude").join("ext"));
        let listing = list(&root).unwrap();
        assert!(
            listing
                .files
                .iter()
                .all(|f| !f.path.starts_with(".claude/ext"))
        );
        assert_eq!(
            read(&root, ".claude/ext/secret.md"),
            Err(PathError::Escapes.into())
        );
        assert_eq!(
            write(&root, ".claude/ext/new.md", "x", None),
            Err(PathError::Escapes.into())
        );
        assert!(!outside.join("new.md").exists());
    }

    // ---- 검사와 쓰기 사이에 바뀌기 ----

    /// 링크로 쓰는 메모리 파일: 실제 경로가 허용된 곳이면 실제 파일에 쓴다.
    #[test]
    fn write_through_symlink_between_allowed_files_updates_real_file() {
        let (_d, root, _) = setup();
        fs::write(root.join("CLAUDE.md"), "shared").unwrap();
        let alias = root.join(".claude").join("alias.md");
        if file_link(&root.join("CLAUDE.md"), &alias).is_none() {
            return;
        }
        assert_eq!(
            write(&root, ".claude/alias.md", "updated", Some(&hash("shared"))),
            Ok(hash("updated"))
        );
        assert_eq!(
            fs::read_to_string(root.join("CLAUDE.md")).unwrap(),
            "updated"
        );
        assert!(
            fs::symlink_metadata(&alias)
                .unwrap()
                .file_type()
                .is_symlink()
        );
    }

    /// 덮어쓰기는 내용을 통째로 바꾼다 (더 짧은 내용이어도 뒤가 남지 않는다).
    #[test]
    fn overwrite_with_shorter_content_truncates() {
        let (_d, root, _) = setup();
        fs::write(root.join("CLAUDE.md"), "long long content").unwrap();
        assert_eq!(
            write(
                &root,
                "CLAUDE.md",
                "short",
                Some(&hash("long long content"))
            ),
            Ok(hash("short"))
        );
        assert_eq!(fs::read_to_string(root.join("CLAUDE.md")).unwrap(), "short");
    }

    /// 검사를 마친 뒤 파일이 밖을 가리키는 링크로 바뀌면 링크 너머를 쓰지 않는다.
    #[test]
    fn file_swapped_for_link_after_check_is_refused() {
        let (_d, root, outside) = setup();
        // 링크를 만들 수 있는지 먼저 본다 (Windows는 개발자 모드나 관리자 권한이 필요).
        let probe = root.join(".claude").join("probe.md");
        if file_link(&outside.join("secret.md"), &probe).is_none() {
            return;
        }
        fs::remove_file(&probe).unwrap();
        let file = root.join(".claude").join("a.md");
        // 밖의 파일과 내용이 같아 해시 검사로는 걸리지 않는다.
        fs::write(&file, "top secret").unwrap();
        let r = write_with(
            &root,
            ".claude/a.md",
            "pwned",
            Some(&hash("top secret")),
            |real| {
                fs::remove_file(real).unwrap();
                file_link(&outside.join("secret.md"), real).unwrap();
            },
            |_| {},
        );
        assert_eq!(r, Err(PathError::Escapes.into()));
        assert_eq!(
            fs::read_to_string(outside.join("secret.md")).unwrap(),
            "top secret"
        );
    }

    /// 검사를 마친 뒤 부모 폴더가 밖을 가리키는 링크(Windows는 junction)로 바뀌어도 쓰지 않는다.
    #[test]
    fn parent_swapped_for_dir_link_after_check_is_refused() {
        let (_d, root, outside) = setup();
        let sub = root.join(".claude").join("sub");
        fs::create_dir_all(&sub).unwrap();
        fs::write(sub.join("a.md"), "top secret").unwrap();
        fs::write(outside.join("a.md"), "top secret").unwrap();
        let moved = root.join("moved");
        let r = write_with(
            &root,
            ".claude/sub/a.md",
            "pwned",
            Some(&hash("top secret")),
            |_| {
                fs::rename(&sub, &moved).unwrap();
                dir_link(&outside, &sub);
            },
            |_| {},
        );
        assert_eq!(r, Err(PathError::Escapes.into()));
        assert_eq!(
            fs::read_to_string(outside.join("a.md")).unwrap(),
            "top secret"
        );
        assert_eq!(
            fs::read_to_string(moved.join("a.md")).unwrap(),
            "top secret"
        );
    }

    /// 폴더 안 파일 이름들 (임시 파일이 남았는지 본다).
    fn names(dir: &Path) -> Vec<String> {
        let mut v: Vec<String> = fs::read_dir(dir)
            .unwrap()
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect();
        v.sort();
        v
    }

    /// 덮어쓰기는 임시 파일을 거쳐 바꿔 넣는다: 내용은 새것이고 임시 파일이 남지 않는다.
    #[test]
    fn overwrite_leaves_no_temp_files() {
        let (_d, root, _) = setup();
        fs::write(root.join(".claude").join("a.md"), "old").unwrap();
        let before = names(&root.join(".claude"));
        assert_eq!(
            write(&root, ".claude/a.md", "new", Some(&hash("old"))),
            Ok(hash("new"))
        );
        assert_eq!(
            fs::read_to_string(root.join(".claude").join("a.md")).unwrap(),
            "new"
        );
        assert_eq!(names(&root.join(".claude")), before);
    }

    /// 임시 파일을 쓴 뒤 바꿔 넣기 전에 다른 프로그램이 고치면 넣지 않는다: 그 내용이 남고 임시 파일도 지운다.
    #[test]
    fn edit_before_replace_is_conflict_and_cleans_temp() {
        let (_d, root, _) = setup();
        let file = root.join(".claude").join("a.md");
        fs::write(&file, "old").unwrap();
        let before = names(&root.join(".claude"));
        let r = write_with(
            &root,
            ".claude/a.md",
            "mine",
            Some(&hash("old")),
            |_| {},
            |real| fs::write(real, "theirs").unwrap(),
        );
        assert_eq!(
            r,
            Err(MemoryError::Conflict {
                current_hash: Some(hash("theirs"))
            })
        );
        assert_eq!(fs::read_to_string(&file).unwrap(), "theirs");
        assert_eq!(names(&root.join(".claude")), before);
    }

    /// 바꿔 넣기 전에 파일이 밖을 가리키는 링크로 바뀌면 넣지 않고, 링크 너머도 그대로다.
    #[test]
    fn file_swapped_for_link_before_replace_is_refused() {
        let (_d, root, outside) = setup();
        let probe = root.join(".claude").join("probe.md");
        if file_link(&outside.join("secret.md"), &probe).is_none() {
            return;
        }
        fs::remove_file(&probe).unwrap();
        let file = root.join(".claude").join("a.md");
        fs::write(&file, "top secret").unwrap();
        let before = names(&root.join(".claude"));
        let r = write_with(
            &root,
            ".claude/a.md",
            "pwned",
            Some(&hash("top secret")),
            |_| {},
            |real| {
                fs::remove_file(real).unwrap();
                file_link(&outside.join("secret.md"), real).unwrap();
            },
        );
        assert_eq!(r, Err(PathError::Escapes.into()));
        assert_eq!(
            fs::read_to_string(outside.join("secret.md")).unwrap(),
            "top secret"
        );
        assert!(
            fs::symlink_metadata(&file)
                .unwrap()
                .file_type()
                .is_symlink()
        );
        // 임시 파일은 지워지고 원래 있던 것만 남는다.
        assert_eq!(names(&root.join(".claude")), before);
    }

    /// 바꿔 넣기 전에 파일 자리가 밖 폴더를 가리키는 링크(Windows는 junction)로 바뀌어도 넣지 않는다.
    /// 파일 링크를 못 만드는 Windows에서도 도는 같은 시나리오.
    #[test]
    fn file_swapped_for_dir_link_before_replace_is_refused() {
        let (_d, root, outside) = setup();
        let file = root.join(".claude").join("a.md");
        fs::write(&file, "top secret").unwrap();
        let before = names(&root.join(".claude"));
        let r = write_with(
            &root,
            ".claude/a.md",
            "pwned",
            Some(&hash("top secret")),
            |_| {},
            |real| {
                fs::remove_file(real).unwrap();
                dir_link(&outside, real);
            },
        );
        // Unix는 `Escapes`, Windows는 junction을 파일로 열 수 없어 `Io`(접근 거부). 어느 쪽이든 쓰지 않는다.
        assert!(r.is_err(), "{r:?}");
        assert_eq!(names(&outside), vec!["secret.md".to_owned()]);
        assert_eq!(
            fs::read_to_string(outside.join("secret.md")).unwrap(),
            "top secret"
        );
        assert_eq!(names(&root.join(".claude")), before);
    }

    /// 바꿔 넣기 전에 부모 폴더가 밖을 가리키는 링크로 바뀌어도 넣지 않는다.
    #[test]
    fn parent_swapped_for_dir_link_before_replace_is_refused() {
        let (_d, root, outside) = setup();
        let sub = root.join(".claude").join("sub");
        fs::create_dir_all(&sub).unwrap();
        fs::write(sub.join("a.md"), "top secret").unwrap();
        fs::write(outside.join("a.md"), "top secret").unwrap();
        let moved = root.join("moved");
        let r = write_with(
            &root,
            ".claude/sub/a.md",
            "pwned",
            Some(&hash("top secret")),
            |_| {},
            |_| {
                fs::rename(&sub, &moved).unwrap();
                dir_link(&outside, &sub);
            },
        );
        assert_eq!(r, Err(PathError::Escapes.into()));
        assert_eq!(
            fs::read_to_string(outside.join("a.md")).unwrap(),
            "top secret"
        );
        assert_eq!(
            names(&outside),
            vec!["a.md".to_owned(), "secret.md".to_owned()]
        );
        assert_eq!(
            fs::read_to_string(moved.join("a.md")).unwrap(),
            "top secret"
        );
    }

    #[test]
    fn hash_is_sha256_hex() {
        assert_eq!(
            hash(""),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        );
    }
}
