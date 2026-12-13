//! `pitwall update-apply` (DESIGN.md M6.10 "진행 창").
//!
//! 앱이 `<target>.update\new`에 새 버전을 풀어 두고, 설치된 `pitwall.exe`를 `<target>.update\apply.exe`로
//! 복사해 이 명령을 띄운 뒤 끝난다. 여기서는 릴리스 이름(`release_files::NAMES`)만 하나씩 옮겨 교체하고
//! (옛 것 → `old`, `new` → 설치 폴더), 실패하면 되돌린다. 설치 폴더의 다른 파일은 그 자리에 둔다.
//! `pitwall_app.exe`는 처음에 빼고 마지막에 넣는다: 그 파일이 있으면 설치 폴더는 한 버전으로 맞다.
//! 어디까지 했는지는 작업 폴더의 `moving`에 적어, 끊기면 다음 실행이 이어서 한다.
//! 작업 폴더는 늘 `<target>.update`이고 다른 경로는 받지 않는다.
//! 진행 창에 단계마다 알리고, `apply.log`와 `%APPDATA%\pitwall\logs\update.log`에 한 줄씩 남긴다.
//! 기록에는 경로·프롬프트·토큰을 넣지 않는다.

use crate::progress::model::{Action, Event, FAIL_ACTIONS, LaneState, Report, Status};
use crate::progress::text::{Job, Lang};
use crate::progress::{self, Control};
pub use crate::release_files::APP_EXE;
use crate::release_files::{self, NAMES};
use std::fs;
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;

/// 이름 바꾸기를 다시 해 보는 간격과 전체 시간 (1·2단계 같다).
pub const RETRY_EVERY: Duration = Duration::from_millis(500);
pub const RETRY_FOR: Duration = Duration::from_secs(30);

/// 앱·서버가 끝나기를 기다리는 간격과 전체 시간 (1단계 "pitwall 끄기").
pub const EXIT_POLL: Duration = Duration::from_millis(250);
pub const EXIT_WAIT: Duration = Duration::from_secs(10);
/// [`EXIT_WAIT`] 뒤에도 남아 끈 pitwall exe가 사라지기를 기다리는 시간.
pub const KILL_WAIT: Duration = Duration::from_secs(3);

/// 성공한 뒤 창을 닫기까지.
pub const CLOSE_AFTER: Duration = Duration::from_millis(1500);

/// `result.json`·기록에 남기는 쥔 프로세스 수.
pub const MAX_HOLDERS: usize = 5;

/// update.log 상한. 넘으면 `.1` 하나로 돌린다.
const LOG_MAX: u64 = 256 * 1024;

/// 단계 번호 (진행 창 막대).
const STEP_CLOSE: usize = 0;
const STEP_OLD: usize = 1;
const STEP_NEW: usize = 2;
const STEP_LAUNCH: usize = 3;

/// 작업 폴더의 진행 표시 파일. 없으면 교체 중이 아니다.
pub(crate) const MOVING: &str = "moving";

/// 교체가 어디까지 왔는지(`moving` 내용).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Phase {
    /// 설치 폴더의 릴리스 이름은 옛 것이고, 이미 뺀 옛 것은 `old`에, 새 것은 모두 `new`에 있다.
    Old,
    /// 옛 것은 모두 `old`에 있고, 설치 폴더의 릴리스 이름은 새 것, 아직 안 넣은 새 것은 `new`에 있다.
    New,
}

/// 진행 표시와 옮길 이름(`moving` 첫 줄과 나머지 줄). 없으면 교체 중이 아니다. 있는데 못 읽거나
/// 첫 줄을 모르면 `old`로 본다: 그래야 옛 버전을 버리지 않고 마저 바꾸거나 되돌린다.
/// 이름이 없으면 릴리스 이름 전부로 본다.
fn read_phase(work: &Path) -> Option<(Phase, Vec<String>)> {
    let text = match fs::read_to_string(work.join(MOVING)) {
        Ok(t) => t,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return None,
        Err(_) => return Some((Phase::Old, all_release_names())),
    };
    let mut lines = text.lines().map(str::trim);
    let phase = match lines.next() {
        Some("new") => Phase::New,
        _ => Phase::Old,
    };
    let mut names: Vec<String> = Vec::new();
    for n in lines.filter(|n| is_plain_name(n)) {
        let n = release_files::release_name(n).map_or_else(|| n.to_owned(), str::to_owned);
        if !names.contains(&n) {
            names.push(n);
        }
    }
    if names.is_empty() {
        names = all_release_names();
    }
    Some((phase, names))
}

fn all_release_names() -> Vec<String> {
    NAMES.iter().map(|n| n.to_string()).collect()
}

/// 진행 표시를 쓴다. 다른 이름에 다 쓴 뒤 바꿔치기한다(끊겨도 반쯤 쓴 파일이 남지 않는다).
/// `None`이면 지운다(교체가 끝났다).
fn write_phase(work: &Path, phase: Option<Phase>, names: &[String]) -> io::Result<()> {
    let path = work.join(MOVING);
    let Some(phase) = phase else {
        return match fs::remove_file(path) {
            Err(e) if e.kind() != io::ErrorKind::NotFound => Err(e),
            _ => Ok(()),
        };
    };
    let mut text = String::from(match phase {
        Phase::Old => "old",
        Phase::New => "new",
    });
    for n in names {
        text.push('\n');
        text.push_str(n);
    }
    let tmp = work.join(format!("{MOVING}.tmp"));
    let mut f = fs::File::create(&tmp)?;
    f.write_all(text.as_bytes())?;
    f.sync_all()?;
    drop(f);
    fs::rename(tmp, path)
}

/// 한 조각짜리 파일 이름(경로 구분자·`..` 없음).
fn is_plain_name(n: &str) -> bool {
    !n.is_empty()
        && n.len() <= 255
        && n != "."
        && n != ".."
        && !n.chars().any(|c| {
            c.is_control() || matches!(c, '\\' | '/' | ':' | '*' | '?' | '"' | '<' | '>' | '|')
        })
}

/// 새로 시작하는 교체가 옮길 이름(앱 먼저): 설치 폴더의 pitwall 것(`release_files::owned`)과 `new` 맨 위
/// 이름 전부(적용하는 exe는 옛 버전이라 새 릴리스가 더한 이름을 모른다). 넣을 이름이 설치 폴더에 있는데
/// pitwall 것이 아니면(사용자 파일) 그 이름을 Err로 돌려준다: 덮어쓰거나 옮기지 않는다.
fn plan(target: &Path, new: &Path) -> Result<Vec<String>, String> {
    let owned = release_files::owned(target).map_err(|_| release_files::MANIFEST.to_string())?;
    let mut incoming: Vec<String> = fs::read_dir(new)
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|e| e.file_name().to_str().map(str::to_owned))
        .filter(|n| is_plain_name(n))
        .map(|n| release_files::release_name(&n).map_or(n, str::to_owned))
        .collect();
    incoming.sort();
    for n in &incoming {
        let theirs = !owned.iter().any(|o| o == n);
        if theirs && fs::symlink_metadata(target.join(n)).is_ok() {
            return Err(n.clone());
        }
    }
    let mut names: Vec<String> = NAMES
        .iter()
        .filter(|k| owned.contains(k) || incoming.iter().any(|n| n == *k))
        .map(|k| k.to_string())
        .collect();
    names.extend(
        incoming
            .into_iter()
            .filter(|n| release_files::release_name(n).is_none()),
    );
    Ok(names)
}

/// 옮길 것: `names` 차례로 `from`에 있는 이름만 `from\이름` → `to\이름`.
fn moves<'a>(
    names: impl Iterator<Item = &'a str>,
    from: &Path,
    to: &Path,
) -> Vec<(PathBuf, PathBuf)> {
    names
        .filter(|n| fs::symlink_metadata(from.join(n)).is_ok())
        .map(|n| (from.join(n), to.join(n)))
        .collect()
}

/// `<target>.update`. 이름이 없는 경로(루트 등)면 None.
pub fn work_dir(target: &Path) -> Option<PathBuf> {
    let mut name = target.file_name()?.to_os_string();
    name.push(".update");
    Some(target.with_file_name(name))
}

/// 서버로 시작한 이 exe(`exe`)가 설치본이고 업데이트가 끊겼으면(`<폴더>.update\moving`) 그 설치 폴더.
/// 설치본: `pitwall.exe`이고 그 폴더에 `uninstall.ps1`이 있다(앱의 `canSelfUpdate`와 같은 기준).
/// 개발 빌드(경로에 `target` 조각, 예: `target\debug`, worktree의 빌드)는 늘 None.
pub fn resume_target(exe: &Path) -> Option<PathBuf> {
    if exe
        .components()
        .any(|c| c.as_os_str().eq_ignore_ascii_case("target"))
        || !exe
            .file_name()
            .is_some_and(|n| n.eq_ignore_ascii_case("pitwall.exe"))
    {
        return None;
    }
    let dir = exe.parent()?;
    if !dir.join("uninstall.ps1").is_file() {
        return None;
    }
    work_dir(dir)?
        .join(MOVING)
        .is_file()
        .then(|| dir.to_path_buf())
}

