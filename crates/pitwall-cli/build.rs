//! Windows(MSVC)에서는 TLS용 DLL을 지연 로드로 링크한다 (아래).

fn main() {
    println!("cargo:rerun-if-changed=build.rs");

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
