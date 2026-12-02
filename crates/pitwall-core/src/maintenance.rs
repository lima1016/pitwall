//! 디스크 정리 (M6.9). Claude Code가 스스로 지우는 폴더와 `%TEMP%`에서 기간이 지난 파일을 재고
//! 지운다. 파일 이름·크기·수정 시각만 보고 내용은 읽지 않는다 (CLAUDE.md 예외 목록).
//! 폴더가 없거나 구조가 바뀌면 조용히 0이다. 링크·정션·재분석 지점은 따라가지도, 세지도, 지우지도 않는다.
//! 폴더는 지우지 않는다. 예외는 `temp` 아래에서 비게 된 오래된 하위 폴더뿐이고 루트는 남긴다.

use std::collections::HashSet;
use std::fs;
use std::io::ErrorKind;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

use serde::{Deserialize, Serialize};

use crate::paths;

/// 디스크 항목 (DESIGN.md M6.9 표).
#[derive(Serialize, Deserialize, Clone, Copy, PartialEq, Eq, Hash, Debug)]
#[serde(rename_all = "snake_case")]
pub enum DiskItemId {
    ClaudeCache,
    ClaudeCheckpoints,
    ClaudeTranscripts,
    Temp,
    PitwallBackups,
}

impl DiskItemId {
    /// 응답·화면 순서.
    pub const ALL: [DiskItemId; 5] = [
        DiskItemId::ClaudeCache,
        DiskItemId::ClaudeCheckpoints,
        DiskItemId::ClaudeTranscripts,
        DiskItemId::Temp,
        DiskItemId::PitwallBackups,
    ];
}

/// 고를 수 있는 기간(일). 이 밖의 값은 서버가 거절한다.
pub const ALLOWED_DAYS: [u32; 3] = [1, 3, 5];

/// `pitwall_backups`에서 남기는 최근 백업 수.
pub const KEEP_BACKUPS: usize = 3;

/// 공식 문서(claude-directory, "Cleaned up automatically")가 적은 `~/.claude` 아래 캐시 폴더.
const CACHE_DIRS: [&str; 7] = [
    "paste-cache",
    "shell-snapshots",
    "debug",
    "image-cache",
    "todos",
    "statsig",
    "logs",
];

/// `pitwall init`이 만든 설정 백업 이름의 앞부분. 다른 파일의 백업이 최근 3개 자리를 차지하지 않게
/// 접두사로 맞춘다.
const BACKUP_PREFIX: &str = "settings.json.pitwall-backup-";

/// 대화 기록 폴더에서 세지도 들어가지도 않는 폴더.
const MEMORY_DIR: &str = "memory";

const DAY_SECS: u64 = 24 * 60 * 60;

/// 항목 위치를 정하는 두 루트. 서버가 `paths::claude_home()`과 `std::env::temp_dir()`로 채운다.
/// 이 두 루트 자체는 링크여도 따라간다. 그 아래는 따라가지 않는다.
#[derive(Debug, Clone)]
pub struct DiskRoots {
    pub claude_home: Option<PathBuf>,
    pub temp: PathBuf,
}

/// 항목 하나를 잰 결과 (`GET /api/maintenance/disk`의 `items` 한 줄).
/// `removable_*`·`protected_files`는 요청한 기간 값이고, `by_days`에 1/3/5일 값이 모두 있다.
#[derive(Serialize, Debug)]
pub struct DiskItem {
    pub id: DiskItemId,
    pub root: Option<PathBuf>,
    pub total_bytes: u64,
    pub total_files: u64,
    pub removable_bytes: u64,
    pub removable_files: u64,
    pub protected_files: u64,
    /// `ALLOWED_DAYS` 순서. 한 번 돈 결과로 센다(기간을 바꿀 때 다시 돌지 않게).
    pub by_days: Vec<PeriodCount>,
}

/// 한 기간의 지울 수 있는 양 (`items[].by_days` 한 줄).
#[derive(Serialize, Debug, Clone, Copy, PartialEq, Eq)]
pub struct PeriodCount {
    pub days: u32,
    pub removable_bytes: u64,
    pub removable_files: u64,
    pub protected_files: u64,
}

/// 정리 결과 (`POST /api/maintenance/disk/clean`의 응답).
#[derive(Serialize, Default, Debug)]
pub struct CleanReport {
    pub removed_files: u64,
    pub removed_bytes: u64,
    pub skipped_in_use: u64,
    pub skipped_protected: u64,
}

/// 다섯 항목을 잰다. `DiskItemId::ALL` 순서로 한 줄씩 돌려준다. 루트가 없으면 0으로 채운 줄이다.
/// 수정 시각이 `days`일보다 오래된 파일이 지울 수 있는 것이고, `protected`의 세션 id는
/// 기간과 상관없이 남긴다(체크포인트·대화 기록). 폴더는 항목마다 한 번만 돈다.
pub fn scan(
    roots: &DiskRoots,
    days: u32,
    protected: &HashSet<String>,
    now: SystemTime,
) -> Vec<DiskItem> {
    DiskItemId::ALL
        .iter()
        .map(|&id| measure(id, candidates(roots, id, protected), days, now))
        .collect()
}

