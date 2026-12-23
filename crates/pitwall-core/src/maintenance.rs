//! 디스크 정리 (M6.9). Claude Code가 스스로 지우는 폴더와 `%TEMP%`에서 기간이 지난 파일을 재고
//! 지운다. 파일 이름·크기·수정 시각(Windows는 만든 시각도)만 보고 내용은 읽지 않는다
//! (CLAUDE.md 예외 목록).
//! 폴더가 없거나 구조가 바뀌면 조용히 0이다. 링크·정션·재분석 지점은 따라가지도, 세지도, 지우지도 않는다.
//! 폴더는 지우지 않는다. 예외는 `temp` 아래에서 비게 된 오래된 하위 폴더뿐이고 루트는 남긴다.

use std::collections::{HashMap, HashSet};
use std::fs;
use std::io::ErrorKind;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

use serde::{Deserialize, Serialize};

use crate::paths::{self, is_link};

/// 디스크 항목 (DESIGN.md M6.9 표).
#[derive(Serialize, Deserialize, Clone, Copy, PartialEq, Eq, Hash, Debug)]
#[serde(rename_all = "snake_case")]
pub enum DiskItemId {
    ClaudeCache,
    CodexCache,
    ClaudeCheckpoints,
    ClaudeTranscripts,
    /// Codex 대화 기록 (사용자 결정 2026-12-12).
    CodexTranscripts,
    Temp,
    PitwallBackups,
}

impl DiskItemId {
    /// 세션 묶음 항목(체크포인트·대화 기록)이면 true. 이 항목은 `history_days`를 쓴다.
    pub fn is_history(self) -> bool {
        matches!(
            self,
            DiskItemId::ClaudeCheckpoints
                | DiskItemId::ClaudeTranscripts
                | DiskItemId::CodexTranscripts
        )
    }

    /// 응답·화면 순서.
    pub const ALL: [DiskItemId; 7] = [
        DiskItemId::ClaudeCache,
        DiskItemId::CodexCache,
        DiskItemId::ClaudeCheckpoints,
        DiskItemId::ClaudeTranscripts,
        DiskItemId::CodexTranscripts,
        DiskItemId::Temp,
        DiskItemId::PitwallBackups,
    ];
}

/// 고를 수 있는 기간(일). 이 밖의 값은 서버가 거절한다.
pub const ALLOWED_DAYS: [u32; 3] = [1, 3, 5];

/// 체크포인트·대화 기록(세션 묶음)에 고를 수 있는 기간(일)과 기본값. 기본은 7일 보호이고,
/// 사용자가 더 짧게 골라야 최근 기록을 지운다.
pub const HISTORY_DAYS: [u32; 4] = [1, 3, 5, 7];
pub const DEFAULT_HISTORY_DAYS: u32 = 7;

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

const DAY_SECS: u64 = 24 * 60 * 60;

/// 재기에서 항목마다 세는 파일 수 상한. 넘으면 멈추고 `approximate`를 켠다(정리는 상한 없음).
pub const SCAN_FILE_LIMIT: u64 = 200_000;

/// 폴더를 내려가는 깊이 상한 (재기·정리 같음).
const MAX_DEPTH: usize = 32;

/// 항목 위치를 정하는 두 루트. 서버가 `paths::claude_home()`과 `std::env::temp_dir()`로 채운다.
/// 이 두 루트 자체는 링크여도 따라간다. 그 아래는 따라가지 않는다.
#[derive(Debug, Clone)]
pub struct DiskRoots {
    pub claude_home: Option<PathBuf>,
    pub temp: PathBuf,
    /// `$CODEX_HOME`(`paths::codex_home()`). 없으면 Codex 항목은 루트 없음.
    pub codex_home: Option<PathBuf>,
    /// Codex 대화를 지울 `codex` (서버가 PATH에서 찾는다). 없으면 파일만 지운다.
    pub codex_cli: Option<CodexCli>,
}

/// `codex delete`를 부를 프로그램과 앞붙이 인자(npm 심이면 node와 `codex.js`).
#[derive(Debug, Clone)]
pub struct CodexCli {
    pub program: PathBuf,
    pub pre: Vec<String>,
}

/// `codex delete` 한 번의 시간 제한.
const CODEX_DELETE_TIMEOUT: Duration = Duration::from_secs(20);

/// 정리 한 번에 `codex delete`에 쓰는 시간 상한. 넘으면 남은 Codex 대화는 파일만 지운다.
const CODEX_DELETE_BUDGET: Duration = Duration::from_secs(120);

/// `codex delete --force <id>`: 대화 파일과 Codex 목록 DB를 Codex가 지운다. 성공(종료 코드 0)이면 true.
fn run_codex_delete(cli: &CodexCli, home: &Path, sid: &str) -> bool {
    let mut cmd = crate::process::command(&cli.program);
    cmd.args(&cli.pre)
        .args(["delete", "--force", sid])
        .env("CODEX_HOME", home);
    crate::process::status_with_timeout_tree(&mut cmd, CODEX_DELETE_TIMEOUT)
        .is_some_and(|s| s.success())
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
    /// `SCAN_FILE_LIMIT`에서 멈췄으면 true. 수·크기는 그때까지 센 값이다.
    pub approximate: bool,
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

/// 모든 항목을 잰다. `DiskItemId::ALL` 순서로 한 줄씩 돌려준다. 루트가 없으면 0으로 채운 줄이다.
/// 수정 시각이 `days`일보다 오래된 파일이 지울 수 있는 것이고, `protected`의 세션 id는
/// 기간과 상관없이 남긴다(체크포인트·대화 기록). 폴더는 항목마다 한 번만 돈다.
/// 파일 목록을 메모리에 모으지 않고 수·크기만 더한다. 항목마다 `SCAN_FILE_LIMIT`개에서 멈추고
/// `approximate`를 켠다.
/// 체크포인트·대화 기록은 `days` 대신 `history_days`를 쓰고 `by_days`도 `HISTORY_DAYS` 순서다.
pub fn scan(
    roots: &DiskRoots,
    days: u32,
    history_days: u32,
    protected: &HashSet<String>,
    now: SystemTime,
) -> Vec<DiskItem> {
    scan_limited(roots, days, history_days, protected, now, SCAN_FILE_LIMIT)
}

fn scan_limited(
    roots: &DiskRoots,
    days: u32,
    history_days: u32,
    protected: &HashSet<String>,
    now: SystemTime,
    limit: u64,
) -> Vec<DiskItem> {
    let ctx = Ctx::new(roots, protected, true);
    DiskItemId::ALL
        .iter()
        .map(|&id| {
            let mut tally = if id.is_history() {
                Tally::new(&HISTORY_DAYS, history_days, now, limit)
            } else {
                Tally::new(&ALLOWED_DAYS, days, now, limit)
            };
            let root = visit(roots, id, &ctx, &mut tally);
            tally.finish(id, root)
        })
        .collect()
}

/// 재기용 셈. 요청한 기간과 고를 수 있는 기간들을 한 번 돌며 함께 센다.
struct Tally {
    /// 고를 수 있는 기간 순서, 마지막 하나는 요청한 기간.
    periods: Vec<(Cutoff, PeriodCount)>,
    total_bytes: u64,
    total_files: u64,
    limit: u64,
    capped: bool,
}

impl Tally {
    fn new(choices: &[u32], days: u32, now: SystemTime, limit: u64) -> Self {
        let periods = choices
            .iter()
            .chain(std::iter::once(&days))
            .map(|&d| {
                let p = PeriodCount {
                    days: d,
                    removable_bytes: 0,
                    removable_files: 0,
                    protected_files: 0,
                };
                (Cutoff::new(now, d), p)
            })
            .collect();
        Tally {
            periods,
            total_bytes: 0,
            total_files: 0,
            limit,
            capped: false,
        }
    }

    fn finish(mut self, id: DiskItemId, root: Option<PathBuf>) -> DiskItem {
        let (_, picked) = self.periods.pop().expect("requested period");
        DiskItem {
            id,
            root,
            total_bytes: self.total_bytes,
            total_files: self.total_files,
            removable_bytes: picked.removable_bytes,
            removable_files: picked.removable_files,
            protected_files: picked.protected_files,
            by_days: self.periods.into_iter().map(|(_, p)| p).collect(),
            approximate: self.capped,
        }
    }
}

impl Sink for Tally {
    fn file(&mut self, f: Found, _root: &Path, rule: Rule) {
        if self.total_files >= self.limit {
            self.capped = true;
            return;
        }
        self.total_files += 1;
        self.total_bytes += f.bytes;
        for (cutoff, p) in &mut self.periods {
            match rule.class(f.stamp, *cutoff) {
                Class::Removable => {
                    p.removable_bytes += f.bytes;
                    p.removable_files += 1;
                }
                Class::Protected => p.protected_files += 1,
                Class::Kept => {}
            }
        }
    }

    fn full(&self) -> bool {
        self.capped
    }
}

/// 고른 항목에서 지울 수 있는 파일을 지운다. 대상은 여기서 다시 고른다(이전 재기 결과를 믿지 않는다).
/// 지우다 실패한 파일(다른 프로세스가 열었거나 권한 없음)은 건너뛰고 셈만 한다. 다시 시도하지 않는다.
/// 찾는 대로 지우므로 파일 목록을 메모리에 모으지 않는다. 개수 상한은 없다(깊이 상한은 같다).
pub fn clean(
    roots: &DiskRoots,
    ids: &[DiskItemId],
    days: u32,
    history_days: u32,
    protected: &HashSet<String>,
    now: SystemTime,
) -> CleanReport {
    let real = |sid: &str| match (&roots.codex_cli, roots.codex_home.as_deref()) {
        (Some(cli), Some(home)) => run_codex_delete(cli, home, sid),
        _ => false,
    };
    clean_with(
        roots,
        ids,
        days,
        history_days,
        protected,
        now,
        Some((&real, CODEX_DELETE_BUDGET)),
    )
}

/// Codex 대화를 지우는 쪽과 정리 한 번의 시간 상한.
type CodexDelete<'a> = (&'a dyn Fn(&str) -> bool, Duration);

