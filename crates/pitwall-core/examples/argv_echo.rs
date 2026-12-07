//! 테스트 도구: 받은 인자를 한 줄에 하나씩 UTF-8 바이트 16진수로 찍는다.
//! `launch.rs`의 npm 심 테스트가 가짜 `claude.exe`로 쓴다 (`cargo test`가 함께 빌드한다).
fn main() {
    for arg in std::env::args_os().skip(1) {
        let hex: String = arg
            .to_string_lossy()
            .bytes()
            .map(|b| format!("{b:02x}"))
            .collect();
        println!("ARG:{hex}");
    }
    println!("ARGS-END");
}