/// 한 항목의 후보를 크기와 수로 줄인다. 기간별 셈은 메모리에 든 목록만 다시 본다.
fn measure(id: DiskItemId, sel: Selection, days: u32, now: SystemTime) -> DiskItem {
    let picked = count(&sel.files, days, now);
    let by_days = ALLOWED_DAYS
        .iter()
        .map(|&d| count(&sel.files, d, now))
        .collect();
    DiskItem {
        id,
        root: sel.root,
        total_bytes: sel.files.iter().map(|c| c.bytes).sum(),
        total_files: sel.files.len() as u64,
        removable_bytes: picked.removable_bytes,
        removable_files: picked.removable_files,
        protected_files: picked.protected_files,
        by_days,
    }
}

fn count(files: &[Candidate], days: u32, now: SystemTime) -> PeriodCount {
    let cutoff = Cutoff::new(now, days);
    let mut p = PeriodCount {
        days,
        removable_bytes: 0,
        removable_files: 0,
        protected_files: 0,
    };
    for c in files {
        match c.class(cutoff) {
            Class::Removable => {
                p.removable_bytes += c.bytes;
                p.removable_files += 1;
            }
            Class::Protected => p.protected_files += 1,
            Class::Kept => {}
        }
    }
    p
}

/// 고른 항목에서 지울 수 있는 파일을 지운다. 대상은 여기서 다시 고른다(이전 재기 결과를 믿지 않는다).
/// 지우다 실패한 파일(다른 프로세스가 열었거나 권한 없음)은 건너뛰고 셈만 한다. 다시 시도하지 않는다.
pub fn clean(
    roots: &DiskRoots,
    ids: &[DiskItemId],
    days: u32,
    protected: &HashSet<String>,
    now: SystemTime,
) -> CleanReport {
    let cutoff = Cutoff::new(now, days);
    let mut report = CleanReport::default();
    for id in DiskItemId::ALL {
        if !ids.contains(&id) {
            continue;
        }
        let sel = candidates(roots, id, protected);
        for c in &sel.files {
            match c.class(cutoff) {
                Class::Removable => remove_counted(c, &mut report),
                Class::Protected => report.skipped_protected += 1,
                Class::Kept => {}
            }
        }
        for dir in &sel.dirs {
            if cutoff.is_old(dir.modified) {
                remove_empty_dir(&dir.path, &roots.temp);
            }
        }
    }
    report
}

/// 후보 파일의 분류.
#[derive(Clone, Copy)]
enum Class {
    /// 지울 수 있다.
    Removable,
    /// 세션 보호나 기간 때문에 남긴다 (체크포인트·대화 기록만).
    Protected,
    /// 그냥 남긴다 (기간 안의 캐시·임시 파일, 최근 백업).
    Kept,
}

/// 후보 파일을 어떻게 분류하는지. 기간은 분류할 때 받는다(한 번 돌고 여러 기간으로 센다).
#[derive(Clone, Copy)]
enum Rule {
    /// 캐시·임시 파일: 기간이 지나면 `Removable`, 아니면 `Kept`.
    Age,
    /// 체크포인트·대화 기록: 보호된 세션이면 늘 `Protected`, 아니면 기간 안일 때 `Protected`.
    Session { kept: bool },
    /// 기간과 상관없다 (백업: 개수로 정한다).
    Fixed(Class),
}

struct Candidate {
    path: PathBuf,
    /// 지우기 직전에 정규화한 부모 폴더가 이 폴더 아래인지 다시 본다.
    root: PathBuf,
    bytes: u64,
    modified: Option<SystemTime>,
    rule: Rule,
}

impl Candidate {
    fn class(&self, cutoff: Cutoff) -> Class {
        match self.rule {
            Rule::Age => cutoff.class(self.modified, Class::Kept),
            Rule::Session { kept: true } => Class::Protected,
            Rule::Session { kept: false } => cutoff.class(self.modified, Class::Protected),
            Rule::Fixed(class) => class,
        }
    }
}

/// 한 항목의 대상. `scan`과 `clean`이 같은 규칙을 쓰도록 `candidates` 한 곳에서 만든다.
struct Selection {
    root: Option<PathBuf>,
    files: Vec<Candidate>,
    /// `temp`만: 하위 폴더. 깊은 것이 먼저 온다. 기간이 지난 것만 비었을 때 지운다.
    dirs: Vec<Found>,
}

impl Selection {
    fn empty(root: Option<PathBuf>) -> Self {
        Selection {
            root,
            files: Vec::new(),
            dirs: Vec::new(),
        }
    }

