//! `runtime.json`의 pid가 pitwall 서버인지 (DESIGN.md 4.2). hook·statusline이 토큰을 보내기 전에 본다.

/// `pid`가 살아 있는 pitwall 서버 프로세스인지. Windows: 실행 중이고 실행 파일 이름이
/// `pitwall.exe`일 때만. 열 수 없으면(권한 없음) 우리 서버가 아니다: 토큰을 보내지 않는다.
/// macOS: `ps`가 보여 주는 실행 파일 이름이 `pitwall`일 때만(못 읽으면 아니다).
/// 그 밖의 OS는 모르므로 true(예전처럼 접속해 본다).
pub fn is_server_process(pid: u32) -> bool {
    imp::is_server_process(pid)
}

/// 서버 실행 파일 이름. 앱이 띄우는 이름(`app/lib/server/locate.dart`)과 `cargo run` 결과가 같다.
#[cfg(any(windows, target_os = "macos"))]
const SERVER_EXE: &str = if cfg!(windows) {
    "pitwall.exe"
} else {
    "pitwall"
};

/// 전체 경로의 파일 이름이 서버 실행 파일인지(대소문자 무시). hook 사본(`pitwall-hook.exe`)은 아니다.
#[cfg(any(windows, target_os = "macos"))]
fn is_server_image(path: &str) -> bool {
    let Some(name) = std::path::Path::new(path)
        .file_name()
        .and_then(|n| n.to_str())
    else {
        return false;
    };
    // 테스트 실행 파일(`pitwall_hook-<해시>.exe`)은 자기 자신을 서버로 쓴다.
    let me = cfg!(test)
        .then(std::env::current_exe)
        .and_then(Result::ok)
        .and_then(|p| p.file_name().map(|n| n.to_string_lossy().into_owned()));
    name.eq_ignore_ascii_case(SERVER_EXE) || me.is_some_and(|m| name.eq_ignore_ascii_case(&m))
}

#[cfg(windows)]
mod imp {
    use winsafe::{self as w, co};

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
}

#[cfg(target_os = "macos")]
mod imp {
    use std::time::Duration;

    /// `ps`를 기다리는 시간. 보통 10 ms 안에 끝난다. hook 하나의 기다림(300 ms) 안에 들어가야 한다.
    const PS_TIMEOUT: Duration = Duration::from_millis(200);

    pub fn is_server_process(pid: u32) -> bool {
        if pid == 0 {
            return false;
        }
        // 이 저장소는 unsafe를 금해 libproc를 부르지 않고 `ps`로 본다. 없는 pid면 실패로 끝난다.
        let mut cmd = std::process::Command::new("/bin/ps");
        cmd.args(["-o", "comm=", "-p", &pid.to_string()]);
        let Ok(out) = pitwall_core::process::output_with_timeout(&mut cmd, PS_TIMEOUT) else {
            return false;
        };
        out.status.success() && super::is_server_image(String::from_utf8_lossy(&out.stdout).trim())
    }
}

#[cfg(not(any(windows, target_os = "macos")))]
mod imp {
    pub fn is_server_process(_pid: u32) -> bool {
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn this_process_counts_as_the_server() {
        assert!(is_server_process(std::process::id()));
    }

    /// 살아 있어도 실행 파일 이름이 pitwall 서버가 아니면(pid 재사용) 아니다.
    #[cfg(any(windows, target_os = "macos"))]
    #[test]
    fn other_live_process_is_not_the_server() {
        #[cfg(windows)]
        let mut cmd = std::process::Command::new("ping");
        #[cfg(windows)]
        cmd.args(["-n", "5", "127.0.0.1"]);
        #[cfg(target_os = "macos")]
        let mut cmd = std::process::Command::new("sleep");
        #[cfg(target_os = "macos")]
        cmd.arg("5");
        let mut child = cmd.stdout(std::process::Stdio::null()).spawn().unwrap();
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

    #[cfg(target_os = "macos")]
    #[test]
    fn server_image_is_pitwall_only() {
        assert!(is_server_image(
            "/Applications/pitwall.app/Contents/MacOS/pitwall"
        ));
        assert!(is_server_image("pitwall"));
        assert!(!is_server_image("/Users/me/.pitwall/bin/pitwall-hook"));
        assert!(!is_server_image(
            "/Applications/pitwall.app/Contents/MacOS/pitwall_app"
        ));
        assert!(!is_server_image(""));
        assert!(!is_server_process(0));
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
}
