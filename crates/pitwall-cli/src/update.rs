//! `pitwall update-apply` (DESIGN.md M6.8 "`pitwall update-apply`").
//!
//! 앱이 `<target>.update\new`에 새 버전을 풀어 두고, 설치된 `pitwall.exe`를 `<target>.update\apply.exe`로
//! 복사해 이 명령을 띄운 뒤 끝난다. 여기서는 폴더 이름 바꾸기 두 번으로 교체하고, 실패하면 되돌린다.
//! 작업 폴더는 늘 `<target>.update`이고 다른 경로는 받지 않는다. 표준 라이브러리만 쓴다.

use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::time::Duration;

/// 첫 이름 바꾸기를 다시 해 보는 간격과 전체 시간.
pub const RETRY_EVERY: Duration = Duration::from_millis(500);
pub const RETRY_FOR: Duration = Duration::from_secs(30);

/// 교체 뒤 띄우는 앱.
pub const APP_EXE: &str = "pitwall_app.exe";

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

/// 파일 시스템·시간·프로세스 동작. 테스트는 실패를 흉내 낸다.
pub trait Ops {
    fn rename(&mut self, from: &Path, to: &Path) -> io::Result<()>;
    fn sleep(&mut self, d: Duration);
    fn launch(&mut self, exe: &Path);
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
    let new = work.join("new");
    let old = work.join("old");
    let outcome = if target.is_dir() && new.join(APP_EXE).is_file() {
        // 지난번에 지우지 못한 옛 버전. 설치 폴더가 있으니 버려도 된다.
        if old.exists() {
            let _ = fs::remove_dir_all(&old);
        }
        swap(target, &new, &old, ops)
    } else {
        Outcome::NothingToDo
    };
    if work.is_dir() {
        let _ = fs::write(work.join("result.json"), result_json(outcome, version));
    }
    if outcome == Outcome::Ok {
        let _ = fs::remove_dir_all(&old);
    }
    let app = target.join(APP_EXE);
    if app.is_file() {
        ops.launch(&app);
    }
    outcome
}

fn swap(target: &Path, new: &Path, old: &Path, ops: &mut impl Ops) -> Outcome {
    let tries = (RETRY_FOR.as_millis() / RETRY_EVERY.as_millis()) as u32;
    let mut moved = false;
    for i in 0..=tries {
        if ops.rename(target, old).is_ok() {
            moved = true;
            break;
        }
        if i < tries {
            ops.sleep(RETRY_EVERY);
        }
    }
    if !moved {
        return Outcome::InUse;
    }
    if ops.rename(new, target).is_ok() {
        return Outcome::Ok;
    }
    for _ in 0..10 {
        if ops.rename(old, target).is_ok() {
            break;
        }
        ops.sleep(RETRY_EVERY);
    }
    Outcome::Swap
}

fn result_json(outcome: Outcome, version: Option<&str>) -> String {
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
    serde_json::Value::Object(v).to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 실제 파일 시스템을 쓰되, 정한 횟수만큼 이름 바꾸기를 실패시킨다.
    struct FakeOps {
        fail_first: u32,
        fail_new_to_target: bool,
        renames: u32,
        sleeps: u32,
        launched: Vec<PathBuf>,
        new: PathBuf,
    }

    impl FakeOps {
        fn new(work: &Path) -> Self {
            FakeOps {
                fail_first: 0,
                fail_new_to_target: false,
                renames: 0,
                sleeps: 0,
                launched: Vec::new(),
                new: work.join("new"),
            }
        }
    }

    impl Ops for FakeOps {
        fn rename(&mut self, from: &Path, to: &Path) -> io::Result<()> {
            self.renames += 1;
            if self.renames <= self.fail_first {
                return Err(io::Error::other("in use"));
            }
            if self.fail_new_to_target && from == self.new {
                return Err(io::Error::other("denied"));
            }
            fs::rename(from, to)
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

    #[test]
    fn rolls_back_when_new_cannot_move_in() {
        let (_tmp, target, work) = setup();
        let mut ops = FakeOps::new(&work);
        ops.fail_new_to_target = true;
        assert_eq!(apply(&target, None, &mut ops), Outcome::Swap);
        assert_eq!(read(&target.join(APP_EXE)), "old");
        assert_eq!(read(&target.join("data").join("app.so")), "old");
        let r: serde_json::Value = serde_json::from_str(&read(&work.join("result.json"))).unwrap();
        assert_eq!(r["reason"], "swap");
        assert!(r.get("version").is_none());
        assert_eq!(ops.launched, vec![target.join(APP_EXE)]);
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