/// [`clean`]과 같되 Codex 대화를 지우는 쪽과 그 시간 상한을 받는다(`false`면 파일을 직접 지운다).
fn clean_with(
    roots: &DiskRoots,
    ids: &[DiskItemId],
    days: u32,
    history_days: u32,
    protected: &HashSet<String>,
    now: SystemTime,
    codex: Option<CodexDelete>,
) -> CleanReport {
    let mut cleaner = Cleaner {
        cutoff: Cutoff::new(now, days),
        history: Cutoff::new(now, history_days),
        report: CleanReport::default(),
        codex_delete: codex.map(|(f, _)| f),
        codex_until: std::time::Instant::now() + codex.map_or(Duration::ZERO, |(_, b)| b),
    };
    let sessions = ids.iter().any(|id| id.is_history());
    let ctx = Ctx::new(roots, protected, sessions);
    for id in DiskItemId::ALL {
        if ids.contains(&id) {
            visit(roots, id, &ctx, &mut cleaner);
        }
    }
    cleaner.report
}

struct Cleaner<'a> {
    cutoff: Cutoff,
    /// 세션 묶음(체크포인트·대화 기록) 기준.
    history: Cutoff,
    report: CleanReport,
    codex_delete: Option<&'a dyn Fn(&str) -> bool>,
    /// 이 시각이 지나면 `codex delete`를 부르지 않는다.
    codex_until: std::time::Instant,
}

impl Cleaner<'_> {
    /// Codex 대화: `codex delete`가 성공하고 파일이 없어졌으면 지운 것으로 센다. 아니면 직접 지운다.
    fn remove_codex(&mut self, f: &Found, sid: &str, root: &Path) {
        if let Some(delete) = self.codex_delete
            && std::time::Instant::now() < self.codex_until
            && delete(sid)
            && !f.path.exists()
        {
            self.report.removed_files += 1;
            self.report.removed_bytes += f.bytes;
            return;
        }
        remove_counted(&f.path, root, &mut self.report);
    }
}

impl Sink for Cleaner<'_> {
    fn file(&mut self, f: Found, root: &Path, rule: Rule) {
        let cutoff = match rule {
            Rule::Session { .. } => self.history,
            _ => self.cutoff,
        };
        match rule.class(f.stamp, cutoff) {
            Class::Removable => match f.codex_id.clone() {
                Some(sid) => self.remove_codex(&f, &sid, root),
                None => remove_counted(&f.path, root, &mut self.report),
            },
            Class::Protected => self.report.skipped_protected += 1,
            Class::Kept => {}
        }
    }

    /// 자식을 다 본 뒤에 온다. 시각은 그 안 파일을 지우기 전에 잰 값이다(`walk_at`의 폴더 시각).
    fn dir(&mut self, d: Found, root: &Path) {
        if self.cutoff.is_old(d.stamp) {
            remove_empty_dir(&d.path, root);
        }
    }
}

/// 찾은 파일·폴더를 받는 쪽. `scan`은 세고 `clean`은 지운다. 고르는 규칙은 `visit` 한 곳이다.
trait Sink {
    /// 후보 파일. `root`는 지우기 직전에 다시 확인할 폴더다.
    fn file(&mut self, f: Found, root: &Path, rule: Rule);
    /// `temp`만: 하위 폴더. 자식이 먼저 온다.
    fn dir(&mut self, _d: Found, _root: &Path) {}
    /// 더 볼 필요가 없으면 true (재기 상한).
    fn full(&self) -> bool {
        false
    }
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
    /// 캐시·임시 파일: `Found::stamp`가 기간을 지났으면 `Removable`, 아니면 `Kept`.
    Age,
    /// 체크포인트·대화 기록: 세션 하나(`<id>.jsonl`, `projects/*/<id>/`, `file-history/<id>/`)를 한
    /// 덩어리로 본다. 보호된 세션이면 늘 `Protected`. 아니면 덩어리에서 가장 최근 수정 시각
    /// (`newest`, 모르면 None)이 `history_days`(기본 7일) 안이면 덩어리 전체가 `Protected`. 모두
    /// 지났을 때만 통째로 지운다.
    /// pitwall 밖에서 띄운 세션의 `--resume`·되감기(앞쪽 체크포인트 포함)를 지키는 바닥이다.
    Session {
        kept: bool,
        newest: Option<SystemTime>,
    },
    /// 기간과 상관없다 (백업: 개수로 정한다).
    Fixed(Class),
}

impl Rule {
    fn class(self, stamp: Option<SystemTime>, cutoff: Cutoff) -> Class {
        match self {
            Rule::Age => cutoff.class(stamp, Class::Kept),
            Rule::Session { kept: true, .. } => Class::Protected,
            // 덩어리의 가장 최근 시각이 지났으면 그 안 파일도 모두 지났다(파일 시각 ≤ 덩어리 시각).
            Rule::Session {
                kept: false,
                newest,
            } => cutoff.class(newest, Class::Protected),
            Rule::Fixed(class) => class,
        }
    }
}

