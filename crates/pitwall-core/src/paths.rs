//! 경로 처리 유틸. 경로 비교와 pitwall 파일 위치는 모두 여기를 거친다.
//! Windows: 대소문자 무시, `\`와 `/` 통일, `\\?\` 접두사 제거.

use std::path::{Path, PathBuf};

/// 실제 경로로 정규화한다. 경로가 없으면 존재하는 가장 가까운 상위 폴더까지 실제 경로로 풀고
/// 나머지를 붙인다. 그래야 심볼릭 링크(macOS `/var` → `/private/var`)나 8.3 짧은 이름
/// (Windows `RUNNER~1`) 아래의 없는 경로도 같은 키가 나온다.
pub fn normalize(path: &Path) -> PathBuf {
    if let Ok(real) = dunce::canonicalize(path) {
        return real;
    }
    let mut rest = Vec::new();
    let mut cur = path;
    while let Some(parent) = cur.parent() {
        if let Some(name) = cur.file_name() {
            rest.push(name.to_owned());
        }
        if let Ok(real) = dunce::canonicalize(parent) {
            return rest.iter().rev().fold(real, |acc, n| acc.join(n));
        }
        cur = parent;
    }
    dunce::simplified(path).to_path_buf()
}

/// Git Bash가 쓰는 형태(`C:\a\b` → `/c/a/b`). 드라이브 문자로 시작하지 않으면 `None`.
/// Claude Code의 Bash 허용 규칙은 명령 글자 그대로 맞추므로 이 형태도 따로 적어야 한다.
pub fn git_bash_form(path: &Path) -> Option<String> {
    let s = path.to_str()?;
    let b = s.as_bytes();
    if b.len() < 3 || !b[0].is_ascii_alphabetic() || b[1] != b':' || !matches!(b[2], b'\\' | b'/') {
        return None;
    }
    let drive = (b[0] as char).to_ascii_lowercase();
    Some(format!("/{drive}/{}", s[3..].replace('\\', "/")))
}

/// 비교용 문자열 키. 같은 위치면 같은 키가 나온다.
pub fn compare_key(path: &Path) -> String {
    plain_key(&normalize(path))
}

/// 이미 정규화한 경로의 비교 키([`compare_key`]와 같은 모양). 다시 정규화하지 않는다:
/// 긴 경로는 정규화할 때마다 `\\?\`가 다시 붙는다.
pub(crate) fn plain_key(path: &Path) -> String {
    key_with(path, cfg!(windows))
}

