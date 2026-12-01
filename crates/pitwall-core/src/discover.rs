//! 프로젝트 자동 탐색 (DESIGN.md 6.1). 홈(Windows는 홈의 드라이브 루트 포함) 아래 흔한 개발
//! 폴더와, 사용자가 실제로 쓰는 폴더(등록된 프로젝트·pitwall이 본 세션의 작업 폴더가 있는 곳)에서
//! git 저장소를 찾는다. 읽기 전용이고, 경로는 홈과 서버가 이미 아는 경로에서만 만든다
//! (요청이 통제하는 값 없음).

use std::collections::HashSet;
use std::path::{Path, PathBuf};

use serde::Serialize;

use crate::paths;

/// 후보 최대 개수.
pub const MAX_RESULTS: usize = 100;

/// 루트 폴더의 깊이를 0으로 볼 때 후보를 찾는 최대 깊이 (자식 = 1, 손자 = 2).
const MAX_DEPTH: usize = 2;

/// 등록된 프로젝트·세션 작업 폴더에서 온 추가 루트의 최대 개수.
const MAX_HINT_ROOTS: usize = 20;

/// 홈 아래에서 찾아볼 개발 폴더. 있는 것만 쓴다.
const ROOTS: &[&[&str]] = &[
    &["git"],
    &["Git"],
    &["Projects"],
    &["projects"],
    &["code"],
    &["Code"],
    &["dev"],
    &["src"],
    &["Documents", "GitHub"],
];

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Candidate {
    pub path: PathBuf,
    pub name: String,
}

/// 홈 아래 개발 폴더를 훑어 git 저장소 후보를 만든다. `registered`에 있는 경로는 뺀다.
///
/// Windows에서는 홈이 속한 드라이브 루트(`C:\git` 등)도 같은 이름 목록으로 훑는다.
/// 폴더 이름에 기대지 않도록 `registered`와 `workspaces`(pitwall이 본 세션의 작업 폴더)가 속한
/// 저장소의 상위 폴더도 훑는다 ([`hint_roots`]).
pub fn discover(home: &Path, registered: &[PathBuf], workspaces: &[PathBuf]) -> Vec<Candidate> {
    discover_with(home, drive_root_of(home).as_deref(), registered, workspaces)
}

