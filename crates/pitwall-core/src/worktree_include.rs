//! 새 worktree에 메인 폴더의 무시 파일을 복사한다 (DESIGN.md 4.6 `.worktreeinclude`).
//!
//! 목록은 메인 폴더 맨 위 `.worktreeinclude`(Claude Code와 같은 파일, `.gitignore` 문법). 거기 맞고 git이 무시하는
//! 추적 안 된 파일·폴더만 복사한다. 대상이 이미 있으면 두고, 링크는 따라가지 않는다. 실패해도 세션 시작은 막지 않는다.

use std::path::Path;

use crate::{git, paths};

/// 목록 파일 이름. 메인 폴더 맨 위에만 본다.
pub const INCLUDE_FILE: &str = ".worktreeinclude";

#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct IncludeReport {
    /// 복사한 항목(파일, 또는 폴더 하나를 통째로).
    pub copied: u32,
    /// 복사하지 못하거나 상한을 넘어 건너뛴 항목.
    pub skipped: u32,
}

pub fn copy_included(main: &Path, dest: &Path) -> IncludeReport {
    copy_with_limits(main, dest, Limits::DEFAULT)
}

#[derive(Debug, Clone, Copy)]
struct Limits {
    bytes: u64,
    entries: u32,
    /// 무시 파일 찾기 git 한 번의 시간 제한. 큰 저장소에서 세션 시작을 오래 붙잡지 않게.
    git: std::time::Duration,
}

impl Limits {
    /// 새 worktree 하나에 복사하는 합계. `node_modules` 같은 큰 폴더가 걸려도 PC를 붙잡지 않게.
    const DEFAULT: Self = Self {
        bytes: 256 << 20,
        entries: 10_000,
        git: std::time::Duration::from_secs(10),
    };
}

/// 목록 파일 상한. 이보다 크면 읽지 않는다.
const MAX_INCLUDE_FILE: u64 = 256 << 10;

fn copy_with_limits(main: &Path, dest: &Path, limits: Limits) -> IncludeReport {
    let mut report = IncludeReport::default();
    let list = main.join(INCLUDE_FILE);
    match std::fs::symlink_metadata(&list) {
        Ok(md) if md.is_file() && !paths::is_link(&md) && md.len() <= MAX_INCLUDE_FILE => {}
        _ => return report,
    }
    // 프로젝트가 저장소 맨 위가 아니면 목록 경로와 worktree 경로의 기준이 다르다.
    if !git::is_repo_root(main) {
        return report;
    }
    // git을 못 돌렸으면(시간 초과 포함) 조용히 넘기지 않는다: 앱이 "복사하지 못함"을 보인다.
    let Some(items) = candidates(main, &list, limits.git) else {
        report.skipped = 1;
        return report;
    };
    let mut left = limits;
    for rel in items {
        // 위 폴더가 링크·정션이면 그 너머를 읽거나 쓰게 된다. 양쪽 다 본다.
        if !parents_plain(main, &rel) || !parents_plain(dest, &rel) {
            report.skipped += 1;
            continue;
        }
        let src = main.join(&rel);
        let dst = dest.join(&rel);
        if std::fs::symlink_metadata(&dst).is_ok() {
            continue; // 이미 있으면 둔다
        }
        let Ok(md) = std::fs::symlink_metadata(&src) else {
            report.skipped += 1;
            continue;
        };
        if paths::is_link(&md) {
            report.skipped += 1;
            continue;
        }
        let Some(size) = measure(&src, &md, left) else {
            report.skipped += 1;
            continue;
        };
        if copy_item(&src, &md, &dst).is_ok() {
            left.bytes -= size.bytes;
            left.entries -= size.entries;
            report.copied += 1;
        } else {
            // 만들다 만 것은 지운다. 이 자리는 복사 전에 비어 있었다.
            if md.is_dir() {
                let _ = std::fs::remove_dir_all(&dst);
            } else {
                let _ = std::fs::remove_file(&dst);
            }
            report.skipped += 1;
        }
    }
    report
}

