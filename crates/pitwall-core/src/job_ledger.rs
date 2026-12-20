//! 서버가 죽은 뒤 남은 세션 프로세스 정리 (DESIGN.md 4.5 "종료", 5장 `jobs.json`). Windows만.
//! 세션 Job에는 `KILL_ON_JOB_CLOSE`가 없어 서버가 죽으면 창 없는 손자(MCP 서버, dev 서버)가 계속 남는다.
//! 이름 붙인 Job은 unsafe 없이 만들 수 없어, 살아 있는 세션 Job 안의 프로세스를 `[pid, 시작 시각]`으로
//! 적어 두고 다음 서버 시작 때 시작 시각이 같은 것만 끝낸다(pid가 다른 프로세스에 다시 쓰였으면 건드리지 않는다).

use std::collections::{BTreeSet, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::Duration;

use uuid::Uuid;
use winsafe::{self as w, co};

/// pitwall 홈 안의 파일 이름.
pub const FILE: &str = "jobs.json";
/// 세션 Job 안 프로세스를 읽는 간격. 두 번 연달아 보인(이만큼 넘게 산) 프로세스만 적는다:
/// 잠깐 뜨는 Bash 명령마다 파일을 쓰지 않는다.
pub(crate) const TICK: Duration = Duration::from_secs(20);
/// 이보다 오래된 목록은 끝내지 않고 지우기만 한다: 서버 없이 지낸 동안 사용자가 그 프로세스를 계속 썼을 수 있다.
const STALE: Duration = Duration::from_secs(24 * 60 * 60);
/// 목록이 그대로여도 이만큼마다 다시 쓴다: [`STALE`]은 파일 수정 시각으로 보므로,
/// 쓰지 않으면 오래 켜 둔 세션의 목록이 서버가 죽은 직후에도 오래된 것으로 보인다.
const REFRESH: Duration = Duration::from_secs(60 * 60);

/// 프로세스 id와 시작 시각(FILETIME, 100ns).
pub(crate) type Proc = (u32, u64);

/// 살아 있는 세션 Job 안 프로세스 목록 파일. 바뀌었을 때만 쓰고 비면 지운다.
pub(crate) struct Ledger {
    path: PathBuf,
    state: Mutex<State>,
}

#[derive(Default)]
struct State {
    /// 지난번에 본 세션별 프로세스.
    seen: HashMap<Uuid, HashSet<Proc>>,
    /// 두 번 연달아 보인 세션별 프로세스(파일에 적는 것).
    kept: HashMap<Uuid, HashSet<Proc>>,
    /// 파일에 적힌 것. None이면 모름(처음): 다음 쓰기는 비교 없이 쓰거나 지운다.
    written: Option<BTreeSet<Proc>>,
    /// 마지막으로 파일을 쓴 때([`REFRESH`]).
    written_at: Option<std::time::Instant>,
    /// 끝나서 뺀 세션. 그 전에 읽어 둔 목록이 늦게 와도 되살리지 않는다(tag는 다시 쓰이지 않는다).
    forgotten: HashSet<Uuid>,
    /// 정상 종료로 비웠다. 그 뒤 오는 목록은 버린다.
    closed: bool,
}

impl Ledger {
    pub(crate) fn new(path: PathBuf) -> Self {
        Ledger {
            path,
            state: Mutex::default(),
        }
    }

    /// 지금 살아 있는 세션별 Job 안 프로세스. 여기 없는 세션은 잊는다.
    pub(crate) fn observe(&self, now: HashMap<Uuid, HashSet<Proc>>) {
        let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        if st.closed {
            return;
        }
        let mut now = now;
        now.retain(|tag, _| !st.forgotten.contains(tag));
        let mut kept = HashMap::new();
        for (tag, procs) in &now {
            let before = st.seen.get(tag);
            let both: HashSet<Proc> = procs
                .iter()
                .filter(|p| before.is_some_and(|b| b.contains(p)))
                .copied()
                .collect();
            kept.insert(*tag, both);
        }
        st.seen = now;
        st.kept = kept;
        self.flush(&mut st);
    }

    /// 세션이 끝났거나 중지했다: 그 세션 것을 뺀다.
    pub(crate) fn forget(&self, tag: Uuid) {
        let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        st.seen.remove(&tag);
        st.kept.remove(&tag);
        st.forgotten.insert(tag);
        self.flush(&mut st);
    }

    /// 서버 정상 종료: 모두 빼고 파일을 지운다.
    pub(crate) fn clear(&self) {
        let mut st = self.state.lock().unwrap_or_else(|e| e.into_inner());
        st.seen.clear();
        st.kept.clear();
        st.closed = true;
        self.flush(&mut st);
    }

    fn flush(&self, st: &mut State) {
        let all: BTreeSet<Proc> = st.kept.values().flatten().copied().collect();
        let fresh = st.written_at.is_some_and(|at| at.elapsed() < REFRESH);
        if st.written.as_ref() == Some(&all) && (all.is_empty() || fresh) {
            return;
        }
        let done = if all.is_empty() {
            match std::fs::remove_file(&self.path) {
                Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e),
                _ => Ok(()),
            }
        } else {
            let list: Vec<Proc> = all.iter().copied().collect();
            serde_json::to_vec(&list)
                .map_err(std::io::Error::other)
                .and_then(|bytes| crate::atomic_file::write_replace(&self.path, &bytes))
        };
        // 못 쓰면 다음에 다시 쓴다. 경로는 로그에 남기지 않는다.
        match done {
            Ok(()) => {
                st.written = Some(all);
                st.written_at = Some(std::time::Instant::now());
            }
            Err(e) => tracing::debug!(kind = ?e.kind(), "jobs.json write failed"),
        }
    }
}