/// 서버 시작 때: 끊긴 업데이트가 있으면 이어받기를 분리해 띄운다. 띄웠으면 true(서버는 띄우지 않고
/// 끝난다: 이 exe가 교체 대상이라 이름은 바뀌어도 지워지지 않는다. 마치면 이어받기가 앱을 띄우고 앱이 서버를 띄운다).
pub fn resume_on_start() -> bool {
    let Ok(me) = std::env::current_exe() else {
        return false;
    };
    let Some(target) = resume_target(&me) else {
        return false;
    };
    match resume_command(&me, &target).and_then(|mut c| c.spawn()) {
        Ok(_) => {
            eprintln!("pitwall: finishing an interrupted update");
            true
        }
        Err(_) => false,
    }
}

/// `<target>.update\apply.exe update-apply --target <target> --resume`(창 없는 콘솔, 분리). `apply.exe`가
/// 없으면 `me`를 복사해 둔다.
fn resume_command(me: &Path, target: &Path) -> io::Result<std::process::Command> {
    let work = work_dir(target).ok_or(io::ErrorKind::NotFound)?;
    let apply = work.join("apply.exe");
    if !apply.is_file() {
        fs::copy(me, &apply)?;
    }
    let mut cmd = std::process::Command::new(&apply);
    cmd.arg("update-apply")
        .arg("--target")
        .arg(target)
        .arg("--resume")
        .current_dir(&work)
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        // DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP: 서버가 끝나도 살아 있고 콘솔 창이 없다.
        cmd.creation_flags(0x0000_0008 | 0x0000_0200);
    }
    Ok(cmd)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Outcome {
    /// 새 버전으로 바꿨다.
    Ok,
    /// 설치 폴더를 쥔 프로세스가 있어 옮기지 못했다. 설치 폴더는 그대로다.
    InUse,
    /// 새 버전을 넣지 못해 옛 버전으로 되돌렸다.
    Swap,
    /// 새 버전을 넣지 못했고 옛 버전도 되돌리지 못했다. 설치 폴더가 없고 옛 버전은 작업 폴더 `old`에 있다.
    RollbackFailed,
    /// 교체할 것이 없다(작업 폴더에 새 버전이 없거나 설치 폴더가 없다).
    NothingToDo,
    /// 넣을 이름에 pitwall 것이 아닌 파일이 있어 바꾸지 않았다. 설치 폴더는 그대로다.
    Conflict,
}

impl Outcome {
    fn reason(self) -> Option<&'static str> {
        match self {
            Outcome::Ok => None,
            Outcome::InUse => Some("in_use"),
            Outcome::Swap => Some("swap"),
            Outcome::RollbackFailed => Some("rollback_failed"),
            Outcome::NothingToDo => Some("nothing"),
            Outcome::Conflict => Some("conflict"),
        }
    }
}

pub use crate::procs::Holder;

/// 파일 시스템·시간·프로세스 동작. 테스트는 실패를 흉내 낸다.
pub trait Ops {
    fn rename(&mut self, from: &Path, to: &Path) -> io::Result<()>;
    fn sleep(&mut self, d: Duration);
    fn launch(&mut self, exe: &Path);
    /// 실행 파일이 `roots` 아래에 있는 프로세스. 모르면 빈 목록.
    fn holders(&mut self, roots: &[PathBuf]) -> Vec<Holder>;
    /// update.log를 둘 폴더. 모르면 None(남기지 않는다).
    fn log_dir(&self) -> Option<PathBuf>;
    /// 프로세스를 끈다. 끄면 true.
    fn kill(&mut self, pid: u32) -> bool;
}

struct SystemOps;

impl Ops for SystemOps {
    fn rename(&mut self, from: &Path, to: &Path) -> io::Result<()> {
        fs::rename(from, to)
    }

    fn sleep(&mut self, d: Duration) {
        std::thread::sleep(d);
    }

    // 띄운 앱은 이 명령보다 오래 산다. 기다리지 않는다.
    #[allow(clippy::zombie_processes)]
    fn launch(&mut self, exe: &Path) {
        let mut cmd = std::process::Command::new(exe);
        if let Some(dir) = exe.parent() {
            cmd.current_dir(dir);
        }
        let _ = cmd.spawn();
    }

    fn holders(&mut self, roots: &[PathBuf]) -> Vec<Holder> {
        crate::procs::running_under(roots)
    }

    fn log_dir(&self) -> Option<PathBuf> {
        progress::logs_dir()
    }

    fn kill(&mut self, pid: u32) -> bool {
        crate::procs::kill(pid)
    }
}

/// 기록과 결과 파일에 넣을 이름. 제어 문자·경로 구분자·따옴표를 빼고 64자로 자른다.
fn clean_name(name: &str) -> String {
    let n: String = name
        .chars()
        .filter(|c| !c.is_control() && !matches!(c, '\\' | '/' | '"'))
        .take(64)
        .collect();
    let n = n.trim();
    if n.is_empty() {
        "?".to_owned()
    } else {
        n.to_owned()
    }
}

/// 한 번의 실행 기록: `apply.log`에 바로 쓰고, 진행 창([기록 복사])에도 넘기고, 끝날 때 update.log에 붙인다.
struct Log<'a> {
    file: Option<fs::File>,
    lines: Vec<String>,
    report: &'a dyn Report,
}

impl<'a> Log<'a> {
    fn open(work: &Path, report: &'a dyn Report) -> Self {
        let file = fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(work.join("apply.log"))
            .ok();
        Log {
            file,
            lines: Vec::new(),
            report,
        }
    }

    fn line(&mut self, text: &str) {
        let at = jiff::Timestamp::now().strftime("%Y-%m-%dT%H:%M:%S%.3fZ");
        let line = format!("{at} {text}");
        if let Some(f) = &mut self.file {
            let _ = writeln!(f, "{line}");
        }
        self.report.log(&line);
        self.lines.push(line);
    }

    /// update.log에 이번 실행 줄을 붙인다. 붙였으면 true(`result.json`의 `logged`).
    fn keep(&self, dir: Option<PathBuf>) -> bool {
        let Some(dir) = dir else { return false };
        append_log(&dir.join("update.log"), &self.lines)
    }
}

/// 상한을 넘으면 `.1`로 돌린 뒤 `lines`를 `apply: `를 붙여 더한다. 실패하면 false.
fn append_log(path: &Path, lines: &[String]) -> bool {
    if let Some(dir) = path.parent()
        && fs::create_dir_all(dir).is_err()
    {
        return false;
    }
    if fs::metadata(path).is_ok_and(|m| m.len() > LOG_MAX) {
        let mut rotated = path.as_os_str().to_os_string();
        rotated.push(".1");
        let _ = fs::rename(path, rotated);
    }
    let Ok(mut f) = fs::OpenOptions::new().create(true).append(true).open(path) else {
        return false;
    };
    lines.iter().all(|l| writeln!(f, "apply: {l}").is_ok())
}

/// 실패 정보: 마지막 OS 오류 번호와 쥔 프로세스.
#[derive(Default)]
struct Failure {
    os_error: Option<i32>,
    holders: Vec<Holder>,
}

/// 명령 진입점. 진행 창을 띄우고 교체한다. 실패하면 사용자가 [닫기]를 누를 때 옛 앱을 띄운다.
/// `resume`이면 끊긴 교체(`moving`)만 마친다: 없으면 창 없이 앱만 띄우고, 새 교체는 시작하지 않는다.
pub fn run(
    target: &Path,
    version: Option<&str>,
    lang: Option<&str>,
    resume: bool,
) -> std::process::ExitCode {
    let mut version = version.map(str::to_owned);
    if resume {
        let Some(work) = work_dir(target) else {
            return std::process::ExitCode::FAILURE;
        };
        // 이미 다른 교체 도우미가 돌고 있으면(서버를 두 번 띄움) 그쪽에 맡긴다.
        let busy = !crate::procs::running_under(std::slice::from_ref(&work)).is_empty();
        if busy || read_phase(&work).is_none() {
            let app = target.join(APP_EXE);
            if !busy && app.is_file() {
                SystemOps.launch(&app);
            }
            return std::process::ExitCode::SUCCESS;
        }
        if version.is_none() {
            version = pending_version(&work);
        }
    }
    let lang = lang.and_then(Lang::parse).unwrap_or_else(default_lang);
    let job = Job::Update {
        from: env!("CARGO_PKG_VERSION").to_owned(),
        to: version.as_deref().unwrap_or("-").to_owned(),
    };
    let target = target.to_path_buf();
    let ok = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
    let ok2 = ok.clone();
    progress::run(&job, lang, move |ctl| {
        let done = drive(&target, version.as_deref(), resume, &mut SystemOps, ctl);
        ok2.store(done, std::sync::atomic::Ordering::SeqCst);
    });
    if ok.load(std::sync::atomic::Ordering::SeqCst) {
        std::process::ExitCode::SUCCESS
    } else {
        std::process::ExitCode::FAILURE
    }
}

/// 작업 폴더 `pending.json`의 버전(진행 창에 보일 것). 형식이 맞을 때만.
fn pending_version(work: &Path) -> Option<String> {
    let text = fs::read_to_string(work.join("pending.json")).ok()?;
    let v: serde_json::Value = serde_json::from_str(&text).ok()?;
    let s = v.get("version")?.as_str()?;
    (!s.is_empty() && s.len() <= 32 && s.chars().all(|c| c.is_ascii_digit() || c == '.'))
        .then(|| s.to_owned())
}

fn default_lang() -> Lang {
    progress::app_settings_file()
        .map(|p| Lang::from_app_settings(&p, progress::system_is_korean()))
        .unwrap_or(Lang::En)
}