/// 폴더를 돌며 찾은 파일이나 폴더.
struct Found {
    path: PathBuf,
    bytes: u64,
    /// 수정 시각. 세션 덩어리 시각(`Fold`)에 쓴다.
    modified: Option<SystemTime>,
    /// 기간을 재는 시각(`Rule::Age`, `temp` 폴더): 수정 시각과 만든 시각(Windows) 중 늦은 쪽.
    /// 압축에서 풀린 파일은 수정 시각이 옛날이어도 만든 시각이 지금이다. `temp`에서는 감싼 폴더의
    /// 시각(`walk_at`)도 접는다. 모르면 None(기간이 지나지 않은 것으로 본다).
    stamp: Option<SystemTime>,
    /// Codex 대화 파일이면 그 세션 id (`codex delete`로 지운다).
    codex_id: Option<String>,
}

impl Found {
    fn new(path: PathBuf, md: &fs::Metadata) -> Self {
        Found {
            path,
            bytes: md.len(),
            modified: md.modified().ok(),
            stamp: stamp(md),
            codex_id: None,
        }
    }
}

/// 수정 시각과, Windows에서는 만든 시각 중 늦은 쪽. 하나라도 모르면 None.
/// Unix의 만든 시각은 파일 시스템마다 달라 보지 않는다.
fn stamp(md: &fs::Metadata) -> Option<SystemTime> {
    let modified = md.modified().ok();
    if cfg!(windows) {
        later(modified, md.created().ok())
    } else {
        modified
    }
}

/// 두 시각 중 늦은 쪽. 하나라도 모르면(None) None.
fn later(a: Option<SystemTime>, b: Option<SystemTime>) -> Option<SystemTime> {
    Some(a?.max(b?))
}

/// 수정 시각이 이 시각보다 이르면 기간이 지난 것이다. 계산할 수 없으면(시계 이상) 아무것도 지나지 않았다.
#[derive(Clone, Copy)]
struct Cutoff {
    at: Option<SystemTime>,
}

impl Cutoff {
    fn new(now: SystemTime, days: u32) -> Self {
        let window = Duration::from_secs(u64::from(days) * DAY_SECS);
        Cutoff {
            at: now.checked_sub(window),
        }
    }

    fn is_old(self, modified: Option<SystemTime>) -> bool {
        matches!((modified, self.at), (Some(m), Some(c)) if m < c)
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

/// 세션 규칙에 필요한 것: 보호된 id와, 세션 덩어리마다 가장 최근 수정 시각.
struct Ctx<'a> {
    protected: &'a HashSet<String>,
    /// 세션 id → 덩어리 안 파일의 가장 최근 수정 시각. 하나라도 시각을 모르면 None(보호).
    newest: HashMap<String, Option<SystemTime>>,
}

impl<'a> Ctx<'a> {
    /// `sessions`가 false면(세션 항목을 보지 않음) 덩어리 시각을 재지 않는다.
    fn new(roots: &DiskRoots, protected: &'a HashSet<String>, sessions: bool) -> Self {
        let newest = match roots.claude_home.as_deref() {
            Some(home) if sessions => bundle_newest(home),
            _ => HashMap::new(),
        };
        Ctx { protected, newest }
    }

    /// 덩어리 시각을 못 쟀으면(없는 id) 보호한다.
    fn rule(&self, sid: &str) -> Rule {
        Rule::Session {
            kept: self.protected.contains(sid),
            newest: self.newest.get(sid).copied().flatten(),
        }
    }
}

/// 세션 덩어리마다 가장 최근 수정 시각을 잰다. 이름·수정 시각만 본다.
fn bundle_newest(home: &Path) -> HashMap<String, Option<SystemTime>> {
    let mut fold = Fold::default();
    let history = home.join("file-history");
    if is_plain_dir(&history) {
        for (sid, dir) in sub_dirs(&history) {
            if is_session_id(&sid) {
                fold.sid = sid;
                walk(&dir, &history, Rule::Age, false, &mut fold);
            }
        }
    }
    let projects = home.join("projects");
    if is_plain_dir(&projects) {
        for (_, project) in sub_dirs(&projects) {
            for_each_session(&project, &mut |sid, entry, md| {
                fold.sid = sid.to_owned();
                if md.is_dir() {
                    walk(&entry, &projects, Rule::Age, false, &mut fold);
                } else {
                    fold.add(md.modified().ok());
                }
            });
        }
    }
    fold.newest
}

/// `bundle_newest`의 셈: 지금 보는 세션 id에 수정 시각을 접는다.
#[derive(Default)]
struct Fold {
    sid: String,
    newest: HashMap<String, Option<SystemTime>>,
}

impl Fold {
    fn add(&mut self, modified: Option<SystemTime>) {
        let slot = self
            .newest
            .entry(self.sid.clone())
            .or_insert(Some(SystemTime::UNIX_EPOCH));
        *slot = later(*slot, modified);
    }
}

impl Sink for Fold {
    fn file(&mut self, f: Found, _root: &Path, _rule: Rule) {
        self.add(f.modified);
    }
}

/// 한 항목의 대상 파일을 `sink`에 넘기고 그 항목의 루트를 돌려준다. `scan`과 `clean`이 함께 쓴다.
/// 기간은 보지 않는다.
fn visit(roots: &DiskRoots, id: DiskItemId, ctx: &Ctx, sink: &mut dyn Sink) -> Option<PathBuf> {
    let home = roots.claude_home.as_deref();
    match id {
        DiskItemId::ClaudeCache => cache(home, sink),
        DiskItemId::CodexCache => codex_cache(roots.codex_home.as_deref(), sink),
        DiskItemId::ClaudeCheckpoints => checkpoints(home, ctx, sink),
        DiskItemId::ClaudeTranscripts => transcripts(home, ctx, sink),
        DiskItemId::CodexTranscripts => codex_transcripts(roots.codex_home.as_deref(), ctx, sink),
        DiskItemId::Temp if is_safe_temp_root(&roots.temp, paths::home_dir().as_deref()) => {
            walk(&roots.temp, &roots.temp, Rule::Age, true, sink);
            Some(roots.temp.clone())
        }
        DiskItemId::Temp => None,
        DiskItemId::PitwallBackups => backups(home, sink),
    }
}

/// 설치본과 섞이지 않게 도구 목록·서버 정보의 해시 이름만 허용한다.
fn codex_cache(home: Option<&Path>, sink: &mut dyn Sink) -> Option<PathBuf> {
    let home = home?;
    let root = home.join("cache");
    if !is_plain_dir(&root) {
        return None;
    }
    for folder in ["codex_apps_tools", "codex_apps_server_info"] {
        let dir = root.join(folder);
        if !is_plain_dir(&dir) {
            continue;
        }
        let Ok(entries) = fs::read_dir(&dir) else {
            continue;
        };
        for entry in entries.flatten() {
            if sink.full() {
                return Some(root);
            }
            let name = entry.file_name();
            let Some(hash) = name.to_str().and_then(|n| n.strip_suffix(".json")) else {
                continue;
            };
            if hash.len() != 40 || !hash.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) {
                continue;
            }
            if let Ok(md) = fs::symlink_metadata(entry.path())
                && md.is_file()
                && !is_link(&md)
            {
                sink.file(Found::new(entry.path(), &md), home, Rule::Age);
            }
        }
    }
    Some(root)
}

/// `claude_cache`: 캐시 폴더 안의 모든 파일. 기간만 본다(세션 id로 거르지 않는다).
fn cache(home: Option<&Path>, sink: &mut dyn Sink) -> Option<PathBuf> {
    let home = home?;
    for name in CACHE_DIRS {
        let root = home.join(name);
        if is_plain_dir(&root) {
            walk(&root, &root, Rule::Age, false, sink);
        }
    }
    Some(home.to_path_buf())
}