/// 지난 서버가 남긴 목록을 읽고 파일(과 끊긴 쓰기의 임시 파일)을 지운다.
/// 없거나 깨졌거나 [`STALE`]보다 오래됐으면 빈 목록.
pub fn take(path: &Path) -> Vec<Proc> {
    crate::atomic_file::remove_leftover_temps(path);
    let Ok(bytes) = std::fs::read(path) else {
        return Vec::new();
    };
    let stale = std::fs::metadata(path)
        .and_then(|m| m.modified())
        .is_ok_and(|m| m.elapsed().is_ok_and(|age| age > STALE));
    // 못 지워도 새 서버의 첫 쓰기가 덮거나 지운다([`State::written`]이 None).
    if let Err(e) = std::fs::remove_file(path) {
        tracing::debug!(kind = ?e.kind(), "jobs.json remove failed");
    }
    if stale {
        return Vec::new();
    }
    serde_json::from_slice(&bytes).unwrap_or_default()
}

/// [`take`]한 목록에서 아직 같은 프로세스(시작 시각이 같음)이고 창이 없는 것을 끝낸다. 끝낸 수를 돌려준다.
/// 창 있는 프로세스와 목록 안에서 그 자손은 남긴다(중지와 같은 정책, [`crate::job_tree::to_end`]).
pub fn end_leftovers(procs: &[Proc]) -> usize {
    let mut alive = HashMap::new();
    for &(pid, born) in procs {
        let access = co::PROCESS::TERMINATE | co::PROCESS::QUERY_LIMITED_INFORMATION;
        let Ok(process) = w::HPROCESS::OpenProcess(access, false, pid) else {
            continue;
        };
        let same = process.GetProcessTimes().is_ok_and(|(created, ..)| {
            ((created.dwHighDateTime as u64) << 32 | created.dwLowDateTime as u64) == born
        });
        if same {
            alive.insert(pid, process);
        }
    }
    if alive.is_empty() {
        return 0;
    }
    let desk = crate::job_tree::Desktop::now();
    end_with(&alive, &desk)
}

/// 같은 프로세스로 확인한 핸들 중 끝낼 것을 끝낸다. 확인한 핸들로 끝내므로 그 사이 pid가 다시 쓰여도 안전하다.
fn end_with(
    alive: &HashMap<u32, w::guard::CloseHandleGuard<w::HPROCESS>>,
    desk: &crate::job_tree::Desktop,
) -> usize {
    let pids: Vec<u32> = alive.keys().copied().collect();
    let windowed = |pid| desk.windowed.contains(&pid);
    let mut ended = 0;
    for pid in crate::job_tree::to_end(&pids, None, &desk.parent, &windowed) {
        if alive[&pid].TerminateProcess(1).is_ok() {
            ended += 1;
        }
    }
    ended
}

#[cfg(test)]
mod tests {
    use super::*;

    use std::process::{Child, Stdio};
    use std::time::Instant;

    fn set(procs: &[Proc]) -> HashSet<Proc> {
        procs.iter().copied().collect()
    }

    fn read(path: &Path) -> Option<Vec<Proc>> {
        Some(serde_json::from_slice(&std::fs::read(path).ok()?).unwrap())
    }