/// 교체를 하고, 실패하면 [다시 시도]·[닫기]를 기다린다. 성공하면 true.
pub fn drive(
    target: &Path,
    version: Option<&str>,
    resume: bool,
    ops: &mut impl Ops,
    ctl: &dyn Control,
) -> bool {
    loop {
        if apply_with(target, version, resume, ops, ctl) == Outcome::Ok {
            ops.sleep(CLOSE_AFTER);
            ctl.close();
            return true;
        }
        match ctl.wait_action() {
            Action::Retry => ctl.send(Event::Reset),
            _ => {
                let app = target.join(APP_EXE);
                if app.is_file() {
                    ops.launch(&app);
                }
                ctl.close();
                return false;
            }
        }
    }
}

fn lane(report: &dyn Report, index: usize, state: LaneState, meta: impl Into<String>) {
    report.send(Event::Lane {
        index,
        state,
        meta: meta.into(),
    });
}

/// 교체하고 `result.json`을 남긴다. 성공하면 새 앱을 띄운다. 끝나면 [`Event::Finish`]를 보낸다.
#[cfg(test)]
pub(crate) fn apply(
    target: &Path,
    version: Option<&str>,
    ops: &mut impl Ops,
    report: &dyn Report,
) -> Outcome {
    apply_with(target, version, false, ops, report)
}

/// [`apply`]. `resume`이면 끊긴 교체만 마치고 새 교체는 시작하지 않는다.
fn apply_with(
    target: &Path,
    version: Option<&str>,
    resume: bool,
    ops: &mut impl Ops,
    report: &dyn Report,
) -> Outcome {
    let Some(work) = work_dir(target) else {
        return Outcome::NothingToDo;
    };
    let mut log = Log::open(&work, report);
    log.line(&format!("start version={}", version.unwrap_or("-")));
    let new = work.join("new");
    let old = work.join("old");
    let mut failure = Failure::default();

    let phase = read_phase(&work);
    let fresh = phase.is_none() && !resume && target.is_dir() && new.join(APP_EXE).is_file();
    // 교체 중이면 처음에 적어 둔 이름을 쓴다(`new`는 이미 반쯤 비었을 수 있고, 설치 목록은 옮겨졌다).
    let planned = match &phase {
        Some((_, names)) => Ok(names.clone()),
        None if fresh => plan(target, &new),
        None => Ok(Vec::new()),
    };
    let names = planned.clone().unwrap_or_default();
    let dirs = Dirs {
        target,
        work: &work,
        new: &new,
        old: &old,
        names: &names,
    };
    let outcome = match phase.map(|(p, _)| p) {
        _ if !target.is_dir() => Outcome::NothingToDo,
        None if fresh && planned.is_err() => {
            let name = planned.err().unwrap_or_default();
            log.line(&format!("conflict name={}", clean_name(&name)));
            Outcome::Conflict
        }
        None if fresh => {
            wait_for_exit(target, ops, report, &mut log);
            // 지난번에 지우지 못한 옛 버전. 교체 중이 아니니 버려도 된다.
            if old.exists() {
                let _ = fs::remove_dir_all(&old);
            }
            swap(&dirs, ops, report, &mut log, &mut failure)
        }
        // 앞 실행이 옛 것을 빼다가 끊겼다. 새 버전이 있으면 마저 바꾸고, 없으면 되돌린다.
        Some(Phase::Old) => {
            wait_for_exit(target, ops, report, &mut log);
            if new.join(APP_EXE).is_file() {
                log.line("resume move-old");
                swap(&dirs, ops, report, &mut log, &mut failure)
            } else {
                log.line("resume rollback");
                if restore(&dirs, ops, &mut log) {
                    Outcome::Swap
                } else {
                    Outcome::RollbackFailed
                }
            }
        }
        // 앞 실행이 새 것을 넣다가 끊겼다. 마저 넣는다.
        Some(Phase::New) => {
            // 서버가 이어받기를 띄웠으면 그 서버(새 pitwall.exe)가 끝나기를 기다린다.
            wait_for_exit(target, ops, report, &mut log);
            lane(report, STEP_OLD, LaneState::Done, "");
            log.line("resume move-new");
            put_new(&dirs, ops, report, &mut log, &mut failure)
        }
        None => Outcome::NothingToDo,
    };

    for h in failure.holders.iter().take(MAX_HOLDERS) {
        log.line(&format!("holder {} pid={}", clean_name(&h.name), h.pid));
    }
    match outcome.reason() {
        None => log.line("result ok"),
        Some(r) => log.line(&format!("result failed {r}")),
    }
    if outcome == Outcome::Ok {
        // 넣은 이름으로 설치 목록을 다시 쓴다. 끊기면 `moving`이 남아 다음 실행이 다시 쓴다.
        let ours = names.iter().map(String::as_str).filter(|n| {
            *n != release_files::MANIFEST && fs::symlink_metadata(target.join(n)).is_ok()
        });
        if release_files::write_manifest(target, ours).is_err() {
            log.line("manifest failed");
        }
        let _ = write_phase(&work, None, &[]);
        let _ = fs::remove_dir_all(&old);
        let _ = fs::remove_dir_all(&new);
        let app = target.join(APP_EXE);
        lane(report, STEP_LAUNCH, LaneState::Run, "");
        if app.is_file() {
            log.line("launch app");
            ops.launch(&app);
        }
        lane(report, STEP_LAUNCH, LaneState::Done, "");
    }
    let logged = log.keep(ops.log_dir());
    if work.is_dir() {
        let _ = fs::write(
            work.join("result.json"),
            result_json(outcome, version, &failure, logged),
        );
    }

    match outcome {
        Outcome::Ok => {
            report.send(Event::Status(Some(Status::Updated {
                to: version.unwrap_or("-").to_owned(),
            })));
            report.send(Event::Finish {
                actions: Vec::new(),
                close_after: Some(CLOSE_AFTER),
            });
        }
        Outcome::InUse => {
            report.send(Event::Status(Some(Status::NotChanged)));
            report.send(Event::Finish {
                actions: FAIL_ACTIONS.to_vec(),
                close_after: None,
            });
        }
        Outcome::Swap => {
            report.send(Event::Status(Some(Status::RolledBack {
                from: env!("CARGO_PKG_VERSION").to_owned(),
            })));
            report.send(Event::Finish {
                actions: FAIL_ACTIONS.to_vec(),
                close_after: None,
            });
        }
        Outcome::RollbackFailed => {
            report.send(Event::Status(Some(Status::NotRestored)));
            report.send(Event::Finish {
                actions: FAIL_ACTIONS.to_vec(),
                close_after: None,
            });
        }
        Outcome::NothingToDo | Outcome::Conflict => {
            report.send(Event::Status(Some(Status::NotChanged)));
            report.send(Event::Finish {
                actions: FAIL_ACTIONS.to_vec(),
                close_after: None,
            });
        }
    }
    outcome
}

/// 1단계 "pitwall 끄기": 실행 파일이 `<target>` 아래인 pitwall 프로세스(끝나 가는 앱, 서버)가 사라지기를
/// [`EXIT_WAIT`]까지 기다린다. 그래도 남으면(앱이 끄지 못한 서버, 두 번째 창) 그것만 끄고 [`KILL_WAIT`]까지 더 기다린다.
fn wait_for_exit(target: &Path, ops: &mut impl Ops, report: &dyn Report, log: &mut Log<'_>) {
    lane(report, STEP_CLOSE, LaneState::Run, "");
    let roots = [target.to_path_buf()];
    let tries = (EXIT_WAIT.as_millis() / EXIT_POLL.as_millis()) as u32;
    let mut left = Vec::new();
    for i in 0..=tries {
        left = own_holders(ops, &roots);
        if left.is_empty() {
            log.line(&format!("closed waits={i}"));
            lane(report, STEP_CLOSE, LaneState::Done, "");
            return;
        }
        if i < tries {
            ops.sleep(EXIT_POLL);
        }
    }
    for h in left.iter() {
        let ok = ops.kill(h.pid);
        log.line(&format!(
            "{} {} pid={}",
            if ok { "killed" } else { "kill failed" },
            clean_name(&h.name),
            h.pid
        ));
    }
    let tries = (KILL_WAIT.as_millis() / EXIT_POLL.as_millis()) as u32;
    for i in 0..=tries {
        if own_holders(ops, &roots).is_empty() {
            log.line(&format!("closed after-kill waits={i}"));
            lane(report, STEP_CLOSE, LaneState::Done, "");
            return;
        }
        if i < tries {
            ops.sleep(EXIT_POLL);
        }
    }
    // 그래도 남으면 이름 바꾸기 단계에서 다시 기다리고, 못 하면 쥔 프로세스로 남긴다.
    log.line("closed timeout");
    lane(report, STEP_CLOSE, LaneState::Done, "");
}

/// `roots` 아래에서 도는 pitwall 실행 파일. 설치 폴더가 공용 폴더일 수 있어 다른 프로그램은 보지도 끄지도 않는다.
fn own_holders(ops: &mut impl Ops, roots: &[PathBuf]) -> Vec<Holder> {
    let mut left = ops.holders(roots);
    left.retain(|h| release_files::is_own_exe(&h.name));
    left
}