/// `claude_checkpoints`: `file-history/<세션 id>/` 안의 파일. 세션 id는 폴더 이름이고, 세션 id
/// 모양(`is_session_id`)이 아닌 폴더는 건드리지 않는다.
fn checkpoints(home: Option<&Path>, ctx: &Ctx, sink: &mut dyn Sink) -> Option<PathBuf> {
    let root = home?.join("file-history");
    if is_plain_dir(&root) {
        for (sid, dir) in sub_dirs(&root) {
            if is_session_id(&sid) {
                walk(&dir, &root, ctx.rule(&sid), false, sink);
            }
        }
    }
    Some(root)
}

/// `claude_transcripts`: `projects/<프로젝트>/` 바로 아래의 `<세션 id>.jsonl`과 `<세션 id>/` 폴더 안
/// 파일. 이름이 세션 id 모양이 아닌 것(`memory/` 등)은 세지도 들어가지도 않는다.
fn transcripts(home: Option<&Path>, ctx: &Ctx, sink: &mut dyn Sink) -> Option<PathBuf> {
    let root = home?.join("projects");
    if is_plain_dir(&root) {
        for (_, project) in sub_dirs(&root) {
            if sink.full() {
                break;
            }
            for_each_session(&project, &mut |sid, path, md| {
                if sink.full() {
                    return;
                }
                if md.is_dir() {
                    walk(&path, &root, ctx.rule(sid), false, sink);
                } else {
                    sink.file(Found::new(path, md), &root, ctx.rule(sid));
                }
            });
        }
    }
    Some(root)
}

/// `codex_transcripts`: `sessions/YYYY/MM/DD/rollout-*-<세션 id>.jsonl`. 파일 하나가 한 세션이라 덩어리
/// 시각은 그 파일의 수정 시각이다. 이름이 이 모양이 아니거나 링크면 세지도 지우지도 않는다.
fn codex_transcripts(home: Option<&Path>, ctx: &Ctx, sink: &mut dyn Sink) -> Option<PathBuf> {
    let root = home?.join("sessions");
    if !is_plain_dir(&root) {
        return Some(root);
    }
    for (_, year) in sub_dirs(&root) {
        for (_, month) in sub_dirs(&year) {
            for (_, day) in sub_dirs(&month) {
                let Ok(entries) = fs::read_dir(&day) else {
                    continue;
                };
                for entry in entries.flatten() {
                    if sink.full() {
                        return Some(root);
                    }
                    let Ok(md) = entry.metadata() else {
                        continue;
                    };
                    if is_link(&md) || !md.is_file() {
                        continue;
                    }
                    let name = entry.file_name().to_string_lossy().into_owned();
                    let Some(sid) = codex_session_id(&name) else {
                        continue;
                    };
                    let rule = Rule::Session {
                        kept: ctx.protected.contains(sid),
                        newest: md.modified().ok(),
                    };
                    let found = Found {
                        codex_id: Some(sid.to_owned()),
                        ..Found::new(entry.path(), &md)
                    };
                    sink.file(found, &root, rule);
                }
            }
        }
    }
    Some(root)
}

/// `rollout-<시각>-<세션 id>.jsonl`의 세션 id.
fn codex_session_id(name: &str) -> Option<&str> {
    let stem = name.strip_prefix("rollout-")?.strip_suffix(".jsonl")?;
    let sid = stem.get(stem.len().checked_sub(36)?..)?;
    is_session_id(sid).then_some(sid)
}

/// 프로젝트 폴더 바로 아래의 세션 항목: `<id>.jsonl` 파일과 `<id>/` 폴더(링크 제외, id는 세션 id 모양).
fn for_each_session(project: &Path, f: &mut dyn FnMut(&str, PathBuf, &fs::Metadata)) {
    let Ok(entries) = fs::read_dir(project) else {
        return;
    };
    for entry in entries.flatten() {
        let Ok(md) = entry.metadata() else {
            continue;
        };
        if is_link(&md) {
            continue;
        }
        let name = entry.file_name().to_string_lossy().into_owned();
        let sid = if md.is_dir() {
            name.as_str()
        } else if md.is_file() {
            match name.strip_suffix(".jsonl") {
                Some(sid) => sid,
                None => continue,
            }
        } else {
            continue;
        };
        if is_session_id(sid) {
            f(sid, entry.path(), &md);
        }
    }
}

/// Claude Code 세션 id 모양(UUID `8-4-4-4-12` 16진수)인지. 다른 이름의 폴더·파일은 세션 것이 아닐 수
/// 있어 건드리지 않는다.
pub fn is_session_id(s: &str) -> bool {
    let b = s.as_bytes();
    b.len() == 36
        && b.iter().enumerate().all(|(i, &c)| match i {
            8 | 13 | 18 | 23 => c == b'-',
            _ => c.is_ascii_hexdigit(),
        })
}

/// `%TEMP%`로 받은 폴더를 정리 대상으로 써도 되는지. 환경 변수가 잘못돼 드라이브 루트·홈·홈 상위나
/// 보통 폴더를 가리키면 그 아래 오래된 파일을 통째로 지우게 되므로 막는다.
/// 조건: 루트가 아니고, 홈과 같거나 홈의 상위가 아니고, 마지막 이름이 `temp`나 `tmp`이다(대소문자
/// 무시). 원격 데스크톱의 `Temp\2`처럼 `temp`/`tmp` 바로 아래 숫자 폴더도 된다. `Templates`처럼
/// 이름에 들어 있기만 한 폴더는 안 된다. macOS의 사용자 임시 폴더(`$TMPDIR` = `/var/folders/<a>/<b>/T`,
/// `/private` 아래도)도 된다. 그 옆의 `C`(캐시)·`0`은 안 된다.
pub fn is_safe_temp_root(temp: &Path, home: Option<&Path>) -> bool {
    let real = paths::normalize(temp);
    if is_macos_user_temp(&real) {
        return !home.is_some_and(|h| paths::is_within(h, &real));
    }
    let is_temp_name = |p: &Path| {
        p.file_name()
            .map(|n| n.to_string_lossy().to_lowercase())
            .is_some_and(|n| n == "temp" || n == "tmp")
    };
    let Some(name) = real.file_name().map(|n| n.to_string_lossy().into_owned()) else {
        return false;
    };
    let numbered = !name.is_empty()
        && name.bytes().all(|c| c.is_ascii_digit())
        && real.parent().is_some_and(is_temp_name);
    if !(is_temp_name(&real) || numbered) {
        return false;
    }
    !home.is_some_and(|h| paths::is_within(h, &real))
}

/// `/var/folders/<a>/<b>/T` 또는 `/private/var/folders/<a>/<b>/T` 모양인지(경로 모양만 본다).
fn is_macos_user_temp(path: &Path) -> bool {
    let names: Vec<String> = path
        .components()
        .filter_map(|c| match c {
            std::path::Component::Normal(n) => Some(n.to_string_lossy().into_owned()),
            _ => None,
        })
        .collect();
    let names: Vec<&str> = names.iter().map(String::as_str).collect();
    matches!(
        names.as_slice(),
        ["var", "folders", _, _, "T"] | ["private", "var", "folders", _, _, "T"]
    )
}

