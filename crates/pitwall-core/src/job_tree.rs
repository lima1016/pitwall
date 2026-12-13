//! owned 세션 프로세스 트리 (Windows Job Object, DESIGN.md 4.5).
//! 띄운 프로세스를 Job에 넣어 두고, 중지할 때 Job 안의 프로세스 중 창이 없는 것만 끝낸다.
//! 브라우저·편집기처럼 화면에 창이 있는 프로세스(와 그 자식)는 남긴다.

use std::collections::{HashMap, HashSet};

use winsafe::{self as w, co};

/// 세션 프로세스를 담을 새 Job Object. `KILL_ON_JOB_CLOSE`는 두지 않는다: 핸들을 닫아도(스스로 끝남,
/// 서버 종료) 아무것도 끝내지 않는다. `BREAKAWAY_OK`를 둔다: 없으면 런타임(Node/libuv, Bun)이나 그 자식이
/// `CREATE_BREAKAWAY_FROM_JOB`으로 프로세스를 만들 때 `CreateProcess`가 ACCESS_DENIED로 실패한다.
/// 두면 그 프로세스만 Job 밖으로 나간다(중지 때 끝내지 않는다).
pub(crate) fn new_job() -> Option<win32job::Job> {
    let mut info = win32job::ExtendedLimitInfo::new();
    info.limit_breakaway_ok();
    win32job::Job::create_with_limit_info(&info).ok()
}

/// 띄운 프로세스를 [`new_job`]에 넣는다. 그 아래 프로세스는 자기 콘솔로 따로 떠도(MCP 서버, 배경 셸)
/// 같은 Job에 든다. 띄운 뒤에 넣으므로 그 사이(첫 자식을 만들기 전)에 만든 자식은 빠질 수 있다.
/// 넣지 못하면(바깥 Job이 막는 등) None: 직접 자식만 죽인다.
pub(crate) fn job_for(child: &dyn portable_pty::Child) -> Option<win32job::Job> {
    let handle = child.as_raw_handle()?;
    let job = new_job()?;
    job.assign_process(handle as isize).ok()?;
    Some(job)
}

/// 중지할 때 한 번 찍어 두는 화면·프로세스 상태. 세션이 여럿이어도 한 번만 만든다.
pub(crate) struct Desktop {
    /// 보이는 최상위 창을 가진 프로세스 id.
    pub(crate) windowed: HashSet<u32>,
    /// 프로세스 id → 부모 id. 못 읽으면 빈 표(창 있는 프로세스의 자식도 창이 없으면 끝난다).
    pub(crate) parent: HashMap<u32, u32>,
}

impl Desktop {
    pub(crate) fn now() -> Self {
        Desktop {
            windowed: windowed_pids(),
            parent: parents(),
        }
    }
}

/// 보이는 최상위 창을 가진 프로세스 id.
fn windowed_pids() -> HashSet<u32> {
    let mut pids = HashSet::new();
    let _ = w::EnumWindows(|hwnd: w::HWND| {
        if hwnd.IsWindowVisible() {
            pids.insert(hwnd.GetWindowThreadProcessId().1);
        }
        true
    });
    pids
}

/// 프로세스 id → 부모 id.
pub(crate) fn parents() -> HashMap<u32, u32> {
    let mut map = HashMap::new();
    if let Ok(mut list) = w::HPROCESSLIST::CreateToolhelp32Snapshot(co::TH32CS::SNAPPROCESS, None) {
        for entry in list.iter_processes().map_while(Result::ok) {
            map.insert(entry.th32ProcessID, entry.th32ParentProcessID);
        }
    }
    map
}

/// Job 안의 프로세스 중 끝낼 것. 직접 자식(`direct`, 따로 끝낸다)과, 창이 있는 프로세스와
/// Job 안에서 그 자손인 것(브라우저의 렌더러 등)은 뺀다. 부모를 따라가는 것은 Job 안에서만, Job 크기만큼만
/// (pid 재사용으로 고리가 생겨도 끝난다).
pub(crate) fn to_end(
    job: &[u32],
    direct: Option<u32>,
    parent: &HashMap<u32, u32>,
    windowed: &dyn Fn(u32) -> bool,
) -> Vec<u32> {
    let members: HashSet<u32> = job.iter().copied().collect();
    let keep = |pid: u32| {
        let mut cur = pid;
        for _ in 0..members.len() {
            if Some(cur) == direct {
                return false;
            }
            if windowed(cur) {
                return true;
            }
            match parent.get(&cur) {
                Some(&up) if members.contains(&up) => cur = up,
                _ => return false,
            }
        }
        false
    };
    job.iter()
        .copied()
        .filter(|&pid| Some(pid) != direct && !keep(pid))
        .collect()
}