/// `moves`를 차례로 옮긴다. 막히면 남은 것을 [`RETRY_FOR`] 동안 [`RETRY_EVERY`]마다 다시 해 본다.
/// 다 옮기면 true. 막히면 진행 창에 기다리는 중(`n/61`)을 보이고, 첫 실패와 결과를 `step` 이름으로 기록한다.
fn move_with_retry(
    moves: &mut Vec<(PathBuf, PathBuf)>,
    index: usize,
    step: &str,
    ops: &mut impl Ops,
    report: &dyn Report,
    log: &mut Log<'_>,
    failure: &mut Failure,
) -> bool {
    lane(report, index, LaneState::Run, "");
    let tries = (RETRY_FOR.as_millis() / RETRY_EVERY.as_millis()) as u32;
    for i in 0..=tries {
        match move_all(moves, ops) {
            Ok(()) => {
                log.line(&format!("{step} ok tries={}", i + 1));
                if i > 0 {
                    report.send(Event::Status(None));
                }
                lane(report, index, LaneState::Done, "");
                return true;
            }
            Err(e) => {
                failure.os_error = e.raw_os_error();
                if i == 0 {
                    log.line(&format!(
                        "{step} retry os_error={}",
                        os_error_text(failure.os_error)
                    ));
                    report.send(Event::Status(Some(Status::Waiting)));
                }
                lane(
                    report,
                    index,
                    LaneState::Wait,
                    format!("{}/{}", i + 1, tries + 1),
                );
                if i < tries {
                    ops.sleep(RETRY_EVERY);
                }
            }
        }
    }
    log.line(&format!(
        "{step} gave up os_error={} tries={}",
        os_error_text(failure.os_error),
        tries + 1
    ));
    lane(
        report,
        index,
        LaneState::Fail,
        format!("{}s", RETRY_FOR.as_secs()),
    );
    false
}

fn os_error_text(code: Option<i32>) -> String {
    code.map_or_else(|| "-".to_owned(), |c| c.to_string())
}

/// 차례대로 옮기고, 옮긴 것은 `moves`에서 뺀다. 처음 막힌 곳에서 멈춘다.
fn move_all(moves: &mut Vec<(PathBuf, PathBuf)>, ops: &mut impl Ops) -> io::Result<()> {
    while let Some((from, to)) = moves.first() {
        ops.rename(from, to)?;
        moves.remove(0);
    }
    Ok(())
}

/// 교체에 쓰는 폴더들.
struct Dirs<'a> {
    target: &'a Path,
    work: &'a Path,
    new: &'a Path,
    old: &'a Path,
    /// 옮길 이름(앱 먼저).
    names: &'a [String],
}

impl Dirs<'_> {
    /// 빼는 차례(앱 먼저).
    fn out_order(&self) -> impl Iterator<Item = &str> {
        self.names.iter().map(String::as_str)
    }

    /// 넣는 차례(앱 마지막).
    fn in_order(&self) -> impl Iterator<Item = &str> {
        self.out_order().collect::<Vec<_>>().into_iter().rev()
    }

    fn mark(&self, phase: Option<Phase>) -> io::Result<()> {
        write_phase(self.work, phase, self.names)
    }
}

/// 1단계: 설치 폴더의 옛 릴리스 이름을 `old`로 뺀다(앱 먼저). 막히면 뺀 것을 되돌린다.
fn swap(
    d: &Dirs<'_>,
    ops: &mut impl Ops,
    report: &dyn Report,
    log: &mut Log<'_>,
    failure: &mut Failure,
) -> Outcome {
    if let Err(e) = d
        .mark(Some(Phase::Old))
        .and_then(|()| fs::create_dir_all(d.old))
    {
        failure.os_error = e.raw_os_error();
        log.line(&format!(
            "mark failed os_error={}",
            os_error_text(failure.os_error)
        ));
        return Outcome::InUse;
    }
    let mut out = moves(d.out_order(), d.target, d.old);
    if !move_with_retry(&mut out, STEP_OLD, "move-old", ops, report, log, failure) {
        failure.holders = ops.holders(&[d.target.to_path_buf()]);
        return if restore(d, ops, log) {
            Outcome::InUse
        } else {
            Outcome::RollbackFailed
        };
    }
    if let Err(e) = d.mark(Some(Phase::New)) {
        failure.os_error = e.raw_os_error();
        log.line("mark failed");
        return if restore(d, ops, log) {
            Outcome::Swap
        } else {
            Outcome::RollbackFailed
        };
    }
    put_new(d, ops, report, log, failure)
}

/// 2단계: `new`의 릴리스 이름을 설치 폴더에 넣는다(앱 마지막). 안 되면 옛 버전을 되돌린다.
fn put_new(
    d: &Dirs<'_>,
    ops: &mut impl Ops,
    report: &dyn Report,
    log: &mut Log<'_>,
    failure: &mut Failure,
) -> Outcome {
    let mut put = moves(d.in_order(), d.new, d.target);
    if move_with_retry(&mut put, STEP_NEW, "move-new", ops, report, log, failure) {
        return Outcome::Ok;
    }
    failure.holders = ops.holders(&[d.new.to_path_buf()]);
    roll_back(d, ops, log)
}

/// 넣은 새 것을 `new`로 돌려보내고(앱 먼저) 옛 버전을 되돌린다. 실패해도 `old`·`moving`이 남아
/// [다시 시도]나 다음 실행이 다시 해 본다.
fn roll_back(d: &Dirs<'_>, ops: &mut impl Ops, log: &mut Log<'_>) -> Outcome {
    let mut back = moves(d.out_order(), d.target, d.new);
    if !retry_quietly(&mut back, ops) || d.mark(Some(Phase::Old)).is_err() {
        log.line("rollback failed");
        return Outcome::RollbackFailed;
    }
    if restore(d, ops, log) {
        Outcome::Swap
    } else {
        Outcome::RollbackFailed
    }
}

/// `old`의 옛 것을 설치 폴더로 되돌린다(앱 마지막). 다 되면 진행 표시를 지운다.
fn restore(d: &Dirs<'_>, ops: &mut impl Ops, log: &mut Log<'_>) -> bool {
    let mut back = moves(d.in_order(), d.old, d.target);
    if retry_quietly(&mut back, ops) && d.mark(None).is_ok() {
        log.line("rollback ok");
        true
    } else {
        log.line("rollback failed");
        false
    }
}

/// 되돌리기용: 10번까지 다시 해 본다(진행 창에는 따로 알리지 않는다).
fn retry_quietly(moves: &mut Vec<(PathBuf, PathBuf)>, ops: &mut impl Ops) -> bool {
    for i in 0..10 {
        if move_all(moves, ops).is_ok() {
            return true;
        }
        if i < 9 {
            ops.sleep(RETRY_EVERY);
        }
    }
    false
}