/// `windows`: 대소문자를 무시하고 `dunce`가 260자 넘는 경로에 남기는 `\\?\`(`\\?\UNC\`) 접두사를 뗀다.
fn key_with(path: &Path, windows: bool) -> String {
    let s = path.to_string_lossy();
    let s = match (s.strip_prefix(r"\\?\UNC\"), s.strip_prefix(r"\\?\")) {
        (Some(rest), _) if windows => format!(r"\\{rest}"),
        (None, Some(rest)) if windows => rest.to_owned(),
        _ => s.into_owned(),
    };
    let mut s = s.replace('\\', "/");
    while s.len() > 1 && s.ends_with('/') && !s.ends_with(":/") {
        s.pop();
    }
    if windows {
        s = s.to_lowercase();
    }
    s
}

/// `child`가 `parent`와 같거나 그 아래에 있으면 true.
pub fn is_within(child: &Path, parent: &Path) -> bool {
    is_within_key(&compare_key(child), &compare_key(parent))
}

pub(crate) fn is_within_key(child: &str, parent: &str) -> bool {
    child == parent
        || child
            .strip_prefix(parent)
            .is_some_and(|rest| rest.starts_with('/') || parent.ends_with('/'))
}

/// `child`를 `parent` 기준 상대 경로(`/` 구분, 원래 대소문자 유지)로 바꾼다.
/// 둘 다 정규화한 뒤 조각 단위로 비교한다 (Windows는 대소문자 무시). 밖이면 None, 같으면 "".
pub fn relative_to(child: &Path, parent: &Path) -> Option<String> {
    relative_with(&normalize(child), &normalize(parent), cfg!(windows))
}

/// [`relative_to`]와 같지만 디스크를 보지 않는다 (정규화하지 않는다). 이미 정규화한 `parent`와
/// 그 아래에서 온 경로(파일 감시 이벤트 등)를 많이 비교할 때 쓴다.
pub fn relative_to_lexical(child: &Path, parent: &Path) -> Option<String> {
    relative_with(child, parent, cfg!(windows))
}

fn relative_with(child: &Path, parent: &Path, case_insensitive: bool) -> Option<String> {
    let same = |a: &std::ffi::OsStr, b: &std::ffi::OsStr| {
        let (a, b) = (a.to_string_lossy(), b.to_string_lossy());
        let (a, b) = (a.replace('\\', "/"), b.replace('\\', "/"));
        if case_insensitive {
            a.to_lowercase() == b.to_lowercase()
        } else {
            a == b
        }
    };
    let mut rest = child.components();
    for p in parent.components() {
        let c = rest.next()?;
        if !same(c.as_os_str(), p.as_os_str()) {
            return None;
        }
    }
    let parts: Vec<String> = rest
        .map(|c| c.as_os_str().to_string_lossy().into_owned())
        .collect();
    Some(parts.join("/"))
}

/// 사용자 홈 디렉터리.
pub fn home_dir() -> Option<PathBuf> {
    std::env::home_dir()
}

/// pitwall 데이터 폴더. 기본 `~/.pitwall`, `PITWALL_HOME`으로 바꿀 수 있다 (테스트용).
pub fn pitwall_home() -> PathBuf {
    match std::env::var_os("PITWALL_HOME") {
        Some(dir) if !dir.is_empty() => PathBuf::from(dir),
        _ => home_dir()
            .unwrap_or_else(|| PathBuf::from("."))
            .join(".pitwall"),
    }
}

/// Claude Code 사용자 폴더. `CLAUDE_CONFIG_DIR`가 있고 비어 있지 않으면 그 폴더, 아니면 `~/.claude`.
pub fn claude_home() -> Option<PathBuf> {
    claude_home_from(std::env::var_os("CLAUDE_CONFIG_DIR"), home_dir())
}

/// [`claude_home`] 계산 (환경을 직접 읽지 않는 순수 함수).
pub fn claude_home_from(
    config_dir: Option<std::ffi::OsString>,
    home: Option<PathBuf>,
) -> Option<PathBuf> {
    match config_dir.filter(|d| !d.is_empty()) {
        Some(dir) => Some(PathBuf::from(dir)),
        None => home.map(|h| h.join(".claude")),
    }
}

/// Claude Code 사용자 전역 설정 파일 위치: [`claude_home`] 아래 `settings.json`.
/// `CLAUDE_CONFIG_DIR`를 쓰면 Claude Code는 `~/.claude/settings.json`이 아니라 그 폴더의 것을 읽는다.
pub fn claude_user_settings() -> Option<PathBuf> {
    claude_user_settings_from(std::env::var_os("CLAUDE_CONFIG_DIR"), home_dir())
}

/// [`claude_user_settings`] 계산 (환경을 직접 읽지 않는 순수 함수).
pub fn claude_user_settings_from(
    config_dir: Option<std::ffi::OsString>,
    home: Option<PathBuf>,
) -> Option<PathBuf> {
    claude_home_from(config_dir, home).map(|h| h.join("settings.json"))
}

/// Codex CLI 사용자 폴더. `CODEX_HOME`이 있고 비어 있지 않으면 그 폴더, 아니면 `~/.codex` (DESIGN.md 4.8).
pub fn codex_home() -> Option<PathBuf> {
    codex_home_from(std::env::var_os("CODEX_HOME"), home_dir())
}

/// [`codex_home`] 계산 (환경을 직접 읽지 않는 순수 함수).
pub fn codex_home_from(
    codex_home: Option<std::ffi::OsString>,
    home: Option<PathBuf>,
) -> Option<PathBuf> {
    match codex_home.filter(|d| !d.is_empty()) {
        Some(dir) => Some(PathBuf::from(dir)),
        None => home.map(|h| h.join(".codex")),
    }
}

/// 표시용 이름: 경로의 마지막 조각.
pub fn display_name(path: &Path) -> String {
    path.file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| path.to_string_lossy().into_owned())
}

