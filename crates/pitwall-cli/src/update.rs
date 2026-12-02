//! `pitwall update-apply` (DESIGN.md M6.8 "`pitwall update-apply`").
//!
//! 앱이 `<target>.update\new`에 새 버전을 풀어 두고, 설치된 `pitwall.exe`를 `<target>.update\apply.exe`로
//! 복사해 이 명령을 띄운 뒤 끝난다. 여기서는 폴더 이름 바꾸기 두 번으로 교체하고, 실패하면 되돌린다.
//! 작업 폴더는 늘 `<target>.update`이고 다른 경로는 받지 않는다.
//! 단계마다 `apply.log`에 한 줄을 남기고, 끝내 못 바꾸면 OS 오류 번호와 아직 떠 있는 pitwall 프로세스를 적는다.
//! 기록에는 경로·프롬프트·토큰을 넣지 않는다. 표준 라이브러리만 쓴다.

use std::fs;
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;

/// 이름 바꾸기를 다시 해 보는 간격과 전체 시간 (1·2단계 같다).
pub const RETRY_EVERY: Duration = Duration::from_millis(500);
pub const RETRY_FOR: Duration = Duration::from_secs(30);

/// 교체 뒤 띄우는 앱.
pub const APP_EXE: &str = "pitwall_app.exe";

/// `result.json`·기록에 남기는 쥔 프로세스 수.
pub const MAX_HOLDERS: usize = 5;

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
    /// 교체할 것이 없다(작업 폴더에 새 버전이 없거나 설치 폴더가 없다).
    NothingToDo,
}

impl Outcome {
    fn reason(self) -> Option<&'static str> {
        match self {
            Outcome::Ok => None,
            Outcome::InUse => Some("in_use"),
            Outcome::Swap => Some("swap"),
            Outcome::NothingToDo => Some("nothing"),
        }
    }
}

/// 파일을 쥔 프로세스 하나.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Holder {
    pub name: String,
    pub pid: u32,
}

/// 파일 시스템·시간·프로세스 동작. 테스트는 실패를 흉내 낸다.
pub trait Ops {
    fn rename(&mut self, from: &Path, to: &Path) -> io::Result<()>;
    fn sleep(&mut self, d: Duration);
    fn launch(&mut self, exe: &Path);
    /// 교체가 막혔을 때 `roots`를 쥐었을 만한 프로세스. 모르면 빈 목록.
    fn holders(&mut self, roots: &[PathBuf]) -> Vec<Holder>;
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

    fn holders(&mut self, _roots: &[PathBuf]) -> Vec<Holder> {
        PROCESS_NAMES
            .iter()
            .flat_map(|name| running(name))
            .collect()
    }
}

/// 실패했을 때 아직 떠 있는지 보는 pitwall 프로세스 이름.
const PROCESS_NAMES: [&str; 2] = [APP_EXE, "pitwall.exe"];

/// `tasklist`로 이름이 [image]인 프로세스를 찾는다(창 없이). 못 하면 빈 목록.
fn running(image: &str) -> Vec<Holder> {
    let mut cmd = std::process::Command::new("tasklist");
    cmd.args(["/fo", "csv", "/nh", "/fi", &format!("imagename eq {image}")]);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        // CREATE_NO_WINDOW: 콘솔 없이 떠 있는 이 명령에서 창이 번쩍이지 않게.
        cmd.creation_flags(0x0800_0000);
    }
    match cmd.output() {
        Ok(out) => parse_tasklist(&String::from_utf8_lossy(&out.stdout)),
        Err(_) => Vec::new(),
    }
}

