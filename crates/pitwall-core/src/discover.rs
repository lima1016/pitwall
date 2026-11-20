//! 프로젝트 자동 탐색 (DESIGN.md 6.1). 홈 아래 흔한 개발 폴더에서 git 저장소를 찾는다.
//! 읽기 전용이고, 경로는 홈에서만 만든다 (요청이 통제하는 값 없음).

use std::collections::HashSet;
use std::path::{Path, PathBuf};

use serde::Serialize;

use crate::paths;

/// 후보 최대 개수.
pub const MAX_RESULTS: usize = 100;

/// 루트 폴더의 깊이를 0으로 볼 때 후보를 찾는 최대 깊이 (자식 = 1, 손자 = 2).
const MAX_DEPTH: usize = 2;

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
pub fn discover(home: &Path, registered: &[PathBuf]) -> Vec<Candidate> {
    // 등록된 경로와 이미 낸 경로는 같은 키 집합으로 거른다.
    let mut seen: HashSet<String> = registered.iter().map(|p| paths::compare_key(p)).collect();
    let mut found = Vec::new();
    for root in ROOTS {
        let dir = root.iter().fold(home.to_path_buf(), |acc, n| acc.join(n));
        scan(&dir, 1, &mut seen, &mut found);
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