/// Claude Code 트랜스크립트 홈 계산 (환경을 직접 읽지 않는 순수 함수).
/// `config_dir`가 있고 비어 있지 않으면 `<config_dir>/projects`, 아니면 `<home>/.claude/projects`.
/// 세션 복원(M6.3)이 `<projects>/*/<session_id>.jsonl` 파일이 있는지만 볼 때 쓴다 (CLAUDE.md 예외 2).
pub fn projects_dir_from(
    config_dir: Option<std::ffi::OsString>,
    home: Option<PathBuf>,
) -> Option<PathBuf> {
    claude_home_from(config_dir, home).map(|h| h.join("projects"))
}

/// 이 PC의 트랜스크립트 홈: `CLAUDE_CONFIG_DIR/projects` 또는 `~/.claude/projects`.
/// 홈 디렉터리는 [`home_dir`] (Windows는 `USERPROFILE`)로 찾는다.
pub fn claude_projects_dir() -> Option<PathBuf> {
    projects_dir_from(std::env::var_os("CLAUDE_CONFIG_DIR"), home_dir())
}

/// 심볼릭 링크이거나 (Windows) 재분석 지점(정션 포함)이면 true. `md`는 링크를 따라가지 않고
/// 얻은 값(`symlink_metadata`, `DirEntry::metadata`)이어야 한다.
pub fn is_link(md: &std::fs::Metadata) -> bool {
    md.file_type().is_symlink() || is_reparse_point(md)
}

#[cfg(windows)]
fn is_reparse_point(md: &std::fs::Metadata) -> bool {
    use std::os::windows::fs::MetadataExt;
    const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x400;
    md.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
}

#[cfg(not(windows))]
fn is_reparse_point(_md: &std::fs::Metadata) -> bool {
    false
}

/// [`find_link`]가 멈춘 곳. 어느 쪽이든 폴더를 지우면 안 된다.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LinkHit {
    /// 링크·재분석 지점 자체.
    Link(PathBuf),
    /// 읽지 못해 안을 확인하지 못한 폴더·항목.
    Unreadable(PathBuf),
    /// 정한 항목 수를 넘겨 다 훑지 못했다.
    TooMany,
}

/// `dir` 아래(자신 제외)에서 처음 만난 링크·재분석 지점을 찾는다. 링크를 따라가지 않고 찾으면 바로
/// 멈춘다. 다 훑지 못하면(읽을 수 없는 폴더·항목) 그곳을 [`LinkHit::Unreadable`]로 돌려준다.
pub fn find_link(dir: &Path) -> Option<LinkHit> {
    let mut left = usize::MAX;
    link_walk(dir, &mut left)
}

/// [`find_link`]와 같되 항목을 `budget`개까지만 본다. 넘으면 다 훑지 못한 것으로 보고 `true`
/// (목록을 그릴 때 `node_modules` 같은 큰 폴더를 끝까지 훑지 않게, 판단은 막는 쪽으로).
pub fn contains_link_within(dir: &Path, budget: usize) -> bool {
    let mut left = budget;
    link_walk(dir, &mut left).is_some()
}

/// `dir` 아래(자신 제외)의 링크·재분석 지점을 모두 찾는다. 링크 안으로는 들어가지 않는다.
/// 다 훑지 못하면(읽을 수 없는 폴더·항목) 그곳을 [`LinkHit::Unreadable`]로 돌려준다.
pub fn find_links(dir: &Path) -> Result<Vec<PathBuf>, LinkHit> {
    let mut found = Vec::new();
    links_walk(dir, &mut found)?;
    Ok(found)
}