/// `tasklist /fo csv /nh` 출력(`"이름","pid",...`)을 읽는다. 맞는 프로세스가 없다는 안내 줄은 버린다.
fn parse_tasklist(text: &str) -> Vec<Holder> {
    text.lines()
        .filter_map(|line| {
            let mut cols = line.split("\",\"");
            let name = cols.next()?.trim().trim_start_matches('"');
            let pid = cols.next()?.trim_end_matches('"').parse().ok()?;
            Some(Holder {
                name: name.to_owned(),
                pid,
            })
        })
        .collect()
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

/// `apply.log`. 쓰기에 실패해도 교체는 계속한다.
struct Log {
    file: Option<fs::File>,
}

impl Log {
    fn open(work: &Path) -> Self {
        let file = fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(work.join("apply.log"))
            .ok();
        Log { file }
    }

    fn line(&mut self, text: &str) {
        if let Some(f) = &mut self.file {
            let at = chrono::Utc::now().format("%Y-%m-%dT%H:%M:%S%.3fZ");
            let _ = writeln!(f, "{at} {text}");
        }
    }
}

/// 실패 정보: 마지막 OS 오류 번호와 쥔 프로세스.
#[derive(Default)]
struct Failure {
    os_error: Option<i32>,
    holders: Vec<Holder>,
}

/// 명령 진입점. 성공이면 0.
pub fn run(target: &Path, version: Option<&str>) -> std::process::ExitCode {
    match apply(target, version, &mut SystemOps) {
        Outcome::Ok => std::process::ExitCode::SUCCESS,
        _ => std::process::ExitCode::FAILURE,
    }
}

/// 교체하고 `result.json`을 남긴 뒤 설치 폴더의 앱을 띄운다.
pub fn apply(target: &Path, version: Option<&str>, ops: &mut impl Ops) -> Outcome {
    let Some(work) = work_dir(target) else {
        return Outcome::NothingToDo;
    };
    let mut log = Log::open(&work);
    log.line(&format!("start version={}", version.unwrap_or("-")));
    let new = work.join("new");
    let old = work.join("old");
    let mut failure = Failure::default();
    let outcome = if target.is_dir() && new.join(APP_EXE).is_file() {
        // 지난번에 지우지 못한 옛 버전. 설치 폴더가 있으니 버려도 된다.
        if old.exists() {
            let _ = fs::remove_dir_all(&old);
        }
        swap(target, &new, &old, ops, &mut log, &mut failure)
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
    if work.is_dir() {
        let _ = fs::write(
            work.join("result.json"),
            result_json(outcome, version, &failure),
        );
    }
    if outcome == Outcome::Ok {
        let _ = fs::remove_dir_all(&old);
    }
    let app = target.join(APP_EXE);
    if app.is_file() {
        log.line("launch app");
        ops.launch(&app);
    }
    outcome
}

/// `from` → `to`를 [`RETRY_FOR`] 동안 [`RETRY_EVERY`]마다 해 본다. 성공하면 true.
/// 첫 실패와 결과를 `step` 이름으로 기록하고, 마지막 OS 오류를 `failure`에 남긴다.
fn rename_with_retry(
    from: &Path,
    to: &Path,
    step: &str,
    ops: &mut impl Ops,
    log: &mut Log,
    failure: &mut Failure,
) -> bool {
    let tries = (RETRY_FOR.as_millis() / RETRY_EVERY.as_millis()) as u32;
    for i in 0..=tries {
        match ops.rename(from, to) {
            Ok(()) => {
                log.line(&format!("{step} ok tries={}", i + 1));
                return true;
            }
            Err(e) => {
                failure.os_error = e.raw_os_error();
                if i == 0 {
                    log.line(&format!(
                        "{step} retry os_error={}",
                        os_error_text(failure.os_error)
                    ));
                }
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
    log: &mut Log,
    failure: &mut Failure,
) -> Outcome {
    if !rename_with_retry(target, old, "move-old", ops, log, failure) {
        failure.holders = ops.holders(&[target.to_path_buf()]);
        return Outcome::InUse;
    }
    if rename_with_retry(new, target, "move-new", ops, log, failure) {
        return Outcome::Ok;
    }
    failure.holders = ops.holders(&[new.to_path_buf()]);
    for _ in 0..10 {
        if ops.rename(old, target).is_ok() {
            log.line("rollback ok");
            return Outcome::Swap;
        }
        ops.sleep(RETRY_EVERY);
    }
    log.line("rollback failed");
    Outcome::Swap
}

fn result_json(outcome: Outcome, version: Option<&str>, failure: &Failure) -> String {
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
    serde_json::Value::Object(v).to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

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
        holders: Vec<Holder>,
        asked_holders: Vec<Vec<PathBuf>>,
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
                holders: Vec::new(),
                asked_holders: Vec::new(),
            }
        }
    }

    impl Ops for FakeOps {
        fn rename(&mut self, from: &Path, to: &Path) -> io::Result<()> {
            self.renames += 1;
            if self.renames <= self.fail_first {
                // ERROR_SHARING_VIOLATION
                return Err(io::Error::from_raw_os_error(32));
            }
            if from == self.new {
                self.new_tries += 1;
                if self.new_tries <= self.fail_new {
                    // ERROR_ACCESS_DENIED
                    return Err(io::Error::from_raw_os_error(5));
                }
            }
            fs::rename(from, to)
        }
        fn holders(&mut self, roots: &[PathBuf]) -> Vec<Holder> {
            self.asked_holders.push(roots.to_vec());
            self.holders.clone()
        }
        fn sleep(&mut self, _d: Duration) {
            self.sleeps += 1;
        }
        fn launch(&mut self, exe: &Path) {
            self.launched.push(exe.to_path_buf());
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

    #[test]
    fn parses_tasklist_csv_and_skips_info_line() {
        let out = "\"pitwall_app.exe\",\"1234\",\"Console\",\"1\",\"80,120 K\"\r\n\
                   \"pitwall.exe\",\"56\",\"Console\",\"1\",\"9,000 K\"\r\n";
        assert_eq!(
            parse_tasklist(out),
            vec![holder("pitwall_app.exe", 1234), holder("pitwall.exe", 56)]
        );
        assert!(
            parse_tasklist("INFO: No tasks are running which match the specified criteria.\r\n")
                .is_empty()
        );
        assert!(parse_tasklist("").is_empty());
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
    fn swaps_and_launches_new_app() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        assert_eq!(apply(&target, Some("0.2.3"), &mut ops), Outcome::Ok);
        assert_eq!(read(&target.join(APP_EXE)), "new");
        assert!(!target.join("data").exists(), "옛 파일이 남지 않는다");
        assert!(!work.join("new").exists());
        assert!(!work.join("old").exists());
        let r: serde_json::Value = serde_json::from_str(&read(&work.join("result.json"))).unwrap();
        assert_eq!(r["status"], "ok");
        assert_eq!(r["version"], "0.2.3");
        assert_eq!(ops.launched, vec![target.join(APP_EXE)]);
    }

    #[test]
    fn retries_until_target_is_free() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.fail_first = 3;
        assert_eq!(apply(&target, None, &mut ops), Outcome::Ok);
        assert_eq!(ops.sleeps, 3);
        assert_eq!(read(&target.join(APP_EXE)), "new");
    }

    #[test]
    fn gives_up_when_target_stays_in_use() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.fail_first = u32::MAX;
        assert_eq!(apply(&target, Some("0.2.3"), &mut ops), Outcome::InUse);
        assert_eq!(read(&target.join(APP_EXE)), "old", "설치 폴더는 그대로");
        assert_eq!(read(&target.join("data").join("app.so")), "old");
        let r: serde_json::Value = serde_json::from_str(&read(&work.join("result.json"))).unwrap();
        assert_eq!(r["status"], "failed");
        assert_eq!(r["reason"], "in_use");
        assert_eq!(
            ops.launched,
            vec![target.join(APP_EXE)],
            "옛 앱을 다시 띄운다"
        );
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
    fn retries_until_new_can_move_in() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.fail_new = 3;
        assert_eq!(apply(&target, None, &mut ops), Outcome::Ok);
        assert_eq!(
            ops.sleeps, 3,
            "보안 프로그램이 새 exe를 놓을 때까지 기다린다"
        );
        assert_eq!(read(&target.join(APP_EXE)), "new");
        assert!(
            ops.asked_holders.is_empty(),
            "성공하면 쥔 프로세스를 찾지 않는다"
        );
    }

    #[test]
    fn rolls_back_when_new_cannot_move_in() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.fail_new = u32::MAX;
        ops.holders = vec![holder("CompanyEDR.exe", 4242)];
        assert_eq!(apply(&target, None, &mut ops), Outcome::Swap);
        assert_eq!(read(&target.join(APP_EXE)), "old");
        assert_eq!(read(&target.join("data").join("app.so")), "old");
        let r = result(&work);
        assert_eq!(r["reason"], "swap");
        assert_eq!(r["os_error"], 5);
        assert_eq!(r["holders"], serde_json::json!(["CompanyEDR.exe"]));
        assert!(r.get("version").is_none());
        assert_eq!(ops.asked_holders, vec![vec![work.join("new")]]);
        assert_eq!(ops.launched, vec![target.join(APP_EXE)]);
    }

    #[test]
    fn in_use_records_holders_and_os_error() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.fail_first = u32::MAX;
        ops.holders = vec![holder("pitwall.exe", 7), holder("node.exe", 8)];
        assert_eq!(apply(&target, Some("0.3.3"), &mut ops), Outcome::InUse);
        let r = result(&work);
        assert_eq!(r["os_error"], 32);
        assert_eq!(r["holders"], serde_json::json!(["pitwall.exe", "node.exe"]));
        assert_eq!(ops.asked_holders, vec![vec![target.clone()]]);
    }

    #[test]
    fn holders_are_capped_and_cleaned() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.fail_first = u32::MAX;
        ops.holders = (0..9)
            .map(|i| holder(&format!("p{i}.exe"), i))
            .chain([holder(
                "bad
name\"/x",
                99,
            )])
            .collect();
        apply(&target, None, &mut ops);
        let names = result(&work)["holders"].as_array().unwrap().clone();
        assert_eq!(names.len(), MAX_HOLDERS);
        assert!(
            names
                .iter()
                .all(|n| n.as_str().unwrap().chars().all(|c| !c.is_control()))
        );
    }

    #[test]
    fn apply_log_records_each_step() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.fail_first = 2;
        ops.fail_new = 1;
        assert_eq!(apply(&target, Some("0.3.3"), &mut ops), Outcome::Ok);
        let log = read(&work.join("apply.log"));
        assert!(log.contains("start version=0.3.3"), "{log}");
        assert!(log.contains("move-old retry os_error=32"), "{log}");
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
    fn apply_log_records_failure_with_holders() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.fail_first = u32::MAX;
        ops.holders = vec![holder("pitwall.exe", 7)];
        apply(&target, None, &mut ops);
        let log = read(&work.join("apply.log"));
        assert!(log.contains("move-old gave up os_error=32"), "{log}");
        assert!(log.contains("holder pitwall.exe pid=7"), "{log}");
        assert!(log.contains("result failed in_use"), "{log}");
    }

    #[test]
    fn does_nothing_without_staged_app() {
        let (_tmp, target, work) = setup();
        fs::remove_file(work.join("new").join(APP_EXE)).unwrap();
        let mut ops = FakeOps::new(&work);
        assert_eq!(apply(&target, None, &mut ops), Outcome::NothingToDo);
        assert_eq!(ops.renames, 0);
        assert_eq!(read(&target.join(APP_EXE)), "old");
    }

    #[test]
    fn does_nothing_when_target_is_missing() {
        let (_tmp, target, work) = setup();
        fs::rename(&target, work.join("old")).unwrap();
        let mut ops = FakeOps::new(&work);
        assert_eq!(apply(&target, None, &mut ops), Outcome::NothingToDo);
        assert_eq!(ops.renames, 0);
        assert!(
            work.join("old").join(APP_EXE).is_file(),
            "옛 버전을 지우지 않는다"
        );
        assert!(ops.launched.is_empty());
    }

    #[test]
    fn drops_stale_old_before_swapping() {
        let (_tmp, target, work) = setup();
        fs::create_dir_all(work.join("old")).unwrap();
        fs::write(work.join("old").join("stale"), "x").unwrap();
        let mut ops = FakeOps::new(&work);
        assert_eq!(apply(&target, None, &mut ops), Outcome::Ok);
        assert!(!work.join("old").exists());
    }
}