/// `pitwall_backups`: `claude_home` 바로 아래에서 이름이 `settings.json.pitwall-backup-`로 시작하는 파일.
/// 이름 내림차순(최근 것부터)으로 앞의 `KEEP_BACKUPS`개를 남긴다. 기간은 보지 않는다.
fn backups(home: Option<&Path>, sink: &mut dyn Sink) -> Option<PathBuf> {
    let home = home?;
    let Ok(entries) = fs::read_dir(home) else {
        return Some(home.to_path_buf());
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
        sink.file(f, home, Rule::Fixed(class));
    }
    Some(home.to_path_buf())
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

/// `dir` 아래를 `MAX_DEPTH`까지 돌며 파일을 `sink`에 넘긴다. `dirs`면(`temp`) 하위 폴더도 넘긴다(자식 먼저).
/// `dirs`면 하위 폴더를 한 덩어리로 본다: 폴더 자신과 바로 아래 항목의 시각 중 가장 늦은 것을
/// 그 안 모든 파일·폴더의 시각에 접는다. 막 풀었거나 쓰는 중인 폴더는 안의 오래된 파일까지 남겨
/// 반쯤 지워진 폴더를 만들지 않는다. 시각을 재며 읽은 목록을 그대로 써서 폴더를 한 번만 읽는다([`Listed`]).
/// 링크·재분석 지점은 세지도 들어가지도 않는다. 읽을 수 없는 것은 건너뛴다. `sink`가 차면 멈춘다.
/// 크기·수정 시각·속성은 `DirEntry::metadata`로 얻는다. 링크를 따라가지 않고, Windows에서는 폴더
/// 목록에 함께 온 값이라 파일을 따로 열지 않는다(파일마다 `symlink_metadata`를 부르면 그 수만큼 연다).
/// 쓰는 중인 파일은 크기가 조금 늦게 보일 수 있지만, 지울 때는 그 자리에서 다시 잰다.
fn walk(dir: &Path, root: &Path, rule: Rule, dirs: bool, sink: &mut dyn Sink) {
    let walk = Walk { root, rule, dirs };
    walk_at(&walk, dir, None, 0, Some(SystemTime::UNIX_EPOCH), sink);
}

/// `walk_at`이 내내 같은 값으로 넘기는 것.
struct Walk<'a> {
    root: &'a Path,
    rule: Rule,
    dirs: bool,
}

/// 폴더 바로 아래 항목의 이름과 메타데이터(못 읽으면 None). `DirEntry`보다 훨씬 작다.
type Listed = Vec<(std::ffi::OsString, Option<fs::Metadata>)>;

/// 이보다 항목이 많은 폴더는 목록을 들고 있지 않고 다시 읽는다(메모리).
const LISTED_LIMIT: usize = 10_000;

/// `floor`: 감싼 폴더들의 가장 늦은 시각(`dirs`일 때만 올라간다). 모르면 None.
/// `listed`: 이미 읽은 `dir`의 목록. 없으면 여기서 읽는다.
fn walk_at(
    w: &Walk,
    dir: &Path,
    listed: Option<Listed>,
    depth: usize,
    floor: Option<SystemTime>,
    sink: &mut dyn Sink,
) {
    if let Some(listed) = listed {
        for (name, md) in listed {
            if sink.full() {
                return;
            }
            if let Some(md) = md {
                walk_entry(w, dir.join(name), &md, depth, floor, sink);
            }
        }
        return;
    }
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        if sink.full() {
            return;
        }
        if let Ok(md) = entry.metadata() {
            walk_entry(w, entry.path(), &md, depth, floor, sink);
        }
    }
}

fn walk_entry(
    w: &Walk,
    path: PathBuf,
    md: &fs::Metadata,
    depth: usize,
    floor: Option<SystemTime>,
    sink: &mut dyn Sink,
) {
    if is_link(md) {
        return;
    }
    if md.is_dir() {
        if depth + 1 >= MAX_DEPTH {
            return;
        }
        if !w.dirs {
            walk_at(w, &path, None, depth + 1, floor, sink);
            return;
        }
        let (stamp, listed) = list_dir(&path, md, LISTED_LIMIT);
        let inner = later(floor, stamp);
        walk_at(w, &path, listed, depth + 1, inner, sink);
        let mut d = Found::new(path, md);
        d.stamp = inner;
        sink.dir(d, w.root);
    } else if md.is_file() {
        let mut f = Found::new(path, md);
        f.stamp = later(f.stamp, floor);
        sink.file(f, w.root, w.rule);
    }
}

/// 폴더 자신과 바로 아래 항목(파일·폴더·링크) 중 가장 늦은 시각(하나라도 모르면 None)과, 읽은 목록.
/// 항목이 `limit`개를 넘거나 폴더를 못 읽으면 목록은 None. 폴더 목록에 함께 온 값만 본다(파일을 열지 않는다).
fn list_dir(dir: &Path, md: &fs::Metadata, limit: usize) -> (Option<SystemTime>, Option<Listed>) {
    let mut newest = stamp(md);
    let Ok(entries) = fs::read_dir(dir) else {
        return (newest, None);
    };
    let mut listed = Some(Listed::new());
    for entry in entries.flatten() {
        let md = entry.metadata().ok();
        newest = later(newest, md.as_ref().and_then(stamp));
        if let Some(l) = &mut listed {
            if l.len() < limit {
                l.push((entry.file_name(), md));
            } else {
                listed = None;
            }
        }
        if newest.is_none() && listed.is_none() {
            break;
        }
    }
    (newest, listed)
}

/// 링크가 아닌 실제 폴더면 true.
fn is_plain_dir(path: &Path) -> bool {
    let Ok(md) = fs::symlink_metadata(path) else {
        return false;
    };
    md.is_dir() && !is_link(&md)
}

enum Removal {
    Removed(u64),
    /// 지우기가 실패했다 (다른 프로세스가 열었거나 권한 없음).
    Failed,
    /// 이미 없거나, 링크로 바뀌었거나, 루트 밖이다.
    Skipped,
}