    fn push(&mut self, f: Found, root: &Path, rule: Rule) {
        self.files.push(Candidate {
            path: f.path,
            root: root.to_path_buf(),
            bytes: f.bytes,
            modified: f.modified,
            rule,
        });
    }
}

/// 폴더를 돌며 찾은 파일이나 폴더.
struct Found {
    path: PathBuf,
    bytes: u64,
    modified: Option<SystemTime>,
}

impl Found {
    fn new(path: PathBuf, md: &fs::Metadata) -> Self {
        Found {
            path,
            bytes: md.len(),
            modified: md.modified().ok(),
        }
    }
}

#[derive(Default)]
struct Walk {
    files: Vec<Found>,
    /// 자식 폴더가 부모 폴더보다 먼저 온다.
    dirs: Vec<Found>,
}

/// 수정 시각이 이 시각보다 이르면 기간이 지난 것이다. 계산할 수 없으면(시계 이상) 아무것도 지나지 않았다.
#[derive(Clone, Copy)]
struct Cutoff(Option<SystemTime>);

impl Cutoff {
    fn new(now: SystemTime, days: u32) -> Self {
        let window = Duration::from_secs(u64::from(days) * DAY_SECS);
        Cutoff(now.checked_sub(window))
    }

    fn is_old(self, modified: Option<SystemTime>) -> bool {
        matches!((modified, self.0), (Some(m), Some(c)) if m < c)
    }

    /// 기간이 지났으면 `Removable`, 아니면 `young`.
    fn class(self, modified: Option<SystemTime>, young: Class) -> Class {
        if self.is_old(modified) {
            Class::Removable
        } else {
            young
        }
    }
}

/// 한 항목의 대상 파일을 고른다. `scan`과 `clean`이 함께 쓴다. 기간은 보지 않는다.
fn candidates(roots: &DiskRoots, id: DiskItemId, protected: &HashSet<String>) -> Selection {
    let home = roots.claude_home.as_deref();
    match id {
        DiskItemId::ClaudeCache => cache(home),
        DiskItemId::ClaudeCheckpoints => checkpoints(home, protected),
        DiskItemId::ClaudeTranscripts => transcripts(home, protected),
        DiskItemId::Temp if is_safe_temp_root(&roots.temp, paths::home_dir().as_deref()) => {
            temp(&roots.temp)
        }
        DiskItemId::Temp => Selection::empty(None),
        DiskItemId::PitwallBackups => backups(home),
    }
}

/// `claude_cache`: 캐시 폴더 안의 모든 파일. 기간만 본다(세션 id로 거르지 않는다).
fn cache(home: Option<&Path>) -> Selection {
    let Some(home) = home else {
        return Selection::empty(None);
    };
    let mut sel = Selection::empty(Some(home.to_path_buf()));
    for name in CACHE_DIRS {
        let root = home.join(name);
        if !is_plain_dir(&root) {
            continue;
        }
        for f in files_under(&root) {
            sel.push(f, &root, Rule::Age);
        }
    }
    sel
}

/// `claude_checkpoints`: `file-history/<세션 id>/` 안의 파일. 세션 id는 폴더 이름이다.
fn checkpoints(home: Option<&Path>, keep: &HashSet<String>) -> Selection {
    let Some(root) = home.map(|h| h.join("file-history")) else {
        return Selection::empty(None);
    };
    let mut sel = Selection::empty(Some(root.clone()));
    if !is_plain_dir(&root) {
        return sel;
    }
    for (sid, dir) in sub_dirs(&root) {
        let kept = keep.contains(&sid);
        for f in files_under(&dir) {
            sel.push(f, &root, Rule::Session { kept });
        }
    }
    sel
}

/// `claude_transcripts`: `projects/<프로젝트>/` 바로 아래의 `<세션 id>.jsonl`과 `<세션 id>/` 폴더 안
/// 파일. `memory/`는 세지도 들어가지도 않는다. 그 밖의 맨 위 파일은 건드리지 않는다.
fn transcripts(home: Option<&Path>, keep: &HashSet<String>) -> Selection {
    let Some(root) = home.map(|h| h.join("projects")) else {
        return Selection::empty(None);
    };
    let mut sel = Selection::empty(Some(root.clone()));
    if !is_plain_dir(&root) {
        return sel;
    }
    for (_, project) in sub_dirs(&root) {
        for (sid, files) in sessions(&project) {
            let kept = keep.contains(&sid);
            for f in files {
                sel.push(f, &root, Rule::Session { kept });
            }
        }
    }
    sel
}