fn links_walk(dir: &Path, found: &mut Vec<PathBuf>) -> Result<(), LinkHit> {
    let unreadable = || LinkHit::Unreadable(dir.to_path_buf());
    let entries = std::fs::read_dir(dir).map_err(|_| unreadable())?;
    for entry in entries {
        let entry = entry.map_err(|_| unreadable())?;
        let path = entry.path();
        let md = entry
            .metadata()
            .map_err(|_| LinkHit::Unreadable(path.clone()))?;
        if is_link(&md) {
            found.push(path);
        } else if md.is_dir() {
            links_walk(&path, found)?;
        }
    }
    Ok(())
}

/// 링크·정션 자체만 지운다. 가리키는 곳은 따라가지 않는다. 지우기 직전 다시 보아 링크가 아니면
/// 지우지 않고 오류를 돌려준다.
pub fn remove_link(path: &Path) -> std::io::Result<()> {
    let md = std::fs::symlink_metadata(path)?;
    if !is_link(&md) {
        return Err(std::io::Error::other("not a link"));
    }
    // Windows: 폴더 링크·정션은 폴더처럼(RemoveDirectory), 파일 링크는 파일처럼 지운다. 둘 다 링크만 없앤다.
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        const FILE_ATTRIBUTE_DIRECTORY: u32 = 0x10;
        if md.file_attributes() & FILE_ATTRIBUTE_DIRECTORY != 0 {
            return std::fs::remove_dir(path);
        }
    }
    std::fs::remove_file(path)
}

fn link_walk(dir: &Path, left: &mut usize) -> Option<LinkHit> {
    let unreadable = || Some(LinkHit::Unreadable(dir.to_path_buf()));
    let Ok(entries) = std::fs::read_dir(dir) else {
        return unreadable();
    };
    for entry in entries {
        let Some(rest) = left.checked_sub(1) else {
            return Some(LinkHit::TooMany);
        };
        *left = rest;
        let Ok(entry) = entry else {
            return unreadable();
        };
        let path = entry.path();
        let Ok(md) = entry.metadata() else {
            return Some(LinkHit::Unreadable(path));
        };
        if is_link(&md) {
            return Some(LinkHit::Link(path));
        }
        if md.is_dir()
            && let Some(hit) = link_walk(&path, left)
        {
            return Some(hit);
        }
    }
    None
}

