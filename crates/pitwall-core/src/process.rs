//! 자식 프로세스 만들기 (DESIGN.md 7.2 "자식 프로세스 창").
//!
//! 앱이 띄운 서버는 콘솔이 없다(`DETACHED_PROCESS`). 콘솔 없는 프로세스가 `git.exe`·`cmd.exe` 같은
//! 콘솔 프로그램을 그냥 실행하면 Windows가 새 콘솔 창을 만들어 잠깐 보였다 사라진다.
//! 그래서 자식 프로세스는 `Command::new` 대신 항상 [`command`]로 만든다.
//! claude PTY는 `portable_pty`(ConPTY)로 띄우므로 해당 없다.

use std::ffi::OsStr;
use std::process::Command;

/// Windows `CREATE_NO_WINDOW`: 콘솔 프로그램을 창 없는 콘솔에 붙여 실행한다.
#[cfg(windows)]
pub const CREATE_NO_WINDOW: u32 = 0x0800_0000;

/// [`command`]가 거는 프로세스 생성 플래그. Windows가 아니면 0.
pub fn creation_flags() -> u32 {
    #[cfg(windows)]
    {
        CREATE_NO_WINDOW
    }
    #[cfg(not(windows))]
    {
        0
    }
}

/// `Command::new(program)`과 같되 Windows에서는 콘솔 창을 띄우지 않는다.
pub fn command(program: impl AsRef<OsStr>) -> Command {
    #[allow(unused_mut)]
    let mut cmd = Command::new(program);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(creation_flags());
    }
    cmd
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(windows)]
    #[test]
    fn windows_children_get_create_no_window() {
        assert_eq!(creation_flags(), 0x0800_0000);
        assert_eq!(creation_flags() & CREATE_NO_WINDOW, CREATE_NO_WINDOW);
    }

    #[cfg(not(windows))]
    #[test]
    fn other_platforms_add_no_flags() {
        assert_eq!(creation_flags(), 0);
    }

    /// 창이 없어도 출력은 그대로 받는다 (git 출력 파싱이 이것에 기댄다).
    #[test]
    fn command_still_captures_output() {
        #[cfg(windows)]
        let out = command("cmd")
            .args(["/C", "echo pitwall"])
            .output()
            .unwrap();
        #[cfg(not(windows))]
        let out = command("sh").args(["-c", "echo pitwall"]).output().unwrap();
        assert!(out.status.success());
        assert_eq!(String::from_utf8_lossy(&out.stdout).trim(), "pitwall");
    }
}
