//! `BUILD_MARKER`에 넣을 빌드 표시: 이 crate의 소스·Cargo.toml 내용 해시(FNV-1a 64).
//! 서버 exe와 작은 hook exe가 같은 소스로 빌드됐는지 서버가 볼 수 있게 한다 (DESIGN.md 4.1).

use std::path::Path;

fn main() {
    let mut files = vec![Path::new("Cargo.toml").to_path_buf()];
    let mut src: Vec<_> = std::fs::read_dir("src")
        .expect("src")
        .flatten()
        .map(|e| e.path())
        .collect();
    src.sort();
    files.extend(src);
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for f in &files {
        println!("cargo:rerun-if-changed={}", f.display());
        let name = f.to_string_lossy().replace(std::path::MAIN_SEPARATOR, "/");
        let bytes = std::fs::read(f).unwrap_or_default();
        for b in name.bytes().chain(bytes) {
            h ^= u64::from(b);
            h = h.wrapping_mul(0x0100_0000_01b3);
        }
    }
    println!("cargo:rerun-if-changed=src");
    println!("cargo:rustc-env=PITWALL_HOOK_BUILD={h:016x}");
}