fn result_json(outcome: Outcome, version: Option<&str>, failure: &Failure, logged: bool) -> String {
    let mut v = serde_json::Map::new();
    let status = if outcome == Outcome::Ok {
        "ok"
    } else {
        "failed"
    };
    v.insert("status".into(), status.into());
    if let Some(r) = outcome.reason() {
        v.insert("reason".into(), r.into());
    }
    if let Some(ver) = version {
        v.insert("version".into(), ver.into());
    }
    if outcome != Outcome::Ok {
        if let Some(code) = failure.os_error {
            v.insert("os_error".into(), code.into());
        }
        let names: Vec<serde_json::Value> = failure
            .holders
            .iter()
            .take(MAX_HOLDERS)
            .map(|h| clean_name(&h.name).into())
            .collect();
        if !names.is_empty() {
            v.insert("holders".into(), names.into());
        }
    }
    if logged {
        v.insert("logged".into(), true.into());
    }
    serde_json::Value::Object(v).to_string()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    /// 실제 파일 시스템을 쓰되, 정한 횟수만큼 이름 바꾸기를 실패시킨다.
    struct FakeOps {
        fail_first: u32,
        /// `new` → `<target>`를 이 횟수만큼 실패시킨다.
        fail_new: u32,
        renames: u32,
        new_tries: u32,
        sleeps: u32,
        launched: Vec<PathBuf>,
        new: PathBuf,
        /// `old` → `<target>`(되돌리기)를 실패시킨다.
        fail_restore: bool,
        /// `new\pitwall_app.exe` 넣기를 늘 실패시킨다(다른 새 것은 들어간다).
        stuck_new_app: bool,
        holders: Vec<Holder>,
        /// 1단계에서 이 횟수만큼 "아직 떠 있음"을 돌려준다.
        running_polls: u32,
        asked_holders: Vec<Vec<PathBuf>>,
        log_dir: Option<PathBuf>,
        /// 이만큼 옮긴 직후 프로세스가 죽은 것처럼 멈춘다(패닉).
        crash_after: Option<u32>,
        moved: u32,
        /// 끄기 전까지 계속 떠 있는 프로세스.
        stubborn: Vec<Holder>,
        killed: Vec<u32>,
    }

    impl FakeOps {
        fn new(work: &Path) -> Self {
            FakeOps {
                fail_first: 0,
                fail_new: 0,
                renames: 0,
                new_tries: 0,
                sleeps: 0,
                launched: Vec::new(),
                new: work.join("new"),
                fail_restore: false,
                stuck_new_app: false,
                holders: Vec::new(),
                running_polls: 0,
                asked_holders: Vec::new(),
                log_dir: None,
                crash_after: None,
                moved: 0,
                stubborn: Vec::new(),
                killed: Vec::new(),
            }
        }
    }

    impl Ops for FakeOps {
        fn rename(&mut self, from: &Path, to: &Path) -> io::Result<()> {
            self.renames += 1;
            if self.renames <= self.fail_first {
                return Err(io::Error::from_raw_os_error(5));
            }
            if from.starts_with(&self.new) {
                self.new_tries += 1;
                if self.new_tries <= self.fail_new {
                    return Err(io::Error::from_raw_os_error(5));
                }
            }
            if self.stuck_new_app && from == self.new.join(APP_EXE) {
                return Err(io::Error::from_raw_os_error(32));
            }
            if self.fail_restore && from.parent().is_some_and(|p| p.ends_with("old")) {
                return Err(io::Error::from_raw_os_error(5));
            }
            fs::rename(from, to)?;
            self.moved += 1;
            if self.crash_after == Some(self.moved) {
                panic!("crash");
            }
            Ok(())
        }
        fn sleep(&mut self, _d: Duration) {
            self.sleeps += 1;
        }
        fn launch(&mut self, exe: &Path) {
            self.launched.push(exe.to_path_buf());
        }
        fn holders(&mut self, roots: &[PathBuf]) -> Vec<Holder> {
            let left: Vec<Holder> = self
                .stubborn
                .iter()
                .filter(|h| !self.killed.contains(&h.pid))
                .cloned()
                .collect();
            if !left.is_empty() {
                return left;
            }
            if self.running_polls > 0 {
                self.running_polls -= 1;
                return vec![holder("pitwall_app.exe", 1)];
            }
            self.asked_holders.push(roots.to_vec());
            self.holders.clone()
        }
        fn log_dir(&self) -> Option<PathBuf> {
            self.log_dir.clone()
        }
        fn kill(&mut self, pid: u32) -> bool {
            self.killed.push(pid);
            true
        }
    }

    /// 보낸 알림과 기록 줄을 모은다. 버튼은 미리 정한 순서대로 돌려준다.
    #[derive(Default)]
    struct Rec {
        events: Mutex<Vec<Event>>,
        logs: Mutex<Vec<String>>,
        answers: Mutex<Vec<Action>>,
        closed: Mutex<u32>,
    }

    impl Report for Rec {
        fn send(&self, event: Event) {
            self.events.lock().unwrap().push(event);
        }
        fn log(&self, line: &str) {
            self.logs.lock().unwrap().push(line.to_owned());
        }
    }

    impl Control for Rec {
        fn wait_action(&self) -> Action {
            let mut a = self.answers.lock().unwrap();
            if a.is_empty() {
                Action::Close
            } else {
                a.remove(0)
            }
        }
        fn close(&self) {
            *self.closed.lock().unwrap() += 1;
        }
    }

    impl Rec {
        fn events(&self) -> Vec<Event> {
            self.events.lock().unwrap().clone()
        }
        fn lanes(&self, index: usize) -> Vec<(LaneState, String)> {
            self.events()
                .into_iter()
                .filter_map(|e| match e {
                    Event::Lane {
                        index: i,
                        state,
                        meta,
                    } if i == index => Some((state, meta)),
                    _ => None,
                })
                .collect()
        }
        fn statuses(&self) -> Vec<Option<Status>> {
            self.events()
                .into_iter()
                .filter_map(|e| match e {
                    Event::Status(s) => Some(s),
                    _ => None,
                })
                .collect()
        }
        fn finish(&self) -> Option<(Vec<Action>, Option<Duration>)> {
            self.events().into_iter().rev().find_map(|e| match e {
                Event::Finish {
                    actions,
                    close_after,
                } => Some((actions, close_after)),
                _ => None,
            })
        }
    }

    /// `<tmp>/pitwall`(옛 버전)과 `<tmp>/pitwall.update/new`(새 버전).
    fn setup() -> (tempfile::TempDir, PathBuf, PathBuf) {
        let tmp = tempfile::tempdir().unwrap();
        let target = tmp.path().join("pitwall");
        let work = tmp.path().join("pitwall.update");
        fs::create_dir_all(target.join("data")).unwrap();
        fs::write(target.join(APP_EXE), "old").unwrap();
        fs::write(target.join("data").join("app.so"), "old").unwrap();
        fs::create_dir_all(work.join("new")).unwrap();
        fs::write(work.join("new").join(APP_EXE), "new").unwrap();
        (tmp, target, work)
    }

    fn read(p: &Path) -> String {
        fs::read_to_string(p).unwrap()
    }

    fn holder(name: &str, pid: u32) -> Holder {
        Holder {
            name: name.to_owned(),
            pid,
        }
    }

    fn result(work: &Path) -> serde_json::Value {
        serde_json::from_str(&read(&work.join("result.json"))).unwrap()
    }

    #[test]
    fn work_dir_is_sibling() {
        let t = Path::new("a").join("Programs").join("pitwall");
        assert_eq!(
            work_dir(&t).unwrap(),
            Path::new("a").join("Programs").join("pitwall.update")
        );
    }

    #[test]
    fn swaps_launches_new_app_and_reports_each_step() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        let rec = Rec::default();
        assert_eq!(apply(&target, Some("0.3.3"), &mut ops, &rec), Outcome::Ok);
        assert_eq!(read(&target.join(APP_EXE)), "new");
        assert!(!target.join("data").exists(), "옛 파일이 남지 않는다");
        assert!(!work.join("new").exists());
        assert!(!work.join("old").exists());
        let r = result(&work);
        assert_eq!(r["status"], "ok");
        assert_eq!(r["version"], "0.3.3");
        assert_eq!(ops.launched, vec![target.join(APP_EXE)]);
        for i in 0..4 {
            assert_eq!(
                rec.lanes(i),
                vec![
                    (LaneState::Run, String::new()),
                    (LaneState::Done, String::new())
                ],
                "단계 {i}: 하는 중 → 끝남"
            );
        }
        assert_eq!(
            rec.statuses(),
            vec![Some(Status::Updated { to: "0.3.3".into() })]
        );
        assert_eq!(rec.finish(), Some((vec![], Some(CLOSE_AFTER))));
        assert!(
            rec.logs
                .lock()
                .unwrap()
                .iter()
                .any(|l| l.ends_with("result ok"))
        );
    }

    /// 공용 폴더 흉내: 옛 릴리스(앱·서버·hook·LICENSE·data)와 사용자 파일·폴더. 새 버전에는 hook이 없다.
    fn mixed() -> (tempfile::TempDir, PathBuf, PathBuf) {
        let (tmp, target, work) = setup();
        for f in ["pitwall.exe", "pitwall-hook.exe", "LICENSE"] {
            fs::write(target.join(f), "old").unwrap();
        }
        fs::create_dir_all(target.join("tools")).unwrap();
        fs::write(target.join("tools").join("x.exe"), "user").unwrap();
        fs::write(target.join("notes.txt"), "user").unwrap();
        let new = work.join("new");
        fs::create_dir_all(new.join("data")).unwrap();
        fs::write(new.join("data").join("app.so"), "new").unwrap();
        for f in ["pitwall.exe", "LICENSE"] {
            fs::write(new.join(f), "new").unwrap();
        }
        (tmp, target, work)
    }

    /// 릴리스 이름만 바뀌고, 사용자 파일·폴더는 그 자리에 그대로 남는다. 새 버전에 없는 옛 파일은 사라진다.
    fn assert_updated_and_user_files_kept(target: &Path, work: &Path) {
        for f in [APP_EXE, "pitwall.exe", "LICENSE"] {
            assert_eq!(read(&target.join(f)), "new", "{f}");
        }
        assert_eq!(read(&target.join("data").join("app.so")), "new");
        assert!(!target.join("pitwall-hook.exe").exists());
        assert_eq!(read(&target.join("notes.txt")), "user");
        assert_eq!(read(&target.join("tools").join("x.exe")), "user");
        assert!(!work.join("old").exists());
        assert!(!work.join("new").exists());
        assert!(!work.join(MOVING).exists());
    }

    fn assert_old_and_user_files_kept(target: &Path, work: &Path) {
        for f in [APP_EXE, "pitwall.exe", "pitwall-hook.exe", "LICENSE"] {
            assert_eq!(read(&target.join(f)), "old", "{f}");
        }
        assert_eq!(read(&target.join("data").join("app.so")), "old");
        assert_eq!(read(&target.join("notes.txt")), "user");
        assert_eq!(read(&target.join("tools").join("x.exe")), "user");
        assert!(!work.join(MOVING).exists());
        assert_eq!(
            read(&work.join("new").join("data").join("app.so")),
            "new",
            "새 버전은 [다시 시도]를 위해 new에 돌아간다"
        );
    }

    #[test]
    fn update_moves_only_release_names_and_keeps_user_files() {
        let (_tmp, target, work) = mixed();
        let mut ops = FakeOps::new(&work);
        ops.holders = vec![holder("x.exe", 9)];
        assert_eq!(apply(&target, None, &mut ops, &Rec::default()), Outcome::Ok);
        assert_updated_and_user_files_kept(&target, &work);
        assert_eq!(ops.sleeps, 0, "사용자 프로그램은 기다리지 않는다");
    }

    #[test]
    fn rollback_keeps_user_files() {
        let (_tmp, target, work) = mixed();
        let mut ops = FakeOps::new(&work);
        // 앱(마지막)을 넣다가 막힌다: 그 전에 넣은 새 것도 new로 돌아가야 한다.
        ops.stuck_new_app = true;
        assert_eq!(
            apply(&target, None, &mut ops, &Rec::default()),
            Outcome::Swap
        );
        assert_old_and_user_files_kept(&target, &work);
    }

    /// 옛 것을 빼다가(앱만 뺀 뒤) 끊겼으면, 다음 실행이 마저 바꾼다.
    #[test]
    fn resumes_when_interrupted_while_moving_old() {
        let (_tmp, target, work) = mixed();
        fs::create_dir_all(work.join("old")).unwrap();
        fs::rename(target.join(APP_EXE), work.join("old").join(APP_EXE)).unwrap();
        fs::write(work.join(MOVING), "old").unwrap();
        let mut ops = FakeOps::new(&work);
        let rec = Rec::default();
        assert_eq!(apply(&target, Some("0.3.3"), &mut ops, &rec), Outcome::Ok);
        assert_updated_and_user_files_kept(&target, &work);
        assert_eq!(ops.launched, vec![target.join(APP_EXE)]);
        assert!(read(&work.join("apply.log")).contains("resume move-old"));
    }

    /// 새 것을 넣다가(앱은 아직) 끊겼으면, 다음 실행이 마저 넣는다.
    fn interrupted_while_moving_new() -> (tempfile::TempDir, PathBuf, PathBuf) {
        let (tmp, target, work) = mixed();
        let old = work.join("old");
        fs::create_dir_all(&old).unwrap();
        for n in NAMES {
            if target.join(n).exists() {
                fs::rename(target.join(n), old.join(n)).unwrap();
            }
        }
        for n in ["data", "LICENSE"] {
            fs::rename(work.join("new").join(n), target.join(n)).unwrap();
        }
        fs::write(work.join(MOVING), "new").unwrap();
        (tmp, target, work)
    }

    #[test]
    fn resumes_when_interrupted_while_moving_new() {
        let (_tmp, target, work) = interrupted_while_moving_new();
        let mut ops = FakeOps::new(&work);
        assert_eq!(
            apply(&target, Some("0.3.3"), &mut ops, &Rec::default()),
            Outcome::Ok
        );
        assert_updated_and_user_files_kept(&target, &work);
        assert!(read(&work.join("apply.log")).contains("resume move-new"));
    }

    /// 이어서 넣기도 실패하면 넣은 새 것을 빼고 옛 버전을 되돌린다.
    #[test]
    fn resume_rolls_back_when_new_cannot_move() {
        let (_tmp, target, work) = interrupted_while_moving_new();
        let mut ops = FakeOps::new(&work);
        ops.fail_new = u32::MAX;
        assert_eq!(
            apply(&target, None, &mut ops, &Rec::default()),
            Outcome::Swap
        );
        assert_old_and_user_files_kept(&target, &work);
    }

    /// 옛 것을 빼다가 끊겼는데 새 버전이 없으면 되돌린다.
    #[test]
    fn restores_old_when_new_is_gone() {
        let (_tmp, target, work) = mixed();
        fs::create_dir_all(work.join("old")).unwrap();
        fs::rename(target.join(APP_EXE), work.join("old").join(APP_EXE)).unwrap();
        fs::write(work.join(MOVING), "old").unwrap();
        fs::remove_dir_all(work.join("new")).unwrap();
        let mut ops = FakeOps::new(&work);
        assert_eq!(
            apply(&target, None, &mut ops, &Rec::default()),
            Outcome::Swap
        );
        assert_eq!(read(&target.join(APP_EXE)), "old");
        assert_eq!(read(&target.join("notes.txt")), "user");
        assert!(!work.join(MOVING).exists());
    }

    #[test]
    fn waits_for_app_and_server_to_exit_first() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.running_polls = 3;
        let rec = Rec::default();
        assert_eq!(apply(&target, None, &mut ops, &rec), Outcome::Ok);
        assert_eq!(ops.sleeps, 3);
        assert!(read(&work.join("apply.log")).contains("closed waits=3"));
    }

    #[test]
    fn kills_own_exes_left_after_exit_wait() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.stubborn = vec![holder("pitwall.exe", 7), holder("notepad.exe", 9)];
        let rec = Rec::default();
        // notepad는 끄지 않으므로 계속 남는다: 1단계는 pitwall 것만 보고 넘어간다.
        assert_eq!(apply(&target, None, &mut ops, &rec), Outcome::Ok);
        assert_eq!(ops.killed, vec![7], "설치 폴더의 pitwall exe만 끈다");
        let log = read(&work.join("apply.log"));
        assert!(log.contains("killed pitwall.exe pid=7"), "{log}");
        assert!(log.contains("closed after-kill"), "{log}");
    }

    #[test]
    fn does_not_kill_when_pitwall_exits_in_time() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.running_polls = 3;
        assert_eq!(apply(&target, None, &mut ops, &Rec::default()), Outcome::Ok);
        assert!(ops.killed.is_empty());
    }

    #[test]
    fn retries_until_target_is_free_and_shows_waiting() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.fail_first = 3;
        let rec = Rec::default();
        assert_eq!(apply(&target, None, &mut ops, &rec), Outcome::Ok);
        assert_eq!(ops.sleeps, 3);
        assert_eq!(
            rec.lanes(STEP_OLD),
            vec![
                (LaneState::Run, String::new()),
                (LaneState::Wait, "1/61".into()),
                (LaneState::Wait, "2/61".into()),
                (LaneState::Wait, "3/61".into()),
                (LaneState::Done, String::new()),
            ]
        );
        assert_eq!(
            rec.statuses()[..2],
            [Some(Status::Waiting), None],
            "기다리는 중을 보였다가 되면 지운다"
        );
    }

    #[test]
    fn retries_until_new_can_move_in() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.fail_new = 3;
        let rec = Rec::default();
        assert_eq!(apply(&target, None, &mut ops, &rec), Outcome::Ok);
        assert_eq!(
            ops.sleeps, 3,
            "보안 프로그램이 새 exe를 놓을 때까지 기다린다"
        );
        assert_eq!(read(&target.join(APP_EXE)), "new");
        assert_eq!(
            ops.asked_holders,
            vec![vec![target.clone()]],
            "1단계에서만 묻고, 성공하면 쥔 프로세스를 다시 찾지 않는다"
        );
    }

    #[test]
    fn in_use_keeps_target_and_does_not_launch() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.fail_first = u32::MAX;
        ops.holders = vec![holder("pitwall.exe", 7), holder("node.exe", 8)];
        let rec = Rec::default();
        assert_eq!(
            apply(&target, Some("0.3.3"), &mut ops, &rec),
            Outcome::InUse
        );
        assert_eq!(read(&target.join(APP_EXE)), "old", "설치 폴더는 그대로");
        assert_eq!(read(&target.join("data").join("app.so")), "old");
        let r = result(&work);
        assert_eq!(r["status"], "failed");
        assert_eq!(r["reason"], "in_use");
        assert_eq!(r["os_error"], 5);
        assert_eq!(r["holders"], serde_json::json!(["pitwall.exe", "node.exe"]));
        assert!(ops.launched.is_empty(), "옛 앱은 [닫기]를 누를 때 띄운다");
        assert_eq!(
            rec.lanes(STEP_OLD).last(),
            Some(&(LaneState::Fail, "30s".into()))
        );
        assert_eq!(rec.statuses().last(), Some(&Some(Status::NotChanged)));
        assert_eq!(rec.finish(), Some((FAIL_ACTIONS.to_vec(), None)));
    }

    #[test]
    fn rolls_back_when_new_cannot_move_in() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.fail_new = u32::MAX;
        ops.holders = vec![holder("CompanyEDR.exe", 4242)];
        let rec = Rec::default();
        assert_eq!(apply(&target, None, &mut ops, &rec), Outcome::Swap);
        assert_eq!(read(&target.join(APP_EXE)), "old");
        assert_eq!(read(&target.join("data").join("app.so")), "old");
        let r = result(&work);
        assert_eq!(r["reason"], "swap");
        assert_eq!(r["holders"], serde_json::json!(["CompanyEDR.exe"]));
        assert!(r.get("version").is_none());
        assert_eq!(ops.asked_holders.last(), Some(&vec![work.join("new")]));
        assert_eq!(rec.lanes(STEP_NEW).last().unwrap().0, LaneState::Fail);
        assert_eq!(
            rec.statuses().last(),
            Some(&Some(Status::RolledBack {
                from: env!("CARGO_PKG_VERSION").into()
            }))
        );
    }

    /// 되돌리기까지 실패하면 되돌렸다고 하지 않는다. 옛 버전은 작업 폴더에 남고 [다시 시도]가 되돌린다.
    #[test]
    fn failed_rollback_is_reported_and_retry_restores() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.fail_new = u32::MAX;
        ops.fail_restore = true;
        let rec = Rec::default();
        assert_eq!(
            apply(&target, None, &mut ops, &rec),
            Outcome::RollbackFailed
        );
        assert!(!target.join(APP_EXE).exists());
        assert_eq!(read(&work.join("old").join(APP_EXE)), "old");
        assert_eq!(result(&work)["reason"], "rollback_failed");
        assert_eq!(rec.statuses().last(), Some(&Some(Status::NotRestored)));
        assert_eq!(rec.finish(), Some((FAIL_ACTIONS.to_vec(), None)));

        ops.fail_restore = false;
        assert_eq!(apply(&target, None, &mut ops, &rec), Outcome::Swap);
        assert_eq!(read(&target.join(APP_EXE)), "old");
    }

    #[test]
    fn holders_are_capped_and_cleaned() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.fail_first = u32::MAX;
        ops.holders = (0..9)
            .map(|i| holder(&format!("p{i}.exe"), i))
            .chain([holder("bad\nname\"/x", 99)])
            .collect();
        apply(&target, None, &mut ops, &Rec::default());
        let names = result(&work)["holders"].as_array().unwrap().clone();
        assert_eq!(names.len(), MAX_HOLDERS);
        assert!(
            names
                .iter()
                .all(|n| n.as_str().unwrap().chars().all(|c| !c.is_control()))
        );
    }

    #[test]
    fn apply_log_records_each_step_without_paths() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.fail_first = 2;
        ops.fail_new = 1;
        assert_eq!(
            apply(&target, Some("0.3.3"), &mut ops, &Rec::default()),
            Outcome::Ok
        );
        let log = read(&work.join("apply.log"));
        assert!(log.contains("start version=0.3.3"), "{log}");
        assert!(log.contains("move-old retry os_error=5"), "{log}");
        assert!(log.contains("move-old ok tries=3"), "{log}");
        assert!(log.contains("move-new retry os_error=5"), "{log}");
        assert!(log.contains("move-new ok tries=2"), "{log}");
        assert!(log.contains("result ok"), "{log}");
        assert!(
            !log.contains(&*target.to_string_lossy()),
            "경로는 쓰지 않는다"
        );
    }

    #[test]
    fn keeps_log_in_update_log_and_marks_result() {
        let (tmp, target, work) = setup();
        let logs = tmp.path().join("appdata").join("logs");
        let mut ops = FakeOps::new(&work);
        ops.log_dir = Some(logs.clone());
        ops.fail_first = u32::MAX;
        apply(&target, Some("0.3.3"), &mut ops, &Rec::default());
        let kept = read(&logs.join("update.log"));
        assert!(kept.contains("apply: "), "{kept}");
        assert!(kept.contains("move-old gave up os_error=5"), "{kept}");
        assert!(kept.contains("result failed in_use"), "{kept}");
        assert_eq!(
            result(&work)["logged"],
            true,
            "앱 recover가 다시 옮기지 않게"
        );
    }

    #[test]
    fn update_log_rotates() {
        let tmp = tempfile::tempdir().unwrap();
        let p = tmp.path().join("update.log");
        fs::write(&p, "x".repeat(LOG_MAX as usize + 1)).unwrap();
        assert!(append_log(&p, &["new line".into()]));
        assert!(read(&tmp.path().join("update.log.1")).starts_with('x'));
        assert_eq!(read(&p), "apply: new line\n");
    }

    #[test]
    fn drive_closes_after_success() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        let rec = Rec::default();
        assert!(drive(&target, Some("0.3.3"), false, &mut ops, &rec));
        assert_eq!(*rec.closed.lock().unwrap(), 1);
        assert_eq!(ops.launched, vec![target.join(APP_EXE)], "새 앱 한 번");
    }

    #[test]
    fn drive_launches_old_app_on_close_after_failure() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.fail_first = u32::MAX;
        let rec = Rec::default();
        assert!(!drive(&target, None, false, &mut ops, &rec));
        assert_eq!(ops.launched, vec![target.join(APP_EXE)], "[닫기] 뒤 옛 앱");
        assert_eq!(read(&target.join(APP_EXE)), "old");
        assert_eq!(*rec.closed.lock().unwrap(), 1);
    }

    #[test]
    fn drive_retries_from_the_start() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        // 첫 실행은 1단계 61번 모두 실패, [다시 시도] 뒤에는 된다.
        ops.fail_first = 61;
        let rec = Rec::default();
        rec.answers.lock().unwrap().push(Action::Retry);
        assert!(drive(&target, Some("0.3.3"), false, &mut ops, &rec));
        assert!(rec.events().contains(&Event::Reset));
        assert_eq!(read(&target.join(APP_EXE)), "new");
    }

    #[test]
    fn does_nothing_without_staged_app() {
        let (_tmp, target, work) = setup();
        fs::remove_file(work.join("new").join(APP_EXE)).unwrap();
        let mut ops = FakeOps::new(&work);
        assert_eq!(
            apply(&target, None, &mut ops, &Rec::default()),
            Outcome::NothingToDo
        );
        assert_eq!(ops.renames, 0);
        assert_eq!(read(&target.join(APP_EXE)), "old");
    }

    /// 설치 폴더도 옮겨 둔 옛 버전도 없으면(지운 설치) 새 버전을 넣지 않는다.
    #[test]
    fn does_nothing_when_target_is_missing() {
        let (_tmp, target, work) = setup();
        fs::remove_dir_all(&target).unwrap();
        let mut ops = FakeOps::new(&work);
        assert_eq!(
            apply(&target, None, &mut ops, &Rec::default()),
            Outcome::NothingToDo
        );
        assert_eq!(ops.renames, 0);
        assert!(!target.exists());
        assert!(work.join("new").join(APP_EXE).is_file());
        assert!(ops.launched.is_empty());
    }

    #[test]
    fn drops_stale_old_before_swapping() {
        let (_tmp, target, work) = setup();
        fs::create_dir_all(work.join("old")).unwrap();
        fs::write(work.join("old").join("stale"), "x").unwrap();
        let mut ops = FakeOps::new(&work);
        assert_eq!(apply(&target, None, &mut ops, &Rec::default()), Outcome::Ok);
        assert!(!work.join("old").exists());
    }

    /// `mixed`에 새 릴리스만 더한 맨 위 이름(목록 밖)을 둔다.
    fn with_new_name() -> (tempfile::TempDir, PathBuf, PathBuf) {
        let (tmp, target, work) = mixed();
        fs::write(work.join("new").join("sqlite3.dll"), "new").unwrap();
        (tmp, target, work)
    }

    /// 설치 목록이 있는 설치: `LICENSE`는 목록에 없다(사용자 것). 새 버전에는 `LICENSE`가 없고 새 이름이 있다.
    fn with_manifest() -> (tempfile::TempDir, PathBuf, PathBuf) {
        let (tmp, target, work) = with_new_name();
        fs::write(target.join("LICENSE"), "user").unwrap();
        fs::remove_file(work.join("new").join("LICENSE")).unwrap();
        fs::write(
            target.join(release_files::MANIFEST),
            "pitwall_app.exe\npitwall.exe\npitwall-hook.exe\ndata\npitwall-files.txt\n",
        )
        .unwrap();
        (tmp, target, work)
    }

    fn manifest(target: &Path) -> Vec<String> {
        let mut v: Vec<String> = read(&target.join(release_files::MANIFEST))
            .lines()
            .map(str::to_owned)
            .collect();
        v.sort();
        v
    }

    /// 적용하는 exe는 옛 버전이라 새 릴리스가 더한 이름을 모른다. `new`에 든 이름은 다 넣는다.
    #[test]
    fn new_top_level_names_are_moved_in() {
        let (_tmp, target, work) = with_new_name();
        let mut ops = FakeOps::new(&work);
        assert_eq!(apply(&target, None, &mut ops, &Rec::default()), Outcome::Ok);
        assert_updated_and_user_files_kept(&target, &work);
        assert_eq!(read(&target.join("sqlite3.dll")), "new");
        assert_eq!(
            manifest(&target),
            [
                "LICENSE",
                "data",
                "pitwall-files.txt",
                "pitwall.exe",
                "pitwall_app.exe",
                "sqlite3.dll"
            ],
            "넣은 이름으로 설치 목록을 쓴다"
        );
    }

    /// 되돌리면 새로 더한 이름도 `new`로 돌아간다.
    #[test]
    fn rollback_returns_new_top_level_names() {
        let (_tmp, target, work) = with_new_name();
        let mut ops = FakeOps::new(&work);
        ops.stuck_new_app = true;
        assert_eq!(
            apply(&target, None, &mut ops, &Rec::default()),
            Outcome::Swap
        );
        assert_old_and_user_files_kept(&target, &work);
        assert!(!target.join("sqlite3.dll").exists());
        assert_eq!(read(&work.join("new").join("sqlite3.dll")), "new");
    }

    /// 넣을 이름에 pitwall 것이 아닌 파일이 있으면(목록 밖 이름이거나 설치 목록에 없는 릴리스 이름)
    /// 아무것도 옮기지 않고 멈춘다.
    #[test]
    fn user_file_with_an_incoming_name_stops_the_update() {
        let (_tmp, target, work) = with_new_name();
        fs::write(target.join("sqlite3.dll"), "user").unwrap();
        let mut ops = FakeOps::new(&work);
        let rec = Rec::default();
        assert_eq!(apply(&target, None, &mut ops, &rec), Outcome::Conflict);
        assert_eq!(ops.renames, 0);
        assert_eq!(read(&target.join("sqlite3.dll")), "user");
        assert_eq!(read(&target.join(APP_EXE)), "old");
        assert!(!work.join(MOVING).exists());
        assert_eq!(result(&work)["reason"], "conflict");
        assert_eq!(rec.statuses(), vec![Some(Status::NotChanged)]);

        let (_tmp, target, work) = with_manifest();
        fs::write(work.join("new").join("LICENSE"), "new").unwrap();
        let mut ops = FakeOps::new(&work);
        assert_eq!(
            apply(&target, None, &mut ops, &Rec::default()),
            Outcome::Conflict,
            "목록에 없는 LICENSE는 사용자 것"
        );
        assert_eq!(read(&target.join("LICENSE")), "user");
    }

    /// 설치 목록에 없는 이름(사용자 `LICENSE`)은 옮기지 않고, 끝나면 넣은 이름으로 목록을 다시 쓴다.
    #[test]
    fn manifest_limits_what_moves() {
        let (_tmp, target, work) = with_manifest();
        let mut ops = FakeOps::new(&work);
        assert_eq!(apply(&target, None, &mut ops, &Rec::default()), Outcome::Ok);
        assert_eq!(read(&target.join("LICENSE")), "user");
        assert_eq!(read(&target.join(APP_EXE)), "new");
        assert!(!target.join("pitwall-hook.exe").exists());
        assert_eq!(
            manifest(&target),
            [
                "data",
                "pitwall-files.txt",
                "pitwall.exe",
                "pitwall_app.exe",
                "sqlite3.dll"
            ]
        );
    }

    /// 어느 이름 바꾸기 뒤에 프로세스가 죽어도, 다음 실행 뒤 설치는 한 버전이고 사용자 파일은 그대로다.
    /// 다음 실행이 새 앱을 못 넣으면 옛 버전으로 돌아간다. 설치 목록이 있을 때와 없을 때 둘 다.
    #[test]
    fn every_interruption_point_ends_in_one_version() {
        for with_list in [false, true] {
            for stuck in [false, true] {
                for k in 1.. {
                    let (_tmp, target, work) = if with_list {
                        with_manifest()
                    } else {
                        with_new_name()
                    };
                    let mut ops = FakeOps::new(&work);
                    ops.crash_after = Some(k);
                    let crashed = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                        apply(&target, None, &mut ops, &Rec::default())
                    }))
                    .is_err();
                    if !crashed {
                        assert!(k > 8, "이름마다 한 번씩 옮긴다");
                        break;
                    }
                    // 마지막(앱 넣기) 뒤에 끊겼으면 교체는 이미 끝났다.
                    let done = fs::read_to_string(target.join(APP_EXE)).is_ok_and(|s| s == "new");
                    let mut ops = FakeOps::new(&work);
                    ops.stuck_new_app = stuck;
                    let out = apply(&target, None, &mut ops, &Rec::default());
                    let ctx = format!("list={with_list} stuck={stuck} k={k}");
                    if stuck && !done {
                        assert_eq!(out, Outcome::Swap, "{ctx}");
                        assert_eq!(read(&target.join(APP_EXE)), "old", "{ctx}");
                        assert_eq!(read(&target.join("pitwall-hook.exe")), "old", "{ctx}");
                        assert_eq!(read(&target.join("data").join("app.so")), "old", "{ctx}");
                        assert!(!target.join("sqlite3.dll").exists(), "{ctx}");
                        assert!(!work.join(MOVING).exists(), "{ctx}");
                        if with_list {
                            assert!(manifest(&target).contains(&"pitwall-hook.exe".to_owned()));
                        }
                    } else {
                        assert_eq!(out, Outcome::Ok, "{ctx}");
                        assert_eq!(read(&target.join(APP_EXE)), "new", "{ctx}");
                        assert_eq!(read(&target.join("data").join("app.so")), "new", "{ctx}");
                        assert_eq!(read(&target.join("sqlite3.dll")), "new", "{ctx}");
                        assert!(!target.join("pitwall-hook.exe").exists(), "{ctx}");
                        assert!(!work.join(MOVING).exists(), "{ctx}");
                        assert!(
                            manifest(&target).contains(&"sqlite3.dll".to_owned()),
                            "{ctx}"
                        );
                    }
                    let license = if with_list {
                        "user"
                    } else if stuck && !done {
                        "old"
                    } else {
                        "new"
                    };
                    assert_eq!(read(&target.join("LICENSE")), license, "{ctx}");
                    assert_eq!(read(&target.join("notes.txt")), "user", "{ctx}");
                    assert_eq!(read(&target.join("tools").join("x.exe")), "user", "{ctx}");
                }
            }
        }
    }

    /// 이어받기(`--resume`)는 `moving`이 없으면 준비된 새 버전이 있어도 바꾸지 않는다.
    #[test]
    fn resume_does_not_start_a_new_swap() {
        let (_tmp, target, work) = mixed();
        let mut ops = FakeOps::new(&work);
        let out = apply_with(&target, None, true, &mut ops, &Rec::default());
        assert_eq!(out, Outcome::NothingToDo);
        assert_eq!(ops.renames, 0);
        assert_eq!(read(&target.join(APP_EXE)), "old");
    }

    /// 이어받기는 앞 실행이 적어 둔 이름을 그대로 쓴다.
    #[test]
    fn resume_finishes_a_cut_swap() {
        let (_tmp, target, work) = with_new_name();
        let mut ops = FakeOps::new(&work);
        ops.crash_after = Some(3);
        let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            apply(&target, None, &mut ops, &Rec::default())
        }));
        assert!(work.join(MOVING).exists());
        let mut ops = FakeOps::new(&work);
        let out = apply_with(&target, None, true, &mut ops, &Rec::default());
        assert_eq!(out, Outcome::Ok);
        assert_updated_and_user_files_kept(&target, &work);
        assert_eq!(read(&target.join("sqlite3.dll")), "new");
    }

    /// 서버 시작 때 이어받기: 설치본(`pitwall.exe` + `uninstall.ps1`)이고 `moving`이 있을 때만.
    /// 개발 빌드(`target` 조각)는 늘 아니다.
    #[test]
    fn resume_target_only_for_installed_builds_with_a_cut_update() {
        let tmp = tempfile::tempdir().unwrap();
        let inst = tmp.path().join("Programs").join("pitwall");
        let dev = tmp.path().join("wt").join("target").join("debug");
        for d in [&inst, &dev] {
            fs::create_dir_all(d).unwrap();
            fs::write(d.join("pitwall.exe"), "x").unwrap();
            fs::write(d.join("uninstall.ps1"), "x").unwrap();
            let w = work_dir(d).unwrap();
            fs::create_dir_all(&w).unwrap();
        }
        let exe = inst.join("pitwall.exe");
        assert_eq!(resume_target(&exe), None, "moving 없음");
        for d in [&inst, &dev] {
            fs::write(work_dir(d).unwrap().join(MOVING), "old").unwrap();
        }
        assert_eq!(resume_target(&exe), Some(inst.clone()));
        assert_eq!(resume_target(&dev.join("pitwall.exe")), None, "개발 빌드");
        assert_eq!(resume_target(&inst.join("pitwall-hook.exe")), None);
        fs::remove_file(inst.join("uninstall.ps1")).unwrap();
        assert_eq!(
            resume_target(&exe),
            None,
            "uninstall.ps1 없으면 설치본 아님"
        );
    }

    /// 이어받기 명령: 작업 폴더의 `apply.exe`를 `--resume`으로. 없으면 이 exe를 복사해 둔다.
    #[test]
    fn resume_command_uses_apply_exe_in_work_dir() {
        let tmp = tempfile::tempdir().unwrap();
        let inst = tmp.path().join("pitwall");
        let work = work_dir(&inst).unwrap();
        fs::create_dir_all(&work).unwrap();
        let me = tmp.path().join("me.exe");
        fs::write(&me, "me").unwrap();
        let cmd = resume_command(&me, &inst).unwrap();
        assert_eq!(cmd.get_program(), work.join("apply.exe").as_os_str());
        let args: Vec<_> = cmd
            .get_args()
            .map(|a| a.to_string_lossy().into_owned())
            .collect();
        assert_eq!(
            args,
            [
                "update-apply",
                "--target",
                &*inst.to_string_lossy(),
                "--resume"
            ]
        );
        assert_eq!(read(&work.join("apply.exe")), "me");
        fs::write(work.join("apply.exe"), "staged").unwrap();
        resume_command(&me, &inst).unwrap();
        assert_eq!(
            read(&work.join("apply.exe")),
            "staged",
            "있으면 그대로 쓴다"
        );
    }

    /// `moving`을 못 읽으면 `old`로 본다: 옛 버전을 버리지 않고, 새 앱을 못 넣으면 되돌린다.
    #[test]
    fn unreadable_moving_is_treated_as_old() {
        let (_tmp, target, work) = mixed();
        let old = work.join("old");
        fs::create_dir_all(&old).unwrap();
        for n in NAMES {
            if target.join(n).exists() {
                fs::rename(target.join(n), old.join(n)).unwrap();
            }
        }
        fs::write(work.join(MOVING), "").unwrap();
        let mut ops = FakeOps::new(&work);
        ops.stuck_new_app = true;
        assert_eq!(
            apply(&target, None, &mut ops, &Rec::default()),
            Outcome::Swap
        );
        assert_old_and_user_files_kept(&target, &work);
    }

    /// 진행 표시는 다른 이름에 쓴 뒤 바꿔치기한다(쓰다 끊겨 빈 파일이 남지 않게).
    #[test]
    fn phase_is_written_whole() {
        let tmp = tempfile::tempdir().unwrap();
        let extra = vec![APP_EXE.to_owned(), "sqlite3.dll".to_owned()];
        write_phase(tmp.path(), Some(Phase::Old), &extra).unwrap();
        write_phase(tmp.path(), Some(Phase::New), &extra).unwrap();
        assert_eq!(read_phase(tmp.path()), Some((Phase::New, extra)));
        assert_eq!(
            fs::read_dir(tmp.path()).unwrap().count(),
            1,
            "남은 임시 파일 없음"
        );
        write_phase(tmp.path(), None, &[]).unwrap();
        assert_eq!(read_phase(tmp.path()), None);
    }
}
