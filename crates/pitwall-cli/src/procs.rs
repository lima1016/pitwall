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

/// 실행 파일이 `dir` 바로 안에 있는 프로세스(하위 폴더 제외). 이 프로세스 자신은 빼고, 모르면 빈 목록.
pub fn running_in(dir: &Path) -> Vec<Holder> {
    imp::processes()
        .into_iter()
        .filter(|(pid, _, path)| {
            *pid != std::process::id()
                && Path::new(path).parent().is_some_and(|p| {
                    is_under(&p.to_string_lossy(), dir) && is_under(&dir.to_string_lossy(), p)
                })
        })
        .map(|(pid, name, _)| Holder { name, pid })
        .collect()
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

    /// 설치 폴더 바로 안의 프로세스만. 하위 폴더·다른 폴더의 같은 이름은 빼낸다(진짜 프로세스).
    #[cfg(windows)]
    #[test]
    fn running_in_is_only_the_folder_itself() {
        let tmp = tempfile::tempdir().unwrap();
        let dest = tmp.path().join("Downloads");
        let spawn = |exe: PathBuf| {
            std::fs::create_dir_all(exe.parent().unwrap()).unwrap();
            std::fs::copy(r"C:\Windows\System32\PING.EXE", &exe).unwrap();
            std::process::Command::new(&exe)
                .args(["-n", "30", "127.0.0.1"])
                .stdout(std::process::Stdio::null())
                .spawn()
                .unwrap()
        };
        let mut kids = [
            spawn(dest.join("pitwall.exe")),
            spawn(dest.join("sub").join("pitwall.exe")),
            spawn(tmp.path().join("other").join("pitwall.exe")),
        ];
        let found = running_in(&dest);
        let pids: Vec<u32> = found.iter().map(|h| h.pid).collect();
        for k in &mut kids {
            let _ = k.kill();
            let _ = k.wait();
        }
        assert_eq!(pids, vec![kids[0].id()]);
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