/// Job 안에서 창이 없는 프로세스를 끝낸다(직접 자식은 빼고).
/// 목록을 읽은 뒤 끝내기 전 사이에 끝난 pid가 다른 프로세스에 다시 쓰일 수 있지만, 그 틈은 아주 짧다.
pub(crate) fn end_windowless(job: &win32job::Job, direct: Option<u32>, desk: &Desktop) {
    let Ok(pids) = job.query_process_id_list() else {
        return;
    };
    let pids: Vec<u32> = pids
        .into_iter()
        .filter_map(|p| u32::try_from(p).ok())
        .collect();
    let windowed = |pid| desk.windowed.contains(&pid);
    for pid in to_end(&pids, direct, &desk.parent, &windowed) {
        if let Ok(process) = w::HPROCESS::OpenProcess(co::PROCESS::TERMINATE, false, pid) {
            let _ = process.TerminateProcess(1);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    use std::io::Write;
    use std::os::windows::io::AsRawHandle;
    use std::os::windows::process::CommandExt;
    use std::process::Stdio;

    fn tree(pairs: &[(u32, u32)]) -> HashMap<u32, u32> {
        pairs.iter().copied().collect()
    }

    // 별도 테스트 프로세스에만 주는 경로다. 실제 세션이나 바탕 화면의 프로세스는 건드리지 않는다.
    const PROBE_DIR: &str = "PITWALL_TEST_JOB_PROBE_DIR";

    #[test]
    fn abrupt_exit_helper() {
        let Some(dir) = std::env::var_os(PROBE_DIR).map(std::path::PathBuf::from) else {
            return;
        };
        let job = new_job().unwrap();
        let mut child = crate::process::command(std::env::current_exe().unwrap())
            .args(["--exact", "job_tree::tests::short_lived_child"])
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .unwrap();
        job.assign_process(child.as_raw_handle() as isize).unwrap();
        writeln!(child.stdin.as_mut().unwrap(), "ready").unwrap();
        // 소멸자와 명시적인 세션 중지를 거치지 않는다. 부모가 끝나면 자식의 표준 입력도 닫힌다.
        std::fs::write(dir.join("assigned"), b"ok").unwrap();
        std::process::exit(17);
    }

    #[test]
    fn short_lived_child() {
        let Some(dir) = std::env::var_os(PROBE_DIR).map(std::path::PathBuf::from) else {
            return;
        };
        let mut ready = String::new();
        std::io::stdin().read_line(&mut ready).unwrap();
        assert_eq!(ready.trim(), "ready");
        std::io::stdin().read_line(&mut ready).unwrap();
        std::thread::sleep(std::time::Duration::from_millis(100));
        std::fs::write(dir.join("survived"), b"ok").unwrap();
    }

    #[test]
    fn closing_session_job_on_abrupt_exit_preserves_child() {
        let dir = tempfile::tempdir().unwrap();
        let result = crate::process::command(std::env::current_exe().unwrap())
            .args(["--exact", "job_tree::tests::abrupt_exit_helper"])
            .env(PROBE_DIR, dir.path())
            .status()
            .unwrap();
        assert_eq!(result.code(), Some(17));
        assert!(dir.path().join("assigned").exists());
        let start = std::time::Instant::now();
        while !dir.path().join("survived").exists() {
            assert!(start.elapsed() < std::time::Duration::from_secs(10));
            std::thread::sleep(std::time::Duration::from_millis(50));
        }
    }

    const HELPER_ENV: &str = "PITWALL_TEST_BREAKAWAY_HELPER";
    const CREATE_BREAKAWAY_FROM_JOB: u32 = 0x0100_0000;
    /// [`breakaway_helper`]의 결과: 띄우기 성공 0, 실패 3.
    const SPAWN_FAILED: i32 = 3;

    /// 다른 테스트가 띄우는 도우미. 환경 변수가 없으면 아무것도 하지 않는다.
    /// stdin 한 줄을 기다린 뒤(그동안 Job에 넣는다) `CREATE_BREAKAWAY_FROM_JOB`으로 자식을 띄운다.
    #[test]
    fn breakaway_helper() {
        if std::env::var_os(HELPER_ENV).is_none() {
            return;
        }
        let mut line = String::new();
        let _ = std::io::stdin().read_line(&mut line);
        let spawned = crate::process::command("cmd")
            .args(["/c", "exit", "0"])
            .creation_flags(crate::process::CREATE_NO_WINDOW | CREATE_BREAKAWAY_FROM_JOB)
            .status()
            .is_ok();
        std::process::exit(if spawned { 0 } else { SPAWN_FAILED });
    }

    /// 이 테스트 실행 파일로 [`breakaway_helper`]를 띄워 `job`에 넣고(없으면 그대로) 결과 코드를 돌려준다.
    fn run_helper(job: Option<&win32job::Job>) -> i32 {
        let mut child = crate::process::command(std::env::current_exe().unwrap())
            .args([
                "--exact",
                "job_tree::tests::breakaway_helper",
                "--test-threads=1",
            ])
            .env(HELPER_ENV, "1")
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .unwrap();
        if let Some(job) = job {
            job.assign_process(child.as_raw_handle() as isize).unwrap();
            let pids = job.query_process_id_list().unwrap();
            assert!(
                pids.contains(&(child.id() as usize)),
                "도우미가 Job에 들어가야 한다"
            );
        }
        writeln!(child.stdin.take().unwrap()).unwrap();
        child.wait().unwrap().code().unwrap()
    }

    /// 세션 Job 안에서도 `CREATE_BREAKAWAY_FROM_JOB`으로 띄우기가 실패하지 않는다(런타임이 쓸 수 있다).
    /// `cargo test`는 테스트를 breakaway를 막는 cargo 자신의 Job 안에서 돌려 중첩 Job 전체가 막힌다.
    /// 그때는 띄우기를 비교할 수 없어 Job 한도에 `BREAKAWAY_OK`(0x800)가 있는지만 본다.
    /// 테스트 실행 파일을 cargo 밖에서 바로 돌리면 실제 띄우기까지 확인한다.
    #[test]
    fn breakaway_spawn_works_inside_session_job() {
        let job = new_job().unwrap();
        if run_helper(None) != 0 {
            let info = format!("{:?}", job.query_extended_limit_info().unwrap());
            assert!(
                info.contains("LimitFlags: JOB_OBJECT_LIMIT(2048)"),
                "{info}"
            );
            return;
        }
        assert_eq!(run_helper(Some(&job)), 0);
    }

    /// 대조: `BREAKAWAY_OK`가 없는 Job이면 같은 띄우기가 실패한다(위 테스트가 뭔가를 확인한다는 증거).
    #[test]
    fn breakaway_spawn_fails_without_breakaway_ok() {
        let job = win32job::Job::create().unwrap();
        assert_eq!(run_helper(Some(&job)), SPAWN_FAILED);
    }

    /// claude(10) 아래: MCP 서버(11), 숨김 ping(12), 브라우저(20, 창)와 그 렌더러(21), 렌더러 아래(22).
    #[test]
    fn windowless_processes_end_and_windowed_trees_stay() {
        let parent = tree(&[(10, 1), (11, 10), (12, 11), (20, 10), (21, 20), (22, 21)]);
        let job = [10, 11, 12, 20, 21, 22];
        let got = to_end(&job, Some(10), &parent, &|pid| pid == 20);
        assert_eq!(got, [11, 12]);
    }

    /// 창 있는 프로세스를 띄운 셸이 먼저 끝났어도(부모가 Job 밖·없음) 창 있는 프로세스와 그 자식은 남고,
    /// 다른 고아는 끝난다.
    #[test]
    fn orphans_are_judged_by_their_own_window() {
        let parent = tree(&[(30, 999), (31, 30), (40, 998)]);
        let got = to_end(&[30, 31, 40], Some(10), &parent, &|pid| pid == 30);
        assert_eq!(got, [40]);
    }

    /// 직접 자식은 창이 있어도 여기서 끝내지 않고(따로 끝낸다) 그 창이 자손을 지키지도 않는다.
    #[test]
    fn direct_child_is_excluded_and_does_not_protect() {
        let parent = tree(&[(11, 10)]);
        let got = to_end(&[10, 11], Some(10), &parent, &|pid| pid == 10);
        assert_eq!(got, [11]);
    }

    /// pid 재사용으로 부모 고리가 생겨도 끝난다.
    #[test]
    fn parent_cycle_terminates() {
        let parent = tree(&[(50, 51), (51, 50)]);
        let got = to_end(&[50, 51], None, &parent, &|_| false);
        assert_eq!(got, [50, 51]);
    }
}
