//! 작은 hook exe에 빌드 표시가 남아 있어야 서버가 같은 빌드인지 알 수 있다 (`hook_exe::for_hooks`).

#[test]
fn hook_exe_carries_the_build_marker() {
    let exe = std::fs::read(env!("CARGO_BIN_EXE_pitwall-hook")).unwrap();
    let marker = pitwall_hook::BUILD_MARKER.as_bytes();
    assert!(exe.windows(marker.len()).any(|w| w == marker));
}
