//! `pitwall update-apply` (DESIGN.md M6.10 "진행 창").
//!
//! 앱이 `<target>.update\new`에 새 버전을 풀어 두고, 설치된 `pitwall.exe`를 `<target>.update\apply.exe`로
//! 복사해 이 명령을 띄운 뒤 끝난다. 여기서는 폴더 이름 바꾸기 두 번으로 교체하고, 실패하면 되돌린다.
//! 작업 폴더는 늘 `<target>.update`이고 다른 경로는 받지 않는다.
//! 진행 창에 단계마다 알리고, `apply.log`와 `%APPDATA%\pitwall\logs\update.log`에 한 줄씩 남긴다.
//! 기록에는 경로·프롬프트·토큰을 넣지 않는다.

use crate::progress::model::{Action, Event, FAIL_ACTIONS, LaneState, Report, Status};
use crate::progress::text::{Job, Lang};
use crate::progress::{self, Control};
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

/// 성공한 뒤 창을 닫기까지.
pub const CLOSE_AFTER: Duration = Duration::from_millis(1500);

/// 교체 뒤 띄우는 앱.
pub const APP_EXE: &str = "pitwall_app.exe";

/// `result.json`·기록에 남기는 쥔 프로세스 수.
pub const MAX_HOLDERS: usize = 5;

/// update.log 상한. 넘으면 `.1` 하나로 돌린다.
const LOG_MAX: u64 = 256 * 1024;

/// 단계 번호 (진행 창 막대).
const STEP_CLOSE: usize = 0;
const STEP_OLD: usize = 1;
const STEP_NEW: usize = 2;
const STEP_LAUNCH: usize = 3;

/// `<target>.update`. 이름이 없는 경로(루트 등)면 None.
pub fn work_dir(target: &Path) -> Option<PathBuf> {
    let mut name = target.file_name()?.to_os_string();
    name.push(".update");
    Some(target.with_file_name(name))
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
}

