//! 테스트 도구: 컨텍스트를 터미널 제목으로 보내는 가짜 codex (`launch.rs` 테스트).
//! `FAKE_CODEX_OLD` 파일이 옆에 있으면 `-c`를 모르는 codex처럼 굴고, `--version`은 옆 `checks` 파일에 남긴다.
use std::io::Write;

const TITLE: [&str; 2] = ["-c", r#"tui.terminal_title=["context-used"]"#];

fn main() {
    let dir = std::env::current_exe().unwrap();
    let dir = dir.parent().unwrap();
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.last().is_some_and(|a| a == "--version") {
        let mut f = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(dir.join("checks"))
            .unwrap();
        f.write_all(b"x").unwrap();
    }
    let has_title = args.starts_with(&TITLE.map(str::to_owned));
    if has_title && dir.join("FAKE_CODEX_OLD").exists() {
        std::process::exit(2);
    }
    if args.last().is_some_and(|a| a == "--version") {
        println!("codex-cli 0.0.0");
        return;
    }
    if has_title {
        // 보드 등록(띄운 직후)보다 늦게 보낸다. 진짜 codex도 화면을 그린 뒤에 보낸다.
        std::thread::sleep(std::time::Duration::from_millis(500));
        print!("\x1b]0;Context 37% used\x07");
    } else {
        print!("no-title");
    }
    std::io::stdout().flush().unwrap();
    std::thread::sleep(std::time::Duration::from_secs(60));
}
