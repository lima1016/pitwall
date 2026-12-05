//! 실행 파일 경로로 프로세스 찾기·끄기 (DESIGN.md M6.10). 업데이트 교체와 제거가 쓴다.
//! 이름만으로 찾으면 다른 설치본의 pitwall까지 잡히므로 실행 파일 전체 경로로 거른다.

use std::path::{Path, PathBuf};

/// 실행 파일이 어떤 폴더 아래에 있는 프로세스 하나.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Holder {
    pub name: String,
    pub pid: u32,
}

/// `exe`가 `root` 폴더 아래(또는 같은 경로)인지. 비교는 `pitwall-core` 경로 유틸을 거친다
/// (대소문자, `/`·`\`, 8.3 짧은 이름). 빈 폴더는 아무것도 품지 않는다.
pub fn is_under(exe: &str, root: &Path) -> bool {
    !root.as_os_str().is_empty() && pitwall_core::paths::is_within(Path::new(exe), root)
}

/// 실행 파일이 `roots` 중 하나 아래에 있는 프로세스. 이 프로세스 자신은 빼고, 모르면 빈 목록.
pub fn running_under(roots: &[PathBuf]) -> Vec<Holder> {
    imp::processes()
        .into_iter()
        .filter(|(pid, _, path)| {
            *pid != std::process::id() && roots.iter().any(|r| is_under(path, r))
        })
        .map(|(pid, name, _)| Holder { name, pid })
        .collect()
}

/// `pid`가 살아 있는 pitwall 서버 프로세스인지 (DESIGN.md 4.2). Windows: 실행 중이고 실행 파일 이름이
/// `pitwall.exe`일 때만. 열 수 없으면(권한 없음) 우리 서버가 아니다: 토큰을 보내지 않는다.
/// Windows 밖은 모르므로 true(예전처럼 접속해 본다).
pub fn is_server_process(pid: u32) -> bool {
    imp::is_server_process(pid)
}

/// 서버 실행 파일 이름. 앱이 띄우는 이름(`app/lib/server/locate.dart`)과 `cargo run` 결과가 같다.
#[cfg(windows)]
const SERVER_EXE: &str = "pitwall.exe";

/// 전체 경로의 파일 이름이 서버 실행 파일인지(대소문자 무시). hook 사본(`pitwall-hook.exe`)은 아니다.
#[cfg(windows)]
fn is_server_image(path: &str) -> bool {
    let Some(name) = Path::new(path).file_name().and_then(|n| n.to_str()) else {
        return false;
    };
    // 테스트 실행 파일(`pitwall-<해시>.exe`)은 자기 자신을 서버로 쓴다.
    let me = cfg!(test)
        .then(std::env::current_exe)
        .and_then(Result::ok)
        .and_then(|p| p.file_name().map(|n| n.to_string_lossy().into_owned()));
    name.eq_ignore_ascii_case(SERVER_EXE) || me.is_some_and(|m| name.eq_ignore_ascii_case(&m))
}

/// 프로세스를 끈다. 실패해도 조용히 넘어간다(이미 끝났을 수 있다).
pub fn kill(pid: u32) -> bool {
    imp::kill(pid)
}

#[cfg(windows)]
mod imp {
    use winsafe::{self as w, co};

    /// (pid, 실행 파일 이름, 전체 경로). 경로를 못 읽는 프로세스(다른 사용자·시스템)는 뺀다.
    pub fn processes() -> Vec<(u32, String, String)> {
        let Ok(mut snap) = w::HPROCESSLIST::CreateToolhelp32Snapshot(co::TH32CS::SNAPPROCESS, None)
        else {
            return Vec::new();
        };
        let entries: Vec<(u32, String)> = snap
            .iter_processes()
            .filter_map(|p| p.ok())
            .map(|p| (p.th32ProcessID, p.szExeFile()))
            .collect();
        entries
            .into_iter()
            .filter_map(|(pid, name)| {
                let h =
                    w::HPROCESS::OpenProcess(co::PROCESS::QUERY_LIMITED_INFORMATION, false, pid)
                        .ok()?;
                let path = h.QueryFullProcessImageName(co::PROCESS_NAME::WIN32).ok()?;
                Some((pid, name, path))
            })
            .collect()
    }

    /// `GetExitCodeProcess`가 돌려주는 "아직 실행 중" 값.
    const STILL_ACTIVE: u32 = 259;

