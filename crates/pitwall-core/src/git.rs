//! git 명령 실행. `git2`는 쓰지 않는다 (DESIGN.md 3.2).

use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::time::Duration;

use crate::process::{command, output_with_timeout};

use serde::Serialize;

/// 읽기·작은 쓰기 git 명령의 시간 제한. 넘으면 죽이고 실패로 본다.
const GIT_TIMEOUT: Duration = Duration::from_secs(30);
/// `git worktree add`의 시간 제한. 체크아웃과 post-checkout hook이 오래 걸릴 수 있다.
const GIT_WORKTREE_ADD_TIMEOUT: Duration = Duration::from_secs(120);

/// 저장소 위치를 정하는 git 환경 변수 (`git rev-parse --local-env-vars`).
/// pitwall을 git hook이나 다른 worktree 안에서 띄우면 물려받아 `-C <dir>`보다 앞서므로 지운다.
const REPO_ENV_VARS: &[&str] = &[
    "GIT_ALTERNATE_OBJECT_DIRECTORIES",
    "GIT_CONFIG",
    "GIT_CONFIG_PARAMETERS",
    "GIT_CONFIG_COUNT",
    "GIT_OBJECT_DIRECTORY",
    "GIT_DIR",
    "GIT_WORK_TREE",
    "GIT_IMPLICIT_WORK_TREE",
    "GIT_GRAFT_FILE",
    "GIT_INDEX_FILE",
    "GIT_NO_REPLACE_OBJECTS",
    "GIT_REPLACE_REF_BASE",
    "GIT_PREFIX",
    "GIT_SHALLOW_FILE",
    "GIT_COMMON_DIR",
];

thread_local! {
    /// 이 스레드에서 띄운 git 수. 세션 시작 시간 기록이 git 몫을 센다(회사 PC는 프로세스 띄우기가 느리다).
    static CALLS: std::cell::Cell<u32> = const { std::cell::Cell::new(0) };
}

/// 이 스레드에서 지금까지 띄운 git 수. 차이로 센다.
pub fn calls_on_this_thread() -> u32 {
    CALLS.with(|c| c.get())
}

/// `f`를 `items`마다 동시에 부르고 차례대로 모은다. git을 하나씩 기다리면 느린 PC에서 그만큼 더해진다.
/// 띄운 git 수는 부른 스레드에 더한다.
pub(crate) fn parallel<I: Sync, T: Send>(items: &[I], f: impl Fn(&I) -> T + Sync) -> Vec<T> {
    let f = &f;
    std::thread::scope(|s| {
        let running: Vec<_> = items
            .iter()
            .map(|i| s.spawn(move || (f(i), calls_on_this_thread())))
            .collect();
        running
            .into_iter()
            .map(|t| {
                let (out, calls) = t.join().unwrap_or_else(|e| std::panic::resume_unwind(e));
                CALLS.with(|c| c.set(c.get().wrapping_add(calls)));
                out
            })
            .collect()
    })
}

/// 모든 git 실행이 거치는 곳. 물려받은 저장소 변수를 지우고,
/// 시간 제한을 걸어 넘으면 프로세스를 죽인다.
fn run_git(cmd: &mut Command, timeout: Duration) -> std::io::Result<Output> {
    CALLS.with(|c| c.set(c.get().wrapping_add(1)));
    for var in REPO_ENV_VARS {
        cmd.env_remove(var);
    }
    output_with_timeout(cmd, timeout)
}

/// 인자에 맞는 시간 제한. `worktree add`만 길게 준다.
fn timeout_for<S: AsRef<std::ffi::OsStr>>(args: &[S]) -> Duration {
    let mut it = args
        .iter()
        .map(|a| a.as_ref())
        .filter(|a| *a != "--no-optional-locks");
    if it.next() == Some("worktree".as_ref()) && it.next() == Some("add".as_ref()) {
        GIT_WORKTREE_ADD_TIMEOUT
    } else {
        GIT_TIMEOUT
    }
}

/// 읽기 전용 실행의 앞 인자. 다른 세션의 git 작업과 index 잠금으로 부딪히지 않게 하고,
/// 저장소 설정(`.git/config`)에 적힌 `core.fsmonitor` 명령을 상태 조회 때 실행하지 않는다.
/// git 2.36 미만은 `false`를 hook 명령 이름으로 읽어 실패하는 `false`를 한 번 더 띄우고 그냥 전체를 훑는다.
const READONLY_FLAGS: [&str; 3] = ["--no-optional-locks", "-c", "core.fsmonitor=false"];

/// 읽기 전용 git. 실패하면 None.
fn git(dir: &Path, args: &[&str]) -> Option<String> {
    let out = run_git(
        command("git")
            .args(READONLY_FLAGS)
            .arg("-C")
            .arg(dir)
            .args(args),
        timeout_for(args),
    )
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

/// `dir`이 어느 저장소의 연결된 worktree 안인지 (git을 띄우지 않는다).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum WorktreeOwner {
    /// 연결된 worktree 안.
    Linked {
        /// 메인 폴더. 저장소 폴더 이름이 `.git`이 아니면(bare, `--separate-git-dir`) 저장소 폴더.
        main: PathBuf,
        /// 저장소 폴더(`<common>/worktrees/<이름>`의 `<common>`).
        common: PathBuf,
    },
    /// 메인 체크아웃 안이거나 git 저장소가 아니다.
    NotLinked,
    /// `.git`을 읽지 못했거나 알아볼 수 없다.
    Unknown,
}

/// `dir`(없어도 됨)에서 위로 올라가며 가장 가까운 `.git`을 본다. 폴더면 메인 체크아웃,
/// 파일이면 `gitdir: <저장소>/worktrees/<이름>`(gitrepository-layout)에서 저장소를 찾는다.
/// 파일 하나만 읽으므로 hook 경로에서 `git worktree list`를 모든 프로젝트에 부를지 고를 때 쓴다.
pub fn worktree_owner(dir: &Path) -> WorktreeOwner {
    for d in dir.ancestors() {
        let dot = d.join(".git");
        let md = match std::fs::symlink_metadata(&dot) {
            Ok(md) => md,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
            Err(_) => return WorktreeOwner::Unknown,
        };
        if md.is_dir() {
            return WorktreeOwner::NotLinked;
        }
        let Some(gitdir) = read_gitdir_file(d, &md) else {
            return WorktreeOwner::Unknown;
        };
        let Some(common) = gitdir
            .parent()
            .filter(|p| p.file_name().is_some_and(|n| n == "worktrees"))
            .and_then(Path::parent)
        else {
            // 서브모듈(`.git/modules/<이름>`) 등: 연결된 worktree가 아니다.
            return WorktreeOwner::NotLinked;
        };
        let main = match common.file_name() {
            Some(n) if n == ".git" => common.parent().unwrap_or(common),
            _ => common,
        };
        return WorktreeOwner::Linked {
            main: main.to_path_buf(),
            common: common.to_path_buf(),
        };
    }
    WorktreeOwner::NotLinked
}

/// `dir/.git`이 파일이면 그 `gitdir:`이 가리키는 곳(`dir` 기준으로 푼 경로). 폴더거나 없거나 못 읽으면 None.
pub fn gitdir_file_target(dir: &Path) -> Option<PathBuf> {
    let md = std::fs::symlink_metadata(dir.join(".git")).ok()?;
    if md.is_dir() {
        return None;
    }
    read_gitdir_file(dir, &md)
}

/// `dir/.git` 파일(`md`)의 `gitdir: <경로>`. 한 줄짜리라 4 KiB가 넘으면 알아볼 수 없는 것으로 본다.
fn read_gitdir_file(dir: &Path, md: &std::fs::Metadata) -> Option<PathBuf> {
    if md.len() > 4096 {
        return None;
    }
    let text = std::fs::read_to_string(dir.join(".git")).ok()?;
    let gitdir = text.lines().next()?.strip_prefix("gitdir:")?.trim();
    (!gitdir.is_empty()).then(|| dir.join(gitdir)) // 절대 경로면 그대로다.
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
    /// `git worktree lock`으로 잠겼다(이유 있음·없음). 잠근 쪽(예: Claude Code 하위 에이전트) 것이라 정리하지 않는다.
    #[serde(skip)]
    pub locked: bool,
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
                locked: false,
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
        } else if line == "locked" || line.starts_with("locked ") {
            w.locked = true;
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
    /// 새 worktree 기본 기준 ([`default_base`]). 없으면 메인 폴더 HEAD.
    pub default_base: Option<String>,
    /// 마지막 fetch 시각 ([`last_fetch`]). 모르면 없음.
    pub last_fetch: Option<jiff::Timestamp>,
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

/// 화면이 알아서 읽는 패널 git([`summary`], [`cleanable_worktrees`])이 한 번에 몇 개까지 돌지.
/// 프로젝트가 많아도 프로세스가 몰리지 않게. 사용자가 누른 일(새 세션, 정리)과 hook 경로는
/// 이 상한을 기다리지 않는다.
const READONLY_PARALLEL: usize = 4;

static READONLY_SLOTS: Slots = Slots::new(READONLY_PARALLEL);

thread_local! {
    /// 이 스레드의 git이 패널 읽기인가 ([`in_panel`] 안).
    static PANEL: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

/// `f` 안의 읽기 전용 git을 패널 읽기로 센다([`READONLY_PARALLEL`]개까지).
fn in_panel<T>(f: impl FnOnce() -> T) -> T {
    let before = PANEL.with(|p| p.replace(true));
    let out = f();
    PANEL.with(|p| p.set(before));
    out
}

/// 동시에 도는 개수를 세는 문. 다 차면 하나가 끝날 때까지 기다린다.
struct Slots {
    max: usize,
    busy: std::sync::Mutex<usize>,
    freed: std::sync::Condvar,
}

struct SlotGuard<'a>(&'a Slots);

impl Slots {
    const fn new(max: usize) -> Self {
        Slots {
            max,
            busy: std::sync::Mutex::new(0),
            freed: std::sync::Condvar::new(),
        }
    }

    fn enter(&self) -> SlotGuard<'_> {
        let mut busy = self.busy.lock().unwrap_or_else(|e| e.into_inner());
        while *busy >= self.max {
            busy = self.freed.wait(busy).unwrap_or_else(|e| e.into_inner());
        }
        *busy += 1;
        SlotGuard(self)
    }
}

impl Drop for SlotGuard<'_> {
    fn drop(&mut self) {
        let mut busy = self.0.busy.lock().unwrap_or_else(|e| e.into_inner());
        *busy -= 1;
        self.0.freed.notify_one();
    }
}

/// 상태 조회용 실행 ([`READONLY_FLAGS`]). 실패하면 stderr를 오류로 돌려준다.
/// 패널 읽기([`in_panel`])면 [`READONLY_PARALLEL`]개까지만 함께 돈다.
pub(crate) fn git_readonly(dir: &Path, args: &[&str]) -> Result<String, GitError> {
    let _slot = PANEL.with(|p| p.get()).then(|| READONLY_SLOTS.enter());
    checked_output(
        command("git")
            .args(READONLY_FLAGS)
            .arg("-C")
            .arg(dir)
            .args(args),
        GIT_TIMEOUT,
    )
}

/// [`git_readonly`]와 같고 시간 제한만 [`timeout`]. 세션 시작을 오래 붙잡으면 안 되는 조회에 쓴다.
pub(crate) fn git_readonly_within(
    dir: &Path,
    args: &[&str],
    timeout: Duration,
) -> Result<String, GitError> {
    checked_output(
        command("git")
            .args(READONLY_FLAGS)
            .arg("-C")
            .arg(dir)
            .args(args),
        timeout,
    )
}

fn panel_read(dir: &Path, args: &[&str]) -> Result<String, GitError> {
    in_panel(|| git_readonly(dir, args))
}

