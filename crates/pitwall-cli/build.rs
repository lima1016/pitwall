//! rust-embed는 컴파일 시점에 `web/dist` 폴더가 있어야 한다.
//! 프론트를 아직 빌드하지 않은 상태에서도 `cargo build`가 되도록 빈 폴더를 만들어 둔다.
//! 폴더가 비어 있으면 서버는 안내 페이지를 보여 준다 (embed.rs).
//! Windows(MSVC)에서는 TLS용 DLL을 지연 로드로 링크한다 (아래).

use std::path::Path;

fn main() {
    let dist = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../web/dist");
    if !dist.exists() {
        std::fs::create_dir_all(&dist).expect("failed to create web/dist placeholder");
    }
    println!("cargo:rerun-if-changed=../../web/dist");

    // 연결된 계정(DESIGN.md 7.3)의 TLS(native-tls → SChannel)가 끌어오는 DLL은 계정을 확인할 때만 쓴다.
    // 지연 로드로 바꿔 도구 호출마다 실행되는 `pitwall hook`이 이 DLL들을 로드하지 않게 한다.
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows")
        && std::env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("msvc")
    {
        for dll in ["crypt32.dll", "secur32.dll"] {
            println!("cargo:rustc-link-arg-bins=/DELAYLOAD:{dll}");
        }
        println!("cargo:rustc-link-arg-bins=delayimp.lib");
    }
}