    pub fn is_server_process(pid: u32) -> bool {
        // 없는 pid(0 포함)·권한 없음 모두 열리지 않는다: 우리 서버(같은 사용자)가 아니다.
        let Ok(h) = w::HPROCESS::OpenProcess(co::PROCESS::QUERY_LIMITED_INFORMATION, false, pid)
        else {
            return false;
        };
        // 누군가 핸들을 쥐고 있으면 끝난 프로세스도 열린다. 종료 코드로 가린다.
        h.GetExitCodeProcess().is_ok_and(|c| c == STILL_ACTIVE)
            && h.QueryFullProcessImageName(co::PROCESS_NAME::WIN32)
                .is_ok_and(|p| super::is_server_image(&p))
    }

    pub fn kill(pid: u32) -> bool {
        w::HPROCESS::OpenProcess(co::PROCESS::TERMINATE, false, pid)
            .and_then(|h| h.TerminateProcess(1))
            .is_ok()
    }
}

#[cfg(not(windows))]
mod imp {
    pub fn processes() -> Vec<(u32, String, String)> {
        Vec::new()
    }
    pub fn is_server_process(_pid: u32) -> bool {
        true
    }
    pub fn kill(_pid: u32) -> bool {
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // Windows 경로 규칙(대소문자 무시, `\`)을 보는 테스트라 Windows에서만 돈다.
    #[cfg(windows)]
    #[test]
    fn under_is_case_and_separator_insensitive() {
        let root = Path::new(r"C:\Users\me\AppData\Local\Programs\pitwall");
        assert!(is_under(
            r"c:\users\ME\appdata\local\programs\PITWALL\pitwall.exe",
            root
        ));
        assert!(is_under(
            "C:/Users/me/AppData/Local/Programs/pitwall/data/x.exe",
            root
        ));
        assert!(
            !is_under(
                r"C:\Users\me\AppData\Local\Programs\pitwall2\pitwall.exe",
                root
            ),
            "이름이 겹치는 옆 폴더"
        );
        assert!(
            !is_under(r"C:\git\pitwall\target\debug\pitwall.exe", root),
            "다른 설치본"
        );
        assert!(!is_under(r"C:\x.exe", Path::new("")));
    }

    #[test]
    fn this_process_counts_as_the_server() {
        assert!(is_server_process(std::process::id()));
    }

    /// 살아 있어도 실행 파일 이름이 pitwall 서버가 아니면(pid 재사용) 아니다.
    #[cfg(windows)]
    #[test]
    fn other_live_process_is_not_the_server() {
        let mut child = std::process::Command::new("ping")
            .args(["-n", "5", "127.0.0.1"])
            .stdout(std::process::Stdio::null())
            .spawn()
            .unwrap();
        let ours = is_server_process(child.id());
        let _ = child.kill();
        let _ = child.wait();
        assert!(!ours);
    }

    /// 열 수 없는(권한 없음) 프로세스는 우리 서버가 아니다. pid 4는 System.
    #[cfg(windows)]
    #[test]
    fn unopenable_process_is_not_the_server() {
        assert!(!is_server_process(4));
    }

    #[cfg(windows)]
    #[test]
    fn server_image_is_pitwall_exe_only() {
        assert!(is_server_image(
            r"C:\Users\me\AppData\Local\Programs\pitwall\PITWALL.EXE"
        ));
        assert!(is_server_image(r"C:\git\pitwall\target\debug\pitwall.exe"));
        assert!(!is_server_image(
            r"C:\Users\me\.pitwall\bin\pitwall-hook.exe"
        ));
        assert!(!is_server_image(r"C:\x\notpitwall.exe"));
        assert!(!is_server_image(r"C:\x\pitwall.exe.old"));
        assert!(!is_server_image(""));
    }

    /// 끝난 프로세스(핸들이 아직 열려 있어도)와 없는 pid는 죽은 것으로 본다.
    #[cfg(windows)]
    #[test]
    fn exited_or_missing_process_is_dead() {
        let mut child = std::process::Command::new("cmd")
            .args(["/c", "exit 0"])
            .spawn()
            .unwrap();
        let pid = child.id();
        child.wait().unwrap();
        // `child`가 아직 핸들을 쥐고 있다.
        assert!(!is_server_process(pid));
        drop(child);
        assert!(!is_server_process(0));
    }

    #[test]
    fn running_under_skips_self() {
        let me = std::env::current_exe().unwrap();
        let dir = me.parent().unwrap().to_path_buf();
        assert!(
            running_under(&[dir])
                .iter()
                .all(|h| h.pid != std::process::id())
        );
    }
}