/// 현재 브랜치, worktree 목록, 변경 파일 수, 최근 커밋 10개.
/// git 저장소가 아니면 git 오류를 그대로 돌려준다.
/// git은 4번(`status`, `worktree list`, `log`, `for-each-ref`)만, 동시에 부른다(#199: 차례로 최대 9번이었다).
pub fn summary(repo: &Path) -> Result<GitSummary, GitError> {
    let format = format!("--format=%H{SEP}%h{SEP}%an{SEP}%aI{SEP}%s");
    let count = format!("-n{RECENT_COMMITS}");
    let (status, worktrees, log, refs) = std::thread::scope(|s| {
        let status = s.spawn(|| panel_read(repo, &["status", "--porcelain=v2", "--branch"]));
        let worktrees = s.spawn(|| panel_read(repo, &["worktree", "list", "--porcelain"]));
        let log = s.spawn(|| panel_read(repo, &["log", &count, &format]));
        let refs = s.spawn(|| in_panel(|| base_candidates(repo)));
        let join = |h: std::thread::ScopedJoinHandle<'_, Result<String, GitError>>| {
            h.join()
                .unwrap_or_else(|_| Err(GitError("git thread panicked".into())))
        };
        (join(status), join(worktrees), join(log), join(refs))
    });
    let (branch, changed_files) = parse_status_v2(&status?);
    Ok(GitSummary {
        branch,
        default_base: refs.ok().and_then(|r| pick_default_base(&r)),
        last_fetch: last_fetch(repo),
        worktrees: parse_worktrees(&worktrees?),
        changed_files,
        // 커밋이 없는 저장소에서는 log가 실패한다. 빈 목록으로 본다.
        recent_commits: log.map(|s| parse_log(&s)).unwrap_or_default(),
    })
}

/// `status --porcelain=v2 --branch`: 현재 브랜치(detached면 None, 커밋이 없어도 이름은 있다)와
/// 변경 줄 수(추적 안 된 파일 포함, `#` 머리줄 제외).
fn parse_status_v2(out: &str) -> (Option<String>, usize) {
    let mut branch = None;
    let mut changed = 0;
    for line in out.lines() {
        if let Some(head) = line.strip_prefix("# branch.head ") {
            let head = head.trim();
            if head != "(detached)" && !head.is_empty() {
                branch = Some(head.to_owned());
            }
        } else if !line.starts_with('#') && !line.trim().is_empty() {
            changed += 1;
        }
    }
    (branch, changed)
}

/// 커밋 안 된 변경이 있는 파일(`status --porcelain=v2 -z --untracked-files=all`, `dir` 기준 `/` 경로).
/// 이름 바뀐 것은 새 경로, 지워진 것은 뺀다. 파일 API용 (DESIGN.md 6.1).
/// porcelain 경로는 늘 저장소 맨 위 기준이라, `dir`이 하위 폴더면 `--show-prefix`를 떼고 밖은 버린다.
pub fn changed_paths(dir: &Path) -> Result<Vec<String>, GitError> {
    let prefix = git_readonly(dir, &["rev-parse", "--show-prefix"])?;
    let prefix = prefix.trim_end_matches(['\r', '\n']);
    let out = git_readonly(
        dir,
        &[
            "status",
            "--porcelain=v2",
            "-z",
            "--untracked-files=all",
            "--",
            ".",
        ],
    )?;
    Ok(parse_changed_z(&out)
        .into_iter()
        .filter_map(|p| p.strip_prefix(prefix).map(str::to_owned))
        .collect())
}

fn parse_changed_z(out: &str) -> Vec<String> {
    let mut paths = Vec::new();
    let mut tokens = out.split('\0');
    while let Some(t) = tokens.next() {
        // 줄 종류마다 경로 앞 칸 수가 다르다. `2`(이름 바뀜)는 다음 토큰이 옛 경로다.
        let (fields, xy) = match t.as_bytes().first() {
            Some(b'1') => (9, t.get(2..4)),
            Some(b'2') => {
                tokens.next();
                (10, t.get(2..4))
            }
            Some(b'u') => (11, t.get(2..4)),
            Some(b'?') => (2, None),
            _ => continue,
        };
        if xy.is_some_and(|xy| xy.contains('D')) {
            continue;
        }
        if let Some(path) = t.splitn(fields, ' ').nth(fields - 1)
            && !path.is_empty()
        {
            paths.push(path.to_owned());
        }
    }
    paths
}

/// 마지막 fetch 시각: `dir/.git`(연결된 worktree면 그 `commondir`)의 `FETCH_HEAD` 수정 시각.
/// git을 띄우지 않고 fetch도 하지 않는다 (DESIGN.md 6장 `/git`). 못 찾으면 None
/// (한 번도 fetch하지 않은 clone도 None: 오래됐다고 잘못 알리지 않는다).
pub fn last_fetch(dir: &Path) -> Option<jiff::Timestamp> {
    let dot = dir.join(".git");
    let git_dir = if std::fs::symlink_metadata(&dot).ok()?.is_dir() {
        dot
    } else {
        // 연결된 worktree: `.git` 파일 → `<common>/worktrees/<name>`, 그 안의 `commondir`이 공통 폴더.
        let own = gitdir_file_target(dir)?;
        let common = std::fs::read_to_string(own.join("commondir")).ok()?;
        own.join(common.lines().next()?.trim())
    };
    let modified = std::fs::metadata(git_dir.join("FETCH_HEAD"))
        .ok()?
        .modified()
        .ok()?;
    modified.try_into().ok()
}

/// `dir`이 git 작업 폴더 안인지. git이 없거나 실패해도 false.
pub fn is_repo(dir: &Path) -> bool {
    git_readonly(dir, &["rev-parse", "--is-inside-work-tree"]).is_ok_and(|s| s.trim() == "true")
}

