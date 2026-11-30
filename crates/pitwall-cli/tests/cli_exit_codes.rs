//! `pitwall` 실행 파일의 CLI 종료 코드와 stderr 형식 (DESIGN.md 4.7).
//! 임시 `PITWALL_HOME`만 쓰므로 사용자의 `~/.pitwall`은 보지 않는다.

use std::process::{Command, Output};

fn pitwall(home: &std::path::Path, args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_pitwall"))
        .args(args)
        .env("PITWALL_HOME", home)
        .output()
        .unwrap()
}

#[test]
fn not_running_exits_3_with_one_line_on_stderr() {
    let home = tempfile::tempdir().unwrap();
    for args in [
        &["sessions"][..],
        &["wait", "s1", "--until", "any"][..],
        &["stop", "s1"][..],
    ] {
        let out = pitwall(home.path(), args);
        assert_eq!(out.status.code(), Some(3), "{args:?}");
        assert!(out.stdout.is_empty(), "{args:?}");
        let err = String::from_utf8_lossy(&out.stderr);
        assert!(err.starts_with("pitwall: "), "{err}");
        assert_eq!(err.trim_end().lines().count(), 1, "{err}");
    }
    assert!(
        !home.path().join("runtime.json").exists(),
        "CLI는 runtime.json을 만들지 않는다"
    );
}

#[test]
fn bad_arguments_exit_2() {
    let home = tempfile::tempdir().unwrap();
    for args in [
        &["wait", "s1", "--until", "running"][..],
        &["spawn", "--project", "app"][..],
        &["wait", "s1", "--until", "idle", "--timeout", "0s"][..],
    ] {
        assert_eq!(
            pitwall(home.path(), args).status.code(),
            Some(2),
            "{args:?}"
        );
    }
}