/// 프로젝트 폴더 안의 세션별 파일. `<id>.jsonl`은 그 파일 하나, `<id>/`는 그 안의 모든 파일.
fn sessions(project: &Path) -> Vec<(String, Vec<Found>)> {
    let mut out = Vec::new();
    let Ok(entries) = fs::read_dir(project) else {
        return out;
    };
    for entry in entries.flatten() {
        let Ok(md) = entry.metadata() else {
            continue;
        };
        if is_link(&md) {
            continue;
        }
        let name = entry.file_name().to_string_lossy().into_owned();
        if md.is_dir() {
            if name.eq_ignore_ascii_case(MEMORY_DIR) {
                continue;
            }
            let files = files_under(&entry.path());
            out.push((name, files));
            continue;
        }
        let Some(sid) = name.strip_suffix(".jsonl") else {
            continue;
        };
        if md.is_file() {
            let found = Found::new(entry.path(), &md);
            out.push((sid.to_string(), vec![found]));
        }
    }
    out
}

/// `%TEMP%`로 받은 폴더를 정리 대상으로 써도 되는지. 환경 변수가 잘못돼 드라이브 루트·홈·홈 상위나
/// 보통 폴더를 가리키면 그 아래 오래된 파일을 통째로 지우게 되므로 막는다.
/// 조건: 루트가 아니고, 홈과 같거나 홈의 상위가 아니고, 마지막 이름에 `temp`나 `tmp`가 든다(대소문자 무시).
/// macOS의 `/var/folders/…/T`는 이 조건에 맞지 않아 0으로 보인다(앱은 Windows용, 7장).
pub fn is_safe_temp_root(temp: &Path, home: Option<&Path>) -> bool {
    let real = paths::normalize(temp);
    let Some(name) = real.file_name() else {
        return false;
    };
    let name = name.to_string_lossy().to_lowercase();
    if !(name.contains("temp") || name.contains("tmp")) {
        return false;
    }
    !home.is_some_and(|h| paths::is_within(h, &real))
}

/// `temp`: 아래의 모든 파일. 기간만 본다. 파일을 지운 뒤 비게 될 수 있는 하위 폴더도 담는다.
/// 폴더 수정 시각은 파일을 지우기 전에 잰 값이다(지우면 부모 폴더 시각이 바뀐다).
fn temp(root: &Path) -> Selection {
    let mut walk = Walk::default();
    walk_dir(root, &mut walk);
    let mut sel = Selection::empty(Some(root.to_path_buf()));
    for f in walk.files {
        sel.push(f, root, Rule::Age);
    }
    sel.dirs = walk.dirs;
    sel
}

/// `pitwall_backups`: `claude_home` 바로 아래에서 이름이 `settings.json.pitwall-backup-`로 시작하는 파일.
/// 이름 내림차순(최근 것부터)으로 앞의 `KEEP_BACKUPS`개를 남긴다. 기간은 보지 않는다.
fn backups(home: Option<&Path>) -> Selection {
    let Some(home) = home else {
        return Selection::empty(None);
    };
    let mut sel = Selection::empty(Some(home.to_path_buf()));
    let Ok(entries) = fs::read_dir(home) else {
        return sel;
    };
    let mut found = Vec::new();
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        if !name.starts_with(BACKUP_PREFIX) {
            continue;
        }
        let Ok(md) = entry.metadata() else {
            continue;
        };
        if md.is_file() && !is_link(&md) {
            found.push((name, Found::new(entry.path(), &md)));
        }
    }
    found.sort_by(|a, b| b.0.cmp(&a.0));
    for (i, (_, f)) in found.into_iter().enumerate() {
        let class = if i < KEEP_BACKUPS {
            Class::Kept
        } else {
            Class::Removable
        };
        sel.push(f, home, Rule::Fixed(class));
    }
    sel
}

/// `dir` 바로 아래의 실제 폴더(링크 아님)와 그 이름.
fn sub_dirs(dir: &Path) -> Vec<(String, PathBuf)> {
    let mut out = Vec::new();
    let Ok(entries) = fs::read_dir(dir) else {
        return out;
    };
    for entry in entries.flatten() {
        let Ok(md) = entry.metadata() else {
            continue;
        };
        if md.is_dir() && !is_link(&md) {
            let name = entry.file_name().to_string_lossy().into_owned();
            out.push((name, entry.path()));
        }
    }
    out
}

/// `dir` 아래의 모든 파일.
fn files_under(dir: &Path) -> Vec<Found> {
    let mut walk = Walk::default();
    walk_dir(dir, &mut walk);
    walk.files
}

/// `dir` 아래를 모두 돈다. 링크·재분석 지점은 세지도 들어가지도 않는다. 읽을 수 없는 것은 건너뛴다.
/// 크기·수정 시각·속성은 `DirEntry::metadata`로 얻는다. 링크를 따라가지 않고, Windows에서는 폴더
/// 목록에 함께 온 값이라 파일을 따로 열지 않는다(파일마다 `symlink_metadata`를 부르면 그 수만큼 연다).
/// 쓰는 중인 파일은 크기가 조금 늦게 보일 수 있지만, 지울 때는 그 자리에서 다시 잰다.
fn walk_dir(dir: &Path, out: &mut Walk) {
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        let Ok(md) = entry.metadata() else {
            continue;
        };
        if is_link(&md) {
            continue;
        }
        if md.is_dir() {
            let path = entry.path();
            walk_dir(&path, out);
            out.dirs.push(Found::new(path, &md));
        } else if md.is_file() {
            out.files.push(Found::new(entry.path(), &md));
        }
    }
}