/// 목록 패턴에 맞는 추적 안 된 것 가운데 저장소 규칙으로 무시되는 것(`main` 기준 `/` 경로, 폴더는 통째로).
fn candidates(main: &Path, list: &Path, limit: std::time::Duration) -> Option<Vec<String>> {
    let exclude = format!("--exclude-from={}", list.display());
    let out = git::git_readonly_within(
        main,
        &[
            "-c",
            "core.quotepath=false",
            "ls-files",
            "--others",
            "--ignored",
            &exclude,
            "--directory",
            "-z",
        ],
        limit,
    )
    .ok()?;
    let found: Vec<String> = out
        .split('\0')
        .map(|p| p.trim_end_matches('/'))
        .filter(|p| safe_rel(p))
        .map(str::to_owned)
        .collect();
    if found.is_empty() {
        return Some(found);
    }
    let mut ignored = git::ignored_among(main, &found, limit).ok()?;
    ignored.sort();
    ignored.dedup();
    Some(ignored)
}

/// `rel`의 위 폴더 가운데 `root` 안에 있는 것이 모두 링크가 아닌 진짜 폴더인지(없는 폴더는 괜찮다: 새로 만든다).
fn parents_plain(root: &Path, rel: &str) -> bool {
    let mut at = root.to_path_buf();
    let mut parts: Vec<&str> = rel.split('/').collect();
    parts.pop();
    for part in parts {
        at.push(part);
        match std::fs::symlink_metadata(&at) {
            Ok(md) if paths::is_link(&md) || !md.is_dir() => return false,
            Ok(_) => {}
            Err(_) => return true,
        }
    }
    true
}

/// 비지 않고, 절대 경로·`..`·`.git` 조각이 없다(git이 주는 값이지만 밖으로 쓰지 않게 한 번 더 본다).
fn safe_rel(rel: &str) -> bool {
    !rel.is_empty()
        && !Path::new(rel).is_absolute()
        && rel.split('/').all(|s| {
            !s.is_empty()
                && s != "."
                && s != ".."
                && !s.eq_ignore_ascii_case(".git")
                && !s.contains(':')
        })
}

#[derive(Debug, Clone, Copy, Default)]
struct Size {
    bytes: u64,
    entries: u32,
}

/// 항목 크기. `left`를 넘으면 그 자리에서 멈추고 None. 폴더 안 링크는 세지도 복사하지도 않는다.
fn measure(src: &Path, md: &std::fs::Metadata, left: Limits) -> Option<Size> {
    let mut size = Size::default();
    let mut add = |bytes: u64| {
        size.bytes += bytes;
        size.entries += 1;
        (size.bytes <= left.bytes && size.entries <= left.entries).then_some(())
    };
    if !md.is_dir() {
        add(md.len())?;
        return Some(size);
    }
    let mut stack = vec![src.to_path_buf()];
    while let Some(dir) = stack.pop() {
        for e in std::fs::read_dir(&dir).ok()? {
            let e = e.ok()?;
            let md = e.metadata().ok()?;
            if paths::is_link(&md) {
                continue;
            }
            add(if md.is_dir() { 0 } else { md.len() })?;
            if md.is_dir() {
                stack.push(e.path());
            }
        }
    }
    Some(size)
}