    /// 두 번 연달아 보인 것만 적고, 세션을 잊으면 빼고, 비면 파일을 지운다.
    #[test]
    fn ledger_keeps_procs_seen_twice_and_deletes_empty_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(FILE);
        let ledger = Ledger::new(path.clone());
        let (a, b) = (Uuid::new_v4(), Uuid::new_v4());

        ledger.observe([(a, set(&[(10, 1), (11, 2)]))].into());
        assert!(!path.exists(), "한 번 본 것은 적지 않는다");

        ledger.observe([(a, set(&[(10, 1), (12, 3)])), (b, set(&[(20, 4)]))].into());
        assert_eq!(read(&path).unwrap(), [(10, 1)]);

        ledger.observe([(a, set(&[(10, 1), (12, 3)])), (b, set(&[(20, 4)]))].into());
        assert_eq!(read(&path).unwrap(), [(10, 1), (12, 3), (20, 4)]);

        ledger.forget(a);
        assert_eq!(read(&path).unwrap(), [(20, 4)]);

        ledger.forget(b);
        assert!(!path.exists(), "비면 지운다");
    }

    /// 목록이 그대로여도 [`REFRESH`]마다 다시 써서, 오래 켜 둔 세션의 목록이 [`STALE`]로 버려지지 않는다.
    #[test]
    fn unchanged_list_is_rewritten_so_it_never_looks_stale() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(FILE);
        let ledger = Ledger::new(path.clone());
        let a = Uuid::new_v4();
        ledger.observe([(a, set(&[(10, 1)]))].into());
        ledger.observe([(a, set(&[(10, 1)]))].into());
        let old = std::time::SystemTime::now() - STALE - Duration::from_secs(60);
        let set_old = || {
            std::fs::File::options()
                .write(true)
                .open(&path)
                .unwrap()
                .set_modified(old)
                .unwrap();
        };
        set_old();
        // 마지막 쓰기가 막 지났으면 다시 쓰지 않는다.
        ledger.observe([(a, set(&[(10, 1)]))].into());
        assert_eq!(std::fs::metadata(&path).unwrap().modified().unwrap(), old);
        // REFRESH가 지났으면 같은 목록이어도 다시 쓴다.
        ledger.state.lock().unwrap().written_at = Some(Instant::now() - REFRESH);
        ledger.observe([(a, set(&[(10, 1)]))].into());
        assert!(std::fs::metadata(&path).unwrap().modified().unwrap() > old);
        assert_eq!(take(&path), [(10, 1)]);
    }

    /// 정상 종료는 모두 빼고 파일을 지운다.
    #[test]
    fn clear_deletes_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(FILE);
        let ledger = Ledger::new(path.clone());
        let a = Uuid::new_v4();
        ledger.observe([(a, set(&[(10, 1)]))].into());
        ledger.observe([(a, set(&[(10, 1)]))].into());
        assert!(path.exists());
        ledger.clear();
        assert!(!path.exists());
    }

    /// 깨졌거나 없으면 빈 목록, 읽은 파일은 지운다. 다른 홈의 파일은 건드리지 않는다.
    #[test]
    fn take_reads_once_and_garbled_is_empty() {
        let dir = tempfile::tempdir().unwrap();
        let other = tempfile::tempdir().unwrap();
        let path = dir.path().join(FILE);
        let other_path = other.path().join(FILE);
        std::fs::write(&other_path, "[[7,8]]").unwrap();

        assert!(take(&path).is_empty());
        std::fs::write(&path, "[[1,2],[3,4]]").unwrap();
        assert_eq!(take(&path), [(1, 2), (3, 4)]);
        assert!(!path.exists());
        std::fs::write(&path, "{not json").unwrap();
        assert!(take(&path).is_empty());
        assert!(!path.exists());
        assert!(other_path.exists(), "다른 홈의 파일");
    }

    /// 읽어 둔 목록이 세션을 뺀(또는 정상 종료로 비운) 뒤에 늦게 와도 되살리지 않는다.
    #[test]
    fn late_snapshot_does_not_resurrect_forgotten_sessions() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(FILE);
        let ledger = Ledger::new(path.clone());
        let (a, b) = (Uuid::new_v4(), Uuid::new_v4());
        let snapshot = || -> HashMap<Uuid, HashSet<Proc>> {
            [(a, set(&[(10, 1)])), (b, set(&[(20, 2)]))].into()
        };
        ledger.observe(snapshot());
        ledger.observe(snapshot());
        assert_eq!(read(&path).unwrap(), [(10, 1), (20, 2)]);

        let late = snapshot();
        ledger.forget(a);
        ledger.observe(late);
        ledger.observe(snapshot());
        assert_eq!(read(&path).unwrap(), [(20, 2)]);

        let late = snapshot();
        ledger.clear();
        ledger.observe(late);
        ledger.observe(snapshot());
        assert!(!path.exists());
    }

    /// 지우지 못하고 남은 지난 목록은 새 목록의 첫 쓰기가 덮거나 지운다.
    #[test]
    fn first_flush_replaces_a_stale_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(FILE);
        std::fs::write(&path, "[[1,2]]").unwrap();
        let ledger = Ledger::new(path.clone());
        ledger.observe([(Uuid::new_v4(), set(&[(10, 1)]))].into());
        assert!(!path.exists());
    }

    fn age(path: &Path, by: Duration) {
        let file = std::fs::File::options().write(true).open(path).unwrap();
        file.set_modified(std::time::SystemTime::now() - by)
            .unwrap();
    }

    /// 하루 넘은 목록은 끝내지 않고 지우기만 하고, 끊긴 쓰기의 오래된 임시 파일도 지운다.
    #[test]
    fn take_skips_old_lists_and_removes_temp_files() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(FILE);
        let temp = dir.path().join(format!("{FILE}.123-4.tmp"));
        std::fs::write(&temp, "[[").unwrap();
        age(&temp, Duration::from_secs(120));
        std::fs::write(&path, "[[1,2]]").unwrap();
        age(&path, STALE + Duration::from_secs(60));

        assert!(take(&path).is_empty());
        assert!(!path.exists());
        assert!(!temp.exists());

        std::fs::write(&path, "[[1,2]]").unwrap();
        age(&path, STALE - Duration::from_secs(60));
        assert_eq!(take(&path), [(1, 2)]);
    }

    /// 창 없는 ping. 이 테스트가 띄운 프로세스만 다룬다.
    fn ping() -> Child {
        crate::process::command("ping")
            .args(["-n", "60", "127.0.0.1"])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .unwrap()
    }

    fn born(child: &Child) -> u64 {
        crate::process::birth_time(child.id()).unwrap()
    }

    fn ends_soon(child: &mut Child) -> bool {
        let start = Instant::now();
        while start.elapsed() < Duration::from_secs(10) {
            if child.try_wait().unwrap().is_some() {
                return true;
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        false
    }

    /// 서버가 죽은 뒤(Job 핸들 없음) 남은 창 없는 프로세스를 끝낸다.
    /// 시작 시각이 다르면(pid가 다시 쓰임) 건드리지 않고, 이미 끝난 것은 조용히 넘어간다.
    #[test]
    fn leftovers_end_only_same_windowless_processes() {
        let mut target = ping();
        let mut other = ping();
        let mut gone = ping();
        let gone_entry = (gone.id(), born(&gone));
        gone.kill().unwrap();
        gone.wait().unwrap();

        let procs = [
            (target.id(), born(&target)),
            (other.id(), born(&other) + 1),
            gone_entry,
        ];
        let ended = end_leftovers(&procs);

        assert!(ends_soon(&mut target), "남은 프로세스가 살아 있다");
        let other_alive = other.try_wait().unwrap().is_none();
        let _ = other.kill();
        let _ = other.wait();
        assert!(other_alive, "시작 시각이 다른 프로세스를 끝냈다");
        assert_eq!(ended, 1);
    }

    /// 창 있는 프로세스는 남긴다. CI에는 데스크톱이 없어 창 판정을 바꿔 끼운다.
    #[test]
    fn leftovers_keep_windowed_processes() {
        let mut windowed = ping();
        let mut plain = ping();
        let access = co::PROCESS::TERMINATE | co::PROCESS::QUERY_LIMITED_INFORMATION;
        let alive: HashMap<_, _> = [windowed.id(), plain.id()]
            .into_iter()
            .map(|pid| (pid, w::HPROCESS::OpenProcess(access, false, pid).unwrap()))
            .collect();
        let desk = crate::job_tree::Desktop {
            windowed: [windowed.id()].into(),
            parent: crate::job_tree::parents(),
        };

        assert_eq!(end_with(&alive, &desk), 1);
        assert!(ends_soon(&mut plain));
        let survived = windowed.try_wait().unwrap().is_none();
        let _ = windowed.kill();
        let _ = windowed.wait();
        assert!(survived, "창 있는 프로세스까지 끝냈다");
    }
}