/// 링크가 아닌 실제 폴더면 true.
fn is_plain_dir(path: &Path) -> bool {
    let Ok(md) = fs::symlink_metadata(path) else {
        return false;
    };
    md.is_dir() && !is_link(&md)
}

/// 심볼릭 링크이거나 (Windows) 재분석 지점(정션 포함)이면 true.
fn is_link(md: &fs::Metadata) -> bool {
    md.file_type().is_symlink() || is_reparse_point(md)
}

#[cfg(windows)]
fn is_reparse_point(md: &fs::Metadata) -> bool {
    use std::os::windows::fs::MetadataExt;
    const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x400;
    md.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
}

#[cfg(not(windows))]
fn is_reparse_point(_md: &fs::Metadata) -> bool {
    false
}

enum Removal {
    Removed(u64),
    /// 지우기가 실패했다 (다른 프로세스가 열었거나 권한 없음).
    Failed,
    /// 이미 없거나, 링크로 바뀌었거나, 루트 밖이다.
    Skipped,
}

fn remove_counted(c: &Candidate, report: &mut CleanReport) {
    match remove_file_checked(&c.path, &c.root) {
        Removal::Removed(bytes) => {
            report.removed_files += 1;
            report.removed_bytes += bytes;
        }
        Removal::Failed => report.skipped_in_use += 1,
        Removal::Skipped => {}
    }
}

/// 파일 하나를 지운다. 직전에 정규화한 부모 폴더가 `root` 아래인지, 그 아래의 대상이 링크가 아닌
/// 보통 파일인지 다시 보고, 확인한 그 경로로 지운다.
fn remove_file_checked(path: &Path, root: &Path) -> Removal {
    let Some(real) = real_within(path, root) else {
        return Removal::Skipped;
    };
    let Ok(md) = fs::symlink_metadata(&real) else {
        return Removal::Skipped;
    };
    if is_link(&md) || !md.is_file() {
        return Removal::Skipped;
    }
    match fs::remove_file(&real) {
        Ok(()) => Removal::Removed(md.len()),
        Err(e) if e.kind() == ErrorKind::NotFound => Removal::Skipped,
        Err(_) => Removal::Failed,
    }
}

/// `temp`의 비게 된 하위 폴더를 지운다. 루트 자체, 링크, 루트 밖, 비지 않은 폴더는 남긴다.
/// `remove_dir`는 빈 폴더만 지우므로 그 사이에 파일이 생겨도 그 파일은 지워지지 않는다.
fn remove_empty_dir(dir: &Path, root: &Path) {
    let Some(real) = real_within(dir, root) else {
        return;
    };
    let Ok(md) = fs::symlink_metadata(&real) else {
        return;
    };
    if is_link(&md) || !md.is_dir() || paths::compare_key(&real) == paths::compare_key(root) {
        return;
    }
    if is_empty_dir(&real) {
        let _ = fs::remove_dir(&real);
    }
}

fn is_empty_dir(dir: &Path) -> bool {
    let Ok(mut entries) = fs::read_dir(dir) else {
        return false;
    };
    entries.next().is_none()
}