/// `dir`이 git 작업 폴더의 맨 위 폴더인지(하위 폴더면 false). git이 없거나 실패해도 false.
/// 경로를 비교하지 않고 `--show-prefix`(맨 위면 빈 줄)를 본다: 8.3 이름·링크 차이를 피한다.
pub fn is_repo_root(dir: &Path) -> bool {
    git_readonly(
        dir,
        &["rev-parse", "--is-inside-work-tree", "--show-prefix"],
    )
    .is_ok_and(|s| {
        let mut lines = s.lines();
        lines.next().map(str::trim) == Some("true") && lines.next().unwrap_or("").trim().is_empty()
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

/// `rels`(`dir` 기준 상대 경로) 가운데 git 무시 대상인 것. 명령줄이 길어지지 않게 8천 자씩 `check-ignore`.
/// `-z`는 `--stdin`과만 되므로 줄로 받는다. 따옴표로 감싸 나오는 이름(줄바꿈 등)은 받은 목록과 안 맞아 빠진다.
pub(crate) fn ignored_among(
    dir: &Path,
    rels: &[String],
    timeout: Duration,
) -> Result<Vec<String>, GitError> {
    let mut chunks: Vec<&[String]> = Vec::new();
    let (mut start, mut len) = (0, 0);
    for (i, r) in rels.iter().enumerate() {
        if i > start && len + r.len() > 8000 {
            chunks.push(&rels[start..i]);
            (start, len) = (i, 0);
        }
        len += r.len() + 3;
    }
    if start < rels.len() {
        chunks.push(&rels[start..]);
    }
    let mut out = Vec::new();
    for chunk in chunks {
        let res = run_git(
            command("git")
                .args(READONLY_FLAGS)
                .args(["-c", "core.quotepath=false", "-C"])
                .arg(dir)
                .args(["check-ignore", "--"])
                .args(chunk),
            timeout,
        )
        .map_err(|e| GitError(format!("failed to run git: {e}")))?;
        match res.status.code() {
            Some(0) => {
                let text = String::from_utf8_lossy(&res.stdout);
                let hits: Vec<&str> = text.lines().collect();
                out.extend(chunk.iter().filter(|r| hits.contains(&r.as_str())).cloned());
            }
            Some(1) => {}
            _ => {
                return Err(GitError(
                    String::from_utf8_lossy(&res.stderr).trim().to_owned(),
                ));
            }
        }
    }
    Ok(out)
}

/// `rel`(`dir` 기준 상대 경로)이 git 무시 대상인지. 추적 중인 파일은 무시 대상이 아니다.
pub fn is_ignored(dir: &Path, rel: &str) -> Result<bool, GitError> {
    let out = run_git(
        command("git")
            .args(READONLY_FLAGS)
            .arg("-C")
            .arg(dir)
            .args(["check-ignore", "-q", "--", rel]),
        GIT_TIMEOUT,
    )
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

/// 실패하면 stderr를 오류로 돌려준다. 쓰는 git도 안에서 상태를 보므로(`worktree remove` 등)
/// 저장소의 fsmonitor 명령을 돌리지 않는다.
fn git_checked(dir: &Path, args: &[&std::ffi::OsStr]) -> Result<String, GitError> {
    checked_output(
        command("git")
            .args(["-c", "core.fsmonitor=false"])
            .arg("-C")
            .arg(dir)
            .args(args),
        timeout_for(args),
    )
}

/// 내보내기(`ship`)용 쓰기 git. 출력을 그대로 돌려준다(실패 종류는 부른 쪽이 stderr로 가린다).
/// 비밀번호를 묻느라 멈추지 않게 `GIT_TERMINAL_PROMPT=0`, stdin은 `input`(없으면 닫음).
pub(crate) fn git_write(
    dir: &Path,
    args: &[&str],
    input: Option<Vec<u8>>,
    timeout: Duration,
) -> std::io::Result<Output> {
    CALLS.with(|c| c.set(c.get().wrapping_add(1)));
    let mut cmd = command("git");
    cmd.args(["-c", "core.fsmonitor=false"])
        .arg("-C")
        .arg(dir)
        .args(args)
        .env("GIT_TERMINAL_PROMPT", "0");
    for var in REPO_ENV_VARS {
        cmd.env_remove(var);
    }
    crate::process::output_with_timeout_input(&mut cmd, timeout, input)
}

fn checked_output(cmd: &mut Command, timeout: Duration) -> Result<String, GitError> {
    let out = run_git(cmd, timeout).map_err(|e| GitError(format!("failed to run git: {e}")))?;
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

/// 새 worktree를 만들 빈 자리: [`default_worktree_dir`]가 있으면(`feat/login`이 있는데 `fix/login`)
/// `-2`, `-3`…을 붙인 첫 빈 이름. 100까지 다 있으면 기본 자리(만들기가 오류로 끝난다).
pub fn free_worktree_dir(project: &Path, branch: &str) -> PathBuf {
    let dir = default_worktree_dir(project, branch);
    if !dir.exists() {
        return dir;
    }
    (2..=100)
        .map(|n| {
            let mut name = dir.file_name().unwrap_or_default().to_owned();
            name.push(format!("-{n}"));
            dir.with_file_name(name)
        })
        .find(|d| !d.exists())
        .unwrap_or(dir)
}

/// `git -C <project> worktree add -b <branch> <dir>` (메인 폴더 HEAD에서 갈라진다).
pub fn add_worktree(project: &Path, dir: &Path, branch: &str) -> Result<(), GitError> {
    add_worktree_from(project, dir, branch, None)
}

/// `git -C <project> worktree add -b <branch> -- <dir> [<base>]`. `dir`이 이미 있으면 git을 부르지 않고 오류.
/// 브랜치 이름은 먼저 `validate_branch`로, 기준은 `validate_base`로 검사해야 한다.
pub fn add_worktree_from(
    project: &Path,
    dir: &Path,
    branch: &str,
    base: Option<&str>,
) -> Result<(), GitError> {
    if dir.exists() {
        return Err(GitError(format!("'{}' already exists", dir.display())));
    }
    let mut args: Vec<&std::ffi::OsStr> = vec![
        "worktree".as_ref(),
        "add".as_ref(),
        "-b".as_ref(),
        branch.as_ref(),
        "--".as_ref(),
        dir.as_os_str(),
    ];
    if let Some(b) = base {
        args.push(b.as_ref());
    }
    git_checked(project, &args).map(|_| ())
}

/// 로컬 브랜치 `refs/heads/<name>`이 있는지.
pub fn branch_exists(repo: &Path, name: &str) -> bool {
    let full = format!("refs/heads/{name}");
    git_readonly(repo, &["show-ref", "--verify", "--quiet", &full]).is_ok()
}

/// 로컬 브랜치 이름 전부(`refs/heads/` 뒤). git 한 번. 실패하면 빈 목록.
pub fn local_branches(repo: &Path) -> Vec<String> {
    branches_and_current(repo).0
}

/// 로컬 브랜치와 지금 브랜치([`current_branch`]와 같다)를 git 한 번으로 읽는다.
/// git 하나 띄우는 데 1초 넘게 걸리는 PC가 있어 세션을 시작할 때 두 번 띄우지 않는다.
pub fn branches_and_current(repo: &Path) -> (Vec<String>, Option<String>) {
    // `%(HEAD)`는 지금 브랜치면 `*`, 아니면 빈칸.
    let Ok(out) = git_readonly(
        repo,
        &[
            "for-each-ref",
            "--format=%(HEAD)%(refname:lstrip=2)",
            "refs/heads",
        ],
    ) else {
        return (Vec::new(), None);
    };
    let mut current = None;
    let names = out
        .lines()
        .filter_map(|l| {
            let name = l.get(1..)?.trim();
            if l.starts_with('*') {
                current = Some(name.to_owned());
            }
            (!name.is_empty()).then(|| name.to_owned())
        })
        .collect();
    (names, current)
}

/// 새 worktree 기본 기준 (DESIGN.md 4.6, Orca와 같은 순서): `origin/HEAD`가 가리키는 브랜치 →
/// `origin/main` → `origin/master` → `main` → `master`. 모두 없으면 None(메인 폴더 HEAD).
/// git은 `for-each-ref` 한 번만 부른다.
pub fn default_base(repo: &Path) -> Option<String> {
    pick_default_base(&base_candidates(repo).ok()?)
}

/// 기준 후보 ref와 그 ref가 가리키는 곳(`origin/HEAD`). 한 줄에 `<ref>\t<symref>`.
/// 가리키는 곳이 없는 `origin/HEAD`는 git이 내보내지 않는다.
fn base_candidates(repo: &Path) -> Result<String, GitError> {
    git_readonly(
        repo,
        &[
            "for-each-ref",
            "--format=%(refname)%09%(symref)",
            "refs/remotes/origin",
            "refs/heads/main",
            "refs/heads/master",
        ],
    )
}

/// [`base_candidates`] 출력에서 [`default_base`] 순서대로 고른다.
pub(crate) fn pick_default_base(out: &str) -> Option<String> {
    let mut refs = std::collections::HashSet::new();
    let mut head = None;
    for line in out.lines() {
        let (name, target) = line.split_once('\t').unwrap_or((line, ""));
        if name == "refs/remotes/origin/HEAD" && !target.is_empty() {
            head = Some(target.to_owned());
        }
        refs.insert(name.to_owned());
    }
    if let Some(target) = head
        && refs.contains(&target)
        && let Some(rest) = target.strip_prefix("refs/remotes/")
        && !rest.is_empty()
    {
        return Some(rest.to_owned());
    }
    [
        ("refs/remotes/origin/main", "origin/main"),
        ("refs/remotes/origin/master", "origin/master"),
        ("refs/heads/main", "main"),
        ("refs/heads/master", "master"),
    ]
    .into_iter()
    .find(|(full, _)| refs.contains(*full))
    .map(|(_, short)| short.to_owned())
}

/// 기준 검사: `-`로 시작하지 않고 커밋으로 풀려야 한다 (DESIGN.md 4.6).
pub fn validate_base(repo: &Path, base: &str) -> bool {
    if base.is_empty() || base.starts_with('-') || base.chars().any(char::is_whitespace) {
        return false;
    }
    let spec = format!("{base}^{{commit}}");
    git_readonly(repo, &["rev-parse", "--verify", "--quiet", &spec]).is_ok()
}

/// 현재 브랜치 이름. detached HEAD나 git 저장소가 아니면 None.
/// `origin` 원격 주소. 없으면 None.
pub fn origin_url(dir: &Path) -> Option<String> {
    let url = git(dir, &["remote", "get-url", "origin"])?;
    let url = url.trim();
    (!url.is_empty()).then(|| url.to_owned())
}

pub fn current_branch(dir: &Path) -> Option<String> {
    let name = git(dir, &["rev-parse", "--abbrev-ref", "HEAD"])?;
    let name = name.trim();
    (!name.is_empty() && name != "HEAD").then(|| name.to_owned())
}

// ---- worktree 합치기·정리 ----
// 사용자가 누를 때만 부른다. 막히는 조건이면 아무것도 바꾸지 않고 돌려준다.

/// worktree 정리 실패.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum WorktreeOpError {
    /// 그 프로젝트의 `git worktree list`에 없는 경로.
    #[error("not a worktree of this project")]
    NotWorktree,
    /// 메인 폴더(프로젝트 경로)는 지울 수 없다.
    #[error("the main folder cannot be removed")]
    MainFolder,
    /// detached HEAD나 bare worktree.
    #[error("this worktree has no branch")]
    NoBranch,
    /// 되살릴 로컬 브랜치가 없다.
    #[error("no such local branch")]
    NoSuchBranch,
    /// `git worktree lock`으로 잠겼다. 풀거나 강제로 지우지 않는다. 아무것도 바꾸지 않았다.
    #[error("locked")]
    Locked,
    /// 지금 상태로는 할 수 없다(커밋 안 된 변경, 살아 있는 세션 등). 아무것도 바꾸지 않았다.
    #[error("{0}")]
    Blocked(String),
    /// 커밋 안 된 변경이 있다(`git status --porcelain` 줄 몇 개). 확인을 받고 `force`로 다시 부르면
    /// 지운다. 아무것도 바꾸지 않았다.
    #[error("this worktree has uncommitted changes: {}", .0.join(", "))]
    Changes(Vec<String>),
    /// git이 무시하는 파일이 있다(경로 몇 개). 확인을 받고 다시 부르면 지운다. 아무것도 바꾸지 않았다.
    #[error("this worktree has files git ignores: {}", .0.join(", "))]
    Ignored(Vec<String>),
    /// 안에 링크·정션이 있다(worktree 기준 경로 몇 개). 확인을 받고 다시 부르면 링크만 지우고
    /// 정리한다. 아무것도 바꾸지 않았다.
    #[error("this worktree contains links or junctions: {}", .0.join(", "))]
    Links(Vec<String>),
    #[error(transparent)]
    Git(#[from] GitError),
}

/// 정리 대상: 메인 폴더, worktree 경로(git이 준 그대로), 브랜치.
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
    if w.locked {
        return Err(WorktreeOpError::Locked);
    }
    match (w.bare, w.branch) {
        (false, Some(branch)) => Ok(Target {
            main,
            path: w.path,
            branch,
        }),
        _ => Err(WorktreeOpError::NoBranch),
    }
}

/// 지워도 다시 생겨 정리할 때 알리지 않는 무시된 항목 이름 (빌드 결과·캐시·IDE 폴더).
const REBUILDABLE: &[&str] = &[
    "target",
    "build",
    "node_modules",
    "dist",
    "out",
    "ephemeral",
    ".dart_tool",
    ".gradle",
    ".next",
    ".cache",
    ".venv",
    "venv",
    "__pycache__",
    ".pytest_cache",
    ".mypy_cache",
    ".idea",
    ".DS_Store",
    "Thumbs.db",
];

/// 알릴 무시된 파일을 이만큼만 센다.
const IGNORED_SHOWN: usize = 5;

/// 정리 확인에 알릴 링크 수.
const LINKS_SHOWN: usize = 5;

/// 정리 확인에 알릴 커밋 안 된 변경 수.
const CHANGES_SHOWN: usize = 5;

/// worktree를 지우면 잃는 것: 커밋 안 된 변경과, git이 무시하는 파일([`REBUILDABLE`] 제외, #255).
#[derive(Debug, Default, PartialEq, Eq)]
struct Dirt {
    changes: bool,
    /// 커밋 안 된 변경의 `git status --porcelain` 줄(`XY path`), [`CHANGES_SHOWN`]개까지.
    changed: Vec<String>,
    /// worktree 기준 경로(폴더는 `/`로 끝남), [`IGNORED_SHOWN`]개까지.
    ignored: Vec<String>,
}

/// `git status` 한 번으로 [`Dirt`]를 본다. `matching`: 무시 규칙에 걸린 폴더는 안을 훑지 않고 폴더 한 줄로,
/// 안이 전부 무시된 폴더는 걸린 항목으로 준다(폴더째 뭉치면 빌드 결과를 못 가린다).
/// `--untracked-files=normal`을 같이 준다: 사용자 설정 `status.showUntrackedFiles=no`면 `matching`이 실패한다.
fn dirt(dir: &Path) -> Result<Dirt, GitError> {
    let out = git_readonly(
        dir,
        &[
            "status",
            "--porcelain",
            "-z",
            "--untracked-files=normal",
            "--ignored=matching",
        ],
    )?;
    let mut dirt = Dirt::default();
    let mut entries = out.split('\0').filter(|e| !e.is_empty());
    while let Some(entry) = entries.next() {
        let Some(path) = entry.strip_prefix("!! ") else {
            dirt.changes = true;
            // 이름 바꿈·복사는 `-z`에서 원래 이름이 다음 항목으로 따로 온다.
            if entry
                .as_bytes()
                .first()
                .is_some_and(|x| matches!(x, b'R' | b'C'))
            {
                entries.next();
            }
            if dirt.changed.len() < CHANGES_SHOWN {
                dirt.changed.push(entry.to_owned());
            }
            continue;
        };
        let name = path.trim_end_matches('/').rsplit('/').next().unwrap_or("");
        if !REBUILDABLE.contains(&name)
            && !name.ends_with(".iml")
            && dirt.ignored.len() < IGNORED_SHOWN
        {
            dirt.ignored.push(path.to_owned());
        }
    }
    Ok(dirt)
}

/// `a`가 `b`의 조상(또는 같음)인지. 판단할 수 없으면 false.
fn is_ancestor(dir: &Path, a: &str, b: &str) -> bool {
    git(dir, &["merge-base", "--is-ancestor", a, b]).is_some()
}

/// 합쳐짐을 보는 기준 (DESIGN.md M6.1): 메인 폴더 HEAD, 기본 기준(`origin/HEAD` → `origin/main` …),
/// `origin/develop`. 메인 폴더가 오래된 브랜치에 있어도 develop 흐름 저장소에서 맞게 본다. 없는 ref는 조상 검사가 false.
fn merge_targets(main: &Path) -> Vec<String> {
    let mut targets = vec!["HEAD".to_owned()];
    targets.extend(default_base(main));
    targets.push("refs/remotes/origin/develop".to_owned());
    targets
}

/// `branch`가 [`merge_targets`] 중 하나에 합쳐졌는지(새 커밋 없음 포함). 기준 브랜치 자체
/// (`main`·`master`·`develop`, 기준 ref의 마지막 이름)는 합쳐진 것으로 보지 않는다: 정리·지우기 대상이 아니다.
fn merged_into_base(main: &Path, branch: &str, targets: &[String]) -> bool {
    if is_base_branch(branch, targets) {
        return false;
    }
    let source = format!("refs/heads/{branch}");
    targets.iter().any(|t| is_ancestor(main, &source, t))
}

/// 기준 브랜치 자체(`main`·`master`·`develop`, 기준 ref의 마지막 이름). 정리·지우기 대상이 아니다.
fn is_base_branch(branch: &str, targets: &[String]) -> bool {
    ["main", "master", "develop"].contains(&branch)
        || targets.iter().any(|t| t.rsplit('/').next() == Some(branch))
}

/// [`merge_targets`] 중 하나에 합쳐진 로컬 브랜치 이름들. 기준마다 `for-each-ref --merged` 한 번
/// (worktree마다 merge-base를 부르지 않는다). 없는 기준은 건너뛴다. 기준 브랜치 자체도 들어 있으니
/// [`is_base_branch`]로 뺀다.
fn merged_branches(main: &Path, targets: &[String]) -> std::collections::HashSet<String> {
    let mut out = std::collections::HashSet::new();
    for t in targets {
        let merged = format!("--merged={t}");
        if let Ok(list) = git_readonly(
            main,
            &[
                "for-each-ref",
                "--format=%(refname:lstrip=2)",
                &merged,
                "refs/heads",
            ],
        ) {
            out.extend(
                list.lines()
                    .map(str::trim)
                    .filter(|l| !l.is_empty())
                    .map(str::to_owned),
            );
        }
    }
    out
}

/// 정리 가능 목록에서 링크를 찾을 때 worktree 하나에서 볼 항목 수. 넘으면 목록에서 뺀다
/// (지우기는 [`remove_worktree`]가 끝까지 훑어 다시 판단한다).
const CLEANABLE_SCAN_ENTRIES: usize = 20_000;

/// 지워도 잃을 게 없는 worktree 경로. 읽기만 한다.
/// 메인 폴더·bare·detached가 아니고, `live`가 false고, 브랜치가 [`merged_into_base`]이고
/// (합쳐졌거나 새 커밋 없음), 만든 뒤 커밋한 적이 있고([`never_committed`]), 커밋 안 된 변경(추적 안 된 파일 포함)과 링크·정션, 알릴 무시된 파일([`Dirt`])이 없을 때.
/// [`remove_worktree`]와 같은 판단 함수를 쓴다. 판단할 수 없는 worktree(폴더 없음 등)는 빼고,
/// `status`와 링크 훑기는 합쳐진 것에만 한다. 링크 훑기는 [`CLEANABLE_SCAN_ENTRIES`]까지.
pub fn cleanable_worktrees(
    project: &Path,
    live: impl Fn(&Path) -> bool,
) -> Result<CleanableReport, GitError> {
    in_panel(|| cleanable_in(project, live))
}

/// worktree를 정리하지 못하는 첫 이유 (DESIGN.md 6장 `cleanable`). 순서대로 보고 앞에서 걸리면 멈춘다.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Blocked {
    /// 끝나지 않은 세션이 그 안에서 돈다.
    Session,
    /// `git worktree lock`으로 잠겼다(다른 도구 것).
    Locked,
    /// 기준 브랜치 자체(`main`·`develop` 등).
    Base,
    /// 브랜치 없음(detached HEAD).
    Detached,
    /// 기준에 합쳐지지 않은 커밋이 있다.
    NotMerged,
    /// 폴더가 없거나 읽을 수 없다.
    Missing,
    /// 만든 뒤 커밋한 적이 없다([`never_committed`]).
    NoCommits,
    /// 커밋 안 된 변경(추적 안 된 파일 포함).
    Changes,
    /// 링크·정션이 있거나 다 훑지 못했다.
    Link,
    /// git이 무시하는 파일이 있다([`Dirt`]). 하나씩 지울 때는 확인을 한 번 더 받는다.
    Ignored,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct BlockedWorktree {
    pub path: PathBuf,
    pub reason: Blocked,
    /// [`Blocked::NotMerged`]일 때 기준에 없는 커밋 수. 못 세면 없음.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub unmerged: Option<u32>,
}

/// 보관됨: 어느 worktree에도 없고 기준에 합쳐지지 않은 로컬 브랜치 (DESIGN.md 6장 `cleanable`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ArchivedBranch {
    pub branch: String,
    /// 마지막 커밋 시각 (RFC 3339).
    pub date: String,
}

/// 보관됨은 최근 커밋 순으로 이만큼만.
const ARCHIVED_MAX: usize = 20;

/// [`cleanable_worktrees`] 결과: 정리 가능 경로와, 나머지(메인 폴더·bare 제외)의 첫 이유, 보관됨.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct CleanableReport {
    pub paths: Vec<PathBuf>,
    pub blocked: Vec<BlockedWorktree>,
    pub archived: Vec<ArchivedBranch>,
}

fn cleanable_in(project: &Path, live: impl Fn(&Path) -> bool) -> Result<CleanableReport, GitError> {
    let list = parse_worktrees(&git_readonly(
        project,
        &["worktree", "list", "--porcelain"],
    )?);
    let Some(main) = list.iter().find(|w| !w.bare).map(|w| w.path.clone()) else {
        return Ok(CleanableReport::default());
    };
    let main_keys = [
        crate::paths::compare_key(&main),
        crate::paths::compare_key(project),
    ];
    let targets = merge_targets(&main);
    let merged = merged_branches(&main, &targets);
    let checked_out: std::collections::HashSet<String> =
        list.iter().filter_map(|w| w.branch.clone()).collect();
    let mut report = CleanableReport {
        archived: archived_branches(&main, &targets, &merged, &checked_out),
        ..CleanableReport::default()
    };
    for w in list
        .into_iter()
        .filter(|w| !w.bare && !main_keys.contains(&crate::paths::compare_key(&w.path)))
    {
        // 싼 검사부터: `status`와 링크 훑기는 합쳐진 것에만 한다.
        let reason = if live(&w.path) {
            Some(Blocked::Session)
        } else if w.locked {
            Some(Blocked::Locked)
        } else {
            match w.branch.as_deref() {
                None => Some(Blocked::Detached),
                Some(b) if is_base_branch(b, &targets) => Some(Blocked::Base),
                Some(b) if !merged.contains(b) => Some(Blocked::NotMerged),
                Some(_) if !w.path.is_dir() => Some(Blocked::Missing),
                Some(b) if never_committed(&main, b) => Some(Blocked::NoCommits),
                Some(_) => match dirt(&w.path) {
                    Err(_) => Some(Blocked::Missing),
                    Ok(d) if d.changes => Some(Blocked::Changes),
                    Ok(_)
                        if crate::paths::contains_link_within(&w.path, CLEANABLE_SCAN_ENTRIES) =>
                    {
                        Some(Blocked::Link)
                    }
                    Ok(d) if !d.ignored.is_empty() => Some(Blocked::Ignored),
                    Ok(_) => None,
                },
            }
        };
        match reason {
            None => report.paths.push(w.path),
            Some(reason) => report.blocked.push(BlockedWorktree {
                unmerged: match (reason, w.branch.as_deref()) {
                    (Blocked::NotMerged, Some(b)) => unmerged_count(&main, b, &targets),
                    _ => None,
                },
                path: w.path,
                reason,
            }),
        }
    }
    Ok(report)
}

/// `branch`에만 있고 [`merge_targets`] 어디에도 없는 커밋 수. 없는 기준은 건너뛴다. 못 세면 `None`.
fn unmerged_count(main: &Path, branch: &str, targets: &[String]) -> Option<u32> {
    let source = format!("refs/heads/{branch}");
    let mut args = vec!["rev-list", "--count", "--ignore-missing", &source, "--not"];
    args.extend(targets.iter().map(String::as_str));
    git_readonly(main, &args).ok()?.trim().parse().ok()
}

/// 보관됨 목록: 로컬 브랜치를 최근 커밋 순으로 한 번 읽고(`for-each-ref`), 체크아웃된 것·합쳐진 것·기준 브랜치를 뺀다.
/// 읽지 못하면 빈 목록.
fn archived_branches(
    main: &Path,
    targets: &[String],
    merged: &std::collections::HashSet<String>,
    checked_out: &std::collections::HashSet<String>,
) -> Vec<ArchivedBranch> {
    let format = format!("--format=%(refname:lstrip=2){SEP}%(committerdate:iso-strict)");
    let Ok(out) = git_readonly(
        main,
        &[
            "for-each-ref",
            "--sort=-committerdate",
            &format,
            "refs/heads",
        ],
    ) else {
        return Vec::new();
    };
    out.lines()
        .filter_map(|l| l.split_once(SEP))
        .filter(|(b, _)| {
            !b.is_empty()
                && !checked_out.contains(*b)
                && !merged.contains(*b)
                && !is_base_branch(b, targets)
        })
        .take(ARCHIVED_MAX)
        .map(|(b, d)| ArchivedBranch {
            branch: b.to_owned(),
            date: d.trim().to_owned(),
        })
        .collect()
}

/// 보관된 브랜치를 되살린다: `<project>-<branch 마지막 조각>`에 `git worktree add -- <dir> <branch>`.
/// 새 브랜치를 만들지 않는다(`-b` 없음). 만든 폴더를 돌려준다. 블로킹.
pub fn restore_worktree(project: &Path, branch: &str) -> Result<PathBuf, WorktreeOpError> {
    // `-`로 시작하는 이름은 git 옵션으로 읽힐 수 있다. 그런 로컬 브랜치는 만들 수도 없다.
    if branch.is_empty() || branch.starts_with('-') || !branch_exists(project, branch) {
        return Err(WorktreeOpError::NoSuchBranch);
    }
    let list = parse_worktrees(&git_readonly(
        project,
        &["worktree", "list", "--porcelain"],
    )?);
    if list.iter().any(|w| w.branch.as_deref() == Some(branch)) {
        return Err(WorktreeOpError::Blocked(format!(
            "'{branch}' already has a worktree."
        )));
    }
    let dir = default_worktree_dir(project, branch);
    if dir.exists() {
        return Err(WorktreeOpError::Blocked(format!(
            "'{}' already exists.",
            dir.display()
        )));
    }
    git_checked(
        project,
        &[
            "worktree".as_ref(),
            "add".as_ref(),
            "--".as_ref(),
            dir.as_os_str(),
            branch.as_ref(),
        ],
    )?;
    Ok(crate::paths::normalize(&dir))
}

/// 만든 뒤 커밋한 적 없는 브랜치: reflog가 만든 기록 한 줄뿐. 다른 세션이 막 만들어 아직
/// 커밋 전일 수 있어 정리 가능 목록에서 뺀다. reflog를 못 읽으면 false(예전처럼 본다).
fn never_committed(main: &Path, branch: &str) -> bool {
    let name = format!("refs/heads/{branch}");
    let Ok(log) = git_readonly(main, &["reflog", "show", "--format=%gs", &name, "--"]) else {
        return false;
    };
    let mut lines = log.lines().filter(|l| !l.trim().is_empty());
    matches!(
        (lines.next(), lines.next()),
        (Some(only), None) if only.starts_with("branch: Created from")
    )
}

/// [`remove_worktree`]에서 사용자가 확인한 것.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct RemoveOptions {
    /// git이 무시하는 파일([`Dirt`])도 지운다 (#255).
    pub ignored_ok: bool,
    /// 안의 링크·정션은 링크 자체만 먼저 지운다 (#198).
    pub links_ok: bool,
    /// 커밋 안 된 변경도 지운다(`git worktree remove --force`).
    pub force: bool,
    /// 기준에 합치지 않은 브랜치도 지운다(`branch -D`). 기준 브랜치는 지우지 않는다.
    pub delete_branch: bool,
}

/// [`remove_worktree`] 결과.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Removed {
    pub branch: String,
    /// 브랜치를 지웠다(합쳐졌거나 [`RemoveOptions::delete_branch`]). false면 브랜치는 남아 있다.
    pub branch_deleted: bool,
}