/// 테스트용 링크: unix는 심볼릭 링크, Windows는 정션(`mklink /J`, 권한 필요 없음).
#[cfg(test)]
pub(crate) fn make_link(target: &Path, link: &Path) {
    #[cfg(unix)]
    std::os::unix::fs::symlink(target, link).unwrap();
    #[cfg(windows)]
    {
        let out = std::process::Command::new("cmd")
            .arg("/C")
            .arg("mklink")
            .arg("/J")
            .arg(link)
            .arg(target)
            .output()
            .unwrap();
        assert!(out.status.success(), "mklink /J failed");
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn git_bash_form_converts_drive_paths_only() {
        assert_eq!(
            git_bash_form(Path::new(
                r"C:\Users\홍 길동\Program Files (x86)\pitwall.exe"
            ))
            .as_deref(),
            Some("/c/Users/홍 길동/Program Files (x86)/pitwall.exe")
        );
        assert_eq!(
            git_bash_form(Path::new("D:/x/p.exe")).as_deref(),
            Some("/d/x/p.exe")
        );
        assert_eq!(git_bash_form(Path::new("/x/pitwall")), None);
        assert_eq!(git_bash_form(Path::new(r"\\srv\share\p.exe")), None);
        assert_eq!(git_bash_form(Path::new("C:")), None);
    }

    /// 정해진 항목 수 안에 다 훑지 못하면 링크가 있다고 본다(막는 쪽).
    #[test]
    fn bounded_link_scan_fails_closed() {
        let dir = tempfile::tempdir().unwrap();
        let deep = dir.path().join("node_modules").join("pkg");
        std::fs::create_dir_all(&deep).unwrap();
        for i in 0..10 {
            std::fs::write(deep.join(format!("f{i}.js")), "x").unwrap();
        }
        assert_eq!(find_link(dir.path()), None);
        assert!(!contains_link_within(dir.path(), 12));
        assert!(
            contains_link_within(dir.path(), 11),
            "12개를 다 보지 못했다"
        );

        let outside = tempfile::tempdir().unwrap();
        let link = dir.path().join("node_modules").join("dep");
        make_link(outside.path(), &link);
        assert!(contains_link_within(dir.path(), 1000));
        assert_eq!(find_link(dir.path()), Some(LinkHit::Link(link)));
    }

    /// 읽지 못한 폴더는 링크와 구별해 알려 준다(막는 것은 같다).
    #[test]
    fn unreadable_dir_is_reported_apart_from_links() {
        let gone = tempfile::tempdir().unwrap().path().join("missing");
        assert_eq!(find_link(&gone), Some(LinkHit::Unreadable(gone.clone())));
    }

    #[test]
    fn windows_keys_ignore_case_and_separators() {
        let a = key_with(Path::new(r"C:\Work\CDP-Backend\"), true);
        let b = key_with(Path::new("c:/work/cdp-backend"), true);
        assert_eq!(a, b);
    }

    #[test]
    fn unix_keys_keep_case() {
        assert_ne!(
            key_with(Path::new("/work/App"), false),
            key_with(Path::new("/work/app"), false)
        );
    }

    /// 260자 넘는 경로는 `\\?\`가 붙어 와도 같은 위치면 같은 키다(프로젝트에 묶인다).
    #[test]
    fn windows_keys_drop_verbatim_prefix() {
        let long = format!(r"C:\Work\{}\wt", "a".repeat(300));
        let plain = key_with(Path::new(&long), true);
        assert_eq!(key_with(Path::new(&format!(r"\\?\{long}")), true), plain);
        assert!(is_within_key(
            &key_with(Path::new(&format!(r"\\?\{long}\src")), true),
            &key_with(Path::new(r"C:\Work"), true)
        ));
        assert_eq!(
            key_with(Path::new(r"\\?\UNC\srv\share\x"), true),
            key_with(Path::new(r"\\srv\share\x"), true)
        );
        // Windows가 아니면 그대로 둔다.
        assert_eq!(key_with(Path::new(r"\\?\x"), false), r"//?/x");
    }

    #[test]
    fn drive_root_keeps_slash() {
        assert_eq!(key_with(Path::new(r"C:\"), true), "c:/");
    }

    #[test]
    fn within_checks_component_boundary() {
        assert!(is_within_key("c:/work/app", "c:/work/app"));
        assert!(is_within_key("c:/work/app/src", "c:/work/app"));
        assert!(!is_within_key("c:/work/app-wt", "c:/work/app"));
        assert!(is_within_key("c:/work", "c:/"));
    }

    #[test]
    fn within_real_dirs() {
        let dir = tempfile::tempdir().unwrap();
        let sub = dir.path().join("a").join("b");
        std::fs::create_dir_all(&sub).unwrap();
        assert!(is_within(&sub, dir.path()));
        assert!(!is_within(dir.path(), &sub));
    }

    #[test]
    fn missing_child_resolves_through_existing_parent() {
        let dir = tempfile::tempdir().unwrap();
        let real = normalize(dir.path());
        let missing = dir.path().join("not").join("yet");
        assert_eq!(normalize(&missing), real.join("not").join("yet"));
        assert!(is_within(&missing, dir.path()));
    }

    /// 링크 아래의 없는 경로도 실제 경로와 같은 키가 나와야 한다 (macOS /var, Windows 8.3 이름).
    #[cfg(unix)]
    #[test]
    fn missing_path_under_symlink_matches_real_path() {
        let dir = tempfile::tempdir().unwrap();
        let real = dir.path().join("real");
        std::fs::create_dir(&real).unwrap();
        let link = dir.path().join("link");
        std::os::unix::fs::symlink(&real, &link).unwrap();
        assert_eq!(
            compare_key(&link.join("src")),
            compare_key(&real.join("src"))
        );
    }

    #[test]
    fn relative_to_keeps_case_and_uses_slashes() {
        let dir = tempfile::tempdir().unwrap();
        let sub = dir.path().join(".claude").join("Commands");
        std::fs::create_dir_all(&sub).unwrap();
        assert_eq!(
            relative_to(&sub.join("Fix.md"), dir.path()).as_deref(),
            Some(".claude/Commands/Fix.md")
        );
        assert_eq!(relative_to(dir.path(), dir.path()).as_deref(), Some(""));
        assert_eq!(relative_to(dir.path(), &sub), None);
        let sibling = dir.path().with_file_name("other-dir");
        assert_eq!(relative_to(&sibling, dir.path()), None);
    }

    #[test]
    fn relative_components_respect_case_rule() {
        let p = Path::new("C:/Work/App/.claude/X.md");
        assert_eq!(
            relative_with(p, Path::new("c:/work/app"), true).as_deref(),
            Some(".claude/X.md")
        );
        assert_eq!(relative_with(p, Path::new("c:/work/app"), false), None);
        assert_eq!(relative_with(p, Path::new("C:/Work/Ap"), true), None);
    }

    #[test]
    fn normalize_strips_verbatim_prefix() {
        let dir = tempfile::tempdir().unwrap();
        let n = normalize(dir.path());
        assert!(!n.to_string_lossy().starts_with(r"\\?\"));
    }

    #[test]
    fn projects_dir_prefers_config_dir_env() {
        assert_eq!(
            projects_dir_from(Some("/cfg".into()), Some("/home/u".into())),
            Some(PathBuf::from("/cfg").join("projects"))
        );
        // 빈 값은 없는 것으로 본다.
        assert_eq!(
            projects_dir_from(Some("".into()), Some("/home/u".into())),
            Some(PathBuf::from("/home/u").join(".claude").join("projects"))
        );
        assert_eq!(
            projects_dir_from(None, Some("/home/u".into())),
            Some(PathBuf::from("/home/u").join(".claude").join("projects"))
        );
        assert_eq!(projects_dir_from(None, None), None);
    }

    /// 사용자 설정 파일은 `CLAUDE_CONFIG_DIR`가 있으면 그 폴더, 없으면 `~/.claude` 아래 `settings.json`.
    #[test]
    fn claude_home_prefers_config_dir_env() {
        assert_eq!(
            claude_home_from(Some("/cfg".into()), Some("/home/u".into())),
            Some(PathBuf::from("/cfg"))
        );
        assert_eq!(
            claude_home_from(Some("".into()), Some("/home/u".into())),
            Some(PathBuf::from("/home/u").join(".claude"))
        );
        assert_eq!(claude_home_from(None, None), None);
        // hook을 Claude Code가 읽지 않는 `~/.claude/settings.json`에 넣지 않는다.
        assert_eq!(
            claude_user_settings_from(Some("/cfg".into()), Some("/home/u".into())),
            Some(PathBuf::from("/cfg").join("settings.json"))
        );
        assert_eq!(
            claude_user_settings_from(None, Some("/home/u".into())),
            Some(
                PathBuf::from("/home/u")
                    .join(".claude")
                    .join("settings.json")
            )
        );
        assert_eq!(claude_user_settings_from(None, None), None);
    }

    #[test]
    fn codex_home_prefers_env() {
        assert_eq!(
            codex_home_from(Some("/cx".into()), Some("/home/u".into())),
            Some(PathBuf::from("/cx"))
        );
        assert_eq!(
            codex_home_from(Some("".into()), Some("/home/u".into())),
            Some(PathBuf::from("/home/u").join(".codex"))
        );
        assert_eq!(codex_home_from(None, None), None);
    }
}
