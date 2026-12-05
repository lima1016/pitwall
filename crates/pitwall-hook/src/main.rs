//! `pitwall-hook.exe`: Claude Code hook·statusLine 전용 작은 실행 파일 (DESIGN.md 4.1).
//! 어떤 경우에도 exit 0: 출력은 hook 결정·사용자 상태 줄의 것만.

fn main() {
    // 인자가 UTF-8이 아니면 우리 명령이 아니다.
    let Ok(args) = std::env::args_os()
        .skip(1)
        .map(std::ffi::OsString::into_string)
        .collect::<Result<Vec<_>, _>>()
    else {
        return;
    };
    pitwall_hook::run_args(&args);
}