/// worktree를 지운다. 커밋 안 된 변경이 있으면 `force`일 때만 `--force`로 지운다.
/// 브랜치는 [`merged_into_base`]면 늘, 아니면 `delete_branch`일 때만 지운다(기준 브랜치는 안 지움):
/// 메인 폴더 HEAD에 합쳐졌으면 `branch -d`, 아니면 `branch -D`
/// (`-d`는 HEAD·upstream만 보아 develop에 합쳐진 브랜치를 거절한다).
/// `live_session`이면(그 경로에서 끝나지 않은 세션이 있음) 강제여도 막는다. 확인은 부르는 쪽이 받는다.
/// git이 무시하는 파일([`Dirt`])이 있으면 `ignored_ok`일 때만 지운다: `git worktree remove`는 묻지 않고 지운다 (#255).
/// 안에 링크·정션이 있으면 `links_ok`일 때만 링크 자체를 먼저 지우고 정리한다 (#198).
pub fn remove_worktree(
    project: &Path,
    path: &Path,
    live_session: bool,
    opts: RemoveOptions,
) -> Result<Removed, WorktreeOpError> {
    let RemoveOptions {
        ignored_ok,
        links_ok,
        force,
        delete_branch,
    } = opts;
    let t = target(project, path)?;
    if live_session {
        return Err(WorktreeOpError::Blocked(
            "a session is still running in this worktree. Stop it first.".into(),
        ));
    }
    // 폴더가 이미 사라졌으면 잃을 변경이 없다. `git -C`가 실패하니 검사를 건너뛴다.
    let dirt = if t.path.exists() {
        dirt(&t.path)?
    } else {
        Dirt::default()
    };
    if dirt.changes && !force {
        return Err(WorktreeOpError::Changes(dirt.changed));
    }
    // git status는 무시된 폴더 안의 링크를 보지 않는다. `git worktree remove`가 링크 너머를 지우지 않게,
    // 확인을 받은 뒤 링크 자체만 먼저 지운다 (#198). 폴더가 이미 없으면 git은 기록만 지운다.
    // 어디인지 worktree 기준 경로로 적어, 사용자가 무엇이 지워지는지 바로 알게 한다.
    let shown = |p: &Path| match p.strip_prefix(&t.path) {
        Ok(rel) if !rel.as_os_str().is_empty() => rel.display().to_string(),
        _ => p.display().to_string(),
    };
    let unchecked = |hit: crate::paths::LinkHit| {
        WorktreeOpError::Blocked(match hit {
            crate::paths::LinkHit::Link(p) => format!(
                "this worktree still contains a link or junction: '{}'. Remove it yourself first.",
                shown(&p)
            ),
            crate::paths::LinkHit::Unreadable(p) => format!(
                "couldn't read '{}' to check for links. Close programs using it and try again.",
                shown(&p)
            ),
            crate::paths::LinkHit::TooMany => {
                "couldn't finish checking this worktree for links.".into()
            }
        })
    };
    let links = if t.path.exists() {
        crate::paths::find_links(&t.path).map_err(unchecked)?
    } else {
        Vec::new()
    };
    if !links_ok && !links.is_empty() {
        return Err(WorktreeOpError::Links(
            links.iter().take(LINKS_SHOWN).map(|p| shown(p)).collect(),
        ));
    }
    // 링크 자체는 지워도 잃는 것이 없다: 무시된 파일 확인에서 뺀다.
    let ignored: Vec<String> = dirt
        .ignored
        .into_iter()
        .filter(|f| {
            let p = t.path.join(f.trim_end_matches('/'));
            !links
                .iter()
                .any(|l| crate::paths::compare_key(l) == crate::paths::compare_key(&p))
        })
        .collect();
    if !ignored_ok && !ignored.is_empty() {
        return Err(WorktreeOpError::Ignored(ignored));
    }
    for link in &links {
        crate::paths::remove_link(link).map_err(|e| {
            WorktreeOpError::Blocked(format!("couldn't remove the link '{}': {e}", shown(link)))
        })?;
    }
    // 지우는 사이 새 링크가 생겼으면 git에 넘기지 않는다.
    if !links.is_empty()
        && let Some(hit) = crate::paths::find_link(&t.path)
    {
        return Err(unchecked(hit));
    }
    // 확인한 뒤에 잠겼으면 git이 거절한다: 같은 오류로 돌려준다.
    let mut remove: Vec<&std::ffi::OsStr> = vec!["worktree".as_ref(), "remove".as_ref()];
    if dirt.changes {
        remove.push("--force".as_ref());
    }
    remove.push(t.path.as_os_str());
    if let Err(GitError(why)) = git_checked(&t.main, &remove) {
        return Err(if why.contains("locked working tree") {
            WorktreeOpError::Locked
        } else {
            WorktreeOpError::Git(GitError(why))
        });
    }
    let source = format!("refs/heads/{}", t.branch);
    let targets = merge_targets(&t.main);
    let delete = merged_into_base(&t.main, &t.branch, &targets)
        || (delete_branch && !is_base_branch(&t.branch, &targets));
    // 지울 브랜치를 못 지웠으면 "남김"과 섞지 않고 오류로 알린다. worktree는 이미 지워졌다.
    if delete {
        let flag = if is_ancestor(&t.main, &source, "HEAD") {
            "-d"
        } else {
            "-D"
        };
        let deleted = git_checked(
            &t.main,
            &["branch".as_ref(), flag.as_ref(), t.branch.as_ref()],
        );
        if let Err(GitError(why)) = deleted {
            return Err(WorktreeOpError::Blocked(format!(
                "the worktree was removed, but deleting the branch '{}' failed: {}",
                t.branch,
                why.trim()
            )));
        }
    }
    Ok(Removed {
        branch: t.branch,
        branch_deleted: delete,
    })
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    #[test]
    fn counts_git_runs_on_this_thread() {
        let dir = tempfile::tempdir().unwrap();
        let before = calls_on_this_thread();
        let _ = current_branch(dir.path());
        let _ = current_branch(dir.path());
        assert_eq!(calls_on_this_thread() - before, 2);
    }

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

    /// pitwall을 띄운 쪽(git hook, 다른 worktree 안의 도구)에서 물려받은 저장소 변수가
    /// `-C <dir>`을 덮어써 "not a git repository"가 나던 문제.
    #[test]
    fn inherited_repo_env_vars_do_not_redirect_git() {
        let tmp = tempfile::tempdir().unwrap();
        let repo = init_repo(tmp.path());
        let bogus = tmp.path().join("nowhere");
        let out = run_git(
            command("git")
                .arg("-C")
                .arg(&repo)
                .args(["worktree", "list", "--porcelain"])
                .env("GIT_DIR", &bogus)
                .env("GIT_COMMON_DIR", &bogus)
                .env("GIT_WORK_TREE", &bogus)
                .env("GIT_INDEX_FILE", &bogus),
            GIT_TIMEOUT,
        )
        .unwrap();
        assert!(
            out.status.success(),
            "{}",
            String::from_utf8_lossy(&out.stderr)
        );
    }

    /// 저장소의 `.git/config`에 적힌 `core.fsmonitor` 명령은 상태 조회 때 실행된다.
    /// 읽기 전용 질의(주기적인 `status` 포함)는 그 명령을 돌리지 않아야 한다.
    #[test]
    fn readonly_queries_do_not_run_repo_fsmonitor() {
        let tmp = tempfile::tempdir().unwrap();
        let repo = init_repo(tmp.path());
        let ok = command("git")
            .arg("-C")
            .arg(&repo)
            .args(["config", "core.fsmonitor", "echo x > fsmon-ran; exit 1"])
            .status()
            .unwrap()
            .success();
        assert!(ok);
        summary(&repo).unwrap();
        assert!(!dirt(&repo).unwrap().changes);
        assert!(is_repo(&repo));
        worktree_paths(&repo);
        current_branch(&repo);
        assert!(!repo.join("fsmon-ran").exists(), "fsmonitor 명령이 돌았다");
    }

    /// `worktree remove`도 안에서 상태를 본다. 쓰는 git도 저장소의 fsmonitor 명령을 돌리지 않는다.
    #[test]
    fn worktree_remove_does_not_run_repo_fsmonitor() {
        let tmp = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(tmp.path());
        let wt = tmp.path().join("app-fs");
        add_worktree(&repo, &wt, "fs").unwrap();
        let marker = crate::paths::normalize(tmp.path()).join("fsmon-ran");
        let cmd = format!(
            "echo x > '{}'; exit 1",
            marker.to_string_lossy().replace('\\', "/")
        );
        run(&repo, &["config", "core.fsmonitor", &cmd]);
        remove_worktree(&repo, &wt, false, RemoveOptions::default()).unwrap();
        assert!(!wt.exists());
        assert!(!marker.exists(), "fsmonitor 명령이 돌았다");
    }

    /// 사용자가 누른 일(정리, 새 세션)의 git은 패널 읽기 상한을 기다리지 않는다.
    #[test]
    fn user_actions_skip_the_panel_cap() {
        let tmp = tempfile::tempdir().unwrap();
        let repo = init_repo(tmp.path());
        let held: Vec<_> = (0..READONLY_PARALLEL)
            .map(|_| READONLY_SLOTS.enter())
            .collect();
        let (tx, rx) = std::sync::mpsc::channel();
        let r = repo.clone();
        std::thread::spawn(move || {
            let _ = dirt(&r);
            let _ = local_branches(&r);
            let _ = default_base(&r);
            tx.send(()).unwrap();
        });
        let done = rx.recv_timeout(Duration::from_secs(20));
        drop(held);
        assert!(done.is_ok(), "패널 상한을 기다렸다");
    }

    #[test]
    fn slots_cap_concurrency() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        let slots = Slots::new(2);
        let (now, peak) = (AtomicUsize::new(0), AtomicUsize::new(0));
        std::thread::scope(|s| {
            for _ in 0..8 {
                s.spawn(|| {
                    let _g = slots.enter();
                    let n = now.fetch_add(1, Ordering::SeqCst) + 1;
                    peak.fetch_max(n, Ordering::SeqCst);
                    std::thread::sleep(Duration::from_millis(20));
                    now.fetch_sub(1, Ordering::SeqCst);
                });
            }
        });
        assert_eq!(peak.load(Ordering::SeqCst), 2);
        assert_eq!(*slots.busy.lock().unwrap(), 0);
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

    /// 마지막 조각이 같은 브랜치(`feat/login`, `fix/login`)는 `-2`, `-3`을 붙인 자리에 만든다.
    #[test]
    fn free_worktree_dir_skips_taken_folders() {
        let dir = tempfile::tempdir().unwrap();
        let repo = init_repo(dir.path());
        let first = free_worktree_dir(&repo, "feat/login");
        assert_eq!(first, default_worktree_dir(&repo, "feat/login"));
        add_worktree(&repo, &first, "feat/login").unwrap();
        let second = free_worktree_dir(&repo, "fix/login");
        assert_eq!(
            second.file_name().unwrap(),
            format!("{}-2", first.file_name().unwrap().to_string_lossy()).as_str()
        );
        add_worktree(&repo, &second, "fix/login").unwrap();
        assert_eq!(current_branch(&second).as_deref(), Some("fix/login"));
        let third = free_worktree_dir(&repo, "chore/login");
        assert!(third.to_string_lossy().ends_with("-login-3"), "{third:?}");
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

    /// 테스트 저장소에서 git을 실행하고 출력을 돌려준다(커밋 작성자 고정).
    fn out(repo: &Path, args: &[&str]) -> String {
        let out = command("git")
            .arg("-C")
            .arg(repo)
            .args(["-c", "user.name=t", "-c", "user.email=t@example.com"])
            .args(["-c", "commit.gpgsign=false"])
            .args(args)
            .output()
            .unwrap();
        assert!(
            out.status.success(),
            "{args:?}: {}",
            String::from_utf8_lossy(&out.stderr)
        );
        String::from_utf8_lossy(&out.stdout).trim().to_owned()
    }

    #[test]
    fn default_base_follows_orca_order() {
        let dir = tempfile::tempdir().unwrap();
        let repo = init_repo(dir.path());
        out(&repo, &["branch", "-M", "work"]);
        // main/master/원격 없음 → 메인 폴더 HEAD.
        assert_eq!(default_base(&repo), None);
        out(&repo, &["branch", "master"]);
        assert_eq!(default_base(&repo).as_deref(), Some("master"));
        out(&repo, &["branch", "main"]);
        assert_eq!(default_base(&repo).as_deref(), Some("main"));
        out(&repo, &["update-ref", "refs/remotes/origin/master", "HEAD"]);
        assert_eq!(default_base(&repo).as_deref(), Some("origin/master"));
        out(&repo, &["update-ref", "refs/remotes/origin/main", "HEAD"]);
        assert_eq!(default_base(&repo).as_deref(), Some("origin/main"));
        out(
            &repo,
            &["update-ref", "refs/remotes/origin/develop", "HEAD"],
        );
        out(
            &repo,
            &[
                "symbolic-ref",
                "refs/remotes/origin/HEAD",
                "refs/remotes/origin/develop",
            ],
        );
        assert_eq!(default_base(&repo).as_deref(), Some("origin/develop"));
    }

    #[test]
    fn changed_z_lists_new_paths_without_deleted() {
        let out = concat!(
            "1 .M N... 100644 100644 100644 a b src/a b.rs\0",
            "1 A. N... 000000 100644 100644 0 b added.txt\0",
            "1 .D N... 100644 100644 000000 a b gone.txt\0",
            "1 D. N... 100644 000000 000000 a 0 staged_gone.txt\0",
            "2 R. N... 100644 100644 100644 a b R100 new/name.rs\0old/name.rs\0",
            "u UU N... 100644 100644 100644 100644 a b c conflict.rs\0",
            "? dir/untracked.txt\0",
        );
        assert_eq!(
            parse_changed_z(out),
            vec![
                "src/a b.rs",
                "added.txt",
                "new/name.rs",
                "conflict.rs",
                "dir/untracked.txt"
            ]
        );
        assert!(parse_changed_z("").is_empty());
    }

    #[test]
    fn status_v2_gives_branch_and_changed_count() {
        let clean = "# branch.oid 2dcc\n# branch.head main\n# branch.upstream origin/main\n# branch.ab +0 -0\n";
        assert_eq!(parse_status_v2(clean), (Some("main".into()), 0));
        let dirty = "# branch.oid (initial)\n# branch.head trunk\n1 .M N... 100644 100644 100644 a b x.rs\n? new.txt\n";
        assert_eq!(parse_status_v2(dirty), (Some("trunk".into()), 2));
        let detached = "# branch.oid 2dcc\n# branch.head (detached)\n";
        assert_eq!(parse_status_v2(detached), (None, 0));
    }

    #[test]
    fn pick_default_base_follows_orca_order() {
        assert_eq!(pick_default_base(""), None);
        assert_eq!(
            pick_default_base("refs/heads/master\t\n").as_deref(),
            Some("master")
        );
        assert_eq!(
            pick_default_base(
                "refs/heads/main\t\nrefs/heads/master\t\nrefs/remotes/origin/master\t\n"
            )
            .as_deref(),
            Some("origin/master")
        );
        let with_head = "refs/heads/main\t\nrefs/remotes/origin/HEAD\trefs/remotes/origin/develop\nrefs/remotes/origin/develop\t\nrefs/remotes/origin/main\t\n";
        assert_eq!(
            pick_default_base(with_head).as_deref(),
            Some("origin/develop")
        );
        // 가리키는 곳이 목록에 없으면 다음 순서로.
        let dangling =
            "refs/remotes/origin/HEAD\trefs/remotes/origin/gone\nrefs/remotes/origin/main\t\n";
        assert_eq!(pick_default_base(dangling).as_deref(), Some("origin/main"));
    }

    #[test]
    fn default_base_skips_dangling_origin_head() {
        let dir = tempfile::tempdir().unwrap();
        let repo = init_repo(dir.path());
        out(&repo, &["branch", "-M", "work"]);
        out(&repo, &["update-ref", "refs/remotes/origin/main", "HEAD"]);
        out(
            &repo,
            &[
                "symbolic-ref",
                "refs/remotes/origin/HEAD",
                "refs/remotes/origin/gone",
            ],
        );
        assert_eq!(default_base(&repo).as_deref(), Some("origin/main"));
        assert_eq!(
            summary(&repo).unwrap().default_base.as_deref(),
            Some("origin/main")
        );
    }

    #[test]
    fn validate_base_needs_a_commit() {
        let dir = tempfile::tempdir().unwrap();
        let repo = init_repo(dir.path());
        out(&repo, &["branch", "-M", "main"]);
        assert!(validate_base(&repo, "main"));
        assert!(validate_base(&repo, "HEAD"));
        for bad in ["", "nope", "-x", "--help", "a b"] {
            assert!(!validate_base(&repo, bad), "{bad:?}");
        }
    }

    #[test]
    fn add_worktree_from_branches_off_the_base() {
        let dir = tempfile::tempdir().unwrap();
        let repo = init_repo(dir.path());
        out(&repo, &["branch", "-M", "main"]);
        let base = out(&repo, &["rev-parse", "HEAD"]);
        // 메인 폴더는 다른 브랜치에서 커밋을 하나 더 했다.
        out(&repo, &["switch", "-q", "-c", "other"]);
        out(&repo, &["commit", "-q", "--allow-empty", "-m", "other"]);

        assert!(!branch_exists(&repo, "monza"));
        let wt = dir.path().join("app-monza");
        add_worktree_from(&repo, &wt, "monza", Some("main")).unwrap();
        assert!(branch_exists(&repo, "monza"));
        assert_eq!(out(&wt, &["rev-parse", "HEAD"]), base);
    }

    #[test]
    fn local_branches_lists_heads_once() {
        let dir = tempfile::tempdir().unwrap();
        let repo = init_repo(dir.path());
        out(&repo, &["branch", "-M", "main"]);
        out(&repo, &["branch", "feat/login"]);
        let mut got = local_branches(&repo);
        got.sort();
        assert_eq!(got, vec!["feat/login".to_owned(), "main".to_owned()]);
        // 저장소가 아니면 빈 목록.
        assert!(local_branches(&dir.path().join("none")).is_empty());
    }

    #[test]
    fn branches_and_current_matches_current_branch() {
        let dir = tempfile::tempdir().unwrap();
        let repo = init_repo(dir.path());
        out(&repo, &["branch", "-M", "main"]);
        out(&repo, &["branch", "feat/login"]);
        let wt = dir.path().join("wt");
        out(
            &repo,
            &["worktree", "add", "-q", wt.to_str().unwrap(), "feat/login"],
        );
        assert_eq!(branches_and_current(&repo).1.as_deref(), Some("main"));
        assert_eq!(branches_and_current(&wt).1.as_deref(), Some("feat/login"));
        assert_eq!(branches_and_current(&wt).1, current_branch(&wt));
        out(&repo, &["checkout", "-q", "--detach"]);
        let (names, current) = branches_and_current(&repo);
        assert_eq!((names.len(), current), (2, None));
        assert_eq!(current_branch(&repo), None);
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
        assert!(w[2].locked && !w[1].locked);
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

    /// 마지막 fetch: `FETCH_HEAD` 수정 시각만 본다(git을 띄우지 않는다). 없으면 None.
    /// 연결된 worktree에서 물어도 공통 `.git`의 것을 본다.
    #[test]
    fn last_fetch_reads_fetch_head_time() {
        let dir = tempfile::tempdir().unwrap();
        let repo = init_repo(dir.path());
        assert_eq!(last_fetch(&repo), None);
        assert_eq!(summary(&repo).unwrap().last_fetch, None);

        std::fs::write(repo.join(".git").join("FETCH_HEAD"), "x").unwrap();
        let at = last_fetch(&repo).expect("FETCH_HEAD가 있다");
        let age = jiff::Timestamp::now() - at;
        assert!(age.as_secs().abs() < 120, "{age:?}");
        assert_eq!(summary(&repo).unwrap().last_fetch, Some(at));

        let wt = dir.path().join("app-wt");
        add_worktree(&repo, &wt, "wt").unwrap();
        assert_eq!(last_fetch(&wt), Some(at), "worktree는 공통 폴더를 본다");
        assert_eq!(last_fetch(dir.path()), None, "저장소 아님");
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

    fn branch_exists(repo: &Path, b: &str) -> bool {
        git(repo, &["rev-parse", "--verify", &format!("refs/heads/{b}")]).is_some()
    }

    #[test]
    fn remove_rejects_main_unknown_and_detached() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        assert_eq!(
            remove_worktree(&repo, &repo, false, RemoveOptions::default()).unwrap_err(),
            WorktreeOpError::MainFolder
        );
        let elsewhere = dir.path().join("not-a-worktree");
        std::fs::create_dir(&elsewhere).unwrap();
        assert_eq!(
            remove_worktree(&repo, &elsewhere, false, RemoveOptions::default()).unwrap_err(),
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
            remove_worktree(&repo, &detached, false, RemoveOptions::default()).unwrap_err(),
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
            remove_worktree(&repo, &wt, true, RemoveOptions::default()),
            Err(WorktreeOpError::Blocked(_))
        ));
        std::fs::write(wt.join("scratch.txt"), "s").unwrap();
        assert_eq!(
            remove_worktree(&repo, &wt, false, RemoveOptions::default()).unwrap_err(),
            WorktreeOpError::Changes(vec!["?? scratch.txt".into()])
        );
        assert!(wt.join("scratch.txt").exists());
        assert!(branch_exists(&repo, "feat"));
        // 강제해도 살아 있는 세션은 막는다.
        let force = RemoveOptions {
            force: true,
            ..Default::default()
        };
        assert!(matches!(
            remove_worktree(&repo, &wt, true, force),
            Err(WorktreeOpError::Blocked(_))
        ));
        assert!(wt.exists());
    }

    /// 커밋 안 된 변경은 확인(`force`)을 받으면 지운다. 이름 바꾼 파일은 한 줄로 알린다.
    #[test]
    fn force_removes_worktree_with_changes() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        let wt = dir.path().join("app-feat");
        add_worktree(&repo, &wt, "feat").unwrap();
        commit_file(&wt, "a.txt", "a");
        run(&repo, &["merge", "-q", "--no-ff", "--no-edit", "feat"]);
        run(&wt, &["mv", "a.txt", "b.txt"]);
        std::fs::write(wt.join("new.txt"), "n").unwrap();

        let Err(WorktreeOpError::Changes(lines)) =
            remove_worktree(&repo, &wt, false, RemoveOptions::default())
        else {
            panic!("changes must block without force");
        };
        assert_eq!(lines, ["R  b.txt", "?? new.txt"]);

        let r = remove_worktree(
            &repo,
            &wt,
            false,
            RemoveOptions {
                force: true,
                ..Default::default()
            },
        )
        .unwrap();
        assert!(r.branch_deleted);
        assert!(!wt.exists());
        assert!(!branch_exists(&repo, "feat"));
    }

    /// 안 합친 브랜치는 `delete_branch`일 때만 지운다. 기준 브랜치는 골라도 지우지 않는다.
    #[test]
    fn delete_branch_removes_unmerged_branch_but_never_base() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        let delete = RemoveOptions {
            delete_branch: true,
            ..Default::default()
        };

        let wip = dir.path().join("app-wip");
        add_worktree(&repo, &wip, "wip").unwrap();
        commit_file(&wip, "w.txt", "w");
        let r = remove_worktree(&repo, &wip, false, delete).unwrap();
        assert!(r.branch_deleted);
        assert!(!wip.exists());
        assert!(!branch_exists(&repo, "wip"));

        let dev = dir.path().join("app-dev");
        add_worktree(&repo, &dev, "develop").unwrap();
        commit_file(&dev, "d.txt", "d");
        let r = remove_worktree(&repo, &dev, false, delete).unwrap();
        assert!(!r.branch_deleted);
        assert!(branch_exists(&repo, "develop"));
    }

    /// 잠긴 worktree(`git worktree lock`, 이유 있음·없음)는 다른 쪽 것이다: 정리 대상이 아니고 지우지도 않는다.
    #[test]
    fn locked_worktree_is_not_cleaned() {
        let out = "worktree /r/app\nHEAD 1111111111111111111111111111111111111111\nbranch refs/heads/main\n\n\
                   worktree /r/a\nHEAD 1111111111111111111111111111111111111111\nbranch refs/heads/a\nlocked\n\n\
                   worktree /r/b\nHEAD 1111111111111111111111111111111111111111\nbranch refs/heads/b\nlocked claude agent agent-1 (pid 42)\n";
        let w = parse_worktrees(out);
        assert_eq!(
            w.iter().map(|w| w.locked).collect::<Vec<_>>(),
            [false, true, true]
        );

        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        let free = dir.path().join("app-free");
        let held = dir.path().join("app-held");
        add_worktree(&repo, &free, "free").unwrap();
        add_worktree(&repo, &held, "held").unwrap();
        for (wt, b) in [(&free, "free"), (&held, "held")] {
            commit_file(wt, &format!("{b}.txt"), b);
            run(&repo, &["merge", "-q", "--no-ff", "--no-edit", b]);
        }
        run(
            &repo,
            &[
                "worktree",
                "lock",
                "--reason",
                "claude agent agent-1 (pid 42)",
                held.to_str().unwrap(),
            ],
        );

        let report = cleanable_worktrees(&repo, |_| false).unwrap();
        let key = |p: &Path| crate::paths::compare_key(p);
        assert_eq!(
            report.paths.iter().map(|p| key(p)).collect::<Vec<_>>(),
            [key(&free)]
        );
        assert_eq!(report.blocked.len(), 1);
        assert_eq!(key(&report.blocked[0].path), key(&held));
        assert_eq!(report.blocked[0].reason, Blocked::Locked);

        assert_eq!(
            remove_worktree(&repo, &held, false, RemoveOptions::default()).unwrap_err(),
            WorktreeOpError::Locked
        );
        assert!(held.is_dir());
        assert!(branch_exists(&repo, "held"));
    }

    /// 폴더가 이미 사라진 worktree도 목록에서 지울 수 있다. 잃을 변경이 없으니 막지 않는다.
    #[test]
    fn remove_clears_worktree_whose_folder_is_gone() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        let gone = dir.path().join("app-gone");
        add_worktree(&repo, &gone, "gone").unwrap();
        std::fs::remove_dir_all(&gone).unwrap();

        let r = remove_worktree(&repo, &gone, false, RemoveOptions::default()).unwrap();
        assert_eq!(r.branch, "gone");
        assert!(
            worktrees(&repo)
                .unwrap()
                .iter()
                .all(|w| !w.path.ends_with("app-gone"))
        );
    }

    #[test]
    fn remove_deletes_merged_branch_and_keeps_unmerged_one() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());

        let done = dir.path().join("app-done");
        add_worktree(&repo, &done, "done").unwrap();
        commit_file(&done, "d.txt", "d");
        run(&repo, &["merge", "-q", "--no-ff", "--no-edit", "done"]);
        let r = remove_worktree(&repo, &done, false, RemoveOptions::default()).unwrap();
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
        let r = remove_worktree(&repo, &wip, false, RemoveOptions::default()).unwrap();
        assert!(!r.branch_deleted, "unmerged branch is kept");
        assert!(!wip.exists());
        assert!(branch_exists(&repo, "wip"));
    }

    /// 정리 가: 지워도 잃을 게 없는 worktree만.
    #[test]
    fn cleanable_lists_only_worktrees_that_lose_nothing() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        let key = |p: &Path| crate::paths::compare_key(p);

        // 만든 뒤 커밋한 적 없음 → 불가(다른 세션이 막 만들어 작업 중일 수 있다). 직접 정리는 된다.
        let empty = dir.path().join("app-empty");
        add_worktree(&repo, &empty, "empty").unwrap();
        // 커밋했고 합쳐짐 → 가능.
        let merged = dir.path().join("app-merged");
        add_worktree(&repo, &merged, "merged").unwrap();
        commit_file(&merged, "m.txt", "m");
        run(&repo, &["merge", "-q", "--no-ff", "--no-edit", "merged"]);
        // 합쳐지지 않은 커밋 → 불가.
        let wip = dir.path().join("app-wip");
        add_worktree(&repo, &wip, "wip").unwrap();
        commit_file(&wip, "w.txt", "w");
        // 새 커밋은 없지만 추적 안 된 파일 → 불가.
        let dirty = dir.path().join("app-dirty");
        add_worktree(&repo, &dirty, "dirty").unwrap();
        std::fs::write(dirty.join("scratch.txt"), "s").unwrap();
        // 커밋했고 합쳐졌지만 추적 안 된 파일 → 불가(이유: 변경).
        let edited = dir.path().join("app-edited");
        add_worktree(&repo, &edited, "edited").unwrap();
        commit_file(&edited, "e.txt", "e");
        run(&repo, &["merge", "-q", "--no-ff", "--no-edit", "edited"]);
        std::fs::write(edited.join("scratch.txt"), "s").unwrap();
        // 끝나지 않은 세션 → 불가.
        let live = dir.path().join("app-live");
        add_worktree(&repo, &live, "live").unwrap();
        // detached → 불가.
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
        // 폴더가 사라짐 → 판단할 수 없어 불가.
        let gone = dir.path().join("app-gone");
        add_worktree(&repo, &gone, "gone").unwrap();
        std::fs::remove_dir_all(&gone).unwrap();

        let live_key = key(&live);
        let report = cleanable_worktrees(&repo, |p| key(p) == live_key).unwrap();
        let got: Vec<String> = report.paths.iter().map(|p| key(p)).collect();
        assert_eq!(got, vec![key(&merged)]);
        // 정리 못 하는 것마다 첫 이유 하나 (메인 폴더는 빠진다).
        let mut why: Vec<(String, Blocked)> = report
            .blocked
            .iter()
            .map(|b| (key(&b.path), b.reason))
            .collect();
        why.sort();
        let mut want = vec![
            (key(&empty), Blocked::NoCommits),
            (key(&wip), Blocked::NotMerged),
            (key(&dirty), Blocked::NoCommits),
            (key(&edited), Blocked::Changes),
            (key(&live), Blocked::Session),
            (key(&detached), Blocked::Detached),
            (key(&gone), Blocked::Missing),
        ];
        want.sort();
        assert_eq!(why, want);
        // 안 합친 것만 기준에 없는 커밋 수를 센다(확인 창에 보인다).
        let unmerged: Vec<(String, Option<u32>)> = report
            .blocked
            .iter()
            .filter(|b| b.unmerged.is_some())
            .map(|b| (key(&b.path), b.unmerged))
            .collect();
        assert_eq!(unmerged, vec![(key(&wip), Some(1))]);
        assert!(
            remove_worktree(&repo, &empty, false, RemoveOptions::default())
                .unwrap()
                .branch_deleted
        );
    }

    /// 무시된 폴더 안의 링크(정션)는 `git status`에 안 보인다. 정리하면 링크 너머가 지워질 수
    /// 있으니 막고, 정리 가능 목록에서도 뺀다 (#198).
    #[test]
    fn worktree_with_link_is_not_cleaned() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        std::fs::write(
            repo.join(".git/info/exclude"),
            "node_modules
",
        )
        .unwrap();
        let outside = dir.path().join("outside");
        let kept = outside.join("keep.txt");
        std::fs::create_dir_all(&outside).unwrap();
        std::fs::write(&kept, "k").unwrap();

        let wt = dir.path().join("app-linked");
        add_worktree(&repo, &wt, "linked").unwrap();
        // 커밋하고 합쳐 두어 링크가 첫 이유가 되게 한다.
        commit_file(&wt, "l.txt", "l");
        run(&repo, &["merge", "-q", "--no-ff", "--no-edit", "linked"]);
        std::fs::create_dir_all(wt.join("node_modules")).unwrap();
        crate::paths::make_link(&outside, &wt.join("node_modules").join("dep"));
        assert!(!dirt(&wt).unwrap().changes, "git ignores the link");

        let report = cleanable_worktrees(&repo, |_| false).unwrap();
        assert!(report.paths.is_empty());
        assert_eq!(report.blocked.len(), 1);
        assert_eq!(report.blocked[0].reason, Blocked::Link);
        // 확인 없이는 링크를 알리기만 하고 아무것도 지우지 않는다.
        let shown = Path::new("node_modules").join("dep");
        assert_eq!(
            remove_worktree(&repo, &wt, false, RemoveOptions::default()),
            Err(WorktreeOpError::Links(vec![
                shown.to_string_lossy().into_owned()
            ]))
        );
        assert!(wt.exists());
        assert!(kept.exists());
        assert!(branch_exists(&repo, "linked"));

        // 확인하면 링크 자체만 지우고 정리한다. 링크가 가리키던 바깥 파일은 남는다.
        assert!(
            remove_worktree(
                &repo,
                &wt,
                false,
                RemoveOptions {
                    links_ok: true,
                    ..Default::default()
                }
            )
            .unwrap()
            .branch_deleted
        );
        assert!(!wt.exists());
        assert!(kept.exists(), "the link target must survive");
    }

    /// `node_modules` 자체가 정션(바깥 폴더를 가리킴)인 worktree도 확인 뒤 정리된다.
    #[test]
    fn worktree_whose_node_modules_is_a_link_is_removed_after_confirmation() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        std::fs::write(
            repo.join(".git/info/exclude"),
            "node_modules
",
        )
        .unwrap();
        let shared = dir.path().join("shared_modules");
        std::fs::create_dir_all(shared.join("pkg")).unwrap();
        std::fs::write(shared.join("pkg/index.js"), "x").unwrap();

        let wt = dir.path().join("app-nm");
        add_worktree(&repo, &wt, "nm").unwrap();
        commit_file(&wt, "n.txt", "n");
        run(&repo, &["merge", "-q", "--no-ff", "--no-edit", "nm"]);
        crate::paths::make_link(&shared, &wt.join("node_modules"));

        assert_eq!(
            remove_worktree(&repo, &wt, false, RemoveOptions::default()),
            Err(WorktreeOpError::Links(vec!["node_modules".into()]))
        );
        remove_worktree(
            &repo,
            &wt,
            false,
            RemoveOptions {
                links_ok: true,
                ..Default::default()
            },
        )
        .unwrap();
        assert!(!wt.exists());
        assert!(shared.join("pkg/index.js").exists());
    }

    /// git이 무시하는 파일(.env 등)은 `git worktree remove`가 묻지 않고 지운다. 정리 가능에서 빼고,
    /// 하나씩 지울 때는 `ignored_ok`를 받아야 지운다. 빌드 결과는 세지 않는다 (#255).
    #[test]
    fn worktree_with_ignored_files_needs_confirmation() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        std::fs::write(
            repo.join(".git/info/exclude"),
            ".env\ntarget\nsecrets/\n*.iml\n",
        )
        .unwrap();
        let merged = |name: &str| {
            let wt = dir.path().join(format!("app-{name}"));
            add_worktree(&repo, &wt, name).unwrap();
            commit_file(&wt, &format!("{name}.txt"), name);
            run(&repo, &["merge", "-q", "--no-ff", "--no-edit", name]);
            wt
        };
        // 빌드 결과·IDE 파일만 있으면 예전처럼 정리 가능.
        let built = merged("built");
        std::fs::create_dir_all(built.join("sub/target")).unwrap();
        std::fs::write(built.join("sub/target/a.o"), "o").unwrap();
        std::fs::write(built.join("app.iml"), "i").unwrap();
        let env = merged("env");
        std::fs::write(env.join(".env"), "KEY=1").unwrap();
        std::fs::create_dir_all(env.join("secrets")).unwrap();
        std::fs::write(env.join("secrets/k"), "k").unwrap();
        std::fs::create_dir_all(env.join("target")).unwrap();
        std::fs::write(env.join("target/a.o"), "o").unwrap();

        assert_eq!(dirt(&built), Ok(Dirt::default()));
        assert_eq!(
            dirt(&env),
            Ok(Dirt {
                ignored: vec![".env".into(), "secrets/".into()],
                ..Dirt::default()
            })
        );
        let report = cleanable_worktrees(&repo, |_| false).unwrap();
        let key = crate::paths::compare_key;
        assert_eq!(
            report.paths.iter().map(|p| key(p)).collect::<Vec<_>>(),
            vec![key(&built)]
        );
        assert_eq!(report.blocked.len(), 1);
        assert_eq!(report.blocked[0].reason, Blocked::Ignored);

        assert_eq!(
            remove_worktree(&repo, &env, false, RemoveOptions::default()),
            Err(WorktreeOpError::Ignored(vec![
                ".env".into(),
                "secrets/".into()
            ]))
        );
        assert!(env.join(".env").exists());
        assert!(branch_exists(&repo, "env"));
        assert!(
            remove_worktree(
                &repo,
                &env,
                false,
                RemoveOptions {
                    ignored_ok: true,
                    ..Default::default()
                }
            )
            .unwrap()
            .branch_deleted
        );
        assert!(!env.exists());
        assert!(
            remove_worktree(&repo, &built, false, RemoveOptions::default())
                .unwrap()
                .branch_deleted
        );
    }

    /// 알릴 무시된 파일은 [`IGNORED_SHOWN`]개까지만 센다. 커밋 안 된 변경은 따로 본다.
    #[test]
    fn dirt_caps_ignored_and_sees_changes() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        std::fs::write(repo.join(".git/info/exclude"), "*.local\n").unwrap();
        for i in 0..IGNORED_SHOWN + 3 {
            std::fs::write(repo.join(format!("{i}.local")), "x").unwrap();
        }
        let d = dirt(&repo).unwrap();
        assert!(!d.changes);
        assert_eq!(d.ignored.len(), IGNORED_SHOWN);
        std::fs::write(repo.join("new.txt"), "n").unwrap();
        assert!(dirt(&repo).unwrap().changes);
    }

    /// 사용자가 `status.showUntrackedFiles=no`를 써도 `--ignored=matching`이 실패하지 않고,
    /// 추적 안 하는 파일·무시된 파일을 그대로 본다.
    #[test]
    fn dirt_ignores_show_untracked_files_config() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        run(&repo, &["config", "status.showUntrackedFiles", "no"]);
        std::fs::write(repo.join(".git/info/exclude"), "*.local\n").unwrap();
        std::fs::write(repo.join("a.local"), "x").unwrap();
        let d = dirt(&repo).unwrap();
        assert!(!d.changes);
        assert_eq!(d.ignored, vec!["a.local".to_owned()]);
        std::fs::write(repo.join("new.txt"), "n").unwrap();
        assert!(dirt(&repo).unwrap().changes);
    }

    /// develop 흐름: 메인 폴더 HEAD(main)에 없어도 `origin/develop`에 합쳐졌으면 정리 가능이고 브랜치도 지운다.
    /// 기본 브랜치(develop 등)를 체크아웃한 worktree는 정리 가능으로 잡지 않고, 정리해도 그 브랜치는 남긴다.
    #[test]
    fn merged_into_origin_develop_counts_as_merged() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        let key = |p: &Path| crate::paths::compare_key(p);
        let dev = dir.path().join("app-develop");
        add_worktree(&repo, &dev, "develop").unwrap();
        let feat = dir.path().join("app-feat");
        add_worktree(&repo, &feat, "feat").unwrap();
        commit_file(&feat, "f.txt", "f");
        run(&dev, &["merge", "-q", "--no-ff", "--no-edit", "feat"]);
        let dev_head = git(&dev, &["rev-parse", "HEAD"]).unwrap();
        run(
            &repo,
            &["update-ref", "refs/remotes/origin/develop", dev_head.trim()],
        );
        assert!(!is_ancestor(&repo, "refs/heads/feat", "HEAD"));

        let report = cleanable_worktrees(&repo, |_| false).unwrap();
        let got: Vec<String> = report.paths.iter().map(|p| key(p)).collect();
        assert!(got.contains(&key(&feat)), "{got:?}");
        assert!(!got.contains(&key(&dev)), "{got:?}");
        assert!(
            report
                .blocked
                .iter()
                .any(|b| key(&b.path) == key(&dev) && b.reason == Blocked::Base)
        );

        let removed = remove_worktree(&repo, &feat, false, RemoveOptions::default()).unwrap();
        assert!(removed.branch_deleted);
        assert!(!branch_exists(&repo, "feat"));
        let removed = remove_worktree(&repo, &dev, false, RemoveOptions::default()).unwrap();
        assert!(!removed.branch_deleted);
        assert!(branch_exists(&repo, "develop"));
    }

    /// 정리 가능 목록은 worktree마다 merge-base를 부르지 않고 기준마다 한 번에 본다.
    /// 판단은 [`merged_into_base`]와 같아야 한다.
    #[test]
    fn merged_branches_agree_with_single_checks() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        let dev = dir.path().join("app-develop");
        add_worktree(&repo, &dev, "develop").unwrap();
        for (name, merge_into) in [("a", Some("main")), ("b", Some("develop")), ("c", None)] {
            let wt = dir.path().join(format!("app-{name}"));
            add_worktree(&repo, &wt, name).unwrap();
            commit_file(&wt, "x.txt", name);
            match merge_into {
                Some("main") => run(&repo, &["merge", "-q", "--no-ff", "--no-edit", name]),
                Some(_) => run(&dev, &["merge", "-q", "--no-ff", "--no-edit", name]),
                None => {}
            }
        }
        add_worktree(&repo, &dir.path().join("app-d"), "d").unwrap();
        let dev_head = git(&dev, &["rev-parse", "HEAD"]).unwrap();
        run(
            &repo,
            &["update-ref", "refs/remotes/origin/develop", dev_head.trim()],
        );
        let targets = merge_targets(&repo);
        let merged = merged_branches(&repo, &targets);
        for branch in ["a", "b", "c", "d", "develop", "main", "master"] {
            assert_eq!(
                merged.contains(branch) && !is_base_branch(branch, &targets),
                merged_into_base(&repo, branch, &targets),
                "{branch}"
            );
        }
        assert!(merged.contains("a") && merged.contains("b") && merged.contains("d"));
        assert!(!merged.contains("c"));
    }

    /// git을 띄우지 않고 `.git` 파일만 보고 연결된 worktree의 메인 폴더를 찾는다.
    #[test]
    fn worktree_owner_reads_the_git_file() {
        let dir = tempfile::tempdir().unwrap();
        let repo = init_repo(dir.path());
        let wt = dir.path().join("app-x");
        add_worktree(&repo, &wt, "x").unwrap();
        let key = |o: WorktreeOwner| match o {
            WorktreeOwner::Linked { main, .. } => Some(crate::paths::compare_key(&main)),
            _ => None,
        };
        let main = Some(crate::paths::compare_key(&repo));
        assert_eq!(key(worktree_owner(&wt)), main);
        assert_eq!(key(worktree_owner(&wt.join("src").join("gone"))), main);
        assert_eq!(worktree_owner(&repo), WorktreeOwner::NotLinked);
        assert_eq!(worktree_owner(&repo.join("sub")), WorktreeOwner::NotLinked);
        let plain = dir.path().join("plain");
        std::fs::create_dir_all(&plain).unwrap();
        assert_eq!(worktree_owner(&plain), WorktreeOwner::NotLinked);
        // 알아볼 수 없는 `.git` 파일은 모른다고 본다.
        let odd = dir.path().join("odd");
        std::fs::create_dir_all(&odd).unwrap();
        std::fs::write(odd.join(".git"), "nonsense").unwrap();
        assert_eq!(worktree_owner(&odd), WorktreeOwner::Unknown);
        // 상대 경로 gitdir도 그 폴더 기준으로 푼다.
        let rel = dir.path().join("rel");
        std::fs::create_dir_all(&rel).unwrap();
        std::fs::write(
            rel.join(".git"),
            "gitdir: ../app/.git/worktrees/rel
",
        )
        .unwrap();
        assert_eq!(key(worktree_owner(&rel)), main);
    }

    #[test]
    fn cleanable_of_non_repo_is_git_error() {
        let dir = tempfile::tempdir().unwrap();
        assert!(cleanable_worktrees(dir.path(), |_| false).is_err());
    }

    #[test]
    fn is_repo_root_only_for_the_top_folder() {
        let dir = tempfile::tempdir().unwrap();
        let repo = init_repo(dir.path());
        let sub = repo.join("web");
        std::fs::create_dir(&sub).unwrap();
        assert!(is_repo_root(&repo));
        assert!(!is_repo_root(&sub));
        assert!(is_repo(&sub));
        assert!(!is_repo_root(dir.path()));
    }

    /// 보관됨: worktree를 지웠지만 합치지 않아 남은 브랜치. [되살리기]로 같은 자리에 다시 만든다.
    #[test]
    fn archived_branches_and_restore() {
        let dir = tempfile::tempdir().unwrap();
        let repo = repo_with_identity(dir.path());
        let key = |p: &Path| crate::paths::compare_key(p);
        // 합치지 않은 커밋이 있는 worktree를 지운다 → 브랜치가 남아 보관됨.
        let wip = default_worktree_dir(&repo, "wip");
        add_worktree(&repo, &wip, "wip").unwrap();
        commit_file(&wip, "w.txt", "w");
        assert!(
            !remove_worktree(&repo, &wip, false, RemoveOptions::default())
                .unwrap()
                .branch_deleted
        );
        // 합친 브랜치·worktree가 있는 브랜치·기준 브랜치는 보관됨이 아니다.
        let merged = dir.path().join("app-merged");
        add_worktree(&repo, &merged, "merged").unwrap();
        commit_file(&merged, "m.txt", "m");
        run(&repo, &["merge", "-q", "--no-ff", "--no-edit", "merged"]);
        run(&repo, &["worktree", "remove", merged.to_str().unwrap()]);
        let busy = dir.path().join("app-busy");
        add_worktree(&repo, &busy, "busy").unwrap();
        commit_file(&busy, "b.txt", "b");
        run(&repo, &["branch", "develop"]);

        let report = cleanable_worktrees(&repo, |_| false).unwrap();
        let names: Vec<&str> = report.archived.iter().map(|a| a.branch.as_str()).collect();
        assert_eq!(names, vec!["wip"]);
        assert!(!report.archived[0].date.is_empty());

        // 되살리기: 같은 자리에 그 브랜치로 다시 만든다. 커밋은 그대로.
        let path = restore_worktree(&repo, "wip").unwrap();
        assert_eq!(key(&path), key(&wip));
        assert!(wip.join("w.txt").is_file());
        assert_eq!(current_branch(&wip).as_deref(), Some("wip"));
        assert!(
            cleanable_worktrees(&repo, |_| false)
                .unwrap()
                .archived
                .is_empty()
        );

        // 이미 worktree가 있는 브랜치·없는 브랜치·옵션처럼 보이는 이름은 거절, 아무것도 만들지 않는다.
        assert!(matches!(
            restore_worktree(&repo, "wip"),
            Err(WorktreeOpError::Blocked(_))
        ));
        assert!(matches!(
            restore_worktree(&repo, "nope"),
            Err(WorktreeOpError::NoSuchBranch)
        ));
        assert!(matches!(
            restore_worktree(&repo, "-b"),
            Err(WorktreeOpError::NoSuchBranch)
        ));
        // 자리에 다른 폴더가 있으면 막는다.
        commit_file(&repo, "s.txt", "s");
        run(&repo, &["branch", "spare", "HEAD~1"]);
        std::fs::create_dir_all(default_worktree_dir(&repo, "spare")).unwrap();
        assert!(matches!(
            restore_worktree(&repo, "spare"),
            Err(WorktreeOpError::Blocked(_))
        ));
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

    #[test]
    fn worktree_add_gets_longer_timeout() {
        assert_eq!(
            timeout_for(&["worktree", "add", "-b", "x"]),
            GIT_WORKTREE_ADD_TIMEOUT
        );
        assert_eq!(
            timeout_for(&["--no-optional-locks", "worktree", "list"]),
            GIT_TIMEOUT
        );
        assert_eq!(timeout_for(&["status", "--porcelain"]), GIT_TIMEOUT);
    }
}
