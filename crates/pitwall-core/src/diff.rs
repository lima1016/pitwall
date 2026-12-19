//! 읽기 전용 diff: 기준 브랜치 대비 바뀐 파일과 파일 하나의 hunk (DESIGN.md M6.2).
//!
//! git은 읽기 전용 호출만 한다. 경로 검사는 파일 API(`crate::files`)와 같다.

use std::path::{Path, PathBuf};

use serde::Serialize;

use crate::files::{self, FileContent, FilesError};
use crate::git;
use crate::memory::{self, SkipReason};

/// 목록 최대 개수. 넘으면 자르고 `truncated`.
pub const MAX_DIFF_FILES: usize = 2000;
/// 파일 diff 최대 줄 수. 넘으면 `too_large`.
pub const MAX_DIFF_LINES: usize = 20_000;
/// 요청 base로 오면 "커밋 안 한 것만".
pub const UNCOMMITTED: &str = "HEAD";

/// git의 빈 트리 id(SHA-1 저장소).
const EMPTY_TREE: &str = "4b825dc642cb6eb9a060e54bf8d69288fbee4904";

/// 무엇과 비교하는지. `base: None`이면 커밋 안 한 것만(HEAD와 비교).
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct BaseChoice {
    pub base: Option<String>,
    pub auto: bool,
    /// 앱 메뉴용 후보(있는 것만).
    pub candidates: Vec<String>,
    /// 실제로 비교하는 커밋(또는 `HEAD`).
    #[serde(skip)]
    pub merge_base: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum ChangeKind {
    Added,
    Modified,
    Deleted,
    Renamed,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct DiffEntry {
    pub path: String,
    pub status: ChangeKind,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub old_path: Option<String>,
    pub added: u32,
    pub removed: u32,
    pub binary: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct DiffList {
    pub root: PathBuf,
    #[serde(flatten)]
    pub base: BaseChoice,
    pub files: Vec<DiffEntry>,
    pub truncated: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum LineKind {
    Ctx,
    Add,
    Del,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct DiffLine {
    pub kind: LineKind,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub old_no: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub new_no: Option<u32>,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Hunk {
    pub old_start: u32,
    pub old_lines: u32,
    pub new_start: u32,
    pub new_lines: u32,
    pub lines: Vec<DiffLine>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct FileDiff {
    pub path: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub old_path: Option<String>,
    pub binary: bool,
    pub too_large: bool,
    pub hunks: Vec<Hunk>,
}

/// 기준 고르기. `requested`: 없음·빈 값 = 자동, `HEAD` = 커밋 안 한 것만, 그 밖 = 그 ref.
/// 자동: upstream이 다른 브랜치면 그것 → 후보 중 merge-base 뒤 커밋이 가장 적은 것 → 없으면 커밋 안 한 것만.
pub fn choose_base(root: &Path, requested: Option<&str>) -> Result<BaseChoice, FilesError> {
    choose(root, requested, true)
}

/// 파일 하나의 diff용 기준. 앱은 목록이 고른 기준을 넘기므로 메뉴 후보를 다시 찾지 않는다(git 호출을 줄인다).
pub fn file_base(root: &Path, requested: Option<&str>) -> Result<BaseChoice, FilesError> {
    choose(root, requested, false)
}

fn choose(root: &Path, requested: Option<&str>, menu: bool) -> Result<BaseChoice, FilesError> {
    if !git::is_repo(root) {
        return Err(FilesError::Git(git::GitError(
            "not a git repository".into(),
        )));
    }
    let requested = requested.filter(|r| !r.is_empty());
    let (candidates, up) = if menu || requested.is_none() {
        candidates(root)
    } else {
        (Vec::new(), None)
    };
    // 커밋이 없는 저장소는 HEAD가 없다. 빈 트리와 비교한다.
    let head = match run(root, &["rev-parse", "--verify", "--quiet", "HEAD"]) {
        Ok(_) => UNCOMMITTED,
        Err(_) => EMPTY_TREE,
    };
    let uncommitted = |auto: bool, candidates: Vec<String>| BaseChoice {
        base: None,
        auto,
        candidates,
        merge_base: head.into(),
    };
    match requested {
        Some(UNCOMMITTED) => return Ok(uncommitted(false, candidates)),
        Some(b) => {
            if !git::validate_base(root, b) {
                return Err(FilesError::BadBase);
            }
            let mb = merge_base(root, b).ok_or(FilesError::BadBase)?;
            return Ok(BaseChoice {
                base: Some(b.to_owned()),
                auto: false,
                candidates,
                merge_base: mb,
            });
        }
        None => {}
    }
    // upstream은 거리와 상관없이 고른다. 없으면 HEAD에서 가장 가까운 후보.
    let best = up.or_else(|| {
        candidates
            .iter()
            .filter_map(|c| {
                let n: u32 = run(root, &["rev-list", "--count", &format!("{c}..HEAD")])
                    .ok()?
                    .trim()
                    .parse()
                    .ok()?;
                Some((n, c))
            })
            .min_by_key(|(n, _)| *n)
            .map(|(_, c)| c.clone())
    });
    // 기준 브랜치 자신(`main`에서 `main`)이면 비교할 게 커밋 안 한 것뿐이다. 같은 이름 upstream(`origin/main`)이
    // 있으면 그것과 비교해 아직 올리지 않은 커밋도 보인다(그래야 내보내기 카드가 푸시 단계로 간다).
    let best = match (best, git::current_branch(root)) {
        (Some(b), Some(cur)) if b == cur => same_name_upstream(root).or(Some(b)),
        (best, _) => best,
    };
    Ok(
        match best.and_then(|b| merge_base(root, &b).map(|mb| (b, mb))) {
            Some((b, mb)) => BaseChoice {
                base: Some(b),
                auto: true,
                candidates,
                merge_base: mb,
            },
            None => uncommitted(true, candidates),
        },
    )
}

/// 읽기 전용 git. pathspec은 늘 글자 그대로 본다.
fn run(root: &Path, args: &[&str]) -> Result<String, git::GitError> {
    let mut all = vec!["--literal-pathspecs"];
    all.extend_from_slice(args);
    git::git_readonly(root, &all)
}

fn merge_base(root: &Path, base: &str) -> Option<String> {
    run(root, &["merge-base", base, "HEAD"])
        .ok()
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty())
}

/// 지금 브랜치의 upstream이 다른 이름의 브랜치면 그것(pitwall worktree는 따 온 기준을 upstream으로 둔다).
fn upstream(root: &Path) -> Option<String> {
    let branch = git::current_branch(root)?;
    let up = run(
        root,
        &["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"],
    )
    .ok()?;
    let up = up.trim();
    let same = up == branch || up.strip_prefix("origin/") == Some(branch.as_str());
    (!up.is_empty() && !same).then(|| up.to_owned())
}

/// 지금 브랜치의 upstream이 같은 이름(`main` ↔ `origin/main`)이면 그것.
fn same_name_upstream(root: &Path) -> Option<String> {
    let branch = git::current_branch(root)?;
    let up = run(
        root,
        &["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"],
    )
    .ok()?;
    let up = up.trim();
    (up.strip_prefix("origin/") == Some(branch.as_str())).then(|| up.to_owned())
}

/// 메뉴 후보: upstream(있으면 맨 앞) → `origin/develop`, `develop`, 기본 기준, `origin/main`, `main` 중 있는 것.
/// 두 번째 값은 upstream.
fn candidates(root: &Path) -> (Vec<String>, Option<String>) {
    let existing = run(
        root,
        &[
            "for-each-ref",
            "--format=%(refname:short)",
            "refs/heads/develop",
            "refs/heads/main",
            "refs/remotes/origin/develop",
            "refs/remotes/origin/main",
        ],
    )
    .unwrap_or_default();
    let existing: Vec<&str> = existing.lines().map(str::trim).collect();
    let mut out: Vec<String> = Vec::new();
    let mut push = |c: String| {
        if !c.is_empty() && !out.contains(&c) {
            out.push(c);
        }
    };
    let up = upstream(root);
    if let Some(up) = &up {
        push(up.clone());
    }
    let default = git::default_base(root);
    for c in ["origin/develop", "develop"] {
        if existing.contains(&c) {
            push(c.to_owned());
        }
    }
    if let Some(d) = default {
        push(d);
    }
    for c in ["origin/main", "main"] {
        if existing.contains(&c) {
            push(c.to_owned());
        }
    }
    (out, up)
}

/// 기준 대비 바뀐 파일(커밋 + 커밋 안 함 + 추적 안 된 새 파일). `root` 기준 경로, 정렬.
pub fn list(root: &Path, base: &BaseChoice) -> Result<DiffList, FilesError> {
    let mb = base.merge_base.as_str();
    let status = run(
        root,
        &[
            "diff",
            "--relative",
            "-z",
            "-M",
            "--name-status",
            mb,
            "--",
            ".",
        ],
    )?;
    let numstat = run(
        root,
        &["diff", "--relative", "-z", "-M", "--numstat", mb, "--", "."],
    )?;
    let counts = parse_numstat_z(&numstat);
    let mut files: Vec<DiffEntry> = parse_name_status_z(&status)
        .into_iter()
        .map(|(status, path, old_path)| {
            let (added, removed, binary) = counts.get(&path).copied().unwrap_or((0, 0, false));
            DiffEntry {
                path,
                status,
                old_path,
                added,
                removed,
                binary,
            }
        })
        .collect();
    let untracked = run(root, &["ls-files", "--others", "--exclude-standard", "-z"])?;
    for path in untracked
        .split('\0')
        .filter(|p| !p.is_empty() && !p.ends_with('/'))
    {
        if files.iter().any(|f| f.path == path) {
            continue;
        }
        let (added, binary) = match files::read(root, path) {
            Ok(FileContent {
                content: Some(c), ..
            }) => (c.lines().count() as u32, false),
            Ok(FileContent {
                skipped: Some(SkipReason::Binary),
                ..
            }) => (0, true),
            _ => (0, false),
        };
        files.push(DiffEntry {
            path: path.to_owned(),
            status: ChangeKind::Added,
            old_path: None,
            added,
            removed: 0,
            binary,
        });
    }
    files.retain(|f| !f.path.split('/').any(|s| s.eq_ignore_ascii_case(".git")));
    files.sort_by(|a, b| a.path.cmp(&b.path));
    let truncated = files.len() > MAX_DIFF_FILES;
    files.truncate(MAX_DIFF_FILES);
    Ok(DiffList {
        root: root.to_owned(),
        base: base.clone(),
        files,
        truncated,
    })
}

/// `--name-status -z`: `X\0path\0`, 이름 바뀜은 `Rnn\0old\0new\0`.
fn parse_name_status_z(out: &str) -> Vec<(ChangeKind, String, Option<String>)> {
    let mut v = Vec::new();
    let mut t = out.split('\0');
    while let Some(code) = t.next() {
        let kind = match code.as_bytes().first() {
            Some(b'A') => ChangeKind::Added,
            Some(b'D') => ChangeKind::Deleted,
            Some(b'R') | Some(b'C') => {
                let (Some(old), Some(new)) = (t.next(), t.next()) else {
                    break;
                };
                let kind = if code.starts_with('R') {
                    ChangeKind::Renamed
                } else {
                    ChangeKind::Added
                };
                v.push((
                    kind,
                    new.to_owned(),
                    (kind == ChangeKind::Renamed).then(|| old.to_owned()),
                ));
                continue;
            }
            Some(_) => ChangeKind::Modified,
            None => continue,
        };
        if let Some(path) = t.next().filter(|p| !p.is_empty()) {
            v.push((kind, path.to_owned(), None));
        }
    }
    v
}

/// `--numstat -z`: `a\tr\tpath\0`, 이름 바뀜은 `a\tr\t\0old\0new\0`, 바이너리는 `-\t-`.
fn parse_numstat_z(out: &str) -> std::collections::HashMap<String, (u32, u32, bool)> {
    let mut m = std::collections::HashMap::new();
    let mut t = out.split('\0');
    while let Some(rec) = t.next() {
        let mut parts = rec.splitn(3, '\t');
        let (Some(a), Some(r), Some(path)) = (parts.next(), parts.next(), parts.next()) else {
            continue;
        };
        let path = if path.is_empty() {
            t.next();
            match t.next() {
                Some(new) => new,
                None => break,
            }
        } else {
            path
        };
        let binary = a == "-" && r == "-";
        m.insert(
            path.to_owned(),
            (a.parse().unwrap_or(0), r.parse().unwrap_or(0), binary),
        );
    }
    m
}

/// 파일 하나의 diff(앞뒤 3줄). 추적 안 된 파일은 전체를 더한 줄로 본다.
/// 이름이 바뀐 파일은 [old](목록의 `old_path`)를 함께 줘야 git이 두 경로를 이어 바뀐 줄만 보인다.
pub fn file(
    root: &Path,
    base: &BaseChoice,
    rel: &str,
    old: Option<&str>,
) -> Result<FileDiff, FilesError> {
    file_with_limit(root, base, rel, old, MAX_DIFF_LINES)
}

/// 지운 파일은 디스크에 없으니 경로 모양만 본다(열지 않는다).
fn check_diff_path(rel: &str) -> Result<(), FilesError> {
    let segments = memory::check_rel_segments(rel)?;
    if segments.iter().any(|s| s.eq_ignore_ascii_case(".git")) {
        return Err(FilesError::GitDir);
    }
    Ok(())
}

fn file_with_limit(
    root: &Path,
    base: &BaseChoice,
    rel: &str,
    old: Option<&str>,
    limit: usize,
) -> Result<FileDiff, FilesError> {
    check_diff_path(rel)?;
    if let Some(old) = old {
        check_diff_path(old)?;
    }
    let empty = |binary: bool, too_large: bool| FileDiff {
        path: rel.to_owned(),
        old_path: None,
        binary,
        too_large,
        hunks: Vec::new(),
    };
    let untracked = run(
        root,
        &[
            "ls-files",
            "--others",
            "--exclude-standard",
            "-z",
            "--",
            rel,
        ],
    )?;
    if !untracked.is_empty() {
        return Ok(match files::read(root, rel)? {
            FileContent {
                content: Some(c), ..
            } => {
                let lines: Vec<DiffLine> = c
                    .lines()
                    .enumerate()
                    .map(|(i, l)| DiffLine {
                        kind: LineKind::Add,
                        old_no: None,
                        new_no: Some(i as u32 + 1),
                        text: l.trim_end_matches('\r').to_owned(),
                    })
                    .collect();
                if lines.len() > limit {
                    empty(false, true)
                } else {
                    FileDiff {
                        hunks: vec![Hunk {
                            old_start: 0,
                            old_lines: 0,
                            new_start: 1,
                            new_lines: lines.len() as u32,
                            lines,
                        }],
                        ..empty(false, false)
                    }
                }
            }
            FileContent {
                skipped: Some(SkipReason::Binary),
                ..
            } => empty(true, false),
            _ => empty(false, true),
        });
    }
    let mut args = vec![
        "-c",
        "core.quotepath=false",
        "diff",
        "--relative",
        "-U3",
        "--no-color",
        "--no-ext-diff",
        "-M",
        &base.merge_base,
        "--",
    ];
    args.extend(old);
    args.push(rel);
    let out = run(root, &args)?;
    let old_path = out
        .lines()
        .take_while(|l| !l.starts_with("@@"))
        .find_map(|l| l.strip_prefix("rename from "))
        .map(str::to_owned);
    if out
        .lines()
        .take_while(|l| !l.starts_with("@@"))
        .any(|l| l.starts_with("Binary files ") || l == "GIT binary patch")
    {
        return Ok(FileDiff {
            old_path,
            ..empty(true, false)
        });
    }
    if out.lines().count() > limit {
        return Ok(FileDiff {
            old_path,
            ..empty(false, true)
        });
    }
    Ok(FileDiff {
        old_path,
        hunks: parse_unified(&out),
        ..empty(false, false)
    })
}

/// `@@ -a,b +c,d @@` 묶음으로 나눈다. 머리 줄 앞(diff 헤더)과 `\ No newline` 줄은 버린다.
pub(crate) fn parse_unified(text: &str) -> Vec<Hunk> {
    let mut hunks: Vec<Hunk> = Vec::new();
    let (mut old, mut new) = (0u32, 0u32);
    for raw in text.split('\n') {
        let line = raw.strip_suffix('\r').unwrap_or(raw);
        if let Some(h) = parse_hunk_header(line) {
            old = h.old_start;
            new = h.new_start;
            hunks.push(h);
            continue;
        }
        let Some(h) = hunks.last_mut() else { continue };
        let (kind, rest) = match line.as_bytes().first() {
            Some(b' ') => (LineKind::Ctx, &line[1..]),
            Some(b'+') => (LineKind::Add, &line[1..]),
            Some(b'-') => (LineKind::Del, &line[1..]),
            _ => continue,
        };
        let (old_no, new_no) = match kind {
            LineKind::Ctx => (Some(old), Some(new)),
            LineKind::Add => (None, Some(new)),
            LineKind::Del => (Some(old), None),
        };
        if old_no.is_some() {
            old += 1;
        }
        if new_no.is_some() {
            new += 1;
        }
        h.lines.push(DiffLine {
            kind,
            old_no,
            new_no,
            text: rest.to_owned(),
        });
    }
    hunks
}

fn parse_hunk_header(line: &str) -> Option<Hunk> {
    let rest = line.strip_prefix("@@ -")?;
    let (ranges, _) = rest.split_once(" @@")?;
    let (old, new) = ranges.split_once(" +")?;
    let range = |r: &str| -> Option<(u32, u32)> {
        match r.split_once(',') {
            Some((s, n)) => Some((s.parse().ok()?, n.parse().ok()?)),
            None => Some((r.parse().ok()?, 1)),
        }
    };
    let (old_start, old_lines) = range(old)?;
    let (new_start, new_lines) = range(new)?;
    Some(Hunk {
        old_start,
        old_lines,
        new_start,
        new_lines,
        lines: Vec::new(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::git::tests::init_repo;
    use crate::process::command;
    use std::fs;

    fn git(repo: &Path, args: &[&str]) {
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
                "-c",
                "core.autocrlf=false",
            ])
            .args(args)
            .status()
            .unwrap()
            .success();
        assert!(ok, "git {args:?}");
    }

    fn commit(repo: &Path, file: &str, body: &str, msg: &str) {
        let p = repo.join(file);
        if let Some(dir) = p.parent() {
            fs::create_dir_all(dir).unwrap();
        }
        fs::write(&p, body).unwrap();
        git(repo, &["add", "--", file]);
        git(repo, &["commit", "-q", "-m", msg]);
    }

    /// `main`(base.txt) → `develop`(dev.txt 커밋 1) → 지금 브랜치 `feat/x`(upstream `develop`).
    fn setup() -> (tempfile::TempDir, PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let repo = init_repo(dir.path());
        git(&repo, &["branch", "-M", "main"]);
        commit(&repo, "base.txt", "base\n", "base");
        git(&repo, &["checkout", "-q", "-b", "develop"]);
        commit(&repo, "dev.txt", "dev\n", "dev");
        git(
            &repo,
            &["checkout", "-q", "-b", "feat/x", "--track", "develop"],
        );
        (dir, repo)
    }

    fn paths(l: &DiffList) -> Vec<&str> {
        l.files.iter().map(|f| f.path.as_str()).collect()
    }

    #[test]
    fn auto_base_uses_upstream_when_it_names_another_branch() {
        let (_d, repo) = setup();
        commit(&repo, "a.rs", "a\n", "a");
        let b = choose_base(&repo, None).unwrap();
        assert_eq!(b.base.as_deref(), Some("develop"));
        assert!(b.auto);
        assert_eq!(paths(&list(&repo, &b).unwrap()), ["a.rs"]);
    }

    #[test]
    fn auto_base_picks_nearest_candidate() {
        let (_d, repo) = setup();
        git(&repo, &["checkout", "-q", "-b", "feat/y", "develop"]);
        commit(&repo, "y.rs", "y\n", "y");
        let b = choose_base(&repo, None).unwrap();
        assert_eq!(b.base.as_deref(), Some("develop"));
        assert!(b.candidates.contains(&"main".to_owned()));
    }

    #[test]
    fn base_on_base_branch_uses_its_own_upstream_to_show_unpushed_commits() {
        let (_d, repo) = setup();
        git(&repo, &["checkout", "-q", "develop"]);
        // origin/develop은 한 커밋 뒤(main 위치): dev.txt 커밋은 아직 올리지 않았다.
        git(
            &repo,
            &["update-ref", "refs/remotes/origin/develop", "main"],
        );
        git(
            &repo,
            &[
                "config",
                "remote.origin.url",
                "https://example.invalid/r.git",
            ],
        );
        git(
            &repo,
            &[
                "config",
                "remote.origin.fetch",
                "+refs/heads/*:refs/remotes/origin/*",
            ],
        );
        git(&repo, &["branch", "--set-upstream-to=origin/develop"]);
        let b = choose_base(&repo, None).unwrap();
        assert_eq!(b.base.as_deref(), Some("origin/develop"));
        assert_eq!(paths(&list(&repo, &b).unwrap()), ["dev.txt"]);
    }

    #[test]
    fn base_on_same_branch_falls_to_uncommitted() {
        let (_d, repo) = setup();
        git(&repo, &["checkout", "-q", "develop"]);
        fs::write(repo.join("dev.txt"), "dev2\n").unwrap();
        let b = choose_base(&repo, None).unwrap();
        let l = list(&repo, &b).unwrap();
        assert_eq!(paths(&l), ["dev.txt"]);
        assert_eq!(l.files[0].status, ChangeKind::Modified);
    }

    #[test]
    fn requested_head_is_uncommitted_only() {
        let (_d, repo) = setup();
        commit(&repo, "a.rs", "a\n", "a");
        fs::write(repo.join("b.rs"), "b\n").unwrap();
        let b = choose_base(&repo, Some(UNCOMMITTED)).unwrap();
        assert_eq!(b.base, None);
        assert!(!b.auto);
        assert_eq!(paths(&list(&repo, &b).unwrap()), ["b.rs"]);
    }

    #[test]
    fn requested_base_is_used() {
        let (_d, repo) = setup();
        let b = choose_base(&repo, Some("main")).unwrap();
        assert_eq!(b.base.as_deref(), Some("main"));
        assert_eq!(paths(&list(&repo, &b).unwrap()), ["dev.txt"]);
    }

    #[test]
    fn file_base_with_requested_skips_candidates() {
        let (_d, repo) = setup();
        let b = file_base(&repo, Some("main")).unwrap();
        assert_eq!(b.base.as_deref(), Some("main"));
        assert!(b.candidates.is_empty());
        assert_eq!(
            b.merge_base,
            choose_base(&repo, Some("main")).unwrap().merge_base
        );
        assert_eq!(file_base(&repo, Some("-x")), Err(FilesError::BadBase));
        // 기준을 안 주면 목록과 같이 고른다.
        assert_eq!(
            file_base(&repo, None).unwrap().base.as_deref(),
            Some("develop")
        );
    }

    #[test]
    fn requested_bad_base_is_rejected() {
        let (_d, repo) = setup();
        assert_eq!(choose_base(&repo, Some("-x")), Err(FilesError::BadBase));
        assert_eq!(choose_base(&repo, Some("nope")), Err(FilesError::BadBase));
    }

    #[test]
    fn list_includes_commits_uncommitted_and_untracked() {
        let (_d, repo) = setup();
        commit(&repo, "a.rs", "a\n", "a");
        commit(&repo, "b.rs", "b\n", "b");
        fs::write(repo.join("b.rs"), "b\nb2\n").unwrap();
        fs::write(repo.join("c.rs"), "c1\nc2\nc3\n").unwrap();
        let l = list(&repo, &choose_base(&repo, None).unwrap()).unwrap();
        assert_eq!(paths(&l), ["a.rs", "b.rs", "c.rs"]);
        let c = &l.files[2];
        assert_eq!((c.status, c.added, c.removed), (ChangeKind::Added, 3, 0));
        assert_eq!((l.files[1].added, l.files[1].removed), (2, 0));
    }

    #[test]
    fn list_reports_rename_and_delete() {
        let (_d, repo) = setup();
        git(&repo, &["mv", "dev.txt", "moved.txt"]);
        git(&repo, &["rm", "-q", "base.txt"]);
        git(&repo, &["commit", "-q", "-m", "mv"]);
        let l = list(&repo, &choose_base(&repo, None).unwrap()).unwrap();
        let moved = l.files.iter().find(|f| f.path == "moved.txt").unwrap();
        assert_eq!(moved.status, ChangeKind::Renamed);
        assert_eq!(moved.old_path.as_deref(), Some("dev.txt"));
        let gone = l.files.iter().find(|f| f.path == "base.txt").unwrap();
        assert_eq!(gone.status, ChangeKind::Deleted);
    }

    #[test]
    fn file_renamed_with_edit_shows_only_changed_lines() {
        let (_d, repo) = setup();
        commit(&repo, "old.txt", "1\n2\n3\n4\n5\n6\n7\n", "old");
        git(&repo, &["checkout", "-q", "develop"]);
        git(&repo, &["merge", "-q", "--ff-only", "feat/x"]);
        git(&repo, &["checkout", "-q", "feat/x"]);
        git(&repo, &["mv", "old.txt", "새 파일.txt"]);
        fs::write(repo.join("새 파일.txt"), "1\n2\n3\n4\nfive\n6\n7\n").unwrap();
        git(&repo, &["add", "-A"]);
        let b = choose_base(&repo, None).unwrap();
        let f = file(&repo, &b, "새 파일.txt", Some("old.txt")).unwrap();
        assert_eq!(f.old_path.as_deref(), Some("old.txt"));
        let changed: Vec<_> = f.hunks[0]
            .lines
            .iter()
            .filter(|l| l.kind != LineKind::Ctx)
            .map(|l| l.text.as_str())
            .collect();
        assert_eq!(changed, ["5", "five"]);
        assert!(matches!(
            file(&repo, &b, "새 파일.txt", Some("../x")),
            Err(FilesError::Path(_))
        ));
        assert_eq!(
            file(&repo, &b, "새 파일.txt", Some(".git/config")),
            Err(FilesError::GitDir)
        );
    }

    #[test]
    fn paths_with_spaces_and_hangul() {
        let (_d, repo) = setup();
        commit(&repo, "폴더 a/파일 b.rs", "x\n", "k");
        fs::write(repo.join("새 파일.md"), "y\n").unwrap();
        let l = list(&repo, &choose_base(&repo, None).unwrap()).unwrap();
        assert_eq!(paths(&l), ["새 파일.md", "폴더 a/파일 b.rs"]);
    }

    #[test]
    fn subfolder_root_is_relative() {
        let (_d, repo) = setup();
        commit(&repo, "sub/in.rs", "in\n", "in");
        commit(&repo, "out.rs", "out\n", "out");
        fs::write(repo.join("sub").join("new.rs"), "n\n").unwrap();
        let sub = repo.join("sub");
        let l = list(&sub, &choose_base(&sub, None).unwrap()).unwrap();
        assert_eq!(paths(&l), ["in.rs", "new.rs"]);
        let f = file(&sub, &choose_base(&sub, None).unwrap(), "in.rs", None).unwrap();
        assert_eq!(f.hunks[0].lines[0].text, "in");
    }

    #[test]
    fn repo_without_commits_lists_new_files() {
        let dir = tempfile::tempdir().unwrap();
        let repo = dir.path().join("fresh");
        fs::create_dir_all(&repo).unwrap();
        git(&repo, &["init", "-q"]);
        fs::write(repo.join("a.rs"), "a\n").unwrap();
        let b = choose_base(&repo, None).unwrap();
        assert_eq!(b.base, None);
        assert_eq!(paths(&list(&repo, &b).unwrap()), ["a.rs"]);
        assert_eq!(file(&repo, &b, "a.rs", None).unwrap().hunks.len(), 1);
    }

    #[test]
    fn parse_unified_numbers_lines() {
        let h = parse_unified(
            "diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -10,3 +10,4 @@ fn x\n a\n-b\n+c\n+d\n e\n\\ No newline at end of file\n",
        );
        assert_eq!(h.len(), 1);
        let h = &h[0];
        assert_eq!(
            (h.old_start, h.old_lines, h.new_start, h.new_lines),
            (10, 3, 10, 4)
        );
        let kinds: Vec<_> = h.lines.iter().map(|l| l.kind).collect();
        use LineKind::*;
        assert_eq!(kinds, [Ctx, Del, Add, Add, Ctx]);
        let old: Vec<_> = h.lines.iter().map(|l| l.old_no).collect();
        let new: Vec<_> = h.lines.iter().map(|l| l.new_no).collect();
        assert_eq!(old, [Some(10), Some(11), None, None, Some(12)]);
        assert_eq!(new, [Some(10), None, Some(11), Some(12), Some(13)]);
        assert_eq!(h.lines[2].text, "c");
    }

    #[test]
    fn parse_unified_single_line_header_and_crlf() {
        let h = parse_unified("@@ -0,0 +1 @@\n+only\r\n");
        assert_eq!((h[0].new_start, h[0].new_lines), (1, 1));
        assert_eq!(h[0].lines[0].text, "only");
    }

    #[test]
    fn file_shows_committed_and_uncommitted_change() {
        let (_d, repo) = setup();
        commit(&repo, "dev.txt", "dev\nmore\n", "m");
        fs::write(repo.join("dev.txt"), "dev\nmore\nlast\n").unwrap();
        let f = file(&repo, &choose_base(&repo, None).unwrap(), "dev.txt", None).unwrap();
        let added: Vec<_> = f.hunks[0]
            .lines
            .iter()
            .filter(|l| l.kind == LineKind::Add)
            .map(|l| l.text.as_str())
            .collect();
        assert_eq!(added, ["more", "last"]);
    }

    #[test]
    fn file_untracked_is_all_added() {
        let (_d, repo) = setup();
        fs::write(repo.join("n.rs"), "1\n2\n").unwrap();
        let f = file(&repo, &choose_base(&repo, None).unwrap(), "n.rs", None).unwrap();
        assert_eq!(f.hunks.len(), 1);
        let nos: Vec<_> = f.hunks[0]
            .lines
            .iter()
            .map(|l| (l.kind, l.new_no))
            .collect();
        assert_eq!(nos, [(LineKind::Add, Some(1)), (LineKind::Add, Some(2))]);
    }

    #[test]
    fn file_deleted_shows_removed_lines() {
        let (_d, repo) = setup();
        fs::remove_file(repo.join("dev.txt")).unwrap();
        let f = file(&repo, &choose_base(&repo, None).unwrap(), "dev.txt", None).unwrap();
        assert_eq!(f.hunks[0].lines[0].kind, LineKind::Del);
    }

    #[test]
    fn file_binary_is_flagged() {
        let (_d, repo) = setup();
        let p = repo.join("b.bin");
        fs::write(&p, [0u8, 1, 2, 0, 9]).unwrap();
        git(&repo, &["add", "b.bin"]);
        git(&repo, &["commit", "-q", "-m", "bin"]);
        let f = file(&repo, &choose_base(&repo, None).unwrap(), "b.bin", None).unwrap();
        assert!(f.binary);
        assert!(f.hunks.is_empty());
        let l = list(&repo, &choose_base(&repo, None).unwrap()).unwrap();
        assert!(l.files.iter().find(|e| e.path == "b.bin").unwrap().binary);
    }

    #[test]
    fn file_too_many_lines_is_too_large() {
        let (_d, repo) = setup();
        commit(&repo, "big.txt", "1\n2\n3\n4\n5\n", "big");
        let f = file_with_limit(
            &repo,
            &choose_base(&repo, None).unwrap(),
            "big.txt",
            None,
            3,
        )
        .unwrap();
        assert!(f.too_large);
        assert!(f.hunks.is_empty());
    }

    #[test]
    fn file_rejects_git_dir_and_bad_paths() {
        let (_d, repo) = setup();
        let b = choose_base(&repo, None).unwrap();
        assert_eq!(
            file(&repo, &b, ".git/config", None),
            Err(FilesError::GitDir)
        );
        assert!(matches!(
            file(&repo, &b, "../x", None),
            Err(FilesError::Path(_))
        ));
    }

    #[test]
    fn pathspec_magic_is_literal() {
        let (_d, repo) = setup();
        let b = choose_base(&repo, None).unwrap();
        // `:(top)`이 pathspec 마법으로 읽히면 저장소 전체 diff가 나온다.
        let f = file(&repo, &b, ":(top)dev.txt", None);
        assert!(f.map(|f| f.hunks.is_empty()).unwrap_or(true));
    }
}