impl Outcome {
    fn reason(self) -> Option<&'static str> {
        match self {
            Outcome::Ok => None,
            Outcome::InUse => Some("in_use"),
            Outcome::Swap => Some("swap"),
            Outcome::RollbackFailed => Some("rollback_failed"),
            Outcome::NothingToDo => Some("nothing"),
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
        let at = chrono::Utc::now().format("%Y-%m-%dT%H:%M:%S%.3fZ");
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
pub fn run(target: &Path, version: Option<&str>, lang: Option<&str>) -> std::process::ExitCode {
    let lang = lang.and_then(Lang::parse).unwrap_or_else(default_lang);
    let job = Job::Update {
        from: env!("CARGO_PKG_VERSION").to_owned(),
        to: version.unwrap_or("-").to_owned(),
    };
    let target = target.to_path_buf();
    let version = version.map(str::to_owned);
    let ok = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
    let ok2 = ok.clone();
    progress::run(&job, lang, move |ctl| {
        let done = drive(&target, version.as_deref(), &mut SystemOps, ctl);
        ok2.store(done, std::sync::atomic::Ordering::SeqCst);
    });
    if ok.load(std::sync::atomic::Ordering::SeqCst) {
        std::process::ExitCode::SUCCESS
    } else {
        std::process::ExitCode::FAILURE
    }
}

fn default_lang() -> Lang {
    progress::app_settings_file()
        .map(|p| Lang::from_app_settings(&p, progress::system_is_korean()))
        .unwrap_or(Lang::En)
}

/// 교체를 하고, 실패하면 [다시 시도]·[닫기]를 기다린다. 성공하면 true.
pub fn drive(target: &Path, version: Option<&str>, ops: &mut impl Ops, ctl: &dyn Control) -> bool {
    loop {
        if apply(target, version, ops, ctl) == Outcome::Ok {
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
pub fn apply(
    target: &Path,
    version: Option<&str>,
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

    let outcome = if target.is_dir() && new.join(APP_EXE).is_file() {
        wait_for_exit(target, ops, report, &mut log);
        // 지난번에 지우지 못한 옛 버전. 설치 폴더가 있으니 버려도 된다.
        if old.exists() {
            let _ = fs::remove_dir_all(&old);
        }
        swap(target, &new, &old, ops, report, &mut log, &mut failure)
    } else if !target.exists() && old.join(APP_EXE).is_file() {
        // 앞 실행이 옛 버전을 옮긴 뒤 끊겼다. 새 버전이 있으면 마저 넣고, 없으면 되돌린다.
        lane(report, STEP_CLOSE, LaneState::Done, "");
        lane(report, STEP_OLD, LaneState::Done, "");
        if new.join(APP_EXE).is_file() {
            log.line("resume move-new");
            put_new(target, &new, &old, ops, report, &mut log, &mut failure)
        } else {
            log.line("resume rollback");
            roll_back(target, &old, ops, &mut log)
        }
    } else {
        Outcome::NothingToDo
    };

    for h in failure.holders.iter().take(MAX_HOLDERS) {
        log.line(&format!("holder {} pid={}", clean_name(&h.name), h.pid));
    }
    match outcome.reason() {
        None => log.line("result ok"),
        Some(r) => log.line(&format!("result failed {r}")),
    }
    if outcome == Outcome::Ok {
        let _ = fs::remove_dir_all(&old);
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
        Outcome::NothingToDo => {
            report.send(Event::Status(Some(Status::NotChanged)));
            report.send(Event::Finish {
                actions: FAIL_ACTIONS.to_vec(),
                close_after: None,
            });
        }
    }
    outcome
}

/// 1단계 "pitwall 끄기": 실행 파일이 `<target>` 아래인 프로세스(끝나 가는 앱, 서버)가 사라지기를
/// [`EXIT_WAIT`]까지 기다린다. 끄지는 않는다.
fn wait_for_exit(target: &Path, ops: &mut impl Ops, report: &dyn Report, log: &mut Log<'_>) {
    lane(report, STEP_CLOSE, LaneState::Run, "");
    let tries = (EXIT_WAIT.as_millis() / EXIT_POLL.as_millis()) as u32;
    let roots = [target.to_path_buf()];
    for i in 0..=tries {
        let left = ops.holders(&roots);
        if left.is_empty() {
            log.line(&format!("closed waits={i}"));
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

/// `from` → `to`를 [`RETRY_FOR`] 동안 [`RETRY_EVERY`]마다 해 본다. 성공하면 true.
/// 막히면 진행 창에 기다리는 중(`n/61`)을 보이고, 첫 실패와 결과를 `step` 이름으로 기록한다.
#[allow(clippy::too_many_arguments)]
fn rename_with_retry(
    from: &Path,
    to: &Path,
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
        match ops.rename(from, to) {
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

fn swap(
    target: &Path,
    new: &Path,
    old: &Path,
    ops: &mut impl Ops,
    report: &dyn Report,
    log: &mut Log<'_>,
    failure: &mut Failure,
) -> Outcome {
    if !rename_with_retry(target, old, STEP_OLD, "move-old", ops, report, log, failure) {
        failure.holders = ops.holders(&[target.to_path_buf()]);
        return Outcome::InUse;
    }
    put_new(target, new, old, ops, report, log, failure)
}

/// 2단계: 새 버전을 설치 폴더 자리에 넣는다. 안 되면 옛 버전을 되돌린다.
fn put_new(
    target: &Path,
    new: &Path,
    old: &Path,
    ops: &mut impl Ops,
    report: &dyn Report,
    log: &mut Log<'_>,
    failure: &mut Failure,
) -> Outcome {
    if rename_with_retry(new, target, STEP_NEW, "move-new", ops, report, log, failure) {
        return Outcome::Ok;
    }
    failure.holders = ops.holders(&[new.to_path_buf()]);
    roll_back(target, old, ops, log)
}

/// 옛 버전을 설치 폴더 자리로 되돌린다. 실패해도 `old`는 남아 [다시 시도]나 다음 실행이 다시 해 본다.
fn roll_back(target: &Path, old: &Path, ops: &mut impl Ops, log: &mut Log<'_>) -> Outcome {
    for _ in 0..10 {
        if ops.rename(old, target).is_ok() {
            log.line("rollback ok");
            return Outcome::Swap;
        }
        ops.sleep(RETRY_EVERY);
    }
    log.line("rollback failed");
    Outcome::RollbackFailed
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
        holders: Vec<Holder>,
        /// 1단계에서 이 횟수만큼 "아직 떠 있음"을 돌려준다.
        running_polls: u32,
        asked_holders: Vec<Vec<PathBuf>>,
        log_dir: Option<PathBuf>,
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
                holders: Vec::new(),
                running_polls: 0,
                asked_holders: Vec::new(),
                log_dir: None,
            }
        }
    }

    impl Ops for FakeOps {
        fn rename(&mut self, from: &Path, to: &Path) -> io::Result<()> {
            self.renames += 1;
            if self.renames <= self.fail_first {
                return Err(io::Error::from_raw_os_error(5));
            }
            if from == self.new {
                self.new_tries += 1;
                if self.new_tries <= self.fail_new {
                    return Err(io::Error::from_raw_os_error(5));
                }
            }
            if self.fail_restore && from.ends_with("old") {
                return Err(io::Error::from_raw_os_error(5));
            }
            fs::rename(from, to)
        }
        fn sleep(&mut self, _d: Duration) {
            self.sleeps += 1;
        }
        fn launch(&mut self, exe: &Path) {
            self.launched.push(exe.to_path_buf());
        }
        fn holders(&mut self, roots: &[PathBuf]) -> Vec<Holder> {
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

    /// 앞 실행이 옛 버전을 옮긴 뒤 끊겨 설치 폴더가 없으면, 다음 실행이 새 버전을 마저 넣는다.
    #[test]
    fn resumes_when_interrupted_after_moving_old() {
        let (_tmp, target, work) = setup();
        fs::rename(&target, work.join("old")).unwrap();
        let mut ops = FakeOps::new(&work);
        let rec = Rec::default();
        assert_eq!(apply(&target, Some("0.3.3"), &mut ops, &rec), Outcome::Ok);
        assert_eq!(read(&target.join(APP_EXE)), "new");
        assert!(!work.join("new").exists());
        assert!(!work.join("old").exists());
        assert_eq!(ops.launched, vec![target.join(APP_EXE)]);
        assert!(read(&work.join("apply.log")).contains("resume"));
    }

    /// 이어서 넣기도 실패하면 옛 버전을 되돌려 놓는다.
    #[test]
    fn resume_rolls_back_when_new_cannot_move() {
        let (_tmp, target, work) = setup();
        fs::rename(&target, work.join("old")).unwrap();
        let mut ops = FakeOps::new(&work);
        ops.fail_new = u32::MAX;
        let rec = Rec::default();
        assert_eq!(apply(&target, None, &mut ops, &rec), Outcome::Swap);
        assert_eq!(read(&target.join(APP_EXE)), "old");
        assert!(!work.join("old").exists());
    }

    /// 새 버전도 설치 폴더도 없고 옛 버전만 남았으면 되돌린다.
    #[test]
    fn restores_old_when_only_old_is_left() {
        let (_tmp, target, work) = setup();
        fs::remove_dir_all(work.join("new")).unwrap();
        fs::rename(&target, work.join("old")).unwrap();
        let mut ops = FakeOps::new(&work);
        let rec = Rec::default();
        assert_eq!(apply(&target, None, &mut ops, &rec), Outcome::Swap);
        assert_eq!(read(&target.join(APP_EXE)), "old");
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
        assert!(!target.exists());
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
        assert!(drive(&target, Some("0.3.3"), &mut ops, &rec));
        assert_eq!(*rec.closed.lock().unwrap(), 1);
        assert_eq!(ops.launched, vec![target.join(APP_EXE)], "새 앱 한 번");
    }

    #[test]
    fn drive_launches_old_app_on_close_after_failure() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.fail_first = u32::MAX;
        let rec = Rec::default();
        assert!(!drive(&target, None, &mut ops, &rec));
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
        assert!(drive(&target, Some("0.3.3"), &mut ops, &rec));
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
}