/// 부모 폴더를 정규화해 `root`와 같거나 그 아래면 "정규화한 부모 + 이름"을 돌려준다. 밖이거나
/// 정규화할 수 없으면 None. 지우기는 이 경로로 해서 확인한 경로와 지우는 경로를 맞춘다.
fn real_within(path: &Path, root: &Path) -> Option<PathBuf> {
    let parent = path.parent()?;
    let name = path.file_name()?;
    let real = dunce::canonicalize(parent).ok()?;
    paths::is_within(&real, root).then(|| real.join(name))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 테스트는 모두 `tempfile::tempdir()` 안에서만 만들고 지운다.
    struct Fixture {
        base: tempfile::TempDir,
        home: PathBuf,
        temp: PathBuf,
    }

    impl Fixture {
        fn new() -> Self {
            let base = tempfile::tempdir().unwrap();
            let home = base.path().join("claude");
            let temp = base.path().join("tmp");
            fs::create_dir_all(&home).unwrap();
            fs::create_dir_all(&temp).unwrap();
            Fixture { base, home, temp }
        }

        fn roots(&self) -> DiskRoots {
            DiskRoots {
                claude_home: Some(self.home.clone()),
                temp: self.temp.clone(),
            }
        }
    }

    fn old() -> SystemTime {
        SystemTime::now() - Duration::from_secs(30 * DAY_SECS)
    }

    fn none() -> HashSet<String> {
        HashSet::new()
    }

    /// 10바이트 파일을 만들고 수정 시각을 `mtime`으로 맞춘다.
    fn put(path: &Path, mtime: SystemTime) {
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, b"0123456789").unwrap();
        let file = fs::OpenOptions::new().write(true).open(path).unwrap();
        file.set_modified(mtime).unwrap();
    }

    /// 폴더의 수정 시각을 `mtime`으로 맞춘다.
    fn set_dir_mtime(dir: &Path, mtime: SystemTime) {
        open_dir(dir).set_modified(mtime).unwrap();
    }

    #[cfg(windows)]
    fn open_dir(dir: &Path) -> fs::File {
        use std::os::windows::fs::OpenOptionsExt;
        const FILE_WRITE_ATTRIBUTES: u32 = 0x100;
        const FILE_FLAG_BACKUP_SEMANTICS: u32 = 0x0200_0000;
        fs::OpenOptions::new()
            .access_mode(FILE_WRITE_ATTRIBUTES)
            .custom_flags(FILE_FLAG_BACKUP_SEMANTICS)
            .open(dir)
            .unwrap()
    }

    #[cfg(not(windows))]
    fn open_dir(dir: &Path) -> fs::File {
        fs::File::open(dir).unwrap()
    }

    fn scan_now(fx: &Fixture, keep: &HashSet<String>) -> Vec<DiskItem> {
        scan(&fx.roots(), 7, keep, SystemTime::now())
    }

    fn clean_now(fx: &Fixture, ids: &[DiskItemId], keep: &HashSet<String>) -> CleanReport {
        clean(&fx.roots(), ids, 7, keep, SystemTime::now())
    }

    fn row(items: &[DiskItem], id: DiskItemId) -> &DiskItem {
        items.iter().find(|i| i.id == id).unwrap()
    }

    #[test]
    fn ids_serialize_as_snake_case() {
        let id = DiskItemId::ClaudeCheckpoints;
        let json = serde_json::to_string(&id).unwrap();
        assert_eq!(json, "\"claude_checkpoints\"");
        let back: DiskItemId = serde_json::from_str("\"pitwall_backups\"").unwrap();
        assert_eq!(back, DiskItemId::PitwallBackups);
    }

    #[test]
    fn scan_counts_each_item() {
        let fx = Fixture::new();
        let cache = fx.home.join("paste-cache");
        put(&cache.join("a.txt"), old());
        put(&cache.join("sub").join("b.txt"), old());
        put(&cache.join("c.txt"), SystemTime::now());
        let items = scan_now(&fx, &none());
        assert_eq!(items.len(), DiskItemId::ALL.len());
        let item = row(&items, DiskItemId::ClaudeCache);
        assert_eq!(item.total_files, 3);
        assert_eq!(item.total_bytes, 30);
        assert_eq!(item.removable_files, 2);
        assert_eq!(item.removable_bytes, 20);
        assert_eq!(item.protected_files, 0);
    }

    /// 한 번 재면 1/3/5일 기간의 지울 수 있는 양이 모두 나온다. 위쪽 필드는 요청한 기간 값이다.
    #[test]
    fn scan_counts_every_period_in_one_pass() {
        let fx = Fixture::new();
        let ago = |d: u64| SystemTime::now() - Duration::from_secs(d * DAY_SECS + 3600);
        let cache = fx.home.join("paste-cache");
        put(&cache.join("2d"), ago(2));
        put(&cache.join("4d"), ago(4));
        put(&cache.join("6d"), ago(6));
        put(&cache.join("new"), SystemTime::now());
        put(&fx.home.join("projects").join("p").join("s.jsonl"), ago(4));
        let items = scan(&fx.roots(), 3, &none(), SystemTime::now());

        let c = row(&items, DiskItemId::ClaudeCache);
        let got: Vec<(u32, u64, u64)> = c
            .by_days
            .iter()
            .map(|p| (p.days, p.removable_files, p.removable_bytes))
            .collect();
        assert_eq!(got, [(1, 3, 30), (3, 2, 20), (5, 1, 10)]);
        assert_eq!((c.removable_files, c.removable_bytes), (2, 20));
        assert_eq!(c.total_files, 4);

        let t = row(&items, DiskItemId::ClaudeTranscripts);
        let got: Vec<(u32, u64, u64)> = t
            .by_days
            .iter()
            .map(|p| (p.days, p.removable_files, p.protected_files))
            .collect();
        assert_eq!(got, [(1, 1, 0), (3, 1, 0), (5, 0, 1)]);
    }

    #[test]
    fn transcripts_skip_memory() {
        let fx = Fixture::new();
        let project = fx.home.join("projects").join("p");
        let memory = project.join("memory").join("MEMORY.md");
        let other = project.join("notes.txt");
        put(&memory, old());
        put(&other, old());
        put(&project.join("a.jsonl"), old());
        let items = scan_now(&fx, &none());
        let item = row(&items, DiskItemId::ClaudeTranscripts);
        assert_eq!(item.total_files, 1);
        assert_eq!(item.removable_files, 1);
        let report = clean_now(&fx, &[DiskItemId::ClaudeTranscripts], &none());
        assert_eq!(report.removed_files, 1);
        assert!(memory.exists());
        assert!(other.exists());
        assert!(!project.join("a.jsonl").exists());
    }

    #[test]
    fn protected_session_survives() {
        let fx = Fixture::new();
        let project = fx.home.join("projects").join("p");
        let files = [
            project.join("s1.jsonl"),
            project.join("s1").join("tool-results").join("x"),
            fx.home.join("file-history").join("s1").join("f"),
        ];
        for f in &files {
            put(f, old());
        }
        let unprotected = project.join("s2.jsonl");
        put(&unprotected, old());
        let keep = HashSet::from(["s1".to_string()]);
        let items = scan_now(&fx, &keep);
        let transcripts = row(&items, DiskItemId::ClaudeTranscripts);
        assert_eq!(transcripts.protected_files, 2);
        assert_eq!(transcripts.removable_files, 1);
        let checkpoints = row(&items, DiskItemId::ClaudeCheckpoints);
        assert_eq!(checkpoints.protected_files, 1);
        let report = clean_now(&fx, &DiskItemId::ALL, &keep);
        assert_eq!(report.removed_files, 1);
        assert_eq!(report.skipped_protected, 3);
        for f in &files {
            assert!(f.exists(), "{}", f.display());
        }
        assert!(!unprotected.exists());
    }

    #[test]
    fn backups_keep_newest_three() {
        let fx = Fixture::new();
        let name = |i: u32| format!("settings.json.pitwall-backup-2026120100000{i}");
        for i in 1..=5 {
            put(&fx.home.join(name(i)), SystemTime::now());
        }
        let other = fx
            .home
            .join("settings.local.json.pitwall-backup-20261201000009");
        put(&other, old());
        let items = scan_now(&fx, &none());
        let item = row(&items, DiskItemId::PitwallBackups);
        assert_eq!(item.total_files, 5);
        assert_eq!(item.removable_files, 2);
        let report = clean_now(&fx, &[DiskItemId::PitwallBackups], &none());
        assert_eq!(report.removed_files, 2);
        for i in 1..=5 {
            assert_eq!(fx.home.join(name(i)).exists(), i >= 3, "backup {i}");
        }
        assert!(other.exists());
    }

    #[test]
    fn temp_removes_old_files_and_empty_old_dirs() {
        let fx = Fixture::new();
        let dir = fx.temp.join("a");
        put(&dir.join("old.tmp"), old());
        set_dir_mtime(&dir, old());
        let young = fx.temp.join("young");
        fs::create_dir(&young).unwrap();
        let report = clean_now(&fx, &[DiskItemId::Temp], &none());
        assert_eq!(report.removed_files, 1);
        assert_eq!(report.removed_bytes, 10);
        assert!(!dir.exists());
        assert!(young.is_dir());
        assert!(fx.temp.is_dir());
    }

    #[test]
    fn roots_are_never_removed() {
        let fx = Fixture::new();
        let roots = [
            fx.home.clone(),
            fx.home.join("paste-cache"),
            fx.home.join("file-history"),
            fx.home.join("projects"),
            fx.temp.clone(),
        ];
        put(&roots[1].join("a"), old());
        put(&roots[2].join("s").join("f"), old());
        put(&roots[3].join("p").join("s.jsonl"), old());
        put(&roots[4].join("t.tmp"), old());
        for r in &roots {
            set_dir_mtime(r, old());
        }
        let report = clean_now(&fx, &DiskItemId::ALL, &none());
        assert_eq!(report.removed_files, 4);
        for r in &roots {
            assert!(r.is_dir(), "{}", r.display());
        }
    }

    /// `%TEMP%`가 드라이브 루트·홈·홈 상위이거나 이름에 temp/tmp가 없으면 정리 대상으로 쓰지 않는다.
    #[test]
    fn temp_root_must_look_like_a_temp_folder() {
        let home = Path::new(if cfg!(windows) {
            r"C:\Users\kim"
        } else {
            "/home/kim"
        });
        let ok = |p: &str| is_safe_temp_root(Path::new(p), Some(home));
        if cfg!(windows) {
            assert!(ok(r"C:\Users\kim\AppData\Local\Temp"));
            assert!(ok(r"D:\tmp"));
            assert!(!ok(r"C:\"));
            assert!(!ok(r"D:\"));
            assert!(!ok(r"C:\Users"));
            assert!(!ok(r"C:\Users\kim"));
            assert!(!ok(r"C:\Users\kim\Documents"));
            assert!(!ok(r"C:\Windows\System32"));
        } else {
            assert!(ok("/tmp"));
            assert!(ok("/var/tmp"));
            assert!(!ok("/"));
            assert!(!ok("/home"));
            assert!(!ok("/home/kim"));
            assert!(!ok("/home/kim/Documents"));
        }
    }

    #[test]
    fn unsafe_temp_root_is_not_scanned_or_cleaned() {
        let base = tempfile::tempdir().unwrap();
        // 이름에 temp/tmp가 없는 폴더를 %TEMP%로 준다.
        let docs = base.path().join("Documents");
        let file = docs.join("report.docx");
        put(&file, old());
        let roots = DiskRoots {
            claude_home: None,
            temp: docs.clone(),
        };
        let items = scan(&roots, 7, &none(), SystemTime::now());
        let t = row(&items, DiskItemId::Temp);
        assert!(t.root.is_none());
        assert_eq!(t.total_files, 0);
        let report = clean(&roots, &[DiskItemId::Temp], 7, &none(), SystemTime::now());
        assert_eq!(report.removed_files, 0);
        assert!(file.exists());
    }

    #[test]
    fn missing_roots_are_zero() {
        let base = tempfile::tempdir().unwrap();
        let roots = DiskRoots {
            claude_home: None,
            temp: base.path().join("missing"),
        };
        let items = scan(&roots, 7, &none(), SystemTime::now());
        let ids: Vec<DiskItemId> = items.iter().map(|i| i.id).collect();
        assert_eq!(ids, DiskItemId::ALL);
        for item in &items {
            let sizes = [
                item.total_bytes,
                item.total_files,
                item.removable_bytes,
                item.removable_files,
                item.protected_files,
            ];
            assert_eq!(sizes, [0; 5], "{:?}", item.id);
            if item.id != DiskItemId::Temp {
                assert!(item.root.is_none());
            }
        }
        let report = clean(&roots, &DiskItemId::ALL, 7, &none(), SystemTime::now());
        assert_eq!(report.removed_files, 0);
    }

    #[cfg(unix)]
    fn make_link(target: &Path, link: &Path) {
        std::os::unix::fs::symlink(target, link).unwrap();
    }

    #[cfg(windows)]
    fn make_link(target: &Path, link: &Path) {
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

    #[test]
    fn clean_never_follows_links() {
        let fx = Fixture::new();
        let outside = fx.base.path().join("outside");
        let kept = outside.join("keep.txt");
        put(&kept, old());
        set_dir_mtime(&outside, old());
        let link = fx.temp.join("link");
        make_link(&outside, &link);
        let items = scan_now(&fx, &none());
        assert_eq!(row(&items, DiskItemId::Temp).total_files, 0);
        let report = clean_now(&fx, &[DiskItemId::Temp], &none());
        assert_eq!(report.removed_files, 0);
        assert!(kept.exists());
        assert!(fs::symlink_metadata(&link).is_ok());
    }

    /// `projects/`나 `file-history/` 자체가 링크(Windows는 정션)면 그 안을 세지도 지우지도 않는다.
    #[test]
    fn linked_claude_subfolders_are_not_followed() {
        let fx = Fixture::new();
        let projects = fx.base.path().join("outside-projects");
        let history = fx.base.path().join("outside-history");
        let transcript = projects.join("p").join("s.jsonl");
        let checkpoint = history.join("s").join("f");
        put(&transcript, old());
        put(&checkpoint, old());
        make_link(&projects, &fx.home.join("projects"));
        make_link(&history, &fx.home.join("file-history"));
        let items = scan_now(&fx, &none());
        assert_eq!(row(&items, DiskItemId::ClaudeTranscripts).total_files, 0);
        assert_eq!(row(&items, DiskItemId::ClaudeCheckpoints).total_files, 0);
        let report = clean_now(&fx, &DiskItemId::ALL, &none());
        assert_eq!(report.removed_files, 0);
        assert!(transcript.exists());
        assert!(checkpoint.exists());
    }

    #[cfg(windows)]
    #[test]
    fn clean_skips_locked_file() {
        use std::os::windows::fs::OpenOptionsExt;
        let fx = Fixture::new();
        let locked = fx.temp.join("locked.tmp");
        let free = fx.temp.join("free.tmp");
        put(&locked, old());
        put(&free, old());
        let hold = fs::OpenOptions::new()
            .read(true)
            .share_mode(0)
            .open(&locked)
            .unwrap();
        let report = clean_now(&fx, &[DiskItemId::Temp], &none());
        drop(hold);
        assert_eq!(report.skipped_in_use, 1);
        assert_eq!(report.removed_files, 1);
        assert!(locked.exists());
        assert!(!free.exists());
    }
}