fn remove_counted(path: &Path, root: &Path, report: &mut CleanReport) {
    match remove_file_checked(path, root) {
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
    let inside = paths::is_within_key(
        &paths::plain_key(&real),
        &paths::plain_key(&paths::normalize(root)),
    );
    inside.then(|| real.join(name))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 테스트는 모두 `tempfile::tempdir()` 안에서만 만들고 지운다.
    struct Fixture {
        base: tempfile::TempDir,
        home: PathBuf,
        temp: PathBuf,
        codex: PathBuf,
    }

    impl Fixture {
        fn new() -> Self {
            let base = tempfile::tempdir().unwrap();
            let home = base.path().join("claude");
            let temp = base.path().join("tmp");
            let codex = base.path().join("codex");
            fs::create_dir_all(&home).unwrap();
            fs::create_dir_all(&temp).unwrap();
            fs::create_dir_all(&codex).unwrap();
            Fixture {
                base,
                home,
                temp,
                codex,
            }
        }

        fn roots(&self) -> DiskRoots {
            DiskRoots {
                claude_home: Some(self.home.clone()),
                temp: self.temp.clone(),
                codex_home: Some(self.codex.clone()),
                codex_cli: None,
            }
        }
    }

    fn old() -> SystemTime {
        SystemTime::now() - Duration::from_secs(30 * DAY_SECS)
    }

    const S1: &str = "11111111-aaaa-4bbb-8ccc-000000000001";
    const S2: &str = "11111111-aaaa-4bbb-8ccc-000000000002";

    fn none() -> HashSet<String> {
        HashSet::new()
    }

    /// 10바이트 파일을 만들고 수정 시각(Windows는 만든 시각도)을 `mtime`으로 맞춘다.
    fn put(path: &Path, mtime: SystemTime) {
        put_extracted(path, mtime);
        let file = fs::OpenOptions::new().write(true).open(path).unwrap();
        file.set_times(times(mtime)).unwrap();
    }

    /// 압축을 막 푼 파일처럼: 수정 시각만 `mtime`이고 만든 시각은 지금이다.
    fn put_extracted(path: &Path, mtime: SystemTime) {
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, b"0123456789").unwrap();
        let file = fs::OpenOptions::new().write(true).open(path).unwrap();
        file.set_modified(mtime).unwrap();
    }

    /// 폴더의 수정 시각(Windows는 만든 시각도)을 `mtime`으로 맞춘다.
    fn set_dir_mtime(dir: &Path, mtime: SystemTime) {
        open_dir(dir).set_times(times(mtime)).unwrap();
    }

    fn times(at: SystemTime) -> fs::FileTimes {
        let t = fs::FileTimes::new().set_modified(at);
        #[cfg(windows)]
        let t = std::os::windows::fs::FileTimesExt::set_created(t, at);
        t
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
        scan(&fx.roots(), 7, 7, keep, SystemTime::now())
    }

    fn clean_now(fx: &Fixture, ids: &[DiskItemId], keep: &HashSet<String>) -> CleanReport {
        clean(&fx.roots(), ids, 7, 7, keep, SystemTime::now())
    }

    fn row(items: &[DiskItem], id: DiskItemId) -> &DiskItem {
        items.iter().find(|i| i.id == id).unwrap()
    }

    #[test]
    fn codex_cache_only_removes_old_catalogs() {
        let fx = Fixture::new();
        let name = "a012345678901234567890123456789012345678.json";
        let cache = fx.codex.join("cache");
        let tools = cache.join("codex_apps_tools");
        let target = tools.join(name);
        put(&target, old());
        let fresh = cache.join("codex_apps_server_info").join(name);
        put(&fresh, SystemTime::now());
        let keep = [
            tools.join("other.json"),
            tools.join("sub").join(name),
            tools.join("cache.lock"),
            fx.codex.join("plugins/cache").join(name),
            fx.codex.join(".tmp").join(name),
            fx.codex.join("generated_images/avatar.png"),
            fx.codex.join("auth.json"),
            fx.codex.join("history.jsonl"),
        ];
        for path in &keep {
            put(path, old());
        }
        let items = scan_now(&fx, &none());
        let id = DiskItemId::CodexCache;
        let item = row(&items, id);
        assert_eq!((item.total_files, item.removable_files), (2, 1));
        assert_eq!(item.by_days.len(), 3);
        assert_eq!(clean_now(&fx, &[id], &none()).removed_files, 1);
        assert!(!target.exists());
        assert!(fresh.exists() && keep.iter().all(|p| p.exists()));
    }

    /// Codex 대화 기록(사용자 결정 2026-12-12): `sessions/YYYY/MM/DD/rollout-*-<id>.jsonl` 하나가 한 세션.
    /// 기간·보호는 Claude 대화 기록과 같고, 다른 파일과 폴더는 건드리지 않는다.
    #[test]
    fn codex_transcripts_follow_history_days_and_protection() {
        let fx = Fixture::new();
        let day = fx.codex.join("sessions").join("2026").join("11").join("01");
        let old_id = "01a268ce-d0ec-7112-8ce0-6e120d8a89b0";
        let kept_id = "01a268dd-1213-7010-9dc2-7b1710f7eeee";
        let new_id = "01a268de-d25a-7591-95cc-478a58715440";
        let old_file = day.join(format!("rollout-2026-11-01T10-00-00-{old_id}.jsonl"));
        let kept_file = day.join(format!("rollout-2026-11-01T11-00-00-{kept_id}.jsonl"));
        let new_file = day.join(format!("rollout-2026-11-01T12-00-00-{new_id}.jsonl"));
        put(&old_file, old());
        put(&kept_file, old());
        put(&new_file, SystemTime::now());
        let other = day.join("notes.jsonl");
        put(&other, old());
        let db = fx.codex.join("state_5.sqlite");
        put(&db, old());
        let keep: HashSet<String> = [kept_id.to_owned()].into();

        let items = scan_now(&fx, &keep);
        let r = row(&items, DiskItemId::CodexTranscripts);
        assert_eq!(r.removable_files, 1);
        assert_eq!(r.protected_files, 2, "보호 id·최근 파일");
        assert!(DiskItemId::CodexTranscripts.is_history());

        let report = clean_now(&fx, &[DiskItemId::CodexTranscripts], &keep);
        assert_eq!(report.removed_files, 1);
        assert!(!old_file.exists());
        assert!(kept_file.exists() && new_file.exists() && other.exists() && db.exists());
        assert!(day.is_dir(), "폴더는 지우지 않는다");
    }

    /// Codex 대화는 `codex delete`로 지운다(Codex 목록까지). 실패하면 파일을 직접 지운다. 보호·최근 것은 부르지 않는다.
    #[test]
    fn codex_transcripts_use_codex_delete_then_fall_back() {
        let fx = Fixture::new();
        let day = fx.codex.join("sessions").join("2026").join("11").join("01");
        let ok_id = "01a268ce-d0ec-7112-8ce0-6e120d8a89b0";
        let fail_id = "01a268dd-1213-7010-9dc2-7b1710f7eeee";
        let kept_id = "01a268de-d25a-7591-95cc-478a58715440";
        let new_id = "01a268df-0000-7000-8000-000000000001";
        let file = |id: &str| day.join(format!("rollout-2026-11-01T10-00-00-{id}.jsonl"));
        put(&file(ok_id), old());
        put(&file(fail_id), old());
        put(&file(kept_id), old());
        put(&file(new_id), SystemTime::now());
        let keep: HashSet<String> = [kept_id.to_owned()].into();
        let asked = std::cell::RefCell::new(Vec::new());
        let ok_path = file(ok_id);
        let delete = |sid: &str| {
            asked.borrow_mut().push(sid.to_owned());
            if sid == ok_id {
                fs::remove_file(&ok_path).unwrap();
                true
            } else {
                false
            }
        };
        let report = clean_with(
            &fx.roots(),
            &[DiskItemId::CodexTranscripts],
            7,
            7,
            &keep,
            SystemTime::now(),
            Some((&delete, Duration::from_secs(60))),
        );
        let mut asked = asked.into_inner();
        asked.sort();
        assert_eq!(asked, [ok_id, fail_id], "보호·최근 것은 부르지 않는다");
        assert_eq!(report.removed_files, 2);
        assert_eq!(report.removed_bytes, 20);
        assert!(
            !file(ok_id).exists() && !file(fail_id).exists(),
            "실패한 것은 파일을 직접 지운다"
        );
        assert!(file(kept_id).exists() && file(new_id).exists());
    }

    /// 정리 한 번에 `codex delete`에 쓰는 시간에 상한이 있다. 넘으면 남은 것은 파일만 지운다.
    #[test]
    fn codex_delete_stops_after_the_time_budget() {
        let fx = Fixture::new();
        let day = fx.codex.join("sessions").join("2026").join("11").join("01");
        let f = day.join("rollout-2026-11-01T10-00-00-01a268ce-d0ec-7112-8ce0-6e120d8a89b0.jsonl");
        put(&f, old());
        let called = std::cell::Cell::new(false);
        let delete = |_: &str| {
            called.set(true);
            false
        };
        let report = clean_with(
            &fx.roots(),
            &[DiskItemId::CodexTranscripts],
            7,
            7,
            &none(),
            SystemTime::now(),
            Some((&delete, Duration::ZERO)),
        );
        assert!(!called.get());
        assert_eq!(report.removed_files, 1);
        assert!(!f.exists());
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
        let project = fx.home.join("projects").join("p");
        put(&project.join(format!("{S1}.jsonl")), ago(4));
        put(&project.join(format!("{S2}.jsonl")), ago(8));
        let items = scan(&fx.roots(), 3, 3, &none(), SystemTime::now());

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
        assert_eq!(got, [(1, 2, 0), (3, 2, 0), (5, 1, 1), (7, 1, 1)]);
    }

    #[test]
    fn transcripts_skip_memory() {
        let fx = Fixture::new();
        let project = fx.home.join("projects").join("p");
        let memory = project.join("memory").join("MEMORY.md");
        let other = project.join("notes.txt");
        put(&memory, old());
        put(&other, old());
        let session = project.join(format!("{S1}.jsonl"));
        put(&session, old());
        let items = scan_now(&fx, &none());
        let item = row(&items, DiskItemId::ClaudeTranscripts);
        assert_eq!(item.total_files, 1);
        assert_eq!(item.removable_files, 1);
        let report = clean_now(&fx, &[DiskItemId::ClaudeTranscripts], &none());
        assert_eq!(report.removed_files, 1);
        assert!(memory.exists());
        assert!(other.exists());
        assert!(!session.exists());
    }

    #[test]
    fn protected_session_survives() {
        let fx = Fixture::new();
        let project = fx.home.join("projects").join("p");
        let files = [
            project.join(format!("{S1}.jsonl")),
            project.join(S1).join("tool-results").join("x"),
            fx.home.join("file-history").join(S1).join("f"),
        ];
        for f in &files {
            put(f, old());
        }
        let unprotected = project.join(format!("{S2}.jsonl"));
        put(&unprotected, old());
        let keep = HashSet::from([S1.to_string()]);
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

    /// 압축에서 막 풀린 파일은 수정 시각이 옛날이어도 만든 시각이 최근이라 남긴다.
    #[cfg(windows)]
    #[test]
    fn temp_keeps_old_mtime_file_created_recently() {
        let fx = Fixture::new();
        let file = fx.temp.join("extracted.dll");
        put_extracted(&file, old());
        let items = scan_now(&fx, &none());
        assert_eq!(row(&items, DiskItemId::Temp).removable_files, 0);
        let report = clean_now(&fx, &[DiskItemId::Temp], &none());
        assert_eq!(report.removed_files, 0);
        assert!(file.exists());
    }

    /// 수정·만든 시각이 모두 오래된 파일은 지운다.
    #[test]
    fn temp_removes_truly_old_file() {
        let fx = Fixture::new();
        let file = fx.temp.join("old.tmp");
        put(&file, old());
        let items = scan_now(&fx, &none());
        assert_eq!(row(&items, DiskItemId::Temp).removable_files, 1);
        let report = clean_now(&fx, &[DiskItemId::Temp], &none());
        assert_eq!(report.removed_files, 1);
        assert!(!file.exists());
    }

    /// 하위 폴더 안에 최근 파일이 하나라도 있으면 쓰는 중으로 보고 폴더 안 오래된 파일도 남긴다.
    #[test]
    fn temp_folder_with_recent_child_is_kept() {
        let fx = Fixture::new();
        let dir = fx.temp.join("tool");
        let stale = dir.join("lib").join("old.bin");
        put(&stale, old());
        set_dir_mtime(&dir.join("lib"), old());
        put(&dir.join("old.cfg"), old());
        put(&dir.join("now.lock"), SystemTime::now());
        set_dir_mtime(&dir, old());
        let items = scan_now(&fx, &none());
        let t = row(&items, DiskItemId::Temp);
        assert_eq!((t.total_files, t.removable_files), (3, 0));
        let report = clean_now(&fx, &[DiskItemId::Temp], &none());
        assert_eq!(report.removed_files, 0);
        assert!(stale.exists() && dir.join("old.cfg").exists());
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
        put(&roots[2].join(S1).join("f"), old());
        put(&roots[3].join("p").join(format!("{S1}.jsonl")), old());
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
            assert!(ok(r"C:\Users\kim\AppData\Local\Temp\2"));
            assert!(!ok(r"C:\Users\kim\Templates"));
            assert!(!ok(r"D:\MyTempFiles"));
            assert!(!ok(r"D:\work\2"));
        } else {
            assert!(ok("/tmp"));
            assert!(ok("/var/tmp"));
            assert!(!ok("/"));
            assert!(!ok("/home"));
            assert!(!ok("/home/kim"));
            assert!(!ok("/home/kim/Documents"));
            assert!(!ok("/home/kim/Templates"));
        }
        // macOS 사용자 임시 폴더(`$TMPDIR`): /var/folders/<2글자>/<임의>/T. 옆의 C(캐시)·0은 아니다.
        // 경로 모양만 보므로 어느 OS에서나 같다.
        assert!(ok("/var/folders/zz/zyxvpxvq6csfxvn_n0000000000000/T"));
        assert!(ok(
            "/private/var/folders/zz/zyxvpxvq6csfxvn_n0000000000000/T"
        ));
        assert!(!ok("/var/folders/zz/zyxvpxvq6csfxvn_n0000000000000/C"));
        assert!(!ok("/var/folders/zz/T"));
        assert!(!ok("/var/folders/zz/a/b/T"));
        assert!(!ok("/home/kim/T"));
        assert!(!ok("/Users/kim/var/folders/zz/a/T"));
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
            codex_home: None,
            codex_cli: None,
        };
        let items = scan(&roots, 7, 7, &none(), SystemTime::now());
        let t = row(&items, DiskItemId::Temp);
        assert!(t.root.is_none());
        assert_eq!(t.total_files, 0);
        let report = clean(
            &roots,
            &[DiskItemId::Temp],
            7,
            7,
            &none(),
            SystemTime::now(),
        );
        assert_eq!(report.removed_files, 0);
        assert!(file.exists());
    }

    #[test]
    fn missing_roots_are_zero() {
        let base = tempfile::tempdir().unwrap();
        let roots = DiskRoots {
            claude_home: None,
            temp: base.path().join("missing"),
            codex_home: None,
            codex_cli: None,
        };
        let items = scan(&roots, 7, 7, &none(), SystemTime::now());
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
        let report = clean(&roots, &DiskItemId::ALL, 7, 7, &none(), SystemTime::now());
        assert_eq!(report.removed_files, 0);
    }

    use crate::paths::make_link;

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
        let transcript = projects.join("p").join(format!("{S1}.jsonl"));
        let checkpoint = history.join(S1).join("f");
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
    /// 이름이 세션 id 모양이 아닌 폴더·`.jsonl`은 세션 것이 아닐 수 있어 건드리지 않는다.
    #[test]
    fn only_session_id_names_are_candidates() {
        let fx = Fixture::new();
        let project = fx.home.join("projects").join("p");
        let others = [
            project.join("notes.jsonl"),
            project.join("plans").join("a.md"),
            fx.home.join("file-history").join("not-a-session").join("f"),
        ];
        for f in &others {
            put(f, old());
        }
        put(&project.join(S1).join("x"), old());
        put(&fx.home.join("file-history").join(S1).join("f"), old());
        let items = scan_now(&fx, &none());
        assert_eq!(row(&items, DiskItemId::ClaudeTranscripts).total_files, 1);
        assert_eq!(row(&items, DiskItemId::ClaudeCheckpoints).total_files, 1);
        let report = clean_now(&fx, &DiskItemId::ALL, &none());
        assert_eq!(report.removed_files, 2);
        for f in &others {
            assert!(f.exists(), "{}", f.display());
        }
    }

    #[test]
    fn session_id_shape() {
        assert!(is_session_id("127d7170-e2f8-412c-86d5-5fb963575258"));
        assert!(!is_session_id("127d7170e2f8412c86d55fb963575258"));
        assert!(!is_session_id("127d7170-e2f8-412c-86d5-5fb96357525g"));
        assert!(!is_session_id("memory"));
    }

    /// 세션 묶음은 가장 최근 파일이 고른 기간 안이면 남고, 모두 지났을 때만 통째로 지운다.
    /// 캐시도 고른 기간을 그대로 따른다.
    #[test]
    fn session_bundle_follows_selected_period() {
        let fx = Fixture::new();
        let four = SystemTime::now() - Duration::from_secs(4 * DAY_SECS);
        let transcript = fx
            .home
            .join("projects")
            .join("p")
            .join(format!("{S1}.jsonl"));
        let checkpoint = fx.home.join("file-history").join(S1).join("f");
        let cache = fx.home.join("debug").join("d.txt");
        for f in [&transcript, &checkpoint, &cache] {
            put(f, four);
        }
        let report = clean(
            &fx.roots(),
            &DiskItemId::ALL,
            5,
            5,
            &none(),
            SystemTime::now(),
        );
        assert_eq!((report.removed_files, report.skipped_protected), (0, 2));
        assert!(transcript.exists() && checkpoint.exists() && cache.exists());
        let report = clean(
            &fx.roots(),
            &DiskItemId::ALL,
            3,
            3,
            &none(),
            SystemTime::now(),
        );
        assert_eq!(report.removed_files, 3);
        assert!(!transcript.exists() && !checkpoint.exists() && !cache.exists());
    }

    /// 재기는 항목마다 상한까지만 세고 `approximate`를 켠다. 정리는 상한 없이 모두 지운다.
    /// 목록을 들고 돌아도, 항목이 많아 다시 읽어도 시각은 같다. 넘친 목록은 남기지 않는다.
    #[test]
    fn list_dir_keeps_small_listings_only() {
        let dir = tempfile::tempdir().unwrap();
        for i in 0..5 {
            fs::write(dir.path().join(format!("{i}.tmp")), b"x").unwrap();
        }
        let md = fs::symlink_metadata(dir.path()).unwrap();
        let (kept, listed) = list_dir(dir.path(), &md, 5);
        assert_eq!(listed.unwrap().len(), 5);
        let (dropped, listed) = list_dir(dir.path(), &md, 4);
        assert!(listed.is_none());
        assert_eq!(kept, dropped);
        assert!(kept.is_some());
    }

    #[test]
    fn scan_stops_at_limit_and_marks_approximate() {
        let fx = Fixture::new();
        for i in 0..5 {
            put(&fx.temp.join(format!("{i}.tmp")), old());
        }
        let items = scan_limited(&fx.roots(), 1, 1, &none(), SystemTime::now(), 3);
        let t = row(&items, DiskItemId::Temp);
        assert_eq!((t.total_files, t.removable_files), (3, 3));
        assert!(t.approximate);
        assert!(!row(&items, DiskItemId::ClaudeCache).approximate);
        let items = scan_limited(&fx.roots(), 1, 1, &none(), SystemTime::now(), 5);
        assert!(!row(&items, DiskItemId::Temp).approximate);
        let report = clean_now(&fx, &[DiskItemId::Temp], &none());
        assert_eq!(report.removed_files, 5);
    }

    /// 세션 하나는 한 덩어리다: `.jsonl`이 최근이면 오래된 체크포인트·하위 파일도 지우지 않는다
    /// (되감기를 앞쪽까지 지킨다). 덩어리 전체가 오래됐으면 모두 지운다.
    #[test]
    fn fresh_session_bundle_keeps_its_old_files() {
        let fx = Fixture::new();
        let project = fx.home.join("projects").join("p");
        let fresh = [
            project.join(format!("{S1}.jsonl")),
            project.join(S1).join("subagents").join("a.jsonl"),
            fx.home.join("file-history").join(S1).join("early@v1"),
        ];
        put(&fresh[0], SystemTime::now());
        put(&fresh[1], old());
        put(&fresh[2], old());
        let stale = [
            project.join(format!("{S2}.jsonl")),
            fx.home.join("file-history").join(S2).join("b@v1"),
        ];
        for f in &stale {
            put(f, old());
        }
        let items = scan(&fx.roots(), 1, 1, &none(), SystemTime::now());
        assert_eq!(
            row(&items, DiskItemId::ClaudeTranscripts).removable_files,
            1
        );
        assert_eq!(
            row(&items, DiskItemId::ClaudeCheckpoints).removable_files,
            1
        );
        let report = clean(
            &fx.roots(),
            &DiskItemId::ALL,
            1,
            1,
            &none(),
            SystemTime::now(),
        );
        assert_eq!(report.removed_files, 2);
        for f in &fresh {
            assert!(f.exists(), "{}", f.display());
        }
        for f in &stale {
            assert!(!f.exists(), "{}", f.display());
        }
    }

    /// 260자가 넘는 경로(정규화하면 `\\?\` 접두사가 붙는다)도 루트 안으로 보고 지운다.
    #[test]
    fn long_paths_are_cleaned() {
        let fx = Fixture::new();
        let mut dir = fx.temp.clone();
        while dir.as_os_str().len() < 300 {
            dir = dir.join("a".repeat(40));
        }
        let file = dir.join("old.tmp");
        put(&file, old());
        // 폴더도 오래된 것이어야 그 안 파일이 후보다(안쪽부터 맞춘다).
        let mut d = dir.as_path();
        while d != fx.temp {
            set_dir_mtime(d, old());
            d = d.parent().unwrap();
        }
        let report = clean_now(&fx, &[DiskItemId::Temp], &none());
        assert_eq!(report.removed_files, 1, "{report:?}");
        assert!(!file.exists());
    }

    /// 기본(`DEFAULT_HISTORY_DAYS` = 7일)이면 6일 된 세션 묶음은 남고, 다른 항목은 `days`(1일)를 따른다.
    /// 사용자가 `history_days`를 1로 고르면 같은 묶음이 통째로 지워진다.
    #[test]
    fn history_days_default_keeps_week_old_bundle() {
        let fx = Fixture::new();
        let six = SystemTime::now() - Duration::from_secs(6 * DAY_SECS);
        let bundle = [
            fx.home
                .join("projects")
                .join("p")
                .join(format!("{S1}.jsonl")),
            fx.home.join("projects").join("p").join(S1).join("t.txt"),
            fx.home.join("file-history").join(S1).join("f@v1"),
        ];
        let cache = fx.home.join("debug").join("d.txt");
        for f in bundle.iter().chain([&cache]) {
            put(f, six);
        }
        let now = SystemTime::now();
        let items = scan(&fx.roots(), 1, DEFAULT_HISTORY_DAYS, &none(), now);
        let t = row(&items, DiskItemId::ClaudeTranscripts);
        assert_eq!((t.removable_files, t.protected_files), (0, 2));
        assert_eq!(
            t.by_days.iter().map(|p| p.days).collect::<Vec<_>>(),
            HISTORY_DAYS
        );
        let report = clean(
            &fx.roots(),
            &DiskItemId::ALL,
            1,
            DEFAULT_HISTORY_DAYS,
            &none(),
            now,
        );
        assert_eq!((report.removed_files, report.skipped_protected), (1, 3));
        assert!(bundle.iter().all(|f| f.exists()));
        let report = clean(&fx.roots(), &DiskItemId::ALL, 1, 1, &none(), now);
        assert_eq!(report.removed_files, 3);
        assert!(bundle.iter().all(|f| !f.exists()));
    }
}