/// 홈이 속한 드라이브의 루트. 드라이브 개념이 없는 OS나 드라이브 문자가 없는 경로는 `None`.
fn drive_root_of(home: &Path) -> Option<PathBuf> {
    #[cfg(windows)]
    {
        use std::path::{Component, Prefix};
        if let Some(Component::Prefix(p)) = home.components().next()
            && matches!(p.kind(), Prefix::Disk(_) | Prefix::VerbatimDisk(_))
        {
            let mut root = PathBuf::from(p.as_os_str());
            root.push(r"\");
            return Some(root);
        }
    }
    let _ = home;
    None
}

/// `discover`의 본체. `drive_root`를 인자로 받아 테스트에서 임시 폴더로 바꿀 수 있다.
fn discover_with(
    home: &Path,
    drive_root: Option<&Path>,
    registered: &[PathBuf],
    workspaces: &[PathBuf],
) -> Vec<Candidate> {
    // 등록된 경로와 이미 낸 경로는 같은 키 집합으로 거른다.
    let mut seen: HashSet<String> = registered.iter().map(|p| paths::compare_key(p)).collect();
    let mut found = Vec::new();
    for root in ROOTS {
        let dir = root.iter().fold(home.to_path_buf(), |acc, n| acc.join(n));
        scan(&dir, 1, &mut seen, &mut found);
    }
    if let Some(drive) = drive_root {
        // 드라이브 루트에는 한 단계짜리 이름만 의미가 있다 (Documents/GitHub는 홈 전용).
        for root in ROOTS.iter().filter(|r| r.len() == 1) {
            scan(&drive.join(root[0]), 1, &mut seen, &mut found);
        }
    }
    let hints: Vec<PathBuf> = registered.iter().chain(workspaces).cloned().collect();
    let home_key = paths::compare_key(home);
    let drive_key = drive_root.map(paths::compare_key);
    for root in hint_roots(home, &hints) {
        // 홈과 드라이브 루트는 넓으므로 자식만 본다(손자까지 내려가지 않는다).
        let key = paths::compare_key(&root);
        let start = if key == home_key || drive_key.as_deref() == Some(key.as_str()) {
            MAX_DEPTH
        } else {
            1
        };
        scan(&root, start, &mut seen, &mut found);
    }
    found.sort_by(|a, b| {
        a.name
            .to_lowercase()
            .cmp(&b.name.to_lowercase())
            .then_with(|| a.name.cmp(&b.name))
            .then_with(|| a.path.cmp(&b.path))
    });
    found.truncate(MAX_RESULTS);
    found
}

/// `path`가 속한 저장소의 최상위 폴더: `.git`(디렉터리 또는 worktree의 파일)이 있는 가장 가까운
/// 조상(자신 포함). 없으면 None.
fn repo_root(path: &Path) -> Option<&Path> {
    path.ancestors().find(|a| a.join(".git").exists())
}

/// 힌트 경로(등록된 프로젝트, 세션 작업 폴더)에서 더 훑을 루트: 힌트가 속한 저장소 최상위 폴더의
/// 부모. 저장소가 아니거나 저장소가 홈 자신 또는 그 위(예: 홈 전체가 dotfiles 저장소)면 힌트 자신의
/// 부모. 홈보다 위인 폴더(예: `C:\Users`)는 루트로 쓰지 않는다. 처음 나온 순서로 중복 없이
/// [`MAX_HINT_ROOTS`]개까지.
fn hint_roots(home: &Path, hints: &[PathBuf]) -> Vec<PathBuf> {
    let home_key = paths::compare_key(home);
    let mut keys = HashSet::new();
    let mut roots = Vec::new();
    for hint in hints {
        let base = match repo_root(hint) {
            Some(r) if !paths::is_within(home, r) => r,
            _ => hint.as_path(),
        };
        let Some(parent) = base.parent() else {
            continue;
        };
        if parent.as_os_str().is_empty() {
            continue;
        }
        let key = paths::compare_key(parent);
        let above_home = key != home_key && paths::is_within(home, parent);
        if above_home || !keys.insert(key) {
            continue;
        }
        roots.push(parent.to_path_buf());
        if roots.len() == MAX_HINT_ROOTS {
            break;
        }
    }
    roots
}

/// `dir`의 자식 폴더를 본다. `depth`는 자식의 깊이(루트의 자식 = 1).
fn scan(dir: &Path, depth: usize, seen: &mut HashSet<String>, found: &mut Vec<Candidate>) {
    // 없는 폴더, 권한 없음 등은 조용히 건너뛴다.
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        // 심볼릭 링크는 file_type()이 링크 자신을 보므로 디렉터리가 아니다. 따라가지 않는다.
        if !entry.file_type().is_ok_and(|t| t.is_dir()) {
            continue;
        }
        let name = entry.file_name().to_string_lossy().into_owned();
        if name.starts_with('.') || name == "node_modules" {
            continue;
        }
        let path = entry.path();
        if path.join(".git").is_dir() {
            if seen.insert(paths::compare_key(&path)) {
                found.push(Candidate { path, name });
            }
        } else if depth < MAX_DEPTH {
            scan(&path, depth + 1, seen, found);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    /// 기존 테스트는 실제 드라이브 루트(예: C:\git)에 영향받지 않도록 홈만 훑는다.
    fn discover(home: &Path, registered: &[PathBuf]) -> Vec<Candidate> {
        discover_with(home, None, registered, &[])
    }

    #[test]
    fn finds_siblings_of_registered_project_in_any_folder_name() {
        // 이름 목록에 없는 폴더(work/clients)라도 등록된 프로젝트 옆 저장소는 후보다.
        let home = tempfile::tempdir().unwrap();
        let a = repo(home.path(), "work/clients/a");
        repo(home.path(), "work/clients/b");
        repo(home.path(), "work/clients/group/c");
        let found = discover_with(home.path(), None, std::slice::from_ref(&a), &[]);
        assert_eq!(names(&found), ["b", "c"]);
    }

    #[test]
    fn session_workspace_inside_a_repo_points_to_the_repo_parent() {
        // 세션 작업 폴더가 저장소의 하위 폴더여도 저장소 최상위의 부모를 훑는다.
        let home = tempfile::tempdir().unwrap();
        let x = repo(home.path(), "stuff/x");
        repo(home.path(), "stuff/y");
        let sub = x.join("app").join("lib");
        fs::create_dir_all(&sub).unwrap();
        let found = discover_with(home.path(), None, &[], &[sub]);
        assert_eq!(names(&found), ["x", "y"]);
    }

    #[test]
    fn hint_root_equal_to_home_scans_only_its_children() {
        // 홈에 바로 놓인 저장소가 힌트면 홈의 자식만 본다(손자는 보지 않는다).
        let home = tempfile::tempdir().unwrap();
        let r1 = repo(home.path(), "r1");
        repo(home.path(), "r2");
        repo(home.path(), "other/r3");
        let found = discover_with(home.path(), None, &[r1], &[]);
        assert_eq!(names(&found), ["r2"]);
    }

    #[test]
    fn hint_root_equal_to_drive_root_scans_only_its_children() {
        let home = tempfile::tempdir().unwrap();
        let drive = tempfile::tempdir().unwrap();
        let w = repo(drive.path(), "w1");
        repo(drive.path(), "w2");
        repo(drive.path(), "misc/w3");
        let found = discover_with(home.path(), Some(drive.path()), &[], &[w]);
        assert_eq!(names(&found), ["w1", "w2"]);
    }

    #[test]
    fn missing_hint_paths_are_ignored() {
        let home = tempfile::tempdir().unwrap();
        let gone = home.path().join("gone").join("away");
        assert!(discover_with(home.path(), None, &[], &[gone]).is_empty());
    }

    #[test]
    fn hint_roots_are_deduplicated_and_capped() {
        let base = tempfile::tempdir().unwrap();
        let mut hints = Vec::new();
        for i in 0..(MAX_HINT_ROOTS + 5) {
            let dir = base.path().join(format!("p{i:02}"));
            hints.push(dir.join("a"));
            hints.push(dir.join("b"));
        }
        let home = tempfile::tempdir().unwrap();
        let roots = hint_roots(home.path(), &hints);
        assert_eq!(roots.len(), MAX_HINT_ROOTS);
        assert_eq!(roots[0], base.path().join("p00"));
        assert_eq!(roots[1], base.path().join("p01"));
    }

    /// `<home>/<rel>/.git` 디렉터리를 만든다.
    fn repo(home: &Path, rel: &str) -> PathBuf {
        let dir = home.join(rel);
        fs::create_dir_all(dir.join(".git")).unwrap();
        dir
    }

    fn names(found: &[Candidate]) -> Vec<&str> {
        found.iter().map(|c| c.name.as_str()).collect()
    }

    #[test]
    fn finds_repos_up_to_depth_two() {
        let home = tempfile::tempdir().unwrap();
        repo(home.path(), "git/alpha");
        repo(home.path(), "Projects/work/beta");
        repo(home.path(), "Documents/GitHub/gamma");
        // 3단계는 보지 않는다.
        repo(home.path(), "code/a/b/too-deep");
        let found = discover(home.path(), &[]);
        assert_eq!(names(&found), ["alpha", "beta", "gamma"]);
        let alpha = &found[0];
        assert_eq!(alpha.path, home.path().join("git").join("alpha"));
    }

    #[test]
    fn root_without_git_dir_is_not_a_candidate_but_its_children_are() {
        let home = tempfile::tempdir().unwrap();
        repo(home.path(), "dev/one");
        fs::create_dir_all(home.path().join("dev").join("plain")).unwrap();
        // 루트 자신이 저장소여도 후보가 아니다 (자식만 본다).
        fs::create_dir_all(home.path().join("src").join(".git")).unwrap();
        let found = discover(home.path(), &[]);
        assert_eq!(names(&found), ["one"]);
    }

    #[test]
    fn does_not_descend_into_node_modules_hidden_dirs_or_repos() {
        let home = tempfile::tempdir().unwrap();
        repo(home.path(), "git/node_modules/pkg");
        repo(home.path(), "git/.hidden/secret");
        repo(home.path(), "git/outer");
        // 저장소 안의 저장소는 후보에 넣지 않는다.
        repo(home.path(), "git/outer/vendor");
        repo(home.path(), "git/group/ok");
        // 깊이 2 안이어도 node_modules와 숨김 폴더 아래는 제외.
        repo(home.path(), "git/group/node_modules");
        repo(home.path(), "git/group/.cache");
        let found = discover(home.path(), &[]);
        assert_eq!(names(&found), ["ok", "outer"]);
    }

    #[test]
    fn git_file_is_not_a_repo_dir() {
        let home = tempfile::tempdir().unwrap();
        // worktree는 .git이 파일이다. 디렉터리만 후보로 본다.
        let wt = home.path().join("git").join("wt");
        fs::create_dir_all(&wt).unwrap();
        fs::write(wt.join(".git"), "gitdir: elsewhere").unwrap();
        assert!(discover(home.path(), &[]).is_empty());
    }

    #[test]
    fn excludes_registered_projects() {
        let home = tempfile::tempdir().unwrap();
        let a = repo(home.path(), "git/a");
        repo(home.path(), "git/b");
        let found = discover(home.path(), &[a]);
        assert_eq!(names(&found), ["b"]);
    }

    #[test]
    fn registered_path_comparison_ignores_trailing_separator() {
        let home = tempfile::tempdir().unwrap();
        let a = repo(home.path(), "git/a");
        let with_slash = PathBuf::from(format!("{}/", a.display()));
        assert!(discover(home.path(), &[with_slash]).is_empty());
    }

    #[test]
    fn missing_home_or_roots_gives_empty_list() {
        let home = tempfile::tempdir().unwrap();
        assert!(discover(home.path(), &[]).is_empty());
        assert!(discover(&home.path().join("nope"), &[]).is_empty());
    }

    #[test]
    fn sorted_by_name_case_insensitive_then_path() {
        let home = tempfile::tempdir().unwrap();
        repo(home.path(), "git/banana");
        repo(home.path(), "git/Apple");
        repo(home.path(), "code/apple");
        let found = discover(home.path(), &[]);
        assert_eq!(names(&found), ["Apple", "apple", "banana"]);
    }

    #[test]
    fn caps_results() {
        let home = tempfile::tempdir().unwrap();
        for i in 0..(MAX_RESULTS + 20) {
            repo(home.path(), &format!("git/r{i:03}"));
        }
        assert_eq!(discover(home.path(), &[]).len(), MAX_RESULTS);
    }

    #[test]
    fn same_folder_reached_through_two_roots_is_listed_once() {
        // Windows는 git/Git이 같은 폴더다. 다른 OS에서는 하위 폴더로 흉내 낸다:
        // Documents/GitHub 아래 저장소는 Documents를 따로 훑지 않으므로 한 번만 나온다.
        let home = tempfile::tempdir().unwrap();
        repo(home.path(), "git/dup");
        repo(home.path(), "Git/dup");
        let found = discover(home.path(), &[]);
        let dups = found.iter().filter(|c| c.name == "dup").count();
        assert!(dups >= 1);
        if cfg!(windows) || cfg!(target_os = "macos") {
            assert_eq!(dups, 1);
        } else {
            assert_eq!(
                dups, 2,
                "대소문자를 구분하는 파일 시스템에서는 서로 다른 폴더"
            );
        }
    }

    #[test]
    fn scans_drive_root_with_common_names_only() {
        let home = tempfile::tempdir().unwrap();
        let drive = tempfile::tempdir().unwrap();
        repo(home.path(), "git/from-home");
        repo(drive.path(), "git/on-drive");
        repo(drive.path(), "dev/team/deep");
        // Documents/GitHub는 홈 전용이다. 드라이브 루트에서는 보지 않는다.
        repo(drive.path(), "Documents/GitHub/ignored");
        // 이름 목록에 없는 폴더도 보지 않는다.
        repo(drive.path(), "Windows/ignored2");
        let found = discover_with(home.path(), Some(drive.path()), &[], &[]);
        assert_eq!(names(&found), ["deep", "from-home", "on-drive"]);
    }

    #[test]
    fn drive_root_equal_to_home_is_listed_once() {
        let home = tempfile::tempdir().unwrap();
        repo(home.path(), "git/once");
        let found = discover_with(home.path(), Some(home.path()), &[], &[]);
        assert_eq!(names(&found), ["once"]);
    }

    #[test]
    fn registered_projects_are_excluded_on_drive_root_too() {
        let home = tempfile::tempdir().unwrap();
        let drive = tempfile::tempdir().unwrap();
        let a = repo(drive.path(), "git/a");
        repo(drive.path(), "git/b");
        let found = discover_with(home.path(), Some(drive.path()), &[a], &[]);
        assert_eq!(names(&found), ["b"]);
    }

    #[test]
    fn drive_root_of_follows_platform() {
        if cfg!(windows) {
            assert_eq!(
                drive_root_of(Path::new(r"C:\Users\me")),
                Some(PathBuf::from(r"C:\"))
            );
            assert_eq!(
                drive_root_of(Path::new(r"D:\home")),
                Some(PathBuf::from(r"D:\"))
            );
            // 드라이브 문자가 없는 상대 경로는 루트를 알 수 없다.
            assert_eq!(drive_root_of(Path::new("relative")), None);
        } else {
            assert_eq!(drive_root_of(Path::new("/home/me")), None);
        }
    }

    #[cfg(unix)]
    #[test]
    fn does_not_follow_symlinks() {
        let home = tempfile::tempdir().unwrap();
        let real = repo(home.path(), "elsewhere/linked");
        fs::create_dir_all(home.path().join("git")).unwrap();
        std::os::unix::fs::symlink(&real, home.path().join("git").join("link")).unwrap();
        assert!(discover(home.path(), &[]).is_empty());
    }
}