fn copy_item(src: &Path, md: &std::fs::Metadata, dst: &Path) -> std::io::Result<()> {
    if let Some(parent) = dst.parent() {
        std::fs::create_dir_all(parent)?;
    }
    if !md.is_dir() {
        return std::fs::copy(src, dst).map(|_| ());
    }
    std::fs::create_dir(dst)?;
    let mut stack = vec![(src.to_path_buf(), dst.to_path_buf())];
    while let Some((from, to)) = stack.pop() {
        for e in std::fs::read_dir(&from)? {
            let e = e?;
            let md = e.metadata()?;
            if paths::is_link(&md) {
                continue;
            }
            let target = to.join(e.file_name());
            if md.is_dir() {
                std::fs::create_dir(&target)?;
                stack.push((e.path(), target));
            } else {
                std::fs::copy(e.path(), &target)?;
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::path::PathBuf;
    use std::process::Command;

    fn git(repo: &Path, args: &[&str]) {
        let ok = Command::new("git")
            .arg("-C")
            .arg(repo)
            .args([
                "-c",
                "user.name=t",
                "-c",
                "user.email=t@example.com",
                "-c",
                "commit.gpgsign=false",
                "-c",
                "core.autocrlf=false",
            ])
            .args(args)
            .status()
            .unwrap()
            .success();
        assert!(ok, "git {args:?}");
    }

    fn write(root: &Path, rel: &str, body: &str) {
        let p = root.join(rel);
        fs::create_dir_all(p.parent().unwrap()).unwrap();
        fs::write(p, body).unwrap();
    }

    /// 메인 폴더(커밋 하나)와 그 worktree.
    fn setup(gitignore: &str, include: Option<&str>) -> (tempfile::TempDir, PathBuf, PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let main = dir.path().join("app");
        fs::create_dir_all(&main).unwrap();
        git(&main, &["init", "-q"]);
        write(&main, ".gitignore", gitignore);
        write(&main, "tracked.txt", "t\n");
        git(&main, &["add", "-A"]);
        git(&main, &["commit", "-q", "-m", "init"]);
        if let Some(inc) = include {
            write(&main, INCLUDE_FILE, inc);
        }
        let wt = dir.path().join("app-x");
        git(
            &main,
            &["worktree", "add", "-q", "-b", "x", wt.to_str().unwrap()],
        );
        (dir, main, wt)
    }

    #[test]
    fn copies_ignored_files_and_folders_listed() {
        let (_d, main, wt) = setup(".env\nsecrets/\nbuild/\n", Some(".env\nsecrets/\n"));
        write(&main, ".env", "KEY=1\n");
        write(&main, "secrets/a.json", "{}");
        write(&main, "secrets/deep/b.json", "[]");
        write(&main, "build/out.bin", "x");
        let r = copy_included(&main, &wt);
        assert_eq!(fs::read_to_string(wt.join(".env")).unwrap(), "KEY=1\n");
        assert_eq!(
            fs::read_to_string(wt.join("secrets/deep/b.json")).unwrap(),
            "[]"
        );
        assert!(wt.join("secrets/a.json").exists());
        assert!(!wt.join("build").exists(), "목록에 없는 무시 폴더");
        assert_eq!(r.skipped, 0);
        assert!(r.copied >= 2);
    }

    #[test]
    fn gitignore_patterns_and_comments() {
        let (_d, main, wt) = setup(".env*\n", Some("# 비밀\n.env*\n\n"));
        write(&main, ".env", "a");
        write(&main, ".env.local", "b");
        copy_included(&main, &wt);
        assert!(wt.join(".env").exists());
        assert!(wt.join(".env.local").exists());
    }

    #[test]
    fn only_untracked_ignored_files() {
        let (_d, main, wt) = setup(".env\n", Some(".env\nnotes.txt\ntracked.txt\n"));
        write(&main, ".env", "a");
        write(&main, "notes.txt", "not ignored");
        write(&main, "tracked.txt", "changed in main\n");
        copy_included(&main, &wt);
        assert!(wt.join(".env").exists());
        assert!(
            !wt.join("notes.txt").exists(),
            "무시되지 않은 파일은 복사하지 않는다"
        );
        assert_eq!(fs::read_to_string(wt.join("tracked.txt")).unwrap(), "t\n");
    }

    #[test]
    fn keeps_existing_destination() {
        let (_d, main, wt) = setup(".env\n", Some(".env\n"));
        write(&main, ".env", "main");
        write(&wt, ".env", "mine");
        let r = copy_included(&main, &wt);
        assert_eq!(fs::read_to_string(wt.join(".env")).unwrap(), "mine");
        assert_eq!(r, IncludeReport::default());
    }

    #[test]
    fn no_include_file_does_nothing() {
        let (_d, main, wt) = setup(".env\n", None);
        write(&main, ".env", "a");
        assert_eq!(copy_included(&main, &wt), IncludeReport::default());
        assert!(!wt.join(".env").exists());
    }

    #[test]
    fn include_file_that_is_a_folder_is_ignored() {
        let (_d, main, wt) = setup(".env\n", None);
        fs::create_dir_all(main.join(INCLUDE_FILE)).unwrap();
        write(&main, ".env", "a");
        assert_eq!(copy_included(&main, &wt), IncludeReport::default());
    }

    #[test]
    fn over_budget_items_are_skipped_whole() {
        let (_d, main, wt) = setup(".env\nbig/\n", Some(".env\nbig/\n"));
        write(&main, ".env", "a");
        write(&main, "big/1.bin", &"x".repeat(600));
        write(&main, "big/2.bin", &"x".repeat(600));
        let r = copy_with_limits(
            &main,
            &wt,
            Limits {
                bytes: 1000,
                entries: 100,
                ..Limits::DEFAULT
            },
        );
        assert!(wt.join(".env").exists());
        assert!(!wt.join("big").exists(), "넘으면 폴더를 통째로 건너뛴다");
        assert_eq!(
            r,
            IncludeReport {
                copied: 1,
                skipped: 1
            }
        );

        let (_d2, main, wt) = setup("many/\n", Some("many/\n"));
        for i in 0..5 {
            write(&main, &format!("many/{i}.txt"), "a");
        }
        let r = copy_with_limits(
            &main,
            &wt,
            Limits {
                bytes: 1 << 20,
                entries: 3,
                ..Limits::DEFAULT
            },
        );
        assert!(!wt.join("many").exists());
        assert_eq!(r.skipped, 1);
    }

    #[test]
    fn files_under_a_linked_folder_are_not_read() {
        let (d, main, wt) = setup("config/\n", Some("config/local.json\n"));
        let outside = d.path().join("outside");
        fs::create_dir_all(&outside).unwrap();
        fs::write(outside.join("local.json"), "secret").unwrap();
        crate::paths::make_link(&outside, &main.join("config"));
        let r = copy_included(&main, &wt);
        assert!(
            !wt.join("config").exists(),
            "링크 폴더 아래 파일도 읽지 않는다"
        );
        assert_eq!(r.copied, 0);
        // Windows git은 정션을 폴더로 보고 후보로 내놓는다(건너뜀으로 셈). unix git은 링크를 파일로 봐 후보가 아니다.
        #[cfg(windows)]
        assert!(r.skipped >= 1);
    }

    #[test]
    fn destination_parent_link_is_not_written_through() {
        let (d, main, wt) = setup("config/\n", Some("config/local.json\n"));
        write(&main, "config/local.json", "k");
        let outside = d.path().join("outside");
        fs::create_dir_all(&outside).unwrap();
        crate::paths::make_link(&outside, &wt.join("config"));
        let r = copy_included(&main, &wt);
        assert!(
            !outside.join("local.json").exists(),
            "worktree 밖에 쓰지 않는다"
        );
        assert_eq!(r.skipped, 1);
    }

    #[test]
    fn git_failure_is_reported_as_skipped() {
        let (_d, main, wt) = setup(".env\n", Some(".env\n"));
        write(&main, ".env", "a");
        let zero = Limits {
            git: std::time::Duration::ZERO,
            ..Limits::DEFAULT
        };
        assert_eq!(
            copy_with_limits(&main, &wt, zero),
            IncludeReport {
                copied: 0,
                skipped: 1
            }
        );
    }

    #[test]
    fn subfolder_project_copies_nothing() {
        let (_d, main, wt) = setup("web/.env\n", None);
        write(&main, "web/.worktreeinclude", ".env\n");
        write(&main, "web/.env", "a");
        assert_eq!(
            copy_included(&main.join("web"), &wt),
            IncludeReport::default()
        );
        assert!(
            !wt.join(".env").exists(),
            "저장소 맨 위가 아닌 목록은 경로 기준이 달라 쓰지 않는다"
        );
    }

    #[test]
    fn paths_with_spaces_and_hangul() {
        let (_d, main, wt) = setup("설정 폴더/\n", Some("설정 폴더/\n"));
        write(&main, "설정 폴더/키 파일.txt", "k");
        copy_included(&main, &wt);
        assert_eq!(
            fs::read_to_string(wt.join("설정 폴더/키 파일.txt")).unwrap(),
            "k"
        );
    }

    #[test]
    fn links_are_not_followed() {
        let (d, main, wt) = setup(".env\nlinked/\nkeep/\n", Some(".env\nlinked/\nkeep/\n"));
        write(&main, ".env", "a");
        let outside = d.path().join("outside");
        fs::create_dir_all(&outside).unwrap();
        fs::write(outside.join("secret"), "s").unwrap();
        crate::paths::make_link(&outside, &main.join("linked"));
        write(&main, "keep/a.txt", "k");
        crate::paths::make_link(&outside, &main.join("keep").join("inner"));
        let r = copy_included(&main, &wt);
        assert!(wt.join(".env").exists());
        assert!(!wt.join("linked").exists());
        assert!(wt.join("keep/a.txt").exists());
        assert!(
            !wt.join("keep/inner").exists(),
            "폴더 안 링크도 따라가지 않는다"
        );
        assert_eq!(r.copied, 2, ".env와 keep/");
        // unix git은 링크를 파일로 봐 `linked/` 규칙에 걸리지 않는다(애초에 후보가 아니다).
        #[cfg(windows)]
        assert_eq!(r.skipped, 1);
    }
}
